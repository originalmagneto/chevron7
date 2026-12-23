// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation
import Network
import Observation

/// A single-document session. On the Mac only an explicit offer starts it. On the phone the owner
/// starts it, or the idle home screen of an open app waits for a Mac that is already paired
/// (MacStandby). No remote URLs, card operations or background transfers.
@MainActor @Observable
public final class NearbySession {
    public enum Phase: Equatable {
        case idle, searching, connecting, compare(String), waiting, reviewing, verifying, delivering, saved, failed(String)
    }
    public private(set) var phase: Phase = .idle
    public private(set) var paired = false
    /// Once the send starts, a lost connection cannot prove the document was never signed.
    public private(set) var releasedDocument = false
    public var onDocument: ((String, Data) -> Void)?
    public var onResult: ((Data) -> Void)?
    public var onFailure: ((String) -> Void)?
    private let vault: any NearbyPairStore
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var server: NWListener?
    @ObservationIgnored private var wire: NearbyStream?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var key: Data?
    @ObservationIgnored private var mac = Data()
    @ObservationIgnored private var phone = Data()
    @ObservationIgnored private var commitment = Data()
    @ObservationIgnored private var newKey: Data?
    @ObservationIgnored private var acceptedHere = false
    @ObservationIgnored private var acceptedThere = false
    @ObservationIgnored private var original: Data?
    @ObservationIgnored private var sourceDigest = Data()
    @ObservationIgnored private var resultDigest = Data()
    @ObservationIgnored private var step = Step.none
    @ObservationIgnored private var isMac = false
    // Bonjour can keep an old name of the paired iPhone for a while. Network.framework then stays in
    // preparing without an error, so each name gets a short attempt and untried names go first.
    @ObservationIgnored private var candidate: String?
    @ObservationIgnored private var tried = Set<String>()
    @ObservationIgnored private var searchEnds = ContinuousClock.now
    private enum Step { case none, hello, response, reveal, accept, ready, original, signing, result, saving, receipt, done }

    public init(vault: any NearbyPairStore = NearbyPairKeychain()) {
        self.vault = vault
    }

    public func inspectPair() throws {
        guard phase == .idle else { return }
        paired = try vault.load() != nil
    }

    public func forget() throws {
        guard phase == .idle else { return }
        try vault.forget()
        paired = false
    }

    private func begin(mac: Bool) throws {
        key = try vault.load()
        if let key, key.count != 32 { throw NearbyProblem.storage }
        paired = key != nil
        isMac = mac
        phase = .searching
        searchEnds = .now + .seconds(150)
        arm(150)
    }

    /// The phone advertises a fresh opaque name only while waiting for the Mac.
    public func receiveFromMac() {
        guard phase == .idle else { return }
        do {
            try begin(mac: false)
            let name = NearbyPair.name(key: key)
            guard let psk = NearbyPair.secret(for: name, key: key) else { throw NearbyProblem.invalid }
            let listener = try NWListener(using: NearbyStream.parameters(secret: psk))
            listener.service = .init(name: name, type: NearbyPair.service)
            server = listener
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    guard let self, self.server != nil else { return }
                    switch state {
                    case .failed, .waiting: self.networkError()
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated {
                    guard let self, self.phase == .searching, self.server != nil else {
                        connection.cancel()
                        return
                    }
                    self.connect(connection)
                }
            }
            listener.start(queue: .main)
        } catch { failure(error) }
    }

    public func offer(name: String, pdf: Data) {
        guard phase == .idle else { return }
        do {
            original = try NearbyPayload.document(name: name, bytes: pdf)
            sourceDigest = Data(SHA256.hash(data: pdf))
            try begin(mac: true)
        } catch { return failure(error) }
        search()
    }

    private func search() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        params.prohibitedInterfaceTypes = [.cellular]
        let search = NWBrowser(for: .bonjour(type: NearbyPair.service, domain: nil), using: params)
        browser = search
        search.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.browser != nil else { return }
                switch state {
                case .failed, .waiting: self.networkError()
                default: break
                }
            }
        }
        search.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .searching else { return }
                var matches = [String: NWEndpoint]()
                for result in results {
                    guard case let .service(name, type, domain, _) = result.endpoint,
                          NearbyPair.secret(for: name, key: self.key) != nil else { continue }
                    // A Bonjour advertisement can arrive over USB before Wi-Fi or AWDL.
                    // Resolve the service once without pinning it to the first interface.
                    matches[name] = .service(name: name, type: type, domain: domain, interface: nil)
                }
                // Only the paired iPhone can derive a matching name. Before pairing, two services
                // may belong to two people.
                guard self.paired || matches.count < 2 else { return self.fail("V okolí čaká viac iPhonov. Ponechajte zapnutý príjem iba na svojom iPhone.") }
                guard let (name, endpoint) = matches.first(where: { !self.tried.contains($0.key) }) ?? matches.first, let psk = NearbyPair.secret(for: name, key: self.key) else { return }
                do {
                    let params = try NearbyStream.parameters(secret: psk)
                    self.browser?.cancel()
                    self.browser = nil
                    self.candidate = name
                    self.connect(NWConnection(to: endpoint, using: params))
                } catch { self.networkError() }
            }
        }
        search.start(queue: .main)
    }

    private func connect(_ connection: NWConnection) {
        phase = .connecting
        arm(isMac && paired ? 8 : 30)
        let stream = NearbyStream(connection)
        wire = stream
        stream.onFailure = { [weak self] message in
            guard let self, !self.searchAgain() else { return }
            self.fail(message)
        }
        stream.onReady = { [weak self, weak stream] in
            guard let self, let stream, self.phase == .connecting else { return }
            self.server?.cancel()
            self.server = nil
            self.candidate = nil
            if self.isMac {
                self.mac = NearbyPair.random()
                self.commitment = NearbyPair.commitment(self.mac, binding: stream.channel)
                self.step = .response
                stream.send(.commit, self.commitment)
            } else { self.step = .hello }
        }
        stream.onPacket = { [weak self] kind, bytes in self?.consume(kind, bytes) }
        stream.start()
    }

    /// The paired iPhone did not answer before TLS was ready, so nothing was sent yet.
    /// Try another name, or the same one again, until the search ends.
    private func searchAgain() -> Bool {
        guard isMac, paired, phase == .connecting, let candidate, ContinuousClock.now < searchEnds else { return false }
        self.candidate = nil
        tried.insert(candidate)
        wire?.stop()
        wire = nil
        phase = .searching
        arm(max(1, Int((searchEnds - ContinuousClock.now).components.seconds)))
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.phase == .searching, self.browser == nil else { return }
            self.search()
        }
        return true
    }

    private func consume(_ kind: NearbyStream.Kind, _ bytes: Data) {
        guard let wire else { return }
        do {
            switch (step, kind) {
            case (.hello, .commit) where bytes.count == 32:
                commitment = bytes
                phone = NearbyPair.random()
                step = .reveal
                wire.send(.phone, phone)
            case (.response, .phone) where bytes.count == 32:
                phone = bytes
                wire.send(.reveal, mac)
                try compare(wire.channel)
            case (.reveal, .reveal) where bytes.count == 32:
                mac = bytes
                try compare(wire.channel)
            case (.accept, .accept) where bytes.isEmpty && !acceptedThere:
                acceptedThere = true
                try advance()
            case (.ready, .ready) where bytes.isEmpty && isMac:
                guard let original else { throw NearbyProblem.invalid }
                try persist()
                self.original = nil
                step = .result
                wire.receiveLimit = NearbyPayload.maxSigned + 33
                phase = .reviewing
                arm(900)
                releasedDocument = true
                wire.send(.document, original)
            case (.original, .document) where !isMac:
                wire.receiveLimit = 33
                let (name, data) = try NearbyPayload.unpack(bytes)
                sourceDigest = Data(SHA256.hash(data: data))
                step = .signing
                phase = .reviewing
                arm(900)
                onDocument?(name, data)
            case (.result, .signed) where isMac:
                guard bytes.count > 32, bytes.prefix(32) == sourceDigest else { throw NearbyProblem.invalid }
                let signed = Data(bytes.dropFirst(32))
                resultDigest = Data(SHA256.hash(data: signed))
                step = .saving
                wire.receiveLimit = 33
                phase = .verifying
                arm(90)
                onResult?(signed)
            case (.receipt, .saved) where !isMac && bytes == resultDigest:
                finish()
            default: throw NearbyProblem.invalid
            }
        } catch { failure(error) }
    }

    private func compare(_ binding: Data) throws {
        let pair = try NearbyPair.derive(mac: mac, phone: phone, binding: binding, commitment: commitment)
        key = nil
        step = .accept
        arm(120)
        if paired {
            // A paired service requires its PSK in the negotiated ECDHE-PSK suite.
            accept()
        } else {
            newKey = pair.key
            phase = .compare(pair.code)
        }
    }

    public func confirmMatch() {
        guard case .compare = phase else { return }
        accept()
    }

    private func accept() {
        guard !acceptedHere, step == .accept, let wire else { return }
        acceptedHere = true
        phase = .waiting
        wire.send(.accept)
        do { try advance() } catch { failure(error) }
    }

    private func persist() throws {
        if let newKey {
            try vault.remember(newKey)
            paired = true
            self.newKey = nil
        }
    }

    private func advance() throws {
        guard acceptedHere && acceptedThere, let wire else { return }
        if isMac { step = .ready }
        else {
            try persist()
            step = .original
            wire.receiveLimit = NearbyPayload.maxOriginal + 257
            wire.send(.ready)
        }
    }

    /// Called only for a verified, timestamped result after explicit return consent.
    public func returnSigned(_ pdf: Data) {
        guard step == .signing, let wire, (1...NearbyPayload.maxSigned).contains(pdf.count) else { return }
        step = .receipt
        phase = .delivering
        arm(120)
        resultDigest = Data(SHA256.hash(data: pdf))
        wire.send(.signed, sourceDigest + pdf)
    }

    /// A receipt means the Mac verified and saved the exact returned bytes.
    public func acknowledgeSave() {
        guard step == .saving, let wire else { return }
        step = .done
        phase = .delivering
        wire.send(.saved, resultDigest) { [self] in finish() }
    }

    public func cancel() {
        guard phase != .saved else { return }
        fail("Spojenie bolo zrušené.")
    }

    private func arm(_ seconds: Int) {
        alarm?.cancel()
        alarm = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !self.searchAgain() else { return }
            self.fail(Self.timeoutMessage(for: self.phase, isMac: self.isMac))
        }
    }

    static func timeoutMessage(for phase: Phase, isMac: Bool) -> String {
        switch phase {
        case .searching:
            return isMac
                ? "Mac nenašiel iPhone. Skontrolujte Wi-Fi a prístup k lokálnej sieti. Na iPhone otvorte Chevron7. Ak sa nespojí, zvoľte Prijať z Macu."
                : "Mac sa nepripojil. Skontrolujte Wi-Fi a prístup k lokálnej sieti na oboch zariadeniach."
        case .connecting:
            return isMac
                ? "Mac našiel iPhone, ale spojenie sa nepodarilo vytvoriť. PDF nebolo odoslané. Skontrolujte Wi-Fi na oboch zariadeniach."
                : "Spojenie s Macom sa nepodarilo vytvoriť. Skontrolujte Wi-Fi na oboch zariadeniach."
        case .compare, .waiting:
            return "Čas na potvrdenie spojenia vypršal. Skontrolujte párovanie na oboch zariadeniach."
        default:
            return "Čas prenosu vypršal. Skontrolujte výsledok na oboch zariadeniach. Podpis neopakujte."
        }
    }

    private func failure(_ error: Error) {
        if case NearbyProblem.storage = error {
            fail("Párovanie sa nepodarilo uložiť alebo prečítať. Skontrolujte Kľúčenku. Pri nesúlade odstráňte párovanie na oboch zariadeniach.")
        } else { fail("Údaje spojenia nesedia. Prenos sa zastavil.") }
    }

    private func networkError() {
        fail("Spojenie nie je dostupné. Skontrolujte lokálnu sieť a povolenie pre Chevron7 na oboch zariadeniach.")
    }

    private func fail(_ message: String) {
        guard phase != .saved else { return }
        if case .failed = phase { return }
        let notify = onFailure
        stop()
        phase = .failed(message)
        notify?(message)
    }

    private func finish() {
        stop()
        phase = .saved
    }

    private func stop() {
        alarm?.cancel()
        browser?.cancel()
        browser = nil
        server?.cancel()
        server = nil
        wire?.stop()
        wire = nil
        original = nil
        newKey = nil
        key = nil
        step = .done
        onDocument = nil
        onResult = nil
        onFailure = nil
    }
}

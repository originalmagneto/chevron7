// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation
import Network
import Observation

/// A single-document session between an iPhone and a desk, which is a Mac or an iPad. On the desk only
/// an explicit offer starts it. On the phone the owner starts it, or the idle home screen of an open
/// app waits for a desk that is already paired (DeskStandby). No remote URLs, card operations or background transfers.
@MainActor @Observable
public final class NearbySession {
    public enum Phase: Equatable {
        case idle, searching, connecting, compare(String), waiting, reviewing, verifying, delivering, saved, failed(String)
    }
    public private(set) var phase: Phase = .idle
    public private(set) var paired = false
    /// Once the send starts, a lost connection cannot prove the document was never signed.
    public private(set) var releasedDocument = false
    /// On the desk: the phone gave a portal request back without any signature, so nothing is uncertain.
    public private(set) var declined = false
    /// Set on the desk before `offer`: it holds what it needs to check a Sectigo time stamp.
    public var readsSectigo = false
    /// On the phone: what its desk said. An older desk says nothing and reads only BOSA.
    public private(set) var deskReadsSectigo = false
    /// On the desk: nil for a phone with build 56 or older, which always returns a BOSA time stamp.
    public private(set) var peerFlags: UInt8?
    /// The last moment before the document leaves. Throwing keeps it here, a LocalizedError with its own reason.
    public var onRelease: (() throws -> Void)?
    public var onDocument: ((String, Data) -> Void)?
    /// On the phone, set before `receive`: it signs a PDF for a state portal and says so in its name.
    /// The result goes back through `returnSigned` as a new ASiC-E without a time stamp.
    public var onPortal: ((NearbyPortal, String, Data) -> Void)?
    /// The same for a page's whole request, which holds a form or several documents. The bytes are the page's JSON.
    public var onRequest: ((NearbyPortal, Data) -> Void)?
    public var onResult: ((Data) -> Void)?
    public var onFailure: ((String) -> Void)?
    public let desk: NearbyDesk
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
    /// What the phone has to be able to do before the document may go there.
    @ObservationIgnored private var needs: UInt8 = 0
    @ObservationIgnored private var portal = false
    @ObservationIgnored private var pairingOnly = false
    /// What the phone advertises. A test lowers it to stand for an older version.
    @ObservationIgnored var abilities: UInt8 = 3
    @ObservationIgnored private var outdated: Task<Void, Never>?
    @ObservationIgnored private var sourceDigest = Data()
    @ObservationIgnored private var resultDigest = Data()
    @ObservationIgnored private var step = Step.none
    /// This side sends the document. True on the desk, whether it is a Mac or an iPad.
    @ObservationIgnored private var isMac = false
    // Bonjour can keep an old name of the paired iPhone for a while. Network.framework then stays in
    // preparing without an error, so each name gets a short attempt and untried names go first.
    @ObservationIgnored private var candidate: String?
    @ObservationIgnored private var tried = Set<String>()
    @ObservationIgnored private var searchEnds = ContinuousClock.now
    private enum Step { case none, hello, response, reveal, accept, ready, original, signing, result, saving, receipt, done }

    public init(desk: NearbyDesk = .mac, vault: (any NearbyPairStore)? = nil) {
        self.desk = desk
        self.vault = vault ?? NearbyPairKeychain(desk)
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

    /// The phone advertises a fresh opaque name only while waiting for its desk.
    public func receive() {
        guard phase == .idle else { return }
        do {
            try begin(mac: false)
            let name = NearbyPair.name(key: key, id: NearbyPair.flagged(abilities | (onPortal == nil ? 0 : NearbyPair.portals)
                | (onRequest == nil ? 0 : NearbyPair.requests)))
            guard let psk = NearbyPair.secret(for: name, key: key) else { throw NearbyProblem.invalid }
            let listener = try NWListener(using: NearbyStream.parameters(secret: psk))
            listener.service = .init(name: name, type: desk.service)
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

    public nonisolated static func isContainer(_ name: String) -> Bool {
        NearbyPayload.containers.contains((name as NSString).pathExtension.lowercased())
    }

    /// A PDF, or a signed .asice or .sce for a phone that takes it.
    public func offer(name: String, pdf: Data) {
        guard phase == .idle else { return }
        do {
            original = try NearbyPayload.document(name: name, bytes: pdf, extensions: NearbyPayload.kinds)
            needs = Self.isContainer(name) ? 1 : 0
            sourceDigest = Data(SHA256.hash(data: pdf))
            try begin(mac: true)
        } catch { return failure(error) }
        search()
    }

    /// On the desk: a PDF that a page of a state portal wants signed, for a phone that is already paired.
    /// It is sent once. After `releasedDocument` a failure does not mean that nothing was signed.
    public func offer(portal page: NearbyPortal, name: String, pdf: Data) {
        offer(pdf, needs: NearbyPair.portals) { try NearbyPayload.portal(page, name: name, bytes: pdf) }
    }

    /// The same for a form or several documents. A phone that does not know them never sees the request.
    public func offer(portal page: NearbyPortal, request: Data) {
        offer(request, needs: NearbyPair.requests) { try NearbyPayload.request(page, bytes: request) }
    }

    public nonisolated static let maxRequest = NearbyPayload.maxOriginal

    private func offer(_ source: Data, needs: UInt8, payload: () throws -> Data) {
        guard phase == .idle else { return }
        do {
            original = try payload()
            (portal, self.needs) = (true, needs)
            sourceDigest = Data(SHA256.hash(data: source))
            try begin(mac: true)
        } catch { return failure(error) }
        guard paired else { return fail("\(desk.name) nemá prepojený iPhone. Dokument nebol odoslaný.") }
        search()
    }

    /// On the desk: remember a new phone after the usual comparison, without sending any document.
    /// The phone stores the key before it says that it is ready, so this also works with an older one.
    public func pair() {
        guard phase == .idle else { return }
        do { try begin(mac: true) } catch { return failure(error) }
        guard !paired else { return finish() }
        pairingOnly = true
        search()
    }

    private func search() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        params.prohibitedInterfaceTypes = [.cellular]
        let search = NWBrowser(for: .bonjour(type: desk.service, domain: nil), using: params)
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
                let choice = NearbyPair.choice(Array(matches.keys), tried: self.tried, paired: self.paired, needs: self.needs)
                if choice == .crowded { return self.fail("V okolí čaká viac iPhonov. Ponechajte zapnutý príjem iba na svojom iPhone.") }
                self.expectUpdate(choice == .outdated)
                guard case .connect(let name) = choice, let endpoint = matches[name], let psk = NearbyPair.secret(for: name, key: self.key) else { return }
                do {
                    let params = try NearbyStream.parameters(secret: psk)
                    self.browser?.cancel()
                    self.browser = nil
                    self.candidate = name
                    self.peerFlags = NearbyPair.flags(name)
                    self.connect(NWConnection(to: endpoint, using: params))
                } catch { self.networkError() }
            }
        }
        search.start(queue: .main)
    }

    /// An old name can stay visible after the iPhone was updated, so give the new one time to appear.
    private func expectUpdate(_ expected: Bool) {
        guard expected else {
            outdated?.cancel()
            outdated = nil
            return
        }
        guard outdated == nil else { return }
        outdated = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self, self.phase == .searching else { return }
            self.fail(self.needs == NearbyPair.requests
                ? "Chevron7 v iPhone zatiaľ nepodpisuje formuláre ani viac dokumentov z iného zariadenia. Aktualizujte ho na iPhone. Dokument nebol odoslaný."
                : self.portal ? "Chevron7 v iPhone zatiaľ nepodpisuje pre portály. Aktualizujte ho na iPhone. Dokument nebol odoslaný."
                : "iPhone má staršiu verziu Chevron7, ktorá súbory .asice z iného zariadenia neprijíma. Aktualizujte ju na iPhone. Dokument nebol odoslaný.")
        }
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
            case (.accept, .accept) where bytes.count <= (isMac ? 0 : 16) && !acceptedThere:
                acceptedThere = true
                deskReadsSectigo = bytes.first.map { $0 & 1 == 1 } ?? false
                try advance()
            case (.ready, .ready) where bytes.isEmpty && isMac && pairingOnly:
                try persist()
                // An older phone would report an error, so for it the connection only ends.
                guard (peerFlags ?? 0) & 2 == 2 else { return finish() }
                step = .done
                wire.send(.saved) { [self] in finish() }
            case (.original, .saved) where !isMac && bytes.isEmpty:
                finish()
            case (.ready, .ready) where bytes.isEmpty && isMac:
                guard let original else { throw NearbyProblem.invalid }
                try persist()
                do { try onRelease?() } catch {
                    return fail((error as? LocalizedError)?.errorDescription ?? "Zariadenie nedokáže uložiť stav prenosu. Dokument nebol odoslaný.")
                }
                self.original = nil
                step = .result
                wire.receiveLimit = NearbyPayload.maxSigned + 33
                phase = .reviewing
                arm(900)
                releasedDocument = true
                wire.send(needs == NearbyPair.requests ? .request : portal ? .portal : .document, original)
            case (.original, .document) where !isMac:
                wire.receiveLimit = 33
                let (name, data) = try NearbyPayload.unpack(bytes, extensions: NearbyPayload.kinds)
                sourceDigest = Data(SHA256.hash(data: data))
                step = .signing
                phase = .reviewing
                arm(900)
                onDocument?(name, data)
            case (.original, .portal) where !isMac && onPortal != nil:
                wire.receiveLimit = 33
                let (page, name, data) = try NearbyPayload.unpackPortal(bytes)
                sourceDigest = Data(SHA256.hash(data: data))
                step = .signing
                phase = .reviewing
                arm(900)
                portal = true
                onPortal?(page, name, data)
            case (.original, .request) where !isMac && onRequest != nil:
                wire.receiveLimit = 33
                let (page, data) = try NearbyPayload.unpackRequest(bytes)
                sourceDigest = Data(SHA256.hash(data: data))
                step = .signing
                phase = .reviewing
                arm(900)
                portal = true
                onRequest?(page, data)
            case (.result, .signed) where isMac:
                guard bytes.count > 32, bytes.prefix(32) == sourceDigest else { throw NearbyProblem.invalid }
                let signed = Data(bytes.dropFirst(32))
                resultDigest = Data(SHA256.hash(data: signed))
                step = .saving
                wire.receiveLimit = 33
                phase = .verifying
                arm(90)
                onResult?(signed)
            case (.result, .declined) where isMac && portal && bytes.isEmpty:
                declined = true
                fail("Podpis ste na iPhone zrušili. Dokument nie je podpísaný.")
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
        // A phone with build 56 or older refuses anything but an empty frame.
        wire.send(.accept, isMac && peerFlags != nil ? Data([readsSectigo ? 1 : 0]) : Data())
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
            wire.receiveLimit = NearbyPayload.maxOriginal + 257 + (onPortal == nil && onRequest == nil ? 0 : NearbyPayload.maxPortalHeader)
            wire.send(.ready)
        }
    }

    /// Called only for a verified result after explicit return consent. It has a time stamp unless a portal asked.
    public func returnSigned(_ pdf: Data) {
        guard step == .signing, let wire, (1...NearbyPayload.maxSigned).contains(pdf.count) else { return }
        step = .receipt
        phase = .delivering
        arm(120)
        resultDigest = Data(SHA256.hash(data: pdf))
        wire.send(.signed, sourceDigest + pdf)
    }

    /// On the phone: end a portal request that has no signature. The desk may then ask again at once.
    /// Never call it once the card gave a signature.
    public func decline() {
        guard portal, step == .signing, let wire else { return cancel() }
        step = .done
        onFailure = nil
        wire.onFailure = nil
        arm(5)
        wire.send(.declined) { [self] in cancel() }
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
            self.fail(Self.timeoutMessage(for: self.phase, isMac: self.isMac, desk: self.desk))
        }
    }

    static func timeoutMessage(for phase: Phase, isMac: Bool, desk: NearbyDesk = .mac) -> String {
        switch phase {
        case .searching:
            return isMac
                ? "\(desk.name) nenašiel iPhone. Skontrolujte Wi-Fi a prístup k lokálnej sieti. Na iPhone otvorte Chevron7. Ak sa nespojí, zvoľte Prijať \(desk.from)."
                : "\(desk.name) sa nepripojil. Skontrolujte Wi-Fi a prístup k lokálnej sieti na oboch zariadeniach."
        case .connecting:
            return isMac
                ? "\(desk.name) našiel iPhone, ale spojenie sa nepodarilo vytvoriť. Dokument nebol odoslaný. Skontrolujte Wi-Fi na oboch zariadeniach."
                : "Spojenie \(desk.with) sa nepodarilo vytvoriť. Skontrolujte Wi-Fi na oboch zariadeniach."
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
        outdated?.cancel()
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
        onRelease = nil
        onDocument = nil
        onPortal = nil
        onRequest = nil
        onResult = nil
        onFailure = nil
    }
}

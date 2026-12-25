// SPDX-License-Identifier: EUPL-1.2
import Chevron7Kit
import Foundation
import Observation

/// What a client's request needs from this build. Tests replace every part.
struct ClientSigningServices {
    /// Returns the Sectigo revocation list that `verify` needs.
    var preflight: @MainActor (Data) async throws -> Data
    var holder: RemoteSender.AccessCheck
    var verify: @MainActor (_ original: Data, _ signed: Data, _ access: Data, _ list: Data) async throws -> Void
    var transport: @MainActor (RemoteEndpoint) -> any RemoteTransport
    /// Nil when the relay admits every copy of Chevron7 that has its token.
    var access: RemoteAccess?
    var serverName = RemoteRelay.development.serverName

    /// Releases contain none of these files, so the button and the menu command stay hidden.
    @MainActor static let bundled = ClientSigningServices.load(from: Bundle.main.bundleURL)

    /// Nil unless the verifier, the relay library and the issuer of access certificates are all there.
    @MainActor static func load(from app: URL, relay: RemoteRelay? = nil) -> ClientSigningServices? {
        guard let relay = relay ?? RemoteRelay(info: Bundle(url: app)?.infoDictionary ?? [:]) else { return nil }
        let contents = app.appendingPathComponent("Contents")
        let helper = NearbyVerification.helper(in: app)
        guard NearbyVerification.canExecute(helper),
              let issuer = try? Data(contentsOf: contents.appendingPathComponent("Resources/svkeidpca.der")),
              let library = RemoteLinkLibrary(contentsOf: contents
                .appendingPathComponent("Frameworks/libchevron7_remote.dylib")) else { return nil }
        return ClientSigningServices(
            preflight: {
                try await NearbyVerification.check(original: $0, executable: helper)
                // The client's iPhone always adds a Sectigo time stamp. Nobody may sign what this Mac could not check.
                guard let list = try await NearbyVerification.timeEvidence(executable: helper, load: NearbyVerification.revocationList) else {
                    throw PhoneSigningError(message: "Údaje na kontrolu časovej pečiatky sa nepodarilo načítať. Pozvánka nevznikla. Skúste to neskôr.")
                }
                return list
            },
            holder: { try await NearbyVerification.holder(message: $0, proof: $1, issuer: issuer, executable: helper) },
            verify: {
                try await NearbyVerification.checkReturn(original: $0, signed: $1, access: $2, list: $3, executable: helper,
                                                         load: NearbyVerification.revocationList)
            },
            transport: { IrohTransport($0, relay: relay, library: library) },
            access: relay.access.flatMap(URL.init(string:)).map { RemoteAccess(service: $0) },
            serverName: relay.serverName)
    }
}

/// Owns one request for another person's signature. The document leaves this Mac only after
/// `release()`, which nothing but the sender's own decision may call.
@MainActor @Observable
final class ClientSigningCoordinator: PhoneSigning {
    /// What the sheet shows. Holds no document, key or certificate.
    enum Stage: Equatable {
        case form, checkingFile, invitation(RemoteLinks), proving, review(String), signing, checkingReturn, finished
    }

    let method = MobileSigningMethod.chevron7Client
    let advice = "Podpis neopakujte, kým si výsledok neoveríte s klientom."
    let isAvailable = true
    private(set) var started = false
    private(set) var cancelled = false
    private(set) var saved = false
    private(set) var missedReceipt = false
    private var returned = false
    private var sender: RemoteSender?
    @ObservationIgnored private let services: ClientSigningServices
    @ObservationIgnored private var preparation: Task<Data, Error>?
    @ObservationIgnored private var announcement: Task<Void, Error>?
    @ObservationIgnored private var continuation: CheckedContinuation<(Data, RemotePerson), Error>?
    private static weak var current: ClientSigningCoordinator?

    /// Quitting now would lose a signature the client may be making.
    static var awaitsReturn: Bool { current.map { $0.releasedDocument && !$0.saved && !$0.cancelled } ?? false }

    var releasedDocument: Bool { sender?.released == true }

    var stage: Stage {
        guard let sender else { return started ? .checkingFile : .form }
        switch sender.phase {
        case .idle, .waiting: return .invitation(sender.links)
        case .proving, .checkingAccess: return .proving
        case .review(let person): return .review(person.name)
        case .signing: return .signing
        case .checkingReturn: return .checkingReturn
        // The connection may end while the returned file is still being checked.
        case .failed: return returned && !cancelled ? .checkingReturn : .finished
        case .confirming, .saved: return .finished
        }
    }

    init(services: ClientSigningServices) { self.services = services }

    func sign(name: String, pdf: Data) async throws -> SignedConversionResult {
        guard !started, !cancelled else { throw CancellationError() }
        started = true
        let preparation = Task { try await services.preflight(pdf) }
        self.preparation = preparation
        let list = try await preparation.value
        guard !cancelled else { throw CancellationError() }
        // Issues the invitation, so its time starts only now.
        let sender = try RemoteSender(name: name, pdf: pdf, checkAccess: services.holder)
        let endpoint = try sender.endpoint()
        // Before anybody can see a link. A refused office must not send an invitation that cannot connect.
        if let access = services.access {
            let question = Task { try await access.announce(endpoint) }
            announcement = question
            let answer = await question.result
            guard !cancelled else { throw CancellationError() }
            try answer.get()
        }
        let transport = services.transport(endpoint)
        self.sender = sender
        Self.current = self
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Čaká sa na podpis klienta")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        let (signed, person) = try await withCheckedThrowingContinuation { pending in
            continuation = pending
            // The store adds what to do after the release.
            sender.onFailure = { [weak self] in
                self?.complete(.failure(PhoneSigningError(message: $0.message(released: false))))
            }
            sender.onReturn = { [weak self] signed, person in
                self?.returned = true
                self?.complete(.success((signed, person)))
            }
            sender.start(over: transport)
        }
        guard !cancelled else { throw CancellationError() }
        // The client cannot simply sign again. A verified file is kept even when the connection ends now.
        do { try await services.verify(pdf, signed, person.certificate, list) } catch NearbyVerification.Failure.evidence {
            throw PhoneSigningError(message: "Časovú pečiatku sa nepodarilo skontrolovať, súbor sme neuložili. Podpísaný súbor je v iPhone klienta.")
        }
        guard !cancelled else { throw CancellationError() }
        return SignedConversionResult(pdfData: signed, asicData: nil, signedAt: Date(),
                                      signatureLabel: "\(person.name), Chevron7 na iPhone", isLegallyBinding: true)
    }

    /// The sender confirmed that the holder of the card is the intended client.
    func release() { sender?.release() }

    /// The holder is somebody else. The document stays here.
    func refuse() {
        guard case .review = sender?.phase else { return }
        cancelled = true
        sender?.refuse()
        // The other side is told in the background, for at most five seconds.
        Task { [sender] in try? await Task.sleep(for: .seconds(6)); _ = sender }
    }

    func didSave() {
        guard returned, !saved, let sender else { return }
        saved = true
        missedReceipt = sender.phase != .checkingReturn
        sender.acknowledgeSave()
        // The sheet closes now. The receipt still has to leave.
        Task { while sender.phase == .confirming { try? await Task.sleep(for: .milliseconds(100)) } }
    }

    func cancel() {
        guard !saved, !cancelled else { return }
        cancelled = true
        preparation?.cancel()
        announcement?.cancel()
        sender?.cancel()
    }

    private func complete(_ result: Result<(Data, RemotePerson), Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}

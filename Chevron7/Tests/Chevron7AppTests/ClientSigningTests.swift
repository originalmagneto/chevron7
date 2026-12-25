// SPDX-License-Identifier: EUPL-1.2
import Chevron7TestSupport
import PDFKit
import SwiftUI
import XCTest
@testable import Chevron7App
@testable import Chevron7Kit

/// Joins two endpoints in memory. The bundled relay library is never loaded here.
@MainActor private final class ClientMemoryTransport: RemoteTransport {
    var onOpen: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClose: (() -> Void)?
    weak var peer: ClientMemoryTransport?
    private var started = false

    func start() {
        started = true
        guard let peer, peer.started else { return }
        let both = [self, peer]
        Task { for side in both { side.onOpen?() } }
    }

    func send(_ frame: Data, completion: @escaping @MainActor () -> Void) {
        Task { [weak peer] in
            peer?.onFrame?(frame)
            completion()
        }
    }

    func stop() {
        guard started else { return }
        started = false
        Task { [weak peer] in peer?.onClose?() }
    }
}

@MainActor private final class StartedFlow { var flow: ClientSigningCoordinator? }

/// The Mac's side of a client's signature, from the open document to the saved file.
@MainActor
final class ClientSigningTests: XCTestCase {
    private static let signature = Data("% podpis\n%%EOF\n".utf8)
    private var mac = ClientMemoryTransport()
    private var phone = ClientMemoryTransport()
    private var verified: [(original: Data, signed: Data, access: Data, list: Data)] = []
    private var list: Data? = Data([0xe2])
    private var refusal: NearbyVerification.Failure?
    private var duringVerification: () async -> Void = {}
    private var connections = 0

    override func setUp() async throws {
        mac.peer = phone
        phone.peer = mac
    }

    private func flow(access: RemoteAccess? = nil) -> ClientSigningCoordinator {
        ClientSigningCoordinator(services: ClientSigningServices(
            preflight: { [self] _ in
                guard let list else { throw NearbyVerification.Failure.unavailable }
                return list
            },
            holder: { _, proof in String(decoding: proof.leaf, as: UTF8.self) },
            verify: { [self] in
                verified.append(($0, $1, $2, $3))
                await duringVerification()
                if let refusal { throw refusal }
            },
            transport: { [self] _ in
                connections += 1
                return mac
            }, access: access))
    }

    private func openStore() async throws -> (store: SigningSessionStore, source: URL, bytes: Data) {
        let settings = makeSettingsStore()
        let store = SigningSessionStore(
            signingProvider: ClientSigningProvider(), settingsStore: settings,
            recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let bytes = try XCTUnwrap(document.dataRepresentation())
        let url = makeTemporaryDirectory("client").appendingPathComponent("Zmluva.pdf")
        try bytes.write(to: url)
        await store.addDocuments(at: [url], selectLast: true)
        XCTAssertTrue(store.canSignRemotely)
        return (store, url, bytes)
    }

    private func until(_ what: String, _ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<2_000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        guard condition() else {
            XCTFail("Timed out waiting for \(what)", line: line)
            throw CancellationError()
        }
    }

    /// Runs a request up to the sender's review.
    private func review(_ store: SigningSessionStore, _ flow: ClientSigningCoordinator) async throws
        -> (signer: RemoteSigner, signing: Task<Void, Never>) {
        XCTAssertEqual(flow.stage, .form)
        let signing = Task { await store.sign(viaMobile: true, mobileMethod: .chevron7Client, phone: flow) }
        try await until("invitation") { if case .invitation = flow.stage { true } else { false } }
        guard case .invitation(let links) = flow.stage else { throw CancellationError() }
        let signer = RemoteSigner(ticket: try RemoteTicket(RemotePart(links.mail), RemotePart(links.sms)))
        signer.start(over: phone)
        try await until("challenge") { signer.phase == .identify }
        XCTAssertEqual(flow.stage, .proving)
        try signer.prove(leaf: Data("Jana Vzorová".utf8), signature: Data(count: 256))
        try await until("review") { flow.stage == .review("Jana Vzorová") }
        XCTAssertFalse(flow.releasedDocument)
        XCTAssertFalse(ClientSigningCoordinator.awaitsReturn)
        return (signer, signing)
    }

    private func outputs(beside source: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
            .filter { $0 != source.lastPathComponent }
    }

    func testClientSignatureIsVerifiedAndSavedBesideTheOriginal() async throws {
        let (store, source, bytes) = try await openStore()
        store.outputFormat = .attachedASIC
        let flow = flow(), (signer, signing) = try await review(store, flow)
        var received: Data?
        signer.onDocument = { _, document in
            received = document
            signer.returnSigned(document + Self.signature)
        }
        flow.release()
        XCTAssertTrue(ClientSigningCoordinator.awaitsReturn)
        await signing.value
        XCTAssertNil(store.lastError)
        try await until("receipt") { signer.phase == .saved }

        XCTAssertEqual(received, bytes)
        XCTAssertEqual(verified.count, 1)
        XCTAssertEqual(verified.first?.original, bytes)
        XCTAssertEqual(verified.first?.access, Data("Jana Vzorová".utf8))
        XCTAssertEqual(verified.first?.list, list, "The list loaded before the invitation")
        XCTAssertEqual(store.step, .done, store.lastError ?? "")
        XCTAssertEqual(try outputs(beside: source), ["Zmluva_podpisane.pdf"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.signedOutputURL)), bytes + Self.signature)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(store.lastMobileSigningMethod, .chevron7Client)
        XCTAssertFalse(store.clientMissedReceipt)
        XCTAssertEqual(store.outputFormat, .attachedASIC, "The next document keeps the chosen format")
        XCTAssertFalse(ClientSigningCoordinator.awaitsReturn)
    }

    /// The client's iPhone always adds a Sectigo stamp. Without its list nobody may sign for this Mac.
    func testNoInvitationWithoutTheRevocationList() async throws {
        list = nil
        let (store, source, _) = try await openStore()
        await store.sign(viaMobile: true, mobileMethod: .chevron7Client, phone: flow())
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(connections, 0)
        XCTAssertEqual(try outputs(beside: source), [])
    }

    /// An office the service refuses never sees a link and never contacts the relay.
    func testARefusedOfficeGetsNoInvitation() async throws {
        struct Key: RemoteAccessKeyStoring {
            func load() throws -> String? { "c7_" }
            func save(_ key: String) throws {}
        }
        for (status, result) in [(402, "expired"), (200, "ok")] {
            let (store, source, _) = try await openStore()
            let started = StartedFlow()
            let access = RemoteAccess(service: URL(string: "https://pristup.example.sk")!, store: Key()) { request in
                let stage = await started.flow?.stage
                XCTAssertEqual(stage, .checkingFile, "No link before the answer")
                return (Data("{\"result\":\"\(result)\"}".utf8),
                        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            let flow = flow(access: access)
            started.flow = flow
            let signing = Task { await store.sign(viaMobile: true, mobileMethod: .chevron7Client, phone: flow) }
            if result == "ok" {
                try await until("invitation") { if case .invitation = flow.stage { true } else { false } }
                XCTAssertEqual(connections, 1)
                flow.cancel()
                await signing.value
                XCTAssertNil(store.lastError)
            } else {
                await signing.value
                XCTAssertEqual(connections, 0)
                XCTAssertTrue(try XCTUnwrap(store.lastError).contains("nie je aktívny"))
                XCTAssertEqual(store.step, .prepare)
            }
            XCTAssertEqual(try outputs(beside: source), [])
        }
    }

    /// The service may take twenty seconds to fail. The person does not wait for it.
    func testCancellingWhileTheServiceDoesNotAnswer() async throws {
        struct Key: RemoteAccessKeyStoring {
            func load() throws -> String? { "c7_" }
            func save(_ key: String) throws {}
        }
        let (store, source, _) = try await openStore()
        let asked = expectation(description: "asked")
        asked.assertForOverFulfill = true
        let access = RemoteAccess(service: URL(string: "https://pristup.example.sk")!, store: Key()) { _ in
            asked.fulfill()
            try await Task.sleep(for: .seconds(60))
            throw URLError(.timedOut)
        }
        let flow = flow(access: access)
        let signing = Task { await store.sign(viaMobile: true, mobileMethod: .chevron7Client, phone: flow) }
        await fulfillment(of: [asked], timeout: 5)
        let start = ContinuousClock.now
        flow.cancel()
        await signing.value
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        XCTAssertNil(store.lastError)
        XCTAssertFalse(store.isSigning)
        XCTAssertEqual(connections, 0)
        XCTAssertEqual(try outputs(beside: source), [])
    }

    func testRefusedHolderNeverGetsTheDocument() async throws {
        let (store, source, _) = try await openStore()
        let flow = flow(), (signer, signing) = try await review(store, flow)
        signer.onDocument = { _, _ in XCTFail("A refused holder received the document") }
        flow.refuse()
        flow.release()
        await signing.value
        try await until("refusal") { signer.phase == .failed(.declined) }
        XCTAssertFalse(flow.releasedDocument)
        XCTAssertNil(store.lastError, "The person's own decision is not an error")
        XCTAssertEqual(store.step, .prepare)
        XCTAssertFalse(store.isSigning)
        XCTAssertEqual(try outputs(beside: source), [])
    }

    func testRefusedReturnIsNotSavedAndWarnsAgainstSigningAgain() async throws {
        for failure in [NearbyVerification.Failure.otherPerson, .rejected, .evidence] {
            mac = ClientMemoryTransport()
            phone = ClientMemoryTransport()
            try await setUp()
            refusal = failure
            let (store, source, _) = try await openStore()
            let flow = flow(), (signer, signing) = try await review(store, flow)
            signer.onDocument = { _, document in signer.returnSigned(document + Self.signature) }
            flow.release()
            await signing.value
            try await until("no receipt") { signer.phase == .failed(.disconnected) }
            XCTAssertEqual(try outputs(beside: source), [])
            XCTAssertEqual(store.step, .prepare)
            let text = try XCTUnwrap(store.lastError)
            XCTAssertTrue(text.hasSuffix("Podpis neopakujte, kým si výsledok neoveríte s klientom."), text)
            XCTAssertEqual(text.components(separatedBy: "neopakujte").count, 2, text)
            XCTAssertEqual(text.contains("v iPhone klienta"), failure == .evidence, text)
        }
    }

    /// The client cannot simply sign again, so a lost connection must not discard a good signature.
    func testConnectionLostDuringTheCheckKeepsTheSignature() async throws {
        let (store, source, _) = try await openStore()
        let flow = flow(), (signer, signing) = try await review(store, flow)
        signer.onDocument = { _, document in signer.returnSigned(document + Self.signature) }
        duringVerification = { [self] in
            phone.stop()
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(flow.stage, .checkingReturn)
        }
        flow.release()
        await signing.value
        XCTAssertEqual(store.step, .done, store.lastError ?? "")
        XCTAssertEqual(try outputs(beside: source), ["Zmluva_podpisane.pdf"])
        XCTAssertTrue(store.clientMissedReceipt)
        renderResult(of: store)
        store.reset()
        XCTAssertFalse(store.clientMissedReceipt)
    }

    /// Draws the result for a visual review when `CHEVRON7_SNAPSHOT_DIR` is set.
    private func renderResult(of store: SigningSessionStore) {
        guard let folder = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else { return }
        let host = NSHostingView(rootView: SigningDoneView(store: store).frame(width: 1100, height: 760))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("client-result.png"))
        window.contentView = nil
        window.close()
    }

    func testCancellingBeforeAndAfterTheRelease() async throws {
        let (store, source, _) = try await openStore()
        let waiting = flow()
        let task = Task { await store.sign(viaMobile: true, mobileMethod: .chevron7Client, phone: waiting) }
        try await until("invitation") { if case .invitation = waiting.stage { true } else { false } }
        waiting.cancel()
        await task.value
        XCTAssertNil(store.lastError)

        mac = ClientMemoryTransport()
        phone = ClientMemoryTransport()
        try await setUp()
        let released = flow(), (signer, signing) = try await review(store, released)
        released.release()
        try await until("document") { signer.phase == .reviewing }
        released.cancel()
        await signing.value
        XCTAssertTrue(try XCTUnwrap(store.lastError).contains("neopakujte"))
        XCTAssertFalse(ClientSigningCoordinator.awaitsReturn)
        XCTAssertEqual(try outputs(beside: source), [])
    }

    /// Opt in after `CHEVRON7_NEARBY=1 CHEVRON7_CLIENT_SIGNING=1 ./build_app.sh` and `bash RemoteLink/test.sh`. Uses the library,
    /// the verifier and the issuer from that app over a relay on this Mac. The shipped issuer is the
    /// State's, so a synthetic card must be refused before the document leaves.
    func testBuiltAppConnectsAndRefusesAnUnknownCard() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let app = environment["CHEVRON7_CLIENT_APP"], let program = environment["CHEVRON7_CLIENT_RELAY"] else {
            throw XCTSkip("Set CHEVRON7_CLIENT_APP and CHEVRON7_CLIENT_RELAY.")
        }
        let relay = Process(), output = Pipe(), input = Pipe()
        relay.executableURL = URL(fileURLWithPath: program)
        relay.standardOutput = output
        relay.standardInput = input
        try relay.run()
        defer {
            try? input.fileHandleForWriting.close()
            if relay.isRunning { relay.terminate() }
        }
        let address = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let services = try XCTUnwrap(ClientSigningServices.load(from: URL(fileURLWithPath: app), relay: RemoteRelay(url: address)))
        let (store, source, _) = try await openStore()
        let flow = ClientSigningCoordinator(services: services)
        let signing = Task { await store.sign(viaMobile: true, mobileMethod: .chevron7Client, phone: flow) }
        for _ in 0..<5 where flow.stage == .form || flow.stage == .checkingFile { try? await Task.sleep(for: .seconds(1)) }
        guard case .invitation(let links) = flow.stage else { return XCTFail(store.lastError ?? "\(flow.stage)") }
        let signer = RemoteSigner(ticket: try RemoteTicket(RemotePart(links.mail), RemotePart(links.sms)))
        signer.start(over: services.transport(try signer.endpoint()))
        for _ in 0..<200 where signer.phase != .identify { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(signer.phase, .identify)
        try signer.prove(leaf: Data("Jana Vzorová".utf8), signature: Data(count: 256))
        await signing.value
        XCTAssertFalse(flow.releasedDocument)
        XCTAssertEqual(store.lastError, RemoteFailure.access.message(released: false))
        XCTAssertEqual(try outputs(beside: source), [])
    }

    func testRegularBuildsOfferNoClientSigningAndMessagesNameNobody() async throws {
        XCTAssertNil(ClientSigningServices.bundled)
        XCTAssertTrue(MobileSignButton.announcesClientSigning(clientAvailable: false))
        XCTAssertFalse(MobileSignButton.announcesClientSigning(clientAvailable: true))
        let sender = try RemoteSender(name: "Tajná zmluva.pdf", pdf: Data("%PDF".utf8)) { _, _ in "" }
        let mail = ClientInvitationText.body(number: 1, link: sender.links.mail)
        let sms = ClientInvitationText.body(number: 2, link: sender.links.sms)
        XCTAssertFalse((mail + sms + ClientInvitationText.subject).contains("Tajná"))
        XCTAssertFalse(mail.contains(sender.links.sms.absoluteString))
        XCTAssertFalse(sms.contains(sender.links.mail.absoluteString))
    }

    func testNameComparisonOnlyWarns() {
        XCTAssertTrue(ClientSigningContent.sameWords("vzorova  jana", "Jana Vzorová"))
        XCTAssertFalse(ClientSigningContent.sameWords("Jana Vzorová", "Jana Vzorová Nováková"))
        XCTAssertFalse(ClientSigningContent.sameWords("Jana Vzorová", "Ján Vzorový"))
    }
}

private struct ClientSigningProvider: QualifiedSigningProviding {
    func availableIdentities() async -> [SigningIdentityInfo] { [] }
    func sign(_ request: SigningRequest) async throws -> SignedConversionResult { throw SigningError.identityUnavailable }
}

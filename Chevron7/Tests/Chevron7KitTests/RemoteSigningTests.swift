// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import XCTest
@testable import Chevron7Kit

/// Joins two endpoints in memory. No network, card, Keychain or real identity.
@MainActor
private final class MemoryTransport: RemoteTransport {
    var onOpen: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClose: (() -> Void)?
    weak var peer: MemoryTransport?
    /// Observe, change, repeat or drop what an untrusted relay carries.
    var relay: (Data) -> [Data] = { [$0] }
    private(set) var frames: [Data] = []
    /// A real link confirms a frame only after the answer to it may have arrived.
    var confirmation: Duration?
    private var started = false
    private var busy = false

    static func pair() -> (sender: MemoryTransport, signer: MemoryTransport) {
        let a = MemoryTransport(), b = MemoryTransport()
        a.peer = b
        b.peer = a
        return (a, b)
    }

    func start() {
        started = true
        guard let peer, peer.started else { return }
        let both = [self, peer]
        Task { for side in both { side.onOpen?() } }
    }

    func send(_ frame: Data, completion: @escaping @MainActor () -> Void) {
        XCTAssertFalse(busy, "A second frame did not wait for the first one")
        busy = true
        frames.append(frame)
        let delivered = relay(frame)
        Task { [weak peer] in
            for bytes in delivered { peer?.onFrame?(bytes) }
            if let confirmation { try? await Task.sleep(for: confirmation) }
            busy = false
            completion()
        }
    }

    func stop() {
        guard started else { return }
        started = false
        Task { [weak peer] in peer?.onClose?() }
    }
}

/// Software stand-in for the access key on a card.
private struct SoftwareCard: @unchecked Sendable {
    let key: SecKey
    let leaf: Data

    init(_ name: String) throws {
        key = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
                                                   kSecAttrIsPermanent: false] as CFDictionary, nil))
        leaf = Data(name.utf8)
    }

    func sign(_ message: Data) throws -> Data {
        try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil)) as Data
    }

    @MainActor func check(_ message: Data, _ proof: RemoteProof) throws -> String {
        guard proof.leaf == leaf, SecKeyVerifySignature(try XCTUnwrap(SecKeyCopyPublicKey(key)), .rsaSignatureMessagePKCS1v15SHA256,
                                    message as CFData, proof.signature as CFData, nil) else { throw RemoteProblem.untrusted }
        return String(decoding: leaf, as: UTF8.self)
    }
}

@MainActor
final class RemoteSigningTests: XCTestCase {
    private let pdf = Data("%PDF-1.7 Tajny obsah vzorky".utf8)
    private let fileName = "Dôverná zmluva.pdf"

    private func until(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<2_000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        guard condition() else {
            XCTFail("Timed out waiting for \(what)", file: file, line: line)
            throw RemoteProblem.mismatch
        }
    }

    private func ticket(_ links: RemoteLinks) throws -> RemoteTicket {
        try RemoteTicket(RemotePart(links.mail), RemotePart(links.sms))
    }

    private struct Session {
        let sender: RemoteSender, signer: RemoteSigner
        let wires: (sender: MemoryTransport, signer: MemoryTransport)
    }

    private func connect(_ card: SoftwareCard, pdf: Data? = nil, limits: RemoteLimits = .init(),
                         ticket other: RemoteTicket? = nil) throws -> Session {
        let sender = try RemoteSender(name: fileName, pdf: pdf ?? self.pdf, limits: limits, checkAccess: card.check)
        let signer = RemoteSigner(ticket: try other ?? ticket(sender.links), limits: limits)
        let wires = MemoryTransport.pair()
        sender.start(over: wires.sender)
        signer.start(over: wires.signer)
        return Session(sender: sender, signer: signer, wires: wires)
    }

    private func prove(_ card: SoftwareCard, _ session: Session) async throws {
        try await until("challenge") { session.signer.phase == .identify }
        try session.signer.prove(leaf: card.leaf, signature: card.sign(session.signer.accessMessage(leaf: card.leaf)))
        try await until("review") { if case .review = session.sender.phase { true } else { false } }
    }

    // MARK: Invitation

    func testEitherLinkOrderJoinsAndOneLinkAloneDoesNot() throws {
        let links = try RemoteInvitation.issue().links
        let mail = try RemotePart(links.mail), sms = try RemotePart(links.sms)
        XCTAssertTrue(mail.isMail && !sms.isMail)
        XCTAssertEqual(try RemoteTicket(mail, sms).room, try RemoteTicket(sms, mail).room)
        XCTAssertThrowsError(try RemoteTicket(mail, mail))
        XCTAssertThrowsError(try RemoteTicket(sms, sms))
    }

    func testPartsOfDifferentInvitationsNeverJoin() throws {
        let one = try RemoteInvitation.issue().links, two = try RemoteInvitation.issue().links
        XCTAssertThrowsError(try RemoteTicket(RemotePart(one.mail), RemotePart(two.sms)))
        XCTAssertThrowsError(try RemoteTicket(RemotePart(two.mail), RemotePart(one.sms)))
    }

    func testEveryChangedByteAndUnusualSpellingIsRefused() throws {
        let links = try RemoteInvitation.issue().links
        for (link, other) in [(links.mail, links.sms), (links.sms, links.mail)] {
            let slash = try XCTUnwrap(link.absoluteString.lastIndex(of: "/"))
            let prefix = String(link.absoluteString[...slash]), text = String(link.absoluteString.dropFirst(prefix.count))
            let raw = try XCTUnwrap(RemoteBytes.decode(text))
            for index in raw.indices {
                var changed = raw
                changed[index] ^= 1
                let url = try XCTUnwrap(URL(string: prefix + RemoteBytes.encode(changed)))
                XCTAssertThrowsError(try RemoteTicket(RemotePart(url), RemotePart(other)), "byte \(index)")
            }
            for spelling in [prefix + text + "=", prefix + text + "?a=1", prefix + text + "#x", prefix + String(text.dropLast()),
                             prefix.uppercased() + text, prefix.replacingOccurrences(of: "v1", with: "v2") + text] {
                if let url = URL(string: spelling) { XCTAssertThrowsError(try RemotePart(url)) }
            }
        }
    }

    func testExpiredAndPremature() throws {
        let now = Date()
        let links = try RemoteInvitation.issue(now: now).links
        XCTAssertNoThrow(try RemotePart(links.mail, now: now.addingTimeInterval(-60)))
        for time in [-600.0, 900, 5_000] {
            XCTAssertThrowsError(try RemotePart(links.mail, now: now.addingTimeInterval(time)))
        }
        let mail = try RemotePart(links.mail), sms = try RemotePart(links.sms)
        XCTAssertThrowsError(try RemoteTicket(mail, sms, now: now.addingTimeInterval(901)))
    }

    func testSecretsAreRedacted() throws {
        let invitation = try RemoteInvitation.issue()
        let ticket = try ticket(invitation.links)
        let person = RemotePerson(name: "Jana Vzorová", certificate: Data([1]))
        for value: Any in [invitation, invitation.links, ticket, person, RemoteSender.Phase.review(person)] {
            var dumped = ""
            dump(value, to: &dumped)
            XCTAssertFalse((dumped + String(reflecting: value)).contains("Jana"))
            XCTAssertFalse((dumped + String(reflecting: value)).contains("chevron7://"))
        }
    }

    // MARK: Session

    func testEveryFrameWaitsForTheConfirmationOfTheOneBefore() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let session = try connect(card)
        session.wires.sender.confirmation = .milliseconds(20)
        session.wires.signer.confirmation = .milliseconds(20)
        session.sender.onReturn = { _, _ in session.sender.acknowledgeSave() }
        session.signer.onDocument = { _, bytes in session.signer.returnSigned(bytes) }
        try await prove(card, session)
        session.sender.release()
        try await until("receipt") { session.signer.phase == .saved && session.sender.phase == .saved }
    }

    func testClosingBeforeTheReceiptIsConfirmedKeepsTheSavedResult() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let session = try connect(card)
        session.signer.onDocument = { _, bytes in session.signer.returnSigned(bytes) }
        try await prove(card, session)
        session.sender.release()
        try await until("return") { session.sender.phase == .checkingReturn }
        session.wires.sender.confirmation = .seconds(60)
        session.sender.acknowledgeSave()
        XCTAssertEqual(session.sender.phase, .confirming)
        try await until("receipt") { session.signer.phase == .saved && session.sender.phase == .saved }
    }

    func testWholeExchangeReleasesOnlyAfterTheSenderAgrees() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let session = try connect(card)
        var opened: [(String, Data)] = [], results: [Data] = []
        session.signer.onDocument = { opened.append(($0, $1)) }
        session.sender.onReturn = { signed, person in
            XCTAssertEqual(person.name, "Jana Vzorová")
            results.append(signed)
        }
        try await prove(card, session)
        XCTAssertFalse(session.sender.released)
        let before = session.wires.sender.frames.reduce(0) { $0 + $1.count }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(session.wires.sender.frames.reduce(0) { $0 + $1.count }, before)

        session.sender.release()
        XCTAssertTrue(session.sender.released)
        try await until("document") { session.signer.phase == .reviewing }
        XCTAssertEqual(opened.map(\.0), [fileName])
        XCTAssertEqual(opened.map(\.1), [pdf])

        session.signer.returnSigned(pdf + Data("podpis".utf8))
        session.signer.returnSigned(pdf + Data("druhy podpis".utf8))
        try await until("return") { session.sender.phase == .checkingReturn }
        XCTAssertEqual(results, [pdf + Data("podpis".utf8)])
        XCTAssertEqual(session.signer.phase, .delivering)
        session.sender.acknowledgeSave()
        try await until("receipt") { session.signer.phase == .saved && session.sender.phase == .saved }

        // The relay carried neither the name of the file, its text nor the recipient.
        for frame in session.wires.sender.frames + session.wires.signer.frames {
            for secret in [Data("zmluva".utf8), Data("obsah".utf8), Data("Jana".utf8)] { XCTAssertNil(frame.range(of: secret)) }
        }
    }

    func testLargeDocumentTravelsInBoundedFramesBothWays() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let large = RemoteBytes.random(32) + Data(count: 5 * 1_048_576 + 7)
        let session = try connect(card, pdf: large)
        var opened = Data(), result = Data()
        session.signer.onDocument = { opened = $1 }
        session.sender.onReturn = { signed, _ in result = signed }
        try await prove(card, session)
        session.sender.release()
        try await until("document") { session.signer.phase == .reviewing }
        session.signer.returnSigned(large + large)
        try await until("return") { session.sender.phase == .checkingReturn }
        XCTAssertTrue(opened == large && result == large + large)
        let frames = session.wires.sender.frames + session.wires.signer.frames
        XCTAssertLessThanOrEqual(frames.map(\.count).max() ?? 0, RemoteChannel.maxFrame)
    }

    func testRefusalKeepsTheDocumentEvenAfterALateTap() async throws {
        let card = try SoftwareCard("Iná Osoba")
        let session = try connect(card)
        session.signer.onDocument = { _, _ in XCTFail("Released a refused document") }
        try await prove(card, session)
        session.sender.refuse()
        session.sender.release()
        try await until("refusal") { session.signer.phase == .failed(.declined) }
        XCTAssertEqual(session.sender.phase, .failed(.cancelled))
        XCTAssertFalse(session.sender.released)
    }

    func testRecipientMayDeclineBeforeAndAfterReading() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let early = try connect(card)
        try await until("challenge") { early.signer.phase == .identify }
        early.signer.decline()
        try await until("early refusal") { early.sender.phase == .failed(.declined) }
        XCTAssertFalse(early.sender.released)

        let late = try connect(card)
        try await prove(card, late)
        late.sender.release()
        try await until("document") { late.signer.phase == .reviewing }
        late.signer.decline()
        late.signer.returnSigned(pdf)
        try await until("late refusal") { late.sender.phase == .failed(.declined) }
        XCTAssertTrue(late.sender.released)
        XCTAssertFalse(late.signer.returned)
    }

    func testWrongKeyAndProofFromAnotherSessionNeverReachReview() async throws {
        let card = try SoftwareCard("Jana Vzorová"), thief = try SoftwareCard("Jana Vzorová")
        let first = try connect(card)
        try await until("challenge") { first.signer.phase == .identify }
        try first.signer.prove(leaf: card.leaf, signature: thief.sign(first.signer.accessMessage(leaf: card.leaf)))
        try await until("wrong key") { first.sender.phase == .failed(.access) }

        let old = try connect(card), new = try connect(card)
        try await until("challenges") { old.signer.phase == .identify && new.signer.phase == .identify }
        let replay = try card.sign(old.signer.accessMessage(leaf: card.leaf))
        try new.signer.prove(leaf: card.leaf, signature: replay)
        try await until("replay") { new.sender.phase == .failed(.access) }
        XCTAssertFalse(first.sender.released || new.sender.released)
    }

    func testForeignInvitationIsRefusedBeforeAnyChallenge() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let session = try connect(card, ticket: ticket(RemoteInvitation.issue().links))
        try await until("refusal") {
            if case .failed = session.sender.phase, case .failed = session.signer.phase { true } else { false }
        }
        XCTAssertNotEqual(session.signer.phase, .identify)
    }

    func testRelayCannotChangeRepeatOrDropFrames() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let attacks: [(name: String, change: (Data) -> [Data], opens: Int)] = [
            ("changed", { var bytes = $0; bytes[bytes.count - 1] ^= 1; return [bytes] }, 0),
            ("longer", { [$0 + Data([0])] }, 0),
            ("empty", { _ in [Data()] }, 0),
            // The first copy is genuine. The second one ends the session.
            ("repeated", { [$0, $0] }, 1),
        ]
        for attack in attacks {
            let session = try connect(card)
            var opened = 0
            session.signer.onDocument = { _, _ in opened += 1 }
            try await prove(card, session)
            session.wires.sender.relay = attack.change
            session.sender.release()
            try await until(attack.name) { session.signer.phase == .failed(.untrusted) }
            try await until("sender end") { if case .failed = session.sender.phase { true } else { false } }
            XCTAssertEqual(opened, attack.opens, attack.name)
        }
        // A dropped frame leaves a gap that the next one cannot cross.
        let session = try connect(card, pdf: Data(count: 200_000))
        try await prove(card, session)
        var dropped = false
        session.wires.sender.relay = { frame in
            defer { dropped = true }
            return dropped ? [frame] : []
        }
        session.sender.release()
        try await until("dropped") { session.signer.phase == .failed(.untrusted) }
    }

    func testLostConnectionAfterReleaseWarnsAgainstASecondSignature() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let session = try connect(card)
        try await prove(card, session)
        session.sender.release()
        try await until("document") { session.signer.phase == .reviewing }
        session.signer.cancel()
        try await until("loss") { session.sender.phase == .failed(.disconnected) }
        XCTAssertTrue(RemoteFailure.disconnected.message(released: session.sender.released).contains("Podpis neopakujte"))
        XCTAssertFalse(RemoteFailure.disconnected.message(released: false).contains("Podpis neopakujte"))
    }

    func testARefusalReachesTheSenderAfterTheAppLetsGoOfTheSigner() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let sender = try RemoteSender(name: fileName, pdf: pdf, checkAccess: card.check), wires = MemoryTransport.pair()
        var signer: RemoteSigner? = RemoteSigner(ticket: try ticket(sender.links))
        var reported = false
        signer?.onFailure = { _ in reported = true }
        sender.start(over: wires.sender)
        signer?.start(over: wires.signer)
        try await until("challenge") { signer?.phase == .identify }
        signer?.decline()
        signer = nil
        try await until("refusal") { sender.phase == .failed(.declined) }
        XCTAssertFalse(reported)
    }

    func testTheSignerReportsALostSessionOnce() async throws {
        let session = try connect(SoftwareCard("Jana Vzorová"))
        var reasons: [RemoteFailure] = []
        session.signer.onFailure = { reasons.append($0) }
        try await until("challenge") { session.signer.phase == .identify }
        session.sender.cancel()
        try await until("loss") { session.signer.phase == .failed(.disconnected) }
        session.signer.cancel()
        XCTAssertEqual(reasons, [.disconnected])
    }

    // MARK: Received links

    func testInboxPairsLinksInEitherOrderAndIgnoresRepeats() throws {
        let links = try RemoteInvitation.issue().links
        for order in [[links.mail, links.sms], [links.sms, links.mail]] {
            var inbox = RemoteInbox()
            try inbox.add(order[0])
            try inbox.add(order[0])
            XCTAssertNil(inbox.ticket)
            XCTAssertEqual(inbox.part?.isMail, order[0] == links.mail)
            XCTAssertEqual(inbox.expires, links.expires)
            try inbox.add(order[1])
            XCTAssertNotNil(inbox.ticket)
            XCTAssertNil(inbox.part)
            try inbox.add(order[0])
            XCTAssertNotNil(inbox.ticket, "the same invitation opened again")
        }
    }

    func testInboxKeepsTheNewestInvitation() throws {
        let old = try RemoteInvitation.issue().links, new = try RemoteInvitation.issue().links
        var inbox = RemoteInbox()
        try inbox.add(old.sms)
        XCTAssertThrowsError(try inbox.add(new.mail)) { XCTAssertEqual($0 as? RemoteInbox.Problem, .otherInvitation) }
        try inbox.add(new.sms)
        let id = try XCTUnwrap(inbox.ticket).id
        XCTAssertEqual(id, try ticket(new).id)
        try inbox.add(old.mail)
        XCTAssertNil(inbox.ticket)
    }

    func testInboxDropsAnExpiredHalfAndRefusesOtherAddresses() throws {
        let now = Date(), old = try RemoteInvitation.issue(now: now).links, later = now.addingTimeInterval(1000)
        let new = try RemoteInvitation.issue(now: later).links
        var inbox = RemoteInbox()
        try inbox.add(old.mail, now: now)
        XCTAssertThrowsError(try inbox.add(old.sms, now: later)) { XCTAssertEqual($0 as? RemoteInbox.Problem, .expired) }
        try inbox.add(new.sms, now: later)
        XCTAssertEqual(inbox.part?.isMail, false)
        let other = try XCTUnwrap(URL(string: "chevron7://invite/v1/mail/abc"))
        XCTAssertThrowsError(try inbox.add(other, now: later)) { XCTAssertEqual($0 as? RemoteInbox.Problem, .unreadable) }
        try inbox.add(new.mail, now: later)
        XCTAssertNotNil(inbox.ticket)
        XCTAssertFalse("\(inbox)".contains("invite"))
    }

    func testDeadlineEndsAnUndecidedReviewWithoutRelease() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        var limits = RemoteLimits()
        limits.decision = .milliseconds(80)
        let session = try connect(card, limits: limits)
        try await prove(card, session)
        try await until("deadline") { session.sender.phase == .failed(.expired) }
        session.sender.release()
        XCTAssertFalse(session.sender.released)
    }

    func testCancelDuringTheCardCheckIgnoresItsLateResult() async throws {
        let card = try SoftwareCard("Jana Vzorová")
        let sender = try RemoteSender(name: fileName, pdf: pdf) { message, proof in
            try? await Task.sleep(for: .milliseconds(100))
            return try card.check(message, proof)
        }
        let signer = RemoteSigner(ticket: try ticket(sender.links)), wires = MemoryTransport.pair()
        sender.start(over: wires.sender)
        signer.start(over: wires.signer)
        try await until("challenge") { signer.phase == .identify }
        try signer.prove(leaf: card.leaf, signature: card.sign(signer.accessMessage(leaf: card.leaf)))
        XCTAssertThrowsError(try signer.prove(leaf: card.leaf, signature: Data(count: 256)))
        try await until("check") { sender.phase == .checkingAccess }
        sender.cancel()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(sender.phase, .failed(.cancelled))
    }
}

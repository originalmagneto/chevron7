// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import XCTest
@testable import Chevron7Kit

/// Stands in for the Rust library. A C function cannot capture, so its state is global.
private final class FakeLink: @unchecked Sendable {
    static let shared = FakeLink()
    private let lock = NSLock()
    private var event: RemoteLinkLibrary.Event?
    private var context: UnsafeMutableRawPointer?
    private var log: [String] = []
    private var refusing = false

    var calls: [String] { lock.withLock { log } }

    func reset(refusing: Bool = false) {
        lock.withLock { (event, context, log, self.refusing) = (nil, nil, [], refusing) }
    }

    /// Like the library: from its own thread, one event at a time.
    func emit(_ number: Int32, _ bytes: Data = Data(), reason: Int = 0) {
        let (event, context) = lock.withLock { (self.event, UInt(bitPattern: self.context)) }
        Thread.detachNewThread {
            bytes.withUnsafeBytes {
                event?(UnsafeMutableRawPointer(bitPattern: context), number, $0.bindMemory(to: UInt8.self).baseAddress,
                       number == 4 ? reason : $0.count)
            }
            self.lock.withLock { self.log.append("delivered \(number)") }
        }
    }

    static let library = RemoteLinkLibrary(
        start: { listens, own, peer, relay, token, event, context in
            let link = FakeLink.shared
            return link.lock.withLock {
                guard !link.refusing, own != nil, peer != nil, let relay else { return nil }
                link.log.append("start \(listens) \(String(cString: relay)) \(token.map { String(cString: $0) } ?? "-")")
                (link.event, link.context) = (event, context)
                return OpaquePointer(bitPattern: 1)
            }
        },
        send: { _, _, count in
            FakeLink.shared.lock.withLock { FakeLink.shared.log.append("send \(count)") }
            return count > 100 ? -1 : 0
        },
        stop: { _ in FakeLink.shared.lock.withLock { FakeLink.shared.log.append("stop") } })
}

@MainActor
final class IrohTransportTests: XCTestCase {
    private func until(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<1_000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(condition(), line: line)
    }

    private func transport(refusing: Bool = false,
                           relay: RemoteRelay = RemoteRelay(url: "https://relay.example")) throws -> IrohTransport {
        FakeLink.shared.reset(refusing: refusing)
        return IrohTransport(try RemoteEndpoint(.sender, room: Data(repeating: 1, count: 16)),
                             relay: relay, library: FakeLink.library)
    }

    func testFramesAndCompletionsReachTheMainActorInOrder() async throws {
        let transport = try transport()
        var seen: [String] = []
        transport.onOpen = { seen.append("open") }
        transport.onFrame = { seen.append(String(decoding: $0, as: UTF8.self)) }
        transport.onClose = { seen.append("close") }
        transport.start()
        transport.start()
        XCTAssertEqual(FakeLink.shared.calls, ["start 1 https://relay.example -"])
        for (number, text) in [(1, ""), (2, "a"), (2, "b")] {
            let count = seen.count
            FakeLink.shared.emit(Int32(number), Data(text.utf8))
            try await until { seen.count == count + 1 }
        }
        transport.send(Data("frame".utf8)) { seen.append("sent") }
        XCTAssertEqual(seen, ["open", "a", "b"])
        FakeLink.shared.emit(3)
        try await until { seen.last == "sent" }
        FakeLink.shared.emit(4, reason: 10)
        try await until { seen.last == "close" }
        XCTAssertEqual(transport.closeReason, 10)
        XCTAssertEqual(FakeLink.shared.calls.filter { $0 == "stop" }.count, 1)
        transport.stop()
        transport.start()
        XCTAssertEqual(FakeLink.shared.calls.filter { $0 == "stop" }.count, 1)
        XCTAssertEqual(FakeLink.shared.calls.filter { $0.hasPrefix("start") }.count, 1)
    }

    func testNothingArrivesAfterStopOrAfterTheOwnerIsGone() async throws {
        var transport: IrohTransport? = try transport()
        var seen = 0
        transport?.onFrame = { _ in seen += 1 }
        transport?.onClose = { seen += 1 }
        transport?.start()
        transport?.stop()
        FakeLink.shared.emit(2, Data("late".utf8))
        try await until { FakeLink.shared.calls.contains("delivered 2") }
        weak let gone = transport
        transport = nil
        XCTAssertNil(gone)
        FakeLink.shared.emit(4)
        try await until { FakeLink.shared.calls.contains("delivered 4") }
        XCTAssertEqual(seen, 0)

        transport = try self.transport()
        transport?.start()
        transport = nil
        XCTAssertEqual(FakeLink.shared.calls.last, "stop")
        FakeLink.shared.emit(4)
        try await until { FakeLink.shared.calls.contains("delivered 4") }
    }

    func testRefusedStartAndRefusedFrameCloseTheTransportOnce() async throws {
        var closed = 0
        let refused = try transport(refusing: true)
        refused.onClose = { closed += 1 }
        refused.start()
        XCTAssertEqual(closed, 0)
        try await until { closed == 1 }
        XCTAssertEqual(FakeLink.shared.calls, [])

        let busy = try transport()
        busy.onClose = { closed += 1 }
        busy.start()
        busy.send(Data(count: 101)) { XCTFail("A refused frame was reported as sent") }
        XCTAssertEqual(closed, 2)
        XCTAssertEqual(FakeLink.shared.calls.last, "stop")
        FakeLink.shared.emit(4)
        try await until { FakeLink.shared.calls.contains("delivered 4") }
        XCTAssertEqual(closed, 2)
    }

    func testBothSidesDeriveMatchingKeysThatNoSingleLinkReveals() throws {
        let sender = try RemoteSender(name: "a.pdf", pdf: Data("%PDF-1.7".utf8)) { _, _ in "" }
        let links = sender.links
        let ticket = try RemoteTicket(RemotePart(links.mail), RemotePart(links.sms))
        let mac = try sender.endpoint(), phone = try RemoteSigner(ticket: ticket).endpoint()
        func identity(_ secret: Data) throws -> Data {
            try Curve25519.Signing.PrivateKey(rawRepresentation: secret).publicKey.rawRepresentation
        }
        XCTAssertTrue(mac.listens)
        XCTAssertFalse(phone.listens)
        XCTAssertEqual(try identity(mac.secret), phone.peer)
        XCTAssertEqual(try identity(phone.secret), mac.peer)
        // Never the keys that authenticate the two sides inside the encrypted channel.
        XCTAssertNotEqual(phone.peer, ticket.senderPublicKey)
        XCTAssertNotEqual(mac.peer, ticket.signerKey.publicKey.rawRepresentation)
        for link in [links.mail, links.sms] {
            let raw = try XCTUnwrap(RemoteBytes.decode(link.lastPathComponent))
            for secret in [mac.secret, phone.secret, mac.peer, phone.peer, ticket.room] { XCTAssertNil(raw.range(of: secret)) }
        }
        let other = try RemoteSender(name: "a.pdf", pdf: Data("%PDF-1.7".utf8)) { _, _ in "" }.endpoint()
        XCTAssertNotEqual(other.peer, mac.peer)
        XCTAssertEqual(mac.relayNames, phone.relayNames)
        XCTAssertEqual(mac.relayNames, [phone.peer, mac.peer].map { $0.map { String(format: "%02x", $0) }.joined() })
        XCTAssertFalse("\(mac)".contains("secret"))
        XCTAssertNil(RemoteLinkLibrary(contentsOf: URL(fileURLWithPath: "/nonexistent.dylib")))
    }

    func testABuildCarriesItsOwnRelayAndNeverFallsBackFromABrokenOne() throws {
        let token = String(repeating: "a1", count: 32), url = "https://podpis.example.sk"
        func relay(_ entry: Any) -> RemoteRelay? { RemoteRelay(info: ["Chevron7RemoteRelay": entry]) }
        XCTAssertEqual(RemoteRelay(info: [:]), .development)
        XCTAssertTrue(RemoteRelay.development.serverName.contains("n0"))
        let own = try XCTUnwrap(relay(["url": url, "token": token]))
        XCTAssertEqual(own, RemoteRelay(url: url, token: token))
        XCTAssertEqual(own.serverName, "server podpis.example.sk")
        var dumped = ""
        dump(own, to: &dumped)
        XCTAssertFalse("\(own) \(String(reflecting: own)) \(dumped)".contains(token))
        let transport = try transport(relay: own)
        transport.start()
        XCTAssertEqual(FakeLink.shared.calls, ["start 1 \(url) \(token)"])
        for broken in ["http://podpis.example.sk", "https://podpis.example.sk/", "https://podpis.example.sk.",
                       "https://a:b@podpis.example.sk", "https://podpis.example.sk?token=1", "https://", ""] {
            XCTAssertNil(relay(["url": broken, "token": token]), broken)
        }
        for broken in ["", "short", token + " ", String(repeating: "a", count: 257)] {
            XCTAssertNil(relay(["url": url, "token": broken]), broken)
        }
        let paid = try XCTUnwrap(relay(["url": url, "access": "https://pristup.example.sk"]))
        XCTAssertEqual(paid, RemoteRelay(url: url, access: "https://pristup.example.sk"))
        let open = try self.transport(relay: paid)
        open.start()
        XCTAssertEqual(FakeLink.shared.calls, ["start 1 \(url) -"])
        for broken in ["http://pristup.example.sk", "https://pristup.example.sk/v1", "https://pristup.example.sk.", ""] {
            XCTAssertNil(relay(["url": url, "access": broken]), broken)
        }
        XCTAssertNil(relay(["url": url, "access": "https://pristup.example.sk", "token": token]))
        XCTAssertNil(relay(["access": "https://pristup.example.sk", "token": token]))
        XCTAssertNil(relay(["url": url]))
        XCTAssertNil(relay(url))
    }
}

// SPDX-License-Identifier: EUPL-1.2
import Chevron7TestSupport
import XCTest
@testable import Chevron7App
@testable import Chevron7Kit

private final class MemoryAccessKey: RemoteAccessKeyStoring {
    var key: String?
    var fails = false
    init(_ key: String? = nil) { self.key = key }
    func load() throws -> String? { if fails { throw URLError(.unknown) } else { key } }
    func save(_ key: String) throws { if fails { throw URLError(.unknown) } else { self.key = key } }
}

/// Answers in order. Never touches the network.
private actor Service {
    enum Step { case answer(Int, String), lost }
    private var steps: [Step]
    private(set) var requests: [URLRequest] = []
    init(_ steps: [Step]) { self.steps = steps }

    func receive(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard !steps.isEmpty, case .answer(let status, let body) = steps.removeFirst() else { throw URLError(.timedOut) }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class RemoteAccessTests: XCTestCase {
    private static let key = "c7_" + String(repeating: "aB3-_", count: 8) + "xyz"

    private func access(_ store: MemoryAccessKey, _ service: Service) -> RemoteAccess {
        RemoteAccess(service: URL(string: "https://pristup.example.sk")!, store: store) { try await service.receive($0) }
    }

    private func endpoint() throws -> RemoteEndpoint { try RemoteEndpoint(.sender, room: Data(repeating: 1, count: 16)) }

    private func refusal(_ steps: [Service.Step]) async throws -> String {
        do {
            try await access(MemoryAccessKey(Self.key), Service(steps)).announce(try endpoint())
        } catch { return error.localizedDescription }
        XCTFail("announced")
        return ""
    }

    func testAnnouncesOnlyTheKeyAndTwoOneTimeNames() async throws {
        let service = Service([.answer(200, #"{"result":"ok"}"#)]), endpoint = try endpoint()
        try await access(MemoryAccessKey(Self.key), service).announce(endpoint)
        let requests = await service.requests, request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.url?.absoluteString, "https://pristup.example.sk/v1/invitations")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.key)")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: [String]]
        XCTAssertEqual(body, ["keys": endpoint.relayNames])
    }

    func testALostAnswerIsAskedForOnceMore() async throws {
        let service = Service([.lost, .answer(200, #"{"result":"ok"}"#)])
        try await access(MemoryAccessKey(Self.key), service).announce(try endpoint())
        let requests = await service.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.httpBody, requests.last?.httpBody)
        let text = try await refusal([.lost, .lost, .answer(200, #"{"result":"ok"}"#)])
        XCTAssertTrue(text.contains("neodpovedá"), text)
    }

    func testEveryRefusalSaysWhatToDo() async throws {
        for (status, result, expected) in [
            (401, "unknown", "nepozná"), (402, "expired", "nie je aktívny"), (429, "limit", "vyčerpala"),
            (429, "busy", "naraz"), (503, "unavailable", "neodpovedá"), (200, "maybe", "neodpovedá"), (302, "ok", "neodpovedá")
        ] {
            let text = try await refusal([.answer(status, "{\"result\":\"\(result)\"}")])
            XCTAssertTrue(text.contains(expected), "\(status) \(result): \(text)")
            XCTAssertFalse(text.contains(Self.key))
        }
        let page = try await refusal([.answer(200, "<html>ok</html>")])
        XCTAssertTrue(page.contains("neodpovedá"), page)
    }

    func testTheKeyIsCheckedSavedAndLoaded() async throws {
        let store = MemoryAccessKey(), service = Service([]), access = access(store, service)
        access.load()
        XCTAssertFalse(access.hasKey)
        do {
            try await access.announce(try endpoint())
            XCTFail("announced without a key")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Zadajte")) }
        let requests = await service.requests
        XCTAssertTrue(requests.isEmpty)
        for broken in ["", "heslo", String(Self.key.dropLast()), Self.key + "x", Self.key.replacingOccurrences(of: "-", with: " ")] {
            XCTAssertFalse(access.save(broken), broken)
        }
        XCTAssertNil(store.key)
        XCTAssertNotNil(access.problem)
        XCTAssertTrue(access.save("  \(Self.key)\n"))
        XCTAssertEqual(store.key, Self.key)
        XCTAssertTrue(access.hasKey)
        XCTAssertNil(access.problem)
        store.fails = true
        XCTAssertFalse(access.save(Self.key))
        XCTAssertFalse("\(access)".contains(Self.key))
        let locked = self.access(store, service)
        locked.load()
        XCTAssertFalse(locked.hasKey)
        XCTAssertNotNil(locked.problem)
    }

    /// Opt in through `RemoteLink/access/check.py swift`: the real service, relay and library on this Mac.
    func testAnAnnouncedInvitationConnectsThroughTheRealRelay() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let service = environment["C7_ACCESS_SERVICE"].flatMap(URL.init(string:)), let relay = environment["C7_ACCESS_RELAY"],
              let key = environment["C7_ACCESS_KEY"], let library = environment["C7_ACCESS_LIBRARY"] else {
            throw XCTSkip("Run RemoteLink/access/check.py swift.")
        }
        let link = try XCTUnwrap(RemoteLinkLibrary(contentsOf: URL(fileURLWithPath: library)))
        let access = RemoteAccess(service: service, store: MemoryAccessKey(key))
        for announced in [false, true] {
            let sender = try RemoteSender(name: "Vzorka.pdf", pdf: Data("%PDF-1.7".utf8)) { _, _ in "Synthetic" }
            let signer = RemoteSigner(ticket: try RemoteTicket(RemotePart(sender.links.mail), RemotePart(sender.links.sms)))
            let mac = try sender.endpoint()
            if announced { try await access.announce(mac) }
            let ends = [IrohTransport(mac, relay: RemoteRelay(url: relay), library: link),
                        IrohTransport(try signer.endpoint(), relay: RemoteRelay(url: relay), library: link)]
            sender.start(over: ends[0])
            signer.start(over: ends[1])
            for _ in 0..<400 where signer.phase != .identify && ends[1].closeReason == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            if announced {
                XCTAssertEqual(signer.phase, .identify)
            } else {
                XCTAssertEqual(ends[1].closeReason, 5, "The relay refuses an invitation nobody announced")
            }
            sender.cancel()
            signer.cancel()
        }
        let stranger = RemoteAccess(service: service, store: MemoryAccessKey(Self.key))
        do {
            try await stranger.announce(try endpoint())
            XCTFail("an unknown office was admitted")
        } catch { XCTAssertTrue(error.localizedDescription.contains("nepozná"), error.localizedDescription) }
    }
}

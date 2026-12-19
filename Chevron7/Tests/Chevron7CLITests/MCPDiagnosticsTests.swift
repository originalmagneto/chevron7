import XCTest
import MCP
import Chevron7Integration
@testable import chevron7

final class MCPDiagnosticsTests: XCTestCase, @unchecked Sendable {
    func testCardUsesBundleVersionWithoutInjectingMarkup() {
        XCTAssertTrue(AssistantCard.page(version: "1.37.0").contains("version:'1.37.0'"))
        XCTAssertTrue(AssistantCard.page(version: "2.0.4").contains("version:'2.0.4'"))
        XCTAssertTrue(AssistantCard.page(version: "</script>").contains("version:'development'"))
    }

    private func snapshot(_ caps: MCP.Client.Capabilities?) async -> JSONValue {
        let session = MCPDiagnostics(StdioTransport(), names: ["chevron7_inspect"])
        return await session.snapshot(name: "codex", version: "1.2.3", protocolVersion: "2025-11-25", capabilities: caps)
    }

    func testSupportedAndFiltered() async throws {
        var caps = MCP.Client.Capabilities()
        caps.extensions = [MCPDiagnostics.ui: ["mimeTypes": [.string(AssistantCard.mime), "secret"]],
                           "secret": .string("secret")]
        let report = await snapshot(caps)
        XCTAssertEqual(report["uiExtensionDeclared"], .bool(true))
        XCTAssertEqual(report["htmlMimeTypeDeclared"], .bool(true))
        XCTAssertEqual(report["resourceReadable"], .bool(true))
        XCTAssertEqual(report["resourceReadCount"], .number(0))
        XCTAssertEqual(report["lastResourceReadAt"], .null)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(report), as: UTF8.self).contains("secret"))
    }

    func testNoUI() async {
        let report = await snapshot(.init())
        XCTAssertEqual(report["uiExtensionDeclared"], .bool(false))
        XCTAssertEqual(report["htmlMimeTypeDeclared"], .bool(false))
        XCTAssertEqual(report["toolResourceUris"], .null)
    }

    func testUnavailable() async {
        let report = await snapshot(nil)
        for key in ["uiExtensionDeclared", "htmlMimeTypeDeclared", "clientCapabilities"] {
            XCTAssertEqual(report[key], .null)
        }
    }

    func testListingAndReadEventsAreScopedAndBounded() async throws {
        let session = MCPDiagnostics(StdioTransport(), names: ["chevron7_inspect"])
        await session.observeListing(Data(#"{"result":{"tools":[{"name":"chevron7_inspect","_meta":{"ui":{"resourceUri":"ui://chevron7/document-v3.html"}}}]}}"#.utf8))
        for _ in 0..<24 { await session.record("tools/call", tool: "/secret") }
        await session.record("resources/read", cardRead: true)
        let result = await session.snapshot(name: "/secret", version: "secret", protocolVersion: nil, capabilities: nil)
        XCTAssertEqual(result["events"]?.array?.count, 20)
        XCTAssertEqual(result["resourceReadCount"], .number(1))
        XCTAssertNotNil(result["lastResourceReadAt"]?.string)
        XCTAssertEqual(result["toolResourceUris"]?["chevron7_inspect"], .string(AssistantCard.uri))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("secret"))
        let fresh = await snapshot(nil)
        XCTAssertEqual(fresh["resourceReadCount"], .number(0))
    }
}

import Foundation
import MCP
import Chevron7Integration

/// One instance per stdio connection. Never store requests, arguments or client-defined strings.
actor MCPDiagnostics: TransportWrapper {
    nonisolated let wrapped: any Transport
    private let names: Set<String>
    private var events: [JSONValue] = []
    private var metadata: [String: JSONValue]?
    private var reads = 0
    private var lastRead: String?
    static let ui = "io.modelcontextprotocol/ui"

    init(_ wrapped: any Transport, names: Set<String>) {
        self.wrapped = wrapped
        self.names = names
    }

    private struct Listing: Decodable {
        struct Result: Decodable {
            struct Entry: Decodable {
                struct Meta: Decodable {
                    struct UI: Decodable { let resourceUri: String? }
                    let ui: UI?
                }
                let name: String
                let _meta: Meta?
            }
            let tools: [Entry]?
            let protocolVersion: String?
        }
        let result: Result
    }

    func send(_ data: Data, options: TransportSendOptions) async throws {
        try await wrapped.send(data, options: options)
        observeListing(data)
    }

    func observeListing(_ data: Data) {
        guard let list = try? JSONDecoder().decode(Listing.self, from: data) else { return }
        if list.result.protocolVersion != nil { record("initialize") }
        guard let tools = list.result.tools else { return }
        var observed = [String: JSONValue]()
        for entry in tools where names.contains(entry.name) {
            observed[entry.name] = entry._meta?.ui?.resourceUri.map {
                .string($0 == AssistantCard.uri ? $0 : "unexpected")
            } ?? .null
        }
        metadata = observed
    }

    func record(_ method: String, tool: String? = nil, cardRead: Bool = false) {
        guard ["initialize", "tools/list", "tools/call", "resources/list", "resources/read"].contains(method) else { return }
        let time = Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
        let name = tool.flatMap { names.contains($0) ? $0 : nil }
        events.append(.object(["at": .string(time), "method": .string(method),
                               "tool": name.map(JSONValue.string) ?? .null]))
        if events.count > 20 { events.removeFirst() }
        if method == "resources/read", cardRead {
            reads += 1
            lastRead = time
        }
    }

    private static func client(_ name: String?, _ version: String?) -> JSONValue {
        guard let name else { return .null }
        let known = ["codex", "codex-mcp-client", "codex_cli_rs", "codex-app-server", "codex_desktop",
                     "claude-code", "claude-ai", "claude-desktop", "claude", "chatgpt", "independent-smoke"]
        let safeVersion = version.flatMap {
            $0.wholeMatch(of: /[0-9]{1,4}(\.[0-9]{1,6}){0,3}/) == nil ? nil : $0
        }
        return .object(["name": .string(known.contains(name.lowercased()) ? name : "other"),
                        "version": safeVersion.map(JSONValue.string) ?? .null])
    }

    func snapshot(name: String?, version: String?, protocolVersion: String?,
                  capabilities: MCP.Client.Capabilities?) -> JSONValue {
        let extensionValue = capabilities?.extensions?[Self.ui]
        let declared = capabilities.map { _ in extensionValue != nil }
        let mime = declared.map { _ in
            extensionValue?.objectValue?["mimeTypes"]?.arrayValue?.contains(.string(AssistantCard.mime)) == true
        }
        var filtered = [String: JSONValue]()
        if let capabilities {
            if let roots = capabilities.roots {
                filtered["roots"] = .object(["listChanged": .bool(roots.listChanged)])
            }
            if capabilities.sampling != nil { filtered["sampling"] = .object([:]) }
            if capabilities.elicitation != nil { filtered["elicitation"] = .object([:]) }
            if declared == true {
                filtered["extensions"] = .object([Self.ui: .object([
                    "mimeTypes": .array(mime == true ? [.string(AssistantCard.mime)] : [])
                ])])
            }
        }
        let registered = AssistantCard.resources.contains { $0.uri == AssistantCard.uri && $0.mimeType == AssistantCard.mime }
        let readable = AssistantCard.htmlForResource(AssistantCard.uri)?.isEmpty == false
        let expected = names.intersection(["chevron7_pdfa_check", "chevron7_pdfa_convert", "chevron7_inspect",
                                           "chevron7_validate", "chevron7_sign", "chevron7_job_cancel", "chevron7_job_get", "chevron7_job_save"])
        let missing = metadata.map { sent in expected.filter { sent[$0]?.string != AssistantCard.uri }.sorted() }
        var findings: [String] = []
        if !registered || !readable { findings.append("CHECK_RESOURCE_REGISTRATION") }
        if declared == nil { findings.append("CLIENT_CAPABILITIES_UNKNOWN") }
        else if declared == false { findings.append("UI_NOT_DECLARED") }
        else if mime == false { findings.append("HTML_MIME_NOT_DECLARED") }
        if missing == nil { findings.append("TOOLS_LIST_NOT_OBSERVED") }
        else if missing?.isEmpty == false { findings.append("CHECK_TOOL_METADATA") }
        findings.append(reads == 0 ? "NO_READ_OBSERVED_CHECK_CLIENT_OR_CACHE" : "READ_OBSERVED_RENDERING_UNKNOWN")
        return .object([
            "clientInfo": Self.client(name, version),
            "protocolVersion": protocolVersion.map(JSONValue.string) ?? .null,
            "clientCapabilities": capabilities == nil ? .null : .object(filtered),
            "uiExtensionDeclared": declared.map(JSONValue.bool) ?? .null,
            "htmlMimeTypeDeclared": mime.map(JSONValue.bool) ?? .null,
            "resourceUri": .string(AssistantCard.uri), "resourceRegistered": .bool(registered),
            "resourceReadable": .bool(readable), "toolResourceUris": metadata.map(JSONValue.object) ?? .null,
            "resourceReadCount": .number(Double(reads)), "lastResourceReadAt": lastRead.map(JSONValue.string) ?? .null,
            "events": .array(events), "assessment": .array(findings.map(JSONValue.string)),
            "rendered": .null
        ])
    }
}

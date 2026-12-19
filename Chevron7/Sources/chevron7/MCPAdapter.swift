// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import MCP
import Chevron7Integration

struct IntegrationTool: Sendable {
    let name: String
    let method: String
    let description: String
    let fields: [String: String]
    let required: Set<String>
    var readOnly = true

    var tool: Tool {
        var properties: [String: MCP.Value] = [:]
        for (name, type) in fields {
            var property: [String: MCP.Value] = ["type": .string(type)]
            if type == "array" { property["items"] = .object(["type": .string("string")]) }
            if name == "format" { property["enum"] = .array([.string("pades"), .string("asice")]) }
            if name == "level" { property["enum"] = .array([.string("B"), .string("T")]) }
            if name == "limit" { property["minimum"] = .int(1); property["maximum"] = .int(100) }
            properties[name] = .object(property)
        }
        var value = Tool(name: name, description: description, inputSchema: .object([
            "type": .string("object"), "properties": .object(properties),
            "required": .array(required.sorted().map(MCP.Value.string)), "additionalProperties": .bool(false)
        ]), annotations: .init(readOnlyHint: readOnly, destructiveHint: false, idempotentHint: readOnly, openWorldHint: ["validate", "sign", "jobs.get", "jobs.save", "ezzk.lookup"].contains(method)))
        if ["inspect", "validate", "pdfa.check", "pdfa.convert", "sign", "jobs.cancel", "jobs.get", "jobs.save"].contains(method) {
            value.meta = AssistantCard.metadata
        }
        return value
    }

    func validated(_ input: [String: JSONValue]) throws -> [String: JSONValue] {
        guard Set(input.keys).isSubset(of: Set(fields.keys)), required.isSubset(of: Set(input.keys)) else { throw CLIOptions.invalid("Unknown or missing tool arguments.") }
        for (key, value) in input {
            switch fields[key] {
            case "string": guard let text = value.string, !text.isEmpty else { throw CLIOptions.invalid("\(key) must be a nonempty string.") }
            case "integer": guard let number = value.number, number.rounded() == number, (1...100).contains(number) else { throw CLIOptions.invalid("\(key) must be an integer from 1 to 100.") }
            case "array": guard let array = value.array, array.allSatisfy({ $0.string?.isEmpty == false }) else { throw CLIOptions.invalid("\(key) must contain paths as strings.") }
            default: throw CLIOptions.invalid("Unknown field \(key).")
            }
        }
        for key in ["file", "output"] {
            if let value = input[key]?.string, !value.hasPrefix("/") { throw CLIOptions.invalid("\(key) must be an absolute local path.") }
        }
        if let array = input["attachments"]?.array, array.contains(where: { !($0.string ?? "").hasPrefix("/") }) { throw CLIOptions.invalid("Attachment paths must be absolute.") }
        if let format = input["format"]?.string, !["pades", "asice"].contains(format) { throw CLIOptions.invalid("Unsupported format.") }
        if let level = input["level"]?.string, !["B", "T"].contains(level) { throw CLIOptions.invalid("Unsupported level.") }
        return input
    }

    static func available(options: CLIOptions) -> [IntegrationTool] {
        var tools = [
            IntegrationTool(name: "chevron7_pdfa_check", method: "pdfa.check", description: "Skontroluj PDF/A. Check local PDF/A compliance and exact PDF/A-2b match, signatures, attachments, forms and protection. Does not verify signatures.", fields: ["file": "string"], required: ["file"]),
            IntegrationTool(name: "chevron7_status", method: "status", description: "Read Chevron7 readiness, API version, capabilities and session MCP Apps diagnostics. Does not log in to a card.", fields: [:], required: []),
            IntegrationTool(name: "chevron7_inspect", method: "inspect", description: "Inspect a local PDF or ASiC-E signature tree. Structural inspection is not trusted validation.", fields: ["file": "string"], required: ["file"]),
            IntegrationTool(name: "chevron7_validate", method: "validate", description: "Over podpisy, podpisovateľa a časovú pečiatku. Validate signatures of a local PDF or ASiC-E; report unsigned, invalid and indeterminate outcomes explicitly. May fetch trust lists and revocation data.", fields: ["file": "string"], required: ["file"])
        ]
        // The same fixed allowlist drives discovery and dispatch, including direct tool calls.
        if options.readOnly { return tools }
        if options.pluginInbox != nil {
            tools.append(IntegrationTool(name: "chevron7_choose_document", method: "choose",
                description: "Open the macOS picker for the user to select a PDF or ASiC. Copies the selection into ~/Chevron7-MCP unless already there. Returns its absolute working path for inspection, validation or a separate signature request. Never signs. Stop on cancellation.",
                fields: [:], required: [], readOnly: false))
        }
        tools += [
            IntegrationTool(name: "chevron7_pdfa_convert", method: "pdfa.convert", description: "Preveď do PDF/A. Create a new local PDF/A-2b copy and validate with veraPDF. No overwrite, rasterization, signature or guaranteed conversion. Refuses unsafe rewrites. Use output.path as the signing input when requested.", fields: ["file": "string", "output": "string"], required: ["file", "output"], readOnly: false),
            IntegrationTool(name: "chevron7_sign", method: "sign", description: "Podpíš dokument. For a single PDF default to pades and T unless specified otherwise. Request a signature and return a job handle immediately. The person must confirm in Chevron7 and choose card or mobile. Never supply a PIN. Use a stable requestKey to recover an uncertain request without repeating the signature. Poll chevron7_job_get. Output must not exist.", fields: ["file": "string", "output": "string", "format": "string", "level": "string", "attachments": "array", "requestKey": "string"], required: ["file", "output", "format", "level", "requestKey"], readOnly: false),
            IntegrationTool(name: "chevron7_job_get", method: "jobs.get", description: "Read this session's job. On delivery automatically verify the saved signature against the delivered digest. May fetch trust and revocation data. Completed results remain available for 30 minutes. A job ID does not grant access to another session.", fields: ["jobId": "string"], required: ["jobId"]),
            IntegrationTool(name: "chevron7_job_cancel", method: "jobs.cancel", description: "Cancel this session's pending signing job. Cannot revoke an already created signature.", fields: ["jobId": "string"], required: ["jobId"], readOnly: false),
            IntegrationTool(name: "chevron7_job_save", method: "jobs.save", description: "Save retained signed bytes to a new permitted output without signing again. Output must not exist.", fields: ["jobId": "string", "output": "string"], required: ["jobId", "output"], readOnly: false)
        ]
        if options.allowRegister {
            tools += [
                IntegrationTool(name: "chevron7_register_list", method: "register.list", description: "Read minimal conversion register metadata with pagination. Account-wide access, not scoped to the selected matter.", fields: ["limit": "integer", "cursor": "string"], required: []),
                IntegrationTool(name: "chevron7_register_get", method: "register.get", description: "Read one existing register record. Account-wide access; excludes document bytes and full clause XML.", fields: ["recordId": "string"], required: ["recordId"])
            ]
        }
        if options.allowEzzk { tools.append(IntegrationTool(name: "chevron7_ezzk_lookup", method: "ezzk.lookup", description: "Read the EZZK state of an existing record in its saved environment through the read-only public lookup. Account-wide grant. Does not submit, resend, allocate or consume numbers, or update the register.", fields: ["recordId": "string"], required: ["recordId"])) }
        return tools
    }
}

enum MCPAdapter {
    static func confirmedBegin(_ request: IntegrationRequest,
                               execute: @escaping @Sendable (IntegrationRequest, TimeInterval) async throws -> IntegrationResponse,
                               isClosing: @escaping @Sendable () -> Bool = { false }) async throws -> IntegrationResponse {
        let response = try await Task { try await execute(request, 30) }.value
        if Task.isCancelled || isClosing() {
            if let jobId = response.result?["jobId"]?.string {
                var arguments = request.arguments.filter { ["roots", "allowRegister", "allowEzzk"].contains($0.key) }
                arguments["jobId"] = .string(jobId)
                let cancellation = IntegrationRequest(session: request.session, method: "jobs.cancel", arguments: arguments)
                _ = try? await Task { try await execute(cancellation, 5) }.value
            }
            throw CancellationError()
        }
        return response
    }

    static func run(options: CLIOptions, version: String) async throws {
        // Roots are host-selected fixed launch configuration. MCP roots notifications are not authority.
        for path in options.roots where options.pluginInbox == nil {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else { throw CLIOptions.invalid("Every --root must be an existing directory.") }
        }
        let session = UUID().uuidString
        let client = IntegrationClient()
        let available = IntegrationTool.available(options: options)
        let sessionOpened = CancellationFlag()
        let admissions = MCPSigningAdmissions()
        let server = Server(name: "chevron7", version: version, capabilities: .init(resources: .init(), tools: .init(listChanged: false)))
        let diagnostics = MCPDiagnostics(StdioTransport(), names: Set(available.map(\.name)))
        let pdf = AssistantPDF()
        let verification = OutputVerification()
        await server.setHandler(for: ListResources.self) { _, _ in
            await diagnostics.record("resources/list")
            return .init(resources: AssistantCard.resources)
        }
        await server.setHandler(for: ReadResource.self) { params, _ in
            let html = AssistantCard.htmlForResource(params.uri)
            await diagnostics.record("resources/read", cardRead: html != nil)
            guard let html else { throw MCPError.invalidParams("Unknown resource") }
            return .init(contents: [.text(html, uri: AssistantCard.uri, mimeType: AssistantCard.mime)])
        }
        await server.setHandler(for: ListTools.self) { _, _ in
            await diagnostics.record("tools/list")
            return .init(tools: available.map(\.tool))
        }
        await server.setHandler(for: CallTool.self) { params, context in
            await diagnostics.record("tools/call", tool: params.name)
            let id = UUID().uuidString
            var response: IntegrationResponse
            do {
                guard let tool = available.first(where: { $0.name == params.name }) else { throw CLIOptions.invalid("Unknown or disabled tool.") }
                let input = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(params.arguments ?? [:]))
                let arguments = try tool.validated(input)
                if ["pdfa.check", "pdfa.convert"].contains(tool.method), let file = arguments["file"]?.string {
                    try options.pluginInbox?.check()
                    response = IntegrationResponse(requestId: id, result: try await pdf.run(file: file, output: arguments["output"]?.string, roots: options.roots))
                } else if tool.method == "choose", let inbox = options.pluginInbox {
                    let selection = try await PluginDocumentPicker.choose()
                    response = IntegrationResponse(requestId: id, result: try inbox.importSelection(selection))
                } else {
                    if ["inspect", "validate", "sign", "jobs.save"].contains(tool.method) {
                        try options.pluginInbox?.check()
                    }
                    let request = IntegrationRequest(requestId: id, session: session, method: tool.method, arguments: options.scoped(arguments))
                    if tool.method == "sign" {
                        try admissions.enter()
                        defer { admissions.leave() }
                        sessionOpened.set()
                        // Preserve the begin reply if MCP cancels while XPC admits the job. Only that
                        // handle may be cancelled; closing the session would affect unrelated jobs.
                        response = try await confirmedBegin(request, execute: { try await client.execute($0, timeout: $1) }, isClosing: { admissions.isClosing })
                    } else {
                        let answer = try await client.execute(request)
                        sessionOpened.set()
                        if ["jobs.get", "jobs.save"].contains(tool.method) {
                            response = await verification.checked(answer) { path in
                                try options.pluginInbox?.check()
                                return try await client.execute(IntegrationRequest(session: session, method: "validate",
                                    arguments: options.scoped(["file": .string(path)])))
                            }
                        } else {
                            response = answer
                        }
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch let error as IntegrationError {
                if Task.isCancelled { throw CancellationError() }
                response = IntegrationResponse(requestId: id, error: error)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                response = IntegrationResponse(requestId: id, error: IntegrationError(code: "INVALID_ARGUMENTS", message: "The request could not be processed."))
            }
            if params.name == "chevron7_status" {
                var fields = response.result?.object ?? [:]
                fields["mcpDiagnostics"] = await diagnostics.snapshot(
                    name: context.clientInfo?.name, version: context.clientInfo?.version,
                    protocolVersion: context.protocolVersion, capabilities: context.clientCapabilities)
                response = IntegrationResponse(apiVersion: response.apiVersion, requestId: response.requestId,
                                               ok: response.ok, result: .object(fields), error: response.error)
            }
            let data = try JSONEncoder().encode(response)
            return try .init(content: [.text(String(decoding: data, as: UTF8.self))], structuredContent: response, isError: !response.ok || ["failed", "cancelled", "outcomeUnknown"].contains(response.result?["state"]?.string ?? ""), meta: ["chevron7/writable": .bool(!options.readOnly)])
        }
        try await server.start(transport: diagnostics)
        let shutdown = SignalMonitor {
            Task { await server.stop() }
        }
        // A transport failure must still drain admitted signing jobs and close XPC.
        let transportError: (any Error)?
        do {
            try await server.waitUntilFinished()
            transportError = nil
        } catch {
            transportError = error
        }
        shutdown.stop()
        await admissions.closeAndWait()
        if sessionOpened.isSet {
            _ = try? await client.execute(IntegrationRequest(session: session, method: "session.close", arguments: options.scoped([:])), timeout: 5)
        }
        if let transportError { throw transportError }
    }
}

/// EOF stops new signing admissions and drains admitted begin replies before session teardown.
final class MCPSigningAdmissions: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = 0
    private var closing = false
    private var waiter: CheckedContinuation<Void, Never>?
    var isClosing: Bool { lock.lock(); defer { lock.unlock() }; return closing }
    func enter() throws {
        lock.lock(); defer { lock.unlock() }
        guard !closing else { throw CancellationError() }
        pending += 1
    }
    func leave() {
        lock.lock()
        pending -= 1
        let ready = pending == 0 ? waiter : nil
        if ready != nil { waiter = nil }
        lock.unlock()
        ready?.resume()
    }
    func closeAndWait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            closing = true
            if pending == 0 { lock.unlock(); continuation.resume() }
            else { waiter = continuation; lock.unlock() }
        }
    }
}

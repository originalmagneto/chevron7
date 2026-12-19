// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Security

enum AssistantClient: String, CaseIterable, Identifiable, Sendable {
    case codex = "Codex"
    case claude = "Claude Code"
    case other = "Iný klient MCP"

    var id: String { rawValue }
    static let sample = "Nechaj ma vybrať PDF a over jeho podpisy. Nič nepodpisuj."
    static let helper = "/Applications/Chevron7.app/Contents/Helpers/chevron7"
    static let catalog = "/Applications/Chevron7.app/Contents/Resources/AssistantPlugins"
    static let manual = URL(string: "https://chevron7.slovensko.app/#mcp")!
    static let source = URL(string: "https://github.com/originalmagneto/chevron7/tree/main/plugins/chevron7")!

    var installArguments: [String] {
        switch self {
        case .codex: ["plugin", "add", "chevron7@chevron7"]
        case .claude: ["plugin", "install", "chevron7@chevron7"]
        case .other: []
        }
    }

    var instructions: String {
        if self == .other {
            return """
            {
              "mcpServers": {
                "chevron7": {
                  "type": "stdio",
                  "command": "\(Self.helper)",
                  "args": ["mcp", "--inbox"]
                }
              }
            }
            """
        }
        let tool = self == .codex ? "codex" : "claude"
        return """
        \(tool) plugin marketplace add originalmagneto/chevron7
        \(tool) \(installArguments.joined(separator: " "))
        """
    }

    /// The CLI is invoked only on explicit approval. Never run shell wrappers or PATH matches.
    func signedTool(home: URL) -> URL? {
        let paths: [String]
        let signer: String
        switch self {
        case .codex:
            let desktopTool = "/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
            paths = ["/Applications" + desktopTool, home.path + "/Applications" + desktopTool,
                     "/Applications/Codex.app/Contents/Resources/codex",
                     home.path + "/Applications/Codex.app/Contents/Resources/codex",
                     "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
            signer = #"identifier "codex" and certificate leaf[subject.OU] = "2DC432GLL2""#
        case .claude:
            paths = [home.path + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            signer = #"identifier "com.anthropic.claude-code" and certificate leaf[subject.OU] = "Q6L2SF6YDW""#
        case .other: return nil
        }
        var rule: SecRequirement?
        let requirement = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and " + signer
        guard SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule else { return nil }
        for path in paths where FileManager.default.isExecutableFile(atPath: path) {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            var code: SecStaticCode?
            if SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
               SecStaticCodeCheckValidity(code, [], rule) == errSecSuccess { return url }
        }
        return nil
    }
}

enum AssistantPluginInstaller {
    enum Failure: Error, Equatable {
        case unavailable, otherCatalog, command
    }

    /// A marketplace name is not an identity. Leave pre-existing GitHub or custom
    /// sources alone and let their owner manage those installations in the client.
    static func hasLocalCatalog(_ data: Data, client: AssistantClient, path: String) throws -> Bool {
        let json = try JSONSerialization.jsonObject(with: data)
        let list: Any? = client == .codex ? (json as? [String: Any])?["marketplaces"] : json
        guard client != .other, let entries = list as? [[String: Any]],
              entries.allSatisfy({ $0["name"] is String }) else { throw Failure.command }
        let matching = entries.filter { $0["name"] as? String == "chevron7" }
        guard let entry = matching.first else { return false }
        guard matching.count == 1 else { throw Failure.otherCatalog }
        if client == .codex {
            guard let source = entry["marketplaceSource"] as? [String: Any],
                  source["sourceType"] as? String == "local", source["source"] as? String == path,
                  entry["root"] as? String == path else { throw Failure.otherCatalog }
        } else {
            guard entry["source"] as? String == "directory", entry["path"] as? String == path,
                  entry["installLocation"] as? String == path else { throw Failure.otherCatalog }
        }
        return true
    }

    static func install(_ client: AssistantClient, catalog: String, run: ([String]) throws -> Data) throws {
        guard client != .other else { throw Failure.unavailable }
        let list = ["plugin", "marketplace", "list", "--json"]
        if try !hasLocalCatalog(run(list), client: client, path: catalog) {
            _ = try run(["plugin", "marketplace", "add", catalog])
            guard try hasLocalCatalog(run(list), client: client, path: catalog) else { throw Failure.command }
        }
        _ = try run(client.installArguments)
    }

    /// Only refresh an existing plugin from the catalog inside the installed application.
    static func update(_ client: AssistantClient, catalog: String, run: ([String]) throws -> Data) throws {
        guard client != .other else { throw Failure.unavailable }
        let list = try run(["plugin", "marketplace", "list", "--json"])
        guard try hasLocalCatalog(list, client: client, path: catalog) else { throw Failure.otherCatalog }
        // Codex refreshes an installed plugin via add. Do not remove it or update the whole marketplace.
        let args = client == .codex ? client.installArguments
            : ["plugin", "update", "chevron7@chevron7", "--scope", "user", "--json"]
        _ = try run(args)
    }

    static func updateLocally(_ client: AssistantClient, target: String) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard isInApplications(), let tool = client.signedTool(home: home),
              AssistantProfile.bundledVersion(for: client) == target else { throw Failure.unavailable }
        let profile = AssistantProfile(home: home, helper: AssistantClient.helper, bundledVersion: target)
        let before = profile.scan(client, toolFound: true)
        guard before.state == .installed, before.outdated, !before.manualAlso else { throw Failure.unavailable }
        try update(client, catalog: AssistantClient.catalog) { try invoke(tool, arguments: $0, home: home) }
        let after = profile.scan(client, toolFound: true)
        guard after.version == target, after.complete else { throw Failure.command }
    }

    static func isInApplications() -> Bool {
        Bundle.main.bundleURL.path == "/Applications/Chevron7.app"
            && FileManager.default.isExecutableFile(atPath: AssistantClient.helper)
            && FileManager.default.fileExists(atPath: AssistantClient.catalog + "/plugins/chevron7/mcp.json")
    }

    static func installLocally(_ client: AssistantClient) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard isInApplications(), let tool = client.signedTool(home: home) else { throw Failure.unavailable }
        try install(client, catalog: AssistantClient.catalog) { try invoke(tool, arguments: $0, home: home) }
    }

    /// Never inherit a document directory, project configuration or API keys.
    /// Marketplace lists stay in memory. Never log client output or show it to the user.
    static func invoke(_ tool: URL, arguments: [String], home: URL) throws -> Data {
        let process = Process()
        process.executableURL = tool
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.arguments = arguments
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                               "CFFIXED_USER_HOME": home.path, "CODEX_HOME": home.appendingPathComponent(".codex").path,
                               "CLAUDE_CONFIG_DIR": home.appendingPathComponent(".claude").path,
                               "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_TELEMETRY": "1",
                               "GIT_TERMINAL_PROMPT": "0"]
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 40, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.command }
        return data
    }
}

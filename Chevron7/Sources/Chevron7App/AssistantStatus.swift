// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Observation

/// Read-only inventory of the default user profile, not a connection test.
struct AssistantStatus: Equatable, Sendable {
    enum State: Equatable { case missing, manual, disabled, unknown, installed }
    var state: State
    var version: String?
    var updateVersion: String?
    var outdated: Bool { updateVersion != nil }
    var canUpdate: Bool { state == .installed && outdated && direct && !manualAlso }
    var mcp = false
    var missingSkills = [String]()
    var direct = false
    var detected = false
    var manualAlso = false

    var complete: Bool { state == .installed && mcp && missingSkills.isEmpty && !manualAlso }
    var needsAttention: Bool {
        detected && (state == .missing || (state == .installed && !complete))
    }

    var reminder: String {
        if state == .missing { return "Chýba plugin Chevron7." }
        if manualAlso { return "Skontrolujte duplicitné pripojenie MCP." }
        if !mcp { return "Skontrolujte pripojenie MCP." }
        return "Chýbajú skilly: " + missingSkills.joined(separator: ", ")
    }

    var description: String {
        switch state {
        case .unknown: return "Stav sa nepodarilo overiť. Skontrolujte pluginy v asistentovi."
        case .disabled: return "Plugin je vypnutý. Zapnúť ho môžete v správe pluginov asistenta."
        case .manual: return "Ručné pripojenie MCP. Skilly z pluginu nie sú aktívne. Pred inštaláciou vypnite ručné pripojenie."
        case .missing: return "V predvolenom profile chýba plugin Chevron7."
        case .installed:
            var parts = [mcp ? "MCP nakonfigurované" : "MCP treba skontrolovať",
                         missingSkills.isEmpty ? "Skilly 4/4" : "Chýbajú skilly: " + missingSkills.joined(separator: ", ")]
            if manualAlso { parts.append("Vypnite duplicitné ručné pripojenie.") }
            if let updateVersion { parts.append("Dostupná verzia " + updateVersion) }
            return parts.joined(separator: " · ")
        }
    }
}

struct AssistantProfile {
    let home: URL
    let helper: String
    let bundledVersion: String?
    static func bundledVersion(for client: AssistantClient) -> String? {
        guard client != .other else { return nil }
        let directory = client == .codex ? ".codex-plugin" : ".claude-plugin"
        let file = URL(fileURLWithPath: AssistantClient.catalog)
            .appendingPathComponent("plugins/chevron7/\(directory)/plugin.json")
        guard let data = try? Data(contentsOf: file),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? Object,
              manifest["name"] as? String == "chevron7" else { return nil }
        return manifest["version"] as? String
    }

    private static let key = "chevron7@chevron7"
    private typealias Object = [String: Any]

    private func read(_ url: URL) throws -> String? {
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalid }
            return text
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private enum Failure: Error { case invalid }

    private func json(_ url: URL) throws -> Object {
        guard let text = try read(url) else { return [:] }
        guard let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else { throw Failure.invalid }
        return value
    }

    func scan(_ client: AssistantClient, toolFound: Bool) -> AssistantStatus {
        guard client != .other else { return AssistantStatus(state: .unknown) }
        let root = home.appendingPathComponent(client == .codex ? ".codex" : ".claude")
        do {
            var result = try client == .codex ? codex(root) : claude(root)
            result.detected = toolFound || result.state != .missing || FileManager.default.fileExists(
                atPath: root.appendingPathComponent(client == .codex ? "config.toml" : "settings.json").path)
            return result
        } catch { return AssistantStatus(state: .unknown) }
    }

    /// Recognize the sections written by Codex. Treat unfamiliar declarations conservatively.
    private func codex(_ root: URL) throws -> AssistantStatus {
        let config = try read(root.appendingPathComponent("config.toml")) ?? ""
        var section = ""
        var enabled: Bool?
        var manual = false
        var declared = false
        for line in config.components(separatedBy: .newlines) {
            let text = line.prefix { $0 != "#" }.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
            if text.hasPrefix("[") && !text.hasSuffix("]") { throw Failure.invalid }
            if text.hasPrefix("[") {
                section = text
                if section == "[mcp_servers.chevron7]" { manual = true }
            }
            if text.contains(Self.key) { declared = true }
            if section == "[plugins.chevron7@chevron7]" {
                if text == "enabled=true" { enabled = true }
                if text == "enabled=false" { enabled = false }
            }
            if section == "[mcp_servers.chevron7]" && text == "enabled=false" { manual = false }
        }
        if enabled != true {
            if manual { return AssistantStatus(state: .manual) }
            if enabled == false { return AssistantStatus(state: .disabled) }
            if declared { throw Failure.invalid }
            return AssistantStatus(state: .missing)
        }
        let cache = root.appendingPathComponent("plugins/cache/chevron7/chevron7")
        guard FileManager.default.fileExists(atPath: cache.path) else { return AssistantStatus(state: manual ? .manual : .missing) }
        let versions = try FileManager.default.contentsOfDirectory(atPath: cache.path)
            .filter { $0.first?.isNumber == true }
        guard let version = versions.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else {
            return AssistantStatus(state: manual ? .manual : .missing)
        }
        return try inspect(cache.appendingPathComponent(version), client: .codex, manual: manual)
    }

    private func claude(_ root: URL) throws -> AssistantStatus {
        let settings = try json(root.appendingPathComponent("settings.json"))
        let enabled = (settings["enabledPlugins"] as? Object)?[Self.key] as? Bool
        let config = try json(home.appendingPathComponent(".claude.json"))
        let manual = (config["mcpServers"] as? Object)?["chevron7"] != nil
        let registry = try json(root.appendingPathComponent("plugins/installed_plugins.json"))
        let entries = (registry["plugins"] as? Object)?[Self.key] as? [Object]
        guard let entry = entries?.first(where: { $0["scope"] as? String == "user" }) else {
            return AssistantStatus(state: manual ? .manual : .missing)
        }
        guard enabled != false else { return AssistantStatus(state: manual ? .manual : .disabled) }
        guard let path = entry["installPath"] as? String,
              path.hasPrefix(root.appendingPathComponent("plugins/cache/chevron7/chevron7").path + "/"),
              !path.contains("/../") else { throw Failure.invalid }
        return try inspect(URL(fileURLWithPath: path), client: .claude, manual: manual)
    }

    private func inspect(_ folder: URL, client: AssistantClient, manual: Bool) throws -> AssistantStatus {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            return AssistantStatus(state: manual ? .manual : .missing)
        }
        let manifest = try json(folder.appendingPathComponent(client == .codex
            ? ".codex-plugin/plugin.json" : ".claude-plugin/plugin.json"))
        guard manifest["name"] as? String == "chevron7", let version = manifest["version"] as? String,
              !version.isEmpty, version.count <= 40, version.allSatisfy({ $0.isNumber || $0 == "." }) else {
            throw Failure.invalid
        }
        let config = try json(folder.appendingPathComponent("mcp.json"))
        let server = (config["mcpServers"] as? Object)?["chevron7"] as? Object
        let mcp = manifest["mcpServers"] as? String == "./mcp.json"
            && server?["command"] as? String == AssistantClient.helper
            && server?["args"] as? [String] == ["mcp", "--inbox"]
            && FileManager.default.isExecutableFile(atPath: helper)
        let skillsDeclared = client == .claude || manifest["skills"] as? String == "./skills/"
        let missing = try ["dokument", "qes", "qts", "pdfa"].filter { name in
            guard skillsDeclared else { return true }
            let file = folder.appendingPathComponent("skills/\(name)/SKILL.md")
            return try read(file)?.components(separatedBy: .newlines).contains("name: " + name) != true
        }
        return AssistantStatus(state: .installed, version: version,
                               updateVersion: bundledVersion.flatMap { version.compare($0, options: .numeric) == .orderedAscending ? $0 : nil },
                               mcp: mcp, missingSkills: missing, manualAlso: manual)
    }
}

@MainActor @Observable
final class AssistantInventory {
    static let shared = AssistantInventory()
    private(set) var states = [AssistantClient: AssistantStatus]()
    private var generation = 0

    var attention: [AssistantClient] {
        AssistantClient.allCases.filter { states[$0]?.needsAttention == true }
    }

    var reminderID: String {
        attention.map { client in
            let status = states[client]
            return client.rawValue + ":" + (status?.reminder ?? "")
        }.joined(separator: "|")
    }

    func refresh() async {
        generation += 1
        let request = generation
        let values = await Task.detached {
            var result = [AssistantClient: AssistantStatus]()
            for client in [AssistantClient.codex, .claude] {
                let profile = AssistantProfile(home: FileManager.default.homeDirectoryForCurrentUser,
                    helper: AssistantClient.helper, bundledVersion: AssistantProfile.bundledVersion(for: client))
                let found = client.signedTool(home: profile.home) != nil
                var state = profile.scan(client, toolFound: found)
                state.direct = found && AssistantPluginInstaller.isInApplications()
                result[client] = state
            }
            return result
        }.value
        if request == generation { states = values }
    }
}

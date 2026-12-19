// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7App

final class AssistantStatusTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var profile: AssistantProfile {
        AssistantProfile(home: home, helper: "/bin/sh", bundledVersion: "1.40.0")
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private func write(_ text: String, _ path: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func plugin(_ tool: String, version: String, skills: [String]) throws -> String {
        let path = ".\(tool)/plugins/cache/chevron7/chevron7/\(version)"
        try write(#"{"name":"chevron7","version":"\#(version)","skills":"./skills/","mcpServers":"./mcp.json"}"#,
                  path + "/.\(tool)-plugin/plugin.json")
        try write(AssistantClient.other.instructions, path + "/mcp.json")
        for skill in skills { try write("---\nname: " + skill + "\n---\n", path + "/skills/" + skill + "/SKILL.md") }
        return path
    }

    func testFreshScanAfterUpgradeKeepsInstalledPluginAndRechecksFiles() throws {
        try write("[plugins.\"chevron7@chevron7\"]\nenabled = true", ".codex/config.toml")
        _ = try plugin("codex", version: "1.9.0", skills: [])
        let path = try plugin("codex", version: "1.39.2", skills: ["qes","qts","dokument","pdfa"])
        let scan = profile.scan(.codex, toolFound: true)
        XCTAssertTrue(scan.complete)
        XCTAssertTrue(scan.outdated)
        XCTAssertFalse(scan.needsAttention)
        XCTAssertEqual(scan.version, "1.39.2")
        try write("{}", path + "/mcp.json")
        XCTAssertTrue(profile.scan(.codex, toolFound: true).needsAttention)
        try write("not JSON", path + "/mcp.json")
        XCTAssertEqual(profile.scan(.codex, toolFound: true).state, .unknown)
    }

    func testClaudeUsesRegisteredVersionAndNotAnUnselectedCache() throws {
        let old = try plugin("claude", version: "1.1.0", skills: ["dokument"])
        _ = try plugin("claude", version: "1.40.0", skills: ["qes","qts","pdfa","dokument"])
        let path = home.appendingPathComponent(old).path
        try write(#"{"plugins":{"chevron7@chevron7":[{"scope":"user","installPath":"\#(path)"}]}}"#,
                  ".claude/plugins/installed_plugins.json")
        try write(#"{"enabledPlugins":{"chevron7@chevron7":true}}"#, ".claude/settings.json")
        let scan = profile.scan(.claude, toolFound: true)
        XCTAssertTrue(scan.mcp)
        XCTAssertTrue(scan.needsAttention)
        XCTAssertEqual(scan.missingSkills, ["qes","qts","pdfa"])
        try write(#"{"enabledPlugins":{"chevron7@chevron7":false}}"#, ".claude/settings.json")
        XCTAssertEqual(profile.scan(.claude, toolFound: true).state, .disabled)
    }

    func testNoReminderForAbsentClientManualSetupOrExplicitDisable() throws {
        XCTAssertFalse(profile.scan(.claude, toolFound: false).needsAttention)
        XCTAssertTrue(profile.scan(.codex, toolFound: true).needsAttention)
        try write("[mcp_servers.chevron7]\ncommand = \"chevron7\"", ".codex/config.toml")
        XCTAssertEqual(profile.scan(.codex, toolFound: true).state, .manual)
        try write("[plugins.'chevron7@chevron7']\nenabled = false", ".codex/config.toml")
        XCTAssertEqual(profile.scan(.codex, toolFound: true).state, .disabled)
        XCTAssertFalse(profile.scan(.codex, toolFound: true).needsAttention)
        try write(AssistantClient.other.instructions, ".claude.json")
        XCTAssertEqual(profile.scan(.claude, toolFound: true).state, .manual)
        try write("{", ".claude/settings.json")
        XCTAssertEqual(profile.scan(.claude, toolFound: true).state, .unknown)
    }
}

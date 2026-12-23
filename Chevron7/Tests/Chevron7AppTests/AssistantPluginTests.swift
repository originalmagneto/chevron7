// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7App

final class AssistantPluginTests: XCTestCase {
    let path = "/Applications/Chevron7.app/Contents/Resources/AssistantPlugins"
    let list = ["plugin", "marketplace", "list", "--json"]

    private func catalog(_ client: AssistantClient, path: String?) -> Data {
        if client == .codex {
            let item = path.map {
                #"{"name":"chevron7","root":"\#($0)","marketplaceSource":{"sourceType":"local","source":"\#($0)"}}"#
            } ?? ""
            return Data(#"{"marketplaces":[\#(item)]}"#.utf8)
        }
        let item = path.map {
            #"{"name":"chevron7","source":"directory","path":"\#($0)","installLocation":"\#($0)"}"#
        } ?? ""
        return Data("[\(item)]".utf8)
    }

    func testUpdateUsesOnlyTheSelectedPluginAndExistingLocalCatalog() throws {
        for client in [AssistantClient.codex, .claude] {
            var commands = [[String]]()
            try AssistantPluginInstaller.update(client, catalog: path) {
                commands.append($0)
                return catalog(client, path: path)
            }
            let update = client == .codex ? ["plugin", "add", "chevron7@chevron7"]
                : ["plugin", "update", "chevron7@chevron7", "--scope", "user", "--json"]
            XCTAssertEqual(commands, [list, update])
            for source in [nil, "/different"] {
                commands.removeAll()
                XCTAssertThrowsError(try AssistantPluginInstaller.update(client, catalog: path) {
                    commands.append($0)
                    return catalog(client, path: source)
                })
                XCTAssertEqual(commands, [list])
            }
        }
    }

    func testUpdateEligibility() {
        var status = AssistantStatus(state: .installed, version: "1.39.2", updateVersion: "1.39.3", direct: true)
        XCTAssertTrue(status.canUpdate)
        status.manualAlso = true
        XCTAssertFalse(status.canUpdate)
        status.manualAlso = false
        status.direct = false
        XCTAssertFalse(status.canUpdate)
        status.direct = true
        status.updateVersion = nil
        XCTAssertFalse(status.canUpdate)
    }

    func testInstallsOnlyAfterConfirmingTheBundledSourceAndReusesIt() throws {
        for client in [AssistantClient.codex, .claude] {
            var commands = [[String]]()
            let add = ["plugin", "marketplace", "add", path]
            let install = ["plugin", client == .codex ? "add" : "install", "chevron7@chevron7"]
            for _ in 0..<2 {
                try AssistantPluginInstaller.install(client, catalog: path) { args in
                    commands.append(args)
                    return catalog(client, path: commands.contains(add) ? path : nil)
                }
            }
            XCTAssertEqual(commands, [list, add, list, install, list, install])
        }
    }

    func testForeignMissingOrAmbiguousCatalogStopsBeforePluginInstall() {
        for client in [AssistantClient.codex, .claude] {
            for response in [catalog(client, path: "/different"), catalog(client, path: nil),
                             Data("{}".utf8), Data("invalid".utf8)] {
                var commands = [[String]]()
                XCTAssertThrowsError(try AssistantPluginInstaller.install(client, catalog: path) {
                    commands.append($0)
                    return response
                })
                XCTAssertFalse(commands.contains(client.installArguments))
                if response == catalog(client, path: "/different") { XCTAssertEqual(commands, [list]) }
            }
        }
        XCTAssertThrowsError(try AssistantPluginInstaller.install(.other, catalog: path) { _ in
            XCTFail("Other clients use copy only")
            return Data()
        })
    }

    func testInstructionsMatchTheShippedManifestsAndPluginReadme() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let plugin = root.appendingPathComponent("plugins/chevron7")
        let manual = try String(contentsOf: plugin.appendingPathComponent("README.md"), encoding: .utf8)
        for client in [AssistantClient.codex, .claude] {
            XCTAssertTrue(manual.contains(client.instructions))
        }
        XCTAssertTrue(manual.contains(AssistantClient.sample))
        let manifest = try Data(contentsOf: plugin.appendingPathComponent("mcp.json"))
        let published = try XCTUnwrap(try JSONSerialization.jsonObject(with: manifest) as? NSDictionary)
        let example = try JSONSerialization.jsonObject(with: Data(AssistantClient.other.instructions.utf8)) as? NSDictionary
        XCTAssertEqual(published["mcpServers"] as? NSDictionary, example?["mcpServers"] as? NSDictionary)
        XCTAssertEqual(path, AssistantClient.catalog)
    }

    @MainActor
    func testDirectLinkIsConsumedOnceAndDoesNotMaskTheNextDuplicateWarning() {
        let link = SettingsRoute()
        link.requested = SettingsTarget(pane: .assistants)
        func open() -> SettingsPane {
            link.takeRequest()?.pane ?? SettingsPane.initial(stored: "profile", hasOtherAppCopies: true)
        }
        XCTAssertEqual(open(), .assistants)
        XCTAssertEqual(open(), .browserFinder)
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7App

final class FinderQuickActionServiceTests: XCTestCase {
    private var services: URL!
    private var retired: [URL] = []

    override func setUpWithError() throws {
        services = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickActionServices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        retired = []
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: services)
    }

    private func makeWorkflow(_ name: String, script: String?) throws -> URL {
        let workflow = services.appendingPathComponent(name, isDirectory: true)
        let resources = workflow.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        if let script {
            try Data("#!/usr/bin/env bash\n".utf8).write(to: resources.appendingPathComponent(script))
        }
        return workflow
    }

    private func retire(legacyAppInstalled: Bool) -> [URL] {
        FinderQuickActionService.retireLegacyQuickActions(
            in: services,
            legacyAppInstalled: legacyAppInstalled,
            moveToTrash: { self.retired.append($0) }
        )
    }

    func testAutogramWorkflowIsRetiredWhenAutogramMacOSIsGone() throws {
        let legacy = try makeWorkflow("Autogram Finder Quick Action.workflow", script: "autogram-cli-sign.sh")

        XCTAssertEqual(retire(legacyAppInstalled: false), [legacy])
        XCTAssertEqual(retired, [legacy])
    }

    func testAutogramWorkflowStaysWhileAutogramMacOSCanStillRunIt() throws {
        _ = try makeWorkflow("Autogram Finder Quick Action.workflow", script: "autogram-cli-sign.sh")

        XCTAssertEqual(retire(legacyAppInstalled: true), [])
        XCTAssertEqual(retired, [])
    }

    func testWorkflowWithoutAutogramScriptIsNeverTouched() throws {
        // Same name, but not the workflow Autogram macOS installed: the person's own.
        _ = try makeWorkflow("Autogram Finder Quick Action.workflow", script: "something-else.sh")
        _ = try makeWorkflow("Sign with Autogram.workflow", script: nil)

        XCTAssertEqual(retire(legacyAppInstalled: false), [])
        XCTAssertEqual(retired, [])
    }

    func testChevron7WorkflowIsNeverRetired() throws {
        _ = try makeWorkflow(FinderQuickActionService.workflowInstallName, script: "chevron7-cli-sign.sh")

        XCTAssertEqual(retire(legacyAppInstalled: false), [])
    }

    private var chevron7Key: String { "(null) - \(FinderQuickActionService.menuTitle) - runWorkflowAsService" }

    private func modes(_ statuses: [String: Any], _ key: String) -> [String: Int]? {
        (statuses[key] as? [String: Any])?["presentation_modes"] as? [String: Int]
    }

    func testFreshInstallIsShownInFindersQuickActionsAndContextMenu() {
        let statuses = FinderQuickActionService.servicesStatus(updating: [:])

        XCTAssertEqual(modes(statuses, chevron7Key), [
            "ContextMenu": 1, "FinderPreview": 1, "ServicesMenu": 1, "TouchBar": 1
        ])
    }

    func testEntryWrittenByEarlierBuildsIsUpgraded() {
        // Earlier builds wrote only the pre-Mojave keys, which Finder's Quick Actions ignore.
        let old: [String: Any] = [chevron7Key: ["enabled_context_menu": 1, "enabled_services_menu": 1]]

        let statuses = FinderQuickActionService.servicesStatus(updating: old)

        XCTAssertEqual(modes(statuses, chevron7Key)?["FinderPreview"], 1)
        XCTAssertEqual(modes(statuses, chevron7Key)?["ContextMenu"], 1)
    }

    func testPersonsOwnChoiceIsKept() {
        let chosen: [String: Any] = [chevron7Key: ["presentation_modes": [
            "ContextMenu": 0, "FinderPreview": 0, "ServicesMenu": 1, "TouchBar": 0
        ]]]

        let statuses = FinderQuickActionService.servicesStatus(updating: chosen)

        XCTAssertEqual(modes(statuses, chevron7Key)?["FinderPreview"], 0)
    }

    func testOtherServicesAreUntouchedAndRetiredAutogramEntryIsDropped() {
        let autogramKey = "(null) - Podpísať s QES + QTS (Autogram) - runWorkflowAsService"
        let other: [String: Any] = [
            "(null) - Word to PDF - runWorkflowAsService": ["presentation_modes": ["TouchBar": 0]],
            autogramKey: ["enabled_context_menu": 1]
        ]

        let statuses = FinderQuickActionService.servicesStatus(updating: other, droppingLegacyEntries: true)

        XCTAssertEqual(modes(statuses, "(null) - Word to PDF - runWorkflowAsService"), ["TouchBar": 0])
        XCTAssertNil(statuses[autogramKey])
        XCTAssertEqual(
            FinderQuickActionService.servicesStatus(updating: other, droppingLegacyEntries: false)[autogramKey] as? [String: Int],
            ["enabled_context_menu": 1]
        )
    }

    func testMissingServicesFolderRetiresNothing() throws {
        try FileManager.default.removeItem(at: services)

        XCTAssertEqual(retire(legacyAppInstalled: false), [])
    }

    func testVisibilityNeedsTheWorkflow() {
        XCTAssertEqual(FinderQuickActionService.visibility(workflowInstalled: false, statuses: [:]), .notInstalled)
    }

    func testVisibleWhenFinderShowsItInTheContextMenu() {
        let statuses = FinderQuickActionService.servicesStatus(updating: [:])
        XCTAssertEqual(FinderQuickActionService.visibility(workflowInstalled: true, statuses: statuses), .visible)
    }

    func testHiddenWhenThePersonUnchecksIt() {
        let key = "(null) - \(FinderQuickActionService.menuTitle) - runWorkflowAsService"
        let statuses: [String: Any] = [key: ["presentation_modes": ["ContextMenu": 0, "ServicesMenu": 0]]]
        XCTAssertEqual(FinderQuickActionService.visibility(workflowInstalled: true, statuses: statuses), .hiddenInFinder)
    }

    func testHiddenWithoutAModernEntry() {
        XCTAssertEqual(FinderQuickActionService.visibility(workflowInstalled: true, statuses: [:]), .hiddenInFinder)
    }
    // MARK: - The rename to "Podpísať v Chevron7"

    private let previousKey = "(null) - Podpísať s QES + QTS (Chevron7) - runWorkflowAsService"

    func testAChoiceMadeUnderThePreviousTitleMovesToTheNewOne() {
        let hidden: [String: Any] = [previousKey: ["presentation_modes": [
            "ContextMenu": 0, "FinderPreview": 0, "ServicesMenu": 1, "TouchBar": 0
        ]]]

        let statuses = FinderQuickActionService.servicesStatus(updating: hidden)

        XCTAssertEqual(modes(statuses, chevron7Key)?["ContextMenu"], 0)
        XCTAssertNil(statuses[previousKey], "Finder would list a title no workflow carries any more")
    }

    func testAPreviousEntryWithoutAChoiceLeavesTheNewDefault() {
        let old: [String: Any] = [previousKey: ["enabled_context_menu": 1]]

        let statuses = FinderQuickActionService.servicesStatus(updating: old)

        XCTAssertEqual(modes(statuses, chevron7Key)?["ContextMenu"], 1)
        XCTAssertNil(statuses[previousKey])
    }

    func testTheInstalledWorkflowCarriesTheMenuTitle() throws {
        let plist = repositoryRoot.appendingPathComponent(
            "Assets/Chevron7 Finder Quick Action.workflow/Contents/Info.plist")
        let root = try XCTUnwrap(NSDictionary(contentsOf: plist))
        let services = try XCTUnwrap(root["NSServices"] as? [[String: Any]])
        let item = try XCTUnwrap(services.first?["NSMenuItem"] as? [String: String])
        XCTAssertEqual(item["default"], FinderQuickActionService.menuTitle)
    }

    // MARK: - "Overiť podpisy v Chevron7"

    func testTheServiceReadsTheFilesFinderSends() {
        let pasteboard = NSPasteboard(name: .init("chevron7-services-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let files = [URL(fileURLWithPath: "/tmp/a.pdf"), URL(fileURLWithPath: "/tmp/b.asice")]
        pasteboard.clearContents()
        pasteboard.writeObjects(files as [NSURL])

        XCTAssertEqual(FinderServicesProvider.fileURLs(on: pasteboard), files)
    }

    @MainActor
    func testTheAppAnswersTheMessageItsInfoPlistDeclares() throws {
        let script = try String(contentsOf: repositoryRoot.appendingPathComponent("build_app.sh"), encoding: .utf8)
        XCTAssertTrue(script.contains("<string>verifySignatures</string>"))
        XCTAssertTrue(script.contains("<string>Overiť podpisy v Chevron7</string>"))
        XCTAssertTrue(FinderServicesProvider.shared.responds(to: NSSelectorFromString("verifySignatures:userData:error:")))
    }

    // MARK: - The Quick Action script

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private struct QuickActionRun {
        let signed: [[String]]
        let opened: [String]
        let alerts: [String]
        let status: Int32
    }

    /// Runs the workflow's script with the CLI, `open` and the alert replaced by stubs that
    /// write what they were given; the CLI stub exits with `cliStatus`.
    private func runQuickAction(_ arguments: [String], cliStatus: Int32 = 0) throws -> QuickActionRun {
        let cliLog = services.appendingPathComponent("cli.log")
        let openLog = services.appendingPathComponent("open.log")
        let alertLog = services.appendingPathComponent("alerts.log")
        for log in [cliLog, openLog, alertLog] { try? FileManager.default.removeItem(at: log) }
        let cli = services.appendingPathComponent("cli-stub.sh")
        try Data("#!/bin/bash\n{ printf '%s\\t' \"$@\"; printf '\\n'; } >> '\(cliLog.path)'\nexit \(cliStatus)\n".utf8).write(to: cli)
        let open = services.appendingPathComponent("open-stub.sh")
        try Data("#!/bin/bash\nprintf '%s\\n' \"$@\" >> '\(openLog.path)'\n".utf8).write(to: open)
        for stub in [cli, open] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        }

        let process = Process()
        process.executableURL = repositoryRoot.appendingPathComponent(
            "Assets/Chevron7 Finder Quick Action.workflow/Contents/Resources/chevron7-quick-action.sh")
        process.arguments = arguments
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "HOME": services.path,
            "CHEVRON7_CLI": cli.path,
            "CHEVRON7_OPEN": open.path,
            "CHEVRON7_QUICK_ACTION_ALERTS": alertLog.path
        ]
        try process.run()
        process.waitUntilExit()
        func lines(_ url: URL) -> [String] {
            ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        let signed = lines(cliLog).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init).dropLast() }
        return QuickActionRun(signed: signed.map(Array.init), opened: lines(openLog), alerts: lines(alertLog),
                              status: process.terminationStatus)
    }

    private func makeFile(_ relativePath: String) throws -> String {
        let url = services.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.7\n".utf8).write(to: url)
        return url.path
    }

    /// `--no-wait`: the script hands the files over and returns, so Finder never waits.
    private static let signCommand = ["--session", "finder", "sign-files", "--no-wait", "--"]

    func testTheSelectionIsSignedThroughTheCLIInOneRequest() throws {
        let first = try makeFile("Zmluva.pdf")
        let second = try makeFile("Príloha.PDF")
        let note = try makeFile("poznamka.txt")

        let run = try runQuickAction([first, note, second])

        XCTAssertEqual(run.status, 0)
        // Chevron7 names the file it does not sign, so the note goes along.
        XCTAssertEqual(run.signed, [Self.signCommand + [first, note, second]])
        XCTAssertEqual(run.opened, [])
        XCTAssertEqual(run.alerts, [])
    }

    func testAFolderContributesItsPDFs() throws {
        let inside = try makeFile("Spis/Podanie.pdf")
        let nested = try makeFile("Spis/Prílohy/Splnomocnenie.pdf")
        _ = try makeFile("Spis/scan.jpg")

        let run = try runQuickAction([services.appendingPathComponent("Spis").path])

        let command = try XCTUnwrap(run.signed.first)
        XCTAssertEqual(Array(command.prefix(Self.signCommand.count)), Self.signCommand)
        XCTAssertEqual(Set(command.dropFirst(Self.signCommand.count)), [inside, nested])
    }

    func testASelectionWithoutPDFsSignsNothingAndSaysSo() throws {
        let run = try runQuickAction([try makeFile("poznamka.txt")])

        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.signed, [])
        XCTAssertEqual(run.alerts, ["Vo výbere sa nenašlo žiadne PDF."])
    }

    func testAHandedOverRequestLeavesTheReportToThePanel() throws {
        let run = try runQuickAction([try makeFile("Zmluva.pdf")], cliStatus: 0)

        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.alerts, [])
        XCTAssertEqual(run.opened, [])
    }

    func testTheScriptNeverWaitsForTheSigning() throws {
        let script = try String(contentsOf: repositoryRoot.appendingPathComponent(
            "Assets/Chevron7 Finder Quick Action.workflow/Contents/Resources/chevron7-quick-action.sh"), encoding: .utf8)
        let invocation = try XCTUnwrap(script.split(separator: "\n").first { $0.contains("sign-files") && $0.contains("$cli") })
        XCTAssertTrue(invocation.contains("--no-wait"))
        XCTAssertFalse(invocation.contains("--timeout"))
    }

    func testAnUnreachableAppGetsThePDFsInItsWindowInstead() throws {
        let pdf = try makeFile("Zmluva.pdf")
        let note = try makeFile("poznamka.txt")

        let run = try runQuickAction([pdf, note], cliStatus: 3)

        XCTAssertEqual(run.signed.count, 1)
        XCTAssertEqual(run.opened, ["-b", "app.slovensko.chevron7", pdf])
    }

    func testAnUncertainResultIsReportedAndNeverRepeated() throws {
        let run = try runQuickAction([try makeFile("Zmluva.pdf")], cliStatus: 9)

        XCTAssertEqual(run.signed.count, 1)
        XCTAssertEqual(run.opened, [])
        XCTAssertEqual(run.alerts.count, 1)
        XCTAssertTrue(run.alerts[0].hasPrefix("Nie je isté, či Chevron7 požiadavku prijal."))
    }

    func testEveryOtherEndingIsSaidInSlovak() throws {
        let file = try makeFile("Zmluva.pdf")
        for status: Int32 in [2, 4, 5, 6, 7, 8, 11, 1] {
            let run = try runQuickAction([file], cliStatus: status)
            XCTAssertEqual(run.alerts.count, 1, "exit \(status)")
            XCTAssertFalse(run.alerts.first?.contains("—") ?? true)
            XCTAssertEqual(run.signed.count, 1, "exit \(status): never retried")
        }
    }

    func testTooManyFilesAreRefusedBeforeTheApp() throws {
        let folder = services.appendingPathComponent("Veľa", isDirectory: true)
        for index in 0...100 { _ = try makeFile("Veľa/\(index).pdf") }

        let run = try runQuickAction([folder.path])

        XCTAssertEqual(run.signed, [])
        XCTAssertEqual(run.alerts, ["Naraz sa dá podpísať najviac 100 súborov. Vyberte menej súborov."])
    }

    func testThePromptNeverAsksForAPIN() throws {
        let script = try String(contentsOf: repositoryRoot.appendingPathComponent(
            "Assets/Chevron7 Finder Quick Action.workflow/Contents/Resources/chevron7-quick-action.sh"), encoding: .utf8)
        XCTAssertFalse(script.contains("hidden answer"))
        XCTAssertFalse(script.contains("--pin"))
        XCTAssertFalse(script.localizedCaseInsensitiveContains("AutogramCLI"))
    }
}

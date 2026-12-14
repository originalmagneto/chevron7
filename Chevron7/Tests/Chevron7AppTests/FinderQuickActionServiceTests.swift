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

    /// Runs the workflow's script with `open` and the alert replaced by files it writes.
    private func runQuickAction(_ arguments: [String]) throws -> (opened: [String], alerts: [String], status: Int32) {
        let openLog = services.appendingPathComponent("open.log")
        let alertLog = services.appendingPathComponent("alerts.log")
        let stub = services.appendingPathComponent("open-stub.sh")
        try Data("#!/bin/bash\nprintf '%s\\n' \"$@\" >> '\(openLog.path)'\n".utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let process = Process()
        process.executableURL = repositoryRoot.appendingPathComponent(
            "Assets/Chevron7 Finder Quick Action.workflow/Contents/Resources/chevron7-quick-action.sh")
        process.arguments = arguments
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "CHEVRON7_OPEN": stub.path,
            "CHEVRON7_QUICK_ACTION_ALERTS": alertLog.path
        ]
        try process.run()
        process.waitUntilExit()
        func lines(_ url: URL) -> [String] {
            ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        return (lines(openLog), lines(alertLog), process.terminationStatus)
    }

    private func makeFile(_ relativePath: String) throws -> String {
        let url = services.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.7\n".utf8).write(to: url)
        return url.path
    }

    func testSelectedPDFsOpenInChevron7InOneEvent() throws {
        let first = try makeFile("Zmluva.pdf")
        let second = try makeFile("Príloha.PDF")
        let note = try makeFile("poznamka.txt")

        let run = try runQuickAction([first, note, second])

        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.opened, ["-b", "app.slovensko.chevron7", first, second])
        XCTAssertEqual(run.alerts, [])
    }

    func testAFolderContributesItsPDFs() throws {
        let inside = try makeFile("Spis/Podanie.pdf")
        let nested = try makeFile("Spis/Prílohy/Splnomocnenie.pdf")
        _ = try makeFile("Spis/scan.jpg")

        let run = try runQuickAction([services.appendingPathComponent("Spis").path])

        XCTAssertEqual(run.opened.first, "-b")
        XCTAssertEqual(Set(run.opened.dropFirst(2)), [inside, nested])
    }

    func testASelectionWithoutPDFsOpensNothingAndSaysSo() throws {
        let run = try runQuickAction([try makeFile("poznamka.txt")])

        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.opened, [])
        XCTAssertEqual(run.alerts, ["Vo výbere sa nenašlo žiadne PDF."])
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import PDFKit
import SwiftUI
import XCTest
import Chevron7Integration
import Chevron7Kit
import Chevron7TestSupport
@testable import Chevron7App

/// Finder's Quick Action: `chevron7 sign-files` reaches `IntegrationService`, which hands the
/// files to `FileSigningCoordinator`; the person confirms in its panel.
@MainActor
final class FileSigningCoordinatorTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("FileSigning-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Confirmation and outputs

    func testConfirmedPDFsAreSignedNextToTheirSourcesWithTheRememberedChoices() async throws {
        let harness = makeHarness(preferences: .init(format: .pades, qualifiedTimestamp: true, convertToPDFA: false))
        let first = makePDF("Zmluva.pdf"), second = makePDF("Plná moc.pdf")
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            XCTAssertEqual(coordinator.formatDescription, "PAdES, podpis priamo v PDF")
            XCTAssertTrue(coordinator.timestampDescription.hasPrefix("Áno, "))
            XCTAssertEqual(coordinator.certificateLabel, "Mgr. Test Advokát")
            XCTAssertEqual(coordinator.primaryTitle, "Podpísať")
            await coordinator.confirm()
        }

        let outcome = await harness.coordinator.run(files: [first, second])

        XCTAssertFalse(outcome.cancelled)
        XCTAssertEqual(outcome.signed.map(\.source), [first, second])
        XCTAssertEqual(outcome.signed.compactMap(\.output).map(\.lastPathComponent),
                       ["Zmluva_podpisane.pdf", "Plná moc_podpisane.pdf"])
        XCTAssertEqual(outcome.signed.compactMap { $0.output?.deletingLastPathComponent() }, [folder, folder])
        let requests = await harness.provider.requests()
        XCTAssertEqual(requests.map(\.outputFormat), [.embeddedPAdES, .embeddedPAdES])
        XCTAssertEqual(requests.map(\.includeTimestamp), [true, true])
        XCTAssertTrue(requests.allSatisfy { $0.pin == nil })
        XCTAssertEqual(harness.history.entries.map(\.displayName), ["Plná moc_podpisane.pdf", "Zmluva_podpisane.pdf"])
        XCTAssertTrue(harness.history.entries.allSatisfy { $0.signatureLevel == "PAdES_BASELINE_T" })
        // Several documents: the summary stays in the panel, answered and no longer busy.
        XCTAssertTrue(harness.notifier.posted.isEmpty)
        XCTAssertEqual(harness.coordinator.phase, .finished)
        XCTAssertFalse(harness.coordinator.isBusy)
        XCTAssertEqual(harness.presenter.hideCount, 0)
        harness.coordinator.finish()
        XCTAssertEqual(harness.coordinator.phase, .idle)
        XCTAssertEqual(harness.presenter.hideCount, 1)
        XCTAssertEqual(harness.presenter.returnedFocus, [true], "Finder gets the keyboard back")
    }

    func testOneSignedDocumentIsNotifiedAndThePanelCloses() async throws {
        let harness = makeHarness(preferences: .init(format: .pades))
        harness.presenter.onShow = { await $0.waitForPhase(.confirming); await $0.confirm() }

        let outcome = await harness.coordinator.run(files: [makePDF("Zmluva.pdf")])
        await harness.coordinator.waitForPhase(.idle)

        XCTAssertEqual(outcome.signed.count, 1)
        XCTAssertEqual(harness.notifier.posted.first?.outputs.map(\.lastPathComponent), ["Zmluva_podpisane.pdf"])
        XCTAssertEqual(harness.presenter.hideCount, 1)
        XCTAssertEqual(harness.presenter.returnedFocus, [true])
    }

    func testStoppingFinishesTheDocumentInHandAndStartsNoOther() async throws {
        let provider = FakeFileSigningProvider(delay: .milliseconds(150))
        let harness = makeHarness(provider: provider, preferences: .init(format: .pades))
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            Task { @MainActor in
                await coordinator.waitUntil { coordinator.batchItems.first?.state == .signing }
                coordinator.cancel()
                XCTAssertTrue(coordinator.isStopping)
                XCTAssertEqual(coordinator.phase, .signing, "the panel stays while the document finishes")
            }
            await coordinator.confirm()
        }

        let outcome = await harness.coordinator.run(files: [makePDF("A.pdf"), makePDF("B.pdf"), makePDF("C.pdf")])

        XCTAssertTrue(outcome.cancelled)
        XCTAssertEqual(outcome.signed.map(\.source.lastPathComponent), ["A.pdf"])
        let output = try XCTUnwrap(outcome.signed.first?.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path), "the kept signature is on disk and reported")
        XCTAssertEqual(harness.history.entries.map(\.path), [output.path])
        XCTAssertEqual(outcome.files.filter { $0.state == .notSigned }.map(\.source.lastPathComponent), ["B.pdf", "C.pdf"])
        let count = await provider.requests().count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(harness.coordinator.phase, .finished, "the summary says what was signed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("B_podpisane.pdf").path))
    }

    func testADocumentFailingAfterAStopAsksNothingMore() async throws {
        let provider = FakeFileSigningProvider(failing: ["A.pdf"], delay: .milliseconds(150))
        let harness = makeHarness(provider: provider, preferences: .init(format: .pades))
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            Task { @MainActor in
                await coordinator.waitUntil { coordinator.batchItems.first?.state == .signing }
                coordinator.cancel()
            }
            await coordinator.confirm()
        }

        let outcome = await harness.coordinator.run(files: [makePDF("A.pdf"), makePDF("B.pdf")])

        XCTAssertNil(harness.coordinator.failureDecision)
        XCTAssertEqual(outcome.files.map(\.state), [.failed, .notSigned])
        XCTAssertTrue(harness.history.entries.isEmpty)
        let count = await provider.requests().count
        XCTAssertEqual(count, 1)
    }

    func testANewRequestReplacesAFinishedSummary() async throws {
        let harness = makeHarness(preferences: .init(format: .pades))
        harness.presenter.onShow = { await $0.waitForPhase(.confirming); await $0.confirm() }
        _ = await harness.coordinator.run(files: [makePDF("A.pdf"), makePDF("B.pdf")])
        XCTAssertEqual(harness.coordinator.phase, .finished)

        harness.presenter.onShow = { await $0.waitForPhase(.confirming); $0.cancel() }
        let second = await harness.coordinator.run(files: [makePDF("C.pdf")])

        XCTAssertTrue(second.cancelled)
        XCTAssertEqual(harness.presenter.returnedFocus.first, false, "the old summary closes without moving focus")
        XCTAssertEqual(harness.coordinator.phase, .idle)
    }

    func testRowsNameTheOutputBeforeTheCheckAndTheStateAfter() async throws {
        let harness = makeHarness(preferences: .init(format: .pades))
        let existing = folder.appendingPathComponent("Zmluva_podpisane.pdf")
        try Data("x".utf8).write(to: existing)
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            let document = try? XCTUnwrap(coordinator.documents.first)
            if let document {
                XCTAssertEqual(coordinator.outputName(for: document), "Zmluva_podpisane (2).pdf")
                XCTAssertEqual(coordinator.rowState(for: document), .waiting)
            }
            XCTAssertEqual(coordinator.sourceFolderName, self.folder.lastPathComponent)
            coordinator.cancel()
        }
        _ = await harness.coordinator.run(files: [makePDF("Zmluva.pdf")])
    }

    func testLargeFinderPanelScrollsToTheLastFileAndBackWithoutSigning() async throws {
        let harness = makeHarness(preferences: .init(format: .pades))
        let files = (0..<80).map { folder.appendingPathComponent("Príloha \($0).pdf") }
        let skipped = folder.appendingPathComponent("Poznámky.txt")
        harness.presenter.onShow = { coordinator in
            defer { coordinator.cancel() }
            await coordinator.waitForPhase(.confirming)
            let host = NSHostingView(rootView: FileSigningPanel(coordinator: coordinator, panelWidth: 420)
                .defaultAppStorage(MemoryUserDefaults()))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 740),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer {
                window.contentView = nil
                window.close()
            }
            host.layoutSubtreeIfNeeded()
            @MainActor func scrollViews(in view: NSView) -> [NSScrollView] {
                ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
            }
            guard let list = scrollViews(in: host).first(where: {
                ($0.documentView?.bounds.height ?? 0) > host.bounds.height * 2
            }), let content = list.documentView else { return XCTFail("Missing scrollable document list") }

            // SwiftUI refines its estimate as it measures the last rows.
            for _ in 0..<4 {
                list.contentView.scroll(to: NSPoint(x: 0, y: content.bounds.maxY - list.contentView.bounds.height))
                list.reflectScrolledClipView(list.contentView)
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(50))
                if abs(list.contentView.bounds.maxY - content.bounds.maxY) < 1 { break }
            }
            XCTAssertEqual(list.contentView.bounds.maxY, content.bounds.maxY, accuracy: 1)
            list.contentView.scroll(to: .zero)
            list.reflectScrolledClipView(list.contentView)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(list.contentView.bounds.minY, 0, accuracy: 1)
            XCTAssertEqual(coordinator.documents.map(\.url), files)
            XCTAssertEqual(coordinator.skipped.map(\.source), [skipped])
        }
        let outcome = await harness.coordinator.run(files: files + [skipped])
        XCTAssertTrue(outcome.cancelled)
        let requests = await harness.provider.requests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testAnExistingOutputIsNeverReplaced() async throws {
        let harness = makeHarness(preferences: .init(format: .pades))
        let source = makePDF("Zmluva.pdf")
        let existing = folder.appendingPathComponent("Zmluva_podpisane.pdf")
        try Data("earlier signature".utf8).write(to: existing)
        harness.presenter.onShow = { await $0.waitForPhase(.confirming); await $0.confirm() }

        let outcome = await harness.coordinator.run(files: [source])

        let output = try XCTUnwrap(outcome.signed.first?.output)
        XCTAssertNotEqual(output, existing)
        XCTAssertEqual(try Data(contentsOf: existing), Data("earlier signature".utf8))
    }

    func testCancellingSignsNothingAndWritesNothing() async throws {
        let harness = makeHarness()
        let source = makePDF("Zmluva.pdf")
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            coordinator.cancel()
        }

        let outcome = await harness.coordinator.run(files: [source])

        XCTAssertTrue(outcome.cancelled)
        XCTAssertEqual(outcome.files.map(\.state), [.notSigned])
        let count = await harness.provider.requests().count
        XCTAssertEqual(count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Zmluva.pdf"])
        XCTAssertTrue(harness.notifier.posted.isEmpty)
    }

    func testOtherFilesAreNamedAsSkippedAndNeverSent() async throws {
        let harness = makeHarness(preferences: .init(format: .pades))
        let pdf = makePDF("Zmluva.pdf")
        let note = folder.appendingPathComponent("poznamka.txt")
        let container = folder.appendingPathComponent("Spis.asice")
        try Data("note".utf8).write(to: note)
        try Data("PK".utf8).write(to: container)
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            XCTAssertEqual(coordinator.skipped.map(\.source), [note, container])
            await coordinator.confirm()
        }

        let outcome = await harness.coordinator.run(files: [note, pdf, container])

        XCTAssertEqual(outcome.signed.map(\.source), [pdf])
        XCTAssertEqual(outcome.files.filter { $0.state == .skipped }.map(\.message),
                       [FileSigningCoordinator.onlyPDFMessage, FileSigningCoordinator.containerMessage])
        let names = await harness.provider.requests().map(\.filename)
        XCTAssertEqual(names, ["Zmluva.pdf"])
    }

    func testTheRememberedStampIsNamedAsNotAddedWithoutAPlacement() async throws {
        let harness = makeHarness(preferences: .init(format: .pades, visibleSignature: true))
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            XCTAssertNotNil(coordinator.stampDescription)
            coordinator.cancel()
        }
        _ = await harness.coordinator.run(files: [makePDF("Zmluva.pdf")])
        XCTAssertTrue(harness.settings.settings.signingPreferences.visibleSignature,
                      "the person's remembered choice stays")
    }

    // MARK: - Cards

    func testAPINCardShowsTheCheckedCertificateBeforeTheSignature() async throws {
        let placeholder = SigningIdentityInfo(id: EngineBridgeSigningProvider.syntheticIdentityIDPrefix + "ica",
                                              label: "Karta I.CA", issuerSummary: "I.CA", requiresPIN: true)
        let resolved = SigningIdentityInfo(id: EngineBridgeSigningProvider.certificateIdentityPrefix + "1",
                                           label: "Mgr. Test Advokát OPRÁVNENIE 1", issuerSummary: "I.CA",
                                           requiresPIN: true)
        let provider = FakeFileSigningProvider(available: [placeholder], resolved: [resolved])
        let harness = makeHarness(provider: provider, preferences: .init(format: .pades))
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            XCTAssertTrue(coordinator.needsPIN)
            XCTAssertEqual(coordinator.primaryTitle, "Pokračovať")
            XCTAssertFalse(coordinator.canConfirm, "no PIN yet")
            coordinator.pin = "1234"
            await coordinator.confirm()
            XCTAssertEqual(coordinator.phase, .confirming)
            XCTAssertTrue(coordinator.reviewsResolvedCertificate)
            XCTAssertEqual(coordinator.certificateLabel, "Mgr. Test Advokát OPRÁVNENIE 1")
            XCTAssertEqual(coordinator.batchItems.first?.plannedOutputLabel, "Zmluva_podpisane.pdf")
            let signedSoFar = await provider.requests().count
            XCTAssertEqual(signedSoFar, 0, "nothing is signed before the second confirmation")
            await coordinator.confirm()
        }

        let outcome = await harness.coordinator.run(files: [makePDF("Zmluva.pdf")])

        XCTAssertEqual(outcome.signed.count, 1)
        let requests = await provider.requests()
        XCTAssertEqual(requests.map(\.pin), ["1234"])
        XCTAssertEqual(requests.map(\.identityID), [resolved.id])
    }

    func testWithoutACardThePanelSaysSoAndSignsNothing() async throws {
        let provider = FakeFileSigningProvider(available: [])
        let harness = makeHarness(provider: provider)
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            XCTAssertEqual(coordinator.errorText, FileSigningCoordinator.noCardMessage)
            XCTAssertFalse(coordinator.canConfirm)
            coordinator.cancel()
        }
        let outcome = await harness.coordinator.run(files: [makePDF("Zmluva.pdf")])
        XCTAssertTrue(outcome.cancelled)
    }

    func testAFailedFileWaitsForThePersonAndIsReported() async throws {
        let provider = FakeFileSigningProvider(failing: ["B.pdf"])
        let harness = makeHarness(provider: provider, preferences: .init(format: .pades))
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            Task { @MainActor in
                await coordinator.waitUntil { coordinator.failureDecision != nil }
                coordinator.decide(.continueBatch)
                await coordinator.waitForPhase(.finished)
                XCTAssertFalse(coordinator.resultWasNotified, "a partial result stays in the panel")
                coordinator.finish()
            }
            await coordinator.confirm()
        }

        let outcome = await harness.coordinator.run(files: [makePDF("A.pdf"), makePDF("B.pdf"), makePDF("C.pdf")])

        XCTAssertEqual(outcome.signed.map(\.source.lastPathComponent), ["A.pdf", "C.pdf"])
        XCTAssertEqual(outcome.failed.map(\.source.lastPathComponent), ["B.pdf"])
        let attempts = await provider.requests().filter { $0.filename == "B.pdf" }.count
        XCTAssertEqual(attempts, 1, "never retried by itself")
        XCTAssertTrue(harness.notifier.posted.isEmpty)
    }

    func testUnconfirmedFinderFileReportsTheWarningAndIsNeverRepeated() async throws {
        let provider = FakeFileSigningProvider(failing: ["A.pdf"], failure: .signatureOutcomeUnknown)
        let harness = makeHarness(provider: provider, preferences: .init(format: .pades))
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            Task { @MainActor in
                await coordinator.waitUntil { coordinator.failureDecision != nil }
                XCTAssertEqual(coordinator.failureDecision?.title, "Výsledok podpisu nie je potvrdený")
                XCTAssertEqual(coordinator.failureDecision?.errorMessage, SigningError.signatureOutcomeUnknown.localizedDescription)
                XCTAssertEqual(coordinator.unconfirmedCount, 1)
                XCTAssertEqual(coordinator.documents.first.map { coordinator.rowState(for: $0) }, .unconfirmed)
                XCTAssertEqual(FileSigningPanel.stateLabel(.unconfirmed, phase: .finished), "Nepotvrdené")
                coordinator.decide(.continueBatch)
                await coordinator.waitForPhase(.finished)
                coordinator.finish()
            }
            await coordinator.confirm()
        }
        let service = makeService(harness)
        let args: [String: JSONValue] = [
            "files": .array([.string(makePDF("A.pdf").path), .string(makePDF("B.pdf").path)]),
            "requestKey": .string("finder-unconfirmed")
        ]
        let started = try await service.execute(request("files.sign", args))
        let id = try XCTUnwrap(started["jobId"]?.string)
        let job = try await terminal(service, id)
        let again = try await service.execute(request("files.sign", args))
        XCTAssertEqual(again["jobId"]?.string, id)
        XCTAssertEqual(job["error"]?["code"]?.string, "NOT_ALL_SIGNED")
        XCTAssertEqual(job["error"]?["message"]?.string, "Some files have no signed output. Check each result before retrying.")
        let files = try XCTUnwrap(job["result"]?["files"]?.array)
        XCTAssertEqual(files.compactMap { $0["state"]?.string }, ["failed", "signed"])
        XCTAssertEqual(files.first?["message"]?.string, SigningError.signatureOutcomeUnknown.localizedDescription)
        let requests = await provider.requests()
        XCTAssertEqual(requests.compactMap(\.filename), ["A.pdf", "B.pdf"])
        XCTAssertTrue(harness.notifier.posted.isEmpty)
    }

    func testWithoutNotificationsTheResultStaysInThePanel() async throws {
        let harness = makeHarness(preferences: .init(format: .pades))
        harness.notifier.allowed = false
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            Task { @MainActor in
                await coordinator.waitForPhase(.finished)
                XCTAssertEqual(coordinator.outcome?.signed.count, 1)
                coordinator.finish()
            }
            await coordinator.confirm()
        }
        let outcome = await harness.coordinator.run(files: [makePDF("Zmluva.pdf")])
        XCTAssertEqual(outcome.signed.count, 1)
    }

    func testOpeningInChevron7HandsTheFilesToTheMainWindow() async throws {
        let harness = makeHarness()
        var opened: [URL] = []
        harness.coordinator.openInApp = { opened = $0 }
        let source = makePDF("Zmluva.pdf")
        harness.presenter.onShow = { await $0.waitForPhase(.confirming); $0.openInChevron7() }
        let outcome = await harness.coordinator.run(files: [source])
        XCTAssertEqual(opened, [source])
        XCTAssertTrue(outcome.cancelled)
        XCTAssertEqual(harness.presenter.returnedFocus, [false], "the main window takes the keyboard instead")
    }

    // MARK: - Focus

    func testFinderGetsTheKeyboardBackOnlyWhenChevron7OrTheEIDClientTookIt() {
        let finder = WebSigningFocusReturn.App(processIdentifier: 10, bundleIdentifier: "com.apple.Finder",
                                               executableURL: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"))
        let eID = WebSigningFocusReturn.App(processIdentifier: 20, bundleIdentifier: nil,
                                            executableURL: URL(fileURLWithPath: "/Applications/eID klient.app/Contents/MacOS/VirtualKeyboard"))
        let mail = WebSigningFocusReturn.App(processIdentifier: 30, bundleIdentifier: "com.apple.mail")
        let running = [finder, eID, mail]
        func target(frontmost: WebSigningFocusReturn.App?, active: Bool) -> pid_t? {
            FinderFocusReturn.target(requester: finder, running: running, frontmost: frontmost,
                                     ownProcessIdentifier: 99, isActive: active)
        }
        XCTAssertEqual(target(frontmost: nil, active: true), 10, "Chevron7 holds activation with no window left")
        XCTAssertEqual(target(frontmost: eID, active: false), 10, "the eID client kept it after the BOK")
        XCTAssertNil(target(frontmost: finder, active: false), "Finder still has it")
        XCTAssertNil(target(frontmost: mail, active: false), "the person switched to another app")
        let quit = WebSigningFocusReturn.App(processIdentifier: 10, bundleIdentifier: "com.apple.Finder", isTerminated: true)
        XCTAssertNil(FinderFocusReturn.target(requester: finder, running: [quit], frontmost: nil,
                                              ownProcessIdentifier: 99, isActive: true))
    }

    // MARK: - Through the integration service

    func testFilesSignJobReportsEachFileAndARepeatedKeyDoesNotSignAgain() async throws {
        scopedToFolder = false
        let harness = makeHarness(preferences: .init(format: .pades))
        harness.presenter.onShow = { await $0.waitForPhase(.confirming); await $0.confirm() }
        let service = makeService(harness)
        let pdf = makePDF("Zmluva.pdf")
        let args: [String: JSONValue] = ["files": .array([.string(pdf.path)]), "requestKey": .string("finder-1")]

        let started = try await service.execute(request("files.sign", args))
        let id = try XCTUnwrap(started["jobId"]?.string)
        let job = try await terminal(service, id)
        let again = try await service.execute(request("files.sign", args))

        XCTAssertEqual(job["state"]?.string, "completed")
        let file = try XCTUnwrap(job["result"]?["files"]?.array?.first)
        XCTAssertEqual(file["state"]?.string, "signed")
        XCTAssertEqual(file["output"]?.string, folder.appendingPathComponent("Zmluva_podpisane.pdf").path)
        XCTAssertEqual(again["jobId"]?.string, id)
        let count = await harness.provider.requests().count
        XCTAssertEqual(count, 1)
        XCTAssertFalse(service.isBusy)
    }

    func testCancelledAndPartialJobsMapToTheirExitCodes() async throws {
        let harness = makeHarness(provider: FakeFileSigningProvider(failing: ["B.pdf"]), preferences: .init(format: .pades))
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            Task { @MainActor in
                await coordinator.waitUntil { coordinator.failureDecision != nil }
                coordinator.decide(.stopBatch)
                await coordinator.waitForPhase(.finished)
                coordinator.finish()
            }
            await coordinator.confirm()
        }
        let service = makeService(harness)
        let started = try await service.execute(request("files.sign", ["files": .array([
            .string(makePDF("A.pdf").path), .string(makePDF("B.pdf").path), .string(makePDF("C.pdf").path)])]))
        let job = try await terminal(service, try XCTUnwrap(started["jobId"]?.string))

        XCTAssertEqual(job["state"]?.string, "failed")
        XCTAssertEqual(job["error"]?["code"]?.string, "NOT_ALL_SIGNED")
        XCTAssertEqual(IntegrationError(code: "NOT_ALL_SIGNED", message: "").exitCode, 11)
        XCTAssertEqual(job["result"]?["files"]?.array?.map { $0["state"]?.string ?? "" }, ["signed", "failed", "notSigned"])
        await harness.coordinator.waitForPhase(.idle)

        harness.presenter.onShow = { await $0.waitForPhase(.confirming); $0.cancel() }
        let second = try await service.execute(request("files.sign", ["files": .array([.string(makePDF("D.pdf").path)])]))
        let cancelled = try await terminal(service, try XCTUnwrap(second["jobId"]?.string))
        XCTAssertEqual(cancelled["state"]?.string, "cancelled")
        XCTAssertEqual(cancelled["error"]?["code"]?.string, "USER_CANCELLED")
    }

    func testJobsCancelClosesThePanelBeforeAnythingIsSigned() async throws {
        let harness = makeHarness()
        var shown = false
        harness.presenter.onShow = { _ in shown = true }
        let service = makeService(harness)
        let started = try await service.execute(request("files.sign", ["files": .array([.string(makePDF("Zmluva.pdf").path)])]))
        let id = try XCTUnwrap(started["jobId"]?.string)
        for _ in 0..<200 where !shown { try await Task.sleep(for: .milliseconds(5)) }
        await harness.coordinator.waitForPhase(.confirming)

        let busy = try? await service.execute(request("files.sign", ["files": .array([.string(makePDF("Iný.pdf").path)])]))
        let cancelled = try await service.execute(request("jobs.cancel", ["jobId": .string(id)]))

        XCTAssertNil(busy, "a second request while the panel is open is refused")
        XCTAssertEqual(cancelled["state"]?.string, "cancelled")
        XCTAssertEqual(harness.coordinator.phase, .idle)
        let count = await harness.provider.requests().count
        XCTAssertEqual(count, 0)
    }

    func testJobsCancelWhileSigningKeepsTheDocumentInHand() async throws {
        let provider = FakeFileSigningProvider(delay: .milliseconds(150))
        let harness = makeHarness(provider: provider, preferences: .init(format: .pades))
        harness.presenter.onShow = { await $0.waitForPhase(.confirming); await $0.confirm() }
        let service = makeService(harness)
        let started = try await service.execute(request("files.sign", ["files": .array([
            .string(makePDF("A.pdf").path), .string(makePDF("B.pdf").path)])]))
        let id = try XCTUnwrap(started["jobId"]?.string)
        await harness.coordinator.waitUntil { harness.coordinator.batchItems.first?.state == .signing }

        let cancelled = try await service.execute(request("jobs.cancel", ["jobId": .string(id)]))

        XCTAssertEqual(cancelled["state"]?.string, "cancelled")
        XCTAssertEqual(cancelled["result"]?["files"]?.array?.map { $0["state"]?.string ?? "" }, ["signed", "notSigned"])
        XCTAssertFalse(service.isBusy, "the card is free while the summary shows")
        let count = await provider.requests().count
        XCTAssertEqual(count, 1)
    }

    func testFilesOutsideTheRootsOrNotRegularAreRefusedBeforeThePanel() async throws {
        let harness = makeHarness()
        var shown = false
        harness.presenter.onShow = { _ in shown = true }
        let service = makeService(harness)
        let outside = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("outside-\(UUID().uuidString).pdf")
        try Data("%PDF-1.7".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let link = folder.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: makePDF("Zmluva.pdf"))

        for path in [outside.path, folder.path, link.path, "relative.pdf"] {
            do {
                _ = try await service.execute(request("files.sign", ["files": .array([.string(path)])]))
                XCTFail("\(path) was accepted")
            } catch let error as IntegrationError {
                XCTAssertTrue(["ACCESS_DENIED", "FILE_ACCESS", "INVALID_ARGUMENTS"].contains(error.code), error.code)
            }
        }
        XCTAssertFalse(shown)
    }

    // MARK: - Screens

    /// Renders the panel in its phases, light and dark, from synthetic files only.
    /// `CHEVRON7_SNAPSHOT_DIR` names an output folder; otherwise it is skipped.
    func testRenderThePanelForReview() async throws {
        guard let directory = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the panel.")
        }
        let previousIcon = try installSnapshotAppIcon()
        defer { NSApplication.shared.applicationIconImage = previousIcon }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let placeholder = SigningIdentityInfo(id: EngineBridgeSigningProvider.syntheticIdentityIDPrefix + "ica",
                                              label: "Karta I.CA", issuerSummary: "I.CA", requiresPIN: true)
        let resolved = SigningIdentityInfo(id: EngineBridgeSigningProvider.certificateIdentityPrefix + "1",
                                           label: "Mgr. Ján Vzorový OPRÁVNENIE 1001", issuerSummary: "I.CA", requiresPIN: true)
        let provider = FakeFileSigningProvider(available: [placeholder], resolved: [resolved], failing: ["Návrh na súhlas.pdf"],
                                               delay: .milliseconds(400))
        let harness = makeHarness(provider: provider, preferences: .init(format: .pades, qualifiedTimestamp: true,
                                                                          visibleSignature: true, convertToPDFA: true))
        harness.notifier.allowed = false
        let note = folder.appendingPathComponent("Poznámky.docx")
        try Data("x".utf8).write(to: note)
        let files = [makePDF("Upovedomenie o začatí exekúcie.pdf"), makePDF("Návrh na súhlas.pdf"), makePDF("Plná moc.pdf"), note]
        let render: @MainActor (String) -> Void = { name in
            let variants: [(String, NSAppearance.Name, CGFloat)] = [("light", .aqua, FileSigningPanel.width),
                                                                    ("dark", .darkAqua, FileSigningPanel.width),
                                                                    ("narrow", .aqua, 420)]
            for (suffix, appearance, width) in variants {
                let host = NSHostingView(rootView: FileSigningPanel(coordinator: harness.coordinator, panelWidth: width)
                    .background(Color(nsColor: .windowBackgroundColor)))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: directory.appendingPathComponent("finder-panel-\(name)-\(suffix).png"))
            }
        }
        harness.presenter.onShow = { coordinator in
            await coordinator.waitForPhase(.confirming)
            render("1-pin")
            coordinator.pin = "123456"
            await coordinator.confirm()
            render("2-review")
            Task { @MainActor in
                await coordinator.waitUntil { coordinator.batchItems.first?.state == .signing }
                render("3-signing")
                await coordinator.waitUntil { coordinator.failureDecision != nil }
                render("4-failure")
                coordinator.decide(.continueBatch)
                await coordinator.waitForPhase(.finished)
                render("5-finished")
                coordinator.finish()
            }
            await coordinator.confirm()
        }
        _ = await harness.coordinator.run(files: files)
    }

    // MARK: - Helpers

    private struct Harness {
        let coordinator: FileSigningCoordinator
        let presenter: ScriptedFileSigningPresenter
        let notifier: RecordingFileSigningNotifier
        let provider: FakeFileSigningProvider
        let history: SignedDocumentStore
        let settings: AppSettingsStore
    }

    private func makeHarness(provider: FakeFileSigningProvider = FakeFileSigningProvider(),
                             preferences: AppSettings.SigningPreferences = .init()) -> Harness {
        let settings = makeSettingsStore()
        settings.settings.signingPreferences = preferences
        settings.settings.batchASiCPackaging = .perDocument
        let recent = RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults())
        let history = SignedDocumentStore(defaults: MemoryUserDefaults(), trash: { _ in })
        let presenter = ScriptedFileSigningPresenter()
        let notifier = RecordingFileSigningNotifier()
        let coordinator = FileSigningCoordinator(
            makeStore: { SigningSessionStore(signingProvider: provider, settingsStore: settings, recentDocumentStore: recent) },
            presenter: presenter, notifier: notifier, history: history)
        return Harness(coordinator: coordinator, presenter: presenter, notifier: notifier,
                       provider: provider, history: history, settings: settings)
    }

    private func makeService(_ harness: Harness) -> IntegrationService {
        let history = SignedDocumentStore(defaults: MemoryUserDefaults(), trash: { _ in })
        let web = WebSigningCoordinator(settingsStore: harness.settings, signedDocumentStore: history)
        let service = IntegrationService(settingsStore: harness.settings, coordinator: web, signedDocuments: history,
                                         directory: folder.appendingPathComponent("jobs"), engineAvailable: { true },
                                         signing: { _ in throw IntegrationError(code: "UNEXPECTED", message: "web signing") })
        service.fileSigning = harness.coordinator
        return service
    }

    /// The Quick Action sends no roots: the person picked the files in Finder.
    private var scopedToFolder = true

    private func request(_ method: String, _ args: [String: JSONValue]) -> IntegrationRequest {
        var values = args
        if scopedToFolder { values["roots"] = .array([.string(folder.path)]) }
        return IntegrationRequest(session: "finder-test", method: method, arguments: values)
    }

    private func terminal(_ service: IntegrationService, _ id: String) async throws -> JSONValue {
        for _ in 0..<400 {
            let value = try await service.execute(request("jobs.get", ["jobId": .string(id)]))
            if value["done"]?.bool == true { return value }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Job did not end")
        throw IntegrationError(code: "TIMEOUT", message: "Test deadline")
    }

    private func makePDF(_ name: String) -> URL {
        let url = folder.appendingPathComponent(name)
        let document = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
        document.insert(page, at: 0)
        _ = document.write(to: url)
        return url
    }
}

extension FileSigningCoordinator {
    func waitForPhase(_ phase: Phase) async {
        await waitUntil { self.phase == phase }
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
private final class ScriptedFileSigningPresenter: FileSigningPresenting {
    var onShow: (@MainActor (FileSigningCoordinator) async -> Void)?
    private(set) var hideCount = 0
    private(set) var returnedFocus: [Bool] = []
    private let handoff = NoHandoff()
    var middlewareInput: any MiddlewareInputHandoff { handoff }

    func show(coordinator: FileSigningCoordinator) {
        guard let onShow else { return }
        Task { @MainActor in await onShow(coordinator) }
    }

    func hide(returnFocus: Bool) {
        hideCount += 1
        returnedFocus.append(returnFocus)
    }

    private final class NoHandoff: MiddlewareInputHandoff {
        func begin() {}
        func end() {}
    }
}

@MainActor
private final class RecordingFileSigningNotifier: FileSigningNotifying {
    var allowed = true
    private(set) var posted: [(title: String, body: String, outputs: [URL])] = []

    func notifyFilesSigned(title: String, body: String, outputs: [URL]) async -> Bool {
        guard allowed else { return false }
        posted.append((title, body, outputs))
        return true
    }
}

private actor FakeFileSigningProvider: QualifiedSigningProviding {
    private let available: [SigningIdentityInfo]
    private let resolved: [SigningIdentityInfo]
    private let failing: Set<String>
    private let failure: SigningError
    private let delay: Duration?
    private var recorded: [SigningRequest] = []

    init(available: [SigningIdentityInfo]? = nil, resolved: [SigningIdentityInfo]? = nil, failing: Set<String> = [],
         failure: SigningError = .signingFailed("Karta odmietla podpis."), delay: Duration? = nil) {
        self.failure = failure
        self.delay = delay
        let identity = SigningIdentityInfo(id: EngineBridgeSigningProvider.certificateIdentityPrefix + "test",
                                           label: "Mgr. Test Advokát", issuerSummary: "Test")
        self.available = available ?? [identity]
        self.resolved = resolved ?? self.available
        self.failing = failing
    }

    func availableIdentities() async -> [SigningIdentityInfo] { available }
    func resolveIdentities(pin: String) async -> [SigningIdentityInfo]? { resolved }
    func inspectInputSignatures(in fileURLs: [URL]) async -> [URL: InputSignatureInspectionResult] {
        Dictionary(uniqueKeysWithValues: fileURLs.map { (EnginePaths.canonical($0), .completed(signatures: [])) })
    }

    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        recorded.append(request)
        if let delay { try? await Task.sleep(for: delay) }
        if failing.contains(request.filename ?? "") { throw failure }
        return SignedConversionResult(pdfData: request.pdfData,
                                      asicData: request.outputFormat == .attachedASIC ? Data([0x50, 0x4B, 0x03, 0x04]) : nil,
                                      signedAt: Date(), signatureLabel: "Mgr. Test Advokát", isLegallyBinding: false)
    }

    func requests() -> [SigningRequest] { recorded }
}

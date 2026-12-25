// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI
import XCTest
@testable import Chevron7App

@MainActor
final class GraphicSignatureSettingsTests: XCTestCase {
    private func ink() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 40, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.blue.setFill()
        NSRect(x: 10, y: 15, width: 50, height: 6).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func library() throws -> (root: URL, store: SignatureAssetStore, asset: SignatureAsset) {
        let root = makeTemporaryDirectory("signature-library")
        let file = root.appendingPathComponent("ink.png")
        try ink().write(to: file)
        let store = SignatureAssetStore(applicationSupportRoot: root)
        return (root, store, try store.importPNG(file))
    }

    func testNameBeingTypedSurvivesClosingTheWindow() throws {
        let (root, store, asset) = try library()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SignatureNameField(asset: asset, name: "Podpis 1", store: store) { _ in })
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        func field(in view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            return view as? NSTextField ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let text = try XCTUnwrap(field(in: window.contentView))
        XCTAssertTrue(window.makeFirstResponder(text))
        let editor = try XCTUnwrap(text.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Parafa", replacementRange: editor.selectedRange())
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        // No Return and no change of focus: the person just closes Settings.
        window.contentView = nil
        window.close()
        XCTAssertEqual(SignatureAssetStore(applicationSupportRoot: root).titles(for: [asset]), [asset.id: "Parafa"])
    }

    func testOnlyConsentForTheConnectedFolderStartsTheExchange() async throws {
        let (root, _, asset) = try library()
        let folders = try ["A", "B"].map { name in
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            return try PhoneOutputFolder.bookmark(url)
        }
        let sync = SignatureLibrarySync(applicationSupportRoot: root)
        let progress = MacInkProgress()
        for consent in ["", SignatureLibrarySync.key(for: folders[1])] {
            let selection = PhoneFolderSelection(bookmark: folders[0], consent: consent)
            await progress.refresh(selection, library: sync) { true }
            XCTAssertNil(progress.outcome(for: selection))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("A").path).isEmpty)
        }
        let approved = PhoneFolderSelection(bookmark: folders[0], consent: SignatureLibrarySync.key(for: folders[0]))
        await progress.refresh(approved, library: sync) { true }
        guard case .checked(let report, _) = progress.outcome(for: approved) else { return XCTFail("Not checked") }
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(try InkExchange.sync([], deleted: [], in: folders[0]).map(\.id), [asset.id])
        XCTAssertNil(progress.outcome(for: .init(bookmark: folders[1], consent: SignatureLibrarySync.key(for: folders[1]))))

        // The images cannot be opened although the folder itself resolves.
        let ink = root.appendingPathComponent("A/Grafické podpisy").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ink)
        await progress.refresh(approved, library: sync) { true }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ink)
        XCTAssertEqual(progress.outcome(for: approved), .failed(.unreachable))
    }

    func testTurningTheExchangeOnKeepsEarlierDeletionsOnThisMac() async throws {
        let (root, store, asset) = try library()
        let url = root.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let folder = try PhoneOutputFolder.bookmark(url)
        let sync = SignatureLibrarySync(applicationSupportRoot: root)
        let progress = MacInkProgress()
        let first = PhoneFolderSelection(bookmark: folder, consent: try await progress.consent(to: folder, library: sync))
        XCTAssertTrue(first.syncsInk)
        await progress.refresh(first, library: sync) { true }
        // Off, deleted here, and on again.
        try store.retire(asset)
        let second = PhoneFolderSelection(bookmark: folder, consent: try await progress.consent(to: folder, library: sync))
        await progress.refresh(second, library: sync) { true }
        guard case .checked(let report, _) = progress.outcome(for: second) else { return XCTFail("Not checked") }
        XCTAssertEqual(report.kept, 1)
        XCTAssertEqual(try InkExchange.sync([], deleted: [], in: folder).map(\.id), [asset.id])
        XCTAssertTrue(try store.listAssets().isEmpty)
    }

    /// The test bundle has no key, as a released app.
    func testNothingMentionsThePhoneWhileTheExchangeIsNotAvailable() {
        XCTAssertFalse(PhoneSync.isAvailable)
        for text in [SignatureRemoval.message(syncsWithPhone: false), SettingsSection.signatures.keywords] {
            XCTAssertFalse(text.localizedCaseInsensitiveContains("iphone"), text)
            XCTAssertFalse(text.localizedCaseInsensitiveContains("synchroniz"), text)
        }
        XCTAssertTrue(SignatureRemoval.message(syncsWithPhone: true).contains("z iPhonu a iPadu"))
        XCTAssertEqual(SettingsSection.search("moje podpisy", in: SettingsSection.allCases).first, .signatures)
        XCTAssertEqual(SettingsTarget(section: .signatures).pane, .signing)
    }

    func testStatusSaysPlainlyWhenTheImagesBesideTheDocumentsCannotBeReached() throws {
        let cloud = InkSyncState.Folder.connected(name: "iCloud Drive › Chevron7 PDF", besideDocuments: true)
        let custom = InkSyncState.Folder.connected(name: "Spoločný", besideDocuments: false)
        let failed = try XCTUnwrap(SignatureSyncRow.status(for: .init(folder: cloud, isOn: true, outcome: .failed(.unreachable))))
        XCTAssertTrue(failed.contains("hoci Dokumenty fungujú"))
        XCTAssertFalse(try XCTUnwrap(SignatureSyncRow.status(for: .init(folder: custom, isOn: true, outcome: .failed(.unreachable))))
            .contains("iCloud"))
        XCTAssertEqual(SignatureSyncRow.status(for: .init(folder: cloud, outcome: .failed(.unreachable))),
                       "Vypnuté. Nové obrázky zostávajú iba na tomto Macu.")
        XCTAssertTrue(SignatureSyncRow.consent(for: cloud).contains("do vášho iCloudu"))
        XCTAssertTrue(SignatureSyncRow.consent(for: custom).contains("do priečinka „Spoločný“"))
        XCTAssertEqual(InkSyncState.folder(for: Data()), InkSyncState.Folder.none)
        XCTAssertEqual(InkSyncState.folder(for: Data([1, 2, 3])), .unavailable)
    }
}

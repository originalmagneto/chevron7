// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI
import XCTest
@testable import Chevron7App

/// Render actual settings content without AppStorage or on-device status probes.
/// cacheDisplay cannot composite the native sidebar's vibrancy, so capture the
/// remaining column at both window widths, excluding the 220-point sidebar.
@MainActor
final class SettingsHarmonySnapshotTests: XCTestCase {
    func testRenderAssistants() throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render Settings.")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("settings", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [true, false] {
            for client in AssistantClient.allCases {
                let screen = AssistantSettingsPane(client: client, previewDirect: true)
                try captureAppScreen(screen, named: "plugins-\(client.id)", dark: dark,
                                     size: NSSize(width: 540, height: 610), in: output)
            }
            let stale = AssistantStatus(state: .installed, version: "1.39.2", updateVersion: "1.39.3", mcp: true, direct: true)
            try captureAppScreen(AssistantSettingsPane(previewStatus: stale), named: "update", dark: dark,
                                 size: NSSize(width: 540, height: 610), in: output)
            for width in [320, 460] {
                let banner = AssistantUpdateBanner(client: width == 320 ? .claude : .codex,
                                                   version: "1.39.2", target: "1.39.3", dismiss: {})
                try captureAppScreen(banner, named: "banner-\(width)", dark: dark,
                                     size: NSSize(width: CGFloat(width), height: 72), in: output)
            }
            let ready = AssistantStatus(state: .installed, version: "1.39.2", mcp: true)
            let partial = AssistantStatus(state: .installed, version: "1.1.0", updateVersion: "1.39.3", mcp: true,
                                          missingSkills: ["qes", "qts", "pdfa"])
            try captureAppScreen(AssistantSettingsPane(previewStatus: ready), named: "ready", dark: dark,
                                 size: NSSize(width: 540, height: 610), in: output)
            try captureAppScreen(AssistantSettingsPane(client: .claude, previewStatus: partial),
                                 named: "partial", dark: dark, size: NSSize(width: 540, height: 680), in: output)
            try captureAppScreen(AssistantSettingsPane(), named: "manual", dark: dark,
                                 size: NSSize(width: 540, height: 560), in: output)
        }
    }

    func testRenderSettings() throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render Settings.")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("settings", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let store = makeSettingsStore()
        store.settings.aiMode = .builtInOnDevice
        for dark in [false, true] {
            for pane in SettingsPane.allCases {
                for advanced in [false, true] {
                    let screen = SettingsDetail(pane: pane, settingsStore: store, showAdvanced: advanced)
                        .environment(store.ezzkAccountController)
                    let size = advanced ? NSSize(width: 540, height: 560) : NSSize(width: 680, height: 640)
                    try captureAppScreen(screen, named: "\(pane.rawValue)-\(Int(size.width))", dark: dark, size: size, in: output)
                }
            }
            let libraryRoot = output.appendingPathComponent("library-\(UUID().uuidString)")
            let library = SignatureAssetStore(applicationSupportRoot: libraryRoot)
            defer { try? FileManager.default.removeItem(at: libraryRoot) }
            for text in ["J. Testovací", "Ján T.", "JT"] { _ = try library.importImage(try inkPNG(text, in: output)) }
            for width in [540, 680] {
                try captureAppScreen(Form { SignatureLibrarySection(store: library) }.settingsForm(),
                                     named: "signature-library-\(width)", dark: dark,
                                     size: NSSize(width: CGFloat(width), height: 420), in: output)
            }
            let populated = makeSettingsStore()
            let profile = AdvocateProfile(fullName: "Mgr. Ján Testovací", officeName: "Skúšobná kancelária")
            populated.settings.profiles = [profile]
            populated.settings.activeProfileID = profile.id
            try captureAppScreen(ProfileSettingsPane(settingsStore: populated), named: "profile-filled", dark: dark,
                        size: NSSize(width: 540, height: 560), in: output)
            try captureAppScreen(FinderGuideSheet(onClose: {}), named: "finder-guide", dark: dark,
                        size: NSSize(width: 520, height: 460), in: output)
            try captureAppScreen(ChromeGuideSheet(onClose: {}), named: "chrome-guide", dark: dark,
                        size: NSSize(width: 560, height: 620), in: output)
            try captureAppScreen(EidentitaSetupSheet(settingsStore: store, onClose: {}), named: "identity-setup", dark: dark,
                        size: NSSize(width: 560, height: 620), in: output)
            try captureAppScreen(QualifiedValidationServiceSheet(onAdd: { _ in }), named: "validation-service", dark: dark,
                        size: NSSize(width: 460, height: 332), in: output)
        }
    }

    private func inkPNG(_ text: String, in folder: URL) throws -> URL {
        let image = NSImage(size: NSSize(width: 260, height: 90), flipped: false) { rect in
            (text as NSString).draw(in: rect.insetBy(dx: 12, dy: 14), withAttributes: [
                .font: NSFont(name: "Snell Roundhand", size: 44) ?? .systemFont(ofSize: 44),
                .foregroundColor: NSColor(red: 0.1, green: 0.15, blue: 0.5, alpha: 1)])
            return true
        }
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init))
        let url = folder.appendingPathComponent("ink-input.png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        return url
    }
}

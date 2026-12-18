// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI
import XCTest
@testable import Chevron7App

/// A test runner has no bundle icon. Borrow the packaged mark for the capture.
@MainActor
func installSnapshotAppIcon() throws -> NSImage? {
    let app = NSApplication.shared
    let previous = app.applicationIconImage
    let icon = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Assets/Chevron7.icns")
    app.applicationIconImage = try XCTUnwrap(NSImage(contentsOf: icon))
    return previous
}

/// Renders every step of the first-launch guide to PNG, light and dark, at the window's
/// default size and at its narrowest. Runs only when `CHEVRON7_SNAPSHOT_DIR` names an
/// output folder. The status is synthetic and the buttons do nothing: no browser, Finder,
/// Safari or default app of this Mac is read or changed.
@MainActor
final class OnboardingSnapshotTests: XCTestCase {
    private enum Scheme: CaseIterable {
        case light, dark
        var suffix: String { self == .light ? "light" : "dark" }
        var appearance: NSAppearance? { NSAppearance(named: self == .light ? .aqua : .darkAqua) }
    }

    /// A Mac halfway there: Safari's extension off, Chrome found without the host, the
    /// Quick Action on, the preview on, `.asice` opened by another app.
    private static let partly = OnboardingStatus(
        safariExtension: .disabled, safariBridgeNeedsAttention: false,
        chromium: .notInstalled(browsers: [.chrome, .edge]), hasChromeHost: true, hasChromeStore: true,
        quickAction: .visible, verifyService: .available, quickLook: .enabled,
        containerHandler: "Podpisovač", containerIsDefault: false)

    /// Everything switched on.
    private static let done = OnboardingStatus(
        safariExtension: .enabled, safariBridgeNeedsAttention: false,
        chromium: .installed(browsers: [.chrome, .edge]), hasChromeHost: true, hasChromeStore: true,
        quickAction: .visible, verifyService: .available, quickLook: .enabled,
        containerHandler: "Chevron7", containerIsDefault: true)

    func testRenderEveryStep() throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the guide.")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("onboarding", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let previousIcon = try installSnapshotAppIcon()
        defer { NSApplication.shared.applicationIconImage = previousIcon }
        let sizes = [("680", OnboardingView.defaultSize), ("480", NSSize(width: 480, height: 560))]
        for step in Onboarding.Step.allCases {
            for (label, size) in sizes {
                for scheme in Scheme.allCases {
                    render(status: Self.partly, step: step, name: "\(step.rawValue)-\(label)", scheme: scheme,
                           size: size, to: output)
                }
            }
        }
        // Just above the breakpoint the content column is at its narrowest.
        for step in [Onboarding.Step.welcome, .finder] {
            for scheme in Scheme.allCases {
                render(status: Self.partly, step: step, name: "\(step.rawValue)-610", scheme: scheme,
                       size: NSSize(width: 610, height: 600), to: output)
            }
        }
        for step in [Onboarding.Step.welcome, .safari, .finder] {
            for scheme in Scheme.allCases {
                render(status: Self.done, step: step, name: "\(step.rawValue)-done", scheme: scheme,
                       size: sizes[0].1, to: output)
            }
        }
    }

    func testRenderGeneralSettingsRestartButton() throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the guide.")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("onboarding", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let settings = makeSettingsStore()
        for scheme in Scheme.allCases {
            renderView(GeneralSettingsPane(settingsStore: settings).environment(settings.ezzkAccountController),
                       name: "settings-general", scheme: scheme, size: NSSize(width: 640, height: 420), to: output)
        }
    }

    /// Renders a step, growing the capture until the whole page shows so a capture never hides
    /// what the window would cut off. Returns how far the page overflowed the requested size.
    @discardableResult
    private func render(status: OnboardingStatus, step: Onboarding.Step, name: String, scheme: Scheme,
                        size: NSSize, to directory: URL) -> CGFloat {
        var reported: CGFloat = 0
        var view = OnboardingView(status: status, startAt: step, actions: .inert(status), onClose: {})
        view.onOverflow = { reported = $0 }
        renderView(view, name: name, scheme: scheme, size: size, hiddenTitleBar: true, to: directory)
        // The tall render below reports again, so keep what the requested size reported.
        let overflow = reported
        if overflow > 0.5 {
            let tall = NSSize(width: size.width, height: size.height + overflow.rounded(.up))
            renderView(view, name: name, scheme: scheme, size: tall, hiddenTitleBar: true, to: directory)
        }
        return overflow
    }

    /// Every step fits the guide's default window without scrolling.
    func testEveryStepFitsTheDefaultWindow() throws {
        let previousIcon = try installSnapshotAppIcon()
        defer { NSApplication.shared.applicationIconImage = previousIcon }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("onboarding-fit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for status in [Self.partly, Self.done] {
            for step in status.steps {
                let overflow = render(status: status, step: step, name: step.rawValue, scheme: .light,
                                      size: OnboardingView.defaultSize, to: directory)
                XCTAssertLessThanOrEqual(overflow, 0, "\(step) runs \(overflow) pt past the default window")
            }
        }
    }

    /// `hiddenTitleBar` lays the view out as the guide's window does, under a transparent
    /// title bar, so the top safe area matches. The window controls themselves are not drawn.
    private func renderView<V: View>(_ content: V, name: String, scheme: Scheme,
                                     size: NSSize, hiddenTitleBar: Bool = false, to directory: URL) {
        let view = content
            .frame(width: size.width, height: size.height)
            // cacheDisplay draws the view, not the window behind it.
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let style: NSWindow.StyleMask = hiddenTitleBar ? [.titled, .fullSizeContentView] : [.titled]
        let window = NSWindow(contentRect: host.frame, styleMask: style, backing: .buffered, defer: false)
        if hiddenTitleBar {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        }
        window.isReleasedWhenClosed = false
        window.appearance = scheme.appearance
        host.appearance = scheme.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        scheme.appearance?.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        try? bitmap.representation(using: .png, properties: [:])?
            .write(to: directory.appendingPathComponent("\(name)-\(scheme.suffix).png"))
        window.contentView = nil
        window.close()
    }
}

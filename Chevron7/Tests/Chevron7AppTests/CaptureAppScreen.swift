// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI
import XCTest
@testable import Chevron7App

@MainActor
func captureAppScreen<V: View>(_ screen: V, named name: String, dark: Bool, size: NSSize, in folder: URL) throws {
    let view = screen
        .environment(\.settingsReadDeviceStatus, false)
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer {
        window.contentView = nil
        window.close()
    }
    let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
    window.appearance = appearance
    host.appearance = appearance
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
    let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try image.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
}

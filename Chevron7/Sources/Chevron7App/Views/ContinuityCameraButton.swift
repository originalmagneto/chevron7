// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import SwiftUI
import UniformTypeIdentifiers

/// "Z iPhonu…" and "Naskenovať iPhonom…": Continuity Camera's own menu (scan documents, take a photo) under a
/// button. The button itself is the Services requestor, so what the iPhone or iPad
/// returns comes back to it and never to another view. A scan arrives as a PDF, a photo
/// as an image that becomes a one-page PDF. SwiftUI gives it the size from `.controlSize`.
/// The same menu always offers the guide for connecting a device, also when macOS finds none.
struct ContinuityCameraButton: View {
    let title: String
    var help = "Naskenujte listinu iPhonom alebo iPadom prihláseným do toho istého Apple účtu."
    let onImport: (Data) -> Void
    @State private var connecting = false

    var body: some View {
        ContinuityCameraControl(title: title, help: help, onImport: onImport) { connecting = true }
            .sheet(isPresented: $connecting) { DeviceConnectionSheet() }
    }
}

struct ContinuityCameraControl: NSViewRepresentable {
    let title: String
    var help = ""
    let onImport: (Data) -> Void
    let onConnect: () -> Void

    func makeNSView(context: Context) -> ContinuityCameraNSButton {
        ContinuityCameraNSButton.registerReturnTypes()
        let button = ContinuityCameraNSButton(title: title, target: nil, action: nil)
        button.target = button
        button.action = #selector(ContinuityCameraNSButton.showDevices(_:))
        button.bezelStyle = .push
        button.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.toolTip = help
        button.onImport = onImport
        button.onConnect = onConnect
        return button
    }

    func updateNSView(_ button: ContinuityCameraNSButton, context: Context) {
        button.title = title
        button.isEnabled = context.environment.isEnabled
        button.onImport = onImport
        button.onConnect = onConnect
    }
}

@MainActor
final class ContinuityCameraNSButton: NSButton, @preconcurrency NSServicesMenuRequestor {
    static let returnTypes: [NSPasteboard.PasteboardType] = [
        .pdf, .tiff, .png,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier)
    ]
    private static var registered = false

    /// Continuity Camera offers its items only for return types the app registered.
    static func registerReturnTypes() {
        guard !registered else { return }
        registered = true
        NSApp.registerServicesMenuSendTypes([], returnTypes: returnTypes)
    }

    var onImport: ((Data) -> Void)?
    var onConnect: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    /// AppKit adds the nearby devices and their actions only to a contextual menu, so this must not be
    /// `NSMenu.popUp(positioning:at:in:)`. It asks the first responder, so the button becomes it first.
    @objc func showDevices(_ sender: Any?) {
        guard let window else { return }
        window.makeFirstResponder(self)
        let below = convert(NSPoint(x: 0, y: isFlipped ? bounds.height + 4 : -4), to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: below, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        NSMenu.popUpContextMenu(deviceMenu(), with: event, for: self)
    }

    /// Holds only our own item, which must always work, also without a device nearby. An item carrying
    /// `importFromDeviceIdentifier` here would stay dimmed and stop AppKit from adding the devices.
    func deviceMenu() -> NSMenu {
        let menu = NSMenu()
        let connect = NSMenuItem(title: "Prepojiť iPhone alebo iPad…", action: #selector(connectDevice(_:)), keyEquivalent: "")
        connect.target = self
        menu.addItem(connect)
        return menu
    }

    @objc func connectDevice(_ sender: Any?) { onConnect?() }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, let returnType, Self.returnTypes.contains(returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pasteboard: NSPasteboard) -> Bool {
        guard let pdf = Self.pdfData(from: pasteboard) else { return false }
        onImport?(pdf)
        return true
    }

    func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }

    /// A scanned PDF as it came; a photo as a one-page PDF.
    nonisolated static func pdfData(from pasteboard: NSPasteboard) -> Data? {
        if let pdf = pasteboard.data(forType: .pdf), pdf.starts(with: Data("%PDF".utf8)) { return pdf }
        for type in [NSPasteboard.PasteboardType.tiff, .png,
                     NSPasteboard.PasteboardType(UTType.jpeg.identifier),
                     NSPasteboard.PasteboardType(UTType.heic.identifier)] {
            if let data = pasteboard.data(forType: type),
               let pdf = ImageToPDFConverter.pdf(fromImageData: data) {
                return pdf
            }
        }
        return nil
    }
}

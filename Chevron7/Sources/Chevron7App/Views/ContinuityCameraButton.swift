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
struct ContinuityCameraButton: NSViewRepresentable {
    let title: String
    let onImport: (Data) -> Void

    func makeNSView(context: Context) -> ContinuityCameraNSButton {
        ContinuityCameraNSButton.registerReturnTypes()
        let button = ContinuityCameraNSButton(title: title, target: nil, action: nil)
        button.target = button
        button.action = #selector(ContinuityCameraNSButton.showDevices(_:))
        button.bezelStyle = .push
        button.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.toolTip = "Naskenujte listinu iPhonom alebo iPadom prihláseným do toho istého Apple účtu."
        button.onImport = onImport
        return button
    }

    func updateNSView(_ button: ContinuityCameraNSButton, context: Context) {
        button.title = title
        button.isEnabled = context.environment.isEnabled
        button.onImport = onImport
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

    override var acceptsFirstResponder: Bool { true }

    /// AppKit fills the item carrying `importFromDeviceIdentifier` with the nearby devices
    /// and their actions; it asks the first responder, so the button becomes it first.
    @objc func showDevices(_ sender: Any?) {
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        let item = NSMenuItem(title: "Importovať z iPhonu alebo iPadu", action: nil, keyEquivalent: "")
        item.identifier = NSMenuItem.importFromDeviceIdentifier
        menu.addItem(item)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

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

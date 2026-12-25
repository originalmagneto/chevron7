// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit

/// Saves a scan from the iPhone where the person chooses. The scan is the only copy, so it is
/// given up only after the person says so.
@MainActor
struct ScanSaver {
    /// Nil when the person cancelled the panel.
    var choose: @MainActor (_ name: String, _ prompt: String) async -> URL?
    /// True when the scan may be thrown away.
    var discards: @MainActor () async -> Bool
    var report: @MainActor (_ message: String) async -> Void

    /// The same form as on the iPhone.
    static func name(_ date: Date = Date()) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "Sken %d. %d. %d %02d.%02d.pdf", parts.day ?? 1, parts.month ?? 1, parts.year ?? 0,
                      parts.hour ?? 0, parts.minute ?? 0)
    }

    func save(_ pdf: Data, named name: String, prompt: String = "Vyberte, kam sa sken uloží.") async -> URL? {
        while true {
            if let file = await choose(name, prompt) {
                do {
                    try pdf.write(to: file, options: .atomic)
                    DocumentLibrary.noteOwn(file)
                    return file
                } catch {
                    await report(error.localizedDescription)
                }
            } else if await discards() {
                return nil
            }
        }
    }

    static let panels = ScanSaver(
        choose: { name, prompt in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = name
            panel.message = prompt
            let response = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
            return response == .OK ? panel.url : nil
        },
        discards: {
            let alert = NSAlert()
            alert.messageText = "Zahodiť sken?"
            alert.informativeText = "Sken ešte nie je uložený. Po zahodení ho nebude možné obnoviť."
            alert.addButton(withTitle: "Uložiť…")
            alert.addButton(withTitle: "Zahodiť").hasDestructiveAction = true
            return await show(alert) == .alertSecondButtonReturn
        },
        report: { message in
            let alert = NSAlert()
            alert.messageText = "Sken sa nepodarilo uložiť."
            alert.informativeText = message
            _ = await show(alert)
        })

    /// The app may be in the background while the iPhone scans, and then it has no key window.
    private static var window: NSWindow? {
        NSApp.orderedWindows.first { $0.isVisible && AppDelegate.isMainWindow($0) }
    }

    private static func show(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

extension DocumentShelf {
    /// Adds the scan to the shared folder. When that fails, the person can save it elsewhere.
    func addScan(_ pdf: Data, named name: String = ScanSaver.name(),
                 temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                 saver: ScanSaver = .panels) async {
        if await addThroughFile(pdf, named: name, temporaryDirectory: temporaryDirectory) { return }
        _ = await saver.save(pdf, named: name, prompt: "Sken sa nepodarilo pridať do Dokumentov. Vyberte, kam sa uloží.")
    }

    /// The shelf adds files, not bytes. This one goes away whatever happens.
    private func addThroughFile(_ pdf: Data, named name: String, temporaryDirectory: URL) async -> Bool {
        guard let file = DroppedFileURL.temporaryFile(named: name, in: temporaryDirectory) else { return false }
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        do { try pdf.write(to: file) } catch { return false }
        return await add([file])
    }
}

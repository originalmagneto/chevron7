// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import Chevron7Kit
import Chevron7WebBridge

/// The Chrome extension as Settings shows it: the host manifest Chevron7 writes
/// into each Chromium browser's folder on request, and the unpacked extension the
/// person loads once from the app bundle.
enum ChromiumIntegration {
    /// Where the host manifest stands across the browsers on this Mac.
    enum Summary: Equatable {
        /// No supported Chromium browser has a user data folder.
        case noBrowser
        case notInstalled(browsers: [ChromiumBrowser])
        /// Installed for every browser found.
        case installed(browsers: [ChromiumBrowser])
        /// Some manifest names another copy of Chevron7 or is missing for a browser
        /// installed later; another click on Install fixes it.
        case needsUpdate(browsers: [ChromiumBrowser])

        init(_ entries: [ChromiumNativeHostInstaller.Entry]) {
            var browsers: [ChromiumBrowser] = []
            for entry in entries where !browsers.contains(entry.browser) { browsers.append(entry.browser) }
            if entries.isEmpty {
                self = .noBrowser
            } else if entries.allSatisfy({ $0.state == .installed }) {
                self = .installed(browsers: browsers)
            } else if entries.allSatisfy({ $0.state == .missing }) {
                self = .notInstalled(browsers: browsers)
            } else {
                self = .needsUpdate(browsers: browsers)
            }
        }

        /// Installed and pointing at this copy for every browser found.
        var isCurrent: Bool {
            if case .installed = self { true } else { false }
        }

        var isInstalled: Bool {
            switch self {
            case .installed, .needsUpdate: true
            case .noBrowser, .notInstalled: false
            }
        }

        var text: String {
            switch self {
            case .noBrowser:
                "Nenašiel sa Chrome, Edge, Brave, Arc ani Vivaldi."
            case .notInstalled(let browsers):
                "Prepojenie nie je nainštalované. Nájdené: \(Self.names(browsers))."
            case .installed(let browsers):
                "Prepojenie je nainštalované pre \(Self.names(browsers))."
            case .needsUpdate(let browsers):
                "Prepojenie treba obnoviť, Chevron7 sa presunul alebo pribudol prehliadač. Nájdené: \(Self.names(browsers))."
            }
        }

        private static func names(_ browsers: [ChromiumBrowser]) -> String {
            browsers.map(\.displayName).joined(separator: ", ")
        }
    }

    static var hostExecutable: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/chevron7-browser-host")
    }

    static var extensionFolder: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("ChromeExtension", isDirectory: true)
    }

    /// The Chrome Web Store page once the extension is published there.
    static var storeURL: URL? {
        ProductIdentity.chromeWebStoreURL.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
    }

    static var hasHost: Bool { FileManager.default.isExecutableFile(atPath: hostExecutable.path) }

    static var hasExtension: Bool {
        guard let folder = extensionFolder else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path)
    }

    static var installer: ChromiumNativeHostInstaller {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ChromiumNativeHostInstaller(applicationSupport: support)
    }

    static func currentSummary() -> Summary {
        Summary(installer.status(hostExecutable: hostExecutable))
    }

    /// Writes the manifest; the message for the person, nil on success.
    static func install() -> String? {
        do {
            let written = try installer.install(hostExecutable: hostExecutable)
            return written.isEmpty ? "Nenašiel sa žiadny podporovaný prehliadač." : nil
        } catch ChromiumNativeHostInstaller.InstallError.transientHostPath {
            return "Chevron7 beží z disku DMG alebo z Koša. Presuňte ho do priečinka Applications a spustite ho znova."
        } catch {
            return "Prepojenie sa nepodarilo nainštalovať: \(error.localizedDescription)"
        }
    }

    /// Adds the extension from the Chrome Web Store in one step. The store copy
    /// reaches the app only through the host manifest, so this writes or refreshes
    /// it first and opens the store page only when that worked. The message for
    /// the person, nil when the page opened.
    static func addFromStore() -> String? {
        guard let store = storeURL else { return nil }
        if !currentSummary().isCurrent, let problem = install() { return problem }
        NSWorkspace.shared.open(store)
        return nil
    }

    static func remove() -> String? {
        do {
            try installer.remove()
            return nil
        } catch {
            return "Prepojenie sa nepodarilo odstrániť: \(error.localizedDescription)"
        }
    }

    /// Shows the bundled extension in Finder, in front, so the person can drag it
    /// onto the extensions page. The folder sits inside the app bundle, where
    /// activateFileViewerSelecting selects it but leaves Finder behind Chevron7.
    /// Opening the parent with activation brings Finder forward; the folder is
    /// then selected in that window.
    static func revealExtension() {
        guard let folder = extensionFolder else { return }
        let parent = folder.deletingLastPathComponent()
        guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") else {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([parent], withApplicationAt: finder, configuration: configuration) { _, _ in
            Task { @MainActor in
                NSWorkspace.shared.selectFile(folder.path, inFileViewerRootedAtPath: parent.path)
            }
        }
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import Foundation
import UniformTypeIdentifiers
import os

/// Where an app copy lies, for the checks that only the installed copy should make.
enum InstalledCopy {
    /// True for a copy that carries the Quick Look preview (a release or `install` build)
    /// and lies where a person keeps it: not a development build, Sparkle's unpacked
    /// update, a translocated copy or one on a mounted disk image.
    static func isInstalled(bundle: Bundle = .main) -> Bool {
        guard FileManager.default.fileExists(atPath: QuickLookExtensionRegistration.appexURL(in: bundle).path) else {
            return false
        }
        let readOnly = (try? bundle.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        return DuplicateAppCopies.scansFrom(runningPath: bundle.bundleURL.path, isOnReadOnlyVolume: readOnly)
    }
}

/// Keeps Finder's Quick Look on this copy's preview extension.
///
/// An update replaces the app in place, an older copy may have registered its own
/// extension, and a copy that is gone can stay registered (the Safari extension did,
/// see `WebBridgeAgentService`). At every launch of the installed copy this asks
/// pluginkit where the preview is registered, adds this copy's when it is missing or
/// registered with another version (an update replaces the bundle at the same path), and
/// drops registrations whose files no longer exist. Other copies that still exist are
/// left to `DuplicateAppCopies`, which offers to trash them.
enum QuickLookExtensionRegistration {
    static let identifier = "\(ProductIdentity.bundleIdentifier).QuickLook"
    static let appexName = "Chevron7QuickLook.appex"

    struct Plan: Equatable {
        var register: Bool
        var remove: [String]
    }

    struct Entry: Equatable {
        var path: String
        var version: String?
    }

    private static let log = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "quicklook")

    static func appexURL(in bundle: Bundle = .main) -> URL {
        bundle.bundleURL.appendingPathComponent("Contents/PlugIns/\(appexName)")
    }

    /// Entries from `pluginkit -m -D -v -i <id>`, whose lines carry the version in
    /// parentheses and end in a tab and the path:
    /// `     app.slovensko.chevron7.QuickLook(1.26.0)\t<uuid>\t<date>\t/Applications/…appex`.
    static func registeredEntries(pluginkitOutput: String) -> [Entry] {
        let marker = identifier + "("
        return pluginkitOutput.split(whereSeparator: \.isNewline).compactMap { line in
            guard let start = line.range(of: marker),
                  let path = line.split(separator: "\t").last?.trimmingCharacters(in: .whitespaces),
                  path.hasPrefix("/") else { return nil }
            let rest = line[start.upperBound...]
            let version = rest.firstIndex(of: ")").map { String(rest[..<$0]) }
            return Entry(path: path, version: version)
        }
    }

    static func plan(registered: [Entry], own: String, ownVersion: String?,
                     exists: (String) -> Bool) -> Plan {
        let own = normalized(own)
        var seen: Set<String> = []
        var current = false
        var remove: [String] = []
        for entry in registered {
            let path = normalized(entry.path)
            if path == own, entry.version == ownVersion { current = true }
            if seen.insert(path).inserted, path != own, !exists(path) { remove.append(path) }
        }
        return Plan(register: !current, remove: remove)
    }

    /// Runs off the main thread; a launch from a portal request skips it.
    static func ensureRegistered(launchMode: AppLaunchMode = .current, bundle: Bundle = .main) {
        guard launchMode == .normal, InstalledCopy.isInstalled(bundle: bundle) else { return }
        let appex = appexURL(in: bundle).path
        let version = (NSDictionary(contentsOfFile: appex + "/Contents/Info.plist") as? [String: Any])?[
            "CFBundleShortVersionString"] as? String
        Task.detached(priority: .utility) {
            let output = runPluginkit(["-m", "-D", "-v", "-i", identifier]) ?? ""
            let plan = plan(registered: registeredEntries(pluginkitOutput: output), own: appex,
                            ownVersion: version, exists: { FileManager.default.fileExists(atPath: $0) })
            for path in plan.remove {
                _ = runPluginkit(["-r", path])
                log.info("Quick Look preview of a removed copy unregistered: \(path, privacy: .public)")
            }
            if plan.register {
                _ = runPluginkit(["-a", appex])
                log.info("Quick Look preview registered: \(appex, privacy: .public)")
            }
        }
    }

    @discardableResult
    private static func runPluginkit(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    private static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// Which app opens ASiC-E containers: a double click, and Quick Look's "Open with …".
///
/// macOS keeps the person's choice, and another signing app may have claimed `.asice`
/// first, so Chevron7 never takes it over silently. The installed copy asks once after it
/// is installed and once after each update while another app opens containers, unless
/// the person said not to ask again. Settings ▸ Safari, Chrome a Finder can change it any time.
enum ContainerDefaultApp {
    static let fileExtension = "asice"
    static let ownTypeIdentifier = "org.autogram.asice"
    static let declinedKey = "containerDefaultApp.declined"
    static let offeredVersionKey = "containerDefaultApp.offeredVersion"

    /// Every declared type for `.asice`: the type is whichever app declared it first
    /// (Podpisuj exports its own, Chevron7 and Autogram import `org.autogram.asice`).
    static func contentTypes() -> [UTType] {
        var types = UTType.types(tag: fileExtension, tagClass: .filenameExtension, conformingTo: nil)
            .filter { !$0.isDynamic }
        if let own = UTType(ownTypeIdentifier), !types.contains(own) { types.append(own) }
        return types
    }

    /// The app that opens a type, nil when none does.
    static func handler(for type: UTType) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: type)
    }

    static func isDefault(handlerIdentifiers: [String?], own: String?) -> Bool {
        guard let own, !handlerIdentifiers.isEmpty else { return false }
        return handlerIdentifiers.allSatisfy { $0 == own }
    }

    static func isDefault(bundle: Bundle = .main) -> Bool {
        let identifiers = contentTypes().map { handler(for: $0).flatMap { Bundle(url: $0)?.bundleIdentifier } }
        return isDefault(handlerIdentifiers: identifiers, own: bundle.bundleIdentifier)
    }

    /// The name of the app that opens `.asice` now, for Settings and the question.
    static func currentHandlerName() -> String? {
        guard let type = UTType(filenameExtension: fileExtension), let url = handler(for: type) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func shouldOffer(isDefault: Bool, isRegularLaunch: Bool, isInstalledCopy: Bool,
                            declined: Bool, offeredVersion: String?, version: String?) -> Bool {
        guard let version, !isDefault, isRegularLaunch, isInstalledCopy, !declined else { return false }
        return offeredVersion != version
    }

    /// macOS answers a switch the person declined, or one it refuses to make for another app,
    /// with userCanceledErr (-128) under NSCocoaErrorDomain 256 (seen on macOS 27.3). That is no
    /// failure to report.
    static func isCancellation(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSUserCancelledError { return true }
        if error.domain == NSOSStatusErrorDomain, error.code == Int(userCanceledErr) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isCancellation) ?? false
    }

    @MainActor
    static func makeDefault(bundle: Bundle = .main) async throws {
        for type in contentTypes() {
            try await NSWorkspace.shared.setDefaultApplication(at: bundle.bundleURL, toOpen: type)
        }
    }

    static func question(currentHandler: String?) -> (title: String, detail: String) {
        let current = currentHandler.map { "Súbory .asice teraz otvára \($0). " } ?? ""
        return ("Otvárať kontajnery ASiC-E v Chevron7?",
                current + "Chevron7 ich otvorí dvojklikom a v náhľade medzerníkom ponúkne „Otvoriť v Chevron7“. "
                    + "Zmeniť to môžete v Nastaveniach, časť Safari, Chrome a Finder.")
    }

    /// Asks after the first launch of an installed copy and after each update, as a sheet
    /// on the main window. It stays quiet while a signature, an authorization, a browser
    /// request or an EZZK submission is under way, when the launch opened documents, and
    /// while another window or sheet has the focus; the version counts as asked only once
    /// the person answered, so a skipped launch asks at the next one.
    @MainActor
    static func offerIfNeeded(isBusy: () -> Bool, defaults: UserDefaults = .standard, bundle: Bundle = .main,
                              launchMode: AppLaunchMode = .current) async {
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        guard shouldOffer(isDefault: isDefault(bundle: bundle),
                          isRegularLaunch: launchMode == .normal && NSApp.activationPolicy() == .regular,
                          isInstalledCopy: InstalledCopy.isInstalled(bundle: bundle),
                          declined: defaults.bool(forKey: declinedKey),
                          offeredVersion: defaults.string(forKey: offeredVersionKey),
                          version: version),
              !isBusy(), !AppDelegate.openedDocumentsThisLaunch, NSApp.isActive,
              let window = NSApp.keyWindow, AppDelegate.isMainWindow(window), window.attachedSheet == nil
        else { return }

        let text = question(currentHandler: currentHandlerName())
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.detail
        alert.addButton(withTitle: "Otvárať v Chevron7")
        alert.addButton(withTitle: "Teraz nie")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Nepýtať sa znova"
        let response = await alert.beginSheetModal(for: window)
        defaults.set(version, forKey: offeredVersionKey)
        if alert.suppressionButton?.state == .on {
            defaults.set(true, forKey: declinedKey)
        }
        guard response == .alertFirstButtonReturn else { return }
        do {
            try await makeDefault(bundle: bundle)
        } catch where !isCancellation(error) {
            let failure = NSAlert()
            failure.messageText = "Predvolenú aplikáciu sa nepodarilo zmeniť."
            failure.informativeText = error.localizedDescription
                + " Skúste to v Nastaveniach, časť Safari, Chrome a Finder, alebo vo Finderi cez Informácie ▸ Otvoriť v aplikácii."
            _ = await failure.beginSheetModal(for: window)
        } catch {}
    }
}

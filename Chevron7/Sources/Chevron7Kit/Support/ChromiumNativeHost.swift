// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Chevron7Identity

/// A Chromium browser that looks up native messaging hosts in its own folder.
///
/// Spike: nothing calls this yet. Chrome, Edge, Brave, Vivaldi and Arc read
/// `<user data>/NativeMessagingHosts/<host name>.json` for the current user, so
/// one host executable serves them all through one manifest per browser.
public enum ChromiumBrowser: String, CaseIterable, Sendable {
    case chrome, chromeBeta, chromeCanary, chromium, edge, brave, vivaldi, arc

    /// The browser's user data folder below `~/Library/Application Support`.
    public var userDataPath: String {
        switch self {
        case .chrome: "Google/Chrome"
        case .chromeBeta: "Google/Chrome Beta"
        case .chromeCanary: "Google/Chrome Canary"
        case .chromium: "Chromium"
        case .edge: "Microsoft Edge"
        case .brave: "BraveSoftware/Brave-Browser"
        case .vivaldi: "Vivaldi"
        case .arc: "Arc/User Data"
        }
    }
}

/// Writes the native messaging host manifest that points Chromium browsers at the
/// host inside the app bundle.
///
/// The app would call it at launch. A Sparkle update replaces the bundle at the same
/// path, so the manifest stays valid; a moved app rewrites it on its next launch.
/// A manifest is written only for a browser whose user data folder exists, and never
/// for a bundle that runs from a place it will not stay (App Translocation, the
/// Trash, Sparkle's staging folder).
public struct ChromiumNativeHostInstaller: Sendable {
    public enum Outcome: Equatable, Sendable {
        case written(URL)
        case unchanged(URL)
        case browserAbsent(ChromiumBrowser)
    }

    public enum InstallError: Error, Equatable {
        case relativeHostPath(String)
        case transientHostPath(String)
    }

    /// `~/Library/Application Support`, or a temporary folder in tests.
    public let applicationSupport: URL

    public init(applicationSupport: URL) {
        self.applicationSupport = applicationSupport
    }

    static let transientMarkers = ["/AppTranslocation/", "/.Trash/", "/org.sparkle-project.Sparkle/"]

    /// The manifest JSON, stable byte for byte so an unchanged file is left alone.
    public static func manifest(hostPath: String, extensionIDs: [String]) throws -> Data {
        let object: [String: Any] = [
            "name": ProductIdentity.chromiumNativeHostName,
            "description": "Chevron7",
            "path": hostPath,
            "type": "stdio",
            "allowed_origins": extensionIDs.map { "chrome-extension://\($0)/" },
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public func manifestURL(for browser: ChromiumBrowser) -> URL {
        applicationSupport
            .appendingPathComponent(browser.userDataPath, isDirectory: true)
            .appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            .appendingPathComponent("\(ProductIdentity.chromiumNativeHostName).json")
    }

    public func install(hostExecutable: URL,
                        extensionIDs: [String] = ProductIdentity.chromiumExtensionIDs,
                        browsers: [ChromiumBrowser] = ChromiumBrowser.allCases) throws -> [Outcome] {
        let hostPath = hostExecutable.standardizedFileURL.path
        guard hostPath.hasPrefix("/") else { throw InstallError.relativeHostPath(hostPath) }
        guard !Self.transientMarkers.contains(where: hostPath.contains) else {
            throw InstallError.transientHostPath(hostPath)
        }
        let data = try Self.manifest(hostPath: hostPath, extensionIDs: extensionIDs)
        let fileManager = FileManager.default
        return try browsers.map { browser in
            let userData = applicationSupport.appendingPathComponent(browser.userDataPath, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: userData.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return .browserAbsent(browser)
            }
            let target = manifestURL(for: browser)
            if fileManager.contents(atPath: target.path) == data {
                return .unchanged(target)
            }
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            return .written(target)
        }
    }
}

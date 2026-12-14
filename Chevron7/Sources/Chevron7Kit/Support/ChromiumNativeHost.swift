// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Chevron7Identity
import Chevron7WebBridge

/// Writes and removes the native messaging host manifest that points Chromium
/// browsers at the host inside the app bundle.
///
/// Chrome, Edge, Brave, Vivaldi and Arc read
/// `<user data>/NativeMessagingHosts/<host name>.json` for the current user, so one
/// host executable serves them all through one manifest per user data folder. The
/// app writes nothing until the person asks in Settings. A Sparkle update replaces
/// the bundle at the same path, so the manifest stays valid; a moved app shows the
/// manifest as stale until the person installs it again. A manifest is written only
/// for a browser whose user data folder exists, and never for a bundle that runs
/// from a place it will not stay (App Translocation, the Trash, Sparkle's staging
/// folder).
public struct ChromiumNativeHostInstaller: Sendable {
    /// One user data folder of an installed browser.
    public struct Entry: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            /// The manifest points at this host.
            case installed
            /// A manifest is there but names another path, usually an older copy.
            case stale(path: String?)
            case missing
        }

        public let browser: ChromiumBrowser
        public let userDataPath: String
        public let manifest: URL
        public let state: State

        public init(browser: ChromiumBrowser, userDataPath: String, manifest: URL, state: State) {
            self.browser = browser
            self.userDataPath = userDataPath
            self.manifest = manifest
            self.state = state
        }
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

    public func manifestURL(userDataPath: String) -> URL {
        applicationSupport
            .appendingPathComponent(userDataPath, isDirectory: true)
            .appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            .appendingPathComponent("\(ProductIdentity.chromiumNativeHostName).json")
    }

    /// The user data folders that exist, with what their manifest says.
    public func status(hostExecutable: URL,
                       browsers: [ChromiumBrowser] = ChromiumBrowser.allCases) -> [Entry] {
        let hostPath = hostExecutable.standardizedFileURL.path
        return browsers.flatMap { browser in
            browser.userDataPaths.compactMap { userDataPath -> Entry? in
                guard folderExists(userDataPath) else { return nil }
                let url = manifestURL(userDataPath: userDataPath)
                guard let data = FileManager.default.contents(atPath: url.path) else {
                    return Entry(browser: browser, userDataPath: userDataPath, manifest: url, state: .missing)
                }
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let path = object?["path"] as? String
                let origins = object?["allowed_origins"] as? [String] ?? []
                let current = path == hostPath
                    && ProductIdentity.chromiumExtensionIDs.allSatisfy { origins.contains("chrome-extension://\($0)/") }
                return Entry(browser: browser, userDataPath: userDataPath, manifest: url,
                             state: current ? .installed : .stale(path: path))
            }
        }
    }

    /// Writes the manifest into every user data folder that exists and returns the
    /// files written or already current.
    @discardableResult
    public func install(hostExecutable: URL,
                        extensionIDs: [String] = ProductIdentity.chromiumExtensionIDs,
                        browsers: [ChromiumBrowser] = ChromiumBrowser.allCases) throws -> [URL] {
        let hostPath = hostExecutable.standardizedFileURL.path
        guard hostPath.hasPrefix("/") else { throw InstallError.relativeHostPath(hostPath) }
        guard !Self.transientMarkers.contains(where: hostPath.contains) else {
            throw InstallError.transientHostPath(hostPath)
        }
        let data = try Self.manifest(hostPath: hostPath, extensionIDs: extensionIDs)
        let fileManager = FileManager.default
        var written: [URL] = []
        for browser in browsers {
            for userDataPath in browser.userDataPaths where folderExists(userDataPath) {
                let target = manifestURL(userDataPath: userDataPath)
                if fileManager.contents(atPath: target.path) != data {
                    try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: target, options: .atomic)
                }
                written.append(target)
            }
        }
        return written
    }

    /// Removes this app's manifest from every user data folder and returns the
    /// files removed. Other hosts' manifests and the folders stay.
    @discardableResult
    public func remove(browsers: [ChromiumBrowser] = ChromiumBrowser.allCases) throws -> [URL] {
        let fileManager = FileManager.default
        var removed: [URL] = []
        for browser in browsers {
            for userDataPath in browser.userDataPaths {
                let target = manifestURL(userDataPath: userDataPath)
                guard fileManager.fileExists(atPath: target.path) else { continue }
                try fileManager.removeItem(at: target)
                removed.append(target)
            }
        }
        return removed
    }

    private func folderExists(_ userDataPath: String) -> Bool {
        var isDirectory: ObjCBool = false
        let path = applicationSupport.appendingPathComponent(userDataPath, isDirectory: true).path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

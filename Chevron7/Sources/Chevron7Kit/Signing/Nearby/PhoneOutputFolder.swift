// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation
import os

/// The private app container or an explicit Files grant. `DocumentLibrary` reads and writes the PDFs in it.
public enum PhoneOutputFolder {
    public static let defaultName = "Chevron7"
    public static let containerID = "iCloud.sk.humanintheloop.chevron7"
    static let containerFolder = "iCloud~sk~humanintheloop~chevron7"
    static let inkDirectory = "Grafické podpisy"
    private static let drive = "com~apple~CloudDocs"
    private static let marker = Data("Chevron7:iCloudDocuments:v1:".utf8)
    private static let connection = OSAllocatedUnfairLock<(Data, URL)?>(initialState: nil)

    public static func isAutomatic(_ token: Data) -> Bool { token.starts(with: marker) }

    // Keep an account-bound reference locally. Never deserialize arbitrary objects from a grant.
    static func accountGrant(_ identity: Data) -> Data {
        marker + Data(SHA256.hash(data: identity))
    }

    private static func currentGrant() throws -> Data {
        guard let identity = FileManager.default.ubiquityIdentityToken else {
            throw CocoaError(.ubiquitousFileUnavailable)
        }
        return accountGrant(try NSKeyedArchiver.archivedData(withRootObject: identity, requiringSecureCoding: false))
    }

    /// FileManager establishes the sandbox extension afresh in each process, off the main thread.
    public static func automaticBookmark() async throws -> Data {
        try await activate(expected: nil)
    }

    public static func prepare(_ token: Data) async throws {
        guard isAutomatic(token) else { return }
        if (try? resolve(token)) != nil { return }
        _ = try await activate(expected: token)
    }

    private static func activate(expected: Data?) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let token = try currentGrant()
            guard expected == nil || expected == token,
                  let root = FileManager.default.url(forUbiquityContainerIdentifier: containerID),
                  try currentGrant() == token else { throw CocoaError(.fileReadNoPermission) }
            let documents = try documentsDirectory(in: root)
            guard try currentGrant() == token else { throw CocoaError(.fileReadNoPermission) }
            connection.withLock { $0 = (token, documents) }
            return token
        }.value
    }

    static func documentsDirectory(in root: URL) throws -> URL {
        try checkDirectory(root, requirePrivate: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        do { try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: false) }
        catch let error as CocoaError where error.code == .fileWriteFileExists {}
        try checkDirectory(documents, requirePrivate: true)
        return documents
    }

    static func inkRoot(_ token: Data) throws -> URL {
        let documents = try resolve(token)
        // App data stays out of the user-visible PDF directory. A custom grant never grants its parent.
        return isAutomatic(token) || isContainer(documents) ? documents.deletingLastPathComponent() : documents
    }

    /// The artwork lies beside the granted folder, not in it. Access to the documents does not prove access to it.
    public static func keepsInkBeside(_ folder: URL) -> Bool {
        isContainer(folder) || connection.withLock { $0?.1 == folder }
    }

    /// The Mac reaches the same container through the folder the person picked.
    private static func isContainer(_ documents: URL) -> Bool {
        #if os(macOS)
        documents.standardizedFileURL.pathComponents.suffix(2) == [containerFolder, "Documents"]
        #else
        false
        #endif
    }

    private static func driveComponents(_ url: URL) -> [String]? {
        let parts = url.standardizedFileURL.pathComponents
        guard let index = parts.lastIndex(of: drive) else { return nil }
        return Array(parts.dropFirst(index + 1)).map { $0.lowercased() }
    }

    public static func isLegacyDrive(_ token: Data) -> Bool {
        guard !isAutomatic(token), let folder = try? rawFolder(token, hintOnly: true),
              let parts = driveComponents(folder) else { return false }
        let root = defaultName.lowercased(), ink = inkDirectory.lowercased()
        return parts == [root] || parts == [root, ink] || parts == [root, ink, root]
    }

    public static func displayName(for url: URL) -> String {
        if connection.withLock({ $0?.1 == url }) { return "iCloud Drive › Chevron7 PDF" }
        if url.standardizedFileURL.pathComponents.suffix(2) == [containerFolder, "Documents"] { return "iCloud Drive › Chevron7 PDF" }
        if driveComponents(url) == [defaultName.lowercased()] { return "iCloud Drive › Chevron7" }
        return url.lastPathComponent
    }

    private static func checkSelection(_ folder: URL) throws {
        let parts = folder.standardizedFileURL.pathComponents.map { $0.lowercased() }
        guard folder.isFileURL, folder.lastPathComponent != drive,
              !parts.contains(inkDirectory.lowercased()),
              !parts.suffix(2).elementsEqual([defaultName.lowercased(), defaultName.lowercased()])
        else { throw CocoaError(.fileReadInvalidFileName) }
    }

    #if os(macOS)
    /// The iPhone app declares its documents public, so they appear in iCloud Drive on the Mac.
    /// Reading them there needs no entitlement. Nil until the phone has turned its storage on.
    public static func phoneDocuments(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let folder = home.appendingPathComponent("Library/Mobile Documents/\(containerFolder)/Documents", isDirectory: true)
        // The system names the real folder. The trial app reaches it through a link in its own home.
        return (try? checkDirectory(folder, requirePrivate: true)) == nil ? nil : folder.resolvingSymlinksInPath()
    }
    #endif

    /// A custom selection stays exactly as chosen. Keep reading raw bookmarks
    /// written by earlier builds without redirecting the user's exports.
    public static func bookmark(_ folder: URL) throws -> Data {
        try checkSelection(folder)
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        try checkDirectory(folder, requirePrivate: true)
        return try folder.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Compatibility with the old CloudDocs folder. Never append Chevron7 to an arbitrary selection.
    public static func defaultBookmark(in selection: URL) throws -> Data {
        guard selection.isFileURL, let parts = driveComponents(selection),
              parts.isEmpty || parts == [defaultName.lowercased()] else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let access = selection.startAccessingSecurityScopedResource()
        defer { if access { selection.stopAccessingSecurityScopedResource() } }
        try checkDirectory(selection, requirePrivate: true)
        if selection.lastPathComponent.caseInsensitiveCompare(defaultName) == .orderedSame {
            return try bookmark(selection)
        }
        let child = selection.appendingPathComponent(defaultName, isDirectory: true)
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        coordinator.coordinate(writingItemAt: child, options: [], error: &coordinationError) { target in
            result = Result {
                do {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    // Another device or the previous setup may already have created it.
                }
                try checkDirectory(target, requirePrivate: true)
                return try bookmark(target)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    static func checkDirectory(_ url: URL, requirePrivate: Bool = false) throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isDirectory == true, values.isSymbolicLink != true, values.isAliasFile != true else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        if requirePrivate, try url.resourceValues(forKeys: [.ubiquitousItemIsSharedKey]).ubiquitousItemIsShared == true {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    // Even a stale bookmark can identify a previous setup for the repair UI.
    // Only the validated resolve path may grant access to data.
    private static func rawFolder(_ data: Data, hintOnly: Bool = false) throws -> URL {
        var stale = false
        let folder = try URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                             relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale || hintOnly, folder.isFileURL else { throw CocoaError(.fileReadNoPermission) }
        return folder
    }

    public static func resolve(_ data: Data) throws -> URL {
        if isAutomatic(data) {
            guard let (token, folder) = connection.withLock({ $0 }), data == token,
                  try currentGrant() == token else { throw CocoaError(.fileReadNoPermission) }
            return folder
        }
        let folder = try rawFolder(data)
        try checkSelection(folder)
        return folder
    }

    /// Whether a file lies directly in the granted folder. False when the folder cannot be reached.
    public static func holds(_ file: URL, in grant: Data) -> Bool {
        guard let folder = try? resolve(grant) else { return false }
        return folder.resolvingSymlinksInPath().path == file.deletingLastPathComponent().resolvingSymlinksInPath().path
    }

    static func stem(_ filename: String) -> String {
        let name = (filename as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        var short = ""
        for character in stem {
            guard short.utf8.count + character.utf8.count <= 150 else { break }
            let invalid = character.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
            }
            short.append(invalid || character == ":" || character == "\\" ? "-" : character)
        }
        return short.isEmpty || short.hasPrefix(".") ? "Dokument" : short
    }
}

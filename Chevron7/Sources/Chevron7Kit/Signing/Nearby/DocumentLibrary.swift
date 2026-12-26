// SPDX-License-Identifier: EUPL-1.2
import Foundation
import os

/// PDFs and ASiC-E containers in the folder that the person shares between the iPhone and the Mac.
/// Every operation names a direct child of the granted folder and never replaces a file.
public enum DocumentLibrary {
    public struct Item: Identifiable, Hashable, Sendable {
        public var id: String { name }
        /// File name in the folder.
        public let name: String
        public let url: URL
        public let modified: Date
        public let size: Int
        /// False while the bytes are only in iCloud.
        public let isLocal: Bool
        /// The file contains a signature. This is not a verification.
        /// Nil when the bytes are not here or a container shows no signature.
        public let isSigned: Bool?

        /// Lower-case extension, one of `DocumentLibrary.extensions`.
        public var kind: String { (name as NSString).pathExtension.lowercased() }
        public var isContainer: Bool { kind != "pdf" }
        /// Tells a container from a PDF with the same title.
        public var label: String { isContainer ? "\(title).\(kind)" : title }

        /// Name without the technical prefix of older iPhone builds and without the extension.
        public var title: String {
            let stem = (name as NSString).deletingPathExtension
            guard stem.hasPrefix(DocumentLibrary.oldPrefix) else { return stem }
            let rest = stem.dropFirst(DocumentLibrary.oldPrefix.count)
            guard UUID(uuidString: String(rest.prefix(36))) != nil, rest.dropFirst(36).first == "-", rest.count > 37 else { return stem }
            return String(rest.dropFirst(37))
        }
    }

    public enum Failure: LocalizedError {
        case size, name, missing, taken, kind
        public var errorDescription: String? {
            switch self {
            case .size: "Do Dokumentov môžete uložiť súbor s veľkosťou najviac 32 MiB."
            case .name: "Zadajte názov dokumentu."
            case .missing: "Dokument sa už v priečinku nenachádza."
            case .kind: "Vyberte dokument PDF alebo kontajner .asice."
            case .taken: "Dokument s týmto názvom už existuje. Zvoľte iný názov."
            }
        }
    }

    /// Both apps open these for signing.
    public static let extensions = ["pdf", "asice", "sce"]
    public static let maxBytes = 32 * 1024 * 1024
    private static let oldPrefix = "Chevron7-iOS-"
    private static let automaticDownloads = 20
    private struct Look { let modified: Date; let size: Int; let signed: Bool? }
    private static let seen = OSAllocatedUnfairLock<[URL: Look]>(initialState: [:])

    /// Files that this app put into a folder and no `DocumentInbox` has heard of yet.
    private static let own = OSAllocatedUnfairLock<Set<URL>>(initialState: [])

    /// For a file that this app saved past `add`, wherever that is.
    public static func noteOwn(_ file: URL) {
        let file = resolved(file.deletingLastPathComponent()).appendingPathComponent(file.lastPathComponent)
        own.withLock { _ = $0.insert(file) }
    }

    /// Hands over the names once.
    static func takeOwn(in grant: Data) -> [String] {
        guard own.withLock({ !$0.isEmpty }), let folder = try? resolved(PhoneOutputFolder.resolve(grant)) else { return [] }
        return own.withLock { files in
            let here = files.filter { $0.deletingLastPathComponent().path == folder.path }
            files.subtract(here)
            return here.map(\.lastPathComponent)
        }
    }

    private static func resolved(_ folder: URL) -> URL {
        URL(fileURLWithPath: folder.resolvingSymlinksInPath().path, isDirectory: true)
    }

    /// The newest first. Reads file bytes, so call it off the main thread. A few of the files that are only
    /// in iCloud and that `downloads` accepts start arriving.
    public static func list(_ grant: Data, downloads: (Item) -> Bool = { _ in true }) throws -> [Item] {
        try inFolder(grant) { folder in
            let basic: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
            let keys = basic.union([.ubiquitousItemDownloadingStatusKey])
            // Fetch metadata only for accepted names. A .icloud placeholder is already known to be remote.
            let found = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [])
            var items = found.compactMap { file -> Item? in
                var name = file.lastPathComponent
                let placeholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
                if placeholder { name = String(name.dropFirst().dropLast(7)) }
                guard !name.hasPrefix("."), kind(name) != nil,
                      let info = try? file.resourceValues(forKeys: placeholder ? basic : keys),
                      info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
                let url = folder.appendingPathComponent(name)
                let local = !placeholder && info.ubiquitousItemDownloadingStatus != .notDownloaded
                let modified = info.contentModificationDate ?? .distantPast, size = info.fileSize ?? 0
                return Item(name: name, url: url, modified: modified, size: size, isLocal: local,
                            isSigned: local ? isSigned(url, modified: modified, size: size) : nil)
            }
            items.sort { ($0.modified, $1.name) > ($1.modified, $0.name) }
            var requested = 0
            for item in items where !item.isLocal && item.size <= maxBytes && downloads(item) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: item.url)
                requested += 1
                if requested == automaticDownloads { break }
            }
            return items
        }
    }

    /// Stores a copy. The same bytes under the same name are kept once, so a repeated attempt is safe.
    @discardableResult
    public static func add(_ bytes: Data, filename: String, to grant: Data) throws -> String {
        guard (1...maxBytes).contains(bytes.count) else { throw Failure.size }
        guard let kind = kind(filename), matches(bytes, kind) else { throw Failure.kind }
        let stem = PhoneOutputFolder.stem(filename)
        return try inFolder(grant) { folder in
            // A failed write must never expose an incomplete file.
            let manager = FileManager.default
            let temp = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
            defer { try? manager.removeItem(at: temp) }
            let staged = temp.appendingPathComponent("document")
            try bytes.write(to: staged, options: .withoutOverwriting)
            for number in 1...999 {
                let name = number == 1 ? "\(stem).\(kind)" : "\(stem) \(number).\(kind)"
                let url = folder.appendingPathComponent(name)
                let stored = try coordinate(url, []) { target in
                    if exists(target) { return (try? Data(contentsOf: target, options: .mappedIfSafe)) == bytes }
                    if exists(placeholder(for: target)) { return false }
                    do { try manager.moveItem(at: staged, to: target) }
                    catch let error as CocoaError where error.code == .fileWriteFileExists { return false }
                    return true
                }
                if stored {
                    noteOwn(url)
                    return name
                }
            }
            throw CocoaError(.fileWriteFileExists)
        }
    }

    /// One bounded snapshot. Waits for iCloud when the bytes are not on this device yet.
    public static func read(_ name: String, from grant: Data) throws -> Data {
        try inFolder(grant) { folder in
            try snapshot(try child(name, of: folder))
        }
    }

    /// Copies the document out of the folder, of any size. Never replaces a file.
    public static func copy(_ name: String, to file: URL, from grant: Data) throws {
        try inFolder(grant) { folder in
            try coordinateReading(try child(name, of: folder)) { source in
                try checkFile(source)
                guard !exists(file) else { throw CocoaError(.fileWriteFileExists) }
                let manager = FileManager.default
                do {
                    try manager.copyItem(at: source, to: file)
                    #if os(iOS)
                    try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
                    #endif
                } catch {
                    try? manager.removeItem(at: file)
                    throw error
                }
            }
        }
    }

    /// Copies a file the person picked elsewhere. The source stays as it is.
    @discardableResult
    public static func add(contentsOf file: URL, to grant: Data) throws -> String {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        return try add(try snapshot(file), filename: file.lastPathComponent, to: grant)
    }

    public static func download(_ name: String, in grant: Data) throws {
        try inFolder(grant) { try FileManager.default.startDownloadingUbiquitousItem(at: try child(name, of: $0)) }
    }

    @discardableResult
    public static func rename(_ name: String, to title: String, in grant: Data) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let kind = kind(name) else { throw Failure.name }
        let next = PhoneOutputFolder.stem("\(title).\(kind)") + ".\(kind)"
        guard next != name else { return name }
        return try inFolder(grant) { folder in
            let from = try child(name, of: folder), to = folder.appendingPathComponent(next)
            let sameFile = from.lastPathComponent.caseInsensitiveCompare(next) == .orderedSame
            var result: Result<Void, Error> = .failure(CocoaError(.fileWriteUnknown))
            var problem: NSError?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: [],
                                   error: &problem) { source, target in
                result = Result {
                    try checkFile(source)
                    guard sameFile || !exists(target) && !exists(placeholder(for: target)) else { throw Failure.taken }
                    try FileManager.default.moveItem(at: source, to: target)
                    coordinator.item(at: source, didMoveTo: target)
                }
            }
            if let problem { throw problem }
            try result.get()
            return next
        }
    }

    /// Moves the file to the Trash where the system has one for this folder.
    public static func remove(_ name: String, from grant: Data) throws {
        try remove(name, from: grant) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }

    static func remove(_ name: String, from grant: Data, trash: (URL) throws -> Void) throws {
        try inFolder(grant) { folder in
            let target = try child(name, of: folder)
            guard exists(target) || exists(placeholder(for: target)) else { throw Failure.missing }
            // Moving to the Trash coordinates on its own. Inside another coordination it waits forever.
            do { try trash(target) }
            catch let error as CocoaError where error.code == .featureUnsupported {
                try coordinate(target, .forDeleting) { try FileManager.default.removeItem(at: $0) }
            }
        }
    }

    // MARK: Files

    private static func kind(_ name: String) -> String? {
        let kind = (name as NSString).pathExtension.lowercased()
        return extensions.contains(kind) ? kind : nil
    }

    /// Only the start of the file. Opening it runs the full checks.
    private static func matches(_ bytes: Data, _ kind: String) -> Bool {
        kind == "pdf" ? bytes.prefix(1024).range(of: Data("%PDF-".utf8)) != nil : bytes.starts(with: [0x50, 0x4b, 3, 4])
    }

    private static func snapshot(_ url: URL) throws -> Data {
        try coordinateReading(url) { file in
            try checkFile(file)
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...maxBytes).contains(size) else { throw Failure.size }
            let bytes = try Data(contentsOf: file)
            guard bytes.count == size else { throw CocoaError(.fileReadUnknown) }
            return bytes
        }
    }

    private static func inFolder<T>(_ grant: Data, _ work: (URL) throws -> T) throws -> T {
        let folder = try PhoneOutputFolder.resolve(grant)
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        try PhoneOutputFolder.checkDirectory(folder, requirePrivate: true)
        return try work(folder)
    }

    private static func child(_ name: String, of folder: URL) throws -> URL {
        guard kind(name) != nil, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0") else { throw Failure.name }
        return folder.appendingPathComponent(name)
    }

    private static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// Also true for a dangling link, which must not be written through.
    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private static func checkFile(_ url: URL) throws {
        guard exists(url) else { throw Failure.missing }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
    }

    private static func coordinateReading<T>(_ url: URL, _ work: (URL) throws -> T) throws -> T {
        var problem: NSError?
        var result: Result<T, Error> = .failure(Failure.missing)
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &problem) { file in
            result = Result { try work(file) }
        }
        if let problem { throw problem }
        return try result.get()
    }

    private static func coordinate<T>(_ url: URL, _ options: NSFileCoordinator.WritingOptions,
                                      _ work: (URL) throws -> T) throws -> T {
        var problem: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &problem) { target in
            result = Result { try work(target) }
        }
        if let problem { throw problem }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    /// A signature dictionary cannot hide in a compressed object, its byte range is always readable.
    private static func isSigned(_ url: URL, modified: Date, size: Int) -> Bool? {
        guard (1...maxBytes).contains(size) else { return nil }
        if let look = seen.withLock({ $0[url] }), look.modified == modified, look.size == size { return look.signed }
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let signed: Bool? = kind(url.lastPathComponent) == "pdf"
            ? bytes.range(of: Data("/ByteRange".utf8)) != nil
            : hasContainerSignature(bytes) ? true : nil
        seen.withLock { $0[url] = Look(modified: modified, size: size, signed: signed) }
        return signed
    }

    /// Names in the directory of a ZIP file are never compressed. A match elsewhere in the bytes does not count.
    private static func hasContainerSignature(_ bytes: Data) -> Bool {
        let folder = Data("META-INF/".utf8)
        var from = bytes.startIndex
        while let hit = bytes.range(of: folder, in: from..<bytes.endIndex) {
            from = hit.upperBound
            let record = hit.lowerBound - 46
            guard record >= bytes.startIndex, bytes[record..<(record + 4)].elementsEqual([0x50, 0x4b, 1, 2]) else { continue }
            let length = Int(bytes[record + 28]) | Int(bytes[record + 29]) << 8
            let name = String(decoding: bytes[hit.lowerBound...].prefix(length), as: UTF8.self).lowercased()
            if name.hasSuffix(".p7s") || name.hasSuffix(".xml") && name.contains("signature") { return true }
        }
        return false
    }
}

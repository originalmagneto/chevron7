// SPDX-License-Identifier: EUPL-1.2
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Immutable artwork only. A missing file never deletes a local template.
/// Callers keep their local inventory and queued deletions on any error.
public enum InkExchange {
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public let png: Data
        public let red, green, blue, coverage: UInt8

        public init(id: UUID, png: Data, red: UInt8, green: UInt8, blue: UInt8, coverage: UInt8) {
            self.id = id
            self.png = png
            self.red = red
            self.green = green
            self.blue = blue
            self.coverage = coverage
        }
    }

    private struct Record: Codable {
        let version: Int
        let item: Item
    }

    /// What the person can act on. Everything else is a general failure.
    public enum Problem: Error { case shared, downloading, unreachable }

    private struct PendingDownloads: Error { let files: [URL] }
    private enum Failure: Error { case unsafe, unavailable, invalid, conflict, limit }
    private static let folderName = PhoneOutputFolder.inkDirectory
    private static let maxPNG = 2 * 1024 * 1024
    private static let maxRecords = 128
    private static let maxMarkers = 4096

    /// One UUID is one signature, but the Mac and the phone encode the same mask differently. When the folder
    /// already holds other bytes for it, those stay and are returned: released builds accept nothing else.
    public static func syncKeepingRecords(_ items: [Item], deleted: Set<UUID>, in bookmark: Data) throws -> [Item] {
        do { return try sync(items, deleted: deleted, in: bookmark) }
        catch Failure.conflict {
            let stored = Dictionary(uniqueKeysWithValues: try sync([], deleted: deleted, in: bookmark).map { ($0.id, $0) })
            return try sync(items.map { stored[$0.id] ?? $0 }, deleted: deleted, in: bookmark)
        }
    }

    public static func sync(_ items: [Item], deleted: Set<UUID>, in bookmark: Data) throws -> [Item] {
        do { return try exchange(items, deleted: deleted, in: bookmark) }
        catch let error as CocoaError where [.fileReadNoPermission, .fileWriteNoPermission, .fileReadNoSuchFile,
                                             .fileNoSuchFile].contains(error.code) {
            throw Problem.unreachable
        }
    }

    private static func exchange(_ items: [Item], deleted: Set<UUID>, in bookmark: Data) throws -> [Item] {
        let root = try PhoneOutputFolder.inkRoot(bookmark)
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        try check(root, directory: true)
        let folder = root.appendingPathComponent(folderName, isDirectory: true)
        var problem: NSError?
        var result: Result<[Item], Error>?
        // Serialize the marker-first merge and every file mutation as one folder operation.
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &problem) { target in
            result = Result {
                try check(root, directory: true)
                // A provider can give us a canonical path such as /private/var
                // for /var. Never allow the coordination to redirect the child.
                guard target.lastPathComponent == folderName,
                      target.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                        root.resolvingSymlinksInPath().path else { throw Failure.unsafe }
                do { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false) }
                catch let error as CocoaError where error.code == .fileWriteFileExists {}
                try check(target, directory: true)
                return try merge(items, deleted: deleted, folder: target)
            }
        }
        if let problem { throw problem }
        guard let result else { throw Failure.unavailable }
        do { return try result.get() }
        catch let pending as PendingDownloads {
            // Request materialization outside the coordinator's write accessor.
            // A subsequent pass merges only when all records and markers are current.
            try check(root, directory: true)
            try check(folder, directory: true)
            for url in pending.files {
                guard let info = try? check(url, directory: false), info.isUbiquitousItem == true else { continue }
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            throw Problem.downloading
        }
    }

    @discardableResult
    private static func check(_ url: URL, directory: Bool) throws -> URLResourceValues {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            .isAliasFileKey, .isUbiquitousItemKey, .ubiquitousItemIsSharedKey,
            .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey])
        guard (directory ? info.isDirectory : info.isRegularFile) == true, info.isSymbolicLink != true,
              info.isAliasFile != true else { throw Failure.unsafe }
        guard info.ubiquitousItemIsShared != true else { throw Problem.shared }
        guard info.ubiquitousItemHasUnresolvedConflicts != true else { throw Failure.conflict }
        return info
    }

    private static func validate(_ item: Item) throws {
        guard (1...100).contains(item.coverage), item.png.count <= maxPNG,
              item.png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(item.png as CFData, nil),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (2...1024).contains(width),
              let height = info[kCGImagePropertyPixelHeight] as? Int, (2...1024).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == width, image.height == height,
              [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(image.alphaInfo),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.invalid }
    }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        let info = try check(url, directory: false)
        guard info.isUbiquitousItem != true || info.ubiquitousItemDownloadingStatus == .current else {
            throw PendingDownloads(files: [url])
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var stats = stat()
        guard fstat(fd, &stats) == 0, stats.st_mode & S_IFMT == S_IFREG, stats.st_nlink == 1,
              (1...limit).contains(Int(stats.st_size)),
              let bytes = try file.read(upToCount: limit + 1), bytes.count == stats.st_size
        else { throw Failure.invalid }
        return bytes
    }

    private static func write(_ bytes: Data, to target: URL) throws {
        let manager = FileManager.default
        let temp = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: target, create: true)
        defer { try? manager.removeItem(at: temp) }
        let staged = temp.appendingPathComponent("payload")
        try bytes.write(to: staged, options: .withoutOverwriting)
        try manager.moveItem(at: staged, to: target)
    }

    private static func merge(_ items: [Item], deleted: Set<UUID>, folder: URL) throws -> [Item] {
        guard items.count <= maxRecords, deleted.count <= maxMarkers else { throw Failure.limit }
        var files = [UUID: URL]()
        var markers = Set<UUID>()
        var pending = [URL]()
        func marker(_ id: UUID) -> Data { Data("Chevron7 ink deletion v1\n\(id.uuidString)\n".utf8) }
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for url in urls {
            let name = url.lastPathComponent
            let placeholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
            let actual = placeholder ? String(name.dropFirst().dropLast(7)) : name
            let ext = (actual as NSString).pathExtension
            guard ext == "c7ink" || ext == "c7deleted",
                  let id = UUID(uuidString: (actual as NSString).deletingPathExtension),
                  actual == id.uuidString + "." + ext else { continue }
            let info = try check(url, directory: false)
            if placeholder || (info.isUbiquitousItem == true && info.ubiquitousItemDownloadingStatus != .current) {
                guard pending.count < 2 * maxMarkers else { throw Failure.limit }
                pending.append(url)
                if placeholder { pending.append(folder.appendingPathComponent(actual)) }
                continue
            }
            if ext == "c7deleted" {
                guard try read(url, limit: 128) == marker(id) else { throw Failure.invalid }
                markers.insert(id)
            } else {
                files[id] = url
            }
            guard markers.count <= maxMarkers, files.count <= maxRecords + maxMarkers else { throw Failure.limit }
        }
        guard pending.isEmpty else { throw PendingDownloads(files: pending) }
        guard markers.union(deleted).count <= maxMarkers else { throw Failure.limit }
        for id in deleted.subtracting(markers) {
            try write(marker(id), to: folder.appendingPathComponent(id.uuidString + ".c7deleted"))
            markers.insert(id)
        }

        var records = [UUID: Item]()
        var ordered = [Item]()
        var total = 0
        func include(_ item: Item) throws {
            if let existing = records[item.id] {
                guard existing == item else { throw Failure.conflict }
                return
            }
            total += item.png.count
            guard total <= 32 * 1024 * 1024, ordered.count < maxRecords else { throw Failure.limit }
            try validate(item)
            records[item.id] = item
            ordered.append(item)
        }
        for item in items where !markers.contains(item.id) { try include(item) }
        for id in files.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let url = files[id] else { continue }
            let bytes = try read(url, limit: 3 * 1024 * 1024)
            let record = try JSONDecoder().decode(Record.self, from: bytes)
            guard record.version == 1, record.item.id == id else { throw Failure.invalid }
            if markers.contains(id) {
                try validate(record.item)
                // Never recursively delete a directory or an unrelated file.
                guard unlink(url.path) == 0 else { throw Failure.unavailable }
            } else { try include(record.item) }
        }
        for item in ordered where files[item.id] == nil {
            let bytes = try JSONEncoder().encode(Record(version: 1, item: item))
            try write(bytes, to: folder.appendingPathComponent(item.id.uuidString + ".c7ink"))
        }
        return ordered
    }
}

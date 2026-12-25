// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation

/// Local library reconciliation. The original managed PNG never leaves the Mac.
/// A matching exchange item is cached to preserve its immutable mask and coverage.
public actor SignatureLibrarySync {
    public static let shared = SignatureLibrarySync()

    public struct Report: Equatable, Sendable {
        /// Kept: deleted on this Mac while disconnected, still in the folder for the other devices.
        public let count, skipped, deferred, kept: Int
        public let changed: Bool

        public init(count: Int, skipped: Int, deferred: Int, kept: Int, changed: Bool) {
            self.count = count
            self.skipped = skipped
            self.deferred = deferred
            self.kept = kept
            self.changed = changed
        }
    }

    private struct Record: Codable {
        let item: InkExchange.Item
        let digest: Data
        var pending: Bool
    }

    private typealias Index = [UUID: Record]
    private let store: SignatureAssetStore
    private let manager = FileManager.default

    public init(applicationSupportRoot: URL? = nil) {
        store = SignatureAssetStore(applicationSupportRoot: applicationSupportRoot)
    }

    private static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    public nonisolated static func key(for bookmark: Data) -> String {
        guard !bookmark.isEmpty else { return "" }
        return SHA256.hash(data: bookmark).map { String(format: "%02x", $0) }.joined()
    }

    private func localIndex(for bookmark: Data) throws -> URL {
        var directory = store.assetsDirectory.deletingLastPathComponent().appendingPathComponent(".ArtworkSync", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.requireDirectory(directory)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        return directory.appendingPathComponent(Self.key(for: bookmark) + ".plist")
    }

    private static func requireDirectory(_ directory: URL) throws {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
    }

    /// Reject links and unexpected entries before treating any missing UUID as a removal.
    private func managedFiles(requireExisting: Bool) throws -> [UUID: URL] {
        let root = store.assetsDirectory
        if !requireExisting {
            try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try Self.requireDirectory(root)
        var result: [UUID: URL] = [:]
        for file in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard file.pathExtension.lowercased() == "png",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            guard file.lastPathComponent == id.uuidString + ".png" else { throw CocoaError(.fileReadInvalidFileName) }
            try store.requireManagedPNG(file)
            result[id] = file
        }
        return result
    }

    private func readIndex(_ url: URL) throws -> Index {
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                  size <= 40 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
            let index = try PropertyListDecoder().decode(Index.self, from: Data(contentsOf: url))
            guard index.count <= 128, index.allSatisfy({ $0.key == $0.value.item.id }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return index
        } catch CocoaError.fileReadNoSuchFile { return [:] }
    }

    /// Items recorded for other folders, before and after a change of the connection. An index that cannot
    /// be read is skipped, the current folder does not depend on it.
    private func otherRecords(than current: URL) -> [UUID: [Record]] {
        let files = (try? manager.contentsOfDirectory(at: current.deletingLastPathComponent(),
                                                      includingPropertiesForKeys: nil)) ?? []
        var result: [UUID: [Record]] = [:]
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where file.pathExtension == "plist" && file.lastPathComponent != current.lastPathComponent {
            for (id, record) in (try? readIndex(file)) ?? [:] { result[id, default: []].append(record) }
        }
        return result
    }

    private func persist(_ index: Index, at url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(index).write(to: url, options: .atomic)
    }

    /// Signatures deleted on this Mac while the exchange was off. Never published, only kept from coming back.
    private func dismissed(beside index: URL) throws -> Set<UUID> {
        do { return try PropertyListDecoder().decode(Set<UUID>.self, from: Data(contentsOf: Self.dismissedURL(beside: index))) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    private static func dismissedURL(beside index: URL) -> URL {
        index.deletingLastPathComponent().appendingPathComponent("Dismissed")
    }

    /// Call before the person turns the exchange on. Whatever they deleted until then was deleted only here:
    /// on the phone it could not be undone, and nobody told them that it would disappear there.
    public func keepEarlierDeletionsHere(before bookmark: Data) throws {
        guard !bookmark.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        let url = try localIndex(for: bookmark)
        let index = try readIndex(url)
        // A lost library says nothing about deletions.
        if index.isEmpty, !manager.fileExists(atPath: store.assetsDirectory.path) { return }
        let files = try managedFiles(requireExisting: true)
        func isGone(_ id: UUID, _ record: Record) -> Bool { !record.pending && files[id] == nil }
        let gone = Set(index.filter { isGone($0.key, $0.value) }.keys)
            .union(otherRecords(than: url).filter { id, records in records.contains { isGone(id, $0) } }.keys)
        let known = try dismissed(beside: url)
        if !gone.isSubset(of: known) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(known.union(gone)).write(to: Self.dismissedURL(beside: url), options: .atomic)
        }
        // Only after they are remembered. A missing file with a record is an order to delete everywhere.
        let rest = index.filter { !isGone($0.key, $0.value) }
        if rest.count != index.count { try persist(rest, at: url) }
    }

    /// Never change the composition of an open signing session. Retire a remote
    /// deletion only if it matches a previously acknowledged local fingerprint.
    public func synchronize(in bookmark: Data, protecting inUse: Set<UUID>) throws -> Report {
        guard !bookmark.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        let url = try localIndex(for: bookmark)
        let previous = try readIndex(url)
        let files = try managedFiles(requireExisting: !previous.isEmpty)
        var outgoing: Index = [:]
        var unsupported: [UUID: Data] = [:]
        var skipped = 0
        lazy var others = otherRecords(than: url)
        for (id, file) in files {
            try Task.checkCancellation()
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...20 * 1024 * 1024).contains(size) else {
                if previous[id] != nil { throw CocoaError(.fileReadCorruptFile) }
                skipped += 1
                continue
            }
            let bytes = try Data(contentsOf: file)
            let digest = Self.digest(bytes)
            if let known = previous[id] {
                guard digest == known.digest else { throw CocoaError(.fileReadCorruptFile) }
                outgoing[id] = Record(item: known.item, digest: digest, pending: false)
            } else {
                // Prefer the bytes that came from the phone to any encoding made here.
                let encoded = try? InkCodec.fromMac(id: id, png: bytes)
                let known = (others[id] ?? []).filter { $0.digest == digest }.map(\.item)
                if let item = known.first(where: { $0 != encoded }) ?? encoded {
                    outgoing[id] = Record(item: item, digest: digest, pending: false)
                } else { unsupported[id] = digest }
            }
            guard outgoing.count <= 128 else { throw CocoaError(.fileReadTooLarge) }
        }
        let removed = Set(previous.compactMap { id, record in
            !record.pending && files[id] == nil ? id : nil
        })
        try Task.checkCancellation()
        let items = try InkExchange.syncKeepingRecords(outgoing.values.map(\.item), deleted: removed, in: bookmark)
        let live = Set(items.map(\.id))
        var next = outgoing
        var changed = false
        var deferred = 0
        var kept = 0
        for (id, local) in outgoing where !live.contains(id) {
            guard previous[id]?.digest == local.digest, let file = files[id], !inUse.contains(id) else {
                // A tombstone that predates first sync is never authority to remove an original.
                if previous[id] == nil { next.removeValue(forKey: id) }
                deferred += 1
                continue
            }
            try store.requireManagedPNG(file)
            guard Self.digest(try Data(contentsOf: file)) == local.digest else { throw CocoaError(.fileReadCorruptFile) }
            try store.retireManagedPNG(file)
            next.removeValue(forKey: id)
            changed = true
        }
        // Journal new identities before materializing PNGs. An interrupted receive
        // is retried and cannot be mistaken for a local deletion on the next pass.
        var incoming: [(URL, Data)] = []
        let retired = try store.retiredIDs().union(dismissed(beside: url))
        for item in items {
            if let digest = outgoing[item.id]?.digest ?? unsupported.removeValue(forKey: item.id) {
                next[item.id] = Record(item: item, digest: digest, pending: false)
                continue
            }
            // Deleted here while no folder was connected. Coming back would undo the person's deletion.
            guard !retired.contains(item.id) else { kept += 1; continue }
            guard files[item.id] == nil else { throw CocoaError(.fileWriteFileExists) }
            let bytes = try InkCodec.renderedPNG(item)
            let file = store.assetsDirectory.appendingPathComponent(item.id.uuidString + ".png")
            next[item.id] = Record(item: item, digest: Self.digest(bytes), pending: true)
            incoming.append((file, bytes))
        }
        if !incoming.isEmpty { try persist(next, at: url) }
        for (file, bytes) in incoming {
            try bytes.write(to: file, options: .withoutOverwriting)
            changed = true
        }
        for id in live { next[id]?.pending = false }
        if changed || previous.keys.count != next.count || previous.contains(where: {
            next[$0.key]?.digest != $0.value.digest || next[$0.key]?.item != $0.value.item || $0.value.pending
        }) { try persist(next, at: url) }
        return Report(count: live.count - kept, skipped: skipped + unsupported.count, deferred: deferred,
                      kept: kept, changed: changed)
    }
}

public extension SignatureAssetStore {
    static let libraryChanged = Notification.Name("Chevron7.SignatureAssetStore.libraryChanged")

    var removedDirectory: URL { assetsDirectory.appendingPathComponent(".Removed", isDirectory: true) }

    fileprivate func requireManagedPNG(_ file: URL) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isAliasFileKey, .isSymbolicLinkKey, .linkCountKey]
        let info = try file.resourceValues(forKeys: keys)
        guard info.isRegularFile == true, info.isSymbolicLink != true, info.isAliasFile != true, info.linkCount == 1,
              file.deletingLastPathComponent().standardizedFileURL.path == assetsDirectory.standardizedFileURL.path
        else { throw SignatureAssetStoreError.invalidManagedArtwork }
    }

    fileprivate func retireManagedPNG(_ file: URL) throws {
        try requireManagedPNG(file)
        try fileManager.createDirectory(at: removedDirectory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let target = try removedDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard target.isDirectory == true, target.isSymbolicLink != true else {
            throw SignatureAssetStoreError.invalidManagedArtwork
        }
        // The same signature can be deleted again after an older build brought it back. Keep every copy.
        let name = file.deletingPathExtension().lastPathComponent
        var destination = removedDirectory.appendingPathComponent(file.lastPathComponent)
        var number = 2
        while fileManager.fileExists(atPath: destination.path) {
            destination = removedDirectory.appendingPathComponent("\(name) \(number).png")
            number += 1
        }
        try fileManager.moveItem(at: file, to: destination)
    }

    /// The person may have renamed the copies in Finder. Only names that still start with the UUID count.
    fileprivate func retiredIDs() -> Set<UUID> {
        let names = (try? fileManager.contentsOfDirectory(atPath: removedDirectory.path)) ?? []
        return Set(names.compactMap { UUID(uuidString: String($0.prefix(36))) })
    }

    func retire(_ asset: SignatureAsset) throws {
        guard asset.managedFilename == asset.id.uuidString + ".png" else {
            throw SignatureAssetStoreError.invalidManagedArtwork
        }
        try retireManagedPNG(fileURL(for: asset))
    }
}

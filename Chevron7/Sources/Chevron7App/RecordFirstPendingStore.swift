// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Chevron7Kit
import CryptoKit
import Darwin
import Foundation
import OSLog

/// Record-first conversions whose record is signed but whose client output is not, one binary
/// property list per register row (`Evidence/pending/<recordID>.plist`). They outlive a new
/// document in ZaKo and an app restart, so the advocate can finish a conversion once EZZK has
/// processed its record (`RecordFirstWatcher`). The value in memory is the truth: a write that
/// fails keeps the conversion for this app run and reports the failure to the caller.
@MainActor
@Observable
final class RecordFirstPendingStore {
    /// Every pending conversion, oldest record signature first.
    private(set) var all: [RecordFirstPending] = [] {
        didSet { positions = nil }
    }

    @ObservationIgnored private var positions: [UUID: Int]?

    @ObservationIgnored let directory: URL
    @ObservationIgnored private let evidenceStore: LocalEvidenceStore?
    @ObservationIgnored private let log = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "EZZK")

    init(directory: URL, evidenceStore: LocalEvidenceStore? = nil) {
        self.directory = directory
        self.evidenceStore = evidenceStore
        reload()
    }

    /// The pending conversions folder inside an evidence root (`LocalEvidenceStore`'s convention).
    static func directory(inStorageRoot root: URL) -> URL {
        root.appendingPathComponent("Evidence", isDirectory: true)
            .appendingPathComponent("pending", isDirectory: true)
    }

    func pending(id: UUID) -> RecordFirstPending? {
        // Observe the array even on cached misses so newly pending rows refresh.
        let entries = all
        if positions == nil {
            // Keep the first match if two files describe the same record.
            var index = [UUID: Int](minimumCapacity: entries.count)
            for position in entries.indices.reversed() {
                index[entries[position].recordID] = position
            }
            positions = index
        }
        guard let index = positions?[id] else { return nil }
        return entries[index]
    }

    /// Keeps the conversion in memory, then writes it. Throws when the write failed; the
    /// conversion stays available until the app quits.
    func save(_ pending: RecordFirstPending) throws {
        all.removeAll { $0.recordID == pending.recordID }
        all.append(pending)
        all.sort { $0.recordSignedAt < $1.recordSignedAt }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(pending).write(to: fileURL(for: pending.recordID), options: [.atomic])
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        all.removeAll { $0.recordID == id }
        return removeFile(for: id)
    }

    /// Publish this receipt before the signed file becomes visible. A stale copy of the
    /// pending plist must never erase the receipt, so the two live in separate files.
    func saveDelivery(_ delivery: RecordFirstDelivery, id: UUID) throws {
        try PropertyListEncoder().encode(delivery).write(to: deliveryURL(for: id), options: .atomic)
    }

    private func deliveryURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).delivery")
    }

    /// Only a definite absence allows a new signature. A broken link or denied read
    /// must keep the original pending work and block both signing and resubmission.
    func hasDelivery(id: UUID) -> Bool {
        var info = stat()
        return lstat(deliveryURL(for: id).path, &info) == 0 || errno != ENOENT
    }

    func delivery(id: UUID) throws -> RecordFirstDelivery {
        let url = deliveryURL(for: id)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        return try PropertyListDecoder().decode(RecordFirstDelivery.self, from: Data(contentsOf: url))
    }

    private func canRetire(_ pending: RecordFirstPending, row: EvidenceRecord) -> Bool {
        guard row.deliveredFileName?.isEmpty == false else { return false }
        // Old versions recorded delivery without a receipt. A newer interrupted
        // delivery can be retired only if both the register and the file agree.
        guard hasDelivery(id: pending.recordID) else { return true }
        guard let receipt = try? delivery(id: pending.recordID),
              (try? receipt.deliveredRow(row, pending: pending)) != nil else { return false }
        return (try? receipt.verifiesFile(in: pending.directory)) == true
    }

    private func removeFile(for id: UUID) -> Bool {
        do {
            try FileManager.default.removeItem(at: fileURL(for: id))
        } catch CocoaError.fileNoSuchFile {
            // A previous cleanup may already have removed the plist.
        } catch {
            log.error("A pending conversion file could not be removed.")
            return false
        }
        return unlink(deliveryURL(for: id).path) == 0 || errno == ENOENT
    }

    /// Reads every file again. A file that cannot be decoded is left where it is and logged.
    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = PropertyListDecoder()
        var loaded: [RecordFirstPending] = []
        for file in files where file.pathExtension == "plist" {
            do {
                let pending = try decoder.decode(RecordFirstPending.self, from: Data(contentsOf: file))
                // Delivery is recorded before cleanup. A crash or failed unlink can leave
                // either pending stage on disk. A processed record alone still needs signing.
                if let row = evidenceStore?.recordIfCurrent(id: pending.recordID),
                   canRetire(pending, row: row) {
                    if file.lastPathComponent == fileURL(for: pending.recordID).lastPathComponent {
                        _ = removeFile(for: pending.recordID)
                    }
                    continue
                }
                loaded.append(pending)
            } catch {
                log.error("Pending conversion \(file.lastPathComponent, privacy: .public) could not be read: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        all = loaded.sorted { $0.recordSignedAt < $1.recordSignedAt }
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).plist")
    }
}

/// Write-ahead receipt for the two separate files involved in delivery. It contains
/// neither the signed document nor a credential. Only its original processed row and
/// the exact bytes at the chosen collision-free name can complete a pending delivery.
struct RecordFirstDelivery: Codable {
    let fileName: String
    private let directory: String
    private let fileSize: Int
    private let fileDigest: Data
    private let originalRowDigest: Data
    private let deliveredRowDigest: Data
    private let fallback: Bool
    private let timestamp: Date

    init(row: EvidenceRecord, pending: RecordFirstPending, target: URL, bytes: Data, fallback: Bool) throws {
        guard target.deletingLastPathComponent().standardizedFileURL.path == pending.directory.standardizedFileURL.path
        else { throw CocoaError(.fileWriteInvalidFileName) }
        fileName = target.lastPathComponent
        directory = pending.directory.standardizedFileURL.path
        fileSize = bytes.count
        fileDigest = Data(SHA256.hash(data: bytes))
        self.fallback = fallback
        timestamp = Date()
        originalRowDigest = try Self.digest(row)
        var delivered = row
        delivered.pdfFileName = pending.containerDocumentName
        delivered.deliveredFileName = fileName
        delivered.deliveredToFallbackFolder = fallback
        delivered.updatedAt = timestamp
        deliveredRowDigest = try Self.digest(delivered)
    }

    // Use the register's own date precision and sorted keys, including after a restart.
    private static func digest(_ row: EvidenceRecord) throws -> Data {
        try Data(SHA256.hash(data: JSONEncoder.pretty.encode(row)))
    }

    func deliveredRow(_ current: EvidenceRecord, pending: RecordFirstPending) throws -> EvidenceRecord {
        guard current.id == pending.recordID, current.status == .processed,
              current.ezzkMode == pending.mode, current.evidenceNumber == pending.evidenceNumber,
              current.direction == pending.direction, current.fingerprintSHA256Hex == pending.fingerprint,
              current.clientOutput == nil || current.clientOutput == pending.clientOutput,
              directory == pending.directory.standardizedFileURL.path, !fileName.isEmpty,
              fileName != ".", fileName != "..", !fileName.contains("/") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var row = current
        if row.deliveredFileName?.isEmpty != false {
            guard try Self.digest(current) == originalRowDigest else { throw CocoaError(.fileReadCorruptFile) }
            row.pdfFileName = pending.containerDocumentName
            row.deliveredFileName = fileName
            row.deliveredToFallbackFolder = fallback
            row.updatedAt = timestamp
        }
        guard row.deliveredFileName == fileName, row.pdfFileName == pending.containerDocumentName,
              try Self.digest(row) == deliveredRowDigest else { throw CocoaError(.fileReadCorruptFile) }
        return row
    }

    /// Read only a regular file, without following a replacement symlink. Stream large
    /// client outputs and check that the path still points to the file just verified.
    func verifiesFile(in folder: URL) throws -> Bool {
        let path = folder.appendingPathComponent(fileName).path
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size == fileSize else { return false }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        return Data(hash.finalize()) == fileDigest && lstat(path, &after) == 0
            && before.st_dev == after.st_dev && before.st_ino == after.st_ino
            && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
            && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
    }
}

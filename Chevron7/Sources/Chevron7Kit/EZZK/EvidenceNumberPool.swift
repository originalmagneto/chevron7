// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Darwin
import Foundation

/// Evidence numbers this app already allocated from EZZK today, so a fresh document can
/// reuse one instead of asking EZZK again. Verified live on test EZZK: each allocation
/// call returns exactly one new number; EZZK never returns a number it already gave out;
/// once the account's limit of unconsumed numbers is reached it refuses with code 113;
/// sending a record's own number consumes it; an unused number lapses at Bratislava
/// midnight (`EZZKEvidenceNumberPolicy.isUsable`).
public final class EvidenceNumberPool: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var number: String
        public var mode: AppSettings.EZZKMode
        public var allocatedAt: Date

        public init(number: String, mode: AppSettings.EZZKMode, allocatedAt: Date) {
            self.number = number
            self.mode = mode
            self.allocatedAt = allocatedAt
        }
    }

    private let storageRoot: URL
    private let fileURL: URL
    private var fileVersion: LocalEvidenceStore.FileVersion?
    private let queue = DispatchQueue(label: "\(ProductIdentity.bundleIdentifier).evidence-number-pool")
    private var entries: [Entry] = []

    /// Never reuse a number or overwrite the pool after a failed read or write.
    public var loadError: String? { queue.sync { persistenceError } }
    private var persistenceError: String?

    /// `directory` is the same root `LocalEvidenceStore` is given: this resolves to and
    /// creates `<directory>/Evidence/`, and reads/writes
    /// `<directory>/Evidence/allocated-numbers.json`.
    public init(directory: URL) {
        let base = directory.appendingPathComponent("Evidence", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.storageRoot = directory
        self.fileURL = base.appendingPathComponent("allocated-numbers.json")
        _ = refreshLocked()
    }

    /// Records a number this app just received from EZZK.
    public func add(_ entry: Entry) {
        _ = update { $0.append(entry) }
    }

    /// The same number can be allocated independently in different environments.
    /// As in EvidenceRecord.usedEvidenceNumbers, legacy records without a mode count everywhere.
    @discardableResult
    public func remove(_ number: String, mode: AppSettings.EZZKMode? = nil) -> Bool {
        update { entries in
            entries.removeAll { $0.number == number && (mode == nil || $0.mode == mode) }
        }
    }

    /// The first pooled number from `mode`, allocated on the same Bratislava day as `now`,
    /// that is not already carried by a register row in `used` - or `nil` when there is
    /// none, in which case the caller should allocate a new number from EZZK.
    public func reusable(mode: AppSettings.EZZKMode, at now: Date, excluding used: Set<String>) -> Entry? {
        queue.sync {
            guard refreshLocked() else { return nil }
            return entries.first {
                $0.mode == mode
                    && !used.contains($0.number)
                    && EZZKEvidenceNumberPolicy.isUsable(allocatedAt: $0.allocatedAt, at: now)
            }
        }
    }

    /// Drops entries EZZK has already consumed at midnight of an earlier Bratislava day.
    /// `reusable` alone already ignores them; this only keeps the file from growing forever.
    public func prune(before now: Date) {
        _ = update { entries in
            entries.removeAll { !EZZKEvidenceNumberPolicy.isUsable(allocatedAt: $0.allocatedAt, at: now) }
        }
    }

    /// A second store may have allocated or retired numbers independently of the register.
    private func refreshLocked() -> Bool {
        guard persistenceError == nil else { return false }
        let current = LocalEvidenceStore.FileVersion(fileURL)
        guard current != fileVersion else { return true }
        guard let current, let data = try? Data(contentsOf: fileURL),
              let loaded = try? JSONDecoder.standard.decode([Entry].self, from: data) else {
            persistenceError = "Zoznam pridelených evidenčných čísel sa nepodarilo načítať. Súbor sa nezmenil."
            return false
        }
        entries = loaded
        fileVersion = current
        return true
    }

    private func update(_ change: (inout [Entry]) -> Void) -> Bool {
        queue.sync {
            guard persistenceError == nil else { return false }
            func failed() -> Bool {
                persistenceError = "Zoznam pridelených evidenčných čísel sa nepodarilo uložiť. Skontrolujte miesto na disku a prístup k súboru. Znovu spustite Chevron7."
                return false
            }
            // The pool needs its own stable lock across atomic replacements. The register
            // independently locks Evidence, so a failed row deletion still retires its number.
            let lock = open(storageRoot.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
            guard lock >= 0 else { return failed() }
            defer { close(lock) }
            guard refreshLocked() else { return false }
            var updated = entries
            change(&updated)
            guard updated != entries else { return true }
            do {
                try JSONEncoder.pretty.encode(updated).write(to: fileURL, options: .atomic)
                guard let current = LocalEvidenceStore.FileVersion(fileURL) else { return failed() }
                fileVersion = current
                entries = updated
                return true
            } catch {
                return failed()
            }
        }
    }
}

public extension EZZKError {
    /// Shown when EZZK refuses allocation with code 113: the account already holds an
    /// unconsumed number, and this build's pool did not know about it (allocated before
    /// the pool existed, from another device, or already spent by `remove(_:mode:)` locally
    /// while EZZK itself still counts it until midnight).
    static let numberLimitMessage =
        "EZZK vám už pridelilo evidenčné číslo, na ktoré ešte neprišiel záznam. Dokončite rozpracovanú konverziu alebo počkajte do polnoci."
}

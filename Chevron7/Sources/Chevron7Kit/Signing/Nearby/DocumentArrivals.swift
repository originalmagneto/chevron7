// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation

/// Which unsigned documents appeared in the shared folder from elsewhere, and whether to say so now.
/// It only compares listings. What it stores are short hashes, so it names no document.
public struct DocumentArrivals: Equatable, Sendable {
    public typealias Item = DocumentLibrary.Item
    fileprivate typealias Keys = Set<UInt64>

    /// Kept between launches.
    struct Memory: Codable, Equatable {
        fileprivate let folder: UInt64
        fileprivate var visited: Date
        fileprivate var known: Keys
        /// Added by this app and not listed yet.
        fileprivate var own: Keys = []
    }

    /// More documents may follow the first one, and a file may still be growing.
    static let quiet: TimeInterval = 20
    /// The least time between two notifications.
    static let pause: TimeInterval = 5 * 60
    /// The most contents that are kept after their files are gone.
    static let remembered = 1_000

    /// Nil until the first listing of a connected folder.
    private(set) var memory: Memory?
    private var launched = false
    private var listed: Keys = []
    /// Only in iCloud at the first listing after launch.
    private var late: Keys = []
    private var waiting: Keys = []
    /// Rows that keep their mark while the list is open.
    private var marked: Keys = []
    private var unannounced = false
    private var pending: Keys = []
    /// Announced already, or never to be.
    private var settled: Keys = []
    private var arrived = Date.distantPast
    private var announced = Date.distantPast
    /// Unsigned documents that came from elsewhere since Dokumenty were last open.
    public private(set) var count = 0

    private let countsUndownloaded: Bool

    /// State that cannot be read starts anew, silently. `countsUndownloaded` is for a screen that must not start
    /// downloads: a new PDF that is only in iCloud counts by its name, until its bytes tell more.
    public init(stored: Data? = nil, countsUndownloaded: Bool = false) {
        self.countsUndownloaded = countsUndownloaded
        memory = stored.flatMap { try? JSONDecoder().decode(Memory.self, from: $0) }
    }

    public var stored: Data? { memory.flatMap { try? JSONEncoder().encode($0) } }

    /// `own` are names that this app has just added. `visiting` says that the person has the list in front of them.
    public mutating func take(_ items: [Item], from grant: Data, own: [String] = [], visiting: Bool = false, now: Date = Date()) {
        let folder = Self.hash(grant), current = items.reduce(into: Keys()) { $0.formUnion(Self.keys($1)) }
        guard var memory, memory.folder == folder else {
            self = DocumentArrivals(countsUndownloaded: countsUndownloaded)
            memory = Memory(folder: folder, visited: now, known: current)
            launched = true
            listed = current
            return
        }
        memory.own.formUnion(own.map(Self.key))
        var fresh: [Keys] = []
        waiting = []
        count = 0
        unannounced = false
        for item in items {
            let keys = Self.keys(item)
            if !launched {
                settled.formUnion(keys)
                if !item.isLocal { late.formUnion(keys) }
            }
            let old = !late.isDisjoint(with: keys) && item.modified <= memory.visited
            if memory.own.remove(Self.key(item.name)) != nil || !memory.known.isDisjoint(with: keys) || old && item.isLocal {
                // Both the name and the content, so neither a rename nor a replacement makes it new later.
                memory.known.formUnion(keys)
                continue
            }
            if !settled.isDisjoint(with: keys) { settled.formUnion(keys) }
            // An old one that is only in iCloud waits for its bytes. The list would show no mark for it.
            guard !old else { continue }
            fresh.append(keys)
            guard isToSign(item) else { continue }
            waiting.formUnion(keys)
            count += 1
            guard settled.isDisjoint(with: keys) else { continue }
            unannounced = true
            if !keys.isSubset(of: pending) {
                pending.formUnion(keys)
                arrived = now
            }
        }
        launched = true
        if visiting {
            // Also those still only in iCloud: they get the mark once they turn out to be unsigned.
            fresh.forEach { marked.formUnion($0) }
            // A name is free again after its file is gone for two listings: one may miss a file that is being replaced.
            // Contents stay known, because iCloud can empty the folder and fill it again.
            let gone = memory.known.subtracting(current).filter { Self.isContent($0) || listed.contains($0) }
            let known = current.union(gone.count <= Self.remembered ? gone : gone.intersection(listed))
            // The list refreshes every few seconds. That alone is no reason to store anything.
            if known != memory.known || now.timeIntervalSince(memory.visited) >= 60 {
                memory.known = known
                memory.visited = now
            }
            (late, waiting, pending, settled, count, unannounced, announced) = ([], [], [], [], 0, false, .distantPast)
        }
        listed = current
        self.memory = memory
    }

    /// The person's own additions, known before the next listing shows them.
    public mutating func add(_ own: [String], to grant: Data) {
        guard memory?.folder == Self.hash(grant) else { return }
        memory?.own.formUnion(own.map(Self.key))
    }

    /// The list was opened again. Marks from the last time are gone.
    public mutating func opened() { marked = [] }

    public func isNew(_ item: Item) -> Bool {
        guard isToSign(item) else { return false }
        let keys = Self.keys(item)
        return !waiting.isDisjoint(with: keys) || !marked.isDisjoint(with: keys)
    }

    /// Worth downloading to see whether it has a signature.
    public func isUnseen(_ item: Item, in grant: Data) -> Bool {
        guard let memory, memory.folder == Self.hash(grant) else { return false }
        let keys = Self.keys(item)
        return memory.known.isDisjoint(with: keys) && !memory.own.contains(Self.key(item.name))
            && (item.modified > memory.visited || launched && late.isDisjoint(with: keys))
    }

    /// The number for a notification, at most once for each document. In front of the person the number in the
    /// window is enough, and nothing about it is announced later. While the app is busy it waits.
    public mutating func announcement(isActive: Bool, isBusy: Bool, now: Date = Date()) -> Int? {
        guard unannounced else { return nil }
        if !isActive {
            guard !isBusy, now.timeIntervalSince(arrived) >= Self.quiet, now.timeIntervalSince(announced) >= Self.pause else { return nil }
            announced = now
        }
        unannounced = false
        settled.formUnion(pending)
        return isActive ? nil : count
    }

    private func isToSign(_ item: Item) -> Bool {
        guard countsUndownloaded, !item.isLocal else { return item.isSigned == false }
        // Both apps name their signed files this way.
        return !item.isContainer && item.size <= DocumentLibrary.maxBytes
            && item.name.folding(options: .diacriticInsensitive, locale: nil)
                .range(of: "[-_] ?podpisane", options: [.regularExpression, .caseInsensitive]) == nil
    }

    // MARK: Texts

    public static func phrase(_ count: Int) -> String {
        short(count) + (count == 1 ? " dokument" : (2...4).contains(count) ? " dokumenty" : " dokumentov")
    }

    /// For the places that already say "Dokumenty".
    public static func short(_ count: Int) -> String {
        "\(count) " + (count == 1 ? "nový" : (2...4).contains(count) ? "nové" : "nových")
    }

    // MARK: Recognizing a file

    /// The name and the content, as far as a listing tells them.
    private static func keys(_ item: Item) -> Keys {
        // Two files without a size would look alike.
        guard item.size > 0 else { return [key(item.name)] }
        return [key(item.name), hash(Data("\(item.modified.timeIntervalSinceReferenceDate)/\(item.size)".utf8)) | 1]
    }

    /// The lowest bit tells the two kinds of keys apart.
    private static func isContent(_ key: UInt64) -> Bool { key & 1 == 1 }

    private static func key(_ name: String) -> UInt64 {
        hash(Data(name.precomposedStringWithCanonicalMapping.utf8)) & ~1
    }

    private static func hash(_ data: Data) -> UInt64 {
        SHA256.hash(data: data).prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
    }
}

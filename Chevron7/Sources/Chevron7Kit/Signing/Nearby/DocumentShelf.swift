// SPDX-License-Identifier: EUPL-1.2
import Foundation
import Observation

/// What the Dokumenty screen of either app shows. File work runs off the main thread.
@MainActor @Observable public final class DocumentShelf {
    /// Nil until the first listing of the connected folder.
    public private(set) var items: [DocumentLibrary.Item]? {
        didSet { lastSearch = nil }
    }
    /// The folder is connected but cannot be read now.
    public private(set) var unavailable = false
    public private(set) var working = false
    public var problem: String?
    public var search = "" {
        didSet { lastSearch = nil }
    }
    // Changing the selection redraws the list. Reuse just this query on this listing.
    @ObservationIgnored private var lastSearch: (locale: Locale, matches: [DocumentLibrary.Item])?
    private var grant: Data?

    /// Which of the files that are only in iCloud a listing may bring to this device.
    public enum Downloads: Sendable { case newest, unseen, none }
    @ObservationIgnored private let inbox: DocumentInbox?
    @ObservationIgnored private let downloads: Downloads
    @ObservationIgnored private let isVisit: @MainActor () -> Bool

    /// `isVisit` tells whether the person has this list in front of them. Then nothing in it stays new.
    public init(inbox: DocumentInbox? = nil, downloads: Downloads = .newest, isVisit: @escaping @MainActor () -> Bool = { false }) {
        (self.inbox, self.downloads, self.isVisit) = (inbox, downloads, isVisit)
    }

    public var found: [DocumentLibrary.Item] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let items, !words.isEmpty else { return items ?? [] }
        let locale = Locale.current
        if let lastSearch, lastSearch.locale == locale { return lastSearch.matches }
        let matches = items.filter { $0.title.localizedStandardContains(words) }
        lastSearch = (locale, matches)
        return matches
    }

    public func connect(_ grant: Data?) {
        guard grant != self.grant else { return }
        self.grant = grant
        items = nil
        unavailable = false
        problem = nil
    }

    /// Keeps the list current while its screen is visible. Cancel the task to stop.
    public func follow(_ grant: Data?) async {
        connect(grant)
        guard grant != nil else { return }
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(6))
        }
    }

    public func refresh() async {
        guard let grant else { return }
        do {
            try await PhoneOutputFolder.prepare(grant)
            let downloads = downloads, arrivals = inbox?.arrivals
            let listed = try await Task.detached(priority: .userInitiated) {
                try DocumentLibrary.list(grant) { item in
                    switch downloads {
                    case .newest: true
                    case .unseen: arrivals?.isUnseen(item, in: grant) == true
                    case .none: false
                    }
                }
            }.value
            guard grant == self.grant else { return }
            inbox?.take(listed, from: grant, visiting: isVisit())
            if items != listed { items = listed }
            unavailable = false
        } catch {
            guard grant == self.grant else { return }
            items = nil
            unavailable = true
        }
    }

    /// False when any of the files was not added.
    @discardableResult
    public func add(_ files: [URL]) async -> Bool {
        await change("Niektorý dokument sa nepodarilo pridať.") { grant in
            var failure: Error?
            for file in files {
                do { try DocumentLibrary.add(contentsOf: file, to: grant) } catch { failure = error }
            }
            if let failure { throw failure }
        }
    }

    /// Makes a copy to send. False also when another change is still running.
    public func copy(_ item: DocumentLibrary.Item, to file: URL) async -> Bool {
        await change("Dokument sa nepodarilo pripraviť na poslanie.") { try DocumentLibrary.copy(item.name, to: file, from: $0) }
    }

    public func rename(_ item: DocumentLibrary.Item, to title: String) async {
        guard title != item.title else { return }
        await change("Dokument sa nepodarilo premenovať.") { try DocumentLibrary.rename(item.name, to: title, in: $0) }
    }

    public func remove(_ item: DocumentLibrary.Item) async {
        await change("Dokument sa nepodarilo odstrániť.") { try DocumentLibrary.remove(item.name, from: $0) }
    }

    /// Bytes that are only in iCloud arrive in the background. The next listing shows them.
    public func download(_ item: DocumentLibrary.Item) async {
        await change("Dokument sa nepodarilo stiahnuť z iCloudu.") { try DocumentLibrary.download(item.name, in: $0) }
        if problem == nil { problem = "Dokument sa sťahuje z iCloudu. O chvíľu ho otvorte znova." }
    }

    @discardableResult
    private func change(_ fallback: String, _ work: @escaping @Sendable (Data) throws -> Void) async -> Bool {
        guard let grant, !working else { return false }
        working = true
        problem = nil
        defer { working = false }
        var succeeded = true
        do { try await Task.detached(priority: .userInitiated) { try work(grant) }.value }
        catch {
            succeeded = false
            problem = (error as? DocumentLibrary.Failure)?.errorDescription ?? fallback
        }
        await refresh()
        return succeeded
    }
}

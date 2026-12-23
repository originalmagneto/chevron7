// SPDX-License-Identifier: EUPL-1.2
import Foundation
import Observation

/// What the Dokumenty screen of either app shows. File work runs off the main thread.
@MainActor @Observable public final class DocumentShelf {
    /// Nil until the first listing of the connected folder.
    public private(set) var items: [DocumentLibrary.Item]?
    /// The folder is connected but cannot be read now.
    public private(set) var unavailable = false
    public private(set) var working = false
    public var problem: String?
    public var search = ""
    private var grant: Data?

    public init() {}

    public var found: [DocumentLibrary.Item] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let items, !words.isEmpty else { return items ?? [] }
        return items.filter { $0.title.localizedStandardContains(words) }
    }

    /// Keeps the list current while its screen is visible. Cancel the task to stop.
    public func follow(_ grant: Data?) async {
        if grant != self.grant {
            self.grant = grant
            items = nil
            unavailable = false
            problem = nil
        }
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
            let listed = try await Task.detached(priority: .userInitiated) { try DocumentLibrary.list(grant) }.value
            guard grant == self.grant else { return }
            if items != listed { items = listed }
            unavailable = false
        } catch {
            guard grant == self.grant else { return }
            items = nil
            unavailable = true
        }
    }

    public func add(_ files: [URL]) async {
        await change("Niektorý dokument sa nepodarilo pridať.") { grant in
            var failure: Error?
            for file in files {
                do { try DocumentLibrary.add(contentsOf: file, to: grant) } catch { failure = error }
            }
            if let failure { throw failure }
        }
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

    private func change(_ fallback: String, _ work: @escaping @Sendable (Data) throws -> Void) async {
        guard let grant, !working else { return }
        working = true
        problem = nil
        defer { working = false }
        do { try await Task.detached(priority: .userInitiated) { try work(grant) }.value }
        catch { problem = (error as? DocumentLibrary.Failure)?.errorDescription ?? fallback }
        await refresh()
    }
}

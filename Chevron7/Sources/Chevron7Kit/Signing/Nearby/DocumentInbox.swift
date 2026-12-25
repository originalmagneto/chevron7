// SPDX-License-Identifier: EUPL-1.2
import Foundation
import Observation

/// One for each app: what is new in the shared folder. Every listing of the folder goes through it.
@MainActor @Observable public final class DocumentInbox {
    @ObservationIgnored private let load: () -> Data?
    @ObservationIgnored private let save: (Data?) -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private let countsUndownloaded: Bool
    private(set) var arrivals: DocumentArrivals

    /// `load` runs only when the state is first needed: a phone cannot read it while it is locked.
    public init(countsUndownloaded: Bool = false, now: @escaping () -> Date = { Date() },
                load: @escaping () -> Data?, save: @escaping (Data?) -> Void) {
        (self.load, self.save, self.now, self.countsUndownloaded) = (load, save, now, countsUndownloaded)
        arrivals = DocumentArrivals(countsUndownloaded: countsUndownloaded)
    }

    public var count: Int { arrivals.count }
    public func isNew(_ item: DocumentLibrary.Item) -> Bool { arrivals.isNew(item) }

    /// Dokumenty were opened.
    public func opened() { change { $0.opened() } }

    /// Call it after an addition when no listing may follow. Otherwise the next listing does the same.
    public func collectOwn(in grant: Data) {
        let own = DocumentLibrary.takeOwn(in: grant)
        if !own.isEmpty { change { $0.add(own, to: grant) } }
    }

    /// The folder is no longer connected.
    public func forget() {
        let countsUndownloaded = countsUndownloaded
        change { $0 = DocumentArrivals(countsUndownloaded: countsUndownloaded) }
    }

    public func announcement(isActive: Bool, isBusy: Bool) -> Int? {
        var result: Int?
        change { result = $0.announcement(isActive: isActive, isBusy: isBusy, now: now()) }
        return result
    }

    func take(_ items: [DocumentLibrary.Item], from grant: Data, visiting: Bool) {
        let own = DocumentLibrary.takeOwn(in: grant)
        change { $0.take(items, from: grant, own: own, visiting: visiting, now: now()) }
    }

    /// Listings repeat every few seconds. Only a difference reaches the screens and the storage.
    private func change(_ work: (inout DocumentArrivals) -> Void) {
        var next = arrivals
        if !loaded {
            loaded = true
            next = DocumentArrivals(stored: load(), countsUndownloaded: countsUndownloaded)
        }
        let memory = next.memory
        work(&next)
        if next != arrivals { arrivals = next }
        if next.memory != memory { save(next.stored) }
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import CryptoTokenKit

@MainActor
@Observable
final class CardPresenceMonitor {
    static let shared = CardPresenceMonitor()

    // Expose only a counter to SwiftUI. Two cards can have the same driver,
    // and a removal followed by a reinsertion can land in one view update.
    private(set) var revision = 0
    @ObservationIgnored private var connectedTokens: Set<String>
    @ObservationIgnored private let watcher = TKTokenWatcher()
    @ObservationIgnored private var tokenIDsObservation: NSKeyValueObservation?

    private init() {
        connectedTokens = Self.cardTokens(watcher.tokenIDs)
        tokenIDsObservation = Self.watch(watcher, onChange: Self.hopToMain { [weak self] in self?.refresh() })
    }

    /// CryptoTokenKit calls both handlers on its XPC queue, not the main thread. A closure
    /// written inside this main-actor class would inherit main-actor isolation, and Swift 6
    /// traps on entry when it runs elsewhere (crash on inserting an eID card, 1.29.1).
    /// Building the handlers here keeps them nonisolated.
    private nonisolated static func watch(
        _ watcher: TKTokenWatcher,
        onChange: @escaping @Sendable () -> Void
    ) -> NSKeyValueObservation {
        watcher.setInsertionHandler { _ in onChange() }
        return watcher.observe(\.tokenIDs, options: [.new]) { _, _ in onChange() }
    }

    /// Wraps a main-actor action in a closure that any queue may call.
    nonisolated static func hopToMain(
        _ action: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable () -> Void {
        { Task { @MainActor in action() } }
    }

    private func refresh() {
        let tokens = Self.cardTokens(watcher.tokenIDs)
        guard tokens != connectedTokens else { return }
        connectedTokens = tokens
        revision &+= 1
    }

    static func cardTokens(_ ids: [String]) -> Set<String> {
        Set(ids.filter { !$0.lowercased().hasPrefix("apple.") && !$0.lowercased().hasPrefix("com.apple") })
    }
}

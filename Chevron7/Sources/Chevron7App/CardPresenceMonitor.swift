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
        watcher.setInsertionHandler { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        tokenIDsObservation = watcher.observe(\.tokenIDs, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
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

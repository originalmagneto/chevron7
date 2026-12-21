// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CryptoTokenKit
import Foundation

/// What the smart card readers show through CryptoTokenKit: each slot's name, state and
/// the ATR of the card in it. Reading it opens no card session and loads no vendor
/// driver, so it costs a few milliseconds, against a second and a Java process for the
/// engine's driver probe. Two equal snapshots mean no reader was plugged in or out and
/// no card was inserted, removed or swapped for a different kind.
public struct CardReaderSnapshot: Sendable, Equatable {
    public enum SlotState: Sendable, Equatable {
        case missing, empty, probing, muteCard, validCard, unknown
    }

    public struct Slot: Sendable, Equatable {
        public let name: String
        public let state: SlotState
        /// Hex of the card's ATR, nil without a valid card.
        public let atr: String?

        public init(name: String, state: SlotState, atr: String? = nil) {
            self.name = name
            self.state = state
            self.atr = atr
        }
    }

    public let slots: [Slot]

    public init(slots: [Slot]) {
        self.slots = slots.sorted { $0.name < $1.name }
    }

    /// A card answered in at least one reader.
    public var hasCard: Bool { slots.contains { $0.state == .validCard } }

    /// Exact ATR matches only. Keep the normal driver selection for mixed readers.
    var hasOnlySlovakEIDs: Bool {
        let cards = slots.filter { $0.state == .validCard }
        return !cards.isEmpty && cards.allSatisfy { card in
            guard let atr = card.atr else { return false }
            return CardDriver.slovakEIDATRs.contains { bytes in
                bytes.map { String(format: "%02x", $0) }.joined() == atr.lowercased()
            }
        }
    }

    /// The readers as they are now, or nil without the slot manager: it exists only with
    /// the `com.apple.security.smartcard` entitlement, so tests and helper processes get nil.
    @Sendable
    public static func current() async -> CardReaderSnapshot? {
        guard let manager = TKSmartCardSlotManager.default else { return nil }
        var slots: [Slot] = []
        for name in manager.slotNames {
            guard let slot = await manager.getSlot(withName: name) else {
                slots.append(Slot(name: name, state: .missing))
                continue
            }
            let state = SlotState(slot.state)
            let atr = state == .validCard
                ? slot.atr.map { $0.bytes.map { String(format: "%02x", $0) }.joined() }
                : nil
            slots.append(Slot(name: name, state: state, atr: atr))
        }
        return CardReaderSnapshot(slots: slots)
    }
}

private extension CardReaderSnapshot.SlotState {
    init(_ state: TKSmartCardSlot.State) {
        switch state {
        case .missing: self = .missing
        case .empty: self = .empty
        case .probing: self = .probing
        case .muteCard: self = .muteCard
        case .validCard: self = .validCard
        @unknown default: self = .unknown
        }
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation

/// The Register's filters: status, EZZK environment and the search text. Pure, so the
/// filtering is tested without the table.
enum EvidenceRegisterFilter {
    enum Environment: String, CaseIterable, Identifiable {
        case all
        case production
        case test
        case demo

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: "Všetky prostredia"
            case .production: "Ostrá evidencia"
            case .test: "Testovacia evidencia"
            case .demo: "Skúšobný režim"
            }
        }

        /// A row written before EZZK modes were stored matches only "Všetky prostredia":
        /// its environment is not known.
        func matches(_ mode: AppSettings.EZZKMode?) -> Bool {
            switch self {
            case .all: true
            case .production: mode == .production
            case .test: mode == .test
            case .demo: mode == .demo
            }
        }
    }

    /// One dashboard's current register and its matching rows. Selection, detail sheets and
    /// the minute clock still read live state, but need no new search over unchanged records.
    struct Rows {
        private weak var source: LocalEvidenceStore?
        private var revision: UInt64 = 0
        private var refreshedAt = Date.distantPast
        private(set) var records: [EvidenceRecord] = []
        private(set) var filtered: [EvidenceRecord] = []

        var status: EvidenceRecord.Status? { didSet { refresh() } }
        var environment: Environment = .all { didSet { refresh() } }
        var text = "" {
            didSet {
                // Appending digits to an evidence number can only narrow the previous matches.
                // Recheck all rows for arbitrary text, including combining characters.
                let narrows = !oldValue.isEmpty && text.hasPrefix(oldValue)
                    && text.utf8.allSatisfy { $0 == 45 || (48...57).contains($0) }
                refresh(narrowing: narrows)
            }
        }

        mutating func reload(from store: LocalEvidenceStore) {
            let snapshot = store.snapshot()
            // An unchanged minute tick must still invalidate the time-dependent overdue indicators.
            refreshedAt = Date()
            guard source !== store || revision != snapshot.revision else { return }
            records = snapshot.records
            source = store
            revision = snapshot.revision
            refresh()
        }

        private mutating func refresh(narrowing: Bool = false) {
            filtered = EvidenceRegisterFilter.apply(narrowing ? filtered : records,
                                                     status: status, environment: environment, text: text)
        }
    }

    static func isActive(status: EvidenceRecord.Status?, environment: Environment, text: String) -> Bool {
        status != nil || environment != .all || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func apply(_ records: [EvidenceRecord], status: EvidenceRecord.Status?,
                      environment: Environment, text: String) -> [EvidenceRecord] {
        var result = records
        if let status {
            result = result.filter { $0.status == status }
        }
        if environment != .all {
            result = result.filter { environment.matches($0.ezzkMode) }
        }
        guard !text.isEmpty else { return result }
        let query = text.lowercased()
        return result.filter {
            $0.originalName.lowercased().contains(query) ||
            $0.newDocumentName.lowercased().contains(query) ||
            ($0.evidenceNumber ?? "").lowercased().contains(query)
        }
    }
}

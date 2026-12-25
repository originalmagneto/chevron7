// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation

/// The sidebar's "Zaručené konverzie" section: the newest register rows, each with its
/// name, evidence number and EZZK state. Pure values, so the selection and the wording
/// are tested without SwiftUI; the state texts, symbols and tones are the Register's own.
enum SidebarConversionRows {
    /// Rows shown before "Zobraziť všetky" opens the Register.
    static let previewCount = 5

    struct Row: Identifiable, Equatable {
        let id: UUID
        let name: String
        let evidenceNumber: String
        let stateLabel: String
        let symbol: String
        let tone: EZZKRecordPresentation.Tone
        /// The EZZK environment the row's number came from; nil for a row written before modes
        /// were stored.
        var environment: AppSettings.EZZKMode? = nil
        /// A record-first conversion waiting in the background: the row opens it in ZaKo.
        var pendingStage: RecordFirstPending.Stage? = nil

        /// "Skúšobný" or "Test" beside the number; nothing for Ostrá evidencia.
        var environmentBadge: String? {
            EZZKEnvironmentBadgeModel.text(for: environment, form: .short)
        }

        var accessibilityLabel: String {
            let base = "Zaručená konverzia \(name), evidenčné číslo \(evidenceNumber), stav \(stateLabel)"
            guard let environment, environmentBadge != nil else { return base }
            return base + ", prostredie \(EZZKEnvironmentBadgeModel.text(for: environment, form: .list) ?? environment.label)"
        }
    }

    struct Section: Equatable {
        let rows: [Row]
        /// Every row in the register, for "Zobraziť všetky (N)".
        let total: Int

        var isEmpty: Bool { total == 0 }
        var hasMore: Bool { total > rows.count }
    }

    /// The newest conversions first (by conversion time, then by when the row was written).
    static func section(from records: [EvidenceRecord], limit: Int = previewCount, now: Date,
                        pendingStages: [UUID: RecordFirstPending.Stage] = [:]) -> Section {
        func newer(_ lhs: Int, _ rhs: Int) -> Bool {
            records[lhs].conversionTime != records[rhs].conversionTime
                ? records[lhs].conversionTime > records[rhs].conversionTime
                : records[lhs].createdAt > records[rhs].createdAt
        }

        // A sidebar refresh needs only five indices. Insert after ties to preserve input order.
        let count = min(max(limit, 0), records.count)
        var shown: [Int] = []
        if count > previewCount {
            // Avoid quadratic insertion for callers requesting a larger section.
            shown = Array(records.indices.sorted(by: newer).prefix(count))
        } else if count > 0 {
            shown = records.indices.prefix(count).sorted(by: newer)
            for index in records.indices.dropFirst(count) where newer(index, shown[count - 1]) {
                shown.removeLast()
                let position = shown.firstIndex { newer(index, $0) } ?? shown.endIndex
                shown.insert(index, at: position)
            }
        }

        // A conversion waiting in the background stays in view even past the newest five.
        if !pendingStages.isEmpty {
            let shownIDs = Set(shown.map { records[$0].id })
            shown += records.indices.filter {
                let id = records[$0].id
                return pendingStages[id] != nil && !shownIDs.contains(id)
            }.sorted(by: newer)
        }
        let rows = shown.map { index in
            row(for: records[index], now: now, pendingStage: pendingStages[records[index].id])
        }
        return Section(rows: rows, total: records.count)
    }

    static func row(for record: EvidenceRecord, now: Date, pendingStage: RecordFirstPending.Stage? = nil) -> Row {
        // The Register marks a row past its 24-hour deadline in red ("Po lehote"); the
        // sidebar says the same, unless the state itself says what to do next.
        let isOverdue = record.status.isSubmissionPendingState && now > record.submissionDeadline
        let stateLabel = UXLabels.evidenceStatusLabel(for: record.status, isOverdue: isOverdue)
        let showsOverdue = stateLabel != UXLabels.evidenceStatusLabel(for: record.status)
        // A Demo row never reached EZZK: its badge says so, its state is the simulation's.
        let isDemo = record.ezzkMode == .demo
        if let pendingStage,
           let waiting = RecordFirstPendingPresentation.state(stage: pendingStage, rowStatus: record.status) {
            return Row(id: record.id,
                       name: displayName(for: record),
                       evidenceNumber: nonEmpty(record.evidenceNumber) ?? "nezískané",
                       stateLabel: waiting.label,
                       symbol: waiting.symbol,
                       tone: waiting.tone,
                       environment: record.ezzkMode,
                       pendingStage: pendingStage)
        }
        return Row(id: record.id,
                   name: displayName(for: record),
                   evidenceNumber: nonEmpty(record.evidenceNumber) ?? "nezískané",
                   stateLabel: isDemo ? "Skúšobný režim, mimo EZZK" : stateLabel,
                   symbol: showsOverdue ? "clock.badge.exclamationmark" : record.status.sfSymbol,
                   tone: showsOverdue ? .failure : EZZKRecordPresentation.tone(for: record.status),
                   environment: record.ezzkMode)
    }

    /// The original's name, else the new document's, never an empty row.
    static func displayName(for record: EvidenceRecord) -> String {
        nonEmpty(record.originalName) ?? nonEmpty(record.newDocumentName) ?? "Bez názvu"
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// What became of one region on its way through the layered detection. Only the
/// evaluation tool listens; it shows at which stage a reviewed element was lost.
public struct DetectionTraceEvent: Codable, Sendable {
    public enum Stage: String, Codable, Sendable {
        /// A source proposed the region.
        case proposed
        /// Dropped by `CandidateMerger.passesGates`.
        case gated
        /// Left after near-identical regions were joined.
        case merged
        /// Dropped by `CandidateQualityFilter` as printed text or a ruled box.
        case filtered
        /// Discarded by the classifier.
        case discarded
        /// Accepted by the classifier.
        case accepted
        /// Reported to the reviewer after nested findings were reduced.
        case reported
    }

    public var stage: Stage
    public var pageIndex: Int
    public var box: NormalizedRect
    public var sources: String
    /// The hint before classification, the decided kind afterwards.
    public var kind: SecurityElement.Kind?
    public var decidedBy: String?
    /// The example vote for the region, whatever finally decided.
    public var voteKind: SecurityElement.Kind?
    public var voteSupport: Int?
    public var voteMargin: Double?
    public var voteDistance: Double?
}

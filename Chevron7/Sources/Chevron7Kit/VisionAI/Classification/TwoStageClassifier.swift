// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import CoreGraphics

/// kNN first (an exact match with an earlier review always decides); Foundation
/// Model when kNN is unsure; built-in hint, then a well supported kNN suggestion,
/// as last resort.
public struct TwoStageClassifier: Sendable {
    public let primary: any ElementClassifying
    public let secondary: (any ElementClassifying)?
    public let minimumSupport: Int
    public let minimumMargin: Double

    public init(primary: any ElementClassifying, secondary: (any ElementClassifying)?,
                minimumSupport: Int = 3, minimumMargin: Double = 0.25) {
        self.primary = primary
        self.secondary = secondary
        self.minimumSupport = minimumSupport
        self.minimumMargin = minimumMargin
    }

    /// Returns nil when the candidate should be discarded.
    /// `textCoverage`, when known, is forwarded to a Foundation Model secondary as
    /// extra evidence about the crop.
    public func classify(crop: CGImage, hint: SecurityElement.Kind?, hintConfidence: Double?,
                         textCoverage: Double? = nil) async -> ElementJudgement? {
        let primaryJudgement = (try? await primary.classify(crop: crop, hint: hint)) ?? .unsure
        var secondaryJudgement: ElementJudgement? = nil
        if !Self.isConfident(primaryJudgement, minimumSupport: minimumSupport, minimumMargin: minimumMargin),
           let secondary {
            secondaryJudgement = try? await Self.classify(secondary, crop: crop, hint: hint,
                                                          textCoverage: textCoverage)
        }
        return Self.decide(primary: primaryJudgement, secondary: secondaryJudgement, hint: hint,
                           hintConfidence: hintConfidence, minimumSupport: minimumSupport, minimumMargin: minimumMargin)
    }

    /// Routes to the text-coverage aware entry point when the secondary can use it.
    static func classify(_ classifier: any ElementClassifying, crop: CGImage,
                         hint: SecurityElement.Kind?, textCoverage: Double?) async throws -> ElementJudgement {
        if let foundationModel = classifier as? FoundationModelClassifier {
            return try await foundationModel.classify(crop: crop, hint: hint, textCoverage: textCoverage)
        }
        if let counting = classifier as? CallCountingClassifier {
            return try await counting.classify(crop: crop, hint: hint, textCoverage: textCoverage)
        }
        return try await classifier.classify(crop: crop, hint: hint)
    }

    /// Feature print distance within which a positive kNN vote decides alone: its
    /// nearest supporting example must be this close. A leave-one-document-out pass
    /// over the owner's bank of 2026-12-10 (309 entries) kept 132 right decisions
    /// and 2 wrong ones at 0.5, against 203 and 15 without a limit: the wrong ones
    /// were text, a bank logo and pieces of signatures whose nearest "signature"
    /// sat 0.54 to 0.96 away.
    public static let confidentPositiveDistance = 0.5
    /// Feature print distance within which a negative kNN vote vetoes a candidate:
    /// a rejection this close to another document's crop is the same thing again
    /// (the bank's letterhead on every page of two copies of one contract, its
    /// footer). In the same pass 11 vetoes at 0.35 were all right and none hid an
    /// element; distant text-block rejections (0.25 to 0.65 from almost any crop,
    /// 2026-12-09) still never veto unless they lie this close.
    public static let negativeVetoDistance = 0.35

    /// Whether the kNN vote decides on its own, without the model or the hint.
    ///
    /// An exact match decides alone, negatives included, so one rejection of the
    /// very same crop holds on the next run. Beyond an exact match a vote needs
    /// support and margin, and its nearest supporting example within
    /// `confidentPositiveDistance` (a positive) or `negativeVetoDistance` (a
    /// negative). A vote without a distance (not from the feature print kNN) keeps
    /// the old rule: a positive may decide, a negative never does.
    static func isConfident(_ j: ElementJudgement, minimumSupport: Int, minimumMargin: Double) -> Bool {
        if j.isExactMatch { return true }
        guard j.supportCount >= minimumSupport, j.margin >= minimumMargin else { return false }
        if j.kind != nil {
            return (j.nearestDistance ?? 0) <= confidentPositiveDistance
        }
        guard let nearest = j.nearestDistance else { return false }
        return nearest <= negativeVetoDistance
    }

    public static func decide(primary: ElementJudgement, secondary: ElementJudgement?,
                              hint: SecurityElement.Kind?, hintConfidence: Double?,
                              minimumSupport: Int, minimumMargin: Double) -> ElementJudgement? {
        // An unsure secondary (for example a model timeout) carries no information;
        // treat it like an absent secondary so hinted candidates are not discarded.
        // A decisive negative stays, even at confidence 0: the model did answer.
        let secondary = secondary.flatMap { $0.isUnsure ? nil : $0 }

        if isConfident(primary, minimumSupport: minimumSupport, minimumMargin: minimumMargin) {
            return primary.kind == nil ? nil : primary
        }
        if let secondary {
            guard let kind = secondary.kind else { return nil }
            var result = secondary
            if primary.kind == kind {
                result.confidence = 0.6 * secondary.confidence + 0.4 * primary.confidence
            }
            result.kind = kind
            return result
        }
        if let hint {
            return ElementJudgement(kind: hint, confidence: hintConfidence ?? 0.5, decidedBy: .builtInHint)
        }
        // No answer from the model and no hint: a positive kNN vote backed by enough
        // examples, too far to decide alone, still stands as a suggestion for the
        // reviewer. Before 2026-12-10 such candidates vanished whenever the model
        // timed out, so a Poverenie lost all four of its signatures.
        if primary.kind != nil, primary.supportCount >= minimumSupport {
            return primary
        }
        return nil
    }
}

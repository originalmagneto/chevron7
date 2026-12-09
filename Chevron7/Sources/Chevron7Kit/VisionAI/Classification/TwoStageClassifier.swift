// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import CoreGraphics

/// kNN first (an exact match with an earlier review always decides); Foundation
/// Model when kNN is unsure; built-in hint as last resort.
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

    /// Whether the kNN vote decides on its own, without the model or the hint.
    ///
    /// An exact match decides alone, negatives included, so one rejection of the
    /// very same crop holds on the next run. Beyond an exact match only a positive
    /// vote may be confident: a non-exact negative vote defers to the model and
    /// then the built-in hint. Rejections do not generalize. On the owner's bank
    /// of 2026-12-09 (192 entries, 35 negatives, mostly large text blocks) the
    /// negatives' feature prints sat 0.25 to 0.65 from almost any crop, so every
    /// candidate on a fresh scan voted negative with enough support and margin and
    /// ZaKo marked nothing on a page with a cord, a seal, stamps and signatures. A
    /// leave-one-document-out pass over that bank found no negative within 0.35 of
    /// a crop from another document, while positives within 0.35 were always right.
    static func isConfident(_ j: ElementJudgement, minimumSupport: Int, minimumMargin: Double) -> Bool {
        if j.isExactMatch { return true }
        return j.kind != nil && j.supportCount >= minimumSupport && j.margin >= minimumMargin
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
        return nil
    }
}

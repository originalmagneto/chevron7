// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// An electronic form as its own transformation shows it, for the confirmation before a
/// signature. The engine builds it from the same parameters the signature uses, so the
/// transformation is the one the signature references.
public enum FormVisualization: Sendable, Equatable {
    /// HTML or XHTML: untrusted markup from the portal's or the registry's XSLT.
    case html(String)
    case text(String)
    /// The form carries no transformation to show.
    case none
    /// The transformation produces something the panel cannot show (an XSL-FO, say).
    case unsupported(destinationType: String)

    static func decode(payload: [String: JSONValue]) throws -> FormVisualization {
        guard case .string(let kind)? = payload["kind"] else {
            throw SigningFailure.engine("The signing helper returned an incomplete form preview.")
        }
        switch kind {
        case "HTML", "TXT":
            guard case .string(let content)? = payload["content"] else {
                throw SigningFailure.engine("The signing helper returned an incomplete form preview.")
            }
            return kind == "HTML" ? .html(content) : .text(content)
        case "NONE":
            return .none
        case "UNSUPPORTED":
            if case .string(let destination)? = payload["destinationType"] {
                return .unsupported(destinationType: destination)
            }
            return .unsupported(destinationType: "")
        default:
            throw SigningFailure.engine("The signing helper returned an unknown form preview.")
        }
    }
}

/// The engine took longer than the provider waits for a form preview.
public enum FormVisualizationFailure: Error, Sendable, Equatable {
    case timedOut
}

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
    /// The text the signature references and, beside it, the form as its authority draws it.
    case page(FormPage)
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
            if kind == "HTML" { return .html(content) }
            guard case .string(let html)? = payload["page"] else { return .text(content) }
            var omitted: [String] = []
            if case .array(let values)? = payload["pageOmits"] {
                omitted = values.compactMap { if case .string(let value) = $0 { value } else { nil } }
            }
            return .page(FormPage(html: html, signedText: content, omitted: omitted))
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

/// A tax form drawn as a page. The page is only for reading; the signature names the
/// transformation that writes `signedText`.
public struct FormPage: Sendable, Equatable {
    /// Untrusted markup from the forms registry.
    public let html: String
    public let signedText: String
    /// "name: value" of the form's data the page does not show, such as a year its layout
    /// does not know yet.
    public let omitted: [String]

    public init(html: String, signedText: String, omitted: [String]) {
        self.html = html
        self.signedText = signedText
        self.omitted = omitted
    }

    /// What to tell the person about values missing on the page, nil when it shows them all.
    public var omissionNotice: String? {
        guard !omitted.isEmpty else { return nil }
        let named = omitted.prefix(3).joined(separator: ", ")
        let rest = omitted.count > 3 ? " a ďalšie" : ""
        return "Na tejto stránke chýba \(named)\(rest). Pozrite aj podpisovaný text."
    }
}

/// The engine took longer than the provider waits for a form preview.
public enum FormVisualizationFailure: Error, Sendable, Equatable {
    case timedOut
}

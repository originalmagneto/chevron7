// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Foundation

public enum PortalSigningLinkError: Error, Equatable, LocalizedError {
    case notASigningLink
    case missingLink
    case malformedHost
    case insecure(String)
    case hostNotAllowed(String)

    public var errorDescription: String? {
        switch self {
        case .notASigningLink, .missingLink, .malformedHost:
            "Odkaz na podpis je neúplný. Otvorte ho znova na portáli."
        case .insecure(let host):
            "Odkaz na podpis z \(host) nie je zabezpečený (chýba HTTPS), preto ho Chevron7 neotvorí."
        case .hostNotAllowed(let host):
            "Chevron7 podpisuje iba žiadosti z Autogram Portalu. Odkaz z \(host) neotvorí."
        }
    }
}

/// A `chevron7://sign?linkUrl=...` link from Autogram Portal, checked before anything is fetched:
/// the JSON must come over HTTPS (default port) from a portal Chevron7 knows, with no credentials
/// and no percent-encoded host in the URL.
public struct PortalSigningLink: Equatable, Sendable {
    public let jsonURL: URL
    public var host: String { jsonURL.host?.lowercased() ?? "" }

    public static func isPortalSigningURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == ProductIdentity.urlScheme && url.host?.lowercased() == "sign"
    }

    public static func allowedHosts(configuredPortal: URL?) -> Set<String> {
        var hosts: Set<String> = ["agp.slovensko.digital", "agp.dev.slovensko.digital"]
        if let host = configuredPortal?.host?.lowercased() { hosts.insert(host) }
        return hosts
    }

    /// The host as an alert may show it: the lowercased percent-encoded form, at most 100 characters.
    /// Nil when the host carries a percent escape, whitespace or a control character (decoded text a
    /// page could use to put its own words into an alert).
    static func displayHost(of url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = components.percentEncodedHost, !raw.isEmpty, !raw.contains("%") else { return nil }
        func unsafe(_ text: String) -> Bool {
            text.unicodeScalars.contains { $0.properties.isWhitespace || $0.properties.generalCategory == .control }
        }
        if unsafe(raw) || unsafe(url.host ?? "") { return nil }
        return String(raw.lowercased().prefix(100))
    }

    public static func parse(_ url: URL, allowedHosts: Set<String>) throws -> PortalSigningLink {
        guard isPortalSigningURL(url) else { throw PortalSigningLinkError.notASigningLink }
        let linkItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.filter { $0.name == "linkUrl" } ?? []
        guard linkItems.count == 1, let value = linkItems[0].value,
              let json = URL(string: value), json.host != nil else {
            throw PortalSigningLinkError.missingLink
        }
        guard let host = displayHost(of: json) else { throw PortalSigningLinkError.malformedHost }
        guard json.scheme?.lowercased() == "https" else { throw PortalSigningLinkError.insecure(host) }
        guard let components = URLComponents(url: json, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              json.user == nil, json.password == nil,
              json.port == nil || json.port == 443,
              allowedHosts.contains(host) else {
            throw PortalSigningLinkError.hostNotAllowed(host)
        }
        return PortalSigningLink(jsonURL: json)
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Foundation

public enum PortalSigningLinkError: Error, Equatable, LocalizedError {
    case notASigningLink
    case missingLink
    case insecure(String)
    case hostNotAllowed(String)

    public var errorDescription: String? {
        switch self {
        case .notASigningLink, .missingLink:
            "Odkaz na podpis je neúplný. Otvorte ho znova na portáli."
        case .insecure(let host):
            "Odkaz na podpis z \(host) nie je zabezpečený (chýba HTTPS), preto ho Chevron7 neotvorí."
        case .hostNotAllowed(let host):
            "Chevron7 podpisuje iba žiadosti z Autogram Portalu. Odkaz z \(host) neotvorí."
        }
    }
}

/// A `chevron7://sign?linkUrl=...` link from Autogram Portal, checked before anything is fetched:
/// the JSON must come over HTTPS from a portal Chevron7 knows, with no credentials in the URL.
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

    public static func parse(_ url: URL, allowedHosts: Set<String>) throws -> PortalSigningLink {
        guard isPortalSigningURL(url) else { throw PortalSigningLinkError.notASigningLink }
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "linkUrl" })?.value,
              let json = URL(string: value), let host = json.host?.lowercased() else {
            throw PortalSigningLinkError.missingLink
        }
        guard json.scheme?.lowercased() == "https" else { throw PortalSigningLinkError.insecure(host) }
        guard json.user == nil, json.password == nil, allowedHosts.contains(host) else {
            throw PortalSigningLinkError.hostNotAllowed(host)
        }
        return PortalSigningLink(jsonURL: json)
    }
}

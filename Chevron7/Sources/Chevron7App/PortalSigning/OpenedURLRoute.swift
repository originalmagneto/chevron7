// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Chevron7Kit
import Foundation

/// Where a URL macOS hands to `AppDelegate.application(_:open:)` goes: an Autogram Portal
/// link (`chevron7://sign?...`) to portal signing, PDFs and containers from Finder to the
/// signing section as before. Other `chevron7://` hosts (a future EZZK login callback) are
/// left to their own handlers and dropped here, as is every file Chevron7 does not open.
enum OpenedURLRoute: Equatable {
    case portalSigning(URL)
    case documents([URL])

    /// One route per portal link, in order, then one for all documents.
    static func route(_ urls: [URL]) -> [OpenedURLRoute] {
        var routes = urls.filter(PortalSigningLink.isPortalSigningURL).map(OpenedURLRoute.portalSigning)
        let files = urls.filter { $0.scheme?.lowercased() != ProductIdentity.urlScheme }
        let documents = ExternalDocumentOpen.acceptedURLs(files)
        if !documents.isEmpty { routes.append(.documents(documents)) }
        return routes
    }
}

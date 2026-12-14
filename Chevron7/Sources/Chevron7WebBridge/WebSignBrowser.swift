// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// The browser extension a web signing request came through.
///
/// Decided by the code signature of the process that connected to the app, never
/// by the request: the page builds the request and could claim any browser.
/// The Chromium host serves Chrome, Edge, Brave and Arc alike and does not yet
/// check which one started it, so all of them show as Chrome.
public enum WebSignBrowser: Sendable, Equatable {
    case safari
    case chrome

    /// The browser behind a peer the app admitted for web signing. The Safari
    /// appex and `webbridge-probe`, which stands in for it, count as Safari.
    public init(peer: WebBridgePeer) {
        self = peer == .browserHost ? .chrome : .safari
    }

    /// The origin line in the signing panel, after the page's host.
    public var extensionLabel: String {
        switch self {
        case .safari: "rozšírenie Safari"
        case .chrome: "rozšírenie Chrome"
        }
    }

    /// SF Symbol for the origin pill. Chrome's logo is not a system symbol.
    public var symbolName: String {
        switch self {
        case .safari: "safari"
        case .chrome: "globe"
        }
    }
}

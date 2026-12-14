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

    /// Bundle identifiers of the apps this browser can be, lowercased. The panel
    /// sits over their front window and hands the keyboard back to them.
    public var bundleIdentifiers: Set<String> {
        switch self {
        case .safari:
            ["com.apple.safari"]
        case .chrome:
            ["com.google.chrome", "com.google.chrome.beta", "com.google.chrome.dev",
             "com.google.chrome.canary", "com.google.chrome.for.testing", "org.chromium.chromium",
             "com.microsoft.edgemac", "com.microsoft.edgemac.beta", "com.microsoft.edgemac.dev",
             "com.microsoft.edgemac.canary", "com.brave.browser", "com.brave.browser.beta",
             "com.brave.browser.nightly", "com.vivaldi.vivaldi", "company.thebrowser.browser"]
        }
    }

    /// Whether an app with this bundle identifier is one of this browser's apps.
    public func isApp(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    /// SF Symbol for the origin pill. Chrome's logo is not a system symbol.
    public var symbolName: String {
        switch self {
        case .safari: "safari"
        case .chrome: "globe"
        }
    }
}

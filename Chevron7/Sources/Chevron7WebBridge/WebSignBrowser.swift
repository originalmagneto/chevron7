// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// The browser extension a web signing request came through.
///
/// The app decides Safari or Chromium from the code signature of the process that
/// connected to it, never from the request: the page builds the request and could
/// claim any browser. Which Chromium browser comes from the native messaging host,
/// which checked its parent's signature (`ChromiumParentCheck`) and wrote the
/// browser into the request over anything the page put there.
public enum WebSignBrowser: Sendable, Equatable {
    case safari
    case chromium(ChromiumBrowser)

    /// The browser of a request that arrived over a connection the app admitted.
    ///
    /// - Parameters:
    ///   - fromChromiumHost: whether the connecting process is signed as the
    ///     Chromium host. Only then is `named` read.
    ///   - named: `WebSignRequest.browser`. An older host or an unknown name falls
    ///     back to Chrome, which serves most people.
    public init(fromChromiumHost: Bool, named: String?) {
        guard fromChromiumHost else { self = .safari; return }
        self = .chromium(named.flatMap(ChromiumBrowser.init(rawValue:)) ?? .chrome)
    }

    /// The origin line in the signing panel, after the page's host.
    public var extensionLabel: String {
        switch self {
        case .safari: "rozšírenie Safari"
        case .chromium(let browser): "rozšírenie \(browser.displayName)"
        }
    }

    /// Bundle identifiers of the apps this browser can be, lowercased. The panel
    /// sits over their front window and hands the keyboard back to them.
    public var bundleIdentifiers: Set<String> {
        switch self {
        case .safari: ["com.apple.safari"]
        case .chromium(let browser): browser.bundleIdentifiers
        }
    }

    /// Whether an app with this bundle identifier is one of this browser's apps.
    public func isApp(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    /// SF Symbol for the origin pill. Chromium logos are not system symbols.
    public var symbolName: String {
        switch self {
        case .safari: "safari"
        case .chromium: "globe"
        }
    }
}

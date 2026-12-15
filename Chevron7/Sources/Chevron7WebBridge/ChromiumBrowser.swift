// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// A Chromium browser that may start the Chevron7 native messaging host.
///
/// The host relays only for a parent process whose code signature belongs to one
/// of these: the right team and one of its bundle identifiers
/// (`ChromiumParentCheck`). Chrome for Testing is signed ad hoc, with no team, so
/// no signature can tell it from any other ad hoc binary; the host accepts it
/// only while the host itself is a development build without a team.
public enum ChromiumBrowser: String, CaseIterable, Codable, Sendable {
    case chrome
    case chromeForTesting
    case edge
    case brave
    case arc
    case vivaldi

    /// The name people know, also used in the signing panel.
    public var displayName: String {
        switch self {
        case .chrome: "Chrome"
        case .chromeForTesting: "Chrome for Testing"
        case .edge: "Edge"
        case .brave: "Brave"
        case .arc: "Arc"
        case .vivaldi: "Vivaldi"
        }
    }

    /// The Apple Developer team that signs the browser, nil for an ad hoc build.
    ///
    /// Chrome and Brave were read from the installed apps (2026-12-14); Edge and
    /// Vivaldi from their publishers' signing documentation; Arc from a software
    /// catalog only, so check it with `codesign -dv` on a Mac that has Arc.
    public var teamIdentifier: String? {
        switch self {
        case .chrome: "EQHXZ8M8AV"
        case .chromeForTesting: nil
        case .edge: "UBF8T346G9"
        case .brave: "KL8N8XSYF4"
        case .arc: "S6N382Y83G"
        case .vivaldi: "4XF3XNRN6Y"
        }
    }

    /// Code signing identifiers of the browser's main executable, which for these
    /// apps are their bundle identifiers, every release channel included. Chrome for
    /// Testing's ad hoc signature carries its product name instead.
    public var signingIdentifiers: [String] {
        switch self {
        case .chrome: ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"]
        case .chromeForTesting: ["Google Chrome for Testing", "com.google.chrome.for.testing"]
        case .edge: ["com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev",
                     "com.microsoft.edgemac.Canary"]
        case .brave: ["com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly"]
        case .arc: ["company.thebrowser.Browser"]
        case .vivaldi: ["com.vivaldi.Vivaldi", "com.vivaldi.Vivaldi.snapshot"]
        }
    }

    /// Bundle identifiers of the running apps, lowercased, for finding the
    /// browser's window and giving it the keyboard back.
    public var bundleIdentifiers: Set<String> {
        switch self {
        case .chromeForTesting: ["com.google.chrome.for.testing"]
        default: Set(signingIdentifiers.map { $0.lowercased() })
        }
    }

    /// User data folders below `~/Library/Application Support`, one per release
    /// channel. Each reads `NativeMessagingHosts/<host>.json` from its own folder.
    /// Chrome for Testing gets none: a release host refuses it anyway.
    public var userDataPaths: [String] {
        switch self {
        case .chrome: ["Google/Chrome", "Google/Chrome Beta", "Google/Chrome Dev", "Google/Chrome Canary"]
        case .chromeForTesting: []
        case .edge: ["Microsoft Edge", "Microsoft Edge Beta", "Microsoft Edge Dev", "Microsoft Edge Canary"]
        case .brave: ["BraveSoftware/Brave-Browser", "BraveSoftware/Brave-Browser-Beta",
                      "BraveSoftware/Brave-Browser-Nightly"]
        case .arc: ["Arc/User Data"]
        case .vivaldi: ["Vivaldi"]
        }
    }
}

/// Decides whether the process that started the native messaging host is a
/// browser the host may relay for. Pure, so it is tested with plain values; the
/// host reads the signature and then confirms the match against
/// `requirement(for:identifier:)`, so a forged signing information dictionary
/// cannot pass.
public enum ChromiumParentCheck {
    /// What the parent's code signature says about it.
    public struct Signature: Equatable, Sendable {
        public let identifier: String?
        public let teamIdentifier: String?

        public init(identifier: String?, teamIdentifier: String?) {
            self.identifier = identifier
            self.teamIdentifier = teamIdentifier
        }
    }

    /// The browser the parent is, or nil to refuse.
    ///
    /// - Parameters:
    ///   - parent: the parent's signature, nil when it could not be read.
    ///   - hostTeamIdentifier: the host's own team. A release host has one and then
    ///     refuses Chrome for Testing, whose ad hoc signature proves nothing.
    public static func browser(parent: Signature?, hostTeamIdentifier: String?) -> ChromiumBrowser? {
        guard let parent, let identifier = parent.identifier?.lowercased(), !identifier.isEmpty else { return nil }
        guard let team = parent.teamIdentifier, !team.isEmpty else {
            guard hostTeamIdentifier == nil else { return nil }
            return ChromiumBrowser.chromeForTesting.signingIdentifiers
                .contains { $0.lowercased() == identifier } ? .chromeForTesting : nil
        }
        return ChromiumBrowser.allCases.first { browser in
            browser.teamIdentifier == team
                && browser.signingIdentifiers.contains { $0.lowercased() == identifier }
        }
    }

    /// The code requirement the parent must satisfy for `browser`, with the
    /// identifier as its signature spells it. Nil for Chrome for Testing, which has
    /// no certificate to anchor to.
    public static func requirement(for browser: ChromiumBrowser, identifier: String) -> String? {
        guard let team = browser.teamIdentifier else { return nil }
        let quoted = identifier.replacingOccurrences(of: "\"", with: "")
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(quoted)\""
    }

    /// A message from the extension with the browser written into its signing
    /// request, over whatever the page sent. Other kinds, and a request that is not
    /// a JSON object, pass unchanged: the app rejects a broken request itself.
    public static func message(_ message: [String: Any], naming browser: ChromiumBrowser) -> [String: Any] {
        guard let kind = message["kind"] as? String, kind == "sign" || kind == "sign-begin",
              let text = message["request"] as? String,
              var request = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            return message
        }
        request["browser"] = browser.rawValue
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let named = String(data: data, encoding: .utf8) else { return message }
        var result = message
        result["request"] = named
        return result
    }
}

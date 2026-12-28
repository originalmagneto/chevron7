// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI
import WebKit
import Chevron7Kit

/// An electronic form as its own transformation shows it, in the slot the PDF preview uses,
/// so a form is read the way the person reads a PDF before signing it.
struct WebSigningFormPreview: View {
    let preview: WebSigningCoordinator.FormPreview
    let filename: String
    var onDisplayFailure: @MainActor () -> Void = {}
    @State private var enlarged = false
    @State private var showsSignedText = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            pageControls
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white)
                .environment(\.colorScheme, .light)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            HStack {
                Text("Náhľad formulára")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    enlarged = true
                } label: {
                    Label("Otvoriť náhľad", systemImage: "eye")
                }
                .controlSize(.small)
                .disabled(!preview.isRendered)
            }
        }
        .sheet(isPresented: $enlarged) {
            enlargedPreview
        }
    }

    /// The page and the text the signature names, with what the page leaves out.
    @ViewBuilder
    private var pageControls: some View {
        if case .page(let page) = preview {
            Picker("Zobrazenie formulára", selection: $showsSignedText) {
                Text("Formulár").tag(false)
                Text("Podpisovaný text").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if !showsSignedText, let notice = page.omissionNotice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch preview {
        case .loading:
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Pripravujem náhľad formulára…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .html(let html):
            FormHTMLView(html: html, fitsWidth: true, onFailure: onDisplayFailure)
        case .text(let text):
            FormTextView(text: text)
        case .page(let page):
            if showsSignedText {
                FormTextView(text: page.signedText)
            } else {
                FormHTMLView(html: page.html, fitsWidth: true, onFailure: onDisplayFailure)
            }
        case .unavailable(let message):
            VStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
    }

    private var enlargedPreview: some View {
        VStack(spacing: 0) {
            HStack {
                Label(filename, systemImage: "doc.text")
                    .labelStyle(ChevronSectionLabelStyle())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Zavrieť") { enlarged = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            .chevronWorkspace()
            if case .page = preview {
                VStack(alignment: .leading, spacing: 8) { pageControls }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], 12)
                    .chevronWorkspace()
            }
            Divider()
            Group {
                switch preview {
                case .html(let html):
                    FormHTMLView(html: html, fitsWidth: false, onFailure: { enlarged = false; onDisplayFailure() })
                case .text(let text):
                    FormTextView(text: text)
                case .page(let page):
                    if showsSignedText {
                        FormTextView(text: page.signedText)
                    } else {
                        FormHTMLView(html: page.html, fitsWidth: false, onFailure: { enlarged = false; onDisplayFailure() })
                    }
                case .loading, .unavailable:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 560, idealHeight: 760)
    }
}

/// A text transformation's output, as the form's authors laid it out with tabs and lines.
private struct FormTextView: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.black)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
    }
}

/// The form's HTML in a web view that runs no script of the page, loads nothing (every URL
/// is blocked by a content rule list and the page's own Content Security Policy), follows
/// no link and keeps nothing: the markup comes from the portal's or the registry's XSLT.
struct FormHTMLView: NSViewRepresentable {
    let html: String
    /// Scales the page down so the form's width fits the panel's slot.
    let fitsWidth: Bool
    /// The page could not be shown; the caller falls back to something else.
    var onFailure: @MainActor () -> Void = {}

    static let ruleListIdentifier = "chevron7-form-preview-block-everything"

    /// Placed right after the output's XML declaration and DOCTYPE, so the parser takes it into
    /// the document's head before anything of the form's own markup. Before the DOCTYPE it would
    /// put WebKit into quirks mode, where the RPVS form (`html { display: table }`) drew nothing.
    static let seal = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:">\
        <meta name="color-scheme" content="light">\
        <style>html{background:#fff;color:#000;color-scheme:light}</style>
        """

    static func sealed(_ html: String) -> String {
        let pattern = #"^\x{FEFF}?\s*(<\?xml[^>]*\?>\s*)?(<!DOCTYPE[^>]*>)?"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let prologue = Range(match.range, in: html) else {
            return seal + html
        }
        return String(html[prologue]) + seal + String(html[prologue.upperBound...])
    }

    /// The slot is narrower than most forms are drawn for: a little smaller reads better there.
    static let slotZoom = 0.85

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.appearance = NSAppearance(named: .aqua)
        webView.underPageBackgroundColor = .white
        webView.allowsMagnification = true
        if fitsWidth { webView.pageZoom = Self.slotZoom }
        webView.setAccessibilityLabel("Náhľad formulára")
        context.coordinator.fitsWidth = fitsWidth
        context.coordinator.onFailure = onFailure
        context.coordinator.load(html, into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.fitsWidth = fitsWidth
        context.coordinator.onFailure = onFailure
        if context.coordinator.loadedHTML != html {
            context.coordinator.load(html, into: webView)
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedHTML: String?
        var fitsWidth = true
        var onFailure: @MainActor () -> Void = {}
        var loadTask: Task<Void, Never>?
        /// The load of the form itself; a link the policy cancels is not a failure.
        private var formNavigation: WKNavigation?

        /// Nothing is loaded until the rule list is in place; without it the page stays blank.
        func load(_ html: String, into webView: WKWebView) {
            loadedHTML = html
            loadTask?.cancel()
            loadTask = Task { [weak self, weak webView] in
                let rules = await Self.blockEverything()
                guard !Task.isCancelled, let self, let webView else { return }
                guard let rules else {
                    // Without the rule list nothing is loaded at all.
                    self.onFailure()
                    return
                }
                let controller = webView.configuration.userContentController
                controller.removeAllContentRuleLists()
                controller.add(rules)
                self.formNavigation = webView.loadHTMLString(FormHTMLView.sealed(html), baseURL: nil)
            }
        }

        private static func blockEverything() async -> WKContentRuleList? {
            guard let store = WKContentRuleListStore.default() else { return nil }
            if let existing = try? await store.contentRuleList(forIdentifier: FormHTMLView.ruleListIdentifier) {
                return existing
            }
            return try? await store.compileContentRuleList(
                forIdentifier: FormHTMLView.ruleListIdentifier,
                encodedContentRuleList: ClausePresentationRenderer.blockEverythingRules)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Only the HTML string itself (about:blank) loads; no link or redirect leaves it.
            decisionHandler(navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if navigation === formNavigation { onFailure() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            if navigation === formNavigation { onFailure() }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onFailure()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard fitsWidth else { return }
            // The app's own script, in its own world; the page's scripts stay off.
            webView.evaluateJavaScript("Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0)",
                                       in: nil, in: .defaultClient) { [weak webView] result in
                guard let webView, case .success(let value) = result,
                      let width = (value as? NSNumber)?.doubleValue, width > 0 else { return }
                // The width is in CSS pixels; a form wider than the slot at the slot's zoom
                // is scaled down to fit.
                let available = Double(webView.bounds.width)
                guard available > 0, width * FormHTMLView.slotZoom > available else { return }
                webView.pageZoom = max(0.4, available / width)
            }
        }
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7App
import Chevron7Kit
import Chevron7TestSupport
import Chevron7WebBridge

/// An electronic form in the Safari panel is shown as its own transformation renders it,
/// beside the controls: the panel opens at once, the preview follows, a failure leaves the
/// XML excerpt, and a late preview never lands after the panel closed.
@MainActor
final class WebSigningFormPreviewTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUp() async throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("web-form-preview-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: temporaryRoot)
    }

    private func makeCoordinator(provider: any QualifiedSigningProviding) -> WebSigningCoordinator {
        let settings = makeSettingsStore()
        settings.useRealSigningProvider(provider)
        return WebSigningCoordinator(settingsStore: settings,
                                     signedDocumentStore: SignedDocumentStore(defaults: MemoryUserDefaults(),
                                                                              trash: { _ in }),
                                     prompt: QuietPrompt(),
                                     signatureCheck: WebSigningSignatureCheck(temporaryRoot: temporaryRoot))
    }

    private func formRequest() -> WebSignRequest {
        let xml = #"<PartnerData xmlns="http://schemas.gov.sk/form/x/1.5"><Name>ACME</Name></PartnerData>"#
        return WebSignRequest(requestID: "Signature-1", filename: "Oznamenie.xml",
                              content: Data(xml.utf8).base64EncodedString(),
                              payloadMimeType: "application/xml;base64", signatureLevel: "XAdES_BASELINE_B",
                              eform: EFormSigningAttributes(transformation: "<xsl:stylesheet/>",
                                                            identifier: "http://schemas.gov.sk/form/x/1.5"),
                              pageHost: "rpvs.gov.sk")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    func testTheFormIsRenderedWithTheAttributesItsSignatureCarries() async throws {
        let provider = VisualizingProvider(answer: .html("<h1>ACME</h1>"))
        let coordinator = makeCoordinator(provider: provider)
        let handling = Task { try await coordinator.handle(formRequest()) }
        try await waitUntil { coordinator.pending != nil }
        XCTAssertEqual(coordinator.formPreview, .loading)

        provider.release()
        try await waitUntil { coordinator.formPreview == .html("<h1>ACME</h1>") }
        XCTAssertEqual(provider.received?.filename, "Oznamenie.xml")
        XCTAssertEqual(provider.received?.eform.identifier, "http://schemas.gov.sk/form/x/1.5")
        XCTAssertEqual(provider.received?.eform.transformation, "<xsl:stylesheet/>")

        coordinator.cancel()
        _ = try? await handling.value
        XCTAssertNil(coordinator.formPreview)
    }

    /// A page the web view cannot show gives way to the text the signature references.
    func testATaxFormFallsBackToItsSignedText() async throws {
        let page = FormPage(html: "<p>strana</p>", signedText: "text", omitted: ["Rok: 2026"])
        let provider = VisualizingProvider(answer: .page(page))
        let coordinator = makeCoordinator(provider: provider)
        let handling = Task { try await coordinator.handle(formRequest()) }
        provider.release()
        try await waitUntil { coordinator.formPreview == .page(page) }
        XCTAssertEqual(coordinator.formPreview?.isRendered, true)

        coordinator.formPreviewCouldNotBeShown()
        XCTAssertEqual(coordinator.formPreview, .text("text"))
        coordinator.cancel()
        _ = try? await handling.value
    }

    func testAPreviewThatArrivesAfterThePanelClosedIsDropped() async throws {
        let provider = VisualizingProvider(answer: .text("Všeobecná agenda"))
        let coordinator = makeCoordinator(provider: provider)
        let handling = Task { try await coordinator.handle(formRequest()) }
        try await waitUntil { provider.received != nil }

        coordinator.cancel()
        _ = try? await handling.value
        provider.release()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(coordinator.formPreview)
    }

    func testAProviderWithoutTheEngineLeavesTheXMLExcerpt() async throws {
        let coordinator = makeCoordinator(provider: DemoSigningProvider())
        let handling = Task { try await coordinator.handle(formRequest()) }
        defer { handling.cancel() }
        try await waitUntil {
            if case .unavailable = coordinator.formPreview { return true }
            return false
        }
        XCTAssertNotNil(coordinator.pending?.xmlExcerpt)
        XCTAssertEqual(coordinator.formPreview?.isRendered, false)
        coordinator.cancel()
        _ = try? await handling.value
    }

    func testAPDFNeedsNoFormPreview() async throws {
        let coordinator = makeCoordinator(provider: VisualizingProvider(answer: .html("x")))
        let request = WebSignRequest(requestID: "Signature-1", filename: "zmluva.pdf",
                                     content: Data("%PDF-1.7\n%%EOF".utf8).base64EncodedString(),
                                     payloadMimeType: "application/pdf;base64", signatureLevel: "PAdES_BASELINE_B")
        let handling = Task { try await coordinator.handle(request) }
        try await waitUntil { coordinator.pending != nil }
        XCTAssertNil(coordinator.formPreview)
        coordinator.cancel()
        _ = try? await handling.value
    }

    func testWhatTheEngineCannotShowBecomesAnExplanation() {
        XCTAssertEqual(WebSigningCoordinator.formPreview(of: .html("<p/>")), .html("<p/>"))
        XCTAssertEqual(WebSigningCoordinator.formPreview(of: .text("t")), .text("t"))
        XCTAssertFalse(WebSigningCoordinator.formPreview(of: .none).isRendered)
        XCTAssertFalse(WebSigningCoordinator.formPreview(of: .unsupported(destinationType: "FO")).isRendered)
        XCTAssertTrue(WebSigningCoordinator.formPreviewFailure(FormVisualizationFailure.timedOut)
            .contains("príliš dlho"))
    }

    /// The policy comes before anything of the form's own markup, yet after its DOCTYPE: before
    /// it, WebKit fell into quirks mode and drew the RPVS form blank.
    func testTheRenderedMarkupIsSealedRightAfterItsPrologue() {
        let doctype = #"<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">"#
        let page = "<html><head><link rel=stylesheet href=https://x.test/a.css></head></html>"
        XCTAssertEqual(FormHTMLView.sealed(doctype + "\n" + page), doctype + FormHTMLView.seal + "\n" + page)
        let xhtml = #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n<!DOCTYPE html>"
        XCTAssertEqual(FormHTMLView.sealed(xhtml + page), xhtml + FormHTMLView.seal + page)
        XCTAssertEqual(FormHTMLView.sealed(page), FormHTMLView.seal + page)
        XCTAssertTrue(FormHTMLView.seal.hasPrefix(#"<meta http-equiv="Content-Security-Policy" content="default-src 'none';"#))
    }
}

private final class VisualizingProvider: QualifiedSigningProviding, @unchecked Sendable {
    struct Received {
        let filename: String?
        let eform: EFormSigningAttributes
    }

    private let lock = NSLock()
    private let answer: FormVisualization
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false
    private var _received: Received?

    init(answer: FormVisualization) {
        self.answer = answer
    }

    var received: Received? { lock.withLock { _received } }

    func release() {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume()
    }

    func visualizeForm(_ data: Data, filename: String?, eform: EFormSigningAttributes) async throws -> FormVisualization {
        lock.withLock { _received = Received(filename: filename, eform: eform) }
        await withCheckedContinuation { continuation in
            let resumeNow: Bool = lock.withLock {
                if released { return true }
                waiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return answer
    }

    func availableIdentities() async -> [SigningIdentityInfo] { [] }

    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        throw NotUsed()
    }

    func inspectInputSignatures(in fileURL: URL) async -> InputSignatureInspectionResult {
        InputSignatureVerificationService.structuralInspection(at: fileURL)
    }
}

private struct NotUsed: Error {}

private final class QuietPrompt: WebSigningPromptPresenting {
    func show(coordinator: WebSigningCoordinator) {}
    func hide() {}
    func focus() {}
    func beginMiddlewareInput() {}
    func endMiddlewareInput() {}
}

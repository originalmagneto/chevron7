// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import XCTest
@testable import Chevron7App
import Chevron7Kit
import Chevron7TestSupport
import Chevron7WebBridge

/// What the portal signing window says about the timestamp and which phone apps it offers.
/// The screens are rendered only when `CHEVRON7_SNAPSHOT_DIR` names an output folder.
@MainActor
final class WebSigningSheetTests: XCTestCase {
    func testAPageThatWantsNoTimestampSaysSoAndKeepsTheSwitchOff() async throws {
        try await withPanel(host: "obcan.justice.sk", level: "XAdES_BASELINE_B") { coordinator in
            XCTAssertTrue(coordinator.timestampSwitchAvailable)
            XCTAssertFalse(coordinator.addsQualifiedTimestamp)
            XCTAssertEqual(coordinator.timestampNote, "Časovú pečiatku netreba, stránka ju nežiada.")

            coordinator.addsQualifiedTimestamp = true
            XCTAssertEqual(coordinator.timestampNote, "Pridá sa časová pečiatka, ktorú stránka nežiada.")
            XCTAssertEqual(coordinator.effectiveLevelDescription, "XAdES BASELINE T")
        }
    }

    func testSlovenskoSkOffersNoSwitch() async throws {
        try await withPanel(host: "nove.slovensko.sk", level: "XAdES_BASELINE_B") { coordinator in
            XCTAssertFalse(coordinator.timestampSwitchAvailable)
            XCTAssertEqual(coordinator.timestampNote, "Časovú pečiatku netreba, slovensko.sk prijíma iba podpis bez nej.")
        }
    }

    func testAPageThatWantsATimestampOffersNoSwitchThatWouldDoNothing() async throws {
        try await withPanel(host: "obcan.justice.sk", level: "XAdES_BASELINE_T") { coordinator in
            XCTAssertFalse(coordinator.timestampSwitchAvailable)
            XCTAssertEqual(coordinator.timestampNote, "Stránka žiada podpis s časovou pečiatkou, Chevron7 ju pridá.")
        }
    }

    func testEidentitaIsOfferedOnlyWhenItIsSetUp() async throws {
        try await withPanel(host: "obcan.justice.sk", level: "XAdES_BASELINE_B") { XCTAssertFalse($0.eidentitaAvailable) }
        try await withPanel(host: "obcan.justice.sk", level: "XAdES_BASELINE_B", eidentita: true) {
            XCTAssertTrue($0.eidentitaAvailable)
        }
    }

    func testOnlyWhatTheIPhoneCanSignPassesItsCheck() {
        func refusal(_ name: String = "Zmluva č. 1.pdf", type: String = "application/pdf;base64", level: String = "XAdES_BASELINE_B",
                     container: String? = "ASiC_E", attachments: [WebSignAttachment]? = nil) -> String? {
            WebSigningCoordinator.chevron7Refusal(for: WebSignRequest(
                requestID: "1", filename: name, content: "JVBERi0=", payloadMimeType: type, signatureLevel: level,
                container: container, pageHost: "nove.slovensko.sk", attachments: attachments))
        }
        XCTAssertNil(refusal())
        XCTAssertNil(refusal("slozka/Zmluva.PDF"))
        XCTAssertNotNil(refusal(type: "application/vnd.gov.sk.xmldatacontainer+xml;base64"))
        XCTAssertNotNil(refusal(type: "text/plain;base64"))
        XCTAssertNotNil(refusal(level: "XAdES_BASELINE_T"))
        XCTAssertNotNil(refusal(level: "PAdES_BASELINE_B", container: nil))
        for name in ["Zmluva.txt", "100%.pdf", "a\\b.pdf", "a\u{202e}b.pdf", "a\nb.pdf"] { XCTAssertNotNil(refusal(name), name) }
    }

    func testRenderPortalWindow() async throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the screens.")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, host, eidentita, timestamp) in [
            ("both-apps", "obcan.justice.sk", true, false), ("autogram-only", "obcan.justice.sk", false, false),
            ("timestamp-on", "obcan.justice.sk", true, true), ("slovensko-sk", "nove.slovensko.sk", true, false)
        ] {
            try await withPanel(host: host, level: "XAdES_BASELINE_B", eidentita: eidentita) { coordinator in
                await coordinator.refreshIdentities()
                coordinator.addsQualifiedTimestamp = timestamp
                for width in [CGFloat(860), 920] {
                    for dark in [false, true] {
                        try captureAppScreen(WebSigningSheet(coordinator: coordinator, showsTimestampOption: timestamp),
                                             named: "portal-\(name)-\(Int(width))", dark: dark,
                                             size: NSSize(width: width, height: 680), in: output)
                    }
                }
            }
        }
    }

    /// Opens a request as the extension does, runs `body` on the open window and cancels it.
    private func withPanel(host: String, level: String, eidentita: Bool = false,
                           _ body: (WebSigningCoordinator) async throws -> Void) async throws {
        let settings = makeSettingsStore()
        settings.settings.mobileSigningEnabled = true
        settings.settings.agpUserID = eidentita ? "org-1" : ""
        settings.useRealSigningProvider(OneCardProvider())
        let coordinator = WebSigningCoordinator(
            settingsStore: settings,
            signedDocumentStore: SignedDocumentStore(defaults: MemoryUserDefaults(), trash: { _ in }),
            prompt: HiddenPrompt(), agpKeyStore: FixedKeyStore())
        let pdf = TestPDFBuilderApp.build(pages: [(CGSize(width: 595, height: 842), { context, size in
            TestPDFBuilderApp.text("Vzorový dokument", at: CGPoint(x: 60, y: size.height - 90), size: 20)(context, size)
        })])
        let request = WebSignRequest(requestID: "Signature-1", filename: "Vzorový dokument.pdf",
                                     content: pdf.base64EncodedString(), payloadMimeType: "application/pdf;base64",
                                     signatureLevel: level, container: "ASiC_E", pageHost: host)
        let handling = Task { try await coordinator.handle(request) }
        for _ in 0..<500 where coordinator.pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(coordinator.pending)
        do { try await body(coordinator) } catch {
            coordinator.cancel()
            _ = await handling.result
            throw error
        }
        coordinator.cancel()
        _ = await handling.result
    }
}

private struct FixedKeyStore: AGPKeyStoring {
    func loadPrivateKey() throws -> Data? { Data([1]) }
    func savePrivateKey(_ raw: Data) throws {}
    func delete() throws {}
}

private struct OneCardProvider: QualifiedSigningProviding {
    func availableIdentities() async -> [SigningIdentityInfo] {
        [SigningIdentityInfo(id: "card-1", label: "Karta pripojená: I.CA SecureStore", issuerSummary: "",
                             requiresPIN: true)]
    }
    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        try await DemoSigningProvider().sign(request)
    }
}

@MainActor
private final class HiddenPrompt: WebSigningPromptPresenting {
    func show(coordinator: WebSigningCoordinator) {}
    func hide() {}
    func focus() {}
    func beginMiddlewareInput() {}
    func endMiddlewareInput() {}
}

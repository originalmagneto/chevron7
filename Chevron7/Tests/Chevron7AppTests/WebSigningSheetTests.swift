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

    func testTheIPhoneIsHiddenUntilItIsPaired() async throws {
        try await withPanel(host: "nove.slovensko.sk", level: "XAdES_BASELINE_B") { coordinator in
            XCTAssertFalse(coordinator.iPhoneAvailable)
            await coordinator.confirmViaMobile(method: .chevron7)
            XCTAssertNotNil(coordinator.errorText)
        }
        try await withPanel(host: "nove.slovensko.sk", level: "XAdES_BASELINE_B", offersIPhone: true, paired: false) {
            XCTAssertFalse($0.iPhoneAvailable)
        }
    }

    func testTheIPhoneIsOfferedOnlyForWhatItCanSign() async throws {
        try await withPanel(host: "obcan.justice.sk", level: "XAdES_BASELINE_B", offersIPhone: true) { coordinator in
            XCTAssertTrue(coordinator.iPhoneAvailable)
            coordinator.addsQualifiedTimestamp = true
            XCTAssertFalse(coordinator.iPhoneAvailable)
        }
        try await withPanel(host: "obcan.justice.sk", level: "XAdES_BASELINE_T", offersIPhone: true) {
            XCTAssertFalse($0.iPhoneAvailable)
        }
    }

    func testACheckedSignatureFromTheIPhoneReachesThePage() async throws {
        let link = FakePhone { $0.release(); $0.onResult?(FakePhone.container) }
        let result = try await withPanel(host: "nove.slovensko.sk", level: "XAdES_BASELINE_B", offersIPhone: true,
                                         phone: link, helper: try helper("cat >/dev/null")) {
            await $0.confirmViaMobile(method: .chevron7)
        }
        let response = try result.get()
        XCTAssertEqual(response.content, FakePhone.container.base64EncodedString())
        XCTAssertEqual(link.sent, ["nove.slovensko.sk Vzorový dokument.pdf"])
        XCTAssertTrue(link.acknowledged)
    }

    func testAReturnThatFailsTheCheckNeverReachesThePage() async throws {
        let link = FakePhone { $0.release(); $0.onResult?(FakePhone.container) }
        let result = try await withPanel(host: "nove.slovensko.sk", level: "XAdES_BASELINE_B", offersIPhone: true, phone: link,
                                         helper: try helper("cat >/dev/null; [ \"$1\" = --portal-check ]")) { coordinator in
            await coordinator.confirmViaMobile(method: .chevron7)
            XCTAssertEqual(coordinator.errorText, NearbyVerification.Failure.portalReturn.errorDescription)
        }
        XCTAssertThrowsError(try result.get())
        XCTAssertFalse(link.acknowledged)
        XCTAssertEqual(link.sent.count, 1)
    }

    func testOnlyAReleasedDocumentThatWasNotDeclinedIsUncertain() async throws {
        let cases: [(uncertain: Bool, FakePhone)] = [
            (false, FakePhone { $0.onFailure?("Nenašiel sa.") }),
            (false, FakePhone { $0.release(); $0.decline() }),
            (true, FakePhone { $0.release(); $0.onFailure?("Spojenie sa prerušilo.") })
        ]
        for (uncertain, link) in cases {
            try await withPanel(host: "nove.slovensko.sk", level: "XAdES_BASELINE_B", offersIPhone: true, phone: link,
                                helper: try helper("cat >/dev/null")) { coordinator in
                await coordinator.confirmViaMobile(method: .chevron7)
                XCTAssertEqual(coordinator.errorText?.contains(PortalPhoneCoordinator.uncertain), uncertain)
                XCTAssertEqual(coordinator.errorText?.contains(PortalPhoneCoordinator.otherWay), !link.releasedDocument)
                XCTAssertNil(coordinator.phoneFlow)
                XCTAssertFalse(coordinator.isWorking)
            }
            XCTAssertEqual(link.sent.count, 1)
        }
    }

    func testCancellingAfterTheDocumentLeftWarnsThatItMayBeSigned() async throws {
        for released in [false, true] {
            let link = FakePhone { if released { $0.release() } }
            try await withPanel(host: "nove.slovensko.sk", level: "XAdES_BASELINE_B", offersIPhone: true, phone: link,
                                helper: try helper("cat >/dev/null")) { coordinator in
                let signing = Task { await coordinator.confirmViaMobile(method: .chevron7) }
                for _ in 0..<500 where link.sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                coordinator.phoneFlow?.cancel()
                await signing.value
                XCTAssertEqual(coordinator.errorText,
                               released ? PortalPhoneCoordinator.uncertain : "Podpisovanie mobilom ste zrušili.")
            }
            XCTAssertTrue(link.cancelled)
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
        for name in ["Zmluva.txt", "100%.pdf", "a\\b.pdf", "a:b.pdf", "a\u{202e}b.pdf", "a\nb.pdf"] { XCTAssertNotNil(refusal(name), name) }
    }

    private static let form = WebSignRequest(
        requestID: "Signature-2", filename: "Vseobecna_agenda.xml", content: Data("<a/>".utf8).base64EncodedString(),
        payloadMimeType: "application/xml; base64", signatureLevel: "XAdES_BASELINE_B", container: "ASiC_E",
        eform: EFormSigningAttributes(schema: "<s/>", transformation: "<t/>", identifier: "http://example.sk/form/1.0", packaging: "ENVELOPING"),
        pageHost: "schranka.slovensko.sk", browser: "chrome")
    private static func documents(_ others: [WebSignAttachment], type: String = "application/pdf;base64", name: String = "a.pdf") -> WebSignRequest {
        WebSignRequest(requestID: "1", filename: name, content: "JVBERi0=", payloadMimeType: type, signatureLevel: "XAdES_BASELINE_B",
                       container: "ASiC_E", pageHost: "nove.slovensko.sk", attachments: others)
    }

    func testAFormGoesToTheIPhoneAsThePagesRequest() async throws {
        let link = FakePhone { $0.release(); $0.onResult?(FakePhone.container) }
        let result = try await withPanel(host: nil, level: "", offersIPhone: true, phone: link,
                                         helper: try helper("cat >/dev/null; [ \"$1\" != --portal-prepare ] || printf form"),
                                         request: Self.form) { coordinator in
            XCTAssertTrue(coordinator.iPhoneAvailable)
            XCTAssertTrue(coordinator.mobileSigningAvailable)
            await coordinator.confirmViaMobile(method: .chevron7)
        }
        XCTAssertEqual(try result.get().content, FakePhone.container.base64EncodedString())
        XCTAssertTrue(link.acknowledged)
        XCTAssertEqual(link.sent, ["schranka.slovensko.sk"])
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(link.request)) as? [String: Any])
        // The iPhone refuses a form with any other field.
        XCTAssertEqual(Set(sent.keys), ["requestID", "filename", "content", "payloadMimeType", "signatureLevel", "container", "eform"])
        XCTAssertEqual(sent["payloadMimeType"] as? String, "application/xml;base64")
        XCTAssertEqual((sent["eform"] as? [String: Any])?["schema"] as? String, "<s/>")
    }

    func testAFormTheIPhoneWouldRefuseNeverLeaves() async throws {
        let link = FakePhone { _ in }
        try await withPanel(host: nil, level: "", offersIPhone: true, phone: link, helper: try helper("cat >/dev/null; exit 22"),
                            request: Self.form) { coordinator in
            await coordinator.confirmViaMobile(method: .chevron7)
            XCTAssertEqual(coordinator.errorText, NearbyVerification.Failure.formInvalid.errorDescription)
        }
        XCTAssertTrue(link.sent.isEmpty)
    }

    /// Autogram v mobile takes no several documents, so an iPhone that is too old must not send the person there.
    func testSeveralDocumentsOfferOnlyTheIPhoneAndTheCard() async throws {
        let request = Self.documents([WebSignAttachment(filename: "b.txt", content: "YQ==", payloadMimeType: "text/plain;base64")])
        let link = FakePhone { $0.onFailure?("Aktualizujte ho na iPhone.") }
        try await withPanel(host: nil, level: "", offersIPhone: true, phone: link, helper: try helper("cat >/dev/null"),
                            request: request) { coordinator in
            XCTAssertFalse(coordinator.mobileSigningAvailable)
            // The main document has no readable page here, so the window offers nothing for it.
            XCTAssertFalse(coordinator.iPhoneAvailable)
        }
        let pdf = TestPDFBuilderApp.build(pages: [(CGSize(width: 595, height: 842), { _, _ in })])
        let readable = WebSignRequest(requestID: "1", filename: "a.pdf", content: pdf.base64EncodedString(), payloadMimeType: "application/pdf;base64",
                                      signatureLevel: "XAdES_BASELINE_B", container: "ASiC_E", pageHost: "nove.slovensko.sk", attachments: request.attachments)
        try await withPanel(host: nil, level: "", offersIPhone: true, phone: link, helper: try helper("cat >/dev/null"),
                            request: readable) { coordinator in
            XCTAssertTrue(coordinator.phoneOffered)
            await coordinator.confirmViaMobile(method: .chevron7)
            XCTAssertEqual(coordinator.errorText, "Aktualizujte ho na iPhone. " + PortalPhoneCoordinator.cardOnly)
        }
        XCTAssertEqual(link.sent.count, 1)
    }

    func testOnlyKnownKindsBesideAPDFPassTheCheck() {
        func refusal(_ others: [WebSignAttachment], type: String = "application/pdf;base64", name: String = "a.pdf") -> String? {
            WebSigningCoordinator.chevron7Refusal(for: Self.documents(others, type: type, name: name))
        }
        func other(_ name: String, _ type: String) -> WebSignAttachment { WebSignAttachment(filename: name, content: "YQ==", payloadMimeType: type) }
        let form = "application/vnd.gov.sk.xmldatacontainer+xml;base64"
        XCTAssertNil(refusal([other("b.png", "image/png;base64"), other("c.xdcf", form)]))
        XCTAssertNil(refusal([], type: "text/plain;base64", name: "a.txt"))
        XCTAssertNotNil(refusal([other("b.docx", "application/octet-stream;base64")]))
        XCTAssertNotNil(refusal([other("b.pdf", "text/plain;base64")]))
        XCTAssertNotNil(refusal([other("b.txt", "text/plain;base64")], type: "text/plain;base64", name: "a.txt"))
        XCTAssertNotNil(refusal([], type: form, name: "a.xdcf"))
        XCTAssertNotNil(refusal(Array(repeating: other("b.txt", "text/plain;base64"), count: 20)))
        XCTAssertNil(WebSigningCoordinator.chevron7Refusal(for: Self.form))
        XCTAssertNotNil(WebSigningCoordinator.chevron7Refusal(for: Self.form, integration: true))
    }

    func testAnotherAppGetsTheIPhoneOnlyForAPDFWithATimestamp() async throws {
        for (level, container, offered) in [("PAdES_BASELINE_T", nil, true), ("PAdES_BASELINE_B", nil, false),
                                            ("XAdES_BASELINE_T", "ASiC-E", false), ("XAdES_BASELINE_B", "ASiC-E", false)] {
            try await withPanel(host: nil, level: level, container: container, offersIPhone: true, integration: true) {
                XCTAssertEqual($0.iPhoneAvailable, offered, level)
            }
        }
        // A page never gets the timestamped PDF in place of its container.
        try await withPanel(host: "obcan.justice.sk", level: "PAdES_BASELINE_T", container: nil, offersIPhone: true) {
            XCTAssertFalse($0.iPhoneAvailable)
        }
    }

    func testAnotherAppsPDFIsConfirmedToTheIPhoneOnlyOnceItIsStored() async throws {
        for stored in [true, false] {
            let phone = FakeDocumentPhone { _ in FakePhone.container }
            let result = try await withPanel(host: nil, level: "PAdES_BASELINE_T", container: nil, offersIPhone: true,
                                             integration: true, documentPhone: phone) { coordinator in
                await coordinator.confirmViaMobile(method: .chevron7)
                XCTAssertFalse(phone.saved)
                coordinator.phoneResult(stored: stored)
            }
            let response = try result.get()
            XCTAssertEqual(response.content, FakePhone.container.base64EncodedString())
            XCTAssertEqual(response.signatureLevel, "PAdES_BASELINE_T")
            XCTAssertEqual(phone.sent, ["Vzorový dokument.pdf"])
            XCTAssertEqual(phone.saved, stored)
            XCTAssertEqual(phone.cancelled, !stored)
        }
    }

    func testAFailureForAnotherAppSaysWhetherItMayBeSigned() async throws {
        for released in [false, true] {
            let phone = FakeDocumentPhone {
                $0.releasedDocument = released
                throw PhoneSigningError(message: "Spojenie sa prerušilo.")
            }
            let result = try await withPanel(host: nil, level: "PAdES_BASELINE_T", container: nil, offersIPhone: true,
                                             integration: true, documentPhone: phone) { coordinator in
                await coordinator.confirmViaMobile(method: .chevron7)
                XCTAssertEqual(coordinator.errorText, "Spojenie sa prerušilo. "
                    + (released ? phone.advice : PortalPhoneCoordinator.otherWay))
            }
            XCTAssertThrowsError(try result.get())
            XCTAssertEqual(phone.sent.count, 1)
        }
    }

    func testRenderPortalWindow() async throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the screens.")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, host, eidentita, timestamp, iPhone) in [
            ("both-apps", "obcan.justice.sk", true, false, false), ("autogram-only", "obcan.justice.sk", false, false, false),
            ("timestamp-on", "obcan.justice.sk", true, true, false), ("slovensko-sk", "nove.slovensko.sk", true, false, false),
            ("iphone", "nove.slovensko.sk", true, false, true)
        ] {
            try await withPanel(host: host, level: "XAdES_BASELINE_B", eidentita: eidentita, offersIPhone: iPhone) { coordinator in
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

    func testRenderWindowWithADocumentOnlyTheIPhoneTakes() async throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the screens.")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let text = Self.documents([], type: "text/plain;base64", name: "a.txt")
        for (name, request) in [("form", Self.form), ("text", text)] {
            try await withPanel(host: nil, level: "", offersIPhone: true, request: request) { coordinator in
                await coordinator.refreshIdentities()
                for dark in [false, true] {
                    try captureAppScreen(WebSigningSheet(coordinator: coordinator), named: "portal-iphone-\(name)", dark: dark,
                                         size: NSSize(width: 860, height: 680), in: output)
                }
            }
        }
    }

    func testRenderWindowForAnotherApp() async throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the screens.")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await withPanel(host: nil, level: "PAdES_BASELINE_T", container: nil, eidentita: true, offersIPhone: true,
                            integration: true) { coordinator in
            await coordinator.refreshIdentities()
            for (name, size) in [("minimum", IntegrationPanelLayout.minimum), ("initial", IntegrationPanelLayout.initial)] {
                for dark in [false, true] {
                    try captureAppScreen(WebSigningSheet(coordinator: coordinator), named: "integration-iphone-\(name)",
                                         dark: dark, size: NSSize(width: size.width, height: size.height), in: output)
                }
            }
        }
    }

    func testRenderPhoneProgress() throws {
        guard let path = ProcessInfo.processInfo.environment["CHEVRON7_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set CHEVRON7_SNAPSHOT_DIR to render the screens.")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, phase) in [("searching", NearbySession.Phase.searching), ("reviewing", .reviewing)] {
            let link = FakePhone { _ in }
            link.phase = phase
            for dark in [false, true] {
                try captureAppScreen(PortalPhoneSheet(flow: PortalPhoneCoordinator(session: link),
                                                      filename: "Vzorový dokument.pdf") {},
                                     named: "portal-phone-\(name)", dark: dark, size: NSSize(width: 440, height: 300), in: output)
            }
        }
    }

    /// A stand-in for the verifier: `script` decides what it accepts.
    private func helper(_ script: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("verifier")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    /// Opens a request as the extension does, runs `body` on the open window and cancels it.
    @discardableResult
    private func withPanel(host: String?, level: String, container: String? = "ASiC_E", eidentita: Bool = false,
                           offersIPhone: Bool = false, paired: Bool = true, integration: Bool = false,
                           phone: FakePhone? = nil, helper: URL = URL(fileURLWithPath: "/nonexistent"),
                           documentPhone: FakeDocumentPhone? = nil, request given: WebSignRequest? = nil,
                           _ body: (WebSigningCoordinator) async throws -> Void) async throws -> Result<WebSignResponse, Error> {
        let settings = makeSettingsStore()
        settings.settings.mobileSigningEnabled = true
        settings.settings.agpUserID = eidentita ? "org-1" : ""
        settings.useRealSigningProvider(OneCardProvider())
        let coordinator = WebSigningCoordinator(
            settingsStore: settings,
            signedDocumentStore: SignedDocumentStore(defaults: MemoryUserDefaults(), trash: { _ in }),
            prompt: HiddenPrompt(), agpKeyStore: FixedKeyStore(), offersIPhone: offersIPhone, isIPhoneReady: { paired },
            makePhoneFlow: { PortalPhoneCoordinator(session: phone ?? FakePhone { _ in }, executable: helper) },
            makeDocumentFlow: { documentPhone ?? FakeDocumentPhone { _ in throw CancellationError() } })
        settings.settings.webSigningSavesLocally = false
        let pdf = TestPDFBuilderApp.build(pages: [(CGSize(width: 595, height: 842), { context, size in
            TestPDFBuilderApp.text("Vzorový dokument", at: CGPoint(x: 60, y: size.height - 90), size: 20)(context, size)
        })])
        let request = given ?? WebSignRequest(requestID: "Signature-1", filename: "Vzorový dokument.pdf",
                                     content: pdf.base64EncodedString(), payloadMimeType: "application/pdf;base64",
                                     signatureLevel: level, container: container, pageHost: host)
        let handling = Task { try await coordinator.handle(request, integration: integration) }
        for _ in 0..<500 where coordinator.pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(coordinator.pending)
        do { try await body(coordinator) } catch {
            coordinator.cancel()
            _ = await handling.result
            throw error
        }
        coordinator.cancel()
        return await handling.result
    }
}

/// The iPhone's side of one request. `answer` runs when the document is offered.
@MainActor
private final class FakePhone: PortalPhoneLink {
    static let container = Data(repeating: 0x50, count: 200_000)
    var phase = NearbySession.Phase.idle
    private(set) var releasedDocument = false
    private(set) var declined = false
    var onResult: ((Data) -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var sent: [String] = []
    private(set) var request: Data?
    private(set) var acknowledged = false
    private(set) var cancelled = false
    private let answer: @MainActor (FakePhone) -> Void

    init(answer: @escaping @MainActor (FakePhone) -> Void) { self.answer = answer }

    func offer(portal page: NearbyPortal, name: String, pdf: Data) {
        sent.append("\(page.host) \(name)")
        answer(self)
    }
    func offer(portal page: NearbyPortal, request: Data) {
        sent.append(page.host)
        self.request = request
        answer(self)
    }
    func release() { releasedDocument = true }
    func decline() {
        declined = true
        onFailure?("Podpis ste na iPhone zrušili. Dokument nie je podpísaný.")
    }
    func acknowledgeSave() { acknowledged = true }
    func cancel() { cancelled = true }
}

/// The iPhone as it signs a PDF for another app: PAdES with a timestamp.
@MainActor
final class FakeDocumentPhone: PhoneSigning, PhoneTransfer {
    let method = MobileSigningMethod.chevron7
    let isAvailable = true
    let advice = "Skontrolujte výsledok na iPhone. Podpis neopakujte."
    let missedReceipt = false
    let phase = NearbySession.Phase.reviewing
    var releasedDocument = false
    private(set) var started = false
    private(set) var cancelled = false
    private(set) var saved = false
    private(set) var sent: [String] = []
    private let answer: @MainActor (FakeDocumentPhone) throws -> Data

    init(answer: @escaping @MainActor (FakeDocumentPhone) throws -> Data) { self.answer = answer }

    func sign(name: String, pdf: Data) async throws -> SignedConversionResult {
        started = true
        sent.append(name)
        return SignedConversionResult(pdfData: try answer(self), asicData: nil, signedAt: Date(),
                                      signatureLabel: "", isLegallyBinding: true)
    }
    func didSave() { saved = true }
    func cancel() { cancelled = true }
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
final class HiddenPrompt: WebSigningPromptPresenting {
    func show(coordinator: WebSigningCoordinator) {}
    func hide() {}
    func focus() {}
    func beginMiddlewareInput() {}
    func endMiddlewareInput() {}
}

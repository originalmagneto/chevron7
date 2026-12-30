// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import AppKit
import PDFKit
import Chevron7Identity
import Chevron7Kit
import Chevron7WebBridge
import Observation
import os

/// Drives one signing request that arrived from a state portal through the
/// browser extension.
///
/// A page may not sign silently, so every request raises the app and waits for
/// the person to pick a certificate and enter the PIN. Requests are handled one
/// at a time: a second one while the first is open is refused rather than
/// queued, which keeps it obvious which document a PIN belongs to.
@Observable
@MainActor
final class WebSigningCoordinator {
    struct Pending: Identifiable {
        let id: String
        let request: WebSignRequest
        let sizeDescription: String
        let kindDescription: String
        let pdfThumbnail: NSImage?
        /// The whole PDF, for the page preview and Quick Look.
        let pdfDocument: PDFDocument?
        let xmlExcerpt: String?
        /// The other documents of the same signature, in the portal's order.
        let attachments: [Attachment]
    }

    /// What the panel shows of an electronic form while and after the engine renders it.
    enum FormPreview: Equatable {
        case loading
        /// Untrusted markup from the portal's or the registry's XSLT.
        case html(String)
        case text(String)
        /// A tax form as the financial administration draws it, with the signed text beside it.
        case page(FormPage)
        case unavailable(String)

        var isRendered: Bool {
            switch self {
            case .html, .text, .page: return true
            case .loading, .unavailable: return false
            }
        }
    }

    /// A further data object of the signature, listed in the panel so nothing is
    /// signed unseen.
    struct Attachment: Identifiable {
        let id: Int
        let filename: String
        let kindDescription: String
        let sizeDescription: String
        let data: Data
    }

    enum Failure: LocalizedError {
        case busy
        case cancelled
        case tooLarge(Int)
        case malformedPayload
        case identityUnavailable

        var errorDescription: String? {
            switch self {
            case .busy:
                return "Chevron7 už spracúva inú požiadavku na podpis."
            case .cancelled:
                return WebSigningBridge.cancelledMessage
            case .tooLarge(let bytes):
                let megabytes = Double(bytes) / 1_048_576
                return String(format: "Dokument má %.1f MB, čo je nad limitom pre podpis z prehliadača.", megabytes)
            case .malformedPayload:
                return "Obsah dokumentu sa nepodarilo prečítať."
            case .identityUnavailable:
                return "Nie je vybraný certifikát na podpisovanie."
            }
        }
    }

    private(set) var isIntegrationRequest = false
    /// The browser extension the pending request came through, for the panel's origin line.
    private(set) var requestBrowser: WebSignBrowser = .safari
    var otherSigningIsBusy: @MainActor () -> Bool = { false }
    var signingDidStart: (@MainActor (String) -> Void)?
    private(set) var pending: Pending?
    /// The electronic form as its own transformation shows it; nil for anything else.
    private(set) var formPreview: FormPreview?
    private var formPreviewTask: Task<Void, Never>?
    /// Ends the preview helper after a panel closed; the next preview waits for it, so the
    /// end never lands on a helper a newer request already uses.
    private var formPreviewEnd: Task<Void, Never>?
    /// Tells a late result from an earlier request apart: schranka sends the same request ID
    /// every time.
    private var formPreviewGeneration = UUID()
    /// Existing signatures of the document in the panel, for its banner.
    let signatureCheck: WebSigningSignatureCheck
    var pin: String = ""
    var selectedIdentityID: String?
    var identities: [SigningIdentityInfo] = []
    private(set) var isWorking = false
    /// The panel sees the eID client's BOK window (`WebSigningPrompt`).
    var isEIDWindowOpen = false
    /// True while `provider.sign` runs for a card, which `cancel` can stop.
    private var cardSignatureInFlight = false
    private(set) var errorText: String?
    /// True while certificates are read from the card, which for an eID means
    /// the eID client's BOK window is open.
    private(set) var isReadingCertificates = false
    /// Bumped whenever the PIN field should take the keyboard.
    private(set) var pinFocusRequest = 0
    private var cardPresent = false
    private var cardWatch: Task<Void, Never>?

    /// An eID takes its BOK in the eID client's own window; every other card
    /// needs the PIN typed here.
    var selectedIdentityRequiresPIN: Bool {
        identities.first(where: { $0.id == selectedIdentityID })?.usesProtectedAuthenticationPath == false
    }

    /// Whether the certificates were already read from the card, rather than the
    /// placeholder that only says a card is connected.
    var certificatesResolved: Bool {
        identities.contains { $0.id.hasPrefix(EngineBridgeSigningProvider.certificateIdentityPrefix) }
    }

    private let log = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "web-signing")

    /// Portals ask for Baseline B, which carries no timestamp, and Autogram v mobile
    /// then offers only the handwritten-equivalent signature. Turning this on
    /// upgrades to Baseline T and adds a qualified timestamp, by card or by phone.
    ///
    /// Off for every new request and never remembered: nove.slovensko.sk
    /// rejects a signature with a timestamp it did not ask for (detach 500,
    /// Asic join 422), and a switch left on from an earlier request broke every
    /// card signature there until it was noticed.
    var addsQualifiedTimestamp = false

    /// The level actually used, after the timestamp preference is applied.
    private func effectiveLevel(for request: WebSignRequest) -> String {
        guard addsQualifiedTimestamp, request.allowsAddedTimestamp, request.signatureLevel.hasSuffix("_B") else {
            return request.signatureLevel
        }
        // Only the trailing marker, never the "_B" inside "_BASELINE".
        return request.signatureLevel.dropLast(2) + "_T"
    }

    /// True when the switch adds a timestamp the page did not ask for.
    var addsUnrequestedTimestamp: Bool {
        addsQualifiedTimestamp && (pending?.request.signatureLevel.hasSuffix("_B") ?? false)
    }

    /// False on slovensko.sk, which accepts only the level it asked for, and when the page
    /// asks for a timestamp itself, because then the switch would change nothing.
    var timestampSwitchAvailable: Bool {
        guard !isIntegrationRequest, let request = pending?.request else { return false }
        return request.allowsAddedTimestamp && request.signatureLevel.hasSuffix("_B")
    }

    /// One line on what happens with the timestamp, before signing.
    var timestampNote: String {
        if isIntegrationRequest { return "Podpíše sa podľa požiadavky aplikácie (\(effectiveLevelDescription))." }
        guard let request = pending?.request else { return "" }
        guard request.signatureLevel.hasSuffix("_B") else {
            return "Stránka žiada podpis s časovou pečiatkou, Chevron7 ju pridá."
        }
        if addsUnrequestedTimestamp { return "Pridá sa časová pečiatka, ktorú stránka nežiada." }
        return request.allowsAddedTimestamp
            ? "Časovú pečiatku netreba, stránka ju nežiada."
            : "Časovú pečiatku netreba, slovensko.sk prijíma iba podpis bez nej."
    }

    /// Shown in the sheet so the consequence of the toggle is visible before signing.
    var effectiveLevelDescription: String {
        guard let pending else { return "" }
        return effectiveLevel(for: pending.request).replacingOccurrences(of: "_", with: " ")
    }

    /// The open request and its token: a signature that finishes after its request
    /// was cancelled must not answer the page's next request.
    private let session = WebSignSessionGate<WebSignResponse>()
    private let settingsStore: AppSettingsStore
    private let signedDocumentStore: SignedDocumentStore
    private let prompt: any WebSigningPromptPresenting
    let mobileSigning: MobileSigningCoordinator

    /// The switch for the whole option. With it off the window neither mentions the iPhone nor
    /// reads its pairing.
    nonisolated static let offersIPhoneByDefault = true
    private let offersIPhone: Bool
    private let isIPhoneReady: @MainActor () -> Bool
    private let makePhoneFlow: @MainActor () -> PortalPhoneCoordinator
    private let makeDocumentFlow: @MainActor () -> any PhoneSigning & PhoneTransfer
    /// Read once per request, like `eidentitaConfigured`, because it asks the Keychain.
    private(set) var iPhoneReady = false
    /// The transfer to the iPhone while it runs.
    private(set) var phoneFlow: (any PhoneTransfer)?
    /// The iPhone that signed for another app and waits to hear that the result is stored.
    @ObservationIgnored private var unconfirmedPhone: (any PhoneSigning)?

    /// Chevron7 on the paired iPhone can sign this request, so it is the first phone choice.
    var iPhoneAvailable: Bool {
        guard iPhoneReady, !addsUnrequestedTimestamp, settingsStore.settings.mobileSigningEnabled, let pending else { return false }
        return Self.chevron7Refusal(for: pending.request, integration: isIntegrationRequest) == nil
            && (isIntegrationRequest || pending.request.pageHost != nil)
            && (pending.pdfDocument.map { !$0.isLocked } ?? !Self.isPDF(pending.request))
    }

    /// Any phone app can sign this request.
    var phoneOffered: Bool { mobileSigningAvailable || iPhoneAvailable }

    init(settingsStore: AppSettingsStore,
         signedDocumentStore: SignedDocumentStore,
         prompt: (any WebSigningPromptPresenting)? = nil,
         signatureCheck: WebSigningSignatureCheck? = nil,
         mobileSigning: MobileSigningCoordinator? = nil,
         agpKeyStore: any AGPKeyStoring = AGPKeyStore(),
         offersIPhone: Bool = WebSigningCoordinator.offersIPhoneByDefault,
         isIPhoneReady: @escaping @MainActor () -> Bool = { PortalPhoneCoordinator.isReady() },
         makePhoneFlow: @escaping @MainActor () -> PortalPhoneCoordinator = { PortalPhoneCoordinator() },
         makeDocumentFlow: @escaping @MainActor () -> any PhoneSigning & PhoneTransfer = { NearbySigningCoordinator() }) {
        self.settingsStore = settingsStore
        self.agpKeyStore = agpKeyStore
        self.offersIPhone = offersIPhone
        self.isIPhoneReady = isIPhoneReady
        self.makePhoneFlow = makePhoneFlow
        self.makeDocumentFlow = makeDocumentFlow
        self.signedDocumentStore = signedDocumentStore
        self.prompt = prompt ?? WebSigningPrompt()
        self.signatureCheck = signatureCheck ?? WebSigningSignatureCheck()
        self.mobileSigning = mobileSigning ?? MobileSigningCoordinator(settingsStore: settingsStore)
    }

    /// Keeps a copy of what was signed and lists it among recent documents.
    ///
    /// The page gets its own copy over the bridge, so without this the signature
    /// would leave no trace on the Mac at all: nothing to re-check later, and
    /// nothing in the sidebar.
    @discardableResult
    private func archive(_ data: Data, for request: WebSignRequest) -> URL? {
        guard settingsStore.settings.webSigningSavesLocally else { return nil }
        let configured = settingsStore.settings.webSigningOutputPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let directory = configured.isEmpty
            ? settingsStore.outputDirectory
            : URL(fileURLWithPath: (configured as NSString).expandingTildeInPath, isDirectory: true)
        let base = (request.filename as NSString).deletingPathExtension
        let stem = (base.isEmpty ? "dokument" : base) + "_podpisane"
        let ext = Self.archiveExtension(for: request)

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var url = directory.appendingPathComponent(stem).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: url.path) {
                let stamp = Self.fileStampFormatter.string(from: Date())
                url = directory.appendingPathComponent("\(stem)-\(stamp)").appendingPathExtension(ext)
            }
            try data.write(to: url, options: [.atomic])
            return url
        } catch {
            // A failed archive must not fail the signature: the page already has
            // a valid signed document either way.
            log.error("Web signature archive failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private static let fileStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    var mobileSigningAvailable: Bool {
        guard settingsStore.settings.mobileSigningEnabled else { return false }
        return pending.map({ Self.mobileRefusal(for: $0.request) == nil }) ?? true
    }

    /// The Autogram Portal is set up for eIDENTITA: an organization id and a key in
    /// the Keychain. Read once per request, so the panel never touches the Keychain
    /// while it redraws.
    private(set) var eidentitaConfigured = false

    /// eIDENTITA is offered next to Autogram v mobile only when the portal is set
    /// up and the request is one it signs.
    var eidentitaAvailable: Bool {
        guard eidentitaConfigured, mobileSigningAvailable, let pending else { return false }
        return Self.eidentitaRefusal(for: pending.request) == nil
    }

    private let agpKeyStore: any AGPKeyStoring

    private func readEidentitaConfiguration() -> Bool {
        let organization = settingsStore.settings.agpUserID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settingsStore.settings.mobileSigningEnabled, !organization.isEmpty else { return false }
        return ((try? agpKeyStore.loadPrivateKey()) ?? nil) != nil
    }

    /// Why eIDENTITA cannot sign this request, nil when it can. On top of what the
    /// phone refuses anyway, eIDENTITA signs no electronic forms yet: the MV SR
    /// integration guide (v1.1, 2026-03-05) lists XML forms as planned only.
    nonisolated static func eidentitaRefusal(for request: WebSignRequest) -> String? {
        if let refusal = mobileRefusal(for: request) { return refusal }
        if request.eform != nil || request.payloadMimeType.lowercased().contains("xml") {
            return "Elektronický formulár aplikácia eIDENTITA zatiaľ nepodpisuje. Použite Autogram v mobile alebo kartu."
        }
        return nil
    }

    /// Why Chevron7 on the iPhone cannot sign this request, nil when it can. The same rules as
    /// `PortalDocument` on the iPhone, asked here first so that nothing is sent only to be refused.
    /// For another app it signs as in the main window: PAdES, and the iPhone always adds the timestamp. A request
    /// for level B is therefore refused, because the result would not be what the app asked for.
    nonisolated static func chevron7Refusal(for request: WebSignRequest, integration: Bool = false) -> String? {
        let others = request.attachments ?? []
        let type = phoneType(request.payloadMimeType)
        let isAccepted = if integration {
            isPDF(request) && request.eform == nil && others.isEmpty
        } else if request.eform != nil {
            others.isEmpty && ["application/xml;base64", formType].contains(type)
        } else if others.isEmpty {
            phoneExtensions[type] != nil && type != formType
        } else {
            isPDF(request) && others.count < 20 && others.allSatisfy { phoneExtensions[phoneType($0.payloadMimeType)] != nil }
        }
        guard isAccepted else { return "Tento druh dokumentu na iPhone nepodpíšete. Použite podpis kartou." }
        guard integration ? request.signatureLevel == "PAdES_BASELINE_T" && !request.wantsASiCContainer
            : request.signatureLevel == "XAdES_BASELINE_B" && request.wantsASiCContainer else {
            return "Požiadavka žiada druh podpisu, ktorý iPhone zatiaľ nevie."
        }
        let endings = request.eform == nil ? phoneExtensions[type] : ["xml", "xdcf"]
        guard chevron7FileName(request.filename, extensions: endings ?? []) != nil,
              others.allSatisfy({ chevron7FileName($0.filename, extensions: phoneExtensions[phoneType($0.payloadMimeType)] ?? []) != nil }) else {
            return "Názov dokumentu obsahuje znak, s ktorým ho iPhone nepodpíše."
        }
        return nil
    }

    private nonisolated static let formType = "application/vnd.gov.sk.xmldatacontainer+xml;base64"
    /// What the iPhone puts into a container beside a form, and the endings of its names.
    private nonisolated static let phoneExtensions = [
        "application/pdf;base64": ["pdf"], "text/plain;base64": ["txt"], "image/png;base64": ["png"], formType: ["xdcf"]
    ]
    private nonisolated static func phoneType(_ mimeType: String) -> String {
        mimeType.replacingOccurrences(of: " ", with: "").lowercased()
    }
    nonisolated static func isPDF(_ request: WebSignRequest) -> Bool { phoneType(request.payloadMimeType) == "application/pdf;base64" }

    /// The page's request for the iPhone. It reads the same fields as from Safari on the iPhone and refuses any other.
    nonisolated static func chevron7Content(for request: WebSignRequest) throws -> PortalPhoneContent {
        if isPDF(request), request.eform == nil, request.attachments?.isEmpty != false {
            guard let name = chevron7FileName(request.filename), let pdf = Data(base64Encoded: request.content) else { throw Failure.malformedPayload }
            return .pdf(name: name, pdf)
        }
        let encoder = JSONEncoder()
        // Every slash of the base64 would otherwise take two bytes.
        encoder.outputFormatting = .withoutEscapingSlashes
        return .request(try encoder.encode(WebSignRequest(
            requestID: request.requestID, filename: request.filename, content: request.content,
            payloadMimeType: phoneType(request.payloadMimeType), signatureLevel: request.signatureLevel, container: "ASiC_E",
            eform: request.eform, attachments: request.attachments.flatMap { others in
                others.isEmpty ? nil : others.map {
                    WebSignAttachment(filename: $0.filename, content: $0.content, payloadMimeType: phoneType($0.payloadMimeType))
                }
            })))
    }

    /// The name the iPhone puts into the container. Nil when it would refuse it.
    nonisolated static func chevron7FileName(_ filename: String, extensions: [String] = ["pdf"]) -> String? {
        guard let last = filename.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).last else { return nil }
        let name = String(last)
        if extensions.contains(where: { name.lowercased() == "." + $0 }) { return "document" + name.lowercased() }
        guard name.utf8.count <= 255, extensions.contains((name as NSString).pathExtension.lowercased()),
              Set(name.utf8).isDisjoint(with: "\\%:".utf8),
              !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
                      || $0 == "\u{fffe}" || $0 == "\u{ffff}"
              }),
              // The container would leave such a character unescaped in its XML.
              !name.contains(where: { $0.unicodeScalars.count > 1 && !Set($0.unicodeScalars).isDisjoint(with: "<&\"".unicodeScalars) })
        else { return nil }
        return name
    }

    /// Why the phone cannot sign this request, nil when it can. The relay has only
    /// been shown PDFs and form XML: TXT/PNG, a finished container and several
    /// documents stay with the card until avm-probe verifies the relay takes them.
    nonisolated static func mobileRefusal(for request: WebSignRequest) -> String? {
        if plainFileExtension(for: request) != nil {
            return "Podpis textu a obrázkov mobilom zatiaľ nie je k dispozícii. Použite podpis kartou."
        }
        if request.isXMLDataContainer {
            return "Hotový formulár (XML Data Container) sa mobilom zatiaľ nepodpisuje. Použite podpis kartou."
        }
        if request.attachments?.isEmpty == false {
            return "Viac dokumentov naraz sa mobilom zatiaľ nepodpisuje. Použite podpis kartou."
        }
        return nil
    }

    private var provider: any QualifiedSigningProviding { settingsStore.signingProvider }

    /// Called from the XPC bridge. Suspends until the person signs or cancels.
    func handle(_ request: WebSignRequest, integration: Bool = false,
                browser: WebSignBrowser = .safari) async throws -> WebSignResponse {
        // isWorking too: after a cancel the engine may still be signing the old
        // request, and it holds the card until it ends.
        guard pending == nil, !isWorking, !session.isOpen, !otherSigningIsBusy() else {
            // The page asked again while the panel is open (PFS's own sign button, behind
            // the floating panel); its "busy" dialog would sit unseen beneath the panel,
            // so the panel comes to the front to show what the page is waiting for.
            if pending != nil { prompt.show(coordinator: self) }
            throw Failure.busy
        }

        let bytes = try Self.decode(request)
        let attachmentEntries = try Self.attachmentEntries(for: request)
        // Several documents are plain files next to a PDF; ditec.js never sends an
        // eForm with them, and the provider would ignore the attachments if it did.
        guard attachmentEntries.isEmpty || request.eform == nil else { throw Failure.malformedPayload }
        let totalBytes = attachmentEntries.reduce(bytes.count) { $0 + $1.data.count }
        guard totalBytes <= WebSigningBridge.maximumPayloadBytes else {
            throw Failure.tooLarge(totalBytes)
        }

        var pdfThumb: NSImage?
        var pdfDocument: PDFDocument?
        var xmlPreview: String?
        let plainExtension = Self.plainFileExtension(for: request)
        if request.eform != nil || request.payloadMimeType.contains("xml") {
            if let string = String(data: bytes.prefix(8192), encoding: .utf8) {
                let lines = string.components(separatedBy: .newlines).prefix(10)
                xmlPreview = lines.joined(separator: "\n")
            }
        } else if plainExtension == "txt", let string = String(data: bytes, encoding: .utf8) {
            let lines = string.components(separatedBy: .newlines).prefix(10)
            xmlPreview = lines.joined(separator: "\n")
        } else if plainExtension == "png", let image = NSImage(data: bytes) {
            pdfThumb = image
        } else if let doc = PDFDocument(data: bytes), let page = doc.page(at: 0) {
            pdfThumb = page.thumbnail(of: CGSize(width: 140, height: 180), for: .mediaBox)
            pdfDocument = doc
        }

        isIntegrationRequest = integration
        requestBrowser = browser
        pending = Pending(id: request.requestID,
                          request: request,
                          sizeDescription: Self.describeSize(bytes.count),
                          kindDescription: Self.describeKind(request),
                          pdfThumbnail: pdfThumb,
                          pdfDocument: pdfDocument,
                          xmlExcerpt: xmlPreview,
                          attachments: zip(attachmentEntries, request.attachments ?? []).enumerated().map { index, pair in
                              Attachment(id: index,
                                         filename: pair.0.path,
                                         kindDescription: Self.describeKind(filename: pair.0.path,
                                                                            mimeType: pair.1.payloadMimeType),
                                         sizeDescription: Self.describeSize(pair.0.data.count),
                                         data: pair.0.data)
                          })
        pin = ""
        errorText = nil
        addsQualifiedTimestamp = false
        eidentitaConfigured = readEidentitaConfiguration()
        iPhoneReady = offersIPhone && isIPhoneReady()
        prompt.show(coordinator: self)
        startCardWatch()
        // Synchronous, so `finish` always finds what it has to stop.
        signatureCheck.start(fileName: request.filename, data: bytes, provider: provider)
        startFormPreview(for: request, data: bytes)

        return try await withCheckedThrowingContinuation { continuation in
            if session.open(continuation) == nil {
                continuation.resume(throwing: Failure.busy)
            }
        }
    }

    /// Polls for the card while the prompt is open, so inserting one needs no
    /// button: an eID opens the BOK window at once, other cards focus the PIN.
    private func startCardWatch() {
        cardWatch?.cancel()
        cardPresent = false
        identities = []
        selectedIdentityID = nil
        cardWatch = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshIdentities()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refreshIdentities() async {
        guard pending != nil, !isWorking, !isReadingCertificates else { return }
        let discovered = await provider.availableIdentities()
        guard pending != nil, !isWorking, !isReadingCertificates else { return }
        let previouslyRequiredPIN = selectedIdentityRequiresPIN
        let wasPresent = cardPresent
        cardPresent = !discovered.isEmpty
        guard cardPresent else {
            if wasPresent {
                pin = ""
                errorText = nil
            }
            identities = []
            selectedIdentityID = nil
            return
        }
        identities = discovered
        if selectedIdentityID == nil || !discovered.contains(where: { $0.id == selectedIdentityID }) {
            selectedIdentityID = Self.preferredIdentity(in: discovered)
        }
        // An eID signs without reading its certificates first: every read opens the
        // eID client's BOK window, and the engine picks the card's signing key itself.
        // Other cards need the PIN typed here, so the keyboard goes to the PIN field.
        if !selectedIdentityRequiresPIN { pin = "" }
        if !previouslyRequiredPIN && selectedIdentityRequiresPIN {
            await readCertificates()
        }
    }

    /// Reads the certificates from the connected card. An eID asks for the BOK in
    /// the eID client's window; any other card needs the PIN first, so without one
    /// this only moves the keyboard to the PIN field.
    func readCertificates() async {
        guard pending != nil, cardPresent, !isWorking, !isReadingCertificates else { return }
        let needsPIN = selectedIdentityRequiresPIN
        guard !needsPIN || !pin.isEmpty else {
            requestPINFocus()
            return
        }
        let token = session.currentToken
        isReadingCertificates = true
        errorText = nil
        if !needsPIN { prompt.beginMiddlewareInput() }
        let resolved = await provider.resolveIdentities(pin: needsPIN ? pin : "")
        if !needsPIN { prompt.endMiddlewareInput() }
        isReadingCertificates = false
        guard session.isCurrent(token) else { return }

        if let resolved, !resolved.isEmpty {
            identities = resolved
            selectedIdentityID = Self.preferredIdentity(in: resolved)
        } else {
            errorText = (provider as? EngineBridgeSigningProvider)?.lastResolveError
                ?? "Certifikáty z karty sa nepodarilo načítať."
            if needsPIN { requestPINFocus() }
        }
    }

    /// Return in the PIN field reads the certificates first and signs once they are known.
    func submitPIN() async {
        if certificatesResolved {
            await confirm()
        } else {
            await readCertificates()
        }
    }

    private func requestPINFocus() {
        pinFocusRequest += 1
        prompt.focus()
    }

    private static func preferredIdentity(in identities: [SigningIdentityInfo]) -> String? {
        (identities.first(where: \.isQualified) ?? identities.first)?.id
    }

    func cancel() {
        // A phone signature in progress would otherwise keep the panel's slot
        // busy until the relay times out.
        mobileSigning.cancel()
        mobileSigning.cancelEidentita()
        phoneFlow?.cancel()
        // A card signature waits on the card inside the engine: an eID whose BOK
        // window never appeared held it for minutes, and every request in the
        // meantime was refused as busy. Stopping the engine ends that `sign`, and a
        // late result is still dropped by the session token.
        if cardSignatureInFlight {
            let provider = provider
            Task { await provider.cancelSigning() }
        }
        finish(.failure(Failure.cancelled), token: session.currentToken)
    }

    /// The iPhone's PDF with a timestamp, already checked. After the document left, no failure proves that it is unsigned.
    private func signOnIPhone(_ flow: any PhoneSigning, name: String, pdf: Data) async throws -> Data {
        do {
            return try await flow.sign(name: name, pdf: pdf).pdfData
        } catch is CancellationError where flow.releasedDocument {
            throw PhoneSigningError(message: "Dokument už mohol byť podpísaný. " + flow.advice)
        } catch where flow.releasedDocument {
            let reason = error.localizedDescription.replacingOccurrences(of: " Podpis neopakujte.", with: "")
            throw PhoneSigningError(message: reason + " " + flow.advice)
        } catch let error as PhoneSigningError {
            throw PhoneSigningError(message: error.message + " " + PortalPhoneCoordinator.otherWay)
        }
    }

    /// The other app's job stored the result, or could not. Only a stored one may be confirmed to the iPhone.
    func phoneResult(stored: Bool) {
        let phone = unconfirmedPhone
        unconfirmedPhone = nil
        if stored { phone?.didSave() } else { phone?.cancel() }
    }

    /// Signs with the eID over NFC on a phone, through the Autogram v mobile relay
    /// or through eIDENTITA on the Autogram Portal. Needs no card reader and no PIN
    /// here: the phone collects both. The relay accepts the same eForm attributes as
    /// the local engine, so a state-portal form works there; eIDENTITA signs PDFs.
    func confirmViaMobile(method: MobileSigningMethod = .autogramMobile) async {
        guard let pending else { return }
        guard method != .chevron7Client, method != .chevron7 || iPhoneAvailable else {
            errorText = "Túto požiadavku Chevron7 na iPhone nepodpíše. Použite kartu alebo inú aplikáciu v mobile."
            return
        }
        let refusal: String? = switch method {
        case .eidentita: Self.eidentitaRefusal(for: pending.request)
        // `iPhoneAvailable` has its own rules.
        case .chevron7: nil
        default: Self.mobileRefusal(for: pending.request)
        }
        if let refusal {
            errorText = refusal
            return
        }
        signatureCheck.cancelInspection()
        let token = session.currentToken
        isWorking = true
        if isIntegrationRequest { signingDidStart?(pending.request.requestID) }
        errorText = nil
        defer { isWorking = false }

        do {
            let bytes = try Self.decode(pending.request)
            let isEForm = pending.request.eform != nil
            let wantsContainer = pending.request.wantsASiCContainer
            let requested = effectiveLevel(for: pending.request)
            let wantsTimestamp = requested.hasSuffix("_T")
            // The relay rejects a XAdES level on a PDF without a container, so
            // level and container are decided together.
            let level: AVMSignatureLevel = wantsContainer
                ? (wantsTimestamp ? .xadesT : .xadesB)
                : (wantsTimestamp ? .padesT : .padesB)

            let content: Data
            var signedBy: String
            let issuedBy: String
            switch method {
            case .chevron7Client: throw SigningError.signingFailed("Priamy podpis požiadaviek z webu nie je dostupný.")
            case .chevron7 where isIntegrationRequest:
                guard let name = Self.chevron7FileName(pending.request.filename) else { throw Failure.malformedPayload }
                let flow = makeDocumentFlow()
                phoneFlow = flow
                defer { phoneFlow = nil }
                content = try await signOnIPhone(flow, name: name, pdf: bytes)
                guard session.isCurrent(token) else { return flow.cancel() }
                unconfirmedPhone = flow
                signedBy = "Podpis cez Chevron7 na iPhone"
                issuedBy = ""
            case .chevron7:
                guard let host = pending.request.pageHost else { throw Failure.malformedPayload }
                let document = try Self.chevron7Content(for: pending.request)
                let flow = makePhoneFlow()
                phoneFlow = flow
                defer { phoneFlow = nil }
                content = try await flow.sign(host: host.lowercased(), document,
                                              otherWay: mobileSigningAvailable ? PortalPhoneCoordinator.otherWay : PortalPhoneCoordinator.cardOnly)
                guard session.isCurrent(token) else { return }
                flow.delivered()
                signedBy = "Podpis cez Chevron7 na iPhone"
                issuedBy = ""
            case .autogramMobile:
                let upload = AVMUploadRequest(
                    filename: pending.request.filename,
                    data: bytes,
                    mimeType: isEForm ? AVMUploadRequest.xmlMimeType : AVMUploadRequest.pdfMimeType,
                    level: level,
                    container: wantsContainer ? .asicE : nil,
                    eform: pending.request.eform)
                let document = try await mobileSigning.sign(upload)
                // Cancelled while the phone signed: this result belongs to no one.
                guard session.isCurrent(token) else { return }
                guard let data = document.data else {
                    throw Failure.malformedPayload
                }
                let signers = document.signers ?? []
                content = data
                signedBy = AVMResultMapper.signatureLabel(signers: signers)
                issuedBy = signers.first?.issuedBy ?? ""
            case .eidentita:
                // The portal builds the container around the PDF for a XAdES request,
                // as the relay does; Baseline B is eIDENTITA's signature without a timestamp.
                let request = AGPSigningRequest(filename: pending.request.filename,
                                                data: bytes,
                                                mimeType: AVMUploadRequest.pdfMimeType,
                                                format: wantsContainer ? .xades : .pades,
                                                level: wantsTimestamp ? .baselineT : .baselineB)
                let client = try AGPClient.configured(userID: settingsStore.settings.agpUserID,
                                                      baseURL: settingsStore.settings.agpBaseURLValue,
                                                      keyStore: agpKeyStore)
                let file = try await mobileSigning.signViaEidentita(request, client: client)
                guard session.isCurrent(token) else { return }
                content = file.data
                signedBy = SigningSessionStore.eidentitaSignatureLabel
                // The portal returns the file only; the issuer would need the
                // certificate, which an eID signature on this path never reads here.
                issuedBy = ""
            }
            signedBy = SignedOutputSigner.commonName(in: content) ?? signedBy
            if !isIntegrationRequest {
                let saved = archive(content, for: pending.request)
                signedDocumentStore.record(displayName: pending.request.filename,
                                           origin: .browser,
                                           method: .mobile,
                                           signatureLevel: requested,
                                           signedBy: signedBy,
                                           url: saved)
                signedDocumentStore.purgeBrowserCopies(olderThanDays: settingsStore.settings.webSigningRetentionDays)
            }
            finish(.success(WebSignResponse(
                requestID: pending.request.requestID,
                content: content.base64EncodedString(),
                signedBy: signedBy,
                issuedBy: issuedBy, method: "mobile", signatureLevel: requested)), token: token)
        } catch is CancellationError {
            guard session.isCurrent(token) else { return }
            errorText = "Podpisovanie mobilom ste zrušili."
        } catch {
            guard session.isCurrent(token) else { return }
            errorText = error.localizedDescription
        }
    }

    func confirm() async {
        guard !isWorking, !isReadingCertificates else { return }
        guard let pending, let identityID = selectedIdentityID,
              identities.contains(where: { $0.id == identityID }) else {
            errorText = Failure.identityUnavailable.errorDescription
            return
        }
        let needsPIN = selectedIdentityRequiresPIN
        guard !needsPIN || !pin.isEmpty else {
            errorText = "Zadajte PIN karty."
            requestPINFocus()
            return
        }
        signatureCheck.cancelInspection()
        let token = session.currentToken
        isWorking = true
        if isIntegrationRequest { signingDidStart?(pending.request.requestID) }
        errorText = nil
        defer { isWorking = false }

        do {
            let bytes = try Self.decode(pending.request)
            let attachments = try Self.attachmentEntries(for: pending.request)
            let level = effectiveLevel(for: pending.request)
            let wantsTimestamp = level.hasSuffix("_T")
            let wantsContainer = pending.request.wantsASiCContainer
            guard Self.plainFileExtension(for: pending.request) == nil || wantsContainer else {
                errorText = "Text a obrázky sa podpisujú len do ASiC-E kontajnera."
                return
            }
            // The PDF goes to the engine as it is: XAdES on a PDF makes the engine
            // build the ASiC-E around it. A container packaged here first ended up
            // nested inside the signed one, which the portal could neither open nor join.
            // Further documents become data objects of that same container.
            let signingRequest = SigningRequest(
                pdfData: bytes,
                identityID: identityID,
                includeTimestamp: wantsTimestamp,
                tsaURL: wantsTimestamp
                    ? settingsStore.settings.timestampAuthority(signsXAdES: wantsContainer).url : nil,
                outputFormat: wantsContainer ? .attachedASIC : .embeddedPAdES,
                pin: needsPIN ? pin : nil,
                extraFiles: attachments,
                eform: pending.request.engineEForm,
                signatureLevelOverride: level,
                filename: pending.request.filename,
                signsExtraFilesAsDataObjects: !attachments.isEmpty)

            // An eID opens the eID client's BOK window for the signature itself.
            if !needsPIN { prompt.beginMiddlewareInput() }
            let signed: SignedConversionResult
            cardSignatureInFlight = true
            defer { cardSignatureInFlight = false }
            do {
                signed = try await provider.sign(signingRequest)
                if !needsPIN { prompt.endMiddlewareInput() }
            } catch {
                if !needsPIN { prompt.endMiddlewareInput() }
                throw error
            }
            // Cancelled while the card signed: neither archived nor handed to the
            // page's next request.
            guard session.isCurrent(token) else { return }
            let payload = wantsContainer ? (signed.asicData ?? signed.pdfData) : signed.pdfData
            // PFS lists this name under the form's signatures; an eID signs
            // without its certificate being read, so the output names it.
            let signedBy = SignedOutputSigner.commonName(in: payload) ?? signed.signatureLabel
            if !isIntegrationRequest {
                let saved = archive(payload, for: pending.request)
                signedDocumentStore.record(displayName: pending.request.filename,
                                           origin: .browser,
                                           method: .card,
                                           signatureLevel: level,
                                           signedBy: signedBy,
                                           url: saved)
                signedDocumentStore.purgeBrowserCopies(olderThanDays: settingsStore.settings.webSigningRetentionDays)
            }
            finish(.success(WebSignResponse(
                requestID: pending.request.requestID,
                content: payload.base64EncodedString(),
                signedBy: signedBy,
                issuedBy: signed.issuerName(fallback: identities.first(where: { $0.id == identityID })),
                method: "card", signatureLevel: level)), token: token)
        } catch {
            guard session.isCurrent(token) else { return }
            // Kept open so a mistyped PIN can be corrected without the page
            // having to start over.
            errorText = error.localizedDescription
            if needsPIN { requestPINFocus() }
        }
    }

    /// Renders an electronic form with the transformation its signature will reference, on
    /// the engine's validation helper, so the panel opens at once and the signing helper stays
    /// free. A failure only leaves the XML excerpt: signing never waits on the preview.
    private func startFormPreview(for request: WebSignRequest, data: Data) {
        formPreviewTask?.cancel()
        let generation = UUID()
        formPreviewGeneration = generation
        guard let eform = request.engineEForm else {
            formPreview = nil
            return
        }
        formPreview = .loading
        let provider = provider
        let filename = request.filename
        let previousEnd = formPreviewEnd
        formPreviewTask = Task { [weak self] in
            await previousEnd?.value
            let result: FormPreview
            do {
                result = Self.formPreview(of: try await provider.visualizeForm(data, filename: filename, eform: eform))
            } catch {
                result = .unavailable(Self.formPreviewFailure(error))
            }
            guard let self, !Task.isCancelled, self.formPreviewGeneration == generation else { return }
            self.formPreview = result
        }
    }

    /// What the panel says about the eID while it is read or signs.
    var eidNotice: String {
        if isEIDWindowOpen { return "Zadajte BOK v okne eID klienta." }
        if isReadingCertificates { return "Načítavam občiansky preukaz…" }
        if isWorking { return "Pracujem s občianskym preukazom. Preukaz nechajte v čítačke." }
        return "Po kliknutí na Podpísať si eID klient vypýta BOK dvakrát: "
            + "prihlásenie ku karte a potvrdenie podpisu."
    }

    /// The web view could not show the rendered form (no rule list, a failed load, a crashed
    /// web process): the panel falls back to the XML excerpt instead of a blank box.
    func formPreviewCouldNotBeShown() {
        if case .page(let page) = formPreview {
            formPreview = .text(page.signedText)
            return
        }
        guard case .html = formPreview else { return }
        formPreview = .unavailable("Náhľad formulára sa nepodarilo zobraziť. Jeho obsah je v ukážke XML.")
    }

    nonisolated static func formPreview(of visualization: FormVisualization) -> FormPreview {
        switch visualization {
        case .html(let html):
            return .html(html)
        case .text(let text):
            return .text(text)
        case .page(let page):
            return .page(page)
        case .none:
            return .unavailable("Formulár nemá vlastné zobrazenie. Jeho obsah je v ukážke XML.")
        case .unsupported:
            return .unavailable("Zobrazenie tohto formulára Chevron7 zatiaľ neukáže. Jeho obsah je v ukážke XML.")
        }
    }

    nonisolated static func formPreviewFailure(_ error: Error) -> String {
        if case FormVisualizationFailure.timedOut = error {
            return "Príprava náhľadu formulára trvala príliš dlho. Jeho obsah je v ukážke XML."
        }
        return "Náhľad formulára sa nepodarilo pripraviť. Jeho obsah je v ukážke XML."
    }

    private func finish(_ result: Result<WebSignResponse, Error>, token: UUID?) {
        guard session.isCurrent(token) else { return }
        cardWatch?.cancel()
        cardWatch = nil
        cardPresent = false
        pending = nil
        if formPreviewTask != nil {
            let provider = provider
            let previousEnd = formPreviewEnd
            formPreviewEnd = Task {
                await previousEnd?.value
                await provider.endFormPreview()
            }
        }
        formPreviewTask?.cancel()
        formPreviewTask = nil
        formPreviewGeneration = UUID()
        formPreview = nil
        signatureCheck.stop()
        pin = ""
        // Another app gets its document back at once; a page takes a moment to show it.
        if case .success = result, !isIntegrationRequest {
            prompt.hideAfterSigning()
        } else {
            prompt.hide()
        }
        session.close(token, with: result)
    }

    private static func decode(_ request: WebSignRequest) throws -> Data {
        guard let data = Data(base64Encoded: request.content) ?? request.content.data(using: .utf8) else {
            throw Failure.malformedPayload
        }
        return data
    }

    private static func describeSize(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    nonisolated static func describeKind(_ request: WebSignRequest) -> String {
        if request.isXMLDataContainer { return "Hotový formulár (XML Data Container)" }
        if request.eform != nil { return "Elektronický formulár (XML Data Container)" }
        return describeKind(filename: request.filename, mimeType: request.payloadMimeType)
    }

    nonisolated static func describeKind(filename: String, mimeType: String) -> String {
        let mime = mimeType.replacingOccurrences(of: " ", with: "").lowercased()
        let ext = (filename as NSString).pathExtension.lowercased()
        if ext == "xdcf" || mime.hasPrefix("application/vnd.gov.sk.xmldatacontainer+xml") {
            return "Hotový formulár (XML Data Container)"
        }
        if ext == "txt" || mime.hasPrefix("text/plain") { return "Textový dokument (TXT)" }
        if ext == "png" || mime.hasPrefix("image/png") { return "Obrázok (PNG)" }
        if mime.contains("pdf") { return "Dokument PDF" }
        return mimeType
    }

    /// The further documents as data objects for the engine, in the portal's order.
    ///
    /// The provider writes them into one folder beside the PDF, on a volume that
    /// ignores case, and skips one named like the PDF, so every name is reduced to
    /// a plain file name and made unique against the PDF and the others; a clash
    /// would otherwise drop a document from the signature without a word. Names
    /// compare as the engine's request validator does (NFC, lowercase), and the
    /// container's own entry names count as taken.
    nonisolated static func attachmentEntries(for request: WebSignRequest) throws -> [ASiCEPackager.Entry] {
        guard let attachments = request.attachments, !attachments.isEmpty else { return [] }
        func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }
        var taken: Set<String> = ["mimetype", "meta-inf", key((request.filename as NSString).lastPathComponent)]
        return try attachments.map { attachment in
            guard let data = Data(base64Encoded: attachment.content) else { throw Failure.malformedPayload }
            var name = ASiCEPackager.sanitizedFileName((attachment.filename as NSString).lastPathComponent)
            if name.isEmpty { name = "priloha" }
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var candidate = name
            var counter = 2
            while taken.contains(key(candidate)) {
                candidate = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
                counter += 1
            }
            taken.insert(key(candidate))
            return ASiCEPackager.Entry(path: candidate, data: data)
        }
    }

    /// Extension the browser payload really is when it is plain text or an
    /// image, nil for PDF and eForms. ditec.js guarantees the filename carries
    /// it; the engine and the archive read the type from the name, never from
    /// `eform != nil`.
    nonisolated static func plainFileExtension(for request: WebSignRequest) -> String? {
        let fromName = (request.filename as NSString).pathExtension.lowercased()
        if fromName == "txt" || fromName == "png" { return fromName }
        let mime = request.payloadMimeType.replacingOccurrences(of: " ", with: "").lowercased()
        if mime.hasPrefix("text/plain") { return "txt" }
        if mime.hasPrefix("image/png") { return "png" }
        return nil
    }

    nonisolated static func archiveExtension(for request: WebSignRequest) -> String {
        if request.wantsASiCContainer { return "asice" }
        return plainFileExtension(for: request) ?? "pdf"
    }
}

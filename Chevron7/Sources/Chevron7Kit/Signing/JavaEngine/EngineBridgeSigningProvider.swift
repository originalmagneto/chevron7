// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Identity
import Foundation
import PDFKit
@preconcurrency import AppKit
import os

/// Kvalifikované podpisovanie cez overený Java/DSS engine z Autogram macOS 2
/// (AutogramCLI-arm64 helper + machine protokol V1/V2) – port produkčnej cesty.
public final class EngineBridgeSigningProvider: QualifiedSigningProviding, @unchecked Sendable {
    public static let driverID = "eid"
    public static let syntheticIdentityIDPrefix = "engine:"
    public static let certificateIdentityPrefix = "engine-cert:"
    /// Sent to the engine for an eID when the app collected no BOK. eID tokens
    /// report CKF_PROTECTED_AUTHENTICATION_PATH, so SunPKCS11 logs in with a null
    /// PIN and the eID client asks for the BOK in its own window; this value
    /// never reaches the card. The engine only insists on a non-blank field.
    public static let protectedAuthenticationPathPIN = "protected-authentication-path"

    // `any SigningEngine` (not the concrete `AutogramCLIEngine`) so tests can
    // substitute a fake engine that captures the `EngineSigningRequest`.
    private let engine: any SigningEngine
    private let signingGeneration = OSAllocatedUnfairLock(initialState: UUID())
    private let renderer: VisibleSignatureRenderer
    /// Upper bound for full signature validation (trusted lists can hang on a bad network).
    private let validationTimeout: Duration
    private let cachedCertificates = OSAllocatedUnfairLock<[SigningCertificate]>(initialState: [])
    /// Driver the cached certificates were read from, so signing can reuse them
    /// instead of asking the eID client for the BOK a second time.
    private let cachedCertificatesDriverID = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// Keeps an eID's certificates across launches and card changes (`RememberedSignerStoring`).
    private let rememberedSigner: any RememberedSignerStoring
    private let identityCache = OSAllocatedUnfairLock<(fingerprint: String, identities: [SigningIdentityInfo], fetchedAt: Date)?>(
        initialState: nil)
    private let identityCacheTTL: TimeInterval = 6
    /// The engine's last driver list with the readers as they were when it was asked.
    struct DriverProbe: Sendable {
        let drivers: [SigningDriver]
        let readers: CardReaderSnapshot?
        let at: Date
    }
    /// Each probe starts a Java helper (about a second and 90 MB), so the reader poll and
    /// signing reuse one while the readers stay as they were (`reusesDriverProbe`).
    private let driverProbeCache = OSAllocatedUnfairLock<(probe: DriverProbe?, generation: Int)>(
        initialState: (nil, 0))
    private let readerSnapshot: @Sendable () async -> CardReaderSnapshot?
    private let now: @Sendable () -> Date
    private let lastResolveErrorLock = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let logger = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "EngineBridge")
    private let signposter = OSSignposter(subsystem: ProductIdentity.bundleIdentifier, category: "EngineBridge")

    init(engine: any SigningEngine = AutogramCLIEngine(),
         renderer: VisibleSignatureRenderer = VisibleSignatureRenderer(),
         validationTimeout: Duration = .seconds(90),
         rememberedSigner: any RememberedSignerStoring = NoRememberedSigner(),
         readerSnapshot: @escaping @Sendable () async -> CardReaderSnapshot? = CardReaderSnapshot.current,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.engine = engine
        self.renderer = renderer
        self.validationTimeout = validationTimeout
        self.rememberedSigner = rememberedSigner
        self.readerSnapshot = readerSnapshot
        self.now = now
    }

    // MARK: - QualifiedSigningProviding

    public func availableIdentities() async -> [SigningIdentityInfo] {
        let probe = await connectedDriversFingerprint()
        let fingerprint = probe?.fingerprint ?? ""
        if fingerprint.isEmpty {
            cachedCertificates.withLock { $0 = [] }
            cachedCertificatesDriverID.withLock { $0 = nil }
            identityCache.withLock { $0 = nil }
            return []
        }
        if let cached = identityCache.withLock({ $0 }),
           cached.fingerprint == fingerprint,
           Date().timeIntervalSince(cached.fetchedAt) < identityCacheTTL {
            return cached.identities
        }
        let identities = await computeIdentities(fingerprint: fingerprint, driverNames: probe?.names ?? [])
        identityCache.withLock { $0 = (fingerprint, identities, Date()) }
        return identities
    }

    /// Načíta certifikáty pred vykreslením grafického podpisu.
    public func resolveIdentities(pin: String) async -> [SigningIdentityInfo]? {
        do {
            var probe = try await probedDrivers(shortReuse: 0)
            if probe.reused, Self.usableDrivers(probe.drivers).isEmpty {
                probe = try await probedDrivers(shortReuse: 0, reuse: false)
            }
            let drivers = probe.drivers
            let usable = Self.usableDrivers(drivers)
            guard let driverID = (usable.first(where: { $0.id == Self.driverID }) ?? usable.first)?.id else {
                let reason = Self.unusableDriverReason(drivers)
                lastResolveErrorLock.withLock { $0 = reason ?? "Karta nie je dostupná: vložte ju do čítačky." }
                return []
            }
            // eID má chránenú autentizačnú cestu — BOK si vypýta eID klient vo vlastnom okne.
            // Komerčné karty (I.CA SecureStore a pod.) vyžadujú programovo zadaný PIN.
            guard let enginePIN = Self.enginePIN(entered: pin, driverID: driverID) else {
                lastResolveErrorLock.withLock { $0 = "Pre túto kartu zadajte PIN." }
                return nil
            }
            let discovery = try await engine.certificateDiscovery(driverID: driverID, pin: Secret(enginePIN))
            guard !discovery.certificates.isEmpty else {
                lastResolveErrorLock.withLock { $0 = "Na karte neboli nájdené podpisové certifikáty." }
                return []
            }
            keepCertificates(discovery.certificates, driverID: driverID)
            invalidateIdentityCache()
            lastResolveErrorLock.withLock { $0 = nil }
            return discovery.certificates.map { Self.identityInfo(from: $0, driverID: driverID) }
        } catch {
            let message = error.localizedDescription
            let friendly: String
            if message.contains("PIN_INVALID") {
                friendly = "PIN má neplatný formát pre túto kartu — skontrolujte jeho dĺžku a počet číslic."
            } else if message.contains("PIN_INCORRECT") {
                friendly = "Nesprávny PIN — overte ho a skúste znova."
            } else if message.contains("PIN_LOCKED") {
                friendly = "PIN karty je zablokovaný — odomknite ju PUK kódom cez nástroj výrobcu karty."
            } else if message.contains("TOKEN_NOT_PRESENT") {
                friendly = "V čítačke nie je karta: vložte ju, počkajte na kontrolku čítačky a skúste znova."
            } else if message.contains("TOKEN_NOT_RECOGNIZED") {
                friendly = "Karta v čítačke nezodpovedá zvolenému ovládaču: prepnite eID klient alebo I.CA SecureStore."
            } else if message.contains("OPERATION_CANCELLED") {
                friendly = "Operácia s kartou bola zrušená."
            } else if message.contains("DRIVER_UNAVAILABLE") || message.contains("DRIVER_NOT_FOUND") {
                friendly = "Karta nie je dostupná: vložte ju do čítačky."
            } else {
                friendly = "Načítanie certifikátu zlyhalo: \(message)"
            }
            lastResolveErrorLock.withLock { $0 = friendly }
            logger.info("Certificate discovery failed: \(message, privacy: .public)")
            return nil
        }
    }

    public var lastResolveError: String? {
        lastResolveErrorLock.withLock { $0 }
    }

    /// Only when the reader changes, never after resolving the current card's PIN.
    public func cardDidChange() {
        // A probe still running started before the change: the new generation keeps it
        // from storing what it saw.
        driverProbeCache.withLock { $0 = (nil, $0.generation &+ 1) }
        cachedCertificates.withLock { $0 = [] }
        cachedCertificatesDriverID.withLock { $0 = nil }
        invalidateIdentityCache()
    }

    /// Certificates just read from a card. An eID's are kept for the next launch too; other
    /// cards take the PIN from the app, so reading them again costs the person nothing.
    private func keepCertificates(_ certificates: [SigningCertificate], driverID: String) {
        cachedCertificates.withLock { $0 = certificates }
        cachedCertificatesDriverID.withLock { $0 = driverID }
        if !Self.requiresPIN(driverID: driverID) { rememberedSigner.save(certificates) }
    }

    /// The certificates known for this driver without asking the card: those read from the card
    /// still in the reader, or, for an eID, those of the last eID while they are valid.
    private func knownCertificates(driverID: String) -> [SigningCertificate] {
        if cachedCertificatesDriverID.withLock({ $0 }) == driverID {
            let cached = cachedCertificates.withLock { $0 }
            if !cached.isEmpty { return cached }
        }
        guard !Self.requiresPIN(driverID: driverID) else { return [] }
        let date = now()
        return rememberedSigner.load().filter { $0.validFrom <= date && date < $0.validUntil }
    }

    /// The engine found no such certificate: another eID is in the reader, or a renewed one.
    /// The next attempt reads the card.
    private func forgetCertificates() {
        cachedCertificates.withLock { $0 = [] }
        cachedCertificatesDriverID.withLock { $0 = nil }
        rememberedSigner.forget()
        invalidateIdentityCache()
    }

    public func invalidateIdentityCache() {
        identityCache.withLock { $0 = nil }
    }

    /// An `.asice` source reaches the engine under its own name, and the machine
    /// service extends it (`SigningParameters.buildForExistingASiC`).
    public var addsSignatureToExistingContainer: Bool { true }

    /// As in upstream Autogram, the timestamp is the person's choice: with it off the engine
    /// signs Baseline B. Extending an existing container still timestamps (`buildForExistingASiC`).
    public var alwaysAddsQualifiedTimestamp: Bool { false }

    /// The engine adds an AllDataObjectsTimeStamp to a new XAdES ASiC-E and a document
    /// timestamp before a PAdES signature; it refuses one for an existing container.
    public var addsContentTimestamp: Bool { true }

    /// The engine appends the clause to the PDF/A as PDF/A-3b and signs it (v1 `appendClause`).
    public var supportsAppendedClause: Bool { true }

    /// A content timestamp only for the app's own signature of a new document: a portal decides
    /// its own format, and a record or an eForm has its own frame.
    static func wantsContentTimestamp(_ request: SigningRequest) -> Bool {
        request.includeContentTimestamp && request.signatureLevelOverride == nil && request.eform == nil
            && !request.signsAsRecordContainer
    }

    /// The level for a request without a timestamp: Baseline B, unless a portal named its own
    /// level or the source is an existing container, which the engine extends at Baseline T.
    static func untimestampedLevel(for request: SigningRequest, wantsPAdES: Bool,
                                   sourceIsContainer: Bool) -> String? {
        guard request.signatureLevelOverride == nil, !request.includeTimestamp, !sourceIsContainer else {
            return nil
        }
        return wantsPAdES ? "PAdES_BASELINE_B" : "XAdES_BASELINE_B"
    }

    public func inspectInputSignatures(in fileURL: URL) async -> InputSignatureInspectionResult {
        let canonical = EnginePaths.canonical(fileURL)
        return await inspectInputSignatures(in: [canonical])[canonical]
            ?? .unavailable(detail: "Kontrola vstupného dokumentu nevrátila výsledok.")
    }

    public func inspectInputSignatures(in fileURLs: [URL]) async -> [URL: InputSignatureInspectionResult] {
        var canonicalURLs: [URL] = []
        var seenURLs = Set<URL>()
        for fileURL in fileURLs {
            let canonical = EnginePaths.canonical(fileURL)
            if seenURLs.insert(canonical).inserted {
                canonicalURLs.append(canonical)
            }
        }
        let validURLs = canonicalURLs.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        var results = Dictionary(
            canonicalURLs.map { url in
                (url, InputSignatureInspectionResult.unavailable(
                    detail: "Vstupný dokument nie je dostupný."))
            },
            uniquingKeysWith: { first, _ in first })
        guard !validURLs.isEmpty else { return results }

        let descriptors = validURLs.enumerated().map { index, url in
            PDFItemDescriptor(id: "inspect-\(index)", sourceURL: url)
        }
        do {
            let inspections = try await engine.inspect(files: descriptors)
            let inspectedByID = Dictionary(
                inspections.flatMap(\.files).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first })
            for (index, url) in validURLs.enumerated() {
                guard let inspected = inspectedByID["inspect-\(index)"] else {
                    results[url] = .unavailable(
                        detail: "Kontrola vstupného dokumentu nevrátila výsledok.")
                    continue
                }
                results[url] = Self.inputSignatureInspection(from: inspected)
            }
        } catch {
            logger.info("Input signature validation failed: \(error.localizedDescription, privacy: .public)")
            for url in validURLs {
                results[url] = .unavailable(detail: error.localizedDescription)
            }
        }
        return results
    }

    public func inspectSignatures(in fileURL: URL) async -> [DocumentSignatureInfo] {
        let canonical = EnginePaths.canonical(fileURL)
        return (await inspectInputSignatures(in: [canonical])[canonical])?.signatures ?? []
    }

    public func inspectSignatureTree(in fileURL: URL) async -> SignatureTreeResult {
        await signatureTree(in: fileURL) { [engine] files in try await engine.inspect(files: files) }
    }

    public func cancelSigning() async {
        signingGeneration.withLock { $0 = UUID() }
        await engine.stopSigning()
    }

    private func checkSigningGeneration(_ generation: UUID) throws {
        guard !Task.isCancelled, signingGeneration.withLock({ $0 == generation }) else {
            throw Self.mapAny(CancellationError())
        }
    }

    public func validateSignatureTree(in fileURL: URL) async -> SignatureTreeResult {
        await signatureTree(in: fileURL) { [engine, validationTimeout] files in
            do {
                return try await Self.withTimeLimit(validationTimeout) { try await engine.validate(files: files) }
            } catch CLIProcessFailure.timedOut {
                // Only the time limit throws this; the engine still runs the hung request.
                await engine.stopValidation()
                throw CLIProcessFailure.timedOut
            }
        }
    }

    public func conversionEvidence(for fileURL: URL) async throws -> ConversionEvidence {
        let canonical = EnginePaths.canonical(fileURL)
        guard FileManager.default.fileExists(atPath: canonical.path) else {
            throw SigningFailure.engine("Dokument nie je dostupný.")
        }
        do {
            return try await Self.withTimeLimit(validationTimeout) { [engine] in
                try await engine.conversionEvidence(file: PDFItemDescriptor(id: "evidence", sourceURL: canonical))
            }
        } catch CLIProcessFailure.timedOut {
            await engine.stopValidation()
            throw SigningFailure.engine("Overenie podpisov trvalo príliš dlho. Skúste overenie znova.")
        }
    }

    public func visualizeForm(_ data: Data, filename: String?,
                              eform: EFormSigningAttributes) async throws -> FormVisualization {
        let workDirectory = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workDirectory) }
        let sourceURL = EnginePaths.canonical(
            workDirectory.appendingPathComponent(Self.eformSourceName(for: filename)))
        try data.write(to: sourceURL, options: [.atomic])
        do {
            return try await Self.withTimeLimit(validationTimeout) { [engine] in
                try await engine.visualizeForm(sourceURL: sourceURL, eform: eform)
            }
        } catch CLIProcessFailure.timedOut {
            // The preview helper still runs the hung request.
            await engine.stopFormPreview()
            throw FormVisualizationFailure.timedOut
        }
    }

    public func endFormPreview() async {
        await engine.stopFormPreview()
    }

    private func signatureTree(
        in fileURL: URL,
        run: @Sendable ([PDFItemDescriptor]) async throws -> [PDFInspection]
    ) async -> SignatureTreeResult {
        let canonical = EnginePaths.canonical(fileURL)
        guard FileManager.default.fileExists(atPath: canonical.path) else {
            return .failed("Dokument nie je dostupný.")
        }
        do {
            let inspections = try await run([PDFItemDescriptor(id: "tree", sourceURL: canonical)])
            guard let inspected = inspections.flatMap(\.files).first(where: { $0.id == "tree" }),
                  inspected.isSignable else {
                return .failed("Engine nevrátil výsledok kontroly podpisov.")
            }
            return .tree(inspected.tree)
        } catch {
            // The user sees a Slovak reason; the log keeps the error's type and code.
            logger.info("Signature tree failed: \(String(describing: error), privacy: .public) (\(error.localizedDescription, privacy: .public))")
            return .failed(Self.treeFailureReason(error))
        }
    }

    /// Races `operation` against `limit`. The loser is cancelled, which only ends the Swift
    /// side of a hung engine request; the caller stops the helper that still runs it.
    private static func withTimeLimit<T: Sendable>(
        _ limit: Duration,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw CLIProcessFailure.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CLIProcessFailure.timedOut }
            return first
        }
    }

    static func treeFailureReason(_ error: Error) -> String {
        if case CLIProcessFailure.timedOut = error {
            return "Overenie podpisov trvalo príliš dlho. Výsledok je len štrukturálny."
        }
        let text = "\(error) \(error.localizedDescription)"
        if text.contains("TRUSTED_LIST_UNAVAILABLE") {
            return "Dôveryhodné zoznamy nie sú dostupné. Výsledok je len štrukturálny."
        }
        // Any other error (VALIDATION_FAILED, a helper that exited, ...) is never shown raw.
        return "Overenie podpisov zlyhalo. Výsledok je len štrukturálny."
    }

    private static func inputSignatureInspection(
        from inspected: InspectedPDF) -> InputSignatureInspectionResult {
        guard inspected.isSignable else {
            return .unavailable(detail: "Kontrola vstupného dokumentu sa nedokončila.")
        }
        return .completed(signatures: inspected.signatures.map { signature in
            let state: DocumentSignatureInfo.State
            switch signature.validationState {
            case .valid: state = .valid
            case .invalid: state = .invalid
            case .indeterminate: state = .indeterminate
            }
            return DocumentSignatureInfo(
                id: signature.id,
                signerDisplayName: signature.signerDisplayName ?? "Neznámy podpisovateľ",
                format: signature.format,
                signingTime: signature.signingTime,
                hasQualifiedTimestamp: signature.hasQualifiedTimestamp,
                state: state,
                detail: signature.validationReason ?? signature.subIndication,
                subIndication: signature.subIndication)
        })
    }

    /// Odtlaček pripojených driverov + ich ľudské názvy (pre synthetic identitu).
    private func connectedDriversFingerprint() async -> (fingerprint: String, names: [String])? {
        let drivers: [SigningDriver]
        do {
            drivers = try await probedDrivers(shortReuse: Self.driverProbeShortReuse).drivers
        } catch {
            logger.info("Driver detection failed: \(error.localizedDescription, privacy: .public)")
            guard let cached = driverProbeCache.withLock({ $0.probe }),
                  let readers = await readerSnapshot(), readers == cached.readers else { return nil }
            drivers = cached.drivers
        }
        let usable = Self.usableDrivers(drivers)
        let fingerprint = usable.map(\.id).sorted().joined(separator: ",")
        let names = usable.sorted { $0.id < $1.id }.map(\.displayName)
        return fingerprint.isEmpty ? nil : (fingerprint, names)
    }

    /// Reuse a young probe unless the observed readers changed.
    static let driverProbeShortReuse: TimeInterval = 2.5
    /// The longest a probe is reused while the readers stay as they were. It bounds what
    /// no reader shows, such as a driver installed while the card stays in.
    static let driverProbeLongReuse: TimeInterval = 60

    /// The engine's driver list, from the last probe when `reusesDriverProbe` allows it.
    func probedDrivers(shortReuse: TimeInterval, reuse: Bool = true,
                       forSigning signingID: UUID? = nil) async throws -> (drivers: [SigningDriver], reused: Bool) {
        let readers = await readerSnapshot()
        if let signingID { try checkSigningGeneration(signingID) }
        let (cached, generation) = driverProbeCache.withLock { ($0.probe, $0.generation) }
        if reuse, let cached,
           Self.reusesDriverProbe(cached, readers: readers, shortReuse: shortReuse, now: now()) {
            return (cached.drivers, true)
        }
        let detected = try await engine.drivers()
        // SecureStore can report an occupied slot before the eID client is ready.
        // Never offer its PIN path when every inserted card is a known Slovak eID.
        let drivers = readers?.hasOnlySlovakEIDs == true
            ? detected.filter { $0.id == Self.driverID } : detected
        let probe = DriverProbe(drivers: drivers, readers: readers, at: now())
        driverProbeCache.withLock { state in
            if state.generation == generation { state.probe = probe }
        }
        return (drivers, false)
    }

    /// A short reuse also requires no observed reader change. An older probe, up to
    /// `driverProbeLongReuse`, only when the readers look exactly as they did at the
    /// probe and the probe agrees with them: a card in a reader and a driver that reads
    /// it, or neither. A card no driver has picked up yet (the eID client still starting,
    /// a missing driver) or a token without a reader keeps the short reuse, so it is
    /// asked about again on the next poll. Without a reader snapshot nothing changes.
    static func reusesDriverProbe(_ probe: DriverProbe, readers: CardReaderSnapshot?,
                                  shortReuse: TimeInterval, now: Date) -> Bool {
        let age = now.timeIntervalSince(probe.at)
        guard age >= 0, probe.readers == readers else { return false }
        if age < shortReuse { return true }
        guard age < driverProbeLongReuse, let readers else { return false }
        let driverReadsCard = probe.drivers.contains { $0.tokenPresent == true && $0.unavailableReason == nil }
        return driverReadsCard == readers.hasCard
    }

    private func computeIdentities(fingerprint: String, driverNames: [String]) async -> [SigningIdentityInfo] {
        guard let primaryDriverID = Self.primaryDriverID(fingerprint: fingerprint) else { return [] }
        let known = knownCertificates(driverID: primaryDriverID)
        if !known.isEmpty {
            return known.map { Self.identityInfo(from: $0, driverID: primaryDriverID) }
        }
        return [Self.syntheticIdentity(driverNames: driverNames, driverID: primaryDriverID)]
    }

    /// Drivers certificate discovery and signing may use: those with a card in the reader,
    /// or, when no reader reports one, every driver that did not report an empty reader.
    /// A driver that cannot run on this Mac is never one of them.
    /// Why no card can be used: the unusable driver with a card in the reader first,
    /// otherwise the first reason reported. Nil when no driver was refused.
    static func unusableDriverReason(_ drivers: [SigningDriver]) -> String? {
        drivers.first(where: { $0.tokenPresent == true && $0.unavailableReason != nil })?
            .unavailableReason ?? drivers.compactMap(\.unavailableReason).first
    }

    static func usableDrivers(_ drivers: [SigningDriver]) -> [SigningDriver] {
        let drivers = drivers.filter { $0.unavailableReason == nil }
        let present = drivers.filter { $0.tokenPresent == true }
        return present.isEmpty ? drivers.filter { $0.tokenPresent != false } : present
    }

    /// The driver certificate discovery and signing pick when several cards are
    /// connected: the eID first, as `resolveIdentities` and `sign` do.
    static func primaryDriverID(fingerprint: String) -> String? {
        let ids = fingerprint.split(separator: ",").map(String.init).filter { !$0.isEmpty }
        return ids.contains(driverID) ? driverID : ids.first
    }

    /// Name of the PDF handed to the engine. For an ASiC-E the engine keeps this
    /// name inside the container, where a portal looks for the original document,
    /// so the browser path's real filename is used; a PAdES output is unaffected.
    /// The engine decides how to treat a form by its extension: `.xdcf` is a finished
    /// container, anything else is form XML.
    static func eformSourceName(for filename: String?) -> String {
        let name = filename.map { ($0 as NSString).lastPathComponent } ?? "form.xml"
        let extensionIsXML = ["xml", "xdcf"].contains((name as NSString).pathExtension.lowercased())
        return extensionIsXML ? name : "form.xml"
    }

    static func pdfSourceName(for request: SigningRequest) -> String {
        guard request.outputFormat != .embeddedPAdES,
              let filename = request.filename.map({ ($0 as NSString).lastPathComponent }),
              (filename as NSString).pathExtension.lowercased() == "pdf",
              filename.count > 4 else {
            return "document.pdf"
        }
        return filename
    }

    /// Real filename for a browser TXT/PNG payload, nil otherwise. Mirrors
    /// `pdfSourceName`: the engine sniffs the payload type from the extension,
    /// so under document.pdf it would misread the bytes.
    static func plainSourceName(for request: SigningRequest) -> String? {
        guard let filename = request.filename.map({ ($0 as NSString).lastPathComponent }),
              ["txt", "png"].contains((filename as NSString).pathExtension.lowercased()),
              filename.count > 4 else {
            return nil
        }
        return filename
    }

    /// Timestamp endpoints handed to the engine: an explicit list (ZaKo outside Demo) wins,
    /// otherwise the authority the person chose (`tsaURL`), which an XAdES signature takes only
    /// when slovensko.sk can see its timestamp (`TimestampAuthority.authorityURL`). Without
    /// either the engine falls back to its own timestamp preferences.
    static func timestampServers(for request: SigningRequest, signsXAdES: Bool) -> [String]? {
        if let servers = request.timestampServers, !servers.isEmpty { return servers }
        guard let chosen = request.tsaURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !chosen.isEmpty else { return nil }
        return [TimestampAuthority.authorityURL(forSelected: chosen, signsXAdES: signsXAdES)]
    }

    /// Serial the engine reads as "the signing key on this token".
    static let signingKeyOnToken = "*"
    static let eidSignerLabel = "Občiansky preukaz (eID)"

    /// An eID with no certificate chosen yet and no visible stamp signs without a
    /// certificate discovery first: the visible stamp needs the signer's name, and a
    /// certificate the person picked keeps its serial.
    static func signsWithoutCertificateDiscovery(driverID: String, preferredSerial: String?,
                                                 hasVisualStamp: Bool) -> Bool {
        !requiresPIN(driverID: driverID) && preferredSerial == nil && !hasVisualStamp
    }

    /// Whether the app has to collect the PIN for a card on this driver.
    public static func requiresPIN(driverID: String) -> Bool {
        driverID != Self.driverID
    }

    /// The PIN handed to the engine, or nil when the card needs one and none was entered.
    static func enginePIN(entered: String, driverID: String) -> String? {
        guard requiresPIN(driverID: driverID) else { return protectedAuthenticationPathPIN }
        return entered.isEmpty ? nil : entered
    }

    public func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        let generation = signingGeneration.withLock { $0 }
        if Task.isCancelled { throw Self.mapAny(CancellationError()) }
        if request.appendedClause != nil {
            // Refused before the card is touched: the clause is appended only to a plain PAdES.
            guard request.outputFormat == .embeddedPAdES, request.extraFiles.isEmpty, request.eform == nil,
                  request.visualStamp == nil, !request.signsAsRecordContainer,
                  !request.signsExtraFilesAsDataObjects, !Self.wantsContentTimestamp(request) else {
                throw SigningError.signingFailed("Doložku nemožno pripojiť k tomuto typu podpisu.")
            }
        }
        var timeline = SigningTimeline()
        var outcome = "failed"
        let signpost = signposter.beginInterval("Sign")
        defer {
            // A failed signature ends with the step it failed in.
            if outcome != "completed" { timeline.mark("until failure") }
            signposter.endInterval("Sign", signpost)
            logger.notice("Signing steps (\(outcome, privacy: .public)): \(timeline.summary, privacy: .public)")
        }
        // The probe the reader poll made a moment ago saves a Java helper here. A probe
        // that finds no card is never trusted from the cache: the engine is asked again.
        var probe = try? await probedDrivers(shortReuse: 0, forSigning: generation)
        try checkSigningGeneration(generation)
        if probe?.reused == true, Self.usableDrivers(probe?.drivers ?? []).isEmpty {
            probe = try? await probedDrivers(shortReuse: 0, reuse: false, forSigning: generation)
            try checkSigningGeneration(generation)
        }
        let drivers = probe?.drivers ?? []
        timeline.mark(probe?.reused == true ? "drivers (reused)" : "drivers")
        let usable = Self.usableDrivers(drivers)
        let connectedDriver = usable.first(where: { $0.id == Self.driverID }) ?? usable.first
        guard let driverID = connectedDriver?.id else {
            cachedCertificates.withLock { $0 = [] }
            invalidateIdentityCache()
            if let reason = Self.unusableDriverReason(drivers) {
                throw SigningError.signingFailed(reason)
            }
            throw SigningError.identityUnavailable
        }
        guard let pin = Self.enginePIN(entered: request.pin ?? "", driverID: driverID) else {
            throw SigningError.identityUnavailable
        }

        let preferredSerial = request.identityID.hasPrefix(Self.certificateIdentityPrefix)
            ? String(request.identityID.dropFirst(Self.certificateIdentityPrefix.count))
            : nil
        let signingSerial: String
        let signerName: String
        let signerQualification: String?
        let signerIssuer: String?
        if Self.signsWithoutCertificateDiscovery(driverID: driverID, preferredSerial: preferredSerial,
                                                 hasVisualStamp: request.visualStamp != nil) {
            // The eID signing slot holds one qualified key. Reading its certificates
            // first would open the eID client's BOK window once more, so the engine
            // picks that key itself inside the signing session.
            signingSerial = Self.signingKeyOnToken
            signerName = Self.eidSignerLabel
            signerQualification = nil
            signerIssuer = nil
            timeline.mark("certificates (skipped)")
        } else {
            // eID PKCS#11: every C_Login opens the eID client's BOK window. When the
            // certificates of this eID are known, reuse them so only the signature itself
            // asks for the BOK. The engine signs with that serial or not at all. Other cards
            // take the PIN programmatically, so re-reading them costs nothing and re-checks the PIN.
            let reusable: [SigningCertificate] = {
                guard !Self.requiresPIN(driverID: driverID), let preferredSerial else { return [] }
                let known = knownCertificates(driverID: driverID)
                return known.contains(where: { $0.serialNumber == preferredSerial }) ? known : []
            }()
            let certificates: [SigningCertificate]
            if !reusable.isEmpty {
                certificates = reusable
            } else {
                statusLog("Čítam podpisové certifikáty z karty…")
                let discovery: CertificateDiscovery
                do {
                    discovery = try await engine.certificateDiscovery(driverID: driverID, pin: Secret(pin))
                } catch {
                    cachedCertificates.withLock { $0 = [] }
                    cachedCertificatesDriverID.withLock { $0 = nil }
                    invalidateIdentityCache()
                    throw Self.mapAny(error)
                }
                try checkSigningGeneration(generation)
                guard !discovery.certificates.isEmpty else {
                    cachedCertificates.withLock { $0 = [] }
                    cachedCertificatesDriverID.withLock { $0 = nil }
                    invalidateIdentityCache()
                    throw SigningError.identityUnavailable
                }
                keepCertificates(discovery.certificates, driverID: driverID)
                certificates = discovery.certificates
            }
            timeline.mark(reusable.isEmpty ? "certificates" : "certificates (cached)")
            guard let certificate = Self.selectCertificate(from: certificates,
                                                           preferredSerialNumber: preferredSerial) else {
                invalidateIdentityCache()
                throw SigningError.signingFailed(Self.localizedEngineMessage("CERTIFICATE_NOT_FOUND"))
            }
            signingSerial = certificate.serialNumber
            signerName = certificate.displayName
            signerQualification = certificate.certificateQualification
            signerIssuer = certificate.issuer
        }

        let workDirectory = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let wantsPAdES = request.outputFormat == .embeddedPAdES
        var sourceURL: URL
        var attachmentURLs: [URL] = []
        var appendClauseFiles: SigningFile.ClauseAppendFiles?
        if let clause = request.appendedClause {
            sourceURL = workDirectory.appendingPathComponent(Self.pdfSourceName(for: request))
            try request.pdfData.write(to: sourceURL, options: [.atomic])
            let pagesURL = workDirectory.appendingPathComponent("clause-pages.pdf")
            try clause.pages.write(to: pagesURL, options: [.atomic])
            let attachmentURL = workDirectory.appendingPathComponent("clause-attachment.bin")
            try clause.attachment.write(to: attachmentURL, options: [.atomic])
            appendClauseFiles = SigningFile.ClauseAppendFiles(
                pagesURL: EnginePaths.canonical(pagesURL),
                attachmentURL: EnginePaths.canonical(attachmentURL),
                attachmentName: clause.attachmentName,
                attachmentMimeType: clause.attachmentMimeType)
        } else if request.eform != nil, request.signsAsRecordContainer {
            // A conversion record is a plain XML Data Container with no attachments
            // and no eForm attributes; the two never combine.
            throw SigningError.signingFailed("Záznam nemôže mať eForm atribúty.")
        } else if request.eform != nil {
            // The engine decides how to treat the payload from the file extension,
            // so an eForm has to arrive as XML rather than under a .pdf name.
            sourceURL = workDirectory.appendingPathComponent(Self.eformSourceName(for: request.filename))
            try request.pdfData.write(to: sourceURL, options: [.atomic])
        } else if request.signsAsRecordContainer {
            // EZZK's GetConversionRecord expects the signed record's data object
            // under its own "<number>.record.xml.xdcf" name, so the record keeps
            // its filename verbatim instead of a generic document name.
            guard let name = request.filename.map({ ($0 as NSString).lastPathComponent }),
                  name.lowercased().hasSuffix(".xdcf") else {
                throw SigningError.signingFailed("Záznam musí mať príponu .xdcf.")
            }
            sourceURL = workDirectory.appendingPathComponent(name)
            try request.pdfData.write(to: sourceURL, options: [.atomic])
        } else if !wantsPAdES, request.signsExtraFilesAsDataObjects {
            // ZaKo: the PDF/A and the clause XDC go into the engine as separate data
            // objects of one ASiC-E instead of a pre-packaged kontajner.asice.
            let name = request.filename.map { ($0 as NSString).lastPathComponent } ?? Self.pdfSourceName(for: request)
            sourceURL = workDirectory.appendingPathComponent(name)
            try request.pdfData.write(to: sourceURL, options: [.atomic])
            for entry in request.extraFiles
            where entry.path != "mimetype" && !entry.path.hasPrefix("META-INF/") && entry.path != name {
                let url = workDirectory.appendingPathComponent(ASiCEPackager.sanitizedFileName(entry.path))
                try entry.data.write(to: url, options: [.atomic])
                attachmentURLs.append(EnginePaths.canonical(url))
            }
        } else if !wantsPAdES, !request.extraFiles.isEmpty {
            sourceURL = workDirectory.appendingPathComponent("kontajner.asice")
            try Self.packageContainer(entries: request.extraFiles)
                .write(to: sourceURL, options: [.atomic])
        } else if !wantsPAdES, let plainName = Self.plainSourceName(for: request) {
            // Browser TXT/PNG: the engine reads the payload type from the
            // extension, so they keep their real name instead of document.pdf.
            sourceURL = workDirectory.appendingPathComponent(plainName)
            try request.pdfData.write(to: sourceURL, options: [.atomic])
        } else if wantsPAdES, Self.plainSourceName(for: request) != nil {
            throw SigningError.signingFailed("Text a obrázky sa podpisujú len do ASiC-E kontajnera.")
        } else {
            sourceURL = workDirectory.appendingPathComponent(Self.pdfSourceName(for: request))
            try request.pdfData.write(to: sourceURL, options: [.atomic])
        }

        var appearanceRequest: VisibleSignatureRequest?
        if wantsPAdES, let stamp = request.visualStamp {
            statusLog("Pripravujem vizuálny podpis…")
            appearanceRequest = try self.visibleAppearance(for: stamp,
                                                           certificateDisplayName: signerName,
                                                           qualification: signerQualification,
                                                           pdfData: request.pdfData,
                                                           directory: workDirectory)
        }

        let signingFile = SigningFile(id: "document",
                                      sourceURL: EnginePaths.canonical(sourceURL),
                                      visibleAppearance: appearanceRequest,
                                      attachmentURLs: attachmentURLs,
                                      appendClause: appendClauseFiles)
        let engineRequest = EngineSigningRequest(
            sessionID: UUID(),
            driverID: driverID,
            certificateSerial: signingSerial,
            pin: Secret(pin),
            files: [signingFile],
            outputFormat: wantsPAdES ? .pades : .asiceXAdES,
            eform: request.eform,
            signatureLevelOverride: request.signatureLevelOverride
                ?? Self.untimestampedLevel(for: request, wantsPAdES: wantsPAdES,
                                           sourceIsContainer: sourceURL.pathExtension.lowercased() == "asice"),
            timestampServersOverride: Self.timestampServers(for: request, signsXAdES: !wantsPAdES),
            contentTimestamp: Self.wantsContentTimestamp(request),
            onUnconfirmedDelivery: { [signingGeneration] in
                signingGeneration.withLock { if $0 == generation { $0 = UUID() } }
            })

        timeline.mark("prepare")
        statusLog("Podpisujem kvalifikovaným podpisom (DSS)…")
        var outputURL: URL?
        var timestampQualification: TimestampQualification?
        // Protocol v1 reports its phases as they happen. v2 (a visible stamp or an eForm)
        // reports them all at the end, so its signature is one step. On an eID the card
        // step includes the person typing the BOK.
        let engineReportsPhasesLive = request.eform == nil && appearanceRequest == nil
        var enginePhase: String?
        do {
            defer {
                timeline.mark(engineReportsPhasesLive ? enginePhase.map { "engine: \($0)" } ?? "engine" : "engine (v2)")
            }
            // Stop must either invalidate this preparation or see a stream whose
            // engine generation was already captured. Never hold the lock while waiting.
            let stream = try signingGeneration.withLock { current in
                guard current == generation, !Task.isCancelled else {
                    engineRequest.pin.discard()
                    throw CancellationError()
                }
                return engine.sign(request: engineRequest)
            }
            for try await event in stream {
                switch event {
                case .activity(let phase):
                    statusLog("Engine: \(phase.label)")
                    if engineReportsPhasesLive {
                        timeline.mark(enginePhase.map { "engine: \($0)" } ?? "engine launch")
                        enginePhase = phase.label
                    }
                case .completed(_, let url, let timestamp):
                    outputURL = url
                    timestampQualification = timestamp
                case .failed(_, let failure):
                    throw failure
                case .started, .fileSigning:
                    continue
                case .cancelled:
                    throw CancellationError()
                }
            }
        } catch {
            if !Self.requiresPIN(driverID: driverID), signingSerial != Self.signingKeyOnToken,
               Self.reportsMissingCertificate(error) {
                forgetCertificates()
                throw SigningError.signingFailed(Self.otherEIDMessage)
            }
            throw Self.mapAny(error)
        }

        guard let outputURL, FileManager.default.fileExists(atPath: outputURL.path) else {
            throw SigningError.signingFailed("Engine nevrátil podpísaný súbor.")
        }
        let signedData: Data
        do {
            signedData = try Data(contentsOf: outputURL)
        } catch {
            throw SigningError.signingFailed("Podpísaný výstup sa nepodarilo prečítať.")
        }
        guard !signedData.isEmpty else {
            throw SigningError.signingFailed("Engine nevrátil podpísaný súbor.")
        }

        if wantsPAdES {
            if appearanceRequest != nil,
               !Self.addsVisibleSignatureField(signed: signedData, source: request.pdfData) {
                timeline.mark("output")
                throw SigningError.signingFailed(
                    "Podpis je v PDF, ale vizuálny podpis v ňom nevidno. Umiestnite ho na strane znova alebo podpíšte bez prevodu do PDF/A.")
            }
            timeline.mark("output")
            outcome = "completed"
            return SignedConversionResult(pdfData: signedData,
                                          asicData: nil,
                                          signedAt: Date(),
                                          signatureLabel: signerName,
                                          isLegallyBinding: true,
                                          timestampQualification: timestampQualification,
                                          signerIssuer: signerIssuer)
        }
        timeline.mark("output")
        outcome = "completed"
        return SignedConversionResult(pdfData: request.pdfData,
                                      asicData: signedData,
                                      signedAt: Date(),
                                      signatureLabel: signerName,
                                      isLegallyBinding: true,
                                      timestampQualification: timestampQualification,
                                      signerIssuer: signerIssuer)
    }

    // MARK: - Vizuálny podpis (port VisibleSignatureRenderer + PDFCoordinateConverter)

    func visibleAppearance(for stamp: VisualStampSpec,
                           certificateDisplayName: String?,
                           qualification: String?,
                           pdfData: Data,
                           directory: URL) throws -> VisibleSignatureRequest {
        guard let document = PDFDocument(data: pdfData),
              document.pageCount > 0 else {
            throw SigningError.signingFailed("PDF sa nepodarilo otvoriť pre vizuálny podpis.")
        }
        let pageIndex = min(max(stamp.pageIndex, 0), document.pageCount - 1)
        guard let page = document.page(at: pageIndex) else {
            throw SigningError.signingFailed("Strana vizuálneho podpisu neexistuje.")
        }
        let cropBox = page.bounds(for: .cropBox)
        guard cropBox.width > 0, cropBox.height > 0 else {
            throw SigningError.signingFailed("Neplatný rozmer strany pre vizuálny podpis.")
        }

        // Placements are crop-box-local (see `PDFCoordinateConverter`): a crop box that
        // starts away from the origin must not clip or shift them.
        let localBounds = CGRect(origin: .zero, size: cropBox.size)
        let pageRect: CGRect
        if let explicit = stamp.pdfPageRect, explicit.width > 1, explicit.height > 1,
           localBounds.intersects(explicit) {
            pageRect = explicit.intersection(localBounds)
        } else {
            // Relative to the target page as displayed: keep the size and move the mark inside the
            // page instead of cutting it, shrinking it only on a page smaller than the card.
            let converter = PDFCoordinateConverter()
            let shown = converter.displayedSize(of: cropBox, pageRotation: page.rotation)
            // As small as the preview lets it be, never larger than the person saw it.
            let least = PDFCoordinateConverter.minimumPlacementSize
            let width = min(max(stamp.normalizedRect.width * shown.width, least.width), shown.width)
            let height = min(max(stamp.normalizedRect.height * shown.height, least.height), shown.height)
            let middle = CGPoint(x: (stamp.normalizedRect.x + stamp.normalizedRect.width / 2) * shown.width,
                                 y: (stamp.normalizedRect.y + stamp.normalizedRect.height / 2) * shown.height)
            let kept = NormalizedRect(
                x: min(max(middle.x - width / 2, 0), shown.width - width) / shown.width,
                y: min(max(middle.y - height / 2, 0), shown.height - height) / shown.height,
                width: width / shown.width, height: height / shown.height)
            pageRect = converter.cropBoxLocalRect(displayed: kept, cropBox: cropBox, pageRotation: page.rotation)
        }
        guard pageRect.width > 8, pageRect.height > 8 else {
            throw SigningError.signingFailed("Vizuálny podpis je mimo strany dokumentu, po prevode do PDF/A sa mohli zmeniť rozmery strany. Umiestnite ho znova a skúste to ešte raz.")
        }
        let fieldRect = Self.fieldRect(for: pageRect, cropBox: cropBox, pageRotation: page.rotation,
                                       degrees: stamp.rotationDegrees, layout: stamp.layout)

        let store = SignatureAssetStore(applicationSupportRoot: directory)
        let artworkName = "artwork-\(UUID().uuidString).png"
        let asset = SignatureAsset(id: UUID(), kind: .png, managedFilename: artworkName)
        do {
            try FileManager.default.createDirectory(at: store.assetsDirectory,
                                                    withIntermediateDirectories: true)
            let artworkPNG: Data = switch stamp.artwork {
            case .picture(let png): png
            case .nameAndTime: try VisibleSignatureRenderer.nameArtworkPNG(
                fullName: stamp.fullName, signingTime: stamp.timestamp)
            }
            try artworkPNG.write(to: store.fileURL(for: asset), options: [.atomic])
        } catch {
            throw SigningError.signingFailed("Grafiku podpisu sa nepodarilo pripraviť.")
        }

        let content = VisibleSignatureCardContent(
            signerName: certificateDisplayName ?? stamp.fullName,
            certificateName: stamp.certificateName ?? certificateDisplayName,
            certificateQualification: qualification ?? stamp.qualification ?? "Kvalifikovaný elektronický podpis",
            timestampAuthorityName: stamp.timestampAuthorityName)
        let signingTime = stamp.timestamp
        let renderedURL: URL
        do {
            // Keep the injected renderer's cache root; only the artwork store is per call.
            renderedURL = try VisibleSignatureRenderer(assetStore: store,
                                                       cacheRoot: renderer.cacheRoot,
                                                       fileManager: renderer.fileManager)
                .render(asset: asset,
                        content: content,
                        signingTime: signingTime,
                        rotationDegrees: stamp.rotationDegrees,
                        pageRotation: page.rotation,
                        layout: stamp.layout)
        } catch {
            throw SigningError.signingFailed("Vizuálny podpis sa nepodarilo vykresliť.")
        }

        let field = PDFCoordinateConverter().dssField(fieldRect, pageIndex: pageIndex, cropBox: cropBox,
                                                      mediaBox: page.bounds(for: .mediaBox))
        return VisibleSignatureRequest(renderedPNGURL: EnginePaths.canonical(renderedURL),
                                       page: field.page,
                                       originX: Double(field.originX),
                                       originY: Double(field.originY),
                                       width: Double(field.width),
                                       height: Double(field.height),
                                       signingTime: signingTime)
    }

    /// The engine stretches the picture over the whole field, so the field takes the shape of the
    /// card as the preview fits it into its place, together with the free angle.
    static func fieldRect(for local: CGRect, cropBox: CGRect, pageRotation: Int, degrees: Double,
                          layout: VisibleSignatureLayout) -> CGRect {
        let converter = PDFCoordinateConverter()
        let page = converter.displayedSize(of: cropBox, pageRotation: pageRotation)
        let place = converter.displayedRect(local, cropBox: cropBox, pageRotation: pageRotation)
        let shown = CGRect(x: place.x * page.width, y: place.y * page.height,
                           width: place.width * page.width, height: place.height * page.height)
        let card = VisibleSignatureRenderer.aspectFitRect(imageSize: VisibleSignatureRenderer.cardSize(for: layout), inside: shown)
        var size = VisibleSignatureRenderer.boundingSize(of: card.size, turnedBy: degrees)
        let scale = min(1, page.width / size.width, page.height / size.height)
        size = CGSize(width: size.width * scale, height: size.height * scale)
        let field = NormalizedRect(
            x: min(max(shown.midX - size.width / 2, 0), page.width - size.width) / page.width,
            y: min(max(shown.midY - size.height / 2, 0), page.height - size.height) / page.height,
            width: size.width / page.width, height: size.height / page.height)
        return converter.cropBoxLocalRect(displayed: field, cropBox: cropBox, pageRotation: pageRotation)
    }

    // MARK: - Kontajner (ZaKo)

    static func packageContainer(entries: [ASiCEPackager.Entry]) throws -> Data {
        var merged: [String: ASiCEPackager.Entry] = [:]
        for entry in entries {
            merged[entry.path] = entry
        }
        if merged["mimetype"] == nil {
            merged["mimetype"] = ASiCEPackager.Entry(path: "mimetype",
                                                     data: Data(ASiCEPackager.asicMimeType.utf8),
                                                     storeUncompressed: true)
        }
        if merged["META-INF/manifest.xml"] == nil {
            let manifestEntries = merged.values
                .filter { $0.path != "mimetype" && !$0.path.hasPrefix("META-INF/") }
                .sorted { $0.path < $1.path }
                .map { (path: $0.path, mediaType: ASiCEPackager.mediaType(forPath: $0.path)) }
            merged["META-INF/manifest.xml"] = ASiCEPackager.Entry(
                path: "META-INF/manifest.xml",
                data: Data(ASiCEPackager.manifestXML(entries: manifestEntries).utf8))
        }
        return try ASiCEPackager().package(files: Array(merged.values))
    }

    // MARK: - Pomocné

    /// eID SR → QES (nie mandate). Mandátny certifikát je na advokátskom/notárskom
    /// preukaze (I.CA SecureStore a pod.) – detekcia podľa vydávateľa/držiteľa.
    static func isCommercialIssuer(_ issuer: String) -> Bool {
        issuer.lowercased().contains("public ca")
    }

    static func isQualifiedCertificate(issuer: String, displayName: String, qualification: String?) -> Bool {
        if isCommercialIssuer(issuer) { return false }
        if qualification == "QESIG" { return true }
        let text = "\(issuer) \(displayName)".lowercased()
        return text.contains("qualified") || text.contains("qcp") || text.contains("eidas")
            || text.contains("oprávnenie") || text.contains("opravnenie")
    }

    /// Only the mandate token decides (`MandateCertificate`): a QESIG certificate from a
    /// qualified issuer is not a mandate certificate, so it no longer counts as one.
    static func isMandateCertificate(issuer: String, displayName: String, qualification: String? = nil) -> Bool {
        if isCommercialIssuer(issuer) { return false }
        return MandateCertificate.matches(subject: displayName, issuer: issuer)
    }

    static let pinLoadCertificatesHint = "Zadajte PIN pre načítanie certifikátov"
    static let eidLoadCertificatesHint = "BOK zadáte v okne eID klienta"

    static let otherEIDMessage = "V čítačke je iný občiansky preukaz alebo má nový certifikát. "
        + "Dokument sa nepodpísal. Skúste to znova, Chevron7 si preukaz načíta."

    static func reportsMissingCertificate(_ error: Error) -> Bool {
        "\(error) \(error.localizedDescription)".contains("CERTIFICATE_NOT_FOUND")
    }

    static func syntheticIdentity(driverNames: [String] = [], driverID connectedDriverID: String? = nil) -> SigningIdentityInfo {
        let label: String
        if driverNames.isEmpty {
            label = "Podpisová karta (eID / advokátsky preukaz)"
        } else {
            label = "Karta pripojená: \(driverNames.joined(separator: " + "))"
        }
        let protectedPath = connectedDriverID.map { !requiresPIN(driverID: $0) } ?? false
        return SigningIdentityInfo(
            id: "\(syntheticIdentityIDPrefix)\(driverID)",
            label: label,
            issuerSummary: protectedPath ? eidLoadCertificatesHint : pinLoadCertificatesHint,
            isMandateCertificate: false,
            isQualified: true,
            hasPrivateKey: true,
            requiresPIN: !protectedPath,
            usesProtectedAuthenticationPath: protectedPath)
    }

    static func identityInfo(from certificate: SigningCertificate, driverID connectedDriverID: String) -> SigningIdentityInfo {
        SigningIdentityInfo(
            id: "\(certificateIdentityPrefix)\(certificate.serialNumber)",
            label: certificate.displayName,
            issuerSummary: certificate.issuer,
            validUntil: certificate.validUntil,
            isMandateCertificate: isMandateCertificate(issuer: certificate.issuer,
                                                       displayName: certificate.displayName,
                                                       qualification: certificate.certificateQualification),
            isQualified: isQualifiedCertificate(issuer: certificate.issuer,
                                                displayName: certificate.displayName,
                                                qualification: certificate.certificateQualification),
            hasPrivateKey: true,
            requiresPIN: requiresPIN(driverID: connectedDriverID),
            usesProtectedAuthenticationPath: !requiresPIN(driverID: connectedDriverID))
    }

    static func selectCertificate(from certificates: [SigningCertificate],
                                  preferredSerialNumber: String?) -> SigningCertificate? {
        // A selected serial binds this request, including a mandate checked before signing.
        if let preferredSerialNumber {
            return certificates.first { $0.serialNumber == preferredSerialNumber }
        }
        return certificates.first { $0.certificateQualification == "QESIG" }
            ?? certificates.first
    }

    static func map(_ failure: SigningFailure) -> SigningError {
        switch failure {
        case .engine(let message):
            return .signingFailed(Self.localizedEngineMessage(message))
        case .fileFailed(let fileID):
            return .signingFailed("Súbor \(fileID) sa nepodarilo podpísať.")
        case .invalidTransition:
            return .signingFailed("Interná chyba podpisového stavu.")
        }
    }

    /// Zjednodušené čitateľné hlásenia pre známe kódy engine-u.
    static func localizedEngineMessage(_ message: String) -> String {
        func code(_ name: String) -> Bool { message.contains("[\(name)]") || message.contains(name) }
        if code("HELPER_INPUT_TIMEOUT") {
            return "Miestny podpisový nástroj neprevzal požiadavku včas."
        }
        if code("TOKEN_NOT_PRESENT") {
            return "V čítačke nie je karta: vložte ju a skúste znova."
        }
        if code("TOKEN_NOT_RECOGNIZED") {
            return "Karta v čítačke nezodpovedá zvolenému ovládaču (eID klient alebo I.CA SecureStore)."
        }
        if code("DRIVER_UNAVAILABLE") || code("DRIVER_NOT_FOUND") {
            return "Karta nie je dostupná: vložte ju do čítačky a skúste znova."
        }
        if code("PIN_INCORRECT") {
            return "Nesprávny PIN alebo BOK."
        }
        if code("PIN_LOCKED") {
            return "PIN karty je zablokovaný: odomknite ho PUK kódom cez nástroj výrobcu karty."
        }
        if code("OPERATION_CANCELLED") {
            return "Operácia s kartou bola zrušená."
        }
        if code("CERTIFICATE_NOT_FOUND") || code("CERTIFICATE_AMBIGUOUS") {
            return "Zvolený certifikát už nie je na karte: obnovte zoznam certifikátov."
        }
        if code("TIMESTAMP_FAILED") {
            return "Služba časovej pečiatky odmietla požiadavku alebo je nedostupná. Vyberte inú autoritu časovej pečiatky."
        }
        if code("TIMESTAMP_QUALIFICATION_FAILED") {
            return "Časová pečiatka nie je kvalifikovaná. Skontrolujte TSA a internet."
        }
        if code("TRUSTED_LIST_UNAVAILABLE"), let country = trustedListCountry(in: message) {
            return "Časová pečiatka pochádza od autority z krajiny \(country), ktorej dôveryhodný zoznam "
                + "sa nepodarilo stiahnuť, preto nemožno overiť kvalifikáciu tejto časovej pečiatky. "
                + "Vyberte inú autoritu časovej pečiatky (z inej krajiny) alebo to skúste neskôr."
        }
        if code("TRUSTED_LIST_UNAVAILABLE") {
            return "EU zoznam dôveryhodných CA sa nepodarilo stiahnuť. Zapnite internet a skúste znova; vizuálny podpis tento zoznam potrebuje."
        }
        if code("PDFA_INVALID") {
            return "Výsledný PDF nespĺňa PDF/A-3b, preto nebol podpísaný. Zvoľte výstup ako kontajner ASiC-E alebo dokument skúste previesť znova."
        }
        if code("OUTPUT_VALIDATION_FAILED") {
            return "Engine odmietol výsledok podpisu (výstupná validácia)."
        }
        if code("SIGNING_UNAVAILABLE") {
            // Keep the original error code available for diagnostics.
            return "Kartu sa nepodarilo otvoriť na podpis. Kliknite znova na Podpísať; ak sa chyba zopakuje, "
                + "vyberte kartu z čítačky a vložte ju späť. [SIGNING_UNAVAILABLE]"
        }
        return message
    }

    /// The Slovak name of the country `AutogramCLIEngine.fileFailureMessage` put in the
    /// message as `[country:XX]`, or the code itself when macOS does not know it.
    private static func trustedListCountry(in message: String) -> String? {
        guard let start = message.range(of: "[country:"),
              let end = message[start.upperBound...].firstIndex(of: "]") else { return nil }
        let code = String(message[start.upperBound..<end])
        guard code.count == 2 else { return nil }
        return Locale(identifier: "sk").localizedString(forRegionCode: code) ?? code
    }

    /// Mapovanie ostatných chýb bridge vrstvy (session proces, launcher).
    static func mapAny(_ error: Error) -> SigningError {
        if let failure = error as? SigningFailure {
            return map(failure)
        }
        if let sessionFailure = error as? MachineSessionProcessFailure {
            switch sessionFailure {
            case .launchFailed:
                return .signingFailed("Engine sa nepodarilo spustiť (AutogramCLI helper).")
            case .malformedOutput:
                return .signingFailed("Engine vrátil nečitateľnú odpoveď.")
            case .helperExited(let status):
                return .signingFailed("Engine proces sa ukončil (exit \(status)).")
            case .requestFailed(let code):
                return .signingFailed(localizedEngineMessage("The machine request could not be completed. [\(code)]"))
            case .resultUnknown:
                return .signatureOutcomeUnknown
            case .notDelivered:
                return .signingFailed("Spojenie sa prerušilo ešte pred odoslaním požiadavky podpisovému nástroju.")
            case .cancelled:
                return .signingFailed("Podpisovanie bolo zrušené.")
            }
        }
        if error is CancellationError {
            return .signingFailed("Podpisovanie bolo zrušené.")
        }
        return .signingFailed(error.localizedDescription)
    }

    /// Whether signing added a signature field with a visible area. A card signature
    /// with a qualified timestamp first adds a document timestamp, whose field has a
    /// zero `/Rect` and comes first in the file, so every signature field counts,
    /// each object by its newest revision, compared with the source.
    static func addsVisibleSignatureField(signed: Data, source: Data) -> Bool {
        let signedCount = max(visibleSignatureFieldCount(in: signed), visibleSignatureWidgetCount(in: signed))
        let sourceCount = max(visibleSignatureFieldCount(in: source), visibleSignatureWidgetCount(in: source))
        return signedCount > sourceCount
    }

    /// PDFKit's view of the same, which also reads fields kept in object streams.
    static func visibleSignatureWidgetCount(in pdf: Data) -> Int {
        guard let document = PDFDocument(data: pdf) else { return 0 }
        var count = 0
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            count += page.annotations.filter {
                $0.widgetFieldType == .signature && $0.bounds.width > 1 && $0.bounds.height > 1
            }.count
        }
        return count
    }

    static func visibleSignatureFieldCount(in pdf: Data) -> Int {
        // ISO Latin 1 maps every byte to one character, so offsets stay byte offsets.
        guard let first = pdf.range(of: Data("/FT".utf8)),
              let fieldType = try? NSRegularExpression(pattern: "/FT\\s*/Sig\\b"),
              let header = try? NSRegularExpression(pattern: "(\\d+)\\s+(\\d+)\\s+obj\\b"),
              let rect = try? NSRegularExpression(
                pattern: "/Rect\\s*\\[\\s*([-+0-9.]+)\\s+([-+0-9.]+)\\s+([-+0-9.]+)\\s+([-+0-9.]+)\\s*\\]")
        else { return 0 }
        // The first field is commonly appended after a large scan. Skip that prefix only
        // when a complete header is already present just before the first possible field.
        // At the left boundary a number could be cut in two, so keep the full input there.
        let lower = max(pdf.startIndex, first.lowerBound - 4096)
        var start = pdf.startIndex
        if lower > start,
           let prefix = String(data: pdf[lower..<first.lowerBound], encoding: .isoLatin1),
           let match = header.matches(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)).last,
           match.range.location > 0 {
            start = lower + match.range.location
        }
        guard let string = String(data: pdf[start...], encoding: .isoLatin1) else { return 0 }
        let text = string as NSString
        let firstOffset = first.lowerBound - start
        let fields = NSRange(location: firstOffset, length: text.length - firstOffset)
        var visibleByObject: [String: Bool] = [:]
        var lastHeader: NSTextCheckingResult?
        var scanned = 0
        for match in fieldType.matches(in: string, range: fields) {
            // An object declaration cannot straddle a /FT /Sig marker. Scan only the new prefix.
            let before = NSRange(location: scanned, length: match.range.location - scanned)
            lastHeader = header.matches(in: string, range: before).last ?? lastHeader
            scanned = NSMaxRange(match.range)
            guard let objectHeader = lastHeader else { continue }
            let objectStart = objectHeader.range.location
            let endRange = text.range(of: "endobj", range: NSRange(location: match.range.location,
                                                                   length: text.length - match.range.location))
            let objectEnd = endRange.location == NSNotFound ? text.length : endRange.location
            let body = NSRange(location: objectStart, length: objectEnd - objectStart)
            let key = text.substring(with: objectHeader.range(at: 1)) + " " + text.substring(with: objectHeader.range(at: 2))
            var visible = false
            if let found = rect.firstMatch(in: string, range: body) {
                let values = (1...4).compactMap { Double(text.substring(with: found.range(at: $0))) }
                if values.count == 4 {
                    visible = abs(values[2] - values[0]) > 1 && abs(values[3] - values[1]) > 1
                }
            }
            visibleByObject[key] = visible
        }
        return visibleByObject.values.filter { $0 }.count
    }

    static func makeWorkspace(fileManager: FileManager = .default) throws -> URL {
        let temporary = EnginePaths.canonical(URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
        let directory = temporary
            .appendingPathComponent("chevron7-engine", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func statusLog(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }
}

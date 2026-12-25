// SPDX-License-Identifier: EUPL-1.2
import Chevron7Kit
import Foundation
import Observation

/// Owns exactly one transfer. Only the store can confirm that a verified result was saved.
@MainActor @Observable
final class NearbySigningCoordinator: PhoneSigning {
    let method = MobileSigningMethod.chevron7
    private(set) var advice = "Skontrolujte výsledok na iPhone. Podpis neopakujte."
    let missedReceipt = false
    var isAvailable: Bool { NearbyVerification.isAvailable }
    var releasedDocument: Bool { session.releasedDocument }
    let session: NearbySession
    private(set) var started = false
    private(set) var cancelled = false
    private(set) var saved = false
    @ObservationIgnored private var continuation: CheckedContinuation<Data, Error>?

    @ObservationIgnored private var preparation: Task<Data?, Error>?
    @ObservationIgnored private let executable: URL
    @ObservationIgnored private let load: NearbyVerification.EvidenceSource

    init(session: NearbySession = NearbySession(), executable: URL = NearbyVerification.bundledHelper,
         load: @escaping NearbyVerification.EvidenceSource = NearbyVerification.revocationList) {
        self.session = session
        self.executable = executable
        self.load = load
    }

    /// Everything that can stop here must stop before the document leaves. Without the list the iPhone uses BOSA
    /// for a PDF. It stamps a container only with Sectigo, so that one stays here.
    func prepare(_ document: Data, container: Bool = false) async throws -> Data? {
        if container {
            if let refusal = await NearbyVerification.refusal(of: document, executable: executable) {
                throw PhoneSigningError(message: refusal.text)
            }
        } else { try await NearbyVerification.check(original: document, executable: executable) }
        let list = try await NearbyVerification.timeEvidence(executable: executable, load: load)
        guard list != nil || !container else {
            throw PhoneSigningError(message: "Údaje na kontrolu časovej pečiatky sa nepodarilo načítať. Dokument nebol odoslaný. Skontrolujte internet.")
        }
        session.readsSectigo = list != nil
        return list
    }

    func sign(name: String, pdf: Data) async throws -> SignedConversionResult {
        guard !started, !cancelled, session.phase == .idle else { throw CancellationError() }
        started = true
        let container = NearbySession.isContainer(name)
        let preparation = Task { try await prepare(pdf, container: container) }
        self.preparation = preparation
        let list = try await preparation.value
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        let bytes = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending in
                continuation = pending
                session.onFailure = { [weak self] reason in
                    self?.complete(.failure(PhoneSigningError(message: reason)))
                }
                session.onResult = { [weak self] result in
                    self?.complete(.success(result))
                }
                session.offer(name: name, pdf: pdf)
            }
        } onCancel: { Task { @MainActor in self.cancel() } }

        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        do {
            try await NearbyVerification.checkReturn(original: pdf, signed: bytes, list: list, container: container,
                                                     executable: executable, load: load)
        } catch NearbyVerification.Failure.evidence {
            // The message already says where the signed file is.
            advice = "Podpis neopakujte."
            throw NearbyVerification.Failure.evidence
        }
        try Task.checkCancellation()
        guard !cancelled, session.phase == .verifying else {
            throw SigningError.signingFailed("Počas kontroly sa spojenie prerušilo.")
        }
        // Receipt time only. The parsed signature tree supplies signing and timestamp times.
        return SignedConversionResult(pdfData: container ? pdf : bytes, asicData: container ? bytes : nil, signedAt: Date(),
                                      signatureLabel: "Podpis cez Chevron7 na iPhone", isLegallyBinding: true)
    }

    private func complete(_ result: Result<Data, Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }

    func didSave() {
        guard session.phase == .verifying else { return }
        saved = true
        session.acknowledgeSave()
    }

    func cancel() {
        guard !saved, !cancelled else { return }
        cancelled = true
        preparation?.cancel()
        complete(.failure(CancellationError()))
        session.cancel()
    }
}

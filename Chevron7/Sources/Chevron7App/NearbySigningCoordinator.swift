// SPDX-License-Identifier: EUPL-1.2
import Chevron7Kit
import Foundation
import Observation

/// Owns exactly one transfer. Only the store can confirm that a verified result was saved.
@MainActor @Observable
final class NearbySigningCoordinator: PhoneSigning {
    let method = MobileSigningMethod.chevron7
    let advice = "Skontrolujte výsledok na iPhone. Podpis neopakujte."
    let missedReceipt = false
    var isAvailable: Bool { NearbyVerification.isAvailable }
    var releasedDocument: Bool { session.releasedDocument }
    let session: NearbySession
    private(set) var started = false
    private(set) var cancelled = false
    private(set) var saved = false
    @ObservationIgnored private var continuation: CheckedContinuation<Data, Error>?

    init(session: NearbySession = NearbySession()) { self.session = session }

    func sign(name: String, pdf: Data) async throws -> SignedConversionResult {
        guard !started, !cancelled, session.phase == .idle else { throw CancellationError() }
        started = true
        try await NearbyVerification.check(original: pdf)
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
        try await NearbyVerification.check(original: pdf, signed: bytes)
        try Task.checkCancellation()
        guard !cancelled, session.phase == .verifying else {
            throw SigningError.signingFailed("Počas kontroly sa spojenie prerušilo.")
        }
        // Receipt time only. The parsed signature tree supplies signing and timestamp times.
        return SignedConversionResult(pdfData: bytes, asicData: nil, signedAt: Date(),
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
        complete(.failure(CancellationError()))
        session.cancel()
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Observation
import Chevron7Kit

/// The native nearby channel is independent of the two portal-backed QR flows.
public enum MobileSigningMethod: Sendable {
    /// The person's own iPhone nearby.
    case chevron7
    /// Another person's iPhone over the internet.
    case chevron7Client
    case autogramMobile
    case eidentita

    /// Chevron7 on an iPhone signs the reviewed bytes as they are and returns a PDF with a timestamp.
    var usesChevron7: Bool { self == .chevron7 || self == .chevron7Client }
}

/// A failure whose text already is a whole sentence for the person.
struct PhoneSigningError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// One request to Chevron7 on an iPhone. `SigningSessionStore` saves the verified result.
@MainActor
protocol PhoneSigning: AnyObject {
    var method: MobileSigningMethod { get }
    var isAvailable: Bool { get }
    var started: Bool { get }
    var cancelled: Bool { get }
    /// The document may have left this Mac, so nobody can rule out a signature any more.
    var releasedDocument: Bool { get }
    /// What to do when the request fails after the release.
    var advice: String { get }
    /// The file was saved after the connection had already ended.
    var missedReceipt: Bool { get }
    func sign(name: String, pdf: Data) async throws -> SignedConversionResult
    func didSave()
    func cancel()
}

/// Owns one mobile session at a time and the presentation flag of the QR sheet.
/// Credentials stay with the caller: the eIdentita client arrives built
/// (portal URL, user id, Keychain key), the coordinator only presents and runs.
@MainActor
@Observable
final class MobileSigningCoordinator {
    var isPresented = false
    private(set) var session: AVMSigningSession?
    var isEidentitaPresented = false
    private(set) var eidentitaSession: EidentitaSigningSession?

    private let clientFactory: @MainActor () -> AVMClient
    private let pollInterval: Duration
    private let timeout: Duration
    private let eidentitaPollInterval: Duration
    private let eidentitaTimeout: Duration

    init(clientFactory: @escaping @MainActor () -> AVMClient,
         pollInterval: Duration = .seconds(1),
         timeout: Duration = .seconds(900),
         eidentitaPollInterval: Duration = .seconds(10),
         eidentitaTimeout: Duration = .seconds(600)) {
        self.clientFactory = clientFactory
        self.pollInterval = pollInterval
        self.timeout = timeout
        self.eidentitaPollInterval = eidentitaPollInterval
        self.eidentitaTimeout = eidentitaTimeout
    }

    convenience init(settingsStore: AppSettingsStore) {
        self.init(clientFactory: { AVMClient(baseURL: settingsStore.settings.avmBaseURLValue) })
    }

    func sign(_ request: AVMUploadRequest) async throws -> AVMSignedDocument {
        if let session, session.isActive { session.cancel() }
        let session = AVMSigningSession(client: clientFactory(), pollInterval: pollInterval, timeout: timeout)
        self.session = session
        isPresented = true
        defer {
            isPresented = false
            self.session = nil
        }
        return try await session.run(request)
    }

    func cancel() {
        session?.cancel()
    }

    func signViaEidentita(_ request: AGPSigningRequest, client: AGPClient) async throws -> AGPSignedFile {
        if let eidentitaSession, eidentitaSession.isActive { eidentitaSession.cancel() }
        let session = EidentitaSigningSession(client: client,
                                             pollInterval: eidentitaPollInterval, timeout: eidentitaTimeout)
        self.eidentitaSession = session
        isEidentitaPresented = true
        defer {
            isEidentitaPresented = false
            self.eidentitaSession = nil
        }
        return try await session.run(request)
    }

    func cancelEidentita() {
        eidentitaSession?.cancel()
    }
}

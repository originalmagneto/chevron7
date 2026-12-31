// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation
import Observation

/// What the window shows of a transfer to the paired iPhone.
@MainActor
protocol PhoneTransfer: AnyObject {
    var phase: NearbySession.Phase { get }
    func cancel()
}

extension NearbySigningCoordinator: PhoneTransfer {
    var phase: NearbySession.Phase { session.phase }
}

/// The part of `NearbySession` that a page's request needs, so tests can stand in for the iPhone.
@MainActor
protocol PortalPhoneLink: AnyObject {
    var phase: NearbySession.Phase { get }
    var releasedDocument: Bool { get }
    var declined: Bool { get }
    var onResult: ((Data) -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }
    func offer(portal page: NearbyPortal, name: String, pdf: Data)
    func offer(portal page: NearbyPortal, request: Data)
    func acknowledgeSave()
    func cancel()
}

extension NearbySession: PortalPhoneLink {}

/// What goes to the iPhone. One PDF travels alone, because older versions of the iPhone app take nothing else.
enum PortalPhoneContent {
    case pdf(name: String, Data)
    /// The page's request with a form, a picture, a text or several documents, as JSON.
    case request(Data)
}

/// Sends a page's document to Chevron7 on the paired iPhone and returns the checked container.
/// One transfer per instance. Nothing here ever sends the document again.
@MainActor @Observable
final class PortalPhoneCoordinator: PhoneTransfer {
    let session: any PortalPhoneLink
    var phase: NearbySession.Phase { session.phase }
    private(set) var cancelled = false
    @ObservationIgnored private let executable: URL
    @ObservationIgnored private var started = false
    @ObservationIgnored private var continuation: CheckedContinuation<Data, Error>?
    @ObservationIgnored private var preparation: Task<Data, Error>?

    init(session: any PortalPhoneLink = NearbySession(), executable: URL = NearbyVerification.bundledHelper) {
        self.session = session
        self.executable = executable
    }

    /// The Mac has a paired iPhone and the helper that can check what comes back.
    static func isReady() -> Bool {
        guard NearbyVerification.isAvailable else { return false }
        let session = NearbySession()
        try? session.inspectPair()
        return session.paired
    }

    /// `otherWay` tells what to use when nothing was sent.
    func sign(host: String, _ content: PortalPhoneContent, otherWay: String = PortalPhoneCoordinator.otherWay) async throws -> Data {
        guard !started, !cancelled, session.phase == .idle else { throw CancellationError() }
        started = true
        let preparation = Task { [executable] in
            switch content {
            case .pdf(_, let pdf):
                try await NearbyVerification.checkPortal(pdf, executable: executable)
                return Data()
            case .request(let request):
                guard request.count <= NearbySession.maxRequest else { throw PhoneSigningError(message: Self.tooLarge + " " + otherWay) }
                return try await NearbyVerification.preparePortal(request: request, host: host, executable: executable)
            }
        }
        self.preparation = preparation
        let form = try await preparation.value
        guard !cancelled else { throw CancellationError() }
        do {
            let container = try await withCheckedThrowingContinuation { pending in
                continuation = pending
                session.onFailure = { [weak self] reason in self?.complete(.failure(PhoneSigningError(message: reason))) }
                session.onResult = { [weak self] result in self?.complete(.success(result)) }
                switch content {
                case .pdf(let name, let pdf): session.offer(portal: NearbyPortal(host: host), name: name, pdf: pdf)
                case .request(let request): session.offer(portal: NearbyPortal(host: host), request: request)
                }
            }
            guard !cancelled else { throw CancellationError() }
            switch content {
            case .pdf(let name, let pdf):
                try await NearbyVerification.checkPortalReturn(pdf, named: name, signed: container, executable: executable)
            case .request(let request):
                try await NearbyVerification.checkPortalReturn(request: request, host: host, form: form, signed: container, executable: executable)
            }
            guard !cancelled else { throw CancellationError() }
            return container
        } catch is CancellationError where mayBeSigned {
            throw PhoneSigningError(message: Self.uncertain)
        } catch let error as PhoneSigningError where mayBeSigned {
            throw PhoneSigningError(message: error.message + " " + Self.uncertain)
        } catch let error as PhoneSigningError where !session.releasedDocument {
            throw PhoneSigningError(message: error.message + " " + otherWay)
        }
    }

    /// The document left this Mac and the iPhone did not say that it stayed unsigned.
    private var mayBeSigned: Bool { session.releasedDocument && !session.declined }

    /// An older or absent iPhone must not be a dead end.
    static let otherWay = "Podpísať môžete aj kartou alebo cez Autogram v mobile, ktorý nájdete pod šípkou vedľa tlačidla."
    static let cardOnly = "Podpísať môžete aj kartou v čítačke."
    static let tooLarge = "Dokumenty sú na prenos do iPhonu príliš veľké."
    static let uncertain = "Dokument už mohol byť podpísaný. Skontrolujte na iPhone časť Z portálov a podpis neopakujte."

    /// The page has its answer, so the iPhone may say that the signature arrived.
    func delivered() { session.acknowledgeSave() }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        preparation?.cancel()
        complete(.failure(CancellationError()))
        session.cancel()
    }

    private func complete(_ result: Result<Data, Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}

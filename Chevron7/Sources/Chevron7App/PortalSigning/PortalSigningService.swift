// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Chevron7WebBridge
import Foundation

/// Signs an Autogram Portal request (`chevron7://sign?linkUrl=...`) in the Safari panel
/// and uploads the result to the portal.
///
/// The link is checked before anything is fetched, the job's document goes to the same
/// confirmation panel as a Safari request (nothing signs without the person), and the
/// signed file goes back only to the portal the link came from. A failed upload keeps
/// a copy of the signed file, so a signature is never lost; after a lost connection or
/// a server error it may be retried once.
///
/// One portal request at a time: a second link while one is being fetched, signed or
/// uploaded is refused before it is fetched. URLs carry the portal's session token, so
/// none of them is ever logged or put into a message.
@MainActor
final class PortalSigningService {
    enum Outcome: Equatable {
        case uploaded
        case refused(String)
        case failed(String)
        /// The person closed the panel: nothing was uploaded, and nothing needs saying.
        case cancelled
        /// `expired`: the portal refused the upload because the link's token expired
        /// (401, 403 or 404; it lasts 30 minutes from the JSON fetch), so a retry cannot help.
        case uploadFailed(message: String, keptAt: URL, expired: Bool = false)
    }

    static let busyMessage = "Chevron7 práve podpisuje inú žiadosť. Dokončite ju a otvorte odkaz znova."
    static let nothingToRetryMessage = "Nie je čo odoslať znova."
    static let unreadableResultMessage = "Podpísaný dokument sa nepodarilo prečítať, preto sa na portál neodoslal."
    static let copyNotKeptMessage = "Kópiu podpísaného dokumentu sa nepodarilo uložiť."

    /// A signed document lost to the connection or a server error, waiting for its one retry.
    private struct FailedUpload {
        let content: String
        let destination: URL
        let keptAt: URL
    }

    private let allowedHosts: () -> Set<String>
    private let isSigningBusy: () -> Bool
    private let fetch: (PortalSigningLink) async throws -> PortalSigningJob
    private let sign: (WebSignRequest) async throws -> WebSignResponse
    private let upload: (String, URL) async throws -> Void
    private let keepCopy: (Data, String) throws -> URL

    /// True from the moment a link is accepted until its outcome is known, and while
    /// a retry uploads.
    private(set) var isBusy = false
    private var failedUpload: FailedUpload?

    /// Whether `retryUpload()` has something to send.
    var canRetryUpload: Bool { failedUpload != nil && !isBusy }

    /// `isSigningBusy` reports whether the panel already holds a request (a Safari one,
    /// say), so a link is refused before anything is fetched.
    init(allowedHosts: @escaping () -> Set<String>,
         isSigningBusy: @escaping () -> Bool,
         fetch: @escaping (PortalSigningLink) async throws -> PortalSigningJob,
         sign: @escaping (WebSignRequest) async throws -> WebSignResponse,
         upload: @escaping (String, URL) async throws -> Void,
         keepCopy: @escaping (Data, String) throws -> URL) {
        self.allowedHosts = allowedHosts
        self.isSigningBusy = isSigningBusy
        self.fetch = fetch
        self.sign = sign
        self.upload = upload
        self.keepCopy = keepCopy
    }

    func open(_ url: URL) async -> Outcome {
        guard !isBusy, !isSigningBusy() else { return .refused(Self.busyMessage) }
        let link: PortalSigningLink
        do {
            link = try PortalSigningLink.parse(url, allowedHosts: allowedHosts())
        } catch {
            return .refused(Self.message(for: error))
        }

        // Set before the first suspension, so a second link arriving meanwhile is refused.
        isBusy = true
        defer { isBusy = false }
        // A new request ends the old one's retry: a later retry must never send an
        // older document.
        failedUpload = nil

        let job: PortalSigningJob
        do {
            job = try await fetch(link)
        } catch {
            return .failed(Self.message(for: error))
        }

        let request = Self.request(for: job)
        let response: WebSignResponse
        do {
            response = try await sign(request)
        } catch WebSigningCoordinator.Failure.cancelled {
            return .cancelled
        } catch {
            // Refused before the panel opened (busy, too large, unreadable): nothing is uploaded.
            return .failed(Self.message(for: error))
        }
        guard let signed = Data(base64Encoded: response.content) else {
            return .failed(Self.unreadableResultMessage)
        }

        do {
            try await upload(response.content, job.destinationURL)
            return .uploaded
        } catch {
            let message = Self.message(for: error)
            let keptAt: URL
            do {
                keptAt = try keepCopy(signed, Self.keptCopyName(for: request))
            } catch {
                return .failed(message + " " + Self.copyNotKeptMessage)
            }
            // Only a failure the portal cannot have acted on waits for a retry.
            failedUpload = Self.isRetryable(error)
                ? FailedUpload(content: response.content, destination: job.destinationURL, keptAt: keptAt)
                : nil
            return .uploadFailed(message: message, keptAt: keptAt, expired: Self.isExpiredToken(error))
        }
    }

    /// Sends the last retryable upload once more. Only one retry: whatever it returns,
    /// nothing is left to send afterwards, and the kept copy stays where it is.
    func retryUpload() async -> Outcome {
        guard !isBusy else { return .refused(Self.busyMessage) }
        guard let pendingUpload = failedUpload else { return .failed(Self.nothingToRetryMessage) }
        failedUpload = nil
        isBusy = true
        defer { isBusy = false }
        do {
            try await upload(pendingUpload.content, pendingUpload.destination)
            return .uploaded
        } catch {
            return .uploadFailed(message: Self.message(for: error), keptAt: pendingUpload.keptAt,
                                 expired: Self.isExpiredToken(error))
        }
    }

    /// A lost connection or a server error (5xx). Never a 4xx or 3xx refusal: the portal's
    /// upload does not refuse a session that is no longer pending, so a resend after one
    /// could turn a failed portal session into a signed one. Not a cancellation either.
    static func isRetryable(_ error: Error) -> Bool {
        switch error {
        case PortalSigningError.transport:
            return true
        case PortalSigningError.uploadRefused(let status, _):
            return (500..<600).contains(status)
        default:
            return false
        }
    }

    /// The portal answers 401, 403 or 404 once the link's session token has expired.
    static func isExpiredToken(_ error: Error) -> Bool {
        guard case PortalSigningError.uploadRefused(let status, _) = error else { return false }
        return [401, 403, 404].contains(status)
    }

    // MARK: - Mapping

    /// The panel request for a portal job: the same shape a Safari page sends, with the
    /// portal's host as the page host.
    static func request(for job: PortalSigningJob) -> WebSignRequest {
        let contentType = job.contentType.trimmingCharacters(in: .whitespacesAndNewlines)
        return WebSignRequest(requestID: UUID().uuidString,
                              filename: plainFilename(job.filename, contentType: contentType),
                              content: job.document.base64EncodedString(),
                              payloadMimeType: (contentType.isEmpty ? "application/pdf" : contentType) + ";base64",
                              signatureLevel: job.engineSignatureLevel,
                              container: job.format.uppercased() == "PADES" ? nil : job.container,
                              pageHost: job.host)
    }

    /// The last path component of the portal's file name, never a path; a name that
    /// reduces to nothing becomes "dokument".
    static func plainFilename(_ name: String, contentType: String) -> String {
        let unified = name.replacingOccurrences(of: "\\", with: "/")
        let last = (unified as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard last.isEmpty || last == "." || last == ".." || last == "/" else { return last }
        let isPDF = contentType.isEmpty || contentType.lowercased().hasPrefix("application/pdf")
        return isPDF ? "dokument.pdf" : "dokument"
    }

    /// The kept copy's name: the plain file name's stem with the extension of what was
    /// signed (`.asice` for a container), as the coordinator names its archive.
    static func keptCopyName(for request: WebSignRequest) -> String {
        let stem = (request.filename as NSString).deletingPathExtension
        return (stem.isEmpty ? "dokument" : stem) + "." + WebSigningCoordinator.archiveExtension(for: request)
    }

    /// Saves a signed document the portal did not take into `directory`, numbered
    /// instead of overwriting an earlier file.
    static func keepCopy(_ data: Data, named name: String, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = (name as NSString).deletingPathExtension + "_podpisane"
        let ext = (name as NSString).pathExtension
        for index in 1...999 {
            let url = directory.appendingPathComponent(index == 1 ? stem : "\(stem)-\(index)")
                .appendingPathExtension(ext)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}

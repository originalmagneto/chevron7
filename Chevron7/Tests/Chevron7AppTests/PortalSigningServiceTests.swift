// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7App
import Chevron7Kit
import Chevron7TestSupport
import Chevron7WebBridge

/// The portal request path with every edge faked: no network, no panel, no files.
@MainActor
final class PortalSigningServiceTests: XCTestCase {
    private static let host = "agp.slovensko.digital"
    private static let link = URL(string: "chevron7://sign?linkUrl="
        + "https%3A%2F%2Fagp.slovensko.digital%2Fcontracts%2F1%2Fchevron7.json%3Ftoken%3Dabc")!
    private static let destination = URL(string: "https://agp.slovensko.digital/contracts/1/upload?token=abc")!
    private static let document = Data("%PDF-1.7 unsigned".utf8)
    private static let signed = Data("%PDF-1.7 signed".utf8)
    private static let keptAt = URL(fileURLWithPath: "/tmp/kept/zmluva (podpísané).pdf")

    /// Everything the fakes saw, so a test can check what reached each edge.
    private final class Recorder {
        var fetched: [PortalSigningLink] = []
        var signed: [WebSignRequest] = []
        var uploads: [(content: String, destination: URL)] = []
        var kept: [(data: Data, filename: String)] = []
    }

    private var recorder = Recorder()
    private var panelBusy = false

    private func job(filename: String = "zmluva.pdf", format: String = "PAdES", level: String = "BASELINE_T",
                     container: String? = "ASiC_E") -> PortalSigningJob {
        PortalSigningJob(host: Self.host, sender: "Advokátska kancelária",
                         filename: filename, contentType: "application/pdf",
                         document: Self.document, destinationURL: Self.destination,
                         callbackURL: nil, format: format, level: level, container: container)
    }

    private func makeService(
        fetch: ((PortalSigningLink) async throws -> PortalSigningJob)? = nil,
        sign: ((WebSignRequest) async throws -> WebSignResponse)? = nil,
        upload: ((String, URL) async throws -> Void)? = nil,
        keepCopy: ((Data, String) throws -> URL)? = nil
    ) -> PortalSigningService {
        let recorder = recorder
        let defaultJob = job()
        return PortalSigningService(
            allowedHosts: { [Self.host] },
            isSigningBusy: { [unowned self] in panelBusy },
            fetch: { link in
                recorder.fetched.append(link)
                if let fetch { return try await fetch(link) }
                return defaultJob
            },
            sign: { request in
                recorder.signed.append(request)
                if let sign { return try await sign(request) }
                return WebSignResponse(requestID: request.requestID,
                                       content: Self.signed.base64EncodedString(),
                                       signedBy: "Ján Novák", issuedBy: "I.CA")
            },
            upload: { content, destination in
                recorder.uploads.append((content, destination))
                if let upload { try await upload(content, destination) }
            },
            keepCopy: { data, filename in
                recorder.kept.append((data, filename))
                if let keepCopy { return try keepCopy(data, filename) }
                return Self.keptAt
            })
    }

    // MARK: - Happy path

    func testSignsThePortalDocumentInThePanelAndUploadsTheResult() async throws {
        let service = makeService()

        let outcome = await service.open(Self.link)

        XCTAssertEqual(outcome, .uploaded)
        XCTAssertEqual(recorder.fetched.map(\.host), [Self.host])
        let request = try XCTUnwrap(recorder.signed.first)
        XCTAssertEqual(recorder.signed.count, 1)
        XCTAssertEqual(request.filename, "zmluva.pdf")
        XCTAssertEqual(request.content, Self.document.base64EncodedString())
        XCTAssertEqual(request.payloadMimeType, "application/pdf;base64")
        XCTAssertEqual(request.signatureLevel, "PAdES_BASELINE_T")
        XCTAssertNil(request.container, "a PAdES signature has no container")
        XCTAssertEqual(request.pageHost, Self.host)
        XCTAssertNil(request.eform)
        XCTAssertNil(request.attachments)
        XCTAssertFalse(request.requestID.isEmpty)
        XCTAssertEqual(recorder.uploads.count, 1)
        XCTAssertEqual(recorder.uploads.first?.content, Self.signed.base64EncodedString())
        XCTAssertEqual(recorder.uploads.first?.destination, Self.destination)
        XCTAssertTrue(recorder.kept.isEmpty, "nothing is kept when the portal accepts the upload")
        XCTAssertFalse(service.isBusy)
    }

    func testXAdESRequestCarriesThePortalsContainer() async throws {
        let xades = job(format: "XAdES", level: "BASELINE_B", container: "ASiC_E")
        let service = makeService(fetch: { _ in xades })

        _ = await service.open(Self.link)

        let request = try XCTUnwrap(recorder.signed.first)
        XCTAssertEqual(request.signatureLevel, "XAdES_BASELINE_B")
        XCTAssertEqual(request.container, "ASiC_E")
    }

    func testFilenameIsReducedToAPlainName() async throws {
        let cases: [(String, String)] = [
            ("../../Library/zmluva.pdf", "zmluva.pdf"),
            ("/etc/passwd", "passwd"),
            ("C:\\Users\\x\\zmluva.pdf", "zmluva.pdf"),
            ("", "dokument.pdf"),
            ("..", "dokument.pdf"),
            ("/", "dokument.pdf"),
        ]
        for (given, expected) in cases {
            recorder = Recorder()
            let named = job(filename: given)
            let service = makeService(fetch: { _ in named })
            _ = await service.open(Self.link)
            XCTAssertEqual(recorder.signed.first?.filename, expected, "for \(given)")
        }
    }

    // MARK: - Refusals and failures

    func testLinkFromAnotherHostIsRefusedWithoutFetching() async {
        let service = makeService()
        let foreign = URL(string: "chevron7://sign?linkUrl=https%3A%2F%2Fevil.example%2Fx.json")!

        let outcome = await service.open(foreign)

        XCTAssertEqual(outcome, .refused(PortalSigningLinkError.hostNotAllowed("evil.example").errorDescription!))
        XCTAssertTrue(recorder.fetched.isEmpty)
        XCTAssertTrue(recorder.signed.isEmpty)
        XCTAssertFalse(service.isBusy)
    }

    func testExpiredLinkFailsWithoutSigning() async {
        let service = makeService(fetch: { _ in throw PortalSigningError.linkExpired })

        let outcome = await service.open(Self.link)

        XCTAssertEqual(outcome, .failed("Odkaz na podpis už neplatí. Otvorte ho znova na portáli."))
        XCTAssertTrue(recorder.signed.isEmpty)
        XCTAssertTrue(recorder.uploads.isEmpty)
        XCTAssertFalse(service.isBusy)
    }

    func testCancelInThePanelIsTypedAndUploadsNothing() async {
        let service = makeService(sign: { _ in throw WebSigningCoordinator.Failure.cancelled })

        let outcome = await service.open(Self.link)

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(recorder.uploads.isEmpty)
        XCTAssertTrue(recorder.kept.isEmpty)
        XCTAssertFalse(service.canRetryUpload)
        XCTAssertFalse(service.isBusy)
    }

    /// A Safari request already open in the panel: the link is refused before the
    /// portal is asked for anything.
    func testLinkWhileTheSafariPanelIsOpenIsRefusedWithoutFetching() async {
        panelBusy = true
        let service = makeService()

        let outcome = await service.open(Self.link)

        XCTAssertEqual(outcome, .refused("Chevron7 práve podpisuje inú žiadosť. Dokončite ju a otvorte odkaz znova."))
        XCTAssertTrue(recorder.fetched.isEmpty)
        XCTAssertTrue(recorder.signed.isEmpty)
        XCTAssertFalse(service.isBusy)
    }

    /// A refused XAdES or container signature is kept as the ASiC-E it is, not under
    /// the portal's PDF name.
    func testFailedUploadOfAContainerKeepsItAsAsice() async {
        let xades = job(filename: "zmluva.pdf", format: "XAdES", level: "BASELINE_B", container: "ASiC_E")
        let service = makeService(fetch: { _ in xades },
                                  upload: { _, _ in throw PortalSigningError.transport("offline") })

        _ = await service.open(Self.link)

        XCTAssertEqual(recorder.kept.map(\.filename), ["zmluva.asice"])
    }

    // MARK: - Upload failure, kept copy and one retry

    func testFailedUploadKeepsACopyAndCanBeRetriedOnce() async {
        var uploadAttempts = 0
        let refusal = PortalSigningError.uploadRefused(503, nil)
        let service = makeService(upload: { _, _ in
            uploadAttempts += 1
            if uploadAttempts == 1 { throw refusal }
        })

        let outcome = await service.open(Self.link)

        XCTAssertEqual(outcome, .uploadFailed(message: refusal.errorDescription!, keptAt: Self.keptAt))
        XCTAssertEqual(recorder.kept.count, 1)
        XCTAssertEqual(recorder.kept.first?.data, Self.signed)
        XCTAssertEqual(recorder.kept.first?.filename, "zmluva.pdf", "a PAdES signature is kept as a PDF")
        XCTAssertTrue(service.canRetryUpload)

        let retried = await service.retryUpload()

        XCTAssertEqual(retried, .uploaded)
        XCTAssertEqual(recorder.uploads.count, 2)
        XCTAssertEqual(recorder.uploads.last?.content, Self.signed.base64EncodedString())
        XCTAssertEqual(recorder.uploads.last?.destination, Self.destination)
        XCTAssertEqual(recorder.kept.count, 1, "the retry does not keep a second copy")
        XCTAssertFalse(service.canRetryUpload)

        let again = await service.retryUpload()

        XCTAssertEqual(again, .failed("Nie je čo odoslať znova."))
        XCTAssertEqual(recorder.uploads.count, 2)
    }

    /// The spec allows one retry: a retry that fails again still points at the kept copy
    /// but offers no further attempt.
    func testFailedRetryPointsAtTheKeptCopyAndEndsTheRetry() async {
        let refusal = PortalSigningError.transport("offline")
        let service = makeService(upload: { _, _ in throw refusal })

        _ = await service.open(Self.link)
        let retried = await service.retryUpload()

        XCTAssertEqual(retried, .uploadFailed(message: refusal.errorDescription!, keptAt: Self.keptAt))
        XCTAssertEqual(recorder.kept.count, 1)
        XCTAssertFalse(service.canRetryUpload)
        let again = await service.retryUpload()
        XCTAssertEqual(again, .failed("Nie je čo odoslať znova."))
        XCTAssertEqual(recorder.uploads.count, 2)
    }

    func testRetryWithoutAFailedUploadHasNothingToSend() async {
        let service = makeService()

        let outcome = await service.retryUpload()

        XCTAssertEqual(outcome, .failed("Nie je čo odoslať znova."))
        XCTAssertTrue(recorder.uploads.isEmpty)
    }

    /// The copy of a refused upload never overwrites an earlier signed file.
    func testKeptCopiesAreNumberedInsteadOfOverwritten() throws {
        let folder = makeTemporaryDirectory("portal-copies").appendingPathComponent("vystup")

        let first = try PortalSigningService.keepCopy(Data("1".utf8), named: "zmluva.asice", in: folder)
        let second = try PortalSigningService.keepCopy(Data("2".utf8), named: "zmluva.asice", in: folder)

        XCTAssertEqual(first.lastPathComponent, "zmluva_podpisane.asice")
        XCTAssertEqual(second.lastPathComponent, "zmluva_podpisane-2.asice")
        XCTAssertEqual(try Data(contentsOf: first), Data("1".utf8))
    }

    /// A new request drops the old failed upload, so a later retry never sends an older
    /// document to an older destination.
    func testNewRequestDropsTheEarlierFailedUpload() async {
        var failUploads = true
        let service = makeService(upload: { _, _ in
            if failUploads { throw PortalSigningError.transport("offline") }
        })
        _ = await service.open(Self.link)
        XCTAssertTrue(service.canRetryUpload)

        failUploads = false
        let second = await service.open(Self.link)

        XCTAssertEqual(second, .uploaded)
        XCTAssertFalse(service.canRetryUpload)
        let retried = await service.retryUpload()
        XCTAssertEqual(retried, .failed("Nie je čo odoslať znova."))
    }

    func testCopyThatCannotBeKeptStillFailsVisibly() async {
        let refusal = PortalSigningError.uploadRefused(500, nil)
        let service = makeService(upload: { _, _ in throw refusal },
                                  keepCopy: { _, _ in throw CocoaError(.fileWriteUnknown) })

        let outcome = await service.open(Self.link)

        guard case .failed(let message) = outcome else { return XCTFail("expected a failure, got \(outcome)") }
        XCTAssertTrue(message.hasPrefix(refusal.errorDescription!), message)
        XCTAssertTrue(message.contains("Kópiu podpísaného dokumentu sa nepodarilo uložiť"), message)
        XCTAssertFalse(service.isBusy)
    }

    // MARK: - One request at a time

    func testSecondLinkWhileTheFirstIsInThePanelIsRefusedWithoutFetching() async throws {
        var resumeSigning: CheckedContinuation<WebSignResponse, Error>?
        let service = makeService(sign: { _ in
            try await withCheckedThrowingContinuation { resumeSigning = $0 }
        })

        let first = Task { await service.open(Self.link) }
        for _ in 0..<500 where resumeSigning == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let continuation = try XCTUnwrap(resumeSigning, "the first request never reached the panel")
        XCTAssertTrue(service.isBusy)

        let second = await service.open(Self.link)

        XCTAssertEqual(second, .refused("Chevron7 práve podpisuje inú žiadosť. Dokončite ju a otvorte odkaz znova."))
        XCTAssertEqual(recorder.fetched.count, 1, "the second link is never fetched")
        let retried = await service.retryUpload()
        XCTAssertEqual(retried, .refused("Chevron7 práve podpisuje inú žiadosť. Dokončite ju a otvorte odkaz znova."))

        continuation.resume(returning: WebSignResponse(requestID: "r", content: Self.signed.base64EncodedString(),
                                                       signedBy: "Ján Novák", issuedBy: "I.CA"))
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .uploaded)
        XCTAssertFalse(service.isBusy)
    }

    func testUnreadableSignedContentFailsWithoutUploading() async {
        let service = makeService(sign: { request in
            WebSignResponse(requestID: request.requestID, content: "not base64!", signedBy: "X", issuedBy: "")
        })

        let outcome = await service.open(Self.link)

        guard case .failed = outcome else { return XCTFail("expected a failure, got \(outcome)") }
        XCTAssertTrue(recorder.uploads.isEmpty)
    }
}

// MARK: - Expired token on upload

extension PortalSigningServiceTests {
    /// The portal's token lasts 30 minutes from the JSON fetch: a 401, 403 or 404 on the
    /// upload means the link expired, so the copy is kept and nothing is left to retry.
    func testUploadRefusedForAnExpiredTokenIsMarkedExpiredWithoutRetry() async {
        for status in [401, 403, 404] {
            recorder = Recorder()
            let refusal = PortalSigningError.uploadRefused(status, nil)
            let service = makeService(upload: { _, _ in throw refusal })

            let outcome = await service.open(Self.link)

            XCTAssertEqual(outcome, .uploadFailed(message: refusal.errorDescription!, keptAt: Self.keptAt, expired: true),
                           "status \(status)")
            XCTAssertEqual(recorder.kept.count, 1, "status \(status): the signed copy is still kept")
            XCTAssertFalse(service.canRetryUpload, "status \(status): an expired token cannot be retried")
        }
    }

    /// Only a lost connection or a server error can be retried: the portal's upload does
    /// not refuse a session that is no longer pending, so resending after a 4xx or 3xx
    /// could turn a failed portal session into a signed one.
    func testOnlyALostConnectionOrAServerErrorCanBeRetried() async {
        let retryable = [PortalSigningError.transport("offline"), .uploadRefused(500, nil), .uploadRefused(503, nil)]
        let final = [PortalSigningError.uploadRefused(422, "x"), .uploadRefused(400, nil), .uploadRefused(302, nil),
                     .uploadRefused(409, nil), .uploadRefused(413, nil)]
        for (error, canRetry) in retryable.map({ ($0, true) }) + final.map({ ($0, false) }) {
            recorder = Recorder()
            let service = makeService(upload: { _, _ in throw error })

            let outcome = await service.open(Self.link)

            XCTAssertEqual(outcome, .uploadFailed(message: error.errorDescription!, keptAt: Self.keptAt, expired: false),
                           "\(error)")
            XCTAssertEqual(recorder.kept.count, 1, "\(error): the signed copy is kept")
            XCTAssertEqual(service.canRetryUpload, canRetry, "\(error)")
        }
    }

    func testCancelledUploadIsNotRetryable() async {
        let service = makeService(upload: { _, _ in throw CancellationError() })

        let outcome = await service.open(Self.link)

        guard case .uploadFailed = outcome else { return XCTFail("expected an upload failure, got \(outcome)") }
        XCTAssertFalse(service.canRetryUpload)
    }

    /// One retry only: a transport error, then a server error on the retry, leaves nothing
    /// to send.
    func testRetryFailingAgainWithAServerErrorLeavesNothingToRetry() async {
        var attempts = 0
        let service = makeService(upload: { _, _ in
            attempts += 1
            throw attempts == 1 ? PortalSigningError.transport("offline") : PortalSigningError.uploadRefused(502, nil)
        })

        _ = await service.open(Self.link)
        XCTAssertTrue(service.canRetryUpload)
        let retried = await service.retryUpload()

        XCTAssertEqual(retried, .uploadFailed(message: PortalSigningError.uploadRefused(502, nil).errorDescription!,
                                              keptAt: Self.keptAt))
        XCTAssertFalse(service.canRetryUpload)
        let again = await service.retryUpload()
        XCTAssertEqual(again, .failed("Nie je čo odoslať znova."))
        XCTAssertEqual(attempts, 2)
    }

    func testRetryRefusedForAnExpiredTokenIsMarkedExpired() async {
        var attempts = 0
        let service = makeService(upload: { _, _ in
            attempts += 1
            throw attempts == 1 ? PortalSigningError.transport("offline") : PortalSigningError.uploadRefused(401, nil)
        })

        _ = await service.open(Self.link)
        let retried = await service.retryUpload()

        XCTAssertEqual(retried, .uploadFailed(message: PortalSigningError.uploadRefused(401, nil).errorDescription!,
                                              keptAt: Self.keptAt, expired: true))
    }
}

// MARK: - Routing opened URLs

/// What `AppDelegate.application(_:open:)` does with each URL macOS hands it.
@MainActor
final class PortalSigningRoutingTests: XCTestCase {
    private let portalLink = URL(string: "chevron7://sign?linkUrl=https%3A%2F%2Fagp.slovensko.digital%2Fx.json")!

    func testPortalLinksGoToPortalSigningAndFilesKeepTheirPath() {
        let routes = OpenedURLRoute.route([
            portalLink,
            URL(fileURLWithPath: "/a.pdf"),
            URL(string: "chevron7://ezzk/callback?code=1")!,
            URL(fileURLWithPath: "/b.txt"),
            URL(fileURLWithPath: "/c.asice"),
        ])

        XCTAssertEqual(routes, [
            .portalSigning(portalLink),
            .documents([URL(fileURLWithPath: "/a.pdf"), URL(fileURLWithPath: "/c.asice")]),
        ])
    }

    func testOnlyDocumentsAreRoutedAsToday() {
        let files = [URL(fileURLWithPath: "/a.PDF"), URL(fileURLWithPath: "/b.sce")]

        XCTAssertEqual(OpenedURLRoute.route(files), [.documents(files)])
    }

    func testNothingRoutableGivesNoRoute() {
        XCTAssertEqual(OpenedURLRoute.route([URL(fileURLWithPath: "/b.txt"),
                                             URL(string: "chevron7://ezzk/callback")!]), [])
        XCTAssertEqual(OpenedURLRoute.route([]), [])
    }

    /// A `chevron7://` URL is never a document, whatever its path ends with.
    func testUnknownChevron7HostIsDroppedEvenWithADocumentExtension() {
        XCTAssertEqual(OpenedURLRoute.route([URL(string: "chevron7://ezzk/a.pdf")!]), [])
    }

    func testEachPortalLinkIsItsOwnRoute() {
        let second = URL(string: "CHEVRON7://SIGN?linkUrl=https%3A%2F%2Fagp.slovensko.digital%2Fy.json")!

        XCTAssertEqual(OpenedURLRoute.route([portalLink, second]), [.portalSigning(portalLink), .portalSigning(second)])
    }
}

// MARK: - Outcome alerts

@MainActor
final class PortalSigningAlertTests: XCTestCase {
    private let keptAt = URL(fileURLWithPath: "/Users/x/Output/zmluva (podpísané).pdf")

    func testUploadedIsAShortConfirmation() throws {
        let alert = try XCTUnwrap(PortalSigningAlert.make(for: .uploaded, canRetry: false))

        XCTAssertEqual(alert.style, .informational)
        XCTAssertEqual(alert.title, "Podpísané a odoslané na portál.")
        XCTAssertNil(alert.detail)
        XCTAssertEqual(alert.buttons, [.init(title: "OK", action: .dismiss)])
    }

    func testRefusedAndFailedShowTheirMessage() throws {
        for outcome in [PortalSigningService.Outcome.refused("Odkaz z x neotvorí."), .failed("Portál je nedostupný.")] {
            let alert = try XCTUnwrap(PortalSigningAlert.make(for: outcome, canRetry: true))
            XCTAssertEqual(alert.style, .warning)
            XCTAssertEqual(alert.buttons, [.init(title: "OK", action: .dismiss)])
            switch outcome {
            case .refused(let message), .failed(let message): XCTAssertEqual(alert.title, message)
            default: XCTFail("unexpected outcome")
            }
        }
    }

    /// A cancel in the panel stays silent, as on the Safari path: the person closed it.
    func testCancelInThePanelShowsNoAlert() {
        XCTAssertNil(PortalSigningAlert.make(for: .cancelled, canRetry: false))
    }

    func testFailedUploadOffersRetryWhileItIsPossible() throws {
        let alert = try XCTUnwrap(PortalSigningAlert.make(
            for: .uploadFailed(message: "Portál podpísaný dokument neprijal.", keptAt: keptAt), canRetry: true))

        XCTAssertEqual(alert.style, .warning)
        XCTAssertEqual(alert.title, "Portál podpísaný dokument neprijal.")
        XCTAssertEqual(alert.detail, "Podpísaný dokument je uložený v \(keptAt.path).")
        XCTAssertEqual(alert.buttons, [
            .init(title: "Skúsiť znova", action: .retry),
            .init(title: "Zobraziť vo Finderi", action: .showInFinder(keptAt)),
            .init(title: "Zavrieť", action: .dismiss),
        ])
    }

    func testFailedUploadWithoutRetryOnlyPointsAtTheCopy() throws {
        let alert = try XCTUnwrap(PortalSigningAlert.make(
            for: .uploadFailed(message: "Portál je nedostupný (offline).", keptAt: keptAt), canRetry: false))

        XCTAssertEqual(alert.buttons, [
            .init(title: "Zobraziť vo Finderi", action: .showInFinder(keptAt)),
            .init(title: "Zavrieť", action: .dismiss),
        ])
    }

    func testExpiredUploadNeverOffersRetry() throws {
        let alert = try XCTUnwrap(PortalSigningAlert.make(
            for: .uploadFailed(message: "Portál podpísaný dokument neprijal.", keptAt: keptAt, expired: true),
            canRetry: true))

        XCTAssertEqual(alert.style, .warning)
        XCTAssertEqual(alert.title, "Odkaz na podpis medzičasom vypršal.")
        XCTAssertEqual(alert.detail,
                       "Podpísaný dokument je uložený v \(keptAt.path). Otvorte žiadosť na portáli znova.")
        XCTAssertEqual(alert.buttons, [
            .init(title: "Zobraziť vo Finderi", action: .showInFinder(keptAt)),
            .init(title: "OK", action: .dismiss),
        ])
    }

    /// Error texts name hosts at most: no alert carries a URL with the portal's token.
    func testNoAlertCarriesAPortalURL() throws {
        let outcomes: [PortalSigningService.Outcome] = [
            .uploaded, .refused("a"), .failed("b"),
            .uploadFailed(message: "c", keptAt: keptAt), .uploadFailed(message: "d", keptAt: keptAt, expired: true),
        ]
        for outcome in outcomes {
            let alert = try XCTUnwrap(PortalSigningAlert.make(for: outcome, canRetry: true))
            let text = alert.title + (alert.detail ?? "") + alert.buttons.map(\.title).joined()
            XCTAssertFalse(text.contains("https://"), text)
        }
    }
}

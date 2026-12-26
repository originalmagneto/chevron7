// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit

/// The reader poll and signing reuse the engine's driver probe while the readers stay as
/// they were, instead of starting a Java helper every few seconds.
final class DriverProbeReuseTests: XCTestCase {
    private let eid = SigningDriver(id: "eid", displayName: "Občiansky preukaz", tokenPresent: true)
    private let eidWithoutCard = SigningDriver(id: "eid", displayName: "Občiansky preukaz", tokenPresent: false)
    private let eidCard = CardReaderSnapshot(slots: [
        .init(name: "ACS ACR39U", state: .validCard, atr: "3bfe9600")])
    private let icaCard = CardReaderSnapshot(slots: [
        .init(name: "ACS ACR39U", state: .validCard, atr: "3bd5180081")])
    private let emptyReader = CardReaderSnapshot(slots: [.init(name: "ACS ACR39U", state: .empty)])

    private func probe(_ drivers: [SigningDriver], _ readers: CardReaderSnapshot?, at: TimeInterval = 0) -> EngineBridgeSigningProvider.DriverProbe {
        .init(drivers: drivers, readers: readers, at: Date(timeIntervalSinceReferenceDate: at))
    }

    private func reuses(_ probe: EngineBridgeSigningProvider.DriverProbe, _ readers: CardReaderSnapshot?,
                        after seconds: TimeInterval, shortReuse: TimeInterval = 2.5) -> Bool {
        EngineBridgeSigningProvider.reusesDriverProbe(probe, readers: readers, shortReuse: shortReuse,
                                                      now: Date(timeIntervalSinceReferenceDate: seconds))
    }

    // MARK: - The rule

    func testAYoungProbeIsInvalidatedWhenTheReadersChange() {
        XCTAssertFalse(reuses(probe([eid], eidCard), nil, after: 1))
        XCTAssertFalse(reuses(probe([eid], eidCard), emptyReader, after: 1))
        XCTAssertTrue(reuses(probe([eid], nil), nil, after: 1))
    }

    func testSigningNeverReusesOnAgeAlone() {
        XCTAssertFalse(reuses(probe([eid], nil), nil, after: 1, shortReuse: 0))
    }

    func testACardTheDriverReadsIsReusedWhileTheReaderStaysAsItWas() {
        XCTAssertTrue(reuses(probe([eid], eidCard), eidCard, after: 59))
    }

    func testAnEmptyReaderWithNoTokenIsReusedToo() {
        XCTAssertTrue(reuses(probe([eidWithoutCard], emptyReader), emptyReader, after: 30))
    }

    func testAnyReaderChangeAsksTheEngineAgain() {
        XCTAssertFalse(reuses(probe([eid], eidCard), icaCard, after: 5))
        XCTAssertFalse(reuses(probe([eid], eidCard), emptyReader, after: 5))
        XCTAssertFalse(reuses(probe([eidWithoutCard], emptyReader), eidCard, after: 5))
    }

    /// The eID client can take a moment to see a card the reader already reports.
    func testACardNoDriverReadsYetIsAskedAboutAgain() {
        XCTAssertFalse(reuses(probe([eidWithoutCard], eidCard), eidCard, after: 5))
    }

    /// A token with no reader behind it (a custom PKCS#11 driver) keeps the short reuse.
    func testATokenWithoutACardInAReaderIsAskedAboutAgain() {
        XCTAssertFalse(reuses(probe([eid], emptyReader), emptyReader, after: 5))
    }

    func testAnUnusableDriverDoesNotCountAsReadingTheCard() {
        let intelOnly = SigningDriver(id: "eid", displayName: "eID", tokenPresent: true,
                                      unavailableReason: "Ovládač nebeží na tomto Macu.")
        XCTAssertFalse(reuses(probe([intelOnly], eidCard), eidCard, after: 5))
    }

    func testWithoutAReaderSnapshotOnlyTheShortReuseApplies() {
        XCTAssertFalse(reuses(probe([eid], nil), nil, after: 5))
    }

    func testAProbeIsNotReusedForAMinuteOrLonger() {
        XCTAssertFalse(reuses(probe([eid], eidCard), eidCard, after: 60))
    }

    func testAClockThatWentBackAsksAgain() {
        XCTAssertFalse(reuses(probe([eid], eidCard, at: 100), eidCard, after: 50))
    }

    // MARK: - The provider

    func testEIDInsertionDoesNotOfferSecureStoreWhileTheClientStarts() async throws {
        let atr = try XCTUnwrap(CardDriver.slovakEIDATRs.first).map { String(format: "%02x", $0) }.joined()
        let inserted = CardReaderSnapshot.Slot(name: "Reader", state: .validCard, atr: atr)
        let readers = Readers(icaCard)
        let ica = SigningDriver(id: "secure_store", displayName: "I.CA", tokenPresent: true)
        let engine = CountingDriversEngine(drivers: [ica, eidWithoutCard])
        let clock = TestClock()
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { readers.value }, now: clock.now)
        let before = await provider.availableIdentities()
        XCTAssertEqual(before.first?.requiresPIN, true)
        readers.value = CardReaderSnapshot(slots: [inserted])
        let waiting = await provider.availableIdentities()
        XCTAssertTrue(waiting.isEmpty)
        engine.setDrivers([ica, eid])
        clock.advance(by: 3)
        let ready = await provider.availableIdentities()
        XCTAssertEqual(ready.first?.usesProtectedAuthenticationPath, true)
        XCTAssertFalse(CardReaderSnapshot(slots: [inserted] + icaCard.slots).hasOnlySlovakEIDs)
        XCTAssertFalse(emptyReader.hasOnlySlovakEIDs)
    }

    func testThePollStartsOneHelperWhileTheCardStaysIn() async {
        let engine = CountingDriversEngine(drivers: [eid])
        let clock = TestClock()
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { [eidCard] in eidCard },
                                                   now: clock.now)
        for _ in 0..<10 {
            _ = await provider.availableIdentities()
            clock.advance(by: 4)
        }
        XCTAssertEqual(engine.driverProbes, 1)
    }

    func testThePollAsksAgainWhenTheReaderChanges() async {
        let engine = CountingDriversEngine(drivers: [eid])
        let clock = TestClock()
        let readers = Readers(eidCard)
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { readers.value },
                                                   now: clock.now)
        _ = await provider.availableIdentities()
        clock.advance(by: 4)
        readers.value = icaCard
        _ = await provider.availableIdentities()
        XCTAssertEqual(engine.driverProbes, 2)
    }

    func testThePollKeepsAskingWithoutTheSlotManager() async {
        let engine = CountingDriversEngine(drivers: [eid])
        let clock = TestClock()
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { nil }, now: clock.now)
        for _ in 0..<3 {
            _ = await provider.availableIdentities()
            clock.advance(by: 4)
        }
        XCTAssertEqual(engine.driverProbes, 3)
    }

    func testStopDuringReaderDiscoveryAllowsOnlyFreshSignatures() async throws {
        for eform in [nil, EFormSigningAttributes()] {
            let engine = CountingDriversEngine(drivers: [eid])
            let entered = expectation(description: "Waiting for a reader snapshot")
            let readers = Readers(eidCard)
            let (release, resume) = AsyncStream<Void>.makeStream()
            defer { resume.finish() }
            let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: {
                if readers.value != nil {
                    entered.fulfill()
                    for await _ in release { break }
                }
                return nil
            })
            let request = SigningRequest(pdfData: Data("<form/>".utf8), identityID: "engine:eid",
                                         includeTimestamp: false, eform: eform, filename: "form.xml")
            let stale = Task { try await provider.sign(request) }
            await fulfillment(of: [entered], timeout: 3)
            // The caller can stop the provider without cancelling the original task.
            await provider.cancelSigning()
            readers.value = nil
            _ = try await provider.sign(request)
            resume.finish()
            do {
                _ = try await stale.value
                XCTFail("The stopped request reached the signing engine")
            } catch let error as SigningError {
                XCTAssertEqual(error, .signingFailed("Podpisovanie bolo zrušené."))
            }
            XCTAssertEqual(engine.driverProbes, 1)
            XCTAssertEqual(engine.signatureCount, 1)
        }
    }

    func testSigningReusesThePollsProbe() async throws {
        let engine = CountingDriversEngine(drivers: [eid])
        let clock = TestClock()
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { [eidCard] in eidCard },
                                                   now: clock.now)
        _ = await provider.availableIdentities()
        clock.advance(by: 20)

        _ = try await provider.sign(Self.signingRequest())

        XCTAssertEqual(engine.driverProbes, 1)
        XCTAssertEqual(engine.signedDriverID, "eid")
    }

    /// A cached "no card" never fails a signature: the engine is asked once more.
    func testSigningAsksAgainWhenTheReusedProbeFoundNoCard() async throws {
        let engine = CountingDriversEngine(drivers: [eidWithoutCard])
        let clock = TestClock()
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { [emptyReader] in emptyReader },
                                                   now: clock.now)
        _ = await provider.availableIdentities()
        engine.setDrivers([eid])
        clock.advance(by: 10)

        _ = try await provider.sign(Self.signingRequest())

        XCTAssertEqual(engine.driverProbes, 2)
        XCTAssertEqual(engine.signedDriverID, "eid")
    }

    /// Reading the certificate after the person enters a PIN asks again too.
    func testReadingCertificatesAsksAgainWhenTheReusedProbeFoundNoCard() async {
        let engine = CountingDriversEngine(drivers: [eidWithoutCard])
        let clock = TestClock()
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { [emptyReader] in emptyReader },
                                                   now: clock.now)
        _ = await provider.availableIdentities()
        engine.setDrivers([eid])
        clock.advance(by: 10)

        _ = await provider.resolveIdentities(pin: "")

        XCTAssertEqual(engine.driverProbes, 2)
        XCTAssertNotEqual(provider.lastResolveError, "Karta nie je dostupná: vložte ju do čítačky.")
    }

    func testACardChangeDuringAProbeKeepsItsResultOutOfTheCache() async {
        let engine = CountingDriversEngine(drivers: [eid])
        let clock = TestClock()
        let provider = EngineBridgeSigningProvider(engine: engine, readerSnapshot: { [eidCard] in eidCard },
                                                   now: clock.now)
        engine.duringProbe = { provider.cardDidChange() }
        _ = await provider.availableIdentities()
        engine.duringProbe = nil
        clock.advance(by: 4)
        _ = await provider.availableIdentities()
        XCTAssertEqual(engine.driverProbes, 2)
    }

    private static func signingRequest() -> SigningRequest {
        SigningRequest(pdfData: TestPDFBuilder.singlePageWhitePDF(), identityID: "engine:eid",
                       includeTimestamp: false, filename: "zmluva.pdf")
    }
}

final class SigningTimelineTests: XCTestCase {
    func testEachStepRunsFromThePreviousMark() {
        let readings: [Duration] = [.seconds(10), .milliseconds(10_004), .milliseconds(11_134), .milliseconds(14_344)]
        var index = 0
        var timeline = SigningTimeline(elapsed: {
            defer { index += 1 }
            return readings[index]
        })
        timeline.mark("drivers (reused)")
        timeline.mark("certificates")
        timeline.mark("engine")

        XCTAssertEqual(timeline.steps.map(\.name), ["drivers (reused)", "certificates", "engine"])
        XCTAssertEqual(timeline.summary,
                       "drivers (reused) 4 ms, certificates 1130 ms, engine 3210 ms, total 4.34 s")
    }

    func testNoStepsStillGiveATotal() {
        XCTAssertEqual(SigningTimeline(elapsed: { .zero }).summary, "total 0.00 s")
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSinceReferenceDate: 1_000)

    var now: @Sendable () -> Date { { [self] in lock.withLock { current } } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current += seconds }
    }
}

private final class Readers: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: CardReaderSnapshot?

    init(_ snapshot: CardReaderSnapshot?) { self.snapshot = snapshot }

    var value: CardReaderSnapshot? {
        get { lock.withLock { snapshot } }
        set { lock.withLock { snapshot = newValue } }
    }
}

/// Counts driver probes and signs without a helper process.
private final class CountingDriversEngine: SigningEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var currentDrivers: [SigningDriver]
    private var probeCount = 0
    private var signedDriver: String?
    private var signatures = 0
    var duringProbe: (() -> Void)?

    init(drivers: [SigningDriver]) { currentDrivers = drivers }

    var driverProbes: Int { lock.withLock { probeCount } }
    var signatureCount: Int { lock.withLock { signatures } }
    var signedDriverID: String? { lock.withLock { signedDriver } }
    func setDrivers(_ drivers: [SigningDriver]) { lock.withLock { currentDrivers = drivers } }

    func capabilities() async throws -> EngineCapabilities {
        EngineCapabilities(protocolVersion: 1, supportsQualifiedTimestamp: true)
    }

    func drivers() async throws -> [SigningDriver] {
        duringProbe?()
        return lock.withLock {
            probeCount += 1
            return currentDrivers
        }
    }

    func certificates(driverID: String, pin: Secret?) async throws -> [SigningCertificate] { [] }

    func certificateDiscovery(driverID: String, pin: Secret?) async throws -> CertificateDiscovery {
        CertificateDiscovery(token: SigningToken(tokenKey: "fake", providerName: "Fake"), certificates: [])
    }

    func inspect(files: [PDFItemDescriptor]) async throws -> [PDFInspection] { [] }

    func sign(request: EngineSigningRequest) -> AsyncThrowingStream<SigningEvent, Error> {
        lock.withLock {
            signatures += 1
            signedDriver = request.driverID
        }
        return AsyncThrowingStream { continuation in
            let outputURL = (request.files.first?.sourceURL.deletingLastPathComponent() ?? FileManager.default.temporaryDirectory)
                .appendingPathComponent("counting-engine-\(UUID().uuidString).asice")
            try? Data("signed".utf8).write(to: outputURL)
            continuation.yield(.completed(request.files.first?.id ?? "document", outputURL: outputURL))
            continuation.finish()
        }
    }

    func cancel() async {}
}

// SPDX-License-Identifier: EUPL-1.2
import XCTest
@testable import Chevron7Kit

/// Invented listings only, no files.
final class DocumentArrivalsTests: XCTestCase {
    private typealias Item = DocumentLibrary.Item
    private let grant = Data("folder".utf8)
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var arrivals = DocumentArrivals()

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    /// The size follows from the name, so two documents never look alike by accident.
    private func item(_ name: String, _ seconds: TimeInterval = 0, size: Int? = nil, signed: Bool? = false) -> Item {
        Item(name: name, url: URL(fileURLWithPath: "/folder/\(name)"), modified: at(seconds),
             size: size ?? name.utf8.reduce(7) { ($0 &* 31 &+ Int($1)) % 100_003 }, isLocal: true, isSigned: signed)
    }

    private func cloud(_ name: String, _ seconds: TimeInterval = 0) -> Item {
        Item(name: name, url: URL(fileURLWithPath: "/folder/\(name)"), modified: at(seconds), size: 180, isLocal: false, isSigned: nil)
    }

    private func take(_ items: [Item], at seconds: TimeInterval, own: [String] = [], visiting: Bool = false) {
        arrivals.take(items, from: grant, own: own, visiting: visiting, now: at(seconds))
    }

    /// In the background and with nothing else going on.
    private func announced(at seconds: TimeInterval) -> Int? {
        arrivals.announcement(isActive: false, isBusy: false, now: at(seconds))
    }

    /// The app ends and starts again with what it stored.
    private func relaunch() { arrivals = DocumentArrivals(stored: arrivals.stored) }

    // MARK: What is new

    func testConnectingAFullFolderIsSilent() {
        take((1...50).map { item("\($0).pdf", 10) } + [cloud("v iCloude.pdf", 10)], at: 0)
        XCTAssertEqual(arrivals.count, 0)
        take((1...50).map { item("\($0).pdf", 10) } + [item("v iCloude.pdf", 10)], at: 30)
        XCTAssertEqual(arrivals.count, 0, "an older document that only finished downloading")
        XCTAssertNil(announced(at: 500))
    }

    func testCountsAndMarksAnUnsignedDocumentFromElsewhere() {
        take([item("a.pdf")], at: 0)
        take([item("a.pdf"), item("b.pdf", 20)], at: 30)
        XCTAssertEqual(arrivals.count, 1)
        XCTAssertTrue(arrivals.isNew(item("b.pdf", 20)))
        XCTAssertFalse(arrivals.isNew(item("a.pdf")))
        take([item("a.pdf"), item("b.pdf", 20)], at: 60)
        XCTAssertEqual(arrivals.count, 1)
    }

    func testSignedAndUnknownFilesNeverCount() {
        take([], at: 0)
        take([item("podpis.pdf", signed: true), item("kontajner.asice", signed: nil)], at: 30)
        XCTAssertEqual(arrivals.count, 0)
        XCTAssertFalse(arrivals.isNew(item("podpis.pdf", signed: true)))
        XCTAssertNil(announced(at: 500))
    }

    func testADeletedDocumentLeavesTheCount() {
        take([], at: 0)
        take([item("a.pdf"), item("b.pdf")], at: 30)
        take([item("a.pdf")], at: 60)
        XCTAssertEqual(arrivals.count, 1)
        take([], at: 90)
        XCTAssertEqual(arrivals.count, 0)
        XCTAssertNil(announced(at: 500))
    }

    func testADocumentThatGetsASignatureLeavesTheCount() {
        take([], at: 0)
        take([item("a.pdf")], at: 30)
        take([item("a.pdf", 40, size: 9, signed: true)], at: 60)
        XCTAssertEqual(arrivals.count, 0)
    }

    func testAKnownDocumentStaysKnownWhenRenamedAndReplaced() {
        take([item("a.pdf")], at: 0)
        take([item("b.pdf", size: item("a.pdf").size)], at: 30)
        XCTAssertEqual(arrivals.count, 0, "renamed")
        take([item("b.pdf", 40, size: 9)], at: 60)
        XCTAssertEqual(arrivals.count, 0, "replaced")
        take([item("c.pdf", 40, size: 9)], at: 90)
        XCTAssertEqual(arrivals.count, 0, "renamed after it was replaced")
    }

    func testAnotherFolderStartsAnew() {
        take([], at: 0)
        take([item("a.pdf", 20)], at: 30)
        XCTAssertEqual(arrivals.count, 1)
        arrivals.take([item("a.pdf", 20), item("b.pdf", 20)], from: Data("other".utf8), now: at(60))
        XCTAssertEqual(arrivals.count, 0)
        XCTAssertFalse(arrivals.isNew(item("b.pdf", 20)))
        XCTAssertNil(announced(at: 500))
    }

    // MARK: Files that are only in iCloud

    func testADocumentThatArrivesThroughICloudCountsOnceItIsHere() {
        take([], at: 0)
        take([cloud("sken.pdf", 20)], at: 30)
        XCTAssertEqual(arrivals.count, 0, "nobody knows yet whether it has a signature")
        take([item("sken.pdf", 20)], at: 60)
        XCTAssertEqual(arrivals.count, 1)
        XCTAssertEqual(announced(at: 100), 1)
    }

    func testASignedDocumentFromICloudNeverCounts() {
        take([], at: 0)
        take([cloud("sken.pdf", 20)], at: 30)
        take([item("sken.pdf", 20, signed: true)], at: 60)
        XCTAssertEqual(arrivals.count, 0)
    }

    func testAPlaceholderAtLaunchCountsWhenNewerThanTheLastVisitAndIsNeverAnnounced() {
        take([], at: 0, visiting: true)
        relaunch()
        take([cloud("starý.pdf", -100), cloud("nový.pdf", 50)], at: 1000)
        XCTAssertEqual(arrivals.count, 0)
        take([item("starý.pdf", -100), item("nový.pdf", 50)], at: 1030)
        XCTAssertEqual(arrivals.count, 1)
        XCTAssertTrue(arrivals.isNew(item("nový.pdf", 50)))
        XCTAssertFalse(arrivals.isNew(item("starý.pdf", -100)))
        XCTAssertNil(announced(at: 5000))
    }

    func testOnlyUnseenDocumentsAreWorthADownload() {
        XCTAssertFalse(arrivals.isUnseen(cloud("a.pdf", 50), in: grant), "the folder is not connected yet")
        take([cloud("a.pdf")], at: 0, visiting: true)
        XCTAssertFalse(arrivals.isUnseen(cloud("a.pdf"), in: grant))
        XCTAssertTrue(arrivals.isUnseen(cloud("b.pdf", 20), in: grant))
        XCTAssertFalse(arrivals.isUnseen(cloud("b.pdf", 20), in: Data("other".utf8)))
        relaunch()
        XCTAssertTrue(arrivals.isUnseen(cloud("b.pdf", 20), in: grant))
        XCTAssertFalse(arrivals.isUnseen(cloud("starý.pdf", -100), in: grant))
        take([cloud("a.pdf"), cloud("starý.pdf", -100)], at: 30)
        XCTAssertFalse(arrivals.isUnseen(cloud("starý.pdf", -100), in: grant))
    }

    /// It would keep a number for which the list shows no mark.
    func testThePhoneDoesNotCountAnOldDocumentThatOnlyAppearsInICloud() {
        arrivals = DocumentArrivals(countsUndownloaded: true)
        take([cloud("a.pdf", -200)], at: 0, visiting: true)
        arrivals = DocumentArrivals(stored: arrivals.stored, countsUndownloaded: true)
        take([cloud("a.pdf", -200), cloud("starý.pdf", -100), cloud("nový.pdf", 20)], at: 1000)
        XCTAssertEqual(arrivals.count, 1)
        XCTAssertFalse(arrivals.isNew(cloud("starý.pdf", -100)))
        XCTAssertTrue(arrivals.isNew(cloud("nový.pdf", 20)))
    }

    /// The phone's home screen starts no downloads, so there the name and the size have to be enough.
    func testThePhoneCountsNewPDFsThatAreStillInICloud() {
        arrivals = DocumentArrivals(countsUndownloaded: true)
        take([cloud("starý.pdf")], at: 0)
        XCTAssertEqual(arrivals.count, 0)
        let listing = [cloud("starý.pdf"), cloud("nový.pdf", 20), cloud("Zmluva_podpisane.pdf", 20),
                       cloud("Zmluva - podpi\u{0301}sane\u{0301} bez pečiatky.pdf", 20), cloud("kontajner.asice", 20)]
        take(listing, at: 30)
        XCTAssertEqual(arrivals.count, 1)
        XCTAssertTrue(arrivals.isNew(cloud("nový.pdf", 20)))
        XCTAssertFalse(arrivals.isNew(cloud("Zmluva_podpisane.pdf", 20)))
        arrivals = DocumentArrivals(stored: arrivals.stored, countsUndownloaded: true)
        take(listing, at: 1000)
        XCTAssertEqual(arrivals.count, 1, "still not seen after a relaunch")
        take([item("nový.pdf", 20, signed: true)], at: 1030)
        XCTAssertEqual(arrivals.count, 0, "it came with a signature")
        arrivals.take([], from: Data("other".utf8), now: at(1060))
        arrivals.take([cloud("b.pdf", 1070)], from: Data("other".utf8), now: at(1090))
        XCTAssertEqual(arrivals.count, 1, "the same in another folder")
    }

    // MARK: The person's own documents

    func testOwnAdditionsNeverCount() {
        take([], at: 0)
        take([item("Sken.pdf", 20)], at: 30, own: ["Sken.pdf"])
        XCTAssertEqual(arrivals.count, 0)
        XCTAssertFalse(arrivals.isNew(item("Sken.pdf", 20)))
        XCTAssertNil(announced(at: 500))
    }

    func testAnOwnAdditionIsRememberedOverAListingThatMissedItAndARelaunch() {
        take([], at: 0)
        arrivals.add(["Z\u{030c}iadost\u{030c}.pdf"], to: grant)
        take([], at: 30, visiting: true)
        relaunch()
        take([item("Žiadosť.pdf", 20)], at: 60)
        XCTAssertEqual(arrivals.count, 0)
        take([item("Zmluva.pdf", 20, size: item("Žiadosť.pdf").size)], at: 90)
        XCTAssertEqual(arrivals.count, 0, "renamed later")
    }

    func testAnAdditionToAnotherFolderChangesNothing() {
        take([], at: 0)
        arrivals.add(["a.pdf"], to: Data("other".utf8))
        take([item("a.pdf", 20)], at: 30)
        XCTAssertEqual(arrivals.count, 1)
    }

    // MARK: Opening Dokumenty

    func testOpeningClearsTheNumberAndKeepsTheMarksUntilTheListCloses() {
        take([], at: 0)
        take([item("a.pdf")], at: 30)
        arrivals.opened()
        take([item("a.pdf")], at: 40, visiting: true)
        XCTAssertEqual(arrivals.count, 0)
        XCTAssertTrue(arrivals.isNew(item("a.pdf")))
        take([item("a.pdf"), item("b.pdf")], at: 46, own: ["b.pdf"], visiting: true)
        XCTAssertFalse(arrivals.isNew(item("b.pdf")), "added in the open list")
        XCTAssertTrue(arrivals.isNew(item("premenovaný.pdf", size: item("a.pdf").size)), "renamed in the open list")
        XCTAssertNil(announced(at: 500))
        arrivals.opened()
        take([item("a.pdf"), item("b.pdf")], at: 600, visiting: true)
        XCTAssertFalse(arrivals.isNew(item("a.pdf")))
    }

    func testBackgroundRefreshKeepsVisibleMarksAlongsideWaitingDocuments() {
        let known = item("known.pdf")
        let visible = item("visible.pdf", 20)
        let waiting = item("waiting.pdf", 40)
        take([known], at: 0)
        take([known, visible], at: 30, visiting: true)
        take([known, visible, waiting], at: 60)

        XCTAssertEqual(arrivals.count, 1)
        XCTAssertTrue(arrivals.isNew(visible))
        XCTAssertTrue(arrivals.isNew(waiting))
        XCTAssertFalse(arrivals.isNew(known))
        XCTAssertFalse(arrivals.isNew(item("visible.pdf", 20, signed: true)))
        arrivals.opened()
        XCTAssertFalse(arrivals.isNew(visible))
        XCTAssertTrue(arrivals.isNew(waiting))
    }

    /// CHEVRON7_BENCHMARK_ARRIVALS=1 swift test -c release --filter testBenchmarkArrivalMarks
    func testBenchmarkArrivalMarks() throws {
        guard ProcessInfo.processInfo.environment["CHEVRON7_BENCHMARK_ARRIVALS"] == "1" else {
            throw XCTSkip("Set CHEVRON7_BENCHMARK_ARRIVALS=1 to time document row checks")
        }
        let known = (0..<50).map { item("known-\($0).pdf", size: $0 + 1) }
        for count in [100, 1_000, 10_000, 50_000] {
            arrivals = DocumentArrivals()
            let incoming = (0..<count).map { item("new-\($0).pdf", 20, size: $0 + 1) }
            take(known, at: 0)
            take(known + incoming, at: 30, visiting: true)
            let rows = known + incoming.prefix(50)
            for _ in 0..<5 {
                let start = ContinuousClock.now
                let hits = rows.count(where: arrivals.isNew)
                let elapsed = start.duration(to: .now)
                XCTAssertEqual(hits, 50)
                print("Arrival marks: \(count) new documents, 100 row checks in \(elapsed)")
            }
        }
    }

    func testADocumentThatDownloadsInTheOpenListGetsTheMark() {
        take([], at: 0)
        take([cloud("a.pdf", 20)], at: 30, visiting: true)
        XCTAssertFalse(arrivals.isNew(cloud("a.pdf", 20)))
        take([item("a.pdf", 20)], at: 36, visiting: true)
        XCTAssertTrue(arrivals.isNew(item("a.pdf", 20)))
        XCTAssertEqual(arrivals.count, 0)
    }

    func testANameUsedAgainAfterAVisitIsNew() {
        take([item("Zmluva.pdf")], at: 0)
        take([], at: 30, visiting: true)
        take([], at: 36, visiting: true)
        take([item("Zmluva.pdf", 50, size: 9)], at: 60)
        XCTAssertEqual(arrivals.count, 1)
    }

    func testOneListingWithoutAFileDoesNotMakeItNewAgain() {
        take([item("a.pdf")], at: 0, visiting: true)
        take([], at: 6, visiting: true)
        take([item("a.pdf", 7, size: 9)], at: 12, visiting: true)
        XCTAssertFalse(arrivals.isNew(item("a.pdf", 7, size: 9)))
    }

    /// iCloud can empty the folder for a while, for example after a new sign-in.
    func testKnownDocumentsThatComeBackAreNotNew() {
        let listing = [item("a.pdf"), item("b.pdf", 5), cloud("c.pdf", 7)]
        take(listing, at: 0, visiting: true)
        for seconds in [6, 12, 18] { take([], at: TimeInterval(seconds), visiting: true) }
        take(Array(listing.prefix(1)), at: 24, visiting: true)
        take(listing, at: 60)
        XCTAssertEqual(arrivals.count, 0)
        XCTAssertNil(announced(at: 500))
    }

    func testStoredStateStaysSmall() throws {
        take([], at: 0, visiting: true)
        for version in 1...2_000 {
            take([item("a.pdf", TimeInterval(version), size: version)], at: TimeInterval(version * 6), visiting: true)
        }
        XCTAssertLessThan(try XCTUnwrap(arrivals.stored).count, 30_000)
    }

    // MARK: Between launches

    func testCountsWhatCameWhileTheAppWasClosedWithoutAnnouncingIt() {
        take([item("a.pdf")], at: 0, visiting: true)
        relaunch()
        take([item("a.pdf"), item("b.pdf", 50)], at: 1000)
        XCTAssertEqual(arrivals.count, 1)
        XCTAssertNil(announced(at: 5000))
        take([item("a.pdf"), item("c.pdf", 50, size: item("b.pdf").size)], at: 5030)
        XCTAssertNil(announced(at: 6000), "renamed")
        relaunch()
        take([item("a.pdf"), item("b.pdf", 50)], at: 7000)
        XCTAssertEqual(arrivals.count, 1, "still not seen")
    }

    func testStoredStateNamesNoDocument() throws {
        take([item("Klient Novák.pdf")], at: 0)
        let stored = try XCTUnwrap(arrivals.stored)
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("Nov"))
        arrivals = DocumentArrivals(stored: Data("damaged".utf8))
        take([item("Klient Novák.pdf")], at: 30)
        XCTAssertEqual(arrivals.count, 0, "unreadable state starts anew")
    }

    // MARK: The notification

    func testArrivalsCloseToEachOtherAreAnnouncedOnce() {
        take([], at: 0)
        take([item("a.pdf")], at: 30)
        XCTAssertNil(announced(at: 30), "more may be on the way")
        take([item("a.pdf"), item("b.pdf"), item("c.pdf")], at: 45)
        XCTAssertNil(announced(at: 55))
        XCTAssertEqual(announced(at: 75), 3)
        XCTAssertNil(announced(at: 105))
        take([item("a.pdf"), item("b.pdf"), item("c.pdf"), item("d.pdf")], at: 110)
        XCTAssertNil(announced(at: 140), "the last notification is still fresh")
        XCTAssertEqual(announced(at: 600), 4)
        XCTAssertNil(announced(at: 5000))
    }

    func testRenamedOrReplacedDocumentIsNotAnnouncedTwice() {
        take([], at: 0)
        take([item("a.pdf")], at: 30)
        XCTAssertEqual(announced(at: 60), 1)
        take([item("b.pdf", size: item("a.pdf").size)], at: 1000)
        XCTAssertNil(announced(at: 2000))
        take([item("b.pdf", 1500, size: 9)], at: 3000)
        XCTAssertNil(announced(at: 4000))
        take([], at: 5000)
        take([item("b.pdf", 5010, size: 11)], at: 6000)
        XCTAssertNil(announced(at: 7000), "gone and back under one name")
        XCTAssertEqual(arrivals.count, 1)
    }

    func testArrivalInFrontOfThePersonIsNeverAnnouncedLater() {
        take([], at: 0)
        take([item("a.pdf")], at: 30)
        XCTAssertNil(arrivals.announcement(isActive: true, isBusy: false, now: at(30)))
        XCTAssertNil(announced(at: 5000))
        XCTAssertEqual(arrivals.count, 1)
    }

    func testAnnouncementWaitsForTheCardOrPortal() {
        take([], at: 0)
        take([item("a.pdf")], at: 30)
        XCTAssertNil(arrivals.announcement(isActive: false, isBusy: true, now: at(100)))
        XCTAssertEqual(announced(at: 130), 1)
        XCTAssertNil(announced(at: 160))
    }

    func testADocumentThatShowsASignatureBeforeTheAnnouncementIsNotAnnounced() {
        take([], at: 0)
        take([item("a.pdf", size: 5)], at: 30)
        take([item("a.pdf", 31, size: 50, signed: true)], at: 60)
        XCTAssertNil(announced(at: 500))
    }

    func testSlovakForms() {
        XCTAssertEqual([1, 2, 4, 5, 11, 22].map(DocumentArrivals.phrase),
                       ["1 nový dokument", "2 nové dokumenty", "4 nové dokumenty", "5 nových dokumentov",
                        "11 nových dokumentov", "22 nových dokumentov"])
        XCTAssertEqual([1, 3, 5].map(DocumentArrivals.short), ["1 nový", "3 nové", "5 nových"])
    }
}

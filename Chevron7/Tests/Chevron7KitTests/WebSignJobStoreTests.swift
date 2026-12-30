// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

/// Safari ends a web extension's background after about 30 seconds, so a signing
/// reply that waits for the PIN or the phone is lost. The page starts a job and
/// polls it instead; this store is what the polling reads.
final class WebSignJobStoreTests: XCTestCase {
    func testJobIsPendingUntilFinished() {
        let store = WebSignJobStore()
        let id = store.begin()

        XCTAssertEqual(store.state(of: id), .pending)
        XCTAssertEqual(store.state(of: id), .pending, "Reading a pending job must not consume it.")
    }

    /// Safari can lose the reply that carries the signature. The page then asks
    /// again, and the finished signature must still be there.
    func testFinishedJobCanBeReadAgainAfterALostReply() {
        let store = WebSignJobStore()
        let id = store.begin()
        store.finish(id, response: Data("ok".utf8), error: nil)

        XCTAssertEqual(store.state(of: id), .finished(response: Data("ok".utf8), error: nil))
        XCTAssertEqual(store.state(of: id), .finished(response: Data("ok".utf8), error: nil))
    }

    func testReadJobExpiresWithoutAnotherRequest() {
        let clock = TestClock()
        let store = WebSignJobStore(lifetime: 60, clock: { clock.now })
        let id = store.begin()
        store.finish(id, response: Data(), error: nil)
        _ = store.state(of: id)

        clock.now = clock.now.addingTimeInterval(61)

        XCTAssertEqual(store.state(of: id), .unknown)
    }

    func testFailedJobCarriesTheError() {
        let store = WebSignJobStore()
        let id = store.begin()
        store.finish(id, response: nil, error: "Podpisovanie ste zrušili.")

        XCTAssertEqual(store.state(of: id), .finished(response: nil, error: "Podpisovanie ste zrušili."))
    }

    func testUnknownJobIsReported() {
        XCTAssertEqual(WebSignJobStore().state(of: "missing"), .unknown)
    }

    func testFinishedJobsNobodyCollectedExpire() {
        let clock = TestClock()
        let store = WebSignJobStore(lifetime: 60, clock: { clock.now })
        let abandoned = store.begin()
        store.finish(abandoned, response: Data(), error: nil)

        clock.now = clock.now.addingTimeInterval(61)
        _ = store.begin()

        XCTAssertEqual(store.state(of: abandoned), .unknown)
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 0)
}

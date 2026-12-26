// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit

final class MachineEventTimestampTests: XCTestCase {
    private func line(version: Int, timestamp: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "protocolVersion": version, "type": "file.progress",
            version == 1 ? "sessionId" : "requestId": "test", "fileId": "file-1",
            "emittedAt": timestamp, "payload": ["phase": "signing"]
        ])
    }

    func testBothProtocolsPreserveTheTimestampAndExistingAcceptance() throws {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        for value in [
            "2000-02-29T00:00:00Z", "2024-02-29T23:59:59.001Z", "2026-09-10T12:23:34.120456Z",
            "2099-12-31T23:59:59.999999999Z", "2026-09-10T12:23:34.5+01:00", "1999-12-31T21:00:00-03:00",
            "2026-02-29T00:00:00Z", "2026-00-01T00:00:00Z", "2026-04-31T00:00:00Z",
            "2026-08-06T24:00:00Z", "2026-08-06T12:60:00Z", "2026-08-06T12:23:60Z",
            "2026-08-06T12:23:34.123Ztail", "2026-08-06T12:23:34.1X0Z", "2026-08-06T12:23:34.١٢٣Z",
            "2026-08-06T12:23:34.123", "2026-08-06T12:", "", "broken"
        ] {
            let accepted = plain.date(from: value) != nil || fractional.date(from: value) != nil
            let v1 = try line(version: 1, timestamp: value)
            let v2 = try line(version: 2, timestamp: value)
            if accepted {
                XCTAssertEqual(try MachineProtocolDecoder.decode(v1).emittedAt, value)
                XCTAssertEqual(try MachineV2ProtocolDecoder.decode(v2).emittedAt, value)
            } else {
                XCTAssertThrowsError(try MachineProtocolDecoder.decode(v1)) {
                    XCTAssertEqual($0 as? ProtocolFailure, .malformedPayload)
                }
                XCTAssertThrowsError(try MachineV2ProtocolDecoder.decode(v2)) {
                    XCTAssertEqual($0 as? MachineV2ProtocolFailure, .malformedPayload)
                }
            }
        }
    }

    func testFragmentedProgressWaitsForNewlineAndHonoursTheByteLimit() throws {
        let timestamp = "2026-11-07T08:09:10.123456789Z"
        let data = try line(version: 1, timestamp: timestamp)
        var buffer = JSONLineBuffer(maxLineBytes: data.count)
        for byte in data { XCTAssertTrue(try buffer.append(Data([byte])).isEmpty) }
        XCTAssertEqual(try buffer.append(Data([10])).map(\.emittedAt), [timestamp])

        var short = JSONLineBuffer(maxLineBytes: data.count - 1)
        XCTAssertThrowsError(try short.append(data)) {
            XCTAssertEqual($0 as? ProtocolFailure, .lineTooLarge)
        }
    }
}

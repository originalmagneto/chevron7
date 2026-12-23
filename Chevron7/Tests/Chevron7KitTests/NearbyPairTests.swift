// SPDX-License-Identifier: EUPL-1.2
import XCTest
@testable import Chevron7Kit

final class NearbyPairTests: XCTestCase {
    @MainActor
    func testTimeoutDistinguishesDiscoveryFromUncertainDelivery() async {
        let discovery = NearbySession.timeoutMessage(for: .searching, isMac: true)
        XCTAssertTrue(discovery.contains("nenašiel"))
        let connection = NearbySession.timeoutMessage(for: .connecting, isMac: true)
        XCTAssertTrue(connection.contains("PDF nebolo odoslané"))
        XCTAssertFalse(connection.contains("Podpis neopakujte"))
        for phase in [NearbySession.Phase.reviewing, .verifying, .delivering] {
            for isMac in [true, false] {
                let message = NearbySession.timeoutMessage(for: phase, isMac: isMac)
                XCTAssertTrue(message.contains("Podpis neopakujte"))
                XCTAssertFalse(message.contains("nebolo odoslané"))
            }
        }
    }

    func testNoSilentDowngradeToNewPairing() throws {
        let trusted = NearbyPair.random()
        let invitation = NearbyPair.name(key: trusted)
        let first = NearbyPair.name(key: nil)
        XCTAssertLessThanOrEqual(invitation.utf8.count, 63)
        XCTAssertNotNil(NearbyPair.secret(for: invitation, key: trusted))
        XCTAssertNil(NearbyPair.secret(for: invitation, key: NearbyPair.random()))
        XCTAssertNil(NearbyPair.secret(for: invitation, key: nil))
        XCTAssertNil(NearbyPair.secret(for: first, key: trusted))
        XCTAssertNil(NearbyPair.secret(for: first + "x", key: nil))
        XCTAssertNotEqual(NearbyPair.secret(for: invitation, key: trusted),
                          NearbyPair.secret(for: NearbyPair.name(key: trusted), key: trusted))
    }

    func testCommitmentRequiresOriginalTLSBindingAndNonce() throws {
        let mac = NearbyPair.random(), phone = NearbyPair.random(), binding = NearbyPair.random()
        let commitment = NearbyPair.commitment(mac, binding: binding)
        let a = try NearbyPair.derive(mac: mac, phone: phone, binding: binding, commitment: commitment)
        let b = try NearbyPair.derive(mac: mac, phone: phone, binding: binding, commitment: commitment)
        XCTAssertEqual(a.code.count, 6)
        XCTAssertEqual(a.code, b.code)
        XCTAssertEqual(a.key.count, 32)
        XCTAssertEqual(a.key, b.key)
        XCTAssertThrowsError(try NearbyPair.derive(mac: mac, phone: phone, binding: NearbyPair.random(), commitment: commitment))
        XCTAssertThrowsError(try NearbyPair.derive(mac: NearbyPair.random(), phone: phone, binding: binding, commitment: commitment))
        XCTAssertThrowsError(try NearbyPair.derive(mac: mac, phone: mac, binding: binding, commitment: commitment))
        XCTAssertThrowsError(try NearbyPair.derive(mac: mac, phone: Data(), binding: binding, commitment: commitment))
    }

    func testDocumentFrameRequiresAPlainNameAndPayload() throws {
        let bytes = Data("synthetic".utf8)
        let frame = try NearbyPayload.document(name: "Maják.PDF", bytes: bytes)
        let (name, value) = try NearbyPayload.unpack(frame)
        XCTAssertEqual(name, "Maják.PDF")
        XCTAssertEqual(value, bytes)
        for invalid in ["", "a.txt", ".pdf", "x.pdf\n", "a/b.pdf", "c:\\a.pdf", "a:b.pdf",
                        "a\u{202e}fdp.pdf", String(repeating: "ž", count: 126) + ".pdf"] {
            XCTAssertThrowsError(try NearbyPayload.document(name: invalid, bytes: bytes))
        }
        XCTAssertThrowsError(try NearbyPayload.document(name: "a.pdf", bytes: Data()))
        XCTAssertThrowsError(try NearbyPayload.unpack(Data([255, 1, 2])))
        XCTAssertThrowsError(try NearbyPayload.unpack(Data([1, 255, 0])))
    }
}

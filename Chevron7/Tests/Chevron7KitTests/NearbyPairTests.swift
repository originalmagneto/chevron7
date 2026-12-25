// SPDX-License-Identifier: EUPL-1.2
import XCTest
@testable import Chevron7Kit

final class NearbyPairTests: XCTestCase {
    @MainActor
    func testTimeoutDistinguishesDiscoveryFromUncertainDelivery() async {
        let discovery = NearbySession.timeoutMessage(for: .searching, isMac: true)
        XCTAssertTrue(discovery.contains("nenašiel"))
        let connection = NearbySession.timeoutMessage(for: .connecting, isMac: true)
        XCTAssertTrue(connection.contains("Dokument nebol odoslaný"))
        XCTAssertFalse(connection.contains("Podpis neopakujte"))
        for phase in [NearbySession.Phase.reviewing, .verifying, .delivering] {
            for isMac in [true, false] {
                let message = NearbySession.timeoutMessage(for: phase, isMac: isMac)
                XCTAssertTrue(message.contains("Podpis neopakujte"))
                XCTAssertFalse(message.contains("odoslan"))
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

    /// Released desks parse the name as any other UUID and released phones advertise a random one, version 4.
    func testANewPhoneCarriesItsFlagsInTheName() throws {
        for key in [nil, NearbyPair.random()] {
            for flags: UInt8 in [0, 1, 255] {
                let name = NearbyPair.name(key: key, id: NearbyPair.flagged(flags))
                XCTAssertEqual(NearbyPair.flags(name), flags)
                XCTAssertNotNil(NearbyPair.secret(for: name, key: key))
            }
            XCTAssertNil(NearbyPair.flags(NearbyPair.name(key: key)))
        }
        XCTAssertNotEqual(NearbyPair.flagged(0), NearbyPair.flagged(0))
        XCTAssertNil(NearbyPair.flags("C7-"))
        XCTAssertNil(NearbyPair.flags(""))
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

    /// Remote signing uses the default, so a container never gets into it.
    func testOnlyADeviceOfTheSamePersonMaySendAContainer() throws {
        let bytes = Data("synthetic".utf8), kinds = NearbyPayload.kinds
        for name in ["Zmluva č. 1.asice", "A.SCE", "a.pdf"] {
            let frame = try NearbyPayload.document(name: name, bytes: bytes, extensions: kinds)
            let (read, value) = try NearbyPayload.unpack(frame, extensions: kinds)
            XCTAssertEqual(read, name)
            XCTAssertEqual(value, bytes)
            XCTAssertEqual(NearbySession.isContainer(name), name != "a.pdf")
            guard name != "a.pdf" else { continue }
            XCTAssertThrowsError(try NearbyPayload.document(name: name, bytes: bytes))
            XCTAssertThrowsError(try NearbyPayload.unpack(frame))
        }
        for name in [".asice", ".sce", "a.asics", "a.zip", "asice", "a/b.asice"] {
            XCTAssertThrowsError(try NearbyPayload.document(name: name, bytes: bytes, extensions: kinds), name)
        }
    }

    func testAContainerWaitsForAPhoneThatTakesIt() {
        let old = NearbyPair.name(key: nil), other = NearbyPair.name(key: nil)
        let first = NearbyPair.name(key: nil, id: NearbyPair.flagged(0)), new = NearbyPair.name(key: nil, id: NearbyPair.flagged(1))
        func choice(_ names: [String], tried: Set<String> = [], paired: Bool = true, container: Bool = true) -> NearbyPair.Choice {
            NearbyPair.choice(names, tried: tried, paired: paired, container: container)
        }
        for name in [old, first, new] {
            XCTAssertEqual(choice([name], container: false), .connect(name))
            XCTAssertEqual(choice([name], paired: false, container: false), .connect(name))
        }
        XCTAssertEqual(choice([]), .wait)
        XCTAssertEqual(choice([new]), .connect(new))
        XCTAssertEqual(choice([old, first]), .outdated)
        XCTAssertEqual(choice([old], paired: false), .outdated)
        XCTAssertEqual(choice([old, new, first]), .connect(new), "an old name can stay visible after an update")
        // Two phones can belong to two people, whatever they can do.
        XCTAssertEqual(choice([old, new], paired: false), .crowded)
        XCTAssertEqual(choice([old, other], paired: false), .crowded)
        XCTAssertEqual(choice([new, first], paired: false, container: false), .crowded)
        // Untried names go first, then the same ones again.
        XCTAssertEqual(choice([old, first], tried: [old], container: false), .connect(first))
        XCTAssertEqual(choice([new], tried: [new]), .connect(new))
        XCTAssertEqual(choice([old], tried: [new]), .wait, "this phone was already seen with the new version")
    }
}

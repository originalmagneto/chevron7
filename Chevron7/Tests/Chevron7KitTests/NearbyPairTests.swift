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
            NearbyPair.choice(names, tried: tried, paired: paired, needs: container ? 1 : 0)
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

    func testAPortalRequestCarriesTheHostsBeforeThePDF() throws {
        let bytes = Data("%PDF-synthetic".utf8)
        for page in [NearbyPortal(host: "nove.slovensko.sk"), NearbyPortal(host: "message-constructor-web.slovensko.sk", topHost: "nove.slovensko.sk")] {
            let frame = try NearbyPayload.portal(page, name: "Žiadosť.pdf", bytes: bytes)
            XCTAssertEqual(frame.first, 1)
            let (read, name, value) = try NearbyPayload.unpackPortal(frame)
            XCTAssertEqual(read, page)
            XCTAssertEqual(name, "Žiadosť.pdf")
            XCTAssertEqual(value, bytes)
            // Neither frame passes for the other, and a profile the phone does not know is refused.
            XCTAssertThrowsError(try NearbyPayload.unpackPortal(NearbyPayload.document(name: "a.pdf", bytes: bytes)))
            XCTAssertThrowsError(try NearbyPayload.unpackPortal(Data([2]) + frame.dropFirst()))
            // Any cut before the first byte of the PDF. The stream's own length protects the PDF itself.
            for length in 0...(frame.count - bytes.count) { XCTAssertThrowsError(try NearbyPayload.unpackPortal(frame.prefix(length)), "\(length)") }
        }
        XCTAssertNil(NearbyPortal(host: "a.sk", topHost: "a.sk").topHost)
        let longest = String(repeating: "a", count: 253)
        let frame = try NearbyPayload.portal(.init(host: longest, topHost: "b" + longest.dropFirst()), name: "a.pdf", bytes: bytes)
        XCTAssertEqual(frame.count, NearbyPayload.maxPortalHeader + 6 + bytes.count)
        for host in ["", "A.sk", "a.sk/x", "a.sk:443", "á.sk", "a b", "a\n", longest + "a"] {
            XCTAssertThrowsError(try NearbyPayload.portal(.init(host: host), name: "a.pdf", bytes: bytes), host)
        }
        XCTAssertThrowsError(try NearbyPayload.portal(.init(host: "a.sk"), name: "a.asice", bytes: bytes))
        XCTAssertThrowsError(try NearbyPayload.unpackPortal(Data([1, 1, 0x2f, 0]) + NearbyPayload.document(name: "a.pdf", bytes: bytes)))
        XCTAssertThrowsError(try NearbyPayload.unpackPortal(Data([1, 1, 0x61, 1, 0x61]) + NearbyPayload.document(name: "a.pdf", bytes: bytes)))
    }

    func testAWholeRequestCarriesTheHostsAndNeedsItsOwnAbility() throws {
        let page = NearbyPortal(host: "obcan.justice.sk"), bytes = Data("{}".utf8)
        let frame = try NearbyPayload.request(page, bytes: bytes)
        let (read, value) = try NearbyPayload.unpackRequest(frame)
        XCTAssertEqual(read, page)
        XCTAssertEqual(value, bytes)
        for length in 0...(frame.count - bytes.count) { XCTAssertThrowsError(try NearbyPayload.unpackRequest(frame.prefix(length)), "\(length)") }
        XCTAssertThrowsError(try NearbyPayload.request(page, bytes: Data()))
        XCTAssertThrowsError(try NearbyPayload.request(page, bytes: Data(count: NearbyPayload.maxOriginal + 1)))
        // Build 68 of the iPhone app.
        let old = NearbyPair.name(key: nil, id: NearbyPair.flagged(3 | NearbyPair.portals))
        let new = NearbyPair.name(key: nil, id: NearbyPair.flagged(3 | NearbyPair.portals | NearbyPair.requests))
        XCTAssertEqual(NearbyPair.choice([old], tried: [], paired: true, needs: NearbyPair.requests), .outdated)
        XCTAssertEqual(NearbyPair.choice([old, new], tried: [], paired: true, needs: NearbyPair.requests), .connect(new))
        // Mac 1.52.0 asks only for a PDF.
        XCTAssertEqual(NearbyPair.choice([new], tried: [], paired: true, needs: NearbyPair.portals), .connect(new))
    }

    func testAPortalRequestWaitsForAPhoneThatSignsForPortals() {
        let names = [nil, 0, 1, 2, 3].map { (flags: UInt8?) in NearbyPair.name(key: nil, id: flags.map(NearbyPair.flagged) ?? UUID()) }
        let new = NearbyPair.name(key: nil, id: NearbyPair.flagged(3 | NearbyPair.portals))
        for name in names {
            XCTAssertEqual(NearbyPair.choice([name], tried: [], paired: true, needs: NearbyPair.portals), .outdated)
        }
        XCTAssertEqual(NearbyPair.choice(names + [new], tried: [], paired: true, needs: NearbyPair.portals), .connect(new))
        // The new phone still takes everything an older desk sends.
        XCTAssertEqual(NearbyPair.choice([new], tried: [], paired: true, needs: 1), .connect(new))
        XCTAssertEqual(NearbyPair.choice([new], tried: [], paired: true, needs: 0), .connect(new))
    }

    @MainActor
    func testAPortalRequestNeedsAPairedPhone() {
        final class Empty: NearbyPairStore {
            func load() throws -> Data? { nil }
            func remember(_ key: Data) throws {}
            func forget() throws {}
        }
        let session = NearbySession(vault: Empty())
        session.offer(portal: .init(host: "nove.slovensko.sk"), name: "a.pdf", pdf: Data([1]))
        guard case .failed(let reason) = session.phase else { return XCTFail("searched without a pairing") }
        XCTAssertTrue(reason.contains("nebol odoslaný"))
        XCTAssertFalse(session.releasedDocument)
    }
}

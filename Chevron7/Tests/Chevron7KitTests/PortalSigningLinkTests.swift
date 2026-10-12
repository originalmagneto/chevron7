// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class PortalSigningLinkTests: XCTestCase {
    private let hosts = PortalSigningLink.allowedHosts(configuredPortal: URL(string: "https://agp.dev.slovensko.digital"))

    private func link(_ json: String) -> URL {
        var components = URLComponents(string: "chevron7://sign")!
        components.queryItems = [URLQueryItem(name: "linkUrl", value: json)]
        return components.url!
    }

    func testAcceptsAnAllowedPortal() throws {
        let json = "https://agp.slovensko.digital/contracts/c/sessions/5/parameters.json?session_token=abc"
        let parsed = try PortalSigningLink.parse(link(json), allowedHosts: hosts)
        XCTAssertEqual(parsed.jsonURL.absoluteString, json)
        XCTAssertEqual(parsed.host, "agp.slovensko.digital")
    }

    func testRecognisesOnlyTheSignHost() {
        XCTAssertTrue(PortalSigningLink.isPortalSigningURL(URL(string: "chevron7://sign?linkUrl=x")!))
        XCTAssertFalse(PortalSigningLink.isPortalSigningURL(URL(string: "chevron7://ezzk/callback")!))
        XCTAssertFalse(PortalSigningLink.isPortalSigningURL(URL(fileURLWithPath: "/tmp/a.pdf")))
    }

    func testRefusesOtherHostsHttpAndCredentials() {
        XCTAssertThrowsError(try PortalSigningLink.parse(link("https://evil.example/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .hostNotAllowed("evil.example"))
        }
        XCTAssertThrowsError(try PortalSigningLink.parse(link("http://agp.slovensko.digital/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .insecure("agp.slovensko.digital"))
        }
        XCTAssertThrowsError(try PortalSigningLink.parse(link("https://user@agp.slovensko.digital/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .hostNotAllowed("agp.slovensko.digital"))
        }
        XCTAssertThrowsError(try PortalSigningLink.parse(URL(string: "chevron7://sign")!, allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .missingLink)
        }
    }

    func testHostMatchIsCaseInsensitive() throws {
        XCTAssertNoThrow(try PortalSigningLink.parse(link("https://AGP.Slovensko.Digital/x.json"), allowedHosts: hosts))
    }

    func testRefusesNonDefaultPort() {
        XCTAssertThrowsError(try PortalSigningLink.parse(link("https://agp.slovensko.digital:8443/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .hostNotAllowed("agp.slovensko.digital"))
        }
    }

    func testAcceptsExplicitDefaultPort() throws {
        XCTAssertNoThrow(try PortalSigningLink.parse(link("https://agp.slovensko.digital:443/x.json"), allowedHosts: hosts))
    }

    func testRefusesPercentEncodedHost() {
        XCTAssertThrowsError(try PortalSigningLink.parse(link("https://agp%2eslovensko.digital/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .hostNotAllowed("agp.slovensko.digital"))
        }
    }

    func testRefusesEmptyUserinfo() {
        XCTAssertThrowsError(try PortalSigningLink.parse(link("https://@agp.slovensko.digital/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .hostNotAllowed("agp.slovensko.digital"))
        }
    }

    func testRefusesDuplicateLinkUrl() {
        var components = URLComponents(string: "chevron7://sign")!
        components.queryItems = [
            URLQueryItem(name: "linkUrl", value: "https://agp.slovensko.digital/a.json"),
            URLQueryItem(name: "linkUrl", value: "https://agp.slovensko.digital/b.json"),
        ]
        XCTAssertThrowsError(try PortalSigningLink.parse(components.url!, allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .missingLink)
        }
    }

    func testDefaultAllowedHostsAreTheTwoAGPHosts() {
        XCTAssertEqual(PortalSigningLink.allowedHosts(configuredPortal: nil),
                       ["agp.slovensko.digital", "agp.dev.slovensko.digital"])
    }

    func testConfiguredPortalHostIsAdmitted() throws {
        let configured = PortalSigningLink.allowedHosts(configuredPortal: URL(string: "https://portal.example.sk"))
        XCTAssertNoThrow(try PortalSigningLink.parse(link("https://portal.example.sk/x.json"), allowedHosts: configured))
    }
}

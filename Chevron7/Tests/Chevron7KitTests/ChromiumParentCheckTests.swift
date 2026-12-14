// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7WebBridge

final class ChromiumParentCheckTests: XCTestCase {
    private let releaseTeam = "Q7AU96CW7H"

    private func parent(_ identifier: String?, _ team: String?) -> ChromiumParentCheck.Signature {
        ChromiumParentCheck.Signature(identifier: identifier, teamIdentifier: team)
    }

    func testEachSupportedBrowserIsKnownByItsTeamAndIdentifier() {
        let cases: [(String, String, ChromiumBrowser)] = [
            ("com.google.Chrome", "EQHXZ8M8AV", .chrome),
            ("com.google.Chrome.canary", "EQHXZ8M8AV", .chrome),
            ("com.microsoft.edgemac", "UBF8T346G9", .edge),
            ("com.brave.Browser", "KL8N8XSYF4", .brave),
            ("company.thebrowser.Browser", "S6N382Y83G", .arc),
            ("com.vivaldi.Vivaldi", "4XF3XNRN6Y", .vivaldi),
        ]
        for (identifier, team, browser) in cases {
            XCTAssertEqual(ChromiumParentCheck.browser(parent: parent(identifier, team), hostTeamIdentifier: releaseTeam),
                           browser, identifier)
        }
    }

    func testAKnownIdentifierUnderAnotherTeamIsRefused() {
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent("com.google.Chrome", "AAAAAAAAAA"), hostTeamIdentifier: releaseTeam))
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent("com.brave.Browser", "EQHXZ8M8AV"), hostTeamIdentifier: releaseTeam))
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent("com.google.Chrome", nil), hostTeamIdentifier: releaseTeam))
    }

    func testAnotherProgramOrAnUnreadableSignatureIsRefused() {
        XCTAssertNil(ChromiumParentCheck.browser(parent: nil, hostTeamIdentifier: releaseTeam))
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent("com.apple.Terminal", nil), hostTeamIdentifier: nil))
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent("com.google.Chrome.helper", "EQHXZ8M8AV"), hostTeamIdentifier: releaseTeam))
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent(nil, "EQHXZ8M8AV"), hostTeamIdentifier: releaseTeam))
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent("", nil), hostTeamIdentifier: nil))
    }

    func testChromeForTestingOnlyForADevelopmentHost() {
        let testing = parent("Google Chrome for Testing", nil)
        XCTAssertEqual(ChromiumParentCheck.browser(parent: testing, hostTeamIdentifier: nil), .chromeForTesting)
        XCTAssertNil(ChromiumParentCheck.browser(parent: testing, hostTeamIdentifier: releaseTeam))
        // Anything ad hoc can call itself that, which is why a release host refuses it.
        XCTAssertNil(ChromiumParentCheck.browser(parent: parent("python3", nil), hostTeamIdentifier: nil))
    }

    func testTheRequirementPinsTheTeamAndTheIdentifierAsSigned() {
        XCTAssertEqual(ChromiumParentCheck.requirement(for: .chrome, identifier: "com.google.Chrome"),
                       "anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\" and identifier \"com.google.Chrome\"")
        XCTAssertNil(ChromiumParentCheck.requirement(for: .chromeForTesting, identifier: "Google Chrome for Testing"))
        XCTAssertFalse(ChromiumParentCheck.requirement(for: .edge, identifier: "a\" or anchor apple")!.contains("\" or"))
    }

    func testTheHostWritesTheBrowserOverWhatThePageSent() throws {
        let request = #"{"requestID":"1","browser":"safari","pageHost":"example.sk"}"#
        let named = ChromiumParentCheck.message(["kind": "sign-begin", "request": request], naming: .edge)
        let text = try XCTUnwrap(named["request"] as? String)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["browser"] as? String, "edge")
        XCTAssertEqual(object["pageHost"] as? String, "example.sk")
        XCTAssertEqual(named["kind"] as? String, "sign-begin")
    }

    func testOtherMessagesPassUnchanged() {
        let status: [String: Any] = ["kind": "status"]
        XCTAssertEqual(ChromiumParentCheck.message(status, naming: .chrome) as NSDictionary, status as NSDictionary)
        let broken: [String: Any] = ["kind": "sign", "request": "not json"]
        XCTAssertEqual(ChromiumParentCheck.message(broken, naming: .chrome) as NSDictionary, broken as NSDictionary)
    }

    func testEveryBrowserButChromeForTestingHasATeamAndAUserDataFolder() {
        for browser in ChromiumBrowser.allCases where browser != .chromeForTesting {
            XCTAssertNotNil(browser.teamIdentifier, "\(browser)")
            XCTAssertFalse(browser.userDataPaths.isEmpty, "\(browser)")
        }
        XCTAssertEqual(ChromiumBrowser.chromeForTesting.userDataPaths, [])
    }
}

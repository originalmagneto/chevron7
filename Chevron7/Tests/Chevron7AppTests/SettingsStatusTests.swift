// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7Kit
@testable import Chevron7App

final class SettingsStatusTests: XCTestCase {
    private func pill(_ tone: StatusPillModel.Tone, _ text: String) -> StatusPillModel {
        StatusPillModel(tone: tone, text: text)
    }

    func testProfile() {
        XCTAssertEqual(SettingsStatus.profile(AppSettings()), [pill(.attention, "Chýba, kto konvertuje")])
        var profile = AdvocateProfile()
        profile.fullName = "JUDr. Ján Novák"
        let settings = AppSettings(profiles: [profile], activeProfileID: profile.id)
        XCTAssertEqual(SettingsStatus.profile(settings), [pill(.info, "JUDr. Ján Novák")])
    }

    func testEZZKDemo() {
        XCTAssertEqual(SettingsStatus.ezzk(mode: .demo, state: .signedOut, hasStoredCredentials: false, productionAllowed: true),
                       [pill(.info, "Skúšobný režim, bez zápisu do evidencie")])
    }

    func testEZZKProductionWithoutLogin() {
        XCTAssertEqual(SettingsStatus.ezzk(mode: .production, state: .signedOut, hasStoredCredentials: false, productionAllowed: true),
                       [pill(.attention, "Nepripojené")])
    }

    func testEZZKConnected() {
        XCTAssertEqual(SettingsStatus.ezzk(mode: .production, state: .signedOut, hasStoredCredentials: true, productionAllowed: true),
                       [pill(.ok, "Pripojené"), pill(.ok, "Odosielanie zapnuté")])
        XCTAssertEqual(SettingsStatus.ezzk(mode: .production, state: .signedOut, hasStoredCredentials: true, productionAllowed: false),
                       [pill(.ok, "Pripojené"), pill(.off, "Odosielanie zamknuté")])
    }

    func testEZZKTestMode() {
        XCTAssertEqual(SettingsStatus.ezzk(mode: .test, state: .signedOut, hasStoredCredentials: true, productionAllowed: true),
                       [pill(.info, "Testovacia evidencia"), pill(.ok, "Prihlásené")])
        XCTAssertEqual(SettingsStatus.ezzk(mode: .test, state: .signedOut, hasStoredCredentials: false, productionAllowed: true),
                       [pill(.info, "Testovacia evidencia"), pill(.attention, "Neprihlásené")])
    }

    func testEZZKFailedSignOutDoesNotAdvertiseAutomaticSubmission() {
        let status = SettingsStatus.ezzk(mode: .production, state: .failed("x"), hasStoredCredentials: true,
                                         productionAllowed: true, backgroundPaused: true)
        XCTAssertEqual(status, [pill(.attention, "Odhlásenie zlyhalo"),
                                pill(.attention, "Odosielanie na pozadí pozastavené")])
    }

    func testEZZKFailedLoginAddsAttention() {
        XCTAssertEqual(SettingsStatus.ezzk(mode: .production, state: .failed("x"), hasStoredCredentials: false, productionAllowed: true),
                       [pill(.attention, "Nepripojené"), pill(.attention, "Prihlásenie zlyhalo")])
    }

    func testSigningCustomTSAIsUnverified() {
        let url = "https://tsa.example.sk/tsp"
        let pills = SettingsStatus.signing(AppSettings(customTSAServers: [url], selectedTSAURL: url))
        XCTAssertEqual(pills.last, pill(.attention, "Kvalifikácia neoverená"))
    }

    func testSigningBuiltInQualifiedTSA() {
        let qualified = TimestampAuthority.qualifiedURLs[0].absoluteString
        let pills = SettingsStatus.signing(AppSettings(selectedTSAURL: qualified))
        XCTAssertEqual(pills.last, pill(.ok, "Kvalifikovaná"))
        XCTAssertEqual(pills.first?.tone, .info)
    }

    func testMobile() {
        XCTAssertEqual(SettingsStatus.mobile(mobileSigningEnabled: true, eidentitaKeyStored: true, eidentitaUserID: "37"),
                       [pill(.ok, "Podpis mobilom zapnutý"), pill(.ok, "eIdentita pripravená")])
        XCTAssertEqual(SettingsStatus.mobile(mobileSigningEnabled: false, eidentitaKeyStored: true, eidentitaUserID: " "),
                       [pill(.off, "Podpis mobilom vypnutý"), pill(.attention, "eIdentita nedokončená")])
        XCTAssertEqual(SettingsStatus.mobile(mobileSigningEnabled: true, eidentitaKeyStored: false, eidentitaUserID: ""),
                       [pill(.ok, "Podpis mobilom zapnutý"), pill(.off, "eIdentita nenastavená")])
    }

    func testBrowserFinder() {
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible),
                       [pill(.ok, "Safari prepojené"), pill(.ok, "Rýchla akcia vo Finderi")])
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .requiresApproval, quickAction: .hiddenInFinder),
                       [pill(.attention, "Safari nie je prepojené"), pill(.attention, "Rýchla akcia je vo Finderi vypnutá")])
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .unsignedBuild, quickAction: .notInstalled),
                       [pill(.off, "Safari: vývojárska zostava"), pill(.attention, "Rýchla akcia chýba")])
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible, otherCopies: 1),
                       [pill(.attention, "Ďalšia kópia Chevron7"), pill(.ok, "Safari prepojené"),
                        pill(.ok, "Rýchla akcia vo Finderi")])
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible, otherCopies: 2).first,
                       pill(.attention, "Ďalšie kópie Chevron7: 2"))
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible, safariExtension: .disabled),
                       [pill(.attention, "Rozšírenie v Safari vypnuté"), pill(.ok, "Safari prepojené"),
                        pill(.ok, "Rýchla akcia vo Finderi")])
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible, otherCopies: 1,
                                                    safariExtension: .disabled).map(\.text),
                       ["Ďalšia kópia Chevron7", "Rozšírenie v Safari vypnuté", "Safari prepojené", "Rýchla akcia vo Finderi"])
        XCTAssertEqual(SettingsStatus.browserFinder(agent: .enabled, quickAction: .visible, safariExtension: .enabled).count, 2)
    }

    func testEidentitaPortalNamesWhereDocumentsGo() {
        XCTAssertEqual(SettingsStatus.eidentitaPortal(AppSettings()), "testovací portál")
        XCTAssertEqual(SettingsStatus.eidentitaPortal(AppSettings(agpBaseURL: "https://agp.slovensko.digital/")), "ostrý portál")
        XCTAssertEqual(SettingsStatus.eidentitaPortal(AppSettings(agpBaseURL: "https://agp.example.sk")), "portál agp.example.sk")
    }
}

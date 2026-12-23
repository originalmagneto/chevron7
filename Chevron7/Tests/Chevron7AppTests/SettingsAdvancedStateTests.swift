// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7Kit
@testable import Chevron7App

final class SettingsAdvancedStateTests: XCTestCase {
    func testDefaultsAreNotActive() {
        let settings = AppSettings()
        XCTAssertFalse(SettingsAdvancedState.signingIsActive(settings))
        XCTAssertFalse(SettingsAdvancedState.conversionIsActive(settings))
        XCTAssertFalse(SettingsAdvancedState.avmServerIsActive(settings))
    }

    func testOnlyTheTestEnvironmentOpensDetails() {
        XCTAssertTrue(SettingsAdvancedState.conversionIsActive(AppSettings(ezzkMode: .test)))
        XCTAssertFalse(SettingsAdvancedState.conversionIsActive(AppSettings(ezzkMode: .production)))
    }

    func testRecordFirstPreviewCountsOnlyBeforeItsDate() {
        var settings = AppSettings()
        settings.zakoRecordFirstPreview = true
        let date = ZakoRegime.recordFirstFrom
        XCTAssertTrue(SettingsAdvancedState.conversionIsActive(settings, now: date.addingTimeInterval(-1)))
        XCTAssertFalse(SettingsAdvancedState.conversionIsActive(settings, now: date))
    }

    func testSelectedCustomTSAIsActive() {
        let url = "https://tsa.example.sk/tsp"
        XCTAssertTrue(SettingsAdvancedState.signingIsActive(
            AppSettings(customTSAServers: [url], selectedTSAURL: url)))
        XCTAssertFalse(SettingsAdvancedState.signingIsActive(AppSettings(customTSAServers: [url])))
    }

    func testChangedServerIsActive() {
        XCTAssertTrue(SettingsAdvancedState.avmServerIsActive(AppSettings(avmBaseURL: "https://avm.example.sk/api/v1")))
    }

    func testExternalAIProvidersAreActive() {
        for mode in [AppSettings.AIMode.omlxLocal, .ollamaLocal, .customAPIKey] {
            XCTAssertTrue(SettingsAdvancedState.conversionIsActive(AppSettings(aiMode: mode)), "\(mode)")
        }
        XCTAssertFalse(SettingsAdvancedState.conversionIsActive(AppSettings(aiMode: .disabled)))
    }

    func testStoredDisabledModelReadsAsNoneAndIsOfferedOnce() {
        XCTAssertEqual(AppSettings.AIMode.disabled.choice, .builtInOnDevice)
        XCTAssertEqual(AppSettings.AIMode.disabled.modelName, AppSettings.AIMode.builtInOnDevice.modelName)
        XCTAssertEqual(AppSettings.AIMode.choices.map(\.modelName),
                       ["Žiadny, len tento Mac", "oMLX", "Ollama", "Vlastné API"])
    }

    func testAccountTakesOnlyMissingValuesFromTheActiveProfile() {
        let profile = AdvocateProfile(fullName: "Mgr. Ján Testovací", ico: "00000001", officeName: "Skúšobná kancelária")
        var settings = AppSettings(profiles: [profile], activeProfileID: profile.id)
        var filled = EZZKConnection.fillingAccount(settings)
        XCTAssertEqual(filled?.ezzkPersonName, "Skúšobná kancelária")
        XCTAssertEqual(filled?.ezzkICO, "00000001")

        settings.ezzkPersonName = "Iná osoba"
        filled = EZZKConnection.fillingAccount(settings)
        XCTAssertEqual(filled?.ezzkPersonName, "Iná osoba")
        XCTAssertEqual(filled?.ezzkICO, "00000001")

        settings.ezzkICO = "00000002"
        XCTAssertNil(EZZKConnection.fillingAccount(settings))
        XCTAssertNil(EZZKConnection.fillingAccount(AppSettings()))
        XCTAssertNil(EZZKConnection.fillingAccount(AppSettings(profiles: [AdvocateProfile()])))
    }
}

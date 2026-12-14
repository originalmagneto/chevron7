// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

@testable import Chevron7App
import XCTest

final class ContainerIntegrationTests: XCTestCase {
    private let installed = "/Applications/Chevron7.app/Contents/PlugIns/Chevron7QuickLook.appex"

    func testPluginkitLinesGiveTheRegisteredPathsAndVersions() {
        let output = """
            +    app.slovensko.chevron7.QuickLook(1.26.0)\tD8E97039-482A-41DC-97B7-4E090737305F\t2026-12-14 17:50:45 +0000\t\(installed)
                 app.slovensko.chevron7.QuickLook(1.21.6)\t11111111-482A-41DC-97B7-4E090737305F\t2026-11-02 09:00:00 +0000\t/Volumes/Chevron7 1.21.6/Chevron7.app/Contents/PlugIns/Chevron7QuickLook.appex
                 app.slovensko.chevron7.QuickLookOther(1.0)\t22222222-482A-41DC-97B7-4E090737305F\t2026-11-02 09:00:00 +0000\t/tmp/Other.appex
             (2 plug-ins)
            """
        XCTAssertEqual(QuickLookExtensionRegistration.registeredEntries(pluginkitOutput: output), [
            .init(path: installed, version: "1.26.0"),
            .init(path: "/Volumes/Chevron7 1.21.6/Chevron7.app/Contents/PlugIns/Chevron7QuickLook.appex",
                  version: "1.21.6"),
        ])
        XCTAssertEqual(QuickLookExtensionRegistration.registeredEntries(pluginkitOutput: " (no matches)\n"), [])
    }

    func testRegistersTheInstalledCopyAndDropsOnlyCopiesThatAreGone() {
        let gone = "/private/var/folders/xy/T/chevron7-dmg.Ab12/Chevron7.app/Contents/PlugIns/Chevron7QuickLook.appex"
        let other = "/Users/someone/Desktop/Chevron7 2.app/Contents/PlugIns/Chevron7QuickLook.appex"
        let exists: (String) -> Bool = { $0 == other || $0 == self.installed }
        func plan(_ entries: [QuickLookExtensionRegistration.Entry]) -> QuickLookExtensionRegistration.Plan {
            QuickLookExtensionRegistration.plan(registered: entries, own: installed, ownVersion: "1.27.0", exists: exists)
        }

        XCTAssertEqual(plan([.init(path: gone, version: "1.20.0"), .init(path: other, version: "1.20.0"),
                             .init(path: gone, version: "1.21.0")]),
                       .init(register: true, remove: [gone]))
        XCTAssertEqual(plan([.init(path: installed, version: "1.27.0"), .init(path: other, version: "1.20.0")]),
                       .init(register: false, remove: []))
    }

    func testAnUpdateInPlaceRegistersTheNewVersion() {
        let plan = QuickLookExtensionRegistration.plan(registered: [.init(path: installed, version: "1.26.0")],
                                                       own: installed, ownVersion: "1.27.0", exists: { _ in true })
        XCTAssertEqual(plan, .init(register: true, remove: []))
    }

    func testDefaultOnlyWhenChevron7OpensEveryAsiceType() {
        let own = "app.slovensko.chevron7"
        XCTAssertTrue(ContainerDefaultApp.isDefault(handlerIdentifiers: [own, own], own: own))
        XCTAssertFalse(ContainerDefaultApp.isDefault(handlerIdentifiers: [own, "com.archimetes.podpisuj"], own: own))
        XCTAssertFalse(ContainerDefaultApp.isDefault(handlerIdentifiers: [own, nil], own: own))
        XCTAssertFalse(ContainerDefaultApp.isDefault(handlerIdentifiers: [], own: own))
    }

    func testAsksOnceAfterInstallAndOnceAfterEachUpdate() {
        func offer(isDefault: Bool = false, regular: Bool = true, installed: Bool = true,
                   declined: Bool = false, offered: String? = nil, version: String? = "1.27.0") -> Bool {
            ContainerDefaultApp.shouldOffer(isDefault: isDefault, isRegularLaunch: regular, isInstalledCopy: installed,
                                            declined: declined, offeredVersion: offered, version: version)
        }
        XCTAssertTrue(offer(), "first launch after installing")
        XCTAssertFalse(offer(offered: "1.27.0"), "asked already for this version")
        XCTAssertTrue(offer(offered: "1.26.0"), "after an update another app still opens containers")
        XCTAssertFalse(offer(isDefault: true), "Chevron7 already opens them")
        XCTAssertFalse(offer(declined: true), "the person said not to ask again")
        XCTAssertFalse(offer(regular: false), "a portal launch shows no question")
        XCTAssertFalse(offer(installed: false), "a development build or a copy on a disk image")
        XCTAssertFalse(offer(version: nil))
    }

    func testQuestionNamesTheCurrentApp() {
        let text = ContainerDefaultApp.question(currentHandler: "Podpisuj")
        XCTAssertEqual(text.title, "Otvárať kontajnery ASiC-E v Chevron7?")
        XCTAssertTrue(text.detail.hasPrefix("Súbory .asice teraz otvára Podpisuj. "))
        XCTAssertFalse(ContainerDefaultApp.question(currentHandler: nil).detail.contains("teraz otvára"))
    }

    func testADeclinedSwitchIsNoFailure() {
        // What NSWorkspace returned on macOS 27.3 when a switch was refused.
        let declined = NSError(domain: NSCocoaErrorDomain, code: 256, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -128),
        ])
        XCTAssertTrue(ContainerDefaultApp.isCancellation(declined))
        XCTAssertTrue(ContainerDefaultApp.isCancellation(CocoaError(.userCancelled)))
        XCTAssertFalse(ContainerDefaultApp.isCancellation(CocoaError(.fileReadNoPermission)))
    }
}

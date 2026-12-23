// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

@testable import Chevron7Kit
import Chevron7TestSupport
import Foundation
import XCTest
@testable import Chevron7App

/// When the first-launch guide opens by itself, what it remembers, and the readers behind
/// its Finder step. Every value lives in a `MemoryUserDefaults`, never in real defaults.
@MainActor
final class OnboardingTests: XCTestCase {
    private func context(_ mode: AppLaunchMode = .normal, regular: Bool = true,
                         openedDocuments: Bool = false, busy: Bool = false) -> Onboarding.LaunchContext {
        Onboarding.LaunchContext(launchMode: mode, isRegularApp: regular,
                                 openedDocuments: openedDocuments, isBusy: busy)
    }

    // MARK: When it opens

    func testFirstLaunchShowsTheGuide() {
        let defaults = MemoryUserDefaults()
        XCTAssertEqual(Onboarding.seenRevision(in: defaults), 0)
        XCTAssertTrue(Onboarding.shouldPresent(seenRevision: Onboarding.seenRevision(in: defaults),
                                               context: context()))
    }

    func testGuideAlreadySeenStaysClosed() {
        let defaults = MemoryUserDefaults()
        Onboarding.markSeen(in: defaults)
        XCTAssertEqual(Onboarding.seenRevision(in: defaults), Onboarding.revision)
        XCTAssertFalse(Onboarding.shouldPresent(seenRevision: Onboarding.seenRevision(in: defaults),
                                                context: context()))
    }

    func testOlderRevisionShowsTheGuideAgain() {
        XCTAssertTrue(Onboarding.shouldPresent(seenRevision: Onboarding.revision - 1, context: context()))
    }

    func testLaunchFromBrowserExtensionNeverShowsTheGuide() {
        // A portal request through Safari or Chrome starts the app with --web-signing.
        XCTAssertFalse(Onboarding.shouldPresent(seenRevision: 0, context: context(.webSigning)))
        XCTAssertFalse(Onboarding.shouldPresent(seenRevision: 0, context: context(.webSigning, regular: true)))
        XCTAssertEqual(AppLaunchMode.from(arguments: ["Chevron7", AppLaunchMode.argument]), .webSigning)
    }

    func testAccessoryAppNeverShowsTheGuide() {
        XCTAssertFalse(Onboarding.shouldPresent(seenRevision: 0, context: context(regular: false)))
    }

    func testLaunchFromFinderQuickActionNeverShowsTheGuide() {
        // The Quick Action, the Services entry and Open With all arrive as documents to open.
        XCTAssertFalse(Onboarding.shouldPresent(seenRevision: 0, context: context(openedDocuments: true)))
    }

    func testSigningOrEZZKWorkKeepsTheGuideClosed() {
        XCTAssertFalse(Onboarding.shouldPresent(seenRevision: 0, context: context(busy: true)))
    }

    // MARK: New installs only

    func testNewInstallIsRecordedAndShowsTheGuide() {
        let defaults = MemoryUserDefaults()
        Onboarding.classifyInstall(defaults: defaults)
        XCTAssertEqual(defaults.object(forKey: Onboarding.seenRevisionKey) as? Int, 0)
        XCTAssertTrue(Onboarding.shouldPresent(seenRevision: Onboarding.seenRevision(in: defaults),
                                               context: context()))
    }

    func testExistingInstallNeverShowsTheGuideByItself() {
        for marker in Onboarding.existingInstallMarkers {
            let defaults = MemoryUserDefaults()
            defaults.set(true, forKey: marker)
            Onboarding.classifyInstall(defaults: defaults)
            XCTAssertFalse(Onboarding.shouldPresent(seenRevision: Onboarding.seenRevision(in: defaults),
                                                    context: context()), marker)
        }
    }

    func testFirstLaunchFromAPortalStillLeavesTheGuideForTheNextRegularLaunch() {
        let defaults = MemoryUserDefaults()
        Onboarding.classifyInstall(defaults: defaults)
        XCTAssertFalse(Onboarding.shouldPresent(seenRevision: Onboarding.seenRevision(in: defaults),
                                                context: context(.webSigning, regular: false)))
        // That launch registered the Safari agent and Sparkle; the decision already stands.
        defaults.set(true, forKey: "SUHasLaunchedBefore")
        defaults.set(Data(), forKey: "webBridgeAgent.registeredDefinition")
        Onboarding.classifyInstall(defaults: defaults)
        XCTAssertTrue(Onboarding.shouldPresent(seenRevision: Onboarding.seenRevision(in: defaults),
                                               context: context()))
    }

    func testMarkersMatchTheKeysTheAppWrites() {
        XCTAssertTrue(Onboarding.existingInstallMarkers.contains(AppSettings.storageKey))
        XCTAssertTrue(Onboarding.existingInstallMarkers.contains(ContainerDefaultApp.offeredVersionKey))
    }

    func testFreshOrDeferredGuideDoesNotAlsoOfferTheAssistantTip() {
        let defaults = MemoryUserDefaults()
        Onboarding.classifyInstall(defaults: defaults)
        XCTAssertEqual(defaults.object(forKey: Onboarding.assistantTipKey) as? Bool, false)
        defaults.set(true, forKey: "SUHasLaunchedBefore")
        Onboarding.classifyInstall(defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: Onboarding.assistantTipKey))
        Onboarding.markSeen(in: defaults)
        Onboarding.classifyInstall(defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: Onboarding.assistantTipKey))
    }

    func testUpgradeOffersTheAssistantTipUntilDismissed() {
        for hadGuide in [true, false] {
            let defaults = MemoryUserDefaults()
            if hadGuide {
                defaults.set(Onboarding.revision, forKey: Onboarding.seenRevisionKey)
            } else {
                defaults.set(true, forKey: "SUHasLaunchedBefore")
            }
            Onboarding.classifyInstall(defaults: defaults)
            XCTAssertTrue(defaults.bool(forKey: Onboarding.assistantTipKey))
            Onboarding.classifyInstall(defaults: defaults)
            XCTAssertTrue(defaults.bool(forKey: Onboarding.assistantTipKey))
            defaults.set(false, forKey: Onboarding.assistantTipKey)
            Onboarding.classifyInstall(defaults: defaults)
            XCTAssertFalse(defaults.bool(forKey: Onboarding.assistantTipKey))
        }
    }

    func testReplayingTheGuideRetiresTheAssistantTip() {
        let defaults = MemoryUserDefaults()
        defaults.set(true, forKey: Onboarding.assistantTipKey)
        OnboardingActions.live(defaults: defaults).presented()
        Onboarding.classifyInstall(defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: Onboarding.assistantTipKey))
    }

    func testPresenterHandsTheRequestToOneWindow() {
        let presenter = OnboardingPresenter()
        XCTAssertFalse(presenter.takePending())
        presenter.request()
        XCTAssertEqual(presenter.requestCount, 1)
        XCTAssertTrue(presenter.takePending())
        XCTAssertFalse(presenter.takePending(), "a second main window must not open it again")
    }

    // MARK: The .asice question is asked once

    func testFinderStepSilencesTheContainerQuestionForThisVersion() {
        let defaults = MemoryUserDefaults()
        func wouldAsk(version: String) -> Bool {
            ContainerDefaultApp.shouldOffer(isDefault: false, isRegularLaunch: true, isInstalledCopy: true,
                                            declined: defaults.bool(forKey: ContainerDefaultApp.declinedKey),
                                            offeredVersion: defaults.string(forKey: ContainerDefaultApp.offeredVersionKey),
                                            version: version)
        }
        XCTAssertTrue(wouldAsk(version: "1.29.0"))
        Onboarding.markContainerChoiceOffered(in: defaults, version: "1.29.0")
        XCTAssertFalse(wouldAsk(version: "1.29.0"))
        XCTAssertTrue(wouldAsk(version: "1.30.0"), "the next update may ask again, as before")
    }

    func testUnknownVersionRecordsNothing() {
        let defaults = MemoryUserDefaults()
        Onboarding.markContainerChoiceOffered(in: defaults, version: nil)
        XCTAssertNil(defaults.string(forKey: ContainerDefaultApp.offeredVersionKey))
    }

    func testLiveActionsRecordSeenAndOfferedInTheGivenDefaults() {
        let defaults = MemoryUserDefaults()
        let actions = OnboardingActions.live(defaults: defaults, bundle: .main)
        actions.presented()
        XCTAssertEqual(Onboarding.seenRevision(in: defaults), Onboarding.revision)
    }

    // MARK: Steps

    func testIPhoneLinkRequiresPublishedStoreIDAndNearbySigning() {
        XCTAssertNil(Onboarding.iPhoneStoreURL(id: nil, nearbyAvailable: true))
        XCTAssertNil(Onboarding.iPhoneStoreURL(id: "1234567890", nearbyAvailable: false))
        XCTAssertEqual(Onboarding.iPhoneStoreURL(id: "1234567890", nearbyAvailable: true)?.absoluteString,
                       "https://apps.apple.com/app/id1234567890")
    }

    func testIPhoneLinkRejectsMalformedStoreIDs() {
        for id in ["", "0", "01234", "+123", "-1", "123 ", "１２３", "123?test", "https://example.com"] {
            XCTAssertNil(Onboarding.iPhoneStoreURL(id: id, nearbyAvailable: true), id)
        }
    }

    func testChromeStepOnlyWithABrowserAndTheHost() {
        XCTAssertEqual(Onboarding.steps(chromium: .noBrowser, hasChromeHost: true),
                       [.welcome, .safari, .finder, .features])
        XCTAssertEqual(Onboarding.steps(chromium: .notInstalled(browsers: [.chrome]), hasChromeHost: false),
                       [.welcome, .safari, .finder, .features])
        XCTAssertEqual(Onboarding.steps(chromium: .notInstalled(browsers: [.chrome]), hasChromeHost: true),
                       [.welcome, .safari, .chrome, .finder, .features])
    }

    func testStepCompletion() {
        var status = OnboardingStatus()
        XCTAssertFalse(status.isComplete(.safari))
        status.safariExtension = .enabled
        XCTAssertTrue(status.isComplete(.safari))
        status.safariBridgeNeedsAttention = true
        XCTAssertFalse(status.isComplete(.safari))

        XCTAssertFalse(status.isComplete(.chrome))
        status.chromium = .needsUpdate(browsers: [.chrome])
        XCTAssertFalse(status.isComplete(.chrome))
        status.chromium = .installed(browsers: [.chrome])
        XCTAssertTrue(status.isComplete(.chrome))

        status.quickAction = .visible
        status.quickLook = .enabled
        XCTAssertTrue(status.isComplete(.finder))
        status.verifyService = .hiddenInFinder
        XCTAssertFalse(status.isComplete(.finder))
        status.verifyService = .available
        status.quickLook = .disabled
        XCTAssertFalse(status.isComplete(.finder))
    }

    // MARK: Finder readers

    func testVerifyServiceIsAvailableUntilThePersonSwitchesItOff() {
        XCTAssertEqual(VerifySignaturesService.visibility(statuses: [:]), .available)
        let key = "app.slovensko.chevron7 - Overiť podpisy v Chevron7 - verifySignatures"
        XCTAssertEqual(VerifySignaturesService.visibility(statuses: [
            key: ["presentation_modes": ["ContextMenu": 1, "ServicesMenu": 1]]]), .available)
        XCTAssertEqual(VerifySignaturesService.visibility(statuses: [
            key: ["presentation_modes": ["ContextMenu": 0, "ServicesMenu": 1]]]), .hiddenInFinder)
        XCTAssertEqual(VerifySignaturesService.visibility(statuses: [
            key: ["enabled_context_menu": false]]), .hiddenInFinder)
        // pbs may store the title decomposed.
        XCTAssertEqual(VerifySignaturesService.visibility(statuses: [
            key.decomposedStringWithCanonicalMapping: ["presentation_modes": ["ContextMenu": 0]]]), .hiddenInFinder)
        // Another service of the same app is not this one.
        XCTAssertEqual(VerifySignaturesService.visibility(statuses: [
            "(null) - Podpísať v Chevron7 - runWorkflowAsService": ["presentation_modes": ["ContextMenu": 0]]]),
                       .available)
    }

    func testQuickLookPreviewStateFromPluginkit() {
        let id = QuickLookExtensionRegistration.identifier
        XCTAssertEqual(QuickLookExtensionRegistration.previewState(pluginkitOutput: "     \(id)(1.28.0)\n"), .enabled)
        XCTAssertEqual(QuickLookExtensionRegistration.previewState(pluginkitOutput: "+    \(id)(1.28.0)\n"), .enabled)
        XCTAssertEqual(QuickLookExtensionRegistration.previewState(pluginkitOutput: "-    \(id)(1.28.0)\n"), .disabled)
        XCTAssertEqual(QuickLookExtensionRegistration.previewState(pluginkitOutput: ""), .notRegistered)
        XCTAssertEqual(QuickLookExtensionRegistration.previewState(pluginkitOutput: "     other.app.QuickLook(1.0)\n"),
                       .notRegistered)
    }

    // MARK: Copy

    func testFeatureCardsCoverTheTourWithoutDashes() {
        XCTAssertEqual(FeatureCard.all.map(\.id),
                       ["card-mobile", "form-preview", "visible-signature", "verify", "batch", "advocates"])
        for card in FeatureCard.all {
            XCTAssertFalse(card.text.contains("\u{2014}") || card.title.contains("\u{2014}"), card.id)
        }
        let advocates = FeatureCard.all.first { $0.id == "advocates" }?.text ?? ""
        XCTAssertTrue(advocates.contains("EZZK") && advocates.contains("Autorizácia SAK") && advocates.contains("AI"))
    }
}

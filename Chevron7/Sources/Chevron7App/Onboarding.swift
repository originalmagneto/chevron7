// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import Foundation
import Observation

/// The first-launch guide: the Safari extension, the Chrome extension, Finder and a short
/// tour of what the app does. It opens by itself once, on a regular launch of a new
/// install, and again whenever the person picks it from Settings ▸ Všeobecné or the Help
/// menu. Nothing in it switches anything on without a click.
enum Onboarding {
    /// Raised when the guide changes enough to be worth showing to everyone once more.
    static let revision = 1
    static let seenRevisionKey = "onboarding.seenRevision"
    static let assistantTipKey = "onboarding.showAssistantTip"

    /// What the launch was for, read once it has settled.
    struct LaunchContext: Equatable {
        var launchMode: AppLaunchMode
        /// False while a portal request keeps the app an accessory without a Dock icon.
        var isRegularApp: Bool
        /// Finder's Quick Action, its Services entry, Open With or a drop on the Dock icon
        /// brought documents: the person came to work on them.
        var openedDocuments: Bool
        /// A signature, a ZaKo authorization, a browser or integration request, or an EZZK
        /// submission is under way.
        var isBusy: Bool
    }

    /// Whether the guide opens by itself. Only a plain launch of a regular app that has
    /// not shown this revision yet, with no documents to open and no operation under way.
    static func shouldPresent(seenRevision: Int, context: LaunchContext) -> Bool {
        guard seenRevision < revision else { return false }
        return context.launchMode == .normal && context.isRegularApp
            && !context.openedDocuments && !context.isBusy
    }

    /// Keys a copy that ran before leaves in its defaults: Sparkle's first-launch flag, the
    /// main window's frame, the Safari agent's registration, the .asice question, the
    /// settings and the document lists. Any one of them means this is not a new install.
    static let existingInstallMarkers = [
        "SUHasLaunchedBefore",
        "NSWindow Frame SwiftUI.WindowGroup",
        "webBridgeAgent.registeredDefinition",
        ContainerDefaultApp.offeredVersionKey,
        "\(ProductIdentity.bundleIdentifier).settings.v1",
        "\(ProductIdentity.bundleIdentifier).signedDocuments.v1",
        "\(ProductIdentity.bundleIdentifier).recentDocuments.v1",
    ]

    static func isExistingInstall(_ defaults: UserDefaults) -> Bool {
        existingInstallMarkers.contains { defaults.object(forKey: $0) != nil }
    }

    /// Decides once, at the very start of the first launch of a version with the guide and
    /// before that launch writes any marker, whether this is a new install. A new install
    /// gets revision 0 recorded, so the guide still opens on a later regular launch even when
    /// the first one came from a portal or Finder; a copy that ran before counts the guide
    /// as seen and never opens it by itself. Later launches find the key and change nothing.
    static func classifyInstall(defaults: UserDefaults) {
        if defaults.object(forKey: seenRevisionKey) == nil {
            defaults.set(isExistingInstall(defaults) ? revision : 0, forKey: seenRevisionKey)
        }
        // Only upgrades need the tip. Decide before a new user sees the guide, even
        // when a portal launch defers that guide until a later launch.
        if defaults.object(forKey: assistantTipKey) == nil {
            defaults.set(seenRevision(in: defaults) >= revision, forKey: assistantTipKey)
        }
    }

    /// Settings ▸ Všeobecné starts the guide over: an open guide goes back to its first step.
    static let restartNotification = Notification.Name("app.slovensko.chevron7.onboarding.restart")

    static func seenRevision(in defaults: UserDefaults) -> Int {
        defaults.integer(forKey: seenRevisionKey)
    }

    /// Recorded when the guide is on screen, never for a launch that suppressed it.
    static func markSeen(in defaults: UserDefaults) {
        defaults.set(revision, forKey: seenRevisionKey)
        // The welcome page itself offers the instructions, also on manual replay.
        if defaults.bool(forKey: assistantTipKey) {
            defaults.set(false, forKey: assistantTipKey)
        }
    }

    /// The Finder step showed which app opens `.asice` and offered Chevron7: the question
    /// `ContainerDefaultApp` asks after an install or update stays quiet for this version.
    static func markContainerChoiceOffered(in defaults: UserDefaults, version: String?) {
        guard let version else { return }
        defaults.set(version, forKey: ContainerDefaultApp.offeredVersionKey)
    }

    enum Step: String, CaseIterable, Identifiable {
        case welcome, safari, chrome, finder, features

        var id: String { rawValue }
    }

    /// The steps in order. Chrome only when a Chromium browser is installed and this
    /// build carries the host it talks to.
    static func steps(chromium: ChromiumIntegration.Summary, hasChromeHost: Bool) -> [Step] {
        Step.allCases.filter { step in
            step != .chrome || (chromium != .noBrowser && hasChromeHost)
        }
    }

    /// Set Chevron7iPhoneStoreID in the Mac bundle only once the iPhone app is public.
    static func iPhoneStoreURL(id: String?, nearbyAvailable: Bool) -> URL? {
        guard nearbyAvailable, let id, let number = UInt64(id), number > 0,
              String(number) == id else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(id)")
    }
}

/// Asks a main window to open the guide; the first `RootView` to see the request takes it.
@MainActor
@Observable
final class OnboardingPresenter {
    private(set) var requestCount = 0
    @ObservationIgnored private var pending = false

    func request() {
        pending = true
        requestCount += 1
    }

    func takePending() -> Bool {
        defer { pending = false }
        return pending
    }
}

/// Whether Finder's context menu offers the service "Overiť podpisy v Chevron7".
enum FinderServiceVisibility: Equatable {
    /// No choice recorded: macOS offers it, as for every app service.
    case available
    /// Switched off in Keyboard ▸ Keyboard Shortcuts ▸ Services.
    case hiddenInFinder
}

enum VerifySignaturesService {
    static let menuTitle = "Overiť podpisy v Chevron7"
    static let message = "verifySignatures"

    /// `pbs` keeps the person's choice under "<bundle id> - <title> - <message>" once they
    /// changed it; until then there is no entry and the service is shown.
    static func visibility(statuses: [String: Any]) -> FinderServiceVisibility {
        let suffix = " - \(menuTitle) - \(message)".precomposedStringWithCanonicalMapping
        guard let entry = statuses.first(where: {
            $0.key.precomposedStringWithCanonicalMapping.hasSuffix(suffix)
        })?.value as? [String: Any] else { return .available }
        if let modes = entry["presentation_modes"] as? [String: Any] {
            return (modes["ContextMenu"] as? NSNumber)?.intValue == 0 ? .hiddenInFinder : .available
        }
        if let enabled = entry["enabled_context_menu"] as? NSNumber, !enabled.boolValue {
            return .hiddenInFinder
        }
        return .available
    }

    static func currentVisibility() -> FinderServiceVisibility {
        visibility(statuses: UserDefaults(suiteName: "pbs")?.dictionary(forKey: "NSServicesStatus") ?? [:])
    }
}

/// Whether Quick Look uses this app's preview of `.asice` containers.
enum QuickLookPreviewState: Equatable {
    case enabled
    /// Switched off in System Settings ▸ Login Items & Extensions.
    case disabled
    /// pluginkit does not list it: a development build without the preview, or not yet
    /// registered on this launch.
    case notRegistered
}

extension QuickLookExtensionRegistration {
    /// `pluginkit -m -i <id>` prints one line per registration, led by the election:
    /// "+" chosen, "-" switched off, a space when the person never decided (on by default).
    static func previewState(pluginkitOutput: String) -> QuickLookPreviewState {
        let marker = identifier + "("
        let lines = pluginkitOutput.split(whereSeparator: \.isNewline).filter { $0.contains(marker) }
        guard !lines.isEmpty else { return .notRegistered }
        let elections = lines.compactMap { $0.first(where: { !$0.isWhitespace }) }
        return elections.contains("-") && !elections.contains("+") ? .disabled : .enabled
    }

    static func currentPreviewState() async -> QuickLookPreviewState {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            process.arguments = ["-m", "-i", identifier]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return QuickLookPreviewState.notRegistered }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return previewState(pluginkitOutput: String(data: data, encoding: .utf8) ?? "")
        }.value
    }
}

/// Everything the guide shows about this Mac. A value, so previews and snapshots pass a
/// synthetic one and never read the real browsers, Finder or Safari.
struct OnboardingStatus: Equatable {
    var safariExtension: SafariExtensionStatus = .unknown
    /// The launchd agent the Safari extension reaches the app through needs a fix in Settings.
    var safariBridgeNeedsAttention = false
    var chromium: ChromiumIntegration.Summary = .noBrowser
    var hasChromeHost = false
    var hasChromeStore = false
    var iPhoneStoreURL: URL?
    var quickAction: QuickActionVisibility = .notInstalled
    var verifyService: FinderServiceVisibility = .available
    var quickLook: QuickLookPreviewState = .notRegistered
    var containerHandler: String?
    var containerIsDefault = false

    var steps: [Onboarding.Step] {
        Onboarding.steps(chromium: chromium, hasChromeHost: hasChromeHost)
    }

    /// A step whose integration is on; the guide then says Pokračovať instead of Preskočiť.
    func isComplete(_ step: Onboarding.Step) -> Bool {
        switch step {
        case .welcome, .features: true
        case .safari: safariExtension == .enabled && !safariBridgeNeedsAttention
        case .chrome: chromium.isCurrent
        case .finder: quickAction == .visible && verifyService == .available && quickLook != .disabled
        }
    }

    @MainActor
    static func live() async -> OnboardingStatus {
        var status = OnboardingStatus()
        status.safariExtension = await SafariExtensionState.current()
        switch WebBridgeAgentService.currentStatus() {
        case .enabled, .unsignedBuild: status.safariBridgeNeedsAttention = false
        default: status.safariBridgeNeedsAttention = true
        }
        status.chromium = ChromiumIntegration.currentSummary()
        status.hasChromeHost = ChromiumIntegration.hasHost
        status.hasChromeStore = ChromiumIntegration.storeURL != nil
        status.iPhoneStoreURL = Onboarding.iPhoneStoreURL(
            id: Bundle.main.object(forInfoDictionaryKey: "Chevron7iPhoneStoreID") as? String,
            nearbyAvailable: NearbyVerification.isAvailable
        )
        status.quickAction = FinderQuickActionService.currentVisibility()
        status.verifyService = VerifySignaturesService.currentVisibility()
        status.quickLook = await QuickLookExtensionRegistration.currentPreviewState()
        status.containerHandler = ContainerDefaultApp.currentHandlerName()
        status.containerIsDefault = ContainerDefaultApp.isDefault()
        return status
    }
}

/// What the guide's buttons do. The app passes the real integrations; snapshots pass
/// closures that change nothing.
struct OnboardingActions {
    var refresh: @MainActor () async -> OnboardingStatus
    /// Safari's extension settings; a message when Safari refused.
    var openSafariSettings: @MainActor () async -> String?
    /// Writes the Chrome host and opens the Chrome Web Store; a message when it failed.
    var addToChrome: @MainActor () -> String?
    /// System Settings ▸ Login Items & Extensions, where Finder and Quick Look extensions live.
    var openExtensionsSettings: @MainActor () -> Void
    /// Makes Chevron7 open `.asice`; a message when macOS refused.
    var makeContainerDefault: @MainActor () async -> String?
    /// The Finder step is on screen and offers the `.asice` choice.
    var containerChoiceOffered: @MainActor () -> Void
    /// The guide is on screen.
    var presented: @MainActor () -> Void

    @MainActor
    static func live(defaults: UserDefaults = .standard, bundle: Bundle = .main) -> OnboardingActions {
        OnboardingActions(
            refresh: { await OnboardingStatus.live() },
            openSafariSettings: { await SafariExtensionState.openSafariSettings() },
            addToChrome: { ChromiumIntegration.addFromStore() },
            openExtensionsSettings: { WebBridgeAgentService.openLoginItemsSettings() },
            makeContainerDefault: {
                do {
                    try await ContainerDefaultApp.makeDefault(bundle: bundle)
                    return nil
                } catch where ContainerDefaultApp.isCancellation(error) {
                    return nil
                } catch {
                    return "Predvolenú aplikáciu sa nepodarilo zmeniť: \(error.localizedDescription)"
                }
            },
            containerChoiceOffered: {
                Onboarding.markContainerChoiceOffered(
                    in: defaults, version: bundle.infoDictionary?["CFBundleShortVersionString"] as? String)
            },
            presented: { Onboarding.markSeen(in: defaults) })
    }

    /// Buttons that do nothing, for previews and snapshots.
    static func inert(_ status: OnboardingStatus) -> OnboardingActions {
        OnboardingActions(refresh: { status }, openSafariSettings: { nil }, addToChrome: { nil },
                          openExtensionsSettings: {}, makeContainerDefault: { nil },
                          containerChoiceOffered: {}, presented: {})
    }
}

enum OnboardingWindow {
    static let id = "onboarding"
    static let title = "Vitajte v Chevron7"
}

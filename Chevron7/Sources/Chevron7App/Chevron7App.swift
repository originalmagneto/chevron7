// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import OSLog
import SwiftUI
import Chevron7Kit
import Chevron7WebBridge

@MainActor
@Observable
final class Chevron7AppModel {
    let settingsStore: AppSettingsStore
    let recentDocumentStore: RecentDocumentStore
    let signingStore: SigningSessionStore
    let zakoStore: ZakoSessionStore
    let ezzkAccountController: EZZKAccountController
    let signedDocumentStore: SignedDocumentStore
    let integrationService: IntegrationService
    let webSigning: WebSigningCoordinator
    /// `chevron7://sign` links from Autogram Portal, signed in the web signing panel.
    let portalSigning: PortalSigningService
    /// Finder's Quick Action: signs files next to their sources from a small panel.
    let fileSigning: FileSigningCoordinator
    let cardReader: CardReaderStatus
    let updater: AppUpdater
    let externalOpen = ExternalDocumentOpen()
    /// A stored record-first conversion to open in ZaKo.
    let pendingConversionOpen = PendingConversionOpen()
    /// Opens the first-launch guide in a main window's place.
    let onboarding = OnboardingPresenter()
    /// Polls EZZK for record-first conversions waiting in the background and notifies.
    let recordFirstWatcher: RecordFirstWatcher
    /// Counts and announces unsigned documents from another device.
    let documentWatcher: DocumentWatcher
    private let recordFirstNotifier: RecordFirstNotifier

    init() {
        // First, before Sparkle, the Safari agent or a window writes anything this launch.
        Onboarding.classifyInstall(defaults: .standard)
        let settings = AppSettingsStore()
        let recentDocuments = RecentDocumentStore(settingsStore: settings)
        settingsStore = settings
        recentDocumentStore = recentDocuments
        ezzkAccountController = settings.ezzkAccountController
        signingStore = SigningSessionStore(
            signingProvider: settings.signingProvider,
            settingsStore: settings,
            recentDocumentStore: recentDocuments)
        let zakoSession = ZakoSessionStore(settingsStore: settings, exampleBank: settings.exampleBank)
        zakoSession.readerSlotsHaveCard = { await SmartcardSlotReader.anyCardPresent() }
        zakoStore = zakoSession
        let signedDocuments = SignedDocumentStore()
        signedDocumentStore = signedDocuments
        signingStore.signedDocumentStore = signedDocuments
        // Before the bridge can hand over a request: portal copies a crash left behind.
        WebSigningSignatureCheck.removeStaleCopies()
        webSigning = WebSigningCoordinator(settingsStore: settings, signedDocumentStore: signedDocuments)
        integrationService = IntegrationService(settingsStore: settings, coordinator: webSigning, signedDocuments: signedDocuments)
        cardReader = CardReaderStatus(
            discover: { [settings] in await settings.signingProvider.availableIdentities() },
            readCardATRs: { await SmartcardSlotReader.cardATRs() })
        let signing = signingStore
        let zako = zakoStore
        let browserSigning = webSigning
        let integrations = integrationService
        browserSigning.otherSigningIsBusy = { [weak signing, weak zako] in
            guard let signing, let zako else { return true }
            return signing.isSigning || signing.isResolvingCertificate
                || signing.batchPhase == .preflighting || signing.batchPhase == .signing
                || zako.isAuthorizing || zako.isResolvingCertificate
        }
        signing.externalSigningIsBusy = { [weak browserSigning, weak integrations, weak zako] in
            browserSigning?.pending != nil || browserSigning?.isWorking == true || integrations?.isBusy == true
                || zako?.isAuthorizing == true || zako?.isResolvingCertificate == true
        }
        zako.externalSigningIsBusy = { [weak browserSigning, weak integrations, weak signing] in
            browserSigning?.pending != nil || browserSigning?.isWorking == true || integrations?.isBusy == true
                || signing?.isSigning == true || signing?.isResolvingCertificate == true
                || signing?.batchPhase == .preflighting || signing?.batchPhase == .signing
        }
        let checker = settings.statusChecker
        let notifier = RecordFirstNotifier(open: pendingConversionOpen)
        recordFirstNotifier = notifier
        // Its own store, so the main window's queue and selection stay as they are.
        let files = FileSigningCoordinator(
            makeStore: {
                SigningSessionStore(signingProvider: settings.signingProvider, settingsStore: settings,
                                    recentDocumentStore: recentDocuments)
            },
            presenter: FileSigningPrompt(),
            notifier: notifier,
            history: signedDocuments)
        files.externalSigningIsBusy = { [weak browserSigning, weak signing, weak zako] in
            browserSigning?.pending != nil || browserSigning?.isWorking == true
                || signing?.isSigning == true || signing?.isResolvingCertificate == true
                || signing?.batchPhase == .preflighting || signing?.batchPhase == .signing
                || zako?.isAuthorizing == true || zako?.isResolvingCertificate == true
        }
        fileSigning = files
        integrations.fileSigning = files
        // One client for the app's life: an ephemeral session that never follows a redirect.
        let portalClient = PortalSigningClient(
            maximumDocumentBytes: min(50_000_000, WebSigningBridge.maximumPayloadBytes))
        let portal = PortalSigningService(
            allowedHosts: { PortalSigningLink.allowedHosts(configuredPortal: settings.settings.agpBaseURLValue) },
            isSigningBusy: { browserSigning.isBusy || integrations.isBusy || files.isBusy },
            fetch: { try await portalClient.fetchJob($0) },
            sign: { try await browserSigning.handle($0, origin: .portal) },
            upload: { try await portalClient.upload(signedBase64: $0, to: $1) },
            keepCopy: { try PortalSigningService.keepCopy($0, named: $1, in: settings.outputDirectory) })
        portalSigning = portal
        zako.recordFirstNotifier = notifier
        // ZaKo's own authorization of a conversion is never raced by the watcher.
        let watcher = RecordFirstWatcher(settingsStore: settings,
                                         isBusy: { [weak zako] id in zako?.recordFirstBusyID == id },
                                         notifier: notifier)
        recordFirstWatcher = watcher
        let cardWorkInProgress: @MainActor () -> Bool = {
            signing.isSigning || signing.isResolvingCertificate
                || signing.batchPhase == .preflighting || signing.batchPhase == .signing
                || zako.isAuthorizing || zako.isResolvingCertificate
                || browserSigning.pending != nil
                || integrations.isBusy
                // Also while the signed document is on its way back to the portal.
                || portal.isBusy
        }
        let documents = DocumentWatcher(notifier: notifier, isBusy: {
            cardWorkInProgress() || browserSigning.isWorking || browserSigning.isReadingCertificates || files.isBusy
        })
        documentWatcher = documents
        notifier.openDocuments = { [weak documents] in documents?.requestOpen() }
        // An update found in the background waits while a signature, a ZaKo
        // authorization, a browser request or an EZZK submission is under way.
        updater = AppUpdater(isBusy: { cardWorkInProgress() || checker.hasWorkInFlight })
        // Once the launch has settled, one of two things, never both: the first-launch
        // guide, which also offers the .asice choice, or else (after installing and after
        // each update) the question which app opens containers. The wait lets a Finder
        // open event that started the app arrive first. Same busy rule as the update
        // prompt, plus browser and integration requests.
        if AppLaunchMode.current == .normal {
            let onboarding = onboarding
            let integrationsBusy = integrationService
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                let context = Onboarding.LaunchContext(
                    launchMode: AppLaunchMode.current,
                    isRegularApp: NSApp.activationPolicy() == .regular,
                    openedDocuments: AppDelegate.openedDocumentsThisLaunch,
                    isBusy: cardWorkInProgress() || checker.hasWorkInFlight
                        || integrationsBusy.isBusy || browserSigning.isWorking)
                if Onboarding.shouldPresent(seenRevision: Onboarding.seenRevision(in: .standard), context: context) {
                    onboarding.request()
                    return
                }
                try? await Task.sleep(for: .seconds(1.5))
                await ContainerDefaultApp.offerIfNeeded(isBusy: { cardWorkInProgress() || checker.hasWorkInFlight })
            }
        }
        cardReader.onRefresh = {
            signing.applyReaderIdentities($0)
            // ZaKo's clause step gates the evidence number on the card, so it hears the reader too.
            zako.applyReaderIdentities($0)
        }
        cardReader.isPaused = {
            cardWorkInProgress() || browserSigning.isWorking || browserSigning.isReadingCertificates
        }
        cardReader.invalidateDiscovery = {
            (settings.signingProvider as? EngineBridgeSigningProvider)?.cardDidChange()
        }

        // Rows waiting for EZZK are sent and looked up every five minutes while a regular
        // Chevron7 runs (ruling R13); a web-signing launch starts the check only once the
        // app becomes regular. The process ending stops it.
        // Sparkle follows the same rule: a portal request must not raise an
        // update prompt, so a web-signing launch starts it only once the app
        // becomes regular. Each start checks for a new version right away.
        let appUpdater = updater
        checker.startIfAllowed(launchMode: AppLaunchMode.current, isRegularApp: false)
        // Record-first conversions follow the same rule: polled only in a regular Chevron7.
        if EZZKStatusChecker.shouldRun(launchMode: AppLaunchMode.current, isRegularApp: false) {
            watcher.start()
        }
        documents.startIfAllowed(launchMode: AppLaunchMode.current, isRegularApp: false)
        if AppLaunchMode.current != .webSigning {
            appUpdater.startIfNeeded()
        }
        let externalOpen = externalOpen
        AppDelegate.onOpenURLs = { externalOpen.receive($0) }
        AppDelegate.onPortalSigningURL = { PortalSigningPresenter.open($0, with: portal) }
        AppDelegate.onBecomeRegular = {
            checker.startIfAllowed(launchMode: AppLaunchMode.current, isRegularApp: true)
            watcher.start()
            documents.startIfAllowed(launchMode: AppLaunchMode.current, isRegularApp: true)
            appUpdater.startIfNeeded()
        }

        // Browser requests reach the app through the Safari extension or the
        // Chromium host and the launchd rendezvous; nothing signs without the
        // sheet this raises.
        let coordinator = webSigning
        WebBridgeListener.shared.setSignHandler { request, browser in
            guard await !integrations.isBusy else { throw WebSigningCoordinator.Failure.busy }
            return try await coordinator.handle(request, browser: browser)
        }
        WebBridgeListener.shared.setIntegrationHandler { data in
            await integrations.execute(data)
        }
    }
}

struct Chevron7CommandActions {
    let openDocument: () -> Void
    let addFiles: () -> Void
    let toggleSidebar: () -> Void
    /// Recent documents for the File menu; empty when the feature is off.
    let recentDocuments: [RecentDocumentStore.RecentDocument]
    let openRecent: (RecentDocumentStore.RecentDocument) -> Void
    let clearRecent: () -> Void
}

private struct Chevron7CommandActionsKey: FocusedValueKey {
    typealias Value = Chevron7CommandActions
}

private struct SaveUnsignedKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var chevron7CommandActions: Chevron7CommandActions? {
        get { self[Chevron7CommandActionsKey.self] }
        set { self[Chevron7CommandActionsKey.self] = newValue }
    }

    /// Opens the sheet in the window in front. Nil when its document cannot go to a client.
    @Entry var requestClientSignature: (() -> Void)?

    /// Stores the document of the window in front in Dokumenty. Nil when it cannot go there.
    var saveUnsigned: (() -> Void)? {
        get { self[SaveUnsignedKey.self] }
        set { self[SaveUnsignedKey.self] = newValue }
    }
}

@main
struct Chevron7App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = Chevron7AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .modifier(MacInkSyncService())
                .environment(model.ezzkAccountController)
                // Not .frame(minWidth:): it lowered the split view's own minimum and let
                // the window shrink until the columns could not fit (see MinimumSizeFloor).
                .minimumSizeFloor(width: MacOS27Layout.rootMinimumWidth, height: MacOS27Layout.rootMinimumHeight)
                .frame(idealWidth: 1320, idealHeight: 860)
        }
        .windowStyle(.automatic)
        .defaultSize(width: 1320, height: 860)
        // Finder's open events go to AppDelegate.application(_:open:), which opens a main
        // window only when none is visible. Without this the group opened another
        // window for every document opened from Finder, besides the delegate.
        .handlesExternalEvents(matching: [])
        // A portal request started the app: only the signing panel, no main window.
        .defaultLaunchBehavior(AppLaunchMode.current == .webSigning ? .suppressed : .automatic)
        // Window restoration would reopen the last main window despite the suppression.
        .restorationBehavior(AppLaunchMode.current == .webSigning ? .disabled : .automatic)
        .commands {
            Chevron7Commands(updater: model.updater)
        }

        // A regular window instead of the Settings scene: the Settings scene sizes
        // its window from the hosting view's preferred size and cannot be resized.
        Window("Nastavenia", id: SettingsWindow.id) {
            SettingsView(settingsStore: model.settingsStore, waitForLearningWrites: { await model.zakoStore.waitForBankWrites() })
                .environment(model.ezzkAccountController)
                .environment(\.checkForUpdates, model.updater.manualCheck)
                .modifier(MacInkSyncService())
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 900, height: 640)
        .windowResizability(.contentMinSize)
        // Opened only on request: with "Close windows when quitting an app" off, macOS restored
        // it at every launch when it was open at quit (F13, 2026-11-19).
        .restorationBehavior(.disabled)
        // The main group takes no external events, so SwiftUI handed a document opened
        // from Finder to this scene and the open showed Settings (F13, 2026-11-20).
        .handlesExternalEvents(matching: [])
        // The first-launch guide, also from Help ▸ Sprievodca Chevron7. One window however
        // many main windows are open; never restored and never the target of Finder's events.
        // The title bar is hidden so the midnight rail runs up under the window controls, as
        // the signing panel's header does; the title stays for Mission Control and VoiceOver.
        Window(OnboardingWindow.title, id: OnboardingWindow.id) {
            OnboardingWindowContent()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(OnboardingView.defaultSize)
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        Window("Trénovanie detektora", id: DetectorTrainingWindow.id) {
            DetectorTrainingView(settingsStore: model.settingsStore)
        }
        .defaultSize(width: 680, height: 600)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
    }
}

private struct Chevron7Commands: Commands {
    @FocusedValue(\.chevron7CommandActions) private var actions
    @FocusedValue(\.requestClientSignature) private var requestClientSignature
    @FocusedValue(\.saveUnsigned) private var saveUnsigned
    @Environment(\.openWindow) private var openWindow
    let updater: AppUpdater

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button {
                actions?.openDocument()
            } label: {
                Label("Otvoriť súbor…", systemImage: "doc.badge.plus")
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(actions == nil)

            Button {
                actions?.addFiles()
            } label: {
                Label("Pridať súbory…", systemImage: "plus.rectangle.on.folder")
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(actions == nil)

            if ClientSigningServices.bundled != nil {
                Button {
                    requestClientSignature?()
                } label: {
                    Label("Požiadať klienta o podpis…", systemImage: "person.badge.shield.checkmark")
                }
                .disabled(requestClientSignature == nil)
            }

            Button {
                saveUnsigned?()
            } label: {
                Label("Uložiť bez podpisu do Dokumentov", systemImage: "folder.badge.plus")
            }
            .disabled(saveUnsigned == nil)

            OpenSettingsButton(section: .signatures) {
                Label("Vizuálny podpis…", systemImage: SettingsSection.signatures.symbol)
            }
            .accessibilityIdentifier("mac.ink.open")

            Menu("Otvoriť nedávne") {
                let recents = actions?.recentDocuments ?? []
                if recents.isEmpty {
                    Text("Žiadne nedávne dokumenty")
                } else {
                    ForEach(recents) { entry in
                        Button {
                            actions?.openRecent(entry)
                        } label: {
                            Label(entry.displayName, systemImage: "doc")
                        }
                    }
                    Divider()
                    Button {
                        actions?.clearRecent()
                    } label: {
                        Label("Vymazať menu", systemImage: "trash")
                    }
                }
            }
            .disabled(actions == nil)
        }

        CommandGroup(after: .sidebar) {
            Button {
                actions?.toggleSidebar()
            } label: {
                Label("Zobraziť alebo skryť sidebar", systemImage: "sidebar.left")
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(actions == nil)
        }

        CommandGroup(after: .appInfo) {
            Button("Skontrolovať aktualizácie…") {
                updater.checkForUpdates()
            }
            .disabled(!updater.isConfigured)
        }

        CommandGroup(replacing: .appSettings) {
            OpenSettingsButton {
                Label("Nastavenia…", systemImage: "gearshape")
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .help) {
            Button {
                AppDelegate.becomeRegularApp()
                NotificationCenter.default.post(name: Onboarding.restartNotification, object: nil)
                openWindow(id: OnboardingWindow.id)
            } label: {
                Label("Sprievodca Chevron7…", systemImage: "sparkles")
            }
            Button {
                UserDefaults.standard.removeObject(forKey: VisualSignatureHint.seenKey)
            } label: {
                Label("Ukázať nápovedy znova", systemImage: "questionmark.bubble")
            }
            OpenSettingsButton(pane: .assistants) {
                Label("Pluginy pre Codex, Claude Code a MCP…", systemImage: SettingsPane.assistants.symbol)
            }
            Divider()
            Button {
                NSWorkspace.shared.open(AppLinks.donate)
            } label: {
                Label("Podporiť vývoj…", systemImage: "cup.and.saucer")
            }
        }
    }
}

/// Links the app opens in the browser.
enum AppLinks {
    /// Voluntary contributions. They pay for the Apple Developer Program
    /// membership, without which builds stay ad-hoc signed and Safari loads the
    /// extension only with Allow Unsigned Extensions re-enabled after every start.
    static let donate = URL(string: "https://buymeacoffee.com/chevron7")!
}

/// The quiet "Podporiť vývoj" row at the bottom of the main window's sidebar, next to
/// "Nastavenia": the Help menu's page, a plain label and a tooltip that says why. No
/// badge, animation or prompt.
enum SidebarDonateLink {
    static let url = AppLinks.donate
    static let title = "Podporiť vývoj"
    static let symbol = "cup.and.heat.waves.fill"
    /// The official yellow button image bundled by build_app.sh (Contents/Resources).
    static let buttonImageName = "BuyMeACoffee"
    /// Buy Me a Coffee's brand yellow (#FFDD00) with near-black text, as on the website's
    /// button; it reads the same in light and dark mode.
    static let brandYellow = (red: 1.0, green: 0xDD / 255.0, blue: 0.0)
    static let brandInk = (red: 0x0D / 255.0, green: 0x0C / 255.0, blue: 0x22 / 255.0)
    static let help =
        "Chevron7 je zadarmo. Príspevok cez Buy Me a Coffee pomáha platiť vývoj a podpisovanie aplikácie."
    static let accessibilityLabel = "Podporiť vývoj Chevron7 cez Buy Me a Coffee"
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // A portal request started the app: no Dock icon and no menu bar until the
        // person opens Chevron7 themselves.
        if AppLaunchMode.current == .webSigning {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Set before anything slow: a Services request that launched the app waits for it.
        NSApp.servicesProvider = FinderServicesProvider.shared
        FinderQuickActionService.installQuickAction()
        // The listener connects to the agent, so the agent is registered first.
        WebBridgeAgentService.retireAbandonedAgents()
        WebBridgeAgentService.ensureRegistered()
        WebBridgeListener.shared.start()
        DuplicateAppCopyMonitor.shared.refresh()
        // After installing and after each update: the space bar preview of containers, and
        // which app opens them. A portal launch does neither.
        QuickLookExtensionRegistration.ensureRegistered()
    }

    /// A client may be signing right now, and only this process can receive the result.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ClientSigningCoordinator.awaitsReturn else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Klient má dokument na podpis"
        alert.informativeText = "Ak Chevron7 ukončíte, podpísané PDF sa na tento Mac nevráti."
        alert.addButton(withTitle: "Čakať na podpis")
        alert.addButton(withTitle: "Ukončiť").hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    /// Set when Finder, the Dock or Services opened documents at launch: the person came to
    /// work on them, so the question about the default app waits for another launch.
    @MainActor static var openedDocumentsThisLaunch = false

    /// Finder's "Open With", a double click or a drop on the Dock icon: the
    /// documents open in the signing section of the main window. An Autogram Portal
    /// link goes to the signing panel, which raises itself, so it opens no main window.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for route in OpenedURLRoute.route(urls) {
                switch route {
                case .portalSigning(let url): Self.onPortalSigningURL?(url)
                case .documents(let documents): Self.openFromFinder(documents)
                }
            }
        }
    }

    /// Set by the app model: where `chevron7://sign` links from Autogram Portal go.
    @MainActor static var onPortalSigningURL: ((URL) -> Void)?

    /// Finder's open events and its "Overiť podpisy v Chevron7" service.
    @MainActor static func openFromFinder(_ urls: [URL]) {
        guard !ExternalDocumentOpen.acceptedURLs(urls).isEmpty else { return }
        openedDocumentsThisLaunch = true
        becomeRegularApp()
        openMainWindowIfNeeded(bringToFront: true)
        onOpenURLs?(urls)
        FileSigningPrompt.log.notice("Main window asked to open \(urls.count, privacy: .public) documents from Finder")
    }

    /// Set by the app model: where documents opened from Finder go.
    @MainActor static var onOpenURLs: (([URL]) -> Void)?

    /// The launch open event asks for an untitled main window; a web-signing launch
    /// shows only the signing panel.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        AppLaunchMode.current != .webSigning || NSApp.activationPolicy() == .regular
    }

    /// Dock, Finder or Spotlight while the app already runs: become a regular app,
    /// and let SwiftUI open the main window when none is visible.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.becomeRegularApp()
        Self.openMainWindowIfNeeded()
        return true
    }

    /// The main window scene is suppressed after a web-signing launch, so reopening
    /// does not bring one back by itself. The File > New Window command (⌘N) does.
    /// A minimized main window comes back instead of a second one, and a visible
    /// Settings window is not a main window.
    @MainActor
    static func openMainWindowIfNeeded(bringToFront: Bool = false) {
        let mainWindows = NSApp.windows.filter(isMainWindow)
        if let window = mainWindows.first(where: \.isVisible) {
            if bringToFront { window.makeKeyAndOrderFront(nil) }
            return
        }
        if let window = mainWindows.first(where: \.isMiniaturized) {
            window.deminiaturize(nil)
            return
        }
        guard let item = newWindowMenuItem(in: NSApp.mainMenu), let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    /// A window of the main `WindowGroup`, also while minimized (when `canBecomeMain` is
    /// false). SwiftUI gives every scene window an identifier and the `Window` scenes
    /// (Settings, detector training) their scene id; AppKit's own windows (Sparkle) and the
    /// web signing panel have none or are panels.
    @MainActor
    static func isMainWindow(_ window: NSWindow) -> Bool {
        guard let identifier = window.identifier?.rawValue, !(window is NSPanel) else { return false }
        return ![SettingsWindow.id, DetectorTrainingWindow.id, OnboardingWindow.id]
            .contains(identifier)
    }

    @MainActor
    private static func newWindowMenuItem(in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.keyEquivalent == "n", item.keyEquivalentModifierMask == .command, item.action != nil {
                return item
            }
            if let found = newWindowMenuItem(in: item.submenu) {
                return found
            }
        }
        return nil
    }

    /// Set by the app model: work that waits for a regular app (the EZZK status check).
    @MainActor static var onBecomeRegular: (() -> Void)?

    @MainActor
    static func becomeRegularApp() {
        onBecomeRegular?()
        guard NSApp.activationPolicy() != .regular else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
}

enum SettingsWindow {
    static let id = "settings"
}

/// The guide with the real integrations; closing it closes its window.
private struct OnboardingWindowContent: View {
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        OnboardingView(actions: .live()) { dismissWindow(id: OnboardingWindow.id) }
    }
}

/// Opens (or fronts) the settings window; replaces `SettingsLink` now that the
/// settings live in a regular `Window` scene.
struct OpenSettingsButton<Label: View>: View {
    @Environment(\.openWindow) private var openWindow
    /// The pane or section to show, or neither for the pane Settings remember.
    var pane: SettingsPane? = nil
    var section: SettingsSection? = nil
    /// For a sheet that has to go away first.
    var onOpen: () -> Void = {}
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button {
            onOpen()
            SettingsRoute.shared.requested = section.map(SettingsTarget.init(section:))
                ?? pane.map(SettingsTarget.init(pane:))
            AppDelegate.becomeRegularApp()
            openWindow(id: SettingsWindow.id)
        } label: {
            label()
        }
    }
}

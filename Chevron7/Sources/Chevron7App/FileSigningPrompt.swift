// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import Chevron7Kit
import OSLog
import SwiftUI

private final class FileSigningPanelDelegate: NSObject, NSWindowDelegate {
    private weak var coordinator: FileSigningCoordinator?

    init(coordinator: FileSigningCoordinator) {
        self.coordinator = coordinator
    }

    /// While the card signs, the close button asks to stop after the current document,
    /// and the panel stays to show what was signed.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            guard let coordinator, coordinator.phase == .signing else { return true }
            coordinator.cancel()
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { coordinator?.cancel() }
    }
}

/// Lowers the panel beneath the eID client's BOK window while one is on screen.
@MainActor
private final class FileSigningPanelHandoff: MiddlewareInputHandoff {
    weak var prompt: FileSigningPrompt?
    private var depth = 0
    /// Its own handoff: the panel orders itself beneath the BOK window and never takes
    /// activation back; the panel gives it to Finder when it closes.
    private let keyboardHandoff = EIDKeyboardHandoff(reclaimsActivation: false)
    private let position = EIDPanelPosition()

    func begin() {
        depth += 1
        guard depth == 1 else { return }
        keyboardHandoff.onEIDWindow = { [weak self] window in
            self?.position.update(self?.prompt?.panel, eidWindow: window)
        }
        keyboardHandoff.begin()
    }

    func end() {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0 else { return }
        keyboardHandoff.end()
        position.reset()
        guard let panel = prompt?.panel else { return }
        panel.level = .floating
        panel.orderFrontRegardless()
    }

    func reset() {
        depth = 0
        keyboardHandoff.reset()
        position.reset()
    }
}

/// Who gets the keyboard back when the Finder panel closes.
///
/// The panel itself does not activate Chevron7, but a click on it, or the eID client
/// handing activation back after the BOK, can leave Chevron7 (or the eID client) active
/// with no window once the panel is gone. Finder then ignored the keyboard until the
/// person clicked one of its windows (reported 2026-12-17).
enum FinderFocusReturn {
    /// - Parameters:
    ///   - requester: the app in front when the request arrived, normally Finder.
    ///   - running: the running apps now.
    ///   - frontmost: the app the system considers active now.
    ///   - isActive: whether Chevron7 holds activation now.
    /// - Returns: the pid to activate, or nil to leave activation alone (Finder still has
    ///   it, or the person switched to another app meanwhile).
    static func target(requester: WebSigningFocusReturn.App?, running: [WebSigningFocusReturn.App],
                       frontmost: WebSigningFocusReturn.App?, ownProcessIdentifier: pid_t,
                       isActive: Bool) -> pid_t? {
        guard let requester, requester.processIdentifier != ownProcessIdentifier,
              let current = running.first(where: { $0.processIdentifier == requester.processIdentifier }),
              !current.isTerminated,
              !EIDKeyboardHandoff.isEIDClient(executableURL: current.executableURL) else { return nil }
        if isActive { return current.processIdentifier }
        if let frontmost, frontmost.processIdentifier != requester.processIdentifier,
           EIDKeyboardHandoff.isEIDClient(executableURL: frontmost.executableURL) {
            return current.processIdentifier
        }
        return nil
    }
}

/// The Quick Action's panel: floating over Finder, with no main window and no Dock icon
/// after a launch the request started. A non-activating panel takes the keyboard for the
/// PIN without taking Finder's place as the active app, and gives it back when it closes.
@MainActor
final class FileSigningPrompt: FileSigningPresenting {
    fileprivate var panel: NSPanel?
    private var hosting: NSHostingView<FileSigningPanel>?
    /// The content's own height, as SwiftUI last reported it.
    private var contentHeight: CGFloat?
    private var delegate: FileSigningPanelDelegate?
    private let handoff = FileSigningPanelHandoff()
    /// The app in front when the request arrived; it gets the keyboard back.
    private var requester: NSRunningApplication?
    /// Timing marks for `scripts/measure-finder-signing.sh`; counts only, never names.
    static let log = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "finder-signing")

    init() {
        handoff.prompt = self
    }

    var middlewareInput: any MiddlewareInputHandoff { handoff }

    func show(coordinator: FileSigningCoordinator) {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        requester = frontmost?.processIdentifier == NSRunningApplication.current.processIdentifier ? nil : frontmost
        // The panel follows the content's height itself, on the next main-queue turn.
        // Sizing through `NSHostingController.preferredContentSize` let SwiftUI update
        // its graph inside AppKit's constraint pass; under the transparent title bar that
        // pass never settled, and AppKit ended the app with "more Update Constraints in
        // Window passes than there are views in the window" as the panel appeared.
        let hosting = NSHostingView(rootView: FileSigningPanel(coordinator: coordinator) { [weak self] height in
            self?.contentHeightChanged(height)
        })
        hosting.sizingOptions = []
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: FileSigningPanel.width, height: 420),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        panel.title = "Podpísať v Chevron7"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = hosting
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        let delegate = FileSigningPanelDelegate(coordinator: coordinator)
        panel.delegate = delegate
        self.delegate = delegate
        self.panel = panel
        self.hosting = hosting
        // The first layout reports the content's height, so the panel opens at its size.
        hosting.layoutSubtreeIfNeeded()
        applyContentHeight(animate: false)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        Self.log.notice("Finder signing panel shown for \(coordinator.documents.count, privacy: .public) PDFs")
    }

    func hide(returnFocus: Bool) {
        handoff.reset()
        // Before the panel closes, while it can still hand activation on.
        if returnFocus { returnActivationToRequester() }
        panel?.delegate = nil
        panel?.close()
        panel = nil
        hosting = nil
        contentHeight = nil
        delegate = nil
        requester = nil
    }

    private func contentHeightChanged(_ height: CGFloat) {
        guard height > 0, height != contentHeight else { return }
        contentHeight = height
        // Never resize inside the layout pass that reported the height.
        DispatchQueue.main.async { [weak self] in self?.applyContentHeight(animate: true) }
    }

    /// Fits the panel to the content, keeping its top edge where the person sees it.
    private func applyContentHeight(animate: Bool) {
        guard let panel, let hosting, let contentHeight else { return }
        // The hosting view fills the window, title bar included, and keeps the content
        // below it through its top safe area.
        let wanted = (contentHeight + hosting.safeAreaInsets.top).rounded(.up)
        let change = wanted - hosting.bounds.height
        guard abs(change) > 0.5 else { return }
        var frame = panel.frame
        frame.size.height += change
        frame.origin.y -= change
        if let visible = panel.screen?.visibleFrame, frame.minY < visible.minY {
            frame.origin.y = visible.minY
        }
        panel.setFrame(frame, display: true, animate: animate && panel.isVisible)
    }

    private func returnActivationToRequester() {
        let running = NSWorkspace.shared.runningApplications
        let pid = FinderFocusReturn.target(requester: requester.map(Self.snapshot),
                                           running: running.map(Self.snapshot),
                                           frontmost: NSWorkspace.shared.frontmostApplication.map(Self.snapshot),
                                           ownProcessIdentifier: NSRunningApplication.current.processIdentifier,
                                           isActive: NSApp.isActive)
        guard let pid, let app = running.first(where: { $0.processIdentifier == pid }) else { return }
        let accepted: Bool
        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
            accepted = app.activate(from: .current, options: [])
        } else {
            accepted = app.activate(options: [])
        }
        Self.log.notice("""
            Finder signing returned activation pid=\(pid, privacy: .public) \
            bundle=\(app.bundleIdentifier ?? "-", privacy: .public) accepted=\(accepted, privacy: .public)
            """)
    }

    private static func snapshot(_ app: NSRunningApplication) -> WebSigningFocusReturn.App {
        WebSigningFocusReturn.App(processIdentifier: app.processIdentifier,
                                  bundleIdentifier: app.bundleIdentifier,
                                  executableURL: app.executableURL,
                                  isTerminated: app.isTerminated)
    }
}

// MARK: - The panel

/// What the panel shows in each phase of `FileSigningCoordinator`: the brand band, the
/// documents as a batch with their state, the settings in use, and the actions.
struct FileSigningPanel: View {
    static let width: CGFloat = 540

    @Bindable var coordinator: FileSigningCoordinator
    /// Narrower only in the review renders that check a tight layout.
    var panelWidth: CGFloat = Self.width
    /// The content's ideal height whenever it changes, for the panel to follow.
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @FocusState private var pinFocused: Bool

    init(coordinator: FileSigningCoordinator, panelWidth: CGFloat = Self.width,
         onHeightChange: @escaping (CGFloat) -> Void = { _ in }) {
        self.coordinator = coordinator
        self.panelWidth = panelWidth
        self.onHeightChange = onHeightChange
    }

    var body: some View {
        VStack(spacing: 0) {
            Chevron7PromptHeader(title: title, iconSize: 48) { originPill }
            VStack(alignment: .leading, spacing: 14) {
                statusLine
                documentsCard
                if coordinator.phase == .confirming || coordinator.phase == .loadingCard {
                    settingsCard
                }
                if let decision = coordinator.failureDecision {
                    failureDecision(decision)
                }
                if let error = coordinator.errorText {
                    errorBanner(error)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 14)
            StickyActionBar { actions }
        }
        .frame(width: panelWidth)
        .chevronWorkspace()
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: coordinator.needsPIN) { _, needed in pinFocused = needed }
        .onAppear { pinFocused = coordinator.needsPIN }
    }

    // MARK: Header

    private var title: String {
        let count = coordinator.documents.count
        switch coordinator.phase {
        case .idle, .loadingCard, .confirming:
            return "Podpísať \(Self.documents(count))"
        case .preparing:
            return "Kontrola pred podpisom"
        case .signing:
            return coordinator.isStopping ? "Zastavuje sa po aktuálnom dokumente" : "Podpisuje sa \(Self.documents(count))"
        case .finished:
            let outcome = coordinator.outcome
            let signed = outcome?.signed.count ?? 0
            if outcome?.cancelled == true { return signed == 0 ? "Podpisovanie zastavené" : "Zastavené po \(signed) z \(count)" }
            if coordinator.unconfirmedCount > 0 { return "Výsledok podpisu treba overiť" }
            if signed == 0 { return "Nič sa nepodpísalo" }
            return signed == count ? "Podpísané: \(Self.documents(signed))" : "Podpísané \(signed) z \(count)"
        }
    }

    private var originPill: some View {
        let folder = coordinator.sourceFolderName
        return Chevron7PromptPill(symbol: "folder",
                                  emphasis: folder ?? "Finder",
                                  detail: "· podpis vedľa pôvodných súborov")
            .accessibilityLabel("Pôvod: Finder\(folder.map { ", priečinok \($0)" } ?? "")")
    }

    static func documents(_ count: Int) -> String {
        switch count {
        case 1: return "1 dokument"
        case 2...4: return "\(count) dokumenty"
        default: return "\(count) dokumentov"
        }
    }

    // MARK: Status and progress

    @ViewBuilder
    private var statusLine: some View {
        switch coordinator.phase {
        case .idle, .loadingCard:
            progressLine("Hľadám podpisovú kartu…")
        case .confirming:
            if coordinator.reviewsResolvedCertificate {
                Label("Karta je overená. Skontrolujte certifikát a výstupy a potvrďte podpis.",
                      systemImage: "checkmark.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(coordinator.documents.count == 1
                     ? "Skontrolujte dokument a nastavenie, potom potvrďte podpis."
                     : "Dokumenty sa podpíšu postupne, jeden po druhom, s rovnakým nastavením.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .preparing:
            progressLine(coordinator.asksForBOK
                         ? "Zadajte BOK v okne eID klienta. Kontrolujem dokumenty a kartu…"
                         : "Kontrolujem dokumenty a kartu…")
        case .signing:
            batchProgress
        case .finished:
            summary
        }
    }

    private var batchProgress: some View {
        let progress = coordinator.progress
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(signingDetail)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text("\(progress.done) z \(progress.total)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                .progressViewStyle(.linear)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Priebeh podpisovania")
        .accessibilityValue("\(progress.done) z \(progress.total) hotových. \(signingDetail)")
    }

    private var signingDetail: String {
        if coordinator.isStopping { return "Dokončuje sa rozpracovaný dokument, ďalšie sa nezačnú." }
        if coordinator.asksForBOK, coordinator.currentDocumentName != nil { return "BOK zadajte v okne eID klienta." }
        return coordinator.currentDocumentName.map { "Podpisuje sa \($0)" } ?? "Podpisuje sa…"
    }

    private var summary: some View {
        let outcome = coordinator.outcome
        let signed = outcome?.signed.count ?? 0
        // PDFs the check refused and the person left out are "Vynechané", as their rows say.
        let leftOut = coordinator.skipped.count + coordinator.setAside.count
        let failed = max((outcome?.failed.count ?? 0) - coordinator.setAside.count - coordinator.unconfirmedCount, 0)
        let notSigned = outcome?.files.filter { $0.state == .notSigned }.count ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    summaryMetrics(signed: signed, failed: failed, notSigned: notSigned, leftOut: leftOut)
                }
                VStack(alignment: .leading, spacing: 4) {
                    summaryMetrics(signed: signed, failed: failed, notSigned: notSigned, leftOut: leftOut)
                }
            }
            Text(summaryText(signed: signed, failed: failed, stopped: outcome?.cancelled == true))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Zhrnutie")
    }

    @ViewBuilder
    private func summaryMetrics(signed: Int, failed: Int, notSigned: Int, leftOut: Int) -> some View {
        metric("Podpísané", count: signed, tint: .green)
        if failed > 0 { metric("Zlyhalo", count: failed, tint: .red) }
        if coordinator.unconfirmedCount > 0 { metric("Nepotvrdené", count: coordinator.unconfirmedCount, tint: .orange) }
        if notSigned > 0 { metric("Nepodpísané", count: notSigned, tint: .orange) }
        if leftOut > 0 { metric("Vynechané", count: leftOut, tint: .secondary) }
    }

    private func metric(_ title: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text("\(title): \(count)")
                .font(.callout.weight(.medium).monospacedDigit())
        }
    }

    private func summaryText(signed: Int, failed: Int, stopped: Bool) -> String {
        var parts: [String] = []
        if signed > 0 { parts.append("Podpísané súbory sú vedľa pôvodných, nič sa neprepísalo.") }
        if stopped { parts.append("Po zastavení sa ďalšie dokumenty nezačali podpisovať.") }
        if coordinator.unconfirmedCount > 0 { parts.append("Pred novým podpisom overte nepotvrdené výsledky.") }
        if failed > 0 { parts.append("Dôvod je pri každom súbore, pri ktorom podpis zlyhal.") }
        if parts.isEmpty { parts.append("Pôvodné súbory zostali bez zmeny.") }
        return parts.joined(separator: " ")
    }

    private func progressLine(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Documents

    private var documentsCard: some View {
        let rows = coordinator.documents
        let others = coordinator.setAside + coordinator.skipped
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Dokumenty", systemImage: "doc.on.doc")
                    .labelStyle(ChevronSectionLabelStyle())
                Spacer()
                Text("\(rows.count + others.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Počet súborov")
            }
            .padding(.bottom, 8)
            ScrollView {
                let documents = Group {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, document in
                        VStack(alignment: .leading, spacing: 0) {
                            if index > 0 { Divider().padding(.leading, 40) }
                            documentRow(document)
                        }
                    }
                    ForEach(Array(others.enumerated()), id: \.offset) { index, file in
                        VStack(alignment: .leading, spacing: 0) {
                            if index > 0 || !rows.isEmpty { Divider().padding(.leading, 40) }
                            FileSigningRow(url: file.source, name: file.source.lastPathComponent, output: nil,
                                           state: .notSigned, stateLabel: "Vynechané", detail: file.message,
                                           detailIsError: false)
                        }
                    }
                }
                // Keep short lists at their natural height. Large batches already fill the viewport.
                if rows.count + others.count > 20 {
                    LazyVStack(alignment: .leading, spacing: 0) { documents }
                } else {
                    VStack(alignment: .leading, spacing: 0) { documents }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: 248)
            .fixedSize(horizontal: false, vertical: true)
        }
        .glassCard(padding: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dokumenty, \(rows.count + others.count) súborov")
    }

    private func documentRow(_ document: SigningSessionStore.SigningQueueItem) -> some View {
        let state = coordinator.rowState(for: document)
        let item = coordinator.batchItem(for: document)
        let detail: String?
        let isError: Bool
        switch state {
        case .failed, .unconfirmed:
            detail = item?.errorMessage
            isError = true
        case .notSigned:
            detail = coordinator.phase == .finished ? "Nezačalo sa podpisovať, súbor je bez zmeny." : nil
            isError = false
        default:
            detail = item?.stampNote
            isError = false
        }
        return FileSigningRow(url: document.url, name: document.displayName,
                              output: coordinator.outputName(for: document),
                              state: state, stateLabel: Self.stateLabel(state, phase: coordinator.phase),
                              detail: detail, detailIsError: isError,
                              reveal: state == .signed ? item?.outputURL.map { url in { coordinator.reveal([url]) } } : nil)
    }

    static func stateLabel(_ state: FileSigningCoordinator.RowState, phase: FileSigningCoordinator.Phase) -> String {
        switch state {
        case .waiting: return phase == .signing ? "Čaká" : "Pripravené"
        case .signing: return "Podpisuje sa"
        case .signed: return "Podpísané"
        case .failed: return "Zlyhalo"
        case .unconfirmed: return "Nepotvrdené"
        case .notSigned: return "Nepodpísané"
        }
    }

    // MARK: Settings

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Nastavenie podpisu", systemImage: "slider.horizontal.3")
                .labelStyle(ChevronSectionLabelStyle())
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                settingRow("Certifikát", symbol: "person.text.rectangle") { certificate }
                if coordinator.needsPIN, coordinator.store?.batchPhase != .ready {
                    settingRow("PIN", symbol: "key") { pinField }
                }
                settingRow("Formát", symbol: "doc.badge.gearshape") { Text(coordinator.formatDescription) }
                settingRow("Časová pečiatka", symbol: "clock.badge.checkmark") { Text(coordinator.timestampDescription) }
                settingRow("PDF/A", symbol: "archivebox") { Text(coordinator.pdfaDescription) }
                settingRow("Vizuálny podpis", symbol: "signature") {
                    Text(coordinator.stampDescription ?? "Bez vizuálneho podpisu")
                }
            }
            .font(.callout)
            if coordinator.asksForBOK {
                Label("BOK zadáte v okne eID klienta, ktoré sa otvorí po potvrdení.", systemImage: "keyboard")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Nastavenie je to, ktoré ste naposledy použili v Chevron7. Zmeníte ho v hlavnom okne.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .inspectorCard(padding: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Nastavenie podpisu")
    }

    private func settingRow<Value: View>(_ label: String, symbol: String,
                                         @ViewBuilder value: () -> Value) -> some View {
        GridRow {
            Label(label, systemImage: symbol)
                .labelStyle(SettingLabelStyle())
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.leading)
                .fixedSize()
            value()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var certificate: some View {
        if !coordinator.certificateChoices.isEmpty, coordinator.store?.batchPhase != .ready {
            Picker("Certifikát", selection: Binding(
                get: { coordinator.store?.selectedIdentityID ?? "" },
                set: { coordinator.chooseCertificate($0) })) {
                    ForEach(coordinator.certificateChoices) { identity in
                        Text(identity.label).tag(identity.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 300, alignment: .leading)
        } else if coordinator.phase == .loadingCard {
            Text("Hľadám kartu…").foregroundStyle(.secondary)
        } else {
            Text(coordinator.certificateLabel ?? "Žiadna karta v čítačke")
                .fontWeight(coordinator.certificateLabel == nil ? .regular : .medium)
        }
    }

    private var pinField: some View {
        VStack(alignment: .leading, spacing: 4) {
            SecureField("PIN karty", text: $coordinator.pin, prompt: Text("Zadajte PIN karty"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
                .focused($pinFocused)
                .onSubmit { Task { await coordinator.confirm() } }
                .accessibilityLabel("PIN podpisovej karty")
            Text("PIN sa použije iba na tento podpis a neukladá sa.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Problems

    private func failureDecision(_ decision: SigningSessionStore.BatchFailureDecisionRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(decision.displayName): \(decision.title)", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.red)
            Text(decision.errorMessage)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text("Pokračovať s ďalšími dokumentmi, alebo zastaviť? Podpísané súbory zostanú.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.red.opacity(0.18), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func errorBanner(_ error: String) -> some View {
        Label(error, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.red.opacity(0.18), lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Chyba")
            .accessibilityValue(error)
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        switch coordinator.phase {
        case .idle, .loadingCard, .confirming:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    documentActions
                    confirmationActions
                }
                VStack(alignment: .trailing, spacing: 8) {
                    documentActions
                    confirmationActions
                }
            }
        case .preparing:
            Spacer()
            Button("Zrušiť", role: .cancel) { coordinator.cancel() }
                .keyboardShortcut(.cancelAction)
                .help("Nič sa ešte nepodpísalo.")
        case .signing:
            Spacer()
            if coordinator.failureDecision != nil {
                Button("Zastaviť") { coordinator.decide(.stopBatch) }
                    .keyboardShortcut(.cancelAction)
                Button("Pokračovať s ďalšími") { coordinator.decide(.continueBatch) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(coordinator.isStopping ? "Zastavuje sa…" : stopTitle, role: .cancel) { coordinator.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(coordinator.isStopping)
                    .help("Rozpracovaný dokument sa dopodpisuje a uloží, ďalšie sa nezačnú.")
            }
        case .finished:
            if coordinator.outcome?.signed.isEmpty == false {
                Button { coordinator.revealOutputs() } label: {
                    Label("Ukázať vo Finderi", systemImage: "folder")
                }
            }
            Spacer()
            Button("Hotovo") { coordinator.finish() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var documentActions: some View {
        HStack(spacing: 12) {
            Button("Otvoriť v Chevron7") { coordinator.openInChevron7() }
                .help("Otvorí dokumenty v hlavnom okne, kde vložíte vizuálny podpis alebo podpíšete mobilom.")
            Spacer(minLength: 8)
            if coordinator.phase == .confirming, coordinator.selectedIdentity == nil {
                Button("Skúsiť znova") { Task { await coordinator.loadCard() } }
            }
        }
    }

    private var confirmationActions: some View {
        HStack(spacing: 12) {
            Button("Zrušiť", role: .cancel) { coordinator.cancel() }
                .keyboardShortcut(.cancelAction)
            if coordinator.canSetAsideBlockedFiles {
                Button { Task { await coordinator.setAsideBlockedFiles() } } label: {
                    Label("Podpísať ostatné", systemImage: "signature")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                Button { Task { await coordinator.confirm() } } label: {
                    Label(primaryTitle, systemImage: "signature")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!coordinator.canConfirm)
            }
        }
        .fixedSize()
    }

    private var primaryTitle: String {
        guard coordinator.primaryTitle == "Podpísať" else { return coordinator.primaryTitle }
        let count = coordinator.documents.count
        return count == 1 ? "Podpísať" : "Podpísať \(Self.documents(count))"
    }

    private var stopTitle: String {
        coordinator.documents.count == 1 ? "Zastaviť" : "Zastaviť po tomto dokumente"
    }
}

/// A settings label with its symbol in a fixed column, as in the main window's lists.
private struct SettingLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
                .frame(width: 16)
                .accessibilityHidden(true)
            configuration.title
        }
    }
}

/// One file of the batch: its Finder icon, its name, the output it gets, and its state.
private struct FileSigningRow: View {
    let url: URL
    let name: String
    let output: String?
    let state: FileSigningCoordinator.RowState
    let stateLabel: String
    var detail: String?
    var detailIsError = false
    var reveal: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .opacity(state == .notSigned ? 0.5 : 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(state == .notSigned ? .secondary : .primary)
                if let output, state != .notSigned, state != .failed, state != .unconfirmed {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.down.right")
                            .accessibilityHidden(true)
                        Text(output)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Výstup \(output)")
                }
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(detailIsError ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                badge
                if let reveal {
                    Button(action: reveal) {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Ukázať výstup vo Finderi")
                    .accessibilityLabel("Ukázať výstup dokumentu \(name) vo Finderi")
                }
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Dokument \(name)")
        .accessibilityValue([stateLabel, output.map { "výstup \($0)" }, detail].compactMap { $0 }.joined(separator: ", "))
    }

    private var badge: some View {
        HStack(spacing: 4) {
            switch state {
            case .signing:
                ProgressView().controlSize(.mini)
            default:
                Image(systemName: symbol)
            }
            Text(stateLabel)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.12), in: Capsule())
        .fixedSize()
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch state {
        case .waiting: "clock"
        case .signing: "signature"
        case .signed: "checkmark.circle.fill"
        case .failed, .unconfirmed: "exclamationmark.triangle.fill"
        case .notSigned: "minus.circle"
        }
    }

    private var tint: Color {
        switch state {
        case .waiting: .secondary
        case .signing: .accentColor
        case .signed: .green
        case .failed: .red
        case .unconfirmed: .orange
        case .notSigned: .secondary
        }
    }
}

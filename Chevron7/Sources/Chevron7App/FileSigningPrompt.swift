// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import OSLog
import SwiftUI

private final class FileSigningPanelDelegate: NSObject, NSWindowDelegate {
    private weak var coordinator: FileSigningCoordinator?

    init(coordinator: FileSigningCoordinator) {
        self.coordinator = coordinator
    }

    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { coordinator?.cancel() }
    }
}

/// Lowers the panel beneath the eID client's BOK window while the engine waits for it.
@MainActor
private final class FileSigningPanelHandoff: MiddlewareInputHandoff {
    weak var prompt: FileSigningPrompt?
    private var depth = 0
    /// Its own handoff: the panel orders itself beneath the BOK window and never takes
    /// activation back from Finder.
    private let keyboardHandoff = EIDKeyboardHandoff(reclaimsActivation: false)

    func begin() {
        depth += 1
        guard depth == 1 else { return }
        prompt?.panel?.level = .normal
        keyboardHandoff.onKeyboardWindow = { [weak self] window in
            self?.prompt?.panel?.order(.below, relativeTo: window)
        }
        keyboardHandoff.begin()
    }

    func end() {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0 else { return }
        keyboardHandoff.end()
        guard let panel = prompt?.panel else { return }
        panel.level = .floating
        panel.orderFrontRegardless()
    }

    func reset() {
        depth = 0
        keyboardHandoff.reset()
    }
}

/// The Quick Action's panel: small, floating over Finder, with no main window and no Dock
/// icon after a launch the request started. A non-activating panel takes the keyboard for
/// the PIN without taking Finder's place as the active app.
@MainActor
final class FileSigningPrompt: FileSigningPresenting {
    fileprivate var panel: NSPanel?
    private var delegate: FileSigningPanelDelegate?
    private let handoff = FileSigningPanelHandoff()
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
        let controller = NSHostingController(rootView: FileSigningPanel(coordinator: coordinator))
        controller.sizingOptions = [.preferredContentSize]
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: FileSigningPanel.width, height: 320),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        panel.title = "Podpísať v Chevron7"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentViewController = controller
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
        panel.layoutIfNeeded()
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        Self.log.notice("Finder signing panel shown for \(coordinator.documents.count, privacy: .public) PDFs")
    }

    func hide() {
        handoff.reset()
        panel?.delegate = nil
        panel?.close()
        panel = nil
        delegate = nil
    }
}

/// What the panel shows in each phase of `FileSigningCoordinator`.
struct FileSigningPanel: View {
    static let width: CGFloat = 520

    @Bindable var coordinator: FileSigningCoordinator
    @FocusState private var pinFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            files
            switch coordinator.phase {
            case .idle, .loadingCard:
                progress("Hľadám podpisovú kartu…")
            case .confirming:
                options
            case .preparing:
                progress(coordinator.asksForBOK
                         ? "Zadajte BOK v okne eID klienta. Kontrolujem dokumenty a kartu…"
                         : "Kontrolujem dokumenty a kartu…")
            case .signing:
                signing
            case .finished:
                finished
            }
            if let error = coordinator.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(.horizontal, 22)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(width: Self.width, alignment: .leading)
        .onChange(of: coordinator.needsPIN) { _, needed in pinFocused = needed }
        .onAppear { pinFocused = coordinator.needsPIN }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "signature")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 40, height: 40)
                .background(.tint.opacity(0.12), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text("Z Findera, bez otvorenia hlavného okna")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var title: String {
        switch coordinator.phase {
        case .finished:
            let count = coordinator.outcome?.signed.count ?? 0
            return count == 0 ? "Nič sa nepodpísalo" : "Podpísané: \(Self.documents(count))"
        default:
            return "Podpísať \(Self.documents(coordinator.documents.count))"
        }
    }

    static func documents(_ count: Int) -> String {
        switch count {
        case 1: return "1 dokument"
        case 2...4: return "\(count) dokumenty"
        default: return "\(count) dokumentov"
        }
    }

    // MARK: Files

    private var files: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(coordinator.documents) { document in
                    fileRow(document)
                }
                ForEach(coordinator.setAside + coordinator.skipped, id: \.source) { file in
                    FileSigningRow(name: file.source.lastPathComponent, symbol: "minus.circle",
                                   tint: .secondary, detail: file.message, detailIsError: false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 190)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func fileRow(_ document: SigningSessionStore.SigningQueueItem) -> some View {
        let item = coordinator.batchItems.first { $0.id == document.id }
        switch item?.state {
        case .signed:
            FileSigningRow(name: document.displayName, symbol: "checkmark.circle.fill", tint: .green,
                           detail: item?.outputURL.map { "Uložené ako \($0.lastPathComponent)" })
        case .failed:
            FileSigningRow(name: document.displayName, symbol: "exclamationmark.triangle.fill", tint: .red,
                           detail: item?.errorMessage, detailIsError: true)
        case .signing:
            FileSigningRow(name: document.displayName, symbol: nil, tint: .accentColor,
                           detail: item?.plannedOutputLabel.map { "Vytvorí \($0)" })
        case .skipped, .cancelled:
            FileSigningRow(name: document.displayName, symbol: "minus.circle", tint: .secondary,
                           detail: "Nepodpísané")
        case .pending, nil:
            FileSigningRow(name: document.displayName, symbol: "doc.richtext", tint: .secondary,
                           detail: item?.plannedOutputLabel.map { "Vytvorí \($0)" })
        }
    }

    // MARK: Confirmation

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
                optionRow("Formát", coordinator.formatDescription)
                optionRow("Časová pečiatka", coordinator.timestampDescription)
                optionRow("PDF/A", coordinator.pdfaDescription)
                if let stamp = coordinator.stampDescription {
                    optionRow("Pečiatka", stamp)
                }
                GridRow {
                    Text("Certifikát").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    certificate
                }
                optionRow("Výstup", coordinator.outputDescription)
                if coordinator.needsPIN, coordinator.store?.batchPhase != .ready {
                    GridRow {
                        Text("PIN").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            SecureField("PIN karty", text: $coordinator.pin)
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
                }
            }
            .font(.callout)
            if coordinator.asksForBOK {
                Text("BOK zadáte v okne eID klienta, ktoré sa otvorí po potvrdení.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if coordinator.reviewsResolvedCertificate {
                Text("Karta je overená. Skontrolujte certifikát a výstupy a potvrďte podpis.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Voľby sú tie, ktoré ste naposledy použili v Chevron7.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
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
                .frame(maxWidth: 320, alignment: .leading)
        } else {
            Text(coordinator.certificateLabel ?? "Žiadna karta v čítačke")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func optionRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Signing and result

    private var signing: some View {
        VStack(alignment: .leading, spacing: 10) {
            let items = coordinator.batchItems
            let done = items.filter { $0.state == .signed || $0.state == .failed }.count
            ProgressView(value: Double(done), total: Double(max(items.count, 1))) {
                Text(coordinator.asksForBOK ? "Podpisujem… BOK zadajte v okne eID klienta." : "Podpisujem…")
                    .font(.callout)
            }
            if let decision = coordinator.failureDecision {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(decision.displayName) sa nepodpísal: \(decision.errorMessage)")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Zastaviť") { coordinator.decide(.stopBatch) }
                        Button("Pokračovať s ďalšími") { coordinator.decide(.continueBatch) }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(10)
                .background(.red.opacity(0.08), in: .rect(cornerRadius: 8))
            }
        }
    }

    private var finished: some View {
        VStack(alignment: .leading, spacing: 6) {
            let outcome = coordinator.outcome
            if let outcome, !outcome.failed.isEmpty {
                Text("Nepodpísané: \(Self.documents(outcome.failed.count)). Dôvod je pri súbore.")
                    .font(.callout)
            }
            if let outcome, !outcome.signed.isEmpty {
                Text("Podpísané súbory sú vedľa pôvodných.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        HStack {
            switch coordinator.phase {
            case .idle, .loadingCard, .confirming:
                Button("Otvoriť v Chevron7") { coordinator.openInChevron7() }
                    .help("Otvorí dokumenty v hlavnom okne, kde zvolíte miesto pečiatky alebo podpis mobilom.")
                Spacer()
                if coordinator.phase == .confirming, coordinator.selectedIdentity == nil {
                    Button("Skúsiť znova") { Task { await coordinator.loadCard() } }
                }
                Button("Zrušiť", role: .cancel) { coordinator.cancel() }
                    .keyboardShortcut(.cancelAction)
                if coordinator.canSetAsideBlockedFiles {
                    Button("Podpísať ostatné") { Task { await coordinator.setAsideBlockedFiles() } }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(coordinator.primaryTitle) { Task { await coordinator.confirm() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!coordinator.canConfirm)
                }
            case .preparing, .signing:
                Spacer()
                Button("Zastaviť", role: .cancel) { coordinator.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .help("Rozpracovaný podpis sa neuloží. Už uložené súbory zostanú.")
            case .finished:
                if coordinator.outcome?.signed.isEmpty == false {
                    Button("Zobraziť vo Finderi") { coordinator.revealOutputs() }
                }
                Spacer()
                Button("Hotovo") { coordinator.finish() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct FileSigningRow: View {
    let name: String
    let symbol: String?
    let tint: Color
    var detail: String?
    var detailIsError = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(tint)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 16)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(detailIsError ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

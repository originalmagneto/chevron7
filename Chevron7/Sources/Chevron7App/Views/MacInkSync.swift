// SPDX-License-Identifier: EUPL-1.2
import Chevron7Kit
import SwiftUI

/// What the Settings row shows about the exchange of graphic signatures with the phone.
struct InkSyncState: Equatable {
    enum Folder: Equatable {
        case none, unavailable
        /// `besideDocuments`: the iCloud folder, where the images lie next to the documents.
        case connected(name: String, besideDocuments: Bool)
    }
    enum Failure: Equatable { case shared, downloading, unreachable, other }
    enum Outcome: Equatable {
        case checked(SignatureLibrarySync.Report, Date)
        case failed(Failure)
    }

    var folder: Folder
    var isOn = false
    var isRunning = false
    var outcome: Outcome?

    static func folder(for bookmark: Data) -> Folder {
        guard !bookmark.isEmpty else { return .none }
        guard let url = try? PhoneOutputFolder.resolve(bookmark) else { return .unavailable }
        return .connected(name: PhoneOutputFolder.displayName(for: url), besideDocuments: PhoneOutputFolder.keepsInkBeside(url))
    }
}

@MainActor @Observable
final class MacInkProgress {
    static let shared = MacInkProgress()
    private(set) var running = false
    private var last: (key: String, outcome: InkSyncState.Outcome)?
    var requestID = UUID()

    /// Only the outcome of the folder that is connected now.
    func outcome(for selection: PhoneFolderSelection) -> InkSyncState.Outcome? {
        last?.key == selection.consent ? last?.outcome : nil
    }

    /// The only way to turn the exchange on.
    func consent(to folder: Data, library: SignatureLibrarySync = .shared) async throws -> String {
        try await library.keepEarlierDeletionsHere(before: folder)
        return SignatureLibrarySync.key(for: folder)
    }

    func refresh(_ selection: PhoneFolderSelection, library: SignatureLibrarySync = .shared,
                 whileCurrent: () -> Bool) async {
        let bookmark = selection.bookmark
        guard !bookmark.isEmpty, !Task.isCancelled, whileCurrent() else { return }
        try? await PhoneOutputFolder.prepare(bookmark)
        guard selection.syncsInk, !running, !Task.isCancelled, whileCurrent() else { return }
        running = true
        defer { running = false }
        let outcome: InkSyncState.Outcome
        do {
            let result = try await library.synchronize(in: bookmark, protecting: SignaturePlacementState.activeArtwork)
            if result.changed {
                NotificationCenter.default.post(name: SignatureAssetStore.libraryChanged, object: nil)
            }
            outcome = .checked(result, Date())
        } catch InkExchange.Problem.shared { outcome = .failed(.shared) }
        catch InkExchange.Problem.downloading { outcome = .failed(.downloading) }
        catch InkExchange.Problem.unreachable { outcome = .failed(.unreachable) }
        catch { outcome = .failed(.other) }
        guard !Task.isCancelled, whileCurrent() else { return }
        last = (selection.consent, outcome)
    }
}

/// Prime iCloud for PDF copies even when the separate artwork consent is off.
struct MacInkSyncService: ViewModifier {
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @AppStorage("phoneOutput.inkConsent") private var consent = ""
    @Environment(\.scenePhase) private var phase
    @State private var progress = MacInkProgress.shared

    private struct Refresh: Equatable {
        let selection: PhoneFolderSelection
        let requestID: UUID
    }

    private var active: Refresh? {
        guard PhoneSync.isAvailable, phase == .active, !bookmark.isEmpty else { return nil }
        return Refresh(selection: .init(bookmark: bookmark, consent: consent), requestID: progress.requestID)
    }

    func body(content: Content) -> some View {
        content
            .task(id: active) {
                guard let request = active else { return }
                while !Task.isCancelled, active == request {
                    await progress.refresh(request.selection) { active == request }
                    guard request.selection.syncsInk || request.selection.automatic else { return }
                    try? await Task.sleep(for: .seconds(20))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: SignatureAssetStore.libraryChanged)) { _ in
                guard active?.selection.syncsInk == true, !progress.running else { return }
                progress.requestID = UUID()
            }
    }
}

/// The choice of a signature while signing. The library itself is managed in Settings.
struct SignatureArtworkPicker: View {
    let state: SignaturePlacementState
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @AppStorage("phoneOutput.inkConsent") private var consent = ""

    var body: some View {
        VisibleAppearanceInspector(state: state, syncsWithPhone: PhoneSync.isAvailable
            && PhoneFolderSelection(bookmark: bookmark, consent: consent).syncsInk)
        OpenSettingsButton(section: .signatures) { Text("Spravovať grafické podpisy…") }
            .buttonStyle(.link)
            .controlSize(.small)
    }
}

/// The row under the gallery in Settings. Connecting a folder for Dokumenty never turns this on.
struct SignatureSyncRow: View {
    let state: InkSyncState
    let turn: (Bool) -> Void
    let checkNow: () -> Void
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .connected = state.folder {
                Toggle("Synchronizovať s iPhonom a iPadom", isOn: Binding(
                    get: { state.isOn }, set: { if $0 { asking = true } else { turn(false) } }))
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings.signature.sync")
            } else {
                Text("Synchronizácia s iPhonom a iPadom")
            }
            if let text = status {
                Label(text, systemImage: problem ? "exclamationmark.triangle.fill" : "info.circle")
                    .labelStyle(StatusLineStyle(warns: problem))
            }
            if state.isOn, case .connected = state.folder {
                HStack(spacing: 8) {
                    Button("Skontrolovať teraz", action: checkNow)
                        .controlSize(.small)
                        .disabled(state.isRunning)
                    if state.isRunning { ProgressView().controlSize(.small) }
                }
            }
            if offersFolder { DocumentFolderButtons(offersCloud: !besideDocuments) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alert("Synchronizovať grafické podpisy?", isPresented: $asking) {
            Button("Zapnúť synchronizáciu") { turn(true) }
            Button("Zrušiť", role: .cancel) {}
        } message: { Text(Self.consent(for: state.folder)) }
    }

    /// The images cannot be used where they are: the person can connect another private folder.
    private var offersFolder: Bool {
        switch state.folder {
        case .none, .unavailable: true
        case .connected: state.isOn && (state.outcome == .failed(.unreachable) || state.outcome == .failed(.shared))
        }
    }

    private var besideDocuments: Bool {
        if case .connected(_, true) = state.folder { true } else { false }
    }

    private var problem: Bool {
        if state.folder == .unavailable { return true }
        guard state.isOn, case .failed(let failure) = state.outcome else { return false }
        return failure != .downloading
    }

    private var status: String? { Self.status(for: state) }

    static func status(for state: InkSyncState) -> String? {
        let beside: Bool
        switch state.folder {
        case .none: return "Najprv pripojte priečinok, ktorý používate na iPhone. Používajú ho aj Dokumenty."
        case .unavailable: return "Priečinok nie je dostupný. Pripojte ho znova."
        case .connected(_, let besideDocuments): beside = besideDocuments
        }
        guard state.isOn else { return "Vypnuté. Nové obrázky zostávajú iba na tomto Macu." }
        switch state.outcome {
        case nil: return nil
        case .checked(let report, let date):
            var lines = ["Skontrolované o \(date.formatted(date: .omitted, time: .shortened)), počet podpisov: \(report.count)."]
            if report.skipped > 0 { lines.append("Neprenesené obrázky, ktoré zostávajú iba tu: \(report.skipped).") }
            if report.deferred > 0 { lines.append("Odstránené na inom zariadení, tu ponechané: \(report.deferred).") }
            if report.kept > 0 { lines.append("Odstránené na tomto Macu, na iných zariadeniach ponechané: \(report.kept).") }
            return lines.joined(separator: "\n")
        case .failed(.shared):
            return "Priečinok s niekým zdieľate, synchronizácia sa zastavila. Už uložené obrázky v ňom zostali. Zrušte zdieľanie alebo pripojte iný priečinok."
        case .failed(.downloading): return "Čaká sa na stiahnutie z iCloudu."
        case .failed(.unreachable):
            return beside
                ? "Mac sa nedostane k obrázkom podpisov v iCloude, hoci Dokumenty fungujú. Na Macu aj iPhone pripojte rovnaký vlastný priečinok. Zmení sa tým aj priečinok pre Dokumenty."
                : "Obrázky podpisov sa v pripojenom priečinku nedajú otvoriť. Skontrolujte prístup alebo pripojte iný priečinok."
        case .failed(.other): return "Synchronizáciu sa nepodarilo dokončiť. Obrázky na tomto Macu zostali uložené."
        }
    }

    static func consent(for folder: InkSyncState.Folder) -> String {
        let common = "Na iPhone budú jednofarebné, originály na Macu sa nezmenia. Odstránenie sa prejaví na všetkých zariadeniach. Vypnutím sa uložené kópie nevymažú."
        guard case .connected(let name, let beside) = folder, !beside else {
            return "Všetky obrázky podpisov z tohto Macu sa uložia do vášho iCloudu a zobrazia sa na iPhone a iPade, kde synchronizáciu zapnete. " + common
        }
        return "Všetky obrázky podpisov z tohto Macu sa uložia do priečinka „\(name)“ a zobrazia sa na iPhone a iPade, kde synchronizáciu zapnete. \(common) Kto má k priečinku prístup, môže obrázky skopírovať aj odstrániť. Použite priečinok, ktorý s nikým nezdieľate."
    }
}

private struct StatusLineStyle: LabelStyle {
    let warns: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if warns { configuration.icon.foregroundStyle(.orange) }
            configuration.title.foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

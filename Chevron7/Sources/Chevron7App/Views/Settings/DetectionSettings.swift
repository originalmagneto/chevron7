// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import FoundationModels
import SwiftUI
import UniformTypeIdentifiers

enum AIPromptPreset: String, CaseIterable, Identifiable {
    case legalDocuments = "Právne dokumenty"
    case conservativeReview = "Konzervatívna kontrola"
    case signaturesAndInitials = "Podpisy a parafy"
    case stampsAndEmbossedElements = "Pečiatky a reliéfne prvky"
    case customPrompt = "Vlastný prompt"

    var id: String { rawValue }

    var promptText: String? {
        switch self {
        case .legalDocuments:
            return LLMVisionParser.systemPrompt
        case .conservativeReview:
            return LLMVisionParser.systemPrompt
                + "\nBuď pri klasifikácii mimoriadne konzervatívny a prvok vynechaj pri akejkoľvek neistote."
        case .signaturesAndInitials:
            return LLMVisionParser.systemPrompt
                + "\nZameraj sa najmä na každý fyzicky viditeľný podpis alebo parafu."
        case .stampsAndEmbossedElements:
            return LLMVisionParser.systemPrompt
                + "\nZameraj sa najmä na každý fyzicky viditeľný výskyt pečiatky alebo reliéfneho prvku."
        case .customPrompt:
            return nil
        }
    }
}

/// The learning card's bank counts as a small grid: one cell per kind group
/// and the rejected examples apart. Pure and tested.
enum LearningCardText {
    struct Cell: Equatable, Identifiable {
        var title: String
        var count: Int
        var id: String { title }
    }

    static func cells(counts: [BankLabel: Int]) -> [Cell] {
        func n(_ kind: SecurityElement.Kind) -> Int { counts[.kind(kind)] ?? 0 }
        let protection: [SecurityElement.Kind] = [.watermark, .securityPattern, .opticallyVariable, .securityFoil, .lamination]
        return [
            Cell(title: "Pečiatky", count: n(.officialStamp)),
            Cell(title: "Podpisy", count: n(.handwrittenSignature)),
            Cell(title: "Slepotlač", count: n(.embossedSeal)),
            Cell(title: "Parafy", count: n(.initial)),
            Cell(title: "Šnúrky", count: n(.bindingCord)),
            Cell(title: "Pásky", count: n(.securityTape)),
            Cell(title: "Pečate", count: n(.waxSeal)),
            Cell(title: "Ochranné prvky", count: protection.reduce(0) { $0 + n($1) }),
            Cell(title: "Iné", count: n(.other)),
        ]
    }

    static func rejected(counts: [BankLabel: Int]) -> Int { counts[.negative] ?? 0 }

    /// Cells split into rows of `columns` for a `Grid`.
    static func rows(counts: [BankLabel: Int], columns: Int = 3) -> [[Cell]] {
        let all = cells(counts: counts)
        return stride(from: 0, to: all.count, by: columns).map { Array(all[$0..<min($0 + columns, all.count)]) }
    }

    /// One spoken line for VoiceOver.
    static func summary(counts: [BankLabel: Int]) -> String {
        (cells(counts: counts).map { "\($0.title): \($0.count)" } + ["Zamietnuté: \(rejected(counts: counts))"])
            .joined(separator: ", ")
    }
}

/// The bank counts grid; a zero count is dimmed, the rejected examples sit apart.
struct LearningBankCountsGrid: View {
    let counts: [BankLabel: Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(Array(LearningCardText.rows(counts: counts).enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(row) { cell in
                            Text(cell.title)
                                .foregroundStyle(cell.count == 0 ? .tertiary : .secondary)
                            Text("\(cell.count)")
                                .monospacedDigit()
                                .fontWeight(cell.count == 0 ? .regular : .medium)
                                .foregroundStyle(cell.count == 0 ? .tertiary : .primary)
                                .gridColumnAlignment(.trailing)
                                .padding(.trailing, 14)
                        }
                    }
                }
                // In the grid's own first columns, so it lines up with the kinds above
                // instead of floating at the form's trailing edge.
                GridRow {
                    Text("Zamietnuté")
                        .foregroundStyle(.secondary)
                    Text("\(LearningCardText.rejected(counts: counts))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 14)
                }
                .padding(.top, 4)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LearningCardText.summary(counts: counts))
    }
}

extension AppSettings.AIMode {
    /// What a person can choose. The stored "Vypnuté" adds no model either, so it reads as
    /// "Žiadny" and stays stored until the person picks something else.
    static let choices: [AppSettings.AIMode] = [.builtInOnDevice, .omlxLocal, .ollamaLocal, .customAPIKey]

    var choice: AppSettings.AIMode { self == .disabled ? .builtInOnDevice : self }

    /// Raw values are stored, so only this label may change.
    var modelName: String {
        switch self {
        case .builtInOnDevice, .disabled: "Žiadny, len tento Mac"
        case .omlxLocal: "oMLX"
        case .ollamaLocal: "Ollama"
        case .customAPIKey: "Vlastné API"
        }
    }
}

/// How Chevron7 looks for stamps and signatures in a scan, on this Mac.
struct DetectionSection: View {
    @Bindable var settingsStore: AppSettingsStore
    var waitForLearningWrites: @MainActor () async -> Void = {}
    @State private var modelAvailable = SystemLanguageModel.default.isAvailable
    @State private var showLearning = false

    var body: some View {
        SettingsGroup(section: .detection) {
            LabeledContent {
                Text(settingsStore.settings.aiMode.choice == .builtInOnDevice
                     ? "Tento Mac" : "Tento Mac a \(settingsStore.settings.aiMode.modelName)")
            } label: {
                Text("Prehľadávanie skenu")
                Text("Vstavané pravidlá bežia vždy. Nálezy vždy kontrolujete vy.")
            }
            Toggle(isOn: $settingsStore.settings.useFoundationModelClassifier) {
                Text("Neisté nálezy posúdiť cez Apple Intelligence")
                Text(modelAvailable ? "Priamo na tomto Macu. Po naučení z celých strán už netreba."
                     : "Nie je dostupné. Zapnite Apple Intelligence v Systémových nastaveniach.")
            }
            .disabled(!modelAvailable)
            Toggle("Učiť sa z potvrdených a odmietnutých prvkov", isOn: $settingsStore.settings.learnFromReviews)
            HStack {
                Spacer()
                Button("Učenie a vlastný detektor…") { showLearning = true }
            }
        } footer: {
            Text(DetectorLearningSheet.datasetNote)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            modelAvailable = SystemLanguageModel.default.isAvailable
        }
        .sheet(isPresented: $showLearning) {
            DetectorLearningSheet(settingsStore: settingsStore, waitForLearningWrites: waitForLearningWrites) {
                showLearning = false
            }
        }
    }
}

/// An additional model beside the built-in rules: a local server or the person's own API.
struct DetectionModelSection: View {
    @Bindable var settingsStore: AppSettingsStore
    @Environment(\.settingsReadDeviceStatus) private var readDeviceStatus
    @State private var selectedPromptPreset: AIPromptPreset = .legalDocuments

    var body: some View {
        let mode = settingsStore.settings.aiMode
        SettingsGroup(section: .detectionModel) {
            Picker("Model navyše", selection: Binding(get: { settingsStore.settings.aiMode.choice },
                                                       set: { settingsStore.settings.aiMode = $0 })) {
                ForEach(AppSettings.AIMode.choices) { Text($0.modelName).tag($0) }
            }
            if mode.supportsPromptOverride {
                providerRows
                promptRows
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if mode == .customAPIKey {
                    Text("Obrázky strán dokumentov sa pri detekcii posielajú na tento server (cloud). Zaručená konverzia sa na to pri každom dokumente opýta. Kľúč sa ukladá výhradne do Kľúčenky tohto Macu.")
                }
                Text(mode.supportsPromptOverride
                     ? "Prázdne pokyny znamenajú schválené predvolené znenie."
                     : "oMLX a Ollama sú modely na vlastnom serveri. Pri vlastnom API sa obrázky strán posielajú na zvolený server a zaručená konverzia sa na to pri každom dokumente opýta.")
            }
        }
        .onAppear {
            let current = settingsStore.settings.aiPrompt
            selectedPromptPreset = AIPromptPreset.allCases.first { $0.promptText == current }
                ?? (current == nil ? .legalDocuments : .customPrompt)
        }
    }

    @ViewBuilder
    private var providerRows: some View {
        switch settingsStore.settings.aiMode {
        case .omlxLocal:
            TextField("Adresa", text: $settingsStore.settings.omlxURL, prompt: Text("http://localhost:8000/v1"))
            TextField("Model", text: $settingsStore.settings.omlxModel,
                      prompt: Text("mlx-community/Qwen2.5-VL-7B-Instruct-4bit"))
            readinessRow("Adresa je platná", ready: validEndpoint(settingsStore.settings.omlxURL))
            readinessRow("Model je vyplnený", ready: !trimmed(settingsStore.settings.omlxModel).isEmpty)
        case .ollamaLocal:
            TextField("Adresa", text: $settingsStore.settings.ollamaURL, prompt: Text("http://localhost:11434"))
            TextField("Model", text: $settingsStore.settings.ollamaModel, prompt: Text("llava / llama3.2-vision"))
            readinessRow("Adresa je platná", ready: validEndpoint(settingsStore.settings.ollamaURL))
            readinessRow("Model je vyplnený", ready: !trimmed(settingsStore.settings.ollamaModel).isEmpty)
        case .customAPIKey:
            TextField("Adresa", text: $settingsStore.settings.openAICompatibleBaseURL,
                      prompt: Text("https://api.openai.com/v1"))
            TextField("Model", text: $settingsStore.settings.openAICompatibleModel, prompt: Text("gpt-4o-mini"))
            SecureField("API kľúč", text: Binding(
                get: { readDeviceStatus ? KeychainStore.load(account: "ai.apikey") ?? "" : "" },
                set: { newValue in
                    guard readDeviceStatus else { return }
                    if newValue.isEmpty {
                        KeychainStore.delete(account: "ai.apikey")
                    } else {
                        _ = KeychainStore.save(secret: newValue, account: "ai.apikey")
                    }
                }), prompt: Text("sk-…"))
            readinessRow("Adresa je platná", ready: validEndpoint(settingsStore.settings.openAICompatibleBaseURL))
            readinessRow("API kľúč je v Kľúčenke", ready: readDeviceStatus && !trimmed(KeychainStore.load(account: "ai.apikey") ?? "").isEmpty)
        case .builtInOnDevice, .disabled:
            EmptyView()
        }
    }

    @ViewBuilder
    private var promptRows: some View {
        Picker("Pokyny pre model", selection: $selectedPromptPreset) {
            ForEach(AIPromptPreset.allCases) { preset in
                Text(preset.rawValue).tag(preset)
            }
        }
        .onChange(of: selectedPromptPreset) { _, preset in
            if let promptText = preset.promptText {
                settingsStore.settings.aiPrompt = promptText
            }
        }
        TextEditor(text: Binding(
            get: { settingsStore.settings.aiPrompt ?? "" },
            set: { newValue in
                // The editor also reports the text it was given.
                guard newValue != settingsStore.settings.aiPrompt ?? "" else { return }
                selectedPromptPreset = .customPrompt
                settingsStore.settings.aiPrompt =
                    newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : newValue
            }))
            .font(.system(size: 11, design: .monospaced))
            .frame(height: 80)
        HStack {
            Spacer()
            Button("Obnoviť predvolený") {
                settingsStore.settings.aiPrompt = nil
                selectedPromptPreset = .legalDocuments
            }
        }
    }

    private func readinessRow(_ label: String, ready: Bool) -> some View {
        LabeledContent(label) {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ready ? .green : .orange)
                .accessibilityLabel(ready ? "Pripravené" : "Chýba")
        }
    }

    private func validEndpoint(_ value: String) -> Bool {
        guard let url = URL(string: trimmed(value)), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return false }
        return true
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What Chevron7 learned from reviews and the detector trained from it.
struct DetectorLearningSheet: View {
    @Bindable var settingsStore: AppSettingsStore
    var waitForLearningWrites: @MainActor () async -> Void = {}
    let onClose: () -> Void
    @Environment(\.openWindow) private var openWindow
    @State private var counts: [BankLabel: Int] = [:]
    @State private var message: String?
    @State private var showDeleteConfirmation = false
    @State private var regionText: String?
    @State private var readinessText: String?
    @State private var activeModelText: String?
    @State private var hasPreviousModel = false
    @State private var hasActiveModel = false

    static let datasetNote = "Dataset obsahuje náhľady strán dokumentov, na ktorých ste potvrdili alebo odmietli prvky. Zostáva iba na tomto Macu a nikdy sa neodosiela."

    private var bank: ExampleBank { settingsStore.exampleBank }

    var body: some View {
        SettingsGuide(title: "Učenie a vlastný detektor",
                      subtitle: "Príklady z vašich kontrol a detektor, ktorý sa z nich naučí.",
                      symbol: "graduationcap.fill", steps: [], onClose: onClose) {
            Section {
                LearningBankCountsGrid(counts: counts)
                if let regionText {
                    Text(regionText).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Exportovať pre Create ML…") { exportDataset() }
                    Spacer()
                    Button("Vymazať príklady…", role: .destructive) { showDeleteConfirmation = true }
                }
            } header: {
                Label("Uložené príklady", systemImage: "square.stack")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                Text(Self.datasetNote)
            }

            Section {
                if let readinessText {
                    Text(readinessText).monospacedDigit()
                }
                if let activeModelText {
                    Text(activeModelText).foregroundStyle(.secondary)
                }
                Toggle("Pripomínať trénovanie detektora", isOn: $settingsStore.settings.detectorTrainingOffersEnabled)
                HStack {
                    Button("Otvoriť trénovanie…") {
                        onClose()
                        openWindow(id: DetectorTrainingWindow.id)
                    }
                    if hasActiveModel {
                        Button("Exportovať detektor…") { exportModel() }
                    }
                    if hasPreviousModel {
                        Button("Vrátiť predchádzajúci detektor") { rollbackModel() }
                    }
                }
                if let message {
                    Text(message).foregroundStyle(.secondary)
                }
            } header: {
                Label("Vlastný detektor", systemImage: "scope")
                    .labelStyle(ChevronSectionLabelStyle())
            } footer: {
                Text("Dosť skontrolovaných strán natrénuje detektor aj pre nové dokumenty, iba na tomto Macu. Prenos detektora nesie iba model, nikdy vaše skeny.")
            }
        }
        .frame(width: 560, height: 560)
        .task { await refresh() }
        .confirmationDialog("Vymazať všetky uložené príklady?", isPresented: $showDeleteConfirmation) {
            Button("Vymazať", role: .destructive) { deleteDataset() }
            Button("Zrušiť", role: .cancel) {}
        }
    }

    private func refresh() async {
        let entries = await bank.entries()
        counts = Dictionary(grouping: entries, by: \.label).mapValues(\.count)
        let bankDir = await bank.directory
        let root = ModelRegistry.modelsDirectory(in: bankDir)
        let pages = (try? await bank.reviewedPages()) ?? []
        regionText = Self.regionText(await RegionModelStore(bank: bank).state(), pages: pages)
        let state = (try? TrainingState.load(from: root)) ?? TrainingState()
        let settings = settingsStore.settings
        let report = DetectorTrainingReadiness.report(
            pages: pages, lastRunAt: state.lastRunAt,
            learnOn: settings.learnFromReviews,
            offersEnabled: settings.detectorTrainingOffersEnabled,
            snoozedUntil: state.snoozedUntil)
        if state.lastRunAt == nil {
            readinessText = "Skontrolované strany: \(report.reviewedPages) z \(DetectorTrainingReadiness.firstRunPages) pre prvé trénovanie"
        } else {
            readinessText = "Nové strany od posledného trénovania: \(report.newSinceLastTraining) z \(DetectorTrainingReadiness.retrainNewPages)"
        }
        let registry = ModelRegistry(root: root)
        if let meta = try? JSONDecoder().decode(
            ModelMetadata.self,
            from: Data(contentsOf: root.appendingPathComponent("active/metadata.json"))) {
            let date = meta.trainedAt.formatted(date: .numeric, time: .omitted)
            activeModelText = "Aktívny vlastný detektor z \(date), záchyt prvkov +\(Int((meta.recallGain * 100).rounded())) percentuálnych bodov."
            hasActiveModel = true
        } else {
            activeModelText = nil
            hasActiveModel = false
        }
        hasPreviousModel = FileManager.default.fileExists(atPath: registry.previousModelURL().path)
    }

    static func regionText(_ state: RegionModelStore.State?, pages: [ReviewedBankPage]) -> String {
        guard RegionModelStore.canLearn(from: pages) else {
            return "Keď skontrolujete \(RegionModelStore.minimumPagesWithElements) strán s prvkami aspoň zo \(RegionModelStore.minimumDocuments) dokumentov, detekcia sa začne učiť z celých strán: čo označiť aj čo nechať tak."
        }
        guard let state, let recall = state.recall, let precision = state.precision else {
            return "Učenie z celých strán prebehne po najbližšom otvorení dokumentu na konverziu."
        }
        let found = Int((recall * 100).rounded()), right = Int((precision * 100).rounded())
        return state.isActive
            ? "Detekcia sa učí z vašich strán (\(state.pages)). V skúške na dokumentoch, z ktorých sa neučila, našla \(found) % prvkov a \(right) % jej návrhov bolo správnych."
            : "Učenie z vašich strán (\(state.pages)) zatiaľ nie je dosť spoľahlivé: v skúške našlo \(found) % prvkov a \(right) % návrhov bolo správnych. Detekcia preto používa vstavané pravidlá."
    }

    private func deleteDataset() {
        Task {
            do {
                await waitForLearningWrites()
                try await bank.removeAll()
                message = "Uložené príklady sú vymazané."
            } catch {
                message = "Vymazanie zlyhalo: \(error.localizedDescription)"
            }
            await refresh()
        }
    }

    private func rollbackModel() {
        Task {
            do {
                let bankDir = await bank.directory
                try ModelRegistry(root: ModelRegistry.modelsDirectory(in: bankDir)).rollback()
                message = "Vrátený predchádzajúci detektor."
            } catch {
                message = "Vrátenie zlyhalo: \(error.localizedDescription)"
            }
            await refresh()
        }
    }

    private func exportModel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "Detector.zip"
        panel.prompt = "Exportovať"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let bankDir = await bank.directory
                try ModelTransfer().exportActiveModel(modelsRoot: ModelRegistry.modelsDirectory(in: bankDir), to: url)
                message = "Detektor exportovaný: \(url.lastPathComponent). Obsahuje iba model, nikdy vaše skeny."
            } catch {
                message = "Export zlyhal: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }

    private func exportDataset() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Exportovať"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task {
            do {
                await waitForLearningWrites()
                let url = try await CreateMLExporter.export(bank: bank, to: folder)
                message = "Export hotový: \(url.path)"
            } catch {
                message = "Export zlyhal: \(error.localizedDescription)"
            }
        }
    }
}

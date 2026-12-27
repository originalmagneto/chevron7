// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI
import UniformTypeIdentifiers

/// The first signature: photographed, drawn, picked, or only the name. The person sees the
/// picture before it is saved.
struct VisualSignatureSheet: View {
    enum Step { case choice, drawing, review(SignatureArtworkDraft) }

    let state: SignaturePlacementState
    /// The mark is on the page.
    let inserted: () -> Void
    var offersPhone = PhoneSync.isAvailable
    @State var step = Step.choice
    @State private var ink = SignatureInk()
    @State private var keepsPaper = false
    @State private var source: (data: Data, pages: Int, page: Int)?
    @State private var choosing = false
    @State private var loading = false
    @State private var problem: String?
    @AppStorage("phoneOutput.folder") private var bookmark = Data()
    @AppStorage("phoneOutput.inkConsent") private var consent = ""
    @Environment(\.dismiss) private var dismiss

    private var syncs: Bool { offersPhone && PhoneFolderSelection(bookmark: bookmark, consent: consent).syncsInk }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch step {
            case .choice: choice
            case .drawing: drawing
            case .review(let draft): review(draft)
            }
        }
        .padding(22)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.png, .jpeg, .heic, .tiff, .pdf]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { load(data) } else { problem = Self.unreadable }
        }
        .fileDialogMessage("Vyberte obrázok alebo PDF so samotným podpisom.")
    }

    private static let unreadable = "Obrázok sa nepodarilo otvoriť. Skúste iný súbor alebo podpis nakreslite."

    @ViewBuilder private var problemLine: some View {
        if let problem {
            StatusLabel(problem, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Choice

    @ViewBuilder private var choice: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pridajte svoj podpis").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(syncs
                 ? "Uloží sa na tomto Macu aj na iPhone a iPade a nabudúce ho len vložíte. Je to obrázok, elektronický podpis pridá až karta."
                 : "Uloží sa na tomto Macu a nabudúce ho len vložíte. Je to obrázok, elektronický podpis pridá až karta.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        problemLine
        VStack(spacing: 10) {
            option("Odfotiť iPhonom", "Podpíšte sa na biely papier a odfoťte ho. Papier sa z obrázka odstráni.", "iphone") {
                ContinuityCameraButton(title: "Odfotiť…", help: "Odfoťte podpis iPhonom alebo iPadom prihláseným do toho istého Apple účtu.") { load($0) }
                    .fixedSize()
            }
            option("Nakresliť", "Myšou alebo na trackpade.", "signature") {
                Button("Nakresliť…") { problem = nil; ink.clear(); step = .drawing }
            }
            option("Vybrať obrázok", "PNG, JPEG alebo PDF z tohto Macu.", "photo") {
                Button("Vybrať…") { choosing = true }
            }
            option("Iba meno a čas", "Bez obrázka. Na strane vidno presne to, čo sa vloží.", "text.alignleft") {
                Button("Použiť") { state.selectName(); finish() }
                    .accessibilityLabel("Použiť iba meno a čas")
            }
        }
        .disabled(loading)
        HStack {
            if offersPhone {
                OpenSettingsButton(section: .signatures, onOpen: { dismiss() }) { Text("Mám ho v iPhone alebo iPade…") }
                    .buttonStyle(.link)
            }
            if loading { ProgressView().controlSize(.small).accessibilityLabel("Pripravujem obrázok") }
            Spacer()
            Button("Zrušiť", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private func option(_ title: String, _ detail: String, _ symbol: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).chevronSymbol().frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            action()
        }
        .inspectorCard(cornerRadius: 12, padding: 12)
    }

    // MARK: Drawing

    @ViewBuilder private var drawing: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Nakreslite svoj podpis").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text("Držte tlačidlo myši alebo trackpad stlačený a kreslite.").foregroundStyle(.secondary)
        }
        SignatureDrawingPad(ink: $ink)
        problemLine
        HStack {
            Button("Späť") { step = .choice }
            Button("Vrátiť ťah") { ink.undo() }.disabled(ink.isEmpty).keyboardShortcut("z")
            Button("Vymazať") { ink.clear() }.disabled(ink.isEmpty)
            Spacer()
            Button("Zrušiť", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Vložiť na stranu") { if let image = ink.image() { save(image) } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!ink.isUsable)
        }
    }

    // MARK: Review

    @ViewBuilder private func review(_ draft: SignatureArtworkDraft) -> some View {
        let image = keepsPaper ? draft.original : draft.withoutPaper ?? draft.original
        VStack(alignment: .leading, spacing: 4) {
            Text("Takto bude vyzerať na strane").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text("Ak je podpis nečitateľný alebo je na obrázku niečo navyše, skúste to znova.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Image(decorative: image, scale: 1)
            .resizable().scaledToFit()
            .padding(16)
            .frame(maxWidth: .infinity)
            .frame(height: 190)
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.15)))
            .privacySensitive()
        if let source, source.pages > 1 {
            Picker("Strana PDF", selection: Binding(get: { source.page }, set: { load(source.data, page: $0) })) {
                ForEach(0..<source.pages, id: \.self) { Text("\($0 + 1) z \(source.pages)").tag($0) }
            }
            .fixedSize()
        }
        if draft.withoutPaper != nil {
            Toggle("Odstrániť papier z pozadia", isOn: Binding(get: { !keepsPaper }, set: { keepsPaper = !$0 }))
        }
        problemLine
        HStack {
            Button("Skúsiť znova") { step = .choice }
            Spacer()
            Button("Zrušiť", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Vložiť na stranu") { save(image) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .disabled(loading)
    }

    // MARK: Steps

    private func load(_ data: Data, page: Int = 0) {
        problem = nil
        loading = true
        Task {
            defer { loading = false }
            let loaded = await Task.detached(priority: .userInitiated) {
                (try? SignatureArtworkDraft(data: data, pageIndex: page), SignatureArtworkDraft.pageCount(of: data))
            }.value
            guard let draft = loaded.0 else { problem = Self.unreadable; return }
            source = (data, loaded.1, page)
            keepsPaper = false
            step = .review(draft)
        }
    }

    private func save(_ image: CGImage) {
        do { try state.add(image) } catch { problem = "Podpis sa nepodarilo uložiť."; return }
        finish()
    }

    private func finish() {
        inserted()
        dismiss()
    }
}

/// White paper in both appearances, because that is where the ink ends up.
struct SignatureDrawingPad: View {
    @Binding var ink: SignatureInk
    @State private var active = false

    var body: some View {
        Canvas { context, size in
            var line = Path()
            line.move(to: CGPoint(x: 30, y: size.height * 0.75))
            line.addLine(to: CGPoint(x: size.width - 30, y: size.height * 0.75))
            context.stroke(line, with: .color(.gray.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            context.stroke(Path(ink.path), with: .color(Color(cgColor: SignatureInk.color)),
                           style: StrokeStyle(lineWidth: SignatureInk.lineWidth, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 200)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.2)))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if active { ink.move(to: value.location) } else { ink.begin(at: value.location); active = true }
            }
            .onEnded { _ in active = false })
        .privacySensitive()
        .accessibilityLabel("Plocha na nakreslenie podpisu")
        .accessibilityHint("Ak nemôžete kresliť, vráťte sa a vyberte obrázok alebo iba meno a čas.")
    }
}

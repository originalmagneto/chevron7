// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import PDFKit
import SwiftUI

/// What the row under the document says about the visual signature.
enum VisualSignatureStatus: Equatable {
    case empty
    case inserted(page: Int, mayCoverContent: Bool, warning: String? = nil)
    /// The signed PDF would have to be rewritten.
    case unavailable

    @MainActor
    init?(store: SigningSessionStore, state: SignaturePlacementState?) {
        guard store.document != nil, store.sourceSignatureKind != .asicContainer else { return nil }
        if store.bakedVisualStampIsBlocked {
            self = .unavailable
        } else if store.takesVisualMark, let page = store.visualPlacement?.pageIndex {
            self = .inserted(page: page + 1, mayCoverContent: state?.mayCoverContent == true,
                             warning: store.visualMarkRefusal(viaMobile: false))
        } else {
            self = .empty
        }
    }

    var text: String {
        switch self {
        case .empty: "Na strane ho zatiaľ nevidno."
        case .inserted(let page, _, _): "Vložený na strane \(page)"
        case .unavailable: "Dá sa vložiť iba pred prvým podpisom."
        }
    }

    var note: String? {
        guard case .inserted(_, let mayCover, let warning) = self else { return nil }
        return warning ?? (mayCover ? "Skontrolujte, či neprekrýva text." : nil)
    }

    var isInserted: Bool { if case .inserted = self { true } else { false } }
}

/// The visual signature sits under the page it goes on, also with the side panel hidden.
struct VisualSignatureRow<Editor: View>: View {
    let status: VisualSignatureStatus
    let insert: () -> Void
    let remove: () -> Void
    /// The preview scrolls to the mark when the person opens its settings.
    var show: () -> Void = {}
    @ViewBuilder let editor: () -> Editor
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { title; state.fixedSize(); Spacer(minLength: 12); buttons }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) { title; state }
                    Spacer(minLength: 8)
                    buttons
                }
            }
            if let note = status.note {
                StatusLabel(note, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .inspectorCard(cornerRadius: 12, padding: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Vizuálny podpis")
    }

    private var title: some View {
        Label("Vizuálny podpis", systemImage: "signature")
            .labelStyle(ChevronSectionLabelStyle(font: .callout.weight(.semibold)))
            .fixedSize()
    }

    @ViewBuilder private var state: some View {
        if status.isInserted {
            StatusLabel(status.text, systemImage: "checkmark", tint: .green).font(.callout)
        } else {
            Text(status.text).chevronDetail().font(.callout)
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            switch status {
            case .empty:
                Button("Vložiť podpis…", action: insert)
                    .accessibilityIdentifier("signing.mark.insert")
            case .inserted:
                Button("Zmeniť…") { show(); editing = true }
                    .accessibilityLabel("Zmeniť vizuálny podpis")
                    .accessibilityIdentifier("signing.mark.edit")
                    .popover(isPresented: $editing, arrowEdge: .top) { editor() }
                Button("Odobrať", action: remove)
                    .accessibilityLabel("Odobrať vizuálny podpis zo strany")
                    .accessibilityIdentifier("signing.mark.remove")
            case .unavailable: EmptyView()
            }
        }
        .fixedSize()
    }
}

/// "Zmeniť…": which signature, on which page, how detailed.
struct VisualSignatureEditor: View {
    let state: SignaturePlacementState
    let addAnother: () -> Void
    /// Points on the page for one press.
    private let step: CGFloat = 8
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Podpis").font(.headline)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(state.assets) { asset in
                            choice(state.titles[asset.id] ?? "Podpis", selected: state.selectedAsset?.id == asset.id) {
                                state.select(asset)
                            } content: {
                                SignatureThumbnail(url: state.artworkURL(for: asset))
                            }
                        }
                        choice("Iba meno a čas", selected: state.usesName) { state.selectName() } content: {
                            Label("Iba meno a čas", systemImage: "text.alignleft")
                                .labelStyle(.titleAndIcon)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .frame(height: 52)
                        }
                    }
                    .padding(2)
                }
                .scrollIndicators(.automatic)
                Button("Pridať ďalší podpis…", systemImage: "plus") { dismiss(); addAnother() }
                    .controlSize(.small)
            }
            Divider()
            if state.pageCount > 1 {
                Picker("Strana", selection: Binding(
                    get: { state.placement?.pageIndex ?? 0 }, set: { state.selectPage($0) })) {
                    ForEach(state.pageIndices, id: \.self) { Text("\($0 + 1) z \(state.pageCount)").tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Picker("Vzhľad", selection: Binding(get: { state.layout }, set: { state.setLayout($0) })) {
                    Text("Kompaktný").tag(VisibleSignatureLayout.compact)
                    Text("Podrobný").tag(VisibleSignatureLayout.detailed)
                }
                .pickerStyle(.segmented)
                Text(state.layout == .compact ? "Podpis a meno." : "Podpis, meno, čas, certifikát a časová pečiatka.")
                    .font(.caption).chevronDetail()
            }
            Divider()
            HStack {
                Button("Vrátiť na pôvodné miesto", systemImage: "arrow.counterclockwise") { state.resetPlacement() }
                Spacer()
                OpenSettingsButton(section: .signatures) { Text("Spravovať podpisy…") }.buttonStyle(.link)
            }
            .controlSize(.small)
            HStack(spacing: 14) {
                ControlGroup {
                    Button("Posunúť doľava", systemImage: "arrow.left") { state.move(right: -step) }
                    Button("Posunúť hore", systemImage: "arrow.up") { state.move(down: -step) }
                    Button("Posunúť dole", systemImage: "arrow.down") { state.move(down: step) }
                    Button("Posunúť doprava", systemImage: "arrow.right") { state.move(right: step) }
                }
                ControlGroup {
                    Button("Zmenšiť", systemImage: "minus") { state.resize(by: 0.9) }
                    Button("Zväčšiť", systemImage: "plus") { state.resize(by: 1.1) }
                }
            }
            .labelStyle(.iconOnly)
            .buttonRepeatBehavior(.enabled)
            Text("Na strane ho môžete posunúť, zväčšiť a otočiť aj myšou.")
                .font(.caption).chevronDetail()
        }
        .padding(16)
        .frame(width: 380)
    }

    private func choice(_ name: String, selected: Bool, action: @escaping () -> Void,
                        @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            content()
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 1))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SignatureThumbnail: View {
    let url: URL

    var body: some View {
        Group {
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit().padding(5)
            } else {
                Image(systemName: "photo").foregroundStyle(.gray)
            }
        }
        .frame(width: 88, height: 52)
        // Paper, in both appearances: dark ink would disappear on a dark panel.
        .background(.white, in: RoundedRectangle(cornerRadius: 8))
        .privacySensitive()
    }
}

/// Shown once, at the first unsigned PDF. It has its own space and never covers the page.
struct VisualSignatureHint: View {
    static let seenKey = "hints.visualSignature.seen"
    let understood: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Chcete mať podpis aj viditeľný na strane?").font(.callout.weight(.semibold))
                Text("Vložte ho teraz, pred podpísaním.").font(.callout).chevronDetail()
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Rozumiem", action: understood)
                .accessibilityIdentifier("signing.hint.understood")
        }
        .padding(12)
        .background(Chevron7Brand.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Chevron7Brand.amber.opacity(0.7)))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 11))
                .foregroundStyle(Chevron7Brand.amber)
                .offset(x: -60, y: 9)
                .accessibilityHidden(true)
        }
    }

    /// Only a person who can act on it now sees it.
    @MainActor
    static func isDue(seen: Bool, status: VisualSignatureStatus?, store: SigningSessionStore) -> Bool {
        !seen && status == .empty && !store.isSigning && !store.isResolvingCertificate && !store.isAskingForSigningPIN
            && store.unconfirmedDocumentID == nil && store.sourceSignatureKind == .unsignedPDF
    }
}

enum VisualMarkOutcome: Equatable {
    case page(Int)
    case absent
    case demo

    var text: String {
        switch self {
        case .page(let page): "Vizuálny podpis je na strane \(page)."
        case .absent: "Elektronický podpis je v súbore, na strane ho nevidno."
        case .demo: "Demo vizuálny podpis do PDF nevkladá."
        }
    }
}

/// Where the saved signatures and the last choice live. Tests give their own place.
struct VisualMarkStorage {
    var root: URL?
    var cacheRoot: URL?
    var defaults = UserDefaults.standard

    @MainActor func state(for document: PDFDocument) -> SignaturePlacementState {
        SignaturePlacementState(assetStore: SignatureAssetStore(applicationSupportRoot: root), document: document,
                                defaults: defaults, cacheRoot: cacheRoot)
    }
}

extension EnvironmentValues {
    @Entry var visualMarkStorage = VisualMarkStorage()
}

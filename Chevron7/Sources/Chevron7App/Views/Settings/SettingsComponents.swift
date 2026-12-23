// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

extension StatusPillModel.Tone {
    var symbol: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .off: "minus.circle.fill"
        case .info: "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .ok: .green
        case .attention: .orange
        case .off: .secondary
        case .info: .blue
        }
    }
}

/// A tinted capsule, not glass: glass belongs to the navigation layer.
struct StatusPill: View {
    let model: StatusPillModel
    /// The pane the pill describes, so VoiceOver reads its full meaning ("EZZK: Pripojené").
    var paneTitle: String?

    var body: some View {
        Label {
            Text(model.text).foregroundStyle(.primary)
        } icon: {
            Image(systemName: model.tone.symbol).foregroundStyle(model.tone.color)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(model.tone.color.opacity(0.11), in: Capsule())
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(paneTitle.map { "\($0): \(model.text)" } ?? model.text)
    }
}

/// Shared by settings panes and their setup sheets. Only panes report live status.
struct SettingsHeader: View {
    let title: String
    let subtitle: String
    let symbol: String
    var pills: [StatusPillModel] = []

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ChevronSymbolTile(symbol: symbol, size: 50)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !pills.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { pillViews }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 4) { pillViews }
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .contain)
    }

    private var pillViews: some View {
        ForEach(pills.indices, id: \.self) { StatusPill(model: pills[$0], paneTitle: title) }
    }
}

/// Every pane: a grouped form whose first group is the header, as in System Settings.
/// It scrolls to the section a link or a search result asked for.
struct SettingsPaneForm<Content: View>: View {
    let pane: SettingsPane
    let pills: [StatusPillModel]
    @Environment(\.settingsFocus) private var focus
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    SettingsHeader(title: pane.title, subtitle: pane.subtitle, symbol: pane.symbol, pills: pills)
                }
                content()
            }
            .settingsForm()
            .task(id: focus) {
                guard let section = focus?.section, section.pane == pane else { return }
                // "Podrobnosti" opens in the same update; its rows need one layout first.
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                // Without animation: an animated scroll is dropped when the window is not drawing yet.
                proxy.scrollTo(section, anchor: .top)
            }
        }
        .chevronWorkspace()
    }
}

extension EnvironmentValues {
    /// An offline preview must not query this Mac's Keychain, extensions or installed apps.
    @Entry var settingsReadDeviceStatus = true
    /// The section a link or a search result asked for.
    @Entry var settingsFocus: SettingsFocus?
    /// Nil where Sparkle is not set up, as in a local build.
    @Entry var checkForUpdates: (@MainActor () -> Void)?
}

/// One group of rows. Its title, symbol and scroll position come from `SettingsSection`,
/// so links, search and the pane cannot disagree.
struct SettingsGroup<Content: View, Footer: View>: View {
    let section: SettingsSection
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer
    @Environment(\.settingsFocus) private var focus

    var body: some View {
        Section {
            content()
        } header: {
            Label(section.title, systemImage: section.symbol)
                .labelStyle(ChevronSectionLabelStyle())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(focus?.section == section ? Chevron7Brand.amber.opacity(0.22) : .clear, in: Capsule())
                .padding(.horizontal, -8)
                .id(section)
        } footer: {
            footer()
        }
    }
}

extension SettingsGroup where Footer == EmptyView {
    init(section: SettingsSection, @ViewBuilder content: @escaping () -> Content) {
        self.init(section: section, content: content) { EmptyView() }
    }
}

/// The technical rows of one pane. Opens by itself when a value inside is not the default
/// and when a link or a search result points inside; it closes only by hand.
struct SettingsDetails<Content: View>: View {
    let pane: SettingsPane
    let isChanged: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.settingsFocus) private var focus
    @State private var isOpen = false

    private var focusIsInside: Bool {
        guard let section = focus?.section else { return false }
        return section.pane == pane && section.isDetail
    }
    private var summary: String {
        SettingsSection.available(otherCopies: false).filter { $0.pane == pane && $0.isDetail }
            .map(\.title).joined(separator: ", ")
    }

    var body: some View {
        Section {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Podrobnosti")
                        Text(summary).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if isChanged {
                        StatusPill(model: StatusPillModel(tone: .info, text: "Zmenené"))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Podrobnosti: \(summary)")
            .accessibilityValue((isOpen ? "Rozbalené" : "Zbalené") + (isChanged ? ", zmenené" : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { isOpen.toggle() }
        }
        .onAppear { if isChanged || focusIsInside { isOpen = true } }
        .onChange(of: isChanged) { _, changed in if changed { isOpen = true } }
        .onChange(of: focus) { _, _ in if focusIsInside { isOpen = true } }
        if isOpen { content() }
    }
}

extension View {
    func settingsForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 8, for: .scrollContent)
    }
}

/// A single scrolling guide with the default action always within reach.
struct SettingsGuide<Content: View>: View {
    let title: String
    let subtitle: String
    let symbol: String
    let steps: [String]
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    SettingsHeader(title: title, subtitle: subtitle, symbol: symbol)
                }
                if !steps.isEmpty { Section {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "\(index + 1).circle.fill")
                                .font(.title3)
                                .chevronSymbol()
                                .accessibilityLabel("Krok \(index + 1)")
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } }
                content()
            }
            .settingsForm()
            StickyActionBar {
                Spacer()
                Button("Hotovo", action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .chevronWorkspace()
    }
}

/// An error next to the control that caused it.
struct InlineError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.octagon.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

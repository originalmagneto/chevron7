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

/// Shared by the seven panes and their setup sheets. Only panes report live status.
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
struct SettingsPaneForm<Content: View>: View {
    let pane: SettingsPane
    let pills: [StatusPillModel]
    @ViewBuilder let content: () -> Content

    var body: some View {
        Form {
            Section {
                SettingsHeader(title: pane.title, subtitle: pane.subtitle, symbol: pane.symbol, pills: pills)
            }
            content()
        }
        .settingsForm()
        .chevronWorkspace()
    }
}

extension EnvironmentValues {
    /// An offline preview must not query this Mac's Keychain, extensions or installed apps.
    @Entry var settingsReadDeviceStatus = true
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
                Section {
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
                }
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

/// Marks an Advanced setting shown only because it holds a non-default value.
struct AdvancedBadge: View {
    var body: some View {
        Text("Rozšírené")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
            .accessibilityLabel("Rozšírené nastavenie")
    }
}

struct AdvancedSectionHeader: View {
    var title = "Rozšírené"

    var body: some View {
        Label(title, systemImage: "slider.horizontal.3")
            .labelStyle(ChevronSectionLabelStyle())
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

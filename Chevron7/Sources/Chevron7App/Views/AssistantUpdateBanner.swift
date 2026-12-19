// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

struct PluginUpdateButton: View {
    @Environment(\.settingsReadDeviceStatus) private var live
    let client: AssistantClient
    let target: String
    private let installation = PluginInstallation.shared

    var body: some View {
        Button("Aktualizovať") {
            if live { installation.start(client, updatingTo: target) }
        }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(installation.running != nil)
            .accessibilityLabel("Aktualizovať plugin pre \(client.rawValue) na \(target)")
            .help("Po aktualizácii znova otvorte \(client.rawValue).")
    }
}

struct AssistantUpdateNotice: View {
    let client: AssistantClient
    let status: AssistantStatus
    @AppStorage private var dismissed: String

    init(client: AssistantClient, status: AssistantStatus) {
        self.client = client
        self.status = status
        _dismissed = AppStorage(wrappedValue: "", "assistants.dismissedUpdate." + client.rawValue)
    }

    var body: some View {
        if let target = status.updateVersion, dismissed != target {
            AssistantUpdateBanner(client: client, version: status.version ?? "", target: target) {
                dismissed = target
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
    }
}

struct AssistantUpdateBanner: View {
    let client: AssistantClient
    let version: String
    let target: String
    let dismiss: () -> Void
    private let installation = PluginInstallation.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(client.rawValue) · plugin").fontWeight(.medium)
                Text("\(version) → \(target)").foregroundStyle(.secondary).monospacedDigit()
                if let error = installation.errors[client] {
                    Text(error).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if installation.running == client {
                ProgressView().controlSize(.small).accessibilityLabel("Aktualizujem plugin")
            } else {
                PluginUpdateButton(client: client, target: target)
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Skryť upozornenie pre \(client.rawValue) do ďalšej verzie")
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: 420)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }
}

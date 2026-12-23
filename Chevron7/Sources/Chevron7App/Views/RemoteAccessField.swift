// SPDX-License-Identifier: EUPL-1.2
import SwiftUI

/// The access key of the office, entered once. It is never shown again.
struct RemoteAccessField: View {
    let access: RemoteAccess
    @State private var text = ""
    @State private var changes = false

    var body: some View {
        if access.hasKey && !changes {
            HStack {
                Label("Prístupový kľúč kancelárie je uložený v Kľúčenke.", systemImage: "key")
                Spacer()
                Button("Zmeniť…") { changes = true }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Prístupový kľúč") {
                    HStack {
                        SecureField("Prístupový kľúč", text: $text, prompt: Text("c7_…"))
                            .labelsHidden().textFieldStyle(.roundedBorder).onSubmit(save)
                        Button("Uložiť", action: save).disabled(text.isEmpty)
                        if changes { Button("Späť") { finish() } }
                    }
                }
                if let problem = access.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                } else {
                    Text("Podpis na diaľku je služba pre kancelárie. Kľúč zadáte raz a uloží sa v Kľúčenke tohto Macu.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func save() { if access.save(text) { finish() } }

    private func finish() {
        text = ""
        changes = false
    }
}

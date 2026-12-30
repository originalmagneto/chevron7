// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import SwiftUI

/// Every connection with the person's own devices in one place. macOS alone finds a device for scanning, by the Apple Account.
/// Chevron7 pairs only an iPhone, because only it reads the identity card.
struct DeviceConnectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var session: NearbySession
    private let nearbyAvailable: Bool

    init(session: NearbySession? = nil, nearbyAvailable: Bool = NearbyVerification.isAvailable) {
        _session = State(initialValue: session ?? NearbySession())
        self.nearbyAvailable = nearbyAvailable
    }

    private var comparing: Bool { if case .compare = session.phase { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Prepojiť iPhone alebo iPad").font(.title2.bold())
            part("doc.viewfinder", "Skenovanie", "Skenuje sa cez funkciu Applu, prepojenie na podpisovanie na to netreba. Názov iPhonu alebo iPadu sa ukáže v ponuke tlačidla na skenovanie.") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ak tam zariadenie nie je, skontrolujte:")
                    need("person.crop.circle", "rovnaký Apple účet na oboch zariadeniach")
                    need("wifi", "zapnuté Wi-Fi aj Bluetooth")
                    need("arrow.left.and.right", "zariadenie blízko Macu")
                }
            }
            if nearbyAvailable {
                Divider()
                part("signature", "Podpisovanie", "Na iPhone podpíšete dokument z Macu občianskym preukazom.") { pairing }
            }
            Divider()
            part("folder", "Spoločné dokumenty", "Dokumenty z iPhonu a iPadu uvidíte aj na Macu.") {
                OpenSettingsButton(section: .sharedDocuments) { Text("Otvoriť Nastavenia…") }
            }
            Divider()
            HStack {
                Spacer()
                if comparing {
                    Button("Číslice nesedia") { session.cancel() }
                    Button("Číslice sedia, prepojiť") { session.confirmMatch() }.buttonStyle(.borderedProminent)
                } else {
                    Button(session.phase == .saved ? "Hotovo" : "Zavrieť") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }.controlSize(.large)
        }
        // A sheet inherits the centred text of the screen that opened it.
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(26).frame(width: 460)
        .interactiveDismissDisabled(comparing)
        .onAppear { if nearbyAvailable { try? session.inspectPair() } }
        .onDisappear { session.cancel() }
    }

    @ViewBuilder private var pairing: some View {
        switch session.phase {
        case .saved:
            Label("iPhone je prepojený na podpisovanie", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            // A phone with an older version ends the same pairing with a notice about a lost connection.
            if (session.peerFlags ?? 0) & 2 == 0 {
                Text("Ak iPhone hlási, že sa spojenie skončilo, zavrite to. Prepojenie platí.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .idle where session.paired:
            Label("iPhone je prepojený na podpisovanie", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            OpenSettingsButton(section: .nearbyPhone) { Text("Otvoriť Nastavenia…") }
        case .idle:
            Button("Prepojiť iPhone") { session.pair() }
        case .compare(let code):
            Text("Sú na iPhone rovnaké číslice?")
            Text(String(code.prefix(3)) + " " + String(code.suffix(3)))
                .font(.system(size: 36, weight: .semibold, design: .monospaced))
                .accessibilityLabel(code.map(String.init).joined(separator: " ")).privacySensitive()
            Text("Potvrďte ich na oboch zariadeniach.").font(.callout).foregroundStyle(.secondary)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("Ak bol iPhone už prepojený s Macom, zvoľte na ňom najprv Zabudnúť Mac.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Skúsiť znova") {
                session = NearbySession()
                session.pair()
            }
        case .searching:
            Text("Na iPhone otvorte Chevron7, potom Nastavenia a Prijať z Macu.")
            waiting("Hľadám iPhone…")
        default:
            waiting(session.phase == .waiting ? "Čakám na potvrdenie na iPhone…" : "Pripájam sa…")
        }
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }

    private func need(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).foregroundStyle(.secondary)
    }

    private func part(_ symbol: String, _ title: String, _ text: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).chevronSymbol().frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(text)
                }
                content()
            }.fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

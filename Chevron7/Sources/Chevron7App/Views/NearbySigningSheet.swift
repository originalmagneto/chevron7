// SPDX-License-Identifier: EUPL-1.2
import Chevron7Kit
import SwiftUI

struct NearbySigningSheet: View {
    let store: SigningSessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var flow = NearbySigningCoordinator()
    @State private var issue: String?
    @State private var forgetAlert = false
    @State private var running = false
    /// The mark on the Mac's page does not travel to the iPhone. The person says yes to that first.
    @State private var acceptsNoMark = false
    private var asksAboutMark: Bool { store.takesVisualMark && !acceptsNoMark && !running && issue == nil }
    private var session: NearbySession { flow.session }
    private var container: Bool { store.sourceSignatureKind == .asicContainer }

    var body: some View {
        VStack(spacing: 17) {
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 31, weight: .regular))
                .foregroundStyle(Chevron7Brand.amber)
                .frame(width: 76, height: 58)
                .background(
                    LinearGradient(colors: [Chevron7Brand.deepIndigo, Chevron7Brand.midnight],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .accessibilityHidden(true)
            Text("Chevron7 na iPhone").font(.title2.bold())
            Text(store.sourceURL?.lastPathComponent ?? "").lineLimit(2)
                .truncationMode(.middle).privacySensitive()
            Divider()
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if asksAboutMark {
                Text("Podpis cez iPhone bude bez vizuálneho podpisu.").font(.headline)
                Text("iPhone podpíše pôvodný dokument. Obrázok, ktorý ste na Macu vložili na stranu, v ňom nebude.")
            } else if running {
                progress
            } else {
                instructions
            }
            Divider()
            HStack {
                Button(cancelLabel) { flow.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if issue == nil {
                    if asksAboutMark {
                        Button("Podpísať bez neho") { acceptsNoMark = true }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    } else if !running {
                        Button("Odoslať na iPhone") {
                            running = true
                            Task {
                                await store.sign(viaMobile: true, mobileMethod: .chevron7, phone: flow)
                                dismiss()
                            }
                        }.buttonStyle(.borderedProminent)
                            .disabled(!store.canSignNearby)
                    } else if case .compare = session.phase {
                        Button("Číslice sedia, spárovať") { session.confirmMatch() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }.controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(26).frame(width: 472)
        .onAppear {
            do { try session.inspectPair() }
            catch { issue = "Párovanie sa nedá načítať. Skontrolujte Kľúčenku." }
        }
        .onDisappear { if running && !flow.saved { flow.cancel() } }
        .alert("Odstrániť párovanie?", isPresented: $forgetAlert) {
            Button("Zabudnúť iPhone", role: .destructive) {
                do { try session.forget() }
                catch { issue = "Párovanie sa nepodarilo odstrániť." }
            }
            Button("Zrušiť", role: .cancel) {}
        } message: { Text("Na iPhone tiež vyberte Prijať z Macu a Zabudnúť Mac.") }
    }

    private var cancelLabel: String {
        if flow.saved { return "Zavrieť" }
        if asksAboutMark { return "Zrušiť" }
        if case .compare = session.phase { return "Číslice nesedia" }
        return running ? "Zrušiť prenos" : "Zavrieť"
    }

    @ViewBuilder private var instructions: some View {
        if session.paired {
            Label("Uložený iPhone", systemImage: "link").font(.headline)
            Button("Zabudnúť iPhone", role: .destructive) { forgetAlert = true }.buttonStyle(.link)
        }
        if session.paired {
            Text("Na iPhone otvorte Chevron7 a nechajte zobrazenú úvodnú obrazovku. Spojí sa bez QR kódu. Ak sa nespojí, zvoľte Prijať z Macu.")
        } else {
            Text("Na svojom iPhone otvorte Chevron7 a zvoľte Prijať z Macu. Povoľte lokálnu sieť na oboch zariadeniach.")
        }
        Text(session.paired ? "Dokument odošleme priamo na spárovaný iPhone." :
            "Dokument odošleme až po porovnaní číslic na oboch zariadeniach. Spojenie sa uloží do Kľúčenky.")
        if container {
            Text("Váš podpis pridáme k existujúcim a bude zahŕňať všetky súbory. Doterajšie podpisy zostanú zachované.")
        } else if store.preservesSourceBytes {
            Text("Dokument už obsahuje podpis. Váš podpis k nemu pridáme, pôvodné podpisy zostanú zachované.")
        }
        Text(container
             ? "Podpis vždy dostane časovú pečiatku Sectigo. Služba dostane iba odtlačok podpisu a uvidí IP adresu iPhonu."
             : "Pre tento podpis použijeme PAdES bez vizuálneho podpisu a bez prevodu na PDF/A. Časovú pečiatku pridá iPhone. Vydá ju Sectigo, pri staršej verzii aplikácie BOSA. Služba dostane iba odtlačok podpisu a uvidí IP adresu iPhonu.")
            .font(.callout).foregroundStyle(.secondary)
        Text(container
             ? "Po podpise sa súbor .asice aj s údajmi z certifikátu vráti na tento Mac. Na iPhone treba aktuálnu verziu Chevron7."
             : "Po podpise sa PDF aj s údajmi z certifikátu vráti na tento Mac.").font(.callout)
    }

    @ViewBuilder private var progress: some View {
        switch session.phase {
        case .compare(let code):
            Text("Porovnajte číslice s iPhonom").font(.headline)
            Text(String(code.prefix(3)) + " " + String(code.suffix(3)))
                .font(.system(size: 40, weight: .semibold, design: .monospaced))
                .accessibilityLabel(code.map(String.init).joined(separator: " ")).privacySensitive()
            Text("Zhodu potvrďte na oboch zariadeniach. Číslice nikam nezadávajte.")
        case .failed(let reason): Text(reason)
        default:
            ProgressView().controlSize(.small)
            switch session.phase {
            case .idle: Text("Kontrolujem, či sa dokument dá podpísať na iPhone…")
            case .searching:
                Text(session.paired ? "Hľadám iPhone. Otvorte na ňom Chevron7." :
                    "Hľadám iPhone. V aplikácii Chevron7 zvoľte Prijať z Macu.")
            case .connecting: Text("Vytváram šifrované spojenie…")
            case .waiting: Text("Čakám na potvrdenie iPhonu…")
            case .reviewing:
                Text(container ? "Na iPhone si otvorte každý súbor a potvrďte podpis občianskym preukazom. Obe aplikácie nechajte otvorené."
                     : "Na iPhone prečítajte PDF a potvrďte podpis občianskym preukazom. Obe aplikácie nechajte otvorené.")
                Text("Zrušenie prenosu nezruší už vytvorený podpis.").font(.caption).foregroundStyle(.secondary)
            case .verifying: Text("Kontrolujem obsah dokumentu, podpis a časovú pečiatku…")
            case .delivering, .saved: Text("Dokument je uložený na Macu.")
            default: EmptyView()
            }
        }
    }
}

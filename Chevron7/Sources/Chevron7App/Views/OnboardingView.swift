// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI

/// The first-launch guide in its own window: one step at a time, each with what it is
/// for, where it stands on this Mac and the one click that switches it on. Every step
/// can be skipped, Escape closes the guide, and Help ▸ Sprievodca Chevron7 opens it again.
struct OnboardingView: View {
    let actions: OnboardingActions
    let onClose: () -> Void
    @State private var status: OnboardingStatus
    @State private var step: Onboarding.Step
    @State private var safariMessage: String?
    @State private var chromeMessage: String?
    @State private var containerMessage: String?
    @State private var showFinderGuide = false
    @State private var isRefreshing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(status: OnboardingStatus = OnboardingStatus(), startAt step: Onboarding.Step = .welcome,
         actions: OnboardingActions, onClose: @escaping () -> Void) {
        self.actions = actions
        self.onClose = onClose
        _status = State(initialValue: status)
        _step = State(initialValue: step)
    }

    private var steps: [Onboarding.Step] { status.steps }
    private var index: Int { steps.firstIndex(of: step) ?? 0 }
    private var isLast: Bool { index == steps.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    content
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
                .id(step)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
        }
        .frame(minWidth: 480, idealWidth: 680, minHeight: 500, idealHeight: 620)
        .task {
            actions.presented()
            await refresh()
        }
        // Back from Safari, the Chrome Web Store or System Settings: the person may have
        // switched something on.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        // Started again from Settings or the Help menu while open: back to the first step.
        .onReceive(NotificationCenter.default.publisher(for: Onboarding.restartNotification)) { _ in
            go(to: steps.first ?? .welcome)
        }
        .onChange(of: step) { _, new in
            if new == .finder { actions.containerChoiceOffered() }
        }
        .onChange(of: status.steps) { _, new in
            if !new.contains(step) { step = new.first ?? .welcome }
        }
        .sheet(isPresented: $showFinderGuide) {
            FinderGuideSheet { showFinderGuide = false }
        }
    }

    private func refresh() async {
        isRefreshing = true
        status = await actions.refresh()
        isRefreshing = false
        if step == .finder { actions.containerChoiceOffered() }
    }

    private func go(to target: Onboarding.Step) {
        if reduceMotion {
            step = target
        } else {
            withAnimation(.smooth(duration: 0.25)) { step = target }
        }
    }

    // MARK: Header

    private var header: some View {
        let info = StepInfo(step)
        return VStack(alignment: .leading, spacing: 12) {
            StepIcon(symbol: info.symbol, tint: info.tint)
            Text(info.title)
                .font(.largeTitle.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(info.lead)
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Steps

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcome
        case .safari: safari
        case .chrome: chrome
        case .finder: finder
        case .features: features
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(steps.dropFirst().enumerated()), id: \.element) { offset, item in
                let info = StepInfo(item)
                Button {
                    go(to: item)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: info.symbol)
                            .font(.title3)
                            .foregroundStyle(info.tint)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.title).font(.headline)
                            Text(info.summary).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if item != .features {
                            StatusDot(isOn: status.isComplete(item))
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(offset + 1). \(info.title)")
                .accessibilityValue(item == .features ? "" : (status.isComplete(item) ? "zapnuté" : "nezapnuté"))
                .accessibilityHint(info.summary)
            }
            .inspectorCard(padding: 14)
            Label("Nič sa nezapne bez vášho kliknutia. Každý krok môžete preskočiť a sprievodcu spustíte znova v Nastaveniach, časť Všeobecné.",
                  systemImage: "hand.raised")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var safari: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                switch status.safariExtension {
                case .enabled:
                    StatusRow(state: .on, title: "Rozšírenie Chevron7 je v Safari zapnuté.")
                case .disabled:
                    StatusRow(state: .off, title: "Rozšírenie Chevron7 je v Safari vypnuté.",
                              detail: "Portály potom namiesto Chevron7 ponúknu iný podpisovač.")
                case .unknown:
                    StatusRow(state: .unknown, title: "Stav rozšírenia v Safari sa nepodarilo zistiť.",
                              detail: "Skontrolujte ho v nastaveniach Safari.")
                }
                if status.safariBridgeNeedsAttention {
                    StatusRow(state: .off, title: "Prepojenie so Safari treba dokončiť.",
                              detail: "Postup nájdete v Nastaveniach, časť Prehliadač a Finder.")
                }
                HStack {
                    if status.safariExtension == .enabled {
                        Button("Otvoriť nastavenia Safari…") { openSafari() }
                    } else {
                        Button("Otvoriť nastavenia Safari…") { openSafari() }
                            .buttonStyle(.glassProminent)
                    }
                    if status.safariBridgeNeedsAttention {
                        OpenSettingsButton(pane: .browserFinder) { Text("Otvoriť Nastavenia…") }
                    }
                }
                if let safariMessage {
                    Text(safariMessage).font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .inspectorCard(padding: 16)
            Hint("V Safari zaškrtnite Chevron7 v zozname rozšírení. Keď sa vrátite, stav sa tu obnoví.")
        }
    }

    private func openSafari() {
        Task { safariMessage = await actions.openSafariSettings() }
    }

    private var chrome: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                switch status.chromium {
                case .installed:
                    StatusRow(state: .on, title: status.chromium.text)
                case .needsUpdate:
                    StatusRow(state: .off, title: status.chromium.text)
                case .notInstalled, .noBrowser:
                    StatusRow(state: .unknown, title: status.chromium.text)
                }
                HStack {
                    if status.hasChromeStore {
                        Button("Pridať do Chrome") {
                            chromeMessage = actions.addToChrome()
                            Task { await refresh() }
                        }
                        .buttonStyle(.glassProminent)
                    }
                    OpenSettingsButton(pane: .browserFinder) {
                        Text(status.hasChromeStore ? "Ďalšie možnosti…" : "Otvoriť Nastavenia…")
                    }
                }
                if let chromeMessage {
                    Text(chromeMessage).font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .inspectorCard(padding: 16)
            Hint(status.hasChromeStore
                 ? "Pridať do Chrome zapíše do priečinka prehliadača malé prepojenie s Chevron7 a otvorí Internetový obchod Chrome. Tam kliknite na Pridať do prehliadača Chrome. Edge, Brave, Arc a Vivaldi pridajú rozšírenie z obchodu rovnako."
                 : "Táto zostava Chevron7 nemá odkaz do Internetového obchodu Chrome. Rozšírenie pridáte ručne podľa návodu v Nastaveniach.")
        }
    }

    private var finder: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                switch status.quickAction {
                case .visible:
                    StatusRow(state: .on, title: "Rýchla akcia „Podpísať v Chevron7“ je zapnutá.",
                              detail: "Nájdete ju v kontextovej ponuke PDF v časti Rýchle akcie.")
                case .hiddenInFinder:
                    StatusRow(state: .off, title: "Rýchla akcia „Podpísať v Chevron7“ je vo Findere vypnutá.",
                              detail: "Zapnete ju v Systémových nastaveniach medzi rozšíreniami Findera.")
                case .notInstalled:
                    StatusRow(state: .unknown, title: "Rýchla akcia „Podpísať v Chevron7“ nie je nainštalovaná.",
                              detail: "Chevron7 ju nainštaluje pri ďalšom spustení z priečinka Applications.")
                }
                switch status.verifyService {
                case .available:
                    StatusRow(state: .on, title: "Služba „Overiť podpisy v Chevron7“ je zapnutá.",
                              detail: "V kontextovej ponuke ju nájdete v časti Služby.")
                case .hiddenInFinder:
                    StatusRow(state: .off, title: "Služba „Overiť podpisy v Chevron7“ je vypnutá.",
                              detail: "Zapnete ju v Systémových nastaveniach, Klávesnica ▸ Klávesové skratky ▸ Služby.")
                }
                switch status.quickLook {
                case .enabled:
                    StatusRow(state: .on, title: "Náhľad kontajnerov .asice medzerníkom je zapnutý.")
                case .disabled:
                    StatusRow(state: .off, title: "Náhľad kontajnerov .asice medzerníkom je vypnutý.",
                              detail: "Zapnete ho v Systémových nastaveniach medzi rozšíreniami Quick Look.")
                case .notRegistered:
                    StatusRow(state: .unknown, title: "Náhľad kontajnerov .asice zatiaľ nie je zaregistrovaný.",
                              detail: "Zaregistruje sa pri spustení Chevron7 z priečinka Applications.")
                }
                Divider()
                containerRow
                HStack {
                    if status.isComplete(.finder) {
                        Button("Otvoriť rozšírenia v Systémových nastaveniach…") { actions.openExtensionsSettings() }
                    } else {
                        Button("Otvoriť rozšírenia v Systémových nastaveniach…") { actions.openExtensionsSettings() }
                            .buttonStyle(.glassProminent)
                    }
                    if status.quickAction == .hiddenInFinder {
                        Button("Ako aktivovať vo Findere…") { showFinderGuide = true }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .inspectorCard(padding: 16)
            Hint("V Systémových nastaveniach otvorte Položky pri prihlásení a rozšírenia a v časti Rozšírenia zapnite Chevron7 pri Finderi a pri Quick Look.")
        }
    }

    @ViewBuilder
    private var containerRow: some View {
        if status.containerIsDefault {
            StatusRow(state: .on, title: "Kontajnery .asice otvára Chevron7.",
                      detail: "Dvojklik aj tlačidlo v náhľade ich otvoria v Chevron7.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                StatusRow(state: .unknown,
                          title: status.containerHandler.map { "Kontajnery .asice otvára \($0)." }
                              ?? "Kontajnery .asice zatiaľ neotvára žiadna aplikácia.",
                          detail: "Chevron7 ich môže otvárať dvojklikom a z náhľadu. Zmeniť to môžete aj neskôr v Nastaveniach.")
                Button("Otvárať v Chevron7") {
                    Task {
                        containerMessage = await actions.makeContainerDefault()
                        await refresh()
                    }
                }
                .padding(.leading, StatusRow.textInset)
                if let containerMessage {
                    Text(containerMessage).font(.callout).foregroundStyle(.secondary)
                        .padding(.leading, StatusRow.textInset)
                }
            }
        }
    }

    private var features: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12, alignment: .top)],
                  alignment: .leading, spacing: 12) {
            ForEach(FeatureCard.all) { card in
                FeatureCardView(card: card)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Zavrieť") { onClose() }
                .keyboardShortcut(.cancelAction)
                .help("Zavrie sprievodcu. Znova ho spustíte v Nastaveniach, časť Všeobecné, alebo v ponuke Pomocník.")
            Spacer(minLength: 8)
            PageDots(count: steps.count, current: index)
            Spacer(minLength: 8)
            if index > 0 {
                Button("Späť") { go(to: steps[index - 1]) }
                    .keyboardShortcut("[", modifiers: .command)
            }
            advanceButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    /// One button moves on: Preskočiť while the step's integration is off, Pokračovať once
    /// it is on, Začať and Hotovo at the ends. Return presses it.
    @ViewBuilder
    private var advanceButton: some View {
        let title: String = if step == .welcome {
            "Začať"
        } else if isLast {
            "Hotovo"
        } else if status.isComplete(step) {
            "Pokračovať"
        } else {
            "Preskočiť"
        }
        let action = {
            if isLast { onClose() } else { go(to: steps[index + 1]) }
        }
        if title == "Preskočiť" {
            Button(title, action: action)
                .keyboardShortcut(.defaultAction)
        } else {
            Button(title, action: action)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
        }
    }
}

// MARK: - Pieces

private struct StepInfo {
    let symbol: String
    let tint: Color
    let title: String
    let lead: String
    /// One line for the welcome step's list.
    let summary: String

    init(_ step: Onboarding.Step) {
        switch step {
        case .welcome:
            symbol = "signature"
            tint = .indigo
            title = "Vitajte v Chevron7"
            lead = "Chevron7 podpisuje dokumenty kartou alebo mobilom, na Macu aj na štátnych portáloch. Za minútu zapnete prepojenia s prehliadačmi a Finderom a pozriete si, čo aplikácia dokáže."
            summary = ""
        case .safari:
            symbol = "safari"
            tint = .blue
            title = "Rozšírenie pre Safari"
            lead = "S rozšírením podpisujete na slovensko.sk, financnasprava.sk a ďalších portáloch priamo v Safari. Portál zavolá svoj obvyklý podpisovač a Chevron7 ho obslúži."
            summary = "Podpisovanie na štátnych portáloch v Safari."
        case .chrome:
            symbol = "globe"
            tint = .teal
            title = "Rozšírenie pre Chrome"
            lead = "Rovnako podpisujete aj v prehliadačoch Chrome, Edge, Brave, Arc a Vivaldi. Rozšírenie Chevron7 je v Internetovom obchode Chrome."
            summary = "To isté v Chrome, Edge, Brave, Arc a Vivaldi."
        case .finder:
            symbol = "folder"
            tint = .cyan
            title = "Finder"
            lead = "Podpisujte a overujte priamo vo Finderi: rýchla akcia podpíše označené PDF, služba overí podpisy a medzerník ukáže obsah kontajnera."
            summary = "Rýchla akcia, overenie podpisov a náhľad .asice."
        case .features:
            symbol = "sparkles"
            tint = .orange
            title = "Čo ešte Chevron7 dokáže"
            lead = "Krátky prehľad funkcií, ktoré sa oplatí poznať. Podrobnosti sú v príručke."
            summary = "Krátky prehľad funkcií."
        }
    }
}

private struct StepIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 30, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 60, height: 60)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: tint.opacity(0.25), radius: 6, y: 2)
            .accessibilityHidden(true)
    }
}

private struct StatusDot: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(isOn ? Color.green : Color.secondary)
            .accessibilityHidden(true)
    }
}

/// One fact about this Mac: a symbol whose shape, not only its colour, tells on from off.
private struct StatusRow: View {
    enum State { case on, off, unknown }
    static let textInset: CGFloat = 30

    let state: State
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch state {
        case .on: "checkmark.circle.fill"
        case .off: "exclamationmark.triangle.fill"
        case .unknown: "circle.dashed"
        }
    }

    private var tint: Color {
        switch state {
        case .on: .green
        case .off: .orange
        case .unknown: .secondary
        }
    }
}

private struct Hint: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

private struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Krok \(current + 1) z \(count)")
    }
}

/// A short card in the features step.
struct FeatureCard: Identifiable, Equatable {
    let id: String
    let symbol: String
    let tint: Color
    let title: String
    let text: String

    static let all: [FeatureCard] = [
        FeatureCard(id: "card-mobile", symbol: "person.text.rectangle", tint: .blue,
                    title: "Kartou alebo mobilom",
                    text: "Podpíšte kartou v čítačke alebo občianskym preukazom cez Autogram v mobile. Ak máte nastavenú eIDENTITU, podpíšete aj ňou."),
        FeatureCard(id: "form-preview", symbol: "doc.text.magnifyingglass", tint: .teal,
                    title: "Náhľad formulára z portálu",
                    text: "Pred podpisom na portáli uvidíte, čo presne podpisujete: všetky strany PDF aj formulár, ktorý portál pripravil, s prílohami."),
        FeatureCard(id: "visible-signature", symbol: "signature", tint: .indigo,
                    title: "Viditeľný podpis",
                    text: "Do PDF pridáte viditeľný podpis s menom a dátumom alebo s obrázkom vlastnoručného podpisu a umiestnite ho v náhľade."),
        FeatureCard(id: "verify", symbol: "checkmark.seal", tint: .green,
                    title: "Overenie podpisov",
                    text: "Otvorte podpísané PDF alebo kontajner ASiC-E a uvidíte každý podpis, kto ho vytvoril a výsledok overenia voči zoznamom dôveryhodných služieb EÚ."),
        FeatureCard(id: "batch", symbol: "square.stack.3d.up", tint: .orange,
                    title: "Dávkové podpisovanie",
                    text: "Vyberte viac PDF naraz, skontrolujte ich v jednom prehľade a podpíšte všetky s jedným zadaním PIN."),
        FeatureCard(id: "advocates", symbol: "building.columns", tint: .brown,
                    title: "Pre advokátov",
                    text: "Zaručená konverzia so záznamom v EZZK a s AI detekciou bezpečnostných prvkov, ktorá beží priamo na Macu. Autorizácia SAK pridá doložku do kontajnera, ktorý podpísal klient."),
    ]
}

private struct FeatureCardView: View {
    let card: FeatureCard

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: card.symbol)
                .font(.title3.weight(.medium))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(card.tint.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title).font(.headline)
                Text(card.text).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .inspectorCard(padding: 14)
        .accessibilityElement(children: .combine)
    }
}

// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI

/// The first-launch guide in its own window, laid out on a strict grid: a midnight rail
/// on the left with the app icon and the numbered steps (the signing panel's own ground),
/// and on the right one large headline, a tracked label, hairline rules instead of cards
/// and monoline glyphs in the one amber light. Below 600 points the rail folds into a
/// band above the content. Every step can be skipped, Escape closes the guide, and
/// Settings ▸ Všeobecné or Help ▸ Sprievodca Chevron7 opens it again.
struct OnboardingView: View {
    let actions: OnboardingActions
    let onClose: () -> Void
    /// How far the page runs past the visible area, for the snapshot test: 0 or less means it
    /// fits without scrolling.
    var onOverflow: ((CGFloat) -> Void)?
    @State private var status: OnboardingStatus
    @State private var step: Onboarding.Step
    @State private var safariMessage: String?
    @State private var chromeMessage: String?
    @State private var containerMessage: String?
    @State private var showFinderGuide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Narrower than this, the rail becomes a band above the content.
    static let railBreakpoint: CGFloat = 600
    /// The window's size when it opens. Every step fits it without scrolling.
    static let defaultSize = CGSize(width: 680, height: 680)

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
        GeometryReader { proxy in
            let wide = proxy.size.width >= Self.railBreakpoint
            HStack(spacing: 0) {
                if wide {
                    OnboardingRail(steps: steps, current: step, status: status, go: go(to:))
                        .frame(width: 196)
                }
                VStack(spacing: 0) {
                    if !wide {
                        OnboardingBand(index: index, count: steps.count, label: StepInfo(step).label)
                    }
                    ScrollView {
                        page
                            .padding(.horizontal, wide ? 40 : 28)
                            .padding(.top, wide ? 24 : 20)
                            .padding(.bottom, 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(step)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                            - geometry.containerSize.height
                    } action: { _, overflow in
                        onOverflow?(overflow)
                    }
                    Rule()
                    footer
                }
            }
        }
        .frame(minWidth: 480, idealWidth: Self.defaultSize.width, minHeight: 500, idealHeight: Self.defaultSize.height)
        .background(Color(nsColor: .windowBackgroundColor))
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
        status = await actions.refresh()
        if step == .finder { actions.containerChoiceOffered() }
    }

    private func go(to target: Onboarding.Step) {
        if reduceMotion {
            step = target
        } else {
            withAnimation(.smooth(duration: 0.22)) { step = target }
        }
    }

    // MARK: Page

    private var page: some View {
        let info = StepInfo(step)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(String(format: "%02d", index + 1))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(OnboardingStyle.accent)
                TrackedLabel(info.label)
                Spacer(minLength: 0)
                Glyph(info.symbol, size: 20)
            }
            .padding(.bottom, 10)
            Rule()
            Text(info.title)
                .font(.system(size: 32, weight: .bold))
                .tracking(-0.6)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
            Text(info.lead)
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460, alignment: .leading)
                .padding(.top, 8)
                .padding(.bottom, 20)
            content
        }
    }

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
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            ForEach(steps.dropFirst()) { item in
                let info = StepInfo(item)
                Button {
                    go(to: item)
                } label: {
                    GridRow(index: (steps.firstIndex(of: item) ?? 0) + 1, title: info.title, detail: info.summary,
                            state: item == .features ? nil : (status.isComplete(item) ? .on : .pending))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Otvorí tento krok.")
                Rule()
            }
            Note("Nič sa nezapne bez vášho kliknutia. Každý krok môžete preskočiť a sprievodcu spustíte znova v Nastaveniach, časť Všeobecné.")
        }
    }

    private var safari: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            switch status.safariExtension {
            case .enabled:
                StatusLine(state: .on, title: "Rozšírenie Chevron7 je v Safari zapnuté.")
            case .disabled:
                StatusLine(state: .off, title: "Rozšírenie Chevron7 je v Safari vypnuté.",
                           detail: "Portály potom namiesto Chevron7 ponúknu iný podpisovač.")
            case .unknown:
                StatusLine(state: .unknown, title: "Stav rozšírenia sa nepodarilo zistiť.",
                           detail: "Skontrolujte ho v nastaveniach Safari.")
            }
            Rule()
            if status.safariBridgeNeedsAttention {
                StatusLine(state: .off, title: "Prepojenie so Safari treba dokončiť.",
                           detail: "Postup je v Nastaveniach, časť Prehliadač a Finder.")
                Rule()
            }
            ActionRow {
                Button("Otvoriť nastavenia Safari…") { openSafari() }
                    .prominent(status.safariExtension != .enabled)
                if status.safariBridgeNeedsAttention {
                    OpenSettingsButton(pane: .browserFinder) { Text("Otvoriť Nastavenia…") }
                }
            }
            Message(safariMessage)
            Note("V Safari zaškrtnite Chevron7 v zozname rozšírení. Keď sa vrátite, stav sa tu obnoví.")
        }
    }

    private func openSafari() {
        Task { safariMessage = await actions.openSafariSettings() }
    }

    private var chrome: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            switch status.chromium {
            case .installed:
                StatusLine(state: .on, title: status.chromium.text)
            case .needsUpdate:
                StatusLine(state: .off, title: status.chromium.text)
            case .notInstalled, .noBrowser:
                StatusLine(state: .pending, title: status.chromium.text)
            }
            Rule()
            ActionRow {
                if status.hasChromeStore {
                    Button("Pridať do Chrome") {
                        chromeMessage = actions.addToChrome()
                        Task { await refresh() }
                    }
                    .prominent(!status.chromium.isCurrent)
                }
                OpenSettingsButton(pane: .browserFinder) {
                    Text(status.hasChromeStore ? "Ďalšie možnosti…" : "Otvoriť Nastavenia…")
                }
            }
            Message(chromeMessage)
            Note(status.hasChromeStore
                 ? "Chevron7 zapíše do priečinka prehliadača malé prepojenie a otvorí Internetový obchod Chrome. Tam kliknite na Pridať do prehliadača Chrome. Edge, Brave, Arc a Vivaldi to robia rovnako."
                 : "Táto zostava nemá odkaz do Internetového obchodu Chrome. Rozšírenie pridáte ručne podľa návodu v Nastaveniach.")
        }
    }

    private var finder: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            switch status.quickAction {
            case .visible:
                StatusLine(state: .on, title: "Rýchla akcia Podpísať v Chevron7",
                           detail: "V kontextovej ponuke PDF, časť Rýchle akcie.")
            case .hiddenInFinder:
                StatusLine(state: .off, title: "Rýchla akcia Podpísať v Chevron7",
                           detail: "Vo Findere je vypnutá. Zapnete ju medzi rozšíreniami Findera.")
            case .notInstalled:
                StatusLine(state: .pending, title: "Rýchla akcia Podpísať v Chevron7",
                           detail: "Nainštaluje sa pri spustení z priečinka Applications.")
            }
            Rule()
            switch status.verifyService {
            case .available:
                StatusLine(state: .on, title: "Služba Overiť podpisy v Chevron7",
                           detail: "V kontextovej ponuke, časť Služby.")
            case .hiddenInFinder:
                StatusLine(state: .off, title: "Služba Overiť podpisy v Chevron7",
                           detail: "Vypnutá. Zapnete ju v nastaveniach Klávesnica ▸ Klávesové skratky ▸ Služby.")
            }
            Rule()
            switch status.quickLook {
            case .enabled:
                StatusLine(state: .on, title: "Náhľad kontajnerov .asice medzerníkom")
            case .disabled:
                StatusLine(state: .off, title: "Náhľad kontajnerov .asice medzerníkom",
                           detail: "Vypnutý. Zapnete ho medzi rozšíreniami Quick Look.")
            case .notRegistered:
                StatusLine(state: .pending, title: "Náhľad kontajnerov .asice medzerníkom",
                           detail: "Zaregistruje sa pri spustení z priečinka Applications.")
            }
            Rule()
            containerLine
            Rule()
            ActionRow {
                Button("Otvoriť rozšírenia v Systémových nastaveniach…") { actions.openExtensionsSettings() }
                    .prominent(!status.isComplete(.finder))
                if status.quickAction == .hiddenInFinder {
                    Button("Ako aktivovať vo Findere…") { showFinderGuide = true }
                }
            }
            Note("V časti Rozšírenia zapnite Chevron7 pri Finderi a pri Quick Look.")
        }
    }

    @ViewBuilder
    private var containerLine: some View {
        if status.containerIsDefault {
            StatusLine(state: .on, title: "Kontajnery .asice otvára Chevron7",
                       detail: "Dvojklik aj tlačidlo v náhľade.")
        } else {
            StatusLine(state: .optional,
                       title: status.containerHandler.map { "Kontajnery .asice otvára \($0)" }
                           ?? "Kontajnery .asice neotvára žiadna aplikácia",
                       detail: "Chevron7 ich môže otvárať dvojklikom aj z náhľadu. Zmeniť to môžete aj neskôr v Nastaveniach.") {
                Button("Otvárať v Chevron7") {
                    Task {
                        containerMessage = await actions.makeContainerDefault()
                        await refresh()
                    }
                }
                .buttonStyle(OnboardingButtonStyle())
                .padding(.top, 6)
                Message(containerMessage)
            }
        }
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 28, alignment: .top)],
                      alignment: .leading, spacing: 0) {
                ForEach(FeatureCard.all) { card in
                    FeatureEntry(card: card)
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Zavrieť") { onClose() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(OnboardingButtonStyle())
                .help("Zavrie sprievodcu. Znova ho spustíte v Nastaveniach, časť Všeobecné, alebo v ponuke Pomocník.")
            Spacer(minLength: 8)
            if index > 0 {
                Button("Späť") { go(to: steps[index - 1]) }
                    .keyboardShortcut("[", modifiers: .command)
                    .buttonStyle(OnboardingButtonStyle())
            }
            advanceButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// One button moves on: Preskočiť while the step's integration is off, Pokračovať once
    /// it is on, Začať and Hotovo at the ends. Return presses it.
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
        return Button(title) {
            if isLast { onClose() } else { go(to: steps[index + 1]) }
        }
        .keyboardShortcut(.defaultAction)
        .prominent(title != "Preskočiť")
    }
}

// MARK: - Style

/// The guide's one accent: the amber of the app icon's seventh chevron, used as light
/// (glyphs, the step index, the current step's marker), never as a fill. On a light
/// window it is deepened so a thin glyph still reads against white.
enum OnboardingStyle {
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0xB2 / 255, blue: 0x3E / 255, alpha: 1)
            : NSColor(srgbRed: 0x9A / 255, green: 0x62 / 255, blue: 0x0A / 255, alpha: 1)
    })
}

/// The guide's two buttons. The primary one is solid ink (black on a light window, white on
/// a dark one) rather than amber, which stays light, never fill. Both draw their own ground,
/// so the guide looks the same whether its window is key or not and in a capture.
struct OnboardingButtonStyle: ButtonStyle {
    enum Role { case primary, secondary }

    var role: Role = .secondary

    func makeBody(configuration: Configuration) -> some View {
        OnboardingButton(configuration: configuration, role: role)
    }
}

private struct OnboardingButton: View {
    let configuration: ButtonStyle.Configuration
    let role: OnboardingButtonStyle.Role
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(.body.weight(role == .primary ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(minHeight: 30)
            .foregroundStyle(role == .primary ? Color(nsColor: .windowBackgroundColor) : Color.primary)
            .background {
                if role == .primary {
                    shape.fill(Color.primary)
                } else {
                    shape.fill(Color.primary.opacity(configuration.isPressed ? 0.10 : 0.04))
                    shape.strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed && role == .primary ? 0.78 : 1) : 0.4)
    }
}

private extension View {
    /// The step's one action in solid ink, the rest outlined.
    func prominent(_ isProminent: Bool) -> some View {
        buttonStyle(OnboardingButtonStyle(role: isProminent ? .primary : .secondary))
    }
}

// MARK: - Pieces

private struct StepInfo {
    let symbol: String
    /// The tracked label above the headline and the rail's name for the step.
    let label: String
    let title: String
    let lead: String
    /// One line for the welcome step's list.
    let summary: String

    init(_ step: Onboarding.Step) {
        switch step {
        case .welcome:
            symbol = "signature"
            label = "Úvod"
            title = "Vitajte v Chevron7"
            lead = "Podpisujte kartou alebo mobilom, na Macu aj na štátnych portáloch. Za minútu zapnete prepojenia s prehliadačmi a Finderom."
            summary = ""
        case .safari:
            symbol = "safari"
            label = "Safari"
            title = "Rozšírenie pre Safari"
            lead = "Podpisujte na slovensko.sk, financnasprava.sk a ďalších portáloch priamo v Safari. Portál zavolá svoj podpisovač a Chevron7 ho obslúži."
            summary = "Podpisovanie na štátnych portáloch v Safari."
        case .chrome:
            symbol = "globe"
            label = "Chrome"
            title = "Rozšírenie pre Chrome"
            lead = "Rovnako podpisujete v Chrome, Edge, Brave, Arc a Vivaldi. Rozšírenie je v Internetovom obchode Chrome."
            summary = "To isté v Chrome, Edge, Brave, Arc a Vivaldi."
        case .finder:
            symbol = "folder"
            label = "Finder"
            title = "Finder"
            lead = "Rýchla akcia podpíše označené PDF, služba overí podpisy a medzerník ukáže obsah kontajnera."
            summary = "Rýchla akcia, overenie podpisov a náhľad .asice."
        case .features:
            symbol = "square.grid.2x2"
            label = "Funkcie"
            title = "Čo ešte Chevron7 dokáže"
            lead = "Krátky prehľad funkcií, ktoré sa oplatí poznať. Podrobnosti sú v príručke."
            summary = "Krátky prehľad funkcií."
        }
    }
}

/// The left column: the app icon on its midnight ground, the guide's name and the steps
/// as a numbered index. The current step carries the amber marker.
private struct OnboardingRail: View {
    let steps: [Onboarding.Step]
    let current: Onboarding.Step
    let status: OnboardingStatus
    let go: (Onboarding.Step) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .shadow(color: Chevron7Brand.amber.opacity(0.25), radius: 8)
                .accessibilityHidden(true)
                .padding(.bottom, 14)
            Text("CHEVRON7")
                .font(.caption2.weight(.semibold))
                .tracking(1.6)
                .foregroundStyle(Chevron7Brand.duskGrey)
            Text("Sprievodca")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Chevron7Brand.signalWhite)
                .padding(.top, 2)
                .padding(.bottom, 26)
            ForEach(Array(steps.enumerated()), id: \.element) { offset, item in
                let isCurrent = item == current
                Button {
                    go(item)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(String(format: "%02d", offset + 1))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(isCurrent ? Chevron7Brand.amber : Chevron7Brand.duskGrey)
                        Text(StepInfo(item).label)
                            .font(.callout.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Chevron7Brand.signalWhite : Chevron7Brand.haze)
                        Spacer(minLength: 4)
                        if item != .welcome, item != .features, status.isComplete(item) {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Chevron7Brand.haze)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, 9)
                    .padding(.leading, 14)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(isCurrent ? Chevron7Brand.amber : Color.white.opacity(0.12))
                            .frame(width: isCurrent ? 2 : 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Krok \(offset + 1): \(StepInfo(item).title)")
                .accessibilityValue(isCurrent ? "aktuálny" : "")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
            Spacer(minLength: 16)
            Text("Nič sa nezapne bez vášho kliknutia.")
                .font(.caption)
                .foregroundStyle(Chevron7Brand.duskGrey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [Chevron7Brand.midnight, Chevron7Brand.deepIndigo],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Chevron7Brand.amber.opacity(0.10), .clear],
                               center: UnitPoint(x: 0.2, y: 0.08), startRadius: 0, endRadius: 200)
                LinearGradient(colors: [.clear, Chevron7Brand.amber.opacity(0.45), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(width: 1)
            }
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }
}

/// The rail folded for a narrow window: the icon, the guide's name and where you are.
private struct OnboardingBand: View {
    let index: Int
    let count: Int
    let label: String

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            Text("CHEVRON7 · SPRIEVODCA")
                .font(.caption2.weight(.semibold))
                .tracking(1.4)
                .foregroundStyle(Chevron7Brand.haze)
            Spacer(minLength: 8)
            Text(String(format: "%02d / %02d", index + 1, count))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Chevron7Brand.amber)
                .accessibilityLabel("Krok \(index + 1) z \(count), \(label)")
        }
        .padding(.horizontal, 28)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .background {
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Chevron7Brand.midnight, Chevron7Brand.deepIndigo],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, Chevron7Brand.amber.opacity(0.45), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(height: 1)
            }
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }
}

/// A hairline rule, the grid's only separator.
private struct Rule: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

private struct TrackedLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(1.4)
            .foregroundStyle(.secondary)
    }
}

/// A monoline SF Symbol in the amber light, unboxed, one weight everywhere.
private struct Glyph: View {
    let name: String
    let size: CGFloat

    init(_ name: String, size: CGFloat = 17) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image(systemName: name)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size, weight: .light))
            .foregroundStyle(OnboardingStyle.accent)
            .accessibilityHidden(true)
    }
}

private enum LineState {
    case on, off, unknown, pending, optional

    var label: String {
        switch self {
        case .on: "Zapnuté"
        case .off: "Vypnuté"
        case .unknown: "Nezistené"
        case .pending: "Nezapnuté"
        case .optional: "Voliteľné"
        }
    }

    /// Shape and word carry the state, never a hue.
    var symbol: String {
        switch self {
        case .on: "checkmark"
        case .off: "exclamationmark.triangle"
        case .unknown, .pending: "circle.dashed"
        case .optional: "circle"
        }
    }

    /// Vypnuté in full ink, everything else secondary: the one hue stays the amber of the glyphs.
    var tint: Color {
        self == .off ? .primary : .secondary
    }
}

/// The state tag at the right end of a row: a small symbol and a tracked word.
private struct StateTag: View {
    let state: LineState

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: state.symbol)
                .font(.caption2.weight(.semibold))
            Text(state.label.uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(1.0)
        }
        .foregroundStyle(state.tint)
        .fixedSize()
    }
}

/// One fact about this Mac in the grid: title and detail flush left, the state tag right.
private struct StatusLine<Extra: View>: View {
    let state: LineState
    let title: String
    var detail: String?
    @ViewBuilder var extra: () -> Extra

    init(state: LineState, title: String, detail: String? = nil,
         @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        self.state = state
        self.title = title
        self.detail = detail
        self.extra = extra
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                extra()
            }
            Spacer(minLength: 0)
            StateTag(state: state)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

/// A row of the welcome step's index: the number, the step and its state.
private struct GridRow: View {
    let index: Int
    let title: String
    let detail: String
    let state: LineState?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(String(format: "%02d", index))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(OnboardingStyle.accent)
                .frame(width: 22, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let state { StateTag(state: state) }
            Image(systemName: "arrow.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct ActionRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { content() }
            VStack(alignment: .leading, spacing: 8) { content() }
        }
        .buttonStyle(OnboardingButtonStyle())
        .padding(.top, 14)
    }
}

private struct Message: View {
    let text: String?

    init(_ text: String?) { self.text = text }

    var body: some View {
        if let text {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
    }
}

/// The step's footnote: small, secondary, flush left under the actions.
private struct Note: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 460, alignment: .leading)
            .padding(.top, 14)
    }
}

/// One feature of the tour.
struct FeatureCard: Identifiable, Equatable {
    let id: String
    let symbol: String
    let title: String
    let text: String

    static let all: [FeatureCard] = [
        FeatureCard(id: "card-mobile", symbol: "person.text.rectangle",
                    title: "Kartou alebo mobilom",
                    text: "Kartou v čítačke, občianskym preukazom cez Autogram v mobile alebo eIDENTITOU."),
        FeatureCard(id: "form-preview", symbol: "doc.text.magnifyingglass",
                    title: "Náhľad formulára z portálu",
                    text: "Pred podpisom na portáli vidíte celé PDF aj formulár s prílohami."),
        FeatureCard(id: "visible-signature", symbol: "signature",
                    title: "Viditeľný podpis",
                    text: "Meno a dátum alebo obrázok podpisu, umiestnený priamo v náhľade."),
        FeatureCard(id: "verify", symbol: "checkmark.seal",
                    title: "Overenie podpisov",
                    text: "Kto podpísal PDF alebo kontajner a výsledok overenia voči zoznamom EÚ."),
        FeatureCard(id: "batch", symbol: "square.stack.3d.up",
                    title: "Dávkové podpisovanie",
                    text: "Viac PDF naraz, v jednom prehľade a s jedným zadaním PIN."),
        FeatureCard(id: "advocates", symbol: "building.columns",
                    title: "Pre advokátov",
                    text: "Zaručená konverzia so záznamom v EZZK a AI detekciou prvkov na Macu. Autorizácia SAK do kontajnera klienta."),
    ]
}

/// A feature in the tour's typographic grid: a rule above, the glyph, the title, the text.
private struct FeatureEntry: View {
    let card: FeatureCard

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Glyph(card.symbol, size: 18)
                .frame(height: 22, alignment: .leading)
            Text(card.title)
                .font(.body.weight(.semibold))
            Text(card.text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // The rule sits above each entry, so the rules of one grid row line up whatever
        // the length of the text below them.
        .overlay(alignment: .top) { Rule() }
        .accessibilityElement(children: .combine)
    }
}

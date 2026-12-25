// SPDX-License-Identifier: EUPL-1.2
import AppKit
import Chevron7Kit
import PDFKit
import SwiftUI

/// Asks another person to sign the open PDF on their own iPhone.
struct ClientSigningSheet: View {
    let store: SigningSessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var flow: ClientSigningCoordinator
    /// Only for the comparison below. Never saved, never part of the invitation.
    @State private var recipient = ""
    private let serverName: String
    private let access: RemoteAccess?

    init(store: SigningSessionStore, services: ClientSigningServices) {
        self.store = store
        serverName = services.serverName
        access = services.access
        _flow = State(initialValue: ClientSigningCoordinator(services: services))
    }

    var body: some View {
        ClientSigningContent(
            stage: flow.stage, released: flow.releasedDocument, serverName: serverName, access: access,
            fileName: store.sourceURL?.lastPathComponent ?? "", document: store.document,
            folder: store.sourceURL.map { store.outputDirectory(for: $0).lastPathComponent } ?? "",
            addsToExisting: store.preservesSourceBytes, canStart: store.canSignRemotely, recipient: $recipient,
            start: {
                Task {
                    await store.sign(viaMobile: true, mobileMethod: .chevron7Client, phone: flow)
                    dismiss()
                }
            },
            release: flow.release, refuse: flow.refuse,
            cancel: {
                flow.cancel()
                // A running request ends through `store.sign`, which then closes the sheet.
                if !flow.started { dismiss() }
            })
            .task { access?.load() }
            // Without the sheet nobody could end the request, and it blocks other signing.
            .onDisappear { if flow.started { flow.cancel() } }
    }
}

/// Draws one stage. Snapshot tests render every stage without a connection.
struct ClientSigningContent: View {
    let stage: ClientSigningCoordinator.Stage
    var released = false
    var serverName = RemoteRelay.development.serverName
    var access: RemoteAccess?
    let fileName: String
    let document: PDFDocument?
    let folder: String
    var addsToExisting = false
    var canStart = true
    @Binding var recipient: String
    var start: () -> Void = {}
    var release: () -> Void = {}
    var refuse: () -> Void = {}
    var cancel: () -> Void = {}

    @State private var confirmsCancel = false

    private var expected: String { recipient.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Label("Skúšobná verzia. Posielajte iba vzorové dokumenty.", systemImage: "testtube.2")
                .font(.callout).foregroundStyle(.orange)
            Divider()
            content.fixedSize(horizontal: false, vertical: true)
            Divider()
            actions.controlSize(.large)
        }
        .padding(24).frame(width: 520)
        .alert("Zrušiť žiadosť?", isPresented: $confirmsCancel) {
            Button("Čakať na podpis", role: .cancel) {}
            Button("Zrušiť žiadosť", role: .destructive, action: cancel)
        } message: {
            Text("Klient už má PDF a možno ho práve podpisuje. Podpísaný dokument sa na tento Mac nevráti.")
        }
        .onChange(of: stage) { confirmsCancel = false }
    }

    private var header: some View {
        HStack(spacing: 14) {
            thumbnail
            VStack(alignment: .leading, spacing: 3) {
                Text("Požiadať klienta o podpis").font(.title2.bold())
                Text(fileName).lineLimit(1).truncationMode(.middle).privacySensitive()
                Text("Počet strán: \(document?.pageCount ?? 0)").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var thumbnail: some View {
        if let page = document?.page(at: 0) {
            Image(nsImage: page.thumbnail(of: NSSize(width: 88, height: 124), for: .cropBox))
                .resizable().scaledToFit().frame(width: 44, height: 62)
                .border(Color.secondary.opacity(0.4)).accessibilityHidden(true).privacySensitive()
        }
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case .form: form
        case .checkingFile: progress("Kontrolujem, či sa PDF dá podpísať na iPhone…")
        case .invitation(let links): invitation(links)
        case .proving:
            progress("Klient sa pripojil. Čakám, kým priloží občiansky preukaz…",
                     "PDF je stále iba na tomto Macu.")
        case .review(let name): review(name)
        case .signing:
            progress("Klient dostáva PDF. Čakám, kým ho prečíta a podpíše…",
                     "Nechajte Chevron7 otvorené. Kým žiadosť trvá, iné podpisovanie v Chevron7 čaká.")
        case .checkingReturn: progress("Kontrolujem obsah PDF, podpis a časovú pečiatku…")
        case .finished: progress("Ukončujem žiadosť…")
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Komu") {
                TextField("Komu", text: $recipient, prompt: Text("Meno a priezvisko klienta"))
                    .labelsHidden().textFieldStyle(.roundedBorder)
            }
            Text("Meno zostane na tomto Macu. Porovnáte ho s menom na občianskom preukaze.")
                .font(.callout).foregroundStyle(.secondary)
            if let access { RemoteAccessField(access: access) }
            Label("PDF zostane u vás, kým nepotvrdíte klienta.", systemImage: "lock").font(.headline)
            Text("Klient potrebuje Chevron7 na iPhone a občiansky preukaz. Obaja nechajte aplikáciu otvorenú. Pozvánka platí 15 minút.")
            Text("PDF pôjde šifrovane cez \(serverName). Server obsah nevidí, vidí však IP adresy, čas a veľkosť prenosu.")
                .font(.callout).foregroundStyle(.secondary)
            if access != nil {
                Text("Pred odoslaním pozvánky Chevron7 overí prístup kancelárie. Služba pozná kanceláriu, IP adresu Macu, čas a počet žiadostí, nie klienta ani dokument.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Klient podpíše PDF bez viditeľnej pečiatky a bez prevodu na PDF/A. Časovú pečiatku vydá Sectigo. Dostane iba odtlačok podpisu a uvidí IP adresu jeho iPhonu.")
                .font(.callout).foregroundStyle(.secondary)
            if addsToExisting {
                Text("Dokument už obsahuje podpis. Pôvodné podpisy zostanú zachované.")
            }
            Text("Podpísané PDF uložíme do priečinka \(folder).").font(.callout)
        }
    }

    private func invitation(_ links: RemoteLinks) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pošlite klientovi obe časti pozvánky").font(.headline)
            InvitationPart(number: 1, channel: "E-mailom", action: "Pripraviť e-mail", service: .composeEmail, link: links.mail)
            InvitationPart(number: 2, channel: "Správou", action: "Pripraviť správu", service: .composeMessage, link: links.sms)
            Text("Neposielajte ich spolu. Kto má obe, môže sa pripojiť namiesto klienta. PDF však bez vášho potvrdenia nedostane.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Čakám na klienta. Pozvánka platí do \(links.expires.formatted(date: .omitted, time: .shortened)).")
            }
        }
    }

    private func review(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Je to váš klient?").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Žiadate").foregroundStyle(.secondary)
                    Text(expected).font(.title3)
                }
                GridRow {
                    Text("Na preukaze").foregroundStyle(.secondary)
                    Text(name).font(.title3.bold())
                }
            }
            .privacySensitive()
            if !ClientSigningContent.sameWords(expected, name) {
                Label("Mená sa líšia. Overte si, kto sa pripojil.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text("Preukaz s týmto menom je pri iPhone, ktorý má obe časti pozvánky. Rovnaké meno môže mať aj niekto iný a platnosť preukazu sme neoverovali. Ak si nie ste istí, zavolajte klientovi na číslo, ktoré už poznáte.")
                .font(.callout)
            Text("Po potvrdení klient PDF uvidí. Sprístupnenie sa nedá vziať späť.").font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Only decides whether to show a warning. Equal names are never presented as a confirmation.
    static func sameWords(_ first: String, _ second: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "sk_SK"))
                .split { !$0.isLetter }.map(String.init).sorted()
        }
        return words(first) == words(second)
    }

    private func progress(_ text: String, _ detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        HStack {
            switch stage {
            case .form:
                Button("Zavrieť", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Vytvoriť pozvánku", action: start).keyboardShortcut(.defaultAction)
                    .disabled(expected.isEmpty || !canStart || access?.hasKey == false)
            case .review:
                // Neither answer is on Return. The release has to be a deliberate click.
                Button("Nie je to môj klient", action: refuse).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Potvrdiť klienta a sprístupniť PDF", action: release)
            case .signing:
                // Not on Escape. The client may be signing right now.
                Button("Zrušiť žiadosť…") { confirmsCancel = true }
                Spacer()
            case .checkingFile, .invitation, .proving:
                Button("Zrušiť žiadosť", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
            case .checkingReturn, .finished:
                // The signature has arrived. Stopping now would only lose it.
                Button("Zrušiť žiadosť") {}.disabled(true)
                Spacer()
            }
        }
    }
}

/// One half of the invitation. The person sends it themselves, Chevron7 only prepares the message.
private struct InvitationPart: View {
    let number: Int
    let channel: String
    let action: String
    let service: NSSharingService.Name
    let link: URL
    @State private var copied = false

    private var text: String { ClientInvitationText.body(number: number, link: link) }

    var body: some View {
        HStack {
            Text("\(number). \(channel)").frame(width: 100, alignment: .leading)
            Button(action) {
                let service = NSSharingService(named: service)
                service?.subject = ClientInvitationText.subject
                service?.perform(withItems: [text])
            }
            .disabled(NSSharingService(named: service)?.canPerform(withItems: [text]) != true)
            Button(copied ? "Skopírované" : "Kopírovať") {
                NSPasteboard.general.clearContents()
                // Clipboard managers skip concealed content. The link is a secret for 15 minutes.
                NSPasteboard.general.setString(text, forType: .string)
                NSPasteboard.general.setString("", forType: .init("org.nspasteboard.ConcealedType"))
                copied = true
            }
            .accessibilityLabel("Kopírovať \(number). časť pozvánky")
        }
    }
}

/// Neither message names the client, the document or the matter.
enum ClientInvitationText {
    static let subject = "Žiadosť o podpis v Chevron7"

    static func body(number: Int, link: URL) -> String {
        """
        Žiadosť o podpis v Chevron7, \(number). časť z 2.

        Druhú časť dostanete inou cestou. Obe otvorte na iPhone s aplikáciou Chevron7. Pozvánka platí 15 minút.

        \(link.absoluteString)
        """
    }
}

# Settings structure: six places named after the work

Date: 2026-12-23
Status: proposal, waiting for the owner's approval. No app code changed yet.
Branch: `claude/settings-redesign-89e8b2` (starts from PR #181)
Replaces the pane structure of `2026-10-06-settings-redesign-design.md`; its visual language stays.

## Why

The owner cannot find things such as graphic signatures. Panes are split by technology, a global
switch hides rows that other screens send people to, and iPhone settings live in two panes.

## Problems found

### Dead ends

1. `ZakoVerificationView.swift:473`: "Pridať službu v Nastaveniach…" opens the last used pane, and the
   target section is hidden while "Rozšírené nastavenia" is off. The service is needed for a
   guaranteed conversion of an electronic document in Ostrá evidencia.
2. `DetectorTrainingOverview.swift:123`, `EZZKStatusChecker.swift:94`, `ZakoVerificationView.swift:475` and
   the Finder guide tell people to look under "Rozšírené".
3. A paired iPhone can be forgotten only inside the sheet that sends a PDF to it (`NearbySigningSheet`).
4. "Evidenčné čísla" in Ostrá evidencia is a section with one sentence and nothing to do.

### Fields nothing reads

`ezzkNotificationEmail`, `ezzkEdeskAddress` and the profile's `officeAddress` are saved and shown, but no
code outside Settings and the model reads them. `ezzkUsername` is stored and not shown.

### Same thing in several places or under several names

- Timestamp service: "Aktívna TSA" (Settings), no label (signing inspector), "Služba TSA" (batch). One value.
  The engine also keeps `preferences.timestampSource`, a fallback without any UI for requests that name no
  authority. It gets no row.
- Detection provider: two plain choices in Settings, five raw technical names in the conversion canvas.
  "Interný režim" and "Vypnuté" do the same: both add no model, and the built-in rules always run
  (`ZakoSessionStore.buildPipeline`).
- eIdentita portal address: Settings (Advanced) and the setup sheet.
- Name and IČO: once in the profile, once in the EZZK account; the app warns when they differ.
- "Quick Action" in Settings, "Rýchla akcia" in the guide and the manual.
- "Asistenti AI" and "AI a učenie" sound alike and have nothing in common.

### Wrong home or wrong label

- "Dokumenty na Macu a iPhone" is in Všeobecné, the rest of the iPhone in Mobil a eIdentita.
- The switch "Ponúkať podpis občianskym preukazom s NFC cez iPhone" turns off every phone route:
  Chevron7 na iPhone, Autogram v mobile and eIdentita, also for portals.
- The learning controls belong to guaranteed conversion only, but sit under "AI".
- Folder and retention of portal copies are Advanced, the switch that makes copies is not.
- `BrowserFinderSettingsPane.swift:381` names "the Software s.r.o."; 1.41.0 is signed by Human in the Loop.
- Checking for updates exists only as a menu item.

### Jargon

TSA, "Vektorová zachovávajúca", "Rasterizovaná garancia", on-device, prompt, dataset, recall,
endpoint, Base URL, Quick Action, API.

### Settings-like actions elsewhere

- Help menu: Sprievodca (also in Všeobecné) and the plugin link (opens Asistenti AI). Both stay.
- File menu: "Otvoriť nedávne ▸ Vymazať menu" next to the switch in Všeobecné. Both stay.
- The first-run guide repeats Safari, Chrome, Finder and .asice. It stays; its texts that name panes change
  (`OnboardingView.swift:176`, `:196`, `:336`).
- The Finder signing window says its choices are changed "v hlavnom okne", which is correct and stays.
- "Keychain" and "Kľúčenka" are both used. Settings use "Kľúčenka", the consent text keeps its wording
  unless the owner approves a new one.

## Approaches

- **A. Six places by task, search, details per section (recommended).** Conversion becomes one place. Every
  row can be reached by a link or by search. Costs one long pane (Zaručená konverzia).
- **B. Keep eight panes, rename and move rows.** Smallest change. The conversion stays spread over three
  panes and the switch still hides targets of links.
- **C. Keep everything, add search only.** Helps those who know the word. The order stays illogical.

## Proposal

| # | Pane | Key | Old keys that open it |
|---|---|---|---|
| 1 | Podpisovanie | `signing` | `signing` |
| 2 | Zaručená konverzia | `conversion` | `conversion`, `profile`, `ezzk`, `ai` |
| 3 | iPhone a mobil | `mobile` | `mobile` |
| 4 | Safari, Chrome a Finder | `browserFinder` | `browserFinder` |
| 5 | Asistenti AI | `assistants` | `assistants` |
| 6 | Všeobecné | `general` | `general` |

- **The global switch goes away.** Technical rows sit in a collapsed "Podrobnosti" row at the end of the
  pane they belong to. It opens by itself while it holds a non-default value (`SettingsAdvancedState`), when
  a link points inside it, and when search finds something in it. `settings.showAdvanced` is no longer read.
- **Search** in the sidebar over a fixed index of rows with everyday and technical synonyms ("TSA", "asice",
  "QR", "pečiatka", "občiansky"). A result opens the pane, scrolls to the section and marks it. The index
  covers rows in Podrobnosti and in sheets, and leaves out features the build does not offer.
- **Links land on a section**, not only on a pane: `SettingsRoute` carries a pane and an optional section.
- **First open** shows Podpisovanie. A trashable second copy of the app still opens pane 4 first.
- **Remembered signing choices stay where they are used** (format, timestamp on or off, PDF/A, stamp,
  certificate, batch packaging, client output). Podpisovanie says so in one sentence, and search finds it.
- **Stored values do not change.** Only display labels change, never raw values.

## Map of every setting

| Today | Setting | New place |
|---|---|---|
| Podpisovanie | Grafické podpisy: add, remove, Odstránené vo Finderi | Podpisovanie, first section |
| Podpisovanie | Aktívna TSA | Podpisovanie: "Časovú pečiatku vydáva" |
| Podpisovanie | Adresa, Otestovať spojenie | Podpisovanie, Podrobnosti |
| Podpisovanie (Rozšírené) | Vlastné TSA servery | Podpisovanie, Podrobnosti: "Vlastné služby časovej pečiatky" |
| Podpisovanie | Režim PDF/A | Podpisovanie: "Prevod do PDF/A", "Zachovať text" / "Previesť na obrázky" |
| Profil advokáta | Profiles: add, remove, active | Zaručená konverzia: "Kto konverziu vykonáva" |
| Profil advokáta | Meno, funkcia, číslo SAK, IČO, kancelária, právnická osoba | Zaručená konverzia, same section |
| Profil advokáta | Adresa kancelárie | hidden, value kept |
| EZZK | Login, heslo, názov osoby, IČO, Pripojiť, Odpojiť | Zaručená konverzia: "Účet EZZK", empty name and IČO offer "Prevziať z profilu" |
| EZZK | Odosielanie záznamov | Zaručená konverzia, one line in "Účet EZZK" |
| EZZK (Rozšírené) | Kvalifikovaná služba validácie | Zaručená konverzia, always visible: "Overenie podpisov klienta" |
| EZZK (Rozšírené) | Prostredie EZZK and addresses | Zaručená konverzia, Podrobnosti, same confirmation |
| EZZK (Rozšírené) | Postup od 1. 1. 2027 vopred | Zaručená konverzia, Podrobnosti; not shown once the date has passed |
| EZZK (Rozšírené) | Overenie záznamu | Zaručená konverzia, Podrobnosti |
| EZZK (Rozšírené) | Evidenčné čísla | Podrobnosti, only in Testovacia evidencia |
| EZZK (Rozšírené) | Notifikačný e-mail, Adresa eDesk | hidden, values kept |
| AI a učenie | Poskytovateľ detekcie | Zaručená konverzia, Podrobnosti: "Model navyše", one picker. Stored `disabled` shows as "Žiadny, len tento Mac" and is not rewritten |
| AI a učenie | Klasifikovať neisté nálezy (Apple Intelligence) | same section |
| AI a učenie | Učiť sa z potvrdených a odmietnutých prvkov | same section |
| AI a učenie | Counts, Vymazať, Exportovať dataset | sheet "Učenie a vlastný detektor…" |
| AI a učenie | Vlastný detektor: Otvoriť trénovanie, Vrátiť, Exportovať, Pripomínať | same sheet |
| AI a učenie (Rozšírené) | oMLX, Ollama, vlastné API, prompt | Zaručená konverzia, Podrobnosti: "Iný model na hľadanie prvkov" |
| Mobil a eIdentita | Ponúkať podpis … cez iPhone | iPhone a mobil: "Ponúkať podpis mobilom" |
| Mobil a eIdentita | Chevron7 na iPhone (text) | iPhone a mobil, plus paired state and "Zabudnúť iPhone…" |
| Všeobecné | Dokumenty na Macu a iPhone | iPhone a mobil: "Spoločné dokumenty" |
| Mobil a eIdentita | Autogram v mobile (text) | iPhone a mobil: "Ďalšie aplikácie cez QR kód" |
| Mobil a eIdentita | eIdentita stav, Nastaviť eIdentitu… | same section |
| Mobil a eIdentita (Rozšírené) | Portál eIdentity, Odstrániť kľúč | eIdentita sheet; the status row names the test or production portal |
| Mobil a eIdentita (Rozšírené) | Server Autogram v mobile | iPhone a mobil, Podrobnosti |
| Prehliadač a Finder | Ďalšie kópie Chevron7 | Safari, Chrome a Finder, first when present |
| Prehliadač a Finder | Safari: prepojenie, rozšírenie | Safari, Chrome a Finder |
| Prehliadač a Finder | Chrome a ďalšie prehliadače | same |
| Prehliadač a Finder | Ukladať podpísané dokumenty aj lokálne | "Kópie dokumentov z portálov" |
| Prehliadač a Finder (Rozšírené) | Priečinok kópií, Presunúť do Koša | same section, visible while copies are on |
| Prehliadač a Finder | Quick Action | Finder: "Rýchla akcia Podpísať v Chevron7" |
| Prehliadač a Finder | Kontajnery .asice otvára | Finder: "Súbory .asice otvára" |
| Prehliadač a Finder (Rozšírené) | Obnoviť služby macOS | Podrobnosti |
| Asistenti AI | everything | unchanged |
| Všeobecné | Naposledy otvorené dokumenty | Všeobecné |
| Všeobecné | Sprievodca | Všeobecné |
| Menu Chevron7 | Skontrolovať aktualizácie… | stays, also a button in Všeobecné |
| Detection menu in the conversion | five raw names | same names as in Settings |
| Moje podpisy window | hidden in releases | unchanged, hidden; its Settings link goes to iPhone a mobil |
| Signing inspector, batch, conversion output | remembered choices | unchanged |

## Does not change

The confirmation before Ostrá evidencia, the timestamp rules (Sectigo by default, BOSA for PDF batches,
guaranteed conversion only Sectigo), the `TimestampAuthority` notes, consent texts, `PhoneSync` and client signing stay as they are.

## Not checked

The window with live device status: previews run with `settingsReadDeviceStatus` off.

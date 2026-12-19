# Chevron7 pre Codex a Claude Code

Plugin projektu Chevron7 umožňuje na Macu skontrolovať podpisy v PDF a ASiC-E, overiť ich platnosť a pripraviť dokument na podpis. Pred podpisom si dokument pozriete a každý podpis osobne potvrdíte v aplikácii Chevron7. BOK ani PIN nikdy nepíšte do chatu.

Od verzie 1.36.0 môžete požiadať „Vytvor kópiu PDF/A-2b a priprav ju na podpis s časovou pečiatkou.“ Chevron7 overí kópiu cez veraPDF. Pred podpisom skontrolujte jej vzhľad v okne Chevron7. Ak prevod vyžaduje zásah do podpisov, formulára alebo príloh, automatický postup sa zastaví. Pôvodný súbor ostane zachovaný. Tento prevod nenahrádza zaručenú konverziu.

V kompatibilnom chate sa výsledok zobrazí na karte s podrobnosťami podpisov, v ostatných klientoch ako text. Pri načítaní dokončenej úlohy sa skontroluje aj uložený podpis. Ak sa overenie nepodarí, skontrolujte uložený dokument. Podpis neopakujte.

## Postupy v plugine od verzie 1.38.0

| Skill | Príklad zadania |
|---|---|
| `dokument` | „Nechaj ma vybrať dokument a ukáž podpisy bez overenia.“ |
| `qes` | „Pri každom podpise over, či ide o KEP a ktoré prílohy pokrýva.“ |
| `qts` | „Má každý podpis kvalifikovanú časovú pečiatku? Rozlíš pečiatku údajov od pečiatky podpisu.“ |
| `pdfa` | „Vytvor kópiu PDF/A-2b a priprav ju na podpis s časovou pečiatkou.“ |

Plugin obsahuje postupy aj nástroje MCP. Samotné pripojenie servera MCP bez pluginu tieto postupy neinštaluje. Samostatné pridanie alebo obnovenie časovej pečiatky cez MCP zatiaľ nie je dostupné.

## Inštalácia z aplikácie od verzie 1.35.0

1. Nechajte Chevron7 v priečinku Aplikácie ako `/Applications/Chevron7.app`. Otvorte **Nastavenia ▸ Asistenti AI** alebo **Pomocník ▸ Pluginy pre Codex, Claude Code a MCP…**.
2. Vyberte **Codex** alebo **Claude Code**. Ak Chevron7 nájde podporovaný podpísaný nástroj, kliknite na **Nainštalovať…**. Po potvrdení klient pridá lokálny katalóg z aplikácie a nainštaluje plugin do predvoleného používateľského profilu. Znova otvorte klienta a začnite nový chat.
3. Vlastný profil alebo iná inštalácia klienta môže vyžadovať ručný postup uvedený nižšie. Ak už máte katalóg z GitHubu, spravujte ho priamo v klientovi. Zvoľte iba jeden spôsob pripojenia.

Pre iného lokálneho klienta vyberte **Iný klient MCP**. Ak podporuje formát `mcpServers`, skopírujte JSON a pridajte položku `chevron7` k ostatným serverom. Pri vlastnom formulári zvoľte prenos `stdio`, program `/Applications/Chevron7.app/Contents/Helpers/chevron7` a dva samostatné argumenty `mcp` a `--inbox`. Otvorte novú reláciu.

## Ručná inštalácia z GitHubu

1. Nainštalujte [Chevron7 pre macOS od verzie 1.33.0](https://github.com/originalmagneto/chevron7/releases/latest) do priečinka Aplikácie ako `/Applications/Chevron7.app`. Aplikáciu raz otvorte.
2. V Termináli spustite príkazy pre svojho klienta a potom otvorte novú reláciu. Ak už máte Chevron7 nastavený ručne ako MCP server, používajte iba jedno pripojenie.

### Codex

```sh
codex plugin marketplace add originalmagneto/chevron7
codex plugin add chevron7@chevron7
```

### Claude Code

```sh
claude plugin marketplace add originalmagneto/chevron7
claude plugin install chevron7@chevron7
```

## Prvá skúška bez karty

Napíšte **„Nechaj ma vybrať PDF a over jeho podpisy. Nič nepodpisuj.“** V Claude Code môžete použiť aj `/chevron7:dokument`. Otvorí sa okno macOS. Vyberte skúšobný dokument a kliknite na **Vybrať pre asistenta**. Cestu k súboru nemusíte písať. Výber môžete zrušiť.

Pri prvom výbere vznikne súkromný priečinok `~/Chevron7-MCP`. Z iného priečinka sa doň uloží kópia. Ak už je dokument v tomto priečinku, použije sa priamo. Pri zhode názvov sa existujúci súbor neprepíše. Kópie aj výsledky v priečinku zostávajú. Vo Finderi ho otvoríte cez ⇧⌘G a `~/Chevron7-MCP`. Po práci presuňte potrebné súbory na ich miesto a nepotrebné kópie odstráňte.

### Podpis

Môžete pokračovať vetou **„Priprav vybrané PDF na podpis s časovou pečiatkou.“** Skontrolujte dokument, formát a cieľ priamo v Chevron7. Výber dokumentu sám o sebe nič nepodpíše.

Pri podpise nechajte reláciu otvorenú až do uloženia výsledku. Ak sa spojenie preruší, skontrolujte stav v Chevron7 aj cieľový súbor. Neopakujte podpis naslepo.

## Údaje a oprávnenia

Oba pluginy pracujú s tým istým priečinkom. Vkladajte doň iba dokumenty určené pre asistentov. Ak priečinok už existuje, musí patriť vám a mať oprávnenia `700` bez dodatočných prístupových práv. Symbolický odkaz aplikácia odmietne.

Plugin spúšťa lokálny nástroj z aplikácie cez štandardný vstup a výstup. Nemá prístup k registru konverzií ani EZZK. Priečinok obmedzuje nástroje Chevron7. Iné nástroje asistenta môžu mať vlastné oprávnenia. Cesty, mená podpisujúcich a výsledky kontroly môžu byť súčasťou konverzácie u poskytovateľa AI. Pri overovaní môže Chevron7 načítať zoznamy dôveryhodných služieb a údaje o zrušení certifikátov. Pred výberom mobilnej služby alebo časovej pečiatky skontrolujte cieľ v aplikácii.

Ak chcete povoliť výlučne kontrolu, namiesto inštalácie pluginu použite [samostatnú konfiguráciu MCP](../../Chevron7/docs/INTEGRATIONS.md#mcp-host-configuration) s parametrom `--read-only`. Vypnite ostatné pripojenia k Chevron7.

Zdrojom oboch katalógov je [repozitár Chevron7](https://github.com/originalmagneto/chevron7). [Hlásenie problémov](https://github.com/originalmagneto/chevron7/issues) prosím posielajte bez dokumentov, kódov a osobných údajov.

## Odpojenie

V správe pluginov asistenta vypnite alebo odinštalujte Chevron7. Pri ručnom pripojení odstráňte len položku `chevron7` zo zoznamu serverov MCP. Znova otvorte klienta. Súbory v `~/Chevron7-MCP` zostanú na Macu aj po odpojení.

### Interaktívne karty od verzie 1.39.0

Ak chat povoľuje volania z karty, tlačidlom **Konvertovať** vytvoríte overenú kópiu PDF/A-2b. **Podpísať** otvorí osobné potvrdenie pre PAdES s časovou pečiatkou. Ikonou nastavení môžete ešte pred odoslaním zvoliť ASiC-E alebo podpis bez pečiatky. Skontrolujte dokument a potvrďte podpis v Chevron7.

Karta priebežne obnovuje stav žiadosti, kým je viditeľná. Počas čakania na potvrdenie môžete žiadosť zrušiť. Aktualizáciu môžete vyžiadať aj tlačidlom **Obnoviť stav**. Ak je výsledok neistý, skontrolujte aplikáciu a výstupný priečinok. Žiadosť neopakujte.

Názov pluginu v pokyne nie je povinný. Skúste „Kto podpísal túto zmluvu?“, „Má to časovú pečiatku?“ alebo „Skontroluj PDF/A“. O výbere postupu rozhoduje hostiteľ.

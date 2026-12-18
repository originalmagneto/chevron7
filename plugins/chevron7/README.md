# Chevron7 pre Codex a Claude Code

Plugin projektu Chevron7 umožňuje na Macu skontrolovať podpisy v PDF a ASiC-E, overiť ich platnosť a pripraviť dokument na podpis. Pred podpisom si dokument pozriete a každý podpis osobne potvrdíte v aplikácii Chevron7. BOK ani PIN nikdy nepíšte do chatu.

## Príprava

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

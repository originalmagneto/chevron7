# Príručka Chevron7

Podrobný popis toho, čo Chevron7 robí a ako. Stiahnutie, požiadavky a inštalácia sú v [README](../README.md#stiahnutie), zostavenie zo zdrojov v [DEVELOPMENT.md](../Chevron7/docs/DEVELOPMENT.md).

- [Prvé spustenie](#prvé-spustenie)
- [Asistenti AI](#asistenti-ai)
- [Podpisovanie](#podpisovanie)
- [Podpisovanie na štátnych weboch](#podpisovanie-na-štátnych-weboch)
- [Zaručená konverzia](#zaručená-konverzia)
- [Detekcia bezpečnostných prvkov a učenie](#detekcia-bezpečnostných-prvkov-a-učenie)
- [Kde sú vaše súbory](#kde-sú-vaše-súbory)

## Prvé spustenie

Po novej inštalácii Chevron7 raz otvorí sprievodcu, ktorý vás prevedie prepojeniami s prehliadačmi a Finderom a predstaví hlavné funkcie. Kroky sú očíslované v stĺpci vľavo, v úzkom okne v pruhu nad obsahom. Pri každom kroku vidíte, čo je na Macu už zapnuté (**Zapnuté** s fajkou), čo je vypnuté (oranžové **Vypnuté** s trojuholníkom), čo ešte zapnuté nie je alebo čo aplikácia nevie zistiť (**Nezapnuté** a **Nezistené** s prerušovaným kruhom) a čo je na vás (**Voliteľné**).

| Krok | Čo urobíte |
|---|---|
| Rozšírenie pre Safari | **Otvoriť nastavenia Safari…** otvorí zoznam rozšírení v Safari, kde Chevron7 zaškrtnete. Po návrate sa stav obnoví sám. |
| Rozšírenie pre Chrome | **Pridať do Chrome** zapíše prepojenie a otvorí rozšírenie v Internetovom obchode Chrome, rovnako ako v Nastaveniach. Krok sa ukáže, len ak je na Macu Chrome, Edge, Brave, Arc alebo Vivaldi. |
| Finder | Stav rýchlej akcie **Podpísať v Chevron7**, služby **Overiť podpisy v Chevron7** a náhľadu kontajnerov medzerníkom. **Otvoriť rozšírenia v Systémových nastaveniach…** vás pošle tam, kde ich zapnete. Tu si aj vyberiete, či má kontajnery .asice otvárať Chevron7; na to sa aplikácia potom v tej istej verzii už nepýta. |
| Čo ešte Chevron7 dokáže | Krátky prehľad o podpise kartou alebo mobilom, náhľade formulára z portálu, viditeľnom podpise, overení podpisov, dávkovom podpisovaní a funkciách pre advokátov. |

Nič sa nezapne bez vášho kliknutia. Každý krok preskočíte tlačidlom **Preskočiť**, Esc alebo **Zavrieť** sprievodcu zatvorí. Enter pokračuje na ďalší krok a ⌘[ sa vráti späť. Sprievodca sa sám neotvorí, keď Chevron7 spustí podpis zo Safari alebo z Chrome, rýchla akcia či služba vo Finderi alebo otvorenie dokumentu, ani kým prebieha podpis, autorizácia alebo odosielanie do EZZK; vtedy počká na ďalšie bežné spustenie. Ak ste Chevron7 používali už pred aktualizáciou, sám sa neotvorí vôbec. Od začiatku ho kedykoľvek spustíte v **Nastavenia ▸ Všeobecné ▸ Spustiť sprievodcu znova** alebo v ponuke **Pomocník ▸ Sprievodca Chevron7…**.

## Asistenti AI

Na úvodnej stránke sprievodcu alebo na prázdnej obrazovke podpisovania po aktualizácii kliknite na **Pluginy pre Codex a Claude Code**. Upozornenie môžete zavrieť krížikom. Inštaláciu nájdete kedykoľvek aj v **Nastavenia ▸ Asistenti AI** a v ponuke **Pomocník**.

1. Nechajte aplikáciu v priečinku Aplikácie. Vyberte si **Codex** alebo **Claude Code**. Ak je k dispozícii tlačidlo **Nainštalovať…**, po potvrdení klient pridá katalóg z balíka Chevron7 a nainštaluje plugin do predvoleného profilu. Inak použite zobrazené príkazy. Pri voľbe **Iný klient MCP** získate nastavenie pre lokálne pripojenie. Používajte iba jeden spôsob pripojenia pre každého asistenta.
2. Znova otvorte asistenta a do nového chatu napíšte „Nechaj ma vybrať PDF a over jeho podpisy. Nič nepodpisuj.“ Vyberte skúšobný dokument v okne Macu. Na túto skúšku nepotrebujete kartu.
3. Ak požiadate o prípravu podpisu, skontrolujte dokument a potvrďte podpis priamo v Chevron7. Do chatu nikdy nepíšte BOK ani PIN.

Od verzie 1.36.0 môžete požiadať „Vytvor kópiu PDF/A-2b a priprav ju na podpis s časovou pečiatkou.“ Chevron7 overí kópiu cez veraPDF. Pred podpisom skontrolujte jej vzhľad v okne Chevron7. Ak prevod vyžaduje zásah do podpisov, formulára alebo príloh, automatický postup sa zastaví. Pôvodný súbor ostane zachovaný. Tento prevod nenahrádza zaručenú konverziu.

V kompatibilnom chate sa výsledok zobrazí na karte s podrobnosťami podpisov, v ostatných klientoch ako text. Pri načítaní dokončenej úlohy sa skontroluje aj uložený podpis. Ak sa overenie nepodarí, skontrolujte uložený dokument. Podpis neopakujte.

Keď asistent pripraví PDF na podpis s časovou pečiatkou a máte s Macom prepojený iPhone, okno **Potvrdiť podpis** ponúkne **Podpísať na iPhone**. iPhone podpíše PDF občianskym preukazom a pridá časovú pečiatku, preto sa pri podpise bez pečiatky a pri kontajneri .asice táto voľba neponúka. Kartou, cez Autogram v mobile alebo eIDENTITU podpíšete ako doteraz.

Nástroje Chevron7 v tomto režime pracujú so spoločným priečinkom `~/Chevron7-MCP`. Kópie a výsledky tam ostávajú aj po odpojení. Cesty, mená podpisujúcich a výsledky overenia môže vidieť poskytovateľ asistenta. Prečítajte si [podrobný postup, oprávnenia a odpojenie](../plugins/chevron7/README.md).

## Podpisovanie

1. Otvorte PDF cez `⌘O`, potiahnutím do okna, dvojklikom alebo cez **Otvoriť v** vo Finderi. Vo Finderi môžete použiť aj samostatnú rýchlu akciu. Pri podpise v okne aplikácie sa výsledok uloží vedľa pôvodného súboru s príponou `_podpisane`. Ak tam už taký súbor je, nový dostane číslo, napríklad `zmluva_podpisane (2).pdf`. Ak do priečinka nemožno zapisovať alebo ak z inej aplikácie potiahnete obrázok či dokument bez pôvodnej cesty, výsledok nájdete vo výstupnom priečinku aplikácie.
2. Ak vyberiete alebo potiahnete do okna viac PDF naraz, otvorí sa [kontrola dávky](#dávkové-podpisovanie). Ak ste ich pridávali po jednom, použite vo fronte **Podpísať všetky**. Kontajner ASiC-E otvorte samostatne.
3. Ak má byť podpis aj viditeľný na strane, kliknite pod dokumentom na **[Vložiť podpis…](#vizuálny-podpis)**. V paneli vyberte formát, certifikát a prípadne časovú pečiatku.
4. Podpíšte cez **Podpísať KEP** (karta v čítačke) alebo telefónom (občiansky preukaz s NFC). Tlačidlo sa volá **Podpísať na iPhone**, ak dokument vie prevziať váš iPhone s Chevron7, inak **Podpísať mobilom**.
   Ak sa podpísať ešte nedá, dôvod je pri tlačidle, napríklad **Vložte občiansky preukaz alebo kartu do čítačky.** Dlhšiu správu otvorí **Celá správa**.
5. Skontrolujte výsledok. Obrazovka po podpise ukáže podpisy dokumentu a ich overenie. Povie aj to, či je vizuálny podpis na strane.

### Vizuálny podpis

Vizuálny podpis je obrázok vášho podpisu alebo meno a čas na strane PDF. Elektronický podpis nenahrádza, ten pridá až karta alebo telefón. Vkladá sa **pred podpísaním**.

Riadok **Vizuálny podpis** pod dokumentom vždy ukazuje, či na strane je. Kliknite na **Vložiť podpis…**. Keď už podpis máte uložený, vloží sa rovno. Prvýkrát si vyberiete:

| Možnosť | Ako funguje |
|---|---|
| **Odfotiť iPhonom** | Podpíšte sa na biely papier a odfoťte ho. Mac z obrázka odstráni papier. |
| **Nakresliť** | Myšou alebo na trackpade. |
| **Vybrať obrázok** | PNG, JPEG alebo PDF. Pri PDF s viacerými stranami vyberiete stranu. |
| **Iba meno a čas** | Bez obrázka. Na strane vidíte presne to, čo sa vloží. |

Pred vložením uvidíte, ako bude podpis vyzerať. Ak sa papier odstránil zle, prepínač **Odstrániť papier z pozadia** vypnite alebo skúste novú fotku.

Podpis sa umiestni na voľné miesto pod textom na poslednej strane. Ak tam miesto nie je, riadok napíše **Skontrolujte, či neprekrýva text.** Na strane ho posuniete, zväčšíte aj otočíte myšou. Iný podpis, stranu alebo vzhľad vyberiete cez **Zmeniť…**, tam sú aj tlačidlá na posun a veľkosť bez myši a **Vrátiť na pôvodné miesto**. **Odobrať** ho zo strany odstráni, uložený podpis ostane.

Čo je dobré vedieť:

- Do už podpísaného dokumentu ho pri podpise v kontajneri ASiC-E ani pri podpise mobilom vložiť nemožno, zmenil by podpísaný obsah.
- Ak sú v PDF poznámky, ktorých text by sa stratil, Chevron7 to povie pred podpísaním. Podpíšte ho kartou vo formáte PAdES alebo bez vizuálneho podpisu.
- Pri ASiC-E a podpise mobilom sa strany s vizuálnym podpisom zapíšu nanovo. Text ostane, no odkazy v dokumente, záložky a vypĺňacie polia už nebudú aktívne. Vyplnené hodnoty ostanú viditeľné. Pri PAdES kartou sa pôvodné PDF nemení, podpis sa iba pridá.
- Pri podpise cez Chevron7 na iPhone sa vizuálny podpis z Macu neprenesie. Mac to pred odoslaním povie a podpísať môžete bez neho.

Uložené podpisy spravujete v **Nastavenia ▸ Podpisovanie ▸ Vizuálny podpis**, aj bez otvoreného dokumentu, alebo cez **Súbor ▸ Vizuálny podpis…**. Ceruzkou podpis pomenujete. Odstránený sa presunie do priečinka, ktorý otvoríte cez **Odstránené vo Finderi**, a vrátite ho cez **Pridať podpis…**.

Nápovedu pri prvom otvorení dokumentu zobrazíte znova cez **Pomocník ▸ Ukázať nápovedy znova**.

### Sken z iPhonu na podpis

Na prvej obrazovke Podpisovania kliknite na **Naskenovať iPhonom…** a zvoľte **Importovať z iPhonu alebo iPadu** a pri svojom zariadení **Skenovať dokumenty**. iPhone alebo iPad musí byť prihlásený do toho istého Apple účtu. Po naskenovaní vyberiete, kam sa sken uloží, a uložené PDF sa otvorí na podpis. Podpísaný súbor vznikne vedľa neho. Ak ukladanie zrušíte, Chevron7 sa opýta, či má sken zahodiť. V **Dokumentoch** sa sken pridá rovno do spoločného priečinka. Uložiť ho inam ponúkne aplikácia iba vtedy, keď sa pridať nedá.

Ak Mac zariadenie nenájde, zvoľte v tej istej ponuke **Prepojiť iPhone alebo iPad…**. Okno má tri časti:

- **Skenovanie.** Nič sa nepáruje. Mac a iPhone alebo iPad potrebujú rovnaký Apple účet s dvojfaktorovým overením, zapnuté Wi-Fi aj Bluetooth a majú byť blízko seba, najviac 10 metrov.
- **Podpisovanie.** Kliknite na **Prepojiť iPhone**. Na iPhone otvorte Chevron7, potom Nastavenia a **Prijať z Macu**. Na oboch zariadeniach porovnajte šesť číslic a potvrďte ich. Žiadny dokument sa pritom neposiela. iPad takto prepojiť netreba, občiansky preukaz číta iba iPhone. Táto časť chýba, ak vaša verzia podpis cez iPhone neponúka.
- **Spoločné dokumenty.** Otvorí nastavenie priečinka, ktorý vidí Mac, iPhone aj iPad.

### Poslanie dokumentu

Tlačidlo **Poslať** hore v okne odovzdá súbor do Mailu, cez AirDrop alebo inej aplikácii. Nájdete ho po podpise, po dokončenej alebo zrušenej dávke, v **Dokumentoch** pri vybranom dokumente a po zaručenej konverzii. Z dávky pošle všetky podpísané súbory, spoločný kontajner iba raz. Z konverzie pošle iba súbor pre klienta, nie záznam o konverzii. V ponuke dokumentu v **Dokumentoch** a v zozname podpísaných dokumentov v bočnom paneli je **Poslať…**. Dokument, ktorý je iba v iCloude, najprv stiahnite.

Súbor môžete aj potiahnuť do e-mailu alebo do Findera: v Dokumentoch za ikonu alebo názov, po podpise za názov pod náhľadom a v dávke za názov podpísaného dokumentu. Vždy vznikne kópia a originál zostane na mieste.

### Dokumenty z iného zariadenia

V **Dokumentoch** sú PDF a kontajnery .asice, ktoré máte spoločné na Macu, iPade a iPhone. Keď tam z iného zariadenia pribudne nepodpísané PDF, pri **Dokumentoch** v bočnom paneli sa zobrazí počet a v zozname má riadok označenie **Nový**. Počet zmizne, keď Dokumenty otvoríte. Dokumenty, ktoré pridáte priamo v Chevron7 na tomto Macu, sa nepočítajú. Podpísané súbory a súbory .asice tiež nie.

Ak je Chevron7 spustený a pracujete v inej aplikácii, Mac vás na nové dokumenty upozorní jedným oznámením. Je v ňom iba počet, nikdy názov. Kliknutím otvoríte Dokumenty, nič sa tým nepodpisuje. O povolenie sa Chevron7 opýta raz, keď Dokumenty otvoríte. Rozhodnutie platí aj pre oznámenia o konverziách a podpisoch z Findera a zmeníte ho v Nastaveniach systému v časti Oznámenia.

Dokument otvorený na podpis môžete nechať na iné zariadenie: hore v okne alebo v ponuke Súbor zvoľte **Uložiť bez podpisu do Dokumentov**. Kópia si ponechá názov, nič neprepíše a otvorený dokument sa nezmení. Voľba sa ponúka, keď máte pripojený priečinok a otvorené PDF nie je podpísané ani uložené v Dokumentoch.

### Podpísané dokumenty a ich overenie

Ak sa súbor po otvorení alebo kontrole dávky zmenil, Chevron7 ho nepodpíše. Otvorte ho znova a skontrolujte jeho obsah.

Podpísané PDF aj kontajner `.asice` alebo `.sce` otvoríte z Findera dvojklikom, cez **Otvoriť v** alebo potiahnutím na ikonu v Docku. Chevron7 sa v ponuke **Otvoriť v** ponúka aj vtedy, keď kontajnery `.asice` má na Macu na starosti iná aplikácia. Dokument sa otvorí na obrazovke podpisovania so stromom podpisov: pri každom podpise je podpisujúci, druh podpisu (KEP, kvalifikovaná pečať, nekvalifikovaný) a výsledok overenia, a to aj pri podpisoch vnorených v dokumentoch vnútri kontajnera. Najprv sa ukáže rýchle čítanie, overenie voči európskym zoznamom dôveryhodných služieb dobehne na pozadí. **Overiť znova** overenie zopakuje, **Overiť aj na slovensko.sk** otvorí štátnu overovaciu službu v prehliadači. Overenie v aplikácii je informatívne.

K už podpísanému dokumentu pridáte ďalší podpis tlačidlom **Pridať ďalší podpis**. Podpísané PDF ani kontajner sa pritom nemenia: PDF sa nekonvertuje do PDF/A ani sa doň nevpaľuje pečiatka a kontajner sa rozšíri o nový podpis, aby pôvodné podpisy ostali platné. Kontajner rozšíri podpis kartou alebo váš iPhone s aplikáciou Chevron7. Aplikácie cez QR kód to nevedia.

### Autorizácia SAK

Pri elektronickej autorizácii podľa uznesenia Predsedníctva SAK č. 20/6/2026 (čl. 8 písm. b) a čl. 10 ods. 2) otvorte kontajner ASiC-E, ktorý podpísal klient. V inšpektore sa ukáže karta **Autorizácia SAK**:

1. **Uložiť PDF z kontajnera…** uloží presne to PDF, ktoré klient podpísal. Ak je v kontajneri viac PDF, vyberiete si, ktoré. Do registra autorizácií nahrajte toto PDF, nie pôvodný súbor, pretože portál ho pred podpisom mohol zmeniť (slovensko.sk ho napríklad prevádza na PDF 1.4) a register by doložku vygeneroval k inému súboru.
2. Doložku z registra pridáte tlačidlom **Pridať doložku autorizácie…**. Karta ukáže jej názov a SHA-256, ktorý môžete porovnať so záznamom v registri.
3. Podpíšte kartou. Doložka sa pridá do kontajnera popri dokumentoch klienta, ktoré ostanú bajt po bajte rovnaké aj s podpisom klienta. Váš podpis pokryje dokument aj doložku a dostane kvalifikovanú časovú pečiatku.
4. Chevron7 pred uložením overí, že nový podpis pokrýva každý dokument aj doložku, má časovú pečiatku a že podpisy klienta sa nezmenili. Výsledok neuloží, ak niečo z toho neplatí alebo ak autorita z Nastavení nevydala kvalifikovanú pečiatku. Kontajner `<názov>_autorizovane.asice` uloží vedľa pôvodného, ktorý nezmení. Ten nahrajte do registra v deň autorizácie.

Do registra sa Chevron7 nepripája, pretože SAK nezverejnila rozhranie pre iné aplikácie. Doložku si stiahnete a výsledok nahráte v aplikácii SAK sami. Autorizácia potrebuje podpis kartou. Kontajner s podpisom CAdES alebo taký, v ktorom podpis klienta pokrýva aj zoznam súborov, Chevron7 odmietne, lebo doložku by doň nevložil bez narušenia podpisu.

<details>
<summary><strong>Stavy podpisu a dôveryhodnosti</strong></summary>

| Stav | Význam |
|---|---|
| Platný | Podpis je neporušený a certifikát vedie k dôveryhodnej službe v zozname EÚ. |
| Neplatný | Dokument sa po podpise zmenil alebo certifikát nesedí. V dávke sa zablokuje len tento dokument, ostatné pokračujú. |
| Neurčitý | Zoznam dôveryhodných služieb sa nedal načítať alebo kvalifikácia sa nedá určiť. Nie je to platný ani neplatný podpis a dávku neblokuje. |
| DEMO | Ukážkový podpis bez skutočnej karty. Nie je právne záväzný. |

</details>

### Karta a ovládač

Chevron7 podpisuje občianskym preukazom (eID), advokátskym preukazom SAK, kartami I.CA a Disig a ďalšími kartami s ovládačom PKCS#11. Ovládač karty od jej vydavateľa (k občianskemu preukazu eID klient) treba nainštalovať samostatne. Keď je karta v čítačke, ale jej ovládač na Macu chýba, ukazovateľ karty dole v bočnom paneli napíše **Chýba ovládač karty** a odkáže na stránku, kde si ho stiahnete.

Pri občianskom preukaze sa BOK zadáva v okne eID klienta; pri ostatných kartách sa PIN zadáva v Chevron7. Certifikát občianskeho preukazu si Chevron7 po prvom načítaní zapamätá, takže meno do vizuálneho podpisu už nezisťuje cez ďalší BOK. Pamätá si len údaje z certifikátu, nikdy BOK ani PIN; každý podpis potvrdzujete v okne eID klienta. Keď vložíte iný preukaz, prvý pokus sa zastaví bez podpisu a pri ďalšom si ho Chevron7 načíta. Ak pole PIN necháte prázdne, aplikácia si ho pri **Podpísať KEP** vypýta.

### Časová pečiatka

Kvalifikovanú časovú pečiatku zapnete prepínačom pri podpise, v dávke aj v Nastaveniach (Podpisovanie). Ponuka obsahuje iba kvalifikované služby (predvolené Sectigo Qualified, BOSA, ktorá vo svojich podmienkach uvádza nekomerčné použitie, a CA Disig, ktorá vyžaduje zmluvu s Disigom) a vlastné adresy; pri vlastnej adrese aplikácia upozorní, že jej kvalifikáciu nevie overiť. Bez pečiatky sa podpisuje úrovňou B, rovnako ako v aplikácii Autogram. Pri podpise mobilom pridáva pečiatku služba v telefóne a obrazovka po podpise ukáže autoritu, ktorú overenie v pečiatke našlo.

### Dávkové podpisovanie

**Podpísať všetky** vo fronte podpisovania skontroluje všetky dokumenty naraz: načíta certifikát (PIN sa zadá raz pre celú dávku), overí existujúce podpisy jednou validáciou a naplánuje názvy výstupov. Karta **Nastavenie dávky** je formulár, v ktorom sa všetko dá zmeniť až do spustenia; zmena sa hneď prejaví v plánovaných výstupoch, bez opätovného čítania karty.

| Voľba | Čo robí |
|---|---|
| Formát podpisu | **PAdES** (podpis priamo v každom PDF, výstup `<názov>_podpisane.pdf`) alebo **ASiC-E (XAdES)**. |
| Balenie ASiC-E | **Samostatný kontajner pre každý dokument** (predvolené) alebo **Jeden spoločný kontajner**, v ktorom je každé PDF samostatným dokumentom jedného podpisu. Aplikácia si poslednú voľbu pamätá. |
| Názov kontajnera | Pri spoločnom kontajneri predvyplnený ako `<prvý dokument>_podpisane`. Nepovolené znaky sa nahradia a existujúci súbor sa nikdy neprepíše (pridá sa „(2)“). |
| Časová pečiatka | Zapína sa priamo v dávke, s výberom služby. Pri viacerých PDF sa namiesto Sectigo použije BOSA, lebo Sectigo žiada medzi pečiatkami odstup aspoň 15 sekúnd. Kontajnery ASiC-E ostávajú na Sectigo, preto je pri väčšej dávke vhodnejší jeden spoločný kontajner. Neplatná adresa služby nechá dávku pripravenú, ale nedovolí ju spustiť. |
| PDF/A | Konverzia do PDF/A pred podpisom. Už podpísané PDF sa nekonvertujú ani nepečiatkujú. |
| Vizuálny podpis | Vzhľad sa preberá z náhľadu. Ak ste podpis nepresúvali, v každom dokumente sa nájde voľné miesto. Ak ste mu miesto vybrali sami, použije sa vo všetkých. Kde by mohol prekryť text, riadok dokumentu napíše **Skontrolujte, či neprekrýva text.** Už podpísané PDF v kontajneri ASiC-E ho nedostanú a riadok to povie. |

Riadok **Výstup** vždy povie, čo vznikne, napríklad „3 kontajnery, každý dokument vo vlastnom …_podpisane.asice“. Po spustení sa voľby zamknú; rovnaké údaje zapíše aj **Exportovať protokol…**. Kontajnery ASiC-E sa do dávky nepridávajú, podpisujú sa samostatne.

### Podpis mobilom

Bez čítačky podpíšete dokument občianskym preukazom s NFC a iPhonom. Tlačidlo **Podpísať na iPhone** alebo **Podpísať mobilom** má šípku, pod ktorou sú tieto cesty.

**Chevron7 na iPhone.** Ak ju vaša verzia ponúka, dokument prejde priamo na váš spárovaný iPhone, bez QR kódu a servera. Pošlete tak PDF aj podpísaný súbor `.asice` alebo `.sce` do 32 MB. Na iPhone si otvorte každý súbor v ňom a potvrďte podpis občianskym preukazom. Nový podpis zahŕňa všetky súbory a vždy má časovú pečiatku Sectigo. Mac pred uložením skontroluje, že sa okrem neho nič nezmenilo, a výsledok uloží vedľa pôvodného súboru. Ak iPhone súbor podpísať nevie, napríklad preto, že je v ňom elektronický formulár, Chevron7 to povie hneď po otvorení. Doložku autorizácie pridáte iba podpisom kartou.

**Autogram v mobile.** Mac odošle dokument aj jeho šifrovací kľúč službe Autogram v mobile (autogram.slovensko.digital). V aplikácii [Autogram v mobile](https://sluzby.slovensko.digital/autogram-v-mobile/) naskenujete QR kód, z ktorého telefón načíta kľúč. Po podpise v telefóne si Mac podpísaný súbor stiahne, overí a uloží rovnako ako pri karte. Registráciu nepotrebujete.

**eIDENTITA (štátna aplikácia).** Ide cez portál Autogram: dokument sa nahrá do vášho balíka na portáli, QR kód naskenujete aplikáciou eIDENTITA a podpísaný dokument sa stiahne späť. Dokument ostáva v histórii portálu. Treba to raz nastaviť v **Nastavenia ▸ iPhone a mobil ▸ Nastaviť eIdentitu…**: prihlásite sa na portál (predvolený je testovací portál, na ktorom Slovensko.Digital dnes sprístupňuje API), požiadate o zapnutie API prístupu pre vašu organizáciu, vložíte verejný kľúč z Chevron7 na portál a prepíšete ID organizácie do Chevron7. Súkromný kľúč ostáva iba v Keychaine.

<p align="center">
  <img src="diagrams/mobile-signing.svg" alt="Sekvencia podpisu mobilom cez Autogram v mobile" width="100%">
</p>

| Čo platí | Detail |
|---|---|
| Formát a pečiatka | Rovnaké voľby ako pri karte: podpis v PDF alebo kontajner ASiC-E. Zapnutú časovú pečiatku pridá služba mobilu, nie autorita z Nastavení. |
| Vizuálny podpis | Pri Autograme v mobile a eIDENTITE sa do PDF vloží na Macu ešte pred odoslaním. Pri Chevron7 na iPhone sa neprenáša. |
| Zaručená konverzia | Vyžaduje mandátny certifikát, ktorý mobil nemá. Podpis z mobilu bez neho aplikácia odmietne, nič neuloží a evidenciu nezmení. ZaKo mobilom je dostupná len v skúšobnom režime EZZK. |
| Hranice | Mobil číta len občiansky preukaz, nie kartu SAK. |

### Rýchla akcia vo Finderi

Označte vo Finderi jedno alebo viac PDF, prípadne priečinok, a v kontextovej ponuke zvoľte **Rýchle akcie ▸ Podpísať v Chevron7**. Hlavné okno sa neotvorí. Nad Finderom sa ukáže malé okno so zoznamom súborov, formátom, časovou pečiatkou, PDF/A a certifikátom z karty v čítačke; platia voľby, ktoré ste naposledy použili v Chevron7. Pri každom PDF vidíte, ako sa bude volať podpísaný súbor. Vznikne vedľa pôvodného s príponou `_podpisane` a nič sa neprepíše. Podpis spustíte až tlačidlom **Podpísať**. Kartu s PIN-om (napríklad I.CA) najprv overíte tlačidlom **Pokračovať**, okno potom ukáže certifikát z karty a podpis ešte raz potvrdíte. PIN sa použije iba na tento podpis a neukladá sa. Pri eID zadáte BOK v okne eID klienta, nie v Chevron7. Finder medzitým nečaká a po zatvorení okna dostane klávesnicu späť. Rýchlu akciu spúšťajte z kontextovej ponuky. Po spustení tlačidlom **⋯** v paneli ukážky ostane Finder zaseknutý, kým doň neklikniete. Robí to pri každej rýchlej akcii, nielen pri Chevron7. Pri každom PDF okno ukazuje jeho stav: pripravené, čaká, podpisuje sa, podpísané alebo zlyhalo, a pri viacerých dokumentoch aj celkový priebeh. **Zastaviť po tomto dokumente** nechá rozpracovaný dokument dopodpísať a uložiť a ďalšie nezačne. Jeden podpísaný dokument ohlási notifikácia, kliknutím naň ho ukáže Finder a okno sa zavrie samo. Pri viacerých dokumentoch, po zastavení alebo pri chybe okno ostane otvorené so zhrnutím: koľko sa podpísalo, čo zlyhalo a prečo, a **Ukázať vo Finderi** ukáže podpísané súbory. Z Findera sa podpisuje iba PDF, kartou a bez vizuálnej pečiatky. Už podpísané PDF dostane ďalší podpis a pôvodné podpisy ostanú. Kontajnery, iné súbory, podpis mobilom alebo umiestnenie pečiatky riešite cez **Otvoriť v Chevron7** v tom istom okne. Naraz podpíšete najviac 100 súborov. Podpisy v PDF alebo kontajneri ASiC-E overíte cez **Služby ▸ Overiť podpisy v Chevron7** v tej istej ponuke. Ak rýchlu akciu vo Finderi nevidíte, **Nastavenia ▸ Safari, Chrome a Finder** ukážu, či ju Finder zobrazuje, a cez **Ako aktivovať vo Finderi…** vás prevedú zapnutím.

### Náhľad kontajnera medzerníkom

Ak máte vo Finderi zapnutý panel s náhľadom (**Zobraziť ▸ Zobraziť náhľad**), stačí kontajner .asice označiť. V paneli vpravo uvidíte druh kontajnera, podpisujúcich, časy, časové pečiatky a zoznam súborov. Keď panel roztiahnete, ukáže aj strany dokumentov.

Označte vo Finderi kontajner .asice a stlačte medzerník. Prvá strana náhľadu je prehľad: druh kontajnera a formát podpisu (XAdES alebo CAdES), pri každom podpise karta s menom z certifikátu, označením mandátneho certifikátu, úrovňou (napríklad XAdES BASELINE T), časom, ktorý podpis uvádza, časovou pečiatkou s jej časom a vydavateľom, vydavateľom certifikátu a súbormi, ktoré podpis pokrýva. Pod kartami je zoznam súborov s veľkosťou a počtom strán; podpisy PAdES vnútri vložených PDF sa ukážu ako samostatné karty. Za prehľadom nasledujú strany vložených PDF. Náhľad podpisy neoveruje: certifikáty, pečiatky ani zmeny nekontroluje a hovorí to sivá poznámka **Neoverené**. Overenie získate otvorením kontajnera v Chevron7. Pre samostatné PDF ukazuje Finder vlastný náhľad systému macOS. Tlačidlo vpravo hore v náhľade otvára kontajner v aplikácii, ktorú má Mac pre súbory .asice nastavenú ako predvolenú. Ak to nie je Chevron7, ponúkne vám to zmeniť [sprievodca pri prvom spustení](#prvé-spustenie). Inak sa aplikácia po inštalácii a po každej aktualizácii raz opýta, či ich má otvárať ona. Zmeniť to môžete aj v **Nastavenia ▸ Safari, Chrome a Finder**.

## Podpisovanie na štátnych weboch

Rozšírenie Chevron7 pre Safari podpisuje priamo na slovensko.sk (schránka aj nove.slovensko.sk), financnasprava.sk, sluzby.orsr.sk, eformulare.socpoist.sk, obcan.justice.sk, rpvs.gov.sk, konto.bratislava.sk, eform.esluzbykosice.sk a www.esluzbykosice.sk (na www.esluzbykosice.sk zatiaľ bez odoslaného podania). Portál zavolá svoj obvyklý podpisovač a Chevron7 ho obslúži namiesto neho. Prehliadač a aplikácia sa spoja priamo v Macu, bez otvoreného portu a bez internetu.

| Čo platí | Detail |
|---|---|
| Spustenie | Chevron7 netreba mať otvorený. Pri požiadavke sa spustí na pozadí, bez ikony v Docku a bez hlavného okna, a ukáže iba okno podpisu nad oknom Safari. Po podpise, zrušení alebo chybe sa vrátite rovno do Safari. |
| Potvrdenie | Stránka nepodpíše nič ticho. Každá požiadavka otvorí okno s adresou stránky, ktorá o podpis žiada: vľavo všetky strany PDF a **Otvoriť náhľad**, vpravo karta a mobil. Naraz sa spracúva jedna požiadavka. |
| Karty | Karta I.CA: po vložení sa zameria pole PIN a Enter načíta certifikáty. Občiansky preukaz: certifikáty sa vopred nečítajú a BOK sa zadáva v okne eID klienta, okno podpisu ostane pod ním. Keď sa okno eID klienta zavrie, okno podpisu sa vráti pred prehliadač a po podpise krátko potvrdí, že je hotovo. |
| Mobil | **Mobilom cez eID** podpíšete priložením občianskeho preukazu k telefónu, bez čítačky. Ak máte s Macom prepojený iPhone s Chevron7 a stránka žiada podpis bez časovej pečiatky, tlačidlo sa volá **Podpísať na iPhone**. Podpíšete tak PDF, elektronický formulár aj viac dokumentov naraz. Dokument prejde priamo do vášho iPhonu: otvorte na ňom Chevron7, skontrolujte dokument a priložte preukaz. Mac podpis skontroluje a až potom ho odovzdá stránke. Potrebujete aj novú verziu Chevron7 v iPhone, na formuláre a viac dokumentov aspoň 0.24 (70). So staršou vás Mac vyzve na aktualizáciu a dokument neodošle. Ostatné aplikácie nájdete pod šípkou. Ak sa spojenie preruší po odoslaní, podpis neopakujte a pozrite sa v iPhone do časti **Z portálov**. V ostatných prípadoch je na tlačidle **Autogram v mobile**, ktorý podpíše PDF aj elektronický formulár, alebo pri nastavenej eIDENTITE a podpise PDF **Vybrať aplikáciu**. Podpisové karty ako I.CA mobilom nefungujú, vložte ich do čítačky. |
| Náhľad formulára | Formuláre finančnej správy, napríklad kontrolný výkaz DPH, sa ukážu ako vyplnený formulár. Prepínač **Formulár** a **Podpisovaný text** ukáže aj text, na ktorý sa podpis odkazuje. Keď Chevron7 niektorý údaj vo formulári nenájde, napríklad novší rok, upozorní vás naň. Upozornenie nemusí zachytiť všetko, rozhodujúci je podpisovaný text. Podobu formulára Chevron7 sťahuje z verejného registra formulárov; údaje z vášho podania sa neodosielajú. |
| Formuláre a prílohy | Chevron7 podpíše aj formulár, ktorý portál pripraví ako hotový kontajner. Keď portál pridá k jednému podpisu viac dokumentov (formulár a PDF prílohy), podpíšu sa jedným podpisom v jednom kontajneri ASiC-E a okno pri každom ukáže **Náhľad**. Viac dokumentov naraz sa podpíše, len keď je medzi nimi PDF, a to kartou alebo cez Chevron7 na iPhone. Pred odoslaním formulára do iPhonu si Mac môže stiahnuť jeho prázdny vzor zo štátneho servera. Údaje z formulára sa tam neposielajú. |
| Formát | Určuje ho portál, nie nastavenia. PDF, ktoré nove.slovensko.sk pýta v obálke ASiC-E, sa podpíše ako kontajner s pôvodným PDF vnútri, kartou aj mobilom. |
| Časová pečiatka | Portály pýtajú podpis bez pečiatky a aplikácia im pošle presne to. Okno to napíše pod kartou a nič netreba zapínať. Na slovensko.sk sa prepínač pečiatky neponúka vôbec, lebo nove.slovensko.sk podpis s nevyžiadanou pečiatkou odmietne. Na ostatných weboch ho nájdete po rozbalení tohto riadka a pri každej požiadavke začína vypnutý. Zapnite ho, len ak pečiatku výslovne žiada príjemca. Autogram v mobile bez nej ponúkne iba podpis na úrovni vlastnoručného. |
| Ukladanie | Podpis z prehliadača sa vracia stránke. Kópiu si aplikácia predvolene odkladá do vlastného priečinka; v **Nastavenia ▸ Safari, Chrome a Finder ▸ Kópie dokumentov z portálov** sa dá priečinok zmeniť, ukladanie vypnúť alebo kópie presúvať do Koša po 7, 30 alebo 90 dňoch. |
| Návrat k pôvodnému | Prepínač v rozšírení vráti konkrétnu stránku jej pôvodnému podpisovaču (napríklad D.Bridge 2) bez vypínania celého rozšírenia. |

### Schránka v troch stĺpcoch

V novej elektronickej schránke (`schranka3.slovensko.sk`) pridá rozšírenie nad zoznam správ tlačidlo **Tri stĺpce**. Po zapnutí vidíte vedľa seba priečinky, zoznam a otvorenú správu. Predmety sa v zozname ukážu celé. Správa sa otvorí až po vašom kliknutí a doručenky preberáte rovnako ako predtým, tlačidlom portálu. **Otvoriť na celú šírku** ukáže správu v pôvodnom zobrazení portálu, rovnako sa otvorí odpoveď. Tlačidlo sa ponúkne v okne širokom aspoň 1180 bodov a na začiatku je vypnuté. Rozšírenie texty správ nikam neposiela.

Šírku stĺpcov zmeníte potiahnutím čiary medzi nimi alebo šípkami na klávesnici, dvojklik na čiaru vráti pôvodnú. Zoznam sa po načítaní schránky ukáže po 100 správ, aj keď sú tri stĺpce vypnuté. Keď si dole pod zoznamom zvolíte iný počet, rozšírenie použije nabudúce ten. Keď Chevron7 pre túto stránku vypnete v okienku rozšírenia, schránka ostane bez úprav.

Pri odpovedi a podaní hovoria tlačidlá portálu na podpis **Podpísať cez Chevron7**. Mení sa iba nápis a vzhľad, podpis prebieha rovnako. Tlačidlo, ktoré správu zároveň odošle, ostáva v podobe portálu.

### Chrome, Edge, Brave, Arc a Vivaldi

Rovnaké podpisovanie funguje aj v prehliadačoch postavených na Chromiu. Rozšírenie je v Internetovom obchode Chrome:

1. V **Nastavenia ▸ Safari, Chrome a Finder** v časti **Chrome a ďalšie prehliadače** kliknite na **Pridať do Chrome**. Chevron7 nainštaluje prepojenie a otvorí stránku rozšírenia v obchode.
2. V obchode kliknite na **Pridať do prehliadača Chrome**. Režim pre vývojárov netreba a rozšírenie sa aktualizuje samo. Edge, Brave, Arc a Vivaldi pridávajú rozšírenia z obchodu Chrome rovnako, Edge sa najprv opýta, či to povoliť.

Rozšírenie je pribalené aj v aplikácii, ak ho chcete pridať ručne cez **Pridať ručne…**:

1. V **Nastavenia ▸ Safari, Chrome a Finder** v časti **Chrome a ďalšie prehliadače** kliknite na **Nainštalovať prepojenie**. Chevron7 zapíše malý súbor do priečinka každého nájdeného prehliadača, cez ktorý sa rozšírenie spojí s aplikáciou. Bez kliknutia nezapíše nič a **Odstrániť prepojenie** ho kedykoľvek zmaže.
2. V prehliadači otvorte `chrome://extensions` a zapnite **Režim pre vývojárov**.
3. V Chevron7 kliknite na **Ako pridať rozšírenie…** a potom na **Ukázať vo Finderi**. Priečinok **ChromeExtension** pretiahnite na stránku rozšírení. Alebo kliknite v prehliadači na **Načítať rozbalené**, stlačte ⌘⇧G a vložte cestu, ktorú skopíruje **Kopírovať cestu**.

| Čo platí | Detail |
|---|---|
| Režim pre vývojárov | Platí len pre ručne pridané rozšírenie: funguje, len kým je režim zapnutý. Keď ho vypnete, prehliadač rozšírenie vypne. Na stránke rozšírení potom zostanú tlačidlá pre vývojárov a pri Chevron7 odkaz **Skontrolovať zobrazenia**. |
| Okno podpisu | Otvorí sa nad oknom prehliadača, z ktorého požiadavka prišla, a v hlavičke ukáže jeho názov, napríklad „rozšírenie Edge“. Po podpise sa vrátite do toho prehliadača. |
| Bezpečnosť | Prepojenie spustí iba podpísaný Chrome, Edge, Brave, Arc alebo Vivaldi. Iný program cez neho o podpis nepožiada. Každý podpis aj tak potvrdzujete v okne Chevron7. |
| Dve kópie | Rozšírenie z obchodu aj ručne pridané majú rovnaké označenie a prehliadač drží len jedno. Ak ste Chevron7 pridali ručne, pred pridaním z obchodu ho na stránke rozšírení odstráňte. |
| Aktualizácie | Rozšírenie z obchodu aktualizuje prehliadač sám. Ručne pridané rozšírenie je súčasťou aplikácie, nová verzia teda príde s aktualizáciou Chevron7. Aby ju prehliadač použil, kliknite po aktualizácii na stránke rozšírení pri Chevron7 na ikonu obnovenia (šípka v kruhu). Ak Chevron7 presuniete, kliknite na **Obnoviť prepojenie** a rozšírenie pridajte znova. |

### Keď podpisovanie zo Safari nejde

1. Skontrolujte, že rozšírenie **Chevron7** je zapnuté v **Safari ▸ Nastavenia ▸ Rozšírenia**.
2. Otvorte **Nastavenia ▸ Safari, Chrome a Finder** v Chevron7. Ukážu stav prepojenia so Safari a ponúknu, čo treba: **Zaregistrovať**, otvorenie **Položiek pri prihlásení** v nastaveniach macOS, alebo na Macoch so starou inštaláciou **Odstrániť staré prepojenie** (potom reštartujte Mac a o pár minút kliknite na **Zaregistrovať**).
3. Ukončite Safari (⌘Q) a otvorte ho znova. Safari si drží starú verziu rozšírenia až do ukončenia.

## Zaručená konverzia

V **Produkcii** môžete previesť papierovú listinu do elektronickej podoby. Výsledkom je PDF/A s osvedčovacou doložkou. Postup nižšie opisuje tento smer konverzie.

V režimoch **Demo** a **Test** si môžete vyskúšať aj prevod elektronického originálu do iného elektronického formátu. V Produkcii je tento smer zablokovaný. Prevod do listinnej podoby aplikácia nepodporuje.

Pri elektronickom origináli by podľa [§ 3 ods. 4 vyhlášky č. 70/2021 Z. z.](https://www.slov-lex.sk/ezbierky/pravne-predpisy/SK/ZZ/2021/70/) bolo treba jeho kvalifikované podpisy a pečate overiť kvalifikovanou službou validácie a jej výstup uchovať v zázname o konverzii. Overenie podpisov v aplikácii je informatívne, nie kvalifikovaná služba validácie.

| 1 · Vstup | 2 · Overenie | 3 · Doložka | 4 · Autorizácia | 5 · Hotovo |
|---|---|---|---|---|
| PDF alebo obrazový sken, potvrdenie pôvodu | analýza, návrhy AI, fyzická kontrola, kontrola každej strany | osoba, počítadlá, poloha prvkov, náhľad | evidenčné číslo, PDF/A, podpis mandátnym certifikátom | kontajner pre klienta a záznam v Registri |

<p align="center">
  <img src="diagrams/process-zako.svg" alt="Proces zaručenej konverzie" width="100%">
</p>

Listinu môžete naskenovať aj iPhonom alebo iPadom prihláseným do toho istého Apple účtu: pri listinnom origináli kliknite na **Z iPhonu…** a zvoľte **Skenovať dokumenty**. Sken sa otvorí ako vybraný PDF súbor. Na zaručenú konverziu ho skenujte farebne a v dostatočnom rozlíšení, aby boli pečiatky a podpisy čitateľné.

### Bezpečnostné prvky

- Katalóg má 16 druhov. Rýchly výber obsahuje pečiatku, podpis, slepotlač, parafu, šnúrku a pásku či štítok; ďalšie možnosti sú v ponuke.
- Prvok možno označiť rámcom v skene alebo zaznamenať cez **Skontrolované na origináli**. Fyzická kontrola vyžaduje opis umiestnenia a pred autorizáciou aj konkrétnu stranu zachytenia v novom PDF.
- Dokument bez bezpečnostných prvkov vyžaduje výslovné potvrdenie po kontrole neprázdnych strán. Zmena nálezu zruší príslušné potvrdenia.
- Potvrdený nález opraví automatické vyhodnotenie jeho strany ako prázdnej. Úradné osvedčenie podpisu a ďalšie právne posúdenia potvrdzuje človek.

Sekcia bezpečnostných prvkov v zázname o konverzii používa overenú štruktúru record 1.0 s textovým opisom, umiestnením a číslami strán. Podrobnosti: [pravidlá tréningového datasetu](../Chevron7/docs/security-element-training.md) a [oficiálne formulárové podklady](../Chevron7/docs/reference/security-elements/FINDINGS.md).

### Doložka a autorizácia

- **Druh dokumentu navrhne text.** Zmluva, plná moc, rozsudok, osvedčenie alebo rozhodnutie sa odvodí z textu prvej strany; návrh sa ukáže ako tlačidlo **Použiť** a do doložky sa nikdy nezapíše sám. Každé pole má nápovedu.
- **Údaje advokáta** sa vyplnia z profilu (**Nastavenia ▸ Zaručená konverzia ▸ Kto konverziu vykonáva**) a po podpise sa do profilu uložia.
- **Autorizácia sa drží, nie kliká.** **Autorizovať konverziu** vyžaduje približne sekundové podržanie, lebo autorizácia spotrebuje evidenčné číslo. Klávesnica a VoiceOver potvrdzujú priamo.
- **Len s mandátnym certifikátom.** Bez karty aplikácia vyzve na jej vloženie; karta bez mandátneho certifikátu sa odmietne. PIN si aplikácia pamätá len počas behu a zabudne ho, keď kartu vyberiete.

### EZZK

Chevron7 komunikuje s EZZK s prihlasovacím menom a heslom, ktoré advokát dostal pri registrácii. V **Nastavenia ▸ Zaručená konverzia ▸ Účet EZZK** ich zadáte a kliknete na **Pripojiť k EZZK**: aplikácia sa po potvrdení prepne na ostrú evidenciu a prihlási sa; ak prihlásenie zlyhá, vráti predchádzajúci režim. Heslo sa uloží do Keychainu až vtedy, keď ho EZZK prijme, a prihlasovací token existuje len v pamäti aplikácie. Prázdny názov osoby a IČO doplní tlačidlo **Prevziať z profilu**. V riadku **Podrobnosti** na konci tej istej stránky sa dá zvoliť prostredie: **Skúšobný režim (lokálne)** (bez EZZK, čísla tvaru `DEMO-rrmmdd-n`), **Testovacia evidencia** alebo **Ostrá evidencia**.

- **Evidenčné číslo** pridelí EZZK samo pri autorizácii, tesne pred podpisom. Číslo z iného dňa alebo z iného režimu aplikácia odmietne ešte pred podpisom, lebo EZZK nepoužité čísla o polnoci spotrebuje. Pridelené a nepoužité čísla sa v ten deň použijú znova.
- **Ochrana pred stratou čísla:** mimo skúšobného režimu aplikácia nepridelí číslo ani neautorizuje s ukážkovým podpisom bez karty.
- **Výstup pre klienta** je jeden kontajner `<názov výstupu>.asice`, v ktorom sú PDF/A a doložka `<číslo>.xml.xdcf` podpísané spolu s kvalifikovanou časovou pečiatkou, rovnako ako v kontajneroch z podpisuj.sk. Uloží sa vedľa zdroja a nikdy neprepíše existujúci súbor.
- **Záznam o konverzii** (record 1.0) sa podpíše rovnakým PIN hneď po doložke, mimo skúšobného režimu vždy s kvalifikovanou časovou pečiatkou, a sám sa odošle do EZZK. Ostáva v Registri konverzií; **Uložiť záznam…** ho uloží ako `<číslo>.record.asice`.
- **Časová pečiatka konverzie** je pri podpise kartou vždy od Sectigo, bez náhradnej služby. Keď Sectigo neodpovie, konverzia sa nedokončí a treba ju zopakovať neskôr. Sectigo žiada pri automatizovanom pečiatkovaní odstup aspoň 15 sekúnd, preto nespúšťajte konverzie tesne po sebe.
- **Stav v EZZK:** aplikácia čakajúce záznamy odosiela a ich stav overuje každých päť minút (Prijatý na spracovanie, Spracovaný, Odmietnutý), alebo hneď cez **Overiť v EZZK**. Odosiela len v režime, v ktorom záznam vznikol, ale stav overí vždy. Pri prerušenom spojení záznam znova neposiela naslepo: najprv overí, či ho EZZK už má. Záznam odoslaný po polnoci dňa pridelenia sa označí ako oneskorený. Záznam, ktorý EZZK pri odoslaní odmietlo, sa dá po potvrdení odoslať znova. Ak sa záznam nepodarí podpísať, výstupy pre klienta ostanú a riadok má stav Záznam nepodpísaný.
- **Register** má filter stavu, vyhľadávanie, detail a CSV export. Riadok, ktorého záznam sa práve podpisuje alebo odosiela, sa nedá vymazať. Posledných päť konverzií je aj v bočnom paneli.

Technické podrobnosti: [EZZK-INTEGRATION.md](../Chevron7/docs/EZZK-INTEGRATION.md).

## Detekcia bezpečnostných prvkov a učenie

Vstavaná detekcia beží na Macu a skladá sa z troch vrstiev. Listina ani jej časť neodchádza na server; externé modely sa použijú, len ak ich výslovne zapnete v **Nastavenia ▸ Zaručená konverzia ▸ Podrobnosti ▸ Iný model na hľadanie prvkov**. Ak zvolený model beží mimo tohto Macu, Chevron7 sa pri každom dokumente pred analýzou spýta, či môže strany odoslať, a pomenuje server. Bez súhlasu prebehne detekcia len v Macu.

<p align="center">
  <img src="diagrams/ai-vision.svg" alt="AI Vision: strana, kandidáti, klasifikácia, kontrola a učenie" width="100%">
</p>

| Vrstva | Ako funguje |
|---|---|
| 1 · Kandidáti | Strana sa vykreslí raz a prejde rýchlym aj presným rozpoznaním textu. Tri nezávislé zdroje navrhnú oblasti, ktoré sa zlúčia podľa prekrytia. Filtre odstránia návrhy na tlačenom texte, linkovaných bunkách a čiarových kódoch. |
| 2 · Klasifikácia | Každý výrez sa porovná s vašimi potvrdenými a odmietnutými príkladmi. Ak je výsledok neistý, rozhodne model Apple na Macu (najviac 12 výrezov na stranu). Po [učení z celých strán](#ako-sa-detekcia-učí-z-vašej-kontroly) rozhoduje namiesto toho to, čo sa naučila z vašich kontrol. |
| 3 · Kontrola | Advokát nález potvrdí alebo odmietne (aj všetky naraz cez **Odmietnuť návrhy**), upraví rámec ťahaním, alebo zvolí druh a klikne na prvok, aby sa rámec prichytil k obrysu. Každý druh má vlastnú farbu. Bez kontroly každej neprázdnej strany aplikácia nepokračuje. |

### Ako sa detekcia učí z vašej kontroly

<p align="center">
  <img src="diagrams/ai-learning.svg" alt="Učenie detekcie: potvrdiť uloží pozitívny príklad, odmietnuť negatívny príklad, zmazať vlastný rámec nič neuloží" width="100%">
</p>

Každý nález, ktorý potvrdíte alebo odmietnete, sa uloží ako **príklad**: výrez zo skenu, jeho číselný odtlačok vzhľadu a vaše rozhodnutie. Pri ďalšom dokumente sa každý návrh porovná s piatimi najpodobnejšími príkladmi. Ak sa aspoň tri jasne zhodujú, aplikácia rozhodne sama: podobný potvrdenému rovno pomenuje, podobný odmietnutému zahodí ešte predtým, než ho uvidíte. Takmer rovnaký výrez rozhodne jediný príklad, takže jedno odmietnutie platí aj pri ďalšom spustení. Pri zapnutom učení sa dokument, ktorého strany ste už skontrolovali, pri ďalšom otvorení vráti s vašimi nálezmi namiesto novej detekcie (**Znova analyzovať AI** detekuje odznova, no potvrdené, odmietnuté a ručne pridané prvky ponechá).

**Učenie z celých strán.** Keď dokončíte kontrolu aspoň 10 strán s prvkami zo 4 dokumentov, Chevron7 sa na pozadí začne učiť aj z celých strán: čo ste na nich označili a čo ste nechali tak. Po úspešnej skúške rozhoduje toto učenie namiesto porovnania s piatimi príkladmi a modelu Apple; vaše rozhodnutie o tom istom výreze platí naďalej. Detekcia potom navrhuje aj čierne podpisy a bledé pečiatky, ktoré vstavané pravidlá vynechávajú, a prázdne strany necháva častejšie na pokoji. Pred použitím sa každé učenie vyskúša na dokumentoch, z ktorých sa neučilo. Ak neobstojí, detekcia pracuje ako doteraz. Výsledok skúšky nájdete v **Nastavenia ▸ Zaručená konverzia ▸ Učenie a vlastný detektor…**. Na druhu listiny, aký ste ešte nekontrolovali, rátajte s viacerými vynechanými prvkami. Prvé učenie môže na vyťaženom Macu trvať aj desiatky minút; pruh nad dokumentom ukazuje, koľko strán je prečítaných. Dokument, ktorý ste otvorili skôr, má ešte návrhy z pôvodnej detekcie. Po dokončení učenia ho môžete tlačidlom **Znova analyzovať** v pruhu analyzovať znova: potvrdené, odmietnuté a pridané prvky ostanú, nahradia sa len otvorené návrhy a strany treba znova označiť ako skontrolované.

**Prečo nechať odmietnuté návrhy odmietnuté.** Odmietnutý návrh učí, čo bezpečnostný prvok **nie je** (tlačený text, logo, tabuľka, šum skenu). Preto je odmietnutý nález bledý, zamknutý a nereaguje na klik, v zozname je v zbalenej skupine **Odmietnuté (N)** s jedinou akciou **Vrátiť na kontrolu**, a kláves Delete návrh detektora odmietne, nie zmaže.

| Situácia | Správny postup |
|---|---|
| Na mieste nie je žiadny bezpečnostný prvok | **Odmietnuť**. Vznikne negatívny príklad. |
| Prvok tam je, ale rámec sedí nepresne alebo má zlý druh | Rámec **posuňte alebo zmeňte druh a potvrďte**. Odmietnutím by sa skutočná pečiatka naučila ako „nie prvok“. |
| Sami ste nakreslili rámec omylom | **Zmazať**. Nič sa neuloží. |

Príklady sú uložené len na Macu (pozri [Kde sú vaše súbory](#kde-sú-vaše-súbory)). V **Nastavenia ▸ Zaručená konverzia** sa dá učenie vypnúť a cez **Učenie a vlastný detektor…** príklady vymazať alebo exportovať pre Create ML (exportujú sa len úplne skontrolované strany).

### Vlastný detektor

<p align="center">
  <img src="diagrams/ai-training-loop.svg" alt="Cyklus trénovania: kontrola ukladá strany, tréning beží na Macu, overenie porovná nový a starý detektor, aktiváciu potvrdí človek" width="100%">
</p>

Príklady vedia premenovať návrhy, ale nové rámce nenavrhnú. Keď skontrolujete dosť strán (40 strán z 8 dokumentov, 15 príkladov na druh), aplikácia ponúkne natrénovanie vlastného detektora, ktorý sa učí, kde prvky na vašich dokumentoch bývajú. Jeho návrhy prechádzajú rovnakou klasifikáciou aj vašou kontrolou.

1. Ponuka sa objaví po konverzii, alebo ju otvoríte v **Nastavenia ▸ Zaručená konverzia ▸ Učenie a vlastný detektor… ▸ Otvoriť trénovanie…**.
2. Pozrite správu: koľko strán a dokumentov máte a ktorým druhom chýbajú príklady.
3. Spustite trénovanie (prvý raz približne 8 až 15 minút). Beží na pozadí a zrušením sa nič nestratí.
4. Nový detektor sa ponúkne, len keď na dokumentoch, ktoré nevidel, nájde aspoň o 5 % prvkov viac a nechybuje pritom častejšie. Aktivujete ho tlačidlom **Používať nový detektor**; predchádzajúci ostáva na jedno vrátenie.

**Exportovať detektor…** uloží zip so samotným modelom, bez skenov. Na inom Macu ho okno trénovania prijme cez **Importovať detektor zo súboru…**, ale aktivuje sa, len keď prejde rovnakým overením na tamojších stranách.

## Kde sú vaše súbory

| Čo | Kde a ako |
|---|---|
| Podpísané a konvertované súbory | Vedľa zdrojového dokumentu, inak `~/Library/Application Support/Chevron7/Output`. Existujúce súbory sa neprepíšu (`dokument (2).pdf`). |
| Register konverzií | `~/Library/Application Support/Chevron7/Evidence/register.json`, bez obsahu dokumentov. Vedľa neho `records/` s podpísanými záznamami a `allocated-numbers.json` s pridelenými nepoužitými číslami. Register, ktorý sa nedá načítať, sa nikdy neprepíše; odloží sa jeho kópia. |
| Príklady a detektor | `~/Library/Application Support/Chevron7/VisionBank`: náhľady strán, výrezy a odtlačky posúdených prvkov, v `models/` vaše detektory. Len lokálne, vymazateľné v Nastaveniach. |
| Heslá a kľúče | Keychain: heslo do EZZK (zvlášť pre testovaciu a ostrú evidenciu), kľúč eIdentity a API kľúče externých modelov. Token EZZK len v pamäti. |
| Podpis mobilom | Pri podpise cez Autogram v mobile dostane služba dokument aj kľúč a telefón načíta kľúč z QR kódu. Pri eIDENTITE ostáva dokument v histórii vášho balíka na portáli Autogram. |

Zaručená konverzia vytvára PDF/A-2b. Kontrola PDF/A v aplikácii nenahrádza veraPDF ani Acrobat Preflight.

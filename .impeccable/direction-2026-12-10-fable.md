# Nový vizuálny smer webu Chevron7 (návrh, 2026-12-10)

Návrh na diskusiu. Nič z neho nie je postavené. Pozrel som si dnešný web (zostavený z vetvy `redesign/lawoss-family`), lawoss.app/sk, skutočné zábery z aplikácie, `PRODUCT.md`, odmietnutý `DESIGN.md` a obe staršie kolá smerov.

## 1. Prečo verzia podľa LAWOSS pre Chevron7 nefungovala

LAWOSS predáva pracovný priestor: maľovaná zlatá krajina, v nej jeden veľký naklonený ilustrovaný panel a pod ním šesť očíslovaných funkcií. Chevron7 nie je pracovný priestor, ale nástroj s jedným okamihom (dokument sa podpíše), a ten okamih v prevzatej stavbe zanikol. Na prvej obrazovke je malé okno, okolo neho štyri drobné výrezy a nad ním malá ikona: nič nemá mierku okna na Macu a tmavé zábery na tmavom podklade splývajú. Pod tým nasleduje mriežka šiestich rovnakých kariet s nadpisom "Šesť vecí, ktoré Chevron7 robí", teda zoznam funkcií, nie pocit z podpisovania na Macu. A keďže farby, písma, karty aj poradie sekcií sú prevzaté, výsledok je LAWOSS bez zlatej, čo je presne zlyhanie, ktoré `PRODUCT.md` pomenúva.

## 2. Odporúčaný smer: "Plocha"

### Myšlienka jednou vetou

Web je plocha Macu, na ktorej je otvorené jedno veľké okno Chevron7, a posolstvo stránky je dokument, ktorý sa v tom okne práve podpisuje.

### Prvá obrazovka

Zloženie (zámerne nie text vľavo a obrázok vpravo, to bola odmietnutá stavba, a ani nadpis nad oknom, to je štandard kategórie):

- Hore úzky sklenený pruh ako lišta ponúk Macu. Je to navigácia webu: Chevron7, Funkcie, Ako to funguje, Súkromie, Pre advokátov, vpravo SK / EN, hodiny a tlačidlo Stiahnuť.
- Podklad je plocha: sýta polnočná modrá, zreteľne svetlejšia než okná. Dnes sú karty svetlejšie než podklad a všetko splýva. Po novom je okno najtmavšia vec na obrazovke, takže má obrys a tieň ako skutočné okno na Macu.
- Stred obrazovky zaberá jedno okno Chevron7, spredu, bez naklonenia, cez približne 90 % šírky, spodným okrajom presahuje pod prvú obrazovku. Celé okno (rám, horný pruh, pravý panel s kartou) je skutočná nahrávka aplikácie.
- V okne je biely list dokumentu, ako ho aplikácia naozaj zobrazuje. Na tom liste je nadpis webu, krátky text, tlačidlá "Stiahnuť pre Mac" a "Pozrieť video" a dole podpisový riadok. Nadpis teda nie je vedľa produktu, je v ňom. Biely list v tmavom okne je jediné svetlé miesto obrazovky, oko ide rovno naň.
- Pod oknom na ploche drobný riadok: Zadarmo · Mac s čipom Apple a macOS 27 · aktualizuje sa sám.

Čo je skutočné a čo dorobené (platí pre celý web):

- **Skutočný záber alebo nahrávka:** každé okno aplikácie a všetko v ňom. Pre prvú obrazovku sa vyrobí PDF s tým istým textom, aký je na webe, a v aplikácii sa naozaj podpíše; pruh nad dokumentom a pečiatka ukážu presne to, čo ukáže aplikácia (pri podpise v Skúšobnom režime so značkou DEMO).
- **Dorobené webom, vždy označené "ukážka":** živý text ležiaci presne na nahranom liste (aby ho čítali čítačky obrazovky a vyhľadávače), pečiatka, ktorú možno chytiť, čas návštevníka, sedem chevronov, skladajúci sa QR kód, rámce na listine, ktoré možno potvrdiť, ikona súboru a okno na stiahnutie.
- **Nakreslené ako súčasť webu:** lišta hore (navigácia) a plocha. Nič nenapodobňuje Finder, Dock ani Safari.

Čo sa hýbe (raz, asi 3,5 sekundy, potom pokoj):

1. Súbor "Ukážka.pdf" priletí z plochy do okna, okno sa na chvíľu zvýrazní ako pri pustení súboru.
2. Na liste sa usadí nadpis, riadok po riadku.
3. V pravom paneli sa rozsvieti "Karta je pripojená" a vyplnia sa bodky PIN.
4. Na podpisový riadok dosadne vizuálna pečiatka podpisu s malým pritlačením.
5. Na ploche tesne nad oknom sa jeden po druhom rozsvieti sedem malých chevronov, siedmy ostane jantárový (tichý znak, nič nevysvetľuje a nepočíta kroky). V okne sa objaví pruh, ktorý aplikácia po podpise naozaj ukáže.
6. V tej chvíli sa svetlo celej plochy raz jemne zmení (jediná zmena celej stránky, patrí len okamihu podpisu).

Pri obmedzenom pohybe a bez JavaScriptu je vidno hneď konečný stav: podpísaný list so všetkým textom a tlačidlami. Na telefóne okno ukazuje len horný pruh a list, panel s kartou je pás pod listom.

### Cesta návštevníka po stránke

Plocha pokračuje nadol ako jeden súvislý podklad (žiadne striedanie pruhov). Každá sekcia je jedno miesto na Macu s jedným veľkým skutočným oknom; text stojí priamo na ploche, nie v kartách. Okno, ktoré je práve v zábere, je "aktívne" (farebné gombíky, hlboký tieň), ostatné sú stlmené, ako na Macu.

| Sekcia | Čo ukazuje | Čo z dnešného obsahu sem ide |
| --- | --- | --- |
| 1. Okno s listom | podpis pred očami | nadpis, text, obe tlačidlá, riadok pod oknom |
| 2. Kartou alebo mobilom | to isté okno ostane stáť a pri posúvaní sa mení jeho pravá strana: karta v čítačke, potom QR kód pre iPhone. Pri obmedzenom pohybe a na telefóne: dva zábery pod sebou | funkcie Kartou a Mobilom |
| 2b. Bez otvorenia aplikácie | na ploche leží kôpka ikon PDF a jedna po druhej dostanú značku "podpísané"; vedľa skutočný záber výsledku. Finder sa nenapodobňuje, text povie, že stačí pravý klik na súbor | funkcia Vo Finderi a dávkovo |
| 3. Video | nahrávka aplikácie vo veľkom okne | dnešná sekcia videa |
| 4. V Safari | nad stlmenou neutrálnou stránkou "Ukážkový portál" (zámerne nevyzerá ako štátny web) vystúpi skutočný panel Chevron7 | funkcia Safari, sekcia "Vy potvrdíte", pokojný riadok "Funguje s tým, čo používate" (bez bežiaceho pásu) |
| 5. Kto to podpísal | okno s podpísaným PDF, zoznam podpisov sa rozbalí | funkcia Podpisy vidíte a overíte |
| 6. Čo opustí váš Mac | obrys Macu a mimo neho len to, čo naozaj odchádza; prepínač troch ciest | celá sekcia Súkromie: tri cesty, štyri vysvetlenia, 24 hodín pri mobile |
| 7. Pre advokátov | iná "miestnosť": okno kontroly listiny cez celú šírku | päť krokov, 16 druhov prvkov, rámček o umelej inteligencii v Macu, učenie z kontroly s výhradou, poznámka "Od 1. 1. 2027", galéria záberov so značkami DEMO a poznámkou pod ňou, veta o ostrej evidencii |
| 8. Z rodiny LAWOSS | jediné miesto, kde sa objaví zlatá LAWOSS | rodinný pás s odkazom a vetou o podpisovaní v LAWOSS |
| 9. Stiahnuť | okno ako po otvorení stiahnutého súboru: ikona Chevron7 a priečinok Aplikácie | tlačidlo, Homebrew s poznámkou, "Budete potrebovať", podpora, tichý odkaz na zdrojový kód |
| 10. Pätička | ako dnes | veta o nezávislom projekte a Autograme, licencia, GitHub, English |

Anglická verzia je zrkadlo tej istej stavby; nahrávka prvej obrazovky sa urobí aj s anglickým listom.

### Hlavný pohybový moment a drobné radosti

Hlavný moment je podpis na prvej obrazovke (popísaný vyššie): súbor, list, pečiatka, siedmy chevron, zelený pruh, jedna zmena svetla. Všetko ostatné na stránke je tichšie a nikdy sa neopakuje samo od seba.

Drobné radosti:

1. **Pečiatku môžete chytiť.** Vizuálnu pečiatku na liste návštevník posunie myšou alebo prstom a ona sa prichytí na podpisový riadok, tak ako v aplikácii. Nie je to tretie tlačidlo, len ukážka. Bez pohybu: pečiatka stojí na riadku.
2. **Váš čas.** Hodiny v lište aj čas na pečiatke ukazujú skutočný čas návštevníka, s označením "ukážka". Bez JavaScriptu: pevný čas zo záberu.
3. **QR kód žije.** V časti o mobile sa kód poskladá po štvorčekoch a odpočítava platnosť ako v aplikácii. Bez pohybu a na telefóne: hotový kód so statickým odpočtom.
4. **Vy rozhodnete.** V časti pre advokátov sa okolo pečiatky, šnúrky a podpisu na ukážkovej listine nakreslia rámce a návštevník ich môže potvrdiť alebo odmietnuť; počítadlo "potvrdené / čaká" sa mení. Bez pohybu: rámce sú nakreslené, voľby fungujú.
5. **Do Aplikácií.** V časti Stiahnuť sa ikona dá potiahnuť do priečinka Aplikácie a sťahovanie sa spustí; obyčajné tlačidlo robí to isté. Na telefóne len tlačidlo.

### Farby, písmo a materiály

- **Podklad:** polnočná modrá plocha s jemným zrnom, svetlejšia než okná, hore o stupeň tmavšia. Žiadna maľovaná krajina, žiadny horizont (ten patrí LAWOSS).
- **Okná:** skutočné tmavé sivé farby aplikácie, tieň a okraj ako na Macu.
- **List:** biela dokumentu z aplikácie. Jediná veľká svetlá plocha na stránke.
- **Svetlo:** jantárová len ako svetlo siedmeho chevronu a zaostrenia. Zelená len ako stav "podpísané", lebo taká je v aplikácii.
- **Sklo:** lišta hore a hárky, ktoré vysúvajú okná (QR kód), ako v macOS 27.
- **Písmo:** nadpisy a text Mona Sans (rodinné písmo), väčšie a pokojnejšie než dnes. Všetko, čo je súčasť okna (názvy okien, mená súborov, lišta), systémovým písmom Macu, aby okná pôsobili domácky. Geist Mono len na čas a evidenčné čísla. Očíslované štítky 01 až 06 zmiznú.

### Čo ostáva spoločné s LAWOSS a čo odmietame

Spoločné: písma Mona Sans a Geist Mono, teplá biela textu a jej tri stupne, tvar tlačidiel, tmavá nálada, úroveň remesla, rodinný pás a stavba pätičky, poctivé označovanie ukážok.

Odmietame: maľovanú krajinu a naklonený ilustrovaný panel, rozdelenie "text vľavo, obrázok vpravo", plávajúce kartičky s výrezmi, očíslovanú mriežku funkcií, karty s lemom na všetko, striedanie podkladov sekcií, bežiaci pás názvov a zlatú (okrem rodinného pásu).

Príbuznosť je teda v hlase a detailoch, rozdiel v stavbe: LAWOSS je atmosféra s ilustráciou, Chevron7 je skutočné okno na ploche.

### Ako sa zmení text

Hovorí sa k človeku, ktorý potrebuje podpísať, slovesami a krátko. Žiadne formáty, žiadna technika. Tvrdenie o súkromí sa nedáva do jednej vety s iPhonom (pri mobile dokument zašifrovaný prechádza cez server), má vlastnú sekciu s presným popisom.

- **Nadpis:** Kvalifikovaný podpis, ako sa na Mac patrí.
- **Text pod ním:** Pretiahnite PDF do okna, vložte občiansky preukaz alebo kartu I.CA a potvrďte svojím kódom. Bez čítačky podpíšete iPhonom.

Ukážky nadpisov sekcií:

- "Portál si vypýta podpis. Rozhodnete vy."
- "Čo opustí váš Mac? Tu je to presne."
- "Mac navrhne. Rozhoduje advokát."

### Poctivé riziká

- **Hraná plocha môže skĺznuť do gýča.** Weby, ktoré sa hrajú na operačný systém, bývajú lacné. Preto sa kreslí len to nevyhnutné (lišta ako navigácia, ikona súboru, okno na stiahnutie) a nič, čo napodobňuje Finder, Dock alebo Safari. Okná aplikácie sú skutočné zábery; čo k nim web dorába, je vymenované vyššie a označené ako ukážka.
- **Biely list sa blíži k "papierovému" dojmu,** ktorý majiteľ nechce. Drží ho to, že je vnútri okna Macu a nesie moderné písmo, ale pri návrhu to treba strážiť.
- **Zložený záber:** živý text na nahranom liste je spojenie záberu a webu. Je pravdivé len vtedy, keď sa naozaj nahrá ten istý dokument. Treba nové nahrávky (prvá obrazovka SK a EN, vloženie karty, podpis z Findera), všetky v tmavom vzhľade a bez zmeny veľkosti okna.
- **Telefón:** plocha s veľkým oknom je myšlienka pre široký monitor. Na telefóne z nej ostane list a pás, čo je čisté, ale menej pôsobivé.
- **Výkon:** jedna stojaca scéna s výmenou stavov a nahrávky treba načítavať postupne, inak stránka oťažie.

## 3. Dve skutočné alternatívy

**A. "Jeden list".** Celá stránka je jeden svetlý dokument, ktorý sa odvíja nadol; nástroje aplikácie (karta, QR kód, panel zo Safari, rámce konverzie) k nemu prichádzajú z okrajov a na konci ho uzavrie podpisový riadok s pečiatkou a tlačidlom Stiahnuť. Je to najsvetlejší a od LAWOSS najodlišnejší smer, s veľmi jasným čítaním zhora nadol. Cena: najmenej pripomína Mac, je najbližšie k suchému papierovému dojmu a tmavé zábery na svetlej stránke pôsobia ako vložené obrázky.

**B. "Niť a pečať".** Stránkou zhora nadol prechádza jedna niť, ktorá zväzuje sekcie tak, ako šnúrka zväzuje listinu, a na konci ju pri sťahovaní uzavrie pečať; zábery z aplikácie visia na niti ako strany spisu. Je to silný a nezameniteľný obraz pôvodu a nedotknutosti dokumentu a advokáti ho spoznajú okamžite. Cena: je to svet kancelárie a listín, nie Macu, bežnému človeku s občianskym preukazom nič nehovorí, a šnúrka s pečaťou ťahá k úradnému a notárskemu dojmu, ktorý je medzi pomenovanými zlyhaniami. Neodporúčam ako hlavný smer; ako motív by sa hodila nanajvýš do časti pre advokátov.

## 4. Otázky pre majiteľa

1. **Môže byť nadpis webu napísaný na liste v okne aplikácie?** Znamená to zložený záber: skutočná nahrávka okna, na ktorej leží živý text webu a ďalšie dorobené prvky zo zoznamu "Čo je skutočné a čo dorobené", všetky označené ako ukážka. Ak nie, okno ukáže ukážkovú zmluvu a nadpis pôjde na plochu nad okno, čo je bližšie k bežnej stránke aplikácie.
2. **Tmavá plocha, alebo svetlá?** Odporúčam polnočnú modrú (príbuzná s LAWOSS, okná sú tmavšie než podklad). Svetlá plocha by Chevron7 odlíšila ešte viac a tmavé okná by na nej vynikli najlepšie, ale rodinná podoba by ostala len v písme.
3. **Ostáva pôvodný nadpis?** "Kvalifikovaný podpis. Natívne na Macu." je overený a presný; navrhovaný "Kvalifikovaný podpis, ako sa na Mac patrí." je ľudskejší, ale menej doslovný. Od toho závisí tón všetkých ostatných textov.

---

## Appendix (English): concept-seed summary

- Run: `impeccable concept-seed --scope direction --mode persuade --replace-world` from the app worktree root. Seed reference: `seed:4caaf309a82de7c8`. No decision page was started (by instruction).
- Disclosure: I saw the assigned index (6) before ordering my grounded list, so the ordering below cannot be blind. Directions shown and dropped in earlier rounds (Sedem krokiev, Cenina, Terminálové značenie, Sedem ťahov lisu, Sekvencer, Datamatika) and the LAWOSS family world were kept out.
- Grounded list, by resonance: 1 the Mac desktop with the app window as it stands (interface, the one tool slot); 2 the signing line and visible signature stamp on a document (paper); 3 the filing-office date stamp (ink ritual); 4 Liquid Glass over a document (glass and light); 5 the desk still life: Mac, reader, eID card, bound paper (photography); 6 the cord and seal that binds a deed (textile and wax); 7 the light table for inspecting an original (light).
- Ranking change against `.impeccable/candidates.md` (September round): there seal and cord ranked 2nd and the Mac interface 4th. The owner's words of today ("for the Chevron7 desktop app") move the Mac desktop to the top, and seal and cord drops because signing for everyone leads and that world speaks only to advocates. Given the disclosure above, treat the slot-6 landing with that caveat.
- Assigned: candidate 6, cord and seal. Tested against the owner's pins it fails two: "must feel like the website of a native Mac desktop app" (it is an office and deed world) and the named failures "papery, law firm" and "state portal" (a sealed tricolour cord reads notarial and official). It also serves only the secondary module (ZaKo), against product principle 4. The pinned constraints beat the roll, so the recommendation leads with candidate 1 and the assigned direction is kept as full alternative B. Alternative A is candidate 2. A caller following the method strictly may present B first; the recommendation stands either way.
- Challenger verdicts, weighed against the assigned direction on audience identification and product clarity, and what the recommended direction kept (discipline only, no motifs):
  1. Cloud quarry: declined (dreamlike, product unreadable; declined in round r1 too). Kept: predictable dissolution, the relay copy visibly expiring within 24 hours in the privacy section.
  2. Ikebana and ma: declined (no audience recognition). Kept: one object per section and charged emptiness, so each section holds a single window and no card filler.
  3. Ikeda datamatics: declined (shown in r1 and dropped; cold for a person with an eID). Kept: one full-field state change reserved for a single event, the light shift at the moment of signing.
  4. Oscilloscope bench: declined (instrument costume; tools count toward the rut). Kept: free-running versus locked as explicit states, the same document always shown as unsigned, signing or signed.
  5. City-pop airbrush sleeve: declined (wrong culture, and a painted horizon is what LAWOSS already owns). Kept: one continuous ground through the page instead of alternating section bands.
  6. Teletext mosaic: declined (retro broadcast look, hides a modern native app). Kept: every section has a stable address, reachable from the menu-bar navigation and by keyboard.
- Housekeeping note printed by the script: git already tracks runtime files under `.impeccable/` (`.impeccable/build/state.json`, `.impeccable/questions/6110cd23.log`, `.impeccable/questions/6110cd23.state.json`, `.impeccable/questions/a3dd4261.log`); it suggests `git rm -r --cached .impeccable/questions .impeccable/build/state.json` and a commit (files stay on disk). The roll left `git status` clean. No telemetry ping was sent, since the round is not resolved.

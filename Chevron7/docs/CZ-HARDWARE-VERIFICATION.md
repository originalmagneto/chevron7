# Ověření českých karet a USB tokenů

Zkoušku provádějte na Apple Silicon s macOS 27, vydáním Chevron7 obsahujícím
aktualizovaný podpisový engine a LawOSS se stavovým rozhraním CLI v1. Pro každý
řádek použijte zkušební PDF a platný podpisový certifikát na kvalifikovaném
prostředku. Zaznamenejte verzi ovladače, systému a obou aplikací.

| Vydavatel a prostředek | Middleware | Důkaz před vydáním |
|---|---|---|
| PostSignum, SafeNet eToken 5110 CC | SafeNet Authentication Client | Skutečný podpis čeká na token |
| PostSignum, čipová karta IDPrime | SafeNet Authentication Client | Skutečný podpis čeká na kartu a čtečku |
| PostSignum, TokenME EVO | Bit4id PKI Manager | Balíček 1.4.11.877 obsahuje ARM64 modul `/Library/bit4id/pkcs11/libbit4xpki.dylib`. Skutečný podpis čeká na token. |
| PostSignum, čipová karta ProID+Q | MONET+ ProID | Skutečný podpis čeká na kartu a čtečku |
| I.CA, čipová karta Starcos | I.CA SecureStore | Skutečný podpis čeká na kartu a čtečku |
| eIdentity, platný podpisový certifikát na podporované kartě | Middleware konkrétního prostředku | Skutečný podpis čeká na kartu, certifikát a čtečku |

1. Otevřete PDF v místním projektu LawOSS a zvolte **Podepsat v Chevron7**.
   V Chevron7 vyberte prostředek a certifikát, ověřte náhled a potvrďte podpis.
2. Ověřte nový soubor vedle originálu a shodu SHA-256 původního PDF před a po
   podpisu. V nezávislém validátoru ověřte nový PAdES Baseline T, kvalifikaci
   podpisu, vydavatele a kvalifikaci časového razítka.
3. Při souběžném připojení dvou zařízení zvolte druhé, zkontrolujte jeho
   certifikát a ověřte odpovídající výsledek. Zopakujte zkoušku po odpojení
   vybraného prostředku před potvrzením. Ověřte také běžný podpis slovenským eID.
4. Zrušte potvrzení před zahájením podpisu a ověřte, že nevznikne podepsaná
   kopie. Na testovací kartě s dostatečným počtem zbývajících pokusů ověřte
   nesprávný PIN. Jeden pokus uživatele nesmí vyvolat automatický další pokus.
5. Simulujte nedostupnost služby časového razítka a neprůkazné ověření.
   LawOSS smí zobrazit kvalifikaci jen podle výsledku validace nové signatury.
   Při kolizi názvu zkontrolujte, že původní výstup zůstane nedotčený.

eIdentity popisuje založení žádosti na Windows. Zkouška v Chevron7 začíná
s již vydaným certifikátem na prostředku s funkčním ovladačem pro macOS.
[Technická podpora eIdentity](https://www.eidentity.cz/technicka-podpora/)

Zdroje ovladačů: [PostSignum](https://www.postsignum.cz/kvalifikovane_prostredky.html),
[Dignita](https://www.dignita.cz/), [ProID](https://proid.cz/ke-stazeni/),
[I.CA SecureStore](https://www.ica.cz/secure-store).

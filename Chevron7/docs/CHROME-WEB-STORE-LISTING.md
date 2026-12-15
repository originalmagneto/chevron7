# Chrome Web Store Listing (draft)

Status: prepared on 2026-12-14 on branch `spike/chromium-extension`. Nothing has been submitted. No developer account has been created, no fee has been paid and nothing has been uploaded.
Basis: the Chromium build from `scripts/build-chromium-extension.mjs` (without `--dev`) and the spike's [findings](CHROMIUM-EXTENSION-FINDINGS-2026-12-14.md).

**Do not publish before:**
- the native host enforces its browser parent check;
- a Developer ID build ships the host as `chevron7-browser-host`;
- at least one real portal signature has passed in Chrome.

Until then, a store listing would let anyone install an extension whose host the released app does not admit (see section 6).

Field rules come from the Chrome Web Store documentation read on 2026-12-14 (sources at the end). Points the documentation did not state are marked **check in the dashboard**.

## 1. Store listing

### Where each field comes from

| Field | Source | Limit |
| --- | --- | --- |
| Name | `name` in `manifest.json` | 75 characters (manifest limit) |
| Summary | `description` in `manifest.json` | 132 characters (manifest limit) |
| Detailed description | Dashboard, Store listing tab | No limit stated; **check in the dashboard** |
| Category | Dashboard | One primary category |
| Language | Dashboard, tied to `_locales/<lang>` in the package | One listing per locale |

The Chromium manifest today copies the Safari manifest: name `Chevron7` and the summary below, Slovak only (`default_locale: "sk"`, only `_locales/sk`). To get an English listing and the proposed summaries, the Chromium build would need two changes. Neither is done yet:

1. `"name": "__MSG_appName__"` and `"description": "__MSG_appDesc__"` in the generated manifest.
2. `_locales/sk/messages.json` and `_locales/en/messages.json` holding the texts below, supplied from `WebExtension/chromium/`. Safari keeps its own files.

Current summary (118 characters, shared with Safari): "Podpisovanie na štátnych weboch cez Chevron7. Komunikuje výhradne natívnou správou s aplikáciou, neotvára žiadny port."

### Slovak (primary)

**Name** (8): `Chevron7`

**Summary** (125): `Podpisujte na štátnych portáloch cez aplikáciu Chevron7 v Macu. Každý podpis potvrdíte v aplikácii, PIN nejde cez prehliadač.`

**Detailed description:**

> Rozšírenie Chevron7 spája štátne portály s aplikáciou Chevron7 v Macu. Portál, ktorý podpisuje cez rozhranie D.Signer (window.ditec), takto dá dokument podpísať kvalifikovaným elektronickým podpisom v aplikácii Chevron7.
>
> Ako to funguje
> • Portál pripraví dokument a požiada o podpis.
> • Rozšírenie odovzdá dokument aplikácii Chevron7 v tom istom Macu. Samo nič neposiela na internet.
> • Chevron7 vám dokument ukáže. Podpis musíte potvrdiť v aplikácii, bez vášho potvrdenia sa nepodpíše nič.
> • PIN alebo BOK zadávate v aplikácii Chevron7, v okne klienta eID alebo v mobile. Cez prehliadač ani cez rozšírenie neprechádza.
> • Podpísaný dokument sa vráti portálu.
>
> Čo potrebujete
> • Mac so systémom macOS 27 alebo novším. Rozšírenie nefunguje vo Windows, Linuxe ani v ChromeOS.
> • Nainštalovanú aplikáciu Chevron7: https://chevron7.slovensko.app
> • Čítačku kariet s občianskym preukazom s čipom alebo s kartou s kvalifikovaným certifikátom, alebo podpis mobilom cez službu, ktorú aplikácia Chevron7 ponúka.
>
> Kde rozšírenie pôsobí
> Rozšírenie sa zapína len na adresách štátnych portálov, ktoré má uvedené v zozname povolení. Na každej z nich ho môžete vypnúť tlačidlom Chevron7 na paneli nástrojov. Stránka potom použije svoj pôvodný D.Signer.
>
> Súkromie
> Rozšírenie nezbiera údaje, nepoužíva analytiku a nemá vlastný server. Čo s dokumentom robí aplikácia Chevron7, napríklad pri podpise mobilom, popisujú zásady ochrany súkromia: [URL zásad]

Before publishing, add one sentence naming the portals where a signature has actually passed in Chrome. Today there are none (see the findings). Do not add it earlier.

### English

**Name** (8): `Chevron7`

**Summary** (105): `Sign on Slovak state portals through the Chevron7 app on your Mac. You confirm each signature in the app.`

**Detailed description:**

> The Chevron7 extension connects Slovak state portals to the Chevron7 app on your Mac. A portal that signs through the D.Signer interface (window.ditec) can then have a document signed with a qualified electronic signature in Chevron7.
>
> How it works
> • The portal prepares a document and asks for a signature.
> • The extension hands the document to the Chevron7 app on the same Mac. The extension itself sends nothing to the internet.
> • Chevron7 shows you the document. You confirm the signature in the app; nothing is signed without your confirmation.
> • You enter the PIN or BOK in Chevron7, in the eID client's window or on your phone. It never passes through the browser or the extension.
> • The signed document goes back to the portal.
>
> What you need
> • A Mac with macOS 27 or later. The extension does not work on Windows, Linux or ChromeOS.
> • The Chevron7 app: https://chevron7.slovensko.app/en/
> • A card reader with a Slovak eID card or a card holding a qualified certificate, or phone signing through a service the Chevron7 app offers.
>
> Where it runs
> The extension runs only on the state portal addresses listed in its permissions. You can turn it off for any of them with the Chevron7 toolbar button; the page then uses its own D.Signer.
>
> Privacy
> The extension collects no data, uses no analytics and has no server of its own. What the Chevron7 app does with a document, for example when you sign with your phone, is described in the privacy policy: [policy URL]

### Category and language

- Category: Productivity, Tools. The 2024 category list may name it differently; **check in the dashboard**. Proposed as Tools rather than Workflow & Planning because the extension does one technical job.
- Language: Slovak (primary). English as a second locale once `_locales/en` exists.
- Regions (Distribution tab): all regions is the default. Slovakia alone would match the audience. That is the owner's decision.
- Homepage URL: `https://chevron7.slovensko.app`. Support URL: the same site or the GitHub issues page. The "Official URL" field needs a site verified in Google Search Console.
- Mature content: no.

## 2. Privacy practices tab

### Single purpose

> Lets Slovak state portals that use the D.Signer interface (window.ditec) have documents signed by the Chevron7 app installed on the same Mac.

Slovak, if the dashboard is used in Slovak: "Umožňuje štátnym portálom, ktoré používajú rozhranie D.Signer (window.ditec), dať dokumenty podpísať aplikácii Chevron7 nainštalovanej v tom istom Macu."

### Permission justifications

Taken from the generated `manifest.json` of `node scripts/build-chromium-extension.mjs` on this branch. There is no `host_permissions` key. Sites are reached only through `content_scripts.matches`, and the same patterns are listed in `web_accessible_resources`.

| Permission | Justification |
| --- | --- |
| `nativeMessaging` | The extension's only job is to pass a portal's signing request to the Chevron7 app on the same Mac and return the signed document. It does this through the native messaging host `app.slovensko.chevron7.chromium`, which is installed with the app. Without it the extension has no function. |
| `storage` | Stores one setting per site: whether the person switched Chevron7 off on that portal in the toolbar popup. Nothing else is stored. |
| `activeTab` | The toolbar popup reads the address of the current tab after the person clicks the Chevron7 button. It uses this to show and change the on/off switch for that site and to reload the tab so the change takes effect. |

**Host permission justification** (content script matches). The dashboard asks for one field when an item has host access; whether it is a separate field is not stated in the documentation, so **check in the dashboard**:

> The content scripts run only on these Slovak state portals, which sign documents through the D.Signer interface: `slovensko.sk` and its subdomains, `schranka.upvsfixnew.gov.sk`, `financnasprava.sk` and its subdomains (including `pfseform.financnasprava.sk`), `eformulare.socpoist.sk`, `eform.esluzbykosice.sk`, `www.esluzbykosice.sk`, `sluzby.orsr.sk`, `obcan.justice.sk`, `rpvs.gov.sk`, `konto.bratislava.sk` and the Bratislava city account's test environments (`city-account-next.dev.bratislava.sk`, `city-account-next.staging.bratislava.sk`). On these pages the extension defines `window.ditec` before the page's own scripts run, so the portal's signing calls reach Chevron7. It reads nothing else from the pages.

Owner's decision: whether the two Bratislava test hosts belong in a public store build. They help testing against the city's staging portal, but reviewers may question them.

**Remote code:** "No, I am not using remote code." All scripts are in the package. The extension loads nothing from the network.

### Data usage disclosures

The documentation says disclosure is required even when data is only handled locally. It does not list the checkboxes. These are the categories as they appeared in the dashboard and the User Data policy examples; **check the exact list in the dashboard**.

| Category | Proposed | Why |
| --- | --- | --- |
| Personally identifiable information | **Yes** | Documents a portal hands over for signing often hold names, addresses and identification numbers. The signed result returned to the page carries the signer's name and certificate issuer. |
| Website content | **Yes** | The document and form data the portal passes for signing come from the page. |
| Authentication information | No | No password, PIN, BOK or login cookie passes through the extension. |
| Health, financial and payment information, personal communications, location | No | Not handled as such. A document could contain them, but the extension never reads its content; it only passes it on. |
| Web history | No | The only addresses kept are the hosts on which the person turned Chevron7 off. |
| User activity | No | No clicks, keystrokes or browsing are recorded. |

Ticking PII and website content is the cautious reading: the data passes through the extension to the local app and is not "collected" by the developer. The owner may prefer to tick nothing and explain this in the policy. Reviewers are likelier to accept the ticked version.

### Certifications

Expected wording, to be confirmed in the dashboard. All three are true for this extension:

- I do not sell or transfer user data to third parties, outside of the approved use cases.
- I do not use or transfer user data for purposes that are unrelated to my item's single purpose.
- I do not use or transfer user data to determine creditworthiness or for lending purposes.

The Limited Use policy also requires a public statement on the developer's own site that the use of data complies with Limited Use. The privacy policy below carries it.

### Prominent disclosure

The User Data policy expects data handling to be disclosed in the extension's own interface when it is not obvious from the purpose. Passing a document to the app is the purpose itself, and the app shows a confirmation sheet before signing. **Owner's decision:** whether the popup should add one sentence such as "Dokumenty na podpis odovzdáva len aplikácii Chevron7 v tomto Macu." It is cheap and helps review.

## 3. Privacy policy draft

Proposed URLs on the separate `website/` repository, not created here:
- Slovak: `https://chevron7.slovensko.app/sukromie-rozsirenie/` (placeholder)
- English: `https://chevron7.slovensko.app/en/extension-privacy/` (placeholder)

The texts follow what the app's Settings and the website's privacy section already say about each signing method. Replace `[prevádzkovateľ]` / `[operator]` and the contact with the publisher name and address chosen in section 6.

### Slovak

> **Zásady ochrany súkromia: rozšírenie Chevron7 pre Chrome**
>
> Platné od [dátum]. Prevádzkovateľ: [prevádzkovateľ], [adresa], [e-mail].
>
> **Čo rozšírenie robí s údajmi**
> Rozšírenie Chevron7 pôsobí len na štátnych portáloch uvedených v jeho povoleniach. Keď portál požiada o podpis, rozšírenie odovzdá dokument a parametre podpisu aplikácii Chevron7 v tom istom Macu cez natívnu správu prehliadača. Podpísaný dokument vráti portálu. Obsah dokumentu nečíta, neukladá a neposiela nikam inam.
>
> Rozšírenie si pamätá len to, na ktorých stránkach ste Chevron7 vypli. Toto nastavenie zostáva v prehliadači.
>
> Rozšírenie nemá vlastný server, nepoužíva analytiku, reklamu ani sledovanie a nezbiera žiadne údaje pre prevádzkovateľa. PIN ani BOK cez rozšírenie neprechádza: zadávate ich v aplikácii Chevron7, v okne klienta eID alebo v mobile.
>
> **Čo s dokumentom robí aplikácia Chevron7**
> Podpis musíte potvrdiť v aplikácii. Ďalej záleží na spôsobe podpisu, ktorý si zvolíte:
> • Podpis kartou: dokument zostáva v Macu. Ak podpis obsahuje časovú pečiatku, odíde len odtlačok dokumentu poskytovateľovi časovej pečiatky.
> • Autogram v mobile: dokument sa zašifruje kľúčom, ktorý pozná len váš Mac, a nahrá sa na server Slovensko.Digital. Server ho pri podpise dešifruje v pamäti a do 24 hodín vymaže.
> • eIDENTITA: dokument sa nahrá do vášho balíka na portáli Autogram a zostáva v jeho histórii.
>
> **Komu údaje odovzdávame**
> Prevádzkovateľ údaje z rozšírenia nedostáva a nikomu ich neodovzdáva ani nepredáva. Údaje nepoužívame na reklamu ani na posúdenie úverovej spôsobilosti. Používanie údajov rozšírením zodpovedá požiadavkám Chrome Web Store User Data Policy vrátane požiadaviek Limited Use.
>
> **Vaše možnosti**
> Rozšírenie môžete na ktorejkoľvek stránke vypnúť tlačidlom Chevron7 na paneli nástrojov alebo ho odstrániť v nastaveniach prehliadača. Odstránením sa zmaže aj uložené nastavenie stránok.
>
> **Zmeny a kontakt**
> Zmenu týchto zásad zverejníme na tejto stránke s dátumom účinnosti. Otázky posielajte na [e-mail].

### English

> **Privacy policy: Chevron7 extension for Chrome**
>
> Effective [date]. Operator: [operator], [address], [email].
>
> **What the extension does with data**
> The Chevron7 extension runs only on the state portals listed in its permissions. When a portal asks for a signature, the extension passes the document and the signing parameters to the Chevron7 app on the same Mac through the browser's native messaging. It returns the signed document to the portal. It does not read, store or send the document's content anywhere else.
>
> The extension remembers only the sites on which you turned Chevron7 off. This setting stays in the browser.
>
> The extension has no server of its own. It uses no analytics, advertising or tracking and collects no data for the operator. No PIN or BOK passes through the extension: you enter it in the Chevron7 app, in the eID client's window or on your phone.
>
> **What the Chevron7 app does with the document**
> You confirm the signature in the app. What happens next depends on the signing method you choose:
> • Card: the document stays on the Mac. If the signature includes a timestamp, only a fingerprint of the document goes to the timestamp provider.
> • Autogram v mobile: the document is encrypted with a key only your Mac knows and uploaded to a Slovensko.Digital server. The server decrypts it in memory for signing and deletes it within 24 hours.
> • eIDENTITA: the document is uploaded to your package on the Autogram portal and stays in its history.
>
> **Who receives data**
> The operator receives no data from the extension and does not pass on or sell any. Data is not used for advertising or to determine creditworthiness. The extension's use of data complies with the Chrome Web Store User Data Policy, including the Limited Use requirements.
>
> **Your choices**
> You can turn the extension off on any site with the Chevron7 toolbar button, or remove it in the browser's settings. Removing it also deletes the stored site settings.
>
> **Changes and contact**
> Changes to this policy will be published on this page with an effective date. Questions: [email].

## 4. Graphic assets

| Asset | Required | Size and format | State |
| --- | --- | --- | --- |
| Extension icons in the package | Yes | 16, 32, 48, 128 PNG | Present: `WebExtension/dist/icons/` |
| Store icon | Yes | 128x128 PNG, artwork 96x96 with 16 px transparent padding, no heavy shadow or drawn border | Made: `docs/chrome-web-store/store-icon-128.png`, from the app icon (`Assets/AppIcon.iconset/icon_512x512@2x.png`) scaled to 96x96 and centred |
| Screenshots | At least 1, up to 5 | 1280x800 or 640x400, square corners, full bleed. The store shows them at 640x400, so text must stay readable | **2 of 3 made**: `docs/chrome-web-store/screenshot-1-popup-1280x800.png` and `screenshot-2-confirmation-1280x800.png`. Shot 2 retaken 2026-12-15 with the released 1.27.0, where the panel names Chrome |
| Small promo tile | Optional; items without it are ranked after items with it | 440x280 PNG or JPEG, little or no text, fills the area, readable at half size | Made: `docs/chrome-web-store/small-promo-tile-440x280.png`, app icon on a dark field |
| Marquee promo tile | Optional; needed only to be featured | 1400x560 PNG or JPEG | Not made |
| YouTube video | Optional | Link | Not made |

Shot list, all with synthetic documents, dark appearance, names blurred, window size left as is:

1. **Made.** The toolbar popup with the per-site switch on, over a synthetic portal page: [`screenshot-1-popup-1280x800.png`](chrome-web-store/screenshot-1-popup-1280x800.png).
2. **Made, retake later.** The Chevron7 confirmation panel for a request from Chrome, showing a synthetic PDF: [`screenshot-2-confirmation-1280x800.png`](chrome-web-store/screenshot-2-confirmation-1280x800.png).
3. **Later.** The Chevron7 app's browser settings, once the Chromium host has a setting there.

![Toolbar popup over a synthetic portal page](chrome-web-store/screenshot-1-popup-1280x800.png)

How shot 1 was made (2026-12-14):

- Chrome for Testing 152 with a temporary profile and the dev build. The user's own Chrome profile was not touched.
- The page `podpis.example.test` is a local synthetic page ("Ukážkový portál", "Testovacie prostredie, syntetické údaje") mapped to `127.0.0.1` with `--host-resolver-rules`. It loads no signing script and sends nothing.
- The popup was opened with `chrome.action.openPopup()`. That call does not grant `activeTab` the way a toolbar click does, so the capture build alone carried a host permission for `podpis.example.test`. The store build keeps `activeTab`; after a real click the popup shows the same content.
- The omnibox shows "Not Secure" because the test page is served over http. A real portal is https.
- Captured at 2560x1600, the window's rounded corners filled with the adjacent colour, scaled to 1280x800, saved as PNG without alpha.

![Chevron7 confirmation panel for a request from Chrome](chrome-web-store/screenshot-2-confirmation-1280x800.png)

How shot 2 was made (retaken 2026-12-15):

- Released Chevron7 1.27.0 from `/Applications`, with its Developer ID host `chevron7-browser-host`. The host logged its parent as `com.google.Chrome`, team `EQHXZ8M8AV`, and the app answered `status` with 1.27.0.
- Branded Google Chrome with a temporary profile (the owner's own profile was not touched). The extension came from `Chevron7.app/Contents/Resources/ChromeExtension` and loaded with the store ID `pkfefeodmhkepdibpjncbgndiacbhgob`. The capture copy added one content-script match, `http://podpis.example.test/*`, because the released manifest runs only on real portal hosts; everything else, the key included, is the bundled file. Chrome for Testing was not used: the Developer ID host admits only browsers with a team.
- The profile's `NativeMessagingHosts` manifest pointed at `/Applications/Chevron7.app/Contents/Helpers/chevron7-browser-host` with `allowed_origins` for the store ID. It was deleted with the profile afterwards.
- The page is the same synthetic "Ukážkový portál" at `podpis.example.test`, mapped to `127.0.0.1`. One `sign` request carried `splnomocnenie-vzor.pdf`, a synthetic one-page PDF, at XAdES BASELINE B in ASiC-E.
- The panel opened centred over the Chrome window and its header reads "Podpísať dokument zo stránky" with "podpis.example.test · rozšírenie Chrome". The region of the Chrome window was captured with `screencapture -R` at 2560x1600, the two certificate holder names were pixelated and blurred, the rounded corners filled, and the image scaled to 1280x800 PNG without alpha.
- The request was cancelled with Zrušiť; the page got "Podpisovanie ste zrušili." and nothing was signed.
- Visible caveats: Chrome's warning bar about an unsupported command-line flag (from `--enable-unsafe-extension-debugging`, needed to load the extension in a temporary profile) shows at both edges behind the panel, and the panel is in the Mac's light appearance while the test Chrome was forced dark.

## 5. Extension ID plan

1. **Dev ID today.** `WebExtension/chromium/dev-overlay.json` holds a developer public key. The `--dev` build puts it in `key`, which fixes the unpacked ID to `cgiicmpglpgfkfajfgekfmojomkaajch`. The store build has no `key`.
2. **Store ID.** Upload the first ZIP as a draft without publishing. The dashboard assigns the item ID and shows the public key under Package, "View public key".
3. **One ID everywhere.** Replace the dev key in `dev-overlay.json` with the store's public key, so unpacked builds get the store ID. Then put that ID, alone, in `ProductIdentity.chromiumExtensionIDs`, which feeds both the host's origin check and the `allowed_origins` that `ChromiumNativeHostInstaller` writes. The Chrome docs show keeping `key` in the uploaded manifest; whether the store requires it is not stated, so **check on the first upload**. Edge Add-ons would assign another ID, which joins the same list.
4. **Keep store and app in step.** The extension updates from the store and the app through Sparkle, so either can be newer:
   - add a protocol version to the `status` reply;
   - have the extension show "Aktualizujte Chevron7" when the app is too old;
   - keep the host accepting older extension messages;
   - publish an app release that understands a new message before the extension that sends it;
   - never make the host's origin list depend on the extension version.

## 6. What the owner must do personally

- [ ] Decide whether to list at all. Without a listing, only the owner can use the extension, in developer mode.
- [ ] Choose the Google account that will own the item. Its email cannot be changed later. A group publisher allows a shared account.
- [ ] Register in the Chrome Web Store Developer Dashboard: accept the developer agreement and pay the one-time registration fee. The fee amount was not on the pages read; **check in the dashboard**.
- [ ] Verify the account email. Turn on 2-step verification; the program policies link a 2-Step Verification requirement, which was not read here.
- [ ] Declare trader or non-trader status (EU Digital Services Act). A trader's legal name, address and SMS-capable phone number are shown publicly on the listing. Whether publishing Chevron7 is a trade activity is a legal question for the owner. A payment profile is needed to complete verification.
- [ ] Choose the publisher name shown as "Offered by" (for example Chevron7, the owner's name, or a company).
- [ ] Approve the privacy policy text and publish it on `website/` at the final URL.
- [ ] Decide the data disclosure ticks (section 2) and the Bratislava test hosts.
- [ ] Choose visibility for the first release:
  - **Private:** trusted testers only; suits the first portal tests;
  - **Unlisted:** anyone with the link;
  - **Public.** All three go through the same review, and a reviewed submission can be held back for up to 30 days with deferred publishing.
- [ ] Decide on regions (all, or Slovakia only).
- [ ] Approve any further use of the Developer ID identity on this Mac. Signing the host for tests needs the owner's OK each time.
- [x] Retake the confirmation panel screenshot (section 4, shot 2) with a Developer ID build where the panel names Chrome (1.27.0, 2026-12-15).

Blockers before the listing may go live, not only before submitting:

1. The native host enforces the browser parent check (verified team IDs for Chrome, Brave, Edge, Arc, Vivaldi).
2. A Developer ID build ships `Contents/Helpers/chevron7-browser-host` signed as `chevron7-browser-host`, and the app writes the host manifest at launch. Until then a store install finds no host, or a host the app refuses.
3. At least one real signature on a portal in Chrome, with the result returned to the page. A result above 1 MB is needed to prove chunking.
4. The store ID is in `ProductIdentity.chromiumExtensionIDs` in that build (section 5).

## Sources

- [Store listing tab](https://developer.chrome.com/docs/webstore/cws-dashboard-listing)
- [Images](https://developer.chrome.com/docs/webstore/images)
- [Privacy practices tab](https://developer.chrome.com/docs/webstore/cws-dashboard-privacy)
- [Register](https://developer.chrome.com/docs/webstore/register), [set up account](https://developer.chrome.com/docs/webstore/set-up-account)
- [Publish](https://developer.chrome.com/docs/webstore/publish), [distribution](https://developer.chrome.com/docs/webstore/cws-dashboard-distribution)
- [Native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)
- [Manifest key](https://developer.chrome.com/docs/extensions/reference/manifest/key)
- [Program policies](https://developer.chrome.com/docs/webstore/program-policies/), [Limited Use](https://developer.chrome.com/docs/webstore/program-policies/limited-use), [User Data FAQ](https://developer.chrome.com/docs/webstore/program-policies/user-data-faq)
- [Trader disclosure](https://developer.chrome.com/docs/webstore/program-policies/trader-disclosure), [Trader FAQ](https://developer.chrome.com/docs/webstore/program-policies/trader-verification-faq)

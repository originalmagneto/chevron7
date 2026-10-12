# Signing an Autogram Portal request in Chevron7

Date: 2026-10-12
Status: implemented in Chevron7 (tasks B1-B4, 2026-10-12); the portal side is a separate pull request to slovensko-digital/autogram-portal, not yet merged; staging check pending (B6)
Branch: Chevron7 `claude/chevron-document-signing-2bf65d`; portal: a pull request to `slovensko-digital/autogram-portal`

## Problem

A client who has Chevron7 and receives a signature request from Autogram Portal cannot sign it with Chevron7. The portal's desktop method calls the upstream Autogram app through its local HTTP API on `localhost:37200` (the Autogram SDK), which Chevron7 deliberately never serves (no HTTP port, see the browser signing design). Today such a client has to use the phone (Autogram v mobile, eIDENTITA) or download the PDF, sign it in Chevron7 and upload it back by hand ("Podpisuj" style).

Slovensko.Digital (Marek Ceľuch, Slack, 2026-10-12) welcomes a Chevron7 method in the portal, started through a `chevron7` URL handler, in which the app downloads a JSON that says where the document is, where to upload the result and how to sign, "the same flow as eIDENTITA", and invited pull requests.

## Goals

1. On a portal signing page, a "Podpísať v Chevron7" method that opens Chevron7.
2. Chevron7 shows the request in its confirmation panel (document preview, portal host, card or phone), signs only after confirmation, and uploads the signed file to the portal itself.
3. The portal page updates as with every other method once the upload is accepted.
4. Nothing new to trust: the portal's existing per-session token is the only credential; Chevron7 talks only to portals it knows.

## Non-goals

- Bundles with several documents in one contract (ASiC-E of several files) and prepared signature fields: the method is offered only where eIDENTITA is (one document, no prepared fields). Later, if needed.
- Detecting on the portal page whether Chevron7 is installed (a web page cannot know); the page shows a download link instead.
- Windows or Linux: Chevron7 is macOS only; the portal shows the method on every desktop but the copy says it is a macOS app.
- Guaranteed conversion (ZaKo): never reachable from a portal link.
- Changing how Autogram, AVM, eIDENTITA or Podpisuj sessions work.

## Portal side (pull request)

Modelled on `EidentitaSession` (link with `linkUrl` to a JSON, token-only access) and `AutogramSession`/`PodpisujSession` (desktop app, upload of the signed file).

- **Session type** `Chevron7Session < Session` (`app/models/chevron7_session.rb`), with `available?` / `unavailability_reasons` like `EidentitaSession`: `:multiple_files` when the contract has more than one document, `:prepared_signature_fields` when prepared fields are attached. Offered wherever `qes` is allowed (the owner's choice: Chevron7 is a full qualified signing app like Autogram, not a download-and-upload tool), so it follows the same gate as `AutogramSession`; the maintainers may decide otherwise in review.
- **Creation**: `get :chevron7, on: :collection, to: "contracts/sessions#create", defaults: { type: "chevron7" }` and `create_chevron7_session` reusing a pending session of the same signer contract, as `create_autogram_session` does.
- **Link**: `Chevron7Session#chevron7_url` returns `chevron7://sign?linkUrl=<escaped parameters URL>`, where the parameters URL is `parameters_contract_session_url(contract, self, format: :json, session_token: SessionAccessToken.generate(...))` with the configured host, exactly like `EidentitaSession#eidentita_url`.
- **JSON** (`parameters` renders `contracts/sessions/_chevron7.json.jbuilder` for this type):

  ```json
  {
    "version": 1,
    "portal": "Autogram Portal",
    "sender": "<bundle sender display name or null>",
    "document": { "filename": "zmluva.pdf", "contentType": "application/pdf", "sourceUrl": "<download_contract_session_url with session_token>" },
    "destinationUrl": "<upload_contract_session_url with session_token>",
    "callbackUrl": "<contract_url or the bundle sign page>",
    "signatureParameters": { "format": "PAdES", "level": "BASELINE_T", "container": null }
  }
  ```

  `signatureParameters` carries the contract's own `signature_parameters` values (`format`, `level`, `container`) unchanged, so Chevron7 signs exactly what the requester asked for. `download` and `upload` already accept the session token; `upload` must accept `Chevron7Session` (today it allows eIDENTITA, Autogram and Podpisuj) and takes `signed_document` as base64 in a form field, as the Autogram controller sends it.
- **Page** (`contracts/sessions/_chevron7.html.erb`, a small Stimulus controller if needed): a primary button "Otvoriť v Chevron7" (`href` = `chevron7_url`), a short explanation, the waiting state, and "Nemáte Chevron7? Stiahnuť" linking to `https://chevron7.slovensko.app`. The page waits for the existing session broadcast after a successful upload, like eIDENTITA. A second click reuses the same pending session.
- **Method list**: Chevron7 appears in the signing app options (`_signature_app_options`, `SigningHelper`) with its own icon and label, after Autogram. Copy in `sk.yml` and `en.yml` with identical keys. User guide texts (`docs.index`) mention the method; screenshots are retaken if the method list screen changes.
- **Authorization**: no new principal. Token-only access stays limited to `parameters`, `download` and `upload`, which already go through `SigningSessionAccess` and `SessionAccessToken`; `docs/authorization.md` names the new session type where it lists session types.
- **Tests**: model test for availability; controller tests for creating the session, the JSON (keys, token in URLs, parameters copied from the contract), token-only download and upload, upload refused without or with a wrong token; an end-to-end case in `test/integration/signature_request_flows_test.rb` through `test/support/signing_flow_helper.rb` (sign by uploading a faked signed file through the token URL). `public/openapi.yaml` is unchanged (not a tenant API).

## Chevron7 side

- **URL handling**: the app already registers the `chevron7` scheme (`build_app.sh`, `CFBundleURLName` `app.slovensko.chevron7.ezzk`, used for a future EZZK login callback). `AppDelegate.application(_:open:)` routes URLs with scheme `chevron7` and host `sign` to a new `PortalSigningLink` parser before the file-URL path (`ExternalDocumentOpen`); other `chevron7://` hosts are left to their own handlers. The URL name stays as it is (renaming it would change nothing for macOS routing).
- **`PortalSigningLink`** (Kit, pure, tested): parses `chevron7://sign?linkUrl=...`; accepts only an `https` `linkUrl` whose host is in the allow list: `agp.slovensko.digital`, `agp.dev.slovensko.digital`, and the host of `AppSettings.agpBaseURLValue`. Anything else is refused with a Slovak message naming the host, and nothing is fetched.
- **`PortalSigningRequest`** (Kit, tested with a fake transport): fetches the JSON (no cookies, `https` only, 10 MB cap, 30 s timeout), decodes version 1, and checks that `document.sourceUrl` and `destinationUrl` are `https` on the same host as `linkUrl`. Downloads the document (cap 50 MB, same host). Maps `signatureParameters` to the engine request the same way `WebSigningCoordinator` maps a portal request (`SigningParameters.buildParameters`), refusing unknown formats.
- **Confirmation**: the request goes to the existing floating `WebSigningPrompt` as a new request source, so the person sees the same panel as for Safari: the portal host badge (here the host of `linkUrl`, plus "Autogram Portal" and the sender name from the JSON), the document preview, the signature banner if the PDF is already signed, card or phone. Nothing signs without confirmation. The panel does not offer the "add a timestamp" switch beyond what `signatureParameters.level` asks for (same rule as `WebSignRequest.allowsAddedTimestamp` for portals that name their level). eIDENTITA through the portal is not offered inside this panel (the portal already has its own eIDENTITA method); Autogram v mobile stays available as in the Safari panel.
- **Upload**: after signing, a multipart POST of `signed_document` (base64) to `destinationUrl`. A 2xx answer closes the panel with "Podpísané, výsledok je odoslaný na portál" and, when the main app was in front before, returns focus as the Safari path does (`WebSigningFocusReturn`). A non-2xx answer shows the portal's error text and keeps a copy of the signed file in the signed documents folder, so a signature is never lost; the person can retry the upload from the panel once.
- **Recording**: the signed file is recorded in `SignedDocumentStore` with origin "Autogram Portal" (a new `Origin` case) so it appears under signed documents, following the browser-copy retention setting.
- **Launch**: a link opened while Chevron7 runs raises the panel over the front window, as a Safari request does. A link that starts Chevron7 goes through a normal launch (macOS passes no `--web-signing` argument), so the main window may appear behind the panel; keeping such a launch in accessory mode is a follow-up if it disturbs. The EZZK and request monitors follow their usual regular-launch rules.
- **Concurrency**: one portal request at a time, gated like web signing requests (`WebSignSessionGate`); a second link while a panel is open is refused with a message.

## Error handling

- Link refused (unknown host, not https, malformed): an alert naming the host; nothing fetched.
- JSON fetch or decode failure, document download failure, or the token expired (portal 401/403/404): the panel shows "Odkaz na podpis už neplatí. Otvorte ho znova na portáli." with the reason.
- Signing failure or cancel: the panel behaves as for Safari requests; nothing is uploaded.
- Upload failure: kept copy plus retry once, as above.

## Security

- The only credential is the portal's session token embedded in the URLs; Chevron7 never stores it beyond the request and never logs full URLs.
- Chevron7 talks only to allow-listed portal hosts and uploads only to the host the JSON came from.
- No PIN or document leaves the Mac except the signed file to the portal that asked for it.

## Testing

- Kit: `PortalSigningLinkTests` (allowed and refused hosts, scheme, malformed), `PortalSigningRequestTests` (decode v1, host checks, size caps, parameter mapping, unknown format refused).
- App: a test that a `chevron7://sign` URL reaches the portal-signing path and a file URL still reaches `ExternalDocumentOpen`; panel request mapping like the existing web signing tests.
- Live: on the staging portal, a bundle with a recipient, "Podpísať v Chevron7" from Safari on the Mac, sign with a card, the portal page shows the signature. Recorded in this spec.

## Open questions for the maintainers (in the PR description)

- Gate: offered with `qes` (proposed) or only with `standalone_qes`?
- Method icon: we provide an SVG; they may prefer their own.
- Whether `version` in the JSON is welcome (proposed so the app can refuse an unknown future shape).

## Release note (added with the live check)

The note is kept here, not in `docs/releases/changes/`, so no release carries it before the live check passes. Add it as `docs/releases/changes/feat-podpis-z-autogram-portalu.md` with this exact text once the check succeeds:

- **Podpis žiadosti z Autogram Portalu v Chevron7.** Ak vám niekto pošle dokument na podpis cez Autogram Portal, vyberte na stránke podpisu „Chevron7 (macOS)“: dokument sa otvorí v Chevron7, podpíšete ho kartou alebo mobilom a podpísaný sa sám odošle späť na portál. Funguje, keď túto možnosť ponúkne aj portál.

# Portal Signing in Chevron7 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A client who has Chevron7 signs an Autogram Portal request through a "Podpísať v Chevron7" method: the portal opens `chevron7://sign?linkUrl=...`, Chevron7 fetches the JSON, signs in its confirmation panel and uploads the result.

**Architecture:** Part A is a pull request to `slovensko-digital/autogram-portal`: a `Chevron7Session` modelled on `EidentitaSession` (token-only JSON link) and `AutogramSession` (desktop app, upload). Part B is Chevron7: a pure Kit parser and HTTP client for the link and JSON, and an App service that turns the job into the existing Safari-panel request (`WebSigningCoordinator.handle`), then uploads. The two parts share only the JSON contract below and can be built in either order.

**Tech Stack:** Rails 8 / Minitest / ERB + Stimulus (portal, run in Docker); Swift 6, SwiftUI, XCTest (Chevron7).

**Spec:** `Chevron7/docs/superpowers/specs/2026-10-12-portal-signing-in-chevron7-design.md`

## Global Constraints

- JSON contract (version 1), produced by the portal and consumed by Chevron7, key names exact:
  `{"version":1,"portal":"Autogram Portal","sender":<string|null>,"document":{"filename":<string>,"contentType":<string>,"sourceUrl":<https url>},"destinationUrl":<https url>,"callbackUrl":<https url>,"signatureParameters":{"format":<"PAdES"|"XAdES"|"CAdES">,"level":<"BASELINE_B"|"BASELINE_T"|...>,"container":<string|null>}}`
- Link: `chevron7://sign?linkUrl=<percent-encoded https URL of the JSON>`.
- Upload: `POST destinationUrl`, multipart/form-data, one field `signed_document` holding the base64 of the signed file.
- Chevron7 allow-list for `linkUrl` hosts: `agp.slovensko.digital`, `agp.dev.slovensko.digital`, and the host of `AppSettings.agpBaseURLValue`. `https` only. `document.sourceUrl` and `destinationUrl` must have the same host as `linkUrl`.
- Size caps in Chevron7: JSON 10 MB, document 50 MB (`WebSigningBridge.maximumPayloadBytes` if smaller wins).
- Portal: offered wherever `qes` is allowed (owner's choice; maintainers may change it in review), one document, no prepared signature fields.
- Portal repo rules (its `CLAUDE.md`): rubocop rails-omakase, Pundit, sk/en locale parity, annotations, `docs/authorization.md`, user guide texts; run in Docker (`~/PROJECTS/autogram-portal-prs/run-in-docker.sh` from the PR 1/2 work); never fork, push or open a PR without the owner's go-ahead.
- Chevron7 rules (`CLAUDE.md`): English code, Slovak UI strings, no em dashes anywhere, tests never touch real Application Support, Caches, `UserDefaults.standard`, named suites, the Keychain or `UNUserNotificationCenter`; `CLAUDE.md` and `AGENTS.md` identical.
- Nothing signs without confirmation in the panel; ZaKo is never reachable.

## Review Focus

1. A `chevron7://sign` link whose `linkUrl` points to another host, uses `http`, or embeds credentials (`user@host`): refused before any network call, with the host named. Pinned in Task B1.
2. A JSON whose `sourceUrl` or `destinationUrl` points to a different host than the link (a compromised or malicious page trying to make Chevron7 upload a signature elsewhere): refused. Pinned in Task B2.
3. The upload fails (token expired, portal 5xx, offline) after the card signature: the signed file must not be lost; it is kept and one retry is offered. Pinned in Task B3.
4. A second link arrives while the panel is open: refused with a message, the open request is untouched. Pinned in Task B3.
5. A link to a session whose token no longer works (portal 403/404 on the JSON): a clear Slovak message, no panel. Pinned in Task B2/B3.

---

## Part A: Autogram Portal pull request (branch `chevron7-signing-method`)

Work in `~/PROJECTS/autogram-portal` on a new branch off `origin/main`. The PR 1/2 branches live in the same clone: switch branches only with a clean tree, never carry their changes over.

### Task A1: `Chevron7Session`, route, controller and JSON

**Files:**
- Create: `app/models/chevron7_session.rb`, `app/views/contracts/sessions/_chevron7.json.jbuilder`
- Modify: `app/models/session.rb` (predicate), `app/controllers/contracts/sessions_controller.rb` (create, parameters, upload), `config/routes.rb` (collection route), `app/helpers/signing_helper.rb` (`SESSION_START_ROUTES`)
- Test: `test/models/session_availability_test.rb`, `test/controllers/contracts/sessions_controller_test.rb`

**Interfaces:**
- Produces: `Chevron7Session.available?(qscd, contract)`, `.unavailability_reasons(qscd, contract)`, `#chevron7_url`, `Session#chevron7?`, route helper `chevron7_contract_sessions_path`, `parameters` JSON per the Global Constraints contract.

- [ ] **Step 1: Write the failing tests.** In `session_availability_test.rb`, mirror the existing `EidentitaSession` cases: available for a one-document contract; `:multiple_files` for two documents; `:prepared_signature_fields` when prepared fields are attached; no `:unsupported_qscd` reason ever (Chevron7 reads cards itself). In `sessions_controller_test.rb`, set up the contract and signer contract the way the existing eIDENTITA tests in that file do, then:
  - `get chevron7_contract_sessions_path(contract, recipient: ...)` creates one `Chevron7Session` and renders the session page containing a link starting with `chevron7://sign?linkUrl=`; a second request reuses the pending session (count unchanged).
  - `get parameters_contract_session_path(contract, session, format: :json, session_token: token)` returns JSON with `version` 1, `portal` "Autogram Portal", `document.filename`, `document.contentType`, `document.sourceUrl` and `destinationUrl` both containing `session_token=`, `signatureParameters` equal to the contract's `format`, `level`, `container`.
  - the same request without a token or with a wrong token is refused (match the existing token tests' expected status).
  - `post upload_contract_session_path(contract, session, session_token: token), params: { signed_document: Base64.strict_encode64(signed_pdf) }` is accepted for a `Chevron7Session` (stub validation the way the existing upload tests do).
- [ ] **Step 2: Run them in Docker and see them fail** (`run-in-docker.sh bin/rails test test/models/session_availability_test.rb test/controllers/contracts/sessions_controller_test.rb`).
- [ ] **Step 3: Implement.**

```ruby
# app/models/chevron7_session.rb
class Chevron7Session < Session
  def self.model_name
    Session.model_name
  end

  def self.available?(qscd, contract)
    unavailability_reasons(qscd, contract).empty?
  end

  # Chevron7 signs one document at a time (one PDF, PAdES or ASiC-E) and reads the card itself.
  def self.unavailability_reasons(_qscd, contract)
    reasons = []
    reasons << :multiple_files if contract.documents.count > 1
    reasons << :prepared_signature_fields if contract.prepared_signature_fields_source_attached?
    reasons
  end

  # Opens Chevron7 on macOS; the app fetches the JSON behind linkUrl with the session token.
  def chevron7_url
    url_options = Rails.application.config.action_controller.default_url_options || {}
    link_url = Rails.application.routes.url_helpers.parameters_contract_session_url(
      contract,
      self,
      format: :json,
      session_token: SessionAccessToken.generate(contract: contract, session: self),
      **url_options
    )
    "chevron7://sign?linkUrl=#{CGI.escape(link_url)}"
  end
end
```

```ruby
# app/views/contracts/sessions/_chevron7.json.jbuilder
session_token = SessionAccessToken.generate(contract: @contract, session: @session)
document = @contract.documents_to_sign_for(signer_contract: @session.signer_contract).first

json.version 1
json.portal "Autogram Portal"
json.sender @contract.bundle&.sender_display_name
json.document do
  json.filename document.filename
  json.contentType document.content_type
  json.sourceUrl download_contract_session_url(@contract, @session, session_token: session_token)
end
json.destinationUrl upload_contract_session_url(@contract, @session, session_token: session_token)
json.callbackUrl contract_url(@contract)
json.signatureParameters do
  json.format @contract.signature_parameters&.format
  json.level @contract.signature_parameters&.level
  json.container @contract.signature_parameters&.container
end
```

In `session.rb` add next to `podpisuj?`:

```ruby
  def chevron7?
    is_a?(Chevron7Session)
  end
```

In `sessions_controller.rb`: `when "chevron7"` → `create_chevron7_session` in `create`; in `parameters` add `return render formats: [ :json ], partial: "chevron7" if @session.chevron7?` before the eIDENTITA line; in `upload` extend the guard to `@session.eidentita? || @session.autogram? || @session.podpisuj? || @session.chevron7?`; add:

```ruby
  def create_chevron7_session
    existing = @signer_contract&.sessions&.pending&.where(type: "Chevron7Session")&.first
    return persist_session_view_options(existing) if existing

    persist_session_view_options(@signer_contract.sessions.create!(
      type: "Chevron7Session",
      signing_started_at: Time.current,
      options: session_view_options
    ))
  end
```

In `config/routes.rb` add `get :chevron7, on: :collection, to: "contracts/sessions#create", defaults: { type: "chevron7" }` after the podpisuj line; in `SigningHelper::SESSION_START_ROUTES` add `"Chevron7Session" => :chevron7_contract_sessions_path`. If `Session` has a `type` validation or a list of known types, add `Chevron7Session` there too (grep `AutogramSession` across `app/` and add the new type wherever all session types are listed, e.g. annotations, policies, cleanup jobs, stats).

- [ ] **Step 4: Run the two test files, then the full suite, rubocop, brakeman and `bin/rails zeitwerk:check` in Docker.** Expected: green, or failures shown to exist on `origin/main`.
- [ ] **Step 5: Commit** `Add Chevron7 signing session` (ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`).

### Task A2: Page, method option, copy, docs

**Files:**
- Create: `app/views/contracts/sessions/_chevron7.html.erb`, an icon if the radio card needs one (follow how `icon: "desktop"` is rendered in `shared/_radio_button_card`)
- Modify: `app/views/contracts/sessions/_session.html.erb`, `app/views/contracts/_signature_app_options.html.erb`, `config/locales/sk.yml`, `config/locales/en.yml`, `docs/authorization.md`, the user guide texts under `docs.index` in both locales, `CLAUDE.md` (domain model list of signing apps)
- Test: `test/controllers/contracts/sessions_controller_test.rb` (page content), any view/helper test that enumerates signing apps

- [ ] **Step 1: Failing test.** The signature apps page of a one-document `qes` contract lists the Chevron7 option (label text from the locale); the session page shows the "Otvoriť v Chevron7" button whose `href` starts with `chevron7://sign?linkUrl=` and the download link `https://chevron7.slovensko.app`.
- [ ] **Step 2: Implement.** In `_signature_app_options.html.erb` add after Autogram:

```erb
    {
      session_class: Chevron7Session,
      allowed_method: "qes",
      value: "chevron7",
      label: t("contracts.signature_apps.chevron7_label"),
      description: t("contracts.signature_apps.chevron7_description"),
      icon: "desktop",
      desktop_only: true
    },
```

In `_session.html.erb` add `<% elsif @session.chevron7? %><%= render "contracts/sessions/chevron7" %>` next to podpisuj. `_chevron7.html.erb`, modelled on `_eidentita.html.erb` (read it; reuse its layout classes and waiting state): a heading, one sentence, a primary link button `link_to t(".open"), @session.chevron7_url`, a muted line `t(".not_installed")` with `link_to t(".download"), "https://chevron7.slovensko.app", target: "_blank", rel: "noopener"`, and the same waiting indicator eIDENTITA shows. Locale keys (sk / en, identical key sets):

```yaml
# sk.yml under contracts.signature_apps
      chevron7_label: "Chevron7 (macOS)"
      chevron7_description: "Podpíšte v aplikácii Chevron7 na Macu kartou alebo mobilom, podpísaný dokument sa odošle späť automaticky"
# sk.yml under contracts.sessions.chevron7 (match the scope _eidentita.html.erb uses)
        title: "Podpísanie v aplikácii Chevron7"
        lead: "Otvorte dokument v Chevron7, skontrolujte ho a podpíšte. Táto stránka sa po podpise sama obnoví."
        open: "Otvoriť v Chevron7"
        not_installed: "Nemáte Chevron7?"
        download: "Stiahnuť pre macOS"
# en.yml
      chevron7_label: "Chevron7 (macOS)"
      chevron7_description: "Sign in the Chevron7 app on a Mac with a card or a phone; the signed document is sent back automatically"
        title: "Signing in Chevron7"
        lead: "Open the document in Chevron7, check it and sign. This page refreshes by itself after signing."
        open: "Open in Chevron7"
        not_installed: "No Chevron7?"
        download: "Download for macOS"
```

`docs/authorization.md`: name `Chevron7Session` wherever session types with token-only access are listed. User guide: one sentence about the method in the signing apps section of `docs.index` (sk and en). `CLAUDE.md`: add Chevron7 to the list of signing apps in the overview line.
- [ ] **Step 3: Run the full suite, rubocop, brakeman, and the locale key-set comparison** (flatten `sk.yml` and `en.yml` keys and diff them, as the repo's CLAUDE.md asks). Do not retake screenshots in Docker (they need Chrome); list in the PR description that the method list screenshot may need retaking.
- [ ] **Step 4: Commit** `Offer Chevron7 as a signing app`.

### Task A3: PR description

**Files:** Create `~/PROJECTS/autogram-portal-prs/PR3.md`.

- [ ] **Step 1:** English, concise: what and why (Chevron7 never serves the Autogram SDK's localhost API; flow agreed with Marek Ceľuch on Slack, 2026-10-12, modelled on eIDENTITA), the link and JSON contract with an example, upload, gating (`qes`, one document, no prepared fields), tests, screenshots note, the three open questions from the spec. No em dashes.
- [ ] **Step 2:** No commit (file is outside the repo). Do not push or open the PR.

---

## Part B: Chevron7

Work in the Chevron7 worktree on the current branch. Run tests from `Chevron7/` with `DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" swift test --filter <Name>`.

### Task B1: `PortalSigningLink`

**Files:**
- Create: `Chevron7/Sources/Chevron7Kit/PortalSigning/PortalSigningLink.swift`
- Test: `Chevron7/Tests/Chevron7KitTests/PortalSigningLinkTests.swift`

**Interfaces:**
- Produces: `public struct PortalSigningLink: Equatable, Sendable { public let jsonURL: URL; public var host: String }`, `public static func parse(_ url: URL, allowedHosts: Set<String>) throws -> PortalSigningLink`, `public static func isPortalSigningURL(_ url: URL) -> Bool`, `public static func allowedHosts(configuredPortal: URL?) -> Set<String>`, `public enum PortalSigningLinkError: Error, Equatable, LocalizedError { case notASigningLink, missingLink, insecure(String), hostNotAllowed(String) }`.

- [ ] **Step 1: Failing tests**

```swift
// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class PortalSigningLinkTests: XCTestCase {
    private let hosts = PortalSigningLink.allowedHosts(configuredPortal: URL(string: "https://agp.dev.slovensko.digital"))

    private func link(_ json: String) -> URL {
        var components = URLComponents(string: "chevron7://sign")!
        components.queryItems = [URLQueryItem(name: "linkUrl", value: json)]
        return components.url!
    }

    func testAcceptsAnAllowedPortal() throws {
        let json = "https://agp.slovensko.digital/contracts/c/sessions/5/parameters.json?session_token=abc"
        let parsed = try PortalSigningLink.parse(link(json), allowedHosts: hosts)
        XCTAssertEqual(parsed.jsonURL.absoluteString, json)
        XCTAssertEqual(parsed.host, "agp.slovensko.digital")
    }

    func testRecognisesOnlyTheSignHost() {
        XCTAssertTrue(PortalSigningLink.isPortalSigningURL(URL(string: "chevron7://sign?linkUrl=x")!))
        XCTAssertFalse(PortalSigningLink.isPortalSigningURL(URL(string: "chevron7://ezzk/callback")!))
        XCTAssertFalse(PortalSigningLink.isPortalSigningURL(URL(fileURLWithPath: "/tmp/a.pdf")))
    }

    // Review focus 1
    func testRefusesOtherHostsHttpAndCredentials() {
        XCTAssertThrowsError(try PortalSigningLink.parse(link("https://evil.example/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .hostNotAllowed("evil.example"))
        }
        XCTAssertThrowsError(try PortalSigningLink.parse(link("http://agp.slovensko.digital/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .insecure("agp.slovensko.digital"))
        }
        XCTAssertThrowsError(try PortalSigningLink.parse(link("https://user@agp.slovensko.digital/x.json"), allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .hostNotAllowed("agp.slovensko.digital"))
        }
        XCTAssertThrowsError(try PortalSigningLink.parse(URL(string: "chevron7://sign")!, allowedHosts: hosts)) {
            XCTAssertEqual($0 as? PortalSigningLinkError, .missingLink)
        }
    }

    func testHostMatchIsCaseInsensitive() throws {
        XCTAssertNoThrow(try PortalSigningLink.parse(link("https://AGP.Slovensko.Digital/x.json"), allowedHosts: hosts))
    }
}
```

- [ ] **Step 2: Run, see it fail** (missing type).
- [ ] **Step 3: Implement**

```swift
// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

public enum PortalSigningLinkError: Error, Equatable, LocalizedError {
    case notASigningLink
    case missingLink
    case insecure(String)
    case hostNotAllowed(String)

    public var errorDescription: String? {
        switch self {
        case .notASigningLink, .missingLink:
            "Odkaz na podpis je neúplný. Otvorte ho znova na portáli."
        case .insecure(let host):
            "Odkaz na podpis z \(host) nie je zabezpečený (chýba HTTPS), preto ho Chevron7 neotvorí."
        case .hostNotAllowed(let host):
            "Chevron7 podpisuje iba žiadosti z Autogram Portalu. Odkaz z \(host) neotvorí."
        }
    }
}

/// A `chevron7://sign?linkUrl=...` link from Autogram Portal, checked before anything is fetched:
/// the JSON must come over HTTPS from a portal Chevron7 knows, with no credentials in the URL.
public struct PortalSigningLink: Equatable, Sendable {
    public let jsonURL: URL
    public var host: String { jsonURL.host?.lowercased() ?? "" }

    public static func isPortalSigningURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == ProductIdentity.urlScheme && url.host?.lowercased() == "sign"
    }

    public static func allowedHosts(configuredPortal: URL?) -> Set<String> {
        var hosts: Set<String> = ["agp.slovensko.digital", "agp.dev.slovensko.digital"]
        if let host = configuredPortal?.host?.lowercased() { hosts.insert(host) }
        return hosts
    }

    public static func parse(_ url: URL, allowedHosts: Set<String>) throws -> PortalSigningLink {
        guard isPortalSigningURL(url) else { throw PortalSigningLinkError.notASigningLink }
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "linkUrl" })?.value,
              let json = URL(string: value), let host = json.host?.lowercased() else {
            throw PortalSigningLinkError.missingLink
        }
        guard json.scheme?.lowercased() == "https" else { throw PortalSigningLinkError.insecure(host) }
        guard json.user == nil, json.password == nil, allowedHosts.contains(host) else {
            throw PortalSigningLinkError.hostNotAllowed(host)
        }
        return PortalSigningLink(jsonURL: json)
    }
}
```

(`ProductIdentity` is in `Chevron7Identity`; add `import Chevron7Identity` if Kit files that use it do so.)
- [ ] **Step 4: Run, pass. Step 5: Commit** `feat(portal): parse and check chevron7://sign links`.

### Task B2: `PortalSigningClient`

**Files:**
- Create: `Chevron7/Sources/Chevron7Kit/PortalSigning/PortalSigningClient.swift`
- Test: `Chevron7/Tests/Chevron7KitTests/PortalSigningClientTests.swift`

**Interfaces:**
- Consumes: `PortalSigningLink`, `AVMHTTPTransport`.
- Produces: `public struct PortalSigningJob: Equatable, Sendable { host: String; sender: String?; filename: String; contentType: String; document: Data; destinationURL: URL; callbackURL: URL?; format: String; level: String; container: String? ; var engineSignatureLevel: String /* "<format>_<level>" */ }`, `public struct PortalSigningClient { init(transport: any AVMHTTPTransport = URLSessionAVMTransport(), maximumDocumentBytes: Int = 50_000_000); func fetchJob(_ link: PortalSigningLink) async throws -> PortalSigningJob; func upload(signedBase64: String, to destination: URL) async throws }`, `public enum PortalSigningError: Error, Equatable, LocalizedError { case linkExpired, unsupportedVersion(Int), foreignHost(String), unsupportedFormat(String), tooLarge, invalidResponse, uploadRefused(Int, String?), transport(String) }`.

- [ ] **Step 1: Failing tests** with a scripted transport (copy the `ScriptedAGPTransport` pattern from `AGPSignatureRequestAPITests.swift` into this file under the name `ScriptedPortalTransport`):
  - decodes the version 1 JSON, downloads `sourceUrl`, returns a job with `engineSignatureLevel == "PAdES_BASELINE_T"`, `host`, `sender`, `filename`; asserts the JSON request had no `Authorization` header and the two GETs went to the JSON URL and `sourceUrl`.
  - Review focus 2: `sourceUrl` on another host → `.foreignHost("other.example")`; `destinationUrl` on another host → `.foreignHost(...)`; `http` destination → `.foreignHost` too (scheme must be https).
  - 403 or 404 on the JSON → `.linkExpired` (Review focus 5); `version: 2` → `.unsupportedVersion(2)`; format `"JAdES"` → `.unsupportedFormat("JAdES")`.
  - a document larger than the cap (use `maximumDocumentBytes: 4` and a 5-byte body) → `.tooLarge`.
  - `upload` sends `POST` multipart/form-data with exactly one part named `signed_document` whose body is the base64 string; 200 passes; 422 with `{"error":"Neplatný podpis"}` → `.uploadRefused(422, "Neplatný podpis")`.
- [ ] **Step 2: Run, fail. Step 3: Implement** (decode with a private `Codable` mirror of the contract; reject a `version` other than 1; check https and host equality for both URLs against `link.host`; JSON capped at 10 MB by checking `data.count`; formats accepted: `PAdES`, `XAdES`, `CAdES`; multipart body with a random boundary, `Content-Disposition: form-data; name="signed_document"`; map `URLError`/transport errors to `.transport(localizedDescription)`; map 401/403/404 on the JSON or the document to `.linkExpired`). Slovak `errorDescription`s:
  - `.linkExpired`: "Odkaz na podpis už neplatí. Otvorte ho znova na portáli."
  - `.unsupportedVersion`: "Portál poslal žiadosť v novšom formáte. Aktualizujte Chevron7."
  - `.foreignHost(h)`: "Žiadosť odkazuje na iný server (\(h)) než portál, z ktorého prišla. Chevron7 ju neotvorí."
  - `.unsupportedFormat(f)`: "Formát podpisu \(f) Chevron7 nepodporuje."
  - `.tooLarge`: "Dokument je príliš veľký na podpis cez Chevron7."
  - `.invalidResponse`: "Portál vrátil neočakávanú odpoveď."
  - `.uploadRefused(_, m)`: "Portál podpísaný dokument neprijal" + (m.map { ": \($0)" } ?? "") + "."
  - `.transport(d)`: "Portál je nedostupný (\(d))."
- [ ] **Step 4: Run, pass. Step 5: Commit** `feat(portal): fetch a portal signing job and upload the result`.

### Task B3: `PortalSigningService` in the app

**Files:**
- Create: `Chevron7/Sources/Chevron7App/PortalSigning/PortalSigningService.swift`
- Modify: `Chevron7/Sources/Chevron7App/WebSigningCoordinator.swift` (record origin per request), `Chevron7/Sources/Chevron7App/SignedDocumentStore.swift` (`Origin.portal`, label "Autogram Portal")
- Test: `Chevron7/Tests/Chevron7AppTests/PortalSigningServiceTests.swift`

**Interfaces:**
- Consumes: `PortalSigningLink`, `PortalSigningClient`, `WebSigningCoordinator.handle(_:)`, `WebSignRequest`, `SignatureRequestOutput` (Kit, for the kept copy).
- Produces: `@MainActor final class PortalSigningService` with `init(allowedHosts: @escaping () -> Set<String>, fetch: @escaping (PortalSigningLink) async throws -> PortalSigningJob, sign: @escaping (WebSignRequest) async throws -> WebSignResponse, upload: @escaping (String, URL) async throws -> Void, keepCopy: @escaping (Data, String) throws -> URL)`, `func open(_ url: URL) async -> Outcome` where `enum Outcome: Equatable { case uploaded, refused(String), failed(String), uploadFailed(message: String, keptAt: URL) }`, `func retryUpload() async -> Outcome` (one retry of the last failed upload), `var isBusy: Bool`. `WebSigningCoordinator.handle(_ request:, origin: SignedDocumentStore.Origin = .browser)`.

- [ ] **Step 1: Failing tests** (all closures faked; no network, no panel):
  - happy path: `open` parses, fetches, calls `sign` with a `WebSignRequest` whose `filename`, `content` (base64 of the document), `payloadMimeType` ("application/pdf;base64"), `signatureLevel` ("PAdES_BASELINE_T"), `container` (nil for PAdES, the JSON's container otherwise) and `pageHost` (the portal host) are right, then uploads the response content to `destinationURL` → `.uploaded`.
  - refused link (other host) → `.refused(message)`, `fetch` never called.
  - `.linkExpired` from fetch → `.failed("Odkaz na podpis už neplatí. Otvorte ho znova na portáli.")`, `sign` never called.
  - Review focus 3: upload throws → `keepCopy` called with the signed bytes and the filename, outcome `.uploadFailed(keptAt:)`; `retryUpload()` calls upload once more with the same content → `.uploaded`; a second `retryUpload()` after success returns `.failed` with "Nie je čo odoslať znova."
  - Review focus 4: while `open` is suspended in `sign` (a continuation you control), a second `open` returns `.refused("Chevron7 práve podpisuje inú žiadosť. Dokončite ju a otvorte odkaz znova.")` and does not call `fetch`.
  - cancel in the panel (`sign` throws the coordinator's cancel error) → `.failed` with the coordinator's own message, no upload.
- [ ] **Step 2: Run, fail. Step 3: Implement** the service as specified; in `WebSigningCoordinator` store the origin in `Pending` and pass it to both `signedDocumentStore.record(... origin: ...)` calls instead of the literal `.browser`; add `case portal` to `SignedDocumentStore.Origin` with label "Autogram Portal" following the existing switch shapes.
- [ ] **Step 4: Run** `--filter "PortalSigning|WebSigning|SignedDocumentStore"`, pass. **Step 5: Commit** `feat(portal): sign an Autogram Portal request in the Chevron7 panel`.

### Task B4: URL routing and wiring

**Files:**
- Modify: `Chevron7/Sources/Chevron7App/Chevron7App.swift` (`AppDelegate.application(_:open:)`, `Chevron7AppModel`)
- Test: `Chevron7/Tests/Chevron7AppTests/PortalSigningServiceTests.swift` (routing function)

**Interfaces:**
- Produces: `enum OpenedURLRoute: Equatable { case portalSigning(URL), documents([URL]) }` with `static func route(_ urls: [URL]) -> [OpenedURLRoute]` (pure), `Chevron7AppModel.portalSigning: PortalSigningService`, `AppDelegate.onPortalSigningURL: ((URL) -> Void)?`.

- [ ] **Step 1: Failing test:** `route([chevron7://sign?linkUrl=x, file:///a.pdf, chevron7://ezzk/cb, file:///b.txt])` returns `[.portalSigning(chevron7://sign?...), .documents([file:///a.pdf])]` (unknown `chevron7://` hosts and unsupported files are dropped; `ExternalDocumentOpen.acceptedURLs` decides documents).
- [ ] **Step 2: Implement.** `application(_:open:)` routes: portal links call `onPortalSigningURL` (without forcing the main window open: the panel raises itself as for Safari requests), documents keep today's path. `Chevron7AppModel` builds `PortalSigningService` with `allowedHosts: { PortalSigningLink.allowedHosts(configuredPortal: settings.settings.agpBaseURLValue) }`, `fetch` and `upload` from one `PortalSigningClient()`, `sign: { try await webSigning.handle($0, origin: .portal) }`, `keepCopy` writing through `SignatureRequestOutput(fallbackDirectory: settings.outputDirectory)` with `sourcePath: nil`. `onPortalSigningURL` runs `open` in a `Task` and presents the outcome: `.uploaded` → nothing extra (the panel already said signed) plus a short `NSAlert`-free confirmation via the panel's existing success text if available, else an informational alert "Podpísané a odoslané na portál."; `.refused`/`.failed` → an `NSAlert` with the message; `.uploadFailed` → an `NSAlert` with the message, "Skúsiť znova" (calls `retryUpload`) and "Zobraziť vo Finderi".
- [ ] **Step 3: Build and run** `swift build` and `swift test --filter "PortalSigning|ExternalDocument|WebSigning"`. **Step 4: Commit** `feat(portal): open chevron7://sign links from Autogram Portal`.

### Task B5: Docs and release note

**Files:** `CLAUDE.md`, `AGENTS.md` (identical), `docs/releases/changes/feat-podpis-z-autogram-portalu.md`, the spec's status line.

- [ ] **Step 1:** One architecture bullet after the "Signature requests" bullet: the `chevron7://sign?linkUrl=` link, allow-listed hosts and same-host rule, the JSON contract version 1, `PortalSigningClient`, `PortalSigningService` reusing `WebSigningCoordinator.handle(_:origin:)` and the panel, upload as `signed_document` base64, kept copy and one retry, `Origin.portal`, and that the portal side is a pull request to `slovensko-digital/autogram-portal` (`Chevron7Session`).
- [ ] **Step 2:** Release note (Slovak, for the advocate): "**Podpis žiadosti z Autogram Portalu v Chevron7.** Ak vám niekto pošle dokument na podpis cez Autogram Portal, vyberte na stránke podpisu „Chevron7 (macOS)“: dokument sa otvorí v Chevron7, podpíšete ho kartou alebo mobilom a podpísaný sa sám odošle späť na portál. Funguje, keď túto možnosť ponúkne aj portál." No em dash.
- [ ] **Step 3:** `cmp CLAUDE.md AGENTS.md`; em dash grep over touched files. **Step 4: Commit** `docs: portal signing in Chevron7`.

### Task B6: Live check (owner gate, after the portal PR runs on staging)

- [ ] Once Slovensko.Digital deploys the portal PR to `agp.dev.slovensko.digital`: create a request with `agp-probe` to the owner, open the link in Safari, choose "Chevron7 (macOS)", sign with a card in the panel, see the portal page turn signed and `agp-probe --watch` report completion. Record the result in the spec. Until then the feature is covered by unit tests only, and the release note stays out of a release (the owner holds releases anyway): it is kept in the spec under "Release note (added with the live check)" and is added to `docs/releases/changes/` as `feat-podpis-z-autogram-portalu.md` only once this check passes.

---

## Self-Review Notes

- Spec coverage: portal session, link, JSON, page, method list, copy, authorization docs, tests (A1-A3); Chevron7 link checks (B1), JSON/host/size/upload (B2), panel reuse, origin, kept copy and retry, one request at a time (B3), URL routing and launch behaviour (B4), docs (B5), live check (B6).
- Deliberate detail added beyond the spec: `chevron7?` predicate and `SESSION_START_ROUTES` entry (needed for retry links), `Outcome.uploadFailed` shape, `OpenedURLRoute`.
- The portal's `upload` reads `params[:signed_document]` as base64 text (verified in `Contracts::SessionsController#upload`), so a multipart text part is enough.

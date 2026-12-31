# Chevron7 CLI and MCP integration (API v1)

Chevron7 provides one native helper in `Chevron7.app/Contents/Helpers/chevron7`. It offers a command-line interface and a local MCP server over standard input/output. Both connect to the installed app. No network listener, separate engine or additional language runtime is required.

Signing requires a logged-in macOS graphical session and the person's confirmation in Chevron7. The helper cannot accept a PIN, choose a mobile service silently, or perform guaranteed conversion. CLI/MCP availability does not imply that a card, driver or signing engine is ready: check `status`.

## Start here

Locate the installed application by bundle identifier `app.slovensko.chevron7` (the bundle may be renamed or outside `/Applications`), then invoke its helper using an executable and argument array, never a shell string.

```sh
CLI=/Applications/Chevron7.app/Contents/Helpers/chevron7
"$CLI" version --json
"$CLI" status --json
"$CLI" inspect /absolute/path/input.pdf --json
"$CLI" validate /absolute/path/input.pdf --json
"$CLI" --session lawoss-client-123 sign /absolute/path/input.pdf \
  --output /absolute/path/input-signed.pdf --format pades --level B \
  --request-key your-persisted-request-id --json
```

`version` and `--help` do not start the app. `status` can start it through the existing background connection. If unavailable, open Chevron7 and check the connection in Settings. The helper checks the signatures of both the background service and app; the app accepts the bundled helper as a distinct integration peer. Older installations without this interface cannot be used as API v1.

`sign` waits up to 900 seconds by default. `--timeout SECONDS` accepts 1 through 3600. `--no-wait` returns the job handle immediately. Ctrl-C requests cancellation of that caller's job; a lost acknowledgement is an unknown outcome, not proof that nothing was signed.

## Supported requests

| CLI | MCP tool |
| --- | --- |
| `status` | `chevron7_status` |
| Native picker (plugin only) | `chevron7_choose_document` |
| `inspect FILE` | `chevron7_inspect` |
| `validate FILE` | `chevron7_validate` |
| MCP only, file | `chevron7_pdfa_check` |
| MCP only, file and new output | `chevron7_pdfa_convert` |
| `sign FILE --output FILE --format pades\|asice --level B\|T` | `chevron7_sign` |
| `sign-files FILE...` | none (CLI only) |
| `jobs get ID` | `chevron7_job_get` |
| `jobs cancel ID` | `chevron7_job_cancel` |
| `jobs save ID --output FILE` | `chevron7_job_save` |
| `register list [--limit N] [--cursor TOKEN] --allow-register` | `chevron7_register_list` |
| `register get RECORD_ID --allow-register` | `chevron7_register_get` |
| `ezzk lookup RECORD_ID --allow-ezzk` | `chevron7_ezzk_lookup` |

Signing supports one PDF as PAdES or ASiC-E, a PDF plus `--attach FILE` entries as one ASiC-E, and a finished XDCF as ASiC-E where the card path supports it. It does not expose batch signing, existing-ASiC extension, raw XML form construction, visual signature placement or guaranteed conversion. Phone restrictions remain those of the app. Chevron7 on the paired iPhone is offered only for one PDF as PAdES with level `T`, because it always adds a timestamp; a `B` request is not raised to `T` silently. `B` requests no timestamp; `T` requests timestamping under the app's supported policy.

`sign-files FILE...` (method `files.sign`) is the Finder Quick Action's request and is not offered as an MCP tool. It takes 1 to 100 absolute paths and no format, level, output or PIN: the app shows its own panel naming the files, the person's saved format, timestamp, PDF/A and certificate, and the planned `_podpisane` sibling of each PDF, and signs only after the person confirms there. A PIN card's PIN is typed in that panel; eID BOK stays with the eID client. Outputs are new siblings and never replace a file. Only PDFs are signed; containers and other files are reported as skipped. The job result lists every file with `state` (`signed`, `failed`, `skipped`, `notSigned`), its `output` and a Slovak `message`, plus `validation: "notValidated"`. A partly or wholly unsigned selection ends as a failed job with `NOT_ALL_SIGNED` (exit 11). It waits up to 900 seconds by default and accepts `--timeout` and `--no-wait` like `sign`.

Inspect and validate accept PDF and ASiC-E. Inspection reports structure and does not certify validity. Validation reports `validationState`, including unsigned/invalid/indeterminate outcomes, nested signatures, qualification details and timestamps. Technical validation is separate from a signature successfully being created and saved.

## JSON and jobs

`--json` writes exactly one JSON envelope to stdout. Diagnostics belong on stderr. Every envelope has `apiVersion`, `requestId`, `ok` and either `result` or `error`:

```json
{"apiVersion":1,"requestId":"example","ok":false,"error":{"code":"BUSY","message":"Another signature is in progress.","retryable":true}}
```

The job handle is `result.jobId`; its lifecycle is `result.state` (`awaitingConfirmation`, `signing`, `completed`, `cancelled`, `failed`, `outcomeUnknown`). `ok: true` for `jobs get` means the job was successfully queried, not necessarily signed. Check the state and any `result.error`. Completed signature metadata is nested under `result.result`, including `output`, input hashes, actual format and level, signer information and delivery information. Do not treat mere process exit, window closure or the existence of an empty destination reservation as success.

`jobs get` is non-consuming. Jobs expire 30 minutes after termination and do not survive an app restart. Ending an MCP process releases its session, so MCP job recovery is available only while that process remains connected. Up to 64 job records and 256 MiB of reserved retained bytes are permitted; output is limited to 64 MiB. Capacity can be reached before 64 jobs because output capacity is reserved before signing. Individual/combined input admission is bounded to 23 MiB; the encoded request ceiling is 32 MiB. Capabilities are the authoritative machine-readable limits.

Persist a `requestKey` before sending a signature. Identical inputs with the same key and session recover the original job while retained; changed inputs conflict. The CLI uses its initial response `requestId` as the key when none is supplied. After an uncertain transport outcome, query a known job or deliberately recover the identical request with its original key. Never automatically retry with a new key.

`OUTPUT_DELIVERY_FAILED` means signed bytes may already exist. Keep the job and use `jobs save ID --output NEW_FILE` with the same session. This saves retained bytes without another signature. An expired job cannot recover those bytes.

| Exit | Meaning |
| --- | --- |
| 0 | Operation completed (inspect may find no signatures) |
| 2 | Invalid arguments/request or refused scope |
| 3 | App, bridge, engine or compatible API unavailable |
| 4 | Busy or capacity exceeded |
| 5 | User cancellation |
| 6 | Timeout with acknowledged cancellation when applicable |
| 7 | File access or delivery failure |
| 8 | Engine/service failure |
| 9 | Outcome unknown, job unknown or expired |
| 10 | Validation completed but not fully valid |
| 11 | `sign-files` ended with some or all files unsigned (`NOT_ALL_SIGNED`) |

CLI profiles live in the private `~/Library/Application Support/Chevron7CLI` directory. `--session NAME` accepts 1 to 64 ASCII letters, digits, hyphens and underscores; its capability stays in a mode-0600 file inside a mode-0700 directory. Names isolate cooperating clients, not hostile processes running as the same OS user. Use a distinct LAWOSS profile per selected client and repeat the same `--root` scope on later job commands. A live session cannot change its permitted roots. Do not put client names or secrets in the profile name. MCP uses a fresh in-memory capability for each process.

## MCP host configuration

The adapter uses the official [MCP Swift SDK 1.0.0](https://github.com/modelcontextprotocol/swift-sdk/tree/1.0.0) over stdio. It accepts both session-based initialization and stateless requests with protocol metadata. Only protocol messages go to stdout. Calls return the same envelope as structured content and JSON text, with tool errors for domain failures.

The [Chevron7 plugins for Codex and Claude Code](../../plugins/chevron7/README.md)
run the installed helper directly with `mcp --inbox`. This grants only the
private `~/Chevron7-MCP` folder. The additional `chevron7_choose_document`
tool takes no arguments. A native macOS picker lets the person import a PDF
or ASiC copy without giving the model access to the source directory.
Copies persist and are visible to other clients with the same inbox grant.
The picker is unavailable in read-only mode or with explicit roots.
`--inbox` cannot be combined with explicit roots or account-wide grants.

For read-only access to one existing directory, use this host configuration
instead of the plugin. Replace the example path with the selected directory.

```json
{
  "mcpServers": {
    "chevron7": {
      "command": "/Applications/Chevron7.app/Contents/Helpers/chevron7",
      "args": ["mcp", "--read-only", "--root", "/absolute/path/to/selected/matter"]
    }
  }
}
```

With `--read-only`, the server exposes and accepts only `chevron7_pdfa_check`, `chevron7_status`, `chevron7_inspect` and `chevron7_validate`. Validation may fetch trust lists and revocation data. The server rejects signing, all job operations and account-wide grants, even for direct calls to unlisted tools. A client cannot change permissions through tool arguments. This flag applies only to `mcp`.

To enable signing for a trusted workspace, explicitly restart the server without `--read-only`. The default nine tools include signing and job management. The person still confirms each signature in Chevron7. `chevron7_sign` returns immediately. Poll its job instead of extending the tool timeout for PIN entry. Never repeat a signing request automatically after a disconnect.

Outside plugin mode, MCP clients must specify one or more existing `--root` directories. The Finder Quick Action's `sign-files` runs without roots because the person selected the files in Finder and confirms them in the app. File arguments must be absolute local paths and fall within these configured roots. Roots apply to both input and output, including resolved symlink targets and existing output parent directories. Tool arguments and MCP roots notifications cannot expand them. Restart the MCP process when the selected client's scope changes. The app snapshots admitted input bytes before confirmation and never overwrites an existing destination. Ordinary tool content does not contain document bytes.

Register and EZZK tools are hidden and refused unless the process is started with `--allow-register` or `--allow-ezzk`. These are **account-wide** grants, not matter filters; filesystem roots cannot scope register records. Both plugins keep these grants disabled. EZZK lookup uses the read-only public SOAP lookup in an existing row's recorded environment; it cannot send a record or change its local status.

## LAWOSS adapter

See [the reference Node/Electron client](chevron7-client.mjs). It uses argument arrays, captures bounded JSON, retains the caller's idempotency key and polls a non-consuming job. It deliberately does not change LAWOSS, register an MCP server, or sign anything by itself. Integrate it into the existing document action after the host has selected the permitted client root and output. Verify the returned hash before attaching the delivered file to a case.

The Finder Quick Action runs `chevron7 --session finder sign-files --no-wait` with the selected files (and the PDFs inside selected folders) and returns as soon as the app accepted the job, so Finder never waits for the signing. The app's panel shows each file's state and the summary; the script only turns a failed hand-over into a Slovak alert. Exit 3 hands the PDFs to the main window instead; exit 9 (the hand-over itself is uncertain) never falls back or repeats the request. A missing helper also falls back to opening the PDFs in the app. Cancelling a `files.sign` job while the card signs (Zastaviť in the panel, `jobs.cancel`, `session.close`) stops after the document in hand: its signature is kept and reported as `signed`, the rest are `notSigned`. The job is answered when signing ends, while the summary may stay on screen; a new request replaces that summary.

## Build and isolated protocol checks

The Swift package product is named `chevron7-cli` so it can coexist with the `Chevron7` app executable on a case-insensitive macOS filesystem. Packaging copies it to `Contents/Helpers/chevron7` and signs that helper with the integration identity. The public bundle command remains `chevron7`.

From the repository root:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --package-path Chevron7 --product chevron7-cli
python3 Chevron7/Tests/Chevron7CLITests/mcp-stdio-smoke.py Chevron7/.build/out/Products/Debug/chevron7-cli
# Optional, with the Codex and Claude Code CLIs installed. Uses disposable profiles.
Chevron7/Tests/Chevron7CLITests/plugin-host-smoke.sh "$PWD/Chevron7/.build/out/Products/Debug/chevron7-cli"
```

The smoke test starts no signing request and does not contact the installed app. It checks local help/version, JSON error output, rejection of PIN arguments, MCP negotiation (2025-06-18 and 2025-11-25), stateless requests (2026-07-28), advertised schemas, rejection of disabled tools and scope injection, and EOF shutdown in both permission modes. Unit tests use isolated session files and injected signing callbacks. Real-card and phone signing still require a separate manual acceptance check.

Cancellation of an inspection or validation tool stops that client's wait. An already admitted read in the app may continue until its normal bounded completion; cancellation does not stop another caller's validation. Signing cancellation uses the exact job owner and handle, including cancellation while the initial begin reply is in flight.

### Assistant results in 1.36

The bundled helper runs PDF/A checks and conversion locally using the packaged Java runtime. Use absolute PDF paths in the granted roots. Conversion creates a new file only after veraPDF confirms PDF/A-2b and the page count matches. An already compliant file is copied byte for byte. Protected content, signatures, forms or attachments can prevent rewriting. Review the rendered result before signing. This is not guaranteed conversion.

MCP Apps hosts can read the resource advertised in `_meta.ui.resourceUri` for the inline result. Other clients can use the same structured result or text. The card displays metadata, never a PIN prompt. On completed job reads or recovery saves the helper requests informative validation and checks the output digest. Validation may contact trust and revocation services. A failed check does not undo delivery. A cached report describes delivered bytes, not later edits. Validate the current path explicitly for a fresh report.

### MCP Apps diagnostics in 1.37

For MCP only, `chevron7_status` adds `result.mcpDiagnostics`. Compare two calls in the same stdio process before and after a card-capable tool. The second sample's event history should include the first status call. Capture the reports without asking for the card resource manually.

- `clientInfo` keeps known product names and numeric versions only. `protocolVersion` is the negotiated or request-scoped version. `clientCapabilities` projects known features and the supported UI MIME type only. An unavailable capability set yields null declaration flags. An available set with no UI declaration yields false.
- `toolResourceUris` is null until a tools/list response is observed. Entries without an association are null. A mismatched URI is marked unexpected. The registry check and in-memory lookup never count as client reads.
- `resourceReadCount` counts requests for the card URI in the current connection. `lastResourceReadAt` and the last 20 handled discovery and tool events use UTC. No tool arguments, document paths, client-defined fields or file contents are retained by the diagnostics. Reconnecting clears the history.
- `assessment` reports independent findings. A zero delta can indicate client caching or no request. A read does not prove display. If a read occurred but the UI is absent, inspect the host handshake, CSP and rendering. `rendered` is always null because the server has no independent display signal.

### Interactive result cards in 1.39.2

The current resource (`ui://chevron7/document-v5.html`) uses the MCP Apps host bridge. Without
`hostCapabilities.serverTools` it remains a result view. File actions need the complete
tool input with a matching file name or the published conversion output. The result
metadata flag `chevron7/writable` must be true for conversion, signing or cancellation.
The server independently enforces the session allowlist and path restrictions.

A click can check PDF/A, create a sibling copy, validate signatures, or open format and
timestamp choices. The sign button requests a job immediately, defaulting to PAdES
with a timestamp for PDFs. Native review and confirmation remain mandatory. The
visible card polls the current job and also offers manual refresh. Cancellation
is offered only while awaiting confirmation. Timeouts never resubmit a write.
The stdio smoke runs the card script in Node with a simulated parent and no real signing.
A passing test does not establish that a specific host displays the card or permits calls.

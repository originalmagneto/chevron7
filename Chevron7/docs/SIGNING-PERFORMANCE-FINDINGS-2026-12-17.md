# Where signing time goes (2026-12-17)

Question: would leaving the Autogram fork and calling DSS directly make the app and signing faster? No. The engine already depends on 13 DSS artifacts directly; Autogram supplies the drivers, eForms and the machine protocol around them. The same DSS on the same JVM signs no faster without the fork. The time goes to how the app starts the Java helper.

## Measured (installed app, Mac Studio, isolated HOME and TMPDIR, no card operation)

| Helper request | Wall time | CPU | Peak memory |
|---|---|---|---|
| `CAPABILITIES` (JVM start only) | 0.26 s | | |
| `DRIVERS` (driver and token presence probe) | 1.06 to 1.28 s | 0.66 s | 91 MB |

Protocol v1 requests (`DRIVERS`, `CERTIFICATES`, plain `SIGN`) each start a new helper through `CLIProcessRunner`. Protocol v2 (visible stamp, eForm, validation, preview) keeps one `MachineSessionProcess`.

## The reader poll

`CardReaderStatus` polls `availableIdentities()` every 3 s while the app is active. The provider reused a driver probe for only 2.5 s, so each poll started a `DRIVERS` helper: about one Java process every 4 s, roughly 15 % of a core, for as long as a Chevron7 window was in front. Signing shares the helper gate with it, so a signature could also wait for a poll in flight, and `sign()` then started its own `DRIVERS` helper.

Since this change the provider keys the probe on a `CardReaderSnapshot` (CryptoTokenKit slot names, states and ATRs, no card session). A probe older than 2.5 s is reused for up to 60 s while the readers look exactly as they did and the probe agrees with them: a card and a driver that reads it, or neither. Signing and certificate reading reuse it the same way, and a reused probe that finds no card is asked again. Without the slot manager (no smartcard entitlement) nothing changes: plain processes, `swift test` and the CLI get nil.

The snapshot was checked in a small ad hoc signed binary with `com.apple.security.smartcard` on the Mac Studio: 1 to 2 ms per read, identical across two reads 3 s apart (one reader with a card and a 26-byte ATR, one empty), and `DRIVERS` reported the eID token present, so the poll reuses its probe there. The app itself was not run with this change.

What stays as before: a card that no driver reads (missing driver, eID client still starting) and a token without a reader slot (custom PKCS#11) are probed on every poll. What can be stale for up to 60 s: a driver or the eID client that stops while the card stays in, and a token no reader slot shows. `CERTIFICATES` and a plain protocol v1 `SIGN` still start a helper each, so an I.CA signature still starts two.

Every signature now logs its steps under the `EngineBridge` category, for example `Signing steps (completed): drivers (reused) 3 ms, certificates (skipped) 0 ms, prepare 40 ms, engine launch 900 ms, engine: …`, and an `OSSignposter` interval named `Sign`. A protocol v2 signature (visible stamp, eForm) is one `engine (v2)` step, because v2 reports its phases only at the end. On an eID the card step includes the person typing the BOK. A failed signature ends with an `until failure` step:

```sh
/usr/bin/log show --last 30m --predicate 'category == "EngineBridge"' | grep "Signing steps"
```

## Not measured

- Card login and the BOK window, the TSA round trip and PDF work inside the engine: the steps above will show them on the first real signature. The engine has no fake driver on macOS, so they need a card.
- JDK 25 AOT cache: the training run wrote no cache because machine mode ends with SIGKILL after the terminal event. Measuring it needs a training path that exits normally.

## Next candidates, inside the fork

1. Run plain signatures and certificate reads for cards other than the eID on the persistent v2 session. The eID helper must still retire after signing (`retiresHelperAfterSigning`, `CKR_FUNCTION_FAILED`).
2. Start the v2 session when the signing view opens, so its JVM start and class loading happen before the person confirms.
3. AOT cache in `build-engine.sh`, once a training run can exit normally.

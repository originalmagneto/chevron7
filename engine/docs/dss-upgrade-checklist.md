# Upgrading EU DSS in the signing engine

The engine uses EU DSS (`esig/dss`) as plain Maven artifacts from Maven Central, pinned by `<dss.version>` in `engine/pom.xml`. Nothing of DSS is vendored or patched. Dependabot (`.github/dependabot.yml`) opens one grouped pull request when a new DSS version is published; the same checklist applies to a manual bump.

The previous upgrade, 6.4 to 6.5.1, is recorded in [`Chevron7/docs/DSS-6.5.1-UPGRADE-FINDINGS-2026-11-20.md`](../../Chevron7/docs/DSS-6.5.1-UPGRADE-FINDINGS-2026-11-20.md).

## Checklist

1. **Release notes and migration guide.** Read the DSS release notes and the migration guide for every version between the current one and the new one (the `dss-cookbook` sources at the new tag, and the GitHub release). Note anything that touches the modules the engine uses: signing (PAdES, XAdES, ASiC-E), validation, trusted lists, PKCS#11 tokens, timestamps, PDF/A.
2. **Apply the bump.** Change `<dss.version>` and make the code changes the migration guide asks for. `ConversionEvidenceService.DSS_VERSION` needs no edit: it is read from the `pom.properties` that Maven stamps into the `dss-validation` jar.
3. **Engine tests.** `cd engine && ./mvnw -Psystem-jdk test` on a Mac (needs the arm64 Zulu FX 25 JDK), or wait for the `Engine tests` workflow, which runs on every pull request touching `engine/**`. Look in particular at the two canaries in `ContentTimestampTest` (F12 and F15): if one starts failing, DSS changed behaviour and the matching workaround can be revisited.
4. **Behaviour that tests do not cover.** Check the DSS policy for cryptographic algorithm expiry dates (ETSI TS 119 312): the app shows no DSS warnings, but the E→E ETSI report carries them. Check the bundled runtime still has every module it needs (`jdeps`) and note the bundle size.
5. **Live trusted-list download.** The tests use no network. With the built engine and an empty trusted-list cache, confirm that the LOTL and the configured country lists download and synchronize, and that a known Slovak qualified signature still resolves to a qualified result.
6. **Before release, real cards.** The suites run without cards or real timestamp authorities. On a card (eID and I.CA): PAdES with a qualified timestamp, a second qualified-timestamp signature of the same PDF, ASiC-E XAdES with a qualified timestamp, and a guaranteed conversion in the test register. Re-validate documents signed earlier and compare verdicts and qualifications with the previous DSS version.
7. **Record the findings.** Write down what changed and the results of steps 4 to 6 in a findings note next to the 6.5.1 one, and link it from the pull request.

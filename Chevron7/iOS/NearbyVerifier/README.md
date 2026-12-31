# Nearby verifier for the Mac app

This repository holds the parts of the iPhone project that the Mac app needs. The iPhone app itself and its tests are not published here. `CHEVRON7_NEARBY=1 ./build_app.sh --release package` builds and bundles this helper.

The Mac invokes a fresh arm64 helper for one operation. Build from
`Chevron7/` with release Xcode 27 and CMake after the
[iOS parser prerequisites](../PDF/README.md) have populated the archive
cache. The helper build verifies both source archives offline. It links
qpdf and libjpeg-turbo statically and uses the system cryptography APIs and libxml2.
Package [the notices](../PDF/Notices.txt) with the helper.

```sh
bash iOS/PDF/prepare.sh sources
bash iOS/NearbyVerifier/build.sh iOS/.build/mac-nearby-verifier
```

## One-shot protocol

Write an unsigned four-byte big-endian source length to stdin, followed by
the exact reviewed PDF (1 byte to 32 MiB). For `--preflight`, close stdin
there. The helper runs the iPhone's own review (`PDFReview`) and requires that
a signature may be added. An existing signature or document timestamp must
match its own revision. In the default verification mode, append the framed Sectigo
revocation list (0 bytes to 16 KiB) and the signed PDF (up to 34 MiB) before
closing stdin. Missing returns always fail. Use no
file paths or document metadata in the arguments. Require a normal exit
with status zero. Treat every error, timeout or signal as a failed check.
Only acknowledge delivery after writing the verified bytes successfully.

More modes. A length is always four bytes, big-endian. The last two serve remote signing.

| Mode | Input |
| --- | --- |
| `--time-evidence` | Sectigo revocation list |
| `--container-check` | `.asice` or `.sce`, no length |
| `--container` | length and source, length and revocation list, signed container |
| `--portal-check` | PDF from a page, no length |
| `--portal` | length and UTF-8 file name, length and PDF, signed container |
| `--portal-prepare` | length and page host, the page's request as JSON, no length |
| `--portal-request` | length and page host, length and the same request, length and what `--portal-prepare` wrote, signed container |
| `--remote` | length and source, length and access certificate, length and revocation list, signed PDF |
| `--access` | length and issuer, length and message, length and signature, access certificate |

`--remote` does everything the default mode does and also requires the same holder
name in the access and signing certificates. Exit status 3 reports a valid
signature of another person. Treat it as a failure too. `--access` accepts only
the pinned SVK eID PCA issuer and does not check revocation.

`--container-check` applies the iPhone's own rules without a network, when the Mac opens
the file. Exit status 10 and above is the reason from `Restriction`: 11 a signature
that does not match, 12 content the iPhone cannot show, 10 anything else. `--container`
accepts only the source with one more signature over every file and its Sectigo stamp.
It reads the untrusted parts of the last archive entry, builds the whole file again with
the phone's `ContainerSignature` and requires equal bytes. The certificate must come from
the pinned SVK eID ACA2, the stamp must cover this signature, and the claimed signing time
may be at most 30 minutes before the stamp and 60 seconds after it. Changing how the phone
writes a signature breaks this check in older desks, so it needs a new flag in the phone's name.
The iPad calls the same function in its own process.

`--portal-check` and `--portal` serve a PDF that a state portal asked to sign. The phone puts it
into a new container without a time stamp, because portals ask for XAdES Baseline B. The helper
builds that container again from the PDF, its name and the claimed certificate and time, and
requires equal bytes. The certificate must come from the pinned SVK eID ACA2. Without a stamp only
the phone's clock says when it signed, so the claimed time may differ from this Mac by at most
30 minutes.

`--portal-prepare` and `--portal-request` do the same for a page's form, picture, text or several
documents. Preparing runs the iPhone's own code: it builds the form's container, checks the form with
its schema and writes the container to standard output, or nothing when the request holds no form.
It is the only mode that uses the network. It may load blank schemas and stylesheets from
www.slovensko.sk, eformulare.justice.sk and www.justice.gov.sk, which learn which form it is and
nothing from it. Exit status 20 means that they did not answer, 21 that the page's form is not the
official one, 22 that it does not fit its schema. How the iPhone draws the form is not tried here.
The final check uses the prepared container, so it needs no network and no second answer of a server.

The helper never downloads the Sectigo list. The Mac app loads it before the document
leaves and asks `--time-evidence` whether it can be used now. Only then does it tell
the iPhone that it reads Sectigo stamps. A final check of a Sectigo stamp without a
usable list ends with exit status 4: the document is not refused, only not checked.
The app then loads a fresh list and tries once more. A BOSA stamp needs no list,
send an empty one.

Verification repeats that review of the source, so a changed earlier
signature fails. It binds the entire source prefix and length, reconstructs the
incremental revision, checks the detached signature using the embedded
leaf and pinned SVK eID ACA2 issuer, and compares the complete rebuilt CMS.
The embedded token from Sectigo or BOSA must cover the signature value and pass the
shared trust checks, including the 30-minute age limit. For a BOSA token, expired CRL
evidence triggers a bounded HTTPS refresh of the two fixed Belgian public CRLs.
No PDF or digest goes to that service. Stale trust lists fail closed.

This narrow return check does not perform online signer revocation checks,
identify a particular recipient, or establish legal qualification. It
does not validate arbitrary PAdES profiles or archival timestamps.

## Documents signed on the Mac

When the desktop engine's libraries are present, the test signs the sample
with DSS and disposable keys using the engine's parameters: invisible, with
a visible stamp, and with a document timestamp under the signature. Each
document goes to the phone peer, gets a second signature and returns. DSS
then confirms both signatures and their timestamps. The parameters are
copied into `MacSignature.java`. The test does not run the engine itself.

## Containers

In the private iPhone project `ContainerReturns.swift` writes synthetic returns: good ones, and changed ones that every
reader still opens. It checks them in two processes, the second one in another time zone.
Checked with a container near 32 MiB on an Apple silicon Mac: the whole check took 0.6 s and 343 MB
for one large PDF, 1.2 s and 518 MB for 101 files of 60 MB unpacked. The limit in the Mac app is 30 s.

## Local regression checks

These run in the private iPhone project. The test script uses Python 3 and the OpenSSL 3 command-line utility to
create disposable credentials and verify a local RFC 3161 token. Only a
temporary test executable accepts this authority. The ordinary helper must
reject it. Tests cover malformed frames, source substitution, appended
changes, missing evidence and modification of the certificates, signature
or token.

The exchange test substitutes loopback endpoints for Bonjour discovery
in a temporary copy of the session source. Two peers use real TLS, confirm
matching codes, transfer a synthetic PDF, sign it in software, verify and
save it inside the temporary directory, and acknowledge delivery. After
restoring pairing from memory, a changed return must fail without a save
or receipt. This does not exercise discovery on a LAN, a real signing card,
Apple device provisioning, or the live timestamp service.

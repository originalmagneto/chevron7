---
name: qts
description: Check timestamps or include a timestamp when signing. Má to časovú pečiatku, over časovú pečiatku, podpis s pečiatkou, podpíš s časovou pečiatkou, kedy bol podpis časovo opečiatkovaný, check timestamp, sign with timestamp. QTS, KČP, kvalifikovaná časová pečiatka.
---

# Timestamp evidence in Chevron7

Use [the shared document workflow](../dokument/SKILL.md) for file access and signing safety. A request to check a timestamp is read-only. Never collect a PIN or BOK.

## Check

Use `chevron7_validate` for current evidence. It may fetch trust and revocation data. For a just-delivered job use its `verification` report. Identify each signer and document, including nested signatures. Keep timestamps in their stated time zone or explicitly label a converted time.

| Evidence | Interpretation |
|---|---|
| `signingTime` | Declared signing time. It does not prove a trusted timestamp. |
| `hasTimestamp`, `signatureTimestamp.authority`, `signatureTimestamp.time` | Presence and available signature timestamp details. Inspection alone cannot confirm qualification or the authority's identity. |
| `hasQualifiedTimestamp` | Confirm a qualified signature timestamp only after successful full validation with this flag true. The flag is per signature. With multiple timestamps it does not identify which token qualified. |
| `dataTimestamp.time`, `authority`, `isQualified` | Separate evidence about signed data. Confirm its qualification only from its own validated flag. |

If validation was unavailable, a false qualification flag is inconclusive. Distinguish absent evidence from a present timestamp whose qualification was not confirmed. Preserve invalid or uncertain signature states even when a timestamp is confirmed. Mention skipped documents. Never infer QES from QTS.

## Request

For a new signature explicitly requested with a timestamp, follow [qes](../qes/SKILL.md) and request level `T`. Do not downgrade to `B` on failure. Confirm the saved output and check the new signature's timestamp evidence. Neither a requested level nor a successful job proves QTS.

There is no standalone timestamp or timestamp renewal tool in this MCP. For a timestamp-only request on an existing file, explain this limitation. Do not add a signature, replace the original or start another job automatically.

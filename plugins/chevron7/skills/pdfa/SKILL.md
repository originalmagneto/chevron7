---
name: pdfa
description: Check PDF/A compliance or make a verified PDF/A-2b copy. Prekonvertuj to do PDF/A, preveď do PDF/A, skontroluj PDF/A, je toto PDF vhodné na archiváciu, archívne PDF, prevod do PDFA, convert to PDF/A, check PDF/A compliance. Excludes guaranteed conversion and OCR.
---

# PDF/A in Chevron7

Follow [the shared document workflow](../dokument/SKILL.md) for selecting one file in the granted folder. Work locally. Never upload the PDF or supply credentials.

## Check only

Use `chevron7_pdfa_check` with the absolute PDF path. Report `pdfaCompliant` and exact `matches2b` separately, plus page count and relevant blockers. A PDF may conform to another profile. The `signed` flag establishes presence only. Use [qes](../qes/SKILL.md) for signature validation. Checking does not authorize creation of a copy.

## Create a copy

1. Confirm the requested target is supported. The converter produces PDF/A-2b. Do not silently substitute it for another profile or for zaručená konverzia.
2. On explicit conversion, use `chevron7_pdfa_convert` with `file` and a new sibling `output` ending in `-PDFA.pdf`. If a prior check shows rewriting is blocked, do not attempt a rewrite. A matching input may be copied unchanged. Preserve signatures, forms, attachments and encryption. Never flatten, rasterize or strip them as a workaround.
3. Require a successful response, `matches2b=true` and a published `output.path`. Report unchanged copies as such. The tool checks the output with veraPDF and compares page counts. Ask the user to review appearance in Chevron7 before signing. Compliance alone cannot establish visual identity.
4. On `REVIEW_REQUIRED`, validation failure, inaccessible input or output collision, preserve the original and report the reason. If delivery is uncertain, check the intended output before retrying. Do not replace an existing file.
5. For an explicitly requested combined workflow, pass only the successful `output.path` to [qes](../qes/SKILL.md) and use [qts](../qts/SKILL.md) if requested. Stop on failure. Never fall back to signing the original. Check the final signed PDF again if final PDF/A compliance matters.

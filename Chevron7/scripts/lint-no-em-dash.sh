#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
set -euo pipefail

# AGENTS.md hard rule: no em dash in any document or written text. Fails on
# the character (U+2014) in every tracked text file. Skipped on purpose: the
# upstream engine, the archived concept docs, licence texts and the vendored
# reference schemas, none of which we write. Code that must handle the
# character as data spells it "\u{2014}" in Swift, which this check does not see.

repo_root="$(git -C "$(dirname -- "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
cd "$repo_root"

em_dash="$(printf '\xe2\x80\x94')"

if hits="$(git grep -nI -F -e "$em_dash" -- . \
    ':!engine' ':!docs/archive' ':!Chevron7/docs/reference' \
    ':!LICENSE' ':!Chevron7/LICENSE' ':!NOTICE' ':!*.xsd')"; then
    printf '%s\n' "$hits"
    echo
    echo "error: em dash found. Write a hyphen (-), a colon (:) or parentheses instead." >&2
    echo "       If code must match the character as data, write \"\\u{2014}\" in the Swift source." >&2
    exit 1
fi
echo "ok: no em dash in written text"

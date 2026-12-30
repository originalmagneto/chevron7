#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-FileCopyrightText: Slovensko.Digital and contributors to autogram-extension
# SPDX-License-Identifier: EUPL-1.2
#
# Downloads the portal signer scripts scripts/portal-contract.mjs replays against
# ditec.js. They belong to the portal operators, so they are fetched on demand
# into Chevron7/.build/portal-fixtures and never committed.
#
# A checksum mismatch means the portal changed its signer since the contract
# scenarios were written: the file is kept (so the scenarios run against the
# live version), the drift is reported and the exit code is 1. Download
# failures exit 2. Ported from autogram-extension's fetch-portal-fixtures.sh.
set -u

cd "$(dirname "$0")/.."
MANIFEST="scripts/portal-checksums.txt"
FIXTURE_DIR=".build/portal-fixtures"
mkdir -p "$FIXTURE_DIR"
STATUS=0

# A fourth field `inline:<marker>` keeps only the page's inline script that
# contains the marker (scripts/portal-inline-script.py).
# `bundle:<marker>` follows the page's module script and keeps the one function
# that contains the marker (scripts/portal-bundle-function.mjs).
keep_inline_script() {
    local file="$1" extract="$2" tmp
    case "$extract" in
        inline:*)
            tmp=$(mktemp)
            if ! python3 -I scripts/portal-inline-script.py "$file" "${extract#inline:}" > "$tmp"; then
                rm -f "$tmp"
                echo "ERROR: no inline signer script in $file" >&2
                return 1
            fi
            mv "$tmp" "$file"
            ;;
        bundle:*)
            local origin src
            origin=$(printf '%s' "$url" | sed -E 's#^(https://[^/]+).*#\1#')
            src=$(sed -nE 's#.*<script type="module"[^>]* src="(/[^"]+)".*#\1#p' "$file" | head -1)
            tmp=$(mktemp)
            if [ -z "$src" ] || ! curl --fail --silent --show-error -o "$tmp" "$origin$src" \
                || ! node scripts/portal-bundle-function.mjs "$tmp" "${extract#bundle:}" > "$file"; then
                rm -f "$tmp"
                echo "ERROR: no signer hook in the bundle of $url" >&2
                return 1
            fi
            rm -f "$tmp"
            ;;
    esac
}

while read -r expected url fixture extract; do
    case "$expected" in ""|\#*) continue ;; esac
    [ "$fixture" = "-" ] && continue

    target="$FIXTURE_DIR/$fixture"
    if ! curl --fail --silent --show-error --location -o "$target" "$url"; then
        echo "ERROR: download failed: $url" >&2
        STATUS=2
        continue
    fi
    if ! keep_inline_script "$target" "${extract:-}"; then
        STATUS=2
        continue
    fi

    actual=$(shasum -a 256 "$target" | cut -d' ' -f1)
    if [ "$actual" != "$expected" ]; then
        echo "DRIFT: $fixture differs from the version the contract scenarios were written against"
        echo "  url      $url"
        echo "  expected $expected"
        echo "  actual   $actual"
        echo "  The file was kept. Review the portal's change, update portal-contract.mjs if needed,"
        echo "  then update $MANIFEST."
        [ "$STATUS" -eq 0 ] && STATUS=1
    else
        echo "ok: $fixture"
    fi
done < "$MANIFEST"

exit "$STATUS"

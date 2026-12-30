#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-FileCopyrightText: Slovensko.Digital and contributors to autogram-extension
# SPDX-License-Identifier: EUPL-1.2
#
# Reports when a state portal changes a signer script that ditec.js was written
# against, by comparing live downloads with scripts/portal-checksums.txt.
# Exit codes: 0 no drift, 1 drift, 2 a download failed.
# Ported from autogram-extension's check-portal-drift.sh.
set -u

cd "$(dirname "$0")/.."
MANIFEST="scripts/portal-checksums.txt"
STATUS=0

# A fourth field `inline:<marker>` hashes only the page's inline script that
# contains the marker (scripts/portal-inline-script.py).
# `bundle:<marker>` follows the page's module script and keeps the one function
# that contains the marker (scripts/portal-bundle-function.mjs).
keep_inline_script() {
    local file="$1" extract="$2" tmp
    case "$extract" in
        inline:*)
            tmp=$(mktemp)
            python3 -I scripts/portal-inline-script.py "$file" "${extract#inline:}" > "$tmp" || { rm -f "$tmp"; return 1; }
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

    # Download to a file first: hashing a piped curl would turn a failed
    # download into the hash of empty input and report it as drift.
    tmp=$(mktemp)
    if curl --fail --silent --show-error --location "$url" -o "$tmp" && keep_inline_script "$tmp" "${extract:-}"; then
        actual=$(shasum -a 256 "$tmp" | cut -d' ' -f1)
    else
        actual=""
    fi
    rm -f "$tmp"

    if [ -z "$actual" ]; then
        echo "ERROR: download failed: $url" >&2
        STATUS=2
        continue
    fi
    if [ "$actual" != "$expected" ]; then
        echo "DRIFT: $url"
        echo "  expected $expected"
        echo "  actual   $actual"
        if [ "$fixture" != "-" ]; then
            echo "  Run scripts/fetch-portal-fixtures.sh and node scripts/portal-contract.mjs, review the change, update the checksum."
        else
            echo "  Review the script's change against ditec.js, then update the checksum."
        fi
        [ "$STATUS" -eq 0 ] && STATUS=1
    else
        echo "ok: $url"
    fi
done < "$MANIFEST"

exit "$STATUS"

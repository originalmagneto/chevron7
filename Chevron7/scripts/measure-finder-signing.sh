#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
#
# Times how long the Finder Quick Action takes to put its confirmation in front of the
# person, against the earlier path that opened the PDFs in the main window.
#
#   scripts/measure-finder-signing.sh quick FILE.pdf...   # the panel, until the card is read
#   scripts/measure-finder-signing.sh open  FILE.pdf...   # open -b, until the window is asked for
#
# Use synthetic PDFs. "open" adds them to the app's recent documents like any Finder open.
# "quick" leaves the panel open; press Zrušiť afterwards, nothing is signed without you.
# Run each mode with the app quit (cold) and running (warm), and say which build you used.
set -euo pipefail

mode="${1:-}"; shift || true
[[ "$mode" == quick || "$mode" == open ]] && (( $# > 0 )) || {
    echo "usage: $0 quick|open FILE.pdf..." >&2; exit 2; }
app="${CHEVRON7_APP:-/Applications/Chevron7.app}"
bundle_id="${CHEVRON7_BUNDLE_ID:-app.slovensko.chevron7}"
files=()
for f in "$@"; do files+=("$(cd "$(dirname "$f")" && pwd)/$(basename "$f")"); done

now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
state=cold; pgrep -qf "$app/Contents/MacOS/" && state=warm

case "$mode" in
    quick) mark="Finder signing ready to confirm"; panel_mark="Finder signing panel shown" ;;
    open)  mark="Main window asked to open"; panel_mark="" ;;
esac

stream="$(mktemp -t chevron7-measure)"
trap 'kill "$streamer" 2>/dev/null || true; rm -f "$stream"' EXIT
log stream --style compact --level default \
    --predicate "subsystem == \"$bundle_id\" AND category == \"finder-signing\"" > "$stream" 2>/dev/null &
streamer=$!
sleep 1

start="$(now)"
if [[ "$mode" == quick ]]; then
    "$app/Contents/Helpers/chevron7" --session finder-measure sign-files --no-wait -- "${files[@]}" > /dev/null
else
    open -b "$bundle_id" "${files[@]}"
fi

panel=""
for _ in $(seq 1 1200); do
    [[ -n "$panel_mark" && -z "$panel" ]] && grep -q "$panel_mark" "$stream" && panel="$(now)"
    if grep -q "$mark" "$stream"; then
        done_at="$(now)"
        printf '%s, %s, %d PDF: %.2f s' "$mode" "$state" "${#files[@]}" "$(echo "$done_at - $start" | bc)"
        [[ -n "$panel" ]] && printf ' (panel visible after %.2f s)' "$(echo "$panel - $start" | bc)"
        printf ', build %s\n' "$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo unknown)"
        exit 0
    fi
    sleep 0.05
done
echo "No timing mark within 60 s. Is this a build with the Finder signing panel?" >&2
exit 1

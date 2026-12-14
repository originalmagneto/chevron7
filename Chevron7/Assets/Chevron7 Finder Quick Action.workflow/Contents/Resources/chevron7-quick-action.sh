#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
#
# Finder's "Podpísať v Chevron7": hands the selected PDFs, and the PDFs inside
# selected folders, to Chevron7 in one open event. One PDF opens for review, several
# open as one batch, both with the person's remembered signing choices, any card or
# phone, and the PIN or BOK asked for in the app. Nothing is signed here.
set -euo pipefail

BUNDLE_ID="${CHEVRON7_BUNDLE_ID:-app.slovensko.chevron7}"
OPEN="${CHEVRON7_OPEN:-/usr/bin/open}"

show_alert() {
  [[ -n "${CHEVRON7_QUICK_ACTION_ALERTS:-}" ]] && { printf '%s\n' "$1" >> "$CHEVRON7_QUICK_ACTION_ALERTS"; return 0; }
  /usr/bin/osascript - "$1" <<'OSA'
on run argv
  display alert "Chevron7" message (item 1 of argv) as warning
end run
OSA
}

collect_pdfs() {
  local item
  for item in "$@"; do
    if [[ -f "$item" ]]; then
      case "${item##*.}" in
        [pP][dD][fF]) printf '%s\0' "$item" ;;
      esac
    elif [[ -d "$item" ]]; then
      /usr/bin/find "$item" -type f -iname '*.pdf' -print0 | /usr/bin/sort -z
    fi
  done
}

declare -a pdfs=()
while IFS= read -r -d '' pdf; do
  pdfs+=("$pdf")
done < <(collect_pdfs "$@")

if [[ ${#pdfs[@]} -eq 0 ]]; then
  show_alert "Vo výbere sa nenašlo žiadne PDF."
  exit 0
fi

if ! "$OPEN" -b "$BUNDLE_ID" "${pdfs[@]}"; then
  show_alert "Chevron7 sa nepodarilo otvoriť. Skontrolujte, či je aplikácia nainštalovaná."
  exit 1
fi

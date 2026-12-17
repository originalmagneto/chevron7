#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
#
# Finder's "Podpísať v Chevron7": signs the selected PDFs, and the PDFs inside selected
# folders, through the Chevron7 CLI (`sign-files`) without opening the main window.
# Chevron7 shows a small panel over Finder naming the files, the format and the
# certificate; the person confirms there, types a card's PIN there or an eID's BOK in the
# eID client, and sees each file's state and the outputs next to the originals there.
# The script hands the request over and ends at once (`--no-wait`), so Finder never
# waits for the signing; Chevron7's panel reports everything after the hand-over.
# No PIN passes through this script and nothing is retried: an uncertain hand-over is
# reported, never repeated.
set -euo pipefail

BUNDLE_ID="${CHEVRON7_BUNDLE_ID:-app.slovensko.chevron7}"
OPEN="${CHEVRON7_OPEN:-/usr/bin/open}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MAXIMUM_FILES=100

show_alert() {
  [[ -n "${CHEVRON7_QUICK_ACTION_ALERTS:-}" ]] && { printf '%s\n' "$1" >> "$CHEVRON7_QUICK_ACTION_ALERTS"; return 0; }
  /usr/bin/osascript - "$1" <<'OSA'
on run argv
  display alert "Chevron7" message (item 1 of argv) as warning
end run
OSA
}

# The app writes its own location next to this script whenever it installs the Quick
# Action, so a copy outside /Applications is found without a Spotlight search.
resolve_cli() {
  local app
  if [[ -n "${CHEVRON7_CLI:-}" ]]; then
    printf '%s\n' "$CHEVRON7_CLI"
    return 0
  fi
  local -a apps=()
  if [[ -r "$SCRIPT_DIR/chevron7-app-path" ]]; then
    apps+=("$(< "$SCRIPT_DIR/chevron7-app-path")")
  fi
  apps+=("/Applications/Chevron7.app" "$HOME/Applications/Chevron7.app")
  while IFS= read -r app; do
    apps+=("$app")
  done < <(/usr/bin/mdfind "kMDItemCFBundleIdentifier == '$BUNDLE_ID'" 2>/dev/null || true)
  for app in "${apps[@]}"; do
    if [[ -n "$app" && -x "$app/Contents/Helpers/chevron7" ]]; then
      printf '%s\n' "$app/Contents/Helpers/chevron7"
      return 0
    fi
  done
  return 1
}

# Selected files go as they are, so Chevron7 can name the ones it does not sign; a
# folder contributes its PDFs.
collect_files() {
  local item
  for item in "$@"; do
    if [[ -f "$item" ]]; then
      printf '%s\0' "$item"
    elif [[ -d "$item" ]]; then
      /usr/bin/find "$item" -type f -iname '*.pdf' -print0 | /usr/bin/sort -z
    fi
  done
}

is_pdf() {
  case "${1##*.}" in
    [pP][dD][fF]) return 0 ;;
    *) return 1 ;;
  esac
}

# Before anything reached the app: its window gets the PDFs, as Open With does.
open_in_app() {
  if ! "$OPEN" -b "$BUNDLE_ID" "${pdfs[@]}"; then
    show_alert "Chevron7 sa nepodarilo otvoriť. Skontrolujte, či je aplikácia nainštalovaná."
    return 1
  fi
}

declare -a files=()
declare -a pdfs=()
while IFS= read -r -d '' file; do
  files+=("$file")
  if is_pdf "$file"; then pdfs+=("$file"); fi
done < <(collect_files "$@")

if [[ ${#pdfs[@]} -eq 0 ]]; then
  show_alert "Vo výbere sa nenašlo žiadne PDF."
  exit 0
fi

if [[ ${#files[@]} -gt $MAXIMUM_FILES ]]; then
  show_alert "Naraz sa dá podpísať najviac $MAXIMUM_FILES súborov. Vyberte menej súborov."
  exit 0
fi

if ! cli="$(resolve_cli)"; then
  # An installation without the CLI still signs, in its main window.
  open_in_app
  exit $?
fi

set +e
"$cli" --session finder sign-files --no-wait -- "${files[@]}" > /dev/null 2>&1
status=$?
set -e

case "$status" in
  # Handed over: Chevron7's panel takes it from here and reports every file.
  0) exit 0 ;;
  # Chevron7 could not be reached and nothing was sent for signing.
  3) open_in_app; exit $? ;;
  4) show_alert "Chevron7 práve podpisuje iný dokument. Skúste to znova po jeho dokončení." ;;
  7) show_alert "Niektorý zo súborov sa nedá otvoriť. Podpisujú sa iba súbory uložené na tomto Macu." ;;
  9) show_alert "Nie je isté, či Chevron7 požiadavku prijal. Skôr než to skúsite znova, pozrite sa, či je otvorené okno Chevron7 na podpis alebo či vedľa pôvodných súborov nie sú súbory …_podpisane." ;;
  *) show_alert "Podpisovanie sa nepodarilo začať. Otvorte dokumenty v Chevron7." ;;
esac
exit 0

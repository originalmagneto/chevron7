#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
# Refuses a release that is not signed by the expected Developer ID team or that
# lacks the verifier for signing on the owner's iPhone. Refuses one whose time stamp
# lists end within 60 days. Run it before publishing.
#
# Usage: check-release-team.sh TEAM_ID /path/to/Chevron7.app|Chevron7.dmg...
set -euo pipefail

team="${1:-}"
[[ "$team" =~ ^[A-Z0-9]{10}$ && $# -ge 2 ]] || { echo "Usage: $0 TEAM_ID /path/to/Chevron7.app|Chevron7.dmg..." >&2; exit 2; }
shift
end="$(sed -nE 's/^ *static let lists = .*\.\.<Date\(timeIntervalSince1970: ([0-9_]+)\)$/\1/p' \
    "$(dirname "$0")/../iOS/Signing/SectigoTimestamp.swift" | tr -d _)"
[[ "$end" =~ ^[0-9]+$ ]] && (( end - $(date +%s) >= 60 * 86400 )) \
    || { echo "The time stamp lists in SectigoTimestamp.swift end within 60 days or cannot be read. Renew them first." >&2; exit 1; }
requirement="=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\""

check() {
    codesign --verify --strict -R "$requirement" "$1" \
        || { echo "Not signed by the Developer ID team $team: $1 ($(codesign -dv "$1" 2>&1 | grep '^TeamIdentifier=' || echo unsigned))" >&2; exit 1; }
}

for target in "$@"; do
    case "$target" in
        *.app)
            [[ -x "$target/Contents/Helpers/chevron7-nearby-verifier" ]] \
                || { echo "Missing the iPhone signature verifier in $target. Build with CHEVRON7_NEARBY=1." >&2; exit 1; }
            check "$target"
            count=0
            while IFS= read -r -d '' file_path; do
                # Read the full universal binary description. An early grep exit can cause SIGPIPE under pipefail.
                file_type="$(/usr/bin/file -b "$file_path")"
                [[ "$file_type" == Mach-O* ]] || continue
                check "$file_path"
                count=$((count + 1))
            done < <(find "$target/Contents" -type f -print0)
            echo "✔ $target: team $team, $count binaries" ;;
        *.dmg)
            [[ -f "$target" ]] || { echo "DMG not found: $target" >&2; exit 1; }
            check "$target"
            echo "✔ $target: team $team" ;;
        *) echo "Unsupported target: $target" >&2; exit 2 ;;
    esac
done

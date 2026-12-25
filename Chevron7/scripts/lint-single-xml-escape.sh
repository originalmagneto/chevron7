#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
set -euo pipefail

# XML text is escaped in one place: XMLText.escape (Chevron7Kit/XML/XMLText.swift).
# Five hand-written copies used to disagree about quotes and apostrophes. Fails
# when Swift code under Sources/ writes an XML entity as a replacement value
# outside that file. Unescaping (`of: "&amp;", with: "&"`) is not matched.

repo_root="$(git -C "$(dirname -- "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
cd "$repo_root"

entity='&(amp|lt|gt|quot|apos);'
if hits="$(git grep -nE -e "with: \"${entity}\"" -e "\\+= \"${entity}\"" -- 'Chevron7/Sources/*.swift' \
    ':!Chevron7/Sources/Chevron7Kit/XML/XMLText.swift')"; then
    printf '%s\n' "$hits"
    echo
    echo "error: hand-written XML escape. Call XMLText.escape(_:) from Chevron7Kit/XML/XMLText.swift instead." >&2
    exit 1
fi
echo "ok: XML escaping lives only in XMLText"

#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
set -euo pipefail

# Bytes become hex in one place: `hexEncoded` (Chevron7Kit/Support/HexString.swift).
# Fifteen call sites used to spell `.map { String(format: "%02x", $0) }.joined()`
# by hand, each wrapped in its own sha256Hex or hex helper. Fails when Swift
# under Sources/ builds hex with a `%02x` format outside that file.
#
# One exception: Chevron7Integration. It depends only on Chevron7WebBridge (the
# CLI stays free of Chevron7Kit), so it cannot call `hexEncoded`.

repo_root="$(git -C "$(dirname -- "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
cd "$repo_root"

if hits="$(git grep -nIiE -e '"%0?2x"' -- 'Chevron7/Sources/*.swift' \
    ':!Chevron7/Sources/Chevron7Kit/Support/HexString.swift' \
    ':!Chevron7/Sources/Chevron7Integration/*')"; then
    printf '%s\n' "$hits"
    echo
    echo "error: hand-written hex encoding. Call .hexEncoded() (Chevron7Kit/Support/HexString.swift) on the Data, array or SHA256 digest instead." >&2
    exit 1
fi
echo "ok: hex encoding lives only in HexString"

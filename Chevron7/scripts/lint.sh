#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
set -euo pipefail

# Runs every Chevron7/scripts/lint-*.sh. These are the repo's deterministic
# rule checks (no Swift toolchain needed). A new rule is a new lint-*.sh file;
# CI and local runs use this same entry point.

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
failed=0
for lint in "${script_dir}"/lint-*.sh; do
    echo "▸ ${lint##*/}"
    "$lint" || failed=1
done
exit "$failed"

#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
#
# Prints the one inline <script> of an HTML page that contains MARKER.
# Some portals ship their signer inline (www.esluzbykosice.sk), and the page
# around it changes on every request, so the checksum and the contract fixture
# cover only that script. Usage: portal-inline-script.py PAGE.html MARKER
import re
import sys

page, marker = sys.argv[1], sys.argv[2]
with open(page, encoding="utf-8", errors="strict") as handle:
    html = handle.read()
scripts = [body for attrs, body in re.findall(r"<script([^>]*)>(.*?)</script>", html, re.S | re.I)
           if "src=" not in attrs.lower() and marker in body]
if len(scripts) != 1:
    sys.exit(f"expected one inline script with {marker!r}, found {len(scripts)}")
sys.stdout.write(scripts[0])

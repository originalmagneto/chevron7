#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
# Packs the release build of Chevron7.app into a DMG and writes SHA256SUMS.txt
# next to it. dmgbuild (pinned, in a throwaway venv) lays out the Finder window
# with the picture from Assets/DMG, so no Finder scripting runs on the runner. A Developer ID build registers its Safari bridge agent itself
# (WebBridgeAgentService); a shell script in the DMG could not be notarized. Run build-engine.sh and
# CHEVRON7_VERSION=VERSION ../build_app.sh --release package first.
# `package` keeps the Safari extension; a plain --release build strips it.
#
# Usage: package-release.sh VERSION [OUTPUT_DIR]

set -euo pipefail

version="${1:?Usage: $0 VERSION [OUTPUT_DIR]}"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
package_root="$(cd -- "${script_dir}/.." && pwd)"
output_dir="$(mkdir -p "${2:-${package_root}/.build/release-dist}" && cd -- "${2:-${package_root}/.build/release-dist}" && pwd)"

cd "$package_root"
app="$(swift build -c release --show-bin-path)/Chevron7.app"
[[ -d "$app" ]] || { echo "Missing $app: run build_app.sh --release package first" >&2; exit 1; }
bundled="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$bundled" == "$version" ]] || { echo "App says $bundled, expected $version" >&2; exit 1; }
[[ -f "$app/Contents/app/autogram.jar" ]] || { echo "The app has no signing engine" >&2; exit 1; }
appex="$app/Contents/PlugIns/Chevron7WebExtension.appex"
[[ -d "$appex" ]] || { echo "Missing Safari extension in $app. Build with: ./build_app.sh --release package" >&2; exit 1; }
codesign --verify --strict "$appex"
extension_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$appex/Contents/Info.plist")"
[[ "$extension_id" == "app.slovensko.chevron7.WebExtension" ]] || { echo "Unexpected extension id: $extension_id" >&2; exit 1; }
codesign -d --entitlements - "$appex" 2>/dev/null | grep -q 'app.slovensko.chevron7.webbridge' \
    || { echo "Safari extension is missing the mach-lookup entitlement" >&2; exit 1; }

quicklook_appex="$app/Contents/PlugIns/Chevron7QuickLook.appex"
[[ -d "$quicklook_appex" ]] || { echo "Missing Quick Look preview in $app. Build with: ./build_app.sh --release package" >&2; exit 1; }
codesign --verify --strict "$quicklook_appex"
quicklook_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$quicklook_appex/Contents/Info.plist")"
[[ "$quicklook_id" == "app.slovensko.chevron7.QuickLook" ]] || { echo "Unexpected Quick Look id: $quicklook_id" >&2; exit 1; }
codesign -d --entitlements - "$quicklook_appex" 2>/dev/null | grep -q 'com.apple.security.app-sandbox' \
    || { echo "Quick Look preview is not sandboxed" >&2; exit 1; }

# The Chromium host must keep the identifier the agent and the app admit it by,
# and the extension must carry the key that fixes the ID its manifest names.
browser_host="$app/Contents/Helpers/chevron7-browser-host"
[[ -x "$browser_host" ]] || { echo "Missing Chromium host in $app" >&2; exit 1; }
codesign --verify --strict "$browser_host"
host_id="$(codesign -dv "$browser_host" 2>&1 | sed -n 's/^Identifier=//p')"
[[ "$host_id" == "chevron7-browser-host" ]] || { echo "Unexpected Chromium host identifier: $host_id" >&2; exit 1; }
chrome_extension="$app/Contents/Resources/ChromeExtension"
[[ -f "$chrome_extension/manifest.json" ]] || { echo "Missing Chrome extension in $app" >&2; exit 1; }
expected_extension_id="$(sed -n 's/.*chromiumExtensionIDs = \["\([a-p]\{32\}\)".*/\1/p' Sources/Chevron7Identity/ProductIdentity.swift)"
[[ -n "$expected_extension_id" ]] || { echo "No Chrome extension ID in ProductIdentity.swift" >&2; exit 1; }
/usr/bin/python3 -I - "$chrome_extension/manifest.json" "$version" "$expected_extension_id" <<'CHROMECHECK' || exit 1
import base64, hashlib, json, sys
manifest = json.load(open(sys.argv[1]))
digest = hashlib.sha256(base64.b64decode(manifest.get("key", ""))).hexdigest()[:32]
extension_id = "".join(chr(ord("a") + int(c, 16)) for c in digest)
problems = []
if extension_id != sys.argv[3]:
    problems.append(f"extension ID {extension_id}")
if manifest.get("version") != sys.argv[2]:
    problems.append(f"version {manifest.get('version')}")
if any("127.0.0.1" in m for s in manifest.get("content_scripts", []) for m in s.get("matches", [])):
    problems.append("developer origin")
if problems:
    sys.exit("Chrome extension: " + ", ".join(problems))
CHROMECHECK

staging="$(mktemp -d "${TMPDIR:-/tmp}/chevron7-dmg.XXXXXX")"
# Launch Services records every copy it sees, the staged one and the mounted DMG
# included; left registered, each shows up in Finder's "Open With" after it is gone.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Unregistering is best effort. A Launch Services error must not skip cleanup.
trap '"$lsregister" -u "$staging/Chevron7.app" >/dev/null 2>&1 || true; "$lsregister" -u "$app" >/dev/null 2>&1 || true; rm -rf "$staging"' EXIT
ditto "$app" "$staging/Chevron7.app"
staged="$staging/Chevron7.app/Contents/PlugIns/Chevron7WebExtension.appex"
[[ -d "$staged" ]] || { echo "Staged app has no Safari extension" >&2; exit 1; }
[[ -d "$staging/Chevron7.app/Contents/PlugIns/Chevron7QuickLook.appex" ]] || { echo "Staged app has no Quick Look preview" >&2; exit 1; }
[[ -f "$staging/Chevron7.app/Contents/Library/LaunchAgents/app.slovensko.chevron7.webbridge.plist" ]] \
    || { echo "Staged app has no bundled web bridge agent plist" >&2; exit 1; }
codesign --verify --strict "$staged"

python3 -m venv "$staging/venv"
"$staging/venv/bin/pip" install --quiet --disable-pip-version-check dmgbuild==1.6.7

dmg="$output_dir/Chevron7-v$version.dmg"
rm -f "$dmg"
# hdiutil sometimes reports "Resource busy" on hosted runners; a retry clears it.
for attempt in 1 2 3; do
    "$staging/venv/bin/dmgbuild" -s "$package_root/Assets/DMG/dmgbuild-settings.py" \
        -D app="$staging/Chevron7.app" -D assets="$package_root/Assets/DMG" \
        "Chevron7 $version" "$dmg" 2> >(grep -v 'is deprecated' >&2) && break
    [[ $attempt == 3 ]] && exit 1
    rm -f "$dmg"
    sleep 5
done

# dmgbuild copies the app with ditto but ignores its exit status, so check the copy.
mount_point="$staging/mount"
mkdir "$mount_point"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount_point" "$dmg"
check_status=0
codesign --verify --strict "$mount_point/Chevron7.app" || check_status=1
[[ -f "$mount_point/.background.tiff" && -L "$mount_point/Applications" ]] \
    || { echo "The DMG has no background picture or Applications link" >&2; check_status=1; }
"$lsregister" -u "$mount_point/Chevron7.app" >/dev/null 2>&1 || true
hdiutil detach -quiet "$mount_point" || hdiutil detach -quiet -force "$mount_point"
[[ $check_status == 0 ]] || exit 1

(cd "$output_dir" && shasum -a 256 "Chevron7-v$version.dmg" > SHA256SUMS.txt)
echo "✔ $dmg ($(du -h "$dmg" | cut -f1))"
cat "$output_dir/SHA256SUMS.txt"

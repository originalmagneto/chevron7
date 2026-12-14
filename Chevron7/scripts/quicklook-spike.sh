#!/bin/bash
# SPDX-FileCopyrightText: 2026 Marián Čuprík
# SPDX-License-Identifier: EUPL-1.2
#
# Quick Look spike: does a SwiftPM-built, hand-assembled preview extension load for .asice?
#
# The extension sits in a throwaway host app with its own bundle identifier, so the installed
# Chevron7 and its Safari extension are never touched or re-registered. The script builds,
# assembles, signs ad hoc, registers, renders the given container with `qlmanage -p -o` (no
# window), and then unregisters and deletes everything, also when a step fails.
#
# Usage: scripts/quicklook-spike.sh <container.asice> [output-dir]
#   CHEVRON7_QL_KEEP=1 keeps the host app registered for a manual look with the space bar;
#   run the script again without it to clean up. CHEVRON7_QL_RENDER=0 skips qlmanage.
#   CHEVRON7_QL_IDENTITY names the signing identity (default: ad hoc).

set -euo pipefail
cd "$(dirname "$0")/.."

CONTAINER="${1:?Usage: $0 <container.asice> [output-dir]}"
OUT="${2:-$(mktemp -d -t chevron7-ql-spike)}"
HOST="$OUT/Chevron7QLSpike.app"
APPEX="$HOST/Contents/PlugIns/Chevron7QuickLook.appex"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

cleanup() {
    [[ "${CHEVRON7_QL_KEEP:-0}" == 1 ]] && { echo "▸ Ponechané: $HOST"; return; }
    pluginkit -r "$APPEX" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$HOST" >/dev/null 2>&1 || true
    rm -rf "$HOST"
    qlmanage -r >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "▸ Build"
swift build --product Chevron7QuickLook >/dev/null
BIN="$(swift build --show-bin-path)/Chevron7QuickLook"

echo "▸ Assembly: $HOST"
rm -rf "$HOST"
mkdir -p "$HOST/Contents/MacOS" "$APPEX/Contents/MacOS"
printf '#!/bin/sh\nexit 0\n' > "$HOST/Contents/MacOS/Chevron7QLSpike"
chmod +x "$HOST/Contents/MacOS/Chevron7QLSpike"
cat > "$HOST/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.slovensko.chevron7.qlspike</string>
    <key>CFBundleName</key><string>Chevron7QLSpike</string>
    <key>CFBundleDisplayName</key><string>Chevron7QLSpike</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleDevelopmentRegion</key><string>sk</string>
    <key>CFBundleExecutable</key><string>Chevron7QLSpike</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSUIElement</key><true/>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>org.autogram.asice</string>
            <key>UTTypeDescription</key><string>ASiC-E signed container</string>
            <key>UTTypeConformsTo</key><array><string>public.zip-archive</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>asice</string><string>sce</string></array>
                <key>public.mime-type</key><string>application/vnd.etsi.asic-e+zip</string>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST
cp "$BIN" "$APPEX/Contents/MacOS/Chevron7QuickLook"
cat > "$APPEX/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.slovensko.chevron7.qlspike.Preview</string>
    <key>CFBundleName</key><string>Chevron7 Quick Look</string>
    <key>CFBundleDisplayName</key><string>Chevron7 Quick Look</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleDevelopmentRegion</key><string>sk</string>
    <key>CFBundleExecutable</key><string>Chevron7QuickLook</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleShortVersionString</key><string>0.0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key><string>com.apple.quicklook.preview</string>
        <key>NSExtensionPrincipalClass</key><string>Chevron7QuickLookPreview</string>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLIsDataBasedPreview</key><true/>
            <key>QLSupportedContentTypes</key>
            <array>
                <!-- The type of an .asice file is whichever installed app declared it first:
                     Podpisuj exports its own, Chevron7 and Autogram import org.autogram.asice. -->
                <string>org.autogram.asice</string>
                <string>com.archimetes.podpisuj.desktopapp.podpisuj.asice</string>
            </array>
            <key>QLSupportsSearchableItems</key><false/>
        </dict>
    </dict>
</dict>
</plist>
PLIST
plutil -lint "$HOST/Contents/Info.plist" "$APPEX/Contents/Info.plist" >/dev/null

# An ad hoc signature (no Team ID) registers but makes Quick Look abort while it connects
# (EXConcreteExtension, "key cannot be nil", macOS 27.3). CHEVRON7_QL_IDENTITY names a
# development identity, e.g. "Apple Development: …".
IDENTITY="${CHEVRON7_QL_IDENTITY:--}"
echo "▸ Signing with ${IDENTITY} (sandboxed extension)"
codesign --force --sign "$IDENTITY" --entitlements Config/Chevron7QuickLook.entitlements "$APPEX"
codesign --force --sign "$IDENTITY" "$HOST"
codesign --verify --deep --strict "$HOST"

echo "▸ Registration"
"$LSREGISTER" -f "$HOST"
pluginkit -a "$APPEX"
for _ in 1 2 3 4 5; do
    pluginkit -m -p com.apple.quicklook.preview -i app.slovensko.chevron7.qlspike.Preview | grep -q qlspike && break
    sleep 1
done
pluginkit -m -v -p com.apple.quicklook.preview -i app.slovensko.chevron7.qlspike.Preview || true
qlmanage -r >/dev/null 2>&1 || true

if [[ "${CHEVRON7_QL_RENDER:-1}" == 0 ]]; then
    echo "▸ Registered; press the space bar on the container in Finder."
    exit 0
fi

# qlmanage aborts while connecting to any preview extension on macOS 27.3, also to an
# Xcode-built one; Finder shows the same extension. Prefer CHEVRON7_QL_RENDER=0 with
# CHEVRON7_QL_KEEP=1 and the space bar in Finder.
echo "▸ Type of the container: $(mdls -raw -name kMDItemContentType "$CONTAINER" 2>/dev/null || echo '?')"
echo "▸ Rendering with qlmanage -p -o $OUT"
qlmanage -p -o "$OUT" "$CONTAINER" 2>&1 | tail -5
ls -la "$OUT"

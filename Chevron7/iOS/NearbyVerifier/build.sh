#!/bin/bash
# Opt-in macOS companion. Only --portal-prepare uses the network. Use the same pinned PDF parser as the iPhone.
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[[ $# == 1 && -n "$1" && ! -d "$1" ]] || { echo "Usage: $0 OUTPUT_EXECUTABLE" >&2; exit 2; }
output="$1"
here="$(cd "$(dirname "$0")" && pwd)"
ios="$(cd "$here/.." && pwd)"
probe="$ios/../Experiments/PCAProbe/Crypto"
cache="$ios/PDF/.build"
out="$ios/.build/NearbyVerifier"
mkdir -p "$out" "$(dirname "$output")"
unpack() {
    local package=$1 digest=$2
    local asset="$cache/$package.tar.gz"
    [[ -f "$asset" ]] || { echo "Missing cached $package. Run the iOS PDF preparation first." >&2; exit 1; }
    echo "$digest  $asset" | shasum -a 256 -c - >/dev/null
    if [[ ! -f "$out/$package/.verified-$digest" ]]; then
        tar -C "$out" -xf "$asset"
        touch "$out/$package/.verified-$digest"
    fi
}
unpack qpdf-12.4.3 c65364f01a47bdbbe3347288fcb47974138192b780827ef815fc677429733563
unpack libjpeg-turbo-3.1.3 075920b826834ac4ddf97661cc73491047855859affd671d52079c6867c1c6c0
qpdf="$out/qpdf-12.4.3"
jpeg="$out/libjpeg-turbo-3.1.3"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
export PKG_CONFIG_LIBDIR=/dev/null PKG_CONFIG_PATH=
args=(-G "Unix Makefiles" -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_OSX_ARCHITECTURES=arm64
      -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_OSX_SYSROOT="$sdk")
jobs="${JOBS:-6}"
cmake -S "$jpeg" -B "$out/jpeg" "${args[@]}" -DENABLE_SHARED=OFF -DWITH_TURBOJPEG=OFF -DWITH_SIMD=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF
cmake --build "$out/jpeg" --target jpeg-static -j "$jobs"
cmake -S "$qpdf" -B "$out/qpdf" "${args[@]}" -DCMAKE_MACOSX_BUNDLE=OFF -DBUILD_SHARED_LIBS=OFF -DUSE_IMPLICIT_CRYPTO=OFF \
    -DREQUIRE_CRYPTO_NATIVE=ON -DZLIB_H_PATH="$sdk/usr/include" -DZLIB_LIB_PATH="$sdk/usr/lib/libz.tbd" \
    -DLIBJPEG_H_PATH="$jpeg/src" -DLIBJPEG_LIB_PATH="$out/jpeg/libjpeg.a" \
    -DCMAKE_CXX_FLAGS="-I\"$out/jpeg\""
cmake --build "$out/qpdf" --target libqpdf -j "$jobs"
xcrun --sdk macosx clang++ -isysroot "$sdk" -target arm64-apple-macosx14.0 -std=c++20 -Os -Wall -Wextra \
    -I"$qpdf/include" -c "$ios/PDF/ChevronPDF.cpp" -o "$out/ChevronPDF.o"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx14.0 -O -parse-as-library \
    -D LOCAL_SIGNING -D PROBE_TIMESTAMP -D DESK_VERIFIER -Xcc "-I$sdk/usr/include/libxml2" -import-objc-header "$ios/PDF/ChevronPDF.h" \
    "$ios/PDF/LocalPDF.swift" "$ios/Signing/"{LocalTimestampTrust,SectigoTimestamp,TimestampService,PDFReview,SignatureInspection,SignedXML,SignedContainer,ContainerSignature,FormContainer,FormRequest,FormSchema,FormSources}.swift \
    "$ios/Core/"{ZipArchive,DocumentInput,PortalDocument}.swift "$ios/Interface/ContainedPreview.swift" \
    "$probe/"{PCAVerifier,PeerQualifiedCertificate,PeerCMS,PeerTimestamp}.swift \
    "$here/"{NearbyVerification,VerifierMain}.swift "$out/ChevronPDF.o" \
    "$out/qpdf/libqpdf/libqpdf.a" "$out/jpeg/libjpeg.a" -lz -lxml2 -lc++ -o "$output"
if otool -L "$output" | tail -n +2 | grep -Ev '^[[:space:]]+(/System/Library/|/usr/lib/|@rpath/libswift)' ; then
    echo "Unexpected verifier runtime dependency" >&2
    exit 1
fi

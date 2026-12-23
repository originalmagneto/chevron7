#!/bin/bash
# Prepare the native PDF reader for a device, an arm64 simulator or host-only tests.
# `sources` only downloads and checks the parser sources, for NearbyVerifier/build.sh.
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
platform=${1:-iphoneos}
case "$platform" in
    iphoneos) target=arm64-apple-ios17.0 ;;
    iphonesimulator) target=arm64-apple-ios17.0-simulator ;;
    macosx) target=arm64-apple-macosx14.0 ;;
    sources) target= ;;
    *) echo "Use iphoneos, iphonesimulator, macosx or sources" >&2; exit 2 ;;
esac
mkdir -p ".build/$platform"
out="$(pwd)/.build/$platform"
[[ "$platform" == sources ]] || sdk="$(xcrun --sdk "$platform" --show-sdk-path)"
if [[ "$platform" == macosx ]]; then
    # The tests link the host's Homebrew libqpdf directly.
    include="$(brew --prefix qpdf)/include"
    archives=()
else
    dependency() {
        local name="$1" url="$2" sha="$3" dest
        dest="$(pwd)/.build/$name"
        if [[ ! -f "$dest.tar.gz" ]]; then
            curl -fsSL --proto '=https' --proto-redir '=https' "$url" -o "$dest.tar.gz.tmp"
            echo "$sha  $dest.tar.gz.tmp" | shasum -a 256 -c -
            mv "$dest.tar.gz.tmp" "$dest.tar.gz"
        fi
        echo "$sha  $dest.tar.gz" | shasum -a 256 -c -
        if [[ ! -d "$dest" ]]; then
            tar -C .build -xf "$dest.tar.gz"
        fi
    }
    dependency qpdf-12.4.3 https://github.com/qpdf/qpdf/releases/download/v12.4.3/qpdf-12.4.3.tar.gz \
        c65364f01a47bdbbe3347288fcb47974138192b780827ef815fc677429733563
    dependency libjpeg-turbo-3.1.3 https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.3/libjpeg-turbo-3.1.3.tar.gz \
        075920b826834ac4ddf97661cc73491047855859affd671d52079c6867c1c6c0
    [[ "$platform" != sources ]] || exit 0
    jpeg="$(pwd)/.build/libjpeg-turbo-3.1.3"
    qpdf="$(pwd)/.build/qpdf-12.4.3"
    include="$qpdf/include"
    # No host packages or host headers may leak into the iOS build.
    export PKG_CONFIG_LIBDIR=/dev/null PKG_CONFIG_PATH=
    args=(-G "Unix Makefiles" -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64
          -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_OSX_SYSROOT="$sdk")
    jobs="${JOBS:-6}"
    cmake -S "$jpeg" -B "$out/jpeg" "${args[@]}" -DENABLE_SHARED=OFF -DWITH_TURBOJPEG=OFF -DWITH_SIMD=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF
    cmake --build "$out/jpeg" --target jpeg-static -j "$jobs"
    cmake -S "$qpdf" -B "$out/qpdf" "${args[@]}" -DCMAKE_MACOSX_BUNDLE=OFF -DBUILD_SHARED_LIBS=OFF -DUSE_IMPLICIT_CRYPTO=OFF \
        -DREQUIRE_CRYPTO_NATIVE=ON -DZLIB_H_PATH="$sdk/usr/include" -DZLIB_LIB_PATH="$sdk/usr/lib/libz.tbd" \
        -DLIBJPEG_H_PATH="$jpeg/src" -DLIBJPEG_LIB_PATH="$out/jpeg/libjpeg.a" \
        -DCMAKE_CXX_FLAGS="-I\"$out/jpeg\""
    cmake --build "$out/qpdf" --target libqpdf -j "$jobs"
    archives=("$out/qpdf/libqpdf/libqpdf.a" "$out/jpeg/libjpeg.a")
fi
xcrun --sdk "$platform" clang++ -isysroot "$sdk" -target "$target" -std=c++20 -Os -Wall -Wextra \
    -I"$include" -c ChevronPDF.cpp -o "$out/ChevronPDF.o"
xcrun libtool -static -o "$out/libChevronPDF.a" "$out/ChevronPDF.o" ${archives[@]+"${archives[@]}"}

#!/usr/bin/env bash
set -euo pipefail

# Build pinned TagLib 2.3.2 (MPL-1.1 / LGPL-2.1) with utfcpp 4.0.6 and
# uchardet 0.0.8 (MPL-1.1) static XCFrameworks for:
#   - ios-arm64 (iPhoneOS device)
#   - ios-arm64_x86_64-simulator (universal iOS Simulator)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RAW_WORK_DIR="${1:-${RUNNER_TEMP:-/tmp}/fidelune-metadata-build}"
mkdir -p "$RAW_WORK_DIR" "$PROJECT_DIR/ios/Frameworks"
WORK_DIR="$(cd "$RAW_WORK_DIR" && pwd)"

OUT_TAGLIB="$PROJECT_DIR/ios/Frameworks/TagLib.xcframework"
OUT_UCHARDET="$PROJECT_DIR/ios/Frameworks/Uchardet.xcframework"

TAGLIB_VERSION="2.3.2"
TAGLIB_TARBALL="taglib-${TAGLIB_VERSION}.tar.gz"
TAGLIB_URL="https://github.com/taglib/taglib/releases/download/v${TAGLIB_VERSION}/${TAGLIB_TARBALL}"
TAGLIB_FALLBACK_URL="https://taglib.org/releases/${TAGLIB_TARBALL}"
TAGLIB_SHA256="3ca2d8afaa7f1cf7f6ed10e511ebc368bfacd6dcaa3dbfa690b89e502e8963dc"

UTFCPP_VERSION="4.0.6"
UTFCPP_TARBALL="utfcpp-${UTFCPP_VERSION}.tar.gz"
UTFCPP_URL="https://github.com/nemtrif/utfcpp/archive/refs/tags/v${UTFCPP_VERSION}.tar.gz"
UTFCPP_SHA256="6920a6a5d6a04b9a89b2a89af7132f8acefd46e0c2a7b190350539e9213816c0"

UCHARDET_VERSION="0.0.8"
UCHARDET_TARBALL="uchardet-${UCHARDET_VERSION}.tar.xz"
UCHARDET_URL="https://www.freedesktop.org/software/uchardet/releases/${UCHARDET_TARBALL}"
UCHARDET_SHA256="e97a60cfc00a1c147a674b097bb1422abd9fa78a2d9ce3f3fdcc2e78a34ac5f0"

download_and_verify() {
    local primary_url="$1"
    local fallback_url="$2"
    local dest="$3"
    local expected_sha="$4"

    if [ ! -f "$dest" ]; then
        echo "Downloading $primary_url ..."
        if ! curl -fsSL --retry 3 --retry-delay 2 "$primary_url" -o "$dest"; then
            if [ -n "$fallback_url" ]; then
                echo "Primary download failed; trying fallback $fallback_url ..."
                curl -fsSL --retry 3 --retry-delay 2 "$fallback_url" -o "$dest"
            else
                exit 1
            fi
        fi
    fi

    local actual_sha
    actual_sha="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [ "$actual_sha" != "$expected_sha" ]; then
        echo "ERROR: SHA-256 mismatch for $(basename "$dest"): expected $expected_sha, got $actual_sha" >&2
        rm -f "$dest"
        exit 1
    fi
    echo "Verified $(basename "$dest") SHA-256: $actual_sha"
}

download_and_verify "$TAGLIB_URL" "$TAGLIB_FALLBACK_URL" "$WORK_DIR/$TAGLIB_TARBALL" "$TAGLIB_SHA256"
download_and_verify "$UTFCPP_URL" "" "$WORK_DIR/$UTFCPP_TARBALL" "$UTFCPP_SHA256"
download_and_verify "$UCHARDET_URL" "" "$WORK_DIR/$UCHARDET_TARBALL" "$UCHARDET_SHA256"

TAGLIB_SRC="$WORK_DIR/taglib-${TAGLIB_VERSION}"
UTFCPP_SRC="$WORK_DIR/utfcpp-${UTFCPP_VERSION}"
UCHARDET_SRC="$WORK_DIR/uchardet-${UCHARDET_VERSION}"

rm -rf "$TAGLIB_SRC" "$UTFCPP_SRC" "$UCHARDET_SRC"
tar -xf "$WORK_DIR/$TAGLIB_TARBALL" -C "$WORK_DIR"
tar -xf "$WORK_DIR/$UTFCPP_TARBALL" -C "$WORK_DIR"
tar -xf "$WORK_DIR/$UCHARDET_TARBALL" -C "$WORK_DIR"

# Also populate TagLib's 3rdparty/utfcpp fallback directory in addition to utf8cpp_INCLUDE_DIR.
mkdir -p "$TAGLIB_SRC/3rdparty"
rm -rf "$TAGLIB_SRC/3rdparty/utfcpp"
cp -R "$UTFCPP_SRC" "$TAGLIB_SRC/3rdparty/utfcpp"

JOBS="$(sysctl -n hw.ncpu)"

build_taglib_slice() {
    local slice_name="$1"
    local sdk_name="$2"
    local arch="$3"
    local min_ver_flag="$4"
    local sdk_path
    sdk_path="$(xcrun --sdk "$sdk_name" --show-sdk-path)"
    local build_dir="$WORK_DIR/taglib-build-${slice_name}"
    local stage_dir="$WORK_DIR/taglib-stage-${slice_name}"
    rm -rf "$build_dir" "$stage_dir"

    cmake -S "$TAGLIB_SRC" -B "$build_dir" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_SYSROOT="$sdk_path" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
        -DCMAKE_CXX_STANDARD=17 \
        -DCMAKE_CXX_STANDARD_REQUIRED=ON \
        -DCMAKE_C_FLAGS="${min_ver_flag} -O2 -fPIC" \
        -DCMAKE_CXX_FLAGS="${min_ver_flag} -O2 -fPIC" \
        -DCMAKE_INSTALL_PREFIX="$stage_dir" \
        -DBUILD_SHARED_LIBS=OFF \
        -DWITH_ZLIB=ON \
        -DZLIB_INCLUDE_DIR="$sdk_path/usr/include" \
        -DZLIB_LIBRARY="$sdk_path/usr/lib/libz.tbd" \
        -DBUILD_BINDINGS=OFF \
        -DBUILD_TESTING=OFF \
        -DBUILD_EXAMPLES=OFF \
        -Dutf8cpp_INCLUDE_DIR="$UTFCPP_SRC/source"

    cmake --build "$build_dir" --target tag --parallel "$JOBS"
    cmake --install "$build_dir"
    test -f "$stage_dir/lib/libtag.a"
    test -f "$stage_dir/include/taglib/fileref.h"
}

build_taglib_slice "ios-arm64" "iphoneos" "arm64" "-miphoneos-version-min=15.0"
build_taglib_slice "ios-sim-arm64" "iphonesimulator" "arm64" "-mios-simulator-version-min=15.0"
build_taglib_slice "ios-sim-x86_64" "iphonesimulator" "x86_64" "-mios-simulator-version-min=15.0"

TAGLIB_SIM_UNIVERSAL="$WORK_DIR/taglib-stage-ios-sim-universal"
rm -rf "$TAGLIB_SIM_UNIVERSAL"
mkdir -p "$TAGLIB_SIM_UNIVERSAL/lib"
cp -R "$WORK_DIR/taglib-stage-ios-sim-arm64/include" "$TAGLIB_SIM_UNIVERSAL/include"
lipo -create \
    "$WORK_DIR/taglib-stage-ios-sim-arm64/lib/libtag.a" \
    "$WORK_DIR/taglib-stage-ios-sim-x86_64/lib/libtag.a" \
    -output "$TAGLIB_SIM_UNIVERSAL/lib/libtag.a"

rm -rf "$OUT_TAGLIB"
xcodebuild -create-xcframework \
    -library "$WORK_DIR/taglib-stage-ios-arm64/lib/libtag.a" \
    -headers "$WORK_DIR/taglib-stage-ios-arm64/include" \
    -library "$TAGLIB_SIM_UNIVERSAL/lib/libtag.a" \
    -headers "$TAGLIB_SIM_UNIVERSAL/include" \
    -output "$OUT_TAGLIB"

cp "$TAGLIB_SRC/COPYING.MPL" "$OUT_TAGLIB/LICENSE.MPL-1.1"
if [ -f "$TAGLIB_SRC/COPYING.LGPL" ]; then
    cp "$TAGLIB_SRC/COPYING.LGPL" "$OUT_TAGLIB/LICENSE.LGPL-2.1"
fi

echo "Built $OUT_TAGLIB successfully."
lipo -info "$OUT_TAGLIB/ios-arm64/libtag.a"
lipo -info "$OUT_TAGLIB/ios-arm64_x86_64-simulator/libtag.a"

build_uchardet_slice() {
    local slice_name="$1"
    local sdk_name="$2"
    local arch="$3"
    local min_ver_flag="$4"
    local sdk_path
    sdk_path="$(xcrun --sdk "$sdk_name" --show-sdk-path)"
    local build_dir="$WORK_DIR/uchardet-build-${slice_name}"
    local stage_dir="$WORK_DIR/uchardet-stage-${slice_name}"
    rm -rf "$build_dir" "$stage_dir"

    cmake -S "$UCHARDET_SRC" -B "$build_dir" \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_SYSROOT="$sdk_path" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
        -DCMAKE_C_FLAGS="${min_ver_flag} -O2 -fPIC" \
        -DCMAKE_CXX_FLAGS="${min_ver_flag} -O2 -fPIC" \
        -DCMAKE_INSTALL_PREFIX="$stage_dir" \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_STATIC=ON \
        -DBUILD_BINARY=OFF \
        -DCHECK_SSE2=OFF

    cmake --build "$build_dir" --parallel "$JOBS"
    cmake --install "$build_dir"

    if [ ! -f "$stage_dir/lib/libuchardet.a" ]; then
        local found_lib
        found_lib="$(find "$build_dir" -name 'libuchardet.a' | head -n 1)"
        test -n "$found_lib"
        mkdir -p "$stage_dir/lib"
        cp "$found_lib" "$stage_dir/lib/libuchardet.a"
    fi
    if [ ! -f "$stage_dir/include/uchardet/uchardet.h" ]; then
        mkdir -p "$stage_dir/include/uchardet"
        cp "$UCHARDET_SRC/src/uchardet.h" "$stage_dir/include/uchardet/uchardet.h"
    fi
    test -f "$stage_dir/lib/libuchardet.a"
    test -f "$stage_dir/include/uchardet/uchardet.h"
}

build_uchardet_slice "ios-arm64" "iphoneos" "arm64" "-miphoneos-version-min=15.0"
build_uchardet_slice "ios-sim-arm64" "iphonesimulator" "arm64" "-mios-simulator-version-min=15.0"
build_uchardet_slice "ios-sim-x86_64" "iphonesimulator" "x86_64" "-mios-simulator-version-min=15.0"

UCHARDET_SIM_UNIVERSAL="$WORK_DIR/uchardet-stage-ios-sim-universal"
rm -rf "$UCHARDET_SIM_UNIVERSAL"
mkdir -p "$UCHARDET_SIM_UNIVERSAL/lib"
cp -R "$WORK_DIR/uchardet-stage-ios-sim-arm64/include" "$UCHARDET_SIM_UNIVERSAL/include"
lipo -create \
    "$WORK_DIR/uchardet-stage-ios-sim-arm64/lib/libuchardet.a" \
    "$WORK_DIR/uchardet-stage-ios-sim-x86_64/lib/libuchardet.a" \
    -output "$UCHARDET_SIM_UNIVERSAL/lib/libuchardet.a"

rm -rf "$OUT_UCHARDET"
xcodebuild -create-xcframework \
    -library "$WORK_DIR/uchardet-stage-ios-arm64/lib/libuchardet.a" \
    -headers "$WORK_DIR/uchardet-stage-ios-arm64/include" \
    -library "$UCHARDET_SIM_UNIVERSAL/lib/libuchardet.a" \
    -headers "$UCHARDET_SIM_UNIVERSAL/include" \
    -output "$OUT_UCHARDET"

cp "$UCHARDET_SRC/COPYING" "$OUT_UCHARDET/LICENSE.MPL-1.1"

echo "Built $OUT_UCHARDET successfully."
lipo -info "$OUT_UCHARDET/ios-arm64/libuchardet.a"
lipo -info "$OUT_UCHARDET/ios-arm64_x86_64-simulator/libuchardet.a"

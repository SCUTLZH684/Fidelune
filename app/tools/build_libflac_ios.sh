#!/usr/bin/env bash
set -euo pipefail

# Build pinned Xiph libFLAC 1.5.0 (BSD-3-Clause) static XCFramework for:
#   - ios-arm64 (iPhoneOS device)
#   - ios-arm64_x86_64-simulator (universal iOS Simulator)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="${1:-${RUNNER_TEMP:-/tmp}/fidelune-libflac-build}"
OUT_XCFRAMEWORK="$PROJECT_DIR/ios/Frameworks/Flac.xcframework"

FLAC_VERSION="1.5.0"
FLAC_TARBALL="flac-${FLAC_VERSION}.tar.xz"
FLAC_URL="https://github.com/xiph/flac/releases/download/${FLAC_VERSION}/${FLAC_TARBALL}"
FLAC_SHA256="f2c1c76592a82ffff8413ba3c4a1299b6c7ab06c734dee03fd88630485c2b920"

mkdir -p "$WORK_DIR" "$PROJECT_DIR/ios/Frameworks"
TARBALL_PATH="$WORK_DIR/$FLAC_TARBALL"

if [ ! -f "$TARBALL_PATH" ]; then
  echo "Downloading $FLAC_URL ..."
  curl -fsSL --retry 3 --retry-delay 2 "$FLAC_URL" -o "$TARBALL_PATH"
fi

ACTUAL_SHA256="$(shasum -a 256 "$TARBALL_PATH" | awk '{print $1}')"
if [ "$ACTUAL_SHA256" != "$FLAC_SHA256" ]; then
  echo "ERROR: libFLAC tarball SHA-256 mismatch: expected $FLAC_SHA256, got $ACTUAL_SHA256" >&2
  exit 1
fi
echo "Verified $FLAC_TARBALL SHA-256: $ACTUAL_SHA256"

SRC_DIR="$WORK_DIR/flac-${FLAC_VERSION}"
rm -rf "$SRC_DIR"
tar -xf "$TARBALL_PATH" -C "$WORK_DIR"

build_slice() {
  local slice_name="$1"
  local sdk_name="$2"
  local arch="$3"
  local min_ver_flag="$4"
  local sdk_path
  sdk_path="$(xcrun --sdk "$sdk_name" --show-sdk-path)"
  local build_dir="$WORK_DIR/build-${slice_name}"
  local stage_dir="$WORK_DIR/stage-${slice_name}"
  rm -rf "$build_dir" "$stage_dir"

  cmake -S "$SRC_DIR" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$sdk_path" \
    -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DCMAKE_C_FLAGS="${min_ver_flag} -O2 -fPIC" \
    -DCMAKE_INSTALL_PREFIX="$stage_dir" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_CXXLIBS=OFF \
    -DBUILD_PROGRAMS=OFF \
    -DBUILD_EXAMPLES=OFF \
    -DBUILD_TESTING=OFF \
    -DBUILD_DOCS=OFF \
    -DINSTALL_MANPAGES=OFF \
    -DINSTALL_PKGCONFIG_MODULES=OFF \
    -DINSTALL_CMAKE_CONFIG_MODULE=OFF \
    -DWITH_OGG=OFF \
    -DENABLE_MULTITHREADING=OFF

  cmake --build "$build_dir" --target FLAC --parallel "$(sysctl -n hw.ncpu)"
  cmake --install "$build_dir"
}

build_slice "ios-arm64" "iphoneos" "arm64" "-miphoneos-version-min=14.0"
build_slice "ios-sim-arm64" "iphonesimulator" "arm64" "-mios-simulator-version-min=14.0"
build_slice "ios-sim-x86_64" "iphonesimulator" "x86_64" "-mios-simulator-version-min=14.0"

SIM_UNIVERSAL="$WORK_DIR/stage-ios-sim-universal"
rm -rf "$SIM_UNIVERSAL"
mkdir -p "$SIM_UNIVERSAL/lib"
cp -R "$WORK_DIR/stage-ios-sim-arm64/include" "$SIM_UNIVERSAL/include"
lipo -create \
  "$WORK_DIR/stage-ios-sim-arm64/lib/libFLAC.a" \
  "$WORK_DIR/stage-ios-sim-x86_64/lib/libFLAC.a" \
  -output "$SIM_UNIVERSAL/lib/libFLAC.a"

rm -rf "$OUT_XCFRAMEWORK"
xcodebuild -create-xcframework \
  -library "$WORK_DIR/stage-ios-arm64/lib/libFLAC.a" \
  -headers "$WORK_DIR/stage-ios-arm64/include" \
  -library "$SIM_UNIVERSAL/lib/libFLAC.a" \
  -headers "$SIM_UNIVERSAL/include" \
  -output "$OUT_XCFRAMEWORK"

cp "$SRC_DIR/COPYING.Xiph" "$OUT_XCFRAMEWORK/LICENSE.BSD-3-Clause"

echo "Built $OUT_XCFRAMEWORK successfully."
lipo -info "$OUT_XCFRAMEWORK/ios-arm64/libFLAC.a"
lipo -info "$OUT_XCFRAMEWORK/ios-arm64_x86_64-simulator/libFLAC.a"

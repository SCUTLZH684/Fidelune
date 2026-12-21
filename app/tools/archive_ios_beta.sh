#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RAW_WORK_DIR="${1:-${RUNNER_TEMP:-/tmp}/fidelune-beta}"
RUNNER_IMAGE="${2:-local}"
BUILD_NUMBER="${3:-${BUILD_NUMBER:-1}}"

mkdir -p "$RAW_WORK_DIR"
WORK_DIR="$(cd "$RAW_WORK_DIR" && pwd)"
OUT_DIR="$WORK_DIR/beta"
mkdir -p "$OUT_DIR"

cd "$PROJECT_DIR"

echo "=== Checking pubspec.lock before Release archive ==="
if grep -q 'sqlite3_flutter_libs' pubspec.lock; then
    echo "ERROR: sqlite3_flutter_libs detected in pubspec.lock." >&2
    exit 1
fi

echo "=== Archiving unsigned Release IPA (build $BUILD_NUMBER) ==="
flutter build ipa --release --no-codesign --no-pub --build-number "$BUILD_NUMBER"

archive="build/ios/archive/Runner.xcarchive"
app="$archive/Products/Applications/Runner.app"
dsym="$archive/dSYMs/Runner.app.dSYM"

echo "=== Verifying unsigned Release IPA integrity & metadata ==="
test -d "$app"
test -d "$dsym"
test ! -e "$app/embedded.mobileprovision"
test ! -d "$app/_CodeSignature"
if codesign --display "$app/Runner" 2>/dev/null; then
    echo "ERROR: Unexpected code signature on Runner binary." >&2
    exit 1
fi

test "$(lipo -archs "$app/Runner")" = "arm64"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = "io.github.scutlzh684.fidelune"
test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = "$BUILD_NUMBER"
test "$(plutil -extract UIBackgroundModes.0 raw "$app/Info.plist")" = "audio"
test "$(plutil -extract UIFileSharingEnabled raw "$app/Info.plist")" = "true"
test "$(plutil -extract LSSupportsOpeningDocumentsInPlace raw "$app/Info.plist")" = "true"

echo "=== Verifying embedded Mpv.framework & license notices ==="
test -d "$app/Frameworks/Mpv.framework"
test "$(lipo -archs "$app/Frameworks/Mpv.framework/Mpv")" = "arm64"
test -f "$app/Frameworks/Mpv.framework/Licenses/LICENSE.LGPL"
test -f "$app/Frameworks/Mpv.framework/Licenses/COPYING.LGPLv2.1"
otool -L "$app/Runner" | grep -F '@rpath/Mpv.framework/Mpv'

test -f "ios/Frameworks/Flac.xcframework/LICENSE.BSD-3-Clause"
test -f "ios/Frameworks/TagLib.xcframework/LICENSE.MPL-1.1"
test -f "ios/Frameworks/Uchardet.xcframework/LICENSE.MPL-1.1"

if [ -n "$(find "$app/Frameworks" -iname '*bass*' -o -iname '*sqlite3_flutter_libs*' -print)" ]; then
    echo "ERROR: Unexpected prohibited framework embedded in Runner.app/Frameworks." >&2
    exit 1
fi

echo "=== Verifying FFI symbol retention (non-global strip check) in Release binaries ==="
nm -gjU "$app/Runner" > "$WORK_DIR/runner-release-symbols"
for sym in \
    _fidelune_meta_probe_file \
    _fidelune_meta_free_result \
    _fidelune_meta_extract_artwork \
    _fidelune_meta_free_buffer \
    _fidelune_detect_charset \
    _fidelune_meta_bridge_anchor; do
    grep -Fx "$sym" "$WORK_DIR/runner-release-symbols" >/dev/null || {
        echo "ERROR: Release Runner binary stripped required FFI symbol $sym (ensure STRIP_STYLE=non-global and AppDelegate calls fidelune_meta_bridge_anchor())." >&2
        exit 1
    }
done

nm -gjU "$app/Frameworks/Mpv.framework/Mpv" > "$WORK_DIR/mpv-release-symbols"
for sym in \
    _mpv_create \
    _mpv_initialize \
    _fidelune_output_request \
    _fidelune_probe_track \
    _fidelune_probe_track_ex \
    _fidelune_compute_audio_digest_v1; do
    grep -Fx "$sym" "$WORK_DIR/mpv-release-symbols" >/dev/null || {
        echo "ERROR: Embedded Mpv.framework missing required symbol $sym." >&2
        exit 1
    }
done

echo "=== Verifying dSYM UUID match ==="
runner_uuid="$(dwarfdump --uuid "$app/Runner" | cut -d ' ' -f 2)"
test -n "$runner_uuid"
test "$(dwarfdump --uuid "$dsym" | cut -d ' ' -f 2)" = "$runner_uuid"

stage="$WORK_DIR/stage-beta"
rm -rf "$stage"
mkdir -p "$stage/Payload"
ditto "$app" "$stage/Payload/Runner.app"

ipa_name="Fidelune-V1.0-Beta-unsigned.ipa"
dsym_name="Fidelune-V1.0-Beta-dsyms.zip"
ditto -c -k --keepParent "$stage/Payload" "$OUT_DIR/$ipa_name"
ditto -c -k --keepParent "$archive/dSYMs" "$OUT_DIR/$dsym_name"

if [ -f "$WORK_DIR/xctest-results.log" ]; then
    cp "$WORK_DIR/xctest-results.log" "$OUT_DIR/xctest-results.log"
fi

{
    printf 'commit=%s\nrunner_image=%s\nbuild=release %s\n' "$(git rev-parse HEAD)" "$RUNNER_IMAGE" "$BUILD_NUMBER"
    sw_vers
    uname -m
    xcodebuild -version
    xcrun --sdk iphoneos --show-sdk-version
    flutter --version
    printf 'bundle_id=%s\n' "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
    printf 'bundle_short_version=%s\n' "$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")"
    printf 'bundle_version=%s\n' "$(plutil -extract CFBundleVersion raw "$app/Info.plist")"
    printf 'minimum_os_version=%s\n' "$(plutil -extract MinimumOSVersion raw "$app/Info.plist")"
    printf 'archs=%s\n' "$(lipo -archs "$app/Runner")"
    printf 'background_modes_0=%s\n' "$(plutil -extract UIBackgroundModes.0 raw "$app/Info.plist")"
    printf 'file_sharing_enabled=%s\n' "$(plutil -extract UIFileSharingEnabled raw "$app/Info.plist")"
    printf 'open_in_place=%s\n' "$(plutil -extract LSSupportsOpeningDocumentsInPlace raw "$app/Info.plist")"
    printf 'runner_uuid=%s\n' "$runner_uuid"
    shasum -a 256 pubspec.lock
    otool -L "$app/Runner"
    shasum -a 256 "$app/Frameworks/Mpv.framework/Mpv"
    printf 'ffi_symbols_verified=fidelune_meta_probe_file,fidelune_meta_free_result,fidelune_meta_extract_artwork,fidelune_meta_free_buffer,fidelune_detect_charset,fidelune_meta_bridge_anchor,fidelune_probe_track,fidelune_probe_track_ex,fidelune_compute_audio_digest_v1\n'
    (cd "$OUT_DIR" && wc -c "$ipa_name" "$dsym_name" && shasum -a 256 "$ipa_name" "$dsym_name")
} > "$OUT_DIR/build-info.txt"

cat "$OUT_DIR/build-info.txt"

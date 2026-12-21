#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RAW_WORK_DIR="${1:-${RUNNER_TEMP:-/tmp}/fidelune-verify}"
mkdir -p "$RAW_WORK_DIR"
WORK_DIR="$(cd "$RAW_WORK_DIR" && pwd)"

FRAMEWORKS_DIR="$PROJECT_DIR/ios/Frameworks"

echo "=== Verifying pubspec.lock excludes sqlite3_flutter_libs ==="
if [ -f "$PROJECT_DIR/pubspec.lock" ]; then
    if grep -q 'sqlite3_flutter_libs' "$PROJECT_DIR/pubspec.lock"; then
        echo "ERROR: sqlite3_flutter_libs must NOT appear in pubspec.lock (ADR D2: use package:sqlite3 3.x Build Hooks)." >&2
        exit 1
    fi
    echo "OK: pubspec.lock has zero sqlite3_flutter_libs references."
else
    echo "ERROR: $PROJECT_DIR/pubspec.lock not found. Run flutter pub get first." >&2
    exit 1
fi

echo "=== Verifying Mpv.xcframework ==="
for slice in ios-arm64 ios-arm64-simulator; do
    fw="$FRAMEWORKS_DIR/Mpv.xcframework/$slice/Mpv.framework"
    binary="$fw/Mpv"
    test -f "$binary"
    test -f "$fw/Headers/client.h"
    test -f "$fw/Headers/fidelune_output.h"
    test -f "$fw/Licenses/LICENSE.LGPL"
    test -f "$fw/Licenses/COPYING.LGPLv2.1"
    nm -gjU "$binary" > "$WORK_DIR/mpv-$slice-symbols"
    for sym in \
        _mpv_create \
        _mpv_initialize \
        _fidelune_output_request \
        _fidelune_output_acknowledged \
        _fidelune_probe_track \
        _fidelune_probe_track_ex \
        _fidelune_compute_audio_digest_v1 \
        _fidelune_ffmpeg_license; do
        grep -Fx "$sym" "$WORK_DIR/mpv-$slice-symbols" >/dev/null || {
            echo "ERROR: Missing symbol $sym in Mpv.xcframework/$slice" >&2
            exit 1
        }
    done
    echo "OK: Mpv.xcframework/$slice symbols & LGPL notices verified."
done

echo "=== Verifying Flac.xcframework ==="
test -f "$FRAMEWORKS_DIR/Flac.xcframework/LICENSE.BSD-3-Clause"
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
    lib="$FRAMEWORKS_DIR/Flac.xcframework/$slice/libFLAC.a"
    test -f "$lib"
    test -f "$FRAMEWORKS_DIR/Flac.xcframework/$slice/Headers/FLAC/stream_decoder.h"
    nm -gjU "$lib" > "$WORK_DIR/flac-$slice-symbols"
    for sym in _FLAC__stream_decoder_new _FLAC__stream_encoder_new _FLAC__metadata_chain_new; do
        grep -Fx "$sym" "$WORK_DIR/flac-$slice-symbols" >/dev/null || {
            echo "ERROR: Missing symbol $sym in Flac.xcframework/$slice" >&2
            exit 1
        }
    done
    echo "OK: Flac.xcframework/$slice symbols & BSD-3-Clause notice verified."
done

echo "=== Verifying TagLib.xcframework ==="
test -f "$FRAMEWORKS_DIR/TagLib.xcframework/LICENSE.MPL-1.1"
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
    lib="$FRAMEWORKS_DIR/TagLib.xcframework/$slice/libtag.a"
    test -f "$lib"
    test -f "$FRAMEWORKS_DIR/TagLib.xcframework/$slice/Headers/taglib/fileref.h"
    nm -gjU "$lib" > "$WORK_DIR/taglib-$slice-symbols"
    for pattern in \
        'TagLib.*FileRef' \
        'TagLib.*PropertyMap' \
        'complexProperties'; do
        grep -E "$pattern" "$WORK_DIR/taglib-$slice-symbols" >/dev/null || {
            echo "ERROR: Missing TagLib symbol matching /$pattern/ in TagLib.xcframework/$slice" >&2
            exit 1
        }
    done
    echo "OK: TagLib.xcframework/$slice symbols & MPL-1.1 notice verified."
done

echo "=== Verifying Uchardet.xcframework ==="
test -f "$FRAMEWORKS_DIR/Uchardet.xcframework/LICENSE.MPL-1.1"
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
    lib="$FRAMEWORKS_DIR/Uchardet.xcframework/$slice/libuchardet.a"
    test -f "$lib"
    test -f "$FRAMEWORKS_DIR/Uchardet.xcframework/$slice/Headers/uchardet/uchardet.h"
    nm -gjU "$lib" > "$WORK_DIR/uchardet-$slice-symbols"
    for sym in \
        _uchardet_new \
        _uchardet_handle_data \
        _uchardet_data_end \
        _uchardet_get_charset \
        _uchardet_delete; do
        grep -Fx "$sym" "$WORK_DIR/uchardet-$slice-symbols" >/dev/null || {
            echo "ERROR: Missing symbol $sym in Uchardet.xcframework/$slice" >&2
            exit 1
        }
    done
    echo "OK: Uchardet.xcframework/$slice symbols & MPL-1.1 notice verified."
done

echo "All 4 native XCFrameworks and pubspec.lock passed verification."

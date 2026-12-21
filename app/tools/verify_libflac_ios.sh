#!/usr/bin/env bash
set -euo pipefail

work_dir="${1:?Pass the CI work directory}"

for slice in ios-arm64 ios-arm64_x86_64-simulator; do
  lib="ios/Frameworks/Flac.xcframework/$slice/libFLAC.a"
  test -f "$lib"
  nm -gjU "$lib" > "$work_dir/$slice-flac-symbols"
  for sym in _FLAC__stream_decoder_new _FLAC__stream_encoder_new _FLAC__metadata_chain_new; do
    grep -Fx "$sym" "$work_dir/$slice-flac-symbols"
  done
done

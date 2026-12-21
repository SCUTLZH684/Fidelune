#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
native_dir="$project_dir/tools/mpv"
raw_build_dir="${1:-${RUNNER_TEMP:-/tmp}/fidelune-mpv-build}"
mkdir -p "$raw_build_dir"
build_dir="$(cd "$raw_build_dir" && pwd)"
vendor_dir="$project_dir/ios/Frameworks"
mkdir -p "$vendor_dir"

checkout() {
    local url=$1 tag=$2 commit=$3 directory=$4
    rm -rf "$directory"
    git clone --quiet --depth 1 --branch "$tag" "$url" "$directory"
    test "$(git -C "$directory" rev-parse HEAD)" = "$commit"
}

mpv_dir="$build_dir/mpv"
ffmpeg_dir="$build_dir/ffmpeg"
checkout https://github.com/mpv-player/mpv.git v0.36.0 f4210f84906c3b00a65fba198c8127b6757b9350 "$mpv_dir"
checkout https://github.com/FFmpeg/FFmpeg.git n6.1.4 34277e12e80031c7f89494ba543684bc1dd0be8f "$ffmpeg_dir"
git -C "$mpv_dir" apply "$native_dir/mpv-remove-libass.patch"
git -C "$mpv_dir" apply "$native_dir/fidelune-audiounit.patch"
git -C "$mpv_dir" apply "$native_dir/fidelune-audio-only-osd.patch"
cp "$native_dir"/fidelune_{output.h,output.c,probe.c} "$mpv_dir/audio/out/"
cp "$native_dir/osd_audio_only.c" "$mpv_dir/sub/"

decoders='aac,aac_fixed,aac_latm,ac3,ac3_fixed,alac,ape,dca,dst,eac3,flac'
decoders+=',dsd_lsbf,dsd_lsbf_planar,dsd_msbf,dsd_msbf_planar,mp1,mp1float,mp2,mp2float,mp3,mp3float'
decoders+=',opus,shorten,truehd,tta,vorbis,wavpack,wmalossless,wmapro,wmav1,wmav2,adpcm_*,pcm_*'

for sdk in iphoneos iphonesimulator; do
    target=arm64-apple-ios15.0
    if [[ "$sdk" == iphonesimulator ]]; then
        target="$target-simulator"
    fi
    sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    clang="$(xcrun --sdk "$sdk" --find clang)"
    clangxx="$(xcrun --sdk "$sdk" --find clang++)"
    ffmpeg_prefix="$build_dir/$sdk-ffmpeg"
    ffmpeg_build="$build_dir/$sdk-ffmpeg-build"
    rm -rf "$ffmpeg_prefix" "$ffmpeg_build"
    mkdir -p "$ffmpeg_build"
    (
        cd "$ffmpeg_build"
        "$ffmpeg_dir/configure" --prefix="$ffmpeg_prefix" \
            --arch=arm64 --target-os=darwin --enable-cross-compile \
            --cc="$clang" --sysroot="$sdk_path" --extra-cflags="--target=$target" \
            --extra-ldflags="--target=$target" \
            --enable-pic --disable-gpl --disable-nonfree --disable-version3 \
            --enable-static --disable-shared --disable-autodetect --disable-network \
            --disable-programs --disable-doc --disable-debug --disable-devices \
            --disable-encoders --disable-muxers --disable-hwaccels \
            --disable-decoders "--enable-decoder=$decoders"
        make -j"$(sysctl -n hw.ncpu)"
        make install
    ) > "$build_dir/$sdk-ffmpeg.log" 2>&1 || {
        tail -100 "$build_dir/$sdk-ffmpeg.log"
        exit 1
    }

    cross="$build_dir/$sdk.cross"
    cat > "$cross" <<EOF
[binaries]
c = ['$clang', '--target=$target', '-isysroot', '$sdk_path']
objc = ['$clang', '--target=$target', '-isysroot', '$sdk_path']
cpp = ['$clangxx', '--target=$target', '-isysroot', '$sdk_path']
pkg-config = '$(command -v pkg-config)'

[properties]
needs_exe_wrapper = true
pkg_config_libdir = ['$ffmpeg_prefix/lib/pkgconfig']

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF
    mpv_build="$build_dir/$sdk-mpv"
    rm -rf "$mpv_build"
    meson setup "$mpv_build" "$mpv_dir" --cross-file "$cross" \
        --buildtype=release --auto-features=disabled --wrap-mode=nodownload -Dprefer_static=true \
        -Dgpl=false -Dcplayer=false -Dlibmpv=true -Daudiounit=enabled -Dstdatomic=enabled \
        -Dgl=disabled -Dplain-gl=disabled -Db_lundef=true
    meson compile -C "$mpv_build"
    framework="$build_dir/$sdk/Mpv.framework"
    rm -rf "$framework"
    mkdir -p "$framework/Headers" "$framework/Modules" "$framework/Licenses"
    cp -L "$mpv_build/libmpv.dylib" "$framework/Mpv"
    install_name_tool -id @rpath/Mpv.framework/Mpv "$framework/Mpv"
    cp "$mpv_dir/libmpv/client.h" "$native_dir/fidelune_output.h" "$framework/Headers/"
    cp "$mpv_dir/Copyright" "$mpv_dir/LICENSE.LGPL" "$framework/Licenses/"
    cp "$ffmpeg_dir/COPYING.LGPLv2.1" "$ffmpeg_dir/LICENSE.md" "$framework/Licenses/"
    cp "$native_dir/media-kit-build.LICENSE.txt" "$framework/Licenses/"
    cat > "$framework/Modules/module.modulemap" <<EOF
framework module Mpv {
    header "client.h"
    header "fidelune_output.h"
    export *
}
EOF
    cat > "$framework/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.scutlzh684.fidelune.mpv</string>
<key>CFBundleName</key><string>Mpv</string>
<key>CFBundleExecutable</key><string>Mpv</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>0.36.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>15.0</string>
</dict></plist>
EOF
done

rm -rf "$vendor_dir/Mpv.xcframework"
xcodebuild -create-xcframework \
    -framework "$build_dir/iphoneos/Mpv.framework" \
    -framework "$build_dir/iphonesimulator/Mpv.framework" \
    -output "$vendor_dir/Mpv.xcframework"

#!/usr/bin/env bash
set -euo pipefail

work_dir="${1:?Pass the CI work directory}"
runner_image="${2:?Pass the CI runner image label}"

out="$work_dir/p1t3"
mkdir -p "$out"
cp "$work_dir/xctest-results.log" "$out/xctest-results.log"
cp "$work_dir/fixtures-p1t3/manifest-sha256.json" "$out/fixtures-manifest-sha256.json"

{
  printf 'commit=%s\nrunner_image=%s\n' "$(git rev-parse HEAD)" "$runner_image"
  sw_vers
  uname -m
  xcodebuild -version
  xcrun --sdk iphoneos --show-sdk-version
  flutter --version
  shasum -a 256 pubspec.lock
} > "$out/build-info.txt"

for BUILD_NUMBER in 1 2; do
  echo "=== Archiving Release Build $BUILD_NUMBER (unsigned) ==="
  flutter build ipa --release --no-codesign --no-pub --build-number "$BUILD_NUMBER"
  archive=build/ios/archive/Runner.xcarchive
  app="$archive/Products/Applications/Runner.app"
  dsym="$archive/dSYMs/Runner.app.dSYM"

  test ! -e "$app/embedded.mobileprovision"
  test ! -d "$app/_CodeSignature"
  if codesign --display "$app/Runner" 2>/dev/null; then
    echo "Unexpected signature on Runner"
    exit 1
  fi
  test "$(lipo -archs "$app/Runner")" = arm64
  test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = io.github.scutlzh684.fideluneP1t3
  test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = "$BUILD_NUMBER"
  test "$(plutil -extract UIFileSharingEnabled raw "$app/Info.plist")" = true
  test "$(plutil -extract LSSupportsOpeningDocumentsInPlace raw "$app/Info.plist")" = true
  test "$(plutil -extract UIBackgroundModes.0 raw "$app/Info.plist")" = audio

  runner_uuid="$(dwarfdump --uuid "$app/Runner" | cut -d ' ' -f 2)"
  test -n "$runner_uuid"
  test "$(dwarfdump --uuid "$dsym" | cut -d ' ' -f 2)" = "$runner_uuid"

  stage="$work_dir/stage-b${BUILD_NUMBER}"
  rm -rf "$stage"
  mkdir -p "$stage/Payload"
  ditto "$app" "$stage/Payload/Runner.app"
  ipa_name="Fidelune-P1T3-Build${BUILD_NUMBER}-unsigned.ipa"
  dsym_name="fidelune-p1t3-build${BUILD_NUMBER}-dsyms.zip"
  ditto -c -k --keepParent "$stage/Payload" "$out/$ipa_name"
  ditto -c -k --keepParent "$archive/dSYMs" "$out/$dsym_name"

  {
    printf '\n--- Build %s ---\n' "$BUILD_NUMBER"
    printf 'bundle_id=%s\n' "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
    printf 'bundle_short_version=%s\n' "$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")"
    printf 'bundle_version=%s\n' "$(plutil -extract CFBundleVersion raw "$app/Info.plist")"
    printf 'minimum_os_version=%s\n' "$(plutil -extract MinimumOSVersion raw "$app/Info.plist")"
    printf 'archs=%s\n' "$(lipo -archs "$app/Runner")"
    printf 'file_sharing_enabled=%s\n' "$(plutil -extract UIFileSharingEnabled raw "$app/Info.plist")"
    printf 'open_in_place=%s\n' "$(plutil -extract LSSupportsOpeningDocumentsInPlace raw "$app/Info.plist")"
    printf 'background_modes_0=%s\n' "$(plutil -extract UIBackgroundModes.0 raw "$app/Info.plist")"
    printf 'runner_uuid=%s\n' "$runner_uuid"
    (cd "$out" && wc -c "$ipa_name" && shasum -a 256 "$ipa_name" "$dsym_name")
  } >> "$out/build-info.txt"
done

echo "=== Archiving Supplemental Release Build 1 (independent Bundle ID, unsigned) ==="
info_plist=ios/Runner/Info.plist
xcode_project=ios/Runner.xcodeproj/project.pbxproj
if ! git diff --quiet HEAD -- "$info_plist" "$xcode_project" ||
   ! git diff --cached --quiet -- "$info_plist" "$xcode_project"; then
  echo "The supplemental build requires clean iOS metadata files" >&2
  exit 1
fi
trap 'git checkout -- "$info_plist" "$xcode_project"' EXIT
sed -i '' 's/PRODUCT_BUNDLE_IDENTIFIER = io\.github\.scutlzh684\.fideluneP1t3;/PRODUCT_BUNDLE_IDENTIFIER = io.github.scutlzh684.fideluneP1t3Iso;/g' ios/Runner.xcodeproj/project.pbxproj
plutil -replace CFBundleDisplayName -string "Fidelune 补测" ios/Runner/Info.plist
plutil -replace CFBundleName -string "fidelune_p1t3_iso" ios/Runner/Info.plist
plutil -insert FideluneAppMode -string "supplemental" ios/Runner/Info.plist

flutter build ipa --release --no-codesign --no-pub --build-number 1 --dart-define=FIDELUNE_APP_MODE=supplemental
archive=build/ios/archive/Runner.xcarchive
app="$archive/Products/Applications/Runner.app"
dsym="$archive/dSYMs/Runner.app.dSYM"

test ! -e "$app/embedded.mobileprovision"
test ! -d "$app/_CodeSignature"
if codesign --display "$app/Runner" 2>/dev/null; then
  echo "Unexpected signature on Supplemental Runner"
  exit 1
fi
test "$(lipo -archs "$app/Runner")" = arm64
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = io.github.scutlzh684.fideluneP1t3Iso
test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = "1"
test "$(plutil -extract FideluneAppMode raw "$app/Info.plist")" = "supplemental"
test "$(plutil -extract UIFileSharingEnabled raw "$app/Info.plist")" = true
test "$(plutil -extract LSSupportsOpeningDocumentsInPlace raw "$app/Info.plist")" = true
test "$(plutil -extract UIBackgroundModes.0 raw "$app/Info.plist")" = audio

sup_uuid="$(dwarfdump --uuid "$app/Runner" | cut -d ' ' -f 2)"
test -n "$sup_uuid"
test "$(dwarfdump --uuid "$dsym" | cut -d ' ' -f 2)" = "$sup_uuid"

stage="$work_dir/stage-supplement"
rm -rf "$stage"
mkdir -p "$stage/Payload"
ditto "$app" "$stage/Payload/Runner.app"
sup_ipa="Fidelune-P1T3-Supplement-unsigned.ipa"
sup_dsym="fidelune-p1t3-supplement-dsyms.zip"
ditto -c -k --keepParent "$stage/Payload" "$out/$sup_ipa"
ditto -c -k --keepParent "$archive/dSYMs" "$out/$sup_dsym"

{
  printf '\n--- Supplemental Build 1 (Isolated) ---\n'
  printf 'bundle_id=%s\n' "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
  printf 'bundle_display_name=%s\n' "$(plutil -extract CFBundleDisplayName raw "$app/Info.plist")"
  printf 'bundle_short_version=%s\n' "$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")"
  printf 'bundle_version=%s\n' "$(plutil -extract CFBundleVersion raw "$app/Info.plist")"
  printf 'app_mode=%s\n' "$(plutil -extract FideluneAppMode raw "$app/Info.plist")"
  printf 'minimum_os_version=%s\n' "$(plutil -extract MinimumOSVersion raw "$app/Info.plist")"
  printf 'archs=%s\n' "$(lipo -archs "$app/Runner")"
  printf 'file_sharing_enabled=%s\n' "$(plutil -extract UIFileSharingEnabled raw "$app/Info.plist")"
  printf 'open_in_place=%s\n' "$(plutil -extract LSSupportsOpeningDocumentsInPlace raw "$app/Info.plist")"
  printf 'background_modes_0=%s\n' "$(plutil -extract UIBackgroundModes.0 raw "$app/Info.plist")"
  printf 'runner_uuid=%s\n' "$sup_uuid"
  (cd "$out" && wc -c "$sup_ipa" && shasum -a 256 "$sup_ipa" "$sup_dsym")
} >> "$out/build-info.txt"

cat "$out/build-info.txt"

#!/usr/bin/env bash
# CI（macOS + Xcode）：在 iOS 模拟器运行 RunnerTests 与 Pigeon/数据库集成测试（D02、D03）。
set -euo pipefail
cd "$(dirname "$0")/.."
out_dir="${1:?Pass the CI work directory}"
mkdir -p "$out_dir"

if ! flutter build ios --simulator --debug --no-pub --verbose > "$out_dir/flutter-sim.log" 2>&1; then
  grep -E '(^ *Ld |clang: error:|Undefined symbol|library not found|framework not found|^ *[^:]+\.(swift|c|h):[0-9]+:[0-9]+: error:)' "$out_dir/flutter-sim.log" | tail -120 || true
  tail -80 "$out_dir/flutter-sim.log"
  exit 1
fi

sim="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(d["udid"] for k, items in sorted(devices.items(), reverse=True) if "iOS" in k for d in items if "iPhone" in d["name"]))
')"
echo "Using iOS Simulator: $sim"
xcrun simctl list devices | grep "$sim" || true

xcodebuild test \
  -project ios/Runner.xcodeproj -scheme Runner -configuration Debug \
  -destination "platform=iOS Simulator,id=$sim" \
  -parallel-testing-enabled NO \
  -only-testing:RunnerTests \
  2>&1 | tee "$out_dir/xctest-results.log"

# flutter 只识别已启动的模拟器；xcodebuild 结束后可能已将其关闭。
xcrun simctl boot "$sim" 2>/dev/null || true
xcrun simctl bootstatus "$sim" -b
# 等待模拟器 log stream 就绪后再启动应用，规避 flutter/flutter#181771。
bash tools/patch_flutter_tools.sh
flutter test integration_test/platform_bridge_test.dart integration_test/database_test.dart -d "$sim" --no-pub 2>&1 | tee "$out_dir/integration-test.log"

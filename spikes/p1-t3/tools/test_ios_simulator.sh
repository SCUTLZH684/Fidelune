#!/usr/bin/env bash
set -euo pipefail

work_dir="${1:?Pass the CI work directory}"
shift

if ! flutter build ios --simulator --debug --no-pub --verbose > "$work_dir/flutter-sim.log" 2>&1; then
  grep -E '(^ *Ld |clang: error:|Undefined symbol|library not found|framework not found|^ *[^:]+\.(swift|c|h):[0-9]+:[0-9]+: error:)' "$work_dir/flutter-sim.log" | tail -120 || true
  tail -80 "$work_dir/flutter-sim.log"
  exit 1
fi
sim="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(d["udid"] for k, items in sorted(devices.items(), reverse=True) if "iOS" in k for d in items if "iPhone" in d["name"]))
')"
echo "Using iOS Simulator: $sim"
xcodebuild test \
  -project ios/Runner.xcodeproj -scheme Runner -configuration Debug \
  -destination "platform=iOS Simulator,id=$sim" \
  -parallel-testing-enabled NO \
  -only-testing:RunnerTests \
  "$@" \
  2>&1 | tee "$work_dir/xctest-results.log"

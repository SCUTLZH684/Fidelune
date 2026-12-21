#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RAW_WORK_DIR="${1:-${RUNNER_TEMP:-/tmp}/fidelune-sim}"
if [ "$#" -gt 0 ]; then
    shift
fi
mkdir -p "$RAW_WORK_DIR"
WORK_DIR="$(cd "$RAW_WORK_DIR" && pwd)"

cd "$PROJECT_DIR"

echo "=== Building Flutter iOS Simulator Debug app ==="
if ! flutter build ios --simulator --debug --no-pub --verbose > "$WORK_DIR/flutter-sim.log" 2>&1; then
    grep -E '(^ *Ld |clang: error:|Undefined symbol|library not found|framework not found|^ *[^:]+\.(swift|c|cc|cpp|mm|h):[0-9]+:[0-9]+: error:)' "$WORK_DIR/flutter-sim.log" | tail -120 || true
    tail -80 "$WORK_DIR/flutter-sim.log"
    exit 1
fi

sim="$(xcrun simctl list devices booted -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next((d["udid"] for k, items in devices.items() if "iOS" in k for d in items if "iPhone" in d["name"]), ""))
')"
if [ -z "$sim" ]; then
    sim="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(d["udid"] for k, items in sorted(devices.items(), reverse=True) if "iOS" in k for d in items if "iPhone" in d["name"]))
')"
fi
test -n "$sim"
echo "Using iOS Simulator: $sim"

if [ -d "ios/Runner.xcworkspace" ]; then
    xcode_target=(-workspace ios/Runner.xcworkspace)
else
    xcode_target=(-project ios/Runner.xcodeproj)
fi

echo "=== Running iOS Simulator XCTest suite (RunnerTests) ==="
xcodebuild test \
    "${xcode_target[@]}" \
    -scheme Runner \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=$sim" \
    -parallel-testing-enabled NO \
    -only-testing:RunnerTests \
    "$@" \
    2>&1 | tee "$WORK_DIR/xctest-results.log"

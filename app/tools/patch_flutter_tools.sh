#!/usr/bin/env bash
# 规避 flutter/flutter#181771（Flutter 3.44.0 的 iOS 模拟器日志读取竞态）：
# `flutter test` 在启动模拟器应用前等待 `simctl spawn log stream` 就绪，
# 避免错过应用启动时打印的 Dart VM Service 地址而无限等待。
# 仅修改 CI 临时 Flutter SDK 的 flutter_tools，不改变产品代码、依赖或构建产物。
set -euo pipefail
cd "$(dirname "$0")/.."
patch_file="$(pwd)/tools/patches/flutter_tools_ios_simulator_log_reader.patch"

flutter_bin="$(command -v flutter)"
flutter_root="${FLUTTER_ROOT:-$(python3 -c 'import os,sys; print(os.path.dirname(os.path.dirname(os.path.realpath(sys.argv[1]))))' "$flutter_bin")}"

if git -C "$flutter_root" apply --reverse --check "$patch_file" 2>/dev/null; then
  echo "Flutter tool already patched for flutter/flutter#181771"
  exit 0
fi
if ! git -C "$flutter_root" apply --check "$patch_file"; then
  echo "Flutter tool patch does not apply to $(flutter --version | head -1)." >&2
  echo "If this Flutter release includes the upstream fix for flutter/flutter#181771, delete the patch and this script." >&2
  exit 1
fi
git -C "$flutter_root" apply "$patch_file"
rm -f "$flutter_root/bin/cache/flutter_tools.stamp"
flutter --version > /dev/null
echo "Patched Flutter tool for flutter/flutter#181771 at $flutter_root"

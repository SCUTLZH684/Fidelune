#!/usr/bin/env bash
# 重新生成 Pigeon 桥接代码并统一 Dart 格式；CI 以重新生成后无 diff 校验生成物同步。
set -euo pipefail
cd "$(dirname "$0")/.."
dart run pigeon --input pigeons/platform_bridge.dart
dart format lib/platform/generated >/dev/null

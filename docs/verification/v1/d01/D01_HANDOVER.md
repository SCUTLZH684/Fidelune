# D01 正式工程与可复现构建 · 交接记录

**状态　通过**　·　基线 `133a7f4`（V1-Implementation）→ 交付 `7daca5c`　·　下一项 D02

只验载体，不开发页面。正式工程为独立于 `spikes/` 的 Flutter iOS 工程，后续任务沿用本记录中的目录、包身份与命令。

## 正式工程根与入口

| 项 | 值 |
| --- | --- |
| 正式工程根 | `app/`（只生成 `ios` 平台；`lib/`、`test/`、`pubspec.yaml`、`pubspec.lock` 均在此根） |
| 应用入口 | `app/lib/main.dart` → `app/lib/app/fidelune_app.dart`（`FideluneApp` 最小载体） |
| 启动测试 | `app/test/startup_test.dart`（Widget 测试：应用启动并显示载体页） |
| 正式 CI | `.github/workflows/v1-ios.yml`：`V1-Implementation` 上 `app/**` 或工作流变更触发；保留 `workflow_dispatch` |
| 包身份 | Bundle ID `io.github.scutlzh684.fidelune`（RunnerTests 为 `io.github.scutlzh684.fidelune.RunnerTests`）；显示名 `Fidelune`；应用版本 `0.1.0` |
| 最低系统 | `IPHONEOS_DEPLOYMENT_TARGET = 13.0`（Flutter 3.44.0 模板默认）；CI 产物 `Info.plist MinimumOSVersion = 13.0` |

## SDK 与工具链核验

| 工具 | 实测值 | 核验位置 |
| --- | --- | --- |
| Flutter | 3.44.0 stable（framework `559ffa3f75`，engine `4c525dac5e`） | 本地 Windows `flutter --version`；CI 日志与 build-info |
| Dart | 3.12.0 | 同上 |
| Xcode | 26.3（17C529） | CI 步骤 `Select Xcode toolchain` 与 build-info |
| iPhoneOS SDK | 26.2 | 同上 |
| CI runner | `macos-15-intel`，镜像 `macos15 20261215.0925.1`（macOS 15.8.3 / x86_64） | build-info |

## 可复跑命令

Windows（正式工程根，需 Flutter 3.44.0）：

```bash
cd app
flutter pub get --enforce-lockfile
flutter analyze --no-pub
dart format --output=none --set-exit-if-changed lib test
flutter test --no-pub
```

macOS CI（工作流内按顺序执行）：

```bash
cd app
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build ipa --release --no-codesign --no-pub --build-number "$BUILD_NUMBER"
# 校验无签名、arm64、Bundle ID/版本/构建号、Runner 与 dSYM UUID 一致；打包 IPA、dSYM、build-info 并上传
```

## Windows 本地实测（2026-12-30，Flutter 3.44.0 / Dart 3.12.0）

- `flutter pub get --enforce-lockfile`：通过；`pubspec.lock` SHA-256 = `dd2633a64a69c47d57d6fb26584b103be0ca955334f5c09328d73ef44d94bef9`（与 P1-T1 锁定值一致）。
- `dart format --output=none --set-exit-if-changed lib test`：3 个文件 0 变更。
- `flutter analyze --no-pub`：`No issues found!`。
- `flutter test --no-pub`：`+1: All tests passed!`。

## CI 正向与负向证据

| 运行 | 提交 | 结果 | 关键观测 |
| --- | --- | --- | --- |
| [52744016666](https://github.com/SCUTLZH684/Fidelune/actions/runs/52744016666) | `3bebfe1` | failure（未运行） | 首次使用 `macos-15`（arm64），排队 15 分钟未分配 runner 被取消；改用 P1-T3 已实测的 `macos-15-intel` |
| [52747270559](https://github.com/SCUTLZH684/Fidelune/actions/runs/52747270559) | `6228a13` | success | 全步骤通过；`enforce-lockfile`、analyze `No issues found!`、`1 test passed`；归档并上传制品。元数据见 [build-info-6228a13.txt](build-info-6228a13.txt) |
| [52748758109](https://github.com/SCUTLZH684/Fidelune/actions/runs/52748758109) | `0049f34` | failure（模拟错误） | 在 `app/test/startup_test.dart:11` 加入必失败断言；`Resolve locked dependencies, analyze and test` 失败（`0 tests passed, 1 failed`），其后归档/校验/上传步骤全部 skipped，artifacts = 0。摘录见 [negative-run-52748758109.txt](negative-run-52748758109.txt) |
| [52749518568](https://github.com/SCUTLZH684/Fidelune/actions/runs/52749518568) | `7daca5c`（回滚负向提交） | success | 全步骤通过并重新归档；最终 HEAD 绿灯。元数据见 [build-info-7daca5c.txt](build-info-7daca5c.txt) |

## 制品与源码追溯

- 源码追溯：每个 `build-info.txt` 记录 `commit=<git rev-parse HEAD>`、`ref`、`run_id/run_number`、`pubspec_lock_sha256`；制品随对应 workflow run 归档，保留 14 天。
- 最终绿灯运行 `52749518568`（提交 `7daca5c2bedaa49a6e1367f278693f7ebbb6ad97`，构建号 4）：
  - `fidelune-ios` 制品 ZIP：5,839,458 B，API digest `sha256:c2ac2cc85063c6d846d4c2ad1167f8a1e46d2a04e23c0b80f899dce17dda4d39`，内含 `fidelune-unsigned.ipa`（5,838,082 B，SHA-256 `5795967451c7a515c434864fd8e361d5883b860fc515d02be44c39d4b2271378`）与 `build-info.txt`。
  - `fidelune-ios-symbols` 制品 ZIP：37,983,262 B，API digest `sha256:0f803e4909cb7f44ac7a5b0cd8400d7423e4adf1c32f61cd9fa10489f7a59a8c`，内含 `fidelune-dsyms.zip`（37,983,112 B，SHA-256 `bd3c1f52ce55ba382b95206a049a60118295116d7f83609c061203dc8928b199`）。
  - Runner UUID `7FE39248-7B9F-340A-BEA4-53C098E4D7E5`，与归档内 `Runner.app.dSYM` UUID 一致（工作流断言）。
- 工作流断言（每次成功构建均执行）：无 `embedded.mobileprovision`、无 `Runner.app/_CodeSignature`、`codesign --display Runner` 失败、`lipo -archs` 为 `arm64`、Bundle ID/短版本/构建号与 `pubspec.yaml`、`FLUTTER_BUILD_NUMBER` 一致、Runner Mach-O UUID 与 dSYM 一致。
- Windows 独立复核（下载 `52747270559` 的 `fidelune-ios` 制品 ZIP，SHA-256 与 API digest 一致）：`fidelune-unsigned.ipa` SHA-256 与 `build-info.txt` 一致；IPA 共 63 条目，仅 `Payload/Runner.app/Frameworks/Flutter.framework` 与 `App.framework` 保有各自 `_CodeSignature/CodeResources`，`Runner.app` 无签名资源与描述文件；`Payload/Runner.app/Runner` 为 thin Mach-O（magic `0xfeedfacf`，cputype `0x0100000c` = arm64）；`Info.plist`：`CFBundleIdentifier=io.github.scutlzh684.fidelune`、`CFBundleDisplayName=Fidelune`、`CFBundleShortVersionString=0.1.0`、`CFBundleVersion=2`、`MinimumOSVersion=13.0`。

## 遗留、未测与边界

- 正式包未做真机签装/启动（D01 只验载体；按 K1 与 D02～D08 合并验收）。
- 最低系统 `13.0` 为 Flutter 3.44.0 模板默认及 CI 产物实测值，未在 iOS 13 真机运行。D07 接入 libmpv（P1-T2 Build 20 最低 iOS 15.0）时须重新核验并可能上调部署目标。
- D05/D06 视觉卡前，应用图标与启动图仍为 Flutter 模板占位（flutter build 已提示）；D02 前未添加 `Info.plist` 的文件共享/后台音频键。
- 仓库默认分支为 `main`，`workflow_dispatch` 按 GitHub 限制须工作流进入默认分支后才可在 UI 手动触发；当前经 `V1-Implementation` push（`app/**`、`.github/workflows/v1-ios.yml`）触发已验证。
- 本卡未新增 iOS 原生测试运行（`RunnerTests.swift` 仍为模板空用例）；原生测试由 D02/D08 接入。
- 本地 Windows 工具链为临时解压的 Flutter 3.44.0（不改仓库）；后续卡按同命令复跑。

## 下一 ID

D02（系统桥与沙盒边界）。未到达检查点 K1（需 D01～03、D05～08、D10）。

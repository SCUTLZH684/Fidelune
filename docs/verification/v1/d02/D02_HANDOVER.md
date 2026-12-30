# D02 系统桥与沙盒边界 · 交接记录

**状态　通过（真机项待 K1 复核）**　·　基线 `981aaa0`（V1-Implementation）→ 代码交付 `414e169`　·　下一项 D03

本卡只交付 Pigeon 平台桥、沙盒分区与生命周期基础能力，不造无消费者的业务方法。各业务写入/扫描方法随消费者在 D03 及以后接入。

## 交付入口与可复用接口

| 范围 | 入口 | 说明 |
| --- | --- | --- |
| Pigeon 契约（唯一来源） | `app/pigeons/platform_bridge.dart` | `BridgeErrorKind`（12 项）、`SandboxLayoutInfo`、`FileIdentity`、`BackgroundDrainTask`；`SandboxFileHostApi`（`initializeSandboxLayout`/`inspectFileIdentity`）、`AppLifecycleHostApi`（`beginShortBackgroundDrain`/`endShortBackgroundDrain`/`setMusicRootWatcherEnabled`）、`AppLifecycleFlutterApi`（5 个事件回调） |
| 生成物与同步 | `app/lib/platform/generated/platform_bridge.g.dart`、`app/ios/Runner/Platform/Generated/PlatformBridge.g.swift`、`app/tools/generate_bridge.sh` | 脚本运行 `dart run pigeon` 后统一 `dart format`；重复运行输出确定（SHA-256 稳定），CI 以 `git diff --exit-code` 校验零差异 |
| Dart 平台层 | `app/lib/platform/request_id.dart`、`bridge_failure.dart`、`platform_host.dart` | 小写 UUIDv4 请求标识（`newRequestId`/`isRequestId`）；`BridgeFailure.fromPlatformException` 从 `PlatformException.details` 还原 `retryable/relativePath/diagnostic/requestId`，未知 code 归 `unavailable` 且默认可重试；`PlatformHost` 注入式封装宿主 API、5 种 `LifecycleEvent` 广播流与 `dispose` |
| Swift 沙盒与路径 | `app/ios/Runner/Platform/SandboxLayoutManager.swift`、`MusicPathGuard.swift`、`FileStat.swift`、`FileIdentityInspector.swift`、`SandboxFileBridge.swift` | 见下方「沙盒与守卫实测」；可注入 `containerURL` 供 XCTest 用临时容器 |
| Swift 生命周期 | `app/ios/Runner/Platform/AppLifecycleBridge.swift`、`MusicRootWatcher.swift`、`PlatformBridge.swift`、`BridgeFailure.swift` | 短后台任务、前后台与保护数据通知、`NSFilePresenter`+`DispatchSource` 文件根监听（500 ms 节流）；`BridgeFailure.pigeonError` 输出 `PigeonError`，错误回显将 NUL 转义为可见 `\0` |
| 宿主接线与权限键 | `app/ios/Runner/AppDelegate.swift`、`app/ios/Runner/Info.plist`、`app/ios/Runner.xcodeproj/project.pbxproj` | `FlutterImplicitEngineDelegate.didInitializeImplicitFlutterEngine` 经 `pluginRegistry.registrar(forPlugin:)` 注册 Pigeon；`Info.plist` 增加 `UIFileSharingEnabled=true`、`LSSupportsOpeningDocumentsInPlace=true`（未加 `UIBackgroundModes`，后台音频留给后续卡） |
| 测试入口 | `app/test/platform/*_test.dart`、`app/ios/RunnerTests/RunnerTests.swift`、`app/integration_test/platform_bridge_test.dart`、`app/tools/run_ios_simulator_tests.sh` | 本地 Dart 单测 9 项（含原启动测试）；XCTest 9 项；iOS 模拟器集成测试 2 项（真实 Pigeon 往返） |
| CI 工作流 | `.github/workflows/v1-ios.yml` | 新增生成物零差异 + `dart format` 校验；新增模拟器 XCTest 与集成测试步骤；`fidelune-ios` 制品增加 `xctest-results.log`、`integration-test.log`；job 超时 60 分钟 |

### 沙盒分区与保护属性

- `Documents/Music/`：唯一音乐根，`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` 发布给「文件」；设置 `isExcludedFromBackup=true`；首次准备写入 `README-Fidelune-Music.txt`（已存在不覆盖）。
- `Library/Application Support/Fidelune/`：`library.sqlite` 路径、`diagnostics/`、`imported_lyrics/`、`delete_staging/`、`cue_staging/`、`migration_staging/`；三个 staging 目录排除备份，`Application Support` 本身不排除（库随系统备份，按 A §8）。对私有子目录与封面缓存设置 `completeUntilFirstUserAuthentication` 并在 `appSupport`、`artworkCache` 各写新建探针文件实测继承保护等级。
- `Library/Caches/Fidelune/artwork/`：封面缓存。
- `tmp/fidelune-work/jobs/`：临时作业区（`tmpJobsPath`）。
- 准备前用 `lstat` 拒绝任一宿主目录为符号链接；目录创建幂等。

### 路径守卫与身份规则（`MusicPathGuard` / `FileIdentityInspector`）

- 词法拒绝：绝对路径、空段（`a//b`、尾 `/`）、点段（`.`、`..`）、NUL、反斜杠、卷前缀（`^[A-Za-z]:`）、空路径（仅 `allowRoot` 的根锚例外）；错误 `kind=invalidPath`、`retryable=false`，携带 `requestId`。
- 逐段经 `contentsOfDirectory` 以 `precomposedStringWithCanonicalMapping`（NFC）匹配唯一项：多匹配抛 `conflict`（规范化碰撞）；保留磁盘实际拼写为 `relativePath`，并给出 NFC 归一化 `normalizedPath`。
- 根、中间段、最终段均拒绝符号链接；中间段不是目录抛 `invalidPath("中间段不是目录")`；尾部缺失不抛错，返回 `exists=false`。
- 身份（`FileIdentity`）：`lstat`（不跟随链接）取类型/大小/纳秒 `mtimeNs`；`URLResourceValues` 取 `fileResourceId`/`documentId`（可选，模拟器为 nil，真机 P1-T3 FT-01 可用）/`generationId`/`fileProtection`。
- 错误映射：`BridgeErrorKind.wireCode` 为枚举名；`NSFileWriteOutOfSpaceError`/`ENOSPC` → `insufficientSpace`（可重试），无权限 → `permissionDenied`（不可重试），其余 `ioFailure`（可重试）；非法 `requestId` 或后台任务名 → `malformedInput`。

### 生命周期（`AppLifecycleBridge` / `PlatformHost`）

- 短后台任务：`beginShortBackgroundDrain(requestId, name)` 校验 `requestId` 为小写 UUIDv4、`name` 去首尾空白后非空且 ≤64 且无多余空白，生成小写 UUIDv4 `taskId`，调用 `UIApplication.beginBackgroundTask`；过期回调 `onBackgroundDrainExpiring(taskId)` 后 2 s 宽限兜底结束，`endShortBackgroundDrain` 幂等；`.invalid` 抛 `unavailable`（可重试）。
- 通知：`willEnterForeground` → `onForegroundResumed`（开关开启则恢复 Music 监听）；`didEnterBackground` → `onWillEnterBackground` 并停止监听；`protectedDataDidBecomeAvailable/WillBecomeUnavailable` → `onProtectedDataAvailabilityChanged(bool)`。
- `MusicRootWatcher`：`DispatchSourceFileSystemObject` + 私有 `NSFilePresenter`，仅前台且开关开启时监听 Music 根，事件统一回主队列并按 500 ms 节流发送 `onMusicDirDirtyHint`；只提示，不做扫描（G1/R-07，接线 D12/D13/D46/D47）。
- 当前**仅有真实消费者**的桥方法：`initializeSandboxLayout`、`inspectFileIdentity`、`beginShortBackgroundDrain`、`endShortBackgroundDrain`、`setMusicRootWatcherEnabled`。未添加其他业务空实现。

## 可复跑命令

Windows（正式工程根，需 Flutter 3.44.0 / Dart 3.12.0；本地 `PUB_CACHE` 可指向可写缓存）：

```bash
cd app
flutter pub get --enforce-lockfile
bash tools/generate_bridge.sh
git diff --exit-code -- lib/platform/generated ios/Runner/Platform/Generated
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --no-pub
flutter test --no-pub
```

macOS CI（工作流内执行，本机需 Xcode 26.3 + iOS 模拟器）：

```bash
cd app
bash tools/run_ios_simulator_tests.sh "$RUNNER_TEMP/v1"
# 步骤：flutter build ios --simulator --debug --no-pub → xcodebuild test -only-testing:RunnerTests
# → xcrun simctl boot/bootstatus → flutter test integration_test/platform_bridge_test.dart -d <sim> --no-pub
# 日志写入 $RUNNER_TEMP/v1/xctest-results.log 与 integration-test.log，随 fidelune-ios 制品上传
```

## 实测证据（2026-12-30）

### Windows 本地

- `flutter pub get --enforce-lockfile` 通过；`pubspec.lock` SHA-256 = `3ba692343492ac50e29fd8ced3f61a5eb73e512fa8b8c47719266739b7bfd55c`。
- `bash tools/generate_bridge.sh` 后 `git diff --exit-code -- lib/platform/generated ios/Runner/Platform/Generated` 为空（重复生成哈希一致）。
- `dart format --output=none --set-exit-if-changed lib test integration_test`：0 变更；`flutter analyze --no-pub`：`No issues found!`；`flutter test --no-pub`：`+9: All tests passed!`（`test/platform/request_id_test.dart`、`bridge_failure_test.dart`、`platform_host_test.dart` 与 `test/startup_test.dart`）。

### CI 运行记录

| 运行 | 提交 | 结果 | 关键观测与处理 |
| --- | --- | --- | --- |
| run 5 [52756851390](https://github.com/SCUTLZH684/Fidelune/actions/runs/52756851390) | `48479f7` | failure | 首次 D02 实现云构建：XCTest 9 项 2 失败——词法错误漏带 `requestId`；对普通文件下钻 `contentsOfDirectory` 抛 `NSCocoaErrorDomain`（非 POSIX `ENOTDIR`）。修复：`BridgeFailure.withRequestIdIfMissing` 补请求标识，`MusicPathGuard` 每段枚举前校验目录类型 |
| run 6 [52761817847](https://github.com/SCUTLZH684/Fidelune/actions/runs/52761817847) | `49806b7` | failure | XCTest 剩 1 失败：XCTest 自身期望「文件下钻返回缺失」与新守卫冲突；改为断言缺失尾部 `Album/missing/new.flac` 不存在、文件下钻抛 `中间段不是目录` |
| run 7 [52764003505](https://github.com/SCUTLZH684/Fidelune/actions/runs/52764003505) | `51ccf22` | failure | XCTest 9/9 通过；集成测试启动失败：`flutter test -d <udid>` 报 `No supported devices found`（`xcodebuild test` 结束后模拟器未启动）。修复：脚本先 `simctl boot` + `bootstatus -b` |
| run 8 [52767352797](https://github.com/SCUTLZH684/Fidelune/actions/runs/52767352797) | `607136a` | failure | XCTest 9/9 通过；集成测试 2 项中 1 通过（生命周期），1 失败：NUL 路径错误回显被 Swift→Dart 平台编码在 NUL 处截断（`Expected 'a\x00b.flac' Actual 'a'`，宿主已正确拒绝）。修复：`BridgeFailure.pigeonError` 对回传 `relativePath/diagnostic/message` 将 NUL 转义为可见 `\0`，并补充跨通道断言与 XCTest |
| run 9 [52773093403](https://github.com/SCUTLZH684/Fidelune/actions/runs/52773093403) | `414e169` | **success** | 全步骤通过（代码检查、生成物校验、XCTest 9/9、模拟器集成测试 2/2、Release 归档、无签名/架构/版本/UUID 校验、制品上传） |

run 9 结果摘录：

- XCTest：`Executed 9 tests, with 0 failures (0 unexpected) in 3.060 seconds`，`** TEST SUCCEEDED **`；保护等级实测 `appSupportProtection=NSURLFileProtectionCompleteUntilFirstUserAuthentication`、`artworkCacheProtection=NSURLFileProtectionCompleteUntilFirstUserAuthentication`。摘录见 [xctest-summary-414e169.txt](xctest-summary-414e169.txt)。
- 集成测试（iOS 模拟器，真实 Pigeon 通道）：`🎉 2 tests passed.`，日志含 `layout: music=.../Documents/Music backupExcluded=true appSupportProtection=NSURLFileProtectionCompleteUntilFirstUserAuthentication artworkProtection=NSURLFileProtectionCompleteUntilFirstUserAuthentication protectedDataAvailable=true`，以及 NFD 磁盘拼写 `relative=__d02_probe__/cafe\u0301.flac normalized=__d02_probe__/café.flac size=7 mtimeNs=... documentId=null ... protection=NSURLFileProtectionCompleteUntilFirstUserAuthentication`。完整日志见 [integration-test-414e169.log](integration-test-414e169.log)。
- 集成测试断言覆盖：布局目录存在与 README、Music 排除备份、私有区/缓存保护非缺失、NFD 写入后 NFC 查询保留实际拼写与 NFC 键、缺失文件 `exists=false`、`../outside.flac`（点段）/`a//b.flac`（空段）/`a\0b.flac`（NUL，回显转义 `a\0b.flac`）/`C:/Music/a.flac`（卷前缀）/实际符号链接 `__d02_probe__/escape/outside.flac` 均抛 `invalidPath` 不可重试并带请求标识、原始 `initializeSandboxLayout('not-a-uuid')` 抛 `PlatformException` 且映射为 `malformedInput`、后台任务 begin/end 幂等、非法任务名 `malformedInput`、订阅后写文件收到 `MusicDirDirtyHint`。
- 无签名 Release 制品校验：arm64；Bundle ID `io.github.scutlzh684.fidelune`；版本 `0.1.0`，构建号 `9`，`MinimumOSVersion=13.0`；Runner UUID `0FF53318-B4AF-33C4-B539-C977294048B0` 与 dSYM 一致；无 `embedded.mobileprovision`、无 `Runner.app/_CodeSignature`。Windows 独立解包同一 IPA 复核 `Info.plist`：`UIFileSharingEnabled=true`、`LSSupportsOpeningDocumentsInPlace=true`，共 63 条目。

### run 9 制品与追溯

- 元数据：[build-info-414e169.txt](build-info-414e169.txt)（`commit=414e169...`、`run_id=52773093403`、`pubspec_lock_sha256=3ba69234...`、Flutter 3.44.0 / Dart 3.12.0 / Xcode 26.3 / iPhoneOS SDK 26.2 / `macos-15-intel` 镜像 `macos15 20261215.0925.1`）。
- 制品（GitHub Actions run 9，保留 14 天；重取：`GET /repos/SCUTLZH684/Fidelune/actions/artifacts/<id>/zip` 带 token，或 workflow 页面下载）：
  - `fidelune-ios`（artifact id 18251413138）：6,424,079 B，API digest `sha256:907c5d7658e5f54e7fa298af62217e13faef5d0b95872912ad79a0bb4c28a9b7`（Windows 下载后 SHA-256 一致）；内含 `fidelune-unsigned.ipa` 5,911,834 B（SHA-256 `e181c6f857e8677fa875b240a3cbe5ade21fda06b1e06e19ad3758adc0abdc3d`）、`build-info.txt`、`xctest-results.log`、`integration-test.log`。
  - `fidelune-ios-symbols`（artifact id 18252116818）：38,551,879 B，API digest `sha256:76c41dbf68987e4eeef5395135b9e58b4c897bfaebb59f51dc7a94fee1eb7dc3`；内含 `fidelune-dsyms.zip` 38,551,729 B（SHA-256 `5be21e2cdc30039e1145eed57b569b546282280c08ac220180e9ce008df4319e`）。

## 验收对照（已实测 / 单元注入 / 待真机）

| 验收项 | 结论 | 证据与边界 |
| --- | --- | --- |
| 双端生成编译 | 已实测 | `generate_bridge.sh` 重跑零差异；CI 模拟器 Debug 构建 + Mac Release 归档均通过 |
| 真实往返及错误可辨 | 已实测 | 模拟器集成测试 2 项真实 Pigeon 通道往返；`invalidPath`/`malformedInput` 可辨且携带 `retryable` 与 `requestId`；XCTest 覆盖 wire 格式与请求校验 |
| 「文件」可见与原件导出 | 配置已实测；系统界面待真机 | Release IPA `Info.plist` 两个键为 true，`Documents/Music` 为唯一音乐根且真实落盘；「文件」App 实际显示与导出操作需真机 K1 复核 |
| Music 排除整机 iCloud 备份 | 属性已实测；真实整机备份行为待真机 | `isExcludedFromBackup(musicRoot)=true` 在 XCTest 与模拟器布局中实测，staging 目录同样排除；整机 iCloud 备份结果需真机 K1 复核 |
| 私有区首次解锁保护 | 属性与模拟器继承已实测；真机锁屏待 K1 | 设置 `completeUntilFirstUserAuthentication` 并新建探针实测继承；未首次解锁访问拒绝需真机 K1 复核 |
| 拒绝越根/符号链接/NUL/卷前缀 | 已实测 | XCTest + 模拟器集成测试正反用例（见上）；NUL 输入被宿主拒绝，仅回传错误文本以 `\0` 可见转义 |
| 规范化碰撞 | 逻辑已单测；端到端待兼容卷复核 | `MusicPathGuard.matchExistingEntry` 注入 `[NFC, NFD]` 同目录双条目断言抛 `conflict`；APFS 归一化不敏感，模拟器无法落盘双条目 |
| 保留实际拼写 | 已实测 | 模拟器写 NFD `cafe\u0301.flac`，NFC 查询返回 `relativePath` 为 NFD 原拼写、`normalizedPath` 为 NFC |

## 遗留、未测与待真机

- 待真机（归 K1，本卡无设备条件）：Files App 实际可见与原件导出；整机 iCloud 备份是否确实不含 `Documents/Music`；真机首次解锁前私有区不可读的保护生效；系统真实后台任务过期回调路径（模拟器只验证 begin/end/幂等与过期兜底入口，XCTest 直测 `handleDrainExpiration`）；`protectedDataDidBecomeAvailable/WillBecomeUnavailable` 由系统真实锁屏触发的事件；`documentIdentifier` 真机非空（P1-T3 FT-01 已证可用，模拟器返回 nil，模型字段可选）。
- 规范化碰撞端到端需在大小写/归一化敏感卷（外置或网络卷，非应用沙盒 APFS）复核；后续 D12/D13 扫描接入时一并复测。
- NUL 路径回显：Dart→Swift 可传 NUL，Swift→Dart 平台编码在 NUL 截断；宿主词法拒绝不受影响，`BridgeFailure.pigeonError` 仅对回传错误文本把 NUL 替换为可见 `\0`，消费方不得把转义串当原始路径使用。
- `integration_test` 作为 `dev_dependency` 引入后，Flutter 3.44 iOS 暂不裁剪 dev_dependency 插件（flutter#163874），Release IPA 会链接 inert 的 `IntegrationTestPlugin`；属上游行为，真机签装/发布前待上游修复或移除该测试入口（届时同步移除 CI 集成步骤依赖）。
- `MusicRootWatcher` 仅提供前台粗粒度提示，不实现后台监听、合并队列或扫描（G1/R-07）；由 D12/D13/D46/D47 接入。
- 业务消费者接线：D03 用 `initializeSandboxLayout` 的 `databasePath` 与布局；D04 用短后台任务与保护数据事件；D12/D13 用 `inspectFileIdentity`、路径守卫与 `MusicRootWatcher`；D16 用 `artworkCachePath`/保护等级；D46/D47 用 staging/`tmpJobsPath`、后台任务与原件分享；D20 用生命周期事件。
- 代码交付提交 `414e169` 已通过 run 9；本交接文档与计划状态更新为随后文档提交（`docs/**` 不在工作流触发路径内，不改变已绿灯代码）。

## 下一 ID

D03（Drift 初始库与投影基础）。未到达检查点 K1（需 D01～03、D05～08、D10）。

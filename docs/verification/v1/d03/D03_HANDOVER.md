# D03 Drift 初始库与投影基础 · 交接记录

**状态　通过（真机加载与 compile_options 待 K1 复核）**　·　基线 `8b91607`（V1-Implementation）→ 代码交付 `e6bd82a`　·　下一项 D05

本卡只交付 Schema v1 初始库、冻结 DDL 快照、系统收藏、约束与搜索投影触发器，以及 Drift 单写 + 短读池基础。不含打开故障分类、逐版迁移、维护与后台排空（D04）。

## 交付入口与可复用接口

| 范围 | 入口 | 说明 |
| --- | --- | --- |
| 冻结 DDL 快照 | `app/lib/data/db/schema_v1.dart` | `schemaVersionV1 = 1`；`schemaV1Ddl` 逐字取自 A §7「Schema v1」（480 行）。单测读取架构文档比对，禁止改字。 |
| 结构快照 | `app/test/data/db/schema_v1_snapshot.json` | 由冻结 DDL 生成的 95 个非 FTS 影子对象（29 表含 `search_docs_fts`、60 索引、5 触发器、1 视图）、4 个 FTS 影子表名、`user_version=1` 与 `sys_favorites` 初始行。用于回归对比。 |
| 数据库入口 | `app/lib/data/db/fidelune_database.dart` | `FideluneDatabase.open({databasePath, tempDirectory})`；`readPoolSize = 2`、`busyTimeoutMs = 5000`。`onCreate` 在 Drift 事务内执行 `schemaV1Ddl`，Drift 随后写入 `user_version=1`；`onUpgrade` 暂抛 `UnsupportedError`（D04 接逐版迁移）。 |
| 依赖 | `app/pubspec.yaml`、`app/pubspec.lock` | 新增直接依赖 `drift 2.34.4`、`drift_flutter 0.3.1`、`sqlite3 3.5.2`；未添加 `sqlite3_flutter_libs` 直接依赖。锁文件 SHA-256 = `55272290fff1a60f1dce5e369f12f71dac3c2bb005c13e15b5684163563691bf`。 |
| 单测（Windows/macOS 宿主） | `app/test/data/db/fidelune_database_test.dart`（6）、`schema_v1_test.dart`（7）、`database_test_support.dart` | 真实临时文件库；打包库版本/架构/compile_options、PRAGMA 角色、系统收藏与重复初始化、FTS trigram 触发器与一致性校验、RETURNING、跨连接读写/回滚、DDL/视图/索引/触发器/约束/外键动作对比。 |
| iOS 模拟器集成测试 | `app/integration_test/database_test.dart` | 经真实 Pigeon `initializeSandboxLayout()` 取 `databasePath`/`tmpWorkPath` 打开库；校验版本/架构/compile_options、`Documents` 无 `.sqlite`、PRAGMA、trigram、RETURNING、跨连接与回滚、关闭重开不多建。 |
| 测试与 CI 入口 | `app/tools/run_ios_simulator_tests.sh`、`.github/workflows/v1-ios.yml` | 模拟器脚本追加运行 `database_test.dart`；Release 校验断言 `Runner.app/Frameworks/sqlite3.framework/sqlite3` 存在且 `lipo -archs = arm64`，build-info 增加 `sqlite_lib_archs`、`sqlite_lib_sha256`。 |

### 单写读池与连接配置

- `drift_flutter 0.3.1` 的 `driftDatabase` 未暴露 `readPool`，本卡用 `driftDatabase(name: 'fidelune_library', native: DriftNativeOptions(databasePath, tempDirectoryPath, setup))` 分别建立 1 个写连接与 2 个读连接，再用 drift 的 `MultiExecutor.withReadPool(reads: [2 读], write: 写)` 组合；等价于 drift 原生 `readPool: 2`（3 个后台 Isolate）。
- 写连接 `setup`：`busy_timeout = 5000` → `foreign_keys = ON` → `journal_mode = WAL` → `synchronous = FULL`。
- 读连接 `setup`：`busy_timeout = 5000` → `foreign_keys = ON` → `query_only = ON`（SQLite 层禁止写入）。
- 写入、事务与含 `RETURNING` 的语句由 `MultiExecutor` 固定路由到写连接；普通 `SELECT` 分流到读池。显式 `tempDirectoryPath` 使用 D02 布局的 `tmpWorkPath`，不触发 `path_provider` 临时目录查询。
- 不引入 `sqlite3_flutter_libs`：`sqlite3 3.5.2` 经 Dart Build Hooks 随包捆绑 SQLite（默认编译项含 `SQLITE_ENABLE_FTS5`、`SQLITE_DQS=0` 等，trigram 为 FTS5 内建分词器）。`drift_flutter 0.3.1` 传递引入的 `sqlite3_flutter_libs 0.6.0+eol`、`sqlcipher_flutter_libs 0.7.0+eol` 是无代码、无插件声明的占位包（仅阻止旧版 Flutter 构建脚本），不含原生库或 iOS Pod；未添加任何直接依赖或工程配置。

## 可复跑命令

Windows（正式工程根，Flutter 3.44.0 / Dart 3.12.0；本地 SDK 与 `PUB_CACHE` 为临时目录）：

```bash
cd app
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --no-pub
flutter test --no-pub
```

macOS CI（工作流内执行，macos-15-intel + Xcode 26.3）：

```bash
cd app
flutter pub get --enforce-lockfile
bash tools/generate_bridge.sh
git diff --exit-code -- lib/platform/generated ios/Runner/Platform/Generated
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --no-pub
flutter test --no-pub
bash tools/run_ios_simulator_tests.sh "$RUNNER_TEMP/v1"
# 步骤：flutter build ios --simulator --debug --no-pub → xcodebuild test -only-testing:RunnerTests
# → simctl boot/bootstatus → flutter test integration_test/platform_bridge_test.dart integration_test/database_test.dart -d <sim> --no-pub
flutter build ipa --release --no-codesign --no-pub --build-number "$BUILD_NUMBER"
# 校验：无签名、arm64、Bundle ID/版本/构建号、Runner 与 dSYM UUID、Frameworks/sqlite3.framework/sqlite3 存在且 arm64
```

## 实测证据（2026-12-31）

### Windows 本地

- `flutter pub get --enforce-lockfile`：通过；`pubspec.lock` SHA-256 = `55272290fff1a60f1dce5e369f12f71dac3c2bb005c13e15b5684163563691bf`。
- `dart format --output=none --set-exit-if-changed lib test integration_test`：0 变更；`flutter analyze --no-pub`：`No issues found!`；`flutter test --no-pub`：`+22: All tests passed!`（原 9 项 + D03 新增 13 项）。完整输出见 [windows-test-local.log](windows-test-local.log)。
- 打包 SQLite 实测：`version=3.53.4`、`abi=windows_x64`、`source=2026-07-24 19:02:57 bf7c7f30031888f4e796e429ab3978879485813aaca6f641c7b33e4e09459bcc`；`PRAGMA compile_options` 含 `ENABLE_FTS5`、`DQS=0`、`TEMP_STORE=2`、`ENABLE_MATH_FUNCTIONS`、`ENABLE_RTREE`、`ENABLE_SESSION`、`ENABLE_DBSTAT_VTAB`、`DEFAULT_SYNCHRONOUS=2`、`THREADSAFE=1` 等，无 `OMIT_FTS5`。
- 测试覆盖要点：初建库 `sqlite_master` 与不经 Drift、直接用同一打包库执行文档 DDL 的内存参照完全一致（含 FTS 影子表），非影子对象与快照 JSON 一致，`PRAGMA integrity_check=ok`、`foreign_key_check` 空；`sys_favorites` 种子行及 `keep_favorites`/`lock_favorites` 触发器；各表 CHECK/NOT NULL/UNIQUE/部分唯一索引/FK RESTRICT/级联/SET NULL/延迟外键；`album_tracks` 视图原生归属与 `album_links` 合并；FTS 三触发器（INSERT/UPDATE/DELETE）同步与 `'integrity-check'`；`INSERT/UPDATE/DELETE ... RETURNING` 经写连接并对读连接可见；事务内未提交对读池与独立 `sqlite3` 连接不可见、提交可见、回滚不残留；写连接 `journal_mode=wal`/`synchronous=2`/`foreign_keys=1`/`busy_timeout=5000`/`query_only=0`，读连接 `journal_mode=wal`/`foreign_keys=1`/`busy_timeout=5000`/`query_only=1`；关闭重开 `user_version=1`、对象数不变、系统收藏仍为 1 条且已写数据保留。

### CI 运行记录

| 运行 | 提交 | 结果 | 关键观测 |
| --- | --- | --- | --- |
| run 10 [52886772647](https://github.com/SCUTLZH684/Fidelune/actions/runs/52886772647) | `e6bd82a` | **success** | 首次 D03 实现云构建一次通过：步骤 5 `flutter test` macOS 宿主 `22 tests passed`（`D03 evidence sqlite: version=3.53.4 abi=macos_x64 ... ENABLE_FTS5 ...`）；步骤 6 XCTest 9/9 `** TEST SUCCEEDED **`，模拟器集成测试 `3 tests passed`（D02 2 项 + D03 `database_test.dart`，日志 `D03 evidence ios sqlite: version=3.53.4 abi=ios_x64 objects=99 ... ENABLE_FTS5 ...`）；步骤 7/8 Release 归档校验通过（arm64，`sqlite_lib_archs=arm64`，`sqlite_lib_sha256=ad16d581884f371ff481a674caa0698617409b4b553ddc181add14fabc364ab3`）。 |

run 10 制品与追溯：

- 元数据：[build-info-e6bd82a.txt](build-info-e6bd82a.txt)（`commit=e6bd82abd358a5d35eb3e0ce566b03ddbf8d63df`、`run_id=52886772647 run_number=10`、`pubspec_lock_sha256=55272290...`、Flutter 3.44.0 / Dart 3.12.0 / Xcode 26.3 / iPhoneOS SDK 26.2 / `macos-15-intel` 镜像 `macos15 20261215.0925.1`、`archs=arm64`、`sqlite_lib_archs=arm64`、`sqlite_lib_sha256=ad16d581...`、Runner UUID `AB59EDFD-AE89-3393-A23A-F9CE9D18D6C3`）。
- 日志归档：[integration-test-e6bd82a.log](integration-test-e6bd82a.log)（含 D02/D03 模拟器日志与 `🎉 3 tests passed.`）、[xctest-summary-e6bd82a.txt](xctest-summary-e6bd82a.txt)（`Executed 9 tests, with 0 failures`、`** TEST SUCCEEDED **`）、[ci-run10-evidence.txt](ci-run10-evidence.txt)（步骤 5/6/7/8 关键行与制品摘要）。
- 制品（GitHub Actions run 10，保留 14 天；重取：`GET /repos/SCUTLZH684/Fidelune/actions/artifacts/<id>/zip` 带 token，或 workflow 页面下载）：
  - `fidelune-ios`（artifact id 18298979072）：7,282,255 B，API digest `sha256:b817d64d66d8827e27b006ee445c19e6960ce694289258ae7d16a9872cb62d7e`（Windows 下载后 SHA-256 一致）；内含 `fidelune-unsigned.ipa` 6,768,107 B（SHA-256 `dbc9fe45533c48eb268666c0447bc2a7a1dc8662a1f86b6b5788430ea40b1207`）、`build-info.txt`、`xctest-results.log`、`integration-test.log`。
  - `fidelune-ios-symbols`（artifact id 18298748215）：38,679,886 B，API digest `sha256:ddec83e866b40669c539bb7301be7825fbec2c65e35f0c68120d05a852297ced`。
- Windows 独立解包 IPA 复核：共 73 条目，含 `Payload/Runner.app/Frameworks/sqlite3.framework/sqlite3`（1,648,496 B，SHA-256 与 `sqlite_lib_sha256` 一致，fat Mach-O 含 arm64；CI `lipo -archs` 断言为 `arm64`）、`Info.plist`、`Runner`、`App.framework`、`Flutter.framework`。

## 验收对照（已实测 / 边界）

| 验收项 | 结论 | 证据与边界 |
| --- | --- | --- |
| 按冻结 DDL 落 schema 快照、初建、系统收藏、约束和搜索触发器 | 已实测 | `schema_v1.dart` 与架构文档逐字一致（单测读取文档断言）；初建库与独立执行文档 DDL 的参照库 `sqlite_master` 全量一致、与快照 JSON 一致；`sys_favorites` 种子行与保护触发器、5 个触发器（2 歌单保护 + 3 FTS 投影）均实测。 |
| drift_flutter + sqlite3 3.x Build Hooks | 已实测 | 直接依赖 `drift 2.34.4`、`drift_flutter 0.3.1`、`sqlite3 3.5.2`；Windows/macOS/iOS 模拟器/Release IPA 均实际装入 hooks 提供的 SQLite 3.53.4（`libsqlite3` 经 `sqlite3.framework`）。 |
| 单写、短读池初值 2、外键、WAL、FULL 和有界忙等待 | 已实测 | 3 个连接（1 写 + 2 读）经 `MultiExecutor.withReadPool` 组合；PRAGMA 按角色实测（写：WAL/FULL/外键/5000/query_only=0；读：WAL/外键/5000/query_only=1）；事务未提交对读连接不可见、提交可见、回滚不残留。 |
| 实际打包库读版本、架构及 compile_options | 已实测（真机待 K1） | Windows x64、macOS x64、iOS 模拟器 x64 均读到 `3.53.4`、对应 `Abi` 与完整 compile_options（含 `ENABLE_FTS5`、`DQS=0` 等）；Release IPA 内 `sqlite3.framework/sqlite3` 经 CI 断言 `lipo -archs=arm64` 且摘要记录。iPhone 真机装载与真机 compile_options 待 K1 复核。 |
| 执行 trigram MATCH、RETURNING、跨连接读写与回滚 | 已实测 | 单测与模拟器集成测试均覆盖：中文/英文 ≥3 字 trigram MATCH、UPDATE/DELETE 触发器同步、FTS `'integrity-check'`；`INSERT/UPDATE/DELETE ... RETURNING` 经写连接并读连接可见；写事务未提交隔离、提交可见、回滚不残留、独立原生连接交叉核对。 |
| 对比 DDL、视图、索引、触发器和约束行为 | 已实测 | `sqlite_master` 全量/快照对比；`album_tracks` 视图合并原生与 `album_links` 并随更新/删除变化；60 个索引含部分唯一索引生效；各表 CHECK/NOT NULL/UNIQUE、FK RESTRICT/级联/SET NULL/延迟外键（`pending_album_favorites` 提交时校验）均以正反用例断言。 |
| 重复初始化不多建 | 已实测 | 关闭后重开同一文件：`user_version=1`、`sqlite_master` 对象数不变、`sys_favorites` 仅 1 条、已有数据保留；Windows 与 iOS 模拟器集成测试均覆盖。 |
| 不引入 sqlite3_flutter_libs | 已实测（含传递占位说明） | `pubspec.yaml` 无 `sqlite3_flutter_libs` 直接依赖，无原生 Pod/库接入；`drift_flutter 0.3.1` 传递的 `sqlite3_flutter_libs 0.6.0+eol`/`sqlcipher_flutter_libs 0.7.0+eol` 仅含空声明 Dart 文件（无插件、无原生代码），实际 SQLite 来自 `sqlite3` 3.x Build Hooks。 |

## 遗留、未测与待真机

- 待真机（归 K1）：iPhone 真机上 `sqlite3.framework` 实际装载、真机 `sqlite_version()`/`compile_options` 与 arm64 设备运行；本卡已在 iOS 模拟器与 Release IPA 静态校验层面取得证据。
- D04 待接：`onUpgrade` 目前对任何版本变化抛 `UnsupportedError`，尚无打开故障分流（保护锁/权限/空间/BUSY/IOERR/版本）、维护独占、VACUUM INTO 校验清单、逐版迁移与后台排空；`busy_timeout=5000` 为固定有界值，按后台截止时间提前取消由 D04 接入。
- 页缓存、mmap 与并发数校准（A §7「按真机内存校准」）留待真机性能阶段；本卡仅按初值 `readPool=2` 落地。
- SQLite 二进制由 `sqlite3` 3.5.2 的 Build Hook 在构建时从 GitHub Releases 下载（包内置 SHA-256 校验）；本地与 CI 构建需网络。若后续发布准备要求离线可复现，可评估 `hooks.user_defines.sqlite3.source: source` 自编译并锁定源码，届时按 D07/发布卡处理。
- `drift_flutter 0.3.1` 无 `readPool` 参数，本卡组合 3 个 `driftDatabase` 连接实现 1 写 + 2 读（每个连接 1 个后台 Isolate）。若上游后续暴露原生读池参数，可简化为一处 `NativeDatabase.createBackgroundConnection(readPool: 2)`。
- 应用层假设单一 Drift 实例（A §1）；同一新库被两个实例并发首建的保护与打开故障由 D04 负责。
- 集成测试会在模拟器容器保留已初始化的 `Library/Application Support/Fidelune/library.sqlite`（CI 每次新容器；重复运行时重开既有库并清理探针行）。

## 下一 ID

D05（V3.2 样板与共用组件，依赖 D01 已就绪），按计划「首个混合包」推荐顺序 D01 → D02 → D03 → D05 → D06 → D07 → D08 → D10 推进，合包做 K1。D04（打开故障、迁移与后台排空，依赖 D03 已就绪）与 D17 可在原生构建等待期（如 D07/D08 交叉编译期间）先做，但不属于 K1 首件集合。未到达检查点 K1（需 D01～03、D05～08、D10；D01～03 已完成，尚缺 D05～D08、D10）。

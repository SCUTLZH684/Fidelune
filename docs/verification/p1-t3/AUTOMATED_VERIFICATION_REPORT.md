# Fidelune P1-T3 自动化验证报告与真机待测交接清单

此文保存真机测试前的 CI 取证与交接清单。2026-12-05 的实测状态与 FT-10 适用范围见[阶段 1 真机报告](../PHASE1_POC_REPORT.md#iphone-17-真机验收2026-12-05)与[补测独立分析](real-device-supplement/acceptance-analysis.md)。

- **对应方案**：[P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](../P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md)
- **验证分支**：`feat/p1-t3`
- **构建与测试提交**：`a368bf749f8f6f1fbda53a86a0fcf9eeb42eb44f`（含 `9692955` FT-09 逐文件 SHA-256 升级基线修复 + `a368bf7` 诊断 JSON 非转义斜杠与结构化校验）
- **CI 运行**：GitHub Actions [`47347707552`](https://github.com/SCUTLZH684/Fidelune/actions/runs/47347707552)（`macos-15-intel` / macOS 15.7.9 / Xcode 26.3 `17C529` / iPhoneOS SDK 26.2 / Flutter 3.44.0 / Dart 3.12.0）
- **原始佐证**：[build-info.txt](build-info.txt) · [xctest-summary.txt](xctest-summary.txt)

> **真实性边界声明**：本报告严格区分「已在 Windows / macOS CI / iOS Simulator 自动化验证通过的结论」与「必须在 iPhone 17（iOS 27.2.1）真机人工/引导实测的系统行为（标注 `[待真机验证]`）」，不将模拟器或静态检查结果冒充为真机通过。

> **⚠️ 真机验收重要前置要求（FT-09 基线升级）**：新版 `Build 1` 与 `Build 2` 已将 FT-09 升级前快照升级为 **v2 逐文件 SHA-256 完整映射**（持久化至 `Library/Application Support/Fidelune/diagnostics/ft09-upgrade-baseline.json`）。**必须使用本次交付的新版 `Build 1` 重新开始真机验收；旧版 `Build 1` 保存的升级前快照仅记录文件数量、缺少逐文件 SHA-256 基线，不能用于新版 FT-09 验收（新版 `Build 2` 启动后会明确判定为失败并标记 `legacy_baseline_missing_hashes`）**。

---

## 1. 自动化验证结果总览

| 验证层 | 执行环境 | 结果 | 关键量化指标与结论 |
| --- | --- | --- | --- |
| Python 素材生成器单元测试 | Windows (Python 3.14) & macOS CI (含 `ffmpeg`) | **PASS** | 100% 确定性生成、清单 SHA-256 校验通过、`trackD` 与 `trackD_same_size_diff_song.wav` 逐字节等长、500 个 4044 B 微型 WAV 与 588 样本 CDDA 对齐 CUE 核验通过。 |
| Flutter 依赖锁定、静态分析与 Widget 测试 | macOS CI (Flutter 3.44.0) | **PASS** | `flutter pub get --enforce-lockfile`、`flutter analyze --no-pub` 0 告警、`test/p1_t3_ui_test.dart` 通过（含删除原始文件二次确认防线：取消不触发删除，确认后才传 `confirmed=true`）。 |
| Xiph `libFLAC 1.5.0`（BSD-3-Clause）交叉编译与符号校验 | macOS CI (Xcode 26.3) | **PASS** | 源码包 SHA-256 固定校验通过；成功产出 `ios-arm64` + `ios-arm64_x86_64-simulator` 双切片静态 `Flac.xcframework`，编解码与元数据符号齐全。 |
| iOS Simulator `RunnerTests`（`FT-01`～`FT-09` + 极简引导编排端到端） | macOS CI iOS Simulator | **PASS（15/15，0 失败，207.450 s）** | 覆盖单根目录、备份排除、四维身份、零重复识别、同名专辑隔离、同字节覆写防误关联、四类文件操作、相对路径导出/恢复、WAV/FLAC/ALAC CUE 逐样本无损拆分与合并、500 文件中断恢复、封面去重、5 轮零膨胀回归、一键引导引擎与报告持久化，以及 **6 项 FT-09 覆盖升级逐文件 SHA-256 完整性回归测试**。 |
| 未签名 Release IPA 归档与 Windows 完整性复核 | macOS CI + Windows 本机 | **PASS（Build 1 & Build 2）** | 均验证为纯 `arm64`（Mach-O `0xfeedfacf`）、无 `Runner.app/_CodeSignature` 与 `embedded.mobileprovision`、dSYM UUID 匹配、`UIFileSharingEnabled=true`、`LSSupportsOpeningDocumentsInPlace=true`、`UIBackgroundModes=[audio]`，Windows 复核 SHA-256 与 CI `build-info.txt` 完全一致。 |

---

## 2. `FT-01`～`FT-10` 逐项验证与真机待测状态

| 编号 | 自动化验证结果（iOS Simulator / Flutter / Python） | iPhone 17 真机状态 | 量化证据与待真机核验重点 |
| --- | --- | --- | --- |
| `FT-01` | **PASS**（`testFT01` 17.332 s） | `[待真机验证]` | 模拟器证实：`Documents/Music/` 已设 `isExcludedFromBackup == true`、`Documents/` 无内部 `.sqlite`/日志泄漏、坏 FLAC 与 0 字节文件安全跳过（`errorsCount == 2`）、扫描前后全量音频 SHA-256 100% 一致、容器外拷贝 Audio 字节 `= 0 B`。真机须核验 iOS「文件」App 可见性、导入与完整导出体验。 |
| `FT-02` | **PASS**（`testFT02` 14.979 s） | `[待真机验证]` | 模拟器证实：两个同名「马勒第三交响曲」目录严格保持 2 个独立 `album_id`；多维分类按专辑聚合且专辑内仅返回匹配曲目；精确 `Int64` 字节存储；2 轮无变化重扫 `opens == 0`、`meta == 0`、`art == 0`、`RedundantParseRate == 0%`（含 `corrupt_unreadable` 墓碑防重复打开）；Track C 重打标签 `meta == 1` 且保 `track_id`；Track D 严格同字节覆写触发 `replaced_conflict`（防误关联）。真机须实测 APFS `fileResourceIdentifier` / `documentIdentifier` / `generationIdentifier` 稳定性（`R-02`）。 |
| `FT-03` | **PASS**（`testFT03` 8.428 s + Widget 测试） | `[待真机验证]` | 模拟器证实：移动物理文件自动重绑 `relative_path`（`meta == 0`、保 `track_id`/`album_id`/收藏）；移动逻辑索引 0 物理文件改动；从曲库移除保留原文件且重扫不擅自回流、支持显式重新加入；删除原文件未确认即拒绝、确认后物理删除。真机须实测经「文件」App 外部改名移动的体验。 |
| `FT-04` | **PASS**（`testFT04` 7.428 s） | `[待真机验证]` | 模拟器证实：导出严格以 `Music/` 为根相对路径、零容器绝对路径泄漏；清库恢复 100% 精确还原单曲收藏与歌单顺序（含 CUE 整轨曲目）；外部改名移走后恢复预检如实报告 `unmatched=1` 且 0 误关联。真机须实测「文件」App 分享导出与选文件导入。 |
| `FT-05` | **PASS**（`testFT05` 解析 73.919 s + 拆分合并 8.690 s） | `[待真机验证]` | 模拟器证实：CUE 多编码（UTF-8/UTF-16/GB18030/Shift-JIS）、`INDEX 00` 前导间隙、非 CDDA 舍入标记；1 文件多曲目；未拆分整轨单曲物理移动/删除均被 `CUE_SPLIT_REQUIRED` 拦截；`insufficient_space` 与 `checksum_mismatch` 故障注入均安全回滚保原件且 `tmp == 0 B`；**WAV、FLAC（`libFLAC 1.5.0`）、ALAC 三种无损格式拆分与重新合并均实现 `frameDelta == 0`、PCM SHA-256 100% 逐样本一致、旧状态文件互斥删除、`tmp == 0 B`、`track_id` 及歌单收藏 100% 保留**。真机须复核大文件流式耗时与后台中断行为（`R-05`）。 |
| `FT-06` | 模块已实现，**未在模拟器伪造通过** | `[待真机验证]` | 锁屏 Data Protection 密钥锁定仅在设置锁屏密码的真实 iPhone 生效（`R-06`）。须在 iPhone 17 实测锁屏 >15 秒后 SQLite 查询与第 2 首新开读取，记录实际 `FileProtectionType`。 |
| `FT-07` | **PASS**（`testFT07` 6.124 s） | `[待真机验证]` | 模拟器证实：500 个 4 KB 微型 WAV（25 子目录）扫描在 30%（150 首）中断后数据库完好、**0 误标缺失**；续扫补齐剩余 350 首且前 150 首 0 重解析；500 首无变化重扫 `opens == 0`、`meta == 0`、`Stage A == 357 ms`；前台快照 Diff 增/删/改名检出率 100%。真机须实测 `NSFilePresenter` vs `DispatchSource` 后台事件对比（`R-07`）及播放并发回归。 |
| `FT-08` | **PASS**（`testFT08` 10.709 s） | `[待真机验证]` | 模拟器证实：3 首同封面 FLAC（原始 2000×2000 JPEG `5,049,110 B`）仅解码 1 次、`artwork/` 仅存 1 个缩略图 `146,531 B`（**节省 97.10%**）；5 轮连续无变化重扫 `opens/meta/art == 0`、`S_extra` 增量 ≤ 64 KB、`tmp == 0 B`；一键清缓存后 `Caches == 0 B`、音频与 SQLite 100% 完好且缩略图可按需干净重建。真机须对照 iOS「设置 → iPhone 储存空间」截图核对。 |
| `FT-09` | **PASS（逻辑与持久化 6/6 XCTest 通过）**；已构建同 Bundle ID 新版 `Build 1` & `Build 2` | `[待真机验证]` | 模拟器 6 项 XCTest 全数通过：① `testFT09_UpgradeIntegrityExactMatch`（7.473 s，含音频与 `.cue` 完全一致通过）；② `testFT09_UpgradeIntegritySameCountContentModified`（6.710 s，文件数量及字节数均不变但内容被修改 -> 准确判失败并输出 `content_changed` 与具体相对路径/哈希）；③ `testFT09_UpgradeIntegrityAddedRemovedAndRenamed`（8.559 s，同时检出 `files_added`、`files_removed`、`path_changed`、`content_changed`）；④ `testFT09_UpgradeIntegrityFileCountChangedWhileDatabaseDigestUnchanged`（5.995 s，数据库未变但磁盘增删文件 -> 准确报 `files_added` 而非误报 `database_changed`）；⑤ `testFT09_UpgradeIntegrityEmptyLibraryAndCrossRestartBaselinePersistence`（8.507 s，空曲库与有曲库跨关闭重开持久化 + 纯数据库变化检出 `database_changed`）；⑥ `testFT09_UpgradeIntegrityRejectsLegacyBaselineWithoutFileHashes`（6.279 s，旧版无逐文件哈希基线拒绝假通过并报 `legacy_baseline_missing_hashes`）。真机须**使用新版 Build 1 从头运行**，再通过 Sideloadly 同免费 Apple ID 覆盖安装新版 `Build 2`，并核查系统「卸载 App（Offload）」入口在免费侧载下是否可见（`R-01`）。 |
| `FT-10` | App 面板含操作与安全提醒 | `[待真机验证]` | 须在 iPhone 17 实测同签名团队临时独立 Bundle ID（`fideluneP1t3Iso`）容器隔离，以及 Delete App 后容器清空而外部导出副本完好（`R-08`，严禁触碰 Build 20）。 |

---

## 3. 风险台账（`R-01`～`R-08`）当前收敛状态

| 风险 | 当前状态 | 说明 |
| --- | --- | --- |
| `R-01` 免费侧载 Offload 入口 | `[待真机验证]` | 由 `FT-09` 真机实测确认是否显示入口，不预作假设。 |
| `R-02` APFS 属性键稳定性 | `[部分收敛 / 待真机验证]` | 代码已实现 Tier-1（`fs_resource_id`/`document_id` 零打开重绑）+ Tier-2（`partial_content_hash` / `full_content_hash` 歧义升级）兜底，待真机「文件」App 实测原始键值。 |
| `R-03` FLAC 无损编码器依赖 | **已工程闭环（模拟器实测通过）** | 引入 Xiph 官方 **`libFLAC 1.5.0`（BSD-3-Clause）** 静态 XCFramework，与 WAV（纯 Swift 流式 RIFF）及 ALAC（CoreAudio `ExtAudioFile`）并列实现全无损拆分与合并，无 GPL/LGPL 分发限制。 |
| `R-04` CUE 规范边界与非 CDDA 精度 | **已工程收敛（待阶段 2 冻结细则）** | `CueParser` 已支持 UTF-8/UTF-16/GB18030/Shift-JIS、`INDEX 00` 解析与非 CDDA 舍入标记 `nonCddaRoundingApplied`；真实杂乱 CUE 兼容策略将在阶段 2 正式冻结。 |
| `R-05` 大文件转换空间与中断 | **已工程实现（待真机压测）** | 已落地 `1.2× + 100 MB` 空间预检、常量内存单遍流式处理、`tmp/fidelune-work/` 临时隔离、失败回滚与启动清扫孤儿临时目录；待真机大整轨切后台验证。 |
| `R-06` 锁屏 >15s `FileProtectionType` | `[待真机验证]` | 已对 `Application Support` / `Caches` / SQLite（含 `-wal`/`-shm`）显式设置 `.completeUntilFirstUserAuthentication`；外部经「文件」App 拷入音频的实际保护级别待 `FT-06` 真机落盘。 |
| `R-07` 前台目录监听漏报 | `[待真机验证]` | 已同时落地 `NSFilePresenter`、`DispatchSource` 与前台 Stage A 增量快照，待 `FT-07` 真机对照后定案。 |
| `R-08` Delete App 销毁容器风险 | `[待真机验证]` | 已提供双向「文件」App 完整导出及 `Music/` 相对路径歌单/收藏导出恢复，待 `FT-10` 真机闭环取证。 |

---

## 4. 最终交付未签名 IPA 核验记录

两份制品均产出自提交 `a368bf7`（FT-09 逐文件 SHA-256 升级校验修复版）/ CI 运行 `47347707552`，逻辑完全一致仅构建号分别为 `1` 和 `2`，保持原有 Bundle ID 与覆盖升级关系；已在 Windows 端完成 ZIP 完整性、Mach-O 架构（`arm64`）、无签名状态、`Info.plist` 键值及 SHA-256 复核：

| 文件名 | 版本 / 构建号 | Bundle ID | 字节数 | Runner UUID | SHA-256 |
| --- | --- | --- | ---: | --- | --- |
| `Fidelune-P1T3-Build1-unsigned.ipa` | `0.1.0 (1)` | `io.github.scutlzh684.fideluneP1t3` | `6,746,837` | `F1CFF3AC-686D-3988-A8BB-F396D239A715` | `57eb67ed4092788cd33c4a2d315e0b5a08b3df3eba1a2061523ec4d25e621b30` |
| `Fidelune-P1T3-Build2-unsigned.ipa` | `0.1.0 (2)` | `io.github.scutlzh684.fideluneP1t3` | `6,746,837` | `9AB3C1FC-F4E6-3188-A7E2-2F0F646F3A67` | `10fe4c361df98a5da579878ffd6784e760a58fdc5cf8493cb162d1d01c4c13d3` |

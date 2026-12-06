# Fidelune P1-T3 专项补充真机验收方案与自动化验证记录

- **目标阶段**：补齐 P1-T3 真机收尾项（`FT-06` 外部文件锁屏读取、`FT-07` 外部新增文件检测、`FT-10` 容器隔离与删除重装恢复），不重测已通过的 `FT-01`～`FT-09` 完整流程。
- **开发分支**：`feat/p1-t3`
- **构建提交**：`e9d35d633ffef8ec14e8bb5e85ece8720913a0f7`（基于 `2e8d7ca` 专项补测实现）
- **CI 运行**：GitHub Actions [`47495713950`](https://github.com/SCUTLZH684/Fidelune/actions/runs/47495713950)（`macos-15-intel`，全部 16 步 `success`）
- **原始佐证**：[supplement-build-info.txt](supplement-build-info.txt) · [supplement-xctest-summary.txt](supplement-xctest-summary.txt)

> **证据范围**：此文记录补测设计与 CI / iOS Simulator 验证。真机执行范围和签收见[阶段 1 真机报告](../PHASE1_POC_REPORT.md#iphone-17-真机验收2026-12-05)及[补测独立分析](real-device-supplement/acceptance-analysis.md)。

---

## 1. 专项补充测试设计（独立 Bundle ID 并存隔离）

为在不触碰、不覆盖手机上现有 `Fidelune P1-T3`（Build 2，`io.github.scutlzh684.fideluneP1t3`）及正式播放器 `Build 20` 的前提下完成闭环验证，本补充包采用独立 Bundle ID 与专用引导流程：

- **独立包标识**：`io.github.scutlzh684.fideluneP1t3Iso`（桌面显示名 `Fidelune 补测`，版本 `0.1.0 (1)`，`FideluneAppMode = supplemental`）。
- **核心实现**：
  - [SupplementalVerificationCoordinator.swift](../../../spikes/p1-t3/ios/Runner/FileAccess/SupplementalVerificationCoordinator.swift)：高封装补测状态机、外部音频零写入保护、删除前双文件恢复包导出（标准 `Music/` 相对路径歌单 + 含逐文件 SHA-256 与前半段证据的恢复检查点）、重装后空容器核验与逐文件 SHA-256 / 歌单收藏严格恢复比对。
  - [supplemental_verify_page.dart](../../../spikes/p1-t3/lib/supplemental_verify_page.dart)：极简中文 5 步引导界面，全程隐藏 FT 编号、API、哈希与原始日志。
  - [AppDelegate.swift](../../../spikes/p1-t3/ios/Runner/AppDelegate.swift) & [DiagnosticsReporter.swift](../../../spikes/p1-t3/ios/Runner/FileAccess/DiagnosticsReporter.swift)：补测模式独立初始化（不写入标准模式 `guided-session.json`）、系统分享导出与 `UIDocumentPicker` 多选恢复导入、删除前后证据合并并统一导出 `p1-t3-supplement-report.md` / `.json` / `.jsonl`。

### 三项真机补测目标与防伪造边界

1. **独立容器隔离与删除恢复（`FT-10`）**
   - 首次启动自动核验自身 `Documents/Music/` 与 SQLite 为全新空容器（0 音频、0 曲目、0 歌单、无内部文件泄漏、`isExcludedFromBackup == true`），人工确认与现有 Build 2 / Build 20 并存互不干扰。
   - 删除前导出 `Fidelune-补测歌单备份.json`（仅 `Music/` 相对路径）与 `Fidelune-补测恢复检查点.json`（含全量 `relative_path -> SHA-256` 基线及前序 `FT-06` / `FT-07` / `FT-10-ISOLATION` 证据）到容器外目录，并由用户在「文件」App 复制 `Music/` 备份到容器外。
   - 删除「Fidelune 补测」并重新安装同一补测 IPA 后，首页点击「我已删掉重装，继续恢复验证」：先自动锁定新容器为空的实证，再由用户放回音频并选择外部恢复文件，严格比对每首音频的 SHA-256 与歌单/收藏 100% 匹配，最后合并前后证据一键导出统一完整报告。
2. **外部拷入音频锁屏读取（`FT-06` 闭合 `R-06`）**
   - 补测应用**绝不向 `Documents/Music/` 写入任何音频**，也**绝不修改 `Documents/Music/` 内文件的 `FileProtectionType`**。
   - App 仅在 `tmp/` 临时生成 3 首合成 WAV（2 首 22 秒 + 1 首 5 秒），通过系统分享由用户保存到「文件」App 容器外目录后立即清空 `tmp/`；再由用户通过苹果「文件」App 真正复制 2 首 ≥ 18 秒音频到 `Fidelune 补测/Music/`。
   - 锁屏后严格要求 `lock_elapsed_sec >= 15.0`、锁屏态 SQLite 查询成功且第 2 首外部拷入音频新打开并完整读完才判 `PASS`；时长不足 15 秒判 `INCOMPLETE_LOCK_WINDOW` 允许重试；若系统因保护等级拒绝读取则如实判 `FAIL` 并记录原始 `FileProtectionType` 与错误码。
3. **外部新增文件检测（`FT-07` 闭合外部新增子项）**
   - 在初始扫描后开启 `NSFilePresenter` + `DispatchSource` 监听，由用户在「文件」App 再复制 1 首新音频到 `Fidelune 补测/Music/`。
   - 增量扫描严格要求 `filesAdded >= 1`、既有文件全部跳过、`fileContentOpens == filesAdded`、`metadataParseCount == filesAdded`、`RedundantParseRate == 0.00%`。

---

## 2. 自动化验证结果（CI Run `47495713950`）

| 验证项 | 结果 | 说明 |
| --- | --- | --- |
| Python 素材生成器单元测试 | **PASS** | 确定性生成与清单核验通过 |
| Flutter `analyze` + Widget 测试 | **PASS（2/2）** | `flutter analyze` 0 告警；标准向导测试 + 新增补测界面测试（无术语检查 + 首次全流程 + 重装恢复流程）全部通过 |
| `libFLAC 1.5.0` 静态库符号核验 | **PASS** | `ios-arm64` 与模拟器双切片符号齐全 |
| iOS Simulator `RunnerTests` | **PASS（18/18，0 失败，175.176 s）** | 既有 15 项全通过，新增 3 项补测用例全通过：① `testSupplementFlow_IsolationExternalAddBackupDeleteReinstallAndExactRestore`（模拟真实删容器重装、外部恢复与统一报告合并，3.238 s）；② `testSupplementFlow_PostReinstallRestoreDetectsTamperedOrMissingAudio`（缺文件/篡改内容准确判 FAIL，4.632 s）；③ `testSupplementFlow_RejectsTooShortExternalAudioForLockScreen`（短于 18 秒外部音频拦截，0.201 s） |

---

## 3. 交付未签名 IPA 核验信息

已在 CI 与 Windows 本机双重核验 ZIP 完整性、Mach-O 64-bit `arm64`、未签名状态、`Info.plist` 键值及 SHA-256：

| 字段 | 实测核验值 |
| --- | --- |
| 文件名 | `Fidelune-P1T3-Supplement-unsigned.ipa` |
| Bundle ID | `io.github.scutlzh684.fideluneP1t3Iso` |
| 显示名称 | `Fidelune 补测` |
| 版本 / 构建号 | `0.1.0 (1)` |
| 运行模式 | `supplemental` |
| 架构 / 签名状态 | `arm64` / 未签名（无 `embedded.mobileprovision` 与 `Runner.app/_CodeSignature`） |
| 字节数 | `6,780,380 B` |
| Runner UUID | `F4B0932E-8EDF-33E8-868A-809F8DA441BF` |
| **SHA-256** | `bed793cae899df2bedda77cec5aafd399f0e3205f5e574b91817d0854f45a488` |

---

## 4. 真机执行状态与安全守则

- **真机状态**：FT-06 外部拷入锁屏读取及 FT-07 外部新增文件检测通过。G1 接受 FT-10 `PASS (Scoped)`，覆盖双应用隔离和删除重装恢复，三应用并存为 `NOT TESTED / N/A`。 [补测独立分析](real-device-supplement/acceptance-analysis.md)
- **安全守则**：在 Sideloadly 安装本包时保持默认独立 Bundle ID，切勿覆盖手机上已有的 `Fidelune P1-T3`（Build 2）或正式播放器 `Build 20`；执行删除步骤时**仅删除「Fidelune 补测」**。

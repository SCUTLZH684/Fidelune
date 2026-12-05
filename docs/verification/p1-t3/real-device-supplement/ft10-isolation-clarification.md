# FT-10 真机容器隔离补充说明（测试者澄清与范围界定）

- **记录日期**：`2026-12-05`
- **对应归档目录**：`docs/verification/p1-t3/real-device-supplement/`
- **关联原始报告（原样保留，未作任何修改）**：
  - [p1-t3-supplement-report.md](p1-t3-supplement-report.md)
  - [p1-t3-supplement-report.json](p1-t3-supplement-report.json)
  - [p1-t3-supplement-diagnostics.jsonl](p1-t3-supplement-diagnostics.jsonl)
- **关联同步修订分析**：[acceptance-analysis.md](acceptance-analysis.md)

> **历史数据不可变声明**：App 端原始导出的 `.md` / `.json` / `.jsonl` 三份文件均按实机导出原样留存（仍保留原始记录 `ft10_coexist_with_build2_and_build20 = unsure`、`FT-10-ISOLATION = FAIL`、`FT-10 = FAIL`），不做篡改或事后改写。本文件作为独立补充说明，仅如实记录测试者对运行环境与实际测试范围的澄清，供独立复核与 `G1` 评审使用。

---

## 1. 背景澄清：免费开发者账号限制与主动卸载 `Build 20`

1. **免费开发者账号安装数量限制**：
   - 本次真机验收使用免费 Apple 开发者账号经 Sideloadly 签装。受免费账号可同时签装的侧载应用数量限制，同一部 iPhone 上**无法同时安装三个侧载测试应用**（即无法同时保留 `P1-T2 Build 20`、`P1-T3 Build 2` 与 `P1-T3 Supplement`）。
2. **主动卸载 `P1-T2 Build 20` 的原因**：
   - `P1-T2 Build 20` 已完成其主要音频验收目标，当前不再需要常驻测试机；为腾出签装名额以安装 `Fidelune P1-T3 Supplement` 补测版，测试者在安装补测版之前**主动卸载了 `P1-T2 Build 20`**。
3. **本轮真机实际并存的应用组合**：
   - `Fidelune P1-T3 Build 2`（Bundle ID：`io.github.scutlzh684.fideluneP1t3.YVH7RXG9RB`）
   - `Fidelune P1-T3 Supplement` 补测版（Bundle ID：`io.github.scutlzh684.fideluneP1t3Iso.YVH7RXG9RB`）
4. **原始报告中 `unsure` 的真实成因**：
   - 补测 App 引导页将两项对象合并在单一人工观察项中：`ft10_coexist_with_build2_and_build20`（「原测试版与正式播放器未被覆盖、数据完好并存」）。
   - 因为 `Build 20` 已被测试者提前主动卸载，现场无法满足「Build 2 与 Build 20 同时存在」的三应用并存观察条件，测试者遂在 `2026-12-05T11:52:57Z` 将该项从默认 `pass` 主动改选为 `unsure`（无法判断）。
   - 该 `unsure` 选择随后按代码规则（`SupplementalVerificationCoordinator.swift`）自动触发 `isolation_passed = false` 与 `failure_categories = ["isolation_failed"]`，使 `FT-10-ISOLATION` 与 `FT-10` 在原始报告中均记为 `FAIL`。
   - **该记录并非观察到容器覆盖、数据互串或隔离故障**。

---

## 2. 两个必须严格区分的客观事实

为避免混淆已验证范围与未验证范围，本补充说明将以下两项事实明确拆分为独立条目：

| 区分维度 | 客观事实 | 证据来源与属性 | 独立状态 |
| --- | --- | --- | --- |
| **事实 A：`Build 2` 与 `Supplement` 双应用独立容器隔离** | 同一免费签名团队（后缀 `.YVH7RXG9RB`）下，两个不同 Bundle ID 应用（`fideluneP1t3` 与 `fideluneP1t3Iso`）在真机上同时并存；`Supplement` 首次启动自动核验为全新空容器（0 音频、0 曲目、0 专辑、0 歌单、无内部文件泄漏、`music_excluded_from_backup = true`），「文件」App 可见独立补测目录且 `Music` 为空；`Build 2` 工作正常，未被覆盖或破坏。 | ① **真机自动遥测**：`isolation_empty_container_check`（`09:24:04Z`）、独立 Bundle ID 后缀比对；<br>② **真机实时人工观察**：`ft10_isolated_files_app_folder = pass`（`11:52:57Z`）；<br>③ **测试者事后人工澄清**：确认 `Build 2` 未被覆盖或破坏且运行正常（无 `Build 2` 侧事后二次自动导出快照）。 | **`PASS`（按实际双包并存范围确认）** |
| **事实 B：`Build 20` 参与的三应用并存验证** | `P1-T2 Build 20` 在安装 `Supplement` 前已被主动卸载，**未参与本轮并存测试**。 | 测试者事后澄清（对应原始报告 `ft10_coexist_with_build2_and_build20 = unsure`）。 | **`NOT TESTED / N/A`（未测试，不计作通过）** |

---

## 3. `FT-10` 隔离与整体验收结论修订

对照 [P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](../../P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md) 中 `FT-10` 的核心技术验收标准（「同签名团队下不同 Bundle ID 容器 100% 隔离、互不污染；Delete App 后容器内全部媒体与索引一并清除，外部导出音乐与歌单文件 100% 无损保留」）：

1. **原始 App 导出结论（保留原状）**：`FT-10-ISOLATION = FAIL`、`FT-10 = FAIL`（`failure_categories: ["isolation_failed"]`）。
2. **人工复核修订结论（限定实际测试范围）**：
   - **`FT-10-ISOLATION`（双应用隔离：`Build 2` + `Supplement`）**：**`PASS`（Scoped，实际测试范围通过）**；
   - **三应用并存（`Build 2` + `Build 20` + `Supplement`）**：**`NOT TESTED / N/A`（受免费账号侧载名额限制未执行，不宣称通过）**；
   - **`FT-10`（删除清空 + 重装空容器 + 3/3 音频 SHA-256 与歌单收藏恢复）**：**`PASS`**（见原始报告 `fresh_container_empty_after_delete = true`、`audio_exact_match = true (3/3)`、`favorites = 2/2`、`playlists = 1/1`、`playlist_items = 3/3`、`delete_manual_cleared = pass`、`delete_manual_backup_intact = pass`）；
   - **`FT-10` 修订后综合结论**：**`PASS (Scoped)`**——在实际执行的「同签名团队双应用独立容器隔离 + 删除重装恢复」范围内满足 `FT-10` 核心技术目标；原问卷所含三应用并存条件明确列为未测试。

---

## 4. 需透明披露的证据边界

- **无 `Build 2` 侧事后自动取证**：本澄清中「`Build 2` 工作正常、未被覆盖或破坏」系测试者事后人工确认，仓库中未留存删除/重装 `Supplement` 之后从 `Build 2` 再次导出的自动诊断报告或 `organization_digest` 复检快照。
- **不扩大解释范围**：本澄清仅解除因「三应用并存观察项勾选 `unsure`」引发的误判，不改变 `FT-06`、`FT-07` 及先前 `FT-01`～`FT-09` 的实测结果，也不掩盖原始报告中已记录的埋点留白（详见 [acceptance-analysis.md](acceptance-analysis.md)）。

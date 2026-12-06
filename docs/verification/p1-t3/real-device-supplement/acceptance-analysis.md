# Fidelune P1-T3 真机补充验收独立分析报告（含 FT-10 澄清修订）

- **分析日期**：`2026-12-05`
- **归档目录**：`docs/verification/p1-t3/real-device-supplement/`
- **依据的原始真机报告（均未篡改）**：
  - [p1-t3-supplement-report.md](p1-t3-supplement-report.md)（`1,858 B`，SHA-256 `7EB398F6376A07783699F1F6016D9B19D83C3404EAF835EC249B3508FA799B8A`）
  - [p1-t3-supplement-report.json](p1-t3-supplement-report.json)（`6,572 B`，SHA-256 `4F73DDD827C2E966CDF492628724772FADBF181B73289AC28658836D71DD7454`）
  - [p1-t3-supplement-diagnostics.jsonl](p1-t3-supplement-diagnostics.jsonl)（`5,716 B`，SHA-256 `E41E479B1A21AF2825A08BBC6A22742D847907E554C161EF3154A156F28F42A7`）
- **依据的独立补充说明**：[ft10-isolation-clarification.md](ft10-isolation-clarification.md)
- **对照的仓库工程与历史验收基线**：
  - [SUPPLEMENTAL_VERIFICATION_PLAN.md](../SUPPLEMENTAL_VERIFICATION_PLAN.md)
  - [supplement-build-info.txt](../supplement-build-info.txt)
  - [supplement-xctest-summary.txt](../supplement-xctest-summary.txt)
  - [build-1-to-2-device-acceptance/p1-t3-acceptance-report.json](../build-1-to-2-device-acceptance/p1-t3-acceptance-report.json)
  - [P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](../../P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md)

---

## 1. 证据来源严格分层

本分析严格区分四类证据，不将自动化模拟结果冒充真机通过，也不将事后人工澄清混同于实时程序遥测：

1. **CI / iOS Simulator 自动化验证（非真机证据）**：
   - 提交 `e9d35d633ffef8ec14e8bb5e85ece8720913a0f7`（GitHub Actions `47495713950`）产出未签名包 `Fidelune-P1T3-Supplement-unsigned.ipa`（`6,780,380 B`，`arm64`，Runner UUID `F4B0932E-8EDF-33E8-868A-809F8DA441BF`，未签名 Bundle ID `io.github.scutlzh684.fideluneP1t3Iso`，版本 `0.1.0 (1)`，`app_mode = supplemental`）。
   - `RunnerTests` 在 iOS Simulator 执行 `18/18` 通过（`175.176 s`，含 3 项补测流程单测）。
2. **真机程序自动采集遥测**：
   - 运行包 Bundle ID 为 `io.github.scutlzh684.fideluneP1t3Iso.YVH7RXG9RB`（Build `1`），团队后缀 `.YVH7RXG9RB` 与前次 Build 1→2 真机验收包 `io.github.scutlzh684.fideluneP1t3.YVH7RXG9RB` 一致，符合同免费 Apple ID 经 Sideloadly 签装特征。
3. **真机实时人工观察记录**：
   - 原始报告落盘的 4 条 `manual_observations`（3 条 `pass`，1 条 `unsure`）。
4. **测试者事后补充澄清（人工书面说明）**：
   - 见 [ft10-isolation-clarification.md](ft10-isolation-clarification.md)：说明因免费开发者账号 Sideloadly 安装槽位限制已于安装补测版前主动卸载 `P1-T2 Build 20`，本轮仅在机并存 `Build 2` 与 `Supplement`，且 `Build 2` 未被覆盖或破坏、运行正常。

---

## 2. 三项真机补测总结论（修订后）

| 用例 | 原始 App 导出状态 | 修订后独立验收结论 | 判定说明 |
| --- | --- | --- | --- |
| **`FT-06`**（外部拷入音频锁屏读取） | `PASS` | **`PASS`** | 真机实测完整闭环，闭合 `R-06` 风险。 |
| **`FT-07`**（外部新增文件检测子项） | `PASS` | **`PASS`**（附证据留白说明） | 外部新增识别、旧文件跳过、零重复解析、监听计数均满足门槛；原报告未直接落盘该次扫描 `errors_count` 原始值与监听事件明细（仅由源码门禁逻辑间接约束为 `0`）。 |
| **`FT-10`**（容器隔离 + 删除重装恢复） | `FAIL`（`FT-10-ISOLATION = FAIL`） | **`PASS (Scoped)`**（实际测试范围通过；三应用并存 **`NOT TESTED / N/A`**） | ① **双应用隔离（`Build 2` + `Supplement`）**：`Supplement` 自动空容器与独立目录实测通过，结合测试者事后澄清确认 `Build 2` 完好并存 → 按实际双包范围通过；<br>② **三应用并存（含 `Build 20`）**：因免费账号签装数量限制，测试者已提前主动卸载 `Build 20`，**未参与本轮测试，明确不记作通过**；<br>③ **删除清空与重装恢复**：自动空容器、人工观察、3/3 音频 SHA-256 及歌单收藏恢复均实测通过。原始导出 `FAIL` 文件原样保留。 |

---

## 3. 分项核实与关键实测数据

### 3.1 `FT-06`：外部拷入音频锁屏读取 → **`PASS`**

- **真实文件保护等级（真机自动采集）**：
  - `app_modified_music_file_protection = false`（源码核查证实 `SandboxLayoutManager` 与 `SupplementalVerificationCoordinator` 从未修改 `Documents/Music/` 或其中音频的 `FileProtectionType`）。
  - 经「文件」App 外部拷入的 2 首 22 秒 WAV 均由系统赋予 `NSURLFileProtectionCompleteUntilFirstUserAuthentication`：
    - `外部测试音频1.wav`：`3,880,932 B`，`22,000 ms`，`document_id = 921`，`mtime_ns = 1796471367953366272`（`2026-12-05T11:49:27.953Z`，与 `11:49:27Z` 从 `tmp/` 导出时间亚秒级吻合）；
    - `外部测试音频2.wav`：`3,880,932 B`，`22,000 ms`，`document_id = 922`，`mtime_ns = 1796471367979454976`（`2026-12-05T11:49:27.979Z`）。
  - `database_protection`、`database_wal_protection`、`artwork_cache_protection` 均为 `NSURLFileProtectionCompleteUntilFirstUserAuthentication`；`music_dir_protection = "unknown"`（APFS 目录项常态）。
- **锁屏窗口与真机锁屏态核验（真机自动采集）**：
  - 起播预检：`11:54:31Z`（`is_protected_data_available_now = true`）；
  - 锁屏触发：`locked_at = 11:54:32Z`（`UIApplication.protectedDataWillBecomeUnavailableNotification`）；
  - 切开第 2 首时刻锁屏时长：`lock_elapsed_sec = 20.620263 s`（> 15.0 s 门槛），且 **`protected_data_available_at_track2_open = false`**（证实设备已设锁屏密码且受保护密钥处于真实锁定态）；
  - 最终解锁：`unlocked_at = 12:01:12Z`（总锁屏约 `400 s`），`12:01:13Z` 回前台落盘 `PASS`。经源码核验，`lock_elapsed_sec` 统计的是 `locked_at` 至第 1 首播完切开第 2 首的精确间隔，而非总锁屏时长，二者无矛盾。
- **锁屏态 SQLite 查询与第 2 首新开播放（真机自动采集）**：
  - `sqlite_ok = true`（`sqlite_error = ""`），实际执行 `store.quickReadHealthCheck()` 9 条 SQL 查询；
  - `track2_open_ok = true`（`track2_open_error = ""`），实际执行 `FileHandle` 新开读取前 `4096 B` + `AVAudioPlayer` 准备并起播；
  - `track2_completed = true`（`track2_error = ""`），完整播放至自然结束。
- **次要证据边界**：`external_origin_guaranteed = true` 为代码硬编码标记（由空容器基线 + `tmp` 导出不写 `Music` + `mtime_ns` 与时间差旁证）；`track1_completed`、`started_at`、`finished_at` 未透出至 `FT-06.details`；外部样本为合成 WAV，未在本次覆盖 USB/第三方 App 导入的 FLAC/ALAC。

### 3.2 `FT-07`：外部新增文件检测子项 → **`PASS`**（附证据留白说明）

- **真机实测指标**：
  - 监听事件：`file_presenter_events = 1`（`NSFilePresenter`）、`dispatch_source_events = 1`（`DispatchSource`）；
  - 增量识别：`baseline_count_before_add = 2` → `active_files_count_after = 3`，`files_added = 1`（`外部新增音频3.wav`，`882,132 B`，`document_id = 923`，`file_protection_raw = NSURLFileProtectionCompleteUntilFirstUserAuthentication`）；
  - 跳过与零重复解析：`files_skipped_unchanged = 2`（`2/2`，`skipped_all_existing = true`）、`file_content_opens = 1`、`metadata_parse_count = 1`、`artwork_decode_count = 0`、`redundant_parse_rate_percent = 0`（`0.00%`，`zero_redundant_parse = true`）、`stage_a_enum_ms = 4 ms`。
- **与前次 Build 1→2 合并覆盖**：前次真机已验证 `bulk500` 30% 中断恢复、500 文件无变化 0 打开、并发播放无中断、改名重绑 1 + 缺失 1 + `monitor(FP=7, DS=2)`；本次补齐外部新增子项后，`FT-07` 功能闭环。
- **证据留白说明**：
  - 本次扫描的 `errors_count` 原始字段未写入最终导出报告（源码 `SupplementalVerificationCoordinator.swift:679-710` 漏写该字段，且重装后删除前的 `scan_runs` 表已随旧容器销毁未合并）；仅由同一源码第 `665` 行强门禁 `(run.errorsCount == 0)` 产出 `status = "PASS"` 间接约束其为 `0`。
  - 监听器仅记录计数，未落盘事件名、文件名与延迟明细；新增仅测试 `Music/` 根目录，深层子目录监听未测（架构已按 `R-07` 锁定以前台 Stage A 增量快照为主路径）。

### 3.3 `FT-10`：容器隔离与删除重装恢复 → **`PASS (Scoped)`**（三应用并存 **`NOT TESTED / N/A`**）

- **容器隔离部分（严格区分双包与三包）**：
  - **已测试范围（`Build 2` + `Supplement` 同签名团队双包并存）**：
    - 自动核验（`09:24:04Z`）：`bundle_id = io.github.scutlzh684.fideluneP1t3Iso.YVH7RXG9RB`、`audio_file_count = 0`、`tracks_active = 0`、`albums_total = 0`、`playlists_count = 0`、`music_excluded_from_backup = true`、`leaked_internal_files = []`、`empty_isolation_ok = true`；
    - 实时人工观察（`11:52:57Z`）：`ft10_isolated_files_app_folder = pass`；
    - 测试者事后澄清（见 [ft10-isolation-clarification.md](ft10-isolation-clarification.md)）：`Build 2` 工作正常、未被覆盖或破坏。
  - **未测试范围（含 `P1-T2 Build 20` 的三应用并存）**：
    - 因免费开发者账号经 Sideloadly 签装的应用数量受限，无法同时安装三个测试应用，测试者在安装补测版前已主动卸载 `Build 20`（其 P1-T2 主要音频验收已完成）。故原始问卷 `ft10_coexist_with_build2_and_build20` 选为 `unsure` 并触发原始报告 `FAIL`，该三应用并存条件明确列为 **`NOT TESTED / N/A`**，不记作通过。
- **删除清空与重装空容器部分（实测通过）**：
  - 重装后自动空容器检查（`12:06:49Z`）：`fresh_audio_count = 0`、`fresh_tracks_active = 0`、`fresh_playlists_count = 0`、`fresh_container_empty = true`；
  - 删除后容器确实重建的间接佐证：重装后 `scan_runs_count = 1`、`storage_timeline = []`；
  - 实时人工观察（`12:09:45Z`）：`ft10_delete_cleared_container = pass`、`ft10_external_backup_survived_delete = pass`。
- **外部备份恢复部分（实测通过，附明细留白）**：
  - `12:09:14Z` 与 `12:09:41Z` 分两次无错导入歌单备份与恢复检查点（`unrecognized_count = 0`）；
  - `12:09:45Z` 重装后全量扫描 `supplement_ft10_post_reinstall_scan`：`completedFullEnum = true`、`statEntriesInspected = 4`（3 首 WAV + 188 B `README-Fidelune-Music.txt`）、`filesTotal = 3`、`filesAdded = 3`、`fileContentOpens = 3`、`metadataParseCount = 3`、`artworkDecodeCount = 0`、`errorsCount = 0`、`stageAEnumMs = 5 ms`、`stageBParseMs = 9 ms`、`dbCommitMs = 4 ms`；
  - 音频 SHA-256 与字节核验：`audio_exact_match = true`（`3/3`），`added/removed/renamed/modified` 均为空数组；字节完全闭合：`3,880,932 + 3,880,932 + 882,132 = 8,643,996 B`（`rawAudioBytes`）+ `188 B`（README）= `8,644,184 B`（`music.logicalBytes`），`dupAudioBytes = 0 B`、`tmpWork = 0 B`、`documentsLeakedInternalFiles = []`、`musicExcludedFromBackup = true`；
  - 歌单与收藏恢复：`organization_restored_exact = true`、`favorites_matched = 2/2`（`unmatched = 0`）、`playlists_restored = 1/1`、`playlist_items_matched = 3/3`（`unmatched = 0`），与 `library_counts` 完全一致。
  - 明细留白：报告未打印 3 首音频删除前后的逐文件 SHA-256 明文及恢复后的歌单条目顺序清单，且 `Build 2` 完好性无事后二次自动导出快照。

---

## 4. 交叉一致性、报告管线问题与未闭合边界

1. **三份原始报告内部一致性**：`.md` / `.json` / `.jsonl` 的全部数值、状态与时间戳均完全一致，无内部数据矛盾。
2. **已识别的报告管线工程缺陷（不修改业务代码，记录留档）**：
   - `pre_delete_backup_exported` 事件丢失：`SupplementalVerificationCoordinator.swift` 先于第 `763` 行截取 `preDeleteJsonlLines` 写入检查点，第 `806` 行才记录该事件，旧容器删除后该事件未合并进最终 JSONL；
   - 删除前 `scan_runs` 与 `storage_timeline` 未随检查点迁移，导致重装导出 `storage_timeline = []`、`recent_scan_runs` 仅余重装后 1 条，并连带缺失 `FT-07` 的原始 `errors_count` 字段；
   - 三份报告未自报设备型号（`iPhone18,3`）、iOS 版本（`27.2.1`）与 Runner UUID，硬件对应关系依赖外部签装记录；`bundle_id` 包含 Sideloadly 团队后缀 `.YVH7RXG9RB`（与前次已归档报告口径一致）。
3. **保留的已知项目边界风险（供 `G1` 评审诚实列明）**：
   - `R-01`：免费侧载无系统 Offload 入口（已于前次 Build 1→2 实测归档 `delete_only`，待后续 TestFlight/App Store 补测）；
   - `R-05`：真机尚未实测数百 MB 大整轨 CUE 转换切后台中断（此前真机 `FT-05` 使用合成 3 秒 WAV/FLAC）；
   - `R-07`：本次仅测根目录监听，已按方案锁定「前台 Stage A 增量快照 + 手动刷新兜底」为主路径；
   - `FT-10` 三应用并存（含 `Build 20`）：因免费账号签装槽位限制未执行（`NOT TESTED / N/A`）。

---

## 5. P1-T3 验收建议与 G1 签收

结合 [build-1-to-2-device-acceptance](../build-1-to-2-device-acceptance/p1-t3-acceptance-report.md)（`FT-01`～`FT-05`、`FT-08`、`FT-09` 真机 `PASS` 及 `FT-07` 压测/重绑/缺失部分 `PASS`）、本轮补测（`FT-06` 真机 `PASS`、`FT-07` 外部新增子项 `PASS`、`FT-10` 删除恢复 `PASS`）与 [ft10-isolation-clarification.md](ft10-isolation-clarification.md) 对 `FT-10` 双包隔离范围的澄清：

- **G1 已签收**：发起人接受 `FT-10` 的 `PASS (Scoped)` 和下列证据边界。 [G1 技术栈决策](../../../architecture/TECH_STACK_DECISION.md)
- **签收范围与证据边界**：
  1. 认可 `FT-10` 以「同签名团队 `Build 2` + `Supplement` 双应用独立容器隔离 + 删除重装恢复」作为实际通过范围，同时明确标注「含 `Build 20` 的三应用并存未测试（`NOT TESTED / N/A`）」；
  2. 接受「`Build 2` 未被覆盖/破坏」以测试者事后人工确认为据（无 `Build 2` 二次自动导出快照），且原始 App 导出的 `FAIL` 报告原样保留备查；
  3. `G1` 签收保留上述报告埋点留白（`FT-07` `errors_count` 原始字段缺失、`FT-10` 未打印明文 SHA-256、设备型号未自报）及已登记边界风险（`R-01`、`R-05`、`R-07`）。

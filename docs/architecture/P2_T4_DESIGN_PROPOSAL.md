# Fidelune P2-T4：轻量化客户端架构与索引持久化设计提案（V2.0 修订稿）

> **文档状态**：`PROPOSAL V2 / 待项目负责人审阅`（阶段 2 · `P2-T4` 第一轮技术修订稿；未冻结，未通过 `G2`，未启动正式开发）  
> **基准分支与日期**：分支 `P2-T4`（基于 `P2-T3` 提交 `fac45a8`）· `2026-12-18`  
> **后续归档说明**：经项目负责人审阅并确认 §9 待决事项后，本文定稿将落地为 `PROJECT_PLAN.md` 约定的门禁 `G2` 冻结交付物 `docs/architecture/DATA_AND_MODULE_DESIGN.md`。  
> **输入基线**：[项目计划](../../PROJECT_PLAN.md) · [产品设计基准](../../PRODUCT_DESIGN.md) · [G1 技术栈决策](TECH_STACK_DECISION.md) · [V1.0 范围清单](../specs/V1_SCOPE_MATRIX.md) · [V1.0 产品规则](../specs/V1_PRODUCT_RULES.md) · [V1.0 交互规范](../specs/UX_INTERACTION_SPEC.md) · [P2-T3 功能性界面设计](../../design/P2-T3/FUNCTIONAL_UI_DESIGN.md) · [视觉设计体系](../specs/VISUAL_DESIGN_SYSTEM.md) · [质量标准](../standards/QUALITY_BENCHMARKS.md) · [阶段 1 真机报告](../verification/PHASE1_POC_REPORT.md)

### V1 → V2 核心技术修订摘要

本版结合第一轮架构评审意见、最新官方文档核查及本地最小 SQLite 验证，完成以下核心修正：

1. **淘汰 `sqlite3_flutter_libs`（修正 D-2）**：改用现代 **`drift` + `drift_flutter` + `package:sqlite3`（`^3.x` Dart Build Hooks / Native Assets）**，显式覆写数据库路径至 `Library/Application Support/Fidelune/`，杜绝默认落入 `Documents/` 的隔离风险。
2. **加固文件内容指纹、重关联、备份与哈希失效机制**：由「首尾 128 KB」升级为**四点采样 192 KB `quick_content_hash`**（规避 >64 KB 内嵌大封面位于文件头部导致的头段碰撞）；Tier 2 重关联补齐音频技术规格核验与双向防争抢；备份导出预计算并携带 `full_content_hash`，恢复路径重关联强制核验全量哈希；明确同路径重打标签及内容变化时的**哈希缓存强制失效规则**。
3. **补齐文件系统 ↔ 数据库崩溃恢复与安全清理**：新增轻量操作日志表 `fs_operation_journal` 与 `FsMutationLock`，覆盖 CUE 拆分/合并、物理文件/目录移动、显式删除（先移入可逆暂存区再提交事务）全链路；启动恢复严格先于增量扫描。
4. **根除目录前缀 `LIKE` 通配符误更新缺陷**：废弃未转义 `LIKE`，统一采用 UTF-8 字节序**前缀区间谓词**（`col = :old OR (col >= :old||'/' AND col < :old||'0')`）+ `substr()` 替换，并通过本地 SQLite 3.50.4 验证 `%`、`_`、中日文及同前缀兄弟目录场景。
5. **消除锁屏后台进度推送与 80% 完播/续播持久化矛盾**：拆分高频 UI 进度节拍（锁屏暂停）与常驻低频领域里程碑事件（Swift 侧 1 Hz 检查触发一次性 `onCompletionThresholdReached` 与 15 s 后台 `onProgressCheckpoint`），引入单调 `loadSeq` + `playbackToken` 保障事件幂等与防乱序。
6. **修复最近收藏时间 `MAX()` 遇 `NULL` 排序错误**：改为 `MAX(COALESCE(af.favorited_at_ms, 0), COALESCE(tf.max_track_fav_ms, 0))` 并在本地 SQLite 验证全部 4 种收藏组合。
7. **消除搜索 120 ms 防抖与首屏 ≤ 100 ms 目标冲突**：采用空闲态 `0 ms` 立即执行 + 连续输入单飞合并（`≤ 35 ms` 窗口）+ CJK 输入法组合态（`composing`）守卫。
8. **重修 iOS 后台锁、WAL checkpoint、迁移备份与缓存保护**：明确 `PASSIVE` checkpoint 不等价于零持锁，改为「退后台在途读写事务排空协议」；迁移前备份改用 SQLite 事务化 **`VACUUM INTO`** 且迁入 `Application Support/Fidelune/migration_staging/`；引入 `ActiveWorkRegistry` 租约守卫，确保一键清缓存绝不误删进行中的 CUE 转码、备份导出或删除暂存目录。
9. **自查额外补漏与口径收紧**：解耦物理文件存活与曲库移除状态（防止已移除专辑重扫重解析或改名复活）、明确手动导入外部歌词的私有沙盒拷贝存储路径、补全 P2-T3 §13 影响数据契约的 `P-9`～`P-13` 待决项，并全面收紧复杂度分析、性能推算与四级证据标签。

### 四级证据分级标注约定

为避免将设计推论、模拟器证据或未经验证的估算参数混同为真机已验证结论，全文统一使用四级标签：

- **`[P1 真机/自动化已验证]`**：已在 P1-T1 / P1-T2 / P1-T3 实测归档中取得对应样本证据（文中明确区分真机与模拟器范围，不超范围外推）。
- **`[G1/P2 已批准基线]`**：已在 `TECH_STACK_DECISION.md`、`V1_PRODUCT_RULES.md`、`UX_INTERACTION_SPEC.md`、`VISUAL_DESIGN_SYSTEM.md` 正式批准的产品/技术约束。
- **`[设计推断]`**：基于官方文档、开源工程实践与既定约束推导的推荐方案及工程估算。
- **`[待实测验证]`**：尚无 Fidelune 正式构建或目标规模真机数据，须在阶段 3/4/5 实测核验或由项目负责人于 `G2` 拍板。

---

## 0. 方案摘要（Executive Summary）

本提案面向**个人开发、纯客户端、无自建后端、iOS（iPhone）首版优先**的现实约束，在遵守全部既定产品红线（含 P2-T3 `B1`～`B6` 修订）与 G1 技术栈基线的前提下，给出可直接指导阶段 3/4 编码的轻量化架构与索引持久化设计。

### 核心架构主张速览

| 设计域 | 核心推荐方案（V2） | 关键依据与边界 | 证据分级 |
| --- | --- | --- | --- |
| **1. 客户端整体架构与写入边界** | **五层轻量架构 + Dart 单写入者（Single-Writer）**：仅 Dart 侧 Drift Write Isolate 打开并写入 `library.sqlite`，Swift/C 永不直连数据库；UI 订阅 Drift `Stream` + 轻量 `Riverpod` 编排。 | 避免跨语言 SQLite 锁竞争与双份 Schema 维护；最大化复用 Dart 领域逻辑与 Windows 单测效率。 | `[G1/P2 已批准基线]` + `[设计推断]` |
| **2. 跨平台通信划分** | **Pigeon + 局部 `dart:ffi`（D-1，原则认可）**：系统框架交互走 Pigeon（Stage A 按 200 条分块流式推送）；纯 C 只读解析（FFmpeg 规格 / TagLib / uchardet）在 Dart Worker Isolate 经 `dart:ffi` 直调，保留 `MetadataProbeGateway` 回退边界。 | 减少万首扫描跨 PlatformChannel 序列化与主线程开销；未来 Android/Windows 复用同一套 FFI 绑定。 | `[设计推断]` / `[待实测验证]` |
| **3. 四维正交身份与模型** | `physical_files`（内聚内容指纹与规格，D-3 认可）+ `albums`（原生 / 自设）+ `tracks`（稳定 `track_id`）+ `album_tracks`（支持原生与父子自设重叠）。物理文件存活态与曲库移除态严格解耦。 | 满足多版本独立不合并、整张/单曲收藏独立、CUE 一文件多曲目与来源字段轻量预留。 | `[P1 真机/自动化已验证]` + `[设计推断]` |
| **4. 增量扫描与文件重关联** | 防抖合并（1500 ms + 5 s 冷却）→ **Stage A（0 打开快照，含 `.cue` 大小/时间）→ Stage A.5（APFS ID → 精确字节+四点 192 KB 指纹+音频规格核验+双向防争抢 → 歧义升级全量 SHA-256）→ Stage B（播放态降档至并发 1）→ Stage C（完整枚举后缺失判定 + 祖先表同步自设专辑）**。 | 解决大封面致头段碰撞问题；任何修改强制清除陈旧 `full_content_hash`；FS 变更与 DB 提交经 `fs_operation_journal` 保证崩溃可恢复。 | `[P1 真机/自动化已验证]` + `[设计推断]` |
| **5. 纠错、删除与限期恢复** | **重复原生专辑**：长度多集合粗筛 → 四点指纹 → 惰性全量 SHA-256 严格双射确证。**方案 B 双轨**：`correction_rules` 永久防回流，`recovery_records` 按原始 `deleted_at_ms` 随 7/30/90/180 天重算过期，到期仅清恢复记录。 | 严格隔离五类易混操作；恢复缺原件保留缺失态恢复记录、不建灰专辑。 | `[G1/P2 已批准基线]` + `[设计推断]` |
| **6. 播放上下文与状态持久化** | 无独立临时队列，起播冻结有序 `track_id` + `shuffle_order`；拆离高频 UI 节拍（锁屏暂停）与常驻领域里程碑事件（Swift 1 Hz 评估 80% 完播与 15 s 后台进度检查点），以 `loadSeq`/`playbackToken` 保障幂等。 | 保障锁屏聆听 80% 完播与进度持久化均不丢失，快速切歌无过期事件干扰，冷启动保持暂停。 | `[设计推断]` |
| **7. SQLite + Drift 与缓存** | 现代 **`drift` + `drift_flutter` + `package:sqlite3` (`^3.x` Build Hooks)**（移除过时 `sqlite3_flutter_libs`，显式指定 `Application Support` 路径）；`NativeDatabase.createInBackground(readPool: 2)` + 退后台读写排空；`VACUUM INTO` 迁移备份置入 `migration_staging/`；搜索空闲 `0 ms` + 突输入 `35 ms` 合并 + CJK 短词回退；封面 512/1200 分级 + `ActiveWorkRegistry` 缓存保护。 | 兼顾 FTS5 Trigram 跨端一致性、≤ 100 ms 搜索目标、iOS 后台安全与进行中任务防误删。 | `[设计推断]` / `[待实测验证]` |
| **8. 备份与原子恢复** | `.fidelune-backup.json`（D-4 认可，仅含原生整张收藏、单曲收藏顺序与自定义歌单），导出阶段预补 `full_content_hash`；Dry-Run 预检（版本/校验/双层防重/全量哈希路径重关联/重名冲突解决）→ 单事务提交与 WAL 回滚。 | 杜绝路径变化时误关联不同音频；原件缺失条目灰显保留索引并支持后续拷回自动转正。 | `[设计推断]` |

---

## 1. 客户端整体架构、模块职责与跨平台通信

### 1.1 架构设计原则（个人开发约束下的克制与解耦）

1. **单写入者原则（Single-Writer Database Ownership）**`[设计推断]`：P1-T3 Spike 阶段为快速验证 iOS 沙盒能力由 Swift 直连系统 `libsqlite3`。正式工程收敛为 **Dart 侧 Drift Write Isolate 唯一持有 `library.sqlite` 写连接**，Swift 与 C/C++ 代码永不直接打开数据库文件。该边界消除了跨语言连接池锁争用与 Schema 双份维护，并使 Android / Windows 未来可复用全部持久层与业务规则。
2. **薄原生宿主，厚 Dart 领域层**`[G1/P2 已批准基线]`：音频解码、实时 PCM 渲染、会话/路由、锁屏播控、文件系统底层枚举与物理操作、ImageIO 缩略图及 CUE 无损转码留在原生层；四维身份决策、增量 Diff、重关联裁决、纠错与恢复状态机、播放上下文状态机、搜索路由、LRC/CUE/LOG 解析与备份恢复全部留在纯 Dart 层，可在 Windows 本地用 `dart test` 高频回归。
3. **反过度工程化的状态管理**`[设计推断]`：不引入重型多层 Clean Architecture 样板（避免 Entity/Model/DTO 三重复制）。以 **Drift 响应式查询流（`watch()`）为曲库数据事实源 + 轻量 `flutter_riverpod` 编排播放状态与非持久化 UI 状态**，维护成本低且天然支持局部刷新。
4. **首版后扩展的最小预留**`[G1/P2 已批准基线]`：仅在核心实体保留 `source_type` / `source_uri` 字段及最小 `MediaSourceAdapter` 抽象，**绝不在 V1.0 编写云盘、SMB、第三方服务、DSD 播放、Wi-Fi 音频或跨端同步逻辑**。

### 1.2 客户端五层架构全景图

```mermaid
flowchart TB
    subgraph L1["1. UI 呈现层 (Flutter · 杉菜水姬艺术版 V3.2)"]
        Tabs["四独立导航栈\n发现 / 音源 / 资料库 / 设置"]
        MiniPlayer["全局迷你播放器 + 跟手抽屉"]
        FullPlayer["完整播放页\n主播放 / 歌词 / 输出设备 / 当前播放范围"]
        Overlays["悬浮菜单 / 居中确认弹窗 / 页内搜索与筛选"]
    end

    subgraph L2["2. Dart 领域与编排层 (Pure Dart · Windows 可全量单测)"]
        LibSvc["LibraryDomainService\n四维身份 / 收藏 / 自设专辑 / 多维分类"]
        ScanCoord["ScanCoordinator + FsMutationLock\n触发合并 / Diff / 重关联 / 崩溃恢复编排"]
        CorrSvc["CorrectionRecoveryService\n重复候选 / 方案B纠错标记 / 限期恢复重算"]
        PlaySM["PlaybackContextController\n无队列上下文 / 里程碑幂等 / 500历史"]
        SearchSvc["SearchService\n0ms空闲响应 / FTS5 + 短词回退 / 分组排序"]
        AuxParser["LyricsCueLogParser\nLRC / TXT / CUE / LOG 解析 + charset 解码"]
        BackupSvc["BackupRestoreService\n导出(预补全量哈希) / 预检 / 原子恢复"]
    end

    subgraph L3["3. 本地持久化与缓存层 (Dart · Drift + sqlite3 Build Hooks)"]
        DriftW["Drift Background Write Isolate\n唯一写连接 · WAL · 批量事务 · 迁移"]
        DriftR["Drift Read Pool (2 Isolates)\n并发只读查询 · watch() 响应式流"]
        SQLiteDB[("Library/Application Support/Fidelune/\nlibrary.sqlite + -wal + -shm")]
        CacheMgr["RebuildableCacheManager + ActiveWorkRegistry\n256MB-8GB 封面 LRU · 作业租约保护"]
    end

    subgraph L4["4. 跨平台桥接边界"]
        Pigeon["Pigeon 类型化通道\n@HostApi / @FlutterApi / @EventChannelApi"]
        FFI["Dart Worker Isolate + dart:ffi\n高频只读解析 · 零主线程往返"]
    end

    subgraph L5["5. 原生宿主与 C/C++ 内核层 (iOS 首版: Swift + C/C++)"]
        subgraph NativeIO["Swift 系统文件与作业宿主"]
            FileEnum["Stage A 目录枚举 (URLResourceValues)"]
            FileOps["物理移动/重命名/可逆暂存删除 + FileProtection"]
            ImgIO["ImageIO 去重缩略图 (512px / 1200px)"]
            CueExec["CUE 无损拆分/合并 (WAV / libFLAC / ALAC)"]
            Lifecycle["App 生命周期 + beginBackgroundTask"]
        end
        subgraph NativeAudio["Swift 音频宿主 + C 保护内核"]
            AudioHost["AVAudioSession / 路由 / 中断 / 锁屏播控\n1Hz 后台完播与检查点评估"]
            Backend["AudioPlaybackBackend 协议"]
            MpvCore["LGPL 裁剪版 libmpv + FFmpeg + C 渲染门"]
        end
        subgraph NativeMeta["只读解析 C ABI (跨三端共享)"]
            FfmpegProbe["fidelune_probe (FFmpeg 规格权威源)"]
            TagLibC["FideluneMetadata (TagLib 2.3.2 + uchardet 0.0.8)"]
        end
    end

    L1 <-->|"Riverpod / Drift Stream"| L2
    L2 <--> L3
    DriftW --> SQLiteDB
    DriftR --> SQLiteDB
    L2 <--> Pigeon
    ScanCoord <--> FFI
    AuxParser <--> FFI
    CacheMgr <--> Pigeon
    Pigeon <--> NativeIO
    Pigeon <--> NativeAudio
    FFI <--> NativeMeta
    AudioHost <--> Backend <--> MpvCore
```

### 1.3 代码模块边界与 iOS 沙盒目录落位

#### 代码目录组织（推荐 `lib/`）

- `lib/app/`：应用入口、四导航栈外壳、V3.2 设计令牌与显示模式（跟随系统/浅色/深色）、首次 15 秒引导页。
- `lib/features/{discover,sources,library,player,search,settings}/`：按一级模块组织的 UI 与轻量状态控制器，不直接写 SQL 或触碰文件系统。
- `lib/domain/`：核心纯 Dart 领域服务（`library/`, `scanner/`, `fs_ops/`, `correction/`, `playback/`, `search/`, `lyrics/`, `backup/`）。
- `lib/data/db/`：Drift 表定义、DAO、FTS5 维护、迁移步骤（`stepByStep`）与 `AppDatabase`。
- `lib/platform/`：Pigeon 生成代码与轻量网关（`audio_gateway.dart`, `sandbox_file_gateway.dart`, `lifecycle_gateway.dart`）及 `MetadataProbeGateway`（`dart:ffi` 实现）。

#### iOS 沙盒存储分层（V2 物理隔离升级）

| 沙盒路径 | 存放内容 | 文件 App 可见 | 排除 iCloud 备份 | `FileProtectionType` | 一键清缓存影响 | 证据分级 |
| --- | --- | :---: | :---: | --- | --- | --- |
| `Documents/Music/` | 用户原始音频、`.cue`、同目录 `.lrc`/`.txt`/`.log`/封面、约 200 B 占位说明文件 | **是** | **`true`** | 系统默认（实测为 `completeUntilFirstUserAuthentication`） | **0 触碰** | `[P1 真机/自动化已验证]` |
| `Library/Application Support/Fidelune/` | `library.sqlite`（含 `-wal`/`-shm`）、受控滚动诊断日志 | **否** | `false`（纯本地） | **`completeUntilFirstUserAuthentication`** | **0 触碰** | `[P1 真机/自动化已验证]` |
| `Library/Application Support/Fidelune/imported_lyrics/` | 用户经系统选择器**手动导入**的外部歌词只读副本（`<track_id>.<ext>`，单文件通常数 KB） | **否** | `false` | **`completeUntilFirstUserAuthentication`** | **0 触碰**（随曲目物理删除同步清理） | `[设计推断]` |
| `Library/Application Support/Fidelune/migration_staging/` | 数据库升版前 `VACUUM INTO` 原子快照（迁移验证通过后即删） | **否** | `true`（防无谓备份） | **`completeUntilFirstUserAuthentication`** | **0 触碰**（独立于缓存与系统 `tmp` 清理） | `[设计推断]` |
| `Library/Caches/Fidelune/artwork/` | `thumb_512/`、`detail_1200/`（按 `artwork_sha256` 去重缩略图） | **否** | 系统自动排除 | **`completeUntilFirstUserAuthentication`** | **清空并重建目录**（受 `CacheMutex` 保护） | `[P1 真机/自动化已验证]` + `[设计推断]` |
| `tmp/fidelune-work/jobs/<job_id>/` | 进行中的 CUE 拆分/合并、物理删除可逆暂存、备份导出临时工作区 | **否** | 系统自动排除 | 系统默认 | **仅清理无活跃租约且无未决日志的孤儿目录** | `[设计推断]` |

> **手动导入外部歌词落位说明**`[设计推断]`：由于 V1.0 不持久化外部目录 Security-Scoped Bookmark，用户通过歌词页「…」手动从「文件」App 其他目录导入 `.lrc`/`.txt` 时，应用将其只读拷贝至 `Application Support/Fidelune/imported_lyrics/<track_id>.<ext>`，确保重启后依然可读且不受「一键清理缓存」影响，同时保持原外部文件只读不改。同目录同名的自动匹配外部歌词则直接原位读取 `Documents/Music/`，不额外复制。

### 1.4 跨平台通信设计：Pigeon 与 `dart:ffi` 边界划分

#### 技术取舍 D-1（已原则认可）：系统框架走 Pigeon，高频纯 C 只读解析走 `dart:ffi` `[设计推断]`

- **方案**：将系统生命周期/音频宿主/文件与 ImageIO/CUE 转码走 **Pigeon**；将无 UI 依赖、跨三端共享的纯 C 只读库（`fidelune_probe` FFmpeg 规格探测、`FideluneMetadata` TagLib + uchardet）放进 Dart 后台 Worker Isolate 通过 **`dart:ffi`** 直调，并由统一抽象 `MetadataProbeGateway` 隔离。
- **封面零拷贝协作**：TagLib 在 FFI 阶段只返回内嵌封面字节的 `artwork_sha256`（不将原图字节跨桥传给 Dart）；若 `thumb_512/<sha256>.jpg` 已存在则直接跳过（0 解码、0 传图）；仅新封面调用 Pigeon 由 Swift/ImageIO 原位解码缩放落盘。
- **回退保护**：若 P3-T2 在 iOS Xcode 静态链接/符号保留上遇到阻碍，可在不改动上层领域层的前提下切换为 Swift 批量调用 C ABI 经 Pigeon 分块返回。

#### Pigeon 类型化接口契约总表（共 4 组通道）

| 接口名称 | 类型 | 核心方法 / 事件 | 线程与流控约束 |
| --- | --- | --- | --- |
| **`PlaybackHostApi`** | `@HostApi` | `loadTrack(PlayRequest)`（含单调 `loadSeq` 与 `playbackToken`）、`enqueueGaplessNext(PlayRequest)`、`clearGaplessNext()`、`play()`、`pause()`、`seek(positionMs)`、`stop()`、`setOutputPolicy(policy)`、`setResumeCheckpointConfig(enabled)`、`updateNowPlayingMeta(meta)`、`presentSystemOutputPicker()`、`getPlaybackSnapshot()` | Swift 串行音频控制队列执行；实时 PCM 严格留在 C/AudioUnit 线程。 |
| **`PlaybackEventApi`** | `@FlutterApi` / `@EventChannelApi` | **高频 UI 事件**：`onUiPositionTick(loadSeq, posMs, durMs)`（~250 ms，**仅前台亮屏推送**）；<br/>**常驻领域里程碑事件（前台与锁屏后台均生效）**：`onRenderConfirmed(loadSeq, token, trackId, startedAtMs)`、`onCompletionThresholdReached(loadSeq, token, trackId, posMs)`、`onProgressCheckpoint(loadSeq, token, trackId, posMs)`、`onTrackEnded(loadSeq, token, trackId, reason)`、`onPlaybackStateChanged(state)`、`onOutputMismatchProtected(info)`、`onRouteChanged(info)`、`onRemoteCommand(cmd)`、`onPlaybackError(loadSeq, token, trackId, code, detail)` | 所有带状态变更或业务语义的事件携带 `(loadSeq, playbackToken)`，杜绝乱序与重复写入（详见 §5.3）。 |
| **`SandboxFileHostApi`** | `@HostApi` + `@EventChannelApi` | `initializeSandboxLayout()`、`streamMusicDirectorySnapshot(chunkSize: 200)`、`movePhysicalFile(srcRel, dstRel)`、`moveOrRenameFolder(srcRel, dstRel)`、`stageDeleteFile(srcRel, jobDir)`、`restoreStagedFile(jobDir, dstRel)`、`unlinkStagedDir(jobDir)`、`unlinkVerifiedOldFile(relPath, expectedSize)`、`generateArtworkThumbnail(relPath, sha256, maxPx)`、`clearArtworkCacheAndOrphanJobs(activeJobIds)`、`measureStorageBreakdown()`、`shareFile(relPath)`、`exportFileViaPicker(tmpPath, suggestedName)`、`importFileViaPicker(allowedUti)`、`copyImportedLyric(externalTempUrl, destRel)`、`startCueSplit(task)`、`startCueMerge(task)` | I/O 在 Swift `Task(priority: .utility)` 执行；Stage A 每 200 条分块发送带背压；清理接口显式接收 `activeJobIds` 白名单，绝不触碰活跃作业目录。 |
| **`AppLifecycleHostApi`** | `@HostApi` + `@FlutterApi` | `beginShortBackgroundDrain(name)`、`endShortBackgroundDrain(taskId)`、`setMusicRootWatcherEnabled(bool)`；回调：`onForegroundResumed()`、`onWillEnterBackground()`、`onBackgroundDrainExpiring(taskId)`、`onMusicDirDirtyHint()`、`onProtectedDataAvailabilityChanged(bool)` | 进入后台时协同排空在途读写事务（详见 §6.4），过期回调强制取消未完成后台任务防强杀。 |

---

## 2. 文件、内容、专辑、曲目四维身份与数据模型

### 2.1 四维正交身份模型设计

```mermaid
flowchart LR
    File["1. File Identity\nphysical_files.file_id (UUID)\n物理存在 · APFS 标识 · 路径"]
    Content["2. Content Identity\n内聚规格与分层指纹\nexact bytes · 4点192KB · 惰性全量SHA-256\ncodec / SR / bitDepth / PCM frames"]
    Track["4. Track Identity\ntracks.track_id (UUID)\n逻辑曲目唯一稳定锚点\n曲库可见态独立于物理存在态"]
    Album["3. Album Identity\nalbums.album_id (UUID)\n原生专辑 / 文件夹自设专辑"]
    Org["上层用户组织资产\n整张收藏 · 单曲收藏 · 自定义歌单\n多维分类 · 播放历史 · 手动歌词 · 播放恢复"]

    File ---|"内聚绑定 (1:1 文件内容快照)"| Content
    File -->|"1 : N (普通单轨 N=1; CUE 整轨 N>=1)"| Track
    Track <-->|"M : N via album_tracks\n(1 原生专辑 + 0..K 父子自设专辑)"| Album
    Org -->|"仅绑定稳定 track_id / album_id"| Track
    Org -.->|"整张收藏 / 纠错绑定 album_id"| Album
```

#### 维度 1：`File Identity`（物理文件身份）

- **主键**：`file_id`（小写 UUIDv4）。
- **来源解耦（C 类最小预留）**：`source_type`（首版固定 `'local'`，预留 `'remote_personal'` / `'third_party'`）、`source_uri`（`'local'` 时强制存储相对于 `Documents/Music/` 的 NFC 规范化 POSIX 相对路径，校验不含前导 `/`、`..` 或容器绝对路径前缀 `[P1 真机/自动化已验证]`）。
- **关键解耦原则（V2 补强）**：`physical_files.status` **仅表达物理文件本身在磁盘上的状态**（`active` | `missing_file` | `replaced_conflict` | `corrupt_unreadable` | `deleted_physical`），**绝不混用曲库业务可见态（`removed_from_library`）**！
  - 当用户对某原生专辑执行「从曲库移除」时，保留原件的 `physical_files.status` 仍为 `'active'`，仅将 `albums.status` 与 `tracks.status` 置为 `'removed_from_library'`。
  - **收益**：① 下次重扫命中 `physical_files` Fast-Path，实现 `0 open / 0 parse`，不会把已移除文件当成新文件反复解析；② 若用户在「文件」App 移动/重命名了已移除专辑的目录，Stage A.5 可正常追踪更新 `source_uri` 而不触发专辑复活；③ 当用户点击「重新加入曲库」或「限期恢复」时，即便物理文件曾被移动，也能准确找到原件。
- **伴随 `.cue` 变更感知**：同步记录 `cue_relative_path`、`cue_size_bytes`、`cue_mtime_ns`，外部编辑 `.cue` 文本时自动绕过 Fast-Path 触发分轨刷新。

#### 维度 2：`Content Identity`（内容身份与哈希失效不变式）

- **存储形态（D-3，已原则认可）**：在物理表内聚于 `physical_files`（领域层封装为值对象 `ContentIdentity`），免除热路径额外 JOIN 与孤儿内容行回收复杂度。
- **分层内容指纹（V2 抗碰撞升级）**`[设计推断]`：
  - **为什么升级原首尾 128 KB 哈希？**：FLAC (`METADATA_BLOCK_PICTURE`)、M4A (`covr`)、MP3/DSF (`APIC`) 常将数百 KB 至数 MB 的同一张专辑封面置于文件最前端；若同专辑两首曲目恰好字节等长（如等长 WAV、固定码率 MP3 或静音尾段），仅取 `head_64KB || tail_64KB` 可能完全落入相同的封面头与静音尾，引发误碰撞。
  - **V2 `quick_content_hash`（四点 192 KB 音频荷载穿刺采样）**：
    - 当 `file_size_bytes <= 196,608`（192 KB）时，直接计算 `SHA-256(uint64_be(size) || full_bytes)`；
    - 当 `file_size_bytes > 196,608` 时，取 4 段偏移（`0` 处 32 KB、`floor(size * 0.33)` 处 64 KB、`floor(size * 0.66)` 处 64 KB、`size - 32768` 处 32 KB），计算：
      $$\text{quick\_content\_hash} = \text{SHA256}\big(\text{uint64\_be}(\text{size}) \parallel B_{\text{head32K}} \parallel B_{\text{mid33\_64K}} \parallel B_{\text{mid66\_64K}} \parallel B_{\text{tail32K}}\big)$$
    - 33% 与 66% 位置稳定落入真实音频编码荷载区，随机读取 4 段总计 ≤ 192 KB，在保障首次入库轻量化 I/O 的同时大幅压低头尾元数据/静音碰撞概率。同步记录 `quick_hash_algo = '4pt_192k_v1'` 便于未来算法平滑升级。
  - **`full_content_hash`（整文件 SHA-256）**：
    - 常规首扫惰性为 `NULL`；在**同字节覆写核验、多候选歧义升级、重复原生专辑 Level 3 确证、用户导出备份（仅收藏与歌单子集）**时按需计算并持久化缓存。
- **哈希缓存强制失效不变式（V2 关键修复）**：
  1. **文件级失效**：任何导致 `physical_files` 的 `file_size_bytes`、`mtime_ns`、`generation_id` 或 `quick_content_hash` 发生变化的更新（包括**同路径重新打标签 `retag`**！），**必须立即置 `full_content_hash = NULL`**，除非在同一处理步骤中已基于新文件内容重新算出新的 `full_content_hash`。严禁沿用修改前的旧 `full_content_hash`！
  2. **专辑级失效**：每当原生专辑内任意曲目发生新增、移除、物理替换、`retag` 或 CUE 转换，立即将该专辑的 `albums.content_size_sig = NULL` 与 `albums.content_full_sig = NULL`，由 Stage C 重新计算粗筛签名。

#### 音源徽标（B6）判定规则 `[G1/P2 已批准基线]` + `[设计推断]`

```dart
enum AudioQualityBadge { none, cd, hiRes }

AudioQualityBadge computeTrackBadge({
  required bool isLossless,
  required bool isDsd,
  required int? sampleRate,
  required int? bitDepth,
}) {
  // DSD 首版不提供播放；有损格式（MP3/AAC/Opus）无有效 PCM 位深（见 §9 P-2 待确认）
  if (isDsd || !isLossless) return AudioQualityBadge.none;
  if (sampleRate == null || sampleRate <= 0 || bitDepth == null || bitDepth <= 0) {
    return AudioQualityBadge.none;
  }
  if (sampleRate > 44100 || bitDepth > 16) return AudioQualityBadge.hiRes;
  if (sampleRate == 44100 && bitDepth == 16) return AudioQualityBadge.cd;
  return AudioQualityBadge.none;
}
```

#### 维度 3：`Album Identity`（专辑身份）与首页最近收藏排序

- **原生专辑（`native`）**：严格遵守「绝不因名称或标签相同跨目录自动合并」红线 `[G1/P2 已批准基线]`。
  - CUE 整轨：`origin_key = "native_cue://<cue_rel_path>"`，`folder_rel_path = dirname(cue_rel_path)`；
  - 普通目录：`origin_key = "native_dir://<parent_dir_rel_path>|<normalized_album_tag>"`，`folder_rel_path = parent_dir_rel_path`（同目录内混放不同 `ALBUM` 标签的散曲不错误合并；不同目录同名专辑必定分属不同 `album_id`；`CD1/CD2` 子目录是否受控归并列入 §9 `P-3` 待拍板）。
- **文件夹自设专辑（`custom_folder`）**：`origin_key = "custom_folder://<folder_rel_path>"`，`folder_rel_path` 记录根相对路径，`folder_fs_res_id` 记录目录 APFS 标识；通过 `album_tracks` 递归收录子目录全部有效曲目，父子自设专辑与原生专辑独立共存、可重叠。删除自设专辑仅删除该 `albums` 行及 `album_tracks` 级联行，0 影响原生专辑与原件。
- **整张收藏与单曲收藏彻底独立 + 首页最近收藏排序 `COALESCE` 修复（V2 修正）**：
  - SQLite 的多参数标量函数 `MAX(a, b)` 在任一参数为 `NULL` 时返回 `NULL`（已在本地 SQLite 3.50.4 实测复现）。因此资料库首页排序查询（按 `P-1` 默认口径示意，且可无痛切换至其他口径）**必须使用 `COALESCE` 防空**：
  ```sql
  SELECT
    a.album_id,
    MAX(COALESCE(af.favorited_at_ms, 0), COALESCE(tf.max_track_fav_ms, 0)) AS effective_fav_ms
  FROM albums a
  LEFT JOIN album_favorites af ON af.album_id = a.album_id
  LEFT JOIN (
    SELECT at.album_id, MAX(pi.added_at_ms) AS max_track_fav_ms
    FROM album_tracks at
    JOIN tracks t ON t.track_id = at.track_id AND t.status = 'active'
    JOIN playlist_items pi ON pi.track_id = t.track_id AND pi.playlist_id = 'sys_favorites'
    GROUP BY at.album_id
  ) tf ON tf.album_id = a.album_id
  WHERE a.status = 'active'
    AND (af.album_id IS NOT NULL OR tf.album_id IS NOT NULL)
  ORDER BY effective_fav_ms DESC, a.album_id ASC;
  ```

#### 维度 4：`Track Identity`（逻辑曲目身份）

- **稳定锚点**：`track_id`（小写 UUIDv4）承载收藏、歌单、多维分类、播放历史、播放上下文与手动导入歌词关联。
- **CUE 转换零丢失**：CUE 拆分/合并仅原子替换 `tracks` 上的 `(file_id, is_cue_track, cue_track_no, start_frame, end_frame, pregap_start_frame)`，`track_id` 与上层组织关系保持不变 `[P1 真机/自动化已验证]`。

---

## 3. 增量扫描、索引维护及文件重新关联算法

### 3.1 扫描触发、防抖合并、并发互斥与播放优先 `[设计推断]`

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Debouncing: 自动触发 (启动/回前台/进本地页/目录监听Hint)
    Idle --> WaitingFsLock: 手动刷新 / 首次建库
    Debouncing --> Debouncing: 1500ms 内新自动触发 (重置合并)
    Debouncing --> Idle: 距上次完整扫描 < 5s 且无目录脏标记 (跳过)
    Debouncing --> WaitingFsLock: 1500ms 到期或手动刷新抢占
    WaitingFsLock --> Running: 取得 FsMutationLock (无进行中 CUE/移动/删除)
    Running --> RunningPending: 运行期间收到新触发 (置 pendingRescan=true)
    Running --> Idle: 扫描完成且 pendingRescan=false (释放锁)
    RunningPending --> WaitingFsLock: 本轮完成延时 500ms 发起单次跟进
    Running --> DrainedSafe: 收到 iOS 退后台通知 (提交当前 <=50 条微事务后中止)
    DrainedSafe --> Idle: 释放锁 (不执行缺失判定)
```

- **与物理写操作互斥（`FsMutationLock`）**：增量扫描与 CUE 拆分/合并、应用内物理移动/重命名/删除互斥执行，避免扫描读到半途移动的文件或触发假冲突。
- **播放优先限速**：Stage B 在 Dart Worker Isolate 池运行，空闲/暂停态解析并发度 `2`；**播放器处于 `playing` 状态时自动降为并发度 `1`** 并每 5 首微让步，确保 I/O 不抢占音频解码缓冲。

### 3.2 四阶段增量扫描管线

```mermaid
flowchart TD
    Boot["启动前门禁: recoverPendingFsOperations()\n先完成未决 FS 崩溃补偿/清理"] --> SA
    SA["Stage A: Swift 原生单次枚举\nURLResourceValues (含目录表) · 0 文件打开 · 200条/块推送"] --> FP{"Fast-Path 比对\npath + exact_size + mtime_ns + gen_id\n+ 伴随 .cue(path/size/mtime) + 同名 .lrc 未变?"}
    FP -->|"命中 (含 corrupt 墓碑与已移除专辑对应物理文件)"| Skip["直接跳过\n0 open · 0 parse · 0 decode · 0 write"]
    FP -->|"同路径属性变化"| Changed["入队 samePathChanged"]
    FP -->|"磁盘新路径"| Appeared["入队 appeared"]
    SA --> MissingCand["DB active 未见路径 + 既有 missing_file → disappearedPool"]

    Appeared --> SA5["Stage A.5: 三级加强重关联 (O(k + D))\nTier1: APFS fs_resource_id/doc_id (0 open)\nTier2: exact_size + 4点192KB + 音频规格核验 + 双向唯一\nTier3: 多候选/已有fullHash 强制核验全量 SHA-256"]
    MissingCand --> SA5

    SA5 -->|"严格唯一可靠命中"| Rebind["原子更新 source_uri (含 missing 转正 active)\n保留 file_id/track_id/album_id/组织"]
    SA5 -->|"未命中或有歧义"| NewFiles["入队 trulyNewFiles\n(歧义记入 scan_issues，绝不猜盲重绑)"]

    Changed --> SB["Stage B: Dart Worker FFI 只读解析\nFFmpeg 规格 + TagLib 标签/封面哈希 + uchardet"]
    NewFiles --> SB

    SB -->|"仅 mtime 变内容全同"| Touch["刷新 mtime_ns 退出"]
    SB -->|"同规格重打标签 (retag)"| Retag["保留 file_id/track_id，刷新标签\n强制清除旧 full_content_hash 与专辑签名"]
    SB -->|"规格突变或同字节不同内容"| Conflict["防误关联: 旧 track 标 replaced_conflict\n新文件建新 file_id/track_id"]
    SB -->|"坏文件/不可读"| Tomb["写入 corrupt_unreadable 墓碑 + scan_issues"]
    SB -->|"有效新文件 (查纠错规则)"| Insert["按 50 条分批 WAL 事务入库\n仅新 artwork_sha256 调 ImageIO 缩略图"]

    Insert --> SC["Stage C: 后处理 (微事务)"]
    Rebind --> SC
    Retag --> SC
    Conflict --> SC
    SC -->|"仅完整枚举无中断"| MarkMiss["二次 fileExists==false 校验\n标记 missing_file (保留组织资产)"]
    SC --> SyncCustom["基于祖先目录哈希表同步 custom_folder (O(k·depth))"]
    SC --> SyncFTS["增量同步 FTS5 + 重算受影响原生专辑粗筛签名"]
    SC --> RecordRun["落盘 scan_runs 与异常摘要"]
```

### 3.3 核心算法一：三级加强文件重新关联（V2 抗误关联与 $O(k+D)$ 修正）`[设计推断]`

针对 V1「首尾局部哈希唯一匹配仍可能误关联」及「循环内重复统计导致 $O(k^2)$」两项问题，V2 做全面升级：

```text
ALGORITHM ReassociateMovedFiles_V2(appearedEntries, disappearedPool):
  // disappearedPool = 本次扫描消失的 active 物理文件 ∪ 既有 missing_file 物理文件
  // (从而同时支持：外部移动/重命名、缺失文件拷回原路径或新路径自动转正)
  byFsResId <- HashMap<String, List<PhysicalFile>>()
  byDocId   <- HashMap<Int64,  List<PhysicalFile>>()
  bySize    <- HashMap<Int64,  List<PhysicalFile>>()
  for f in disappearedPool:
    if f.fsResourceId != null: byFsResId[f.fsResourceId].add(f)
    if f.documentId > 0:       byDocId[f.documentId].add(f)
    bySize[f.fileSizeBytes].add(f)

  consumedFileIds <- HashSet<String>()
  reboundPairs    <- List<(oldFile, newEntry, method, verifiedFullHash?)>()
  afterTier1      <- List<StageAEntry>()

  // ---- Tier 1: APFS 原生文件身份零打开重绑 (O(k + D), 0 open) ----
  for entry in appearedEntries:
    cands <- empty List
    if entry.fsResourceId != null: cands.addAll(byFsResId[entry.fsResourceId])
    if cands.isEmpty and entry.documentId > 0: cands.addAll(byDocId[entry.documentId])
    cands <- filter(cands, old =>
      old.fileId not in consumedFileIds
      AND old.fileSizeBytes == entry.fileSizeBytes
      AND old.mtimeNs == entry.mtimeNs
      AND (entry.generationId == null OR old.generationId == null OR entry.generationId == old.generationId)
    )
    if cands.length == 1:
      reboundPairs.add((cands[0], entry, "tier1_fs_id", cands[0].fullContentHash))
      consumedFileIds.add(cands[0].fileId)
    else:
      afterTier1.add(entry)

  // ---- Tier 2 预处理: 仅对存在同字节消失候选的新路径算 4 点 192KB 指纹并按 (size, qHash) 预分组 ----
  // 预分组使双向防争抢检查严格为 O(1)，消除 V1 的 O(k^2) 风险
  appearedBySizeQHash <- HashMap<(Int64, String), List<StageAEntry>>()
  trulyNew            <- List<StageAEntry>()
  for entry in afterTier1:
    sizeCands <- filter(bySize[entry.fileSizeBytes], old => old.fileId not in consumedFileIds)
    if sizeCands.isEmpty:
      trulyNew.add(entry) // 0 open，直接判全新文件
      continue
    qHash <- compute4Point192kSha256(entry.absUrl, entry.fileSizeBytes)
    appearedBySizeQHash[(entry.fileSizeBytes, qHash)].add(entry)

  // ---- Tier 2 & Tier 3: 双向唯一 + 音频规格核验 + 全量哈希升级 ----
  for ((size, qHash), newGroup) in appearedBySizeQHash:
    oldCands <- filter(bySize[size], old =>
      old.fileId not in consumedFileIds AND old.quickContentHash == qHash
    )
    if oldCands.isEmpty:
      trulyNew.addAll(newGroup)
      continue

    // 情况 A: 新路径出现多份相同 (size, qHash) 副本，无法确认哪份继承旧身份 → 保守拒绝自动重绑
    if newGroup.length > 1:
      for e in newGroup:
        recordScanIssue("rebind_ambiguous_duplicate_appeared", e.relativePath)
        trulyNew.add(e)
      continue

    entry <- newGroup[0]
    if oldCands.length == 1:
      old <- oldCands[0]
      // V2 关键加固 1: 若旧记录已有 fullContentHash，强制全量 SHA-256 逐字节确证
      if old.fullContentHash != null:
        fHash <- computeFullSha256(entry.absUrl)
        if fHash == old.fullContentHash:
          reboundPairs.add((old, entry, "tier2_full_verified", fHash))
          consumedFileIds.add(old.fileId)
        else:
          recordScanIssue("rebind_full_hash_mismatch", entry.relativePath)
          trulyNew.add(entry)
        continue

      // V2 关键加固 2: 旧记录尚未缓存 fullHash 时，追加 FFmpeg 轻量音频规格头校验
      // 要求 codec / sample_rate / bit_depth / channels / total_pcm_frames 全部精确一致
      spec <- ffmpegProbeTechSpecs(entry.absUrl)
      if spec != null AND specsStrictlyEqual(spec, old):
        reboundPairs.add((old, entry, "tier2_4pt_and_spec", null))
        consumedFileIds.add(old.fileId)
      else:
        recordScanIssue("rebind_spec_mismatch", entry.relativePath)
        trulyNew.add(entry)
    else:
      // Tier 3: 多旧候选歧义，仅当所有候选均具备 fullContentHash 且严格唯一命中时重绑
      if all(oldCands, old => old.fullContentHash != null):
        fHash <- computeFullSha256(entry.absUrl)
        fCands <- filter(oldCands, old => old.fullContentHash == fHash)
        if fCands.length == 1:
          reboundPairs.add((fCands[0], entry, "tier3_full_hash", fHash))
          consumedFileIds.add(fCands[0].fileId)
          continue
      recordScanIssue("rebind_ambiguous_multiple_candidates", entry.relativePath)
      trulyNew.add(entry)

  return (reboundPairs, trulyNew, consumedFileIds)
```

> **安全性与性能平衡说明**：
> - 未命中任何同字节消失文件的新文件仍保持 **0 额外重关联读取**；
> - 4 点 192 KB 采样穿透 33%/66% 音频荷载区 + 精确字节数 + 音频技术规格五元组核验 + 双向唯一约束，极大消除大封面/静音尾段引起的误关联；
> - 若文件曾通过重复检测或备份导出缓存了 `full_content_hash`，重关联直接升级为逐字节 SHA-256 精确校验。

### 3.4 物理文件夹移动 / 重命名与前缀区间更新（修复 `%`、`_` 通配符缺陷）`[设计推断]`

#### 1. 杜绝 `LIKE` 通配符污染的精确目录前缀匹配（已在 SQLite 3.50.4 验证）

V1 使用 `LIKE oldDir || '/%'` 会在文件夹名含 `_`（如 `Mahler_3`）或 `%`（如 `100% Classic`）时误匹配兄弟目录（如 `MahlerA3`、`100X Classic`）。V2 **严禁在目录路径前缀匹配中使用 `LIKE`**，统一改用 UTF-8 字节序区间谓词（因 ASCII `'/' = 0x2F` 紧邻 `'0' = 0x30`，二者之间无其他字符，且天然命中 B-Tree 范围索引）：

```sql
-- 精准匹配 oldDir 自身及其所有子孙路径，对 %, _, !, ', CJK, Emoji 100% 免疫
UPDATE physical_files
SET source_uri = CASE
      WHEN source_uri = :oldDir THEN :newDir
      ELSE :newDir || substr(source_uri, length(:oldDir) + 1)
    END,
    cue_relative_path = CASE
      WHEN cue_relative_path IS NULL THEN NULL
      WHEN cue_relative_path = :oldDir THEN :newDir
      WHEN cue_relative_path >= (:oldDir || '/') AND cue_relative_path < (:oldDir || '0')
        THEN :newDir || substr(cue_relative_path, length(:oldDir) + 1)
      ELSE cue_relative_path
    END,
    updated_at_ms = :nowMs
WHERE (source_uri = :oldDir OR (source_uri >= (:oldDir || '/') AND source_uri < (:oldDir || '0')))
  AND status IN ('active', 'corrupt_unreadable', 'missing_file');
```

- 对 `albums`、`track_lyrics.auto_external_relpath`、`album_aux_files.relative_path` 均使用完全相同的 `folder_rel_path` / `relative_path` 区间谓词；
- 对受影响的 `albums`（通常仅 1～数十字条）和 `correction_rules`，在单事务内读出后由 Dart 按规范格式重建 `origin_key`（如 `native_dir://<newFolder>|<normTag>`、`custom_folder://<newFolder>`、`native_cue://<newCuePath>`），避免对 `|` 分隔符做脆弱 SQL 字符串拼接。

#### 2. 外部（「文件」App）重命名或移动目录

Stage A 同时采集所有物理目录的 `(dir_rel_path, dir_fs_resource_id)`。若某 `custom_folder` 自设专辑的 `folder_rel_path` 消失，优先按 `folder_fs_res_id` 唯一匹配新路径并更新；若无法唯一匹配则将自设专辑置 `status = 'missing_folder'` 灰显保留，不强行改绑。

### 3.5 文件系统变更与数据库事务的崩溃恢复、补偿与安全清理协议（V2 新增）`[设计推断]`

文件系统操作与 SQLite 事务无法共享跨子系统硬件原子性。为以最小工程复杂度消除所有中间崩溃窗口（CUE 半途移入、物理删文件半途崩溃、目录移动后未写库），引入单张轻量操作日志表 **`fs_operation_journal`** 与 **`ActiveWorkRegistry`** 作业租约：

| 操作类型 | Phase 1 (`prepared`) | Phase 2 (物理 FS 变更) | Phase 3 (`db_committed`) | Phase 4 (`cleanup`) | 崩溃后冷启动自动恢复策略 (`recoverPendingFsOperations`) |
| --- | --- | --- | --- | --- | --- |
| **`move_file` / `move_folder`** | 写入 `src`, `dst` 到 journal 并提交 | APFS 原子 `moveItem(src → dst)` | 单事务前缀区间更新 DB + journal 置 `db_committed` | 删除 journal 行 | 若 `phase=prepared`：① `src` 在 `dst` 不在 → 回滚删 journal；② `dst` 在 `src` 不在 → **前滚**执行幂等 DB 更新并完结。 |
| **`delete_file`**（显式二次确认物理删除） | 写入 `src`, `stageDir = jobs/del-<id>/` 到 journal | **原子移至可逆暂存区** `moveItem(src → stageDir)` | 单事务从曲库/专辑/收藏/歌单/历史彻底清理 + journal 置 `db_committed` | 删除 `stageDir` + 删除 journal 行 | 若 `phase=prepared` 且文件仍在 `stageDir` → **回滚移回 `src`**（DB 未提交，原件 0 丢失）；若 `phase=db_committed` → **前滚删除 `stageDir`**。 |
| **`cue_split` / `cue_merge`** | 写入 `oldPaths`, `expectedNewPaths`, `workDir = jobs/cue-<id>/` | 空间预检 (`≥ 1.2× + 100 MB`) → 转码至 `workDir` → PCM 帧数与逐样值 SHA-256 校验 → 检查目标无重名后逐一移入 `Documents/Music/`（任一移入失败立刻把已移入文件回滚移回 `workDir`） | 单事务插入新 `physical_files`、原子重绑全部 $N$ 条 `track_id`、将旧文件路径及新文件预期 `(size, quickHash)` 写入 `pending_file_cleanups` + journal 置 `db_committed` | 逐项核验新文件存在且大小匹配后，删除旧文件与 `workDir` + 清理 journal 与 `pending_file_cleanups` | 若 `phase=prepared` → DB 未改，按 journal 中新文件校验摘要清除任何已半途移入目标目录的残留输出、删 `workDir`，**完整保原件**；若 `phase=db_committed` → **前滚安全清理**：先校验新文件完好，再删旧文件与 `workDir`。 |

- **严格启动顺序**：每次冷启动在开放扫描器之前，先串行执行 `recoverPendingFsOperations()`，再清扫不在活跃/未决日志清单中的孤儿 `tmp/fidelune-work/jobs/` 目录。
- **单点冲突保护**：所有物理写入操作必须在 `FsMutationLock` 互斥锁下执行，期间不与增量扫描并发。

### 3.6 扫描复杂度与性能预期（严守证据口径）

设曲库总音频文件数为 $N$，本次变化文件数为 $k$（含新增/修改/移动），消失与缺失池大小为 $D$，唯一新封面数为 $c \le k$，目录最大嵌套深度为 $d$（通常 $d \le 8$），升级全量哈希的歧义文件数为 $k_{\text{esc}}$（平均文件大小 $\overline{S}$），受变化影响的原生专辑集合为 $A_k$：

| 阶段 | 渐近时间复杂度 | 渐近空间复杂度 | 既有实测参考与待验证目标 |
| --- | --- | --- | --- |
| **Stage A（Swift 枚举 + Fast-Path）** | $O(N)$ | $O(N)$（内存索引约 240～320 B/条） | `[P1 真机/自动化已验证]` iOS Simulator 500 微型 WAV 无变化重扫 `stage_a_enum_ms = 357 ms`、`0 open`；iPhone 17 真机 3 文件外部新增 `stage_a_enum_ms = 4 ms`。<br/>`[待实测验证]` 10,000 / 50,000 首真实曲库真机枚举耗时须在 P5-T2 实测校准。 |
| **Stage A.5（三级重关联）** | $O(k + D + k_{\text{esc}} \cdot \overline{S})$ | $O(D + k)$ | 正常无歧义移动时 $k_{\text{esc}} = 0$，仅与变化量与缺失池线性相关 `[设计推断]`。 |
| **Stage B（受限并发只读解析）** | $O(k \cdot T_{\text{parse}} + c \cdot T_{\text{img}})$ | $O(B)$（批大小 $B = 50$） | `[G1/P2 已批准基线]` `QUALITY_BENCHMARKS.md` 万首首次扫描初始目标 ≤ 60 s（无变化重扫 `0 parse`）；实际耗时受格式/封面/并发限速影响，属 **`[待实测验证]`**。 |
| **Stage C（缺失 + 自设专辑 + FTS5 + 粗筛签名）** | $O\big(D + k \cdot d + k \log N + \sum_{a \in A_k} |a|\log|a|\big)$ | $O(B + |F_c|)$ | 通过将全部 `custom_folder` 路径建入哈希表并逐层枚举变化文件的 $d$ 个祖先路径，将自设专辑同步从 $O(k \cdot |F_c|)$ 降至 $O(k \cdot d)$ `[设计推断]`。 |

---

## 4. 曲库组织、纠错、删除与限期恢复的数据一致性

### 4.1 重复原生专辑严格内容一致判定算法 `[设计推断]`

严格遵循 `V1_PRODUCT_RULES.md` M2.2 红线：**只有两张原生专辑包含的全部实际文件内容完全一致时，才列为重复候选；文件名、标签、标题、作者、曲目数、部分文件重叠均不构成删除推荐；绝不自动删除**。

1. **参与集合**：仅 `album_kind = 'native'`、`status = 'active'`、包含 `≥ 1` 首曲目且无 `missing_file` / `corrupt_unreadable` / `replaced_conflict` 的原生专辑。
2. **Level 1 粗筛（0 磁盘 I/O）**：对受变更影响的原生专辑计算文件精确字节数升序多集合签名 `content_size_sig`（附带文件数 $m$）；仅 `COUNT(*) > 1` 的碰撞组进入下一级。
3. **Level 2 中筛（0 额外 I/O）**：比对组内各专辑的 `(file_size_bytes, quick_content_hash)` 排序多集合签名；不等即排除。
4. **Level 3 最终确证（惰性全量 SHA-256）**：对仍相等的碰撞组，在后台低优先级队列惰性计算尚无 `full_content_hash` 的物理文件并持久化缓存（遵从 §2.1 失效不变式），再计算最终多集合权威签名：
   $$\text{content\_full\_sig}(A) = \text{SHA256}\Big(m \parallel \text{sort}\big(\{\!\!\{ \text{full\_sha256}(f) \mid f \in \text{Files}(A) \}\!\!\}\big)\Big)$$
   仅当 `content_full_sig` 相等且文件数 $m$ 相等（逐字节 1-to-1 双射）时列为重复候选组。
5. **用户逐组指定保留对象后的提交**：单事务将未保留专辑置 `status = 'suppressed_duplicate'`、取消未保留专辑收藏并隐藏其原生曲目索引（保留原件与标签 0 改动），写入 `correction_rules(rule_type='dedup_suppress_album')`（同时锚定 `origin_key` 与 `content_full_sig`）和独立 `recovery_records(record_type='album')`。

### 4.2 多维分类（人物与团体 / 风格）与 B3-4 分类优先 `[设计推断]`

1. **两维度模型**：固定 `dimension IN ('person_group', 'genre')`，`person_group` 保留 `role_hint`（`composer`/`performer`/`artist`/`conductor`/`ensemble`/`mixed`）。
2. **首次识别与防重扫回流**：TagLib 多值标签拆分写入 `track_categories(source='auto_tag', is_excluded=0)`；用户手动从某曲目移除自动分类时将 `is_excluded` 置 `1` 而不物理删行，后续重扫尊重 `is_excluded = 1` 不再回流。用户删除分类项时将其置 `status = 'suppressed'`，同步写入 `correction_rules(rule_type='remove_category')` 与 `recovery_records(record_type='category')`。
3. **文件夹名建议**：仅落盘 `folder_category_suggestions(status='pending')`，必须用户确认后才转为真实分类归属，绝不自动改分类。
4. **分类优先（B3-4）**：分类查询直接关联 `track_categories(is_excluded=0)` 与 `tracks(status='active')` 聚合到专辑，**绝不叠加 `album_favorites` / `sys_favorites` 过滤**；从分类进入专辑详情仅展示该专辑内全部匹配曲目并以此建立新起播范围。

### 4.3 五类易混操作的严格语义矩阵

| 操作类型 | 范围与入口 | `Documents/Music/` 原件 | 索引（`physical_files` / `albums` / `tracks`） | 收藏与歌单 | 持久纠错标记 | 限期恢复记录 |
| --- | --- | --- | --- | --- | --- | --- |
| **1. 取消单曲收藏** | 任意星标 / 曲目菜单 | 0 改动 | 保持 `active` | 从 `sys_favorites` 删除；若为专辑最后一星且无整张收藏，专辑离首页 | 无 | 无 |
| **2. 取消整张收藏** | 专辑详情主操作 | 0 改动 | 保持 `active` | 仅删 `album_favorites`；保留单曲收藏 | 无 | 无 |
| **3. 从曲库移除** | **仅限整张专辑**（禁止单曲） | **保留原件与标签（0 改动）** | `physical_files` 保持 `active`（保证零重解析追踪）；`album` 与原生 `tracks` 置 `removed_from_library` | 清除整张收藏 + 该专辑全部单曲收藏；自定义歌单中归属处理见 §9 `P-6` | 写入 `remove_album`（阻止普通重扫带回；显式「重新加入曲库」解除） | 写入独立专辑恢复记录（默认 30 天） |
| **4. 删除原始文件** | 仅「文件管理」二级入口（显眼警告+二次确认；CUE 单曲拦截） | **经可逆暂存区后真实物理删除** | 成功后级联清理或标废 `deleted_physical` | 从资料库、收藏、常规专辑、自设专辑、歌单及历史彻底移除 | 无 | **无**（不可逆物理删除） |
| **5. 扫描发现缺失** | 完整枚举结束后自动检出 | 外部已被移走/删 | `file` 与 `track` 标 `missing_file` | **灰显保留索引**供排查、主动清理或文件回位重绑 | 无 | 无 |

### 4.4 方案 B：持久纠错标记与限期恢复记录双轨状态机

```mermaid
stateDiagram-v2
    state "轨道 1：correction_rules (持久生效 · 永不过期)" as Track1 {
        [*] --> RuleActive: 纠错确认 / 整张移除 / 删除分类
        RuleActive --> RuleActive: 普通重扫 / 外部目录移动 / 清缓存 / 恢复记录到期
        RuleActive --> RuleReleased: 用户显式「恢复」或「重新加入曲库」
    }

    state "轨道 2：recovery_records (7/30/90/180天 · 独立于缓存)" as Track2 {
        [*] --> Recoverable: 生成独立快照记录 (记原始 deleted_at_ms)
        Recoverable --> MissingSource: 尝试恢复时全部原文件缺失 (不建灰专辑)
        MissingSource --> Recoverable: 原文件放回并可靠重绑后再次恢复
        Recoverable --> Restored: 恢复成功 (幂等防重，不再重复创建)
        Recoverable --> ExpiredPurged: now - deleted_at_ms >= retention_days (含改短期限即时重算)
        MissingSource --> ExpiredPurged: now - deleted_at_ms >= retention_days
        ExpiredPurged --> [*]: 永久物理删除 (改长期限不复活; 轨道1仍有效)
    }
```

- **修改恢复期限即时重算**：单事务执行 `DELETE FROM recovery_records WHERE status IN ('recoverable', 'missing_source') AND (:nowMs - deleted_at_ms) >= (:newDays * 86400000);`，已清理记录不复活，且绝不触碰 `correction_rules`。
- **可验证身份恢复与冲突拦截**：
  - 专辑恢复优先按原 `file_id`（因 `physical_files` 始终保持追踪，外部移动后仍可定位！）核验原件存活，次之按加强重关联规则核验；若全部原件缺失则置 `missing_source` 并保留恢复记录、**不创建灰色空专辑**；同名不同身份专辑各自独立，绝不自动合并；已 `restored` 记录幂等拦截。
  - 分类恢复检测同 `dimension` 活跃 `name_norm` 冲突，冲突时弹窗交用户改任一方名称或取消，禁止静默覆盖或合并。

---

## 5. 播放上下文、历史及相关状态持久化

### 5.1 无独立临时队列的上下文快照模型 `[G1/P2 已批准基线]` + `[设计推断]`

严格遵循「取消独立管理的临时播放队列」红线：每次发起新播放时，将当前入口展示的有序 `track_id` 列表冻结写入 `playback_context_items` 表。展开/收起专辑收藏视图、历史增删淘汰及冷启动后，均严格保持已建立的播放范围。

| 起播入口 | `context_source_kind` | 冻结写入 `playback_context_items` 的曲目集 | 辅助视图副标题示例 |
| --- | --- | --- | --- |
| 资料库首页进入（折叠收藏视图） | `album_favorites` | 该专辑当前展示的已收藏曲目（按碟号、曲号） | `专辑名 · 收藏曲目` |
| 完整专辑视图 | `album_full` | 该专辑全部有效曲目（按碟号、曲号） | `专辑名 · 完整专辑` |
| 分类全部 / 分类进入专辑 | `category_all` / `category_album` | 当前分类（或该专辑内）全部匹配曲目（B3-4 不叠加收藏过滤） | `马勒 · 匹配曲目` / `专辑名 · 马勒` |
| 自定义歌单 / 内置「收藏」 | `playlist` / `favorites` | 当前歌单视图顺序（自定义或当前自动排序） | `歌单名` / `收藏` |
| 系统「播放历史」 | `history` | 点击时刻完整倒序历史快照（允许同 `track_id` 多次出现，以 `position` 区分） | `播放历史` |
| 页内搜索结果（点击曲目） | `search_tracks` | 当前搜索匹配的全部曲目集合（非仅首屏 5 条） | `搜索结果 · “关键词”` |
| 无列表独立单曲 | `single_track` | 仅该单曲 1 项 | `单曲` |

> **位置导航不变式（V2 补强）**：若上下文中某首曲目在后台被用户物理删除导致 `playback_context_items` 级联删除该行（使 `position` 序列出现空洞，如 `0, 1, 3, 4`），上下曲导航一律按 `ORDER BY position ASC`（或 `shuffle_order ASC`）查相邻行（`WHERE position > :cur ORDER BY position ASC LIMIT 1`），绝不假设 `cur + 1` 连续存在。

### 5.2 播放模式、随机洗牌、跨规格保护与坏文件熔断 `[设计推断]`

1. **四种模式**：`sequential`、`repeat_all`、`repeat_one`、`shuffle`。切入 `shuffle` 时固定当前播放项为 `shuffle_order = 0`，对其余项执行 Fisher-Yates 洗牌并落盘 `playback_context_items.shuffle_order`，确保冷启动后上一首/下一首轨迹连贯。
2. **同规格预取与跨规格重配** `[G1/P2 已批准基线]`：相邻曲目规格兼容（且非 DSD）时经 `enqueueGaplessNext` 走原生无缝队列；跨规格时不强塞无缝队列，自然播完后由原生宿主静音重配输出规格（绝不以重采样换无缝）。
3. **损坏/缺失文件熔断**：推进切歌或收到 `onPlaybackError` 时自动跳过不可播曲目并记录至当前会话 `failedPositions`；若连续失败数达到上下文总数 $M$，立即熔断停止并提示，杜绝循环模式下无限重试。

### 5.3 锁屏后台进度同步、80% 完播判定与事件幂等性（V2 架构重构）`[设计推断]`

V1 在「锁屏暂停进度推送」与「依赖进度推送触发 80% 完播及 5 s 进度落盘」之间存在逻辑矛盾。V2 将播放遥测彻底拆分为**两类独立通道**，彻底解决锁屏聆听漏判与能耗冲突：

| 事件通道 | 触发方与频率 | 锁屏/后台是否活跃 | 职责与能耗 |
| --- | --- | :---: | --- |
| **1. 高频 UI 进度节拍** (`onUiPositionTick`) | Swift 仅在前台亮屏时每 `~250 ms` 推送 | **否（锁屏/退后台暂停）** | 仅驱动屏幕进度条与同步歌词高亮；熄屏 0 Flutter UI 唤醒，省电。 |
| **2. 常驻领域里程碑事件** | Swift 复用其已有的 1 Hz `MPNowPlayingInfoCenter` 维护时钟及状态钩子评估并按需推送 | **是（前台与锁屏后台均活跃）** | ① `onRenderConfirmed(loadSeq, token, trackId, startedAtMs)`：首帧真实 PCM 渲染确认后触发 1 次；<br/>② `onCompletionThresholdReached(loadSeq, token, trackId, posMs)`：在 Swift 侧实时检测 `durationMs > 0 && posMs >= durationMs * 0.8`（含用户拖动 Seek 及自然播完 `eof` 兜底），**每曲单次播放最多触发 1 次**；<br/>③ `onProgressCheckpoint(loadSeq, token, trackId, posMs)`：仅当用户开启「恢复到上次播放秒数」时启用，前台每 **5 s**、锁屏/后台每 **15 s** 触发一次（每分钟仅 4 次轻量写入），并在 `pause` / `seekCommit` / `trackSwitch` / `routeRemoval` / `interruptionBegin` / `willEnterBackground` 立即触发一次。 |

#### 状态同步与事件幂等性机制

1. **单调代际编号（`loadSeq`）与唯一令牌（`playbackToken`）**：
   - Dart 每次向原生下发 `loadTrack` 或原生自动无缝切入预取曲目时，绑定严格单调递增的 `loadSeq` 与全局唯一 `playbackToken`（UUIDv4）。
   - Dart 接收任何回调（`onRenderConfirmed` / `onCompletionThresholdReached` / `onProgressCheckpoint` / `onTrackEnded` / `onPlaybackError` / `onUiPositionTick`）时，先检查 `event.loadSeq == currentLoadSeq`（无缝自动切歌时允许接收已确认预取的 `nextLoadSeq` 并原子推进 `currentLoadSeq`）；任何 `event.loadSeq < currentLoadSeq` 的过期事件一律丢弃，杜绝快速连续切歌时旧曲 `onTrackEnded` 误切新曲。
2. **业务写入幂等集合**：
   - Dart 内存维护有界集合 `recordedHistoryTokens` 与 `recordedCompletionTokens`（按 `playbackToken` 判重）：
     - `onRenderConfirmed` 仅在首次收到该 `playbackToken` 时，在单事务中插入 `play_history`、裁剪至最近 500 条并更新 `tracks.has_ever_played = 1 / play_count + 1`；
     - `onCompletionThresholdReached` 仅在首次收到该 `playbackToken` 时执行 `UPDATE tracks SET has_completed_80pct = 1 WHERE track_id = ? AND has_completed_80pct = 0`；
   - 回前台（`onForegroundResumed`）时，Dart 主动调用一次 `PlaybackHostApi.getPlaybackSnapshot()` 立即对齐最新曲目、位置、播放态与路由，消除熄屏期间的 UI 展示偏移。
3. **冷启动暂停恢复**：读取 `playback_state` + `playback_context_items`，依设置定位至曲首（默认）或 `saved_position_ms`，**始终保持暂停态**，迷你播放器立即呈现。

### 5.4 运行态与持久化状态边界表

| 状态项 | 持久化位置 | 冷启动行为 | 切换一级板块行为 |
| --- | --- | --- | --- |
| 当前播放上下文、曲目、模式、进度 | `library.sqlite` (`playback_state` + `playback_context_items`) | 恢复上次曲目/范围/模式，按设置定位曲首或上次秒数，**保持暂停** | 保持并继续播放 |
| 播放历史（最近 500 条） | `library.sqlite` (`play_history`) | 保留 | 保留 |
| 应用设置（默认首页、恢复模式、恢复期限、缓存上限、显示模式、首次 15 s 引导已完成） | `library.sqlite` (`app_settings`) | 保留 | 保留 |
| 本地最近搜索词 | `library.sqlite` (`recent_searches`，分桶/上限见 §9 `P-13`) | 保留（可单删/清空） | 保留 |
| 四页独立子导航栈、滚动位置、当前搜索输入词、临时筛选与排序、歌单编辑未完成多选 | **仅内存（Riverpod）** | **重置**，进入用户指定默认首页 | 独立保持，切回恢复 |

---

## 6. SQLite + Drift 数据库设计、检索、事务、迁移与缓存管理

### 6.1 核心实体关系图（ER Diagram）

```mermaid
erDiagram
    physical_files ||--o{ tracks : "file_id (1:N for CUE)"
    albums ||--o{ tracks : "native_album_id"
    albums ||--o{ album_tracks : "album_id"
    tracks ||--o{ album_tracks : "track_id"
    albums ||--o| album_favorites : "album_id (整张收藏)"
    playlists ||--o{ playlist_items : "playlist_id"
    tracks ||--o{ playlist_items : "track_id (含内置收藏)"
    categories ||--o{ track_categories : "category_id"
    tracks ||--o{ track_categories : "track_id"
    tracks ||--o| track_lyrics : "track_id"
    albums ||--o{ album_aux_files : "album_id"
    tracks ||--o{ play_history : "track_id"
    tracks ||--o{ playback_context_items : "track_id"
    correction_rules ||--o{ recovery_records : "rule_id (软关联)"
    scan_runs ||--o{ scan_issues : "scan_run_id"
    fs_operation_journal ||--o{ pending_file_cleanups : "op_id (崩溃补偿关联)"
```

### 6.2 完整核心数据库 Schema（V2 校验版 SQLite DDL）

> **统一类型与约束规范**：业务主键用小写 UUIDv4 `TEXT`，递增流水用 `INTEGER PRIMARY KEY AUTOINCREMENT`；时间戳统一为 UTC Epoch 毫秒 `INTEGER`；全部连接强制 `PRAGMA foreign_keys = ON`。下方完整 DDL 已在本地 SQLite `3.50.4` 通过建表与索引可执行性验证（不含 iOS 打包态验证）。

```sql
-- ============================================================================
-- 1. 四维核心表：physical_files / albums / tracks / album_tracks
-- ============================================================================

CREATE TABLE physical_files (
  file_id              TEXT PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  source_uri           TEXT NOT NULL,              -- local 时强制为相对 Documents/Music/ 的 NFC POSIX 路径
  file_size_bytes      INTEGER NOT NULL,           -- 精确 Int64 字节数，严禁 MB 近似
  mtime_ns             INTEGER NOT NULL,
  fs_resource_id       TEXT,                       -- iOS URLResourceKey.fileResourceIdentifierKey
  document_id          INTEGER,                    -- iOS URLResourceKey.documentIdentifierKey
  generation_id        TEXT,                       -- iOS URLResourceKey.generationIdentifierKey
  file_protection      TEXT,

  -- 内聚 Content Identity（音频技术规格 + 分层指纹）
  codec                TEXT NOT NULL,              -- flac/alac/wav/wv/mp3/aac/opus/aiff/ape/dsf/dff/unreadable
  is_lossless          INTEGER NOT NULL DEFAULT 0 CHECK (is_lossless IN (0, 1)),
  is_dsd               INTEGER NOT NULL DEFAULT 0 CHECK (is_dsd IN (0, 1)),
  sample_rate          INTEGER NOT NULL DEFAULT 0, -- Hz
  bit_depth            INTEGER,                    -- 有效位深；有损或未知为 NULL
  channels             INTEGER NOT NULL DEFAULT 0,
  bitrate_kbps         INTEGER,
  total_pcm_frames     INTEGER NOT NULL DEFAULT 0,
  duration_ms          INTEGER NOT NULL DEFAULT 0,
  quick_hash_algo      TEXT NOT NULL DEFAULT '4pt_192k_v1',
  quick_content_hash   TEXT NOT NULL,              -- 4点192KB音频荷载穿刺 SHA-256
  full_content_hash    TEXT,                       -- 惰性计算；任何文件变更/retag 必须立即清空重算
  artwork_sha256       TEXT,                       -- 内嵌封面原始字节 SHA-256

  -- CUE 整轨关联与变更感知
  is_cue_image         INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_image IN (0, 1)),
  cue_relative_path    TEXT,
  cue_size_bytes       INTEGER,
  cue_mtime_ns         INTEGER,

  -- 仅表达物理文件存在状态（与曲库移除状态彻底解耦）
  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'missing_file', 'replaced_conflict', 'corrupt_unreadable', 'deleted_physical')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_files_active_uri
  ON physical_files(source_type, source_uri)
  WHERE status IN ('active', 'corrupt_unreadable');
CREATE INDEX idx_files_fs_res    ON physical_files(fs_resource_id) WHERE fs_resource_id IS NOT NULL;
CREATE INDEX idx_files_doc_id    ON physical_files(document_id)    WHERE document_id IS NOT NULL;
CREATE INDEX idx_files_size_qh   ON physical_files(file_size_bytes, quick_content_hash);
CREATE INDEX idx_files_fullhash  ON physical_files(full_content_hash) WHERE full_content_hash IS NOT NULL;
CREATE INDEX idx_files_status    ON physical_files(status);

CREATE TABLE albums (
  album_id             TEXT PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  album_kind           TEXT NOT NULL DEFAULT 'native'
                       CHECK (album_kind IN ('native', 'custom_folder')),
  origin_key           TEXT NOT NULL,              -- native_dir://... | native_cue://... | custom_folder://...
  folder_rel_path      TEXT NOT NULL,              -- 原生专辑主目录或 custom_folder 根目录（供精确区间更新）
  folder_fs_res_id     TEXT,                       -- 目录 APFS resource id，抗外部重命名
  title_raw            TEXT NOT NULL,
  title_display        TEXT NOT NULL,
  artist_display       TEXT NOT NULL DEFAULT '',
  year                 INTEGER,
  release_date_raw     TEXT,
  record_label_raw     TEXT,
  copyright_raw        TEXT,
  description_raw      TEXT,
  cover_artwork_sha256 TEXT,
  badge_flags          INTEGER NOT NULL DEFAULT 0, -- 位掩码: 1=含CD, 2=含Hi-Res, 3=兼有
  content_size_sig     TEXT,                       -- Level 1 重复候选粗筛签名（曲目变更即置 NULL 重算）
  content_full_sig     TEXT,                       -- Level 3 全量 SHA-256 重复候选签名（变更即置 NULL）
  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'removed_from_library', 'suppressed_duplicate', 'missing_folder', 'deleted_physical')),
  added_at_ms          INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_albums_active_origin
  ON albums(source_type, origin_key)
  WHERE status = 'active';
CREATE INDEX idx_albums_kind_status  ON albums(album_kind, status, added_at_ms DESC);
CREATE INDEX idx_albums_folder_path  ON albums(folder_rel_path);
CREATE INDEX idx_albums_size_sig     ON albums(content_size_sig) WHERE album_kind = 'native' AND status = 'active';
CREATE INDEX idx_albums_full_sig     ON albums(content_full_sig) WHERE album_kind = 'native' AND status = 'active';

CREATE TABLE tracks (
  track_id             TEXT PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local',
  file_id              TEXT NOT NULL REFERENCES physical_files(file_id) ON DELETE RESTRICT,
  native_album_id      TEXT NOT NULL REFERENCES albums(album_id) ON DELETE RESTRICT,

  is_cue_track         INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_track IN (0, 1)),
  cue_track_no         INTEGER NOT NULL DEFAULT 0,
  start_frame          INTEGER NOT NULL DEFAULT 0,
  end_frame            INTEGER NOT NULL DEFAULT 0,
  pregap_start_frame   INTEGER,

  title_raw            TEXT NOT NULL,
  artist_raw           TEXT NOT NULL DEFAULT '',
  album_raw            TEXT NOT NULL DEFAULT '',
  album_artist_raw     TEXT NOT NULL DEFAULT '',
  composer_raw         TEXT NOT NULL DEFAULT '',
  genre_raw            TEXT NOT NULL DEFAULT '',
  year                 INTEGER,
  disc_number          INTEGER NOT NULL DEFAULT 1,
  disc_total           INTEGER,
  track_number         INTEGER NOT NULL DEFAULT 0,
  track_total          INTEGER,
  duration_ms          INTEGER NOT NULL DEFAULT 0,
  audio_badge          TEXT NOT NULL DEFAULT 'none' CHECK (audio_badge IN ('none', 'cd', 'hi_res')),
  artwork_sha256       TEXT,
  has_embedded_lyrics  INTEGER NOT NULL DEFAULT 0 CHECK (has_embedded_lyrics IN (0, 1)),
  raw_tags_json        TEXT,

  has_ever_played      INTEGER NOT NULL DEFAULT 0 CHECK (has_ever_played IN (0, 1)),
  has_completed_80pct  INTEGER NOT NULL DEFAULT 0 CHECK (has_completed_80pct IN (0, 1)),
  play_count           INTEGER NOT NULL DEFAULT 0,
  first_played_at_ms   INTEGER,
  last_played_at_ms    INTEGER,

  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'missing_file', 'replaced_conflict', 'removed_from_library', 'deleted_physical')),
  added_at_ms          INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE INDEX idx_tracks_file        ON tracks(file_id);
CREATE INDEX idx_tracks_native_alb  ON tracks(native_album_id, disc_number, track_number);
CREATE INDEX idx_tracks_status      ON tracks(status);
CREATE INDEX idx_tracks_unplayed    ON tracks(status, has_ever_played);

CREATE TABLE album_tracks (
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  membership_kind      TEXT NOT NULL DEFAULT 'native'
                       CHECK (membership_kind IN ('native', 'logical_move', 'custom_folder_sync')),
  disc_number          INTEGER NOT NULL DEFAULT 1,
  track_number         INTEGER NOT NULL DEFAULT 0,
  added_at_ms          INTEGER NOT NULL,
  PRIMARY KEY (album_id, track_id)
);

CREATE INDEX idx_album_tracks_track ON album_tracks(track_id);
CREATE INDEX idx_album_tracks_order ON album_tracks(album_id, disc_number, track_number, added_at_ms);

-- ============================================================================
-- 2. 收藏与歌单表：整张收藏独立于单曲收藏（内置歌单 sys_favorites）
-- ============================================================================

CREATE TABLE album_favorites (
  album_id             TEXT PRIMARY KEY REFERENCES albums(album_id) ON DELETE CASCADE,
  favorited_at_ms      INTEGER NOT NULL
);

CREATE TABLE playlists (
  playlist_id          TEXT PRIMARY KEY,           -- 内置收藏固定 'sys_favorites'
  name                 TEXT NOT NULL,
  name_norm            TEXT NOT NULL,              -- 领域层同步拦截系统保留名 '收藏'/'播放历史'
  is_system            INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
  system_kind          TEXT CHECK (system_kind IS NULL OR system_kind IN ('favorites')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_playlists_unique_name ON playlists(name_norm);

CREATE TABLE playlist_items (
  item_id              INTEGER PRIMARY KEY AUTOINCREMENT,
  playlist_id          TEXT NOT NULL REFERENCES playlists(playlist_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  sort_order           INTEGER NOT NULL,           -- 步长 1024 稀疏整型；不加硬 UNIQUE 避免批量调序中途行碰撞
  added_at_ms          INTEGER NOT NULL,
  UNIQUE (playlist_id, track_id)
);

CREATE INDEX idx_playlist_items_order ON playlist_items(playlist_id, sort_order, item_id);
CREATE INDEX idx_playlist_items_track ON playlist_items(track_id, playlist_id, added_at_ms DESC);

-- ============================================================================
-- 3. 多维分类与文件夹建议表
-- ============================================================================

CREATE TABLE categories (
  category_id          TEXT PRIMARY KEY,
  dimension            TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  name_display         TEXT NOT NULL,
  name_norm            TEXT NOT NULL,
  role_hint            TEXT,
  source               TEXT NOT NULL DEFAULT 'auto_tag'
                       CHECK (source IN ('auto_tag', 'folder_suggestion', 'manual')),
  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'suppressed')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_categories_active_unique
  ON categories(dimension, name_norm)
  WHERE status = 'active';

CREATE TABLE track_categories (
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  category_id          TEXT NOT NULL REFERENCES categories(category_id) ON DELETE CASCADE,
  source               TEXT NOT NULL DEFAULT 'auto_tag' CHECK (source IN ('auto_tag', 'manual')),
  is_excluded          INTEGER NOT NULL DEFAULT 0 CHECK (is_excluded IN (0, 1)),
  updated_at_ms        INTEGER NOT NULL,
  PRIMARY KEY (track_id, category_id)
);

CREATE INDEX idx_track_cat_active ON track_categories(category_id, track_id) WHERE is_excluded = 0;

CREATE TABLE folder_category_suggestions (
  suggestion_id        TEXT PRIMARY KEY,
  folder_rel_path      TEXT NOT NULL,
  dimension            TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  suggested_name       TEXT NOT NULL,
  suggested_norm       TEXT NOT NULL,
  status               TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'dismissed')),
  created_at_ms        INTEGER NOT NULL,
  UNIQUE (folder_rel_path, dimension, suggested_norm)
);

-- ============================================================================
-- 4. 方案 B 双轨表：持久纠错标记 + 独立限期恢复记录
-- ============================================================================

CREATE TABLE correction_rules (
  rule_id              TEXT PRIMARY KEY,
  rule_type            TEXT NOT NULL CHECK (rule_type IN (
                         'remove_album', 'dedup_suppress_album', 'remove_category'
                       )),
  target_album_id      TEXT,
  target_origin_key    TEXT,
  target_content_sig   TEXT,
  target_dimension     TEXT,
  target_name_norm     TEXT,
  is_active            INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
  created_at_ms        INTEGER NOT NULL,
  released_at_ms       INTEGER
);

CREATE INDEX idx_corr_active_origin ON correction_rules(rule_type, target_origin_key) WHERE is_active = 1;
CREATE INDEX idx_corr_active_cat    ON correction_rules(rule_type, target_dimension, target_name_norm) WHERE is_active = 1;

CREATE TABLE recovery_records (
  record_id            TEXT PRIMARY KEY,
  record_type          TEXT NOT NULL CHECK (record_type IN ('album', 'category')),
  rule_id              TEXT REFERENCES correction_rules(rule_id) ON DELETE SET NULL,
  display_name         TEXT NOT NULL,
  display_name_norm    TEXT NOT NULL,
  reason_code          TEXT NOT NULL,
  snapshot_json        TEXT NOT NULL,
  status               TEXT NOT NULL DEFAULT 'recoverable'
                       CHECK (status IN ('recoverable', 'missing_source', 'restored')),
  deleted_at_ms        INTEGER NOT NULL,
  restored_at_ms       INTEGER
);

CREATE INDEX idx_recovery_type_status ON recovery_records(record_type, status, deleted_at_ms DESC);
CREATE INDEX idx_recovery_expiry      ON recovery_records(deleted_at_ms) WHERE status IN ('recoverable', 'missing_source');

-- ============================================================================
-- 5. 歌词与附属信息表（手动导入歌词落于 Application Support/imported_lyrics/）
-- ============================================================================

CREATE TABLE track_lyrics (
  track_id                   TEXT PRIMARY KEY REFERENCES tracks(track_id) ON DELETE CASCADE,
  manual_imported_filename   TEXT,                 -- 位于 Application Support/Fidelune/imported_lyrics/
  manual_imported_at_ms      INTEGER,
  auto_external_relpath      TEXT,                 -- 位于 Documents/Music/ 同目录同名只读原位读取
  auto_file_mtime_ns         INTEGER,
  detected_encoding          TEXT,
  last_parse_error           TEXT,
  updated_at_ms              INTEGER NOT NULL
);

CREATE TABLE album_aux_files (
  aux_id               TEXT PRIMARY KEY,
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  aux_kind             TEXT NOT NULL CHECK (aux_kind IN ('rip_log', 'folder_cover')),
  relative_path        TEXT NOT NULL,
  file_size_bytes      INTEGER NOT NULL,
  mtime_ns             INTEGER NOT NULL,
  UNIQUE (album_id, relative_path)
);

-- ============================================================================
-- 6. 播放上下文、恢复与最近 500 条历史表
-- ============================================================================

CREATE TABLE playback_state (
  singleton_id         INTEGER PRIMARY KEY CHECK (singleton_id = 1),
  current_track_id     TEXT REFERENCES tracks(track_id) ON DELETE SET NULL,
  current_position     INTEGER NOT NULL DEFAULT 0,
  play_mode            TEXT NOT NULL DEFAULT 'sequential'
                       CHECK (play_mode IN ('sequential', 'shuffle', 'repeat_all', 'repeat_one')),
  position_ms          INTEGER NOT NULL DEFAULT 0,
  context_source_kind  TEXT,
  context_source_id    TEXT,
  context_title        TEXT,
  context_subtitle     TEXT,
  updated_at_ms        INTEGER NOT NULL
);

CREATE TABLE playback_context_items (
  position             INTEGER PRIMARY KEY,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  shuffle_order        INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX idx_pb_ctx_shuffle ON playback_context_items(shuffle_order);

CREATE TABLE play_history (
  history_id           INTEGER PRIMARY KEY AUTOINCREMENT,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  played_at_ms         INTEGER NOT NULL,
  source_kind          TEXT NOT NULL DEFAULT 'unknown'
);

CREATE INDEX idx_play_history_recent ON play_history(played_at_ms DESC, history_id DESC);

-- ============================================================================
-- 7. 可重建全文检索、设置、扫描审计、FS 崩溃日志、缓存与备份防重表
-- ============================================================================

CREATE TABLE search_docs_meta (
  doc_rowid            INTEGER PRIMARY KEY AUTOINCREMENT,
  entity_type          TEXT NOT NULL CHECK (entity_type IN ('album', 'track', 'category_person', 'category_genre', 'playlist')),
  entity_id            TEXT NOT NULL,
  source_type          TEXT NOT NULL DEFAULT 'local',
  title_norm           TEXT NOT NULL,
  subtitle_norm        TEXT NOT NULL DEFAULT '',
  extra_norm           TEXT NOT NULL DEFAULT '',
  UNIQUE (entity_type, entity_id)
);

CREATE INDEX idx_search_meta_scope ON search_docs_meta(source_type, entity_type);

-- 外部内容 FTS5 虚拟表（仅索引可见活跃实体，完全可重建）
CREATE VIRTUAL TABLE search_docs_fts USING fts5(
  title_norm,
  subtitle_norm,
  extra_norm,
  content='search_docs_meta',
  content_rowid='doc_rowid',
  tokenize='trigram'
);

CREATE TABLE recent_searches (
  scope_bucket         TEXT NOT NULL DEFAULT 'music' CHECK (scope_bucket IN ('music', 'settings')),
  query_norm           TEXT NOT NULL,
  query_raw            TEXT NOT NULL,
  searched_at_ms       INTEGER NOT NULL,
  PRIMARY KEY (scope_bucket, query_norm)
);

CREATE TABLE app_settings (
  key                  TEXT PRIMARY KEY,
  value_json           TEXT NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE TABLE scan_runs (
  scan_run_id          TEXT PRIMARY KEY,
  trigger_source       TEXT NOT NULL,
  started_at_ms        INTEGER NOT NULL,
  finished_at_ms       INTEGER NOT NULL,
  completed_full_enum  INTEGER NOT NULL,
  stat_inspected       INTEGER NOT NULL,
  file_opens           INTEGER NOT NULL,
  metadata_parses      INTEGER NOT NULL,
  artwork_decodes      INTEGER NOT NULL,
  files_added          INTEGER NOT NULL,
  files_rebound        INTEGER NOT NULL,
  files_modified       INTEGER NOT NULL,
  files_conflicts      INTEGER NOT NULL,
  files_missing        INTEGER NOT NULL,
  errors_count         INTEGER NOT NULL,
  stage_a_ms           INTEGER NOT NULL,
  stage_b_ms           INTEGER NOT NULL,
  db_commit_ms         INTEGER NOT NULL
);

CREATE TABLE scan_issues (
  issue_id             INTEGER PRIMARY KEY AUTOINCREMENT,
  scan_run_id          TEXT NOT NULL REFERENCES scan_runs(scan_run_id) ON DELETE CASCADE,
  issue_code           TEXT NOT NULL,
  relative_path        TEXT NOT NULL,
  detail_message       TEXT NOT NULL,
  created_at_ms        INTEGER NOT NULL
);

CREATE TABLE fs_operation_journal (
  op_id                TEXT PRIMARY KEY,
  op_type              TEXT NOT NULL CHECK (op_type IN ('cue_split', 'cue_merge', 'move_file', 'move_folder', 'delete_file')),
  phase                TEXT NOT NULL CHECK (phase IN ('prepared', 'db_committed')),
  work_dir_rel         TEXT,                       -- 关联的 tmp/fidelune-work/jobs/<op_id> 租约路径
  payload_json         TEXT NOT NULL,              -- src/dst/expected size & quickHash/受影响实体ID
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE TABLE pending_file_cleanups (
  cleanup_id           INTEGER PRIMARY KEY AUTOINCREMENT,
  op_id                TEXT NOT NULL REFERENCES fs_operation_journal(op_id) ON DELETE CASCADE,
  old_relative_path    TEXT NOT NULL UNIQUE,
  verify_dst_relpath   TEXT,                       -- 删除旧文件前必须核验的新替换文件路径
  verify_dst_size      INTEGER,                    -- 删除旧文件前必须核验的新文件精确字节数
  created_at_ms        INTEGER NOT NULL
);

CREATE TABLE cache_entries (
  cache_key            TEXT PRIMARY KEY,
  bucket               TEXT NOT NULL CHECK (bucket IN ('artwork_thumb_512', 'artwork_detail_1200')),
  rel_path             TEXT NOT NULL,
  size_bytes           INTEGER NOT NULL,
  last_accessed_at_ms  INTEGER NOT NULL
);

CREATE INDEX idx_cache_lru ON cache_entries(last_accessed_at_ms ASC);

CREATE TABLE backup_restore_history (
  restore_id           TEXT PRIMARY KEY,
  backup_id            TEXT NOT NULL,
  content_sha256       TEXT NOT NULL,
  export_scope         TEXT NOT NULL,
  restored_at_ms       INTEGER NOT NULL,
  summary_json         TEXT NOT NULL
);

CREATE UNIQUE INDEX idx_backup_dedup_id   ON backup_restore_history(backup_id);
CREATE INDEX        idx_backup_dedup_hash ON backup_restore_history(content_sha256);
```

### 6.3 现代 Drift + `sqlite3` 依赖路线（修正 D-2）与低延迟检索引擎

#### 1. SQLite 发行版与打包路线（修正 D-2：`[设计推断]` / `[待实测验证]`）

- **正式方案**：采用现代 **`drift` + `drift_flutter` + `package:sqlite3`（`^3.x`）**，通过 **Dart Build Hooks（Native Assets）**自动随应用编译/捆绑现代上游 SQLite 二进制（默认启用 `SQLITE_ENABLE_FTS5` 与 `trigram` 分词器，亦支持 `pubspec.yaml` 中 `hooks.user_defines.sqlite3` 显式定制编译宏）；**彻底移除已过时的 `sqlite3_flutter_libs`**。
- **关键沙盒路径覆写守卫**：`drift_flutter` 的 `driftDatabase()` 默认将数据库放在 `ApplicationDocumentsDirectory`（即 `Documents/`），会违背 Fidelune「`Documents/` 仅暴露 `Music/`、禁止暴露 `.sqlite`」的硬性隔离红线。因此正式工程必须显式指定 `Library/Application Support/Fidelune/library.sqlite`（使用 `NativeDatabase.createInBackground(appSupportDbFile, readPool: 2, setup: ...)` 或 `driftDatabase(native: DriftNativeOptions(databasePath: ...))`）。
- **构建与 CI 注意事项（`[待实测验证]`）**：`simolus3/sqlite3.dart` v3.x 在 iOS 模拟器/真机架构切换时曾记录过 Native Assets 缓存产物串用问题（Issue `#336`）；P3-T1 须在 GitHub Actions Release 打包流程中核验清洁构建、IPA 体积增量，并在真机运行 `PRAGMA compile_options;` 与真实 Trigram 建表/查询断言。

#### 2. 零防抖阻塞的检索调度与 CJK 短词回退（V2 修正，对齐 ≤ 100 ms 首屏目标）`[设计推断]`

- **消除 120 ms 防抖冲突**：
  1. **显式触发（提交搜索、切换个人/非个人/全部范围、筛选/排序、点击历史词）**：**`0 ms` 立即下发**至 `readPool` 执行；
  2. **实时输入**：空闲态（当前无在途查询）时 **`0 ms` 立即执行**；仅当上一条查询尚在执行中（快速连续敲击或粘贴）时，将中间输入合并为单条 `latestPendingQuery` 并在上条返回后或最多 **`35 ms`** 合并窗口后立即触发，同时携带单调递增 `querySeq` 丢弃过时结果；
  3. **CJK 输入法组合态守卫**：监听 `TextEditingValue.composing`，在未上屏拼音组合态（`composing.isValid && !composing.isCollapsed`）期间不触发无效中间查询，汉字上屏瞬间 `0 ms` 触发。
- **双路由查询与可见性不变式**：
  - `search_docs_meta` 与 `search_docs_fts` **仅索引当前可见活跃实体**（`albums.status='active'`、`tracks.status='active'`、`categories.status='active'`、现存 `playlists`），已移除/重复抑制/物理删除条目同步剔除；
  - 所有词项长度 `≥ 3` Unicode 标量值 → `search_docs_fts MATCH ?` + `bm25(search_docs_fts, 10.0, 4.0, 1.0)`；
  - 含 `1～2` 字短词 → 自动路由至窄表 `search_docs_meta` 执行参数化 `LIKE '%escaped%' ESCAPE '!'`（转义 `!`、`%`、`_`）并手工加权（精确=100 > 前缀=60 > 标题包含=30 > 副标题=10）。
  - *注：10,000 / 50,000 首曲库下的 FTS5 与短词回退首屏耗时均属 `[待实测验证]`，须在 P5-T2 真机基准测量校准。*

### 6.4 iOS 并发事务、后台锁排空、WAL Checkpoint 与迁移回滚（V2 重构）

#### 1. 澄清 WAL Checkpoint 与 iOS `0xdead10cc` 边界 `[设计推断]`

- **技术事实校正**：`PRAGMA wal_checkpoint(PASSIVE)` 遇到任意在途读快照时会立即提前返回（`busy != 0`），**它只能尽力缩减 `-wal` 体积，绝不等价于「零文件锁保证」**；而盲目在退后台执行阻塞型 `TRUNCATE` checkpoint 则可能因在途读流挂起线程，反而诱发 iOS 看门狗终止。
- **Fidelune 两层务实防护**：
  1. **架构规避最大诱因**：数据库严格位于应用私有沙盒 `Library/Application Support/Fidelune/`，**不放入 App Group 共享容器**，且只有 Dart 单进程内单一 Drift 实例访问；三文件（`.sqlite`/`-wal`/`-shm`）设为 `completeUntilFirstUserAuthentication`（锁屏密码态读库已获 P1-T3 `FT-06` 真机实测验证 `[P1 真机/自动化已验证]`）。
  2. **退后台在途事务排空协议（Background Drain）**：
     - 收到 `willResignActive` / `didEnterBackground` 时，Swift 立即申请 `beginBackgroundTask(withName:expirationHandler:)` 通知 Dart；
     - Dart 置位 `isDrainingForBackground = true`：阻止新扫描批次与非必要后台读，取消在途搜索查询，等待当前 `≤ 50` 条写微事务与 `readPool` 在途短读全部结束（上限超时 2 s）；
     - 落盘最终 `playback_state`，执行 `PRAGMA optimize;`，并执行一次**尽力而为的** `PRAGMA wal_checkpoint(PASSIVE)` 仅用于控制 `-wal` 体积；
     - 通知 Swift 结束后台任务（若 `expirationHandler` 先触发，立即放弃等待并释放任务句柄）。
     - *降级预案（`[待实测验证]`）*：若 P3-T2/T3 真机高频前后台切换与锁屏压测中观测到任何 `0xdead10cc` 崩溃日志，则对非后台播放态启用「退后台排空后显式关闭 Drift 连接、回前台懒重开」策略。

#### 2. 连接 PRAGMA 与迁移前 `VACUUM INTO` 原子备份 `[设计推断]`

```sql
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
PRAGMA synchronous = NORMAL;
PRAGMA busy_timeout = 5000;
PRAGMA cache_size = -16000;   -- 16 MB 页缓存（待 P5 真机校准）
PRAGMA temp_store = MEMORY;
PRAGMA mmap_size = 67108864;  -- 64 MB 保守上限，防 Jetsam（待 P5 真机校准）
```

- **Drift 迁移与安全回滚（替代 V1 原始文件拷贝）**：
  1. 采用官方 `drift_dev make-migrations` + `stepByStep` + `SchemaVerifier`，版本快照 JSON 纳入 Git，CI 跑全版本链回归。
  2. **单连接启动期先做事务化快照**：在打开 `readPool` 之前，若检测到 `storedVersion < schemaVersion`：先核验可用磁盘 `≥ dbSize * 2.2 + 50 MB`，通过 SQLite 原生事务化 **`VACUUM INTO '<appSupport>/migration_staging/pre_migrate_vN.sqlite'`** 生成自包含、已合并 WAL 且压缩校验的独立备份（存放于 `Application Support`，彻底避开 `tmp` 与缓存清理！）。
  3. 在 SQLite 事务内执行 `stepByStep` 升级（SQLite 支持事务化 DDL；FTS5 等虚拟表结构变更直接 `DROP + CREATE + rebuildSearchIndex()`）。
  4. 升级完成后运行 `PRAGMA quick_check;` 与外键抽检，全部通过后才删除 `pre_migrate_vN.sqlite` 并开放 `readPool`；若升级抛异常或进程中断导致数据库异常，先关闭连接、清理残留 `-wal`/`-shm`、再由 `pre_migrate_vN.sqlite` 原子换回旧库并记录诊断信息。

### 6.5 歌单批量拖放调序与可重建缓存保护（V2 升级）`[设计推断]`

1. **歌单批量拖放调序**：沿用步长 `1024` 的稀疏整型 `sort_order`（已移除硬 `UNIQUE(playlist_id, sort_order)` 约束，查询统一 `ORDER BY sort_order ASC, item_id ASC`，避免事务内逐行更新触发中间碰撞）。空隙够用时 $O(k)$ 仅更新被拖动的 $k$ 行，空隙不足时单事务重排整张歌单；内存保存单步 `LastReorderUndo` 供轻提示撤销。
2. **双规格按需封面缓存与水位 LRU**：
   - `artwork_thumb_512`（512 px JPEG 0.82；P1-T3 `FT-08` 单张 2000×2000 样本实测 `146,531 B` `[P1 真机/自动化已验证]`，真实曲库多封面平均体积待实测）在扫描期按 `artwork_sha256` 去重懒生成；
   - `artwork_detail_1200`（1200 px JPEG 0.88）仅在首次打开专辑详情或播放页时按需生成，不拖慢扫描；ImageIO 缩略图前置检查拒绝超 25 MB 或异常维度损坏图。
   - **256 MB～8 GB 水位线 LRU**：总占用超 `100%` 上限时后台按 `last_accessed_at_ms ASC` 淘汰至 `85%`（跳过当前播放曲目与当前展示专辑封面），**严格仅作用于 `Library/Caches/Fidelune/artwork/`**。
3. **清理缓存保护进行中任务（V2 关键补强）**：
   - 维护内存租约表 **`ActiveWorkRegistry`**（登记进行中的 CUE 拆分/合并、备份导出、物理删除暂存 `job_id`）及 `CacheMutex`（串行化缩略图落盘与缓存目录清空）。
   - 用户触发「一键清理临时缓存」时：① 在 `CacheMutex` 保护下清空 `Library/Caches/Fidelune/artwork/` 与 `cache_entries` 并重建保护目录；② 扫描 `tmp/fidelune-work/jobs/` 时，**跳过全部存在于 `ActiveWorkRegistry` 或 `fs_operation_journal` 未完结记录中的目录**，仅清理无主孤儿残留；③ 绝不触碰 `migration_staging/`、`imported_lyrics/`、`library.sqlite` 与 `Documents/Music/`。若有任务进行中，向用户轻提示「已清理可重建缓存（进行中的任务工作区已自动保留）」。

---

## 7. 备份格式、版本兼容、恢复预检、防重复及失败回滚

严格遵循 `V1_PRODUCT_RULES.md` M2.4 边界：**仅迁移原生整张专辑收藏、单曲收藏（含内置「收藏」自定义顺序）与自定义歌单（含自定义顺序）；原始音乐通过 iOS「文件」App 单独导出；分类、自设专辑（含自设专辑的整张收藏）、纠错标记、恢复记录与播放历史不纳入本项备份**。

### 7.1 备份文件格式契约（`.fidelune-backup.json`，D-4 已原则认可）`[设计推断]`

- **导出前预补全量哈希（V2 加固）**：因为收藏与自定义歌单通常只是总曲库的子集（且由用户显式发起导出），导出前对清单内尚未缓存 `full_content_hash` 的活跃本地文件在后台进度条下按需补算并回写 `physical_files.full_content_hash`（一次计算终身复用），从而确保**每条备份曲目均携带权威 `full_content_hash`**，彻底杜绝跨路径恢复误关联！

```json
{
  "format": "fidelune.portable_backup",
  "schema_version": 1,
  "min_supported_reader_version": 1,
  "backup_id": "9f3b1e2a-4d7c-4f9e-9b2a-1c8e7d6a5b4c",
  "export_scope": "all_portable",
  "exported_at": "2026-12-18T05:00:00Z",
  "app_version": "1.0.0+1",
  "root_anchor": "Music/",
  "quick_hash_algo": "4pt_192k_v1",
  "content_sha256": "<对规范化 payload 计算的 64 位小写 hex SHA-256>",
  "payload": {
    "favorite_albums": [
      {
        "album_id": "a1b2c3d4-...",
        "origin_key": "native_dir://Mahler/Abbado_1999|symphony no. 3",
        "title_raw": "Symphony No. 3",
        "favorited_at_ms": 1797500000000,
        "anchor_tracks": [
          {
            "relative_path": "Mahler/Abbado_1999/01.flac",
            "file_size_bytes": 42819344,
            "quick_content_hash": "e3b0c442...",
            "full_content_hash": "8f434346..."
          }
        ]
      }
    ],
    "favorite_tracks": [
      {
        "position": 0,
        "added_at_ms": 1797500100000,
        "track_id": "t1234567-...",
        "relative_path": "Mahler/Abbado_1999/01.flac",
        "file_size_bytes": 42819344,
        "quick_content_hash": "e3b0c442...",
        "full_content_hash": "8f434346...",
        "is_cue_track": false,
        "cue_track_no": 0,
        "start_frame": 0,
        "end_frame": 28451200,
        "sample_rate": 96000,
        "duration_ms": 296366,
        "title_raw": "I. Kräftig. Entschieden",
        "artist_raw": "Claudio Abbado",
        "album_raw": "Symphony No. 3"
      }
    ],
    "playlists": [
      {
        "playlist_id": "p9876543-...",
        "name": "冬夜弦乐",
        "created_at_ms": 1797400000000,
        "items": [ /* 同 favorite_tracks 结构，按自定义顺序排列 */ ]
      }
    ]
  }
}
```

> **边界约束**：`favorite_albums` 导出严格限定 `WHERE album_kind = 'native'`；`export_scope` 支持 `"favorites"`、`"single_playlist"`、`"playlists"`、`"all_portable"`；临时导出文件落于 `tmp/fidelune-work/jobs/exp-<id>/` 并受 `ActiveWorkRegistry` 租约保护，用户完成保存/分享后立即清理。

### 7.2 版本兼容策略矩阵 `[设计推断]`

| 场景 | 判定条件 | 系统策略 |
| --- | --- | --- |
| **同版本** | `schema_version == 1` | 校验必填字段、路径合法性及 Canonical JSON `content_sha256`。 |
| **旧备份向后兼容** | `schema_version < CURRENT` | 经纯函数 `BackupUpgrader` 链式升级至当前结构后进入统一恢复流程。 |
| **新备份前向兼容** | `schema_version > CURRENT` 且 `min_supported_reader_version <= CURRENT` | 读取已识别字段、安全忽略未知扩展键，并在预检顶部告知用户。 |
| **不兼容高版本** | `min_supported_reader_version > CURRENT` | 预检拦截（`BACKUP_VERSION_UNSUPPORTED`），提示升级应用。 |
| **损坏或路径注入** | JSON 语法错误、`content_sha256` 失配、含 `/`/`..` 路径穿越 | 预检立即拦截（`BACKUP_CORRUPTED`），0 写库。 |

### 7.3 恢复预检（Dry-Run）、防重复、全量哈希重关联与事务回滚 `[设计推断]`

```mermaid
flowchart TD
    Pick["用户选择 .fidelune-backup.json"] --> Parse["阶段 1: 语法 / 版本 / 路径安全 / content_sha256 校验"]
    Parse -->|"失败"| RejectCorrupt["拦截: 损坏或不兼容备份 (0 写库)"]
    Parse -->|"通过"| Dedup{"阶段 2: 双层防重复检查\nbackup_id 或 content_sha256 曾恢复?\n或纯收藏备份条目已全部存在?"}
    Dedup -->|"命中重复"| RejectDup["拦截: 不允许重复恢复 (0 写库)"]
    Dedup -->|"通过"| Reassoc["阶段 3: 只读 Dry-Run 预检\n三级全量哈希文件重关联 + 歌单与系统保留名冲突检测"]
    Reassoc --> Report["展示恢复预检报告\n精确命中 / 路径变更(全量哈希确证) / 缺失灰显 / 歧义待定 / 重名冲突"]
    Report -->|"存在未解决的歌单重名或歧义"| Resolve["用户逐项处理:\n重名→改待恢复名/改现有名/跳过\n歧义→指定目标/跳过"]
    Resolve --> Report
    Report -->|"全部冲突已解且用户确认"| TxBegin["阶段 4: BEGIN IMMEDIATE 单事务原子提交"]
    TxBegin --> WriteAll["1. 执行现有歌单改名 (如有)\n2. 创建缺失文件的灰显占位索引\n3. 写入新歌单与曲目顺序\n4. 幂等补入单曲与原生整张收藏\n5. 增量同步 FTS5\n6. 写入 backup_restore_history"]
    WriteAll -->|"任一约束/I/O异常或进程中断"| Rollback["SQLite WAL 事务自动回滚至操作前状态\n(正常存储介质约束下零半截写入)"]
    WriteAll -->|"COMMIT 成功"| Done["恢复完成并展示摘要"]
```

#### 三级备份文件重关联（V2 强化全量哈希校验）

1. **Level 1（原相对路径命中）**：匹配当前 `active` 文件 `source_uri == ref.relative_path` AND `file_size_bytes == ref.file_size_bytes` AND `quick_content_hash == ref.quick_content_hash`（若 `is_cue_track == true` 同步核对 `cue_track_no` / `start_frame` / `end_frame`）；若备份携带 `full_content_hash` 且本地已有 `full_content_hash`，同时要求相等 → **`exact_match`**。
2. **Level 2（路径变化，强制全量 SHA-256 确证）**：原路径未命中时，先用 `file_size_bytes` + `quick_content_hash` 筛选当前 `active` 候选（CUE 轨同步要求目标帧区间匹配）；**对候选本地文件惰性计算并比对 `full_content_hash == ref.full_content_hash`**（若为历史外部无 `full_content_hash` 备份则降级要求音频技术规格五元组一致并标注待核）：
   - 严格唯一命中（`count == 1`）→ **`relocated_match`**；
   - 多份逐字节相同内容命中（`count > 1`）→ 标记 **`ambiguous`**，由用户在预检列表指定目标或跳过，**绝不猜盲关联**。
3. **Level 3（找不到原文件）**：0 匹配 → 标记 **`missing_file`**，恢复时写入 `status = 'missing_file'` 的占位 `physical_files`（挂接占位 `tracks`，携带备份中的 `file_size_bytes`、`quick_content_hash`、`full_content_hash`）并在歌单/收藏中灰显保留；**后续用户把原文件拷回 `Documents/Music/`（无论原路径或新路径）后，增量扫描 Stage A.5 将通过 `missing_file` 池 + `full_content_hash` 自动将其无损转正为 `active`！**
4. **名称冲突与系统保留名拦截**：检测待恢复歌单之间、与现有自定义歌单、以及与系统保留名（`收藏`、`播放历史`）的 `name_norm` 冲突，要求用户改任一方名称或跳过后才可提交。
5. **原子性边界**：所有写库包裹在**单一 `BEGIN IMMEDIATE ... COMMIT` 事务**中；在正常文件系统与闪存介质条件下，任意异常或进程闪退均由 SQLite WAL 自动回滚至操作前一致状态（不依赖多余的整库物理拷贝）。

---

## 8. 与既有规格及质量标准的交叉检查

| 核对维度 | 既定基线要求 | 本提案（V2）落地核验 | 状态 |
| --- | --- | --- | :---: |
| **全局红线：纯客户端/无账号/无音效/无社交/无临时队列** | 本地纯客户端，无 PEQ/混响/社交，取消独立临时播放队列 | 全本地单库 SQLite，冻结上下文快照驱动播放，零服务端/队列/音效表 | **一致** |
| **全局红线：原件只读、显式删原件与 CUE 互斥** | 扫描/纠错/移除不改原件；删原件独立入口+警告+二次确认；CUE 逐样值校验后互斥删旧 | 全程只读 C ABI；`fs_operation_journal` 保护删原件可逆暂存与 CUE 校验后安全清理 | **一致** |
| **P2-T3 `B1` 资料库收录与排序** | 仅整张收藏或单曲收藏专辑入首页，按最近收藏倒序，播放/普通歌单不收录 | `album_favorites` ∪ `sys_favorites` + `MAX(COALESCE(...))` 消除 NULL 排序缺陷 | **一致** |
| **P2-T3 `B2` / `B3` / `B3-4` / `B4` / `B5` / `B6`** | 发现轻量统计、分类优先不叠加收藏、迷你播控同步、整张移除、真实目录改名、CD/Hi-Res 徽标 | 分类查询独立于收藏表；物理目录区间前缀更新免疫 `%`/`_`；物理存在态与曲库移除态解耦 | **一致** |
| **方案 B 纠错与限期恢复** | 持久纠错防回流；独立可搜索恢复记录 7/30/90/180 天重算；均独立于缓存 | 双轨分表位于 `Application Support`，彻底独立于 `Caches` 与 `tmp` | **一致** |
| **现代 Drift + `sqlite3` 与 `QUALITY_BENCHMARKS.md`** | 淘汰过时插件、冷启动 ≤ 1.5 s、搜索首屏 ≤ 100 ms、万首首扫 ≤ 60 s、锁屏连续稳定 | `package:sqlite3` v3 Build Hooks；空闲 `0 ms` 搜索；锁屏常驻 80% 完播与 15 s 检查点；退后台事务排空 | **一致（性能待实测）** |

---

## 9. 需要项目负责人审阅或决策的事项

### 9.1 架构与技术取舍（D-1 / D-3 / D-4 已原则认可，D-2 本轮修订待复核）

| 编号 | 决策主题 | V2 推荐方案 | 当前状态与代价说明 |
| :---: | --- | --- | --- |
| **D-1** | **只读解析（FFmpeg 规格 / TagLib / uchardet）跨语言调用** | Dart Worker Isolate 经 `dart:ffi` 直调薄 C ABI，保留 `MetadataProbeGateway` 回退抽象 | **原则认可**；P3-T2 真机核验 Xcode XCFramework 符号导出，受阻可低成本回退 Swift 批量 Pigeon。 |
| **D-2** | **SQLite 打包与 Drift 集成路线（V2 修订）** | **现代 `drift` + `drift_flutter` + `package:sqlite3`（`^3.x` Dart Build Hooks）**，显式覆写数据库路径至 `Library/Application Support/Fidelune/`，移除过时的 `sqlite3_flutter_libs` | **待复核确认**；自动跨三端捆绑带 FTS5 Trigram 的现代 SQLite，无额外平台插件维护成本；须在 P3-T1 验证 iOS Release 清洁构建与 `compile_options`。 |
| **D-3** | **Content Identity 存储形态** | 内聚于 `physical_files`（含 4 点 192 KB `quick_content_hash` 与惰性 `full_content_hash` + 强制失效不变式） | **原则认可**；少热路径 JOIN、无孤儿表 GC，未来 C 类跨来源同曲识别可新增映射表演进。 |
| **D-4** | **本地备份文件格式与扩展名** | 版本化 UTF-8 JSON（`.fidelune-backup.json`），导出阶段预补 `full_content_hash` 并附 Canonical `content_sha256` | **原则认可**；导出对收藏/歌单子集预补全量哈希带来轻微首次导出等待，换取跨路径恢复零误关联。 |

### 9.2 需在 G2 同步拍板的产品/数据契约细则（整合原 P-1～P-8 并补齐 P2-T3 §13 遗漏项）

> 以下 `P-1`～`P-13` 暂不定案，数据模型均已预留兼容结构，待项目负责人逐项拍板后随 `G2` 冻结：

| 编号 | 待决事项（来源） | 推荐默认口径（供审阅选择） | 影响的数据契约 |
| :---: | --- | --- | --- |
| **P-1** | **资料库首页「最近收藏倒序」时间口径**（P2-T3 §13） | `MAX(COALESCE(整张收藏时间, 0), COALESCE(专辑内当前有效单曲最大收藏时间, 0))`，取消最近星标自动回排，同时间按 `album_id` 稳定次序。 | 首页排序 SQL |
| **P-2** | **有损格式（如 48 kHz Opus/MP3，无有效 PCM 位深）的 B6 音源徽标判定** | 仅无损 PCM 且 `sample_rate > 0 && bit_depth > 0` 参与 CD/Hi-Res 判定；有损格式 `bit_depth = NULL` 不显示徽标。 | `computeTrackBadge()` |
| **P-3** | **多碟分文件夹存放（如 `Album/CD1/` + `Album/CD2/`）原生建专规则** | 默认倾向**绝对保守（按各自子目录独立建专）**，严守不自动合并红线；备选为仅在同非根父目录 + 标准分碟名 + 同 `ALBUM` 标签下归并。 | `albums.origin_key` |
| **P-4** | **播放历史超过 500 条或手动清空后，发现页「尚未聆听」判定**（P2-T3 §13） | 以持久化位 `tracks.has_ever_played` 为准，不受 500 条淘汰影响；手动清空历史建议不重置 `has_ever_played`。 | 发现页查询与清空历史事务 |
| **P-5** | **限期恢复曾「从曲库移除」的专辑时，是否恢复移除前被取消的收藏？** | 仅恢复曲库索引，不自动恢复旧收藏（避免污染当前收藏列表）。 | 专辑恢复事务 |
| **P-6** | **「从曲库移除整张专辑」时，其曲目在普通自定义歌单中的处理** | 保留 `playlist_items` 行但按 `tracks.status='removed_from_library'` 同步隐藏/不可播，待恢复或重新加入曲库后自动重现。 | 歌单查询过滤条件 |
| **P-7** | **专辑详情「仅收藏曲目」折叠视图下，头部音源徽标口径**（P2-T3 §13） | 与头部曲目数/总时长一致，按当前展示子集动态聚合计算。 | 专辑详情聚合查询 |
| **P-8** | **专辑网格列数（2/3/5 列）是否随冷启动重置或跨启动记忆** | 默认按 P2-T2/P2-T3 随冷启动重置回 2 列；若需记忆偏好可存入 `app_settings`。 | `app_settings` |
| **P-9** | **首次打开进入哪一个默认首页**（P2-T3 §13 新增补齐） | 推荐默认设为「资料库」或「音源」（首装无收藏时「音源」可直达导入，日常主力则「资料库」高频），请负责人定夺初始值。 | `app_settings.default_home_tab` 默认值 |
| **P-10** | **音源页筛选与排序的适用页面及多条件组合逻辑**（P2-T3 §13 新增补齐） | 推荐：筛选（来源/格式/年份/人物与团体/风格）适用于「音源 → 本地（专辑视图）」；不同维度间 `AND` 组合、同维度多选 `OR` 组合；排序（最近添加/曲名/作者/专辑）按专辑与曲目列表分别映射对应索引。 | 筛选查询构造与复合索引校验 |
| **P-11** | **曲目同时属于原生专辑与多个自设专辑时，「前往所属专辑」跳转目标**（P2-T3 §13 新增补齐） | 推荐默认固定跳转 `tracks.native_album_id`（原生专辑）；若当前已在原生专辑内则按交互规范隐藏该入口。 | `tracks.native_album_id` 路由语义 |
| **P-12** | **歌单四宫格封面拼接规则与排序联动**（P2-T3 §13 新增补齐） | 推荐：按歌单保存的自定义 `sort_order` 取前 4 张**去重后的非空 `artwork_sha256`**（不足 4 张且 ≥1 张时展示单张首图，0 张展示主题默认占位图），不随临时自动排序频繁闪烁重绘。 | 歌单列表封面聚合查询 |
| **P-13** | **搜索历史保留上限及跨板块共享规则**（P2-T3 §13 新增补齐） | 推荐：`recent_searches` 拆为 `scope_bucket = 'music'`（发现/音源/资料库三页共享，上限 20 条）与 `'settings'`（设置页独立或不记录，上限 10 条）。 | `recent_searches` 主键与裁剪逻辑 |

### 9.3 后续阶段必须实测验证的技术清单（`[待实测验证]`）

| 归属阶段 | 待实测验证项 | 验收门槛 |
| :---: | --- | --- |
| **阶段 3 (`P3-T1`)** | `drift` + `package:sqlite3` (`^3.x` Build Hooks) 在 GitHub Actions macOS Runner 构建 iOS Release IPA 的清洁构建、体积增量、真机 `PRAGMA compile_options`（FTS5 + Trigram）及数据库落位于 `Application Support` 验证 | 清洁构建通过、真机 Trigram 建表查询通过、`Documents/` 零 `.sqlite` 泄漏 |
| **阶段 3 (`P3-T2`)** | `FideluneMetadata`（TagLib 2.3.2 + uchardet 0.0.8）+ FFmpeg 规格探测的 `dart:ffi` 集成、四字节 GB18030 解码、大封面 4 点 192 KB 哈希性能与零误碰撞回归、CUE 精确 PCM 帧数验证 | 多格式/畸形/大封面/坏文件零崩溃；重打标签后 `full_content_hash` 正确失效 |
| **阶段 3 (`P3-T2/T3`)** | iOS 退后台事务排空协议 + 锁屏播放 1 Hz 80% 完播与 15 s 检查点实测；高频前后台切换与锁屏下检查 `.ips` 崩溃日志 | 零 `0xdead10cc`；锁屏完整播完准确写入 `has_completed_80pct = 1` 且强杀恢复进度偏差 ≤ 15 s |
| **阶段 4 (`P4-T1/T5/T6`)** | `fs_operation_journal` 注入崩溃恢复（CUE 半途移入回滚、物理删暂存回滚/前滚、目录含 `%`/`_` 重命名级联）；进行中作业下点击「一键清缓存」保护测试；备份预检、全量哈希重关联、冲突与回滚全量回归 | 注入故障 0 原件丢失、0 残留脏索引；活跃作业目录 0 误删 |
| **阶段 5 (`P5-T2/T3`)** | 10,000 首标准曲库与 50,000 首压力曲库真机基准（冷启动、首扫、无变重扫、0 ms/35 ms 搜索与 1～2 字 CJK 短词首屏延迟、`cache_size`/`mmap_size` 内存趋势、LRU 回收与 4 小时混合播放） | 对照 `QUALITY_BENCHMARKS.md` 实测校准并归档原始耗时分位值 |

---

## 10. 主要参考来源

### 仓库内基线文档

1. [PRODUCT_DESIGN.md](../../PRODUCT_DESIGN.md) — Fidelune 产品设计基准与 M1～M6 长期边界
2. [PROJECT_PLAN.md](../../PROJECT_PLAN.md) — V1.0 实施计划、阶段门禁（G0～G4）与 `P2-T4` 任务范围
3. [TECH_STACK_DECISION.md](TECH_STACK_DECISION.md) — `G1` 已批准技术栈决策（ADR）与遗留验证交接
4. [V1_PRODUCT_RULES.md](../specs/V1_PRODUCT_RULES.md) — `P2-T1` 产品规则（含 `P2-T3` B1～B6 修订）
5. [UX_INTERACTION_SPEC.md](../specs/UX_INTERACTION_SPEC.md) — `P2-T2` 信息架构与交互规范
6. [FUNCTIONAL_UI_DESIGN.md](../../design/P2-T3/FUNCTIONAL_UI_DESIGN.md) — `P2-T3` 功能性界面设计决策与 §13 未决清单
7. [QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md) — 音质、播放稳定性、曲库扫描与交互质量标准
8. [PHASE1_POC_REPORT.md](../verification/PHASE1_POC_REPORT.md) & [P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](../verification/P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md) — 阶段 1 真机实测证据与 P1-T3 沙盒/四维身份/CUE 方案
9. [P1_T2_LIBMPV_BUILD20_ACCEPTANCE_ANALYSIS.md](../verification/P1_T2_LIBMPV_BUILD20_ACCEPTANCE_ANALYSIS.md) — Build 20 音频输出与中断实测复核

### 外部官方文档与开源工程参考

1. **Drift 官方文档 — Setup (`drift_flutter` + `sqlite3` Build Hooks), Background Isolates & Migrations**：<https://drift.simonbinder.eu/setup/> · <https://drift.simonbinder.eu/platforms/vm/#background-isolates> · <https://drift.simonbinder.eu/migrations/step_by_step/> · <https://drift.simonbinder.eu/migrations/tests/>
2. **simolus3 / `sqlite3.dart`（v3.x Dart Build Hooks / Native Assets 与 `sqlite3_flutter_libs` 弃用说明）**：<https://github.com/simolus3/sqlite3.dart> · <https://pub.dev/packages/sqlite3>
3. **SQLite 官方文档 — WAL Checkpointing (`PASSIVE` vs `TRUNCATE`)、`VACUUM INTO`、PRAGMA 与 FTS5 Trigram**：<https://www.sqlite.org/wal.html> · <https://www.sqlite.org/lang_vacuum.html> · <https://www.sqlite.org/pragma.html> · <https://www.sqlite.org/fts5.html#the_trigram_tokenizer>
4. **Flutter Pigeon 与平台通道官方文档**：<https://pub.dev/packages/pigeon> · <https://docs.flutter.dev/platform-integration/platform-channels>
5. **Apple Developer — File Protection & Background Task Execution**：<https://developer.apple.com/documentation/foundation/fileprotectiontype> · <https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(withname:expirationhandler:)>
6. **Navidrome 开源音乐服务器 — 增量扫描与多值关系模型参考**：<https://github.com/navidrome/navidrome/tree/master/scanner>
7. **TagLib 官方文档（PropertyMap / StringHandler / Read-only API）**：<https://taglib.org/api/>

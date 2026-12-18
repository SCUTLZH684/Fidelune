# Fidelune P2-T4：轻量化客户端架构与索引持久化设计提案（V1.0 初稿）

> **文档状态**：`PROPOSAL / 待项目负责人审阅`（阶段 2 · `P2-T4` 第一版完整技术方案；未冻结，未通过 `G2`，未启动正式开发）  
> **基准分支与日期**：基于分支 `P2-T3`（提交 `fac45a8`）· `2026-12-18`  
> **后续归档说明**：经项目负责人审阅修订后，本文定稿将落地为 `PROJECT_PLAN.md` 约定的门禁 `G2` 冻结交付物 `docs/architecture/DATA_AND_MODULE_DESIGN.md`。  
> **输入基线**：[项目计划](../../PROJECT_PLAN.md) · [产品设计基准](../../PRODUCT_DESIGN.md) · [G1 技术栈决策](TECH_STACK_DECISION.md) · [V1.0 范围清单](../specs/V1_SCOPE_MATRIX.md) · [V1.0 产品规则](../specs/V1_PRODUCT_RULES.md) · [V1.0 交互规范](../specs/UX_INTERACTION_SPEC.md) · [P2-T3 功能性界面设计](../../design/P2-T3/FUNCTIONAL_UI_DESIGN.md) · [视觉设计体系](../specs/VISUAL_DESIGN_SYSTEM.md) · [质量标准](../standards/QUALITY_BENCHMARKS.md) · [阶段 1 真机报告](../verification/PHASE1_POC_REPORT.md)

### 证据分级标注约定

为严格区分客观实测事实与工程设计推断，全文统一使用三类状态标签：

- **`[已验证结论]`**：来自 P1-T1 / P1-T2 / P1-T3 真机/自动化验证或 G1 已批准 ADR 的客观证据。
- **`[设计推断]`**：基于已确认产品规则、官方文档及成熟开源工程实践推导的推荐设计方案。
- **`[待验证事项]`**：尚无 Fidelune 真机或正式集成构建实测数据，须在阶段 3/4/5 实测核验或由项目负责人于 `G2` 确认的条目。

---

## 0. 方案摘要（Executive Summary）

本提案面向**个人开发、纯客户端、无自建后端、iOS（iPhone）首版优先**的现实约束，在严格遵守全部既定产品红线（含 P2-T3 `B1`～`B6` 修订）与 G1 已批准技术栈（Flutter/Dart + Swift/C 薄原生层 + Pigeon + 裁剪版 LGPL `libmpv`/`FFmpeg` + `TagLib 2.3.2` + `uchardet 0.0.8` + SQLite/Drift）的前提下，提供一套**克制、可维护、无过度工程化、可直接指导阶段 3/4 编码**的架构与持久化设计。

### 核心架构主张速览

| 设计域 | 核心推荐方案 | 关键依据与边界 | 状态 |
| --- | --- | --- | --- |
| **1. 客户端整体架构与写入边界** | **五层轻量架构 + Dart 单写入者原则（Single-Writer）**：仅 Dart 侧 Drift 后台 Write Isolate 打开并写入 `library.sqlite`；Swift/C 原生层永不直连数据库。UI 直接订阅 Drift Reactive `Stream` + 轻量 `Riverpod` 编排。 | 彻底消除跨语言 SQLite 锁竞争、Schema 双份维护及 iOS `0xdead10cc` 跨层持锁风险；最大化复用 Dart 领域逻辑到未来 Android/Windows。 | `[设计推断]` |
| **2. 跨平台通信划分** | **Pigeon + 局部 `dart:ffi` 双通道**：系统框架交互（音频播放控制、Stage A 目录快照、物理文件操作、ImageIO 缩略图、CUE 转码、后台任务）走 **Pigeon**（大批量按 200 条分块）；高频纯 C 只读解析（FFmpeg 规格探测、TagLib 标签/封面/歌词、uchardet）在 Dart Worker Isolate 经 **`dart:ffi`** 直调。 | 避免万首扫描逐文件跨 PlatformChannel 往返及主线程拥堵；同时隔离为 `MetadataProbeGateway` 抽象接口，若 P3-T2 集成受阻可低成本切回 Swift 批量 Pigeon 桥接。 | `[设计推断]` / `[待验证事项]` |
| **3. 四维正交身份模型** | `physical_files`（文件+内聚内容指纹与技术规格）+ `albums`（原生专辑 / 文件夹自设专辑）+ `tracks`（稳定 `track_id`）+ `album_tracks`（支持原生与父子自设专辑重叠共存）。轻量预留 `source_type` / `source_uri`（本地仅存相对 `Documents/Music/` 规范路径）。 | 继承 P1-T3 实测模型并补齐自设专辑重叠、整张/单曲独立收藏（分表 `album_favorites` 与内置 `favorites` 歌单）及 B6 音源徽标；内聚内容指纹免除额外 JOIN 与孤儿 GC。 | `[已验证结论]` + `[设计推断]` |
| **4. 增量扫描与文件重关联** | 触发防抖合并（1500 ms 窗口 + 5 s 冷却 + 单实例串行）→ **Stage A（Swift 0 打开属性快照）→ Stage A.5（三级保守重关联：`fs_resource_id`/`document_id` → 精确字节+128 KB 局部哈希 → 歧义升级全量 SHA-256）→ Stage B（受限并发只读解析，播放态降档至并发 1）→ Stage C（完整枚举后缺失判定 + 自设专辑同步）**。 | 保障无变化重扫 `0 open / 0 parse / 0 decode`；同字节覆写触发 `replaced_conflict` 防误关联；任何歧义拒绝猜盲重绑。 | `[已验证结论]` + `[设计推断]` |
| **5. 曲库纠错、删除与限期恢复** | **重复原生专辑**：仅当两专辑全部实际文件逐字节多集合严格一致（长度签名粗筛 → 局部哈希 → 惰性全量 SHA-256 确证）才列候选。**方案 B 双轨存储**：`correction_rules` 永久生效防重扫回流，`recovery_records` 独立保存、可搜索、按 `deleted_at` 随 7/30/90/180 天设置即时重算过期，到期仅清恢复记录。 | 严格隔离「取消收藏 / 整张移除 / 显式删除原件 / 扫描缺失 / 清缓存」五类语义；恢复专辑缺原件时不建灰专辑，保留缺失态恢复记录。 | `[设计推断]` |
| **6. 播放上下文与状态持久化** | 取消独立临时队列；每次起播将有序 `track_id` 列表冻结写入 `playback_context_items`（含 `shuffle_order`），配合单行表 `playback_state`（切歌/暂停/退后台即落盘，播中按 5 s 节流）；`play_history` 仅在真实渲染确认（`renderConfirmed`）后写入并维持最近 500 条硬上限；`tracks` 记录轻量 `has_ever_played` / `has_completed_80pct`。 | 保证视图展开/收起、历史增删淘汰及冷启动后播放范围 100% 稳定，重开严格保持暂停态。 | `[设计推断]` |
| **7. SQLite + Drift 与缓存管理** | 同捆 `sqlite3_flutter_libs`（确保 iOS 全版本支持 FTS5 Trigram）；`NativeDatabase.createInBackground(readPool: 2)` + WAL + 外键 + `completeUntilFirstUserAuthentication`；CJK 1～2 字短词自动路由至窄表 `LIKE` 回退（目标首屏 ≤ 100 ms）；歌单调序采用 `Int64` 步长 1024 + 单步内存撤销；封面按 512 px / 1200 px 分桶，按 256 MB～8 GB 上限执行 100%→85% 水位 LRU 自动回收。 | 解决 iOS 系统 `libsqlite3` 缺乏 Trigram 风险与 `0xdead10cc` 挂起锁风险；严格隔离 `Documents/Music/`、`Application Support`、`Caches` 与 `tmp`。 | `[已验证结论]` + `[设计推断]` + `[待验证事项]` |
| **8. 本地备份与原子恢复** | 自描述版本化 UTF-8 JSON（`.fidelune-backup.json`），仅含收藏（整张+单曲顺序）与自定义歌单，携带 `backup_id` + 规范化 `content_sha256`；恢复前执行纯只读 **Dry-Run 预检**（损坏/版本校验、双层防重复拦截、三级文件重关联、名称冲突交用户改名），最终在**单 SQLite 写事务内原子提交**，任一故障 100% 自动回滚。 | 零第三方路径依赖，不覆盖/不合并同类对象，原件缺失条目灰显保留索引并允许后续重绑。 | `[设计推断]` |

---

## 1. 客户端整体架构、模块职责与跨平台通信

### 1.1 架构设计原则（个人开发约束下的克制与解耦）

1. **单写入者原则（Single-Writer Database Ownership）**`[设计推断]`：P1-T3 阶段为快速验证 iOS 沙盒边界由 Swift 直接操作 `libsqlite3`。进入正式工程后，必须收敛为 **Dart 侧 Drift Write Isolate 唯一持有数据库写连接**，Swift 与 C/C++ 代码**绝不打开 `library.sqlite`**。这可消除双端 SQL 维护、避免跨进程/跨连接锁竞争，并让未来 Android / Windows 100% 复用持久层与业务规则。
2. **薄原生宿主，厚 Dart 领域层**`[已验证结论]`：承接 G1 ADR 决策，所有平台无关的产品规则（四维身份决策、重关联裁决、重复专辑判定、方案 B 纠错与恢复、播放上下文状态机、搜索路由、LRC/CUE/LOG 解析、备份与预检）全部用纯 Dart 实现，可在 Windows 主机用 `dart test` 毫秒级跑完核心领域单测，极大降低无 Mac 环境的云端编译等待成本。
3. **无过度抽象的状态管理**`[设计推断]`：不引入重型多层 Clean Architecture 样板代码（如为每张表手写 Entity/Model/DTO 三套镜像）或复杂的事件总线。推荐采用 **Drift 响应式查询流（`watch()`）作为曲库单一事实源 + `flutter_riverpod`（轻量 Provider/Notifier）编排非持久化 UI 状态与播放态**，兼顾可读性、可测性与 120 Hz 列表局部刷新性能。
4. **首版后扩展的最小预留边界**`[已验证结论]`：仅在数据实体预留 `source_type` / `source_uri` 字段及 `MediaSourceAdapter` 最小抽象接口；**绝不在 V1.0 编写云盘、SMB、第三方流媒体、DSD 播放、Wi-Fi 音频或跨端同步代码**。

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
        LibSvc["LibraryDomainService\n四维身份 / 专辑收藏 / 自设专辑 / 多维分类"]
        ScanCoord["ScanCoordinator\n触发合并 / 增量 Diff / 三级重关联 / 批次编排"]
        CorrSvc["CorrectionRecoveryService\n重复候选 / 方案B纠错标记 / 限期恢复重算"]
        PlaySM["PlaybackContextController\n无队列上下文状态机 / 模式 / 80%完播 / 500历史"]
        SearchSvc["SearchService\n范围路由 / FTS5 + 短词回退 / 分组排序"]
        AuxParser["LyricsCueLogParser\nLRC / TXT / CUE / LOG 解析 + charset 解码"]
        BackupSvc["BackupRestoreService\n导出 / 预检 / 重关联 / 防重 / 原子恢复"]
    end

    subgraph L3["3. 本地持久化与检索层 (Dart · SQLite + Drift)"]
        DriftW["Drift Background Write Isolate\n唯一写连接 · WAL · 批量事务 · 迁移"]
        DriftR["Drift Read Pool (2 Isolates)\n并发只读查询 · watch() 响应式流"]
        SQLiteDB[("Library/Application Support/Fidelune/\nlibrary.sqlite + -wal + -shm")]
        CacheMgr["RebuildableCacheManager\n256MB-8GB 水位 LRU · 一键清理"]
    end

    subgraph L4["4. 跨平台桥接边界"]
        Pigeon["Pigeon 类型化通道\n@HostApi / @FlutterApi / @EventChannelApi"]
        FFI["Dart Worker Isolate + dart:ffi\n高频只读解析 · 零主线程往返"]
    end

    subgraph L5["5. 原生宿主与 C/C++ 内核层 (iOS 首版: Swift + C/C++)"]
        subgraph NativeIO["Swift 系统文件与缓存宿主"]
            FileEnum["Stage A 目录枚举 (URLResourceValues)"]
            FileOps["物理移动/重命名/删除 + FileProtection"]
            ImgIO["ImageIO 去重缩略图 (512px / 1200px)"]
            CueExec["CUE 无损拆分/合并 (WAV / libFLAC / ALAC)"]
            Lifecycle["App 生命周期 + beginBackgroundTask"]
        end
        subgraph NativeAudio["Swift 音频宿主 + C 保护内核"]
            AudioHost["AVAudioSession / 路由 / 中断 / 锁屏播控"]
            Backend["AudioPlaybackBackend 协议"]
            MpvCore["LGPL 裁剪版 libmpv + FFmpeg + C 渲染门"]
        end
        subgraph NativeMeta["只读解析 C ABI (跨三端共享)"]
            FfmpegProbe["fidelune_probe (FFmpeg 规格权威源)"]
            TagLibC["FideluneMetadata (TagLib 2.3.2 + uchardet 0.0.8)"]
        end
    end

    L1 <-->|"Riverpod Notifier / Drift Stream"| L2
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

### 1.3 五层模块职责与物理目录落位

#### 代码模块边界（推荐 `lib/` 目录组织）

- `lib/app/`：应用入口、四导航栈外壳、路由、V3.2 设计令牌与主题模式（跟随系统/浅色/深色）、首次打开 15 秒引导页。
- `lib/features/{discover,sources,library,player,search,settings}/`：按一级模块组织的 UI 页面与轻量页面控制器，严禁跨 feature 直接操作底层表。
- `lib/domain/`：核心领域服务（`library/`, `scanner/`, `correction/`, `playback/`, `search/`, `lyrics/`, `backup/`），纯 Dart，不依赖 Flutter Widget。
- `lib/data/db/`：Drift 表定义（`tables/`）、DAO（`daos/`）、FTS5/索引维护、迁移步骤（`migrations/`）与 `AppDatabase`。
- `lib/platform/`：Pigeon 生成代码与轻量适配器（`audio_gateway.dart`, `sandbox_file_gateway.dart`, `lifecycle_gateway.dart`）、`dart:ffi` 只读解析网关（`metadata_probe_gateway.dart`）。

#### iOS 沙盒存储分层（继承 P1-T3 已验证规范 `[已验证结论]`）

| 沙盒路径 | 存放内容 | 文件 App 可见 | 排除 iCloud 备份 | `FileProtectionType` | 一键清缓存影响 |
| --- | --- | :---: | :---: | --- | :---: |
| `Documents/Music/` | 用户原始音频、`.cue`、外部 `.lrc`/`.txt`、`.log`、目录封面、约 200 B 占位说明文件 | **是** | **`true`** | 系统默认（实测为 `completeUntilFirstUserAuthentication`） | **0 触碰** |
| `Library/Application Support/Fidelune/` | `library.sqlite`（含 `-wal`/`-shm`）、诊断日志（受控滚动上限） | **否** | `false`（纯本地） | **`completeUntilFirstUserAuthentication`** | **0 触碰** |
| `Library/Caches/Fidelune/` | `artwork/thumb_512/`、`artwork/detail_1200/`（按 `artwork_sha256` 去重） | **否** | 系统自动排除 | **`completeUntilFirstUserAuthentication`** | **完全清空并重建目录** |
| `tmp/fidelune-work/` | CUE 拆分/合并临时目录、导出分享临时文件、迁移前临时副本 | **否** | 系统自动排除 | 系统默认 | **完全清空** |

> **隔离红线**`[已验证结论]`：`Documents/` 下严禁出现 `.sqlite`、缓存或日志文件；启动时由 Swift `SandboxLayoutManager` 自动校验 `Documents/Music/` 存在性、`isExcludedFromBackup = true`、目录保护属性并清扫残留 `tmp/fidelune-work/`。

### 1.4 跨平台通信设计：Pigeon 与 `dart:ffi` 边界划分

#### 实质工程取舍：只读解析采用 `dart:ffi` 还是全量经由 Pigeon？

| 方案 | 推荐度 | 优势 | 代价与风险 |
| --- | :---: | --- | --- |
| **方案 A（推荐）：系统框架走 Pigeon，纯 C 只读解析（FFmpeg 规格探测 / TagLib / uchardet）在 Dart Worker Isolate 走 `dart:ffi`** `[设计推断]` | **推荐** | 1. 万首扫描时零主线程调度开销，无 `StandardMessageCodec` 重复编解码，显著降低扫描期对 120 Hz UI 线程的干扰；<br/>2. 同一套 Dart FFI 绑定直接复用于未来 Android (`.so`) 与 Windows (`.dll`)，个人维护成本最低；<br/>3. 单文件探测超时/坏文件保护在 Worker Isolate 隔离，且可精确按播放态动态限速（并发 2 ↔ 1）。 | 需编写约 250 行薄 C ABI（`fidelune_metadata_c.h`）并使用 `ffigen` 生成绑定；iOS 需正确配置 XCFramework 静态符号保留（`-force_load` 或动态 framework）以便 `DynamicLibrary.process()`/`open()` 解析。 |
| **方案 B（备选回退）：全量走 Pigeon，由 Swift 后台队列批量调用 C ABI 后分块回传** | 备选 | Swift 侧直接静态链接 C/C++ 库，Xcode 符号导出配置最直观；封面原图提取后可在同进程直接交 `ImageIO` 缩放，无需回传字节。 | 每批需经 `StandardMessageCodec` 序列化；未来扩展 Android/Windows 须分别用 Kotlin/JNI 和 C++ 重写一套桥接。 |

**落地妥协与防返工设计**：
1. 在 Dart 侧定义统一抽象接口 `MetadataProbeGateway`，业务层与 `ScanCoordinator` 不感知底层是 FFI 还是 Pigeon。
2. **封面零拷贝混合协作（关键优化）**：TagLib 在扫描 Stage B 中仅返回内嵌封面的**原始字节 SHA-256（`artwork_sha256`）与是否存在标记**（不把数 MB 封面原图跨桥传给 Dart）；Dart 检查 `Library/Caches/Fidelune/artwork/thumb_512/<sha256>.jpg` 是否已存在——若已存在（例如同专辑 15 首共享同一封面），直接跳过（**0 解码、0 跨桥传图**）；仅当首次遇见新 `artwork_sha256` 时，才调用 Pigeon `SandboxFileHostApi.generateArtworkThumbnail(relativePath, targetMaxPx: 512, expectedSha256)` 由 Swift/ImageIO 原位提取并缩放到盘。

#### Pigeon 类型化接口契约总表（精简可控，共 4 组通道）

| 接口名称 | 类型 | 核心方法 / 事件 | 线程与流控约束 |
| --- | --- | --- | --- |
| **`PlaybackHostApi`** | `@HostApi` | `loadTrack(PlayRequest)`、`enqueueGaplessNext(PlayRequest)`、`clearGaplessNext()`、`play()`、`pause()`、`seek(positionMs)`、`stop()`、`setOutputPolicy(policy)`、`updateNowPlayingMeta(meta)`、`presentSystemOutputPicker()`、`getCurrentRouteSnapshot()` | Swift 串行音频控制队列执行；实时 PCM 回调严格留在 C/AudioUnit 线程，绝不触碰通道。 |
| **`PlaybackEventApi`** | `@FlutterApi` / `@EventChannelApi` | `onPlaybackStateChanged(state)`、`onRenderConfirmed(trackId, token)`、`onTrackEnded(trackId, reason)`、`onPositionTick(positionMs, durationMs)`、`onOutputMismatchProtected(mismatchInfo)`、`onRouteChanged(routeInfo)`、`onRemoteCommand(cmd)`、`onPlaybackError(trackId, code, detail)` | `onPositionTick` 播中节流至 `250 ms`（后台锁屏时暂停推送，回前台立即补推一次快照）；Seek/切歌立即推送。 |
| **`SandboxFileHostApi`** | `@HostApi` + `@EventChannelApi` | `initializeSandboxLayout()`、`streamMusicDirectorySnapshot(chunkSize: 200)`、`movePhysicalFile(srcRel, dstRel)`、`moveOrRenameFolder(srcRel, dstRel)`、`deletePhysicalFile(relPath)`、`generateArtworkThumbnail(relPath, sha256, maxPx)`、`clearTemporaryCaches()`、`measureStorageBreakdown()`、`shareFile(relPath)`、`exportFileViaPicker(tmpPath, suggestedName)`、`importFileViaPicker(allowedUti)`、`startCueSplit(cueTask)`、`startCueMerge(cueTask)` | 枚举与 I/O 在 Swift `Task(priority: .utility)` 执行；Stage A 快照每 **200 条**分块发送并带背压确认，杜绝单包过大卡顿。CUE 任务进度经 `@EventChannelApi` 推送。 |
| **`AppLifecycleHostApi`** | `@HostApi` + `@FlutterApi` | `beginShortBackgroundFlush(name)`、`endShortBackgroundFlush(taskId)`、`setMusicRootWatcherEnabled(bool)`；回调：`onForegroundResumed()`、`onWillEnterBackground()`、`onMusicDirDirtyHint()`、`onProtectedDataAvailabilityChanged(bool)` | 进入后台时 Swift 立即申请 `beginBackgroundTask` 并通知 Dart 停止新扫描批次、提交在途微事务后回传 `endShortBackgroundFlush`，严防 `0xdead10cc`。 |

---

## 2. 文件、内容、专辑、曲目四维身份与数据模型

### 2.1 四维正交身份模型设计

Fidelune 的核心组织难题在于同时满足：**低存储占用（0 音频副本）、物理目录自由、多版本同名专辑绝不自动合并、原生专辑与父子自设专辑重叠共存、CUE 整轨一文件多曲目及无损互转、歌单/收藏与纠错跨移动/重扫稳定**。为此，系统正式建立四个严格正交的身份维度：

```mermaid
flowchart LR
    File["1. File Identity\nphysical_files.file_id (UUID)\n物理位置 · APFS 标识 · 状态"]
    Content["2. Content Identity\n内聚指纹与音频规格\nexact bytes · partial/full SHA-256\ncodec / SR / bitDepth / PCM frames"]
    Track["4. Track Identity\ntracks.track_id (UUID)\n逻辑曲目唯一稳定锚点\nCUE 帧区间 [start_frame, end_frame)"]
    Album["3. Album Identity\nalbums.album_id (UUID)\n原生专辑 / 文件夹自设专辑"]
    Org["上层用户组织资产\n单曲收藏 · 自定义歌单 · 多维分类\n播放历史 · 外部歌词绑定 · 播放恢复"]

    File ---|"内聚绑定 (1:1 文件内容快照)"| Content
    File -->|"1 : N (普通单轨 N=1; CUE 整轨 N>=1)"| Track
    Track <-->|"M : N via album_tracks\n(1 原生专辑 + 0..K 父子自设专辑)"| Album
    Org -->|"仅绑定稳定 track_id / album_id"| Track
    Org -.->|"整张收藏 / 纠错绑定 album_id"| Album
```

#### 维度 1：`File Identity`（物理文件身份）

- **主键**：`file_id`（小写 UUIDv4 字符串）。
- **来源解耦（C 类轻量预留）**：
  - `source_type`：`'local'`（首版唯一有效值；预留 `'remote_personal'`、`'third_party'`）。
  - `source_uri`：当 `source_type == 'local'` 时，**强制存储相对于 `Documents/Music/` 的 POSIX UTF-8（NFC 标准化）相对路径**（如 `Mahler/Abbado_1999/01.flac`），入库前校验不含前导 `/`、`..` 或容器绝对路径前缀（如 `/var/mobile/`），彻底免疫重装或系统升级引发的沙盒 UUID 变动 `[已验证结论]`。
- **物理属性**：`file_size_bytes`（精确 `Int64` 字节，严禁近似 MB `[已验证结论]`）、`mtime_ns`（纳秒 `Int64`）、`fs_resource_id`、`document_id`、`generation_id`、`file_protection`。
- **伴随 CUE 变更感知（对 P1-T3 的关键补强 `[设计推断]`）**：在 `physical_files` 上额外保存 `cue_relative_path`、`cue_size_bytes`、`cue_mtime_ns`。若用户仅编辑了外部 `.cue` 文件而未改动音频大文件，Stage A Fast-Path 也能精确检出并重新解析分轨信息。
- **生命周期状态 `status`**：
  - `active`：当前位于 `Documents/Music/` 且可读有效；
  - `missing_file`：完整扫描确认文件消失，保留逻辑索引供灰显与后续自动重绑；
  - `replaced_conflict`：同路径被覆写为另一首音频（含同字节覆写），原记录退役并释放 `source_uri` 唯一约束（采用部分唯一索引 `WHERE status IN ('active', 'corrupt_unreadable')`）；
  - `corrupt_unreadable`：坏文件/0 字节文件墓碑，确保后续无变化重扫 `0 open / 0 parse` `[已验证结论]`；
  - `deleted_physical`：用户经二次确认物理删除或 CUE 转换校验后互斥删除的旧文件（清理关联后可物理删行或归档）。

#### 维度 2：`Content Identity`（内容身份）

- **实质取舍：独立 `audio_contents` 表 vs 内聚于 `physical_files`？**`[设计推断]`
  - **推荐：内聚于 `physical_files`（表内以逻辑字段组体现，领域层封装为值对象 `ContentIdentity`）**。
  - **依据**：V1.0 为纯本地单一根目录，99%+ 文件内容唯一；内聚设计使热路径查询（曲目列表、播放起播、增量扫描）少一次 JOIN，消除无人引用内容行的垃圾回收复杂度，Schema 更轻更易维护。重复专辑判定与备份重关联直接基于 `physical_files(file_size_bytes, partial_content_hash)` 与 `full_content_hash` 复合索引即可达到 O(log N) 定位。
  - **代价**：若用户拷贝完全相同的音频到两个目录，会冗余存储约 120 字节的规格与哈希元数据（万首规模下影响微乎其微）。未来 C 类引入跨来源同曲识别时，可在新版本通过新增映射表平滑演进，无需改动现有主键。
- **分层内容指纹**：
  - `partial_content_hash`：`SHA-256(uint64_be(file_size_bytes) || head_64KB || tail_64KB)`（文件 ≤ 128 KB 时直接对整文件计算；与 P1-T3 保持一致 `[已验证结论]`）。常规入库即计算，耗时 < 0.3 ms/文件。
  - `full_content_hash`：整文件 SHA-256，**严格惰性计算**——仅在「重关联局部哈希多候选歧义」「同字节覆写核验」「重复专辑候选最终确证」「用户导出备份（可选预补或仅在重关联升级时）」时计算并回写缓存。
- **权威音频技术规格（单一来源：FFmpeg `fidelune_probe` `[已验证结论]`）**：
  - `codec`（标准化枚举如 `flac`/`alac`/`wav`/`wv`/`mp3`/`aac`/`opus`/`aiff`/`ape`/`dsf`/`dff`）、`is_lossless`（0/1）、`is_dsd`（0/1，V1.0 仅识别解析，播放入口拦截提示暂不支持）、`sample_rate`（Hz）、`bit_depth`（有效位深；有损格式记 `NULL`）、`channels`、`bitrate_kbps`（适用时）、`total_pcm_frames`（精确总帧数，CUE 切分与校验核心，阶段 3/4 实测对齐 `[待验证事项]`）、`duration_ms`、`artwork_sha256`。

#### 音源徽标（B6）精确计算规则 `[设计推断]`

严格落实 `V1_PRODUCT_RULES.md` B6 规则（不代表实际输出规格或 Bit-perfect 认证）：

```dart
enum AudioQualityBadge { none, cd, hiRes }

AudioQualityBadge computeTrackBadge({
  required bool isLossless,
  required bool isDsd,
  required int? sampleRate,
  required int? bitDepth,
}) {
  // DSD 首版不提供播放；有损格式（MP3/AAC/Opus）无有效 PCM 位深，属信息不足，不显示徽标
  if (isDsd || !isLossless) return AudioQualityBadge.none;
  if (sampleRate == null || sampleRate <= 0 || bitDepth == null || bitDepth <= 0) {
    return AudioQualityBadge.none;
  }
  if (sampleRate > 44100 || bitDepth > 16) {
    return AudioQualityBadge.hiRes;
  }
  if (sampleRate == 44100 && bitDepth == 16) {
    return AudioQualityBadge.cd;
  }
  return AudioQualityBadge.none; // 两项均未超标且不符合 44.1kHz/16-bit（如 32kHz/16-bit）
}
```

- **专辑级徽标聚合**：统计专辑下有效曲目的徽标集合：仅含 `cd` → 显示 `[CD]`；仅含 `hiRes` → 显示 `[Hi-Res]`；两者兼有 → 并列显示 `[CD] [Hi-Res]`；均无 → 不显示。*（注：收藏折叠视图下按整张还是展示子集计算徽标，列入 §9 待负责人确认，数据层可同时 O(1) 支持两种口径。）*

#### 维度 3：`Album Identity`（专辑身份）

- **两类独立共存专辑**（`albums.album_kind`）：
  1. **`native`（原生专辑）**：
     - **保守不自动合并红线**：绝不因专辑名、作品名或艺术家相同而跨目录自动合并。
     - **原生建专锚点 `origin_key` 规则** `[设计推断]`：
       - CUE 整轨：`native_cue://<normalized_cue_rel_path>`（单个 `.cue` 固定独立成一张原生专辑）。
       - 普通音频文件：`native_dir://<parent_dir_rel_path>|<normalized_album_tag>`。
         - 若同一目录下所有曲目 `album_raw` 规范化后一致（或全为空），自然归为同一张原生专辑；
         - 若用户把多张不同专辑的散曲混放在同一杂烩目录（如 `Documents/Music/` 根目录或 `Singles/`），因 `normalized_album_tag` 不同，不会被错误揉成一张巨型专辑；
         - 若两个不同文件夹（如 `Mahler_3_Abbado/` 与 `Mahler_3_Bernstein/`）存放同名专辑，因 `parent_dir_rel_path` 不同，**严格生成 2 个独立 `album_id`** `[已验证结论]`。
       - *关于多碟子目录（`Album/CD1/`、`Album/CD2/`）的边界取舍*：见 §9 决策项 #4（默认保守按子目录独立建专，或仅在满足严格同父目录+标准分碟命名+相同规范化 `ALBUM` 标签时归并）。
     - **重复内容签名缓存**：`albums.content_size_sig`（粗筛多集合字节签名）与 `albums.content_full_sig`（全量 SHA-256 多集合签名，仅在粗筛碰撞时惰性填充），支撑零误报的重复原生专辑候选检测。
  2. **`custom_folder`（文件夹自设专辑）**：
     - 由用户在「音源 → 本地」文件夹菜单显式创建，以单个实际文件夹为根，`origin_key = "custom_folder://<folder_rel_path>"`，同时记录 `folder_rel_path` 与目录 APFS 标识 `folder_fs_resource_id`（辅助外部目录重命名追踪）。
     - **递归收录与自动同步**：通过 `album_tracks` 关联该目录下及全部子目录中的有效曲目；同一曲目可同时属于 1 张原生专辑 + 多个父/子自设专辑，**不移动、不复制原件**。
- **整张收藏与单曲收藏彻底独立**：
  - 整张专辑收藏存于独立表 `album_favorites(album_id PK, favorited_at)`；
  - 单曲收藏即为内置不可删系统歌单 `playlist_id = 'sys_favorites'` 在 `playlist_items` 中的记录（同时可在 `tracks` 或视图索引中高速查询）。
  - 资料库专辑首页的收录条件完全等价于：`EXISTS (album_favorites) OR EXISTS (该专辑内任一 active 曲目在 sys_favorites 中)`，严格满足 **B1** 与 **B5** 规则！

#### 维度 4：`Track Identity`（逻辑曲目身份）

- **主键**：`track_id`（小写 UUIDv4）。歌单、收藏、多维分类、播放历史、播放上下文、手动外部歌词绑定**一律只引用 `track_id`**。
- **与文件/专辑解耦**：
  - `tracks.file_id` 指向 `physical_files.file_id`；CUE 拆分或合并时仅原子更新 `(file_id, is_cue_track, cue_track_no, start_frame, end_frame, pregap_start_frame)`，`track_id` 100% 不变 `[已验证结论]`。
  - `tracks.native_album_id` 指向其所属原生专辑（或用户逻辑移动后的新归属），同时在 `album_tracks` 表维护所有专辑-曲目多对多成员关系。
- **只读原始字段与派生检索字段分离**：所有音频标签原值保存于 `*_raw` 字段及 `raw_tags_json`（不改写源文件），派生标准化检索文本存于 `search_docs_meta` / `search_docs_fts`。

---

## 3. 增量扫描、索引维护及文件重新关联算法

### 3.1 扫描触发、防抖合并与并发限速状态机 `[设计推断]`

遵循 `V1_PRODUCT_RULES.md` M2.4 与 `UX_INTERACTION_SPEC.md` 扫描反馈规则：

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Debouncing: 自动触发 (启动/回前台/进本地页/目录监听Hint)
    Idle --> Running: 手动刷新 / 首次建库 (立即执行)
    Debouncing --> Debouncing: 1500ms 内新自动触发 (重置合并)
    Debouncing --> Idle: 距上次完整扫描 < 5s 且无目录脏标记 (直接跳过)
    Debouncing --> Running: 1500ms 到期或手动刷新抢占
    Running --> RunningPending: 运行期间收到新触发 (仅置 pendingRescan=true)
    Running --> Idle: 扫描完成且 pendingRescan=false
    RunningPending --> Running: 本轮完成后延时 500ms 启动单次跟进扫描
    Running --> SuspendedSafe: 收到 iOS 退后台通知 (完成当前 50 条微事务后安全中止)
    SuspendedSafe --> Idle: 释放 BackgroundTask (不误标缺失)
```

- **播放优先并发控制**`[设计推断]`：
  - Stage B 音频只读解析运行在 Dart Worker Isolate 池中：播放器空闲/暂停时解析并发度 `maxConcurrency = 2`；**播放器处于 `playing` 状态时自动降为 `maxConcurrency = 1`**，每解析 5 首主动 `await Future.delayed(Duration(milliseconds: 2))` 让出 I/O 带宽，严守 `QUALITY_BENCHMARKS.md`「扫描不得造成可感知播放卡顿」红线。
  - UI 层按规范不提供取消按钮，扫描全程后台非阻塞运行，仅在本地音乐相关页面展示轻量进度与完成后的摘要（新增/变更/缺失/异常数），异常详情记录在 `scan_issues` 表供用户主动展开。

### 3.2 四阶段增量扫描管线

```mermaid
flowchart TD
    T["扫描触发 (合并后单实例)"] --> SA["Stage A: Swift 原生单次枚举\nURLResourceValues · 0 文件打开 · 200条/块推送"]
    SA --> FP{"Fast-Path 比对\npath + exact_size + mtime_ns + gen_id\n+ 伴随 .cue/.lrc 未变?"}
    FP -->|"命中 (含 corrupt 墓碑)"| Skip["直接跳过\n0 open · 0 parse · 0 decode · 0 write"]
    FP -->|"同路径属性变化"| Changed["入队 samePathChanged"]
    FP -->|"磁盘新路径"| Appeared["入队 appeared"]
    SA --> MissingCand["DB 中未见路径 → disappeared"]

    Appeared --> SA5["Stage A.5: 三级保守文件重关联\nTier1: fs_resource_id/doc_id (0 open)\nTier2: size + partial_hash (128KB)\nTier3: 歧义升级 full_sha256"]
    MissingCand --> SA5

    SA5 -->|"唯一可靠命中"| Rebind["原子更新 relative_path\n保留 file_id/track_id/album_id/组织\n0 标签重解析"]
    SA5 -->|"未命中或有歧义"| NewFiles["入队 trulyNewFiles\n(歧义记入 scan_issues)"]

    Changed --> SB["Stage B: Dart Worker FFI 只读解析\nFFmpeg 规格 + TagLib 标签/封面哈希 + uchardet"]
    NewFiles --> SB

    SB -->|"仅 mtime 变内容全同"| Touch["仅刷新 mtime_ns 退出"]
    SB -->|"同规格重打标签"| Retag["保留 file_id/track_id，刷新只读标签"]
    SB -->|"规格突变或同字节不同内容"| Conflict["防误关联: 旧 track 标 replaced_conflict\n新文件建新 file_id/track_id"]
    SB -->|"坏文件/不可读"| Tomb["写入 corrupt_unreadable 墓碑 + scan_issues"]
    SB -->|"有效新文件 (查纠错规则)"| Insert["按 50 条分批 WAL 事务入库\n仅新 artwork_sha256 调 ImageIO 缩略图"]

    Insert --> SC["Stage C: 后处理 (单/微事务)"]
    Rebind --> SC
    Retag --> SC
    Conflict --> SC
    SC -->|"仅完整枚举无中断"| MarkMiss["二次 fileExists==false 校验\n标记 missing_file (保留组织资产)"]
    SC --> SyncCustom["同步 custom_folder 自设专辑递归成员"]
    SC --> SyncFTS["增量更新 FTS5 索引 + 更新粗筛重复签名"]
    SC --> RecordRun["落盘 scan_runs 指标与扫描摘要"]
```

### 3.3 核心算法一：三级保守文件重新关联（File Re-association）

用于处理用户在 iOS「文件」App 中移动/重命名单个文件或整个目录，以及缺失文件被用户重新拷回 `Documents/Music/` 的场景。**核心红线：仅当候选严格唯一且可验证时才重绑；存在任何歧义时绝不猜盲关联** `[已验证结论]`。

```text
ALGORITHM ReassociateMovedFiles(appearedEntries, disappearedActiveAndMissingFiles):
  // disappearedPool 同时包含本次扫描消失的 active 文件，以及历史遗留的 missing_file 记录
  // 从而支持「文件暂被移出标灰 -> 之后放回 -> 自动无缝恢复关联」
  byFsResId  <- HashMap<String, List<PhysicalFile>>()
  byDocId    <- HashMap<Int64,  List<PhysicalFile>>()
  bySize     <- HashMap<Int64,  List<PhysicalFile>>()
  for f in disappearedPool:
    if f.fsResourceId != null: byFsResId[f.fsResourceId].add(f)
    if f.documentId > 0:       byDocId[f.documentId].add(f)
    bySize[f.fileSizeBytes].add(f)

  consumedFileIds <- HashSet<String>()
  reboundPairs    <- List<(oldFile, newEntry, method)>()
  remainingNew    <- List<StageAEntry>()

  // ---- Tier 1: APFS 原生文件身份零打开重绑 (O(1), 0 open) ----
  for entry in appearedEntries:
    cands <- empty List
    if entry.fsResourceId != null:
      cands.addAll(byFsResId[entry.fsResourceId])
    if cands.isEmpty and entry.documentId > 0:
      cands.addAll(byDocId[entry.documentId])
    cands <- filter(cands, old =>
      old.fileId not in consumedFileIds
      AND old.fileSizeBytes == entry.fileSizeBytes
      AND old.mtimeNs == entry.mtimeNs
      AND (entry.generationId == null OR old.generationId == null OR entry.generationId == old.generationId)
    )
    if cands.length == 1:
      reboundPairs.add((cands[0], entry, "tier1_fs_id"))
      consumedFileIds.add(cands[0].fileId)
    else:
      remainingNew.add(entry)

  // ---- Tier 2 & Tier 3: 精确字节大小筛选 -> 128KB 局部哈希 -> 歧义升级全量 SHA-256 ----
  trulyNew <- List<StageAEntry>()
  for entry in remainingNew:
    sizeCands <- filter(bySize[entry.fileSizeBytes], old => old.fileId not in consumedFileIds)
    if sizeCands.isEmpty:
      trulyNew.add(entry) // 无同字节消失文件，0 打开直接判新文件
      continue

    pHash <- computePartialSha256(entry.absUrl, entry.fileSizeBytes) // 仅读头尾各 64KB
    pCands <- filter(sizeCands, old => old.partialContentHash == pHash)

    if pCands.length == 1:
      // 唯一局部指纹匹配；同时确保同批 appeared 中没有第二个完全相同内容文件争抢该旧身份
      if countSamePartialHashInRemaining(remainingNew, entry.fileSizeBytes, pHash) == 1:
        reboundPairs.add((pCands[0], entry, "tier2_partial_hash"))
        consumedFileIds.add(pCands[0].fileId)
      else:
        recordScanIssue("rebind_ambiguous_duplicate_appeared", entry.relativePath)
        trulyNew.add(entry)
    else if pCands.length > 1:
      // Tier 3: 歧义升级全量 SHA-256；仅当所有待选旧记录均已存 fullContentHash 且严格唯一命中时重绑
      fHash <- computeFullSha256(entry.absUrl)
      allHaveFullHash <- all(pCands, old => old.fullContentHash != null)
      fCands <- filter(pCands, old => old.fullContentHash == fHash)
      if allHaveFullHash AND fCands.length == 1:
        reboundPairs.add((fCands[0], entry, "tier3_full_hash"))
        consumedFileIds.add(fCands[0].fileId)
      else:
        // 仍存在歧义（例如两份逐字节相同文件同时消失）：严格保守，绝不猜盲重绑！
        recordScanIssue("rebind_ambiguous_multiple_candidates", entry.relativePath)
        trulyNew.add(entry)
    else:
      trulyNew.add(entry)

  return (reboundPairs, trulyNew, consumedFileIds)
```

> **对 P1-T3 算法的两处关键加固**`[设计推断]`：
> 1. **双向防争抢检查**：若用户复制了一份与消失文件一模一样的副本（导致 2 个新路径同时匹配 1 个旧 `file_id`），通过 `countSamePartialHashInRemaining == 1` 检出歧义并拒绝自动重绑，避免随机把收藏挂到副本上。
> 2. **完整全量哈希前提**：Tier 3 只有当所有多候选旧记录均已有 `full_content_hash`（避免拿空值过滤出伪唯一解！）且严格唯一命中时才重绑，否则按歧义保守处理。

### 3.4 物理文件夹移动 / 重命名联动（应用内 vs 外部）`[设计推断]`

1. **应用内操作（「音源 → 本地」文件夹菜单，落实 B5）**：
   - **前置预检**：规范化目标路径，拒绝移动到自身子目录、拒绝跨出 `Documents/Music/`、拒绝覆盖已存在的同名目录。
   - **物理执行优先**：调用 Swift `FileManager.moveItem(at: srcURL, to: dstURL)` 真实移动/重命名物理目录。若物理移动失败（权限、空间、目标占用），数据库零改动并向用户明确报错。
   - **单事务级联路径更新**：物理成功后，Dart 在**单个 SQLite 写事务**中执行前缀替换（精准匹配 `path == oldDir OR path LIKE oldDir || '/%'`）：
     - 更新 `physical_files.source_uri` 与 `cue_relative_path`；
     - 更新所有受影响原生专辑的 `albums.origin_key`（保留原 `album_id`、收藏、分类与纠错关联）；
     - 更新该目录及其**所有子目录**上的 `custom_folder` 自设专辑的 `folder_rel_path` 与 `origin_key`（保证父子自设专辑关系 100% 保留）；
     - 更新 `track_lyrics` 中关联该目录树下的外部歌词相对路径；
     - 更新 `correction_rules` 中涉及该路径前缀的规则锚点。
   - **失败兜底**：若极端情况物理目录已成功移动但数据库提交前进程强杀，下次冷启动增量扫描会通过 Stage A.5 `Tier 1 (fs_resource_id)` 与 `custom_folder.folder_fs_resource_id` 自动完成零重解析重绑，确保最终一致性！
2. **外部（「文件」App）移动/重命名目录**：
   - Stage A 同时上报所有物理目录的 `(dir_rel_path, dir_fs_resource_id)`。
   - 若某 `custom_folder` 自设专辑的 `folder_rel_path` 消失，先用 `folder_fs_resource_id` 唯一匹配新目录路径；若唯一命中，更新 `folder_rel_path` 与 `origin_key` 并同步曲目；若无唯一匹配（如被外部删除），则将自设专辑标为 `missing_folder` 灰显提示，不自动删除记录。

### 3.5 CUE 整轨拆分 / 合并的索引原子迁移 `[已验证结论]` + `[设计推断]`

严格承接 P1-T3 `FT-05` 验证通过的状态互斥协议：
1. **操作前置门禁**：对 `tracks.is_cue_track == 1` 的曲目发起独立单曲移动/导出/删除物理文件时，Domain 层直接返回 `CUE_SPLIT_REQUIRED` 并引导用户先拆分整轨。
2. **三段式原子协议（Swift 执行转码 + Dart 原子提交 DB）**：
   - **Phase 1（Swift 临时隔离与逐样值校验）**：检查可用磁盘 `≥ 预计输出 × 1.2 + 100 MB` → 输出至 `tmp/fidelune-work/cue-<tx_id>/`（WAV 纯 Swift / FLAC `libFLAC 1.5.0` / ALAC `ExtAudioFile`）→ 逐帧解码核验 `TotalFrames_image == Σ TotalFrames_split_i` 且 `SHA256(PCM_image) == SHA256(PCM_split_1 || ... || PCM_split_N)`；任一失败立即删除临时目录，原文件与数据库 0 改动。
   - **Phase 2（Swift 移入目标目录 + Dart 单事务重绑 `track_id`）**：将校验通过的新文件移入 `Documents/Music/` 目标目录 → Swift 返回新文件属性与哈希清单 → Dart 在**单 SQLite 事务**中插入新 `physical_files`，将全部 $N$ 条 `tracks` 原子重绑到新 `(file_id, is_cue_track, cue_track_no, start_frame, end_frame)`（**保持 `track_id`、歌单、收藏、多维分类、播放历史 100% 不变**），将旧 `physical_files` 标记为 `deleted_physical` → 提交事务。
   - **Phase 3（互斥删除旧文件与清空临时区）**：确认 DB 事务提交成功后，Swift 删除旧整轨+`.cue`（拆分时）或旧 $N$ 个单轨（合并时），清空 `tmp/fidelune-work/cue-<tx_id>/`。若 Phase 2 之后、Phase 3 之前崩溃，在 `pending_file_cleanups` 表登记待删旧文件清单，下次启动核对新文件完好后自动补删旧文件，杜绝长期双份音频残留！

### 3.6 扫描复杂度与异常边界分析

设曲库总文件数为 $N$，本次变化文件数为 $k$（含新增/修改/移动），唯一新封面数为 $c \le k$，批次大小为 $B = 50$：

| 阶段 | 时间复杂度 | 空间复杂度 | $N = 10{,}000$ 估算表现 `[待验证事项]` | $N = 50{,}000$ 估算表现 `[待验证事项]` |
| --- | --- | --- | --- | --- |
| **Stage A（目录枚举 + Fast-Path）** | $O(N)$ | $O(N)$（每条约 240 B，1 万条 ≈ 2.4 MB） | 无变化重扫：枚举约 150～400 ms，0 文件打开（参考 P1-T3 500 文件 357 ms 含模拟器开销，真机更快） | 内存约 12 MB；枚举约 0.8～2.0 s，分块流式零 UI 卡顿 |
| **Stage A.5（三级重关联）** | $O(k)$（哈希表查找） | $O(N_{\text{disappeared}})$ | 常规移动 $m$ 个文件：Tier 1 耗时 < 10 ms（0 打开） | 同左，仅与变化量 $k$ 成正比 |
| **Stage B（按需解析）** | $O(k \cdot T_{\text{parse}} + c \cdot T_{\text{img}})$ | $O(B)$（仅常驻 50 条解析缓冲） | 首次全量 10,000 首：并发 2，按每首 3～5 ms 估算约 20～45 s（目标 ≤ 60 s）；增量 $k=10$ 首 < 100 ms | 增量耗时与 $N$ 无关，仅随 $k$ 线性增长 |
| **Stage C（WAL 批提交 + FTS5）** | $O(k \log N)$ | $O(B)$ | 每 50 条事务提交 < 15 ms，不阻塞读池 | 同左 |

---

## 4. 曲库组织、纠错、删除与限期恢复的数据一致性

### 4.1 重复原生专辑严格内容一致判定算法 `[设计推断]`

严格遵守 `V1_PRODUCT_RULES.md` M2.2 红线：**仅当两张原生专辑包含的全部实际文件内容完全一致时，系统才列为重复候选；文件名、标签、标题、作者、曲目数、部分文件重叠均不构成推荐；绝不自动删除**。

#### 三级惰性签名算法（零误报、极低 I/O）

1. **适用对象过滤**：仅限 `album_kind == 'native'`、`status == 'active'`、包含有效曲目 `track_count >= 1`、且专辑下无任何 `missing_file` / `corrupt_unreadable` / `replaced_conflict` 曲目的原生专辑。
2. **Level 1 粗筛（0 磁盘 I/O，随扫描维护）**：
   - 对每张原生专辑，取出其关联的所有去重物理文件精确字节数，按升序排列，拼接为规范字符串：`"{file_count}|{size_1},{size_2},...,{size_m}"`，计算 `content_size_sig = SHA-256(...)` 写入 `albums.content_size_sig`（建索引）。
   - 查询 `SELECT content_size_sig FROM albums WHERE album_kind='native' AND status='active' GROUP BY content_size_sig HAVING COUNT(*) > 1`。绝大多数正常曲库碰撞组接近 0，**无碰撞则 0 额外 I/O**。
3. **Level 2 中筛（0 额外读取，复用已存局部哈希）**：
   - 对 Level 1 命中的候选专辑组，取每张专辑关联物理文件的 `(file_size_bytes, partial_content_hash)` 多集合，按字典序排序后计算 `partial_set_sig`。若不相等，立即排除。
4. **Level 3 最终确证（按需惰性全量 SHA-256）**：
   - 对 Level 2 仍相等的专辑组，检查组内物理文件是否已有 `full_content_hash`；对尚未计算者，在后台低优先级队列读取整文件计算 `full_content_hash` 并持久化到 `physical_files.full_content_hash`（一次计算终身复用）。
   - 取每张专辑关联物理文件的 `full_content_hash` 多集合，按字典序升序排列后计算最终权威签名：
     $$\text{content\_full\_sig}(A) = \text{SHA256}\Big(\text{sort}\big(\{\!\!\{ \text{full\_sha256}(f) \mid f \in \text{Files}(A) \}\!\!\}\big)\Big)$$
   - 若组内多张原生专辑拥有完全相同的 `content_full_sig` 且文件数 $m$ 相等（数学上等价于两张专辑的实际物理文件存在逐字节 1-to-1 双射），则正式生成重复候选组供用户在「重复候选」对比页展示。
5. **用户确认后的事务动作**：
   - 用户明确指定每组保留的 `keep_album_id`（系统永不代选）。
   - 提交确认后，单事务对同组其他未保留专辑 `drop_album_id` 执行：
     - 将 `drop_album_id` 标记为 `status = 'suppressed_duplicate'`，取消该未保留专辑的整张收藏（*注：若某曲目仅被未保留专辑持有且在收藏中，同步移除该未保留副本曲目的索引，原文件与标签 0 改动*）；
     - 写入一条 `correction_rules`（`rule_type = 'dedup_suppress_album'`，锚定 `origin_key` + `content_full_sig`）防止后续重扫带回；
     - 写入一条 `recovery_records`（`record_type = 'album'`，默认 30 天可恢复）。

### 4.2 多维分类（人物与团体 / 风格）与 B3-4 分类优先一致性 `[设计推断]`

1. **两维度模型**：`categories` 表支持固定两维 `dimension IN ('person_group', 'genre')`（V1.0 禁止自定义维度）。`person_group` 保留细粒度 `role_hint`（`composer` / `performer` / `artist` / `conductor` / `ensemble` / `mixed`），供展示与古典音乐身份保留。
2. **多值解析与首次自动识别**：
   - TagLib `PropertyMap` 原生返回多值数组（如 `ARTIST = ["Claudio Abbado", "Berliner Philharmoniker"]`、`COMPOSER = ["Gustav Mahler"]`、`GENRE = ["Classical", "Symphony"]`），直接拆分为多条 `track_categories(track_id, category_id, source='auto_tag')`。
   - 对老旧单值字符串按受控分隔符（`;`、`/`、`、` 且豁免已知专有名词如 `AC/DC`）拆分。
3. **纠错隔离与重扫不回流**：
   - 用户从某曲目移除某个自动识别的分类项时，不直接物理删行，而是更新 `track_categories.is_excluded = 1`；下次重扫或标签刷新遇到该自动标签时，检测到 `is_excluded == 1` 即跳过，**永不把用户已纠正的错分重新带回**。
   - 用户删除某个冗余分类项（纠错）时：将该 `category_id` 置 `status = 'suppressed'`，写入 `correction_rules(rule_type='remove_category', dimension, name_norm)`（防重扫重建同名分类），同时写入 `recovery_records(record_type='category')` 保存该分类的名称、维度与曾绑定的 `track_id` 列表快照。
4. **文件夹名建议**：扫描发现目录名包含未命中标签的人名/风格候选时，仅写入 `folder_category_suggestions(status='pending')`，**必须经用户点击确认**才创建分类与曲目归属；用户忽略则置 `status='dismissed'`，不反复打扰。
5. **分类优先（B3-4）查询语义**：
   - 从「资料库 → 分类」选定 `category_id` 时，查询语句直接取 `track_categories (is_excluded = 0)` JOIN `tracks (status = 'active')` JOIN `album_tracks` JOIN `albums (status = 'active')`，**完全不施加 `album_favorites` / `sys_favorites` 过滤**；
   - 进入结果中的某张专辑时，上下文传入 `category_id`，专辑详情仅展示该专辑内匹配此 `category_id` 的全部曲目，起播范围即为此匹配子集。

### 4.3 五类易混操作的严格语义矩阵（数据一致性契约）

| 操作类型 | 触发范围与入口 | `Documents/Music/` 原件 | 曲库索引（`albums`/`tracks`） | 收藏与自定义歌单 | 持久纠错标记 | 限期恢复记录 |
| --- | --- | --- | --- | --- | --- | --- |
| **1. 取消单曲收藏** | 任意星标 / 曲目菜单 | 0 改动 | 保留 | 仅从 `sys_favorites` 移除该曲；若为专辑最后一颗星且无整张收藏，专辑离开首页 | 无 | 无 |
| **2. 取消整张专辑收藏** | 专辑详情主操作 | 0 改动 | 保留 | 仅删除 `album_favorites` 行；**保留该专辑内独立单曲收藏** | 无 | 无 |
| **3. 从曲库（资料库）移除** | **仅限整张专辑**（禁止单曲） | **保留原件与标签（0 改动）** | 专辑置 `removed_from_library`，其原生曲目置 `removed_from_library` | **清除该专辑整张收藏 + 该专辑全部单曲收藏**；若曲目在自定义歌单中，按所属专辑移除同步移出或标灰（推荐同步置不可用，见 §9） | **写入 `remove_album`**（阻止普通重扫带回；「重新加入曲库」显式解除） | **写入独立专辑恢复记录**（默认 30 天） |
| **4. 删除原始文件** | 仅二级「文件管理」（显眼警告+二次确认；CUE 整轨单曲拦截） | **真实物理删除** | 成功后物理移除或标废 `deleted_physical` | **从资料库、收藏、常规专辑、自设专辑及所有自定义歌单中彻底移除** | 无（原件已删） | **无**（不可逆物理删除） |
| **5. 扫描发现缺失** | 增量扫描完整枚举后自动检出 | 外部已被移走/删除 | `file` 与 `track` 标 `missing_file` | **保留索引并灰显**（供用户排查、主动清理或文件回位自动重绑） | 无 | 无 |

### 4.4 方案 B：持久纠错标记与限期恢复记录双轨状态机

```mermaid
stateDiagram-v2
    state "轨道 1：correction_rules (持久生效 · 永不过期)" as Track1 {
        [*] --> RuleActive: 纠错确认 / 从曲库移除 / 删除分类
        RuleActive --> RuleActive: 普通重扫 / 清临时缓存 / 恢复记录到期 (保持拦截)
        RuleActive --> RuleReleased: 用户显式「恢复」或「重新加入曲库」
    }

    state "轨道 2：recovery_records (限期 7/30/90/180天 · 独立于缓存)" as Track2 {
        [*] --> Recoverable: 生成独立快照记录 (记原始 deleted_at)
        Recoverable --> MissingSource: 尝试恢复时检测到全部原文件缺失 (不建灰专辑)
        MissingSource --> Recoverable: 原文件放回并可靠重绑后再次尝试恢复
        Recoverable --> Restored: 恢复成功 (防重复: 已恢复不可再创建)
        Recoverable --> ExpiredPurged: now - deleted_at >= retention_days (含改短期限立即重算)
        MissingSource --> ExpiredPurged: now - deleted_at >= retention_days
        ExpiredPurged --> [*]: 永久物理清理 (改长期限不复活; 轨道1仍生效)
    }
```

#### 限期恢复关键边界处理逻辑 `[设计推断]`

1. **更改恢复期限（7 / 30 / 90 / 180 天）即时重算**：
   ```sql
   -- 在单事务中按原始 deleted_at_ms 重算，仅清理尚未恢复的过期记录，绝不碰 correction_rules
   DELETE FROM recovery_records
   WHERE status IN ('recoverable', 'missing_source')
     AND (:now_ms - deleted_at_ms) >= (:new_retention_days * 86400000);
   ```
   - 已被 `DELETE` 清理的记录永久消失，满足「改长期限不会复活已清理记录」的产品规则。
   - 冷启动及每次进入「资料库 → 更多 → 纠错与恢复」前同样执行此轻量查询（`idx_recovery_status_deleted` 索引命中）。
2. **单条专辑恢复的可验证身份校验**：
   - 从 `recovery_records.snapshot_json` 读取原 `album_id`、`origin_key` 及包含的 `(file_id, relative_path, file_size_bytes, partial_content_hash)` 列表。
   - 核验原物理文件：优先按 `file_id` 查找仍为 `active`（含已被重绑到新路径）的文件；若未找到，按三级重关联规则（`size + partial_hash` 唯一匹配）在当前活跃文件中核查。
   - **若 0 个原文件存活（全部缺失）**：将 `recovery_records.status` 更新为 `'missing_source'` 并向用户明确提示「原始音频文件缺失，已保留恢复记录，待原文件找回后再恢复」，**不创建灰色空专辑**。
   - **若部分或全部原文件可靠关联**：解除对应 `correction_rules`，恢复原 `album_id`（若与现有其他专辑同名，因 `album_id` 不同天然独立共存，绝不合并），将本条 `recovery_records.status` 置为 `'restored'`（幂等锁，防止重复操作创建重复对象）。
3. **单条分类恢复的名称冲突处理**：
   - 检查同 `dimension` 下是否存在 `status == 'active'` 且 `name_norm == snapshot.name_norm` 的分类。
   - 若存在冲突：返回 `CATEGORY_NAME_CONFLICT(existingCategoryId)` 交由 UI 居中弹窗，让用户选择「重命名待恢复分类」或「重命名现有分类」或「取消」，**绝不静默覆盖或合并**。
   - 无冲突（或改名解决后）：单事务解除对应 `correction_rules`，恢复分类并重新激活快照中仍为 `active` 的 `track_id` 归属关系，将记录标记为 `'restored'`。

---

## 5. 播放上下文、历史及相关状态持久化

### 5.1 无独立临时队列的上下文快照模型 `[设计推断]`

Fidelune 严格遵守全局红线：**取消独立管理的临时播放队列**，播放范围完全由发起播放时的内容集合决定。同时产品规则要求：
- 展开或收起专辑收藏视图，**不改变**正在播放的范围；
- 播放历史新增、删除、清空或超 500 条淘汰，**不改变**已建立的播放范围；
- 重开 App 必须恢复上次曲目、原播放范围和播放模式（包括从搜索结果起播后的冷启动恢复）。

因此，播放上下文不能只存「动态 SQL 查询条件」，而必须在每次**发起新播放**时将有序 `track_id` 列表冻结持久化至 `playback_context_items` 表：

| 起播入口 | `context_source_kind` | 冻结写入 `playback_context_items` 的曲目集 | 完整播放页「当前播放范围」副标题示例 |
| --- | --- | --- | --- |
| 资料库首页进入（折叠收藏视图） | `album_favorites` | 该专辑当前展示的已收藏曲目（按碟号、曲号） | `专辑名 · 收藏曲目` |
| 完整专辑视图 | `album_full` | 该专辑全部有效曲目（按碟号、曲号） | `专辑名 · 完整专辑` |
| 分类全部 / 分类进入专辑 | `category_all` / `category_album` | 当前分类（或该专辑内）全部匹配曲目（遵循 B3-4，不叠加收藏过滤） | `马勒 · 匹配曲目` / `专辑名 · 马勒` |
| 自定义歌单 / 内置「收藏」 | `playlist` / `favorites` | 当前歌单视图顺序（自定义顺序或当前自动排序） | `歌单名` / `收藏` |
| 系统「播放历史」 | `history` | 点击时刻完整的倒序历史列表快照（允许同 `track_id` 多次出现，靠 `position` 区分） | `播放历史` |
| 页内搜索结果（点击曲目） | `search_tracks` | 当前搜索结果匹配的完整曲目集合（非仅首屏 5 条） | `搜索结果 · “关键词”` |
| 无列表独立单曲 | `single_track` | 仅该单曲 1 项 | `单曲` |

### 5.2 播放模式、随机洗牌与损坏曲目熔断 `[设计推断]`

1. **四种模式**：`sequential`（顺序播完停止）、`repeat_all`（列表循环）、`repeat_one`（单曲循环）、`shuffle`（随机循环/遍历）。
2. **确定性洗牌序列持久化**：
   - 切入 `shuffle` 时，以当前播放项 `current_position` 固定为 `shuffle_order = 0`，对其余 $M-1$ 项执行 Fisher-Yates 洗牌写入 `playback_context_items.shuffle_order`。
   - 冷启动恢复时直接按已存 `shuffle_order` 导航，「上一首 / 下一首」顺序完全连贯不跳变；用户离开 `shuffle` 切回顺序播放时直接按原 `position` 继续。
3. **同规格预取与跨规格保护**（承接 P1-T2 `[已验证结论]`）：
   - 播放上下文控制器计算下一首 `nextTrack` 后，比对当前曲目与 `nextTrack` 的 `(sample_rate, bit_depth, channels, codec_compat)`：
     - 规格兼容（且非 DSD）→ 调用 `PlaybackHostApi.enqueueGaplessNext(nextReq)` 走原生零间隙预取队列；
     - 规格不同 → 不强塞无缝队列，自然结束时由原生宿主执行静音重配 `AVAudioSession` / `AudioUnit` 后起播下一首（原生规格优先，绝不以重采样换无缝）。
4. **损坏或已删曲目连续跳过熔断**（承接 `QUALITY_BENCHMARKS.md` §3）：
   - 播放推进或收到原生 `onPlaybackError` 时，自动跳过状态为 `deleted_physical` / `missing_file` / `corrupt_unreadable` 或解码失败的曲目，并将本次播放会话内失败的 `position` 记入内存集合 `failedPositions`。
   - 若尝试跳过的步数达到当前上下文总长度 $M$（即整列表全部不可播），立即触发熔断停止播放并给出轻量页内提示，彻底杜绝列表循环/单曲循环下的死循环重试。

### 5.3 播放历史（500 条）、80% 完播语义与冷启动恢复

1. **播放历史写入契约（`play_history`）**：
   - **触发条件**：仅当 Swift 播放宿主回传 `onRenderConfirmed(trackId, playbackToken)`（真实首帧 PCM 渲染确认，P1-T2 已验证信号 `[已验证结论]`）时触发，同一 `playbackToken` 幂等只写 1 次。点击起播失败、文件缺失、输出失配保护静音拦截均**不写入**。
   - **500 条滚动上限**：写入与超限裁剪在同一 SQLite 事务内原子完成：
     ```sql
     INSERT INTO play_history (track_id, played_at_ms, source_kind) VALUES (?, ?, ?);
     DELETE FROM play_history
     WHERE history_id NOT IN (
       SELECT history_id FROM play_history ORDER BY played_at_ms DESC, history_id DESC LIMIT 500
     );
     UPDATE tracks
     SET has_ever_played = 1,
         first_played_at_ms = COALESCE(first_played_at_ms, ?),
         last_played_at_ms = ?,
         play_count = play_count + 1
     WHERE track_id = ?;
     ```
   - **与「尚未聆听」解耦**：通过在 `tracks` 表记录轻量的 `has_ever_played` 持久化位，使发现页「尚未聆听」不受 `play_history` 500 条滚动淘汰影响（同时关于“手动清空历史是否重置 `has_ever_played`”列入 §9 确认）。
2. **80% 完播语义（M3.4）**：
   - 当原生 `onPositionTick` 或 Seek 提交后满足 `durationMs > 0 && positionMs >= (durationMs * 0.8).round()`（含拖动进度条达到阈值），在当前 `playbackToken` 内仅执行一次 `UPDATE tracks SET has_completed_80pct = 1 WHERE track_id = ? AND has_completed_80pct = 0`。不参与资料库收录或专辑折叠。
3. **冷启动暂停恢复与写入节流（`playback_state`）**：
   - **落盘时机**：建立新上下文、切歌、切换播放模式、暂停、Seek 提交、收到 `onWillEnterBackground` 时立即落盘；若用户开启「从上次播放秒数恢复」，播放中每 **5 秒**节流更新一次 `position_ms`（减少闪存写放大）。
   - **冷启动恢复**：读取单行 `playback_state` + `playback_context_items`，若 `current_track_id` 仍有效（非物理删除），依据 `playback_resume_mode` 决定 `initialPos = (mode == 'last_position') ? savedPos : 0`，通知 UI 显示迷你播放器并**严格保持暂停态**；若原曲目已被物理删除，尝试顺延至上下文内最近一首存活曲目（无存活曲目则清空上下文并隐藏迷你播放器）。

### 5.4 运行态与持久化状态边界表

| 状态项 | 持久化位置 | 冷启动行为 | 切换一级板块行为 |
| --- | --- | --- | --- |
| 当前播放上下文、曲目、模式、进度 | `library.sqlite` (`playback_state` + `playback_context_items`) | 恢复上次曲目/范围/模式，按设置定位曲首或上次秒数，**保持暂停** | 完全保持，继续播放 |
| 播放历史（最近 500 条） | `library.sqlite` (`play_history`) | 保留 | 保留 |
| 应用设置（默认首页、恢复模式、恢复期限、缓存上限、显示模式、首次 15 秒引导已完成） | `library.sqlite` (`app_settings`) | 保留 | 保留 |
| 本地最近搜索词（默认最多 20 条） | `library.sqlite` (`recent_searches`) | 保留（可单删/清空） | 保留 |
| 四页独立子导航栈、滚动位置、网格列数临时态（注：网格列数是否跨冷启记忆见 §9）、当前搜索输入词、临时筛选与排序、歌单编辑未完成多选 | **仅内存（Riverpod）** | **全部重置**，进入用户指定默认首页 | 独立保持，切回恢复 |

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
```

### 6.2 完整核心数据库 Schema（SQLite DDL / Drift 映射基准）

> **统一类型规范**：所有主键 ID 采用小写 UUIDv4 `TEXT`（高并发递增记录如历史、审计用 `INTEGER PRIMARY KEY AUTOINCREMENT`）；所有时间戳统一采用 UTC Epoch 毫秒 `INTEGER`（B-Tree 比较与范围过滤性能优于 ISO 字符串）；全部表启用 `PRAGMA foreign_keys = ON`。

```sql
-- ============================================================================
-- 1. 四维核心表：physical_files / albums / tracks / album_tracks
-- ============================================================================

CREATE TABLE physical_files (
  file_id             TEXT PRIMARY KEY,
  source_type         TEXT NOT NULL DEFAULT 'local'
                      CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  source_uri          TEXT NOT NULL,              -- local 时强制为相对 Documents/Music/ 的 NFC POSIX 路径
  file_size_bytes     INTEGER NOT NULL,           -- 精确 Int64 字节数，严禁 MB 近似
  mtime_ns            INTEGER NOT NULL,
  fs_resource_id      TEXT,                       -- iOS URLResourceKey.fileResourceIdentifierKey
  document_id         INTEGER,                    -- iOS URLResourceKey.documentIdentifierKey
  generation_id       TEXT,                       -- iOS URLResourceKey.generationIdentifierKey
  file_protection     TEXT,

  -- 内聚 Content Identity（音频技术规格 + 分层指纹）
  codec               TEXT NOT NULL,              -- flac/alac/wav/wv/mp3/aac/opus/aiff/ape/dsf/dff/unreadable
  is_lossless         INTEGER NOT NULL DEFAULT 0 CHECK (is_lossless IN (0, 1)),
  is_dsd              INTEGER NOT NULL DEFAULT 0 CHECK (is_dsd IN (0, 1)),
  sample_rate         INTEGER NOT NULL DEFAULT 0, -- Hz
  bit_depth           INTEGER,                    -- 有效位深；有损或未知为 NULL
  channels            INTEGER NOT NULL DEFAULT 0,
  bitrate_kbps        INTEGER,
  total_pcm_frames    INTEGER NOT NULL DEFAULT 0,
  duration_ms         INTEGER NOT NULL DEFAULT 0,
  partial_content_hash TEXT NOT NULL,             -- SHA-256(uint64_be(size)||head64KB||tail64KB)
  full_content_hash   TEXT,                       -- 惰性计算并持久缓存的整文件 SHA-256
  artwork_sha256      TEXT,                       -- 内嵌封面原始字节 SHA-256

  -- CUE 整轨关联与变更感知
  is_cue_image        INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_image IN (0, 1)),
  cue_relative_path   TEXT,
  cue_size_bytes      INTEGER,
  cue_mtime_ns        INTEGER,

  status              TEXT NOT NULL DEFAULT 'active'
                      CHECK (status IN ('active', 'missing_file', 'replaced_conflict', 'corrupt_unreadable', 'deleted_physical')),
  created_at_ms       INTEGER NOT NULL,
  updated_at_ms       INTEGER NOT NULL
);

-- 仅对活跃与坏文件墓碑约束路径唯一，允许 replaced_conflict/missing_file 安全让出旧路径
CREATE UNIQUE INDEX idx_files_active_uri
  ON physical_files(source_type, source_uri)
  WHERE status IN ('active', 'corrupt_unreadable');
CREATE INDEX idx_files_fs_res   ON physical_files(fs_resource_id) WHERE fs_resource_id IS NOT NULL;
CREATE INDEX idx_files_doc_id   ON physical_files(document_id)    WHERE document_id IS NOT NULL;
CREATE INDEX idx_files_size_ph  ON physical_files(file_size_bytes, partial_content_hash);
CREATE INDEX idx_files_fullhash ON physical_files(full_content_hash) WHERE full_content_hash IS NOT NULL;
CREATE INDEX idx_files_status   ON physical_files(status);

CREATE TABLE albums (
  album_id            TEXT PRIMARY KEY,
  source_type         TEXT NOT NULL DEFAULT 'local'
                      CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  album_kind          TEXT NOT NULL DEFAULT 'native'
                      CHECK (album_kind IN ('native', 'custom_folder')),
  origin_key          TEXT NOT NULL,              -- native_dir://... | native_cue://... | custom_folder://...
  folder_rel_path     TEXT,                       -- custom_folder 根相对路径（NFC）或原生专辑主目录
  folder_fs_res_id    TEXT,                       -- custom_folder 目录的 APFS resource id，抗外部重命名
  title_raw           TEXT NOT NULL,
  title_display       TEXT NOT NULL,
  artist_display      TEXT NOT NULL DEFAULT '',
  year                INTEGER,
  release_date_raw    TEXT,
  record_label_raw    TEXT,
  copyright_raw       TEXT,
  description_raw     TEXT,                       -- 只读专辑介绍
  cover_artwork_sha256 TEXT,                      -- 专辑主封面（内嵌或同目录受控白名单封面）
  badge_flags         INTEGER NOT NULL DEFAULT 0, -- 位掩码: 1=含CD, 2=含Hi-Res, 3=兼有
  content_size_sig    TEXT,                       -- Level 1 重复候选粗筛多集合签名
  content_full_sig    TEXT,                       -- Level 3 全量 SHA-256 重复候选权威签名
  status              TEXT NOT NULL DEFAULT 'active'
                      CHECK (status IN ('active', 'removed_from_library', 'suppressed_duplicate', 'missing_folder', 'deleted_physical')),
  added_at_ms         INTEGER NOT NULL,           -- 发现页「最近添加」排序依据
  updated_at_ms       INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_albums_active_origin
  ON albums(source_type, origin_key)
  WHERE status = 'active';
CREATE INDEX idx_albums_kind_status  ON albums(album_kind, status, added_at_ms DESC);
CREATE INDEX idx_albums_size_sig     ON albums(content_size_sig) WHERE album_kind = 'native' AND status = 'active';
CREATE INDEX idx_albums_full_sig     ON albums(content_full_sig) WHERE album_kind = 'native' AND status = 'active';
CREATE INDEX idx_albums_custom_path  ON albums(folder_rel_path)  WHERE album_kind = 'custom_folder';

CREATE TABLE tracks (
  track_id            TEXT PRIMARY KEY,
  source_type         TEXT NOT NULL DEFAULT 'local',
  file_id             TEXT NOT NULL REFERENCES physical_files(file_id) ON DELETE RESTRICT,
  native_album_id     TEXT NOT NULL REFERENCES albums(album_id) ON DELETE RESTRICT,

  -- CUE 整轨帧区间（单轨文件为 is_cue_track=0, start=0, end=total_pcm_frames）
  is_cue_track        INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_track IN (0, 1)),
  cue_track_no        INTEGER NOT NULL DEFAULT 0,
  start_frame         INTEGER NOT NULL DEFAULT 0,
  end_frame           INTEGER NOT NULL DEFAULT 0,
  pregap_start_frame  INTEGER,

  -- 只读原生元数据（绝不改写原文件）
  title_raw           TEXT NOT NULL,
  artist_raw          TEXT NOT NULL DEFAULT '',
  album_raw           TEXT NOT NULL DEFAULT '',
  album_artist_raw    TEXT NOT NULL DEFAULT '',
  composer_raw        TEXT NOT NULL DEFAULT '',
  genre_raw           TEXT NOT NULL DEFAULT '',
  year                INTEGER,
  disc_number         INTEGER NOT NULL DEFAULT 1,
  disc_total          INTEGER,
  track_number        INTEGER NOT NULL DEFAULT 0,
  track_total         INTEGER,
  duration_ms         INTEGER NOT NULL DEFAULT 0,
  audio_badge         TEXT NOT NULL DEFAULT 'none' CHECK (audio_badge IN ('none', 'cd', 'hi_res')),
  artwork_sha256      TEXT,
  has_embedded_lyrics INTEGER NOT NULL DEFAULT 0 CHECK (has_embedded_lyrics IN (0, 1)),
  raw_tags_json       TEXT,                       -- 完整原始扩展标签快照（供只读详情与未来演进）

  -- 轻量聆听统计（服务 M3.4 完播与 B2 发现页「尚未聆听」）
  has_ever_played     INTEGER NOT NULL DEFAULT 0 CHECK (has_ever_played IN (0, 1)),
  has_completed_80pct INTEGER NOT NULL DEFAULT 0 CHECK (has_completed_80pct IN (0, 1)),
  play_count          INTEGER NOT NULL DEFAULT 0,
  first_played_at_ms  INTEGER,
  last_played_at_ms   INTEGER,

  status              TEXT NOT NULL DEFAULT 'active'
                      CHECK (status IN ('active', 'missing_file', 'replaced_conflict', 'removed_from_library', 'deleted_physical')),
  added_at_ms         INTEGER NOT NULL,
  updated_at_ms       INTEGER NOT NULL
);

CREATE INDEX idx_tracks_file        ON tracks(file_id);
CREATE INDEX idx_tracks_native_alb  ON tracks(native_album_id, disc_number, track_number);
CREATE INDEX idx_tracks_status      ON tracks(status);
CREATE INDEX idx_tracks_unplayed    ON tracks(status, has_ever_played);

-- 统一专辑-曲目多对多关联表：支撑原生专辑 + 多个父/子文件夹自设专辑重叠共存
CREATE TABLE album_tracks (
  album_id            TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  track_id            TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  membership_kind     TEXT NOT NULL DEFAULT 'native'
                      CHECK (membership_kind IN ('native', 'logical_move', 'custom_folder_sync')),
  disc_number         INTEGER NOT NULL DEFAULT 1,
  track_number        INTEGER NOT NULL DEFAULT 0,
  added_at_ms         INTEGER NOT NULL,
  PRIMARY KEY (album_id, track_id)
);

CREATE INDEX idx_album_tracks_track ON album_tracks(track_id);
CREATE INDEX idx_album_tracks_order ON album_tracks(album_id, disc_number, track_number, added_at_ms);

-- ============================================================================
-- 2. 收藏与歌单表：整张收藏独立于单曲收藏（内置歌单 sys_favorites）
-- ============================================================================

CREATE TABLE album_favorites (
  album_id            TEXT PRIMARY KEY REFERENCES albums(album_id) ON DELETE CASCADE,
  favorited_at_ms     INTEGER NOT NULL
);

CREATE TABLE playlists (
  playlist_id         TEXT PRIMARY KEY,           -- 内置收藏固定 'sys_favorites'
  name                TEXT NOT NULL,
  name_norm           TEXT NOT NULL,              -- trim + lowercase，防止同类对象同名
  is_system           INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
  system_kind         TEXT CHECK (system_kind IS NULL OR system_kind IN ('favorites')),
  created_at_ms       INTEGER NOT NULL,
  updated_at_ms       INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_playlists_unique_name ON playlists(name_norm);

CREATE TABLE playlist_items (
  item_id             INTEGER PRIMARY KEY AUTOINCREMENT,
  playlist_id         TEXT NOT NULL REFERENCES playlists(playlist_id) ON DELETE CASCADE,
  track_id            TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  sort_order          INTEGER NOT NULL,           -- 步长 1024 稀疏整型，支持 O(k) 批量拖放调序
  added_at_ms         INTEGER NOT NULL,
  UNIQUE (playlist_id, track_id)
);

-- 不对 sort_order 施加硬 UNIQUE，避免批量调序事务中途行更新碰撞；查询统一 ORDER BY sort_order ASC, item_id ASC
CREATE INDEX idx_playlist_items_order ON playlist_items(playlist_id, sort_order, item_id);
CREATE INDEX idx_playlist_items_track ON playlist_items(track_id, playlist_id, added_at_ms DESC);

-- ============================================================================
-- 3. 多维分类与文件夹建议表
-- ============================================================================

CREATE TABLE categories (
  category_id         TEXT PRIMARY KEY,
  dimension           TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  name_display        TEXT NOT NULL,
  name_norm           TEXT NOT NULL,
  role_hint           TEXT,                       -- composer/performer/artist/conductor/ensemble/NULL
  source              TEXT NOT NULL DEFAULT 'auto_tag'
                      CHECK (source IN ('auto_tag', 'folder_suggestion', 'manual')),
  status              TEXT NOT NULL DEFAULT 'active'
                      CHECK (status IN ('active', 'suppressed')),
  created_at_ms       INTEGER NOT NULL,
  updated_at_ms       INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_categories_active_unique
  ON categories(dimension, name_norm)
  WHERE status = 'active';

CREATE TABLE track_categories (
  track_id            TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  category_id         TEXT NOT NULL REFERENCES categories(category_id) ON DELETE CASCADE,
  source              TEXT NOT NULL DEFAULT 'auto_tag' CHECK (source IN ('auto_tag', 'manual')),
  is_excluded         INTEGER NOT NULL DEFAULT 0 CHECK (is_excluded IN (0, 1)), -- 1=用户手动移出，防重扫回流
  updated_at_ms       INTEGER NOT NULL,
  PRIMARY KEY (track_id, category_id)
);

CREATE INDEX idx_track_cat_active ON track_categories(category_id, track_id) WHERE is_excluded = 0;

CREATE TABLE folder_category_suggestions (
  suggestion_id       TEXT PRIMARY KEY,
  folder_rel_path     TEXT NOT NULL,
  dimension           TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  suggested_name      TEXT NOT NULL,
  suggested_norm      TEXT NOT NULL,
  status              TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'dismissed')),
  created_at_ms       INTEGER NOT NULL,
  UNIQUE (folder_rel_path, dimension, suggested_norm)
);

-- ============================================================================
-- 4. 方案 B 双轨表：持久纠错标记 + 独立限期恢复记录
-- ============================================================================

CREATE TABLE correction_rules (
  rule_id             TEXT PRIMARY KEY,
  rule_type           TEXT NOT NULL CHECK (rule_type IN (
                        'remove_album', 'dedup_suppress_album', 'remove_category'
                      )),
  target_album_id     TEXT,
  target_origin_key   TEXT,
  target_content_sig  TEXT,
  target_dimension    TEXT,
  target_name_norm    TEXT,
  is_active           INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
  created_at_ms       INTEGER NOT NULL,
  released_at_ms      INTEGER
);

CREATE INDEX idx_corr_active_origin ON correction_rules(rule_type, target_origin_key) WHERE is_active = 1;
CREATE INDEX idx_corr_active_cat    ON correction_rules(rule_type, target_dimension, target_name_norm) WHERE is_active = 1;

CREATE TABLE recovery_records (
  record_id           TEXT PRIMARY KEY,
  record_type         TEXT NOT NULL CHECK (record_type IN ('album', 'category')),
  rule_id             TEXT REFERENCES correction_rules(rule_id) ON DELETE SET NULL,
  display_name        TEXT NOT NULL,
  display_name_norm   TEXT NOT NULL,              -- 支持限期恢复列表内搜索
  reason_code         TEXT NOT NULL,              -- remove_from_library | duplicate_dedup | delete_category
  snapshot_json       TEXT NOT NULL,              -- 完整可验证恢复快照（不含音频二进制）
  status              TEXT NOT NULL DEFAULT 'recoverable'
                      CHECK (status IN ('recoverable', 'missing_source', 'restored')),
  deleted_at_ms       INTEGER NOT NULL,           -- 原始操作时间，修改期限按此实时重算
  restored_at_ms      INTEGER
);

CREATE INDEX idx_recovery_type_status ON recovery_records(record_type, status, deleted_at_ms DESC);
CREATE INDEX idx_recovery_expiry      ON recovery_records(deleted_at_ms) WHERE status IN ('recoverable', 'missing_source');

-- ============================================================================
-- 5. 歌词与附属信息表（只读外部关联）
-- ============================================================================

CREATE TABLE track_lyrics (
  track_id                TEXT PRIMARY KEY REFERENCES tracks(track_id) ON DELETE CASCADE,
  manual_external_relpath TEXT,                   -- 用户主动导入外部歌词（最高优先级）
  manual_file_mtime_ns    INTEGER,
  auto_external_relpath   TEXT,                   -- 同目录同名自动匹配 .lrc/.txt（次于内嵌）
  auto_file_mtime_ns      INTEGER,
  detected_encoding       TEXT,
  last_parse_error        TEXT,                   -- 编码失败或不可读状态，区别于无歌词
  updated_at_ms           INTEGER NOT NULL
);

CREATE TABLE album_aux_files (
  aux_id              TEXT PRIMARY KEY,
  album_id            TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  aux_kind            TEXT NOT NULL CHECK (aux_kind IN ('rip_log', 'folder_cover')),
  relative_path       TEXT NOT NULL,
  file_size_bytes     INTEGER NOT NULL,
  mtime_ns            INTEGER NOT NULL,
  UNIQUE (album_id, relative_path)
);

-- ============================================================================
-- 6. 播放上下文、恢复与最近 500 条历史表
-- ============================================================================

CREATE TABLE playback_state (
  singleton_id        INTEGER PRIMARY KEY CHECK (singleton_id = 1),
  current_track_id    TEXT REFERENCES tracks(track_id) ON DELETE SET NULL,
  current_position    INTEGER NOT NULL DEFAULT 0, -- 对应 playback_context_items.position
  play_mode           TEXT NOT NULL DEFAULT 'sequential'
                      CHECK (play_mode IN ('sequential', 'shuffle', 'repeat_all', 'repeat_one')),
  position_ms         INTEGER NOT NULL DEFAULT 0,
  context_source_kind TEXT,
  context_source_id   TEXT,
  context_title       TEXT,
  context_subtitle    TEXT,
  updated_at_ms       INTEGER NOT NULL
);

CREATE TABLE playback_context_items (
  position            INTEGER PRIMARY KEY,        -- 0, 1, 2, ... 上下文原始顺序
  track_id            TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  shuffle_order       INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX idx_pb_ctx_shuffle ON playback_context_items(shuffle_order);

CREATE TABLE play_history (
  history_id          INTEGER PRIMARY KEY AUTOINCREMENT,
  track_id            TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  played_at_ms        INTEGER NOT NULL,
  source_kind         TEXT NOT NULL DEFAULT 'unknown'
);

CREATE INDEX idx_play_history_recent ON play_history(played_at_ms DESC, history_id DESC);

-- ============================================================================
-- 7. 可重建全文检索、设置、扫描审计、缓存元数据与备份防重表
-- ============================================================================

CREATE TABLE search_docs_meta (
  doc_rowid           INTEGER PRIMARY KEY AUTOINCREMENT,
  entity_type         TEXT NOT NULL CHECK (entity_type IN ('album', 'track', 'category_person', 'category_genre', 'playlist')),
  entity_id           TEXT NOT NULL,
  source_type         TEXT NOT NULL DEFAULT 'local',
  title_norm          TEXT NOT NULL,
  subtitle_norm       TEXT NOT NULL DEFAULT '',
  extra_norm          TEXT NOT NULL DEFAULT '',   -- 含 ASCII 折音/格式标签等辅助词
  UNIQUE (entity_type, entity_id)
);

CREATE INDEX idx_search_meta_scope ON search_docs_meta(source_type, entity_type);

-- 外部内容 FTS5 虚拟表（Trigram 分词器，需 sqlite3_flutter_libs，完全可重建）
CREATE VIRTUAL TABLE search_docs_fts USING fts5(
  title_norm,
  subtitle_norm,
  extra_norm,
  content='search_docs_meta',
  content_rowid='doc_rowid',
  tokenize='trigram'
);

CREATE TABLE recent_searches (
  query_norm          TEXT PRIMARY KEY,
  query_raw           TEXT NOT NULL,
  searched_at_ms      INTEGER NOT NULL
);

CREATE TABLE app_settings (
  key                 TEXT PRIMARY KEY,
  value_json          TEXT NOT NULL,
  updated_at_ms       INTEGER NOT NULL
);

CREATE TABLE scan_runs (
  scan_run_id         TEXT PRIMARY KEY,
  trigger_source      TEXT NOT NULL,
  started_at_ms       INTEGER NOT NULL,
  finished_at_ms      INTEGER NOT NULL,
  completed_full_enum INTEGER NOT NULL,
  stat_inspected      INTEGER NOT NULL,
  file_opens          INTEGER NOT NULL,
  metadata_parses     INTEGER NOT NULL,
  artwork_decodes     INTEGER NOT NULL,
  files_added         INTEGER NOT NULL,
  files_rebound       INTEGER NOT NULL,
  files_modified      INTEGER NOT NULL,
  files_conflicts     INTEGER NOT NULL,
  files_missing       INTEGER NOT NULL,
  errors_count        INTEGER NOT NULL,
  stage_a_ms          INTEGER NOT NULL,
  stage_b_ms          INTEGER NOT NULL,
  db_commit_ms        INTEGER NOT NULL
);

CREATE TABLE scan_issues (
  issue_id            INTEGER PRIMARY KEY AUTOINCREMENT,
  scan_run_id         TEXT NOT NULL REFERENCES scan_runs(scan_run_id) ON DELETE CASCADE,
  issue_code          TEXT NOT NULL,              -- unreadable | parse_failed | rebind_ambiguous | same_size_conflict | lyric_encoding_failed
  relative_path       TEXT NOT NULL,
  detail_message      TEXT NOT NULL,
  created_at_ms       INTEGER NOT NULL
);

CREATE TABLE cache_entries (
  cache_key           TEXT PRIMARY KEY,           -- 如 thumb_512/<sha256> 或 detail_1200/<sha256>
  bucket              TEXT NOT NULL CHECK (bucket IN ('artwork_thumb_512', 'artwork_detail_1200')),
  rel_path            TEXT NOT NULL,
  size_bytes          INTEGER NOT NULL,
  last_accessed_at_ms INTEGER NOT NULL
);

CREATE INDEX idx_cache_lru ON cache_entries(last_accessed_at_ms ASC);

CREATE TABLE backup_restore_history (
  restore_id          TEXT PRIMARY KEY,
  backup_id           TEXT NOT NULL,
  content_sha256      TEXT NOT NULL,
  export_scope        TEXT NOT NULL,
  restored_at_ms      INTEGER NOT NULL,
  summary_json        TEXT NOT NULL
);

CREATE UNIQUE INDEX idx_backup_dedup_id   ON backup_restore_history(backup_id);
CREATE INDEX        idx_backup_dedup_hash ON backup_restore_history(content_sha256);

CREATE TABLE pending_file_cleanups (
  cleanup_id          INTEGER PRIMARY KEY AUTOINCREMENT,
  relative_path       TEXT NOT NULL UNIQUE,
  reason              TEXT NOT NULL,              -- cue_split_old_image | cue_merge_old_tracks
  created_at_ms       INTEGER NOT NULL
);
```

### 6.3 检索与筛选排序引擎（FTS5 Trigram + CJK 短词回退）`[设计推断]`

#### 1. SQLite 发行版选型取舍：同捆 `sqlite3_flutter_libs` vs iOS 系统 `libsqlite3`

- **推荐：使用 `sqlite3_flutter_libs` 同捆现代 SQLite**（IPA 压缩增量约 300～700 KB，Public Domain 无商业许可负担）。
- **依据**：iOS 系统内置 `libsqlite3` 在不同系统版本间的编译选项并不一致，常缺省未启用 FTS5 `trigram` 分词器；`sqlite3_flutter_libs` 默认编译 `SQLITE_ENABLE_FTS5`（SQLite ≥ 3.34）且跨 iOS/Android/Windows 行为 100% 一致 `[设计推断]`，P3-T1 打包后立即在真机以 `PRAGMA compile_options;` 与真实 Trigram 建表用例验证 `[待验证事项]`。

#### 2. 文本标准化与双路由查询策略（保障首屏 ≤ 100 ms）

- **标准化函数 `normalizeSearchText(raw)`**（只写入派生表，原标签零修改）：
  1. Unicode NFKC 归一化（统一全半角，如 `Ｍａｈｌｅｒ` → `Mahler`，`３` → `3`）；
  2. 小写化并折叠连续空白；
  3. 同步向 `extra_norm` 追加去重音变体（如 `Dvořák` → `dvorak`、`Debussy`、`Chopin`），方便英文键盘检索欧洲古典人名。
- **查询路由规则**：
  - 将用户输入按空白拆为有效词项 `tokens`（防抖 120 ms，且携带递增 `querySeq`，新输入立即丢弃过时查询结果）。
  - **路径 A（全词项长度 ≥ 3 个 Unicode 标量值，如 `"mahler"`、`"贝多芬"`、`"交响曲"`）**：
    - 转义双引号拼接为安全的 FTS5 短语查询 `'"tok1" "tok2"'`，直查 `search_docs_fts MATCH ?` 并以 `bm25(search_docs_fts, 10.0, 4.0, 1.0)` 排序。
  - **路径 B（含 1～2 字短词，如 `"马勒"`、`"巴赫"`、`"夜"`、`"cd"`）**：
    - 因 FTS5 `trigram` 最小索引单元为 3 字符，1～2 字 `MATCH` 必返回空。自动路由至窄表 `search_docs_meta` 执行参数化 `LIKE '%escaped%' ESCAPE '!'`（所有词项 `AND` 组合），并用 SQL `CASE` 手工加权（`title_norm = q` 权重 100 > `title_norm LIKE 'q%'` 权重 60 > `title_norm LIKE '%q%'` 权重 30 > `subtitle_norm` 权重 10）。
- **来源范围过滤**：所有查询统一附加 `source_type` 条件：
  - `personal` → `source_type IN ('local', 'remote_personal')`
  - `non_personal` → `source_type = 'third_party'`（V1.0 恒返回空，严格满足不产生结果规则）
  - `all` → 不限
- **分组首屏与分页**：单次检索并发在 `readPool` 执行 5 组 `LIMIT 5` 聚合（顺序严格固定：专辑 → 曲目 → 人物与团体 → 风格 → 歌单），点「查看全部」进入单组 `LIMIT 50 OFFSET ?` 分页；点曲目起播时按当前查询条件一次性拉取全部匹配 `track_id` 构建完整播放上下文。
- **可重建性**：`search_docs_meta` 与 `search_docs_fts` 为纯派生表；支持随时事务化全量重建，且在 `search_docs_meta` 写入时由 Drift DAO 同步触发对应 FTS5 `INSERT/DELETE`，不依赖隐式触发器黑盒，便于单测审计。

### 6.4 Drift 并发模型、事务、iOS 锁屏与 `0xdead10cc` 防护

1. **连接拓扑**：`NativeDatabase.createInBackground(dbFile, readPool: 2, setup: ...)`
   - **1 个 Write Isolate**：串行承接全部写事务（扫描 50 条批提交、用户收藏/改名、历史写入、播放态节流落盘），杜绝写写冲突。
   - **2 个 Read Isolates**：并发服务 120 Hz UI 列表滚动、`watch()` 响应式流、实时搜索与过滤，不被后台扫描写事务阻塞。
2. **连接初始化 PRAGMA 配置**（结合 P1-T3 实测与 iOS WAL 工程实践）：
   ```sql
   PRAGMA journal_mode = WAL;          -- 持久化于库头，读写并发
   PRAGMA foreign_keys = ON;           -- 每连接强制开启外键完整性
   PRAGMA synchronous = NORMAL;        -- WAL 模式下安全且大幅降低闪存写放大
   PRAGMA busy_timeout = 5000;         -- 5 秒等待防瞬时锁争用
   PRAGMA cache_size = -16000;         -- 16 MB 页缓存，加速万首筛选与短词检索
   PRAGMA temp_store = MEMORY;         -- 临时排序表走内存
   PRAGMA mmap_size = 67108864;        -- 保守 64 MB 内存映射，避免 iOS Jetsam 风险 [待验证事项]
   ```
3. **iOS 锁屏持续读取与 `0xdead10cc` 防护**：
   - 数据库位于应用私有 `Library/Application Support/Fidelune/`（不放 App Group，不放 `Documents/`），建库与每次迁移后由 Swift 强制确保 `.sqlite`、`.-wal`、`.-shm` 三文件保护属性均为 `FileProtectionType.completeUntilFirstUserAuthentication`（P1-T3 `FT-06` 已在真机锁屏 20.6 s 密码态实测通过 `[已验证结论]`）。
   - **退后台零持锁协议**：收到 iOS `willResignActive` / `didEnterBackground` 时，Swift 立即调用 `UIApplication.beginBackgroundTask` 并通知 Dart → Dart 立即暂停启动新扫描批次、等待当前 `≤ 50` 条微事务提交结束、落盘最新 `playback_state`、执行 `PRAGMA wal_checkpoint(PASSIVE); PRAGMA optimize;` → 通知 Swift 结束后台任务。确保进程进入 Suspended 时持有 **0 活跃写锁**，彻底规避 iOS RunningBoard `0xdead10cc` 查杀。

### 6.5 Drift 迁移与验证策略 `[设计推断]`

- 采用 Drift 官方 **`drift_dev make-migrations` + `stepByStep` + `SchemaVerifier`** 标准化流程：
  1. 每次 Schema 冻结前生成 `drift_schemas/drift_schema_vN.json` 纳入 Git 版本管理；
  2. 通过生成的 `stepByStep(from1To2: ..., from2To3: ...)` 编写强类型增量迁移；
  3. 在升级事务执行前，先将原 `library.sqlite`（先做 `wal_checkpoint(TRUNCATE)`）安全拷贝至 `tmp/fidelune-work/pre_migrate_vN.sqlite`；升级成功即删备份，升级抛异常则自动恢复旧库并向用户展示错误与诊断入口；
  4. 派生全文索引（`search_docs_fts`）若结构变更，直接 `DROP + CREATE + rebuildSearchIndex()`，不写脆弱的虚拟表增量 DDL；
  5. Windows CI 中使用 `SchemaVerifier` 自动覆盖全历史版本链（`v1 → vLatest`）及夹具数据保真回归。

### 6.6 歌单批量拖放调序数据结构与单步撤销 `[设计推断]`

针对 P2-T1/P2-T2 歌单多选动态收束、整组拖放插入与撤销交互（含百首以上分散收藏曲目聚合场景）：
- **步长 1024 稀疏整型 `sort_order`**：初始插入按 `1024, 2048, 3072, ...` 分配。
- **整组插入算法（设为移动 $k$ 首已选曲目至目标间隙 `(prevRank, nextRank)`，保持组内原相对顺序）**：
  - 若 `nextRank - prevRank >= k + 1`：均匀切分空隙，**仅更新被移动的 $k$ 行**（$O(k)$ 写操作，极快！）。
  - 若空隙不足（例如连续多次在同一缝隙插入）：单事务对整张歌单重排为密集步长 `1024, 2048, ...`（对 2,000 首曲目单事务执行 < 5 ms）。
- **单步撤销**：移动提交前在内存保留 `LastReorderUndo(playlistId, snapshotOfMovedOrAllItems)`；用户点击轻提示「撤销」时在单事务内恢复原 `sort_order`；退出编辑页或开始新一次移动时释放撤销快照。

### 6.7 可重建缓存分级架构与自动回收策略（256 MB～8 GB）`[设计推断]`

严格界定缓存仅限可重建图片与临时工作区，**与原始音乐、索引、收藏、歌单、分类、自设专辑、纠错标记、恢复记录物理彻底隔离**：

1. **双规格按需封面缓存（避免扫描期爆空间与耗电）**：
   - **`artwork_thumb_512`**（`Library/Caches/Fidelune/artwork/thumb_512/<sha256>.jpg`，最大边 512 px，JPEG 0.82，单张约 50～150 KB `[已验证结论]`）：扫描入库时按 `artwork_sha256` 去重生成，服务 2/3/5 列专辑墙、歌单四宫格与迷你播放器。
   - **`artwork_detail_1200`**（`Library/Caches/Fidelune/artwork/detail_1200/<sha256>.jpg`，最大边 1200 px，JPEG 0.88）：**不在扫描期生成**，仅在用户首次打开某专辑详情或完整播放页时按需懒生成并缓存，点击查看大图直接读取原文件内嵌封面流式解码。
   - **ImageIO 安全防炸弹**：原生侧生成缩略图前用 `CGImageSourceCopyPropertiesAtIndex` 检查原图尺寸与体积（拒绝超 25 MB 或异常像素维度损坏图），防止 OOM。
2. **水位线 LRU 自动回收**：
   - 用户可在设置「文件与存储」调整上限 `cache_limit_mb`（范围 `256 MB ～ 8192 MB`，推荐默认 `1024 MB`）。
   - 每次写入新缓存或应用退后台空闲时检查 `SUM(cache_entries.size_bytes)`：若超过 `100%` 上限，在后台低优先级队列按 `last_accessed_at_ms ASC` 逐批删除最久未访问文件（跳过当前播放曲目及当前浏览专辑的 `artwork_sha256`），直至降至 `85%` 低水位，避免在阈值附近反复抖动。
   - 若用户调低上限至低于当前占用，立即触发一次异步回收至新上限的 `85%`。
3. **一键清理与存储统计**：
   - **一键清理**：删除 `Library/Caches/Fidelune/` 全部子文件 + `tmp/fidelune-work/` 全部子文件 + `DELETE FROM cache_entries`，重建空目录及保护属性。清理后 UI 遇到缺失缩略图自动按 `artwork_sha256` 懒重建。
   - **三桶空间可视化**：由 Swift `measureStorageBreakdown()` 分别统计：
     1. 原始音乐（`Documents/Music/`）
     2. 曲库与组织数据（`Library/Application Support/Fidelune/`）
     3. 可清理缓存（`Library/Caches/Fidelune/` + `tmp/fidelune-work/`）

---

## 7. 备份格式、版本兼容、恢复预检、防重复及失败回滚

严格遵循 `V1_PRODUCT_RULES.md` M2.4 与 `UX_INTERACTION_SPEC.md` 备份边界：**仅迁移收藏（整张专辑收藏 + 单曲收藏及顺序）与自定义歌单（含自定义顺序）；原始音乐经 iOS「文件」App 单独导出；分类、自设专辑、纠错记录、恢复记录、播放历史不纳入本项备份**。

### 7.1 备份文件格式契约（`.fidelune-backup.json`）`[设计推断]`

选择**自描述、版本化、带 SHA-256 完整性校验的 UTF-8 JSON**（单文件 10,000 条记录约 2～3.5 MB，人类可读、无二进制协议维护成本、跨未来 Android/Windows 零门槛）：

```json
{
  "format": "fidelune.portable_backup",
  "schema_version": 1,
  "min_supported_reader_version": 1,
  "backup_id": "9f3b1e2a-4d7c-4f9e-9b2a-1c8e7d6a5b4c",
  "export_scope": "all_portable",
  "exported_at": "2026-12-18T04:00:00Z",
  "app_version": "1.0.0+1",
  "root_anchor": "Music/",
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
            "partial_content_hash": "e3b0c442...",
            "full_content_hash": null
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
        "partial_content_hash": "e3b0c442...",
        "full_content_hash": null,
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

- **支持的导出模式（`export_scope`）**：
  - `"favorites"`：仅设置页「导出收藏」（含 `favorite_albums` + `favorite_tracks`）；
  - `"single_playlist"`：自定义歌单菜单「导出歌单」（`playlists` 含 1 项）；
  - `"playlists"`：设置页「导出歌单」（全部自定义歌单）；
  - `"all_portable"`：预留合并导出。
- **规范化签名规则**：`content_sha256` 对 `payload` 执行确定性 Canonical JSON 序列化（对象键按 UTF-16/ASCII 字典序排列、无额外空格缩进、UTF-8 编码）后计算 SHA-256。既防御文件截断/损坏/篡改，又作为防重复恢复的内容级指纹。

### 7.2 版本兼容策略矩阵 `[设计推断]`

| 场景 | 条件 | 系统处理策略 |
| --- | --- | --- |
| **同版本** | `schema_version == 1` | 直接解析并校验必填字段与 `content_sha256`。 |
| **旧备份向后兼容** | `schema_version < CURRENT_SCHEMA`（未来 v2+ 读 v1） | 经纯函数 `BackupUpgrader` 链式升级 `v1 → v2 → ...` 后进入统一恢复管线，永久保障老备份可读。 |
| **新备份前向兼容** | `schema_version > CURRENT_SCHEMA` 且 `min_supported_reader_version <= CURRENT_SCHEMA` | 允许读取当前版本认识的字段、安全忽略未知扩展键，并在预检顶部提示「部分新版本字段已忽略」。 |
| **不兼容高版本** | `min_supported_reader_version > CURRENT_SCHEMA` | 预检直接拒绝（`BACKUP_VERSION_UNSUPPORTED`），提示「请升级 Fidelune 后再恢复此备份」。 |
| **损坏/非法路径** | 非法 JSON、`format` 不符、`content_sha256` 校验失败、或含 `/`/`..` 路径穿越 | 预检直接拒绝（`BACKUP_CORRUPTED`），0 数据库触碰。 |

### 7.3 恢复预检（Dry-Run）、防重复、重关联与原子回滚流程

```mermaid
flowchart TD
    Pick["用户选择 .fidelune-backup.json"] --> Parse["阶段 1: 语法 / 版本 / 路径安全 / content_sha256 校验"]
    Parse -->|"失败"| RejectCorrupt["拦截: 损坏或不兼容备份 (0 写库)"]
    Parse -->|"通过"| Dedup{"阶段 2: 双层防重复检查\nbackup_id 或 content_sha256 曾恢复?\n或全部对象均已存在?"}
    Dedup -->|"命中重复"| RejectDup["拦截: 不允许重复恢复 (0 写库)"]
    Dedup -->|"通过"| Reassoc["阶段 3: 只读 Dry-Run 预检\n三级文件重关联 + 同类名称冲突检测"]
    Reassoc --> Report["展示恢复预检报告\n精确命中 / 路径变更重关联 / 缺失将灰显 / 歧义待定 / 重名冲突"]
    Report -->|"存在未解决的歌单重名或歧义"| Resolve["用户逐项处理:\n重名→改待恢复名或改现有名或跳过\n歧义→指定目标或跳过"]
    Resolve --> Report
    Report -->|"全部冲突已解且用户点确认"| TxBegin["阶段 4: BEGIN IMMEDIATE 单事务原子提交"]
    TxBegin --> WriteAll["1. 执行现有歌单改名 (如有)\n2. 创建缺失文件的灰显占位索引\n3. 写入新歌单与曲目顺序\n4. 补入单曲与整张收藏\n5. 增量更新 FTS5\n6. 写入 backup_restore_history"]
    WriteAll -->|"任一步骤异常 / 中断 / 强杀"| Rollback["SQLite WAL 100% 自动回滚\n恢复至操作前完好状态"]
    WriteAll -->|"COMMIT 成功"| Done["恢复完成并展示结果摘要"]
```

#### 关键一致性细节拆解 `[设计推断]`

1. **双层防重复恢复（落实 M2.4「不允许重复恢复」）**：
   - **第一层（备份级硬拦截）**：查询 `backup_restore_history`，若 `backup_id` 相同 **或** `content_sha256` 相同（防止用户改名复制同一备份文件再次导入），预检直接拦截并提示「此备份已恢复过，不可重复恢复」。
   - **第二层（对象级防重写入）**：即使通过重新导出获得了新的 `backup_id` 与 `content_sha256`：
     - 收藏（`album_favorites` / `sys_favorites`）按集合幂等核对：已收藏条目标记为「已在收藏中（跳过）」，不产生重复行；若整份仅收藏备份的**全部**条目均已在收藏中，则拦截提示「所有收藏均已存在，无需重复恢复」；
     - 自定义歌单若与现有歌单同名，必触发名称冲突决策（绝不静默覆盖、合并或生成同名副本）。
2. **三级备份文件重新关联算法（可验证保守匹配）**：
   - **Level 1（原相对路径精确命中）**：`source_uri == ref.relative_path` AND `status == 'active'` AND `file_size_bytes == ref.file_size_bytes` AND `partial_content_hash == ref.partial_content_hash`（若 `is_cue_track == true` 同步核对 `cue_track_no` + `start_frame` + `end_frame`）→ **`exact_match`**。
   - **Level 2（路径变化可靠重关联）**：原路径未命中时，在当前活跃文件中查 `file_size_bytes == ref.file_size_bytes AND partial_content_hash == ref.partial_content_hash`（若为 CUE 轨则要求目标亦为匹配帧区间的 CUE 轨）：
     - 唯一命中（`count == 1`）→ **`relocated_match`**（预检清晰标注旧路径 → 新路径）；
     - 多候选（`count > 1`）→ 若备份与本地候选均有 `full_content_hash`，升级比对 `full_content_hash`；若仍 `> 1` → 标记 **`ambiguous`**，由用户在预检列表手动选择目标或跳过，绝不猜盲关联！
   - **Level 3（找不到原文件）**：0 匹配 → 标记 **`missing_file`**。按 M2.4 已确认规则：恢复时为该条目创建状态为 `missing_file` 的占位 `physical_files`（挂接占位 `albums` / `tracks`，不污染正常曲库）并写入对应歌单或收藏，UI 灰显保留索引供用户主动清理；**若用户后续把原文件拷回 `Documents/Music/`，下次增量扫描会经 Stage A.5 Tier 2 自动重绑使其无缝恢复可用！**
   - **整张专辑收藏（`favorite_albums`）恢复关联**：优先按 `origin_key` 精确命中现有活跃原生专辑；若目录改名导致 `origin_key` 未命中，则通过 `anchor_tracks` 中已成功重关联的曲目反查其当前 `native_album_id`（仅当全部命中 `anchor_tracks` 指向唯一同一张原生专辑时才可靠关联，否则标为未命中提示）。
3. **同类对象名称冲突解决**：
   - 检测待恢复自定义歌单与现有自定义歌单（及系统保留名「收藏」「播放历史」）是否 `name_norm` 冲突，以及待恢复列表内部是否重名。
   - 预检界面为每组冲突提供三选一：**「重命名待恢复歌单」** / **「重命名现有歌单」** / **「跳过此歌单」**，实时校验新名无冲突后才启用「确认恢复」。
4. **单事务原子性与失败回滚**：
   - 所有校验、用户冲突决策与占位对象构建均在事务外只读完成；确认后在**单个 `BEGIN IMMEDIATE ... COMMIT` SQLite 写事务**内完成全部写库，随后执行一次 `PRAGMA wal_checkpoint(PASSIVE)`。
   - 若写入中途发生磁盘满、约束违背、应用闪退或系统强杀，SQLite WAL 原子提交保障数据库 **100% 回到操作前状态**，零残留、零半截歌单。

---

## 8. 与既有规格及质量标准的交叉检查

为确保本提案无关键遗漏或内部矛盾，逐项对照仓库既有冻结规范与红线完成自检：

| 核对维度 | 既定基线要求 | 本提案落地核验 | 状态 |
| --- | --- | --- | :---: |
| **全局红线：纯客户端/无账号/无音效/无社交** | 无自建后端、无 Fidelune 账号、无 PEQ/混响、无社交、无独立临时队列 | 全本地单库 SQLite，播放严格基于冻结上下文快照，零服务端/队列/音效表 | **一致** |
| **全局红线：原件只读与安全删除** | 扫描/纠错/移除不改原件与标签；删除原件须独立入口+显眼警告+二次确认；CUE 互转须逐样值校验后互斥删旧 | 仅通过只读 C ABI 解析；五类操作语义矩阵严格分离；CUE 采用三段式校验+`pending_file_cleanups` 兜底 | **一致** |
| **P2-T3 `B1` 资料库收录** | 仅收录整张收藏或至少一首单曲收藏的专辑，固定按最近收藏倒序，仅播放/加普通歌单不收录 | `album_favorites` ∪ `sys_favorites` 严格驱动首页查询；`play_history` 与普通歌单完全解耦 | **一致** |
| **P2-T3 `B2` 发现页** | 本地重新发现/最近添加/尚未聆听/风格探索，轻量本地统计，500 条历史独立保留 | `albums.added_at_ms`、`tracks.has_ever_played`、`categories(genre)` 与独立 `play_history(<=500)` 完整支撑 | **一致** |
| **P2-T3 `B3` & `B3-4` 分类优先** | 首次自动识别+手动添加，文件夹仅建议需确认；分类结果不叠加收藏过滤 | `categories` + `track_categories(is_excluded)` + `folder_category_suggestions`；分类查询不关联收藏表 | **一致** |
| **P2-T3 `B4` 迷你播放器** | 有当前曲目显示，无下一首，星标同步单曲收藏，重开恢复保持暂停 | `playback_state` + `Drift Stream` 跨入口实时同步单曲收藏与当前曲目 | **一致** |
| **P2-T3 `B5` 收藏/移除/目录** | 整张与单曲独立；移除仅整张专辑并清其全部收藏；文件夹移动/重命名真实修改物理目录 | 分表存储收藏；移除整张事务联动清理；应用内移动/重命名先改物理目录再单事务前缀级联更新 | **一致** |
| **P2-T3 `B6` 音源徽标** | CD = 44.1 kHz 且 16-bit；Hi-Res = >44.1 kHz 或 >16-bit；混合专辑并列显示 | `tracks.audio_badge` + `albums.badge_flags` 位掩码（1/2/3）精确表达 | **一致** |
| **方案 B 纠错与限期恢复** | 持久纠错防重扫回流；独立可搜索恢复记录 7/30/90/180 天默认 30 天，按原始删除时间重算；均独立于缓存 | `correction_rules` + `recovery_records` 物理分表置于 `Application Support`，彻底独立于 `Caches` | **一致** |
| **G1 技术栈 & P1-T3 实测边界** | Flutter/Dart + Swift/C + Pigeon + SQLite/Drift + TagLib/FFmpeg/uchardet；单一 `Documents/Music/` 排除 iCloud 备份 | 单写入者 Drift 后台隔离连接；`completeUntilFirstUserAuthentication` 保护 + 退后台零持锁防 `0xdead10cc` | **一致** |
| **质量标准（`QUALITY_BENCHMARKS.md`）** | 冷启动 ≤ 1.5 s、切页 ≤ 100 ms、搜索 ≤ 100 ms、万首首扫 ≤ 60 s、无变重扫 0 解析、播放优先 | ReadPool 2 读分离、FTS5+窄表回退、封面 512/1200 分级懒解码、播放态扫描并发降档至 1 | **一致（数值待实测）** |

---

## 9. 需要项目负责人审阅或决策的事项

以下事项集中梳理了本方案中存在实质工程取舍、或与 `FUNCTIONAL_UI_DESIGN.md` §13 联动且需要项目负责人拍板的细则，建议在 `G2` 冻结前逐项确认：

### 9.1 架构与技术取舍（供评审拍板）

| 编号 | 决策主题 | 推荐方案 | 备选方案及取舍说明 |
| :---: | --- | --- | --- |
| **D-1** | **只读解析（FFmpeg 规格 / TagLib / uchardet）跨语言调用方式** | **Dart Worker Isolate 经 `dart:ffi` 直调薄 C ABI**（同时保留 `MetadataProbeGateway` 抽象接口） | 备选：全量经 Pigeon 由 Swift 批量调用。推荐方案可消除万首扫描主线程序列化开销且 100% 复用至未来 Android/Windows；若 P3-T2 遇到 iOS 符号链接障碍可无缝回退至备选。 |
| **D-2** | **SQLite 二进制来源（FTS5 Trigram 保障）** | **引入 `sqlite3_flutter_libs` 同捆现代 SQLite**（IPA 压缩增量约 300～700 KB） | 备选：依赖 iOS 系统 `libsqlite3`。因 iOS 系统版本对 FTS5 `trigram` 分词器支持不可保证，同捆方案是保障中日文全文检索零崩溃的务实选择。 |
| **D-3** | **Content Identity 存储形态** | **内聚于 `physical_files` 字段组 + 复合索引**（领域层保持正交值对象） | 备选：拆分独立 `audio_contents` 表。内聚方案减少热路径 JOIN 与孤儿清理复杂度，契合个人本地首版；未来 C 类跨来源同曲识别可通过新增映射表无损演进。 |
| **D-4** | **本地备份文件格式与扩展名** | **版本化 UTF-8 JSON，扩展名 `.fidelune-backup.json`**（含 `backup_id` 与 Canonical `content_sha256`） | 备选：ZIP 压缩包或二进制格式。纯 JSON 透明易排查、万首规模仅 2～3.5 MB、零解压复杂度。 |

### 9.2 需在 G2 同步冻结的产品/数据语义细则（衔接 P2-T3 §13）

| 编号 | 细则问题（来源） | 本提案默认推荐口径（数据模型已兼容切换） | 影响范围 |
| :---: | --- | --- | --- |
| **P-1** | **资料库专辑首页「最近收藏倒序」时间口径**（P2-T3 §13） | 推荐：`effective_fav_time = MAX(album_favorites.favorited_at_ms, MAX(该专辑当前有效单曲收藏的 added_at_ms))`。取消最近一颗星后自然回退至剩余最大收藏时间；同一时间按 `album_id` 稳定次序。 | 首页查询 SQL |
| **P-2** | **有损格式（MP3/AAC/Opus，采样率 48 kHz 但无有效位深）的 B6 音源徽标判定** | 推荐：**仅无损 PCM 且同时具备有效 `sample_rate > 0` 与 `bit_depth > 0` 时参与 CD / Hi-Res 判定**；有损格式 `bit_depth = NULL`，归为信息不足不显示徽标（避免 48 kHz Opus/MP3 被误标为 Hi-Res）。 | `computeTrackBadge()` |
| **P-3** | **多碟专辑分文件夹存放（如 `AlbumX/CD1/` + `AlbumX/CD2/`）的原生建专规则** | 推荐二选一请拍板：**选项 A（绝对保守）**：严格按各自子目录独立建专，绝不跨目录合并；**选项 B（受控同父分碟归并）**：仅当同级父目录非根、子目录名匹配 `^CD\s*\d+$`/`^Disc\s*\d+$` 且去掉分碟后缀的 `ALBUM` 标签完全一致时合为一张多碟专辑。本提案默认倾向 **选项 A** 以严守不自动合并红线（同目录内多碟靠 `DISCNUMBER` 天然分组为 CD 1/CD 2）。 | `albums.origin_key` 生成规则 |
| **P-4** | **播放历史超过 500 条或手动清空后，发现页「尚未聆听」如何判定**（P2-T3 §13） | 推荐：以 `tracks.has_ever_played` 持久化位为准（首次成功起播置 1），**不受 500 条滚动淘汰影响**；且建议手动清空「播放历史」仅清空历史列表、**不重置** `has_ever_played`（避免清空历史后老曲库全部变回「尚未聆听」）。 | 发现页「尚未聆听」查询 |
| **P-5** | **限期恢复一张曾「从曲库移除」的专辑时，是否恢复移除前被联动取消的收藏状态？** | 推荐：**仅恢复专辑与曲目的曲库索引，不自动恢复旧收藏**（符合移除时已明确取消收藏的语义，避免恢复后意外改变当前收藏列表）。快照仍可保留轻量信息以便后续确认。 | `CorrectionRecoveryService` |
| **P-6** | **「从曲库移除整张专辑」时，该专辑曲目若存在于用户的普通自定义歌单中如何处理？** | 推荐：因曲目索引已从曲库移除，在普通自定义歌单中**同步隐藏/不可播（或提示已移除）**，并在恢复该专辑或「重新加入曲库」后恢复可见；保留歌单条目不直接销毁，防止用户误移后丢歌单编排。 | `album` 移除事务逻辑 |
| **P-7** | **专辑详情在「仅收藏曲目」折叠视图下，头部音源徽标按整张还是展示子集计算？**（P2-T3 §13） | 推荐：**与头部曲目数/总时长保持一致，按当前展示子集动态计算**（折叠看 2 首 CD 曲显示 `[CD]`，展开整张含 Hi-Res 曲同步变为 `[CD] [Hi-Res]`）。Schema 已可 O(1) 同时支持两种口径。 | 专辑详情头部聚合查询 |
| **P-8** | **网格列数（2/3/5 列）是否随冷启动重置或跨启动记忆？** | 按 P2-T2/P2-T3 规则，冷启动重置浏览临时态（默认 2 列）；若负责人希望保留用户偏好的默认网格密度，可作为 1 条键存入 `app_settings`。 | `app_settings` |

### 9.3 后续阶段必须实测验证的技术清单（`[待验证事项]`）

| 归属阶段 | 待验证事项 | 验收门槛 |
| :---: | --- | --- |
| **阶段 3 (`P3-T1/T2`)** | `sqlite3_flutter_libs` 在 iOS Release 包中的 FTS5 `trigram` 可用性与二进制增量实测 | 真机成功创建 Trigram 表并查询通过；确认增量可控 |
| **阶段 3 (`P3-T2`)** | `FideluneMetadata`（TagLib 2.3.2 + uchardet 0.0.8）与 FFmpeg 规格探测的 `dart:ffi` 集成与坏文件压测 | 真实多格式/畸形标签/四字节 GB18030 样本无崩溃；准确提取有效位深与 CUE 精确 PCM 帧数 |
| **阶段 3 (`P3-T2/T3`)** | iOS 退后台 `beginBackgroundTask` + `wal_checkpoint(PASSIVE)` 实测，核验长时锁屏与高频前后台切换零 `0xdead10cc` | 真机崩溃回收 `.ips` 中无 `0xdead10cc` 记录；锁屏续播读取 100% 成功 |
| **阶段 4 (`P4-T4/T6`)** | 外部歌词编码自动识别与回退实测（UTF-8 / UTF-16 / GB18030 / Shift-JIS / Big5）；备份损坏、重名、歧义、重复与中途断电/异常回滚全量回归 | 损坏/重复 100% 拦截；失败回滚 0 脏数据；重关联 0 误绑 |
| **阶段 5 (`P5-T2/T3`)** | 10,000 首标准曲库与 50,000 首压力曲库真机基准（冷启动、首扫、无变重扫、FTS5 与 1～2 字 CJK 短词回退耗时、64 MB `mmap_size` 内存趋势、缓存 LRU 回收与 4 小时混合播放） | 逐项对照 `QUALITY_BENCHMARKS.md` 达标并记录实测校准值 |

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

### 外部官方文档与成熟开源工程参考

1. **Drift 官方文档 — Background Isolates, WAL & ReadPool**：<https://drift.simonbinder.eu/platforms/vm/#background-isolates>
2. **Drift 官方文档 — Step-by-Step Migrations & SchemaVerifier**：<https://drift.simonbinder.eu/migrations/step_by_step/> · <https://drift.simonbinder.eu/migrations/tests/>
3. **SQLite 官方文档 — Write-Ahead Logging (WAL) & PRAGMA**：<https://www.sqlite.org/wal.html> · <https://www.sqlite.org/pragma.html>
4. **SQLite 官方文档 — FTS5 Extension & Trigram Tokenizer**：<https://www.sqlite.org/fts5.html#the_trigram_tokenizer>
5. **sqlite3.dart / `sqlite3_flutter_libs`（simolus3）**：<https://github.com/simolus3/sqlite3.dart>（iOS 同捆 SQLite 与默认 `SQLITE_ENABLE_FTS5` 配置）
6. **Flutter Pigeon 官方包与流式事件通道文档**：<https://pub.dev/packages/pigeon> · <https://docs.flutter.dev/platform-integration/platform-channels>
7. **Apple Developer — File Protection (`completeUntilFirstUserAuthentication`) & Background Tasks**：<https://developer.apple.com/documentation/foundation/fileprotectiontype> · <https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(withname:expirationhandler:)>
8. **Navidrome 开源音乐服务器 — 增量扫描与多值关系模型设计参考**：<https://github.com/navidrome/navidrome/tree/master/scanner>
9. **TagLib 官方文档（PropertyMap / StringHandler / Read-only API）**：<https://taglib.org/api/>

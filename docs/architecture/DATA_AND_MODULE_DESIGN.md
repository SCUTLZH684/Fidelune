# Fidelune V1.0 轻量化客户端架构与索引持久化设计

2026-12-20 · P2-T4 正式归档 · 2026-12-21 同步 G2-M1～M4 · G2 `APPROVED`，架构与数据契约已冻结

本文是后续开发的**正式架构与数据契约**，取代 [V2.1 提案](P2_T4_DESIGN_PROPOSAL.md)（`d20a6a5`，仅供追溯）。能力边界以 [G1](TECH_STACK_DECISION.md) 和[首版范围](../specs/V1_SCOPE_MATRIX.md)为准。[产品规则](../specs/V1_PRODUCT_RULES.md)、[交互规范](../specs/UX_INTERACTION_SPEC.md)和[功能设计](../../design/P2-T3/FUNCTIONAL_UI_DESIGN.md)承接[P2-T4 决策](https://chatgpt.com/share/6b278b67-66cc-83ee-b81e-63bb8b2297ad)。本轮变更见[G2 修订记录](../reviews/G2_REMEDIATION.md)。杉菜水姬艺术版 V3.2 保持冻结。本文定义行为和存储不变量，正式工程、构建参数与设备表现仍需按 §9 验证。

## 1. 模块和平台边界

| 边界 | 输入、职责与输出 |
| --- | --- |
| Flutter 呈现 | `app/` 管四栈导航、主题模式和首次引导。`features/` 按发现、音源、资料库、播放器、搜索、设置组织。Riverpod 编排瞬态，订阅已提交的 Drift Stream，UI 不操作文件或 SQL。 |
| 来源与文件 | `platform/` 封装 Swift 沙盒、选择器、监听、生命周期与文件变更。首版只有 local，预留 source_type / source_uri，不接其他来源。 |
| 解析与扫描 | `domain/scanner` 计算增量和匹配计划。**D1** 系统能力走 Pigeon，Worker Isolate 经 `dart:ffi` 薄 C ABI 调 FFmpeg 探测、TagLib 只读标签与封面、uchardet 识别编码。MetadataProbeGateway 可回退 Swift 批量 Pigeon。缓冲区由分配端释放。 |
| 组织与持久化 | 纯 Dart 管四维身份、纠错、文件作业、搜索、歌词与备份。**D2** `data/db/` 使用 drift、drift_flutter 和 package:sqlite3 3.x Build Hooks，显式指定私有库路径，不加 sqlite3_flutter_libs。单一 Drift 实例、一个写 Isolate、受控短读池。Swift/C 不直连数据库。 |
| 播放 | Dart 冻结上下文、处理命令与事实。Swift 实现可替换的 AudioPlaybackBackend，管理 AVAudioSession、AudioUnit、路由和系统播控。沿用 G1 LGPL 裁剪版 libmpv + FFmpeg、C 渲染保护门，实时线程不做跨桥、SQL 或文件整理。 |

### 存储布局

- `Documents/Music/` 唯一媒体根，含用户音频、CUE、歌词、LOG、封面及目录占位说明。系统「文件」可见，默认排除整机 iCloud 备份。扫描和逻辑操作只读。普通导入导出经「文件」，不保存外部目录书签。
- `Library/Application Support/Fidelune/` 保存 `library.sqlite` 及配套文件、受控诊断、`imported_lyrics/`。私有库、配套文件和持久作业目录采用 `completeUntilFirstUserAuthentication`，首次解锁前不假定可读。`delete_staging/`、`cue_staging/`、`migration_staging/` 按操作隔离、排除备份，不参与清缓存。容器随删除 App 丢失。
- `Library/Caches/Fidelune/artwork/` 仅存可重建图像。`tmp/fidelune-work/jobs/<id>/` 仅放可丢弃中间产物或临时导出。唯一原件、恢复所需副本及已登记待发布输出不得依赖 tmp。

### 类型化桥接

| 接口名称 | 类型 | 核心方法 / 事件 | 线程与流控约束 |
| --- | --- | --- | --- |
| **`PlaybackHostApi`** | `@HostApi` | `loadTrack(PlayRequest)`（含单调 `loadSeq` 与唯一 `playbackToken`）、`enqueueGaplessNext(PlayRequest)`（含预分配 `nextLoadSeq` 与 `nextToken`）、`clearGaplessNext(expectedToken)`、`play()`、`pause()`、`seek(positionMs)`、`stop(expectedSeq, expectedToken)`、`setOutputPolicy(internalPolicy)`、`setResumeCheckpointConfig(enabled)`、`updateNowPlayingMeta(meta)`、`presentSystemOutputPicker()`、`getPlaybackSnapshot()` | Swift 串行音频控制队列执行。实时 PCM 严格留在 C/AudioUnit 线程。 |
| **`PlaybackEventApi`** | `@FlutterApi` / `@EventChannelApi` | **状态控制类事件（严守 `loadSeq` 门控）**：`onUiPositionTick(loadSeq, posMs, durMs)`（~250 ms，仅前台亮屏）、`onProgressCheckpoint(loadSeq, token, trackId, posMs)`（5 s 前台 / 15 s 后台）、`onGaplessTransitioned(fromSeq, toSeq, toToken)`、`onTrackEnded(loadSeq, token, trackId, reason)`、`onPlaybackStateChanged(loadSeq, state)`、`onOutputMismatchProtected(loadSeq, info)`、`onPlaybackError(loadSeq, token, trackId, code, detail)`、`onRouteChanged(info)`、`onRemoteCommand(cmd)`。<br/>**已发生事实类事件（允许迟到，按 `playbackToken` 幂等落库）**：`onRenderConfirmed(loadSeq, token, trackId, startedAtMs)`、`onCompletionThresholdReached(loadSeq, token, trackId, reachedAtMs)`、`ackFact(token, kind)`（Host）与 `onTokenClosed(token, finalFlags)` | 严格分离控制流与事实流：旧曲控制事件被 `loadSeq` 丢弃不污染新曲。迟到的起播与 80% 事实按 §6 处理。 |
| **`SandboxFileHostApi`** | `@HostApi` + `@EventChannelApi` | `initializeSandboxLayout()`、`streamMusicDirectorySnapshot(chunkSize: 200)`、`movePhysicalFile(opId, srcRel, dstRel, expected)`、`moveOrRenameFolder(opId, srcRel, dstRel, manifest)`、`stageDeleteToAppSupport(srcRel, opId, entryId, expected)`、`restoreStagedDelete(opId, entryId, dstRel, expected)`、`unlinkVerifiedStage(opId, entryId, expectedSize, expectedFullHash)`、`inspectFileIdentity(relPath)`、`generateArtworkThumbnail(relPath, sha256, maxPx)`、`clearArtworkCacheAndOrphanJobs(activeJobIds)`、`measureStorageBreakdown()`、`shareFile(relPath, expected)`、`exportFileViaPicker(tmpPath, suggestedName)`、`importFileViaPicker(allowedUti)`、`copyImportedLyric(externalTempUrl, destRel)`、`startCueSplit(task)`、`startCueMerge(task)` | I/O 在 Swift `Task(priority: .utility)` 执行。Stage A 每 200 条分块发送带背压。所有删除接口均强制核验文件身份，清理接口仅清理 `Library/Caches/Fidelune/artwork/` 与无租约、无日志引用的 `tmp` 孤儿目录。 |
| **`AppLifecycleHostApi`** | `@HostApi` + `@FlutterApi` | `beginShortBackgroundDrain(name)`、`endShortBackgroundDrain(taskId)`、`setMusicRootWatcherEnabled(bool)`。回调：`onForegroundResumed()`、`onWillEnterBackground()`、`onBackgroundDrainExpiring(taskId)`、`onMusicDirDirtyHint()`、`onProtectedDataAvailabilityChanged(bool)` | 进入后台时协同排空在途读写事务（详见 §7），过期回调取消可中断工作并结束任务。 |

命令携 requestId，长任务另带 runId / opId、分块序号与终态（完成、取消、失败），收件方确认后续发。失败返回类型、可重试性、相对路径和诊断，区分保护锁、权限、空间、冲突、坏格式、输出失配。PlayRequest 另含 trackId、上下文位置、相对路径、文件版本、源规格、半开帧范围和起始偏移，预取同构。入口校验路径和预期版本。系统路由按宿主快照更新，远程命令进入同一控制器。原生比较不透明标识后发会话内比较键，禁止以调试字符串作身份。

输出策略仅供宿主内部协商、检测和保护。首版设置只读，不接收用户音质档位，不保存用户输出策略，不主动重采样或对 PCM 做软件音量衰减。USB 失配保护暂停，蓝牙由系统协商。输出观测独立于音源徽标。

## 2. 身份、归属与内容证据

| 身份 | 持久关系及约束 |
| --- | --- |
| 文件 | `physical_files.file_id` 为本地 UUID，当前可用或已知坏文件同来源同路径至多一个。原路径可另有缺失、替换冲突或物理删除的旧记录。业务移除不改变物理存在态。 |
| 内容 | **D3** ContentIdentity 内聚于文件行，包括精确字节数、技术规格、快筛、整文件 SHA-256 和可选音频证据。相同字节的两个副本仍有两个 file_id。 |
| 专辑 | `albums.album_id` 独立稳定。原生按目录、可信发行分组和专辑标签建候选，整轨按 CUE 来源建候选。自设以实际目录为根。origin_key 用带类型、分段无歧义编码的来源定位信息和必要的实例区分键，不能用标题或路径代替 ID。 |
| 曲目 | `tracks.track_id` 稳定承载组织关系。每曲指向一个物理文件和一个原生专辑。`album_tracks` 视图从唯一的 native_album_id 与自设目录同步表 `album_links` 合成，成员碟曲号统一读 tracks。歌单、分类与上下文只引用曲目。 |

除自增行号、单例和自然键外，新实体使用小写 UUIDv4。时间为 UTC 毫秒，文件修改时间用 ns。路径按 Music 根相对 POSIX 分段、NFC 比较，另存可定位的实际拼写。拒绝绝对路径、空段、点段、NUL、反斜杠、卷前缀、越根及符号链接绕行。根仅可作为目录锚。大小写或规范化碰撞留待处理。名称比较用统一去首尾空白、NFC 与大小写折叠，展示保留原值。

**原生分组（P3 B、P11 A）。** 同一非根专辑目录下 CD1 / Disc 2 等规范兄弟目录，须有一致非空专辑标签、互异且与标签匹配的碟号，并有同一发行证据。核对专辑艺术家、版本、录音者、指挥、年份、发行编号、总碟数等可用字段。冲突、缺关键证据、同名不同录音或版本均分开。保留原碟号和曲号，不跨既有独立专辑自动改组。混放、缺标签且无法定组时隔离候选。已确认移动、改标签优先保留既有关系。不将同路径替换品自动加入旧收藏专辑。多重归属直达原生专辑，在该专辑内隐藏入口。

自设专辑仅随已确认的实际目录递归同步，父子独立重叠。每个有效根一张，目录缺失或身份不明须先核实既有定义。取消与同目录重建见 §5。原生归属只由识别和确证重绑维护。没有手动跨专辑改属接口或顺序覆盖，自由组合、分类和调序走普通歌单及分类关系，逻辑操作不改原件或标签。

### 文件证据与失效

1. `4pt_192k_v1` 对不超过 196608 B 的文件整读，否则依次拼接偏移 0、⌊0.33S⌋、⌊0.66S⌋、S−32768 处的 32、64、64、32 KiB 原文件字节，计算 SHA-256。偏移用精确整数运算。仅作预筛。不同算法不可直接互比。不可读时留空，不伪造摘要。
2. 全文件 SHA-256 证明字节一致。首次扫描不无差别全读。收藏（含整张所有文件）、歌单、手工分类或排除、手动歌词、纠错与其他需保护关联触发单并发低优先补算，播放时让步。导出和重复确证按需补齐。未完成就发生变化时视为缺旧证据。
3. 从同一稳定打开对象读取，读前后及提交前检查对象、版本、路径和属性。变更即提升 revision，作废本代快筛、全量、音频摘要与受影响专辑签名，旧证据保留供比较，不能套给新代。异步回写条件含 file_id 与预期 revision，失配丢弃重扫。无可靠代际证明时，高风险操作重新全读，不能用当前路径回填过去版本。
4. 同路径发生变化（包括只变 mtime）先比较旧、新整文件摘要。相同且对象、轨段及竞争检查通过可刷新属性。不同仅在**旧、新均有可信且一致的独立音频证据**时按 Retag 继承。可用 `audio_digest_v1`，对支持的无损格式按同一无损解码约定，流式哈希带版本、采样率、有效位深、声道布局、准确帧数及完整交织有符号小端有效样值的规范序列，不重采样、不混音。还须确认同一音轨与分段，刷新标签、重算整文件哈希。无旧音频摘要、解码不确定、有损或任一冲突均不能凭规格、帧数、局部哈希或文件 ID 判 Retag。
5. 同路径不能确证时，保留旧代、摘要及全部组织关系，先按 §3 全局匹配，不立即消费新文件或永久定性。未能重绑的被替换旧行标 `replaced_conflict`，旧引用灰显，禁止经旧路径播放、分享或删新文件。临时读失败只挂起。疑似纠错对象不得通过新建绕过拦截。

### APFS 快路径

[资源标识](https://developer.apple.com/documentation/foundation/urlresourcekey/fileresourceidentifierkey)不保证跨系统重启有效。仅同一可证明的挂载卷和连续会话内比较，保守用本次进程实例作会话界限，重启或不确定就失效。[文档标识](https://developer.apple.com/documentation/foundation/urlresourcekey/documentidentifierkey)仅卷内有意义，可跨安全保存，不能证明字节未变。[代际标识](https://developer.apple.com/documentation/foundation/urlresourcekey/generationidentifierkey)在支持卷上可跨重启，但仅对同一对象有意义，目录代际也不覆盖子文件数据改写。

Tier 1 零打开移动须确认同卷同会话连续对象，资源标识双向唯一、两端非空 generation 相等、字节数与 mtime 一致、其余可用证据不冲突。硬链接、多候选、删除再导入、替换、跨卷、恢复、卷重挂载、重装、系统重启、未知会话、能力缺失或可疑复用均降级到 §3 内容验证。目录同理，不能只凭目录 ID 或少量子项重绑整树。普通同路径 stat 快照只用于跳过未见变化的扫描，不能为新关联背书。

## 3. 增量扫描与重关联

**调度。** 校验库与未完日志后才扫描。初建、手动直接进入等待，启动、回前台、进本地页及前台监听提示合并 1500 ms。距上次完整扫描不足 5 s 且无脏标记可跳过自动触发。空闲 → 合并 → 等待文件互斥锁 → 运行 → 空闲。运行中只置一次 pending，完成后 500 ms 跟进。暂停或退后台排空当前短事务，释放锁，保留重跑标记。监听不保证深层或后台通知。

**A 快照。** Swift 枚举目录、文件及伴随项，不打开音频，每 200 项分块。比较路径、大小、mtime、可用身份及代际，另查 CUE、同名歌词、LOG 和外部封面的增删改。未变跳过音频解析和图像解码，含已移除对象及稳定坏文件。保护锁、权限或读取错误须重试，不能固化成坏文件。无法识别的部分路径隔离。只有完整枚举且无影响对应路径的错误、二次检查明确不存在时才进入消失池。中断不得据此判缺失。

**A.5 全局匹配。** 用冻结的旧快照和完整新枚举做计划。先认领同路径确证未变及符合 §2 的连续唯一移动（含连续换位）。仅当无来源、去向竞争且 §2 证据充足时可将改写判为 Retag。同路径出现不同内容不等于原件消失。未认领的两侧一次收齐，不能在枚举途中提交替换。

- D 为未配对旧身份，含确认消失、**旧路径仍在但原身份被挤出**、既有 missing_file 和 replaced_conflict。包括已移除、抑制及 §8 占位，排除 deleted_physical。保留旧代证据。冲突行保留旧版路径、大小和摘要，revision 递增以拒绝过时回写，原证据只作为匹配输入。缺失旧项原位回归也走此流程。
- k 含所有未认领的新对象，包括旧路径的新占用者、待查换位与先前隔离项。已配对对象不可再消费。未变化的其他同内容副本也须检查是否构成未解竞争，不将一个新对象分给多个旧 ID。新项快筛不可读、枚举不全或无法核实影响范围时挂起受影响组，不以缺证据推出唯一。

```text
reserve unchanged pairs and unique continuous Tier 1 pairs
reserve verified same-path rewrites only after excluding competitors
collect unpaired D (including displaced and prior conflicts) and k
for each remaining old file:
    choose bucket by (size, algo, quick), or fallback[size] if quick unavailable/incompatible
    append ID once to bucket.byFull[full] or bucket.unknown
for each bucket b:
    b.protected = any(hasAssets[id] for id in b.unknown)
    freeze each ID list once and assign group keys
for each remaining new file n with size hit:
    b = lookup(size, currentAlgo, quick(n))
    f = fallback[size]                         # empty bucket if absent
    if hasKnown(b) or hasKnown(f):
        h = full(n)                            # once, read failures block affected groups
        append n to newByFull[size,h] with references to b and f
    else if hasUnknown(b) or hasUnknown(f):
        emit references to the two unknown groups and their risk flags
    else: classify n as new
for each (size,h) group g in newByFull:
    known = pair of references to b.byFull[h] and f.byFull[h]
    unknown = pair of references to b.unknown and f.unknown
    if known.count == 1 and g.count == 1 and unknown.count == 0
       and no unresolved competitors and track mapping valid:
        reserve the pair
    else if known.count + unknown.count > 0:
        report g once with shared references and risk flags
    else: classify g as new
validate proposed pairs, segment maps, suppression and all path owners
commit each complete dependency group after rechecks, or defer the whole group
```

同一全量摘要必有相同的本版快筛键。count 取两表预存长度之和，不拼接列表。没有大小命中的新项直接进入新建检查。所有 new 分支都须先通过纠错及占位冲突复核。hasAssets 由一次批量投影生成，包含纠错、恢复、手工关联、收藏、歌单、听过及历史等。缺旧全量摘要不能自动继承，protected 仅影响告警。缺快筛或算法不同的旧对象用同大小的全量索引并入统一终审。只有未知证据的保留共享待定组。含未知竞争者、读失败、多个相同副本或分段有歧义，均不猜测。`scan_issues` 每个不可变 ID 列表只存一次（按 scan_run_id 与 group_key 分组），新项只记组引用，详情按需分页。无候选且通过纠错检查才按新对象建档。

**提交与重试。** 同一匹配组、同一文件的全部轨段、换位环及相互占用的路径构成不可拆的提交单元，不受 50 项批次切割。锁内复核文件版本和稳定读对象，单写事务重查路径所有者、旧 revision、组织变更与纠错。先将组内让位的活跃行临时置为 replaced_conflict 释放唯一键，再更新已配对行的路径、实际拼写、版本和本代证据，最后插入真正的新对象。已证实可读者恢复 active，坏文件按实际状态记录。未配对且被替换的旧身份保留冲突，真正消失才记 missing_file。未决新项隔离，无法安全完成整组则回滚并记录待查，不将中间状态发布给读者。同步 CUE、目录成员、定位、签名、检索及 §8 转正，不解除业务移除、抑制或纠错。读者在冲突期间不得凭旧路径操作，执行前仍验真。

例：X 从 a 移到 b，Y 接占 a。X→b 全量及轨段唯一时保留 X 的 file_id 和 track_id，Y 先查是否另有旧主，再决定新建。a、b 互换时两键同时让位。两个 X 副本竞争则保留旧关系并隔离候选。暂存为冲突的旧身份不因原路径后来消失而丢弃。每次完整重扫重建待定组，包括上轮冲突和新增证据。只有竞争消失且唯一确证、或用户明确选择经验证的匹配后才解除对应冲突。摘要缺失或不符不能强绑。提交中断重读已提交状态再规划，同一对不重复建档。

**B 解析。** 对新文件和实际变化项只读解析，默认并发 2，播放时降为 1，每 5 首让步。CUE 改变单独重解析，坏文件记异常。每批约 50 项短事务，关联变更以不可分割操作为单位，同步更新查询投影。重跑按稳定身份幂等，不覆盖期间用户编辑。

**C 收尾。** 仅在完整扫描和复查后给确证消失的项标 missing_file，不覆盖未决替换冲突，保留组织与原收藏时间。按祖先目录映射维护自设成员，更新受影响签名和检索，记录 scan_runs 与异常。运行中按 run ID 汇集诊断，完成或排空时保存统计。独立作业异常可无扫描 ID。未决组不得随审计日志轮转清理。手动与自动均非阻塞，仅本地相关页显示进度和新增、变更、缺失、异常摘要。中断后重跑可修复派生数据。

**成本。** 固定长度键、常数个算法版本及平均常数哈希表访问下，匹配本身期望时间和额外空间 O(k+D)，同桶也只线性遍历。另计构建资产投影的关系数 R、实际哈希字节 B、路径与轨段校验、数据库索引更新和展开输出量。若展开所有候选对，输出可达 kD，算法不物化该笛卡尔积。哈希表极端碰撞无最坏线性保证。全量快照按 N 项线性枚举，保留映射占 O(N)。自设同步按变化项及目录深度，重排签名每张 m 文件 O(m log m)。解析、封面解码、全量读盘吞吐独立计量。

## 4. 文件操作与中断恢复

扫描、物理变更、转换、缺失清理和恢复提交共享 FsMutationLock，数据库写入仍走单写入者，锁次序先文件后数据库。阻止在用文件被替换，暂停相关预取。应用锁不能限制外部写入，原生端配合文件协调、安全相对路径、同卷排他移动和操作前后重新验真。不能保证无覆盖或稳定读取就停止。禁止按路径盲删、覆盖或递归清空。

**统一日志。** 先持久化 `prepared`，再变更磁盘，全部符合清单后记 `fs_applied`。复核输入和数据库版本，业务写入与 `db_committed` 必须同一事务。最后逐项核验、清理，再删日志。每次启动先对照磁盘实际状态与数据库提交点，同一 op_id 可反复执行。持久清单在执行文件变更前提交。每个步骤以持久化完成为准，若同步或提交失败，不进入下一步。清单含版本、操作类型、源/目标/暂存相对路径、旧新文件大小和整文件 SHA-256、对象身份、预期版本与已确认动作。目录记录完整子树。提交结果未知先重开查日志。遇到内容或所有权不符、两边同时在、两边都缺、保护锁、状态不可判或失败，保留现场和日志、报告异常、隔离涉及路径直至解决。单凭同哈希不证明可删除外部文件。

| 操作 | 数据库未提交（含磁盘已变而日志落后） | 数据库已提交 |
| --- | --- | --- |
| 显式删除 | 文件管理警告和二次确认后，将已验真原件移入私有 delete_staging/op_id。仅源在且吻合则撤销，仅暂存在且匹配则无覆盖移回。 | 提交前须确认源空、暂存完整。按 §5 清理关系。仅删日志拥有且重新验真的私有暂存，已清理视为幂等。绝不补删重新出现的源。 |
| 文件或目录移动、改名 | 仅源在且吻合则撤销。仅目标在且全量清单与位置均吻合则前滚更新索引，无法确认则挂起。 | 核对目标和索引，吻合即收尾，不再次移动。外部随后变化另行核验。 |
| CUE 拆分或合并 | 核对所有输入和输出后按下述回滚，禁止将缺失原件时的新输出当残留物。 | 按下述四道检查逐项清理，失败保留可恢复副本。 |

**目录级联。** 拒绝根目录操作、移入自身子树及任何目标冲突。路径列逐列独立匹配，BINARY 排序下使用下式取候选，再与已验真清单按 file_id、路径及版本求交，不用 LIKE。仅改清单确认的 local 对象，事务中同步源、独立 CUE 路径、专辑目录与结构化 origin_key、纠错定位、恢复快照定位、自动歌词、附属文件、分类建议及派生索引，保留历史证据。外部移动按 §3 逐项确认，无法定位的自设目录标 missing_folder 保留。引用变动导致 CUE 无法解析时禁止静默改写原表。

```sql
SELECT file_id, :newDir || substr(source_uri, length(:oldDir)+1) AS new_uri
FROM physical_files
WHERE source_type='local' AND status IN ('active','corrupt_unreadable') AND (source_uri=:oldDir OR
      (source_uri >= :oldDir || '/' AND source_uri < :oldDir || '0'));
```

### CUE

- 逻辑轨的收藏、分类、加入歌单只操作 track_id。菜单「分享整轨原件（含 N 首）」按有效分轨映射统计**该物理音频**覆盖的曲数，不取当前展示数。明示实际文件名与整份范围，确认后复核同一版本，仅将该音频交 iOS 分享，变化即作废。独立分享、导出、移动或删除一首须先由用户在文件管理主动完成无损拆分，成功后重新选择对应文件执行，不自动串联。
- 文件管理按对象提供整轨移动、拆分、合并、整份删除。拆合与整份删除列明受影响的文件、曲目及替换或删除后果，显眼二次确认。整轨移动以保持 FILE 引用的相对布局同步移动 CUE，重解析验证。整份删除只处理确认清单内的音频及明确独占且一并确认的 CUE，按 §5 清理全部对应轨。共享或不明引用、可能损坏伴随信息、无法安全完成的操作均拒绝并说明原因。
- 复用 move_file / delete_file 的多项清单与逐件日志，entryId 标识音频与伴随项。若未提交时整组只移动了一部分，先验明每件只在源或预定目的地一处，能安全恢复才无覆盖回滚已移动项。移动前先验证目标布局，全部移动后引用验证失败同样回滚。已提交时只按已验清单收尾。无法判定则隔离整组。禁止静默重写 CUE。

- 只读解析按 FILE 解析根内引用，验证编码、INDEX 00/01、pregap、碟序和曲号。帧区间均为对应文件的 PCM 样本帧 [start,end)，CUE 的 75 帧/秒按整型有理数换算，共用边界只算一次。末尾用可靠容器计数或实际解码并核实延迟、填充，禁止靠时长反推。伴随表增删改或外部重写后，仅在音频确证且文件映射、曲号、帧界和间隙语义唯一一致时保留 track_id。变界、增删或歧义不按序号挪收藏，旧轨退役并保留引用，新段另建。临时解析失败不破坏上次有效映射。
- 编辑限 G1 的可验证无损链路（Swift WAV、libFLAC、ExtAudioFile ALAC）。共享输入有其他依赖、格式不兼容、多 FILE 或复杂索引不能无损表达、前后间隙归属不明、帧数不准或空间不足时禁止替换。转换前锁定同一专辑的完整轨集，核对所有引用及附属信息，不能安全保留的停止，不擅删标签、歌词、LOG 或其他伴随文件。
- 在私有 cue_staging/op_id 生成 1→N 或 N→1 产物。独立重解码，比较规格、每段帧数、逐声道逐样值和全程串接结果，覆盖前导、间隙、尾帧，无遗漏、重复或重采样，重新解析输出 CUE 验证实际引用。prepared 清单含 `old_files[]`、`new_files[]`（两侧含参与替换的 CUE 文本）、`pcm_verification` 和完整 `track_rebind_map[]`（旧新文件、轨 ID、号、帧界与 pregap）。
- 目标必须全空，逐项排他发布并记进度。全部输出复验后，将旧输入逐件可逆移入持久暂存，再进入 fs_applied。单事务插入新文件、按映射一一更新既有曲目文件及分段、更新原生来源键和相关定位、标旧物理行 deleted_physical（从正式路径退役，暂存仍由日志保护）、作废签名并同步 FTS，保留 track_id、专辑 ID、收藏、歌单、分类、手工歌词与播放事实。不得走物理删除的业务清理。
- **未提交**先逐一确认原件集可完整恢复，无覆盖还原已暂存的输入。只有原件全部复验通过，才可收回能证明归本作业所有的已发布产物并清理私有中间项。发布与记进度之间中断且归属不明时留存。**已提交**每轮清理前核实 ① PCM 校验及全映射有效 ② 每份输出（含 CUE）仍在且大小和全量摘要相符 ③ 所有轨 ID 正指向有效新文件及正确区间 ④ 剩余旧件仍是本作业持有的原件且逐件全量核验通过。任一失败即停。仅清理已提交的私有旧件，每项清理前持久记意图，成功后记结果，重试时仅对已记意图且私有位置确已清空的项幂等跳过，禁止触碰外部复用路径。

## 5. 组织资产与纠错

**P1 A。** 整张收藏只写 album_favorites，单曲收藏只写系统歌单 sys_favorites。两者独立。以当前有效时间最大值倒序，同时间稳定排序。取消最新项即回排，全部取消离开首页，重新收藏用新时间。听歌、普通歌单和调序不改变时间。物理缺失保留收藏和时间，故不按物理可播状态过滤。业务移除、退役与删除不作为活跃成员。首页进入时有单曲收藏先展示该子集，否则显示整张。 真实缺目录与 §8 的 restore_anchor 分开，后者不生成首页卡片。

```sql
WITH stars(album_id, ts) AS (
  SELECT album_id, favorited_at_ms FROM album_favorites
  UNION ALL
  SELECT m.album_id, p.added_at_ms FROM album_tracks m
  JOIN tracks t ON t.track_id=m.track_id AND t.status='active'
  JOIN playlist_items p ON p.track_id=t.track_id AND p.playlist_id='sys_favorites'
)
SELECT a.album_id, MAX(s.ts) AS effective_fav_ms
FROM albums a JOIN stars s ON s.album_id=a.album_id
WHERE a.status IN ('active','missing_folder')
GROUP BY a.album_id ORDER BY effective_fav_ms DESC, a.album_id;
```

**重复原生专辑。** 仅完整、活跃、非空且无冲突的原生专辑。按实际文件 ID 取集合（整轨不按逻辑轨重复计，同内容多份保留重数），包括决定分轨的 CUE，附属清单有差异或不完整不推荐。依次比较数量和字节长度多重集、同算法快筛多重集、全量摘要排序多重集。签名只加速分组，提交前复验全部文件一一对应且内容完全一致。曲目、文件、版本或成员变化即失效。同名、同标签、部分重合均不够。用户逐组指定保留对象，可批量确认。未保留对象记 suppressed_duplicate，仅抑制索引，按整张移除保护其资产，不自动合并或删除文件。

**分类。** 人物与团体（保留作曲、演奏、歌手、指挥、乐团等角色）与风格两维。首次识别多值标签，文件夹名只建建议。确认后或手工多选增减写关系，手工覆盖优先，排除留 is_excluded=1，重扫不得回流。分类项删除标 suppressed 并记录规则和恢复快照。查询有效且未排除的分类关系，至少一曲匹配即列出该专辑，默认展示及起播取全部匹配曲目，不叠加收藏。展开和返回按 §6。

**批量选择（审计 09）。** 详情取当前展示的有序 track_id，长按卡片按 §6 的入口默认范围，单曲传一个 ID。去重保序并显示实际曲数。选择页在内存保留目标、来源范围、已有归属和目标歌单，不随扫描扩张。分类全有预选，部分归属默认保持，增减只提交实际差量。普通歌单支持搜索、新建、多选，排除系统入口。确认时单事务重查有效成员、归属与目标，影响范围变化则撤销提交、刷新预览重确。新建及多目标追加统一提交，各单从保存序末尾按原序补缺，已有曲不移动、不改时间。冲突整批回滚。

### 双轨状态机（P5 B、P6 C）

| 动作 | 单事务效果 |
| --- | --- |
| 取消星标 | 只撤对应收藏，递增该对象 favorite_rev，不进限期恢复，不影响普通歌单与文件。 |
| 从曲库移除原生整张 | 先执行 §6 禁播协调，重复抑制同理。禁止单曲移除。冻结原有整张与全部单曲收藏、时间、相对顺序、相邻锚点及撤销后的版本，清除这些收藏。物理文件状态不变。原生专辑及其原生曲目退出活跃索引，其他视图不得绕过。保留 ID、普通歌单、历史、分类、歌词及纠错关联。 |
| 取消自设 | 按根身份核对 custom_folder，快照只含本定义、目录锚及自身整张星的时间和撤星后版本。写 cancel_custom 规则和 album 恢复记录，置 cancelled_custom，撤自身整星并递增本张 favorite_rev，清本张 album_links。不得改 tracks、单曲星、其他专辑、歌单、历史、播放或文件。 |
| 限期内「纠错与恢复 → 恢复原生专辑」 | 重新核实全部锚点、未过期记录与有效规则，同事务恢复索引、原收藏与原时间。按保存顺序在尚存锚点间尽量归位，冲突时保持现有项顺序。仅恢复版本未变且仍空缺的项，不覆盖后来新增、取消或调序。 |
| 「文件管理 → 重新加入曲库」 | 仅原生。不论是否到期只恢复索引，不回填旧星标。恢复和重新加入均解除本次对应规则、消费旧记录与快照，幂等重试不重复建对象。 |
| 扫描缺失 | 只标物理缺失。普通歌单原位灰显「原始文件缺失」，可靠找回后恢复。移除态另标「已从曲库移除」，即便磁盘文件存在也禁播，恢复或重新入库才可用。灰行可主动移出，播放时自动跳过。 |
| 显式删除原件 | §4 提交时只清被删文件实际对应曲目。标对应文件与轨为 deleted_physical，清除相关收藏、歌单条目、分类关系、歌词引用、历史、上下文与回执，修复当前游标、专辑成员和签名。其他曲目与仍有效专辑保留。无剩余成员的受影响原生专辑退出索引并清整张收藏。清除快照中失效引用，撤销已无目标的规则，不可经恢复或补扫复活已删条目。私有歌词副本在确认无引用后按日志收尾。不产生限期恢复。 |

- 原生移除、重复纠错或删除分类在同一事务写入 `correction_rules` 和 `recovery_records`，记录类型须对应。前者按稳定对象和来源、内容证据或分类维度与规范名持续拦截，不能按同名误伤其他录音。后者的 snapshot_json 带版本、对象 ID、身份锚点和所需原关系，不依赖缓存。日常扫描、已验证移动、清缓存和过期均不释放规则。
- recoverable → missing_source（缺原件，保留入口及提示，不建灰专辑）→ 可靠找回再尝试。部分缺失或冲突保持待处理，不静默部分提交。分类恢复按维度检查重名，用户处理或取消。成功 → restored 并清旧快照。普通歌单保留**原行和位置**，即使到期也不清，已主动移出的不补建。恢复与重新入库均须再检查可用性。
- 默认 30 天，可选 7 / 30 / 90 / 180 天。改档立即按原删除时间重算尚存记录，启动及恢复前也检查。原生及分类过期只删记录及其内快照，已清理不复活。每次主动改收藏（包括备份写入）递增对应版本。移除时先读旧值，在同一事务中撤星并递增版本，快照保存撤销后的比较版本。

**自设恢复。** 取消规则仅标明被取消的定义，不拦截原生扫描。恢复前复查期限、目录身份、无其他有效同根定义和快照版本。恢复旧 ID，按当前目录重新同步，仅在版本未变时恢复本张原星及时间，缺目录保留记录并提示。相同根重建先检查有效旧记录，选择恢复或明确放弃后新建，取消不写入。放弃与创建新 UUID 同事务，失败保留旧记录。恢复、放弃或到期均释放该取消规则并清快照，过期按新建处理。新定义无旧整星，已有单曲星按首页 SQL 自然投影。旧目录身份不明或另有同根定义则阻止覆盖。

过期清理在同一事务先释放到期的自设取消规则，再删到期记录。其他持久纠错不随期限解除。

```sql
UPDATE correction_rules SET is_active=0, released_at_ms=:nowMs
WHERE rule_type='cancel_custom' AND is_active=1 AND rule_id IN (
  SELECT rule_id FROM recovery_records
  WHERE status IN ('recoverable','missing_source')
    AND :nowMs - deleted_at_ms >= :days * 86400000
);
DELETE FROM recovery_records
WHERE status IN ('recoverable','missing_source')
  AND :nowMs - deleted_at_ms >= :days * 86400000;
```

**歌单与封面（P12 A）。** 系统收藏固定，播放历史独立查询，二者不可删除或改名。普通歌单与收藏按 (playlist_id,track_id) 去重。按 sort_order、item_id 升序，步长 1024。编辑切回保存顺序，多选依原相对顺序插入，空隙不足则整单重排，单事务保存，撤销仅在未发生冲突时还原本次顺序。沿保存顺序取前四张不同的专辑封面，用原图 SHA-256 去重并跳过缺图，满四拼图，1～3 张用首图，无图用默认。成员、图像或保存顺序变化后重算，临时排序不更新。

### 清理缺失索引

1. 「移出本歌单」只删除该普通歌单和指定曲目的关系。全局清理只从指定缺失曲目的文件管理进入。以 track_id 而非路径或整份 file_id 定位，包括备份单曲占位。列出单曲星、所有普通歌单及位置、分类与排除、历史、当前播放及范围位置、备份灰行和其他随轨索引，显眼提示二次确认、不可撤销。
2. 按原删除时间和当前期限检查引用图。会破坏任一有效整张收藏（含自设）、仍有效的限期恢复快照（含缺原件）或 pending_album_favorites 整张锚点则整次拒绝并说明保护对象。快照与待核引用须按本地 ID 或原文件证据加轨段查验，不能只比备份 ID。校验时识别已到期记录，最终提交清理时在同一事务按上文执行过期清除，避免后续延长期限复活失效引用。已过期快照不阻拦，持续纠错仍独立保留。无法判明依赖时不清。
3. 确认后取文件锁，在事务外复核文件仍 missing_file、无可靠找回、身份争议或未处理的路径复用，保护锁和临时读取错误不算缺失。同路径新文件先走 §3，禁止按旧确认继续。旧对象为 replaced_conflict 或新旧归属不明时禁止清理。已独立确证新文件且旧对象仍为 missing_file 时，只能针对旧 ID 重新预览并确认，绝不触碰新对象。先核清在途播放与回执，不能稳定对账则中止。单写事务重查目标、revision、期限、影响集合与保护条件，变化则回滚，刷新或重新确认。
4. 同事务只清该轨的收藏、歌单项、分类、歌词引用、历史、已结算回执、所有上下文出现位置、附加成员和备份灰行。若命中当前项或跳过锚则清游标和进度，不自动起播。先显式清引用再删除该 track 行，更新封面、检索和签名。共享文件、其他分轨、有效专辑和既有纠错保留。仅无依赖的空占位或空索引可回收，保留必要的规则身份与证据，空壳不参与展示。不改磁盘，不写 deleted_physical、不建恢复记录或新拦截规则，不删备份防重回执。文件回归时只重绑仍存且确证的轨段，主动清理的段按新 ID 正常识别，不回填旧关系。

## 6. 播放上下文、状态与事实

新起播原子替换 playback_state 与 playback_context_items，冻结当前入口的完整顺序、点击位置和来源，不设独立临时队列。列表项以位置区分，允许同曲重复。 专辑默认范围按[产品规则](../specs/V1_PRODUCT_RULES.md#专辑入口与操作范围)。音源、发现、搜索点专辑、前往所属专辑、更多作品走 album_full。分类条件与展开标志仅属当前浏览栈，展开后新播走 album_full，收回新播走 category_album。分类变成零命中保留条件和返回路径，禁用空范围起播。当前曲不匹配分类隐藏定位，仅收藏折叠可一键展开定位。碟、曲号相同按稳定 track_id 收尾，展示、批量目标和起播共用同一序。

| 起播入口 | `context_source_kind` | 冻结写入 `playback_context_items` 的曲目集 | 辅助视图副标题示例 |
| --- | --- | --- | --- |
| 资料库首页进入（折叠收藏视图） | `album_favorites` | 该专辑当前展示的已收藏曲目（按碟号、曲号） | `专辑名 · 收藏曲目` |
| 完整专辑视图 | `album_full` | 该专辑全部有效曲目（按碟号、曲号） | `专辑名 · 完整专辑` |
| 分类全部 / 分类进入专辑（未展开或已收回） | `category_all` / `category_album` | 当前分类（或该专辑内）全部匹配曲目（B3-4 不叠加收藏过滤） | `马勒 · 匹配曲目` / `专辑名 · 马勒` |
| 自定义歌单 / 内置「收藏」 | `playlist` / `favorites` | 当前歌单视图顺序（自定义或当前自动排序） | `歌单名` / `收藏` |
| 系统「播放历史」 | `history` | 点击时刻完整倒序历史快照（允许同 `track_id` 多次出现，以 `position` 区分） | `播放历史` |
| 页内搜索结果（点击曲目） | `search_tracks` | 当前搜索匹配的全部曲目集合（不限首屏） | `搜索结果 · “关键词”` |
| 无列表独立单曲 | `single_track` | 仅该单曲 1 项 | `单曲` |

其他展示列表（如本地曲目）取该列表当前有序集合。浏览、折叠、筛选、调序与历史变化不重写已建范围。播放前再次检查文件、原生专辑和曲目状态。删除出现空洞按排序后相邻位置导航，不用加一，当前项或无当前曲时的跳过锚被删则停止、清空失效指针，不自动起播。重开恢复范围、模式、当前曲，默认曲首或按设置恢复 position_ms，始终暂停。

**控制状态机。** 空闲 → 加载 → 播放 / 暂停 → 结束或错误，失配进入保护暂停。顺序末尾停止，列表循环回首，单曲循环重新起播，随机将当前项置首，对其余位置 Fisher–Yates 洗牌并持久化 shuffle_order。坏文件、缺失、移除自动跳过，连续失败按不同位置计，遍历一轮即停止并提示，单曲循环也须熔断。兼容规格预取，不兼容静音重配，不以重采样换无缝。用户暂停优先，中断前在播且系统允许、期间无相反意图才自动续播。

- 每次起播、预取和循环新轮次签发唯一 token 及单调 loadSeq，暂停继续不换。当前控制事件核对序号、令牌和上下文，宿主串行发送并带事件序号，拒绝重复、旧进度和过时结束。预取交接仅允许当前 fromSeq 与已登记 toSeq/token 原子推进一次，结束和交接不能双推进。取消预取须等宿主确认取消结果及渲染边界，已交接按实际状态处理。
- 前台亮屏 UI 约 250 ms 更新。开启记秒时前台 5 s、后台播放 15 s 检查点，暂停、Seek、中断、拔出和退后台即时检查。锁屏保留系统播控、事实、进度与失配保护，回前台以宿主快照校准。实时渲染线程只发轻量信号。

### 原生禁播与预取交接

只适用于原生专辑移除、确认重复抑制。普通撤星、取消自设定义、分类变动、折叠和切换视图不改变已有播放。文件物理删除及缺失清理按 §5 精确清理。

1. 控制器串行化全部入口（含系统命令）。确认后冻结受影响的原生 track_id、当前上下文及预期版本，临时禁止向这些 ID 发出新加载、预取或恢复。交接与结束消息先对账再推进，禁止并发换曲抢跑。宿主调用均在数据库事务外进行。
2. Swift 串行控制队列按 requestId、序号和令牌确认，按目标调用 clearGaplessNext(expectedToken)，不得取消其他新预取。返回控制事件分界序号、实际当前及预取的序号和令牌、所在位置、渲染事实和静音状态。未出声且取消已生效，只撤预取，不暂停正常当前曲。若已交接或目标正在加载，查 getPlaybackSnapshot()。停止须校验预期序号与令牌，失配则重新对账，不得停错曲。以渲染确认判断事实，不能用 Dart 是否收到回调推断。目标已是当前项则立即停止并撤其后继预取、关闭自动续播意图，未出声的加载也须阻断。已暂停保持静音。未确认停止或目标仍可能出声时不提交。
3. 单写短事务重查原生归属、成员、版本及播放位置，按 §5 落规则、快照、状态与索引。保留全部上下文行和 shuffle_order。当前目标失效时按宿主已确认的位置（含刚交接的位置）更新游标，current_track_id=NULL、position_ms=0、current_position 留作跳过锚。无锚用 NULL。其他在播曲的游标不变。提交后同步迷你播放器、完整页、锁屏 Now Playing 和系统控制，撤下失效目标，禁止播放、Seek 或中断恢复重新装载该项。仅预取失效时当前曲照常结束并跳过失效项。
4. 当前项失效后不自动切歌，冷启动也保持停止。NULL 目标加非空锚只允许主动继续，系统播放命令与完整播放页复用同一控制器，不复用宿主旧地址。主动继续从锚后按保存的模式找下一可播位置。顺序到尾停止，随机沿保存的洗牌序，列表循环最多绕一轮，单曲循环遇失效项先按原列表向后查找可播项再循环。每位置最多检查一次，无可播则停止。每次送播前复查，重新入库也不自动续播。
5. 超时、版本变化或事务失败时保留控制拦截，查宿主快照及数据库提交点（对应规则 ID、状态与游标），未提交则撤计划，按有效状态重新规划预取，已停目标不擅自复播。已提交按禁播收尾，未知保持目标静音并重试，不影响无关在播项，重启先读库再允许恢复。按分界拒收已撤令牌的迟到控制和旧进度，**不丢真实事实**。原令牌回执保留到下述事实协议完成，渲染过则按原时间入账，未渲染预取无历史，重复确认不双计。

**06A（A+C）入口。** 第 3 步提交确认当前项因禁播失效后，显示 5 秒「继续播放」提示，仅预取失效不触发。提示仅属运行态，到期不改变播放状态。当前范围内 `current_track_id IS NULL` 且 `current_position` 仍指向保留的禁播跳过锚时，「资料库 → 更多」显示「继续上次播放范围」，冷启动按已提交状态恢复该入口。两处点按时均复核原范围与锚仍有效，复用第 4 步命令。范围已替换、已有当前曲或锚已清除时撤下旧入口，忽略过时点击。

### 起播与完播回执

**事实协议（P4 A）。** 首个真实渲染确认才写历史，预取、失败和仅点击均不算。进度达到 80%（含拖动，按曲目范围）独立置完播位，无累计时长要求。宿主在播放时约 1 Hz 检查并覆盖 Seek、末帧和短曲，不能用自然结束错误或 UI 时钟推定。完播事件可先到，不代替起播。

1. 下发播放前登记 playback_receipts(token, track_id, load_seq, source_kind)。事实按已签发元组校验，允许旧曲迟到，不改当前状态。宿主保留未确认事实，按 (token, kind) 串行合并在途。提交成功才 ACK，失败释放在途并重试。不得用固定长度 LRU 丢弃未决事实。
2. 单事务执行下列条件更新。仅实际改变一行时写起播计数、听过标记、最早与最晚起播时间（按事件时间取最小和最大）和未受抑制的历史，再按 played_at_ms、history_id 倒序留 500 行。完播用同样条件置 completed 和 has_completed_80pct。重复事件只确认，不重复计数。回滚连回执一起回滚。

```sql
UPDATE playback_receipts SET rendered=1
WHERE token=:token AND track_id=:track AND load_seq=:seq AND rendered=0
RETURNING source_kind, suppress_history;
```

3. 历史删除或淘汰不删在途回执。清空前与宿主按串行事件建立分界，已起播但尚未写历史的令牌标 suppress_history=1，仍记真实统计。未渲染预取不受影响。单删、多删、清空与淘汰均不重置 has_ever_played。发现页「尚未聆听」仅列非空且无成员成功起播过的专辑。
4. 令牌关闭、最终事实清单已对齐且全部已确认后才回收，未知或已关闭令牌的重复回调不得新建回执。物理删除撤销对应令牌。进程重启不复用令牌，清理已终止会话残留。原生尚未交付的事件在强杀时仍可能丢失，不能靠数据库事务保证送达。锁屏、进程终止和检查点偏差按 §9 验证。

## 7. SQLite 与 Drift

### Schema v1

以下 DDL 是初始库结构。由 Drift 在迁移事务内创建并设置 user_version=1。所有连接在事务外开启外键，单写连接启用 WAL，涉及作业日志、迁移、组织数据及提交点使用 synchronous=FULL。busy_timeout 有界且不得阻塞 UI，按后台截止时间提前取消。读池初值 2，页缓存、mmap 和并发按真机内存校准。

跨表约束由单写入者在事务中校验。所有原生专辑 FK 必须指向 native 且来源与文件一致，album_links 只指向自设专辑与已确认同步成员，restore_anchor 仅作备份临时原生锚。可播须文件、轨、原生专辑均 active 且格式可播。展示层另保留应灰显的关系。普通轨号字段 cue_track_no=0，可播放 CUE 轨须有有效 FILE、正曲号和准确非重叠区间，普通未知末帧可空。占位时不可用的探测字段以 unreadable、0 或 NULL 表示未知，禁止按可播文件处理。单写者核对 cancel_custom 仅对应自设且恢复类型为 album，remove_album 和 dedup_suppress_album 仅对应原生。删除业务先按 §5 精确清理，组织表不得用 REPLACE 覆盖父行。保留引用时用状态退役，禁止重扫硬删除。JSON 在领域层校验版本、类型与引用。

```sql
-- 1. 四维核心表：physical_files / albums / tracks / album_tracks

CREATE TABLE physical_files (
  file_id              TEXT NOT NULL PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  source_uri           TEXT NOT NULL,              -- local 时强制为相对 Documents/Music/ 的 NFC POSIX 路径
  path_spelling        TEXT,                       -- 必要时保留枚举原始拼写
  file_size_bytes      INTEGER NOT NULL CHECK(file_size_bytes >= 0),           -- 精确 Int64 字节数，严禁 MB 近似
  mtime_ns             INTEGER NOT NULL,
  revision             INTEGER NOT NULL DEFAULT 1,
  volume_key           TEXT,
  identity_session     TEXT,
  fs_resource_id       TEXT,                       -- 会话内比较键，失效后禁止复用
  document_id          INTEGER,                    -- iOS URLResourceKey.documentIdentifierKey
  generation_id        TEXT,                       -- iOS URLResourceKey.generationIdentifierKey
  file_protection      TEXT,

  -- 内聚 Content Identity（音频技术规格 + 分层指纹）
  codec                TEXT NOT NULL,              -- flac/alac/wav/wv/mp3/aac/opus/aiff/ape/dsf/dff/unreadable
  is_lossless          INTEGER NOT NULL DEFAULT 0 CHECK (is_lossless IN (0, 1)),
  is_dsd               INTEGER NOT NULL DEFAULT 0 CHECK (is_dsd IN (0, 1)),
  sample_rate          INTEGER NOT NULL DEFAULT 0, -- Hz
  bit_depth            INTEGER,                    -- 有效位深。有损或未知为 NULL
  channels             INTEGER NOT NULL DEFAULT 0,
  bitrate_kbps         INTEGER,
  total_pcm_frames     INTEGER NOT NULL DEFAULT 0,
  duration_ms          INTEGER NOT NULL DEFAULT 0,
  quick_hash_algo      TEXT NOT NULL DEFAULT '4pt_192k_v1',
  quick_content_hash   TEXT,                       -- 不可读时可空，仅预筛
  full_content_hash    TEXT,                       -- 按文件版本缓存，变化失效
  audio_digest_v1      TEXT,                       -- 可选，完整无损 PCM 证据
  artwork_sha256       TEXT,                       -- 内嵌封面原始字节 SHA-256

  -- CUE 整轨关联与变更感知
  is_cue_image         INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_image IN (0, 1)),
  cue_relative_path    TEXT,
  cue_sha256           TEXT,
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
CREATE INDEX idx_files_size_qh   ON physical_files(file_size_bytes, quick_hash_algo, quick_content_hash);
CREATE INDEX idx_files_fullhash  ON physical_files(full_content_hash) WHERE full_content_hash IS NOT NULL;
CREATE INDEX idx_files_status    ON physical_files(status);

CREATE TABLE albums (
  album_id             TEXT NOT NULL PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  album_kind           TEXT NOT NULL DEFAULT 'native'
                       CHECK (album_kind IN ('native', 'custom_folder')),
  origin_key           TEXT NOT NULL,              -- 带类型的结构化来源键
  folder_rel_path      TEXT NOT NULL,              -- 原生专辑主目录或 custom_folder 根目录（供精确区间更新）
  folder_fs_res_id     TEXT,
  folder_session       TEXT,
  folder_volume_key    TEXT,
  favorite_rev         INTEGER NOT NULL DEFAULT 0,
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
                       CHECK (status IN ('active', 'removed_from_library', 'suppressed_duplicate', 'missing_folder', 'deleted_physical', 'cancelled_custom', 'restore_anchor')),
  added_at_ms          INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL,
  CHECK (status <> 'restore_anchor' OR album_kind = 'native'),
  CHECK (status <> 'cancelled_custom' OR album_kind = 'custom_folder')
);

CREATE UNIQUE INDEX idx_albums_active_origin
  ON albums(source_type, origin_key)
  WHERE status = 'active';
CREATE INDEX idx_albums_kind_status  ON albums(album_kind, status, added_at_ms DESC);
CREATE INDEX idx_albums_folder_path  ON albums(folder_rel_path);
CREATE INDEX idx_albums_size_sig     ON albums(content_size_sig) WHERE album_kind = 'native' AND status = 'active';
CREATE INDEX idx_albums_full_sig     ON albums(content_full_sig) WHERE album_kind = 'native' AND status = 'active';

CREATE TABLE tracks (
  track_id             TEXT NOT NULL PRIMARY KEY,
  file_id              TEXT NOT NULL REFERENCES physical_files(file_id) ON DELETE RESTRICT,
  native_album_id      TEXT NOT NULL REFERENCES albums(album_id) ON DELETE RESTRICT,

  is_cue_track         INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_track IN (0, 1)),
  cue_track_no         INTEGER NOT NULL DEFAULT 0,
  start_frame          INTEGER NOT NULL DEFAULT 0 CHECK(start_frame >= 0),
  end_frame            INTEGER CHECK(end_frame IS NULL OR end_frame > start_frame),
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

  favorite_rev         INTEGER NOT NULL DEFAULT 0,
  has_ever_played      INTEGER NOT NULL DEFAULT 0 CHECK (has_ever_played IN (0, 1)),
  has_completed_80pct  INTEGER NOT NULL DEFAULT 0 CHECK (has_completed_80pct IN (0, 1)),
  play_count           INTEGER NOT NULL DEFAULT 0,
  first_played_at_ms   INTEGER,
  last_played_at_ms    INTEGER,

  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'removed_from_library', 'retired', 'deleted_physical')),
  added_at_ms          INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE INDEX idx_tracks_file        ON tracks(file_id);
CREATE INDEX idx_tracks_native_alb  ON tracks(native_album_id, disc_number, track_number);
CREATE INDEX idx_tracks_status      ON tracks(status);
CREATE INDEX idx_tracks_unplayed    ON tracks(status, has_ever_played);

-- 仅保存由实际目录递归同步的附加关系，碟曲号从 tracks 读取
CREATE TABLE album_links (
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  added_at_ms          INTEGER NOT NULL,
  PRIMARY KEY (album_id, track_id)
);

CREATE VIEW album_tracks AS
SELECT native_album_id AS album_id, track_id,
       disc_number, track_number, added_at_ms FROM tracks
UNION ALL
SELECT l.album_id, l.track_id, t.disc_number, t.track_number, l.added_at_ms
FROM album_links l JOIN tracks t ON t.track_id=l.track_id;

CREATE INDEX idx_album_tracks_track ON album_links(track_id);

-- 2. 收藏与歌单表：整张收藏独立于单曲收藏（内置歌单 sys_favorites）

CREATE TABLE album_favorites (
  album_id             TEXT NOT NULL PRIMARY KEY REFERENCES albums(album_id) ON DELETE CASCADE,
  favorited_at_ms      INTEGER NOT NULL
);

CREATE TABLE playlists (
  playlist_id          TEXT NOT NULL PRIMARY KEY,           -- 内置收藏固定 'sys_favorites'
  name                 TEXT NOT NULL,
  name_norm            TEXT NOT NULL,              -- 领域层同步拦截系统保留名 '收藏'/'播放历史'
  is_system            INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
  system_kind          TEXT CHECK (system_kind IS NULL OR system_kind IN ('favorites')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL,
  CHECK ((playlist_id = 'sys_favorites' AND is_system = 1 AND system_kind IS 'favorites' AND name_norm = '收藏')
      OR (playlist_id <> 'sys_favorites' AND is_system = 0 AND system_kind IS NULL AND name_norm NOT IN ('收藏','播放历史','')))
);
INSERT INTO playlists VALUES ('sys_favorites','收藏','收藏',1,'favorites',0,0);
CREATE TRIGGER keep_favorites BEFORE DELETE ON playlists WHEN OLD.is_system=1
BEGIN SELECT RAISE(ABORT,'protected playlist'); END;
CREATE TRIGGER lock_favorites BEFORE UPDATE OF playlist_id,name,name_norm,is_system,system_kind
ON playlists WHEN OLD.is_system=1 BEGIN SELECT RAISE(ABORT,'protected playlist'); END;

CREATE UNIQUE INDEX idx_playlists_unique_name ON playlists(name_norm);

CREATE TABLE playlist_items (
  item_id              INTEGER PRIMARY KEY AUTOINCREMENT,
  playlist_id          TEXT NOT NULL REFERENCES playlists(playlist_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  sort_order           INTEGER NOT NULL,           -- 步长 1024 稀疏整型。不加硬 UNIQUE 避免批量调序中途行碰撞
  added_at_ms          INTEGER NOT NULL,
  UNIQUE (playlist_id, track_id)
);

CREATE INDEX idx_playlist_items_order ON playlist_items(playlist_id, sort_order, item_id);
CREATE INDEX idx_playlist_items_track ON playlist_items(track_id, playlist_id, added_at_ms DESC);

-- 3. 多维分类与文件夹建议表

CREATE TABLE categories (
  category_id          TEXT NOT NULL PRIMARY KEY,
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
  suggestion_id        TEXT NOT NULL PRIMARY KEY,
  folder_rel_path      TEXT NOT NULL,
  dimension            TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  suggested_name       TEXT NOT NULL,
  suggested_norm       TEXT NOT NULL,
  status               TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'dismissed')),
  created_at_ms        INTEGER NOT NULL,
  UNIQUE (folder_rel_path, dimension, suggested_norm)
);

-- 4. 双轨表：持久纠错标记 + 独立限期恢复记录

CREATE TABLE correction_rules (
  rule_id              TEXT NOT NULL PRIMARY KEY,
  rule_type            TEXT NOT NULL CHECK (rule_type IN (
                         'remove_album', 'dedup_suppress_album', 'remove_category', 'cancel_custom'
                       )),
  target_album_id      TEXT REFERENCES albums(album_id) ON DELETE RESTRICT,
  target_category_id   TEXT REFERENCES categories(category_id) ON DELETE RESTRICT,
  target_origin_key    TEXT,
  target_content_sig   TEXT,
  target_dimension     TEXT,
  target_name_norm     TEXT,
  is_active            INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
  created_at_ms        INTEGER NOT NULL,
  released_at_ms       INTEGER,
  CHECK ((rule_type='remove_category' AND target_category_id IS NOT NULL
          AND target_dimension IS NOT NULL AND target_name_norm IS NOT NULL AND target_album_id IS NULL)
      OR (rule_type<>'remove_category' AND target_album_id IS NOT NULL AND target_category_id IS NULL))
);
CREATE UNIQUE INDEX idx_one_album_rule ON correction_rules(target_album_id) WHERE is_active=1;
CREATE UNIQUE INDEX idx_one_category_rule ON correction_rules(target_category_id) WHERE is_active=1;

CREATE INDEX idx_corr_active_origin ON correction_rules(rule_type, target_origin_key) WHERE is_active = 1;
CREATE INDEX idx_corr_active_cat    ON correction_rules(rule_type, target_dimension, target_name_norm) WHERE is_active = 1;

CREATE TABLE recovery_records (
  record_id            TEXT NOT NULL PRIMARY KEY,
  record_type          TEXT NOT NULL CHECK (record_type IN ('album', 'category')),
  rule_id              TEXT NOT NULL UNIQUE REFERENCES correction_rules(rule_id) ON DELETE RESTRICT,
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

-- 5. 歌词与附属信息表（手动导入歌词落于 Application Support/imported_lyrics/）

CREATE TABLE track_lyrics (
  track_id                   TEXT NOT NULL PRIMARY KEY REFERENCES tracks(track_id) ON DELETE CASCADE,
  manual_imported_filename   TEXT,                 -- 位于 Application Support/Fidelune/imported_lyrics/
  manual_imported_at_ms      INTEGER,
  auto_external_relpath      TEXT,                 -- 位于 Documents/Music/ 同目录同名只读原位读取
  auto_file_mtime_ns         INTEGER,
  detected_encoding          TEXT,
  last_parse_error           TEXT,
  updated_at_ms              INTEGER NOT NULL
);

CREATE TABLE album_aux_files (
  aux_id               TEXT NOT NULL PRIMARY KEY,
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  aux_kind             TEXT NOT NULL CHECK (aux_kind IN ('rip_log', 'folder_cover')),
  relative_path        TEXT NOT NULL,
  file_size_bytes      INTEGER NOT NULL,
  mtime_ns             INTEGER NOT NULL,
  UNIQUE (album_id, relative_path)
);

-- 6. 播放上下文、恢复与最近 500 条历史表

CREATE TABLE playback_state (
  singleton_id         INTEGER PRIMARY KEY CHECK (singleton_id = 1),
  current_track_id     TEXT REFERENCES tracks(track_id) ON DELETE SET NULL,
  current_position     INTEGER,  -- 当前位置或禁播跳过锚，均无时为 NULL
  play_mode            TEXT NOT NULL DEFAULT 'sequential'
                       CHECK (play_mode IN ('sequential', 'shuffle', 'repeat_all', 'repeat_one')),
  position_ms          INTEGER NOT NULL DEFAULT 0,
  context_source_kind  TEXT,
  context_source_id    TEXT,
  context_title        TEXT,
  context_subtitle     TEXT,
  updated_at_ms        INTEGER NOT NULL,
  CHECK (current_track_id IS NULL OR current_position IS NOT NULL)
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
  playback_token       TEXT NOT NULL,
  played_at_ms         INTEGER NOT NULL,
  source_kind          TEXT NOT NULL DEFAULT 'unknown'
);

CREATE INDEX idx_play_history_recent ON play_history(played_at_ms DESC, history_id DESC);
CREATE UNIQUE INDEX idx_play_history_token
  ON play_history(playback_token);

-- 有效令牌与事实回执，独立于可手删的历史
CREATE TABLE playback_receipts (
  token TEXT NOT NULL PRIMARY KEY,
  track_id TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  load_seq INTEGER NOT NULL,
  source_kind TEXT NOT NULL,
  rendered INTEGER NOT NULL DEFAULT 0 CHECK(rendered IN (0,1)),
  completed INTEGER NOT NULL DEFAULT 0 CHECK(completed IN (0,1)),
  suppress_history INTEGER NOT NULL DEFAULT 0 CHECK(suppress_history IN (0,1))
);

-- 7. 可重建全文检索、设置、扫描审计、FS 崩溃日志、缓存与备份防重表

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

CREATE TRIGGER search_ai AFTER INSERT ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(rowid,title_norm,subtitle_norm,extra_norm)
  VALUES(new.doc_rowid,new.title_norm,new.subtitle_norm,new.extra_norm);
END;
CREATE TRIGGER search_ad AFTER DELETE ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(search_docs_fts,rowid,title_norm,subtitle_norm,extra_norm)
  VALUES('delete',old.doc_rowid,old.title_norm,old.subtitle_norm,old.extra_norm);
END;
CREATE TRIGGER search_au AFTER UPDATE ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(search_docs_fts,rowid,title_norm,subtitle_norm,extra_norm)
  VALUES('delete',old.doc_rowid,old.title_norm,old.subtitle_norm,old.extra_norm);
  INSERT INTO search_docs_fts(rowid,title_norm,subtitle_norm,extra_norm)
  VALUES(new.doc_rowid,new.title_norm,new.subtitle_norm,new.extra_norm);
END;

CREATE TABLE recent_searches (
  scope_bucket         TEXT NOT NULL DEFAULT 'music' CHECK (scope_bucket IN ('music', 'settings')),
  query_norm           TEXT NOT NULL,
  query_raw            TEXT NOT NULL,
  searched_at_ms       INTEGER NOT NULL,
  PRIMARY KEY (scope_bucket, query_norm)
);

CREATE TABLE app_settings (
  key                  TEXT NOT NULL PRIMARY KEY,
  value_json           TEXT NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE TABLE scan_runs (
  scan_run_id          TEXT NOT NULL PRIMARY KEY,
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
  scan_run_id          TEXT REFERENCES scan_runs(scan_run_id) ON DELETE SET NULL,
  group_key            TEXT,
  issue_code           TEXT NOT NULL,
  relative_path        TEXT NOT NULL,
  detail_message       TEXT NOT NULL,
  created_at_ms        INTEGER NOT NULL
);

-- 统一承载 move_file / move_folder / delete_file / cue_split(1->N) / cue_merge(N->1) 完整映射与崩溃恢复清单
CREATE TABLE fs_operation_journal (
  op_id                TEXT NOT NULL PRIMARY KEY,
  op_type              TEXT NOT NULL CHECK (op_type IN ('cue_split', 'cue_merge', 'move_file', 'move_folder', 'delete_file')),
  phase                TEXT NOT NULL CHECK (phase IN ('prepared', 'fs_applied', 'db_committed')),
  work_dir_rel         TEXT,                       -- 持久作业目录，相对私有根
  payload_json         TEXT NOT NULL,              -- 完整 old_files[] / new_files[] / pcm_verification / track_rebind_map[] 及全量校验摘要
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE TABLE cache_entries (
  cache_key            TEXT NOT NULL PRIMARY KEY,
  bucket               TEXT NOT NULL CHECK (bucket IN ('artwork_thumb_512', 'artwork_detail_1200')),
  rel_path             TEXT NOT NULL,
  size_bytes           INTEGER NOT NULL,
  last_accessed_at_ms  INTEGER NOT NULL
);

CREATE INDEX idx_cache_lru ON cache_entries(last_accessed_at_ms ASC);

-- 只保存尚未完整核实的原生整张收藏，不能写到部分匹配的真实专辑
CREATE TABLE pending_album_favorites (
  pending_id TEXT NOT NULL PRIMARY KEY,
  restore_id TEXT NOT NULL REFERENCES backup_restore_history(restore_id)
             DEFERRABLE INITIALLY DEFERRED,
  anchor_json TEXT NOT NULL,
  favorited_at_ms INTEGER NOT NULL
);

CREATE TABLE backup_restore_history (
  restore_id           TEXT NOT NULL PRIMARY KEY,
  backup_id            TEXT NOT NULL,
  content_sha256       TEXT NOT NULL,
  export_scope         TEXT NOT NULL,
  restored_at_ms       INTEGER NOT NULL,
  summary_json         TEXT NOT NULL
);

CREATE UNIQUE INDEX idx_backup_dedup_id   ON backup_restore_history(backup_id);
CREATE UNIQUE INDEX idx_backup_dedup_hash ON backup_restore_history(content_sha256);
```

### 派生读模型与偏好

- **P2 A、P7 A** 技术规格用实际探测值。仅无损 PCM 且有效位深与采样率均明确时，16-bit 且 44100 Hz → cd，高于 16-bit 或高于 44100 Hz → hi_res，其余 none。有损位深空，详情保留编码。当前展示集合（含折叠、分类）同步统计数量、时长、徽标集合，双标并列。badge_flags 仅缓存整张，不宣称输出或 Bit-perfect。
- **P8 B、P9 A** app_settings 分别保存 library_columns、sources_columns（初始 2，各选 2/3/5），default_home_tab 初始音源，首次 15 秒引导完成后进入，可改四页任一。持久化引导完成、显示模式、恢复秒数开关、恢复期限和缓存上限。各栈、滚动、输入、临时筛选排序只在运行中保持，冷启动重置。未完成多选退出编辑即清。 搜索键盘暂隐两底栏只改呈现，不停播，收起恢复。关于页致谢、反馈指引、版本构建号复制均为本地操作，不提供收款功能。
- **P10 A** 本地专辑与曲目列表均按格式、发行年份、人物与团体、风格筛选，隐藏来源。维度内 OR，跨维 AND，在同一曲目谓词内分别 EXISTS 人物与风格，专辑用 EXISTS 匹配该曲，禁止跨曲拼条件。均按最近添加、专辑名、作者择一排序，曲目另支持曲名。稳定 ID 收尾。专辑内保持碟号、曲号，文件夹无筛选按文件名。资料库首页与歌单见 §5。
- **P13 A** 提交或点开结果才写非空搜索词，按组和规范词 UPSERT 更新原词与时间，单写者保证组内排序时间严格递增，同事务裁剪。发现、音源和资料库共享 music 20 条，设置独立 settings 10 条，删除只作用当前组。发现和音源默认全部，资料库默认个人，可选个人、非个人、全部。首版仅本地，非个人无结果。设置只查设置项。
- 事务内同步可见实体的 search_docs_meta，排除移除、抑制、退役和物理删除，灰项不得作为可播结果。外部内容 FTS5 用触发器维护，重建先从业务表生成窄表再执行 rebuild，并校验一致性。各词均 ≥3 个 Unicode 标量用 trigram MATCH，绑定转义后的字面短语，bm25 权重 10/4/1。含一两字词回退参数化 LIKE，ESCAPE '!' 并转义 !、%、_，精确、前缀、标题包含、副标题依次降权。按专辑、曲目、人物与团体、风格、歌单分页。输入法组合中不查，提交、空闲输入、切范围立即执行，在途合并最新输入窗口至多 35 ms，querySeq 丢弃过期结果。 短长词覆盖相同字段，混合词回退时保持同一匹配条件，相关度相同以稳定实体 ID 排序。点曲时绑定查询版本、完整有序结果与点击位置，分页只影响展示。结果已变则重新确认点击对象，禁止用旧行号套新集合。
- 歌词优先手动导入私有只读副本，再内嵌，再同目录同名 LRC / TXT。手动副本使用唯一名，先写完整再事务换引用，旧件确认无引用再清。歧义不猜，编码按 BOM、UTF-8、uchardet 和已验证的 charset 能力回退，失败提示。Dart 解析歌词、CUE 和抓轨 LOG（EAC/XLD 优先，失败保留原文）。不改原文件。
- 原图字节不跨 Dart 桥，按 SHA-256 + 尺寸去重，ImageIO 限制异常尺寸与解码预算，512 px 缩略图、1200 px 详情图按需生成。容量 256 MB～8 GB，超限按 LRU 回收到约 85%，跳过正在展示或播放的资源。CacheMutex 串行落盘与一键清理，仅清可重建图像及对应索引。独立回收 tmp 孤儿须同时排除 ActiveWorkRegistry 活跃租约与日志引用，持久暂存、原件、数据库和手动歌词不在清理范围。

**发现与更多作品。** 复用本地有效专辑、album_tracks、tracks.has_ever_played、added_at_ms 和未排除的有效分类关系。排除取消、移除、抑制、临时锚、退役与无有效成员对象。更多作品按整张共同人物或团体 ID 求交，跨角色去重，再比共同风格、入库时间和稳定 ID。按[产品规则](../specs/V1_PRODUCT_RULES.md#本地发现与更多作品)取前 6 张。四区先按资格和上限截取再比较展示集合。冷启动随机批次只存内存，普通切页保留。「换一批」只重取随机区，下拉重查全部。移除立即剔除并复核门槛，入库、首次起播、分类提交后标记相关区下次可见更新。刷新不触发扫描、哈希或解析。

### 后台、迁移及故障分流

- 退后台申请有限时长任务，停扫描及非必要读、取消搜索、排空短读写（目标 2 s 内），保存播放状态，按预算尝试 PASSIVE。任务到期立即取消可中断工作、释放句柄，禁止持事务等待回调。后台播放仅允许必要短事务，暂停进入挂起前再排空。`(busy, log, checkpointed)` 中 busy=0 仍可有未回写帧。仅非负且相等并返回成功表示该次观察已追平，不能证明无锁。出现 0xdead10cc 时验证非播放态排空后关闭连接、前台懒重开。
- **打开失败先排查访问。** 既有库禁用隐式创建。保护数据未解锁、权限、空间不足、BUSY / LOCKED、CANTOPEN、IOERR、路径异常或版本不支持均不证明损坏。保留库及配套文件，等可用后重试或报告，不初始化空库、不删 WAL、不用旧快照覆盖。仅确认首次建库且无遗留数据才初始化。可重建 FTS 故障单独修复。
- **迁移前。** 停写排空、独占维护，处理未决文件作业或阻断迁移。核实当前库 user_version、结构、完整性和外键。事务外 VACUUM INTO 全新临时文件，完成并关闭后独立验证 `integrity_check` 唯一 ok、`foreign_key_check` 空、预期旧版本、结构和关键组织计数。以迁移批次、库实例标识（app_settings）、源/目标版本、大小与全量摘要登记私有清单，落盘后同卷改名为 verified。中断临时文件不得作恢复源。
- **迁移与重启。** Drift 版本快照及 stepByStep 迁移逐版本测试。DDL、数据变换、版本号同事务，提交后重新打开复检。旧库完好则重走升级，目标库完好则完成收尾，未知版本停止。复检通过先持久标记批次结束，才开放业务写入并清理本次快照。禁止用历史升级快照回滚后续业务数据。
- **确证损坏后才考虑恢复。** 排除访问、构建和版本原因，独立复核可重复的结构损坏或完整性失败。只接受同库、同一未结束迁移、无后续写入且再次通过上述全部检查的快照。关闭连接、隔离维护，在私有独立目录成套保全异常原库及存在的 -wal、-shm、-journal 和诊断，验证保全完成。用快照副本在干净目录复验，以持久换库阶段记录协调同卷切换和重开，绝不混用旧 sidecar。中断按清单核对各套文件后续作。保全、空间、来源、验证或切换任一步不确定即停止，保留所有副本，禁止自动覆盖。

依据见 SQLite [结果码](https://www.sqlite.org/rescode.html)、[WAL](https://www.sqlite.org/wal.html)、[PRAGMA](https://www.sqlite.org/pragma.html)、[VACUUM INTO](https://www.sqlite.org/lang_vacuum.html)、[FTS5](https://www.sqlite.org/fts5.html)及 Drift [集成](https://drift.simonbinder.eu/setup/)与[迁移测试](https://drift.simonbinder.eu/migrations/tests/)。

## 8. 本地组织备份（D4）

**边界。** 用户自愿导出 UTF-8 `.fidelune-backup.json`，可分开导出收藏、单个或全部自定义歌单。收藏覆盖原生整张与独立单曲，自设专辑定义、分类、纠错、历史和缓存不迁移。原始音乐单独经「文件」导出。不以整库复制代替可迁移备份。

| v1 字段 | 类型与约束 |
| --- | --- |
| format, schema_version, min_supported_reader_version | 固定 `fidelune.portable_backup`，整数 1、1 |
| backup_id, exported_at, app_version | UUID、UTC ISO 8601 时间、应用版本字符串 |
| export_scope, root_anchor, quick_hash_algo | favorites / single_playlist / playlists / all_portable，固定 `Music/`，`4pt_192k_v1` |
| content_sha256, payload | 对 payload 的规范 UTF-8 JSON 计算 SHA-256，小写 64 位 hex。对象键按 Unicode 标量升序、无空白，数组保序，字符串保留原值，仅转义引号、反斜杠和控制字符（控制字符统一小写四位 Unicode 转义）。数字只允许十进制 Int64，无前导零、负零或浮点。拒绝重复键。校验和检测损坏，不证明来源可信。 |
| payload.favorite_albums[] | album_id、origin_key、title_raw、favorited_at_ms、anchor_tracks[]（完整原生曲目引用集，稳定碟曲序）。 |
| payload.favorite_tracks[] | 曲目引用加 position、added_at_ms，按保存的收藏顺序。 |
| payload.playlists[] | playlist_id、name、created_at_ms、items[]（同 favorite_tracks 元素，按保存顺序）。 |
| 曲目引用 | track_id、relative_path、file_size_bytes、quick_content_hash、full_content_hash、is_cue_track（布尔）、cue_track_no、start_frame、end_frame（仅普通曲未知时可为 JSON null）、pregap_start_frame（可为 JSON null）、sample_rate、duration_ms、title_raw、artist_raw、album_raw。ID、路径、文本与摘要为字符串，计数、位置和时间为整数，位置从 0 连续。 |

三个数组均必填，范围外为空，同一导出按稳定 ID 排专辑和歌单，引用 ID 仅在备份内复用。导出先冻结选择，单独补算并按 revision 安全缓存全量摘要，再复核清单和顺序。缺失条目仅可用可信旧摘要及原引用。缺必要证据则明确报告并阻止不完整导出，不能丢项或伪造。完整临时文件校验后才经选择器保存。

### 文件分组与轨段

- 同一备份内以规范相对路径分组，要求文件大小、快筛算法与摘要、全量摘要和采样率一致。同路径矛盾、非法范围、相同曲目 ID 指向不同文件或段、同一段冒用多个 ID 均拒绝。不同路径即使字节相同也分组保留。跨歌单、收藏与整张锚点复用相同 track_id 的引用，顺序及添加时间属于各自关系。导出前也按此校验，旧灰行与同路径新文件冲突须报告，不拼接、不丢项。
- 普通轨 is_cue_track=false、cue_track_no=0、start_frame=0、pregap_start_frame=null，end_frame 未知显式写 null，已知写正整数。仅普通轨可用全文件一致及普通轨类型匹配未知末帧，双方已知必须相等，不用 0 或估算时长补齐。CUE 轨号为正，准确半开段必填，间隙起点可空，存在时在 0 与 start_frame 之间（含端点）。同文件片段不重叠，恢复须核实实际 FILE、轨号、帧界与间隙。一个文件不能同时声明普通轨和分轨。同一文件组的轨段只在去除重复引用后检查重叠。

### 恢复协议

1. **只读预检。** 限制文件大小、层深与条目数，校验原始校验和、版本、字段、范围、重复与相互矛盾的引用、路径及轨段。先验原文再按已支持的旧版本纯函数升级。高版本仅在最低读者兼容、已知必填完整且扩展可安全忽略时提示后读取。无安全升级链、未知必要语义、损坏或不兼容直接拦截。查询已恢复 backup_id **或** content_sha256，任一重复即拒绝。纯收藏全部已存在也拒绝。
2. **全量核验。** 原路径优先，失败再按 §3 跨路径预筛。无论路径，相同大小和快筛都不够，必须比对可信整文件哈希、轨类型、采样率、CUE 轨号及准确边界。需补算的本地摘要仅留本次内存，绑定文件版本。已确认不同内容不可指定为命中。按文件组匹配，组内多轨共用一个文件，轨段分别核对。多个副本、旧格式缺可信摘要、不同文件组映射多对一、受纠错抑制均列待处理，不猜测、不自动解除规则。整张收藏须完整锚点一一对应同一原生专辑，不能按专辑名或单曲猜整张。
3. **报告与选择。** 展示精确匹配、移动、缺失、冲突和歧义。按规范名同时检查待恢复对象之间、与本地及系统保留名的冲突。由用户改任一可编辑方名称或取消，系统项不可改，不自动覆盖或合并。歧义指定经核验目标或取消。缺失可保留灰色索引。复用同一已确认引用，缺失单曲按下文分组占位。整张未完整匹配时在 pending_album_favorites 保留完整锚点、显示名和时间，恢复列表灰显。其外键在同一事务提交时检查，不能给部分命中的真实专辑加星。可靠找回才转正，可主动清理。转正时重验全部引用，不能确认后续收藏意图时交用户处理，幂等消费待核记录。显式删除或主动取消该待核整张时使相应待核记录失效，单曲缺失清理不得绕过 §5 保护。提交前展示实际选择，若无有效变更不写入。
4. **确认后提交。** 预检、取消和冲突处理均零写库。确认后取得文件锁，复核备份、相关文件版本与内容、命名和用户选择，变化则废弃计划重新预检。文件 I/O 在写事务外。单一 `BEGIN IMMEDIATE` 内再查版本及防重、条件回写已验证哈希、执行确认过的改名、建占位与歌单、保序追加尚缺收藏并保留已有项时间和顺序、同步 FTS，最后插入唯一恢复回执及摘要。任何冲突或异常整单回滚（含缓存和改名）。提交结果未知按回执对账。成功后同一备份不再执行。

### 缺失占位与原子转正

1. 先对同一备份全部引用去重。每个有缺失单曲收藏或普通歌单项的物理组只建一个 missing_file 文件行（保留原证据），配一个本地 native / restore_anchor 临时专辑及每段一个本地 track_id。相同已确认引用跨关系复用。若已有缺失对象，须按文件和段双向确证才可复用，歧义交用户处理。整张锚点本身只进 pending_album_favorites，不能额外造曲目或真实专辑星。
2. 临时锚用独立来源键，不占真实专辑或文件活跃键。单写者禁止给该锚写 album_favorites 或给其轨写 album_links。不参与首页 SQL、音源专辑墙、发现、更多作品、分类、搜索、重复候选与播放。其曲目只在所属收藏、普通歌单和恢复详情灰显，按 §5 可清理。真实 missing_folder 仍按原规则保星。单曲灰行以现有关系为准，不从不可变的恢复回执补建。重新导出须保留可验证的原文件与轨段证据、null、关系时间及保存序，稳定复用本地 ID。未转正的整张待核记录不能冒充已恢复整张或被静默漏导，涉及它的收藏导出须提示并阻止。
3. §3 按文件而非轨数参加匹配。逐段验证**全部仍有引用的占位轨**，允许备份仅含整轨的一部分。先确定真实原生归属，不按同名合并。锁内复查内容与版本，单事务更新同一文件行、全部已核实轨的 native_album_id 和元数据，保留本地 track_id、每单位置与星标时间。其余新段按正常规则建新 ID。若已有确证的真实轨，改为将全部相关引用原子迁到该轨，重复关系保留现有行和时间，后续意图冲突交用户处理，不抢占活跃路径。同步目录成员、投影、签名及待核检查，清除无引用的临时锚与旧占位。任一段冲突或提交失败则整个相关组保持原状，不部分转正。重复扫描不重复追加，整张另须满足 §8 完整锚点条件。

## 9. 验证与门禁

[G1 实测边界](TECH_STACK_DECISION.md)包括小样本零重复解析、文件生命周期与部分 CUE、播放链路证据。P2-T4 本地使用 SQLite 3.50.4 执行本文 DDL 与示例 SQL，覆盖收藏回排、过期、历史回执、FTS 触发器、日志事务回滚、WAL 及截断快照。合成 WAV 与同桶模拟仅验证证据和计数边界。不将原型、桌面 SQLite 或算法模拟视为正式 iOS 验收。依[项目计划](../../PROJECT_PLAN.md)和[质量基准](../standards/QUALITY_BENCHMARKS.md)执行下列验证。

| 阶段 | 必测内容 |
| --- | --- |
| P3-T1/T2 | macOS CI 清洁 Release、IPA 增量、Build Hooks 架构、compile_options 与真实 trigram / RETURNING、私有路径及迁移链。验证 FFI 符号、Pigeon 流控、畸形标签、大封面、四字节 GB18030、CUE 精确帧、同四点不同内容、Retag、跨重启 APFS、哈希队列、旧路径再占用、互换、竞争副本与中断重试。 |
| P3-T2～T5 | 高频切前后台与锁屏、保护锁和 0xdead10cc、快切与迟到、预取取消与禁播交接前后、短曲循环、80%、历史删除与重试，检查漏记及重复，开启记秒时测强杀偏差（目标 ≤15 s）。按 G1 回归中断、路由、失配和输出保护。 |
| P4-T1～T3 | 逐阶段故障注入，覆盖通配符目录、源目标同在、外部替换、删除回滚、CUE 1→12 和 12→1、多 FILE、复杂间隙、大整轨切后台、部分缺失与等长损坏。验原件和组织保护、期限重算与灰行、调序撤销、重复执行、同根重建、缺失清理保护、批量范围漂移与回滚。 |
| P4-T4～T6 | 搜索短词及组合、歌词、活跃作业清缓存、损坏快照拒绝、备份同路径替换、同源多轨占位、普通末帧 null、跨歌单往返及整组转正、重名、防重、取消及事务回滚。 |
| P5-T1～T3 | 真机多输出及 4 小时混播，1 万首标准与 5 万首压力库。记录冷启动、首批、全扫、增量、无变零重复解析、哈希字节、内存、能耗和延迟分位数。万首全扫 ≤60 s 为建议，搜索、筛选、排序各首屏目标 ≤100 ms。 |

**2026-12-21，G2 `APPROVED`。** [集中修订记录](../reviews/G2_REMEDIATION.md)列出 01～07 的契约检查及 08～10 的阶段验收。[最终复核](../reviews/G2_FINAL_REVIEW.md)提出的 06A 入口已按负责人决定补入 §6。阶段 2 成果已冻结，阶段 3 未启动。

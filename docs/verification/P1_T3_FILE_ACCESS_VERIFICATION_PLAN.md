# Fidelune P1-T3：iOS 应用媒体目录与外部文件访问边界验证方案

> **文档状态**：方案设计稿（待发起人确认后交由执行 Agent 实施最小验证原型与真机测试）  
> **所属阶段**：阶段 1 · `P1-T3`（门禁 `G1` 三大核心技术风险验证之一）  
> **创建日期**：2026-12-03  
> **输入基线**：[项目计划](../../PROJECT_PLAN.md) · [产品设计基准](../../PRODUCT_DESIGN.md) · [V1.0 范围清单与 G0 审查](../specs/V1_SCOPE_MATRIX.md) · [技术栈调研](../research/TECH_STACK_COMPARISON.md) · [质量标准](../standards/QUALITY_BENCHMARKS.md) · [阶段 1 实测报告](PHASE1_POC_REPORT.md)

---

## 1. 目标、输入基线与验证边界

### 1.1 验证目标

本方案面向后续执行 Agent 与真机测试者（发起人），用于以**最小可行验证原型（Spike PoC）**在真实 iPhone 上系统核验 Fidelune 首版（V1.0）本地文件获取、容器生命周期、外部目录授权、锁屏读取、增量变更检测与云占位保护的客观技术边界，输出**可直接支撑门禁 `G1` 技术定案与阶段 2（`G2`）产品规则冻结的量化证据**。

贯穿全方案的五项核心原则：

1. **少占用手机空间**：坚持**原位只读（In-Place Read-Only）**，绝不因导入或扫描复制用户音频本体；仅持久化轻量化索引与受控去重封面缩略图。
2. **少重复识别**：采用**两阶段增量扫描（快速文件系统元数据快照 Diff → 按需音频解析）**与稳定文件身份重绑，确保未变化文件实现 **0 次音频体打开与 0 次标签重复解析**。
3. **数据可靠性优先**：原始音频及内嵌标签永远只读不改不删；索引、组织成果、持久纠错标记、授权书签与可重建缓存严格按目录与生命周期隔离；在移动、重命名、覆写、撤权、暂不可用或重装场景下，**宁可标记为「暂不可用/待确认」也绝不错误关联或静默丢弃用户组织成果**。
4. **复用优先**：直接复用 Apple 官方 Foundation / UIKit 文件与安全作用域 API、SQLite 以及 P1-T1 已跑通的云端构建与 USB 诊断链路，不自研文件守护进程或盲目堆砌不成熟第三方目录选择插件。
5. **最小可行验证**：只验证 `P1-T3` 必需的平台能力边界与度量指标；**不开发完整曲库界面、不接入全量音频标签解析库、不提前开发云盘 API/OAuth、不实现完整组织成果备份导入导出模块（留归 `G2` 与 `P4-T6`）**。

### 1.2 已有实测基线（不重复验证项）

为避免重复消耗真机时间，以下已在前序任务中获得实测结论的事项直接作为本轮基线：

| 来源 | 已有结论与证据边界 | 对 P1-T3 的直接影响 |
| --- | --- | --- |
| `P1-T1`（`main` 已归档） | Windows → GitHub Actions (`macos-15` / `macos-26` + Xcode 26.3 + Flutter 3.44.0) → 未签名 IPA → Sideloadly 免费个人签名 + USB → iPhone 17（`iPhone18,3`，iOS `27.2.1`）→ `pymobiledevice3` 11.64.0 日志与崩溃回收链路全通。 | P1-T3 复用同一构建、签装与诊断链路，不再重测基础 CI 或崩溃符号化。 |
| `P1-T1`（`main` 已归档） | 同一免费签名身份下，容器 `Documents/p1t1/` 中的单条 `fixture.wav`、`organization.json` 与外部单目录 `.minimalBookmark` 在**划掉重开、受控崩溃重开、同身份覆盖安装（Build 1 → Build 2）及同包主动续签**后均保持可读。见 [P1-T1 报告](PHASE1_POC_REPORT.md#覆盖安装与三项数据保留) 及 [AppDelegate.swift](../../spikes/p1-t1/ios/Runner/AppDelegate.swift)。 | P1-T3 不再重复最小单文件/单次划掉验证，而是扩展至**真实「文件」App 暴露目录、SQLite 数据库 + 书签 + 缓存分层、系统整机重启（Reboot）、Offload、Delete 与换身份重装**。 |
| `P1-T2`（并行音频验证分支） | 已建立 iPhone 17 + 本机扬声器/USB DAC 后台音频运行与锁屏播控基线，及结构化 JSONL 诊断日志与引导式验收面板导出模式。 | P1-T3 仅需最小静音/测试音后台播放句柄即可实测锁屏 I/O 与扫描并发，不重复 P1-T2 的音质、DAC 采样率与 DoP 验证。 |

### 1.3 状态标注约定

本文严格区分三类信息，杜绝把推测写成既成事实：

- **`[已实测]`**：已有本仓库真机记录支撑的客观事实。
- **`[推荐方案]`**：依据 Apple 官方 API 规范与项目原则提出的默认设计方案。
- **`[待实测验证]`**：尚无 iPhone 17（iOS `27.2.1`）实测证据的平台行为或关键假设，必须通过本方案用例给出客观结论。

---

## 2. 推荐的文件访问与存储策略（含备选方案）

### 2.1 双入口原位访问主策略 `[推荐方案]`

结合 `PRODUCT_DESIGN.md`（M2.4）与五项核心原则，首版采用**「容器媒体目录主推 + 外部本地目录/文件原位授权并存」**的双入口策略，**两条路径均严格执行原位只读、零音频复制**：

| 维度 | 入口 A（主推）：应用容器媒体目录 | 入口 B（并存）：外部本地目录 / 单文件授权 |
| --- | --- | --- |
| **音频物理位置** | `<AppContainer>/Documents/Music/` | 用户自选的外部本地位置（如「我的 iPhone」内其他文件夹、已本地化目录等） |
| **系统配置 / API** | `Info.plist` 同时开启 `UIFileSharingEnabled = YES` 与 `LSSupportsOpeningDocumentsInPlace = YES` | `UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)`（单文件模式传入音频 `UTType`，同样 **`asCopy: false`**） |
| **用户传歌方式** | 在 iOS「文件」App「我的 iPhone → Fidelune → Music」直接拷入/移入，或经 Windows / iTunes 文件共享传入 | 在 App 内通过系统选择器一次性授权已有本地目录或音频文件，不移动原件 |
| **空间占用** | 仅占原文件本体 1 份空间（若用户用「移动」而非「拷贝」入容器则净增 0 B） | **0 额外音频副本**（严禁 `asCopy: true` 或后台复制到沙盒） |
| **权限持久性** | 应用容器原生直接可读，无需 Security-Scoped Bookmark | 依赖 `url.bookmarkData(options: .minimalBookmark)` 持久化并在使用时按需 `startAccessingSecurityScopedResource()` |
| **删除 App 影响** | **随容器一并删除**（产品必须显式提醒用户，区分系统「卸载 App」与「删除 App」） | **外部原件不受删除 App 影响**，仅丢失 App 容器内的索引与书签 |
| **典型适用人群** | 追求权限最稳定、锁屏与重扫描最可靠、愿意把曲库统一放在 Fidelune 目录的用户 | 已在手机「文件」中维护现有音乐目录、不想复制占用双倍空间或想多个播放器共享原文件的用户 |

#### 关键配置取舍说明

1. **为什么选择 `UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace` 而非 `UISupportsDocumentBrowser`？**
   - `UISupportsDocumentBrowser = YES` 面向文档编辑器型 App（启动即展示系统文档浏览器作为主界面），与 Fidelune 的三标签音乐播放器架构（资料库 / 音乐 / 设置）不匹配。
   - 同时配置 `UIFileSharingEnabled = YES` 和 `LSSupportsOpeningDocumentsInPlace = YES` 是 Apple 官方用于常规 App 在「文件」App「我的 iPhone」下暴露 `Documents/` 目录的标准方式。
   - **空目录可见性细节 `[待实测验证]`**：iOS「文件」App 在应用 `Documents/` 完全为空时通常隐藏该应用文件夹。因此应用首次启动时应在 `Documents/Music/` 创建 `Music` 子目录并写入一个极小的只读引导文本（如 `README_Put_Audio_Here.txt`，约 200 B，扫描器按白名单后缀自动忽略），以确保「文件」App 立即显示 `Fidelune` 目录。
2. **为什么禁止任何隐式「导入即复制」行为？**
   - 无损专辑动辄 400 MB～2 GB，若选择外部文件时误用 `asCopy: true` 或由 Flutter 插件默认拷贝到 `tmp/`/`Caches/`，手机空间将立即翻倍并产生孤儿副本，直接违背「少占用手机空间」原则。

### 2.2 原生桥接与成熟库复用策略 `[推荐方案]`

基于 `docs/research/TECH_STACK_COMPARISON.md` 的调研与当前 Flutter 生态现状，P1-T3 在文件访问层采用**「薄层 Swift 原生模块 + Flutter MethodChannel + 官方/基础 Dart 能力」**，不依赖第三方目录选择插件：

| 候选组件 | 结论 | 原因与证据边界 |
| --- | --- | --- |
| **Apple Foundation + UIKit 薄层 Swift 桥接** | **首选（P1-T3 直接落地）** | 直接掌控 `UIDocumentPickerViewController(asCopy: false)`、`.minimalBookmark`、`startAccessingSecurityScopedResource`、`FileManager.enumerator` 批量 `URLResourceKey`、`NSFileCoordinator(.immediatelyAvailableMetadataOnly)`、`stat().st_flags & SF_DATALESS`、`NSFilePresenter` 与 `FileProtectionType`。P1-T1 已证明该薄层 Swift 桥接仅需 ~150 行即可在云构建与真机稳定运行。 |
| `path_provider`（官方） | **辅助复用** | 用于 Dart 侧获取容器标准路径（如 SQLite 数据库与诊断报告目录），但不负责外部目录安全作用域授权。 |
| `file_picker` | **不用于外部目录持久授权** | 其 iOS 目录选择返回普通路径字符串且部分路径模式易触发临时拷贝，无法直接向业务层暴露可持久化的 `.minimalBookmark`、`isStale` 刷新与 `SF_DATALESS` 拦截控制。 |
| `file_selector`（官方） | **暂不适用** | 阶段 0 已核查其 iOS 平台不支持目录选择。 |
| `dir_picker` | **不纳入首轮依赖** | 社区维护规模与对云占位/书签 stale/锁屏 I/O 的可控性不足，反而增加排查复杂度。 |

### 2.3 备选方案与降级切换决策矩阵

只有当真机实测触发明确失败条件时，才按以下顺序切换备选方案，**不凭猜测提前降级**：

| 风险场景 | 触发条件（来自真机实测） | 推荐备选 / 降级方案 | 对阶段 2 / V1.0 的产品影响 |
| --- | --- | --- | --- |
| **外部目录书签跨重启失效** | `FT-03` 中「我的 iPhone」外部目录在冷重启或系统整机重启后稳定无法解析/恢复权限 | ① 先对照不含 `.minimalBookmark`（传 `options: []`）的标准书签选项重测；<br>② 若仍受系统限制，则将「应用容器媒体目录」升格为唯一免重授权长期源，外部目录降级为「失效时一键重新授权 + 自动 Relink 恢复索引」并前置风险说明。 | 写入 `G2` 外部源重连交互，绝不改用复制文件绕过。 |
| **前台目录监听不可靠** | `FT-06` 中 `NSFilePresenter` 或 `DispatchSource` 对外部目录漏报、延迟 > 5 秒或仅捕获部分操作 | 放弃前台实时监听作为主路径，正式锁定 **「应用启动 / 切回前台 / 进入目标视图触发 Stage A 增量快照 + 手动刷新兜底」**（符合 `PROJECT_PLAN.md` 既定 `G1` 分支预案）。 | 写入 `G2` 文件夹自设专辑同步规则。 |
| **锁屏期间无法新开外部文件** | `FT-05` 中已打开音频可继续播放，但锁屏 > 15 秒后切到下一首外部文件报错（`NSFileReadNoPermissionError` 或作用域拒绝） | ① 核验并记录文件实际 `FileProtectionType`；<br>② 若仅因安全作用域未对父目录保持，则在「活跃播放会话期间」保持当前播放曲目所属授权根的单个 `startAccessingSecurityScopedResource()` 并在停播释放；<br>③ 若属系统对外部文件强制 `FileProtectionType.complete`，则确认容器内是否不受影响（容器内设为 `.completeUntilFirstUserAuthentication`），并将该系统限制明确写入 `G1` 报告与用户指引。 | 明确告知用户外部目录锁屏连播边界或优先推荐放入容器媒体目录。 |
| **云占位零物化判定漏判** | `FT-07` 中某 File Provider 下 `SF_DATALESS` 或 `ubiquitousItemDownloadingStatusKey` 未能拦截并触发整文件下载 | 采用**三层串联门禁**：① `NSFileCoordinator(.immediatelyAvailableMetadataOnly)` + `promisedItemResourceValues`；② `isUbiquitousItemKey` & `ubiquitousItemDownloadingStatusKey != .current`；③ `stat().st_flags & SF_DATALESS != 0` 与 `totalFileAllocatedSizeKey == 0 && fileSizeKey > 0` 启发式拦截；并禁止对非本地卷执行自动枚举。 | 将实测可控/不可控 Provider 列表写入 `G1`，仍不提前接入云盘 API。 |
| **免费侧载不支持系统 Offload** | `FT-09` 实测 iOS「设置 → iPhone 储存空间」对 Sideloadly 侧载包不提供「卸载 App」按钮 | 在 `G1` 报告中如实标记**「免费侧载环境无法直接复现 App Store 语义的 Offload，归为条件受限待测项」**；采用「同身份覆盖安装 + 主动续签 + App 容器目录保护属性核验」作为可测替代基线，若未来启用 TestFlight/App Store 渠道时再补测真实 Offload。 | 明确区分「系统 Offload（App Store 场景）」与「侧载续签/覆盖安装」两套用户说明。 |

---

## 3. 文件访问、授权、索引、缓存与增量扫描的关系

### 3.1 模块关系与端到端数据流

```mermaid
flowchart TD
    UserFiles["iOS 文件 App / 外部本地目录"] -->|"入口 A: 容器 Documents/Music (直接只读)"| RootMgr["授权根与路径管理层 (SourceRoot + BookmarkStore)"]
    UserFiles -->|"入口 B: UIDocumentPicker (asCopy: false)"| RootMgr

    RootMgr -->|"按根成对 start/stop Security Scope"| StageA["Stage A: 零物化目录枚举与属性快照 (FileManager + URLResourceValues + SF_DATALESS)"]

    StageA -->|"拦截未物化云占位"| CloudGuard["云占位保护记录 (跳过, 0 open, 不触发下载)"]
    StageA -->|"整根不可达 / 书签失效"| RootProtect["整根熔断保护 (保留灰显索引与组织成果, 等待重新授权)"]
    StageA -->|"本地可用条目快照 (path, size, mtime, genId, fileResId)"| DiffEngine["变更检测与身份重绑引擎 (Snapshot Diff + Identity Matcher)"]

    DiffEngine -->|"未变化 (Fast-Path)"| Skip["直接跳过 (0 文件打开, 0 标签解析, 0 封面解码)"]
    DiffEngine -->|"同根移动 / 重命名"| Rebind["更新 relative_path, 保留 track_id 与组织成果 (0 标签重解析)"]
    DiffEngine -->|"新增 / 内容修改 / 覆写"| StageB["Stage B: 受限并发只读解析队列 (仅读头与标签 + 按需算 partial_hash)"]
    DiffEngine -->|"单文件缺失"| MarkMissing["标记 unavailable (保留 track_id, 组织成果与纠错标记)"]

    StageB -->|"批量事务写入 (SQLite WAL)"| IndexDB[("索引与组织数据库 (Library/Application Support)")]
    Rebind --> IndexDB
    MarkMissing --> IndexDB
    RootProtect --> IndexDB

    StageB -->|"按 artwork_hash 去重缩放"| ArtCache[("可重建封面缩略图缓存 (Library/Caches)")]
    IndexDB -->|"按 track_id + source_root_id 解析原位 URL"| Playback["只读播放句柄 (按需打开原文件, 绝不复制)"]
    RootMgr -->|"播放期提供活跃安全作用域"| Playback
```

### 3.2 核心协同边界与运行规则

1. **授权根（`SourceRoot`）与曲目（`Track`）解耦**：
   - `tracks` 表**绝不保存写死的 iOS 绝对沙盒路径**（如 `/var/mobile/Containers/Data/Application/<随机UUID>/Documents/Music/...`），而是保存 `(source_root_id, relative_path)`。
   - 对容器目录：`source_root_id = "container_music"`，运行时动态拼接 `FileManager.urls(for: .documentDirectory)` 根路径，天然免疫应用重装或系统更新引发的容器 UUID 变化。
   - 对外部目录：`source_root_id = <root_uuid>`，运行时先从 `source_roots` 取出 `.minimalBookmark` 解析得到当前有效根 `URL`，再拼接 `relative_path`（或通过单文件书签直接解析）。
2. **Security-Scoped Resource 零泄漏原则**：
   - **扫描期**：仅对当前正在枚举的单个 `SourceRoot` 调用一次 `rootURL.startAccessingSecurityScopedResource()`，扫描结束或异常取消时通过 `defer` 立即调用 `stopAccessingSecurityScopedResource()`。对子条目遵循 Apple 文档指引按需检查访问权并配对释放，绝不对上千个文件持续占用安全作用域句柄。
   - **播放期**：仅在打开/播放外部曲目时对所需曲目（或所属根）保持最多 1～2 个活跃作用域（当前曲 + 预备下一曲），切歌或停播后立即释放前一个作用域，防止触及 iOS 内核 sandbox extension / 文件描述符上限。
   - **Stale Bookmark 刷新**：当 `URL(resolvingBookmarkData:..., bookmarkDataIsStale: &isStale)` 返回 `isStale == true` 且仍能成功 `startAccessingSecurityScopedResource()` 时，立即重新生成新的 `.minimalBookmark` 并原子覆盖写回 `Application Support`，避免下次重启彻底失效。
3. **扫描与播放的并发隔离**：
   - 扫描任务运行在低优先级后台队列（Swift `Task(priority: .utility)` / 后台串行或受限并发 `maxConcurrent = 2`），SQLite 采用 `WAL` 模式并按批次（如每 50～100 条）提交事务。
   - 任何时候用户切回后台、退出页面或手动取消扫描，均可按 `scan_run_id` 安全中断：已提交批次保持完整，未扫描完的条目**不触发缺失判定**（缺失判定仅在某一授权根完整枚举结束后才执行！），杜绝中断扫描导致曲库被误标为缺失。

---

## 4. 数据分层持久化与生命周期矩阵

### 4.1 沙盒目录落位规范 `[推荐方案]`

| 逻辑类别 | 具体保存内容 | 目标沙盒路径 | 文件 App 可见 | 可一键重建 | `FileProtectionType` `[推荐]` | `isExcludedFromBackup` `[待确认]` |
| --- | --- | --- | --- | --- | --- | --- |
| **原始音频媒体（容器模式）** | 用户拷入的 FLAC/WAV/ALAC/MP3 等原始音频及外部导入歌词 | `Documents/Music/` | **是** | 否（用户资产） | 遵循系统默认（入库校验实际值，通常 `.completeUntilFirstUserAuthentication`） | **建议 `true`**（避免数十 GB 音频撑爆用户 5 GB 免费 iCloud 空间；见第 11 节待确认决策） |
| **曲库基础索引** | `source_roots`、`tracks`、文件系统指纹、已解析只读标签、扫描审计日志 `scan_runs` | `Library/Application Support/Fidelune/library.sqlite`（含 `-wal`/`-shm`） | **否** | **部分可重建**（原文件扫描可重建基础索引，但稳定 `track_id` 关联需保留） | `.completeUntilFirstUserAuthentication`（保证锁屏切歌可查库） | `false`（体积极小，随设备备份有助防丢） |
| **用户组织与持久纠错数据** | 收藏、自定义歌单及排序、多维分类、自设专辑映射、方案 B 持久纠错标记、30 天限期恢复记录（P1-T3 以轻量测试组织表模拟） | 同 `Library/Application Support/Fidelune/library.sqlite`（或独立同目录数据库） | **否** | **不可重建**（核心用户成果） | `.completeUntilFirstUserAuthentication` | `false` |
| **外部授权书签** | 各外部目录/单文件的 `.minimalBookmark` 二进制与最近解析时间、状态 | `Library/Application Support/Fidelune/bookmarks/`（或入库 BLOB） | **否** | 不可自动重建（失效后需用户重新授权） | `.completeUntilFirstUserAuthentication`（保证锁屏读取外部文件可恢复授权 `[待实测验证]`） | **`true`**（书签与本机卷/设备强绑定，跨机恢复通常无效） |
| **可重建媒体缓存** | 去重缩放后的专辑封面缩略图（如按 `artwork_sha256` 命名，限长边像素）、未来可选短期读取缓冲 | `Library/Caches/Fidelune/artwork/` | **否** | **完全可重建** | `.completeUntilFirstUserAuthentication` | 系统自动排除 |
| **瞬态临时文件** | 日志导出/校验的瞬态打包文件 | `tmp/fidelune-export/` | **否** | **完全可重建**（用完即删） | 系统默认 | 系统自动排除 |

> **关键隔离红线**：
> - `Documents/` 仅放用户可见的 `Music/`（及可选极简说明文件），**严禁把 SQLite 数据库、书签、缓存放进 `Documents/`**，防止用户在「文件」App 中误删或误改数据库导致组织成果损毁。
> - 一键「清理临时缓存」**只清空 `Library/Caches/Fidelune/` 与 `tmp/`**，绝不触碰 `Documents/Music/` 与 `Library/Application Support/Fidelune/`。

### 4.2 全生命周期保留预期与验证标注

| 生命周期操作 | `Documents/Music`（容器音频） | `Application Support`（索引/组织/纠错） | `Application Support`（外部书签有效性） | `Library/Caches`（封面缓存） | 外部目录原始音频 | 当前证据状态 |
| --- | --- | --- | --- | --- | --- | --- |
| 应用划掉冷重启 | 保留 | 保留 | 保留且可恢复 | 保留 | 不受影响 | `[已实测]`（P1-T1 单目录已证，P1-T3 扩至完整分层） |
| iPhone 整机重启（Reboot） | 保留 | 保留 | 预期可恢复（或 `isStale` 后可刷新） | 保留 | 不受影响 | `[待实测验证]`（`FT-03`） |
| 一键清理临时缓存 | 保留 | 保留 | 保留 | **清空并可按需重建** | 不受影响 | `[待实测验证]`（`FT-08`） |
| 同身份覆盖安装（Build 1 → Build 2） | 保留 | 保留 | 保留且可恢复 | 预期保留 | 不受影响 | `[已实测]`（P1-T1 基线，P1-T3 复核 DB+Caches，`FT-09`） |
| 同身份主动续签 | 保留 | 保留 | 保留且可恢复 | 预期保留 | 不受影响 | `[已实测]`（P1-T1） |
| 系统「卸载 App」（Offload）后重装 | Apple 文档预期保留 | Apple 文档预期保留 | 书签保留，跨重装权限有效性需核验 | 可能被系统清理 | 不受影响 | `[待实测验证]`（`FT-09`；免费侧载是否展示该入口本身待核验） |
| 系统「删除 App」（Delete）后重装 | **全部删除** | **全部删除** | **全部删除** | **全部删除** | **完全保留** | `[待实测验证]`（`FT-10`，仅用隔离测试副本确认并固化风险提醒依据） |
| 更换签名身份 / 更换 Bundle ID 安装 | **新容器为空（与旧容器隔离）** | **新容器为空** | **新容器无旧书签** | **新容器为空** | **完全保留** | `[待实测验证]`（`FT-10`，支撑首版「组织成果备份」必要性） |

---

## 5. 文件身份、变更判定与按需重解析机制

### 5.1 为什么不能只靠路径或修改时间？

1. **路径不稳定**：iOS 沙盒容器 UUID 可能变化；用户在「文件」App 重命名专辑文件夹或整理层级会导致路径改变；外部目录也可能被重命名。
2. **仅看 `mtime` 存在漏判与误判**：部分文件拷贝或标签工具可能保持原 `mtime` 或精度仅到秒级；同一路径被同字节大小的新文件覆写时，仅靠 `fileSize` 会漏检。
3. **不能对全库做全文件 SHA-256**：对上万首（数百 GB）无损音乐每次扫描读取全文件哈希会引发剧烈磁盘 I/O 与耗电，严重违背「少重复识别」与「不抢占播放」原则。

### 5.2 三层文件身份与轻量指纹设计 `[推荐方案]`

对每条已入库曲目维护以下字段：

1. **业务稳定主键（永不因文件移动改变）**：
   - `track_id`（UUIDv4）：所有收藏、歌单、分类、自设专辑与纠错标记只外键引用 `track_id`。
2. **Stage A 快速元数据快照（仅 `URLResourceValues`，0 字节文件体读取）**：
   - `source_root_id` + `relative_path`（规范化后的相对路径，保留原始大小写但注意 APFS 默认大小写不敏感特性）
   - `file_size`（`fileSizeKey`，字节数）
   - `mtime_ns`（`contentModificationDateKey`，高精度时间戳）
   - `generation_id`（`generationIdentifierKey` 序列化字节——Apple 官方用于检测文件数据内容变更的不透明代数标识 `[待实测验证]`）
   - `fs_resource_id`（`fileResourceIdentifierKey` 序列化字节——同卷 APFS inode/文件对象标识 `[待实测验证]`）
   - `document_id`（`documentIdentifierKey`——文档逻辑 ID，作为同卷移动辅助信号 `[待实测验证]`）
3. **Stage B 按需轻量内容指纹（仅在首次入库、内容变更或移动重绑核验时计算）**：
   - `partial_content_hash` = `SHA-256( uint64_be(file_size) || file[0 .. min(64KB, size)] || file[max(0, size-64KB) .. size] )`
   - 仅读取至多 **128 KB** 即可覆盖常见音频文件头（ID3v2、FLAC METADATA_BLOCK、MP4/ALAC `moov/ilst`、WAV RIFF 头）与尾部标签（ID3v1、APEv2、尾部 `moov`），计算耗时通常 < 1 ms/文件，避免扫描整首百 MB 无损音频。
   - **防误关联补充锚点**：同时持久化已解析出的 `duration_ms`、`sample_rate`、`bit_depth`、`title_raw`、`album_raw`、`artwork_hash`。

### 5.3 变更判定与重解析决策矩阵

每次对单个 `SourceRoot` 执行增量扫描时，先通过 Stage A 单次枚举获取目录内全部候选音频条目的 `URLResourceValues` 快照，再与数据库该根的存量记录做集合比对：

| 场景类别 | Stage A 检测信号 | 进一步核验动作 | 对 `track_id` 与组织成果的处理 | 是否触发 Stage B 标签重解析 | 是否触发封面重解码 |
| --- | --- | --- | --- | --- | --- |
| **1. 未变化（Fast-Path）** | `relative_path` 命中 **且** `file_size` 相同 **且** `mtime_ns` 相同 **且**（若可得）`generation_id` 相同 | **无（直接跳过）** | 保持不变，更新 `last_seen_scan_id` | **否（0 次 open）** | **否（0 次）** |
| **2. 同根内移动 / 重命名（内容未改）** | 旧 `relative_path` 消失，新 `relative_path` 出现；且两者命中同一 `fs_resource_id`（或 `document_id`），且 `file_size` + `mtime_ns` + `generation_id` 未变 | 若 `fs_resource_id` 不可用或变化，仅对候选同 `file_size` 文件按需计算 `partial_content_hash` 确认严格一致 | **重绑原 `track_id`**，仅更新 `relative_path` 与所在目录字段；保留全部收藏/分类/歌单/纠错标记；同步自设专辑归属 | **否（0 次重解析）** | **否（0 次）** |
| **3. 同路径标签/内容微调** | `relative_path` 命中，但 `generation_id` 或 `mtime_ns` 或 `file_size` 任一变化 | 读取文件头并计算新 `partial_content_hash`；比对新旧 `duration_ms` / 音频规格 / 主标题 | 若 `partial_content_hash` 居然相同（如仅 `touch` 修改了 `mtime`）：仅刷新 `mtime_ns` 跳过解析；若头部/标签变化但音频本体一致：保留 `track_id` 更新只读元数据 | **是（1 次）** | 仅当新提取 `artwork_hash` 不在 `Caches` 时解码，否则复用缓存 |
| **4. 同路径被完全覆写为另一首音频（防误关联关键）** | `relative_path` 命中，且 `generation_id` / `mtime_ns` / `file_size` 变化（或同大小不同内容） | 重新计算 `partial_content_hash` 与头部解析；检测到 `partial_content_hash` 突变 **且**（时长差 > 2 秒 **或** 采样率/编码与核心标签同时突变） | **防误关联保护**：不把新音频静默冒充为旧曲目；将旧 `track_id` 转为 `replaced_or_missing`（保留旧曲组织归属不被错误挂到新歌上），为新文件分配新 `track_id` 并记录 `replacement_conflict` 诊断事件（正式交互交 `G2` 定案） | **是（1 次）** | 仅当 `artwork_hash` 为新封面时解码 |
| **5. 全新音频文件** | 新 `relative_path`，且未与本轮任何缺失条目匹配上 `fs_resource_id` 或 `partial_content_hash` | 走 Stage B 完整只读头解析与 `partial_content_hash` 提取 | 分配全新 `track_id` 入库 | **是（1 次）** | 按 `artwork_hash` 去重，已存在同封面则 0 次重解码 |
| **6. 单文件被删或移出授权根** | 该授权根**完整枚举成功**，但某已入库 `relative_path` 未出现且未被同根移动重绑消耗 | 再次轻检原相对路径 `fileExists == false` | 标记 `status = unavailable`（灰显）；**绝不自动删除 `track_id`、收藏、歌单、分类或持久纠错标记** | **否** | **否** |
| **7. 整根不可达 / 扫描中途取消** | 书签解析失败、`startAccessing` 返回 `false`、根目录不可枚举或 `cancelled == true` | **立即熔断**，禁止执行缺失清理阶段 | 保持该根下存量记录状态（仅在根授权失效时把根状态置为 `root_unavailable`），待重新授权后按 `relative_path` → `fs_resource_id` → `partial_content_hash` 顺序自动 Relink | **否** | **否** |
| **8. 云占位未物化条目** | Stage A 命中 `isUbiquitousItem && downloadingStatus != .current` **或** `stat().st_flags & SF_DATALESS != 0` **或** (`fileSize > 0 && totalFileAllocatedSize == 0`) | **立即拦截跳过**，严禁打开文件句柄或调用解析器 | 写入诊断计数 `cloud_placeholders_skipped` 与可见提示状态，不进入常规本地可播曲库 | **否（严禁 open）** | **否** |

> **关键待验证点 `[待实测验证]`**：`generationIdentifierKey`、`fileResourceIdentifierKey` 与 `documentIdentifierKey` 在 iOS `27.2.1` 下对「容器内 `Documents/Music/`」和「外部『我的 iPhone』授权目录」是否均返回非空值，以及在移动、重命名、覆写、整机重启后的真实行为，将在 `FT-02` 与 `FT-03` 中逐项记录真机原始值。若外部目录上 `generationIdentifierKey` 返回 `nil`，则回退为 `file_size + mtime_ns`（并明确记录「同大小同秒覆写」边界风险）。

---

## 6. 手机额外存储占用与重复识别的量化测量方法

### 6.1 手机额外存储占用测量方案

#### 定义与公式

1. **原始音频占用** $S_{\text{raw}}$：当前已纳入扫描范围的全部音频文件逻辑大小之和（容器内 + 外部目录）。
2. **容器分目录统计**（每次测试节点由 Swift 原生遍历 App 沙盒计算**逻辑大小 `fileSizeKey`** 与 **APFS 实际分配块大小 `totalFileAllocatedSizeKey`** 双口径）：
   - $S_{\text{Documents}}$：`Documents/` 总占用（其中区分用户主动拷入的容器音频 $S_{\text{container\_audio}}$ 与非音频拷贝残留 $S_{\text{dup\_audio}}$）；
   - $S_{\text{AppSupport}}$：`Library/Application Support/Fidelune/`（SQLite 主库 + `-wal` + `-shm` + 书签）；
   - $S_{\text{Caches}}$：`Library/Caches/Fidelune/`（去重缩放封面缩略图）；
   - $S_{\text{tmp}}$：`tmp/`（常规运行与扫描结束后应为 `0 B`）。
3. **非原始音频额外空间开销与开销率**：
   $$S_{\text{extra}} = S_{\text{dup\_audio}} + S_{\text{AppSupport}} + S_{\text{Caches}} + S_{\text{tmp}}$$
   $$\eta_{\text{overhead}} = \frac{S_{\text{extra}}}{S_{\text{raw}}} \times 100\%$$

#### 采集与交叉校验步骤

1. **App 内自动遥测**：在「首次扫描前」「容器导入首扫后」「外部目录授权首扫后」「连续重复扫描 5 次后」「执行一键清缓存后」5 个检查点自动输出 JSON 快照，包含各目录逻辑字节数、APFS 分配字节数、SQLite 文件数与封面缓存文件数。
2. **系统设置交叉核对**：在「外部目录授权首扫后」与「一键清缓存后」，打开 iPhone「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」，记录系统显示的 **「App 大小」** 与 **「文稿与数据」** 数值并截图对照，确认不存在隐藏在系统框架或临时目录中的隐性拷贝。

#### 空间占用量化验收标准

| 指标 | PASS 标准 | FAIL 标准 |
| --- | --- | --- |
| 外部目录原位授权音频复制量 $S_{\text{dup\_audio}}$ | 严格 `= 0 B` | 出现任何外部音频被复制到 `Documents/`、`Caches/` 或 `tmp/`（`> 0 B`） |
| 封面去重效果（3 首同封面 2 MB 样本） | 缩略图目录仅生成 **1 个** 缩放缓存文件，占用 ≤ 300 KB（相比原 3×2 MB = 6 MB 节省 ≥ 95%） | 生成 3 份重复封面，或原封不动缓存 2 MB 原图 |
| 连扫 5 轮后的空间稳定性 | 第 5 轮相对第 1 轮后 $S_{\text{extra}}$ 增长 ≤ 64 KB（仅 WAL 正常波动），`tmp/` 严格 `= 0 B` | 每次重扫均持续增长（如 WAL 泄漏、封面重复落盘或临时文件未删） |
| 一键清缓存有效性与隔离性 | 清缓存后 $S_{\text{Caches}} = 0\text{ B}$；同时 $S_{\text{AppSupport}}$ 中索引/组织/书签条目数 100% 不变 | 清缓存失败、残留缩略图，或误删 `Application Support` / `Documents/Music` 数据 |

### 6.2 重复识别情况测量方案

#### 强制内置的 5 项原子埋点计数器（按单次 `scan_run_id` 独立清零计数）

在 Swift 扫描管线与只读探针的唯一入口处强制埋点，杜绝绕过统计：

| 计数器 | 统计位置 | 工程含义 |
| --- | --- | --- |
| `stat_entries_inspected` | Stage A 目录枚举每读取一个条目的 `URLResourceValues` 时 `+1` | 文件系统枚举与属性检查工作量 |
| `file_content_opens` | 任何实际调用 `FileHandle` / `open()` 读取音频文件内容字节处 `+1` | 真实磁盘内容 I/O 次数（含计算 `partial_content_hash` 或标签解析） |
| `metadata_parse_count` | Stage B 执行音频格式头与标签只读解析入口 `+1` | 音频元数据识别次数 |
| `artwork_decode_count` | 封面图片解码与缩放落盘入口 `+1` | 高耗时的封面解码次数 |
| `db_write_rows` | SQLite 实际执行 `INSERT`/`UPDATE`/`DELETE` 的变更行数 | 数据库写入开销（不含 `scan_runs` 审计表自身 1 行） |

同步记录三段耗时：`stage_a_enum_ms`、`stage_b_parse_ms`、`db_commit_ms`，以便后续定位瓶颈。

#### 重复识别率公式与验收门槛

对一次已知包含 $N_{\text{unchanged}}$ 个未变化文件与 $N_{\text{changed}}$ 个实际新增/内容变化文件的增量扫描：

$$\text{RedundantParseRate} = \begin{cases} 0\%, & \text{if } N_{\text{unchanged}} = 0 \\ \dfrac{\max(0,\; \text{metadata\_parse\_count} - N_{\text{changed}})}{N_{\text{unchanged}}} \times 100\%, & \text{if } N_{\text{unchanged}} > 0 \end{cases}$$

| 扫描对照场景（设曲库规模为 $N$，本轮基础包 $N \ge 15$） | `file_content_opens` PASS 标准 | `metadata_parse_count` PASS 标准 | `artwork_decode_count` PASS 标准 | `RedundantParseRate` PASS 标准 |
| --- | --- | --- | --- | --- |
| **场景 1：首次空库全量扫描** | $= N_{\text{valid\_audio}}$ | $= N_{\text{valid\_audio}}$ | $= N_{\text{unique\_artworks}}$（同封面去重） | 不适用（基线建立） |
| **场景 2：无任何变更重扫**（冷启动重扫 / 切前台重扫 / 手动重扫） | **`= 0`** | **`= 0`** | **`= 0`** | **`= 0%`** |
| **场景 3：仅修改或新增 $k$ 个文件**（如 $k = 2$） | $= k$（同大小/覆写场景允许对候选核验） | **`= k`** | $\le k_{\text{new\_unique\_art}}$ | **`= 0%`** |
| **场景 4：仅同根内移动/重命名 $m$ 个文件**（内容未改，如 $m = 2$） | `= 0`（若 `fs_resource_id` 稳定可用）；或 $= m$（若回退到 `partial_content_hash` 重绑，须日志明示原因） | **`= 0`** | **`= 0`** | **`= 0%`** |

---

## 7. 真机验证用例矩阵（`FT-01` ～ `FT-10`）

为降低发起人操作负担，所有用例按**「先无损功能验证 → 再空间与稳定性压测 → 最后破坏性生命周期验证」**排序。执行 Agent 应在验证 App 首页按 `FT-01`～`FT-10` 顺序提供一键操作按钮与自动比对结果卡片，尽量减少手工核对。

### 执行总览与预计耗时

| 编号 | 验证主题 | 是否破坏容器 | 预计操作时间 |
| --- | --- | --- | --- |
| `FT-01` | 容器「文件」App 暴露、批量拷入/移出、原文件零改写与零复制 | 否 | 3 分钟 |
| `FT-02` | 增量扫描、无变化零重复识别、移动/重命名/覆写/删除与防误关联 | 否 | 5 分钟 |
| `FT-03` | 外部目录与单文件原位授权、深层遍历、冷重启与整机重启（Reboot）书签恢复 | 否 | 4 分钟 |
| `FT-04` | 外部目录改名/移动、单文件移走、授权失效/撤权与重新授权 Relink | 否 | 4 分钟 |
| `FT-05` | 锁屏文件读取（已打开继续读 vs 锁屏新开下一首；容器 vs 外部双对照） | 否 | 4 分钟 |
| `FT-06` | 前台监听（`NSFilePresenter` / `DispatchSource`）vs 增量快照 + 后台补扫 + 中断与播放并发 | 否 | 4 分钟 |
| `FT-07` | 云占位文件本地扫描保护（iCloud Drive 未物化拦截；可选第三方云盘补充） | 否 | 3 分钟 |
| `FT-08` | 额外存储占用、5 轮重扫膨胀回归与一键清缓存隔离验收 | 否 | 2 分钟 |
| `FT-09` | 同身份覆盖安装（Build 1 → Build 2）与系统「卸载 App」（Offload）核验 | 低（保留数据） | 3 分钟 |
| `FT-10` | 「删除 App」（Delete）后重装与换签名身份/换 Bundle ID 隔离验证（仅限可丢弃副本） | **是（销毁测试容器）** | 3 分钟 |

---

### `FT-01`：容器「文件」App 暴露、批量拷入/移出与原文件零改写

- **对应要求**：M2.4 应用媒体目录可见性、批量导入与原音频只读红线。
- **前置条件**：首次安装并打开 `Fidelune P1-T3 (Build 1)`；测试素材包 `fixtures-p1t3/` 已准备在 iPhone「文件」App 的「我的 iPhone → P1T3-Source」中（含已知的 `manifest-sha256.json`）。
- **操作步骤**：
  1. 打开验证 App（首次启动自动创建 `Documents/Music/` 与引导文本），切到 iOS「文件」App →「我的 iPhone」。
  2. 核对是否可见 `Fidelune P1-T3` 文件夹及其内 `Music` 目录，确认看不到任何 `.sqlite`、书签或缓存文件。
  3. 将 `P1T3-Source/container_batch/`（12 个多格式+深层子目录+3 首同大封面+特殊字符+坏文件，约 20 MB）批量拷贝到 `Fidelune P1-T3/Music/`。
  4. 回到 App 点击「执行容器首次扫描（FT-01）」，等待完成。
  5. 点击「校验全部源文件 SHA-256」，记录与 `manifest-sha256.json` 的比对结果。
  6. 切回「文件」App 从 `Music/` 移出 1 个音频文件，回到 App 再次点击「扫描容器」验证移出被感知。
- **预期结果与采集证据**：
  - 「文件」App 可见 `Fidelune P1-T3/Music`，且仅见媒体目录（无隐藏数据库暴露）。
  - 扫描识别全部有效音频（跳过非音频文本与 0 字节/损坏文件且不崩溃），日志记录每条 `relative_path`、解析规格及耗时。
  - 所有音频文件 SHA-256 与拷入前 100% 一致；移出 1 个文件后该曲目标为 `unavailable`。
- **PASS 判定标准**：
  - 「文件」App 暴露正常且无内部持久化文件泄漏；
  - 全部有效音频 100% 入库、坏文件安全跳过零崩溃；
  - 100% 原始音频文件扫描后 SHA-256 与基线严格一致（0 字节改写）；
  - 移出文件被准确检出。
- **FAIL 判定标准**：
  - 「文件」App 看不到应用文件夹（须排查 `Info.plist` 键值或空目录规则）；
  - 出现任意文件哈希变化、扫描崩溃或数据库暴露在 `Documents/` 中。

---

### `FT-02`：增量扫描、零重复识别与文件异动防误关联

- **对应要求**：少重复识别原则、数据可靠性优先原则、文件变更判定机制。
- **前置条件**：紧接 `FT-01` 完成状态；在 App 内点击「为测试曲目写入模拟组织标记」（为其中 4 首写入模拟收藏、歌单顺序、分类与纠错标记，并记录其 `track_id`）。
- **操作步骤**：
  1. **无变化重扫**：不改任何文件，连续点「执行增量扫描」；随后划掉 App 冷启动再点一次「执行增量扫描」。
  2. **同根内重命名与移动**：在「文件」App 的 `Music/` 内，将已收藏的曲目 A 改名（如 `trackA.flac` → `trackA_renamed.flac`），并将已收藏的曲目 B 移动到新建子目录 `Music/MovedSub/` 中。回 App 点击「执行增量扫描」。
  3. **同路径内容修改（标签/文件变长）**：用准备好的已改标签版本覆盖 `Music/` 中的曲目 C（文件大小变化）。回 App 点击「执行增量扫描」。
  4. **同大小覆写为完全不同的另一首歌（防误关联测试）**：在 `Music/` 中，用事先准备好的**严格相同字节数、但不同时长/不同音频内容的替换文件**覆盖已收藏的曲目 D。回 App 点击「执行增量扫描」。
  5. **删除单文件**：在「文件」App 删除已标记纠错的曲目 E。回 App 点击「执行增量扫描」。
- **预期结果与采集证据**：
  - 步骤 1：两次无变化重扫 `file_content_opens == 0`、`metadata_parse_count == 0`、`artwork_decode_count == 0`。
  - 步骤 2：曲目 A、B 的 `track_id` 与模拟收藏/分类完全保留，仅 `relative_path` 更新，`metadata_parse_count == 0`、`artwork_decode_count == 0`；日志如实记录是通过 `fs_resource_id` 还是回退 `partial_content_hash` 完成重绑。
  - 步骤 3：仅曲目 C 触发 `metadata_parse_count == 1`，其余未变文件 `0` 次解析，`track_id` 保留且元数据更新。
  - 步骤 4：曲目 D 的覆写被检出（记录 `generation_id` 与 `mtime_ns` 实际变化情况），系统识别为「疑似替换为不同曲目」并触发 `replacement_conflict` 保护，**未把旧曲目 D 的收藏错误套在新歌上**。
  - 步骤 5：曲目 E 状态变为 `unavailable`，其模拟组织记录与纠错标记仍完整保留在数据库中。
- **PASS 判定标准**：
  - 无变化重扫 `RedundantParseRate == 0%`（严格 0 open / 0 parse / 0 decode）；
  - 移动/重命名 100% 保留 `track_id` 与组织数据且 0 次重解析；
  - 同大小覆写被检出且未发生静默误关联；
  - 单文件删除不丢失持久组织与纠错标记。
- **FAIL / DEGRADE 判定标准**：
  - 任意未变化文件触发重解析（`RedundantParseRate > 0%`）→ **FAIL**（须修复 Stage A 快照键对比逻辑）；
  - 移动/重命名后变成“删旧增新”导致组织丢失 → **FAIL**；
  - 若系统 `generationIdentifierKey` 对同大小同秒覆写未变导致漏检 → 记录为**系统限制发现**，评估是否补充快速头探测或纳入 `G2` 边界说明。

---

### `FT-03`：外部目录与单文件原位授权及跨重启 Bookmark 恢复

- **对应要求**：外部本地目录/单文件授权、深层遍历、Security-Scoped Bookmark 跨冷重启与整机重启恢复。
- **前置条件**：在「文件」App「我的 iPhone」下新建独立外部目录 `P1T3-External/`（位于 Fidelune 容器之外），放入包含 4 层嵌套子目录的 6 个音频测试文件；另在同一外部根旁放 1 个独立音频文件 `single_external.flac`。
- **操作步骤**：
  1. 在 App 点击「授权外部目录（asCopy: false）」，选择 `我的 iPhone → P1T3-External`。
  2. 点击「授权单个外部文件（asCopy: false）」，选择 `single_external.flac`。
  3. 观察 App 立即完成深层遍历入库与单文件入库；点击「为外部曲目写入模拟组织标记」；核对空间统计中容器 `Documents/` 新增音频为 `0 B`。
  4. **应用划掉冷重启**：从任务切换器彻底划掉 App，等待 5 秒后重新打开，点击「校验全部外部书签与读取测试（FT-03A）」（检查能否恢复 URL、枚举深层目录、读取首个音频前 4 KB 字节、`isStale` 标志）。
  5. **iPhone 整机重启（Reboot）**：将 iPhone 关机再开机，输入锁屏密码解锁后打开 App，点击「校验全部外部书签与读取测试（FT-03B）」。
- **预期结果与采集证据**：
  - 原位授权不产生任何容器内音频拷贝；深层 4 层目录全部枚举成功。
  - 划掉冷重启与整机重启后，目录书签与单文件书签均能解析并成功读取音频字节；若出现 `isStale == true`，自动刷新并落盘新书签且日志明示。
  - 记录外部目录条目的 `fileResourceIdentifierKey`、`documentIdentifierKey`、`generationIdentifierKey` 在重启前后是否保持一致（`[待实测验证]`）。
- **PASS 判定标准**：
  - 容器内外部音频拷贝量 `= 0 B`；
  - 4 层深层目录遍历与读取 100% 成功；
  - 划掉重开 **及** 整机重启后，外部目录书签与单文件书签均恢复可读（允许 `isStale == true` 后自动无感刷新成功）。
- **FAIL / DEGRADE 判定标准**：
  - 划掉重开即失效 → **FAIL**（须检查 `.minimalBookmark` 创建与 `startAccessing` 调用时机）；
  - 仅整机重启后失效 → 触发第 2.3 节备选：① 改测标准书签 `options: []` 对照；② 若属 iOS 27 系统限制，明确记录该限制并升级容器目录为主推路线。

---

### `FT-04`：外部目录异动、授权失效/撤权与重新授权 Relink

- **对应要求**：外部文件移动/重命名/撤权/暂不可用时保留索引与组织成果，提供重新关联恢复途径。
- **前置条件**：紧接 `FT-03` 完成状态，外部曲目已挂载模拟收藏与分类标记。
- **操作步骤**：
  1. **外部子文件改名**：在「文件」App 的 `P1T3-External/` 内将 1 首已收藏外部曲目改名；回 App 扫描，核对是否重绑并保留组织标记。
  2. **外部授权根目录自身改名**：在「文件」App 将根目录 `P1T3-External` 重命名为 `P1T3-External-Renamed`；回 App 点击「校验外部书签与增量扫描」，观测 `.minimalBookmark` 能否自动追踪根目录改名（`[待实测验证]`）。
  3. **外部授权根目录移走/制造暂不可用**：将 `P1T3-External-Renamed` 移入「文件」App 的「最近删除」（模拟撤权/目录消失，稍后可恢复）。回 App 点击「校验外部书签与增量扫描」。
  4. 核对 App 是否触发**整根熔断保护**：目录状态显示「暂不可用（灰显）」，原 6 首曲目的 `track_id` 与模拟收藏/分类 100% 完好，未被清空。
  5. **恢复与重新授权（Relink）**：在「文件」App 将 `P1T3-External-Renamed` 从「最近删除」还原（或移至新路径 `P1T3-External-Relinked`）；回 App 点击「重新授权并关联该目录」，选择还原后的目录。
- **预期结果与采集证据**：
  - 步骤 1–2：记录书签是否自动追踪根目录改名及 `isStale` 刷新日志。
  - 步骤 3–4：整根不可达时零误删，所有曲目保持灰显保留组织成果。
  - 步骤 5：重新授权后，6 首曲目全部按 `relative_path` / `fs_resource_id` / `partial_content_hash` 自动重绑回原 `track_id`，组织成果 100% 恢复，且未发生重复入库（曲目总数不翻倍）。
- **PASS 判定标准**：
  - 整根不可用时 0 条组织成果丢失；
  - 重新授权后 100% 关联回原 `track_id`、无重复条目、`metadata_parse_count == 0`（文件未改内容时）。
- **FAIL 判定标准**：
  - 目录消失后扫描把 6 首曲目与组织记录全部清除，或重新授权后生成 6 首重复新条目而失去旧收藏。

---

### `FT-05`：锁屏文件读取与跨曲新开验证（容器 vs 外部双对照）

- **对应要求**：锁屏读取（区分已打开句柄继续读 vs 锁屏期间新打开下一首音频；验证容器内与外部目录行为差异及 `FileProtectionType`）。
- **前置条件**：测试 iPhone 已设置锁屏密码（确保 iOS Data Protection 加密生效）；本机扬声器（静音或低音量即可）用于保持合法后台音频播放会话（`UIBackgroundModes = audio`）。
- **操作步骤**：
  1. 在 App 点击「查看文件保护等级（FT-05 预检）」，自动记录容器内 `Documents/Music/`、`Library/Application Support/library.sqlite` 以及外部 `P1T3-External/` 文件的实际 `URLResourceKey.fileProtectionKey` 值。
  2. **对照组 A（容器媒体目录）**：点击「开始锁屏连续读取测试（容器组：2 首各 20 秒音频）」，立即按电源键锁屏，等待 **45 秒**（确保跨过锁屏后 10 秒密钥锁定窗口，覆盖第 1 首持续读取与第 20 秒时在锁屏状态下**新打开第 2 首音频文件**及查询 SQLite 索引）。
  3. 解锁回到 App，查看对照组 A 自动判定日志。
  4. **对照组 B（外部授权目录）**：点击「开始锁屏连续读取测试（外部组：2 首各 20 秒外部音频）」，立即按电源键锁屏，等待 **45 秒**（同样验证第 1 首已打开句柄继续读 + 第 20 秒锁屏态新打开第 2 首外部文件 + 读写 SQLite 状态）。
  5. 解锁回到 App，查看对照组 B 自动判定日志（含是否依赖保持目录级安全作用域）。
- **预期结果与采集证据**：
  - 日志精确记录锁屏时间戳（`protectedDataWillBecomeUnavailable` / `didEnterBackground`）、第 1 首持续读取字节数与错误数、第 2 首在锁屏态打开文件的时间点与结果码（成功或具体 `NSError` 域/码）、以及锁屏态 SQLite 读取结果。
- **PASS 判定标准**：
  - **对照组 A（容器目录）**：第 1 首全程无读错，第 2 首在锁屏 > 15 秒后成功打开并完成读取，SQLite 查询无 `NSFileReadNoPermissionError`（**核心硬性标准**）。
  - **对照组 B（外部目录）**：同等条件下第 1 首与第 2 首均成功打开并读完。
- **FAIL / DEGRADE 判定标准**：
  - 若对照组 A 失败 → **阻断性 FAIL**（必须核查容器 `FileProtectionType` 与 entitlements 配置，未解决前不得通过 `G1`）；
  - 若对照组 A 通过但对照组 B 的「锁屏新开第 2 首」失败 → 记录具体错误码与 `fileProtectionKey`，按第 2.3 节检验「播放期保持授权根安全作用域」是否可修复；若仍受系统加密限制，则明确记录外部目录锁屏跨曲边界交 `G1`/`G2` 裁决。

---

### `FT-06`：前台变更监听 vs 增量快照对照、后台补扫与并发回归

- **对应要求**：前台目录快照、变化监听与增量扫描对比；后台挂起后补扫；扫描中断不破坏索引且不干扰播放。
- **前置条件**：容器目录与外部目录均已就绪；App 内同时提供 `NSFilePresenter`（支持外部与容器）与 `DispatchSourceFileSystemObject`（容器 `EVFILT_VNODE` 对照）事件记录器。
- **操作步骤**：
  1. **前台监听对照（分屏或切到「文件」App 变更）**：在 App 开启「监听实验模式（FT-06）」，切到「文件」App，分别在容器 `Music/` 和外部 `P1T3-External/` 各新增 1 个文件、删除 1 个文件、重命名 1 个文件；保持 App 在后台 10 秒后切回前台。
  2. 核对监听日志：分别记录 `NSFilePresenter` 与 `DispatchSource` 实际收到的回调事件数、遗漏数、延迟毫秒数，并与切回前台自动触发的 **Stage A 增量快照 Diff** 结果逐项比对。
  3. **扫描中断与安全恢复**：使用 500 个小文件的快速批量测试目录（约 2 MB），点击「开始批量扫描并模拟 30% 中断」，确认扫描在中途被安全取消；核对已有索引与组织数据完好且未误标其余 70% 为缺失；再点「重新扫描补全」，确认 100% 收敛且已扫描部分无重复解析。
  4. **播放并发回归**：开始连续播放 1 首 30 秒无损音频，同时在后台触发上述 500 文件批量扫描，监听音频是否出现卡顿、停顿或中断，并记录日志中的播放缓冲区/心跳事件。
- **预期结果与采集证据**：
  - 产出 `NSFilePresenter` vs `DispatchSource` vs `前台增量快照` 实测检出率对比表；
  - 中断后重扫收敛至精确总数，零数据损坏；
  - 扫描并发期间播放全程无卡顿与异常暂停。
- **PASS 判定标准**：
  - 切回前台触发的增量快照对容器与外部目录的增/删/改名检出率 **100%**；
  - 扫描中途取消 0 索引损坏、0 误删标记，续扫后无重复解析已提交批次；
  - 播放与扫描并发期间 0 音频中断/明显卡顿。
- **FAIL / DEGRADE 判定标准**：
  - 若 `NSFilePresenter` / `DispatchSource` 存在漏报或对外部目录无事件 → **不视为阻断失败**，直接依此实测证据拍板采用**「前台增量快照 + 手动刷新兜底」**正式路线；
  - 若前台增量快照漏检、中断破坏数据库或扫描造成播放卡顿 → **FAIL**（须调优事务批次大小与并发度后复测）。

---

### `FT-07`：云占位文件本地扫描保护（零自动下载验证）

- **对应要求**：识别未物化云占位条目，安全跳过、不触发整文件拉取、不阻塞同目录本地已下载文件扫描；不接入云盘 API。
- **前置条件**：在 iPhone「文件」App → **iCloud Drive** 新建临时测试文件夹 `P1T3-CloudGuard/`，放入 3 个音频文件（每个 ≥ 10 MB，如复制 1 份 15 MB 合成 WAV）：
  - 保留 `local_downloaded.wav` 为本地已下载状态；
  - 长按 `cloud_only_1.wav` 与 `cloud_only_2.wav`，点击 **「移除下载项」**，确认图标旁出现云朵下载符号（未物化状态）；
  - 若测试机已安装任一第三方云盘（如 OneDrive / Google Drive / 阿里云盘）且已出现在「文件」App 中，可**可选**增加一组同结构对照（无则跳过并在报告注明）。
- **操作步骤**：
  1. 在 App 点击「授权云占位测试目录（FT-07）」，选择 `iCloud Drive → P1T3-CloudGuard`。
  2. 点击「执行云占位保护扫描」，等待完成（观察是否瞬间结束，且期间不出现长时间网络卡顿）。
  3. 记录 App 上报的逐文件探测字段：`isUbiquitousItem`、`ubiquitousItemDownloadingStatus`、`SF_DATALESS`、`fileSize`、`totalFileAllocatedSize`、最终动作（`scanned` / `skipped_placeholder`）及 `file_content_opens` 次数。
  4. 切回「文件」App 查看 `iCloud Drive → P1T3-CloudGuard`，**肉眼核对** `cloud_only_1.wav` 与 `cloud_only_2.wav` 旁是否**仍然保持云朵图标（未被自动下载）**。
- **预期结果与采集证据**：
  - `local_downloaded.wav` 被正常扫描入库（`file_content_opens == 1`）；
  - `cloud_only_1.wav` 与 `cloud_only_2.wav` 在 Stage A 即被拦截跳过，`file_content_opens == 0`，扫描耗时 < 1 秒；
  - 回到「文件」App 后两个占位文件仍为未下载状态（云朵图标未消失）。
- **PASS 判定标准**：
  - 两个未物化云占位文件拦截率 **100%**，对其内容打开次数严格 `= 0`；
  - 「文件」App 核实两个文件未被触发自动下载；
  - 同目录本地已下载文件正常入库，扫描无阻塞。
- **FAIL / DEGRADE 判定标准**：
  - 任意一个未物化云占位文件被打开或导致「文件」App 云朵消失（触发了整文件下载）→ **FAIL**（须调整 Stage A 探测顺序，确保在任何 `FileManager`/`Data` 读取之前先通过 `stat().st_flags & SF_DATALESS` + `immediatelyAvailableMetadataOnly` 拦截）。

---

### `FT-08`：额外存储占用、重复扫描膨胀与一键清缓存量化验收

- **对应要求**：手机额外存储占用测量、重复识别回归、缓存管理隔离。
- **前置条件**：完成 `FT-01`～`FT-07` 后（容器 + 外部均已入库且存在 3 首同封面曲目）。
- **操作步骤**：
  1. 在 App 点击「执行 5 轮连续无变化重扫回归（FT-08）」，记录第 1～5 轮的 5 项计数器及每轮后沙盒各目录占用快照。
  2. 打开 iOS「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」记录「App 大小」与「文稿与数据」并截图。
  3. 回到 App 点击「一键清理临时缓存」，再次查看沙盒各目录占用、模拟组织数据与书签完整性，并复核 iOS 储存空间变化。
  4. 再次点击「增量扫描」与「渲染封面预览」，确认封面缩略图可按需干净重建。
- **PASS 判定标准**：严格满足第 6.1 节与第 6.2 节全部 PASS 量化门槛。
- **FAIL 判定标准**：任一轮次出现 `metadata_parse_count > 0`、额外空间随重扫线性增长、外部音频被拷贝入容器、或清缓存误伤 `Application Support` 数据。

---

### `FT-09`：容器数据生命周期——同身份覆盖安装与系统「卸载 App」（Offload）

- **对应要求**：验证覆盖安装与 Offload 后媒体、索引、组织成果、缓存、书签五类数据保留情况。
- **前置条件**：已导出并备份 `FT-01`～`FT-08` 的诊断报告；准备同一 Bundle ID（`io.github.scutlzh684.fideluneP1t3`）的 `Build 2` 未签名 IPA。
- **操作步骤**：
  1. **覆盖安装**：保留手机上的 `Build 1`，使用**同一免费 Apple ID 与同一 Sideloadly 设置**通过 USB 覆盖安装 `Build 2`。
  2. 打开 `Build 2`（确认界面显示构建号 `2`），不执行任何重新扫描，点击「执行覆盖后完整性核对（FT-09A）」：自动校验容器音频 SHA-256、SQLite 曲目与组织标记摘要、外部书签恢复读取、封面缓存是否仍在。
  3. **系统「卸载 App」（Offload）核验**：打开 iPhone「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」，观察页面是否出现 **「卸载 App」** 按钮：
     - **情形 A（存在「卸载 App」按钮）**：点击「卸载 App」确认图标带云朵占位；随后用同身份重新安装 `Build 2`（或点图标重装），打开 App 点击「执行 Offload 后完整性核对（FT-09B）」，逐项记录 5 类数据保留结果。
     - **情形 B（免费侧载包仅显示「删除 App」，无「卸载 App」按钮）**：截图留证并在报告中客观记录**「iOS 27.2.1 下免费侧载应用无系统 Offload 入口」**，标记该子项为 `环境受限（非缺陷）`，跳过 Offload 操作直接进入 `FT-10`。
- **PASS 判定标准**：
  - 覆盖安装后 5 类数据（容器媒体、SQLite 索引、组织标记、外部书签可读性、Caches）100% 完好；
  - 若存在 Offload 入口，重装后容器媒体、索引与组织标记 100% 保留（`Caches` 被系统清理属预期可重建行为），并如实记录外部书签是否仍可用。
- **FAIL 判定标准**：
  - 同身份覆盖安装导致数据库、容器媒体或书签丢失/无法读取。

---

### `FT-10`：容器数据生命周期——「删除 App」（Delete）与换身份重装（仅限隔离测试副本）

- **警告**：**仅对可丢弃的 `Fidelune P1-T3` 测试包与独立测试副本执行，切勿操作任何真实个人曲库或 P1-T1/P1-T2 验证包！**
- **前置条件**：`FT-09` 报告已全部导出到 Windows 本机；确认外部测试目录 `P1T3-External-Relinked` 在「文件」App 中独立存在。
- **操作步骤**：
  1. **删除 App（Delete）**：在主屏长按 `Fidelune P1-T3` →「移除 App」→「删除 App」。
  2. 立刻打开「文件」App 核对：
     - 「我的 iPhone → Fidelune P1-T3」容器文件夹及其内测试音频是否已消失；
     - 外部测试目录 `P1T3-External-Relinked` 及其内测试音频是否 **100% 完好存在**。
  3. 重新用 Sideloadly 安装 `Build 2`，打开确认新容器为空（无旧数据库、无旧组织记录、无旧书签）。
  4. **换签名身份 / 换 Bundle ID 隔离验证（可选，按需确认）**：若发起人希望顺带核验群友/个人换 Apple ID 重签的影响，可在 Sideloadly 中修改 Bundle ID 后缀（模拟换身份/换包名）安装一次，核实新旧容器完全隔离、旧容器数据不可被新包名读取，验证结束后卸载清理全部测试包。
- **预期结果与 PASS 判定标准**：
  - Delete 后容器内媒体/索引/组织/书签全部随容器清除，外部目录原件 100% 保留无损；
  - 产出的实测证据可直接支撑 `PRODUCT_DESIGN.md` M2.4 的应用内风险提醒文案及首版「组织成果备份」设计依据。

---

## 8. 最小测试素材包、设备条件与证据回收方式

### 8.1 最小测试素材包（`fixtures-p1t3/`）

由执行 Agent 提供一个确定性 Python 生成脚本（类似 `spikes/p1-t2` 的合成脚本，使用 FFmpeg 生成合法免版权合成测试音与确定性图片，并自动输出 `manifest-sha256.json`），总大小控制在 **~40 MB**，完全可丢弃：

| 子目录 / 分组 | 文件数量 | 规格与构造特征 | 总大小 | 服务的测试用例 |
| --- | ---: | --- | ---: | --- |
| `container_batch/formats/` | 6 | FLAC (16/44.1, 24/96)、ALAC (m4a)、WAV (24/48)、MP3、AAC（其中 2 首时长设为 20 秒供锁屏读取） | ~12 MB | `FT-01`、`FT-02`、`FT-05` |
| `container_batch/shared_art/` | 3 | 同专辑 3 首 FLAC，内嵌**完全相同的 2 MB 2000×2000 JPEG 封面** | ~7 MB | `FT-01`、`FT-08`（封面去重缩放） |
| `container_batch/nested/L1/L2/L3/` | 3 | 含中文、日文、全半角空格、特殊标点与 Emoji 文件名 | ~3 MB | `FT-01`、`FT-02` |
| `container_batch/edge_cases/` | 3 | 1 个截断坏 FLAC、1 个 0 字节 `.flac`、1 个非音频 `notes.txt` | < 100 KB | `FT-01`（容错跳过） |
| `overwrite_kit/`（待手动替换素材） | 2 | ① `trackC_retagged.flac`（改标签、大小变长）；② `trackD_same_size_diff_song.wav`（与曲目 D **严格同字节数**但不同频率/时长的合成音频） | ~4 MB | `FT-02`（增量更新与同大小覆写防误关联） |
| `external_batch/`（4 层深层目录） | 6 + 1 | 4 层嵌套共 6 首音频（含 2 首 20 秒供锁屏测试）+ 独立单文件 `single_external.flac` | ~12 MB | `FT-03`、`FT-04`、`FT-05`、`FT-06` |
| `bulk_500/`（快速批量压测） | 500 | 500 个 4 KB 合法极短 WAV（分 25 个专辑子目录，每目录 20 首） | ~2 MB | `FT-06`（中断恢复与播放并发）、Stage A 枚举耗时基准 |
| `cloud_guard/`（iCloud Drive 素材） | 3 | 3 个 ~12 MB WAV（拷贝到 iCloud Drive 后手动将其中 2 个「移除下载项」） | ~36 MB（本地仅留 12 MB） | `FT-07` |

### 8.2 设备与环境前置条件

- **真机**：iPhone 17（`iPhone18,3`，iOS `27.2.1`，已开启开发者模式、已设置锁屏密码、剩余存储 ≥ 2 GB）。
- **主机与工具**：Windows 主机、USB 数据线、Sideloadly（沿用 P1-T1 免费 Apple ID）、`pymobiledevice3` 11.64.0。
- **云端账户条件**：手机已登录 iCloud 且在「文件」App 开启了 iCloud Drive（用于 `FT-07`）。第三方云盘（如 OneDrive/Google Drive/国内网盘）为可选项，不作为阻塞前提。
- **名额核对**：Apple Personal Team 免费账号每台设备最多同时安装 3 个自签 App，执行 `FT-01` 前请核对当前已占用的侧载槽位（如需腾出 1 个名额给 `Fidelune P1-T3`，提前备份旧验证包数据）。

### 8.3 证据回收与脱敏规范

1. **自动结构化取证**：验证 App 将所有扫描事件、5 项计数器、文件保护等级、书签解析结果、空间快照与用例判定结果写入：
   - `p1-t3-diagnostics.jsonl`（逐事件脱敏流水）
   - `p1-t3-acceptance-report.json` & `p1-t3-acceptance-report.md`（人类与后续 Agent 可直接阅读的汇总报告）
2. **双渠道回收**：
   - 首选在 App 内通过系统分享/导出按钮导出报告压缩包；
   - 备选在 Windows 通过 `pymobiledevice3`（House Arrest 或 `syslog live`）经 USB 直接拉取，延续 P1-T1/P1-T2 成熟模式。
3. **强制脱敏红线（公开提交到 `docs/verification/p1-t3/` 前逐项检查）**：
   - 严禁提交真实 Apple ID、UDID/ECID、设备序列号、签名描述文件、已签名 IPA、原始 `.minimalBookmark` 二进制字节（公开报告仅留前 6 字节 SHA-256 摘要）；
   - 沙盒容器绝对路径中的随机 UUID 与个人文件夹外层路径统一脱敏为 `<CONTAINER>` / `<EXTERNAL_ROOT>`。

---

## 9. 需重点关注的 iOS 系统限制与尚未解决的风险

以下事项均基于 iOS 平台机制识别，**在 `P1-T3` 真机实测完成前统一标记为 `[待实测验证]`，禁止在后续设计中按理想假设拍板**：

| 编号 | 风险 / 系统限制 | 影响范围 | 实测验证点与应对策略 |
| --- | --- | --- | --- |
| `R-01` | **免费侧载 App 可能无系统「卸载 App (Offload)」入口** `[待实测验证]` | `FT-09` 验收与用户说明 | iOS 通常仅对 App Store 应用显示「卸载 App」。实测如无该入口，诚实归档平台边界，不在免费侧载说明中承诺 Offload 行为。 |
| `R-02` | **外部目录书签在 iOS 27.2.1 整机重启或根目录改名后的真实稳定性** `[待实测验证]` | `FT-03`、`FT-04`、外部源日常体验 | 实测 `.minimalBookmark` 跨 Reboot 与根目录改名表现；若失效，对照 `options: []` 标准书签，并强化「容器媒体目录优先 + 一键 Relink」退路。 |
| `R-03` | **`fileResourceIdentifier` / `documentIdentifier` / `generationIdentifier` 在外部 Provider 上的可用性** `[待实测验证]` | `FT-02`、`FT-03` 增量识别与移动重绑 | APFS 容器内通常完整支持，但部分外部 File Provider 可能返回 `nil` 或重启后变化。实测逐项落盘原始值，必要时自动回退到 `file_size + mtime_ns + partial_content_hash`。 |
| `R-04` | **锁屏 > 15 秒后新打开外部目录文件的 `FileProtectionType` 限制** `[待实测验证]` | `FT-05` 锁屏跨曲连播 | 已打开的音频文件描述符通常可继续读，但锁屏后新打开外部文件可能触发加密锁拦截。实测双对照并核验 `FileProtectionType` 与播放期作用域保持策略。 |
| `R-05` | **`NSFilePresenter` 与 `DispatchSource` 对外部文件夹变更监听的可靠性** `[待实测验证]` | `FT-06`、文件夹自设专辑自动同步 | `NSFilePresenter` 仅保证接收经由 `NSFileCoordinator` 的变更，且受挂起与 Provider 实现影响；`DispatchSource` 对跨进程/深层子目录监听受限。以 `FT-06` 实测决定是否完全依赖前台增量快照。 |
| `R-06` | **第三方云盘 File Provider 与 iCloud Drive 云占位机制差异** `[待实测验证]` | `FT-07` 云占位保护 | `SF_DATALESS` + `ubiquitousItemDownloadingStatusKey` 对 iCloud Drive 有效，但部分第三方云盘 File Provider 的虚拟挂载行为不完全一致。实测 iCloud Drive 基线，并在后续明确「未验证的第三方云盘 Provider 不做本地自动全扫承诺」。 |
| `R-07` | **Security-Scoped Resource 内核配额与句柄泄漏风险** | 大曲库外部目录访问 | iOS 限制单进程同时持有大量未释放的 security-scoped 资源。必须严格执行「按授权根短时持有 + `defer` 释放 + 播放期最多 1～2 个活跃句柄」纪律。 |
| `R-08` | **`Documents/Music/` 导致 iCloud 整机备份空间膨胀风险** `[待决策]` | 用户手机存储与 iCloud 免费 5 GB 额度 | iOS 默认将 `Documents/` 纳入 iCloud 整机备份；几十 GB 无损音频会导致用户备份失败。建议默认对 `Documents/Music/` 标记 `isExcludedFromBackup = true`（见第 11 节待确认）。 |
| `R-09` | **7 天免费签名自然到期与跨身份重签的容器边界** | 个人与群友长期使用数据安全 | P1-T1 已实测同身份主动续签保留数据，但「自然到期后恢复」与「换 Apple ID 重签」仍属风险点。`FT-10` 将补齐换身份隔离实证，直接支撑 V1.0「组织成果本地导出备份」的刚需定位。 |

---

## 10. 给后续执行 Agent 的最小验证原型（Spike P1-T3）实现蓝图

本方案获发起人确认后，后续执行 Agent 可直接在 `feat/p1-t3` 分支按以下极简骨架落地验证工程，无需重新设计：

1. **工程与 CI 边界**：
   - 工程目录：`spikes/p1-t3/`（独立最小 Flutter + Swift 工程，**不修改 `spikes/p1-t1/` 或 `spikes/p1-t2*` 任何代码**）；
   - CI 工作流：`.github/workflows/p1-t3-ios.yml`（复用 P1-T1 的 `macos-15`/`macos-26` + Xcode 26.3 + Flutter 3.44.0 无签名 IPA 归档与 dSYM 校验流程，一次构建同时产出 `Build 1` 与 `Build 2` 供 `FT-09` 覆盖安装）；
   - Bundle ID：`io.github.scutlzh684.fideluneP1t3`；`Info.plist` 仅配置 `UIFileSharingEnabled = YES`、`LSSupportsOpeningDocumentsInPlace = YES`、`UIBackgroundModes = ["audio"]` 及标准 `UIApplicationSceneManifest`。
2. **原生 Swift 模块划分（`spikes/p1-t3/ios/Runner/FileAccess/`）**：
   - `SandboxLayoutManager.swift`：初始化 `Documents/Music/`、`Library/Application Support/Fidelune/`、`Library/Caches/Fidelune/artwork/`、`tmp/`，设置 `FileProtectionType` 与 `isExcludedFromBackup`，统计双口径空间占用与清缓存。
   - `BookmarkStore.swift`：封装 `UIDocumentPickerViewController(asCopy: false)`（目录/单文件）、`.minimalBookmark` 创建/解析/`isStale` 自动刷新与 `start/stop` 作用域计数守卫（防止忘记配对释放）。
   - `ZeroMaterializeScanner.swift`：实现 Stage A 枚举、`NSFileCoordinator(.immediatelyAvailableMetadataOnly)`、`URLResourceValues` 批读与 `SF_DATALESS` 拦截；维护 5 项原子计数器。
   - `IncrementalDiffEngine.swift`：实现第 5.3 节 8 种场景的状态机、同根移动重绑、同大小覆写冲突检测与整根熔断保护；内置极简 SQLite3（直接调用 iOS 系统 `libsqlite3`，零额外 Pod/SPM 重依赖！）。
   - `LightweightAudioProbe.swift`：只读提取基础头信息与按需 `partial_content_hash`、封面去重缩放落盘（ImageIO `CGImageSourceCreateThumbnailAtIndex`，免引重型库，仅用于 P1-T3 实测重复解析与封面缓存开销，正式标签解析仍按 `P1-T5` 选型定案）。
   - `LockScreenPlaybackProbe.swift`：极简 `AVAudioSession(.playback)` + `AVAudioPlayer`（或原生文件流读）用于 `FT-05` 锁屏连续跨曲打开与 `FT-06` 播放并发验证。
   - `MonitorExperiment.swift`：并发运行 `NSFilePresenter` 与容器内 `DispatchSource.makeFileSystemObjectSource` 并将回调打点写入诊断日志。
3. **极简引导式 Flutter UI（`spikes/p1-t3/lib/`）**：
   - 顶部固定「实时空间占用 & 5 项重复识别计数器」摘要条；
   - 主体按 `FT-01`～`FT-10` 顺序排列可折叠步骤卡片，每张卡片提供明确的动作按钮、自动 PASS/FAIL 指标校验与「一键导出验收报告与 JSONL 日志」入口。
4. **交付物归档路径**：
   - 脱敏实测日志与数据归档至 `docs/verification/p1-t3/`；
   - 汇总结论补充写入 `docs/verification/PHASE1_POC_REPORT.md` 的 `P1-T3` 章节，供 `P1-T5` 与门禁 `G1` 正式裁决。

---

## 11. 待发起人确认的决策清单（启动 P1-T3 实现前）

为确保执行 Agent 开工即对齐预期，以下 5 项请发起人确认（均已给出推荐选项）：

1. **`Documents/Music/` 是否默认排除 iCloud 整机备份（`isExcludedFromBackup = true`）？**
   - **推荐**：是（排除）。避免几十 GB 本地无损音频撑爆用户默认 5 GB iCloud 空间；索引与组织数据保留可备份，并配合 V1.0「组织成果本地导出备份」兜底。
2. **`FT-07` 云占位测试范围**：
   - **推荐**：以 **iCloud Drive**（「移除下载项」占位文件）作为必测项；若手机已安装某个第三方云盘且出现在「文件」App，可选顺带加测 1 组作为额外观察，不为此专门注册或安装新网盘。
3. **是否纳入 500 个 4 KB 微型文件的 `bulk_500/` 快速批量压测（用于 `FT-06` 中断恢复与枚举基准）？**
   - **推荐**：纳入。仅占约 2 MB 手机空间，可真实检验中途取消扫描、增量枚举耗时与播放并发，无需拷贝数 GB 曲库。
4. **`FT-10` 中的「换签名身份 / 换 Bundle ID 隔离验证」是否一并执行？**
   - **推荐**：执行。仅需在 Sideloadly 临时改一次 Bundle ID 后缀安装测试包（约 1 分钟），即可获得免费侧载换身份容器隔离的一手实测证据，测完即删，不影响其他应用。
5. **侧载槽位确认**：
   - 免费个人 Apple ID 每台 iPhone 最多同时存在 3 个侧载 App。请确认当前 iPhone 17 是否可为独立测试包 `Fidelune P1-T3` 预留 1 个槽位（避免覆盖尚需保留证据的 P1-T1 或 P1-T2 验证包）。

# Fidelune P1-T3：iOS 应用媒体目录、曲库索引与文件操作边界验证方案

> **文档状态**：阶段 1 验证方案归档。G1 已接受 P1-T3 限范围真机证据，实际执行结果见[阶段 1 真机报告](PHASE1_POC_REPORT.md#iphone-17-真机验收2026-12-05)。下文保留原验证步骤及设备假设。
>
> **所属阶段**：阶段 1 · `P1-T3`（门禁 `G1` 核心技术风险验证之一）  
> **修订日期**：2026-12-03（基于最新产品讨论修订：收敛为 `Documents/Music/` 单一根目录、明确四维身份与四类文件操作边界、纳入歌单/收藏相对路径导出与 CUE 整轨无损拆分/合并验证、移除外部目录授权与云占位必测）  
> **输入基线**：[项目计划](../../PROJECT_PLAN.md) · [产品设计基准](../../PRODUCT_DESIGN.md) · [V1.0 范围清单与 G0 审查](../specs/V1_SCOPE_MATRIX.md) · [技术栈调研](../research/TECH_STACK_COMPARISON.md) · [质量标准](../standards/QUALITY_BENCHMARKS.md) · [阶段 1 实测报告](PHASE1_POC_REPORT.md)

---

## 1. 目标、输入基线与验证边界

### 1.1 验证目标与已确认边界

本方案面向后续执行 Agent 与真机测试者（发起人），用于以**最小可行验证原型（Spike PoC）**在真实 iPhone 上系统核验 Fidelune 首版（V1.0）本地唯一媒体根目录（`Documents/Music/`）下的文件导入/整理/导出、四维身份与增量扫描、四类文件操作边界、歌单/收藏独立导出、CUE 整轨无损拆分与合并、锁屏读取、容器生命周期及存储/重复识别开销，输出**可直接支撑门禁 `G1` 技术定案与阶段 2（`G2`）产品规则冻结的量化证据**。

贯穿全方案的核心设计原则：

1. **单一开放根目录与低存储占用**：V1.0 采用唯一的内部音乐根目录 `Documents/Music/`，通过 iOS「文件」App 开放导入、整理与完整导出原始音乐（避免封闭生态）；坚持原位只读扫描、绝不复制音频副本，且原始音乐默认排除 iCloud 整机备份；CUE 整轨与分轨严格互斥，不长期保留双套音频。
2. **少重复识别**：采用**两阶段增量扫描（Stage A 文件系统元数据快照 Diff → Stage B 按需解析）**，结合精确字节大小与多维文件信息，确保未变化文件实现 **0 次音频文件打开、0 次标签解析与 0 次封面重解码**；仅在发现歧义时升级高精度校验，不确定是否相同则绝不自动合并。
3. **物理与逻辑解耦、数据可靠性优先**：物理文件夹结构完全由用户自由组织，与专辑、曲目、歌单、多维分类等逻辑关系独立管理；严格区分「移动物理文件 / 移动逻辑索引 / 从曲库移除 / 删除原始文件」四类操作；曲库扫描与组织整理绝不改写原始音频标签，物理删除或 CUE 转换替换旧文件必须经过显式二次确认或 PCM 样本级校验后方可生效。
4. **复用优先**：直接复用 Apple 官方 Foundation / UIKit 文件访问与缩略图 API、iOS 系统 SQLite（`libsqlite3`）以及 P1-T1 已跑通的云端构建与 USB 诊断链路，不自研复杂文件监控守护进程。
5. **最小可行验证**：只验证 `P1-T3` 必需的平台能力边界与量化指标；**不开发完整曲库界面、不接入全量音频标签解析库、不设计云端索引同步、不验证外部目录授权/书签及 iCloud Drive 云占位场景**。

### 1.2 已有实测基线（不重复验证项）

| 来源 | 已有结论与证据边界 | 对 P1-T3 的直接影响 |
| --- | --- | --- |
| `P1-T1`（`main` 已归档） | Windows → GitHub Actions (`macos-15` / `macos-26` + Xcode 26.3 + Flutter 3.44.0) → 未签名 IPA → Sideloadly 免费个人签名 + USB → iPhone 17（`iPhone18,3`，iOS `27.2.1`）→ `pymobiledevice3` 11.64.0 日志与崩溃回收链路全通。 | P1-T3 复用同一构建、签装与诊断链路，不再重测基础 CI 或崩溃符号化。 |
| `P1-T1`（`main` 已归档） | 同一免费签名身份下，容器 `Documents/p1t1/` 中的单条 `fixture.wav` 与 `organization.json` 在**划掉重开、受控崩溃重开、同身份覆盖安装（Build 1 → Build 2）及同包主动续签**后均保持可读。见 [P1-T1 报告](PHASE1_POC_REPORT.md#覆盖安装与三项数据保留) 及 [AppDelegate.swift](../../spikes/p1-t1/ios/Runner/AppDelegate.swift)。 | P1-T3 不再重复单文件基础签装测试，而是聚焦于**完整 `Documents/Music/` 暴露目录、SQLite 索引/组织数据 + 缓存分层、四类文件操作、CUE 拆分/合并、500 文件批量压测、锁屏读取、Offload、Delete 与临时独立 Bundle ID 隔离**。 |
| `P1-T2`（并行音频验证分支） | 已建立 iPhone 17 后台音频运行与锁屏播控基线，及结构化 JSONL 诊断日志与引导式验收面板导出模式。 | P1-T3 仅需最小后台音频会话即可验证锁屏连续读取与扫描并发，不重复 P1-T2 的音质、DAC 采样率与 DoP 验证。 |

### 1.3 状态标注约定

本文严格区分三类信息，杜绝把推测写成既成事实：

- **`[已确认]`**：经发起人最新产品讨论明确拍板、不再征求意见的架构与范围决策。
- **`[已实测]`**：已有本仓库真机记录支撑的客观事实。
- **`[待实测验证]`**：尚无 iPhone 17（iOS `27.2.1`）实测证据的平台行为或技术风险，必须通过本方案用例给出客观结论。

---

## 2. 文件管理架构、组织原则与操作边界

### 2.1 单一根目录开放架构 `[已确认]`

V1.0 正式收敛为**唯一的内部音乐根目录 `Documents/Music/`**，彻底移除外部目录直接授权读取、多根目录扫描与 Security-Scoped Bookmark 持久化复杂度：

| 架构项 | 已确认决策 | 实现方式与边界说明 |
| --- | --- | --- |
| **唯一音乐根目录** | `<AppContainer>/Documents/Music/` | 全部本地音乐统一存放于此；不开发多根目录与外部文件夹持久授权。 |
| **iOS「文件」App 双向管理** | 开启「文件」App 暴露，支持导入、自由整理与完整导出原始音乐 | `Info.plist` 同时设置 `UIFileSharingEnabled = YES` 与 `LSSupportsOpeningDocumentsInPlace = YES`（不采用 `UISupportsDocumentBrowser`）。首次启动创建 `Documents/Music/` 及极小说明文本（约 200 B，扫描器按后缀白名单自动忽略），防止 `Documents/` 为空时系统隐藏目录 `[待实测验证]`。用户可随时经「文件」App 或 USB 文件共享完整拷出原始音频，杜绝封闭生态。 |
| **物理目录自由度** | 物理文件夹结构与逻辑曲库完全解耦 | 文件夹层级、命名完全由用户自由组织，播放器不强制固定目录结构或分类层级。 |
| **iCloud 整机备份排除** | `Documents/Music/` 默认排除 iCloud 整机备份 | 创建 `Documents/Music/` 后立即标记 `URLResourceValues.isExcludedFromBackup = true`，避免数十 GB 无损音频撑爆用户默认 5 GB iCloud 空间。 |
| **原生桥接与复用** | 薄层 Swift 原生模块 + Flutter MethodChannel + iOS 系统 `libsqlite3` | 直接调用 Foundation (`FileManager.enumerator`、`URLResourceValues`、`NSFilePresenter`、`DispatchSource`)、ImageIO 缩略图、CoreAudio/无损编解码及系统 SQLite；无需引入 `file_picker` / `dir_picker` 等第三方目录选择插件。 |

### 2.2 曲库与专辑组织边界 `[已确认]`

P1-T3 的最小数据模型与验证用例必须忠实体现以下已确认的组织规则：

1. **专辑为核心组织单位且具有独立身份（`Album Identity`）**：每个专辑/发行版本拥有独立的逻辑 `album_id`。
2. **禁止跨专辑/跨发行版本自动合并**：绝不根据作品名称、专辑名或元数据相似性自动合并不同专辑或不同发行版本——**即使两个文件夹都叫「马勒第三交响曲」，也必须保持为两个独立专辑**。
3. **多维分类按专辑形态展示**：进入任意分类视图时，以专辑卡片/专辑条目呈现；进入专辑内部后仅展示该专辑中符合当前分类条件的曲目，不将所有曲目打散为扁平散曲列表。
4. **歌单与收藏直接关联单曲（`Track Identity`）**：歌单与收藏直接引用逻辑曲目 ID，不强制专辑化。
5. **物理目录与逻辑组织独立演进**：用户在 `Documents/Music/` 中整理或移动物理文件夹时，系统优先保持既有专辑、曲目、歌单与分类归属不被破坏；反之，用户在曲库中调整逻辑归属也不会擅自挪动用户的物理文件。

### 2.3 四类文件操作的严格语义边界 `[已确认]`

系统界面、底层 API 与真机验证必须严格区分以下四类操作，**严禁将「从曲库移除」与「删除原始文件」混为一谈**：

| 操作类型 | 对 `Documents/Music/` 物理文件的影响 | 对曲库索引与逻辑组织的影响 | 安全门禁与交互边界 |
| --- | --- | --- | --- |
| **1. 移动物理文件** | 改变文件在 `Documents/Music/` 中的物理路径或文件名 | **不必然改变**曲库索引、专辑归属与歌单/收藏关联（增量扫描按文件/内容身份重绑更新 `relative_path`） | 常规文件系统操作；重绑失败且存在歧义时不强行误关联 |
| **2. 移动逻辑索引** | **0 影响**（不移动、不重命名、不改写原始音频文件） | 变更逻辑专辑归属、分类标签或歌单顺序 | 仅写 SQLite 逻辑表，纯索引操作 |
| **3. 从曲库移除** | **保留原始文件**（物理文件完整留在 `Documents/Music/`，0 字节改动） | 解除曲库展示关联（标记 `removed_from_library` / 持久纠错标记），**允许后续重新扫描或用户主动重新加入** | 常规曲库管理操作，明确提示「仅从曲库移除，不删除原始文件」 |
| **4. 删除原始文件** | **真正物理删除** `Documents/Music/` 中的原始音频文件（若为整轨且用户只想删单曲，必须先执行拆分） | 同步清理或标废关联文件记录与曲目状态，不可逆 | **必须提供显眼的风险提示与二次确认**，与普通曲库移除入口视觉与流程严格隔离 |

### 2.4 实测触发的备选与降级决策矩阵

只有当真机实测触发明确失败条件时，才按以下顺序切换备选方案：

| 风险场景 | 触发条件（来自真机实测） | 推荐备选 / 降级方案 | 对阶段 2 / V1.0 的影响 |
| --- | --- | --- | --- |
| **前台目录监听不可靠** | `FT-07` 中 `NSFilePresenter` 或 `DispatchSource` 在「文件」App 外部改写容器目录时漏报、延迟 > 5 秒或仅捕获顶层目录 | 放弃监听作为主路径，正式锁定 **「应用启动 / 切回前台 / 进入目标视图触发 Stage A 增量快照 + 手动刷新兜底」**。 | 写入 `G2` 曲库刷新与自设专辑同步规则。 |
| **锁屏读取新文件受保护等级拦截** | `FT-06` 中锁屏 > 15 秒后新打开 `Documents/Music/` 下一首音频或查询 SQLite 报 `NSFileReadNoPermissionError` | 显式核查并统一将容器索引库与媒体目录配置为 `FileProtectionType.completeUntilFirstUserAuthentication`；若系统对「文件」App 新拷入文件覆写了更严格的保护级，则在扫描入库前显式核验并报告平台行为。 | 锁屏连续跨曲播放属硬性红线，未定位清晰前不得通过 `G1`。 |
| **CUE 拆分/合并无损编码器限制** | `FT-05` 中 iOS 原生 `ExtAudioFile` 仅支持读取 FLAC 而不支持无损编码输出 FLAC（WAV/ALAC 原生支持） | 按格式分层采用成熟原生/开源库：WAV/ALAC 复用 CoreAudio `ExtAudioFile`；FLAC 接入轻量化官方 `libFLAC`（或与 P1-T2 复用 FFmpeg 编解码能力）并在 PCM 层强制逐帧哈希自检。 | 在 `P1-T5` 技术选型中明确 CUE 无损编解码依赖与许可证边界。 |
| **免费侧载不支持系统 Offload** | `FT-09` 实测 iOS「设置 → iPhone 储存空间」对侧载包不提供「卸载 App」按钮 | 在 `G1` 报告中如实归档**「免费侧载环境无系统 Offload 入口（平台限制，非缺陷）」**；采用「同身份覆盖安装 + 主动续签 + 容器目录保护属性核验」作为可测替代基线，待后续启用 TestFlight/App Store 时补测真实 Offload。 | 区分「App Store 系统卸载」与「侧载覆盖/续签」两套用户说明。 |

---

## 3. 系统架构与数据流：文件访问、索引、缓存、导出与 CUE 转换

### 3.1 端到端数据流图

```mermaid
flowchart TD
    FilesApp["iOS 文件 App / USB 共享"] <-->|"导入 / 整理 / 完整导出"| MusicRoot["唯一媒体根目录 Documents/Music (排除 iCloud 备份)"]

    MusicRoot -->|"Stage A: 目录枚举与精确属性快照 (0 字节内容读取)"| DiffEngine["四维身份增量比对引擎 (File / Content / Album / Track)"]

    DiffEngine -->|"未变化 (Fast-Path)"| Skip["直接跳过 (0 open, 0 标签解析, 0 封面解码)"]
    DiffEngine -->|"物理移动 / 重命名 (内容未变)"| Rebind["更新 relative_path, 保留 track_id / album_id / 组织关系 (0 重解析)"]
    DiffEngine -->|"新增 / 内容修改 / 同字节覆写歧义"| StageB["Stage B: 受限并发只读解析队列 (按需头尾校验 / 歧义升级校验)"]
    DiffEngine -->|"物理文件消失"| MarkMissing["标记 missing_file (保留逻辑组织成果, 不误删)"]

    StageB -->|"批量事务提交 (SQLite WAL)"| IndexDB[("本地索引与组织数据库 Library/Application Support")]
    Rebind --> IndexDB
    MarkMissing --> IndexDB

    StageB -->|"按 artwork_sha256 去重缩放"| ArtCache[("可重建缩略图缓存 Library/Caches")]
    IndexDB -->|"相对路径 Music/... + 曲目标识"| ExportFile["歌单 / 收藏独立本地导出文件"]

    MusicRoot <-->|"临时文件转换 -> PCM 逐帧校验 -> 替换并删旧文件"| CueEngine["CUE 整轨拆分 / 合并引擎 (状态互斥, 失败保原件)"]
    CueEngine -->|"原子迁移 track_id 映射"| IndexDB

    IndexDB -->|"动态拼接 Documents/Music + relative_path"| Playback["原位只读播放句柄 (含整轨帧区间定位)"]
    MusicRoot --> Playback
```

### 3.2 核心协同规则

1. **彻底消除绝对沙盒路径依赖**：
   - 数据库与导出文件**一律只存相对于 `Documents/Music/` 的规范相对路径**（如 `Mahler/Symphony No.3 (Abbado)/01.flac`），运行时由 `FileManager.urls(for: .documentDirectory)` 动态拼接，天然免疫应用重装或系统升级带来的容器 UUID 变动。
2. **后台受限并发与扫描中断安全**：
   - 扫描任务运行在低优先级后台队列（`Task(priority: .utility)`，解析并发 ≤ 2），SQLite 启用 `WAL` 模式并按 50～100 条分批提交事务；
   - 仅当整个 `Documents/Music/` 目录树**完整枚举无中断**后，才执行缺失文件比对；若中途取消或进程被杀，已提交批次保持完好，其余存量条目**绝不误标为缺失**。
3. **CUE 拆分/合并与索引的原子一致性**：
   - 拆分或合并时，业务层通过 `track_id` 保持所有歌单、收藏、多维分类和专辑逻辑身份不变，仅原子更新 `tracks` 表中 `(file_id, cue_track_no, start_frame, end_frame)` 指针，实现「底层物理形态切换、上层用户组织零丢失」。

---

## 4. 数据分层持久化、独立导出与生命周期矩阵

### 4.1 沙盒目录落位规范 `[已确认]`

| 逻辑类别 | 具体保存内容 | 目标沙盒路径 | 文件 App 可见 | 可一键重建 | `FileProtectionType` | `isExcludedFromBackup` |
| --- | --- | --- | --- | --- | --- | --- |
| **原始音频媒体** | 用户通过「文件」App 导入或整理的音频与 CUE 文件、外部导入歌词 | `Documents/Music/` | **是（支持导入/整理/完整导出）** | 否（用户资产） | 核验系统实际值（目标 `.completeUntilFirstUserAuthentication`） | **`true`（已确认排除 iCloud 整机备份）** |
| **曲库四维索引与组织数据** | `physical_files`、`albums`、`tracks`、歌单、收藏、多维分类、方案 B 持久纠错标记、30 天限期恢复记录、扫描审计 `scan_runs` | `Library/Application Support/Fidelune/library.sqlite`（含 `-wal`/`-shm`） | **否（防用户误删改）** | 仅基础文件索引可重建；**用户组织/纠错不可自动重建** | `.completeUntilFirstUserAuthentication` | `false`（纯本地轻量化存储，不设计云端保存） |
| **可重建媒体缓存** | 按 `artwork_sha256` 去重并缩放的封面缩略图 | `Library/Caches/Fidelune/artwork/` | **否** | **完全可重建** | `.completeUntilFirstUserAuthentication` | 系统自动排除 |
| **瞬态临时工作区** | CUE 拆分/合并中间转换文件、歌单/诊断临时导出打包文件 | `tmp/fidelune-work/` | **否** | **完全可重建**（完成或失败回滚后立即清理） | 系统默认 | 系统自动排除 |

> **隔离红线**：
> - `Documents/` 下仅暴露 `Music/`（及可选极简说明文件），**严禁将 SQLite 数据库、日志或缓存放入 `Documents/`**。
> - 一键「清理临时缓存」**仅清空 `Library/Caches/Fidelune/` 与 `tmp/fidelune-work/`**，绝不触碰 `Documents/Music/` 与 `Library/Application Support/Fidelune/`。

### 4.2 歌单与收藏的独立导出契约 `[已确认]`

- **定位**：在纯客户端、无云端保存的前提下，支持用户将**歌单**与**收藏**独立导出为本地文件（如经 iOS 分享/存至「文件」App），便于备份与跨重装恢复。
- **最小记录字段（P1-T3 验证契约）**：
  - `schema_version`、`exported_at`、`root_anchor = "Music/"`
  - 每条歌单/收藏项记录：
    - `relative_path`（以 `Music/` 为根的相对路径，例如 `Mahler/Bernstein_1987/disc1.flac`）
    - 必要曲目标识：`track_id`、`file_size_bytes`（精确字节数）、`cue_track_no` / `start_frame` / `end_frame`（整轨时必填）、`title_raw`、`album_raw`、`duration_ms`
- **明确边界与免责**：
  - 仅保证在 Fidelune 同一文件结构下按相对路径与曲目标识重新关联恢复；
  - **不承诺将导出索引无损迁移至第三方播放器**；若用户在其他软件或「文件」App 中随意改名、移动或重构目录导致相对路径与曲目标识同时失效，**不由 Fidelune 保证自动恢复**（恢复预检中清晰提示未命中条目，绝不错误关联）。

### 4.3 全生命周期保留矩阵

| 生命周期操作 | `Documents/Music/`（原始音乐） | `Application Support`（索引/组织/纠错） | `Library/Caches`（缩略图缓存） | 导出到外部的歌单/收藏文件 | 当前证据状态 |
| --- | --- | --- | --- | --- | --- |
| 应用划掉冷重启 / 整机重启 | 保留 | 保留 | 保留 | 不受影响 | `[已实测]`（冷重启）；整机重启 `[待实测验证]` |
| 一键清理临时缓存 | 保留 | 保留 | **清空并可按需重建** | 不受影响 | `[已实测]`（`FT-08`） |
| 同身份覆盖安装（Build 1 → Build 2） | 保留 | 保留 | 预期保留 | 不受影响 | `[已实测]`（P1-T1 基线，P1-T3 复核 DB+Caches，`FT-09`） |
| 系统「卸载 App」（Offload）后重装 | Apple 文档预期保留 | Apple 文档预期保留 | 可能被系统清理 | 不受影响 | `NOT TESTED`（`FT-09`；免费侧载仅观察到 `delete_only`，在支持 Offload 的分发形态下补测） |
| 系统「删除 App」（Delete）后重装 | **全部删除** | **全部删除** | **全部删除** | **外部副本保留** | `PASS (Scoped)`（`FT-10`；删除重装后恢复隔离包样本，外部副本完好） |
| 临时独立 Bundle ID 安装（同签名团队） | **容器彼此完全隔离** | **容器彼此完全隔离** | **容器彼此完全隔离** | 不受影响 | `PASS (Scoped)`（`FT-10`；Build 2 + Supplement 双应用隔离，三应用并存 `NOT TESTED / N/A`） |

---

## 5. 四维文件身份、增量识别与防误关联机制 `[已确认]`

### 5.1 四类独立身份定义

为同时满足「低存储占用」「零无变化重复识别」「物理/逻辑解耦」「多版本专辑不自动合并」与「CUE 一文件多曲目」，正式建立四类正交身份：

| 身份类型 | 主键与存储实体 | 核心属性 | 关键约束 |
| --- | --- | --- | --- |
| **1. `File Identity`（物理文件身份）** | `file_id`（UUID）→ `physical_files` | `relative_path`（相对于 `Music/`）、**`file_size_bytes`（精确到字节 `Int64`，严禁使用整数 MB）**、`mtime_ns`、`fs_resource_id`（`fileResourceIdentifierKey`）、`document_id`（`documentIdentifierKey`）、`generation_id`（`generationIdentifierKey`） | 仅刻画磁盘上的物理文件对象；单文件可关联 1 首或多首逻辑曲目。 |
| **2. `Content Identity`（文件内容身份）** | 挂接于 `physical_files`（及整轨曲目帧区间） | 音频技术属性（`codec`、`sample_rate`、`bit_depth`、`channels`、`total_pcm_frames`）+ 分层内容校验：`partial_content_hash`（`SHA-256(uint64_be(file_size_bytes) \|\| head_64KB \|\| tail_64KB)`）+ 歧义时按需升级 `full_content_hash` | 仅在首次入库、属性变化或发现歧义时计算；常规扫描 0 读取。 |
| **3. `Album Identity`（专辑及发行版本身份）** | `album_id`（UUID）→ `albums` | `album_title_raw`、来源目录/建专锚点 `album_origin_key`、发行版本标识（用户可独立命名与组织） | **保守不自动合并**：绝不因专辑名、作品名或标签相同而跨文件夹/跨版本自动合并（例如两个「马勒第三交响曲」目录保持 2 个独立 `album_id`）。 |
| **4. `Track Identity`（逻辑曲目身份）** | `track_id`（UUID）→ `tracks` | `file_id`、`album_id`、`cue_track_no`、`start_frame`、`end_frame`、`status`（`active` / `removed_from_library` / `missing_file` / `replaced_conflict`） | 歌单、收藏、分类与播放历史只绑定 `track_id`；CUE 拆分/合并时平滑迁移底层 `file_id` 与帧区间，保持 `track_id` 稳定。 |

### 5.2 两阶段增量识别与歧义升级决策矩阵

每次对 `Documents/Music/` 执行增量扫描时，Stage A 仅通过单次目录枚举批量读取 `URLResourceValues`，**绝不打开任何未变化音频文件**：

| 场景类别 | Stage A 快速检测信号 | 歧义升级核验（按需） | 身份与组织处理策略 | Stage B 标签重解析 | 封面重解码 |
| --- | --- | --- | --- | --- | --- |
| **1. 未变化（Fast-Path）** | `relative_path` 命中 **且** `file_size_bytes` 精确相等 **且** `mtime_ns` 相等 **且**（若可得）`generation_id` 相等 | **无（直接跳过）** | 全部四类身份与组织关系保持不变 | **否（0 open / 0 parse）** | **否（0 次）** |
| **2. 物理移动 / 重命名（内容未改）** | 旧 `relative_path` 消失、新 `relative_path` 出现；且命中同一 `fs_resource_id`（或 `document_id`），且精确 `file_size_bytes` + `mtime_ns` + `generation_id` 一致 | 若 `fs_resource_id` 不可用或存在多个同字节大小候选：按需计算 `partial_content_hash`；若仍有歧义则升级核对音频属性 + `full_content_hash`；**仍不确定则不自动合并**，按新文件处理 | 确认唯一匹配时：**重绑原 `file_id` 与下属全部 `track_id`**，仅更新 `relative_path`，**原 `album_id`、歌单与收藏保持不变** | **否（0 次重解析）** | **否（0 次）** |
| **3. 同路径标签微调 / 元数据更新** | `relative_path` 命中，但 `file_size_bytes`、`mtime_ns` 或 `generation_id` 任一变化 | 计算新 `partial_content_hash` 与音频技术属性；若仅 `mtime` 变而指纹与内容完全一致，刷新 `mtime_ns` 退出；若音频帧数/采样率/声道一致仅标签变，更新只读标签 | 保留 `file_id`、`track_id` 与 `album_id` | **是（1 次）** | 仅当 `artwork_sha256` 为新封面时解码，否则复用缓存 |
| **4. 同路径覆写为另一首音频（含严格同字节数覆写）** | `relative_path` 命中，且 `generation_id` 或 `mtime_ns` 变化（即使 `file_size_bytes` 恰好相同） | 计算 `partial_content_hash` + 音频技术属性（必要时升级 `full_content_hash`）；检出音频内容与时长/规格/核心标签突变 | **防误关联保护**：不把旧 `track_id` 静默套给新歌；旧 `track_id` 置为 `replaced_conflict`（保护旧收藏/歌单不被污染），为新文件分配新 `file_id`/`track_id` | **是（1 次）** | 仅当新封面不在缓存时解码 |
| **5. 全新文件（含同名不同目录专辑）** | 新 `relative_path` 且未命中任何同卷移动候选 | 走 Stage B 只读解析与 `partial_content_hash` 计算 | 分配新 `file_id` 与 `track_id`；若所在目录对应新发行目录，**即使专辑名与既有专辑完全相同也创建独立 `album_id`** | **是（1 次）** | 按 `artwork_sha256` 去重 |
| **6. 已「从曲库移除」的文件再次出现** | 文件仍在 `Documents/Music/`（或重扫命中 `removed_from_library` 记录） | 校验 `file_id` 与持久纠错/移除标记 | 尊重移除标记不擅自自动回流；当用户显式触发「重新加入曲库」时恢复 `active` 状态（0 重新复制） | 仅首次重加或文件有变时 | 复用缓存 |
| **7. 文件被用户在「文件」App 移出/删除** | `Documents/Music/` **完整枚举结束**，某 `relative_path` 未出现且未被移动重绑消耗 | 二次轻检 `fileExists == false` | 标记 `missing_file`，保留逻辑组织记录等待用户排查或主动清理；扫描中途取消时**禁止进入本分支** | **否** | **否** |

> **关键待验证点 `[待实测验证]`**：在 iOS `27.2.1` APFS 容器 `Documents/Music/` 下，`fileResourceIdentifierKey`、`documentIdentifierKey` 与 `generationIdentifierKey` 在经由「文件」App 移动、重命名、覆写及整机重启后的真实返回与稳定性，将在 `FT-02` 中逐项落盘原始证据。

---

## 6. CUE 整轨拆分与重新合并技术方案 `[已确认]`

### 6.1 核心业务与状态机约束

1. **一文件多逻辑曲目**：1 个整轨音频文件（如 `album.wav` 或 `album.flac`）+ 同名 `.cue` 文件在索引中映射为 `1 file_id → N track_id`，每条 `track_id` 精确记录 `(cue_track_no, start_frame, end_frame, sample_rate)`。
2. **单曲物理操作前置门禁**：当用户尝试对整轨中的某一首单曲执行独立物理文件操作（如单独移动、单独导出或单独删除原始文件）时，系统必须明确拦截并提示**「该曲目属于整轨文件，请先拆分整轨后再对单曲进行独立文件操作」**。
3. **两种状态严格互斥（零长期双份占用）**：
   - **拆分（Split）**：整轨 → $N$ 个独立单轨文件 → 全量 PCM 样本级校验通过 → 原子更新数据库将 $N$ 个 `track_id` 分别重绑到新单轨的 `file_id`（歌单/收藏/专辑关系 100% 保留）→ **立即删除原整轨文件与原 `.cue` 文件**。
   - **合并（Merge）**：同一专辑下具有相同音频规格（同采样率、同位深、同声道）的 $N$ 个独立单轨文件 → 1 个整轨文件 + 精确生成的 `.cue` 文件 → 全量 PCM 样本级校验通过 → 原子更新数据库将 $N$ 个 `track_id` 重绑回新整轨 `file_id` 与对应 `(start_frame, end_frame)` → **立即删除原 $N$ 个拆分单轨文件**。

### 6.2 PCM 样本级精确性与事务安全保障

- **逐样本无损红线**：
  - 拆分与合并全程**严禁重采样、严禁改变位深或声道数、严禁丢帧、重复帧或插入额外静音间隙**。
  - **样本精确校验公式**：
    $$\text{TotalFrames}_{\text{image}} \equiv \sum_{i=1}^{N} \text{TotalFrames}_{\text{split},i}$$
    $$\text{SHA256}(\text{PCM}_{\text{image}}[0..\text{TotalFrames}-1]) \equiv \text{SHA256}\left(\text{PCM}_{\text{split},1} \parallel \text{PCM}_{\text{split},2} \parallel \cdots \parallel \text{PCM}_{\text{split},N}\right)$$
  - 拆分后每首单轨的 PCM 流与原整轨对应 `[start_frame, end_frame)` 切片逐样值完全一致；重新合并后的整轨 PCM 流与原整轨逐样值完全一致。
- **临时文件与失败回滚事务协议**：
  1. **空间预检**：执行前检查设备可用空间 ≥ `预计输出总字节数 × 1.2 + 100 MB`，不足直接中止并提示。
  2. **临时隔离写入**：所有输出新文件先写入 `tmp/fidelune-work/cue-<tx_id>/`，绝不边删原文件边写新文件。
  3. **校验门禁**：逐轨解码验证帧数、规格与拼接 PCM 哈希 100% 匹配原文件。
  4. **原子提交与清理**：将校验通过的新文件移入 `Documents/Music/` 目标目录 → 单事务更新 SQLite 中 `physical_files` 与 `tracks` 映射 → **确认数据库事务提交成功后，删除旧源文件并清空临时目录**。
  5. **异常回滚**：步骤 1～3 任意环节报错、校验失败或被系统中断/强杀，**完整保留原始文件不受任何影响**；下次启动自动清扫 `tmp/fidelune-work/` 残留临时文件，不引入复杂长期双份备份机制。

---

## 7. 手机额外存储占用与重复识别的量化测量方法

### 7.1 手机额外存储占用测量方案

#### 定义与公式

1. **原始音频占用** $S_{\text{raw}}$：`Documents/Music/` 中全部原始音频与 CUE 文件的精确逻辑字节数总和。
2. **沙盒分目录统计**（由 Swift 原生遍历沙盒同时采集**精确逻辑字节 `fileSizeKey`** 与 **APFS 实际分配块字节 `totalFileAllocatedSizeKey`**）：
   - $S_{\text{Music}}$：`Documents/Music/` 总占用（其中单曲/整轨音频零额外拷贝，非原始副本增量 $S_{\text{dup\_audio}} = 0$）；
   - $S_{\text{AppSupport}}$：`Library/Application Support/Fidelune/`（SQLite 主库 + `-wal` + `-shm`）；
   - $S_{\text{Caches}}$：`Library/Caches/Fidelune/`（去重缩放封面缩略图）；
   - $S_{\text{tmp}}$：`tmp/`（常规扫描与 CUE 转换结束后应严格回到 `0 B`）。
3. **非原始音频额外空间开销与开销率**：
   $$S_{\text{extra}} = S_{\text{dup\_audio}} + S_{\text{AppSupport}} + S_{\text{Caches}} + S_{\text{tmp}}$$
   $$\eta_{\text{overhead}} = \frac{S_{\text{extra}}}{S_{\text{raw}}} \times 100\%$$

#### 采集节点与验收标准

在「空库基线」「首扫完成」「CUE 拆分完成后」「CUE 合并完成后」「5 轮无变化重扫后」「一键清缓存后」6 个节点自动落盘 JSON 空间快照，并在关键节点对照 iOS「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」的「App 大小」与「文稿与数据」截图核验：

| 指标 | PASS 标准 | FAIL 标准 |
| --- | --- | --- |
| 扫描音频拷贝残留 $S_{\text{dup\_audio}}$ | 严格 `= 0 B` | 出现任何被复制到 `Caches/` 或 `tmp/` 的残留音频 |
| 封面去重缩放效果（3 首同封面 2 MB 样本） | `Library/Caches/Fidelune/artwork/` 仅存 **1 个** 缩放缩略图，占用 ≤ 300 KB（节省 ≥ 95%） | 生成 3 份重复封面，或直接缓存 2 MB 原图 |
| CUE 拆分 / 合并后空间互斥性 | 转换完成后旧状态文件已删除、`tmp/fidelune-work/` 归 `0 B`，$S_{\text{Music}}$ 相比原整轨净增可控（无压缩 WAV 接近 0%、无损压缩仅允许帧头封装极微小差异），绝无双份留存 | 拆分或合并完成后同时保留整轨与分轨两套文件，或残留 `tmp` 临时文件 |
| 5 轮连续重扫空间稳定性 | 第 5 轮相对第 1 轮后 $S_{\text{extra}}$ 增长 ≤ 64 KB（仅 WAL 正常波动），`tmp/` 严格 `= 0 B` | 每次重扫空间持续增长 |
| 一键清缓存有效性与隔离性 | 清缓存后 $S_{\text{Caches}} = 0\text{ B}$，`Documents/Music/` 与 `Application Support` 条目 100% 完好 | 清缓存未清空，或误伤原始音频/索引/组织数据 |

### 7.2 重复识别情况测量方案

在 Swift 扫描管线与只读探针唯一入口处强制埋入 5 项原子计数器（每次 `scan_run_id` 独立清零），并记录 `stage_a_enum_ms`、`stage_b_parse_ms`、`db_commit_ms`：

| 计数器 | 统计位置 | 工程含义 |
| --- | --- | --- |
| `stat_entries_inspected` | Stage A 目录枚举每读一条 `URLResourceValues` 时 `+1` | 文件系统枚举与属性检查量 |
| `file_content_opens` | 任何实际调用 `FileHandle` / `open()` 读取音频文件内容字节处 `+1` | 真实磁盘内容打开次数 |
| `metadata_parse_count` | Stage B 执行音频格式头与标签只读解析入口 `+1` | 音频元数据识别次数 |
| `artwork_decode_count` | 封面解码与缩略图落盘入口 `+1` | 高耗时封面解码次数 |
| `db_write_rows` | SQLite 实际 `INSERT`/`UPDATE`/`DELETE` 行数（不含 `scan_runs` 自身 1 行） | 数据库写入负载 |

**重复识别率定义**：

$$\text{RedundantParseRate} = \begin{cases} 0\%, & \text{if } N_{\text{unchanged}} = 0 \\ \dfrac{\max(0,\; \text{metadata\_parse\_count} - N_{\text{changed}})}{N_{\text{unchanged}}} \times 100\%, & \text{if } N_{\text{unchanged}} > 0 \end{cases}$$

| 对照场景 | `file_content_opens` PASS 标准 | `metadata_parse_count` PASS 标准 | `artwork_decode_count` PASS 标准 | `RedundantParseRate` PASS 标准 |
| --- | --- | --- | --- | --- |
| **首次空库全量扫描** | $= N_{\text{valid\_audio}}$ | $= N_{\text{valid\_audio}}$ | $= N_{\text{unique\_artworks}}$ | 基线建立 |
| **无变化重扫**（冷启 / 切前台 / 手动 / 500 文件包） | **`= 0`** | **`= 0`** | **`= 0`** | **`= 0%`** |
| **仅修改或新增 $k$ 个文件** | $= k$（歧义覆写允许额外核验） | **`= k`** | $\le k_{\text{new\_unique\_art}}$ | **`= 0%`** |
| **仅物理移动/重命名 $m$ 个文件** | `= 0`（`fs_resource_id` 命中）或 $= m$（指纹核验重绑，须日志说明） | **`= 0`** | **`= 0`** | **`= 0%`** |

---

## 8. 真机验证用例矩阵（`FT-01` ～ `FT-10`）

所有用例按**「无损基础功能 → 文件操作/导出/CUE 转换 → 锁屏与压测 → 存储度量 → 生命周期销毁/隔离」**顺序编排。验证 App 应提供按编号顺序排列的一键操作按钮与自动比对卡片，最大程度降低发起人手工操作成本。

### 执行总览

| 编号 | 验证主题 | 是否破坏容器 | 预计耗时 |
| --- | --- | --- | --- |
| `FT-01` | `Documents/Music/` 文件 App 暴露、导入/整理/完整导出、排除 iCloud 备份与原文件零改写 | 否 | 3 分钟 |
| `FT-02` | 四维身份增量扫描、精确字节大小、零重复识别、同字节覆写防误关联与同名专辑独立性 | 否 | 5 分钟 |
| `FT-03` | 四类文件操作边界（移动物理文件 / 移动逻辑索引 / 从曲库移除保原件 / 二次确认删原件） | 否 | 4 分钟 |
| `FT-04` | 歌单与收藏按 `Music/` 相对路径独立导出、本地恢复与外部改路径失效边界 | 否 | 3 分钟 |
| `FT-05` | CUE 整轨拆分与重新合并（1 文件多逻辑曲目、状态互斥删旧、PCM 逐帧位精确与失败回滚） | 否 | 5 分钟 |
| `FT-06` | 容器内锁屏文件读取（已打开续读 vs 锁屏超 15 秒新开下一首 + `FileProtectionType`） | 否 | 3 分钟 |
| `FT-07` | 前台变更监听 vs 增量快照对照 + 500 微型文件批量压测、扫描中断恢复与播放并发回归 | 否 | 4 分钟 |
| `FT-08` | 手机额外存储占用、封面去重缩放、5 轮无变化重扫膨胀回归与一键清缓存隔离验收 | 否 | 2 分钟 |
| `FT-09` | 同身份覆盖安装（Build 1 → Build 2）与系统「卸载 App」（Offload）核验 | 低（保留数据） | 3 分钟 |
| `FT-10` | 「删除 App」（Delete）后重装与临时独立 Bundle ID 容器隔离验证（同签名团队，隔离副本） | **是（销毁测试容器）** | 3 分钟 |

---

### `FT-01`：容器 `Documents/Music/` 暴露、导入/整理/完整导出与零改写

- **前置条件**：安装并首次打开 `Fidelune P1-T3 (Build 1)`；素材包 `fixtures-p1t3/` 已传至 iPhone「文件」App「我的 iPhone → P1T3-Source」。
- **操作步骤**：
  1. 打开 App（自动初始化 `Documents/Music/` 并写入 `isExcludedFromBackup = true`），点击「核验容器与备份排除属性（FT-01 预检）」，确认读回 `isExcludedFromBackup == true`。
  2. 切到 iOS「文件」App →「我的 iPhone」，确认可见 `Fidelune P1-T3/Music`，且**看不到** `.sqlite`、日志或缓存文件。
  3. 将 `P1T3-Source/music_batch/`（含多格式、深层嵌套、特殊字符、3 首同封面、2 个同名「马勒第三交响曲」目录及坏文件）拷入 `Fidelune P1-T3/Music/`。
  4. 回到 App 点击「执行首次全量扫描」，等待完成；点击「校验全部源文件 SHA-256」对照 `manifest-sha256.json`。
  5. **完整导出原始音乐验证**：切到「文件」App，从 `Fidelune P1-T3/Music/` 将 1 个子目录完整拷贝导出至「我的 iPhone → P1T3-ExportCheck」，确认导出顺畅、目录结构原样可读且文件大小逐字节一致。
- **PASS 判定标准**：
  - `Documents/Music/` 可见且无内部数据库暴露，`isExcludedFromBackup == true` 实测生效；
  - 全部有效音频 100% 入库、坏文件与非音频安全跳过零崩溃；
  - 100% 原始音频扫描后 SHA-256 与基线严格一致（0 字节改写）；
  - 通过「文件」App 可无障碍完整导出原始音乐。
- **FAIL 判定标准**：
  - 「文件」App 不可见目录、`isExcludedFromBackup` 未生效、任意音频 SHA-256 改变、或内部数据库暴露在 `Documents/`。

---

### `FT-02`：四维身份增量扫描、精确字节、零重复识别与专辑独立性

- **前置条件**：紧接 `FT-01` 完成；App 内为测试曲目写入模拟专辑组织、多维分类（按专辑聚合展示验证）、歌单与收藏（记录各 `file_id`、`album_id`、`track_id`）。
- **操作步骤**：
  1. **同名不同专辑独立性校验**：检查 `music_batch/` 中两个均命名为「马勒第三交响曲」的独立目录（如 `Mahler_3_Abbado/` 与 `Mahler_3_Bernstein/`），核对系统是否为二者分配了 **2 个独立 `album_id`**（未按作品名/专辑名自动合并）；切入模拟多维分类视图，确认按专辑呈现且专辑内仅展示符合分类条件的曲目，未打散为散曲列表。
  2. **无变化重扫**：不改文件连续重扫 1 次；划掉 App 冷启动后再重扫 1 次。
  3. **同路径标签微调**：用 `overwrite_kit/trackC_retagged.flac`（精确字节数增加）替换曲目 C，回 App 增量扫描。
  4. **严格同字节数覆写为另一首歌（防误关联）**：用 `overwrite_kit/trackD_same_size_diff_song.wav`（与曲目 D **逐字节等长**但内容与时长不同）覆盖已收藏的曲目 D，回 App 增量扫描。
  5. **字节级精度核验**：确认数据库与日志记录的文件大小均为精确 `Int64` 字节数（如 `4,194,348` B），而非整数 MB。
- **PASS 判定标准**：
  - 两个同名「马勒第三交响曲」文件夹严格保持 2 个独立 `album_id`，多维分类按专辑展示且只列符合条件曲目；
  - 两次无变化重扫严格满足 `file_content_opens == 0`、`metadata_parse_count == 0`、`artwork_decode_count == 0`、`RedundantParseRate == 0%`；
  - 曲目 C 仅触发 `metadata_parse_count == 1` 且保留原 `track_id`；
  - 曲目 D 同字节数覆写被准确检出（记录 `generation_id` 与 `mtime_ns` 实测值），触发 `replaced_conflict` 防误关联保护，**未将旧曲收藏误套在新歌上**。
- **FAIL / DEGRADE 判定标准**：
  - 发生跨目录同名专辑自动合并 → **FAIL**；
  - 任意未变化文件触发重解析（`RedundantParseRate > 0%`）→ **FAIL**；
  - 若系统 `generationIdentifierKey` 在同字节同秒覆写时未更新导致漏检 → 记录为平台实测限制并在报告提出精确处理建议。

---

### `FT-03`：四类文件操作语义边界验证

- **前置条件**：紧接 `FT-02` 完成，确认目标曲目 A/B/C/D 均已绑定歌单、收藏或专辑归属。
- **操作步骤**：
  1. **操作 1（移动物理文件）**：在「文件」App 将已收藏曲目 A 改名并移动到 `Music/UserOrganized/Sub1/`，回 App 增量扫描。核对 `track_id`、`album_id` 与收藏/歌单是否保持不变，且 `metadata_parse_count == 0`。
  2. **操作 2（移动逻辑索引）**：在 App 内点击「将曲目 B 逻辑移至自定义专辑/调整歌单顺序」，核对 `Documents/Music/` 中曲目 B 的物理路径与 SHA-256 **完全未变**，仅数据库逻辑归属更新。
  3. **操作 3（从曲库移除）**：在 App 内对曲目 E 执行「从曲库移除」；核对曲库展示列表已移除曲目 E，但「文件」App 中 `Documents/Music/` 下的曲目 E **物理文件 100% 完好留存**；再次常规重扫确认不擅自回流；点击「重新扫描并重新加入曲库」确认可顺利重新恢复入库。
  4. **操作 4（删除原始文件）**：在 App 内对独立测试曲目 F 点击「删除原始文件」；核对**必须弹出显眼风险提示并要求二次确认**；先点「取消」确认文件仍在；再执行确认删除，核对「文件」App 中曲目 F 已被物理删除且数据库状态同步更新。
- **PASS 判定标准**：
  - 四类操作的物理影响、逻辑影响与安全门禁 100% 符合第 2.3 节定义；
  - 移动物理文件 0 次重解析且逻辑组织不丢；移动逻辑索引 0 物理改动；从曲库移除 0 物理删除且支持重新加入；删除原始文件必须经二次确认后才物理移除。
- **FAIL 判定标准**：
  - 任意一类操作越界（如「从曲库移除」误删了原文件，或「删除原始文件」无二次确认即直接删除，或「移动逻辑索引」擅自挪动/改写了物理文件）。

---

### `FT-04`：歌单与收藏独立导出、本地恢复与外部篡改边界

- **前置条件**：当前曲库已有至少 1 个模拟自定义歌单（含普通单曲 + 整轨曲目）与模拟「收藏」（直接关联单曲）。
- **操作步骤**：
  1. 在 App 点击「导出歌单与收藏（FT-04）」，将导出文件保存至「文件」App 的「我的 iPhone → P1T3-ExportCheck/playlists_export.json」。
  2. 检查导出内容摘要：确认所有路径均以 `Music/` 为根的相对路径（无容器 UUID 绝对前缀），且含精确 `file_size_bytes` 与曲目标识。
  3. **同结构恢复验证**：在 App 点击「清空模拟歌单/收藏并从导出文件恢复」，验证全部单曲收藏与歌单顺序 100% 精确恢复。
  4. **外部篡改路径失效边界验证**：将 `playlists_export.json` 另存一份副本，或把其中 1 条曲目的物理文件在「文件」App 中改名且移到无关路径并改变文件名后执行恢复预检；确认系统清晰报告「该条目路径已失效、未找到匹配」，**绝不强行误关联到其他曲目**，其余未变条目正常恢复。
- **PASS 判定标准**：
  - 导出格式干净使用 `Music/` 相对路径与精确曲目标识；
  - 原结构恢复准确率 100%；
  - 外部破坏路径的条目如实报错跳过、0 误关联、不崩溃。
- **FAIL 判定标准**：
  - 导出包含硬编码沙盒绝对 UUID 路径、常规恢复丢单曲/乱序、或路径失效时发生张冠李戴误关联。

---

### `FT-05`：CUE 整轨拆分与重新合并验证（核心新增）

- **前置条件**：将 `P1T3-Source/cue_kit/` 中的测试整轨样本（如 3 轨连续合成信号 `image_44100_16.wav` + `image_44100_16.cue`，以及 1 组可选无损压缩 FLAC 整轨 `image_flac.flac` + `image_flac.cue`，共约 12 MB）拷入 `Documents/Music/CueTest/` 并完成扫描。
- **操作步骤**：
  1. **1 文件多逻辑曲目与单曲操作门禁**：
     - 核对数据库将 `image_44100_16.wav` 解析为 `1 file_id → 3 track_id`（精确记录每轨 `start_frame` / `end_frame`）；将第 2 轨加入「收藏」与歌单。
     - 尝试对第 2 轨直接点击「删除原始文件 / 单独移动文件」，核对系统拦截并提示「必须先拆分整轨」。
  2. **模拟失败回滚测试（先测安全性）**：
     - 点击「执行 CUE 拆分（注入校验失败/空间不足模拟）」，确认操作安全中止、**原整轨与 `.cue` 完好无损**、`tmp/fidelune-work/` 已清空、数据库未出现半成品曲目。
  3. **真实整轨拆分（Split）**：
     - 点击「执行 CUE 整轨拆分」，观察进度完成；
     - App 自动执行 **PCM 逐样本比对**：把拆分后的 3 个单轨解码串联成完整 PCM 流，与拆分前记录的原整轨 PCM SHA-256 及总帧数核对（0 丢帧、0 重复帧、0 额外静音间隙、0 重采样）；
     - 核对「文件」App `Music/CueTest/`：**原整轨文件与原 `.cue` 已被删除**，仅存在 3 个独立单轨文件（状态严格互斥），`tmp/` 占用 `0 B`；
     - 核对第 2 轨的 `track_id` 仍保留在「收藏」与歌单中，且此时允许对单轨执行独立物理文件操作。
  4. **真实重新合并（Merge）**：
     - 点击「将 3 个拆分单轨重新合并为整轨 + CUE」；
     - App 自动执行 **PCM 逐样本比对**：验证重新合并后的整轨解码 PCM SHA-256 及总帧数与最初原整轨 **100% 逐样本一致**，新生成 `.cue` 索引点精确对齐；
     - 核对「文件」App `Music/CueTest/`：**原 3 个拆分单轨文件已被删除**，仅存在合并后的新整轨与 `.cue`（状态严格互斥），`tmp/` 占用 `0 B`；
     - 核对第 2 轨 `track_id` 的「收藏」与歌单关联 100% 保留。
- **PASS 判定标准**：
  - 1 文件多逻辑曲目建模准确，整轨单曲独立文件操作被正确拦截；
  - 模拟失败时原文件 100% 保留、0 临时垃圾残留；
  - 拆分与重新合并的 **PCM 总帧数误差 `= 0`、逐样本 PCM SHA-256 `100% 一致`**（0 丢帧、0 重复帧、0 静音间隙、0 重采样）；
  - 拆分后原整轨已删、合并后原分轨已删，无双份文件长期留存；
  - 拆分与合并全过程 `track_id` 及其歌单/收藏关系 100% 保留。
- **FAIL / DEGRADE 判定标准**：
  - 任意 1 帧 PCM 误差、引入静音间隙或采样率变化 → **阻断性 FAIL**；
  - 失败时误删原文件，或成功后仍残留双份音频/临时文件 → **FAIL**；
  - 若 FLAC 整轨因系统 `ExtAudioFile` 不支持 FLAC 写入而仅先跑通 WAV/ALAC → 明确标记 FLAC 编码器待 `P1-T5` 选型补齐 `libFLAC`/FFmpeg，禁止冒充 FLAC 已通过。

---

### `FT-06`：容器内锁屏文件读取与跨曲新开验证

- **前置条件**：iPhone 已开启锁屏密码（激活 iOS Data Protection）；`Documents/Music/` 内有 2 首各 20 秒的音频测试文件；应用声明 `UIBackgroundModes = ["audio"]`。
- **操作步骤**：
  1. 点击「检查文件保护等级（FT-06 预检）」，记录 `Documents/Music/` 音频文件与 `Library/Application Support/Fidelune/library.sqlite` 的实际 `URLResourceKey.fileProtectionKey`。
  2. 点击「开始容器锁屏连续读取测试（2 首 × 20 秒，本机扬声器低音量/静音）」，立即按电源键锁屏并等待 **45 秒**（跨过锁屏后 10 秒密钥锁定窗口，覆盖第 1 首已打开句柄持续读取、第 20 秒锁屏态查询 SQLite 并**新打开第 2 首音频文件**）。
  3. 解锁回到 App，核对自动生成的锁屏读取遥测日志。
- **PASS 判定标准**：
  - 第 1 首全程无读错；
  - 锁屏超过 15 秒后，SQLite 索引查询与第 2 首音频新打开及全程读取 **0 报错**（无 `NSFileReadNoPermissionError`）。
- **FAIL 判定标准**：
  - 锁屏态读取或新开下一首音频/查库报错 → **阻断性 FAIL**（必须核查 `FileProtectionType` 配置，未解决前不得通过 `G1`）。

---

### `FT-07`：前台监听 vs 增量快照、500 微型文件批量压测与播放并发

- **前置条件**：将 `P1T3-Source/bulk_500/`（500 个 4 KB 合法微型 WAV，分 25 个子目录，总计 ~2 MB）准备就绪；App 内置 `NSFilePresenter` 与 `DispatchSourceFileSystemObject` 监听实验记录器。
- **操作步骤**：
  1. **前台监听 vs 增量快照对照**：开启「监听实验模式」，切到「文件」App 在 `Documents/Music/` 新增 1 个文件、删除 1 个文件、重命名 1 个文件；保持 App 后台 10 秒后切回前台。对比 `NSFilePresenter`、`DispatchSource` 与切前台自动触发的 **Stage A 增量快照** 检出率与延迟。
  2. **500 微型文件批量压测与中断恢复**：将 `bulk_500/` 拷入 `Documents/Music/Bulk500/`；点击「开始 500 文件批量扫描并在 30% 自动中断」；核对中断后数据库完整、未将剩余文件或既有曲目误标缺失；再点「继续补全扫描」，核对总数为精确 500 且已入库批次 `metadata_parse_count == 0`；完成后再做 1 次无变化重扫，记录 500 文件 Stage A 枚举总耗时（ms）。
  3. **播放与批量扫描并发回归**：起播 1 首 30 秒无损音频，播放期间触发 500 文件增量重扫，确认音频全程无卡顿或异常中断。
- **PASS 判定标准**：
  - 切回前台触发的增量快照增/删/改名检出率 **100%**；
  - 500 文件中断扫描 0 索引损坏、0 误标缺失，续扫后无重复解析；500 文件无变化重扫 `file_content_opens == 0`、`metadata_parse_count == 0`；
  - 播放与批量扫描并发期间 0 音频卡顿/中断。
- **FAIL / DEGRADE 判定标准**：
  - `NSFilePresenter` / `DispatchSource` 漏报或延迟高 → **不视为阻断失败**，直接以此实测为依据锁定「启动/切前台/进视图增量快照 + 手动刷新兜底」；
  - 增量快照漏检、中断破坏数据库、500 文件无变化重扫出现重复解析、或扫描导致播放卡顿 → **FAIL**。

---

### `FT-08`：额外存储占用、封面去重、5 轮重扫回归与一键清缓存

- **前置条件**：完成 `FT-01`～`FT-07`（曲库中已含 3 首同大封面曲目与 `Bulk500`）。
- **操作步骤**：
  1. 点击「执行 5 轮连续无变化重扫回归（FT-08）」，记录每轮 5 项计数器及沙盒各目录双口径空间快照。
  2. 打开 iOS「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」，记录「App 大小」与「文稿与数据」并截图。
  3. 回到 App 点击「一键清理临时缓存」，核对 `Library/Caches/Fidelune/` 归零、`Documents/Music/` 与 `Application Support` 100% 完好；再触发封面预览确认缩略图可按需干净重建。
- **PASS 判定标准**：严格满足第 7.1 节与第 7.2 节全部 PASS 门槛。
- **FAIL 判定标准**：任意轮次 `metadata_parse_count > 0`、空间随重扫递增、`tmp/` 残留未清、或清缓存误伤音频/数据库。

---

### `FT-09`：容器生命周期（保留向）—— 覆盖安装与系统「卸载 App」（Offload）

- **前置条件**：已导出并备份 `FT-01`～`FT-08` 完整诊断报告；备妥同 Bundle ID（`io.github.scutlzh684.fideluneP1t3`）的 `Build 2` 未签名 IPA。
- **操作步骤**：
  1. **同身份覆盖安装**：保留手机上的 `Build 1`，用同一免费 Apple ID 与同一 Sideloadly 设置通过 USB 覆盖安装 `Build 2`。打开确认显示构建号 `2`，不重新扫描直接点击「覆盖安装完整性核对（FT-09A）」，核验 `Documents/Music/` 音频 SHA-256、SQLite 索引/组织/纠错摘要与缓存状态。
  2. **系统「卸载 App」（Offload）核验**：进入 iPhone「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」检查是否出现「卸载 App」按钮：
     - **情形 A（存在入口）**：点击「卸载 App」后同身份重装 `Build 2`，运行「Offload 完整性核对（FT-09B）」，逐项记录原始音频、索引/组织、缓存的保留情况；
     - **情形 B（免费侧载仅显示「删除 App」）**：截图留证并客观归档为 `环境受限（非缺陷）`，进入 `FT-10`。
- **PASS 判定标准**：
  - 同身份覆盖安装后原始音频、SQLite 索引/组织/纠错与缓存 100% 完好；
  - 若支持 Offload，重装后原始音频与 `Application Support` 数据 100% 保留（`Caches` 被系统清理属预期）。
- **FAIL 判定标准**：同身份覆盖安装导致原始音乐或 SQLite 数据丢失/损坏。

---

### `FT-10`：容器生命周期（销毁与隔离向）—— Delete App 与临时独立 Bundle ID

- **安全前提**：**仅操作可丢弃的 `Fidelune P1-T3` 测试包与测试副本，严禁触碰 Build 20 或任何真实个人曲库！**
- **操作步骤**：
  1. **临时独立 Bundle ID 容器隔离测试（不更换签名团队）**：
     - 保留手机上已含测试数据的 `Fidelune P1-T3`（`io.github.scutlzh684.fideluneP1t3`），使用**同一免费 Apple ID / 同一签名团队**，在 Sideloadly 中临时修改 Bundle ID（例如改为 `io.github.scutlzh684.fideluneP1t3Iso`）安装一份并存隔离包（占用第 3 个临时槽位，测完即删）。
     - 打开该独立 Bundle ID 包，核实其 `Documents/Music/` 与 `Application Support` 均为空、完全无法读取原包容器数据，且「文件」App 中显示为独立隔离目录；同时确认原包数据丝毫不受影响。
     - 立即长按删除该临时隔离包（释放槽位）。
  2. **删除 App（Delete）验证**：
     - 确认此前在 `FT-01` / `FT-04` 导出到「我的 iPhone → P1T3-ExportCheck」的原始音乐副本与 `playlists_export.json` 仍独立存在于容器之外；
     - 在主屏长按 `Fidelune P1-T3` →「移除 App」→「删除 App」；
     - 打开「文件」App 核对：`Fidelune P1-T3` 容器目录及其内测试音频已全部消失，而容器外 `P1T3-ExportCheck` 中的导出音频与歌单文件 **100% 完好**；
     - 重新安装 `Build 2`，打开确认新容器为空；将 `P1T3-ExportCheck` 中的导出音乐放回 `Music/` 并导入 `playlists_export.json`，顺带完成一次「删装后靠导出恢复」闭环收尾；测试完成后清理全部可丢弃测试文件。
- **PASS 判定标准**：
  - 同签名团队下不同 Bundle ID 容器 100% 隔离、互不污染；
  - Delete App 后容器内全部媒体与索引一并清除，外部导出音乐与歌单文件 100% 无损保留，为应用内删除风险提示提供直接实测依据。

---

## 9. 最小测试素材包、设备条件与证据回收规范

### 9.1 最小测试素材包（`fixtures-p1t3/`）

由执行 Agent 提供确定性 Python 脚本（基于 FFmpeg 生成合法免版权测试音与确定性封面并输出 `manifest-sha256.json`），总大小约 **35～40 MB**，全部可丢弃：

| 子目录 / 分组 | 文件数量 | 规格与构造特征 | 总大小 | 服务用例 |
| --- | ---: | --- | ---: | --- |
| `music_batch/formats/` | 6 | FLAC (16/44.1, 24/96)、ALAC (m4a)、WAV (24/48)、MP3、AAC（含 2 首 20 秒音频供锁屏连读与播放并发） | ~12 MB | `FT-01`、`FT-02`、`FT-03`、`FT-06`、`FT-07` |
| `music_batch/shared_art/` | 3 | 同专辑 3 首 FLAC，内嵌完全相同的 2 MB 2000×2000 JPEG 封面 | ~7 MB | `FT-01`、`FT-08` |
| `music_batch/same_title_albums/` | 4 | 两个独立目录 `Mahler_3_VersionA/` 与 `Mahler_3_VersionB/`，内嵌**完全相同的专辑名「马勒第三交响曲」**，各含 2 首音频 | ~4 MB | `FT-02`（同名不同专辑绝不自动合并） |
| `music_batch/nested/L1/L2/L3/` | 3 | 深层嵌套 + 中文/日文/全半角空格/特殊符号/Emoji 文件名 | ~3 MB | `FT-01`、`FT-03`、`FT-04` |
| `music_batch/edge_cases/` | 3 | 1 个截断坏 FLAC、1 个 0 字节 `.flac`、1 个非音频 `notes.txt` | < 100 KB | `FT-01` |
| `overwrite_kit/` | 2 | ① `trackC_retagged.flac`（改标签、精确字节数变长）；② `trackD_same_size_diff_song.wav`（与曲目 D **逐字节等长**但内容与时长不同） | ~4 MB | `FT-02` |
| `cue_kit/` | 2 组 | ① 3 轨连续合成信号 `image_44100_16.wav` + `image_44100_16.cue`（标准 44.1 kHz/16 bit，精确对齐 588 样本/CUE 帧）；② 可选 FLAC 整轨对照 `image_flac.flac` + `image_flac.cue` | ~8 MB | `FT-04`、`FT-05` |
| `bulk_500/` | 500 | 500 个 4 KB 合法微型 WAV（分 25 个专辑子目录，每目录 20 首） | ~2 MB | `FT-07`、`FT-08` |

### 9.2 设备与侧载条件 `[已确认]`

- **真机**：iPhone 17（`iPhone18,3`，iOS `27.2.1`，开发者模式已开，已设锁屏密码，可用空间 ≥ 2 GB）。
- **侧载名额**：iPhone 17 当前**仅安装 Build 20 一个侧载 App**，剩余 2 个免费侧载名额，已可直接预留 1 个名额给 `Fidelune P1-T3`（执行 `FT-10` 临时独立 Bundle ID 隔离测试时短暂使用第 3 个名额，测完立即卸载，全程不干扰 Build 20）。
- **主机与诊断**：Windows 主机 + USB 数据线 + Sideloadly（沿用同一免费 Apple ID，不更换签名团队）+ `pymobiledevice3` 11.64.0。

### 9.3 证据回收与脱敏规范

1. **自动结构化取证**：App 内生成 `p1-t3-diagnostics.jsonl`、`p1-t3-acceptance-report.json` 与 `p1-t3-acceptance-report.md`，支持应用内分享导出及 Windows `pymobiledevice3` USB 拉取。
2. **公开归档脱敏红线**（提交至 `docs/verification/p1-t3/` 前逐项核查）：严禁提交真实 Apple ID、UDID/ECID、设备序列号、签名描述文件与已签名 IPA；沙盒绝对路径 UUID 统一脱敏为 `<CONTAINER>`。

---

## 10. 需重点关注的 iOS 系统限制与仍存技术风险

以下风险均尚未获 iPhone 17 真机实测闭环，执行阶段须逐项取证并在 `PHASE1_POC_REPORT.md` 如实汇报：

| 编号 | 风险 / 系统限制 | 影响范围 | 验证与应对策略 |
| --- | --- | --- | --- |
| `R-01` | **iOS 免费侧载应用可能不显示系统「卸载 App (Offload)」入口** `[待实测验证]` | `FT-09`、用户生命周期说明 | iOS 通常仅对 App Store 应用开放 Offload。若实测无入口，诚实归档平台边界，避免在侧载说明中做虚假承诺。 |
| `R-02` | **APFS 容器内 `fileResourceIdentifier` / `documentIdentifier` / `generationIdentifier` 的真实稳定性** `[待实测验证]` | `FT-02`、`FT-03` 移动重绑与同字节覆写检测 | 经「文件」App 跨目录移动或覆写时，不同系统操作可能复用或变更 inode/generation。实测落盘原始键值，若存在不稳定情形则按第 5.2 节自动触发轻量指纹与歧义升级校验。 |
| `R-03` | **CUE 拆分/合并对非 WAV 无损格式（尤其是 FLAC）的 iOS 编码器依赖** `[待实测验证]` | `FT-05`、`P1-T5` 技术选型 | iOS 原生 `ExtAudioFile` 可无损读写 WAV/ALAC 并解码 FLAC，但**不支持原生编码写入 FLAC**。P1-T3 验证中需明确区分 WAV/ALAC 原生链路与 FLAC 所需的第三方无损编码库（`libFLAC` / FFmpeg）引入成本与许可证要求。 |
| `R-04` | **真实世界 CUE 规范边界与非 CDDA 精度风险** `[待实测验证]` | `FT-05` 及后续正式版 CUE 功能 | 真实 CUE 存在非 UTF-8 字符集（GBK/Shift-JIS）、`INDEX 00`（前导间隙）归属语义（拆回单曲再合并时若未持久化 `INDEX 00` 偏移可能导致重新生成的 CUE 时间点偏移），以及高解析（96/192 kHz）音频按 1/75 秒 CUE 帧表示的舍入误差。本轮先验证标准 44.1 kHz 精确帧对齐与 PCM 零误差，非标准编码与 `INDEX 00` 保留策略须在阶段 2 冻结规格。 |
| `R-05` | **CUE 大文件转换期瞬时双倍磁盘空间与后台被杀中断风险** `[待实测验证]` | `FT-05`、低剩余存储设备 | 转换完成校验前必须保留原文件，瞬时需要约 1× 额外临时空间；且大整轨转换若切到后台可能被系统挂起。须强制执行转换前剩余空间预检、分块低内存流式读写与启动时自动清扫 `tmp/fidelune-work/` 孤儿临时文件。 |
| `R-06` | **锁屏 > 15 秒后「文件」App 外部拷入文件的默认 `FileProtectionType` 行为** `[待实测验证]` | `FT-06` 锁屏连续跨曲播放 | 容器内应用自建文件可显式指定 `.completeUntilFirstUserAuthentication`，但用户经「文件」App 外部拷入 `Documents/Music/` 的新文件保护等级由系统赋予，须在 `FT-06` 实测确认其锁屏后是否允许新打开文件描述符。 |
| `R-07` | **容器目录前台监听（`NSFilePresenter` / `DispatchSource`）对深层子目录的漏报风险** `[待实测验证]` | `FT-07` 目录变更检测 | `DispatchSource` 的 `EVFILT_VNODE` 仅监控单个目录节点而非整棵深层子树，`NSFilePresenter` 依赖变更方走 `NSFileCoordinator`。通过 `FT-07` 实测决定是否以「前台增量快照 + 手动刷新」作为唯一可靠主机制。 |
| `R-08` | **「删除 App」不可逆销毁 `Documents/Music/` 的用户资产风险** | 个人与群友长期日常使用 | 单一根目录架构显著降低了权限复杂度，但放大了误删 App 导致原始音乐随容器清空的风险。必须依靠 `FT-10` 实测固化应用内高频风险提示、明确「完整导出原始音乐」与「歌单/收藏独立导出」路径。 |

---

## 11. 给后续执行 Agent 的最小验证原型（Spike P1-T3）实现蓝图与交接规格

全部前置产品与范围决策均已确认，后续执行 Agent 可直接在 `feat/p1-t3` 分支按以下极简骨架落地验证工程：

1. **工程与 CI 边界**：
   - 工程目录：`spikes/p1-t3/`（独立最小 Flutter + Swift 工程，**不修改 `spikes/p1-t1/` 或任何其他分支代码**）；
   - CI 工作流：`.github/workflows/p1-t3-ios.yml`（复用 P1-T1 的 macOS runner + Xcode 26.3 + Flutter 3.44.0 无签名 IPA 与 dSYM 校验链路，一次构建产出 `Build 1` 与 `Build 2` 供 `FT-09` 覆盖安装）；
   - Bundle ID：`io.github.scutlzh684.fideluneP1t3`；`Info.plist` 配置 `UIFileSharingEnabled = YES`、`LSSupportsOpeningDocumentsInPlace = YES`、`UIBackgroundModes = ["audio"]` 及标准 `UIApplicationSceneManifest`。
2. **原生 Swift 模块划分（`spikes/p1-t3/ios/Runner/FileAccess/`）**：
   - `SandboxLayoutManager.swift`：初始化 `Documents/Music/`（强制 `isExcludedFromBackup = true`）、`Library/Application Support/Fidelune/`、`Library/Caches/Fidelune/artwork/`、`tmp/fidelune-work/`；采集逻辑字节与 APFS 分配块双口径空间快照、核验 `FileProtectionType`、实现一键清缓存与启动清扫孤儿临时目录。
   - `IncrementalScanner.swift`：实现 Stage A 单次目录枚举与精确字节/属性快照、Stage B 受限并发只读解析、`partial_content_hash` 与歧义升级 `full_content_hash`、以及 5 项原子计数器（`stat_entries_inspected`、`file_content_opens`、`metadata_parse_count`、`artwork_decode_count`、`db_write_rows`）。
   - `LibraryStore.swift`：直接调用系统 `libsqlite3`（WAL 模式 + 批事务），落地最小四维身份表（`physical_files`、`albums`、`tracks`、`playlists`、`playlist_items`、`favorites`、`track_categories`、`scan_runs`），实现四类文件操作、同名不同专辑隔离、多维分类按专辑聚合查询及 `Music/` 相对路径歌单/收藏导出恢复。
   - `ArtworkCacheProbe.swift`：基于 ImageIO (`CGImageSourceCreateThumbnailAtIndex`) 实现按 `artwork_sha256` 去重缩放落盘，零第三方图片库依赖。
   - `CueTransformEngine.swift`：实现最小 `.cue` 解析（`1 file_id → N track_id`）、单曲文件操作前置拦截、空间预检、临时目录拆分/合并、PCM 逐帧 SHA-256 精确比对、原子提交与旧文件删除、以及失败注入回滚测试。
   - `LockScreenAndMonitorProbe.swift`：极简后台 `AVAudioSession(.playback)` 连续跨曲文件读取（`FT-06`）+ `NSFilePresenter` / `DispatchSource` 监听对比实验（`FT-07`）。
3. **极简引导式 Flutter UI（`spikes/p1-t3/lib/`）**：
   - 顶部固定「实时空间占用 & 5 项重复识别计数器」摘要条；
   - 主体按 `FT-01`～`FT-10` 顺序提供可折叠引导卡片、一键触发动作、自动 PASS/FAIL 指标核验与「一键导出验收报告与 JSONL 日志」按钮。
4. **交付物归档路径**：
   - 脱敏实测日志与验收报告归档至 `docs/verification/p1-t3/`；
   - 实测结论汇总补充至 `docs/verification/PHASE1_POC_REPORT.md` 的 `P1-T3` 章节，交付 `P1-T5` 与门禁 `G1` 正式裁决。

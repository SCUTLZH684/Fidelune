# 阶段 1 真机验证报告

## P1-T1 · 无 Mac 的 iOS 构建、签装与诊断

首次验证于 2026-11-26 在 Windows 和 iPhone 17 上执行。依据 [G0 审查](../specs/V1_SCOPE_MATRIX.md#g0-门禁审查)及[阶段 0 验证用例](../research/IOS_BUILD_SIGN_RESEARCH.md#p1-t1--验证用例与回收证据)。工程、复跑步骤及操作说明见[验证目录](../../spikes/p1-t1/)。

### 云构建与制品

**实测通过。** 提交 `ca24b65262ce5dbe13b5af131748b7d4fbe812b5` 触发三个独立的 GitHub 托管冷构建。三次均通过锁定依赖解析、静态分析、Flutter 界面测试、无签名归档、IPA 打包和上传。Windows 本地也通过静态分析和 1 项 Flutter 界面测试。 [Actions 运行](https://github.com/SCUTLZH684/Fidelune/actions/runs/45827734376)

- runner 标签 `macos-15`，arm64。A 使用镜像 `20261123.0558.1`，A-repeat 和 B 使用 `20261118.0550.1`。已核对 macOS 15.8.2（24H232）、Xcode 26.3（17C529）、iPhoneOS SDK 26.2、Flutter stable 3.44.0（框架 `559ffa3f75`、引擎 `4c525dac5e`）、Dart 3.12.0。
- 三包均为 Release，应用版本 0.1.0，Bundle ID 为 `io.github.scutlzh684.fideluneP1t1`，最低系统为 iOS 14.0，Runner 为 arm64。工作流核对应用根目录无 `embedded.mobileprovision` 或 `_CodeSignature`，Runner 无签名且 Mach-O UUID 与其 dSYM 一致。包内 `Flutter.framework` 和 `App.framework` 保有各自的签名资源。没有 iOS 第三方原生插件。依赖锁文件 SHA-256 为 `dd2633a64a69c47d57d6fb26584b103be0ca955334f5c09328d73ef44d94bef9`。

计时单位为秒。排队按运行创建至 job 开始计算，job 总计含 Checkout、清理等步骤。上传列分别列出 IPA 与 dSYM 的用时。三次均为冷构建，未测缓存命中或增量构建。

| 构建 | 排队 | Flutter 设置 | 依赖、分析、测试 | Xcode 归档 | 校验和打包 | 上传 IPA / dSYM | job 总计 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [A](https://github.com/SCUTLZH684/Fidelune/actions/runs/45827734376/job/139936126896) | 3 | 59 | 25 | 43 | 7 | 2 / 2 | 145 |
| [A-repeat](https://github.com/SCUTLZH684/Fidelune/actions/runs/45827734376/job/139936127159) | 4 | 111 | 91 | 148 | 18 | 3 / 4 | 386 |
| [B](https://github.com/SCUTLZH684/Fidelune/actions/runs/45827734376/job/139936127489) | 3 | 89 | 47 | 101 | 12 | 2 / 1 | 265 |

**Windows 下载实测通过。** A、A-repeat、B 在 GitHub 连接器提供的下载通道用时分别为 6.471、14.843、8.246 秒。Windows 校验了三个 ZIP 的完整性，三个 IPA 的 SHA-256 均与各自的构建元数据一致。A、B 的 dSYM 下载分别用时 29.502、39.061 秒，SHA-256 均匹配。GitHub 制品存储直连曾在 60 秒时超时，另一连接下载 A 成功但耗时 160.521 秒。

| 构建 | 构建号 | IPA 字节数 | IPA SHA-256 | Runner UUID |
| --- | ---: | ---: | --- | --- |
| A | 1 | 6174103 | `f37dff914ec2816d7bffde99a4f63a8ca574cd13c895a5da3c867981a3a11c7b` | `48860625-063C-3FE9-8279-3281A7B832D3` |
| A-repeat | 1 | 6174103 | `e8dc5a262cdcd397cbc44a76a6699b77685077ee45d445f190ff738023792107` | `48860625-063C-3FE9-8279-3281A7B832D3` |
| B | 2 | 6174100 | `0eeb96cfd683db08180570ca24b3145b89b74ed33df809fc5f1578750f44d628` | `E658AE7E-3387-3406-B8C8-5AE2405CF51F` |

**构建内容可复现。** A 与 A-repeat 的 48 个非目录 ZIP 条目路径和解压后的逐文件 SHA-256 全部相同，Runner UUID 一致。**整包字节一致性未通过。** 两份 IPA 哈希不同，25 个文件条目的 ZIP 时间戳不同。

### 真机与 USB

**设备与服务实测通过。** Windows 版本 26H2（26300），Apple Mobile Device Service 正常运行。pymobiledevice3 11.64.0 通过已配对的 USB 读取 iPhone 17（`iPhone18,3`，iOS 27.2.1，24B156）。开发者模式已开启，可用存储已在本机核对。USB 上可打开实时日志流和崩溃报告列表服务。签装使用本机 Sideloadly v0.72。

### 免费签装与首次运行

**实测通过。** 发起人用免费 Apple 账号，经 Sideloadly 的 Apple ID 模式和 USB 安装 A，看到 Done，打开应用并确认界面显示构建 1。Windows 通过 USB 核对了构建号和对应的开发描述文件。Sideloadly 默认签装后实际 Bundle ID 带工具添加的后缀。完整签名身份和设备标识留在本机。

以下时间为北京时间。Actions 于 11 月 26 日 21:17:38 创建，USB 于 21:27:48.752 首次观测到构建 1，端到端 10 分 10.752 秒，包含制品下载重试和人工操作等待。初次描述文件于当日 21:27:39 签发，到 12 月 3 日 21:27:39，实际有效期 604800 秒，设备返回 `get-task-allow=true`。从签发到 USB 观测约 9.752 秒。Sideloadly 的 Start 到 Done 未独立计时。

**退出重开和崩溃后重开实测通过。** 构建 1 首次显示空状态，写入了独立 WAV 样本与组织 JSON，并在系统目录选择器中保存独立测试目录书签。发起人划掉应用后重开，再触发受控崩溃并重开。三次截图的媒体摘要、组织标记、书签摘要均相同，外部目录标记可读。公开报告留存比对结论。

### USB 日志与受控崩溃

**实测通过。** pymobiledevice3 在 Windows 读到 `FIDELUNE_P1T1 diagnostic marker` 与 `FIDELUNE_P1T1 controlled crash`，设备日志时间分别为 21:30:12.118873 与 21:30:24.333579。随后通过 USB 回收构建 1 的 21941 字节 `.ips`，类型 `EXC_BREAKPOINT`，信号 `SIGTRAP`。报告记录 21:30:24.4100，Windows 于 21:30:27.440197 读到，按设备与 Windows 时间戳相差约 3.030 秒。崩溃中 Runner 镜像 UUID 与本机 A 的 dSYM 匹配。Windows 使用该 dSYM 符号表把故障栈上的 Runner 帧 `0x824c` 定位到 `controlledCrash() + 84` 字节，验证了函数级符号定位。

### 覆盖安装与三项数据保留

**实测通过。** 发起人保留 A，用相同的免费签名身份经 USB 安装 B。Start 到 Done 约 12 秒，由发起人计时。Windows 于 11 月 26 日 21:33:34.216 从 USB 观察到构建 2，设备记录的实际 Bundle ID 和签名团队均与 A 相同。打开 B 即显示构建 2，媒体摘要、组织标记、书签摘要均与 A 相同，目录标记仍可读。两版截图的比较在重新写入或重新选择之前完成。

覆盖安装后，USB 读到同一应用新增的描述文件，签发于 11 月 26 日 21:33:25，有效期 604800 秒，到期为 12 月 3 日 21:33:25，较 A 延后 346 秒。以下同包重签另作验证。

### 同包主动重签与延期

**实测通过。** 发起人在 Sideloadly 重新载入同一份 B，使用同一免费 Apple 账号、实际 Bundle ID 和 USB 安装。Start 到 Done 用时 9 秒，由发起人计时。应用再次启动后仍显示构建 2，三个测试值与覆盖安装前后的截图相同，目录标记可读。

USB 观察到同一签名团队、同一应用的新描述文件，于 11 月 26 日 21:37:41 签发，有效期 604800 秒，到期为 **2026-12-03 21:37:41（北京时间）**，比覆盖安装时的描述文件延后 **256 秒**。最早在 21:37:46.566 读到新文件，同时核对设备仍安装构建 2。

### 长期补测与 G1 交接

| 用例 | 状态 | 保留的补测条件 |
| --- | --- | --- |
| Sideloadly 守护进程临期自动刷新 | 尚未验证 | 下一有效期临近时保持本机守护进程和 USB 设备可用。比对描述文件到期时间，并重开应用核对三个测试值。 |
| 自然到期后的恢复 | 尚未验证 | 在另一个周期让测试包自然到期，观察启动表现。保留原应用，用同一身份重签 B，检查新描述文件、启动和三项数据。 |
| 跨工具、跨签名身份及群友安装 | 尚未验证 | 已实测通过 GitHub Actions 下载公开未签名制品，并在一台设备完成个人签装。另一账号、设备或工具作为独立验证。 |

公开归档使用云构建记录与脱敏实测数据。原始截图、崩溃报告、设备与签名标识、描述文件及已签名 IPA 均未提交。三个已校验未签名 IPA、构建元数据及 A、B 的匹配符号保存在本机 `%LOCALAPPDATA%\Fidelune\P1-T1`。后续签装可使用桌面的 B。已清理本轮构建缓存、重复下载和用于本机诊断的临时敏感副本。

P1-T1 的云构建、免费签装、真机运行、覆盖安装、主动延期和诊断证据已获得，可交给 G1 汇总。

---

## P1-T3 · 应用媒体目录、四维身份增量索引与 CUE 无损拆分/合并（自动化闭环阶段）

工程与自动化验证于 2026-12-03～2026-12-04 在分支 `feat/p1-t3` 完成。依据 [P1-T3 验证方案](P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md)，验证工程见 [spikes/p1-t3/](../../spikes/p1-t3/)，完整自动化取证与真机待测清单见 [docs/verification/p1-t3/AUTOMATED_VERIFICATION_REPORT.md](p1-t3/AUTOMATED_VERIFICATION_REPORT.md)。

### 云端自动化验证与未签名 IPA 交付

**自动化验证实测通过。** 提交 `a368bf749f8f6f1fbda53a86a0fcf9eeb42eb44f`（含 `9692955` FT-09 逐文件 SHA-256 升级校验修复）在 GitHub Actions [`47347707552`](https://github.com/SCUTLZH684/Fidelune/actions/runs/47347707552)（`macos-15-intel`，macOS 15.7.9 `24G830`，Xcode 26.3 `17C529`，iPhoneOS SDK 26.2，Flutter 3.44.0，Dart 3.12.0）全链路通过：

- **Python 素材生成单测**：通过确定性、SHA-256 清单、同字节覆写样本与 500 个 4 KB 微型 WAV 校验，并生成含 `ffmpeg` 多格式素材的 `fixtures-p1t3.zip`。
- **Flutter 静态检查与 Widget 测试**：`flutter pub get --enforce-lockfile`（锁文件 SHA-256 `dd2633a64a69c47d57d6fb26584b103be0ca955334f5c09328d73ef44d94bef9`）、`flutter analyze` 0 告警、`test/p1_t3_ui_test.dart` 通过（验证极简无术语向导流程、删除原文件二次确认拦截与报告导出）。
- **无损 FLAC 编解码选型落地（解决 `R-03`）**：固定校验 Xiph 官方 `libFLAC 1.5.0`（BSD-3-Clause，tarball SHA-256 `f2c1c76592a82ffff8413ba3c4a1299b6c7ab06c734dee03fd88630485c2b920`），交叉编译为 `ios-arm64` + `ios-arm64_x86_64-simulator` 静态 `Flac.xcframework`，与纯 Swift 流式 WAV 及 Apple CoreAudio `ExtAudioFile` ALAC 共同支撑 CUE 无损拆分与重新合并。
- **iOS Simulator `RunnerTests`（15/15 通过，0 失败，207.450 秒）**：
  - `FT-01`：`Documents/Music/` 排除 iCloud 备份生效、`Documents/` 零内部数据库泄漏、坏/空文件安全跳过、原音频扫描前后 SHA-256 0 字节改写、非音乐目录零音频拷贝残留。
  - `FT-02`：两个同名「马勒第三交响曲」目录严格维持 2 个独立 `album_id`；多维分类按专辑展示且仅显示匹配曲目；精确 `Int64` 字节存储；2 轮无变化重扫 5 项计数器满足 `file_content_opens = 0`、`metadata_parse_count = 0`、`artwork_decode_count = 0`、`RedundantParseRate = 0%`（含 `corrupt_unreadable` 墓碑防重复打开坏文件）；曲目 C 重打标签 `metadata_parse_count = 1` 且保留 `track_id`；曲目 D 严格同字节覆写触发 `replaced_conflict` 防误关联保护。
  - `FT-03`：四类文件操作严格隔离（物理移动零重解析保逻辑组织；逻辑移动零物理触碰；从曲库移除保留原文件、重扫不回流且支持显式重加；删除原文件未确认拦截、确认后物理删除）。
  - `FT-04`：歌单与收藏以 `Music/` 相对路径独立导出（零容器绝对路径），同结构恢复 100% 准确且保顺序；外部改路径破坏条目如实报错跳过、0 误关联。
  - `FT-05`：CUE 多编码（含 GB18030/GBK）、`INDEX 00` 与非 CDDA 舍入标记通过；未拆分整轨单曲操作被 `CUE_SPLIT_REQUIRED` 拦截；空间不足与校验失败注入均安全回滚保原件且 `tmp = 0 B`；**WAV、FLAC（`libFLAC 1.5.0`）、ALAC 三种格式拆分与重新合并均实测 `frameDelta = 0`、PCM SHA-256 100% 逐样本一致、旧文件互斥删除、`tmp = 0 B`、歌单与收藏 `track_id` 100% 保留**。
  - `FT-07`：500 微型 WAV 扫描 30%（150 首）中断后 0 误标缺失、续扫前 150 首 0 重解析、500 首无变化重扫 `opens = 0`、`Stage A = 357 ms`；前台快照 Diff 增删改名检出率 100%。
  - `FT-08`：3 首同 2000×2000 大封面 FLAC（`5,049,110 B`）仅解码 1 次、缓存缩略图仅 1 份 `146,531 B`（节省 97.10%）；5 轮连续重扫 0 重复解析且 `S_extra` 增长 ≤ 64 KB；一键清缓存后 `Caches = 0 B`、音频与索引 100% 完好且缩略图可按需重建。
  - `FT-09`（6 项自动化校验全部通过）：升级前持久化 `Documents/Music/` 内全部受支持音频与 `.cue` 的 `relative_path -> SHA-256` 映射（v2 基线）以及数据库摘要与有效曲目数；覆盖升级后逐项比对，实测准确覆盖「完全一致通过」「文件数与大小不变但内容被篡改（`content_changed`）」「同时增/删/改名/改内容（`files_added`/`files_removed`/`path_changed`/`content_changed`）」「数据库摘要未变但文件增删」「空曲库与有曲库跨重启持久化及纯数据库变化（`database_changed`）」「旧版无哈希快照拒绝假通过（`legacy_baseline_missing_hashes`）」。
  - **引导编排端到端（`testGuidedCoordinator`）**：验证一键全自动核心套件、删除二次确认取消→确认流、中文样本文档外改同步与跨重启报告持久化导出全部通过。

> **重要提醒**：必须使用下方新版 `Build 1` 重新开始真机验收；旧版 `Build 1` 保存的升级前快照不包含逐文件 SHA-256 基线，不能用于新版 `FT-09` 验收。

| 构建 | 版本 / 构建号 | IPA 字节数 | IPA SHA-256 | Runner UUID |
| --- | --- | ---: | --- | --- |
| Build 1 | `0.1.0 (1)` | `6746837` | `57eb67ed4092788cd33c4a2d315e0b5a08b3df3eba1a2061523ec4d25e621b30` | `F1CFF3AC-686D-3988-A8BB-F396D239A715` |
| Build 2 | `0.1.0 (2)` | `6746837` | `10fe4c361df98a5da579878ffd6784e760a58fdc5cf8493cb162d1d01c4c13d3` | `9AB3C1FC-F4E6-3188-A7E2-2F0F646F3A67` |

### iPhone 17 真机待测项（`[待真机验证]`，尚未完成）

以下平台系统行为无法在模拟器替代，已保留在 `Fidelune P1-T3` 引导式验收面板与 [spikes/p1-t3/README.md](../../spikes/p1-t3/README.md) 中，待发起人在 iPhone 17（iOS `27.2.1`）使用桌面交付的未签名 Build 1 / Build 2 签装实测并回收脱敏报告后补齐 `G1` 最终结论：

- `FT-01` 真机「文件」App 目录暴露、双向导入与完整导出体验；
- `FT-02` / `FT-03` 真机 APFS `fileResourceIdentifier` / `documentIdentifier` / `generationIdentifier` 在「文件」App 移动、改名与覆写后的实测稳定性（`R-02`）；
- `FT-05` 真机大整轨文件流式拆分/合并耗时与切后台中断恢复表现（`R-05`）；
- `FT-06` 真机开启锁屏密码后锁屏 >15 秒跨曲新开外部拷入音频与查询 SQLite 的实际 `FileProtectionType` 行为（`R-06`）；
- `FT-07` 真机 `NSFilePresenter` 与 `DispatchSource` 后台事件漏报/延迟对比（`R-07`）及音频播放并发扫描回归；
- `FT-08` 真机「设置 → iPhone 储存空间」实测数值对照；
- `FT-09` Sideloadly 同身份覆盖安装（Build 1 → Build 2）实测与免费侧载是否展示系统「卸载 App（Offload）」入口（`R-01`）；
- `FT-10` 同签名团队临时独立 Bundle ID（`fideluneP1t3Iso`）容器隔离与 Delete App 销毁容器 / 外部导出存活验证（`R-08`，全程保留 Build 20）。

本报告截至 P1-T3 自动化验证与未签名 IPA 交付完成（P1-T3 真机测试待执行）。

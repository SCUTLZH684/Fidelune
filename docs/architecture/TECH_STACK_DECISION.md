# Fidelune V1.0 技术栈决策（G1）

**待发起人批准。G1 尚未通过。** 本文于 2026-12-05 汇总 P1-T1、P1-T2、P1-T3 和 P1-T5。发起人在此前讨论中确认继续使用 Flutter + Dart，采纳裁剪版 libmpv 主线并暂缓 BASS Build 8 复测，同意 iOS 首版以经真机验证的 DSD 转 PCM 为目标、将原生 DSD/DoP 留到首版后。正式技术基线、首版格式承诺和 G1 风险接受仍待签收。

## 1. 推荐技术基线

| 决策领域 | 推荐与职责 | 验证或批准状态 |
| --- | --- | --- |
| 开发语言 | Dart 承担产品逻辑、曲库组织与文本解析。iOS 用 Swift 管理系统生命周期、文件和音频会话，C/C++ 承载实时音频保护与只读原生库。 | Flutter/Dart + Swift 在 PoC 已跑通。Flutter `3.44.0`（Dart `3.12.0`）和 Xcode `26.3` 为验证基线，正式 SDK 锁定和最低 iOS 版本待 P3-T1 核验。 |
| UI 框架与桥接 | Flutter 负责共享 UI 和状态。推荐 Pigeon 类型化桥接传递命令、状态和诊断。实时 PCM 留在原生回调中。 | Flutter 真机运行已验证。Pigeon 契约与正式工程的启动和列表性能待验证。 |
| 音频解码和输出 | 自编译音频裁剪版 LGPL `libmpv` + `FFmpeg`，Swift 宿主管理 `AVAudioSession`、AudioUnit、路由、中断和系统播控，保留 C 渲染保护门及可替换的 `AudioPlaybackBackend`。兼容规格走原生预取队列，非兼容规格静音重配。USB 协商失配时保护暂停。 | 实测基线为 mpv `v0.36.0` + FFmpeg `n6.1.4`。`v0.42.0+` 与匹配的 LGPL FFmpeg 是迁移目标，具体版本和补丁须验证后锁定。原版 `media_kit` 路线已归档；BASS 为有条件备选，Build 8 只有 CI/模拟器证据。 [P1-T2 交付与构建记录](https://github.com/SCUTLZH684/Fidelune/blob/4aef139f8e3f4626ee19ec4a0896f83f1cafbee6/docs/verification/P1_T2_LIBMPV_DELIVERY_REPORT.md) · [BASS Build 8](https://github.com/SCUTLZH684/Fidelune/blob/f3b605da84228ac929fd01f12a592b5c89adbb96/docs/verification/P1_T2_BASS_BUILD8_FIX_REPORT.md) |
| 元数据、封面和辅助文本 | 复用 FFmpeg 探测源音频技术规格。推荐 `TagLib 2.3.2` 通过薄 C ABI 只读获取标签、嵌入封面与歌词。用 `uchardet 0.0.8` 探测编码，`charset 2.0.1` 解码其覆盖的编码。iOS 复用 ImageIO 缩略图。LRC、纯文本歌词、CUE 及抓轨 LOG 使用 Dart。审计 `dart_cue 0.1.1` 或等价解析，LOG 优先 EAC/XLD，解析失败保留原文。 | ImageIO 缓存和原生 CUE PoC 已有证据。TagLib/uchardet 集成、真实标签与文本语料、Dart CUE 边界对齐均待实测。TagLib 和 uchardet 拟选 MPL-1.1，`charset` 与候选 `dart_cue` 的 Apache-2.0 许可需以锁定版本随包核验。 [P1-T5 解析调研](https://github.com/SCUTLZH684/Fidelune/blob/b37767319b0e1ad7c57e0620eeaa2f7075e71bd9/docs/research/P1_T5_METADATA_LYRICS_PARSING_SELECTION.md) · [TagLib 发布记录](https://taglib.org/) |
| 本地持久化 | 推荐 SQLite + Drift。使用外键、WAL 和受控批事务保存文件、内容、专辑与曲目身份及组织关系，封面缓存和搜索索引可重建。按需验证 FTS5/Trigram 与短关键词回退。 | P1-T3 真机 PoC 用 Swift 直接调用系统 SQLite。Drift 版本、打包后 FTS5 可用性、迁移和并发事务仍待验证。P2-T4 冻结数据模型、原生扫描与 Dart 持久化的写入边界。 [SQLite 与索引调研](../research/TECH_STACK_COMPARISON.md#6-数据库检索和数据生命周期) |
| 支持格式 | 依下表分别确认播放、标签与 CUE 编辑范围。以实际探测的容器和编码判定可用能力。 | 首版清单待发起人批准，各项由后续正式版本验收。 |

V1.0 优先 iPhone。Android 和 Windows 可复用 Flutter、Dart、数据契约与解码内核，分别用 Kotlin 和 C++ 宿主验证本地输出。Android USB 能力与 Windows WASAPI 独占/DoP 属首版后专项。mpv 手册的 DSD 透传条件指向 WASAPI。 [P1-T5 音频调研](https://github.com/SCUTLZH684/Fidelune/blob/20a7370d10413258156dd438c7160b8e851e27a3/docs/research/P1_T5_AUDIO_PLAYBACK_ENGINE_SELECTION.md) · [mpv 输出手册](https://mpv.io/manual/stable/#options-audio-spdif)

### V1.0 格式建议

| 能力 | 格式与证据边界 |
| --- | --- |
| PCM 播放 | **FLAC、WAV、ALAC（M4A）、WavPack（WV）、MP3、AAC、Opus**列入首版目标，已有 PoC 解码或播放样本。**AIFF、APE**列为待样本确认的候选，正式支持前补齐容器、标签、播放和坏文件回归。采样率、位深与声道以具体路由和硬件能力为限。 |
| DSD 格式识别与播放 | **DSF、DFF/DSDIFF**列入识别和验证范围。运行期仅放行通过验证的 DSD → PCM 组合并展示转换。Build 20 的 DSF DSD128 已确认 `176.4 kHz` PCM 渲染。DSD64 仍被保护拦截，DFF 播放及其他规格待代表性真机样本验证。预封装 DoP 继续拦截，原生 DSD/DoP 透传留待首版后。 |
| 标签、封面、歌词 | 首轮覆盖上述音频格式的真实标签、畸形或缺失字段与内嵌封面/歌词。TagLib 上游支持属于选型依据。外部歌词预期为 `.lrc` / `.txt`，关联与冲突顺序留 G2。保留原始字段和原文件内容。 |
| CUE 与抓轨 LOG | `.cue` 支持范围以正式只读解析与边界回归为准。实际拆分/合并独立于解析层，复用 Swift WAV、`libFLAC 1.5.0`（BSD-3-Clause）与 Core Audio `ExtAudioFile` ALAC 原型。WAV/FLAC 有小样本真机逐样值证据，ALAC 有 Simulator 证据。`.log` 仅作为只读附属信息，格式兼容性待实样本验证。 |

如裁剪版 libmpv 回归后仍无法满足核心音频需求，可复评 SFBAudioEngine 的 iOS 输出及其解码依赖。若将来把 iOS DoP 升为硬性要求，可复评 BASS。启用任何备选前，须取得相同真机用例及分发许可依据。 [P1-T5 音频方案对比](https://github.com/SCUTLZH684/Fidelune/blob/20a7370d10413258156dd438c7160b8e851e27a3/docs/research/P1_T5_AUDIO_PLAYBACK_ENGINE_SELECTION.md)

## 2. G1 证据与可用边界

| 任务 | 当前证据 |
| --- | --- |
| P1-T1 | Windows → GitHub Actions macOS/Xcode → 未签名 IPA → Sideloadly 同身份 USB 签装 → iPhone 17 → `pymobiledevice3` 日志、崩溃回收与 dSYM 函数定位已真机通过。覆盖安装和主动同包重签保留样本数据。实测描述文件有效期 7 天。自动刷新、自然到期恢复、群友跨账号安装及 TestFlight/App Store 分发未验证。Codemagic 已有配置，当前证据尚未验证出同版本可交付 IPA。 [P1-T1 取证](../verification/PHASE1_POC_REPORT.md#p1-t1--无-mac-的-ios-构建签装与诊断) |
| P1-T2 | Build 20 导出自动 `11/11`、人工 `7/7`。离线 24 位 PCM 与 44.1/96 kHz 接缝样值对照通过。正常 USB 阶梯八档 `44.1/48/88.2/96/176.4/192/352.8/384 kHz` 有会话及 DAC 面板证据。锁屏/后台播控、热插拔后手动继续有样本。计时器正向自动续播、坏文件及 100 ms 短曲后的末曲自动起播各观察到一次。早段 USB 只锁 48 kHz，讯飞输入法与该异常的因果关系未确认。完整 T6 仍待验。物理端到端样值、位深、接缝帧数及过渡瞬态待独立采集。 [Build 20 复核](../verification/P1_T2_LIBMPV_BUILD20_ACCEPTANCE_ANALYSIS.md) |
| P1-T3 | `FT-01`～`FT-09` 在已执行的真机样本范围内取得通过证据，涵盖 500 微型文件中断续扫、无变化零打开、外部拷入 WAV 锁屏重新开文件、外部新增和 Build 1→2 覆盖后 `519/519` SHA-256 一致。`FT-10` 原始导出保留 `FAIL`，三应用共存项因 Build 20 预先卸载而为 `unsure`。修订结论 `PASS (Scoped)`，覆盖 Build 2 + Supplement 双包隔离与删除重装恢复（音频 `3/3` 哈希匹配，收藏 `2/2`、歌单 `1/1`、歌单条目 `3/3`）。Build 2 完好性为测试者事后确认，三应用共存为 `NOT TESTED / N/A`。P1-T3 有条件具备 G1 评审条件。 [Build 1→2](../verification/p1-t3/build-1-to-2-device-acceptance/p1-t3-acceptance-report.md) · [FT-10 澄清](../verification/p1-t3/real-device-supplement/ft10-isolation-clarification.md) · [补测独立复核](../verification/p1-t3/real-device-supplement/acceptance-analysis.md) |
| P1-T5 | 两份专项调研已归档。所列目标版本、上游平台能力与集成建议供本 ADR 审批，验证状态以项目原始报告与复核为准。P1-T4 依据首版范围继续跳过。 |

文件路径只有 `Documents/Music/` 一个媒体根，默认排除整机 iCloud 备份，系统「文件」App 用于进出。启动、回前台和进入相关视图按需做增量快照，可手动刷新。前台监听作为提示。媒体和组织成果分别导出，使用根目录相对路径并在重绑歧义时保留待处理状态。扫描、逻辑整理和从曲库移除保留源文件，显式物理删除需要独立入口与二次确认，CUE 转换须在逐样本校验、成功重绑后替换旧文件。 [P1-T3 验证方案](../verification/P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md)

## 3. 遗留验证与阶段依赖

| 归属 | 尚待验证或落地 |
| --- | --- |
| G1 | 发起人确认推荐技术基线、首版格式与发布前置边界。明确接受 P1-T3 双包隔离作为 G1 证据，或要求补测三包。Offload 免费侧载仅观察到 `delete_only`，保留风险。G1 签收后进入阶段 2。 |
| 阶段 2 / G2 | `P2-T1` 定歌词关联和编码覆盖、播放器输出字段和未知状态、删除与备份恢复规则。`P2-T4` 冻结 SQLite/Drift 数据契约、四维身份、迁移、备份冲突和跨平台桥接。完成交互、视觉与数据建模后由发起人签收 G2。 |
| 阶段 3 准入与 Alpha | 正式工程以 G2 通过为前提。按音频调研在进入阶段 3 前完成 mpv 升级和补丁回归，并复验 DSD64/128 实时 PCM。若仍无法安全放行，保持保护并由发起人确认对应的首版格式限制。Alpha 补测 48 kHz 锁定与语音输入退出、实际来电、闹钟和暂停态不误续播，重复短曲队列，核对 DX5 II 固件与过渡瞬态。`P3-T1/T2` 验证原生库交叉编译、真机装载及 SQLite/Drift 迁移，覆盖损坏标签与大封面。 |
| 阶段 3/4 曲库与辅助文本 | 用真实样本验证四字节 GB18030（`charset 2.0.1` 的公开说明列出 GBK）、短标签误判及人工覆盖。CUE 以可靠容器样本计数或解码得到实际 PCM 帧数，核对编码延迟和末尾填充，`时长 × 采样率` 只作估算。补测多 FILE、复杂索引和数百 MB 整轨转码切后台（`R-05`）。FT-07 根目录监听有计数，深层与后台行为无保证（`R-07`），报告原始 `errors_count`、逐文件哈希明文和 Build 2 事后快照等留白见独立分析。 [charset 2.0.1](https://pub.dev/packages/charset/versions/2.0.1) |
| 阶段 5 / G4 与分发 | 补齐蓝牙与路由互切、4 小时混合规格长播、真机响应延迟、万首及更大真实曲库、备份恢复及失败回滚。使用支持 Offload 的分发形态后补测该生命周期。音频链路展示应分开音源、应用输出、系统会话、DAC 实测和值不可读的字段。正式分发方式由发起人选择，提交发布前审查锁定依赖、许可证通知、对应源码、重新链接或替换能力、Apple 分发条款与编解码器权利。 [验收基准](../standards/QUALITY_BENCHMARKS.md) |

## 4. 提请发起人确认

1. 是否批准本 ADR 的完整技术基线，尤其是 SQLite + Drift、解析组合及首版格式分级，并据此签收 G1。
2. 是否接受 P1-T3 的 `PASS (Scoped)`，将三应用共存记为未测试。若三包是准入条件，补测后再签收。
3. 是否接受暂保留 DSD64 拦截保护，按上述阶段验证 DSD → PCM。若 DSD64 或其他组合最终无法安全通过，确认该组合暂不支持。已记录暂缓 BASS Build 8 与首版外 DoP 的方向。
4. 是否继续以 Sideloadly 作为个人验证基线，并将群友分发与付费签名/TestFlight 路线留到发布准备时确认。

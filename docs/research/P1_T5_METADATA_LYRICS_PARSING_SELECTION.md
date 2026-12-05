# Fidelune P1-T5：元数据、封面、歌词与 CUE/LOG 解析方案选型调研报告

> **任务编号**：阶段 1 · `P1-T5`（门禁 `G1` 正式元数据与辅助文件解析选型输入）  
> **调研日期**：2026-12-05  
> **目标仓库**：`SCUTLZH684/Fidelune`  
> **项目基线**：Flutter + Dart 客户端（`Flutter 3.44.0` / `Dart 3.12.0`）；iOS（iPhone）第一优先，未来扩展 Android 与 Windows（macOS 不在范围）；音频播放已独立定案为**自编译音频裁剪版 LGPL `libmpv`（规划 `v0.42.0+`）+ LGPL `FFmpeg`**；V1.0 唯一媒体根目录 `Documents/Music/`，坚持**原始文件及标签只读不改不删**、**专辑独立身份不自动合并**、**四维身份管理**与**既有 CUE 拆分/合并状态机**。  
> **工作边界**：纯技术调研与选型决策，不开展正式开发、不修改生产代码/依赖/构建配置、不覆盖既定音频选型成果，严格区分**已实测**、**官方支持**、**理论可行**与**存在限制**。

---

## 执行摘要（一页决策结论）

**如果现在由我负责 Fidelune，在元数据、专辑封面、本地歌词与 CUE/LOG 解析这一整条链路上，我最终选择并拍板采用的最小化成熟组件组合是：**

| 职责域 | 最终选定组件与锁定版本 | 许可协议 | 接入方式与平台范围 | 核心职责边界 |
| --- | --- | --- | --- | --- |
| **1. 音频技术规格权威探测**（复用已有，0 新增依赖） | **已内置 LGPL `FFmpeg`（`libavformat` / `libavcodec`）**，沿用并扩展 P1-T2 已验证的 `fidelune_probe.c`（位于 `Mpv.framework`） | **LGPLv2.1+**（已随音频内核满足） | 已静态合入 `Mpv.framework`（iOS）/ `libmpv`（Android/Win） | **单一权威来源**：读取精确采样率、有效位深（`bits_per_raw_sample`）、声道布局、总 PCM 帧数、DSD 标志、编码格式与精确时长，确保与播放引擎及 Signal Path 100% 一致；同时兼作极端冷门容器的内嵌封面兜底。 |
| **2. 全格式标签、内嵌封面与内嵌歌词解析**（核心主选） | **自编译 `TagLib 2.3.2`（C++17，仅启用只读逻辑）+ 自有薄 C ABI 适配层（`FideluneMetadata`）** | **MPL-1.1**（双许可 `MPL-1.1 / LGPL-2.1`，**选择 MPL-1.1**，免额外 LGPL 动态链接约束） | CMake 交叉编译为统一原生静态/动态库（iOS `XCFramework` / Android `.so` / Windows `.dll`），通过薄原生层或 `dart:ffi` 调用 | 覆盖 **9/9 目标格式**（含 **DSF 与 DFF/DSDIFF**），调用时传 `readAudioProperties = false` 避免与 FFmpeg 重复探测；提供完整多值标签、`PropertyMap` + 格式原生原始字段保留、`complexProperties("PICTURE")` 原生侧算 `artwork_sha256` 零拷贝去重、ID3v2 `USLT`/`SYLT` 歌词提取及自定义编码钩子。 |
| **3. 字符编码检测与历史乱码恢复**（跨四域共享） | **`uchardet 0.0.8`**（C++，合入 `FideluneMetadata`）+ **`charset 2.0.1`**（纯 Dart 解码表） | **`uchardet`：MPL-1.1**；**`charset`：Apache-2.0** | `uchardet` 静态编译进 `FideluneMetadata`，同时服务 C++ TagLib `StringHandler` 与 Dart 侧；`charset` 纯 Dart 跨三端一致 | 统一解决老旧 ID3v1/ID3v2.3/WAV INFO 标签及外部 `.lrc`/`.txt`/`.cue`/`.log` 文件的 **UTF-8 / UTF-16 BOM / 日文 Shift-JIS & EUC-JP / 中文 GB18030 & GBK & Big5 / CP1251** 乱码恢复；支持用户手动编码覆盖兜底。 |
| **4. 封面缩放与缩略图缓存**（复用平台原生，0 第三方图片库） | **iOS `ImageIO`（`CGImageSourceCreateThumbnailAtIndex`）**（未来 Android `ImageDecoder` / Windows WIC） | 系统原生 API（€0） | 原生宿主层执行（P1-T3 `FT-08` 已验证） | 魔数嗅探 + 分辨率防炸弹预检 + 按 `artwork_sha256` 落盘 `Library/Caches/Fidelune/artwork/` 单份缩略图；外部封面按同目录受控白名单匹配，严禁跨专辑目录借用。 |
| **5. 本地歌词解析（LRC / 逐字 / 纯文本）** | **纯 Dart 统一 `LyricDocument` 解析器**（支持复用/借鉴 **`flutter_lyric 4.1.0`** MIT 语法解析逻辑，并将解析层与 UI 渲染层解耦；UI 渲染可在阶段 4 评估复用 `flutter_lyric 4.1.0`） | **MIT** | 纯 Dart（iOS / Android / Windows 100% 共享） | 统一承接 TagLib 提取的 `SYLT` 二进制时间轴、内嵌 `USLT`/Vorbis `LYRICS`/MP4 `©lyr`（含内嵌 LRC 二次识别）、外部 `.lrc`（毫秒精度、多时间戳展开、`[offset:]`、双语翻译）、Enhanced LRC `<mm:ss.xx>` 逐字时间轴与 `.txt` 纯文本；关联关系绑定 `track_id`，优先内嵌歌词。 |
| **6. CUE 与抓轨 LOG 解析**（纯结构与边界提取） | **CUE**：审计/内化 **`dart_cue 0.1.1`**（Apache-2.0）或等价纯 Dart CDRWIN 解析模块（~350 行）+ `uchardet`/`charset` + `FFmpeg` 帧数钳位<br>**LOG**：参考 **`cambia-core`**（MIT）与 **`hbcl`** 规则实现的轻量纯 Dart 只读提取器（降级为原文可读） | **Apache-2.0 / MIT** | 纯 Dart（零 C 内存风险、零 GPL 污染、三端 100% 共享） | **CUE** 仅产出只读结构 AST 与精确 `(start_frame, end_frame)` 边界，**绝不越权干预 Fidelune 四维身份与 CUE 拆分/合并状态机**；**LOG** 面向 EAC/XLD/Whipper/CUERipper 识别抓轨器、准确度摘要与音轨表供信息展示，不做私站加密签名判分，识别失败优雅降级为原文查看。 |

### 一句话核心选型理由

1. **全格式无死角（唯一 9/9 覆盖 + `SYLT` + 编码钩子）**：在所有轻量级成熟标签库中，**`TagLib 2.3.2`** 是唯一同时原生覆盖 **FLAC、WAV（INFO+ID3v2）、ALAC/MP4、AIFF、MP3、APE、DSF、DFF/DSDIFF、Opus** 全部 9 类格式、内置 ID3v2 **`SYLT`** 同步歌词帧解析、并开放 **`ID3v1::StringHandler` / `ID3v2::Latin1StringHandler`** 乱码拦截钩子的工业级库（相较之下，Rust `Lofty 0.25.5` 对 DFF/DSDIFF 仍在 `#674` 跟踪中且缺少专用 `SYLT` 帧支持）。
2. **与现有 `libmpv + FFmpeg` 零冲突、零重复建设**：通过将 `TagLib` 设为 `readAudioProperties = false`（仅做标签/封面/歌词）并复用 `Mpv.framework` 中已实证的 `fidelune_probe.c`（`FFmpeg libavformat` 做音频技术规格权威探测），既彻底规避了 `FFmpeg AVDictionary` 丢失多值标签/无 `SYLT`/无编码钩子的短板，又避免了重复编译或重复扫描音频流。
3. **零 Rust 工具链税、零 GPL 传染、€0 授权费**：Fidelune 现有的 GitHub Actions `macos-15` 无 Mac 云构建已是纯 C/C++/Swift/Dart 体系。引入 `TagLib 2.3.2`（选 **MPL-1.1**）+ `uchardet 0.0.8`（选 **MPL-1.1**）只需复用现有 Clang/CMake 工具链（增量包体约 1～1.5 MB），彻底避开了 `libcue` 的 **GPLv2+** 协议传染与 CVE-2023-43641 内存漏洞、避开了 `MediaInfoLib` 的庞大体积、也避开了 `Lofty`/`cambia-core` 迫使个人开发者在三端额外维护 Rust 交叉编译链与 `flutter_rust_bridge` 的工程税。
4. **拒绝黑盒社区插件，直接掌控万首扫描性能与安全红线**：放弃 `flutter_taglib` / `audiotags` / `metadata_god` 等单维护者封装插件，在自有薄 C ABI 中实现 **只读锁定**、**原生侧计算 `artwork_sha256` 跳过重复图片跨 FFI 拷贝**、以及 **原始标签全量透传**，完美契合 P1-T3 的四维身份增量扫描架构与“绝不自动合并同名专辑”红线。

---

## 1. 调研背景、既定约束与证据分级标准

### 1.1 必须严格遵守的 Fidelune 既有设计边界

根据仓库归档文档 [PRODUCT_DESIGN.md](../../PRODUCT_DESIGN.md)、[V1_SCOPE_MATRIX.md](../specs/V1_SCOPE_MATRIX.md)、[QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md)、`feat/p1-t3` 分支 [P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t3/docs/verification/P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md) 与 `docs/p1-t5-audio-selection` 分支 [P1_T5_AUDIO_PLAYBACK_ENGINE_SELECTION.md](https://github.com/SCUTLZH684/Fidelune/blob/docs/p1-t5-audio-selection/docs/research/P1_T5_AUDIO_PLAYBACK_ENGINE_SELECTION.md)，本次选型严格锁定以下 7 条前提：

1. **原文件绝对只读红线**：曲库扫描、标签解析、歌词关联与专辑纠错**绝不改写音频文件标签，也绝不删除用户原始音频**。即便选用的底层库（如 TagLib）本身包含写入 API，Fidelune 适配层也**只封装只读打开（`readOnly = true`）接口**。
2. **四维身份与保守不自动合并**：物理文件（`File Identity`）、内容（`Content Identity`）、专辑（`Album Identity`）与曲目（`Track Identity`）相互独立。**解析器只负责如实返回原始标签与技术属性，绝不授权第三方解析库决定专辑归属或合并同名专辑**（即使两个文件夹都叫「马勒第三交响曲」也必须保持 2 个独立 `album_id`）。
3. **两阶段增量扫描协同**：P1-T3 已验证并锁定「Stage A 文件系统元数据快照 Diff（未变化文件 0 open / 0 parse）→ Stage B 受限并发只读解析（并发 ≤ 2）」。解析层必须支持**按需读取、快速跳过音频流属性、按 `artwork_sha256` 去重封面**，以满足 [QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md#4-曲库处理数据和检索) 中「10,000 首首次扫描建议 ≤ 60 秒、扫描期间绝不造成播放卡顿」的目标。
4. **CUE 既定机制不可越权**：P1-T3 已确立 CUE「`1 file_id → N track_id`、整轨与分轨状态严格互斥、拆分/合并前后 PCM 逐帧 SHA-256 精确一致」的完整设计。本次选型的 CUE 解析模块**只负责可靠解析语法结构、文本元数据与精确时间边界**，不重新设计拆分/合并逻辑。
5. **歌词范围边界**：V1.0 要求优先读取并推荐音频内嵌歌词，缺失内嵌歌词时支持导入或关联本地外部歌词；**不扩展在线歌词搜索、刮削或下载服务**。
6. **音频播放已定案并复用**：音频引擎已推荐自编译裁剪版 LGPL `libmpv`（目标 `v0.42.0+`）+ LGPL `FFmpeg`，且 `build_mpv_ios.sh` 与 `fidelune_probe.c` 已在 `Mpv.framework` 中打通 `libavformat` / `libavcodec` 静态链接。元数据选型必须充分利用既有 FFmpeg 能力，**严禁重复引入冗余的编解码或媒体分析巨无霸**。
7. **平台与预算现实**：客户端锁定 Flutter + Dart；iOS（iPhone）第一优先，后续扩展 Android 与 Windows（macOS 不在范围）；个人开发者无 Mac（依赖 GitHub Actions `macos-15` 云构建 + 免费/未来常规签名），预算高度敏感且需兼顾开源/分发许可合规。

### 1.2 证据分级标准（贯穿全文）

为杜绝将“官方宣称”或“纸面可行”混同为“已验证实现”，本文沿用 `P1-T5` 统一四级证据标注：

| 证据标签 | 含义与判定门槛 |
| --- | --- |
| **`[官方明确支持]`** | 来源于项目官方文档、正式 Release Notes、源码头文件/API 或官方许可证原文，可溯源核查。 |
| **`[项目实测通过]`** | 已在 Fidelune 的 CI 自动化测试或 iPhone 17 真机验收（如 P1-T2 `fidelune_probe.c`、P1-T3 `ImageIO` 缩略图去重与增量扫描）中取得实测日志与报告。 |
| **`[理论可行/未实测]`** | 依据源码接口与平台机制可确认技术路径通畅，但尚未在 Fidelune 目标硬件（iPhone 17 / Windows / Android）上对真实杂乱曲库完成实测。 |
| **`[存在限制/无法保证]`** | 受限于协议条款（如 GPLv2）、库架构边界（如扁平字典/缺格式）、安全/线程缺陷或现实文件碎片化（如多语言 EAC LOG）而无法承诺无条件覆盖。 |

---

## 2. 候选项目全景与技术架构

由于元数据、封面、歌词、编码检测、CUE 与 LOG 横跨二进制音频容器与多种历史文本协议，**业界不存在任何一个单一成熟库能同时高质量覆盖全部 6 项需求**。本次调研按子域梳理并评估了以下主要候选项目：

### 2.1 音频元数据与内嵌封面/歌词候选

| 候选方案 | 语言与核心架构 | 最新核查版本（截至 2026） | 典型接入路径 | 定位与特点 |
| --- | --- | --- | --- | --- |
| **TagLib**（`taglib/taglib`） | **C++17** 专用音频标签库；统一 `PropertyMap` + `complexProperties` + 格式原生类（`MPEG`/`FLAC`/`MP4`/`RIFF::WAV`/`AIFF`/`APE`/`DSF`/`DSDIFF`/`Ogg::Opus`） | **`v2.3.2`**（2026-09） | **自编译原生静态/动态库 + 薄 C ABI**（`FideluneMetadata`），或第三方 `flutter_taglib` | 20+ 年工业级标准（VLC、KDE、Strawberry、SFBAudioEngine 底层依赖）；唯一轻量且 9/9 全覆盖（含 DSF/DFF）与 `SYLT`、编码钩子俱全的库。 |
| **Lofty**（`Serial-ATA/lofty-rs`） | **Rust** 现代音频标签库；零不安全内存解析、`ParseOptions` 支持按需跳过封面/属性 | **`v0.25.5`**（2026） | `flutter_rust_bridge` 或自建 Rust C-ABI，或封装包 `audiotags` / `metadata_god` | 架构现代、内存安全、许可极宽松（MIT/Apache-2.0）；但 **DFF (DSDIFF) 仍在 Issue `#674` 跟踪**、缺专用 `SYLT` 解析，且需引入整套 Rust 交叉编译链。 |
| **FFmpeg (`libavformat`)** | **C** 工业级多媒体解复用/解码库（**Fidelune `Mpv.framework` 已内置**） | 基线 `n6.1.4`（规划随 `mpv 0.42+` 升级） | 复用既有 `fidelune_probe.c` 扩展 C 导出函数 | **音频技术规格（采样率/有效位深/帧数/声道/DSD）的唯一绝对权威**；但标签模型为扁平 `AVDictionary`，丢多值标签、缺 `SYLT`、无乱码钩子。 |
| **MediaInfoLib**（`MediaArea/MediaInfoLib`） | **C++** 通用音视频技术参数分析引擎 | **`v26.10`**（2026-10） | C/C++ FFI 动态库 | 强项在视频/广电封装深度诊断；包体庞大、封面二进制提取笨重、与已有 FFmpeg 职责高度重叠。 |
| **SFBAudioEngine**（`sbooth/SFBAudioEngine`） | **Swift / Obj-C++** Apple 音频框架，元数据模块 `SFBAudioFile` **底层仍封装 TagLib（`CXXTagLib`）** | `v0.15.x+` | SwiftPM（仅 Apple 平台） | 仅限 Apple 生态（Android/Windows 零复用），且默认打包额外 LGPL 编解码器；为标签而引入纯属舍近求远。 |
| **Flutter 社区封装包**<br>（`flutter_taglib` / `audiotags` / `metadata_god` / `audio_metadata_reader`） | `flutter_taglib`（TagLib + Native Assets）、`audiotags`/`metadata_god`（Rust Lofty + FRB）、`audio_metadata_reader`（纯 Dart） | `flutter_taglib 1.7.0`、`audio_metadata_reader 1.8.1`、`audiotags 1.4.5`、`metadata_god 1.1.0` | `pubspec.yaml` 直接依赖 | 接入快，但普遍存在单维护者/未认证发布者风险、屏蔽 C++ 编码钩子与 `SYLT` 细节、大库扫描需跨 FFI 拷多 MB 封面字节；`audio_metadata_reader` 不支持 DSF/DFF。 |

### 2.2 编码检测、歌词、CUE 与 LOG 候选

| 子域 | 候选项目 | 语言 / 版本 | 核心特性与关键局限 |
| --- | --- | --- | --- |
| **编码检测与转换** | **`uchardet`**（Freedesktop） | C++ / `0.0.8` | 轻量统计检测（MPL-1.1/LGPL/GPL），可直接嵌入 C++ TagLib `StringHandler` 与 Dart 共用；三端 CMake 编译无障碍。 |
| | **`chardetng` + `encoding_rs`**（Mozilla） | Rust | Firefox 现役检测与解码器（Apache-2.0/MIT），准确率略高于 `uchardet`；但需引入 Rust 工具链。 |
| | **`flutter_charset_detector`** | Dart 插件 | 底层 iOS 用 `uchardet`、Android 用 `juniversalchardet`，**官方不支持 Windows** 且双端行为不一致。 |
| | **`charset`** / **`charset_converter`** | Dart `2.0.1` / 插件 `2.5.0` | `charset` 纯 Dart（Apache-2.0）跨三端 100% 一致解码 Shift-JIS/EUC-JP/GBK/GB18030/Big5；`charset_converter`（BSD-3-Clause）调系统原生转码器但需平台通道。 |
| **歌词解析** | **`flutter_lyric`** | Dart / `4.1.0`（MIT） | 活跃维护，支持 iOS/Android/Windows；覆盖标准 LRC、逐字歌词（Enhanced/QRC/YRC）、翻译与 Apple Music 风格 Canvas 渲染；需注意将解析逻辑与 UI 组件解耦。 |
| | **纯 Dart 统一 `LyricDocument` 解析器** | Dart | 约 300 行可完整覆盖标准 LRC、Enhanced LRC `<mm:ss.xx>`、双语同行、`[offset:]`、纯文本及 TagLib `SYLT` 注入，零外部耦合、毫秒精度、三端一致。 |
| **CUE 解析** | **`libcue`**（`lipnitsk/libcue`） | C / `v2.3.0` | **核心为 GPLv2+**（严重许可冲突！）、曾爆 CVE-2023-43641 OOB 远程代码执行漏洞、Bison/Flex 默认全局状态非线程安全、无编码恢复。 |
| | **`mpv` 内置 `demux_cue.c`** | C（`libmpv` 内部） | 仅作播放伪解复用器，未通过 `client.h` 暴露完整 `INDEX 00`/`PREGAP`/`REM`/多 `FILE` 帧边界结构，不可用于曲库建索引或 CUE 拆分合并。 |
| | **`cuna` / `rcue`** | Rust | 内存安全（MIT/Apache-2.0），但生态小众且引入 Rust 工具链成本不成比例。 |
| | **`dart_cue`**（pub.dev） | 纯 Dart / `0.1.1`（Apache-2.0） | 零依赖、覆盖 EAC/XLD/cdrdao 语法与 MSF 计算；但 `0.1.1` 处于极早期（0 likes、未认证个人上传者），适合**代码审计后内化/参考**而非盲目作为黑盒依赖。 |
| **LOG 解析** | **`cambia-core`**（`arg274/cambia`） | Rust / `0.1.1`（MIT） | 唯一较现代的编译型多抓轨器（EAC/XLD/Whipper/CUERipper）日志解析器；但未发布至 crates.io（仅仓库内 workspace crate），且需 Rust FFI 接入。 |
| | **`hbcl`** / **`eac-logchecker`** / **`orpheusnet/logchecker`** | Python / PHP | 社区判分规则权威参考源（含多语言 EAC/XLD 映射），但脚本语言运行时无法直接嵌入 iOS 客户端。 |
| | **参考 `cambia-core`/`hbcl` 规则的纯 Dart 只读提取器** | Dart | 专做客户端所需的元数据与状态摘要提取（抓轨器/版本/驱动器/AccurateRip/音轨表），不引入 Rust、不做私站加密签名校验，无法识别时安全降级为原文展示。 |

---

## 3. 各音频格式的元数据支持矩阵

下表覆盖 Fidelune 计划支持的 **9 类核心音频格式**（并补充常见无损 **WavPack**），逐项核对标签标准与各主流候选库的实际支持度：

| 音频格式 | 常见标签容器标准 | **`TagLib 2.3.2`** | **`Lofty 0.25.5`** | **`FFmpeg` (`libavformat`)** | **`MediaInfoLib 26.10`** | **`audio_metadata_reader 1.8.1`** |
| --- | --- | --- | --- | --- | --- | --- |
| **FLAC** (`.flac`) | Vorbis Comment + `METADATA_BLOCK_PICTURE`（偶见前置 ID3v2） | **`[官方明确支持]`** 完整（含多值、全部图片块、原生 Vorbis 扩展键） | **`[官方明确支持]`** 完整（支持跳过图片） | `[官方明确支持]` 基础标签 + `ATTACHED_PIC`（扁平字典、多值受限） | `[官方明确支持]` 读标签与技术参数（封面提取不便） | `[官方明确支持]` 读/写基础标签与封面 |
| **WAV** (`.wav`) | RIFF `INFO` 块 + 嵌入式 `ID3v2` 块（及 BEXT/iXML） | **`[官方明确支持]`** **独立访问 `InfoTag()` 与 `ID3v2Tag()`**（`v2.3` 新增 BEXT/iXML） | **`[官方明确支持]`** 支持 RIFF INFO 与 ID3v2 | `[存在限制]` 读 INFO 与 ID3v2，但多值/优先冲突不可细控 | `[官方明确支持]` 读 INFO / BEXT / ID3 | `[存在限制]` 仅有限 RIFF/ID3 覆盖，边界兼容弱 |
| **ALAC** (`.m4a`/`.mp4`) | MP4/iTunes `ilst` atoms（含 `©nam`/`©ART`/`aART`/`covr`/`©lyr`/`----` 自由扩展） | **`[官方明确支持]`** 完整（含 `ItemMap` 保留全部自由 atom 与 `covr`） | **`[官方明确支持]`** 完整 | `[官方明确支持]` 读常规 atom 与 `covr`（自由扩展 atom 覆盖不全） | `[官方明确支持]` 读标签与 ALAC 参数 | `[官方明确支持]` 读常用 `ilst` atom |
| **AIFF** (`.aiff`/`.aif`) | IFF Text Chunks (`NAME`/`AUTH`/`ANNO`) + 嵌入式 `ID3v2` 块 | **`[官方明确支持]`** 完整解析 `RIFF::AIFF::File` 的 ID3v2 与属性 | **`[官方明确支持]`** 支持 ID3v2 与 Text Chunks | `[官方明确支持]` 读基本块与 ID3v2（扁平字典） | `[官方明确支持]` 支持 | `[官方明确支持]` 仅基础只读 IFF 块 |
| **MP3** (`.mp3`) | ID3v2.2 / v2.3 / v2.4 + ID3v1/1.1 + APEv2 | **`[官方明确支持]`** **行业标杆**：全版本 ID3v2 + ID3v1 + APEv2 + `StringHandler` 编码钩子 | **`[官方明确支持]`** ID3v2 + ID3v1 + APEv2（无 `SYLT` 专用结构） | `[存在限制]` 读 ID3v2/v1，但 ID3v2.4 NULL 多值截断、无 `SYLT`、ID3v1 易乱码 | `[官方明确支持]` 读常规标签 | `[官方明确支持]` 读 ID3v2/v1（无复杂帧/乱码恢复） |
| **APE** (`.ape`) | APEv1 / APEv2 + ID3v1 | **`[官方明确支持]`** 完整（含 `ItemListMap` 二进制项与多值字段） | **`[官方明确支持]`** APEv2 + 只读 ID3v1/v2 | `[官方明确支持]` 读常规 APEv2 文本（二进制封面项处理不如 TagLib 直观） | `[官方明确支持]` 支持 | `[官方明确支持]` 基础 APEv2 |
| **DSF** (`.dsf`) | 尾部嵌入式 `ID3v2` 块（DSF 规范原生定义） | **`[官方明确支持]`** **原生 `TagLib::DSF::File`**（完整 ID3v2 标签、封面、歌词、`SYLT`） | **`[官方明确支持]`** 已新增 DSF + ID3v2 支持 | `[项目实测通过]` P1-T2 已验证 `fidelune_probe.c` 技术探测；标签走 ID3v2 扁平字典 | `[官方明确支持]` 读 DSD 技术规格与 ID3v2 | **`[存在限制]`** **不支持 DSF** |
| **DFF / DSDIFF** (`.dff`) | `DIIN` 块（`DIAR`/`DITI`）+ 非标但常见的嵌入式 `ID3v2` 块 | **`[官方明确支持]`** **原生 `TagLib::DSDIFF::File`**（同时支持 `DIIN` 与嵌入式 `ID3v2`） | **`[存在限制]`** **未完备**（GitHub Issue `#674` 仍处于跟踪/演进态） | **`[存在限制]`** 仅基础 `iff` 解复用，对 DFF 扩展标签/封面支持极弱 | `[官方明确支持]` 读 DSDIFF 技术规格与基础块 | **`[存在限制]`** **不支持 DFF** |
| **Opus** (`.opus`) | Ogg 封装 + Vorbis Comment + `METADATA_BLOCK_PICTURE`（Base64） | **`[官方明确支持]`** 完整（`v2.3` 新增 `outputGain()`，自动解码 `METADATA_BLOCK_PICTURE`） | **`[官方明确支持]`** 完整 | `[官方明确支持]` 读 Vorbis Comment（多值受限，封面支持需看版本与配置） | `[官方明确支持]` 支持 | `[官方明确支持]` 基础 Vorbis Comment |
| *扩展：WavPack* (`.wv`) | APEv2 + ID3v1 | **`[官方明确支持]`** 完整 | `[官方明确支持]` 完整 | `[项目实测通过]` P1-T2 探测通过；扁平标签 | `[官方明确支持]` 支持 | `[存在限制]` 覆盖有限 |

### 3.1 元数据深度能力专项对比（编码乱码、原始字段保留、异常文件容错）

| 关键维度 | **`TagLib 2.3.2`（+ `uchardet`）** | **`Lofty 0.25.5`** | **`FFmpeg` (`libavformat`)** |
| --- | --- | --- | --- |
| **多值标签保留**（多艺术家、多流派、古典多演奏者） | **`[官方明确支持]`** `PropertyMap` 原生为 `Map<String, StringList>`，完整保留 ID3v2.4 NULL 分隔、Vorbis 重复键与 APEv2 多值，完美服务 Fidelune 多维分类（`n ≥ 1`）。 | **`[官方明确支持]`** 原生支持多值 `TagItem` 列表。 | **`[存在限制]`** `AVDictionary` 键值唯一；ID3v2.4 多值在 `libavformat` 中存在首值截断或拼串丢边界历史问题。 |
| **原始标签与扩展字段保留**（如 `ALBUMARTIST`、`COMPOSER`、`CONDUCTOR`、`DISCNUMBER`、`CATALOGNUMBER`、`COMMENT`/专辑介绍、`TXXX:*`、`----:*`） | **`[官方明确支持]`** `properties()` 提供标准化键，同时可通过具体格式类（`ID3v2::Tag::frameListMap()`、`Ogg::XiphComment::fieldListMap()`、`MP4::Tag::itemMap()`、`APE::Tag::itemListMap()`）零损导出完整原始键值对（JSON 留档，绝不丢失）。 | **`[官方明确支持]`** 支持访问原生 `TagItem` 与未知帧。 | `[存在限制]` 不同容器映射到私有键名口径不一，大量私有/自由扩展帧被静默丢弃或扁平化。 |
| **标签编码与 CJK 乱码恢复**（老旧 MP3 ID3v1 / ID3v2.3 Latin-1 误存 GBK/Shift-JIS/Big5，WAV RIFF INFO 无编码标记） | **`[官方明确支持]`** **决定性优势**：提供 `ID3v1::Tag::setStringHandler()` 与 `ID3v2::Tag::setLatin1StringHandler()` 两个官方扩展点。可在解析阶段捕获原始非 ASCII 字节，交由同进程 `uchardet 0.0.8` 判定编码后安全转 UTF-8，且可同时保留 raw bytes/编码置信度供 UI 人工改码。 | `[存在限制]` 严格按标准解析 Latin-1/UTF-8/UTF-16；若需修复错误标为 Latin-1 的 Shift-JIS/GBK，需在业务层对字符串逐字节逆还原回 Latin-1 再探测，较繁琐。 | `[存在限制]` 无可插拔的编码探测钩子，老旧 ID3v1 与 RIFF INFO 中的 GBK/Shift-JIS 经常直接产出乱码。 |
| **异常/截断/恶意文件鲁棒性** | `[官方明确支持 / 待实测]` 经 20+ 年 OSS-Fuzz 持续模糊测试，对截断头、非法帧长、同步安全整数畸形有成熟防护；但属 C++ 代码，Fidelune 适配层仍须加**单文件最大帧/封面尺寸门限**并在隔离工作线程执行。 | **`[官方明确支持]`** Rust 内存安全天然免疫缓冲区溢出，并提供 `ParseOptions::max_junk_bytes` / `allocation_limit`。 | `[项目实测通过]` P1-T2 已验证坏文件与截断文件安全返回错误码不崩溃。 |
| **与“专辑独立身份”规则契合度** | **100% 契合**：纯只读事实提取器，只输出 `album_raw`、`album_artist_raw`、`disc_number_raw`、`musicbrainz_album_id` 等原始证据；是否建独立 `album_id` 完全由 Fidelune 业务层按目录锚点与四维身份决定。 | 100% 契合 | 100% 契合 |

---

## 4. 封面、歌词、CUE 与 LOG 解析能力深度比较

### 4.1 专辑封面解析（内嵌 + 外部 + 异常图防护）

| 能力维度 | 推荐实现策略 | 关键细节与边界约束 |
| --- | --- | --- |
| **内嵌封面提取** | **主选 `TagLib 2.3.2` `complexProperties("PICTURE")`**；极端冷门格式兜底 `FFmpeg` `AV_DISPOSITION_ATTACHED_PIC` | • **多图优先级**：`Front Cover`（ID3v2/FLAC Type `3`）→ `Other`（Type `0`）→ 首个合法图片。<br>• **全格式覆盖**：FLAC `METADATA_BLOCK_PICTURE`、MP3/WAV/AIFF/DSF/DFF ID3v2 `APIC`、ALAC/M4A `covr`、Opus `METADATA_BLOCK_PICTURE`、APEv2 `Cover Art (Front)` 二进制项。<br>• **零拷贝去重（核心性能优化）**：在 C++ 适配层直接对提取出的封面原始字节计算 `SHA-256`（`artwork_sha256`），先返回摘要给索引层查缓存；**仅当 `Library/Caches/Fidelune/artwork/<sha256>.jpg` 不存在时才把字节交给原生缩略图管线**。一张 15 首曲目、每首内嵌 3 MB 封面的专辑，可避免 14 次 3 MB 跨 FFI 内存拷贝与 14 次重复解码！ |
| **外部封面识别** | **Fidelune 扫描层受控白名单规则**（纯策略，无第三方库） | • **严格同目录隔离**：仅在当前音频所在物理目录匹配，**严禁向上爬父目录或跨目录误借用**，防止破坏专辑独立身份。<br>• **文件名优先级**（大小写不敏感，后缀 `.jpg`/`.jpeg`/`.png`/`.webp`）：① 同名轨封面 `<audio_stem>.*`（若存在）→ ② 标准专辑封面名 `cover`、`folder`、`front`、`album`、`albumart`、`artwork`、`jacket`、`disc` → ③ 当且仅当目录内仅存在 **1 张** 合法图片时的单图兜底。<br>• **内嵌 vs 外部优先级**：默认优先内嵌封面，缺失时回退外部封面（具体偏好开关留待 `G2` 产品规则确认）。 |
| **图片格式、尺寸与异常文件处理** | **原生魔数嗅探 + 尺寸预检 + 平台硬件缩略图解码**（iOS `ImageIO` `[项目实测通过]`，未来 Android `ImageDecoder` / Windows WIC） | • **不盲信标签 MIME**：许多抓轨软件会把 PNG 误标为 `image/jpeg` 或留空，必须通过前 16 字节魔数识别（JPEG `FF D8 FF`、PNG `89 50 4E 47`、WebP `RIFF..WEBP`、GIF、HEIC/AVIF）。<br>• **防解压炸弹与 OOM**：单封面原始载荷超阈值（如 `> 32 MB`）或头尺寸超限（如 `> 16384 × 16384 px`）直接拒解并记诊断告警；损坏图片捕获错误静默回退占位图，绝不中断扫描或播控。<br>• **按需降采样**：iOS 复用 P1-T3 `FT-08` 已验证的 `CGImageSourceCreateThumbnailAtIndex`（列表缩略图如 `512 px`，详情页按屏宽按需解原图或高分缓存），防止万首列表滚动 OOM（符合 `QUALITY_BENCHMARKS.md` 120 Hz 帧预算要求）。 |

### 4.2 本地歌词解析（内嵌 + 外部 LRC / 逐字 / 纯文本 + 编码）

| 能力维度 | 候选方案对比 | 推荐落地设计 |
| --- | --- | --- |
| **内嵌歌词提取** | • **TagLib `2.3.2`**：原生覆盖 ID3v2 `USLT`（非同步）、**`SYLT`（同步时间戳/逐字帧）**、`TXXX:LYRICS`、Vorbis `LYRICS`/`UNSYNCEDLYRICS`、MP4 `©lyr`、APEv2 `Lyrics`。<br>• **Lofty `0.25.5`**：支持 `USLT`/Vorbis/MP4/APE，但无专用 `SYLT` 高层解析。<br>• **FFmpeg**：无 `SYLT`，`USLT` 键值映射脆弱。 | **由 `TagLib 2.3.2` 统一提取**：<br>1. 若存在 ID3v2 `SYLT` 帧：将 `(timestamp, text)` 转为统一毫秒时间轴（`SYLT` 支持毫秒与 MPEG 帧两种单位，遇到 MPEG 帧单位时结合采样率换算并标明精度），天然支持逐行与逐字/音节。<br>2. 若存在 `USLT` / Vorbis `LYRICS` / MP4 `©lyr` / APEv2 `LYRICS`：先送入统一 LRC 检测器（现实中大量用户会把带 `[mm:ss.xx]` 或 `<mm:ss.xx>` 的 LRC 文本直接写入 `USLT`/`LYRICS`！），含合法时间轴则解析为同步歌词，否则归类为纯文本歌词。 |
| **外部 LRC 与纯文本解析** | • **`flutter_lyric 4.1.0`**（MIT）：支持标准 LRC、Enhanced LRC 逐字、翻译与 Canvas 渲染，三端兼容；但将模型与 UI 耦合较紧。<br>• **纯 Dart 统一 `LyricDocument` 解析器**：~300 行零依赖代码，100% 掌控数据模型、容错规则与单元测试。 | **解析层与渲染层严格分离**：<br>• **解析层**：采用自有轻量纯 Dart `LyricDocument` 解析器（可借鉴 `flutter_lyric` MIT 解析正则与边界处理），完整支持：<br>  - 标准 LRC：`[mm:ss.xx]`（厘秒×10）、`[mm:ss.xxx]`（毫秒精度）、`[mm:ss]`、多时间戳行展开（如 `[00:12.00][01:30.50]副歌`）；<br>  - 头部元标签与偏移：`[offset:±ms]` 全局平移、`[ti:]`/`[ar:]`/`[al:]` 仅作展示参考绝不覆盖音频标签；<br>  - 双语/多语翻译：同一时间戳连续多行自动聚合为主句 + 副句（翻译/罗马音）；<br>  - **逐字/逐音节能力**：支持 Enhanced LRC（`[01:02.30]<01:02.30>词<01:02.65>逐<01:03.10>字`）与 `SYLT` 逐字事件；未来如用户有 `.ttml` 需求可在同一 `LyricDocument` 模型上平滑扩展，无需推翻上层；<br>  - **纯文本降级**：无时间戳的 `.txt` 或异常 `.lrc` 安全降级为无时间轴静态滚动歌词，绝不报错空白。<br>• **渲染层**：阶段 4 UI 开发时可按需引入 `flutter_lyric 4.1.0`（MIT）作为渲染视图或自绘适配器。 |
| **编码兼容性**（UTF-8 / 日文 / 中文 / 历史编码） | • `flutter_charset_detector` 不支持 Windows。<br>• **`uchardet 0.0.8` + `charset 2.0.1`** 三端一致。 | 固定四级解码管线：① **BOM 精确识别**（UTF-8 / UTF-16 LE / UTF-16 BE）→ ② **严格 UTF-8 校验**（无损直通，绝不误判为其他编码）→ ③ **`uchardet 0.0.8` 统计检测**（识别 Shift-JIS、EUC-JP、GB18030/GBK、Big5、Windows-1251/1252）+ `charset 2.0.1` 转码 → ④ **播放页提供单曲编码切换兜底**（仅写本地索引偏好，不改原 `.lrc` 文件）。 |
| **歌词与曲目关联方式** | 严格遵循 `PRODUCT_DESIGN.md` M2.3 与 `V1_SCOPE_MATRIX.md` | 1. **优先读取并推荐内嵌歌词**（与音频文件天然同生命周期）。<br>2. **同目录同名自动发现**：缺失内嵌歌词时，扫描同物理目录下与音频同词干的 `<audio_stem>.lrc`（优先）或 `<audio_stem>.txt`（按相对路径记录，不复制文件）。<br>3. **用户主动导入外部歌词**：V1.0 支持用户为指定 `track_id` 导入外部 `.lrc`/`.txt`，导入副本落盘受控目录并按 `track_id` 绑定（或在 `Documents/Music/` 原位关联，细节在 `G2` 敲定），**绝不修改原始音频文件**；CUE 整轨曲目通过 `track_id` 独立关联各自歌词。 |

### 4.3 CUE 解析方案比较与精确时间边界设计

| 候选方案 | 多 `FILE` / 单 `FILE` | `INDEX 00/01` & `PREGAP` & `REM` | 编码与非标容错 | 许可证与安全风险 | 综合结论 |
| --- | --- | --- | --- | --- | --- |
| **`libcue 2.3.0`**（C） | 支持 | 支持大部分标准命令，`REM` 扩展弱 | 无编码探测，对非标缩进/引号脆弱 | **`[存在限制]` 核心为 GPLv2+**（协议传染违背项目 LGPL/非 GPL 路线）；历史 CVE-2023-43641 RCE；Bison/Flex 全局状态非线程安全 | **明确否决** |
| **`mpv` 内置 `demux_cue.c`** | 仅内部播放解析 | 不对外暴露 `INDEX 00`/`PREGAP`/`REM` 结构 | 仅面向播放打开 | LGPLv2.1+，但无公开结构化 C API | **不可作为索引/拆分解析器** |
| **Rust `cuna` / `rcue`** | `cuna` 较好，`rcue` 较弱 | 基础支持 | 仅 UTF-8/BOM | MIT/Apache-2.0；但为了 18 个文本关键字引入全套 Rust 三端构建链性价比极低 | **不选（成本倒挂）** |
| **审计/内化 `dart_cue 0.1.1`（Apache-2.0）或等价纯 Dart CDRWIN 解析器 + `uchardet`/`charset` + `FFmpeg` 帧校验** | **完整支持单文件与多文件 CUE** | **完整支持 `INDEX 00/01`、`PREGAP`、`POSTGAP`、`REM`、`CATALOG`、`ISRC`、`TRACK`、`PERFORMER`/`TITLE` 继承** | **先经 `uchardet`+`charset` 恢复 Shift-JIS/GBK/UTF-16LE，再容错解析** | **Apache-2.0 / 内存绝对安全（Dart 沙盒无 OOB 漏洞）、无线程竞争、三端 100% 一致** | **明确推荐** |

#### CUE 时间边界精确性关键工程规则（直接衔接 P1-T3 既有设计）

为确保 CUE 解析结果能无缝喂给 P1-T3 已定案的「`1 file_id → N track_id`」与「PCM 逐帧 SHA-256 无损拆分/合并」：

1. **只读文本解码与路径安全归一化**：
   - 先用 `uchardet 0.0.8` + `charset 2.0.1` 将 `.cue` 字节流转为 UTF-8（攻克 EAC 常见的 Shift-JIS / GBK / UTF-16LE CUE 乱码）。
   - 将 `FILE "..."` 中的 Windows 反斜杠 `\` 统一处理、剥离路径前缀并**严禁 `../` 越界访问**（只允许解析同目录内的物理音频文件）。
   - **扩展名容错匹配**（行业高频现实场景）：许多抓轨包把 `.wav` 压缩为 `.flac`/`.ape`/`.wv` 后忘记修改 `.cue` 里的 `FILE "album.wav" WAVE`。当原文件名不存在时，允许按**同目录同词干唯一无损文件**匹配并记录诊断日志（若存在多个同名不同扩展名候选则判歧义、不猜测）。
2. **CD 帧（`MM:SS:FF`）到 PCM 样本帧的精确换算**：
   - CUE 时间戳采用 `MM:SS:FF`（`1 秒 = 75 CD 帧`，注意部分超 99 分钟抓轨会出现 3 位数分钟 `MMM:SS:FF`，解析器须放行）。
   - 对标准 **44.1 kHz CD 音源**：`1 CD 帧 ≡ 588 PCM 样本`（$44100 / 75 = 588$，**严格精确整数，零舍入误差**）。
   - 对 **Hi-Res 非 44.1 kHz 整轨**（如 88.2 / 96 / 192 kHz）：采用确定性整数运算 $\text{frame} = \lfloor (\text{cd\_frames} \times \text{sample\_rate} + 37) / 75 \rfloor$（四舍五入至最近样本）并与 `FFmpeg` `fidelune_probe_track` 返回的权威 `total_pcm_frames` 执行边界钳位与单调递增校验。
3. **`INDEX 00` / `INDEX 01` / `PREGAP` / 多 `FILE` 语义边界**：
   - **单文件 CUE**：第 $i$ 轨正片起点为 `track[i].INDEX 01`；终点为 `track[i+1].INDEX 00`（若存在且用户/拆分配置保留独立间隙）或 `track[i+1].INDEX 01`（P1-T3 拆分无缝拼接时必须保证 $\sum \text{TotalFrames}_{\text{split},i} \equiv \text{TotalFrames}_{\text{image}}$，因此相邻曲目区间必须严格首尾相接无间隙漏帧：`track[i].end_frame == track[i+1].start_frame`，其中隐藏间隙 HTOA 或 `INDEX 00` 归属策略由 P1-T3 / G2 拆分契约统一确定并记录 `pregap_frame` 供元数据保留）。
   - **`PREGAP` 与 `POSTGAP`**：属于“音频文件中**不存在**的合成静音指令”，**绝不可拿来偏移后续音频文件内的物理帧位置**！解析器须将其作为独立属性输出，不污染 `start_frame`/`end_frame`。
   - **多文件 CUE（Multi-FILE）**：每个 `FILE` 块各自独立从 `00:00:00` 计时，每块内最后一轨的 `end_frame` 由对应物理文件的 `FFmpeg` `total_pcm_frames` 封口。
   - **内嵌 FLAC `CUESHEET`**：支持读取 VorbisComment 中的 `CUESHEET` 文本标签（TagLib）或 FLAC 二进制 `METADATA_BLOCK_CUESHEET` / `FFmpeg` 章节信息（`AVFormatContext->chapters`），在缺失外部 `.cue` 时提供兼容解析。
4. **严格不越权声明**：CUE 解析模块仅输出不可变的 `ParsedCueSheet`（盘级元信息、各 `FILE` 引用、各 `TRACK` 元信息与 `INDEX 00/01` 帧坐标），**绝不直接写入数据库、绝不自动合并同名专辑、绝不擅自触发拆分或删除原文件**。

### 4.4 抓轨 LOG 解析（EAC / XLD 等）的现实差异与务实选型

| 现实挑战 | 客观事实说明 `[存在限制/无法保证]` |
| --- | --- |
| **编码与换行碎片化** | EAC 1.0+ 默认输出 **UTF-16 LE（带 BOM）+ CRLF**；早期 EAC 0.99 常用本地 ANSI（GBK / Shift-JIS / CP1252）；XLD 通常为 UTF-8 + LF。 |
| **多语言本地化爆炸** | EAC 界面支持 20+ 种语言，其导出日志的字段标题随用户系统语言完全变化（例如英文 `Track 1` / `Copy OK` / `Peak level` vs 中文 `音轨 1` / `复制成功` / `峰值电平` vs 日文 `トラック 1` / `コピー完了`）。即使是私站最成熟的 `hbcl` 与 `cambia`，遇到冷门语言或旧版 EAC（0.95/0.99）也存在解析降级。 |
| **开源生态语言断层** | C/C++ 与 Dart 生态中**几乎没有**成熟独立的 EAC/XLD LOG 解析库；成熟实现集中在 Python（`hbcl`、`eac-logchecker`）、PHP（`orpheusnet/logchecker`）、Go（`audio-ripping-logchecker`）与 Rust（`arg274/cambia` 内部 crate `cambia-core`，MIT，尚未上 crates.io）。 |
| **Fidelune 真实产品定位** | Fidelune 是个人音乐播放器（非 PT 私站审核系统），用户查看 `.log` 的核心诉求是**辨认抓轨来源、查看 AccurateRip 验证状态、驱动器/偏移与音轨提取报告**，而非验证私站 Rijndael-256 加密防篡改签名。 |

**基于以上事实的务实推荐**：
- **不为了 `.log` 辅助文件而引入 Rust 或 Python 运行时**。
- 采用 **「`uchardet 0.0.8` + `charset 2.0.1` 统一转 UTF-8 → 轻量纯 Dart 分级 `RipLogParser`（参考 MIT 许可的 `cambia-core` 与 `hbcl` 规则表）」**：
  - **Tier 1 结构化提取（高可靠）**：自动识别 **EAC（英文 / 简体中文 / 繁体中文 / 日文）**、**XLD**，并兼容 **Whipper / CUERipper / dBpoweramp** 头部指纹；提取抓轨软件与版本、日期、光驱型号、读取模式/偏移、AccurateRip 汇总结论、TOC 扇区表与逐轨状态/CRC（`Copy OK` / 误差提示），并保留**原始完整文本**。
  - **Tier 2 安全降级（100% 可用）**：对德/俄/法等其他语种或非标抓轨日志，仍确保正确解码无乱码，标记 `parsed_level = raw_only`，在专辑详情中以等宽字体完整展示原始日志文本，**绝不胡乱猜测或强行绑定错误专辑**。
  - **演进预留**：若未来首版后明确提出“严格 EAC 校验和防伪验证”需求，再通过独立可选模块评估接入 `cambia-core`（MIT）。

---

## 5. Flutter + Dart 集成架构与三平台兼容性

### 5.1 推荐的分层集成架构（复用 P1-T2 / P1-T3 既有骨架）

```mermaid
flowchart TD
    subgraph DartLayer["Flutter / Dart 业务与纯文本解析层 (iOS / Android / Windows 100% 共享)"]
        UI["UI 呈现层\n(曲库 / 专辑详情 / 歌词页 / Signal Path / LOG 查看器)"]
        LibMgr["四维身份与曲库索引规则层\n(保守不自动合并 / 纠错方案 B / CUE 拆分合并编排)"]
        TextParsers["纯 Dart 文本解析模块 (零 C 内存风险)\n• LyricDocument 解析器 (LRC / Enhanced / SYLT 归一 / 纯文本)\n• CDRWIN CUE 解析器 (参考/内化 dart_cue)\n• RipLogParser (参考 cambia-core 规则)\n• charset 2.0.1 解码器"]
    end

    subgraph Bridge["薄原生宿主 / 强类型桥接 (Pigeon + dart:ffi)"]
        ScanPipe["Stage A 快照 Diff → Stage B 受限并发只读队列 (并发 ≤ 2)"]
    end

    subgraph NativeLibs["极简共享 C/C++ 原生解析内核 (仅 2 个框架，0 Rust 工具链)"]
        MpvF["已有 Mpv.framework (LGPLv2.1+)\n• libmpv v0.42+ (音频播放)\n• FFmpeg libavformat/avcodec\n• fidelune_probe_track() (权威音频技术规格 + 封面兜底)"]
        MetaF["新增 FideluneMetadata (MPL-1.1)\n• TagLib 2.3.2 (readAudioProperties=false, 全 9 格式标签/封面/SYLT/USLT)\n• uchardet 0.0.8 (标签 StringHandler + 文本编码探测)\n• 原生侧计算 artwork_sha256 零拷贝去重"]
    end

    subgraph PlatformImg["平台原生硬件缩略图与存储 (0 第三方图片库)"]
        ImgAPI["iOS: ImageIO (CGImageSource)\nAndroid: ImageDecoder\nWindows: WIC"]
        Cache[("Library/Caches/Fidelune/artwork/\n(按 artwork_sha256 去重缩略图)")]
        DB[("SQLite + Drift\n(四维身份 / 原始标签 JSON / 歌词引用)")]
    end

    UI <--> LibMgr
    LibMgr <--> TextParsers
    LibMgr <--> DB
    LibMgr <--> ScanPipe
    TextParsers -->|"编码探测"| MetaF
    TextParsers -->|"CUE 音频总帧数校验"| MpvF
    ScanPipe -->|"1. 权威技术规格"| MpvF
    ScanPipe -->|"2. 标签 / 歌词 / 封面 SHA-256"| MetaF
    MetaF -->|"仅缓存未命中时输出图片字节"| ImgAPI
    ImgAPI --> Cache
```

### 5.2 为什么选择「自有薄 C ABI 封装 `TagLib 2.3.2` + `uchardet 0.0.8`」，而不是第三方 Flutter 插件？

这与 P1-T5 音频选型中放弃 `media_kit`/`mpv_audio_kit` 的工程逻辑完全一致：

1. **避免跨 FFI 搬运大封面导致万首扫描内存抖动**：第三方插件（如 `flutter_taglib`、`audiotags`）通常在单次 `readTag()` 中直接把多 MB `Uint8List` 封面拷贝进 Dart Heap。自有薄 C ABI 采用两段式设计：`fidelune_meta_scan()` 仅返回轻量 UTF-8 JSON（标签 + 歌词 + `artwork_sha256` + 图片宽高/魔数），**仅当本地缩略图缓存未命中该 `artwork_sha256` 时**才调用 `fidelune_meta_extract_picture()` 提取并交由原生 `ImageIO` 降采样，彻底保护播放流畅度与低内存峰值。
2. **完整释放 C++17 `TagLib 2.3.2` 的高级能力**：直接控制 `readAudioProperties = false`、`ID3v1::StringHandler` + `ID3v2::Latin1StringHandler`（进程内直连 `uchardet`）、`ID3v2::SynchronizedLyricsFrame`（`SYLT`）、`RIFF::WAV::File::InfoTag()` vs `ID3v2Tag()` 双读、`DSDIFF::File` DIIN + ID3v2 双读，以及保留完整格式原生扩展键。
3. **无 Mac 云构建（GitHub Actions `macos-15`）可控且轻量**：
   - `TagLib 2.3.2` 仅依赖纯头文件 `utfcpp`（BSL-1.0）与系统自带 `zlib`（iOS SDK 内置 `-lz`）；`uchardet 0.0.8` 零外部依赖。
   - 两者均为标准 CMake 工程，在 GitHub Actions `macos-15` 上交叉编译 `ios-arm64` + `ios-arm64-simulator` 打包为 `FideluneMetadata.xcframework`，**首次编译耗时约 25～45 秒，启用缓存后几乎零开销**，预计增量体积仅 **~1.0～1.5 MB**（`[理论可行/未实测]`，待阶段 3 前 CI 实测确认）。

### 5.3 三平台兼容性矩阵（iOS 优先，兼顾 Android / Windows）

| 组件 | **iOS（V1.0 第一优先）** | **Android（首版后）** | **Windows（首版后）** |
| --- | --- | --- | --- |
| **`FideluneMetadata`**（`TagLib 2.3.2` + `uchardet 0.0.8`） | CMake 交叉编译为 `FideluneMetadata.xcframework`（`arm64` + `arm64-sim`）；可直接由 Swift Stage B 原生扫描器调用（锁屏/后台零 Flutter Isolate 依赖），也可由 `dart:ffi` 调用。 | Android NDK CMake 编译为 `libfidelune_metadata.so`（`arm64-v8a` / `armeabi-v7a` / `x86_64`，对齐 Android 15+ 16 KB 页大小）；由 `dart:ffi` 或 Kotlin JNI 调用。 | MSVC / CMake 编译为 `fidelune_metadata.dll`，由 `dart:ffi` 在后台 Dart `Isolate` 中直接调用（Windows 路径支持 `wchar_t` / UTF-16 `TagLib::FileName` 完美处理中日文路径）。 |
| **`FFmpeg` `fidelune_probe_track`** | 已合入 `Mpv.xcframework`（`[项目实测通过]`）。 | 随 Android 版 `libmpv.so` 同步导出（同一份 C 源码）。 | 随 Windows 版 `mpv-2.dll` 同步导出（注意 Windows UTF-8 路径支持，FFmpeg 内部已将 UTF-8 转为宽字符调用 Win32 API）。 |
| **封面缩略图解码** | Apple `ImageIO` `CGImageSourceCreateThumbnailAtIndex`（`[项目实测通过]`）。 | `android.graphics.ImageDecoder` / `BitmapFactory`（`inSampleSize`）。 | Win32 WIC 或 Flutter `instantiateImageCodec(targetWidth:)`。 |
| **歌词 / CUE / LOG / `charset`** | 纯 Dart 代码，100% 原生 AOT 编译运行，零平台差异。 | 纯 Dart，100% 复用。 | 纯 Dart，100% 复用（在 Windows 宿主上可直接跑全量 `dart test` 回归数百份真实杂乱样本，极大降低无 Mac 云构建迭代成本！）。 |

---

## 6. 维护状况、授权协议、费用与工程成本

### 6.1 上游活跃度与维护健康度（截至 2026 年核查）

| 项目 | 最新核查版本 | 活跃度与总线因子（Bus Factor） | 长期可持续性评价 |
| --- | --- | --- | --- |
| **`TagLib`** | `v2.3.2`（2026-09） | 2024–2026 持续发布 `2.0` → `2.1` → `2.2` → `2.3.2`，KDE/全球开源社区核心维护，极高总线因子 | **极高** |
| **`FFmpeg`** | 基线 `n6.1.4`（社区 7.x/8.x 持续迭代） | 音视频领域基础设施级社区，极高总线因子 | **极高（已内置）** |
| **`uchardet`** | `v0.0.8`（2022-12，稳定成熟期） | Freedesktop 托管，算法与字符集模型已高度稳定，极少破坏性变更，多主流发行版长期打包维护 | **高（成熟稳态库）** |
| **`charset`**（pub.dev） | `v2.0.1` | 成熟稳定纯 Dart 编码表库，API 极简且稳定 | **高** |
| **`flutter_lyric`**（pub.dev） | `v4.1.0` | 2025–2026 持续活跃维护，支持新 Flutter 与全平台 | **中高（建议仅解析逻辑借鉴/UI 层可替换）** |
| **`Lofty`**（`lofty-rs`） | `v0.25.5`（2026） | Rust 音频生态最活跃标签库，持续演进（尚在 `0.x`，偶有小幅 API 演进） | **高（但当前缺 DFF & SYLT）** |
| **`MediaInfoLib`** | `v26.10`（2026-10） | MediaArea 商业公司长期高频维护 | **极高（但定位过重）** |
| **`flutter_taglib`**（pub.dev） | `v1.7.0`（2026） | 未认证个人发布者、社区点赞少，依赖较新的 Native Assets 钩子与预编译下载 | **中低（单人依赖风险）** |
| **`libcue`** | `v2.3.0`（2023 安全修补后趋于沉寂） | 仅做偶发安全修补的遗留 C 项目，总线因子低 | **低（且 GPL 不可接受）** |
| **`dart_cue`**（pub.dev） | `v0.1.1` | 极早期个人包（0 likes、未认证上传者） | **低（只宜审计后内化源码，不宜作外部黑盒依赖）** |
| **`cambia` / `cambia-core`** | `v0.1.1`（仓库内） | 个人主导的活跃社区项目，但未发 crates.io 稳定版 | **中（适合作为规则参考源，不宜作强二进制依赖）** |

### 6.2 授权协议、合规约束与个人开发者费用核实

| 组件 | 选定许可证 | 个人侧载 / 开源 / 未来商业上架费用 | 关键合规要求与与现有 LGPL `libmpv` 兼容性 |
| --- | --- | --- | --- |
| **`TagLib 2.3.2`** | **MPL-1.1**（官方双许可 `LGPL-2.1-only OR MPL-1.1`，**显式选择 MPL-1.1**） | **€0** | **极大合规利好**：MPL-1.1 属文件级弱 Copyleft——**允许静态链接**到闭源或开源 App，无需像 LGPL 那样提供主程序 `.o` 目标文件重链接；仅要求若修改了 TagLib 自身源码文件则公开该文件修改，并随包附带 MPL-1.1 声明（`utfcpp` 为 BSL-1.0，系统 `zlib` 为 zlib 许可，均极宽松）。 |
| **`uchardet 0.0.8`** | **MPL-1.1**（官方三许可 `MPL-1.1 / GPL-2.0+ / LGPL-2.1+`，**显式选择 MPL-1.1**） | **€0** | 与 `TagLib` 许可完全一致，可安全静态合入同一 `FideluneMetadata` 库，零额外合规负担。 |
| **`FFmpeg`（复用）** | **LGPLv2.1+**（已有配置禁 GPL/nonfree/v3） | **€0** | 已在 `Mpv.framework` 中完成动态框架隔离与许可随包校验，复用 `fidelune_probe.c` **零新增合规义务**。 |
| **`charset 2.0.1`** / **`dart_cue` 参考** | **Apache-2.0** | **€0** | 宽松商用友好，仅需保留版权与许可声明（注：与 LGPLv2.1+ 组合在整体动态隔离框架下无冲突）。 |
| **`flutter_lyric 4.1.0`** / **`cambia-core` 规则参考** | **MIT** | **€0** | 最宽松许可，仅需保留版权声明。 |
| *反例对比：`libcue`* | **GPLv2+（混合 BSD-2）** | €0（但强传染） | **一票否决项**：若链接至 Fidelune，将强制整个客户端按 GPLv2+ 开源，直接破坏未来商业/App Store 闭源分发灵活性，并与部分 Apache-2.0 依赖存在 GPLv2-only 兼容风险。 |

### 6.3 工程实施与长期维护成本评估

| 成本维度 | 推荐方案（`TagLib + uchardet + 复用 FFmpeg + 纯 Dart 文本层`） | 备选方案（Rust 栈 `Lofty + chardetng + cuna + cambia-core`） |
| --- | --- | --- |
| **新增编译器/CI 工具链** | **0 新增**（完全复用 P1-T2 已建成的 GitHub Actions `macos-15` Clang + CMake + Flutter 环境） | **高**：需在 iOS/Android/Windows 三端维护 Rustup、交叉目标、`cargo-ndk`、`flutter_rust_bridge` 代码生成与版本升级同步 |
| **预计包体增量（单架构 `arm64`）** | **极轻量**：`TagLib 2.3.2` + `uchardet 0.0.8` 裁剪构建预计仅增加约 **`1.0～1.5 MB`** `[理论可行/未实测]`；纯 Dart 解析器 < `100 KB` | Rust 静态库（含 `encoding_rs` 全量码表 + `lofty` + FRB 运行时）预计增加约 **`3～5 MB`** `[理论可行/未实测]` |
| **自有适配代码规模** | 极薄且聚焦：`fidelune_meta_bridge.cpp`（~400 LOC，只读 C ABI）+ `fidelune_probe.c` 小幅扩展（补齐 `total_pcm_frames` 等）+ 纯 Dart LRC/CUE/LOG 文本模块（合计 ~1,000 LOC，全在 Windows 跑 `dart test` 秒级回归） | 需维护 Rust FFI 桥接层 + 仍需自行补写 DFF 与 `SYLT` 解析代码 |
| **长期升级维护成本** | **极低**：`TagLib 2.3.2` 与 `uchardet 0.0.8` 锁定稳定 Release Tag 即可长期冻结；所有文本规则（LRC/CUE/LOG）在纯 Dart 层快速迭代且自带单元测试 | 中等：需持续跟进 `lofty 0.x` 与 `flutter_rust_bridge` 大版本变更 |

---

## 7. 与现有 `libmpv + FFmpeg` 方案的复用关系（消除重复建设）

Fidelune 在 P1-T2（`codex/p1-t2-libmpv-delivery`）已经完成了关键底层沉淀，本选型严格围绕**「职责正交、绝不重复引入已有能力」**进行切分：

### 7.1 仓库现有 FFmpeg 能力盘点（基于实测代码）

核查 `.libmpv-delivery/spikes/p1-t2/tools/build_mpv_ios.sh` 与 `tools/mpv/fidelune_probe.c` 可确认：
1. **`Mpv.framework` 已静态内嵌 LGPL `FFmpeg`**，默认启用了全量音频解复用器（涵盖 `flac`、`wav`、`mov`/`m4a`、`aiff`、`mp3`、`ape`、`dsf`、`iff`/DSDIFF、`ogg`/Opus、`wv`、`matroska` 等）与核心音频解码器，同时为控制包体**已显式禁用了所有图片/视频解码器**（`--disable-decoders` 仅白名单音频解码器）。
2. **`fidelune_probe.c` 已实现并导出 `fidelune_probe_track(path, info)`** `[项目实测通过]`：使用 `avformat_open_input` + `avformat_find_stream_info` + `av_find_best_stream`，以 `protocol_whitelist=file` 和严格 `format_whitelist` 提取 `rate`、`channels`、`layout`、`bits`（含无损 `av_get_exact_bits_per_sample` 回退）、`dsd`、`floating`、`duration`、`codec`。

### 7.2 清晰的能力分工矩阵（零重叠）

| 能力项 | 负责组件 | 为何由它负责（而非另一个） |
| --- | --- | --- |
| **音源技术参数**（采样率、有效位深、声道布局、DSD 标志、浮点标志、精确时长、**总 PCM 帧数**） | **复用 `Mpv.framework` 内 `FFmpeg` (`fidelune_probe_track`)** | 1. 与 `libmpv` 播放管线使用**同一套解复用/解码器**，确保 Signal Path「音源规格」与实际送入音频管线的规格 100% 零偏差；<br>2. 为 CUE 边界校验与 P1-T3 拆分/合并提供精确 `total_pcm_frames`；<br>3. `TagLib` 开启 `readAudioProperties = false` 后完全跳过音频流探测，**彻底消除双库重复读音频帧的 I/O 浪费**。 |
| **文本标签**（标题/艺人/专辑/专辑艺人/年份/流派/轨号/碟号/作曲/专辑介绍/多值标签/全部原始扩展字段） | **`TagLib 2.3.2`**（+ `uchardet 0.0.8` 编码钩子） | 补齐 `FFmpeg AVDictionary` 丢失多值、不支持 DFF DIIN/ID3v2、不支持 WAV INFO/ID3v2 区分、无乱码探测钩子的全部短板。 |
| **内嵌封面原始字节与去重摘要** | **主选 `TagLib 2.3.2`**；冷门容器兜底 **`FFmpeg` `AV_DISPOSITION_ATTACHED_PIC`** | TagLib 统一且完整解析封面类型（Front/Back）与全部格式；仅在 TagLib 无法识别的冷门封装（如特殊 MKA/ASF）时复用 `libavformat` 原始 packet 字节兜底（无需开启 FFmpeg 图片解码器）。 |
| **封面缩略图解码与缩放** | **平台原生硬件 API**（iOS `ImageIO` `[项目实测通过]`） | `FFmpeg` 已裁剪图片解码器且软解性能/功耗远不如 iOS `ImageIO` 硬件管线，避免引入 `libjpeg`/`libpng`/`libwebp` 重复依赖。 |
| **内嵌歌词提取** | **`TagLib 2.3.2`**（`SYLT` + `USLT` + Vorbis `LYRICS` + MP4 `©lyr` + APEv2） | `FFmpeg` 无法解析 `SYLT` 同步歌词帧，且 `USLT` 覆盖不一致。 |
| **外部歌词 / CUE / LOG 文本解析** | **纯 Dart 文本解析层** + **`uchardet 0.0.8`** + **`charset 2.0.1`** | 文本协议与音频解复用解耦；`mpv` 内部 `demux_cue.c` 仅作播放用途，绝不混用作曲库索引或 CUE 拆分解析器。 |

> **附注（关于 P1-T3 提及的 CUE 拆分/合并 FLAC 无损重编码边界）**：P1-T3 曾备注 iOS `ExtAudioFile` 可无损写 WAV/ALAC 但不支持编码写 FLAC。由于本任务聚焦「元数据与辅助文件解析」而不重复开展编码器选型，仅在此明确架构接口边界：若后续阶段 3/4 需执行 FLAC 整轨无损拆分/合并，可直接评估在已有 `FFmpeg` 构建脚本中增量开启 `--enable-encoder=flac --enable-muxer=flac`（同样为 LGPLv2.1+，零新依赖）或接入 BSD 许可的 `libFLAC`，均与本报告选定的解析栈完全正交。

---

## 8. 推荐方案详细落地方案与适用范围

### 8.1 最终推荐技术栈清单（锁定目标版本）

1. **音频元数据、内嵌封面与内嵌歌词内核**：**`TagLib v2.3.2`**（C++17，选 **MPL-1.1**，依赖 `utfcpp` BSL-1.0 + 系统 `zlib`），编译为自有 `FideluneMetadata` 原生库并暴露**严格只读**的薄 C ABI（`fidelune_meta.h`）。
2. **音频技术规格探测内核（复用）**：**`Mpv.framework` 内既有 LGPL `FFmpeg`**（规划随 `mpv v0.42.0+` 同步升级稳定版），在已有 `fidelune_probe.c` 上小幅增补 `total_pcm_frames`（供 CUE 精确帧校验）与冷门容器 `ATTACHED_PIC` 兜底接口。
3. **跨全链路字符编码探测与转换**：**`uchardet v0.0.8`**（C++，选 **MPL-1.1**，静态合入 `FideluneMetadata`）+ **`charset v2.0.1`**（纯 Dart，Apache-2.0）。
4. **封面缩略图与去重**：C++ 层计算 `artwork_sha256` 零拷贝去重 + 平台原生硬件降采样（iOS **`ImageIO`** / Android **`ImageDecoder`** / Windows **WIC**）。
5. **本地歌词解析**：纯 Dart 统一 **`LyricDocument`** 解析模块（支持标准 LRC、毫秒精度、多时间戳、`[offset:]`、双语翻译、Enhanced LRC `<mm:ss.xx>` 逐字、`SYLT` 事件输入与 `.txt` 纯文本；阶段 4 UI 渲染可评估复用 **`flutter_lyric v4.1.0`** MIT）。
6. **CUE 辅助文件解析**：审计并内化 **`dart_cue v0.1.1`**（Apache-2.0）或等价精简纯 Dart CDRWIN 解析器（~350 LOC）+ `uchardet`/`charset` 编码恢复 + `FFmpeg` `total_pcm_frames` 校验，仅产出只读结构与精确时间边界。
7. **抓轨 LOG 解析**：参考 **`cambia-core`**（MIT）与 **`hbcl`** 规则实现的轻量纯 Dart **`RipLogParser`**（Tier 1 覆盖 EAC 英文/中文/日文与 XLD，Tier 2 无损原文降级展示）。

### 8.2 薄 C ABI 只读契约设计示意（仅作架构边界说明，不属生产编码）

- `fidelune_meta_read_summary(path, flags, out_json)`：以 `readAudioProperties = false` 只读打开文件，返回标准字段 + 多值字段 + 原始格式扩展字段 + 内嵌 `USLT`/`SYLT`/Vorbis/MP4/APE 歌词 + 封面元信息（`artwork_sha256`、`mime_sniffed`、`picture_type`、`byte_size`），**不拷贝封面原始大字节**。
- `fidelune_meta_extract_picture(path, picture_index, out_buf, max_bytes)`：仅在缩略图缓存未命中 `artwork_sha256` 时按需调用，带严格字节上限防护（如 `32 MB`）。
- `fidelune_detect_charset(bytes, len, out_charset, out_confidence)`：统一调用 `uchardet 0.0.8`，供 C++ TagLib `StringHandler` 与 Dart 外部 `.lrc`/`.txt`/`.cue`/`.log` 共享同一套探测行为。

### 8.3 适用范围与不适用边界

- **完全适用**：Fidelune V1.0 iPhone 本地唯一根目录 `Documents/Music/` 全量与增量只读扫描（千首～50,000 首曲库）；未来 Android 与 Windows 客户端的本地无损曲库管理；未来通过字节范围（`TagLib::IOStream` 自定义只读流）扩展首版后的 SMB/WebDAV/个人网盘远程只读标签读取（*需首版后专项验证网络随机读放大控制*）。
- **明确不适用（不越界）**：
  - 不用于修改或回写用户音频文件标签（严格遵守 V1.0 只读红线）；
  - 不负责在线歌词搜索/刮削、在线封面下载或音乐指纹识别（MusicBrainz/AcoustID）；
  - 不负责 PT 私站防篡改加密日志校验（EAC Rijndael-256 验签）；
  - 不负责替 Fidelune 决定专辑归并逻辑或改写 P1-T3 CUE 拆分/合并状态机。

---

## 9. 不选择其他候选方案的具体原因

1. **不选择 `FFmpeg` (`libavformat`) 单独承担元数据、封面与歌词解析**：
   - `AVDictionary` 扁平键值结构会丢失或截断 ID3v2.4/Vorbis 多值标签，无法满足 Fidelune 完整保留原始标签与多维分类的需求；
   - 原生不支持 ID3v2 `SYLT` 同步歌词帧，且缺少可插拔的 CJK 乱码探测钩子；
   - 对 DFF（DSDIFF）标签与 WAV RIFF INFO/ID3v2 优先级控制弱于 TagLib；
   - **正确定位**：让 `FFmpeg` 专注自己最擅长的**权威音频技术规格探测与冷门封面兜底**，与 `TagLib` 形成完美互补。

2. **不选择 `Lofty` (`lofty-rs 0.25.5`) 作为当前主选**：
   - **格式与功能短板**：截至本次核查，**DFF (DSDIFF) 支持仍在 GitHub Issue `#674` 演进中**（未达与 DSF 同等的生产成熟度），且缺乏与 TagLib `SynchronizedLyricsFrame` 对等的专用 `SYLT` 同步歌词解析；
   - **工具链成本倒挂**：Fidelune 现有音频引擎与 CI 均为 C/C++/Swift/Dart 体系，为元数据单独引入整套 Rust 三端交叉编译链与 `flutter_rust_bridge` 维护负担，净收益为负。
   - *备选条件*：若未来 Fidelune 因其他核心模块全面引入 Rust 工具链，且 `lofty` 补齐稳定 DFF 与 `SYLT` 支持，可作为内存安全替代方案复评。

3. **不选择 `flutter_taglib` / `audiotags` / `metadata_god` / `audio_metadata_reader` 等现成 Flutter 插件**：
   - **`flutter_taglib` (`1.7.0`)**：未认证个人上传者、社区体量小；依赖 Flutter Native Assets + 预编译下载（难以审计编译选项与合规细节）；且屏蔽了 TagLib 的 `ID3v1/ID3v2 StringHandler`、`SYLT` 细节与原生侧 `artwork_sha256` 零拷贝去重能力。
   - **`audiotags` (`1.4.5`) / `metadata_god` (`1.1.0`)**：底层依赖 Rust `lofty` + `flutter_rust_bridge`，叠加了 Rust 工具链成本、DFF/SYLT 缺口与黑盒封装缺陷。
   - **`audio_metadata_reader` (`1.8.1`)**：纯 Dart 虽轻量，但**不支持 DSF 与 DFF**、对 WAV/AIFF/复杂 ID3v2 帧及历史 CJK 乱码的覆盖深度远不及经过 20 年实战检验的 TagLib。

4. **不选择 `MediaInfoLib` (`v26.10`)**：
   - 定位为全能音视频广电封装分析器，体量沉重、大量视频分析代码对纯音频播放器属于纯包体浪费；
   - 封面原始二进制提取体验笨重，缺乏音乐库所需的 `SYLT` 歌词与 ID3 编码钩子，且技术参数探测能力与 Fidelune 已内置的 `FFmpeg` 高度重叠。

5. **不选择 `SFBAudioEngine` 的元数据模块**：
   - **仅限 Apple 平台**（Android 与 Windows 零复用），且其元数据模块底层本就封装了 TagLib；为使用 TagLib 而额外绑定整个 Apple 专属引擎及额外 LGPL 编解码依赖，毫无工程合理性。

6. **不选择 `libcue` (`v2.3.0`) 作为 CUE 解析库**：
   - **许可一票否决**：核心源码为 **GPLv2+**，与 Fidelune 的非 GPL / 未来灵活分发策略直接冲突；
   - **安全与架构隐患**：曾爆发高危堆越界写漏洞 CVE-2023-43641，Bison/Flex 全局状态默认非线程安全，且无 CJK 编码恢复能力。

7. **不选择 `flutter_charset_detector` 作为编码检测库**：
   - 官方明确**不支持 Windows**，且 iOS（`uchardet`）与 Android（`juniversalchardet`）采用不同底层引擎，导致同一份日文/中文 CUE 或 LRC 在不同平台出现探测结果漂移。

8. **不选择将 `cambia-core`（Rust）作为 V1.0 强依赖引入**：
   - `cambia-core` 未发布至 crates.io 稳定版本，且需要整套 Rust 交叉编译接入；Fidelune V1.0 对 `.log` 的需求聚焦于只读信息提取与原文查看，而非私站防伪评分，参考其 MIT 规则用轻量纯 Dart 实现性价比高出数倍。

---

## 10. 尚存风险与后续必须真机/实测验证的事项

遵循选型原则第 8 条，以下所有尚未在 Fidelune 真实工程与真机跑通的环节均标注为 **`[理论可行/未实测]`** 或 **`[存在限制/无法保证]`**，建议纳入阶段 3 前准备或阶段 3/4 专项验收清单逐项关闭：

| 优先级 | 风险项 / 待验证事项 | 当前客观状态 | 建议验证方法与通过标准 | 归属阶段 |
| --- | --- | --- | --- | --- |
| **P0** | **`TagLib 2.3.2` + `uchardet 0.0.8` 无 Mac 云交叉编译与符号/许可核验** | `[理论可行/未实测]` | 在 GitHub Actions `macos-15` 跑通 `ios-arm64` + `ios-arm64-simulator` 双切片 `FideluneMetadata.xcframework` 编译；核实增量包体（目标 ≤ 2 MB）、`MPL-1.1` 许可随包文件、导出符号无冲突，并在 Sideloadly 免费签名真机成功加载调用。 | 阶段 3 工程脚手架（`P3-T1`） |
| **P0** | **9 类全格式真实杂乱曲库解析回归集验证**（含 DSF、DFF DIIN+ID3v2、WAV INFO+ID3v2、APE、AIFF、ALAC、FLAC、MP3、Opus） | `[理论可行/未实测]` | 建立固定脱敏测试夹具集（覆盖 9 类格式、多值艺术家/流派、ID3v2 `SYLT`/`USLT`、UTF-8/Shift-JIS/GBK/Big5 误标 Latin-1 标签、截断/损坏头、超大 20 MB 假 MIME 封面）；验证 100% 不崩溃、原始文件 SHA-256 零改写、原始扩展字段无丢失、乱码恢复率达标。 | 阶段 3 只读解析（`P3-T2`） |
| **P0** | **10,000 首标准曲库与 50,000 首压力曲库真机扫描耗时与内存压测** | `[理论可行/未实测]` | 在 iPhone 17 真机对照 [QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md#4-曲库处理数据和检索) 验证：① 万首首次扫描目标 ≤ 60 秒（重点记录 `fidelune_probe_track` + `TagLib(readAudioProperties=false)` 联合单曲平均耗时）；② 并发播放 192 kHz 无损时后台扫描 0 卡顿、0 爆音；③ 封面 `artwork_sha256` 原生去重有效，内存峰值平稳无 OOM。 | 阶段 3/5 性能验收（`P3-T5` / `P5-T2`） |
| **P1** | **CUE 复杂真实样本与 Hi-Res 整轨边界精度闭环验证** | `[理论可行/未实测]` | 准备真实 EAC/XLD 产出的单文件 CUE、多文件 CUE、Shift-JIS/GBK/UTF-16LE CUE、含 `INDEX 00` / `PREGAP` / HTOA / 扩展名错配（`.wav`→`.flac`）及 96 kHz Hi-Res 整轨、FLAC 内嵌 `CUESHEET`；验证解析帧边界与 P1-T3 PCM 逐帧哈希 100% 闭合，并补测数百 MB 大整轨切后台（延续 P1-T3 遗留项 `R-05`）。 | 阶段 3/4 曲库与 CUE（`P3-T2` / `P4-T2`） |
| **P1** | **编码探测在短文本标签上的误判与人工覆盖交互验证** | `[存在限制/无法保证]` | 统计型探测器（无论 `uchardet` 还是 `chardetng`）对仅有 2～4 个汉字的短歌名/艺人名（如错误标为 Latin-1 的 ID3v1 标题）天生存在概率误判风险。需在 `G2` 敲定「同专辑/同目录字节聚合探测策略」（把整张专辑所有非 UTF-8 原始标签拼接后送 `uchardet`，可大幅提升准确率！）以及播放页/专辑页的手动编码切换兜底。 | 阶段 2 规则定型（`G2`）+ 阶段 4 |
| **P1** | **多语言 EAC / XLD 抓轨 LOG 实样本解析覆盖度核验** | `[存在限制/无法保证]` | 收集英文/中文/日文 EAC（0.99/1.0/1.3/1.6）、XLD、Whipper、CUERipper 真实 `.log` 样本；验证结构化字段提取准确率，以及非支持语种/损坏日志 100% 无乱码优雅降级为原文展示。 | 阶段 4 附属信息（`P4-T4`） |
| **P2** | **歌词逐字精度、内嵌 `SYLT` MPEG 帧单位与外部歌词冲突规则** | `[理论可行/未实测]` | 在 `G2` 冻结内嵌歌词 vs 同目录 `.lrc` vs 手动导入外部歌词的优先级与冲突处理规则；实测 ID3v2 `SYLT`（ms 单位 & MPEG 帧单位）、Enhanced LRC `<mm:ss.xx>`、双语同行翻译与 `[offset:]` 的滚动同步精度（与播放时钟偏差 ≤ 50 ms）。 | 阶段 2（`G2`）+ 阶段 4（`P4-T4`） |
| **P2** | **未来 Android / Windows 跨端编译与 `TagLib` 宽字符路径实测** | `[理论可行/未实测]` | 首版后启动 Windows / Android 扩展时，重点验证 Windows 下含中日韩/Emoji 路径的 `TagLib::FileName` UTF-16 转换、`dart:ffi` 线程安全并发调用，以及 Android 15+ 16 KB ELF 页对齐打包。 | 首版后（C 类） |

---

## 11. 可追溯参考来源与仓库证据索引

### 11.1 外部官方与权威技术资料

1. **TagLib 官方仓库、发布日志与 API 文档**：
   - TagLib GitHub Releases（`v2.0` ～ `v2.3.2`，2024–2026）：<https://github.com/taglib/taglib/releases>
   - TagLib 官方主页与 API 文档（`PropertyMap`、`complexProperties`、`DSF`、`DSDIFF`、`RIFF::WAV`、`SynchronizedLyricsFrame`、`ID3v1::StringHandler`、`ID3v2::Latin1StringHandler`）：<https://taglib.org/api/>
   - TagLib 许可协议（双许可 LGPL-2.1-only / MPL-1.1）：<https://github.com/taglib/taglib/blob/master/COPYING.MPL>
2. **Lofty (`lofty-rs`) 官方仓库与状态**：
   - Serial-ATA/lofty-rs（`v0.25.5`，MIT / Apache-2.0，DFF 跟踪 Issue `#674`）：<https://github.com/Serial-ATA/lofty-rs> · <https://docs.rs/lofty/>
3. **FFmpeg 元数据与许可资料**：
   - FFmpeg `libavformat` 文档与许可指南：<https://ffmpeg.org/doxygen/trunk/group__libavf.html> · <https://www.ffmpeg.org/legal.html>
4. **其他音频元数据候选**：
   - MediaInfoLib（`v26.10`，BSD-2-Clause）：<https://github.com/MediaArea/MediaInfoLib/releases>
   - SFBAudioEngine（MIT 核心 + `CXXTagLib` 封装 + LGPL 子依赖）：<https://github.com/sbooth/SFBAudioEngine>
   - Flutter 元数据生态包：`flutter_taglib`（`1.7.0`，Apache-2.0）<https://pub.dev/packages/flutter_taglib> · `audio_metadata_reader`（`1.8.1`）<https://pub.dev/packages/audio_metadata_reader> · `audiotags`（`1.4.5`）<https://pub.dev/packages/audiotags> · `metadata_god`（`1.1.0`）<https://pub.dev/packages/metadata_god>
5. **字符编码检测与转换库**：
   - Freedesktop `uchardet`（`0.0.8`，MPL-1.1 / LGPL-2.1+ / GPL-2.0+）：<https://gitlab.freedesktop.org/uchardet/uchardet>
   - Mozilla `chardetng` & `encoding_rs`（Apache-2.0 / MIT）：<https://github.com/hsivonen/chardetng> · <https://github.com/hsivonen/encoding_rs>
   - Dart `charset`（`2.0.1`，Apache-2.0）<https://pub.dev/packages/charset> · `charset_converter`（`2.5.0`，BSD-3-Clause）<https://pub.dev/packages/charset_converter> · `flutter_charset_detector`（无 Windows 支持）<https://pub.dev/packages/flutter_charset_detector>
6. **歌词、CUE 与抓轨 LOG 生态**：
   - `flutter_lyric`（`4.1.0`，MIT）：<https://pub.dev/packages/flutter_lyric>
   - `libcue`（`v2.3.0`，GPLv2+/BSD-2 混合，CVE-2023-43641 公告）：<https://github.com/lipnitsk/libcue> · <https://nvd.nist.gov/vuln/detail/CVE-2023-43641>
   - `mpv` 内部 CUE 伪解复用器（`demux_cue.c`）：<https://github.com/mpv-player/mpv/blob/master/demux/demux_cue.c>
   - `dart_cue`（`0.1.1`，Apache-2.0）：<https://pub.dev/packages/dart_cue>
   - `Cambia` / `cambia-core`（MIT，Rust EAC/XLD/Whipper/CUERipper 日志解析）：<https://github.com/arg274/cambia>
   - `hbcl`（Python 社区日志检查器参考）：<https://github.com/doujincafe/hbcl>

### 11.2 Fidelune 仓库内部依据索引

- 产品边界、范围与质量基准：[PRODUCT_DESIGN.md](../../PRODUCT_DESIGN.md) · [V1_SCOPE_MATRIX.md](../specs/V1_SCOPE_MATRIX.md) · [QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md) · [TECH_STACK_COMPARISON.md](TECH_STACK_COMPARISON.md) · [PROJECT_PLAN.md](../../PROJECT_PLAN.md)
- 既有音频播放选型（`P1-T5` 独立报告）：`docs/p1-t5-audio-selection` 分支 [P1_T5_AUDIO_PLAYBACK_ENGINE_SELECTION.md](https://github.com/SCUTLZH684/Fidelune/blob/docs/p1-t5-audio-selection/docs/research/P1_T5_AUDIO_PLAYBACK_ENGINE_SELECTION.md)
- 已有 FFmpeg 交叉编译与 `fidelune_probe.c` 实测代码：`codex/p1-t2-libmpv-delivery` 分支 `spikes/p1-t2/tools/build_mpv_ios.sh` 与 `spikes/p1-t2/tools/mpv/fidelune_probe.c`
- 文件管理、四维身份、封面去重缩略图与 CUE 状态机基线：`feat/p1-t3` 分支 [P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t3/docs/verification/P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md) 及 P1-T3 真机验收报告

---

## 12. 阶段交接记录（`P1-T5`）

- **已完成事项**：完成 Fidelune 元数据、专辑封面、本地歌词与 CUE/LOG 解析方案的全面调研、横向对比与架构协同设计，形成可直接提交 `G1` 门禁拍板的最小化成熟组件组合建议，并明确了与既有 `libmpv + FFmpeg` 方案的复用边界及后续实测验证清单。
- **核心选型结论**：正式推荐采用 **「复用既有 `FFmpeg` (`fidelune_probe_track`)（权威音频技术规格）+ 自编译 `TagLib 2.3.2`（MPL-1.1，全 9 格式标签/封面/内嵌歌词）+ `uchardet 0.0.8`（MPL-1.1）& `charset 2.0.1`（Apache-2.0）（跨全链路编码检测与恢复）+ 平台原生硬件缩略图（iOS `ImageIO`）+ 纯 Dart 歌词/CUE/LOG 文本解析层（借鉴/复用 `flutter_lyric`、`dart_cue`、`cambia-core` 规则）」**。
- **遗留待发起人决策点**：
  1. 是否正式批准上述 **零 Rust 工具链、全 MPL-1.1/Apache-2.0/MIT + 复用既有 LGPL `FFmpeg`** 的最小化解析组合方案作为 `G1` 技术定案？
  2. 关于外部歌词与内嵌歌词的关联细则、外部封面与内嵌封面的显示优先级、以及短标签乱码的“同专辑聚合编码探测 + 手动改码”交互，是否确认全部移交 **阶段 2（`G2`）** 与其他产品细则一并冻结？
  3. 关于 CUE 抓轨 `.log` 文件：是否确认 V1.0 定位为 **“结构化提取 EAC(英/中/日)/XLD 核心信息 + 其他日志无乱码原文展示（不做私站防篡改加密验签）”**？
- **下一接续任务**：结合 `P1-T1`、`P1-T2`、`P1-T3` 真机验收证据、`P1-T5` 音频播放选型报告与本报告，汇总完成 **门禁 `G1` 正式技术栈决策文档（`docs/architecture/TECH_STACK_DECISION.md`）**，随后进入阶段 2（`P2-T1`～`P2-T4`）。

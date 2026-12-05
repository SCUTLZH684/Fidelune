# Fidelune P1-T5：跨平台音频播放方案选型调研报告

> **任务编号**：阶段 1 · `P1-T5`（门禁 `G1` 正式音频技术选型输入）  
> **调研日期**：2026-12-05  
> **目标仓库**：`SCUTLZH684/Fidelune`  
> **核心测试基线**：iPhone 17（`iPhone18,3`，iOS `27.2.1`）+ TOPPING DX5 II USB DAC + 本机扬声器  
> **既定约束**：客户端已锁定 Flutter + Dart；iOS 第一优先（绝不为了跨平台牺牲音质）；未来扩展 Android 与 Windows（macOS 不在范围）；纯客户端、无自建后端、个人开发者预算；不自行设计/开发底层音频引擎，而是比较并选定成熟方案。

---

## 执行摘要（一页决策结论）

**如果现在由我负责 Fidelune，我最终选择的音频播放技术方案是：**

> **主选方案：「自编译音频裁剪版 LGPL `libmpv`（从当前 P1-T2 基线 `v0.36.0` 平滑升级至 `v0.42.0+` + LGPL `FFmpeg`）+ 轻量 C 渲染保护门（`fidelune_output.c`）+ 统一薄原生宿主协议层（iOS Swift / 未来 Android Kotlin / Windows C++）+ Flutter 通道桥接」**。  
> **同时彻底放弃 `media_kit` 封装层，并严格保留已在 P1-T2 沉淀的 `AudioPlaybackBackend` 原生协议边界，使底层播放引擎与会话管理、队列调度、锁屏控制、诊断及 Flutter UI 完全解耦。**

### 核心决策理由（按项目三大优先级）

1. **iOS 音质与稳定性拥有唯一完整的真机闭环证据（第一优先级）**：在 iPhone 17 + TOPPING DX5 II 真机上，裁剪版 `libmpv`（Build 20）是**目前唯一走通全链路核心验收**的方案——`11/11` 机内数字自检通过、`7/7` 人工验收标记通过，实测覆盖 **USB DAC 全部 8 档原采样率（44.1 / 48 / 88.2 / 96 / 176.4 / 192 / 352.8 / 384 kHz）**、96 kHz USB 与 44.1 kHz 扬声器真无缝零额外间隙、C 渲染门彻底收敛暂停/拖动/切歌爆音、锁屏双向播控（6 项命令）、热插拔防外放、计时器中断自动恢复以及多格式/坏文件/100 ms 短曲续播。且开源可控，所有底层时序与会话冲突均可直达 C/Obj-C 源码根治，不受闭源黑盒牵制。
2. **Android 与 Windows 后续扩展路径最顺畅且高度复用（第二优先级）**：三端共享同一套 `libmpv` + `FFmpeg` 解码器、容器解复用器、无缝预取队列、格式矩阵以及首版后的 HTTP/HTTPS Range、SMB/WebDAV 网络流缓冲能力；仅在输出后端做薄层平台适配——`mpv 0.42.0+` 在 Windows 原生内置 `ao_wasapi` 独占模式（`audio-exclusive=yes`）与 **原生 DoP 直通（`--audio-spdif=dsd`）**，在 Android 原生新增 **`ao_aaudio`** 并可配合 Android 14+ `AudioManager.setPreferredMixerAttributes(MIXER_BEHAVIOR_BIT_PERFECT)` 实现 USB DAC 原采样率输出。
3. **工程可持续性与个人开发者成本最优（第三优先级）**：`mpv` 与 `FFmpeg` 均为社区长期高频维护的工业级核心项目（`mpv` 于 2025/2026 持续发布 `0.40.0`、`0.42.0`），以 `gpl=false` + LGPL `FFmpeg` 动态框架链接可实现 **€0 授权费**（无论免费开源、个人侧载还是未来合规分发均无授权门槛），避免了 Un4seen `BASS` 商业闭源授权（€275～€1,900）与单作者闭源依赖风险；且 Fidelune 已在 P1-T2 完成了完整的 GitHub Actions macOS 无 Mac 交叉编译、符号核验、LGPL 校验与实库 XCTest 自动化流水线，初始构建门槛已经付清。

### 为何不选次优候选（摘要）

- **不选 `Un4seen BASS` 作为当前主选**：BASS 确为优秀的专业音频库且拥有最成熟的 iOS DoP API，但在 Fidelune 真机实验中，**Build 7 暴露了锁屏组件消失、播中掉频至 44.1/48 kHz、DoP 锁相全阻断、暂停/Seek 爆音与扬声器无缝咔哒**，而修复胶水层的 **Build 8 至今仅通过模拟器 CI，从未在真机完成实测**；同时 BASS 闭源不可修改底层、商业化存在按平台付费（€275～€1,900）及 GPL 冲突。在 V1.0 明确允许 DSD→PCM 明示降级、不承诺原生 iOS DoP 的前提下，不应为了尚未在真机证实的 DoP 去承担闭源黑盒与商业授权风险。*（仅保留为有条件备选：若未来项目明确将“iOS 真机 DoP 点灯”升级为硬性指标，且 BASS Build 8+ 在真机全项通过，可通过 `AudioPlaybackBackend` 协议局部替换 iOS 后端。）*
- **不选 `media_kit` / `mpv_audio_kit`**：`media_kit` 已于 2025 年底进入 Limited Maintenance（Issue #1337），且实测证明其内置原版 `libmpv` 无法解决 iOS 会话抢权与切歌爆音；`mpv_audio_kit` 虽跟进至 `libmpv 0.42.0`，但属单维护者小生态封装，无法提供 Fidelune 所需的 C 渲染门防爆音机制、可控 LGPL 裁剪与 iOS USB 8 档稳态锁频。
- **不选 `SFBAudioEngine`**：仅限 Apple 平台（Android/Windows 零复用）、默认 `SFBAudioPlayerNode` 锁定 `Float32` 管线且零真机验证，且默认 SwiftPM 依赖仍含 LGPL 编解码器（并未免除 LGPL 合规负担）。
- **不选 `FFmpeg + 自研输出` / `Rust Symphonia`**：本质均为从零自研音频播放引擎（违反任务边界、单人维护不可持续），且 `Symphonia` 对 APE 与 DSD/DSF 支持尚不完备。
- **不选 `just_audio` / `LibVLC`**：在 iOS 上无法满足多无损格式、USB DAC 原采样率控制与真无缝要求，第一优先级即淘汰。

### 核心剩余风险（进入阶段 3 前必须闭环）

1. **P0：`libmpv` 升级至 `v0.42.0+` 与 DSD64 实时白噪根因定位**（Build 18 实测 DSD64 实时输出类白噪，Build 19/20 采取安全拦截，导致 T6 按完整标准仍未完全结案）。
2. **P1：第三方语音输入（讯飞输入法）触发 USB 48 kHz 锁死**的同机对照复现与恢复机制核实。
3. **P1：T5 负向中断（原暂停态/中断中手动暂停、真实来电、播放中闹钟）与 T7 短曲队列二次复测**。
4. **P2：蓝牙 A2DP 路由、4 小时混合长播耐久、操作响应分位延迟、TOPPING DX5 II 固件版本核对**，以及**无外部数字采集前的“非端到端 Bit-Perfect”诚实宣传边界**。

---

## 1. 研究背景、评估原则与证据分级标准

### 1.1 项目既定上下文（尊重已有决策，不扩大 V1.0 范围）

根据仓库已有归档文档 [V1_SCOPE_MATRIX.md](../specs/V1_SCOPE_MATRIX.md)、[QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md)、[TECH_STACK_COMPARISON.md](TECH_STACK_COMPARISON.md) 与 [PROJECT_PLAN.md](../../PROJECT_PLAN.md)，本次选型严格锚定以下既定边界：

- **客户端框架已定案**：Flutter + Dart（当前验证基线 Flutter `3.44.0` / Dart `3.12.0`），音频解码、PCM/DSD 管线、系统会话与外设控制全部留在原生侧，Dart 层仅传递控制指令、状态与信号链路快照。
- **平台优先级**：**iOS（iPhone）第一优先**；Android 与 Windows 归入首版后扩展（C 类）；macOS 明确排除（D 类）。
- **V1.0 音频能力范围**：
  - 路由：有线（含 USB DAC，基准硬件为 **iPhone 17 + TOPPING DX5 II**）、本机扬声器、系统协商蓝牙；AirPlay 等 Wi-Fi 音频输出及额外 DAC 专项独占协议已延后。
  - 音质红线：默认忠于源规格，**禁止应用层主动重采样、降低有效位深、更改声道布局，严禁加入 EQ、响度归一化、混响等非必要信号处理**（D 类排除项）。
  - 切换体验：兼容规格曲目自动过渡实现 **0 额外间隙、不丢样**；跨规格允许必要的硬件重配置间隔，但**质量优先、绝不以重采样换无缝**；启停、暂停、拖动进度（Seek）、切歌及中断恢复不得产生应用造成的爆音。
  - 目标格式：FLAC、ALAC、WAV（16/24-bit）、DSF（DSD64/128）、常见无损（WavPack、APE）及常见有损（MP3、AAC、Opus）。对 DSF 明确口径：**若无法证实原生 DSD / DoP，允许解码为 PCM 并明示转换，严禁伪标为原生/Bit-Perfect DSD**。
  - 音频链路（Signal Path）展示：必须严格区分「音源解析规格」「引擎输出规格」「iOS 会话实读规格」与「物理外设不可读字段」，禁止用偏好值或音源值冒充实际输出。
- **开发与分发条件**：个人开发者在 Windows 宿主上通过 GitHub Actions macOS Runner 构建未签名 IPA + 免费 Apple ID（Sideloadly）侧载验证；预算敏感，同时需前瞻评估未来若开源发布或上架 App Store 时的许可证合规成本。

### 1.2 证据分级标准（贯穿全文）

为防止将“官方文档宣称”或“理论可行”混同为“已验证能力”，本文对所有关键技术结论统一标注四级证据标签：

| 证据标签 | 含义与判定门槛 |
| --- | --- |
| **`[官方明确支持]`** | 来源于项目官方文档、正式 Release Notes、源码实现或官方许可协议原文，可溯源核查。 |
| **`[项目实测通过]`** | 已在 Fidelune 的 CI 自动化实库测试或 **iPhone 17 + TOPPING DX5 II 真机**上回收日志与报告并验证通过（文中严格区分「离线/模拟器 CI 通过」与「真机物理硬件通过」）。 |
| **`[理论可行/未实测]`** | 结合源码与平台 API 可确认具备实现路径，但尚未在 Fidelune 目标硬件（iPhone 17 + DX5 II）上完成物理实测。 |
| **`[存在限制/无法保证]`** | 受限于操作系统架构、硬件驱动、闭源黑盒、协议条款，或在 Fidelune 真机实验中已观测到失败/拦截。 |

---

## 2. 候选方案全景与技术架构

本次调研拒绝“预设已有方案胜出”，全面覆盖了当前跨平台与 iOS 高保真音频领域 7 条代表性成熟技术路线：

### 2.1 统一上层解耦架构（Fidelune P1-T2 已沉淀的通用骨架）

在评估具体播放内核之前，必须指出 P1-T2 在 `libmpv` 与 `BASS` 两套实验分支中共同验证了一项极具价值的架构共识：**无论底层播放库选用谁，都不应让第三方 Flutter 插件直接接管全部系统状态**。最稳健的架构是保留薄原生宿主层，通过统一的 `AudioPlaybackBackend` 协议隔离底层引擎：

```mermaid
flowchart TD
    UI["Flutter / Dart UI & 业务层\n(曲库 / 播放页 / Signal Path / 播放模式)"]
    GW["AudioEngineGateway\n(MethodChannel + EventChannel / Pigeon)"]
    
    subgraph NativeHost["各平台薄原生宿主层 (iOS Swift / Android Kotlin / Windows C++)"]
        QC["PlaybackQueueCoordinator\n(队列编排 / 同规格无缝预检 / 坏文件熔断)"]
        SM["Session & Route Manager\n(iOS AVAudioSession / Android AudioManager / Win WASAPI)"]
        NP["OS Media Controls\n(iOS NowPlaying / Android MediaSession / Win SMTC)"]
        LG["Diagnostics & SignalPath\n(分层链路观测与脱敏日志)"]
        PROTO["AudioPlaybackBackend 协议接口\n(load / enqueueGapless / play / pause / seek / stop / snapshot)"]
    end

    BE["可替换的成熟音频播放内核\n(候选 A: 裁剪版 libmpv / 候选 B: Un4seen BASS / 候选 C: SFBAudioEngine 等)"]

    UI <--> GW
    GW <--> QC
    QC <--> SM
    QC <--> NP
    QC <--> LG
    QC <--> PROTO
    PROTO <--> BE
```

### 2.2 七大候选方案架构总览

| 方案编号 | 候选方案 | 核心技术栈与架构层级 | 跨平台覆盖模型 | Fidelune P1-T2 参与情况 |
| --- | --- | --- | --- | --- |
| **方案 A1** | **自编译音频裁剪版 LGPL `libmpv` + 薄原生宿主 + C 渲染门** | LGPL `libmpv` + LGPL `FFmpeg` 动态库（移除视频/字幕/Lua）+ 轻量 C 渲染门（`fidelune_output.c`）+ Swift/Kotlin/C++ 直连 C API | **三端同核不同 AO**：iOS `ao_audiounit`（经补丁交出会话权）、Android `ao_aaudio`/`ao_audiotrack`、Windows `ao_wasapi` | **深度真机实测**（Build 18/19/20，`codex/p1-t2-libmpv-delivery`） |
| **方案 A2** | **现成 Flutter `libmpv` 插件（`media_kit` / `mpv_audio_kit`）** | Flutter 插件封装上游预编译 `libmpv` 二进制，由 Dart 通过 FFI 或平台通道直接调用 | 三端由插件打包分发（`media_kit` / `mpv_audio_kit` 均宣称支持 iOS/Android/Windows） | **`media_kit` 深度真机实测**（Build 4/7/8，`codex/p1-t2`）；`mpv_audio_kit` 仅外部调研 |
| **方案 B** | **Un4seen `BASS` 商业闭源音频生态 + 薄原生宿主** | 官方预编译动态库 `BASS` + `BASSmix` + `BASSDSD` + 5 解码插件（FLAC/WV/APE/Opus/系统 ALAC）+ Windows `BASSWASAPI` | **三端同核**：官方分别提供 iOS XCFramework、Android `.so`、Windows `.dll` | **深度真机实测 Build 6/7 + 仅 CI 核验 Build 8**（`feat/p1-t2-bass`） |
| **方案 C** | **`SFBAudioEngine`（iOS）+ 异构跨平台后端** | iOS 侧使用 SwiftPM 接入 `SFBAudioEngine`（`SFBAudioPlayer` / `AVAudioEngine` / `SFBDoPDecoder`）；Android 需另选 `Media3`/`Oboe`/`libmpv`，Windows 需另选 `libmpv`/`BASS`/`WASAPI` | **仅 Apple 平台**（iOS/macOS/tvOS），Android/Windows 零复用 | 未上真机实测（仅源码与文档调研） |
| **方案 D** | **`FFmpeg` 解码 + 各平台自研原生输出后端** | 仅复用 `libavformat`/`libavcodec` 解码，自主实现环形缓冲、无缝队列、防爆音斜坡、DoP 打包与 `AURemoteIO`/`AudioTrack`/`WASAPI` 驱动 | 仅复用解码库，播放控制与输出引擎需三端自研 | 未立项（触及“自研引擎”红线） |
| **方案 E** | **纯 Rust 音频栈（`Symphonia` + 原生输出 + `flutter_rust_bridge`）** | Rust `Symphonia` 解复用/解码 + `cpal` 或平台原生音频 API + 自主实现播放状态机/无缝缓冲/DoP + Dart FFI 桥接 | Rust 逻辑跨三端，音频输出与系统会话仍须各端适配 | 未立项（仅外部调研） |
| **方案 F** | **通用高层/多媒体封装（`just_audio` / `LibVLC`）** | `just_audio` 在 iOS 封装 `AVPlayer`、Android 封装 `ExoPlayer`、Windows 靠社区后端；`LibVLC` 封装完整 VLC 多媒体管线 | 跨平台，但偏向常规流媒体/视频播放场景 | 未立项（按架构分析直接排除） |

---

## 3. iOS 音频能力与实际限制深度对比

### 3.1 评估前必须明确的 iOS 平台硬边界（所有方案共同面对）

无论采用哪款音频引擎，只要运行在非越狱 iPhone 上通过公开 SDK 与 USB Audio Class 2.0（UAC2）DAC 通信，都无法绕过以下 **6 条平台级硬限制**：

1. **无硬件独占模式与 Native DSD** `[官方明确支持 / 存在限制]`：iOS CoreAudio 不像 Windows WASAPI Exclusive 或 ASIO 那样提供应用级硬件独占通道，也没有公开的 Raw/Native DSD 音频流格式；所有输出均经由 `AVAudioSession` 与系统 `AURemoteIO` 音频单元路由至 USB 驱动，硬件 DSD 只能尝试经由 PCM 通道走 **DoP（DSD over PCM）** 封装。
2. **`AVAudioSession.setPreferredSampleRate` 仅为“偏好请求”** `[官方明确支持 / 项目实测通过]`：Apple 官方文档（[QA1631](https://developer.apple.com/library/archive/qa/qa1631/_index.html)）明确定义采样率设置为偏好请求而非强制命令；需在独占 `.playback`（严禁混入 `.mixWithOthers`）会话下请求，且 USB DAC 切换硬件时钟存在显著锁相延迟（Fidelune 在 DX5 II 上实测跨频切换耗时约 `250～1000 ms`），必须以激活后读回的 `AVAudioSession.sampleRate` 与外设面板显示交叉核验。
3. **有效位深上限与无物理读回接口** `[存在限制/无法保证]`：iOS `AVAudioSession` 公开 API **无法枚举外接 USB DAC 支持的采样率列表**（必须逐档试探），也**无法回读最终通过 USB 线缆送达 DAC 的物理有效位深、是否存在底层隐式限幅/抖动（dither）或 DAC 是否成功锁定 DSD**。行业实测普遍确认 iOS UAC2 输出有效位深上限为 24-bit；在没有独立外部数字采集设备（如 SPDIF/USB 环回捕获并逐样值比对）之前，任何 App 均不能仅凭“DAC 屏幕显示采样率一致”而宣称“端到端物理 Bit-Perfect”。
4. **iOS「连接到耳机」分类与非 100% 系统音量对 DoP 的致命破坏** `[官方机制 / 行业实测 / 存在限制]`：当 iOS 将 USB DAC 识别为「耳机」或启用耳机安全限幅、或系统输出音量低于 100% 时，系统级 DSP 会对 PCM 样本做数字缩放或限幅，直接破坏 DoP 的 `0x05`/`0xFA` 交替标记字节与 1-bit 载荷，导致 DAC 将原始 DSD 位流误判为全幅 PCM 并瞬间爆发出刺耳高能量白噪（听力与设备高危风险）。用户在 iOS 系统设置中必须手动将外设归类为「其他设备」且保持系统音量 100%。
5. **跨规格切换与部分 DAC 硬件自身脉冲** `[项目实测通过 / 存在限制]`：TOPPING 官方曾针对 DX5 II 发布 [V2.58 固件更新](https://toppingaudio.com/download/dx5-ii-version-v2-58-firmware-update)专门修复 USB PCM 改变采样率及恢复播放时的硬件爆音。Fidelune Build 19 真机试听中发起人也明确观察到，DX5 II 在启停边界存在极轻微硬件脉冲，与同机运行 Apple Music 和 Qobuz 的表现接近。
6. **第三方输入法等系统音频会话抢占风险** `[项目实测观测 / 存在限制]`：Fidelune 在 Build 18 与 Build 20 真机测试中均观测到使用讯飞输入法语音输入后，出现过音频会话中断未下发 `ended` 通知或 USB 锁死在 `48 kHz` 的异常（详见第 7 节）。

### 3.2 各候选方案在 iOS 核心维度上的逐项对比

| 评估维度 | 方案 A1：自编译裁剪 LGPL `libmpv` + C 渲染门 | 方案 A2：`media_kit` / `mpv_audio_kit` | 方案 B：Un4seen `BASS` 生态 | 方案 C：`SFBAudioEngine` | 方案 D/E：`FFmpeg` 自研 / Rust `Symphonia` | 方案 F：`just_audio` / `LibVLC` |
| --- | --- | --- | --- | --- | --- | --- |
| **应用层零主动重采样 & 24-bit 保真** | `[项目实测通过]` 关 ReplayGain/增益，s16/s32 整数容器直出；Build 4/18/20 离线 `ao=pcm` 证实 24-bit LSB 逐样值一致 | `media_kit` `[项目实测通过]` 解码层 24-bit 一致，但默认配置与会话失配致系统重采样；`mpv_audio_kit` `[理论可行/未实测]` | `[项目实测通过]` Build 7 机内实证 `BASSFLAC` + `BASSmix` Float32 还原 48k/192k 24-bit SHA-256 零误差（Float32 尾数 24-bit 无损容纳 24-bit 整数） | `[官方明确支持 / 存在限制]` `SFBAudioPlayerNode` 强制使用非交错 `Float32` 接入 `AVAudioEngine` 图，无法直出整数 PCM；未上真机核验 | `[理论可行/未实测]` 需全自研渲染管线，无真机数据 | `[存在限制/无法保证]` `just_audio` 走 `AVPlayer` 无控制权；`LibVLC` 缺乏原生采样率锁定 |
| **USB DAC 8 档原采样率（44.1～384 kHz）** | `[项目实测通过]` **Build 19/20 真机 8/8 档全匹配**（含 352.8 & 384 kHz），T3 96 kHz 全程零掉频；*早段存在一次 48 kHz 锁死异常待复测* | `media_kit` `[存在限制]` 原版 `ao_audiounit.m` 不调 `setPreferredSampleRate`，实测全锁 48 kHz；`mpv_audio_kit` 未见真机 USB 8 档实证 | `[项目实测部分通过]` Build 7 D1 7 档匹配 14/14（缺 352.8 kHz），但因默认 `.mixWithOthers` 导致后段 D2/R1/R3 掉回 44.1/48 kHz；Build 8 已修代码但 `[理论可行/未实测]` | `[理论可行/未实测]` 引擎本身不替你管 USB 会话，仍需完整复用 Fidelune 的 `DacSessionManager` | `[理论可行/未实测]` 仍需自建全套会话协商 | `[存在限制/无法保证]` `AVPlayer` / `LibVLC` 不支持每曲动态重协商 USB DAC 硬件采样率 |
| **切歌 / 暂停 / Seek 防爆音** | `[项目实测通过]` C 渲染门 8 ms 线性斜坡 + 80 ms 静音预渲染 + 排空确认；Build 19/20 真机扬声器与 USB 均已通过（仅留 DX5 II 极微硬件脉冲） | `media_kit` `[存在限制]` Build 7/8 实测开 `audio-stream-silence=yes` 仍必爆音，无法在不改 C 源码下根治；`mpv_audio_kit` 无渲染门实证 | `[存在限制 -> 待复测]` Build 7 暂停/Seek 爆音（因 `NORAMP=1` + 15ms 过短 + `seek()` 时序反写）；Build 8 已改 `NORAMP=2` + 20ms 淡出，**真机未复测** | `[存在限制/未实测]` `SFBAudioPlayer` 无专门针对 `AURemoteIO` 停启/切频瞬态的实测防爆音保障 | `[理论可行/未实测]` 需完全自研淡入淡出与排空门控 | `[存在限制]` `LibVLC` 切轨/Seek 易出现瞬态中断 |
| **同规格无缝播放（0 额外间隙）** | `[项目实测通过]` 离线 44.1k/96k 0 帧差；Build 20 真机扬声器 44.1k 与 USB DAC 96k 接缝均通过，非预期静音计数 = 0 | `media_kit` `[项目实测通过]` 离线与扬声器 44.1k 无缝通过（但跨规格设 `yes` 会锁死采样率重采样） | `[部分通过 / 待复测]` 离线 `BASS_MIXER_QUEUE` 44.1k/96k 0 帧差；**但 Build 7 真机扬声器实时无缝出现咔哒声**，Build 8 修复后真机未复测 | `[官方明确支持 / 未实测]` `SFBAudioPlayer` 原生支持同格式无缝入队与异格式重配音频图，未在真机测过听感 | `Symphonia` 仅提供解码裁剪元数据，播放队列需自研 | `LibVLC` 移动端样本级无缝历史薄弱；`just_audio` 仅有限格式支持 |
| **后台、锁屏播控、热插拔与中断恢复** | `[项目实测通过]` Build 20 T4（6 项远程命令 @96/192kHz）、T5（拔线防外放、插回手动续播、计时器自动恢复）均真机通过；*负向中断待补测* | `media_kit` 需外挂 `audio_service`，且底层会话与引擎易冲突；`mpv_audio_kit` `[官方明确支持]` 内置 Now Playing，但未做真机热插拔锁频检验 | `[部分失败 -> 待复测]` Build 7 拔线防外放通过，但因未设 `BASS_CONFIG_IOS_SESSION=0` 致 **R2 锁屏组件完全消失**；Build 8 已修但真机未复测 | `[理论可行/未实测]` 与原生 `AVAudioSession` 无内部覆写冲突，但锁屏/热插拔/中断状态机仍由宿主实现 | 全部由宿主自行实现 | `just_audio` 配合 `audio_service` 锁屏成熟，但音质已淘汰 |
| **PCM 全格式支持** | `[项目实测通过]` FLAC/ALAC/WAV/WV/APE/Opus/MP3/AAC 全覆盖，坏文件/截断文件安全跳过 | `[官方明确支持]` 同 FFmpeg 生态 | `[项目实测通过]` 28 首全格式通过（需同时随包维护 7 个 `.framework` 插件） | `[官方明确支持]` FLAC/ALAC/WAV/WV/APE/Opus/MP3/AAC 均有封装，但部分编解码拉入 LGPL/特殊许可依赖 | `Symphonia` `[存在限制]` 缺少成熟原生 APE 解码器 | `just_audio` `[存在限制]` iOS `AVPlayer` 原生不支持 WV/APE/Opus/DSF |
| **DSD 与 DoP 支持** | `[部分通过 / 存在限制]` **无 iOS DoP**（安全拦截）；DSD128 → 176.4 kHz PCM 真机通过；**DSD64 实时 PCM 在 Build 18 出现白噪，当前拦截待查（P0 遗留项）** | `media_kit` `[存在限制]` 无 DoP（预封装 DoP 实测左耳尖声）；`mpv_audio_kit` 虽用 `mpv 0.42`，但 iOS `ao_audiounit` DoP 无实测证据 | `[离线通过 / 真机未证]` `BASSDSD` 机内验证 DSD64/128 DoP 标记 0 错误；**Build 7 因锁频失败从未发出 DoP，Build 8 未上真机，DX5 II 能否点灯仍属未知** | `[官方明确支持 / 未实测]` 含 `SFBDoPDecoder` 与 `SFBDSDPCMDecoder`，但 `AVAudioEngine` Float32 混音器极易破坏 DoP，须绕过混音且未上真机 | 需自研 DSD 拆包、低通滤波转 PCM 与 DoP 护帧 | `[存在限制]` `just_audio` 不支持 DSF；`LibVLC` 仅软解 PCM 无 DoP |

---

## 4. Android 与 Windows 后续扩展能力比较

按选型原则二，Fidelune 明确**允许不同平台采用不同的原生输出后端，不强求底层完全一致，但希望最大化复用解码、格式支持、播放状态机与未来网络/缓存逻辑**。

### 4.1 Windows 扩展能力（面向桌面高保真与 WASAPI 独占）

| 维度 | 方案 A1：裁剪版 `libmpv`（`v0.42.0+`） | 方案 B：Un4seen `BASS` + `BASSWASAPI` | 方案 C：`SFBAudioEngine` | 方案 F：`just_audio` / `LibVLC` |
| --- | --- | --- | --- | --- |
| **Bit-Perfect 输出** | `[官方明确支持]` 内置 `ao=wasapi` + `audio-exclusive=yes`，直接绕过 Windows 混音器按源采样率输出 | `[官方明确支持]` 官方 `BASSWASAPI` 附加组件支持共享/独占与事件驱动模式；另有 `BASSASIO` | `[存在限制]` **不支持 Windows**，须彻底另选第二套引擎 | `just_audio` Windows 依赖社区后端（如 `just_audio_media_kit`），本身无统一内核 |
| **Windows DSD / DoP** | `[官方明确支持]` **`mpv 0.42.0` 已正式合入 `--audio-spdif=dsd`**，配合 `ao=wasapi` 独占模式可向兼容 DAC 原生透传 DoP（176.4/352.8 kHz） | `[官方明确支持]` `BASSDSD` + `BASSWASAPI` / `BASSASIO` 原生支持 DoP 与 ASIO Native DSD（MusicBee/AIMP 成熟先例） | 不支持 | 不支持原生 DoP |
| **桌面系统集成** | Windows C++ 宿主对接 SMTC（System Media Transport Controls）+ `libmpv.dll` 动态链接 | Windows C++/C# 宿主对接 SMTC + `bass.dll` 等多 DLL | 无复用 | `LibVLC` 需额外适配 |
| **首版后扩展（SMB / WebDAV / HTTP Range）** | `[官方明确支持]` `FFmpeg` + `mpv 0.42` 新增 `libcurl`（HTTP/2、HTTP/3）原生支持字节范围渐进缓冲与自定义请求头 | `[存在限制]` BASS 仅基础 HTTP 流，SMB/WebDAV/自定义 Range 缓存需通过 `BASS_FILEPROCS` 自行实现 | 无复用 | `LibVLC` 支持网络协议，但高保真控制弱 |

### 4.2 Android 扩展能力（面向 USB DAC 与 Android 14+ 位精确音频）

| 维度 | 方案 A1：裁剪版 `libmpv`（`v0.42.0+`） | 方案 B：Un4seen `BASS` Android | 方案 C：`SFBAudioEngine` | 方案 F：`just_audio`（`Media3/ExoPlayer`） |
| --- | --- | --- | --- | --- |
| **原生音频输出后端** | `[官方明确支持]` **`mpv 0.42.0` 已新增原生 `ao_aaudio` 后端**，并保留 `ao_audiotrack` / `ao_opensles` | `[官方明确支持]` Android 8.1+ 默认使用 AAudio（`BASS_CONFIG_ANDROID_AAUDIO`），支持 `BASS_DEVICE_AUDIOTRACK` 与 `BASS_DEVICE_FREQ` | `[存在限制]` **不支持 Android**，须彻底另选第三套引擎 | Android 底层基于 `Media3 / ExoPlayer`（`AudioTrack`），但解码需额外挂 FFmpeg 扩展才能覆盖 APE/WV/DSF |
| **Android 14+ USB DAC Bit-Perfect** | `[理论可行/未实测]` Android 14（API 34+）起系统提供 `AudioManager.setPreferredMixerAttributes()` + `MIXER_BEHAVIOR_BIT_PERFECT`（绕过 AudioFlinger 混音与重采样，需设备 AIDL HAL 支持 `AUDIO_OUTPUT_FLAG_BIT_PERFECT`）。在 Kotlin 宿主层配置该属性并匹配 `ao_audiotrack` 即可衔接 | `[理论可行/未实测]` BASS 并不会自动启用 Android 14 的 `MIXER_BEHAVIOR_BIT_PERFECT`，同样需要 Kotlin/Java 层手动调用 `AudioManager.setPreferredMixerAttributes()` 并配合 `BASS_DEVICE_AUDIOTRACK` / `BASS_DEVICE_FREQ` | 不支持 | 同样需自定义 `AudioSink` + `setPreferredMixerAttributes()`，且与 iOS/Windows 无法复用同一播放内核 |
| **OEM 碎片化现实限制** | `[存在限制/无法保证]` Android 14+ 系统级 Bit-Perfect 依赖手机厂商 HAL 实现（Pixel 8/9+ 等较稳，部分 OEM 机型会静默回退）；若未来追求全机型绕过 Android 混音，所有方案均需另行评估用户态 USB 驱动（属首版后 C 类，不预设过度设计） | 同左，BASS 本身不包含用户态自定义 USB 驱动（不像 UAPP） | 不适用 | 同左 |

### 4.3 跨三端演进架构示意（推荐路线）

```mermaid
flowchart LR
    subgraph Shared["三端 100% 共享层"]
        Dart["Flutter UI / 曲库 / 播放状态机 / SignalPath 模型"]
        Core["同版本 LGPL libmpv (v0.42+) + LGPL FFmpeg\n(全格式解码 / 无缝预取队列 / 网络 Range 缓存)"]
    end

    subgraph iOS["iOS 原生薄壳 (V1.0 优先)"]
        iHost["Swift DacSessionManager + NowPlaying"]
        iOut["ao_audiounit (去会话覆写补丁) + C 渲染保护门"]
    end

    subgraph Win["Windows 原生薄壳 (首版后)"]
        wHost["C++ DeviceManager + SMTC"]
        wOut["ao_wasapi (Exclusive 独占 + --audio-spdif=dsd DoP)"]
    end

    subgraph And["Android 原生薄壳 (首版后)"]
        aHost["Kotlin AudioManager (API 34+ BIT_PERFECT) + MediaSession"]
        aOut["ao_aaudio / ao_audiotrack"]
    end

    Dart --> iHost --> iOut --> Core
    Dart --> wHost --> wOut --> Core
    Dart --> aHost --> aOut --> Core
```

---

## 5. 与 Flutter + Dart 的集成兼容性分析

### 5.1 为何必须采用“薄原生宿主 + 协议通道”，而非直接 Dart FFI 或黑盒插件

1. **严禁逐采样跨 Flutter 通道传输**：Flutter 官方架构与 Fidelune [TECH_STACK_COMPARISON.md](TECH_STACK_COMPARISON.md#1-客户端框架) 均已明确，高采样率音频（如 384 kHz / 24-bit 立体声约 18.4 Mbps 原始 PCM 流）必须在原生 C/Swift/Kotlin 线程内直通音频回调，Dart 侧仅通过轻量异步通道收发播放指令、队列变更、进度心跳（如 200 ms 节流）与链路快照。
2. **原生 Swift 宿主显著优于直接 Dart FFI**：
   - iOS 的 `AVAudioSession` 路由/中断通知、`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter` 主线程约束、以及热插拔瞬间在通知线程同步关闭渲染门（防止扬声器漏声）都属于强耦合 Apple 原生运行时的操作。
   - 若通过 Dart FFI 直接从 Dart Isolate 驱动 C 播放库，一旦遇到锁屏后台挂起、系统中断或热插拔并发，Dart Isolate 调度延迟与 FFI 跨线程回调极易引发竞态或闪退。
   - P1-T2 的 `libmpv` Build 18–20 与 `BASS` Build 6–8 均采用 **Swift 原生串行调度层 + Flutter `MethodChannel`/`EventChannel`（正式版建议升级为类型安全的 `Pigeon`）**，已在 iPhone 17 真机验证 0 崩溃、锁屏与热插拔毫秒级响应。
3. **无 Mac 云构建与免费侧载兼容性** `[项目实测通过]`：
   - **裁剪版 `libmpv`**：已在 GitHub Actions `macos-15`（Xcode 26.3、Flutter 3.44.0）完整跑通 `FFmpeg` + `libmpv` 的 `ios-arm64`（真机）与 `ios-arm64-simulator`（模拟器）双切片交叉编译、缓存、静态合入动态 `Mpv.framework`、导出符号检查、LGPL 许可随包校验、模拟器实库 XCTest 与 Sideloadly 个人免费签名侧载（桌面 IPA 约 `31.1 MB`，Build 18/19/20 全部实测正常启动运行）。
   - **Un4seen `BASS`**：亦已跑通 7 个官方动态 `XCFramework` 按 SHA-256 拉取校验、Xcode 嵌入链接与 Sideloadly 递归重签（Build 7 真机 28.6 分钟 0 崩溃，IPA 约 `19.4～23.6 MB`）。
   - **`SFBAudioEngine`**：通过 SwiftPM 接入，需注意 Flutter 3.44 在 iOS 上 CocoaPods 与 SwiftPM 混用及多个 C/C++ 子仓库编译耗时，尚无 Fidelune CI 实测数据。

---

## 6. 维护状况、开源协议、商业授权费用与工程成本

### 6.1 上游活跃度与维护健康度（截至 2026 年核查）

| 组件/项目 | 最新版本与活跃度（外部核查） | 维护团队与总线因子（Bus Factor） | 长期可持续性评价 |
| --- | --- | --- | --- |
| **`mpv` (`libmpv`)** | `[官方明确支持]` 持续高频维护：`v0.40.0`（2025-03-30）、`v0.42.0`（2026，新增 `ao_aaudio`、DoP `--audio-spdif=dsd`、`libcurl`）、向 `v0.43.0` 演进 | 大型全球开源社区核心维护，极高总线因子 | **极高** |
| **`FFmpeg`** | `[官方明确支持]` 持续高频维护（6.x / 7.x / 8.x 长期迭代） | 音视频领域基础设施级开源社区 | **极高** |
| **`media_kit`** | `[存在限制]` pub.dev 停留在 `1.2.6`；核心维护者 `alexmercerind` 于 2025 年底在 GitHub Issue #1337 正式标为 **Limited Maintenance**，对新 Flutter / SwiftPM 适配滞后 | 个人主力维护者收缩投入，社区 PR 积压 | **较低（不建议作为核心依赖）** |
| **`mpv_audio_kit`** | `[官方明确支持]` pub.dev `0.7.2`～`0.8.0`，已跟进 `libmpv v0.42.0+` | 新兴单维护者社区包，生态与长期存续尚待时间检验 | **中低（黑盒预编译+单人风险）** |
| **Un4seen `BASS`** | `[官方明确支持]` 2025–2026 保持稳定维护（实测 iOS `BASS 2.4.18.3`、`BASSmix 2.4.13.1`、`BASSDSD 2.4.2`），官方论坛响应及时 | **高度依赖创始人 Ian Luck（Un4seen Developments）个人/极小团队**，完全闭源 | **中等（质量稳健但存在闭源单点依赖）** |
| **`SFBAudioEngine`** | `[官方明确支持]` 持续迭代（`0.15.0+`），支持 SwiftPM 与 iOS 15+ | 个人作者 Stephen Booth（`sbooth`）主导，开源 MIT 可 Fork | **中高（仅限 Apple 生态）** |
| **`Symphonia` (Rust)** | 开源社区活跃维护（`0.5.x`），但属解码库而非完整播放引擎 | 开源社区 | **中（定位不匹配整套播放引擎需求）** |

### 6.2 开源协议、商业授权与个人开发者实际费用核实

本节逐项核对了官方许可条款与实际定价（以个人开发者预算与未来可能的分发形态——**① 个人/小范围免费侧载、② 开源免费分发、③ 未来闭源收费上架 App Store / Windows / Android**——分场景核算）：

| 候选方案 | 核心许可证 | 个人非盈利 / 免费侧载费用 | 未来若收费/含内购/含广告的授权费用 | 关键合规与法律约束 |
| --- | --- | --- | --- | --- |
| **方案 A1：裁剪版 LGPL `libmpv` + LGPL `FFmpeg`** | **LGPLv2.1+**（`mpv` 启用 `gpl=false`；`FFmpeg` 禁用 `--enable-gpl` / `--enable-nonfree` / `--enable-version3`） | **€0** | **€0（永久免授权费）** | 1. **开源或免费侧载**：动态链接 `Mpv.framework` 并在仓库公开对应源码、补丁与构建脚本，合规成本几乎为零。<br>2. **若未来闭源上架 App Store**：因 iOS 签名限制，业内标准 LGPL 合规做法为：① 保持动态 `.framework`；② 应用内展示 LGPL 声明与源码获取地址；③ 公开修改后的 `libmpv`/`FFmpeg` 源码与构建脚本；④ 按需向索取者提供主程序未链接目标文件（`.o`）及重链接说明（用户可自行重签侧载）；⑤ 核查目标分发地区的编解码专利（如 AAC/MP3，其中 MP3 核心专利已过期，iOS 系统自带 AAC 解码器）。 |
| **方案 B：Un4seen `BASS` 生态** | **闭源商业专有许可**（官方插件如 `BASSmix`/`BASSDSD`/`BASSFLAC`/`BASSWASAPI` 随核心 BASS 授权覆盖，无需单独另买插件授权） | **€0**（前提：非商业实体且**零收入**——无售价、无内购、无广告） | **按平台收费（一次性、免版税）：**<br>• **Shareware 授权**：首平台 **€125**，每增加一个平台享 **40% 折扣（€75）** → 仅 iOS **€125**；iOS + Android + Windows 三端合计 **€275**。*硬性限制：仅限个人开发者，非试用付费 App 售价或年订阅 ≤ €10（试用版 ≤ €40）。*<br>• **Single Commercial 授权**（单款商业产品、无售价限制或公司主体）：iOS **€475**、Android **€475**、Windows **€950**（官方规则注明 iOS/Android 特价不叠加 40% 多端折扣，三端最高 **€1,900**）。<br>• **Unlimited Commercial**：**€3,450**。 | 1. **严禁与纯 GPLv2/v3 代码混用**（项目若引入 GPL 依赖将产生协议冲突）。<br>2. 不可将商业闭源二进制直接提交至公开 Git 仓库（Fidelune 已有构建期拉取隔离，合规良好）。<br>3. 一旦未来加入极小额赞赏/买断/去广告/Pro 功能即触发付费授权。 |
| **方案 C：`SFBAudioEngine`** | 核心 **MIT**，但默认完整 SwiftPM 依赖包含 **LGPL 组件**（`libsndfile`、`mpg123`、`libtta-cpp`、`lame` 等）及 `CXXMonkeysAudio` 许可 | **€0** | **€0** | **常见误区纠正**：使用 `SFBAudioEngine` 完整包**并不能免除 LGPL 合规义务**——官方明确提示默认配置下须动态链接 LGPL 组件，或手动裁剪掉 LGPL 解码器。 |
| **方案 A2：`mpv_audio_kit`** | Dart 封装层 **BSD-3-Clause**，底层二进制仍受 `libmpv`/`FFmpeg` 的 **LGPL/GPL** 约束 | **€0** | **€0** | 若上游预编译二进制意外开启 GPL/nonfree 选项，将导致分发违规，使用方必须自行审计上游构建脚本。 |

> **费用与预算结论**：对个人开发者而言，只要严格停留在非盈利免费阶段，BASS 与 LGPL `libmpv` 均为 €0；但如果考虑长期生命力（例如未来开放小额买断/赞助覆盖 Apple 开发者账号 $99/年成本，或完全开源社区化），LGPL `libmpv` 保持 **€0 费用且兼容开源生态**，而 BASS 需要支付 €125～€275（Shareware）甚至 €475～€1,900（Commercial）且与 GPL 互斥。

### 6.3 工程实施与长期维护成本对比

| 成本维度 | 方案 A1：裁剪版 LGPL `libmpv` | 方案 B：Un4seen `BASS` | 方案 C：`SFBAudioEngine` + 异构后端 |
| --- | --- | --- | --- |
| **初期搭建成本** | 中高（需维护 `build_mpv_ios.sh` 与 3 个小补丁 + C 渲染门），**但 Fidelune 已在 P1-T2 全量建成并跑通 CI，沉没成本已消化** | 低（CI 直接下载官方预编译 XCFramework） | 高（iOS 需从零接入验证，且未来 Android/Windows 需另建两套引擎） |
| **日常与升级维护成本** | **可控**：锁定稳定版 Commit（如升级一次至 `v0.42.0+` 后长期冻结），仅在跨大版本时 Rebase 3 个轻量补丁（总改动聚焦 `ao_audiounit.m` 与去字幕桩函数） | **表面低、遇坑极高**：常规小版本替换二进制即可；但一旦遇到 iOS 大版本（如 iOS 27/28）CoreAudio 变更或接缝咔哒等底层的隐蔽缺陷，**无法阅读或修改 BASS 源码**，只能等待 Un4seen 论坛排期 | **三端总成本最高**：需维护 2～3 套完全不同的解码/播放/无缝/缓冲架构与三套缺陷库 |
| **CI 构建耗时与包体** | 启用 GitHub Actions 缓存后复用预编译 `Mpv.framework`；Build 19/20 完整测试 IPA（含 33 首高码率夹具）约 `31.1 MB`（剔除测试音源后应用本体显著更小） | 无需编译原生引擎；Build 8 完整测试 IPA（含 32 首夹具）约 `23.6 MB` | 需在 CI 编译 SwiftPM 多套 C/C++ 编解码子包，且仅覆盖 iOS |

---

## 7. 结合 Fidelune P1-T2 真机实验的证据分析

Fidelune 在 P1-T2 阶段已经投入了极高密度的工程实测（跨越 `codex/p1-t2`、`feat/p1-t2-bass`、`codex/p1-t2-libmpv-delivery` 三个分支、累计超过 20 次云构建与多轮 iPhone 17 + TOPPING DX5 II 物理真机验收）。**充分利用已有真机证据、杜绝重复验证已定论事项，是本次选型的核心前提。**

### 7.1 三阶段实验演进与客观事实复盘

#### 阶段 A：原版 `media_kit 1.2.6` + `libmpv 0.36.0`（`codex/p1-t2`，Build 4 / 7 / 8）
- **证据来源**：[PHASE1_POC_REPORT.md（P1-T2 基线）](https://github.com/SCUTLZH684/Fidelune/blob/codex/p1-t2/docs/verification/PHASE1_POC_REPORT.md)
- **已证实事实**：
  1. Build 4 离线 `ao=pcm` 回读证实：48 kHz/24-bit WAV 输出 `192,000` 帧逐样值匹配（含 LSB），44.1 kHz 拼接 `88,200` 帧 0 插帧、0 丢帧。
  2. **原版 `media_kit` 致命缺陷一（锁死 48 kHz）**：上游 `ao_audiounit.m` 未调用 `setPreferredSampleRate`，导致 Build 4 在 DX5 II 上 44.1～192 kHz 6 档全部输出 48 kHz。
  3. **Build 7 外挂 Swift 会话请求见效**：手动请求偏好速率后，44.1 / 96 / 192 kHz 三档在 DX5 II 屏显匹配，热插拔防外放与计时器恢复通过。
  4. **原版 `media_kit` 致命缺陷二（不可消除的爆音）**：Build 7 在扬声器同规格（48 kHz/24-bit）手动切歌与暂停必爆音；Build 8 开启 `audio-stream-silence=yes` 保持 AudioUnit 不停流后**依然爆音**。证实仅靠调整 mpv 公开配置参数无法消除切歌/暂停爆音。
  5. **预封装 DoP 失败**：Build 7 播放预封装 176.4 kHz DoP WAV 出现左耳尖锐噪音。

#### 阶段 B：Un4seen `BASS 2.4.18.3` + `BASSmix 2.4.13.1` + 5 插件（`feat/p1-t2-bass`，Build 6 / 7 / 8）
- **证据来源**：[P1_T2_BASS_ACCEPTANCE_ANALYSIS.md](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t2-bass/docs/verification/P1_T2_BASS_ACCEPTANCE_ANALYSIS.md) · [P1_T2_BASS_BUILD8_FIX_REPORT.md](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t2-bass/docs/verification/P1_T2_BASS_BUILD8_FIX_REPORT.md) · [Build 7 真机原始报告](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t2-bass/docs/verification/p1-t2-bass/device-build-7-acceptance-report.md)
- **已证实事实（Build 7 真机，2026-11-28）**：
  1. 机内自动化数字自检 **`9/9` 通过**：7 个动态框架 Sideloadly 签装 28.6 分钟 0 崩溃；48k/192k 24-bit 经 `BASSmix` Float32 管线 SHA-256 精确一致；44.1k/96k 离线无缝 0 帧差；`BASSDSD` 离线 DSD64/128 DoP 标记 0 错误；28 格式与坏文件通过。
  2. D1 阶段 USB DAC **7 档采样率（44.1 / 48 / 88.2 / 96 / 176.4 / 192 / 384 kHz）** 连续两轮 14/14 面板匹配（Build 7 漏测 `352.8 kHz`）。
  3. **Build 7 真机暴露 5 项严重失败/异常**：
     - **R2 锁屏组件完全消失**（未通过）；
     - **D2 / R1 / R3 播中自行掉频回 44.1/48 kHz**（77 次协商失败 59 次）；
     - **P1 / P2 DoP 全数被锁相失败拦截**（未通过——**真实 DoP 帧从未发往 DX5 II**）；
     - **H1 扬声器暂停与拖动 Seek 爆音**；
     - **H2 扬声器实时同规格无缝出现咔哒声**（尽管离线 0 帧差，实时外放仍有咔哒，3 个候选假设尚未隔离）。
  4. 源码归因定位到胶水层配置缺陷：未设 `BASS_CONFIG_IOS_SESSION = 0`（BASS 默认开启 `BASS_IOS_SESSION_MIX` 强写 `.mixWithOthers` 夺走独占会话与 Now Playing 资格）、`startPlayback` 切频前未唤醒会话、`NORAMP=1` + 15 ms 淡出短于 20 ms 更新周期 + `seek()` 先播后归零。
- **Build 8 状态（2026-11-28，Commit `7acd9cd`）**：
  - 完成了上述 5 处修复，补齐 `352.8 kHz` 样本与零丢帧 `DopPassthroughStream`，在 CI 模拟器通过 `10/10` 机内校验与 `4/4` Widget 测试。
  - **关键事实边界**：**BASS Build 8 至今没有任何已归档的物理真机验收报告**。R2 锁屏恢复、D2/R1 消除掉频、H1/H2 消除暂停/Seek 爆音与实时无缝咔哒、以及 **P1/P2 DX5 II 物理 DoP 点灯** 在 BASS 路线上目前全部停留在 **`[理论可行/未实测]`** 状态！

#### 阶段 C：自编译裁剪版 LGPL `libmpv` + Swift 宿主 + C 渲染门（`codex/p1-t2-libmpv-delivery`，Build 18 / 19 / 20）
- **证据来源**：[P1_T2_LIBMPV_DELIVERY_REPORT.md](https://github.com/SCUTLZH684/Fidelune/blob/codex/p1-t2-libmpv-delivery/docs/verification/P1_T2_LIBMPV_DELIVERY_REPORT.md) · [P1_T2_LIBMPV_BUILD18_AUDIO_FIX.md](https://github.com/SCUTLZH684/Fidelune/blob/codex/p1-t2-libmpv-delivery/docs/verification/P1_T2_LIBMPV_BUILD18_AUDIO_FIX.md) · Build 20 真机验收复核报告（`.libmpv-delivery/docs/verification/P1_T2_LIBMPV_BUILD20_ACCEPTANCE_ANALYSIS.md`）及 Build 18/19/20 原始导出报告
- **架构突破**：彻底剥离 `media_kit`，构建纯音频 LGPL `Mpv.framework`（`mpv v0.36.0` `gpl=false` + `FFmpeg n6.1.4` LGPL），打入 3 项最小源码补丁（交出 `AVAudioSession` 管理权、移除 libass/OSD），在 AudioUnit 输出回调植入自研 C 渲染保护门（`fidelune_output.c`：单位增益直通不改样值，启停/暂停/Seek/切歌 8 ms 线性斜坡、回调确认排空、静音预渲染 80 ms 稳态建流、DoP 载波检测拦截），复用与 BASS 分支一致的 Swift 宿主协议栈。
- **真机迭代收敛轨迹**：
  - **Build 18（2026-12-02）**：`11/11` 自动通过，但人工仅 T1 通过；暴露跨规格新曲开头咔哒、31 次 USB 48 kHz 锁死、讯飞语音输入后无法起播、T5 假播放/不恢复、T6 DSD64 实时类白噪（DSD128 正常）。
  - **Build 19（2026-12-03，Commit `3c57fda`）**：引入静音预渲染 80 ms 建流 + 80 ms 持续锁频窗 + 起播态 `isStarting` 保护 + 会话类别漂移防复用 + DSD64 实时拦截。真机验收 **`11/11` 自动、`6/7` 人工通过**！T2 **全部 8 档 USB DAC（含 352.8 & 384 kHz）匹配**，爆音大幅收敛（发起人确认剩余极微脉冲与同机 Apple Music / Qobuz 一致，归因 DX5 II 硬件特性）；仅 T7 100 ms 短曲接末曲未自动续播（1 项失败）。
  - **Build 20（2026-12-03，Commit `4aef139`）**：修复短曲与中断意图保持。真机验收 **`11/11` 自动、`7/7` 人工标记通过**：
    - `T1` 扬声器防爆音与 44.1 kHz 无缝：`[项目实测通过]`（非预期静音 = 0）；
    - `T2` USB DAC 8 档原采样率：`[项目实测通过]`（44.1～384 kHz 全部 8 档面板匹配，含 352.8 kHz 单独复核）；
    - `T3` 96 kHz 无缝稳态与跨规格/单声道：`[项目实测通过]`（非预期静音 = 0，全程 0 次播放中掉频）；
    - `T4` 后台、锁屏与控制中心：`[项目实测通过]`（日志证实 6 条远程命令在 96/192 kHz 下生效）；
    - `T5` USB 热插拔防外放 + 插回手动续播 + 计时器中断自动恢复：`[项目实测通过]`（正向场景通过 1 轮，闹钟停后自动恢复 96 kHz）；
    - `T7` ALAC/WV/MP3/AAC/Opus + 坏文件单次跳过 + 100 ms 短曲接末曲：`[项目实测通过]`（正向通过 1 轮）。
- **必须诚实记录的 Build 20 复核缺口**（来自 Build 20 审计复核）：
  1. **T6 DSD 实质仍未全项闭环**：Build 20 验证了 DoP 禁用拦截与 DSD128 → 176.4 kHz PCM 正常播放，但 **DSD64 实时 PCM 仍处于拦截保护态（`dsd64_unverified`）**，未达到“两种 DSF 均实时正常转 PCM”的完整条件。
  2. **早段 USB 48 kHz 锁死异常**：Build 20 测试早段（18:04:37–18:06:26）出现 26 次 USB 协商停在 48 kHz（重启 App 后恢复全部 8 档），作者备注归因于讯飞输入法语音输入抢占，但日志缺少输入法时间戳与同条件 Apple Music 对照，尚不能定论。
  3. **负向与重复轮次缺口**：T5 缺少“已暂停/中断中手动暂停时不误自动续播”的日志记录；T7 短曲队列缺少第二轮复测。

### 7.2 两大实测核心路线硬证据对照表

| 验收项 | 裁剪版 LGPL `libmpv`（Build 20 最新实测） | Un4seen `BASS`（Build 7 真机 / Build 8 仅 CI） | 客观优胜方 |
| --- | --- | --- | --- |
| 离线 24-bit 位精确 & 44.1k/96k 0 帧差无缝 | **`[项目实测通过]`** | **`[项目实测通过]`** | 平手 |
| USB DAC 8 档全覆盖（44.1～384 kHz 含 352.8k） | **`[项目实测通过]`**（8/8 匹配，T3 稳态 0 掉频） | Build 7 7/7 匹配但后段大面积掉频；Build 8 补 352.8k 但 **`[未上真机]`** | **`libmpv` 明显胜出** |
| 扬声器 & USB 防爆音（暂停/Seek/切歌） | **`[项目实测通过]`**（C 渲染门收敛至硬件本底） | Build 7 暂停/Seek 爆音失败；Build 8 修复 **`[未上真机]`** | **`libmpv` 明显胜出** |
| 实时同规格无缝听感（扬声器 + USB 96k） | **`[项目实测通过]`**（T1/T3 均通过，0 异常静音） | Build 7 扬声器咔哒、USB 因掉频未测通；Build 8 **`[未上真机]`** | **`libmpv` 明显胜出** |
| 锁屏媒体卡片 & 控制中心双向操作 | **`[项目实测通过]`**（6 项命令日志实证） | Build 7 锁屏卡片消失失败；Build 8 修复 **`[未上真机]`** | **`libmpv` 明显胜出** |
| 热插拔防外放 & 计时器中断自动恢复 | **`[项目实测通过]`**（正向通过，负向待补） | Build 7 防外放通过，恢复后 2 秒即掉频；Build 8 **`[未上真机]`** | **`libmpv` 胜出** |
| iOS 原生 DoP 点灯（DSD64/128） | **`[存在限制]`**（不支持，主动禁用拦截） | 离线标记 0 错误；**Build 7 阻断未发出、Build 8 未测，真机仍未证实** | 均未在真机证实；BASS 理论路径更近 |
| iOS DSD → PCM 实时降级 | DSD128 通过；**DSD64 实时白噪待修（当前拦截）** | Build 7 扬声器 DSD64→PCM 听感正常（无白噪） | **BASS 在 DSD64 实时 PCM 暂领先** |
| 底层源码透明与问题自修能力 | **完全开源可控（Build 18→20 证明可快速根治）** | **闭源黑盒（遇底层缺陷只能等厂商）** | **`libmpv` 绝对胜出** |

---

## 8. 候选方案优劣及关键风险总结

| 方案 | 核心优势 | 核心劣势 | 关键风险与严重度 |
| --- | --- | --- | --- |
| **A1：裁剪版 LGPL `libmpv` + C 渲染门 + 薄原生宿主** | • iOS 唯一通过全链路真机验收（Build 20）<br>• 开源透明、完全可控、€0 授权费<br>• 三端同核（Win WASAPI 独占+DoP、Android AAudio+Bit-Perfect）<br>• 首版后网络/SMB/Range 缓冲天然具备<br>• CI 交叉编译流水线已建成 | • 需维护少量 C 补丁与渲染门代码<br>• iOS 无原生 DoP<br>• 当前 Build 20 仍基于 `v0.36.0`，存在 DSD64 实时白噪未定位问题<br>• 未来若闭源商业上 App Store 需执行 LGPL 动态库合规流程 | • **中-高**：DSD64 实时白噪原因未定位（须在阶段 3 前解决）<br>• **中**：升级 `v0.36.0 → v0.42.0+` 补丁 Rebase 工作量<br>• **中**：iOS 第三方语音输入抢占 48 kHz 根因待定 |
| **A2：`media_kit` / `mpv_audio_kit`** | • 接入快、Dart API 现成 | • `media_kit` 进入 Limited Maintenance 且实测无法解决 iOS 锁频与爆音<br>• `mpv_audio_kit` 属单维护者小众包，预编译二进制不可审计/不可加 C 渲染门 | • **高**：上游停维或底层黑盒导致 iOS 音质红线失守 |
| **B：Un4seen `BASS` 生态 + 薄原生宿主** | • 专为高保真音乐播放器设计、API 简洁<br>• 三端官方预编译动态库免自编译<br>• `BASSDSD` DoP 与 `BASSWASAPI`/`BASSASIO` 生态成熟<br>• 无 LGPL 合规负担 | • Build 8 缺乏真机实测证据，DoP 真机点灯与实时无缝咔哒消除均未证实<br>• 闭源黑盒，无法自主修补引擎底层缺陷<br>• 商业化需按平台付费（€275～€1,900）且不兼容 GPL<br>• 单作者总线因子风险 | • **高**：未在真机证实即押注可能遭遇闭源无解缺陷（如 iOS 27+ UAC2 交互或实时无缝咔哒）<br>• **中**：未来商业化或引入 GPL 组件时的授权锁定风险 |
| **C：`SFBAudioEngine` + 多端异构后端** | • Apple 生态原生、SwiftPM 集成直观<br>• 内置 `SFBDoPDecoder` 与同格式无缝 | • 仅限 Apple 平台，Android/Windows 零复用<br>• `SFBAudioPlayerNode` 锁死 `Float32` 管线<br>• 零真机验证且默认仍带 LGPL 编解码依赖 | • **高**：三端维护成本倍增；iOS 端缺乏真机实证且 Float32 图不利于整数/DoP 透传 |
| **D/E：`FFmpeg` 自研输出 / Rust `Symphonia`** | • 理论上具备 100% 底层定制自由度；`Symphonia` 内存安全且 MPL-2.0 友好 | • 实质为从零自研跨平台音频引擎（违背任务边界）<br>• `Symphonia` 缺原生 APE 与完整 DSD/DoP 支持 | • **极高**：个人开发者陷入底层环形缓冲/时钟同步/驱动排错泥潭，严重拖垮项目进度 |
| **F：`just_audio` / `LibVLC`** | • 常规媒体集成门槛极低 | • iOS 无法控制 USB DAC 原采样率、格式/无缝/音质均不达标 | • **极高（一票否决）**：直接违背第一优先级音质红线 |

---

## 9. 最终明确推荐方案与充分理由

### 9.1 最终决策声明

如果现在由我负责 Fidelune 的正式技术选型，**我明确选择并拍板采用**：

> **「自编译音频裁剪版 LGPL `libmpv`（目标锁定 `v0.42.0+` + 对应稳定版 LGPL `FFmpeg`）+ 轻量 C 渲染保护门（`fidelune_output.c`）+ 统一薄原生宿主协议层（Swift / Kotlin / C++）+ Flutter `Pigeon` 协议桥接」**。

### 9.2 为什么最终选择它？（六大核心理由）

1. **它站在唯一经过物理硬件验证的坚实地面上，而非赌注在“理论可行”上**  
   在 iPhone 17 + TOPPING DX5 II 真机上，方案 A1（Build 20）已经把高保真播放器最难攻克的 6 道物理关卡全部打通：**8 档 USB DAC 原采样率跟随（44.1～384 kHz）、96 kHz USB 与 44.1 kHz 扬声器真无缝、无应用级爆音的启停/暂停/拖动/切歌、锁屏双向播控、热插拔零外放、以及系统计时器中断自动恢复**。技术选型必须尊重实测胜过纸面推断。

2. **它完美契合 V1.0 产品边界，拒绝为非核心需求付出不成比例的架构代价**  
   [V1_SCOPE_MATRIX.md](../specs/V1_SCOPE_MATRIX.md) 与 [QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md) 明确将 V1.0 定位为“iPhone 本地无损音乐完整闭环”，对 DSD 明确允许“透明标注的 DSD → PCM 转换”，并将额外 DAC 专项适配延后。iOS 平台由于「连接到耳机」系统 DSP 与 100% 音量锁等不可控陷阱，DoP 本身就属于高危、弱保证能力。放弃已被真机证通的开源可控主线、转而押注闭源商业库去追逐一个连真机点灯都尚未证实的 iOS DoP，是典型的本末倒置。

3. **开源可控性在 iOS 高保真领域具有决定性工程价值**  
   P1-T2 的曲折过程已经给出最强例证：原版 `libmpv` 与初版 `BASS` 都踩进了 iOS `AVAudioSession` 争权和 AudioUnit 瞬态爆音的深坑。但正因为 `libmpv` 开源，Fidelune 能够直接审阅 `ao_audiounit.m`、剥离引擎对 `AVAudioSession` 的干扰、并在 AudioUnit 回调层植入经过 ASan/UBSan 验证的 C 渲染保护门，仅用 Build 18 → 19 → 20 三个小迭代就彻底攻克了痛点。面向未来 iOS 28/29 的系统变化，**拥有底层代码知情权与修补权**远比省下几小时 CI 编译脚本重要得多。

4. **升级至 `mpv 0.42.0+` 后，Android 与 Windows 扩展能力几乎“零短板”**  
   当前 P1-T2 停留在 `mpv 0.36.0`（沿用早期 `media_kit` 历史基线）。正式进入阶段 3 前将构建脚本一次性升级锁定到 **`mpv 0.42.0+`**，Fidelune 将直接获得：
   - **Windows 满血高保真**：原生 `ao_wasapi` + `audio-exclusive=yes` 硬件独占 Bit-Perfect PCM + **`--audio-spdif=dsd` 原生 DoP 透传**；
   - **Android 现代化输出**：原生 `ao_aaudio` + `ao_audiotrack`，结合薄 Kotlin 层的 Android 14+ `MIXER_BEHAVIOR_BIT_PERFECT` 协商；
   - **首版后网络音源零返工**：原生 `libcurl`（HTTP/2、HTTP/3）+ FFmpeg 字节范围缓冲，无缝承接后续个人云盘、SMB、WebDAV 渐进播放。

5. **永久 €0 授权成本与健康的开源长期演进**  
   对于个人开发者项目，LGPL `libmpv` + LGPL `FFmpeg` 动态链接在开发期、免费侧载期、开源发布期乃至未来潜在的商业化阶段均保持 **€0 授权费用**，无需在“保持绝对零收入”与“支付 €275～€1,900 商业闭源授权费”之间被迫妥协，也不必担心单一闭源供应商停更或涨价。

6. **已验证的 `AudioPlaybackBackend` 协议解耦保留了低成本后悔权**  
   正式工程将严格沿用 P1-T2 沉淀的 `AudioPlaybackBackend` 协议边界，把 `DacSessionManager`、`PlaybackQueueCoordinator`、`NowPlayingAndRemoteController`、`DiagnosticsLogger` 与 Flutter UI 全部独立于 `MpvPlaybackBackend` 之外。如果未来发起人决定将“iOS 原生 DoP 点灯”定为高优刚需，且 BASS Build 8+ 经真机补测确认全项达标并愿意承担对应授权条款，项目仍可在不动业务与 UI 的前提下局部替换 iOS 端 `AudioPlaybackBackend`。

### 9.3 落地实施架构与版本锁定建议

| 层级 | 正式工程落地选型 | 关键工程约束 |
| --- | --- | --- |
| **Flutter ↔ 原生桥接** | **`Pigeon`**（替代手写字符串通道，强类型生成 Dart/Swift/Kotlin/C++ 接口）+ 高频进度/状态 `EventChannel` | 禁止传音频样本，仅传指令、元数据引用、队列状态与 `SignalPathSnapshot` |
| **iOS 原生宿主（V1.0）** | Swift `DacSessionManager` + `PlaybackQueueCoordinator` + `NowPlayingAndRemoteController` + `MpvPlaybackBackend` | 单一入口管理 `.playback/.default`（禁用 `.mixWithOthers`）；所有远程命令在主线程注册 |
| **播放内核（三端共享）** | 自编译音频裁剪版 **`mpv v0.42.0+`**（`gpl=false`、无视频/无字幕/无 Lua）+ 锁定版 **LGPL `FFmpeg`**（禁 GPL/nonfree/v3） | 静态合入动态 `Mpv.framework`（iOS）/ `libmpv.so`（Android）/ `mpv-2.dll`（Windows）；随包附带 LGPL 许可声明与构建源码索引 |
| **iOS 防爆音与安全保护** | 保留并移植 `fidelune_output.c` C 渲染保护门与 `fidelune_audiounit.patch` | 单位增益直通不改样值；暂停/Seek/切歌 8 ms 线性斜坡 + 回调排空；建流 80 ms 静音预渲染；拦截未验证 DoP 载波 |
| **未来 Windows / Android 扩展** | Windows：`ao_wasapi`（独占 + DoP）+ SMTC；Android：`ao_aaudio`/`ao_audiotrack` + API 34+ `MIXER_BEHAVIOR_BIT_PERFECT` + MediaSession | 复用同一套 Dart 业务层、队列逻辑与 `libmpv` 配置契约，不破坏 iOS 主干 |

---

## 10. 不选择其他候选方案的具体原因

1. **不选择 `Un4seen BASS` 作为当前主选**：
   - **真机证据不足以支撑立刻拍板**：Build 7 在真机上出现了锁屏缺失、播中掉频、DoP 未发出、暂停/Seek 爆音与扬声器无缝咔哒；Build 8 虽在代码与 CI 层面做出修复，但**未经物理 iPhone 17 + DX5 II 验收**，不能把未实测的修复当作既成事实。
   - **闭源黑盒与商业授权约束**：对个人开发者而言，一旦未来探索任何变现或小额买断即需支付 €125～€1,900 按平台授权费，且与纯 GPL 代码冲突；更关键的是闭源使项目失去对核心音频回调层的排障与修补主动权。
   - **定位**：保留为唯一受控备选（仅当 iOS DoP 升级为硬性需求且 BASS Build 8+ 真机全项通关时重新评审）。

2. **不选择 `media_kit`**：
   - 上游已于 2025 年底进入 **Limited Maintenance**（GitHub Issue #1337），社区对新版本 Flutter / SwiftPM 适配缓慢。
   - Fidelune P1-T2 Build 4/7/8 已经以真机硬证据证伪了原版 `media_kit`：内置旧版 `libmpv` 无法避免会话覆写，也无法在不改 C 源码的前提下消除扬声器同规格暂停与切歌爆音。

3. **不选择 `mpv_audio_kit`**：
   - 虽然封装了较新的 `libmpv 0.42.0+` 且功能丰富，但属于单一作者维护的年轻社区包。
   - Fidelune 实测证明，仅升级 `libmpv` 本身并不足以在 iOS 上自动获得零爆音与 8 档 USB DAC 稳态锁频——必须配合 AudioUnit 去会话覆写补丁与 C 渲染门。引入第三方预编译封装包反而会丧失对编译选项（严格 LGPL）、C 渲染门与会话时序的精确控制。

4. **不选择 `SFBAudioEngine`**：
   - **平台锁定**：仅支持 Apple 平台，未来扩展 Android 与 Windows 时播放引擎层完全归零，迫使个人开发者维护多套异构播放内核。
   - **iOS 管线限制且零实测**：默认 `SFBAudioPlayerNode` 强制 `Float32` 走 `AVAudioEngine` 图，不具备天然的整数 PCM 直通优势，也未在 Fidelune 真机验证过 USB 8 档、防爆音与 DoP。
   - **合规无净收益**：默认 SwiftPM 依赖仍含多个 LGPL 编解码库，并没有比动态链接 LGPL `libmpv` 省去多少合规工作。

5. **不选择 `FFmpeg + 各平台自研原生输出` 或 `Rust Symphonia`**：
   - 两者本质都是**从零开发一套跨平台音频播放引擎**（需自主编写无锁环形缓冲、样本级无缝调度器、Seek 冲刷状态机、欠载恢复、淡入淡出、DoP 打包与三端硬件驱动），直接违背本次选型边界（“不自行设计或开发音频引擎”），长期缺陷密度与维护负担远超个人开发者承受上限。
   - 此外，`Symphonia` 原生缺乏成熟的 Monkey's Audio（APE）与完整 DSD/DSF 生态。

6. **不选择 `just_audio` 与 `LibVLC`**：
   - `just_audio` 在 iOS 底层绑定 `AVPlayer`，既无法覆盖 DSF/APE/WV/Opus 等无损格式，也完全无法控制 USB DAC 原采样率输出，直接违背第一优先级。
   - `LibVLC` 以视频播放器为中心，包体沉重、移动端样本级无缝能力弱、iOS AudioUnit 不支持每曲原生采样率重协商，且同样背负 LGPLv2.1+ 义务，相比音频裁剪版 `libmpv` 没有任何比较优势。

---

## 11. 尚未解决的风险与后续必须验证的事项

选定方案 A1 并不代表全部音频风险已经清零。以下 **8 项待验证事项** 按优先级划分，建议纳入 **G1 结项补充验证 / 阶段 3 Alpha 准入 / 阶段 5 G4 正式验收** 清单逐项关闭：

| 优先级 | 待验证事项 / 剩余风险 | 当前客观状态 | 建议验证方法与通过标准 | 归属阶段 |
| --- | --- | --- | --- | --- |
| **P0** | **`libmpv` 升级至 `v0.42.0+` + 新版 LGPL `FFmpeg` 与 DSD64 实时白噪根因修复** | Build 18 实测 DSD64 实时播放呈白噪（离线文件输出却是 94% 净基频正弦波），Build 19/20 采取拦截保护，致 T6 未完全闭环 | ① 将 `build_mpv_ios.sh` 与 3 项补丁迁移至 `mpv v0.42.0+` 与最新稳定 LGPL `FFmpeg`；② 在受控低音量与离线转储对照下定位 DSD64 实时白噪成因（重点排查 FFmpeg `dsd_lsbf_planar` 352.8 kHz `floatp` → AudioUnit/渲染门格式转换）；③ 真机低音量实测 DSD64 与 DSD128 均正常转 PCM 输出且清晰标注降级。*若仍无法消除，则 V1.0 明确在产品规格中声明 DSD64 暂不受支持或受限支持。* | **阶段 3 正式编码前（G1→P3 准入门禁）** |
| **P1** | **第三方语音输入（讯飞输入法）触发 USB DAC 锁死 `48 kHz`** | Build 20 早段出现 26 次 48 kHz 锁死（重启后恢复），作者怀疑讯飞语音抢占通道，缺乏同机对照日志 | 在同一台 iPhone 17 + DX5 II 上执行三组对照：① 全程无语音输入；② 触发并退出讯飞语音输入后返回 Fidelune；③ 同条件下对比 Apple Music 行为。记录操作时间、中断/路由日志与会话 `category/mode`。验证能否通过显式 `setActive(false)` + 重置分类/重建流免重启恢复。 | **阶段 3 Alpha** |
| **P1** | **T5 负向中断恢复与真实来电/闹钟 & T7 短曲二次复测** | Build 20 仅覆盖 1 次正向计时器恢复与 1 次短曲序列；未覆盖“原暂停态遇中断”“中断中用户手动暂停”“真实蜂窝来电”“播放中真实闹钟” | 在真机按上述 4 类场景补测并核对 JSONL：原暂停态或中断中手动暂停后结束中断**绝不误起播**；真实来电结束后按系统 `shouldResume` 准确行为；T7 短曲队列连续通过 ≥ 2 轮。 | **阶段 3 Alpha** |
| **P2** | **蓝牙 A2DP 路由实机播放与路由互切** | 仅观测到蓝牙路由快照，未执行蓝牙耳机实听与蓝牙↔扬声器↔USB 往返切换 | 借测蓝牙耳机后完成播放、切歌、锁屏控制、断连防外放与切回 USB DAC 原采样率验证；Signal Path 对蓝牙未知字段（如实际编码/物理位深）准确显示「不可知」。 | **阶段 4 / 阶段 5（G4 前）** |
| **P2** | **4 小时混合规格耐久测试与响应延迟量化** | 尚未执行（`QUALITY_BENCHMARKS.md` 硬性要求连续播放 4 小时） | 使用混合格式/采样率（44.1～384 kHz）在多次亮屏/锁屏/前后台切换下连续播放 4 小时：0 崩溃、0 非预期停播、无持续内存泄漏；同步采集冷启动（≤ 1.5s）、首次起播（≤ 500ms）、同规格手动切歌（≤ 300ms）、Seek（≤ 300ms）分位耗时。 | **阶段 5（G4 正式验收）** |
| **P2** | **TOPPING DX5 II 固件版本核对** | 未记录当前 DX5 II 固件是否已升级至 V2.58+ | 核查 DX5 II 固件版本；若低于 V2.58，升级后复听跨规格启停极微脉冲，彻底分清硬件与软件边界。 | **阶段 3 / 4** |
| **P2** | **端到端物理 Bit-Perfect 与物理接缝数字捕获边界** | 当前仅证实应用层 24-bit 位精确、0 帧差无缝与 DAC 面板采样率一致，无外部数字采集数据 | 若无独立数字捕获设备（如支持 USB/SPDIF 环回录制的接口卡），须在产品 UI、Signal Path 与对外说明中严格遵守实事求是口径：**标注「应用层无损直出 + 会话/设备采样率匹配」，绝不宣称未经物理采样证实的“端到端 Bit-Perfect”**。 | **持续遵守 / G4 前可选补测** |
| **P3** | **未来分发合规与多端扩展验证** | 当前为个人免费侧载；Android/Windows 属首版后 | ① 若未来上架 App Store 闭源分发，按第 6.2 节清单补齐 LGPL 动态框架源码公开、对象文件重链接指引与编解码专利审查；② 进入 Windows/Android 阶段时分别独立验证 WASAPI Exclusive + `--audio-spdif=dsd` 与 Android 14+ `MIXER_BEHAVIOR_BIT_PERFECT` 实机表现。 | **App Store 发布前 / 首版后** |

---

## 12. 可追溯参考来源与仓库证据索引

### 12.1 外部官方与权威技术资料

1. **mpv 官方仓库、发布日志与手册**：
   - mpv GitHub Releases（含 `v0.40.0`、`v0.42.0` 新增 `ao_aaudio` 与 `--audio-spdif=dsd` DoP 透传）：<https://github.com/mpv-player/mpv/releases>
   - mpv 官方手册（音频输出、无缝与 WASAPI 选项）：<https://mpv.io/manual/stable/#audio>
   - mpv iOS AudioUnit 驱动源码（`ao_audiounit.m`）：<https://github.com/mpv-player/mpv/blob/master/audio/out/ao_audiounit.m>
   - mpv 许可与版权说明（`gpl=false` LGPLv2.1+）：<https://github.com/mpv-player/mpv/blob/master/Copyright>
2. **FFmpeg 官方许可与合规指南**：
   - FFmpeg License and Legal Considerations：<https://www.ffmpeg.org/legal.html>
3. **Un4seen BASS 官方文档与授权说明**：
   - BASS 官方主页与授权定价（Free / Shareware €125 / Single Commercial €475 iOS & Android、€950 Windows / Unlimited €3,450 / 多端 40% 折扣）：<https://www.un4seen.com/bass.html>
   - BASS iOS 会话配置文档（`BASS_CONFIG_IOS_SESSION` 默认 `BASS_IOS_SESSION_MIX`）：<https://www.un4seen.com/doc/#bass/BASS_CONFIG_IOS_SESSION.html>
   - BASSWASAPI / BASSmix / BASSDSD 官方扩展页：<https://www.un4seen.com/>
4. **SFBAudioEngine 官方仓库与文档**：
   - SFBAudioEngine GitHub（MIT 核心与 LGPL 子依赖说明、`Package.swift`）：<https://github.com/sbooth/SFBAudioEngine>
   - SFBAudioPlayerNode API 文档（强制非交错 `Float32` 渲染格式）：<https://sbooth.github.io/SFBAudioEngine/Classes/SFBAudioPlayerNode.html>
5. **Flutter 音频插件生态核查**：
   - `media_kit`（pub.dev `1.2.6` 及 GitHub Limited Maintenance 公告 Issue #1337）：<https://github.com/media-kit/media-kit> · <https://pub.dev/packages/media_kit>
   - `mpv_audio_kit`（pub.dev `0.7.x`/`0.8.x`，BSD-3-Clause）：<https://pub.dev/packages/mpv_audio_kit>
   - `just_audio`（pub.dev `0.10.5`）：<https://pub.dev/packages/just_audio>
6. **其他候选引擎资料**：
   - Symphonia（纯 Rust 音频解码库）：<https://github.com/pdeljanov/Symphonia>
   - VideoLAN / LibVLC：<https://www.videolan.org/vlc/libvlc.html>
7. **Apple / Android / 硬件厂商官方文档**：
   - Apple QA1631（`AVAudioSession` 采样率偏好机制）：<https://developer.apple.com/library/archive/qa/qa1631/_index.html>
   - Apple 音频中断与路由变更文档：<https://developer.apple.com/documentation/avfaudio/responding-to-audio-session-interruptions> · <https://developer.apple.com/documentation/avfaudio/responding-to-audio-route-changes>
   - Android 14 USB Bit-Perfect 音频文档（`AudioManager.setPreferredMixerAttributes` / `MIXER_BEHAVIOR_BIT_PERFECT`）：<https://source.android.com/docs/core/audio/bit-perfect-audio> · <https://developer.android.com/reference/android/media/AudioMixerAttributes>
   - DoP 1.1 开放标准：<https://dsd-guide.com/dop-open-standard>
   - TOPPING DX5 II V2.58 固件更新公告（修复 USB 切换采样率爆音）：<https://toppingaudio.com/download/dx5-ii-version-v2-58-firmware-update>

### 12.2 Fidelune 仓库内部证据索引

- 产品范围与质量基线：[V1_SCOPE_MATRIX.md](../specs/V1_SCOPE_MATRIX.md) · [QUALITY_BENCHMARKS.md](../standards/QUALITY_BENCHMARKS.md) · [TECH_STACK_COMPARISON.md](TECH_STACK_COMPARISON.md) · [PROJECT_PLAN.md](../../PROJECT_PLAN.md)
- P1-T2 原版 `media_kit/libmpv` 基线实验（Build 4 / 7 / 8）：`codex/p1-t2` 分支 [PHASE1_POC_REPORT.md](https://github.com/SCUTLZH684/Fidelune/blob/codex/p1-t2/docs/verification/PHASE1_POC_REPORT.md)
- P1-T2 Un4seen `BASS` 实验（Build 6 / 7 真机 + Build 8 CI）：`feat/p1-t2-bass` 分支 [P1_T2_BASS_DELIVERY_REPORT.md](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t2-bass/docs/verification/P1_T2_BASS_DELIVERY_REPORT.md) · [P1_T2_BASS_ACCEPTANCE_ANALYSIS.md](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t2-bass/docs/verification/P1_T2_BASS_ACCEPTANCE_ANALYSIS.md) · [P1_T2_BASS_BUILD8_FIX_REPORT.md](https://github.com/SCUTLZH684/Fidelune/blob/feat/p1-t2-bass/docs/verification/P1_T2_BASS_BUILD8_FIX_REPORT.md)
- P1-T2 裁剪版 LGPL `libmpv` 交付实验（Build 18 / 19 / 20 真机）：`codex/p1-t2-libmpv-delivery` 分支 [P1_T2_LIBMPV_DELIVERY_REPORT.md](https://github.com/SCUTLZH684/Fidelune/blob/codex/p1-t2-libmpv-delivery/docs/verification/P1_T2_LIBMPV_DELIVERY_REPORT.md) · [P1_T2_LIBMPV_BUILD18_AUDIO_FIX.md](https://github.com/SCUTLZH684/Fidelune/blob/codex/p1-t2-libmpv-delivery/docs/verification/P1_T2_LIBMPV_BUILD18_AUDIO_FIX.md)，以及本地工作树/工作区留存的 Build 18～20 原始真机导出（`docs/verification/p1-t2-libmpv/build-{18,19,20}-device-acceptance/`）与 Build 20 复核记录（`.libmpv-delivery/docs/verification/P1_T2_LIBMPV_BUILD20_ACCEPTANCE_ANALYSIS.md`，尚未推送至远端分支）

---

## 13. 阶段交接记录（`P1-T5`）

- **已完成事项**：完成跨平台音频播放技术选型深度调研，系统对比 7 类成熟候选方案，交叉核验最新外部官方文档/版本/授权费用与 Fidelune P1-T2 全部真机验收证据，并形成可直接用于 `G1` 技术决策的明确推荐方案与风险验证清单。
- **实测客观结论**：在现有真机证据下，**自编译音频裁剪版 LGPL `libmpv`（规划升级至 `v0.42.0+`）+ 轻量 C 渲染保护门 + 统一薄原生宿主协议层**是唯一在 iPhone 17 + TOPPING DX5 II 上跑通核心高保真闭环（8 档 USB 原采样率、真无缝、防爆音、锁屏播控、热插拔与中断恢复）、同时兼顾 Android/Windows 演进与个人开发者 €0 预算的最优解。
- **遗留待发起人决策点**：
  1. 是否正式批准采纳 **「裁剪版 LGPL `libmpv`（升级至 `v0.42.0+`）+ C 渲染门 + 薄原生宿主协议层」** 作为 Fidelune 音频播放正式路线，以推进 `G1` 门禁定案？
  2. 关于 iOS 端 DSD：是否确认 V1.0 继续执行「DSD → PCM 透明降级（不承诺 iOS 原生 DoP）」，并在进入阶段 3 前优先完成 `mpv v0.42.0+` 迁移与 DSD64 实时白噪修复验证？
  3. 鉴于 BASS Build 8 已完成 CI 产包，是否直接归档封存 BASS 实验分支，或希望额外花 10 分钟补测一次 Build 8 真机作为历史留档对照？（即使补测，在非强制 iOS DoP 前提下仍维持上述主选建议。）
- **下一接续任务**：待发起人审阅本报告并结合 P1-T1、P1-T3 实机证据完成 **门禁 `G1` 正式技术选型定案**，随后进入 **阶段 2（`P2-T1`～`P2-T4`）未决规则定型、视觉交互与架构建模**。

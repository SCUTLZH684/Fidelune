# Fidelune P1-T2 libmpv 真机验收报告

## 交付状态

开发分支为 `codex/p1-t2-libmpv-delivery`，基于 `codex/p1-t2` 的 `e9fde17`。两个实验分支及原来的真机资料继续可查。本轮集中验收针对 iPhone 17 和 TOPPING DX5 II，也适用于以自身支持采样率为准的 USB DAC。物理音频链路与听感由同一份 IPA 的真机记录判定。 [开发分支](https://github.com/SCUTLZH684/Fidelune/tree/codex/p1-t2-libmpv-delivery)

2026 年 12 月 1 日，Build 18 已从 GitHub Actions 下载、在 Windows 解密并核验。桌面文件为 **Fidelune-libmpv-Build18.ipa**，可由 Sideloadly 个人签名安装。 [通过的 CI 运行](https://github.com/SCUTLZH684/Fidelune/actions/runs/46642303503) · [构建元数据](p1-t2-libmpv/build-18-info.txt) · [33 个包内测试音源的清单](p1-t2-libmpv/fixtures-build-18.json)

| 交付校验 | 实测值 |
| --- | --- |
| 构建提交 | `216a3d2972e9849b91f4365556af7fd11a4a6c4f` |
| CI 制品 | `p1-t2-ios-18` · ID `15486264301` · 70,163,311 字节 |
| 加密制品 ZIP SHA-256 | `e6cc3537960a44909eb8329c987d86343c9bf60cc428f8ec9783f1d5cabe738e` |
| 桌面 IPA | 31,119,796 字节 · SHA-256 `167004e08217ad47a1fd60c68944abdfce33812cbd3938e1d507991b453e3441` |
| libmpv 框架 SHA-256 | `e142e00946774990d4324fc0e7edeec22083d7ec5842eefd0812f64d269a1160` |
| 解密后的 dSYM ZIP SHA-256 | `1d3122bfce460f25621272dbf68ca813e84ad4db53ab8c1df6f939492601ec06` |
| Runner / dSYM UUID | `88390EED-9396-3DDB-9029-88842220EFB6` |
| 安装与包内容 | `io.github.scutlzh684.fideluneP1t2`，Build 18，最低 iOS 15.0。Runner 与 Mpv 均为设备 arm64。包无嵌入描述文件、无 BASS 框架，带背景音频与正确的 SceneDelegate 配置。33 个夹具均通过大小、SHA-256 与 ZIP CRC 校验。 |

## 历史证据和复用

- 旧 libmpv Build 7 中，扬声器上相同 48 kHz / 24-bit / 双声道曲目的暂停和手动切歌会爆音，日志未显示切歌时再次打开 AudioUnit。Build 8 启用 `audio-stream-silence=yes` 后问题仍存在。未采集到瞬态波形，历史资料支持保留设备流不足以解决问题，不能据此定位唯一的硬件或软件成因。 [P1-T2 实测](PHASE1_POC_REPORT.md) · [Build 8 日志](p1-t2/device-build-8-stream-silence.jsonl)
- BASS Build 7 实测记录了 USB 掉频、锁屏卡片缺失及接缝问题。Build 8 提供了定向修复与 CI 核验，其物理结果仍需按报告区分已证实项与假设。本轮复用了 Flutter 验收和报告导出、队列与系统播控协调、AVAudioSession 接口、USB 八档轮询经验以及可重复的样值测试素材。 [BASS Build 7 验收](https://github.com/SCUTLZH684/Fidelune/blob/f3b605d/docs/verification/P1_T2_BASS_ACCEPTANCE_ANALYSIS.md) · [BASS Build 8 报告](https://github.com/SCUTLZH684/Fidelune/blob/f3b605d/docs/verification/P1_T2_BASS_BUILD8_FIX_REPORT.md)
- 沿用 libmpv 的解码、预取队列、PCM 文件输出与 iOS AudioUnit。应用用 Swift 直接调用 libmpv，以便在同一原生串行队列内管理文件、输出门和系统会话。上游 AudioUnit 原先会写会话类别和模式，本轮由应用统一管理这些设置。Darwin 构建复用了 media-kit 的音频裁剪补丁及 AudioUnit 的 Objective-C 构建配置。 [mpv 0.36.0 驱动](https://github.com/mpv-player/mpv/blob/v0.36.0/audio/out/ao_audiounit.m) · [media-kit 构建来源](https://github.com/media-kit/libmpv-darwin-build/tree/aadae8ce295dd15a222839c361c4c984ce9befb2)

## 实际音频链路

| 场景 | 实现与证据口径 |
| --- | --- |
| 正常连续 PCM | 关闭 ReplayGain 和应用增益处理。整数 PCM 按有效位宽放入 16 或 32 位容器，浮点源走对应浮点格式。输出门在单位增益区间绕过样值写入。源解码、应用输出参数与系统实际采样率分开显示。 |
| 同规格自动接缝 | 采样率、位深、声道数、声道布局与样值类型经预检后，交给同一个 libmpv 原生队列预取和自然过渡。此路径无接缝斜坡。日志记录 AudioUnit 所见的非预期填零事件。无缝量化以连续源和拼接源的逐帧结果为准，物理端还需观测实际数字输出。 |
| 暂停、恢复、手动下一首与 Seek | AudioUnit 按实际有效帧执行每端最多 8 ms 的线性斜坡。向下斜坡到零后以回调确认，再按 iOS 的 I/O 缓冲和输出延迟估计排空，最后执行暂停或换流。新流或继续播放时，从第一批有效帧开始短斜坡。回调未确认、硬件延迟或静音等候可由诊断区分。 |
| 跨规格、USB DAC | 前一首播完后排空，静音状态下请求新频点。相同采样率复用会话，失配时轮询、必要时重新激活。USB 仍未匹配则保持静音并暂停。播放中约每 200 ms 检查会话速率，异常只尝试一次重锁，再失败暂停。硬件的重锁时间单独记录。 [Apple QA1631](https://developer.apple.com/library/archive/qa/qa1631/_index.html) |
| 扬声器和其他系统路由 | 使用系统支持的硬件采样率。若 libmpv 输出和会话频率不同，链路明确显示失配。系统必要的转换和声道映射取决于路由。 |
| 路由、中断、锁屏 | 设备移除或中断通知到达即关闭渲染门，串行停止设备流并保留进度。接回由用户继续。中断恢复要求系统给出恢复许可且用户未改动播放意图。媒体服务重置时等待明确继续，Now Playing 与锁屏命令在主线程桥接。 [Apple 音频路由通知](https://developer.apple.com/documentation/avfaudio/responding-to-audio-route-changes) |
| DSD 与 DoP | FFmpeg 解码 DSF/DFF 为 PCM，链路标注降级。原生 DoP 请求和已知预封装样本被拒绝。整数载波频带的输出回调还检查跨声道同步交替标记，对疑似载波整块静音并停止。该额外拦截针对标准 24 位标记布局。 [DoP 1.1](https://dsd-guide.com/dop-open-standard) |

成熟的非 BASS 备选是 MIT 许可的 SFBAudioEngine。它已经有 DSF 和 DSDIFF 解码及 `SFBDoPDecoder`，可复用载荷打包，默认播放链是 AVAudioEngine。研究确认它能生成 DoP PCM 帧，仍需以独立数字采集验证 iOS 出口的样值、音量、重配和断线瞬间。当前 USB 实机资料不足以开启载波输出，因此该组件暂未加入本构建。未来打包时需要逐项审核它引入的第三方解码器及许可证。 [SFBAudioEngine 解码及播放说明](https://github.com/sbooth/SFBAudioEngine#decoding)

## 构建和分发

- libmpv `v0.36.0` 固定到 `f4210f84906c3b00a65fba198c8127b6757b9350`，使用 Meson `gpl=false`。FFmpeg `n6.1.4` 固定到 `34277e12e80031c7f89494ba543684bc1dd0be8f`，关闭 GPL、nonfree 和 v3 组件，静态合入动态 `Mpv.framework`。Flutter 直接链接该动态框架，IPA 不包含 BASS。构建脚本记录源码和配置，内置第三方许可随设备框架交付。 [mpv 授权](https://github.com/mpv-player/mpv/blob/v0.36.0/Copyright) · [FFmpeg 许可](https://www.ffmpeg.org/legal.html)
- 音频构建省略视频解码、脚本和字幕渲染。Linux 实库加载检查发现上游裁剪补丁仍留下字幕函数引用，因此补齐了音频版空 OSD 后端，禁用 ASS 驱动注册，并将未定义符号设为链接错误。
- Flutter 和实际锁定 Dart 包见 `pubspec.lock`。media-kit 的 MIT 文本适用于复用构建补丁，libass 头文件保留原 ISC 声明。macOS 夹具生成工具与 iOS 动态框架是两套构建，前者用于生成和核验素材。
- 加密制品用于所有者签装 QA。商业分发仍需解决 LGPL 适用的完整对应源码、通知和重新链接或替换能力，审查 Apple 包签名和商店条款的影响，并完成编解码器的地区性权利审查。源码锁定和动态框架是此审查的输入。

## 自动化和物理验收

Build 18 在 macOS 15 arm64、Xcode 26.3 和 Flutter 3.44.0 上通过 33 个夹具的生成与核验、2 项 Python 回归、C 层八档斜坡及路由和载波拦截测试、Flutter 静态分析和 3 项 Dart 测试。iOS arm64 模拟器通过 4 项 XCTest，其中 3 项覆盖实库初始化与 FFmpeg 许可、曲目预检与同规格匹配，以及 PCM 文件回读。随后完成设备归档、主程序与 dSYM UUID 比对、CMS 加密及上传。 [Build 18 作业日志](https://github.com/SCUTLZH684/Fidelune/actions/runs/46642303503/job/142624328645)

已在 WSL 使用同版本的 libmpv 和 FFmpeg 编译并加载实库。通过与 iOS 自检相同的文件输出选项，44.1 kHz 拼接 264,600 帧、96 kHz 拼接 576,000 帧和 48 kHz 24 位 288,000 帧均与参考 WAV 的逐帧样值一致。另复核 96 kHz FLAC 拼接，以及 ALAC、WavPack、MP3、AAC、Opus、DSD64 和 DSD128 的 PCM 输出。iOS 模拟器另外用 IPA 对应的 libmpv 框架通过这组文件输出回读。iPhone 的 AudioUnit、实际 USB 数据和物理 DAC 仍需分别核对。

从 Windows 桌面用 Sideloadly 选择本次交付版，沿用已验证的账户与 USB 安装流程。打开「集中验收」，先运行自动校验，按下表做一轮约 8 分钟的真机验证。先调低扬声器或耳放监听音量。结束后在「报告导出」保存 Markdown、JSON 和 JSONL。

| 验收项 | 操作及判定 |
| --- | --- |
| T1 扬声器 | 拔 USB。连续有声时暂停、继续、松手 Seek 和手动下一首，四个动作都应无脉冲爆音。单独播放 44.1 kHz 拼接与连续原件，约第 3 秒的听感应一致。 |
| T2 八档 USB | 接 USB，播放八档阶梯并逐个记实体屏。八档都匹配且切频无爆音才通过。某一频点停在静音时记录失配，继续下一首即可完成剩余频点。单档重测和无声握手用于定位。 |
| T3 USB 稳态 | 看完 96 kHz 拼接组及跨规格队列，关注 96 kHz 是否在整段保持、接缝是否有缺口以及双声道和单声道是否正常。 |
| T4 锁屏 | 播放后返回桌面并锁屏。确认媒体卡片、后台声音和暂停、继续、上下首及进度控制。外接 DAC 在支持的频点保持原采样率。 |
| T5 热插拔与中断 | 96 kHz 发声中拔 DAC 后应暂停且无外放。插回手动继续，核对稳态。计时器中断后按系统允许恢复，已暂停状态再次中断保持暂停。 |
| T6 DSD 安全降级 | 扬声器低音量下执行强制请求，应用应拒绝且无声，再试听两种 DSF 的 PCM 降级。此项只确认输入拦截与 PCM 降级。 |
| T7 格式与坏文件 | 各正常格式依次出声，坏文件有原因且只跳过一次，尾部短曲和正常末曲继续。 |

物理结论应记录 iOS 版本、DAC 与输出路由、构建号、现象和发生时间。USB 实体屏可以核对采样率与模式。端到端 Bit-perfect 和物理接缝帧数需要使用可校准的独立数字采集，附对齐后的样值对比。拔线事件的系统通知与首帧路由变更之间仍可能有平台窗口，需真机检查是否漏声。四小时耐久、蓝牙和 AirPlay 未列入本轮集中操作，相关长期证据仍待补充。

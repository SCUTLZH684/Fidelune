# Build 19（Build 18 音频稳定性修复版）交付报告

2026-12-02。本次交付位于 `codex/p1-t2-libmpv-delivery` 分支，基线为 `b0fb8dc`（Build 18 IPA 来自 `216a3d2`），修复提交为 `3c57fda`。已通过 GitHub Actions `macos-15` 完成完整原生框架重建、Flutter 静态分析与测试、iOS 模拟器实库 `RunnerTests` 及发布归档，并在 Windows 本地完成解密与逐项校验。

- **桌面修复版 IPA**：`C:\Users\l\OneDrive\Desktop\Fidelune-libmpv-Build19.ipa`（31,127,585 字节，`0.2.1` Build `19`，未覆盖原桌面 `Fidelune-libmpv-Build18.ipa`）
- **CI 运行**：[Run #46889782539](https://github.com/SCUTLZH684/Fidelune/actions/runs/46889782539) · 制品 `p1-t2-ios-19`（ID `15610326209`，70,178,865 字节，SHA-256 `fa1e79fa3a1d8e262f0955b07a88af0bd72a21db0845cc64d006c18714c21193`）
- **校验元数据**：[Build 19 构建元数据](p1-t2-libmpv/build-19-info.txt) · 桌面 IPA SHA-256 `6549c42e541d2ebffb84c0ba52a12f588b7c59e9b4129426f03a04492e08e75a` · `Mpv.framework` SHA-256 `1bbdd92f24cb112e2b93503a900f547888b1cc4f4069d6c4cae6e6d25832248c` · `dSYM` ZIP SHA-256 `ab8b56094d3d2841fc7c5c9419bb3ae158236a30d07a42f2b7347faa0772fee9` · `Runner / dSYM UUID` `2AC2F0B2-261E-3722-9CDA-8CC3C22D4F63`
- **真机物理结论**：当前自动化与包校验全部通过；物理音频链路、听感、USB DAC 实体屏读数与讯飞语音输入真机表现仍待 iPhone 17 + TOPPING DX5 II 实测判定。

## 证据与处理

原始 Markdown、JSON、JSONL 和语音输入补记保存在主工作区的 `docs/verification/p1-t2-libmpv/build-18-device-acceptance/`。原始导出中离线校验为 11/11，人工项目只有 T1 通过，T2 至 T7 都是暂跳过。T2 手填的八档读数均匹配，最后一次路由快照是 BluetoothA2DP，因此不能把整项当作 USB 稳态通过。[Build 18 交付报告](P1_T2_LIBMPV_DELIVERY_REPORT.md)

| 项目 | 可以从证据确认的现象或代码缺口 | 本次处理 |
| --- | --- | --- |
| 跨规格切换 | T2、T3、T4、T7 描述了新曲开头的瞬态。日志里 39 次淡出均有回调确认。旧流程在打开新 AudioUnit 前等待时钟，加载曲目前就授权路由和淡入。缺少新设备流已稳定输出静音的证据。没有录到能归因的瞬态波形。 | 新播放器暂停加载，沿用 mpv 的 stream-silence 启动 RemoteIO。在至少 80 ms 回调帧静音、驱动和路由核实后，播放器才发出淡入请求并解除暂停。淡入推进依赖有效 PCM 帧。相容曲目的自然队列接缝继续复用输出流。 |
| USB 时钟 | 31 次 `output-locked-muted` 均在 session cycle 后停于 48 kHz，其中 29 次请求 96 kHz，另两次分别请求 44.1 和 192 kHz。另有 3 次已起播后降至 44.1 kHz。旧逻辑有两处缺口：第一次读数匹配就结束轮询；激活前已经匹配时，激活造成的掉频不进入同一次重协商。持续 48 kHz 的系统或 DAC 成因仍未知。 | 在原 UID 上以 25 ms 间隔检查，匹配持续至少 80 ms 才记为锁定。保留一次会话重激活。若建流前仅频率未匹配，允许创建闭门的静音流；在回调确认后再检查应用输出率、实际会话率和路由。此时仍失锁就暂停，不在运行中的 AudioUnit 上反复停启会话。播放中掉频至多自动重建一次。 |
| 讯飞语音输入，全程无 USB | 补记确认 iPhone 17 空闲时也可触发，缺少对应时间、版本和诊断。原始 JSONL 有 8 次 `wasPlaying=false` 的中断开始，没有结束事件，不能把它们认定为讯飞记录。实现中 `isInterrupted` 残留会使新播放和继续在尝试激活前返回，足以解释这种失效模式。 | 中断到来时同时收起已暂停或正在起播的旧流。显式播放命令重新配置 playback/default 并尝试激活；成功才清除残留标志，失败继续暂停。空闲中断本身没有自动起播意图。 |
| 热插拔、停滞与假播放 | T5 有中断后不恢复或假播放标记。旧继续路径在设置 mpv 的 pause 属性成功时就上报播放，无法证明回调送出了有效帧。 | 沿用通知线程即时关闭路由门。插回仍需手动继续。新起播和继续等待渲染确认；重用的暂停流无响应时允许重建一次。稳态连续 3 秒没有有效渲染块会暂停。自动重锁检查原路由 UID 和代次，撤销授权的旧票据无法打开新路由。 |
| DSD64、DSD128 与 DoP | T6 记录 DSD64 类白噪声、DSD128 听感正常。旧自动项只检查能产生可解析 PCM。两种格式都曾请求 176.4 kHz，没有与白噪同步的输出采集。 | 根据 FFmpeg 探测的 DSD 编码和每声道字节率，在创建实时播放器前拦截 DSD64，给出原因并停止队列自动跳转。DSD128 保留 PCM 路径，DoP 继续禁用。T6 分设两个 PCM 操作，原始通过条件保留。离线 DSF 自检改为验证测试音。 |

改动集中于 `DacSessionManager`、`MpvPlaybackBackend`、`PlaybackQueueCoordinator`、`AudioEngineProtocols`、`AppDelegate`、`pubspec.yaml`、既有 C 渲染门、夹具校验器和 T6 操作说明。版本标识由 `0.2.0+1` 调整为 `0.2.1+19`（CI 构建将按 `github.run_number` 写入 `>= 19` 的构建号，且 `app-launch` 日志同时记录 `version` 与 `build`），与原 Build 18 区分。

复核补修（本轮新增最小修改）：
- 起播过渡态纳入活跃状态：在 `AudioPlaybackBackend` 暴露 `isStarting`，使 `isPlayingProvider`、`togglePlayPause()` 和 `play()` 在 200～400 ms 静音预渲染/淡入窗口内正确识别起播态，避免过渡期间中断丢失恢复资格、路由变更漏暂停或双击暂停反而重开播放器。
- 会话类别漂移防复用：`DacSessionManager` 暴露 `hasExpectedPlaybackCategory`，`MpvPlaybackBackend.resume()` 若发现类别/模式已偏离 `.playback/.default`（如语音输入切为 `.playAndRecord`），立即走完整重建激活而非复用旧暂停流；复用旧暂停流的静音确认超时收紧至 800 ms，淡入放行后重置 3 s 渲染超时。
- 立即暂停与静音态收敛：`quiesce()` 在 `muteTicket != nil`（路由尚未放行）时跳过无效的 75 ms 淡出等待；`pause(immediate: false)` 清理 `muteTicket`/`reusingPausedPlayer`；`pause(immediate: true)` 在关流后刷新并推送 `SignalPathSnapshot`，避免 USB 失锁/停滞后界面停留在旧状态。
- USB 锁定窗口边界与诊断增强：`waitForRate` 在已出现目标采样率匹配后补足 80 ms 稳定确认窗，避免临近超时误触发 `session_cycle`；为 `interruption-began`、`interruption-ended`、`manual-session-reactivated`、`manual-session-reactivation-failed`、`route-changed` 与 `render-start-confirmed` 补充路由、会话类别/模式及采样率结构化字段。

测试沿用原有 C 测试入口与 RunnerTests。复测启动时应看到 `pcm-output-armed`、`render-start-released`、`render-start-confirmed`。三者分别对应准备、解暂停、有效帧淡入完成。USB 协商记录包含 runningMuted、preferredHz、类别、模式和路由。无回调、稳态停滞、失锁、手动激活失败均有独立事件。渲染确认只代表软件回调，实体 DAC 仍可能无声。

## 实际验证

| 环境与项目 | 结果 |
| --- | --- |
| Windows，Python unittest (`tools/test_tools.py`) | 2/2 通过，包括 PCM 插零及样值变更的负例。 |
| WSL，C11 输出门 (`fidelune_output.c` + `test_output.c`) | 使用 `-std=c11 -O2 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all` 编译并运行通过。覆盖八档采样率、新流静音确认、空块不推进淡入、旧路由票据、稳态样值、尾帧、DoP 标记及 44.1 kHz 单声道 s16 → 192 kHz 双声道 s32 跨规格重启。 |
| WSL，`fidelune_probe.c` 静态编译核验 | 针对同版本 FFmpeg `n6.1.4` 头文件使用 `-std=c11 -O2 -Wall -Wextra -Werror` 编译通过。 |
| WSL，既有同版本 libmpv 离线文件输出（上一轮实测） | 44.1 kHz 拼接 264600 帧、96 kHz 拼接 576000 帧、48 kHz 24-bit PCM 288000 帧逐帧一致。另用 Build 18 IPA 自带的 96 kHz FLAC 拼接得到 576000 帧一致；ALAC、WavPack、MP3、AAC、Opus 和两种 DSF 均解码。 |
| Build 18 IPA 中的 DSD 夹具（上一轮实测） | SHA-256 与交付清单一致。按 176400 Hz、双声道、s32 进行实库文件输出，DSD64 为 1058400 帧、DSD128 为 529200 帧。取第 2 秒基频功率占比 DSD64 约 93.84%/94.15%，DSD128 约 99.16%/99.33%。仍不能据此解释或放行实时 DSD64 输出。 |
| macOS 15 CI，`flutter analyze` / `flutter test`（Flutter 3.44.0） | `flutter pub get --enforce-lockfile`、`flutter analyze --no-pub`（`No issues found!`）及 `flutter test --no-pub`（3 项 Dart/Widget 测试）全部通过。 |
| macOS 15 CI，libmpv + FFmpeg 重建与符号核验（Xcode 26.3） | 设备 `ios-arm64` 与模拟器 `ios-arm64-simulator` 双切片重建并缓存成功；导出符号及 LGPL 许可文件核验通过。 |
| macOS 15 CI，iOS 模拟器实库 XCTest (`RunnerTests`) | **6/6 通过（0 失败）**：`MpvAudioTests` 5 项（含实库初始化与 LGPL FFmpeg、33 夹具与 DSD 离线音调回读、原生探测与 DSD64 拦截、空闲扬声器无 ended 中断恢复 + 起播态暂停 + 类别漂移重建、USB 激活掉频与重连静音重锁）+ `RunnerTests.testExample` 1 项。 |
| Windows 本地，官方制品解密与 IPA 逐项校验 (`verify_qa_artifact.py`) | 通过：制品 ZIP SHA-256、提交 `3c57fda`、CMS 解密 IPA 与 dSYM 校验、`Runner`/`Mpv` 纯 arm64 Mach-O、`Info.plist`（`io.github.scutlzh684.fideluneP1t2`，`0.2.1` Build `19`，最低 iOS 15.0，无嵌入描述文件，无 BASS 框架）、33 个内置测试音源 SHA-256 与 ZIP CRC 全部通过。 |

## 修复版真机验收

先用项目现有 macOS 工作流重建含新版输出门的 Mpv.framework、运行 Flutter 检查和 RunnerTests，记录新构建号。以下各项以同一修复版 IPA 操作。保存彩排以外的正式验收记录，包括 iOS、输入法、DAC、路由、操作时间、导出的 JSONL、听感及实体屏读数。

1. **跨规格及无缝**。重跑 T1、T2、T3、T4、T7。在前台、自然播完、锁屏手动切歌分别交替播放 M4A 和 192 kHz FLAC，含单/双声道、双向切频和重复切换。旧曲收尾、新曲起始均无咔哒；同规格连续拼接保持原样。独立数字采集用于核对稳态样值与接缝，模拟输出采集用于定位实体瞬态。
2. **USB 八档及异常恢复**。逐档对照源、应用输出、会话、DX5 II 面板。重点在 96 kHz 持续播放期间拔出，确认无外放；插回前后均无自行恢复，手动继续后实际有声且持续锁 96 kHz。若仍卡 48 kHz，保留保护暂停现场及两阶段协商日志；此项继续待修。
3. **无 USB 语音输入**。iPhone 17 全程只用扬声器。分别从进程启动后未播放、先播放再暂停两种状态进入讯飞语音输入并退出。返回时无误播；手动点同一 PCM，一次操作应恢复实际声音和正常进度，全程无需杀进程。失败先保存诊断，并记录有无 interruption-ended、激活结果、回调确认及真实路由。
4. **系统中断**。96 kHz 发声时及已暂停时分别触发计时器。在系统允许恢复且无用户取消时才允许自动恢复；已暂停、已拔出或中断中手动暂停应继续静音。核对锁屏状态、进度、实际听感与 DAC 面板。
5. **DSD**。单独验证 DoP 请求、预封装 DoP 和 DSD64 PCM 请求均受保护且无输出。低监听音量确认 DSD128 正常转换为 PCM。DSD64 只有在受控环境完成实机解码样值和独立输出采集、定位白噪来源并复核后，才具备解除拦截的依据。当前 T6 保持待验。

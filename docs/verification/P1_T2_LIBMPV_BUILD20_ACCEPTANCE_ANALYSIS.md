# Fidelune Build 20 真机验收复核

2026 年 12 月 3 日的导出记录显示自动自检 **11/11**、人工验收 **7/7**。日志支持 100 ms 短曲接末曲和 96 kHz 计时器自动续播各成功一次。USB 八档在后续一轮全部匹配，早段仍出现锁在 48 kHz 的异常。按完整验收标准，T6 的 DSD64 实时 PCM 仍待验。

诊断日志共 454 条，覆盖北京时间 18:01:52 至 18:17:35。三条 `app-launch` 均记录 `0.2.2 (20)` 和 iOS `27.2.1`。USB 设备为 DX5 II，导出未记录手机型号。下文时间均为北京时间，行号指原始 JSONL。验收步骤以 Build 20 的 T1–T7 定义为准。 [验收目录](https://github.com/SCUTLZH684/Fidelune/blob/4aef139f8e3f4626ee19ec4a0896f83f1cafbee6/spikes/p1-t2/lib/acceptance/acceptance_catalog.dart)

## 原始证据

| 文件 | 内容 | SHA-256 |
| --- | --- | --- |
| [acceptance-report.md](p1-t2-libmpv/build-20-device-acceptance/acceptance-report.md) | 可读的自检结果、人工状态、DAC 面板读数和作者备注 | `11612cff5a5ae5330e4077c5a06844f373f4212a6dc1b72e92ce883d25a47fb5` |
| [acceptance-report.json](p1-t2-libmpv/build-20-device-acceptance/acceptance-report.json) | 结构化自检结果、人工状态和标记时间、导出时路由及设置 | `b6acca1d01c9a38c5d84dfce15867c7e74c06baae9e4bf0e42829a9ab0287342` |
| [fidelune-libmpv-diagnostics.jsonl](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl) | 逐事件诊断，包括路由、采样率协商、渲染、系统中断和远程播控 | `6a1818d7c1c1e99cd5ea1694592616b8329e8d0537d03b1c9178c5579645fa00` |

## 自动自检

JSON 的 11 个结果与日志第 3–13 行的测试 ID 和结果逐一一致。24-bit PCM、44.1 kHz 拼接和 96 kHz 拼接通过离线文件逐帧比较。ALAC、WavPack、MP3、AAC 和 Opus 通过离线解码。两种 DSF 通过 176.4 kHz PCM 文件中的左右声道测试音检查。`dop_denied` 通过预封装 DoP 样本的播放入口拒绝检查。导出耗时均为 `0 ms`，无法由此取得各项实际耗时。端到端样值和物理接缝仍需独立数字采集。 [自检日志](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L3-L13)

## 人工验收逐项复核

原报告七项均标为通过，异常标签均为空。T1 的次数为 2，其余为 1。JSON 每项仅存末次状态、时间和路由，T1 的两次分别如何判定无法还原。表中标明日志可以支持的范围及仍需补证的条件。

| 项目 | 真机证据与复核结果 |
| --- | --- |
| T1 扬声器与 44.1 kHz 接缝 | 18:02:18–18:04:07 记录扬声器上的 `poptest-a/b`、A/B 拼接与连续参照，多次淡出获回调确认，正常接缝的非预期静音计数为 0。44.1 kHz 引擎输出对应扬声器会话 48 kHz，符合此项使用系统路由的测试条件。末次填写时的 DX5 II 路由快照可与更早的扬声器实测并存。逐个暂停、继续、Seek、切歌的听感及物理波形未单列，零爆音和听感一致的依据是人工通过记录。 [日志第 14–119 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L14-L119) |
| T2 八档 USB 锁频 | 作者手填八档面板全部匹配。18:06:56–18:06:57 的一轮握手全部成功，随后 44.1、48、88.2、96、176.4、192、352.8、384 kHz 的应用输出与会话率逐档吻合并确认渲染。352.8 kHz 另单独确认一次。**本轮正常阶梯通过，早段 48 kHz 锁死仍为已观察异常。** 切频听感依据人工通过记录。 [握手与播放日志第 163–234 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L163-L234) |
| T3 96 kHz 稳态与跨规格 | 18:12:51、18:13:07 两次 `gap96-b.flac` 接歌的非预期静音计数均为 0，连续参照以 96 kHz 确认渲染。之后 96 → 192 → 48 kHz 的 16 位、24 位与单声道素材均确认渲染。该段没有播放中掉频事件。DX5 II 面板全程无闪回、接缝听感及实际声道输出以人工验收为依据，导出没有独立面板时间序列或波形。 [日志第 236–301 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L236-L301) |
| T4 后台、锁屏与控制中心 | 日志收到两次 Seek 和上一首、下一首、暂停、播放，共六条远程命令，记录暂停及重新确认渲染。对应渲染的 DX5 II 会话使用 96／192 kHz。卡片外观、实时进度与控制中心单独操作没有截图或独立事件，相关 UI 表现以人工通过记录为依据。 [日志第 302–345 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L302-L345) |
| T5 热插拔与系统中断（P1） | 18:14:56 拔线，切到扬声器同时暂停并标记 `pausedForRouteRemoval=true`。18:15:07 插回时会话为 44.1 kHz，至显式继续前未确认起播，继续后于 18:15:14 确认 96 kHz。18:15:38 播放态先停，系统随后记 `wasPlaying=true`。18:15:42.398 记 `resume=true, options=1`，18:15:43.870 在 DX5 II 确认 96 kHz 渲染，作者确认关闭闹钟后自动续播。**P1 正向场景通过一次。** 瞬态零外放缺少采集。已暂停或中断中手动暂停后不误恢复的计时器场景，缺少可对应的第二组中断记录。 [热插拔及中断日志第 349–398 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L349-L398) |
| T6 DSD 安全降级 | 扬声器路由上的强制 DoP 请求记录 `dop_disabled`。DX5 II 上的 DSD64 PCM 请求记录 `dsd64_unverified`，两次请求之后均无该曲起播记录。DSD128 按应用输出与会话 **176.4 kHz** 确认渲染，Now Playing 摘要中的 705.6 kHz 对应源侧数值。**已确认安全拦截与 DSD128 PCM 软件路径。按目录要求 T6 整项仍待验。** 原报告标记通过与“两种 DSF 均正常转换为 PCM”的实时验收条件有冲突，离线 DSD64 通过无法补足这一条件。 [日志第 399–412 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L399-L412) |
| T7 格式与坏文件（P0） | ALAC、WavPack、MP3 和 AAC 确认渲染，Opus 从已渲染的队列接歌。`invalid.flac` 仅有一次 `decode_probe`。18:17:28.860 夹具 `short.wav` 开始准备，18:17:28.906 已接到 `flac48000.flac`，此时仍为 `renderConfirmed=false` 且 UI 暂停。末曲 18:17:29.176 放行、18:17:29.277 确认渲染，约 6 秒后记录「未启动」，时间与末曲播完相符。作者确认末曲自动播放，日志无 `render-stalled`。**P0 原复现场景通过一次。** 第二轮同序列及 100 ms 短曲每帧的物理输出未获证实。 [日志第 413–454 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L413-L454) |

## 48 kHz 异常与证据边界

18:04:37–18:06:26 共有三轮八档探测，每轮只有 48 kHz 匹配。另有五条 44.1 kHz 起播前或静音建流后的协商仍停在 48 kHz，共计 **26 次 USB 协商失配**。其中 18:05:26.992 记录一次 `output-locked-muted`，证实该次失配触发了静音保护。这批失配发生在握手或建流，整个导出没有 `dac-unexpected-rate-drop` 事件，尚未覆盖播放中掉频后的一次自动重锁路径。 [失配日志第 121–159 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L121-L159)

作者报告讯飞语音输入后发生锁死，推测第三方输入法抢占系统音频，并注明放弃修复该问题。Apple Music 的差异是作者的印象，导出没有同条件对照记录。18:03:25 记录一个扬声器空闲中断，随后手动激活并恢复音频回调。导出无输入法操作标记，无法把该次中断或 USB 失配归因于讯飞、系统重采样或其他组件。日志还有两次后续 `app-launch`，第二次重新启动后首轮探测恢复，重启原因及其与恢复的因果关系未知。导出时会话为 48 kHz，是单时点读数，无法据此判断持续失锁。 [作者备注](p1-t2-libmpv/build-20-device-acceptance/acceptance-report.md) · [中断与重启日志第 95–170 行](p1-t2-libmpv/build-20-device-acceptance/fidelune-libmpv-diagnostics.jsonl#L95-L170)

## G1 决策与后续回归

G1 接受测试者报告的讯飞语音输入相关 USB 48 kHz 锁定为外部限制，播放器专项修复和同机因果复现移出当前计划。保留输出规格检测、异常保护和实际信号链路展示。Alpha 补测已暂停或中断中手动暂停的负向场景，并补齐短曲队列第二轮。原型 T6 的判定保留，DSD64 白噪声及 DSD 播放验证随 DSD64/128/256 统一延至首版后。 [G1 技术栈决策](../architecture/TECH_STACK_DECISION.md)

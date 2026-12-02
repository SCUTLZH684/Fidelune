import '../models/audio_models.dart';

enum AcceptanceGroupId {
  speakerAntiPop('1. 扬声器防爆音与同规格无缝复测', '拔掉外接 DAC，复测暂停/Seek/切歌防爆音及独立 A/B 无缝听感'),
  usbDacRates('2. USB DAC 8 档原采样率（含 352.8 kHz）与无缝保持', '接上 TOPPING DX5 II，先运行 8 档自动握手，再人工核对 DAC 面板读数与稳定性'),
  lockAndRouting('3. 锁屏播控、热插拔与中断恢复复测', '验证锁屏卡片恢复、双向控件及热插拔/闹钟后 96 kHz 稳定保持'),
  dsdAndDop('4. DSD 降级与格式', '核对 DSD 转 PCM、DoP 拦截、常用格式与坏文件跳过');

  const AcceptanceGroupId(this.title, this.description);
  final String title;
  final String description;
}

class TestSubAction {
  const TestSubAction({
    required this.id,
    required this.label,
    required this.description,
    required this.fixtureFiles,
    this.dsdMode = DsdOutputMode.auto,
    this.playbackMode = PlaybackMode.sequential,
  });

  final String id;
  final String label;
  final String description;
  final List<String> fixtureFiles;
  final DsdOutputMode dsdMode;
  final PlaybackMode playbackMode;
}

class AcceptanceTestItem {
  const AcceptanceTestItem({
    required this.id,
    required this.group,
    required this.title,
    required this.subtitle,
    required this.estimatedTime,
    required this.requiresUsbDac,
    required this.observeGuide,
    required this.judgeGuide,
    required this.steps,
    required this.passCriteria,
    required this.failureTags,
    required this.subActions,
    this.supportsRateSweep = false,
    this.dacRateChecklistHz = const [],
  });

  final String id;
  final AcceptanceGroupId group;
  final String title;
  final String subtitle;
  final String estimatedTime;
  final bool requiresUsbDac;
  final String observeGuide;
  final String judgeGuide;
  final List<String> steps;
  final List<String> passCriteria;
  final List<String> failureTags;
  final List<TestSubAction> subActions;
  final bool supportsRateSweep;
  final List<int> dacRateChecklistHz;

  List<String> get fixtureFiles => subActions.isEmpty ? const [] : subActions.first.fixtureFiles;
  DsdOutputMode get desiredDsdMode => subActions.isEmpty ? DsdOutputMode.auto : subActions.first.dsdMode;
  PlaybackMode get desiredPlaybackMode => subActions.isEmpty ? PlaybackMode.sequential : subActions.first.playbackMode;
}

const List<AcceptanceTestItem> acceptanceCatalog = [
  // Group 1
  AcceptanceTestItem(
    id: 'T1',
    group: AcceptanceGroupId.speakerAntiPop,
    title: '扬声器防爆音（暂停/拖动/切歌）与同规格 A/B 真无缝',
    subtitle: '本机扬声器，连续参照与非零点切分对照',
    estimatedTime: '约 1 分钟',
    requiresUsbDac: false,
    observeGuide: '听声是否出现清脆“啪/咔”脉冲爆音；听 6 秒无缝组第 3.0 秒接缝是否如连续原件般平滑无缺口。',
    judgeGuide: '暂停/继续/松手拖动进度/下一首全无爆音，且「拼接组 A→B」第 3.0 秒与「连续原件」听感一致即通过。',
    steps: [
      '按什么：拔掉 USB DAC（确保路由为「本机扬声器」），点「动作 1」，发声时依次按 暂停→继续→拖进度条松手→下一首。',
      '再按什么：依次点「动作 2（拼接组 6秒）」与「动作 3（连续原件 6秒）」分别试听第 3.0 秒前后是否一致。',
      '怎么判断：全过程无瞬间脉冲爆音，且动作 2 第 3 秒交界处听不出任何停顿或咔哒声。',
    ],
    passCriteria: [
      '暂停、继续、松手 Seek、手动下一首均平稳过渡，零脉冲爆音。',
      'gap-a → gap-b（6 秒拼接）第 3 秒交界处零咔哒、零缺口，与 continuous 原件听感一致。',
    ],
    failureTags: ['暂停爆音', '继续爆音', '拖动Seek爆音', '手动切歌爆音', '接缝有咔哒/间隙'],
    subActions: [
      TestSubAction(
        id: 't1_pop',
        label: '动作 1：播放防爆音测试 (poptest-a → b)',
        description: '持续稳态纯音，依次测 暂停 → 继续 → 拖进度松手 → 下一首',
        fixtureFiles: ['poptest-a.flac', 'poptest-b.flac'],
      ),
      TestSubAction(
        id: 't1_gap_ab',
        label: '动作 2：播放无缝拼接组 (gap-a → gap-b, 6秒)',
        description: '仅播 A→B（不再串联原件），重点听第 3.0 秒无缝过渡',
        fixtureFiles: ['gap-a.wav', 'gap-b.wav'],
      ),
      TestSubAction(
        id: 't1_gap_ref',
        label: '动作 3：播放连续原件对照 (continuous, 6秒)',
        description: '未切分连续参考音，用于对比动作 2 的第 3 秒听感',
        fixtureFiles: ['continuous.wav'],
      ),
    ],
  ),

  // Group 2
  AcceptanceTestItem(
    id: 'T2',
    group: AcceptanceGroupId.usbDacRates,
    title: 'USB DAC 8 档原采样率锁定（含 352.8 kHz）与切频过渡',
    subtitle: '以 DAC 实体面板核对八档原采样率，并记录切频听感',
    estimatedTime: '约 2 分钟',
    requiresUsbDac: true,
    supportsRateSweep: true,
    observeGuide: '先看机器自动握手 8 档状态，再对照 DX5 II 前面板每档读数（重点必核 352.8 kHz），并听切频时是否有爆音。',
    judgeGuide: '必须全部 8 档（含 352.8 kHz）在 DX5 II 屏幕都显示为「匹配」，且切频只有短暂静音、无刺耳爆音才可通过。',
    steps: [
      '按什么：连上 DX5 II（调低监听音量），先点下方「一键自动探测 8 档采样率握手」，等待约 2~4 秒。',
      '再按什么：点「动作 1：播 8 档全阶梯」逐首停 2 秒核对 DX5 II 屏幕，如切过太快可点「动作 2」单独核对 352.8 kHz。',
      '怎么判断：下方 8 档屏幕读数（44.1 ~ 384 kHz，含 352.8 kHz）全部点选为「匹配」，且无切频爆音。',
    ],
    passCriteria: [
      '8 档（44.1 / 48 / 88.2 / 96 / 176.4 / 192 / 352.8 / 384 kHz）机器握手与 DX5 II 屏幕读数均准确匹配。',
      '跨规格切换允许短静音重锁，不得产生脉冲爆音。',
    ],
    failureTags: ['DAC锁在48kHz', '352.8k/384k失效', '切频爆音', '切频吞音过多'],
    dacRateChecklistHz: [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000],
    subActions: [
      TestSubAction(
        id: 't2_ladder',
        label: '动作 1：播放 8 档全阶梯 (44.1 → 384 kHz)',
        description: '逐档核对 DX5 II 屏幕读数与切频听感',
        fixtureFiles: [
          'flac44100.flac',
          'flac48000.flac',
          'flac88200.flac',
          'flac96000.flac',
          'flac176400.flac',
          'flac192000.flac',
          'flac352800.flac',
          'flac384000.flac',
        ],
      ),
      TestSubAction(
        id: 't2_3528',
        label: '动作 2：单独复测 352.8 kHz (flac352800)',
        description: '单独锁定 DSD128 DoP 同源母频 352.8 kHz',
        fixtureFiles: ['flac352800.flac'],
      ),
    ],
  ),
  AcceptanceTestItem(
    id: 'T3',
    group: AcceptanceGroupId.usbDacRates,
    title: 'USB DAC 96 kHz 无缝稳态保持与跨规格 / 单声道切换',
    subtitle: '持续观察 DAC 面板与第 3 秒接缝',
    estimatedTime: '约 1.5 分钟',
    requiresUsbDac: true,
    observeGuide: '死盯 DX5 II 屏幕 6 秒：96k 拼接与连续播完过程中不得中途闪回 44.1/48k；跨规格队列逐首跟频。',
    judgeGuide: '6 秒全程稳锁 96 kHz 不闪烁、不掉频、第 3.0 秒零咔哒，且 96→192→48(双/单声道) 准确跟频无爆音。',
    steps: [
      '按什么：点「动作 1（96k 无缝拼接 6秒）」，盯住 DX5 II 屏幕从头到尾 6 秒，可再点「动作 2」对比连续原件。',
      '再按什么：点「动作 3（跨规格 96k→192k→48k 单/双声道）」观察屏幕依序切换至 96 → 192 → 48 kHz 并保持到曲终。',
      '怎么判断：全程不出现播到一半突然掉回 44.1/48 kHz，第 3.0 秒无缝无咔哒，切频/快切/单声道均正常出声无爆音。',
    ],
    passCriteria: [
      'gap96-a → gap96-b 全程 6 秒 DX5 II 稳锁 96 kHz，不失锁闪烁、不半途降频、无接缝咔哒。',
      '192 kHz 与 48 kHz（16b / 24b / 单声道）准确锁频，不降频且无爆音。',
    ],
    failureTags: ['播中掉回44.1/48k', '96k无缝咔哒或闪烁', '单声道异常', '爆音'],
    subActions: [
      TestSubAction(
        id: 't3_gap96',
        label: '动作 1：96k 无缝拼接 (gap96-a → gap96-b, 6秒)',
        description: '验证 96 kHz 6 秒全程稳锁且第 3 秒无缝切换',
        fixtureFiles: ['gap96-a.flac', 'gap96-b.flac'],
      ),
      TestSubAction(
        id: 't3_ref96',
        label: '动作 2：96k 连续原件对照 (continuous96, 6秒)',
        description: '连续 96 kHz 参考曲',
        fixtureFiles: ['continuous96.flac'],
      ),
      TestSubAction(
        id: 't3_cross',
        label: '动作 3：跨规格队列 (96k → 192k → 48k 16/24b/单声道)',
        description: '检验跨采样率不半途掉频与单声道兼容性',
        fixtureFiles: ['flac96000.flac', 'flac192000.flac', 'wav16.wav', 'wav24.wav', 'mono24.wav'],
      ),
    ],
  ),

  // Group 3
  AcceptanceTestItem(
    id: 'T4',
    group: AcceptanceGroupId.lockAndRouting,
    title: '后台与锁屏 / 控制中心媒体组件恢复及双向播控',
    subtitle: '验证 iOS 锁屏控件和后台播放',
    estimatedTime: '约 1.5 分钟',
    requiresUsbDac: false,
    observeGuide: '锁屏上必须出现 Fidelune 媒体卡片（显示歌名/采样率）并响应暂停、播放、上一首、下一首与进度条拖动。',
    judgeGuide: '连播不断音，锁屏媒体卡片清晰可见、所有控件双向同步生效、无爆音，且后台不令 USB DAC 掉回 44.1/48k。',
    steps: [
      '按什么：点「动作 1（启动 96k/192k 循环队列）」（推荐插 USB DAC 一并核对锁屏采样率保持），上滑桌面听 10 秒后按电源键锁屏。',
      '观察什么：唤醒屏幕看锁屏是否有播放控制卡片；依次在锁屏点击：暂停 → 播放 → 下一首（切到 192k）→ 上一首 → 拖进度条。',
      '怎么判断：锁屏卡片正常显示、操控全部即时同步到 App 与 DAC（不掉回 48k），且切歌/拖动无爆音。',
    ],
    passCriteria: [
      '锁屏与控制中心正常展示曲目卡片与实时进度。',
      '锁屏暂停、播放、上一首、下一首、进度条拖动全部双向同步且无爆音。',
      '后台及锁屏切歌期间 USB DAC 仍稳锁原采样率（96 / 192 kHz）。',
    ],
    failureTags: ['锁屏仍无媒体组件', '锁屏控件无响应', '后台掉回44.1/48k', '锁屏切歌爆音'],
    subActions: [
      TestSubAction(
        id: 't4_lock',
        label: '动作 1：启动后台与锁屏队列 (96k ↔ 192k ↔ 44.1k)',
        description: '列表循环，包含 12 秒 96kHz 曲目，锁屏操作更从容',
        fixtureFiles: ['flac96000.flac', 'flac192000.flac', 'flac44100.flac', 'alac96.m4a'],
        playbackMode: PlaybackMode.repeatAll,
      ),
    ],
  ),
  AcceptanceTestItem(
    id: 'T5',
    group: AcceptanceGroupId.lockAndRouting,
    title: 'USB 热插拔防外放 + 插回 / 计时器中断后 96 kHz 稳定保持',
    subtitle: '使用 12 秒 96 kHz 曲目，验证路由隔离和中断恢复',
    estimatedTime: '约 1.5 分钟',
    requiresUsbDac: true,
    observeGuide: '拔线秒停绝不外放；插回继续后盯住 DX5 II 屏幕直到 12 秒播完，以及 10 秒计时器关闭续播后均稳定保持 96 kHz。',
    judgeGuide: '拔出零外放 + 插回恢复 96 kHz 不半途掉回 44.1k + 计时器中断结束后正常续播并锁在 96 kHz（手动暂停不被误拉起）。',
    steps: [
      '按什么（热插拔）：接好 USB DAC，点「动作 1（12秒 96k 循环）」，播到第 3 秒直接拔 USB 线 → 确认手机不外放 → 等 2 秒插回点「继续」盯到曲终。',
      '按什么（中断）：保持 96k 播放打开 iPhone「时钟」设 10 秒计时器，响铃时看音乐是否暂停，点关闭计时器看是否自动恢复 96 kHz。',
      '追加验证：手动暂停后用 5 秒计时器闹铃一次，关闭闹铃时原本暂停的音乐不得误自动起播。',
    ],
    passCriteria: [
      '拔出 USB DAC 秒停零外放；插回继续后 DX5 II 锁回 96 kHz 且不再中途掉回 44.1/48k。',
      '系统计时器中断暂停后关闭闹铃可自动续播并保持 96 kHz；手动暂停遇中断不误起播。',
    ],
    failureTags: ['拔出后意外外放', '插回/续播降回44.1/48k', '中断后不恢复或假播放', '原暂停被误拉起'],
    subActions: [
      TestSubAction(
        id: 't5_hold96',
        label: '动作 1：启动 96 kHz 12 秒稳态测试 (循环)',
        description: '专用于 USB 热插拔与闹钟中断后采样率保持验证',
        fixtureFiles: ['flac96000.flac'],
        playbackMode: PlaybackMode.repeatAll,
      ),
    ],
  ),

  AcceptanceTestItem(
    id: 'T6',
    group: AcceptanceGroupId.dsdAndDop,
    title: 'DSD 转 PCM 与 DoP 拦截',
    subtitle: '本版本关闭 DoP，强制请求仅用于验证原生播放入口的拒绝结果',
    estimatedTime: '约 30 秒',
    requiresUsbDac: false,
    observeGuide: '先确认 DoP 请求被拦截并保持无声，再分别检查 DSD64 安全拦截和 DSD128 PCM 播放。',
    judgeGuide: '出现「本版本禁止 DoP 输出」，降级播放时链路显示 DSD 解码为 PCM。',
    steps: [
      '断开 USB，调低扬声器音量，点「验证 DoP 拦截」。确认提示出现且无声。',
      '点「检查 DSD64 拦截」，确认提示且无声。单独播放 DSD128，检查声音及 PCM 链路。DSD64 解除限制前 T6 保持待验。',
    ],
    passCriteria: ['强制 DoP 请求被拦截且未输出音频。', '两种 DSF 均正常转换为 PCM，未出现白噪或爆音。'],
    failureTags: ['DoP 未拦截', 'DSD 转 PCM 失败', '有异常噪音'],
    subActions: [
      TestSubAction(
        id: 't6_denied', label: '验证 DoP 拦截', description: '向原生入口发出会被拒绝的请求',
        fixtureFiles: ['dsd64.dsf'], dsdMode: DsdOutputMode.dop,
      ),
      TestSubAction(
        id: 't6_hold', label: '检查 DSD64 拦截', description: '确认 DSD64 安全提示且无声',
        fixtureFiles: ['dsd64.dsf'], dsdMode: DsdOutputMode.pcm,
      ),
      TestSubAction(
        id: 't6_pcm', label: '播放 DSD128 转 PCM', description: '检查 DSD128 降级播放',
        fixtureFiles: ['dsd128.dsf'], dsdMode: DsdOutputMode.pcm,
      ),
    ],
  ),
  AcceptanceTestItem(
    id: 'T7',
    group: AcceptanceGroupId.dsdAndDop,
    title: '常用格式和坏文件恢复',
    subtitle: '包含无损、有损、坏文件、短曲和正常末曲',
    estimatedTime: '约 30 秒',
    requiresUsbDac: false,
    observeGuide: '依次核对每格式能出声、坏文件被报告且队列最终继续。',
    judgeGuide: '预期坏文件跳过一次，末曲正常出声，无卡死或爆音。',
    steps: ['点「播放格式验证队列」，等队列播完。'],
    passCriteria: ['ALAC、WavPack、MP3、AAC、Opus 正常解码。', '坏文件报告后跳过，后续短曲和正常末曲照常播放。'],
    failureTags: ['正常格式无声', '坏文件卡住队列', '切换爆音'],
    subActions: [
      TestSubAction(
        id: 't7_formats', label: '播放格式验证队列', description: '自动进入后续曲目',
        fixtureFiles: ['alac96.m4a', 'wv96.wv', 'lossy.mp3', 'lossy.aac', 'opus48.opus', 'invalid.flac', 'short.wav', 'flac48000.flac'],
      ),
    ],
  ),
];

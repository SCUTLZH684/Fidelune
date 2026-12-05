import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'supplemental_verify_page.dart';

const String kFideluneAppMode = String.fromEnvironment(
  'FIDELUNE_APP_MODE',
  defaultValue: 'standard',
);

void main() => runApp(const FideluneVerifyApp());

class FideluneVerifyApp extends StatelessWidget {
  const FideluneVerifyApp({super.key, this.appMode = kFideluneAppMode});

  final String appMode;

  @override
  Widget build(BuildContext context) {
    final isSupplemental = appMode == 'supplemental';
    return MaterialApp(
      title: isSupplemental ? 'Fidelune 补充验收' : 'Fidelune 文件验证',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1B5E8A),
        scaffoldBackgroundColor: const Color(0xFFF5F7FA),
        useMaterial3: true,
      ),
      home: isSupplemental
          ? const SupplementalVerifyPage()
          : const GuidedVerifyPage(),
    );
  }
}

class GuidedVerifyPage extends StatefulWidget {
  const GuidedVerifyPage({super.key});

  @override
  State<GuidedVerifyPage> createState() => _GuidedVerifyPageState();
}

class _GuidedVerifyPageState extends State<GuidedVerifyPage>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel('fidelune/p1t3');

  Map<String, dynamic> _state = {};
  bool _busy = false;
  String _progressText = '';
  double? _progressFraction;
  String? _toastMessage;

  // Local selections for human observation pills
  String _visibleChoice = 'pass';
  String _exportChoice = 'pass';
  String _storageChoice = 'pass';
  String _offloadChoice = 'delete_only';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler(_handleNativeCallback);
    _loadState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final currentStage = _state['stage']?.toString();
      if (currentStage == 'lock_screen' && _state['lockTestStarted'] == true) {
        _invoke('guidedCheckLockScreenStatus');
      } else if (!_busy) {
        _loadState(silent: true);
      }
    }
  }

  Future<dynamic> _handleNativeCallback(MethodCall call) async {
    if (call.method == 'onProgress' && call.arguments is Map) {
      final map = call.arguments as Map;
      if (mounted) {
        setState(() {
          _progressText = map['message']?.toString() ?? '';
          final f = map['fraction'];
          _progressFraction = f is num ? f.toDouble() : null;
        });
      }
    }
    return null;
  }

  Map<String, dynamic> _deepStringMap(Map<dynamic, dynamic> raw) {
    return raw.map((key, value) {
      if (value is Map) {
        return MapEntry(key.toString(), _deepStringMap(value));
      } else if (value is List) {
        return MapEntry(
          key.toString(),
          value
              .map((e) => e is Map ? _deepStringMap(e) : e)
              .toList(growable: false),
        );
      }
      return MapEntry(key.toString(), value);
    });
  }

  Future<void> _loadState({bool silent = false}) async {
    if (!silent) {
      setState(() => _busy = true);
    }
    try {
      final dynamic res = await _channel.invokeMethod<dynamic>('guidedGetState');
      if (!mounted) return;
      if (res is Map) {
        _applyState(_deepStringMap(res));
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _toastMessage = '读取当前进度失败，请稍后重试。');
      }
    } finally {
      if (!silent && mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _invoke(
    String method, [
    Map<String, dynamic>? args,
    String? loadingLabel,
  ]) async {
    setState(() {
      _busy = true;
      _toastMessage = null;
      _progressText = loadingLabel ?? '正在处理，请稍候…';
      _progressFraction = null;
    });
    try {
      final dynamic res = await _channel.invokeMethod<dynamic>(method, args);
      if (!mounted) return;
      if (res is Map) {
        final mapped = _deepStringMap(res);
        if (mapped.containsKey('stage')) {
          _applyState(mapped);
        } else if (mapped['exported'] == true) {
          setState(() => _toastMessage = '验收报告已准备好，请在下方选择保存位置。');
        }
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _toastMessage = '操作未能完成，请重试或直接导出当前报告。');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progressText = '';
          _progressFraction = null;
        });
      }
    }
  }

  void _applyState(Map<String, dynamic> mapped) {
    setState(() {
      _state = mapped;
      if (mapped['obsFilesVisible'] is String) {
        _visibleChoice = mapped['obsFilesVisible'] as String;
      }
      if (mapped['obsFilesExport'] is String) {
        _exportChoice = mapped['obsFilesExport'] as String;
      }
      if (mapped['obsStorageNormal'] is String) {
        _storageChoice = mapped['obsStorageNormal'] as String;
      }
      if (mapped['obsOffloadEntry'] is String) {
        _offloadChoice = mapped['obsOffloadEntry'] as String;
      }
    });
  }

  List<Map<String, dynamic>> _checks() {
    final raw = _state['checks'];
    if (raw is! List) return const [];
    return raw.whereType<Map<String, dynamic>>().toList();
  }

  Future<void> _showDeleteConfirmDialog() async {
    final title = _state['deleteCandidateTitle']?.toString() ?? '测试音频样本';
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 40),
        title: const Text('确认永久删除原始音频吗？'),
        content: Text(
          '你即将永久删除临时合成文件「$title」。\n\n'
          '真实使用时此操作无法撤销（这不会影响手机上的 Build 20 或任何个人音乐）。\n\n'
          '你可以先点「取消」体验保留保护，再点「永久删除」完成验证。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消（保留文件）'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('永久删除测试文件'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed == null) return;
    await _invoke(
      'guidedConfirmDeleteTest',
      {'confirmed': confirmed},
      confirmed ? '正在安全删除测试样本…' : '正在核验文件是否完整保留…',
    );
  }

  Future<void> _confirmResetAll() async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重新开始一轮测试？'),
        content: const Text(
          '这会清空本次测试生成的临时音频与进度记录，回到初始页面。\n不会影响你已导出到外部的备份文件，也绝不触碰 Build 20。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认重新开始'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    await _invoke('guidedResetAll', null, '正在重置测试环境…');
  }

  @override
  Widget build(BuildContext context) {
    final stage = _state['stage']?.toString() ?? 'welcome';
    final stepIdx = (_state['currentStepIndex'] as num?)?.toInt() ?? 0;
    final totalSteps = (_state['totalSteps'] as num?)?.toInt() ?? 6;
    final checks = _checks();
    final passCount = checks.where((c) => c['status'] == 'pass').length;
    final failCount = checks.where((c) => c['status'] == 'fail').length;
    final banner = _state['bannerMessage']?.toString() ?? '准备就绪，按提示点击即可完成真机验证。';
    final bannerIsError = _state['bannerIsError'] == true;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Fidelune 文件验证'),
        centerTitle: false,
        actions: [
          TextButton.icon(
            onPressed: _busy
                ? null
                : () => _invoke(
                      'exportAndShareAcceptanceReport',
                      null,
                      '正在打包完整验收报告…',
                    ),
            icon: const Icon(Icons.ios_share, size: 18),
            label: const Text('导出报告'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _buildProgressCard(
            stepIdx: stepIdx,
            totalSteps: totalSteps,
            passCount: passCount,
            failCount: failCount,
            totalChecks: checks.length,
            banner: banner,
            bannerIsError: bannerIsError,
          ),
          if (_toastMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFE8F4FD),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _toastMessage!,
                style: const TextStyle(fontSize: 13, color: Color(0xFF104A73)),
              ),
            ),
          ],
          const SizedBox(height: 14),
          _buildActiveStageCard(stage),
          if (checks.isNotEmpty) ...[
            const SizedBox(height: 18),
            _buildChecklistCard(checks),
          ],
          if (stage != 'welcome') ...[
            const SizedBox(height: 16),
            Center(
              child: TextButton(
                onPressed: _busy ? null : _confirmResetAll,
                child: const Text(
                  '重新开始一轮测试',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressCard({
    required int stepIdx,
    required int totalSteps,
    required int passCount,
    required int failCount,
    required int totalChecks,
    required String banner,
    required bool bannerIsError,
  }) {
    final double ratio = totalSteps > 0 ? (stepIdx / totalSteps).clamp(0.0, 1.0) : 0.0;
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  stepIdx == 0
                      ? '准备开始'
                      : (stepIdx >= totalSteps ? '全部阶段已完成' : '当前进度：第 $stepIdx / $totalSteps 步'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                if (totalChecks > 0)
                  Text(
                    failCount > 0
                        ? '通过 $passCount · 异常 $failCount'
                        : '已通过 $passCount / $totalChecks 项',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: failCount > 0 ? Colors.red.shade700 : const Color(0xFF1E7E34),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                minHeight: 8,
                value: _busy ? _progressFraction : ratio,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _busy ? _progressText : banner,
              style: TextStyle(
                fontSize: 14,
                height: 1.4,
                color: bannerIsError ? Colors.red.shade700 : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveStageCard(String stage) {
    switch (stage) {
      case 'welcome':
        return _stageShell(
          icon: Icons.play_circle_fill_rounded,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 1 步：一键运行自动检查',
          children: [
            const Text(
              '点击下方按钮后，App 会自动生成安全测试音频，并连续完成文件夹权限、同名专辑隔离、零重复扫描、无损整轨拆分与合并、500 首压测、中断恢复、封面去重和清理缓存等核心测试（约需 30 秒）。',
              style: TextStyle(fontSize: 14, height: 1.5),
            ),
            const SizedBox(height: 12),
            _safetyNote('安全承诺：全程只使用自动生成的临时测试文件，绝不触碰你手机里的 Build 20 或任何个人音乐。'),
            const SizedBox(height: 16),
            _primaryButton(
              label: '开始测试',
              onPressed: _busy
                  ? null
                  : () => _invoke(
                        'guidedRunAutomatedSuite',
                        null,
                        '正在启动全自动核心检查…',
                      ),
            ),
          ],
        );

      case 'confirm_delete':
        final cancelDone = _state['deleteCancelVerified'] == true;
        return _stageShell(
          icon: Icons.verified_user_rounded,
          iconColor: Colors.orange.shade700,
          title: '第 2 步：体验永久删除安全确认',
          children: [
            Text(
              cancelDone
                  ? '取消保留保护已通过！现在请再点一次下方按钮，在弹窗中选择「永久删除测试文件」，确认真正删除也能正常工作。'
                  : '大部分自动测试已经跑完！接下来需要你亲手点一次删除确认弹窗：建议先点「取消」确认不会误删，再点「永久删除测试文件」。',
              style: const TextStyle(fontSize: 14, height: 1.5),
            ),
            const SizedBox(height: 12),
            _safetyNote('只删除 1 首临时合成的测试文件，完全不影响手机里的 Build 20 或个人曲库。'),
            const SizedBox(height: 16),
            _primaryButton(
              label: cancelDone ? '再次点击并确认删除测试文件' : '测试永久删除保护',
              onPressed: _busy ? null : _showDeleteConfirmDialog,
            ),
          ],
        );

      case 'files_app':
        final backedUp = _state['playlistBackedUp'] == true;
        final verified = _state['filesAppVerified'] == true;
        final verifySummary = _state['filesAppSummary']?.toString();
        return _stageShell(
          icon: Icons.folder_copy_rounded,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 3 步：去苹果「文件」App 验证一次',
          children: [
            const Text(
              '为了确认你在系统「文件」App 里能自由整理和导出音乐，请按顺序完成这 3 件小事（只需切出去一次）：',
              style: TextStyle(fontSize: 14, height: 1.5),
            ),
            const SizedBox(height: 10),
            _numberedStep(
              1,
              '先点下方按钮把歌单备份保存到「我的 iPhone」下（在弹出的分享菜单里点「存储到“文件”」→ 选「我的 iPhone」→ 点「存储」）。',
            ),
            const SizedBox(height: 8),
            _primaryOutlinedButton(
              label: backedUp ? '已准备歌单备份（可重新保存）' : '1. 先把歌单备份存到「文件」App',
              onPressed: _busy
                  ? null
                  : () => _invoke(
                        'guidedSharePlaylistBackup',
                        null,
                        '正在准备歌单备份…',
                      ),
            ),
            const SizedBox(height: 12),
            _numberedStep(
              2,
              '打开苹果自带的「文件」App → 底部「浏览」→「我的 iPhone」→「Fidelune P1-T3」：\n'
              '• 确认里面只看到「Music」文件夹，没有杂乱内部文件；\n'
              '• 点进「Music」，对最上面的 3 个中文测试文件分别操作：\n'
              '  ① 长按「请拷出我.wav」→ 拷贝 → 粘贴到「我的 iPhone」（留作外部备份）；\n'
              '  ② 长按「请把我改名.wav」→ 重新命名（随便改个名字）；\n'
              '  ③ 长按「请把我删掉.wav」→ 删除。',
            ),
            const SizedBox(height: 8),
            _numberedStep(3, '操作完切回这里，点击下方按钮自动核验，并选一下你的观察结果。'),
            const SizedBox(height: 12),
            _primaryButton(
              label: verified ? '重新自动核验文件变动' : '2. 我已操作完，开始自动核验',
              onPressed: _busy
                  ? null
                  : () => _invoke(
                        'guidedVerifyFilesAppActions',
                        null,
                        '正在核验「文件」App 中的改动…',
                      ),
            ),
            if (verifySummary != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF7EE),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  verifySummary,
                  style: const TextStyle(fontSize: 13, color: Color(0xFF1B5E20)),
                ),
              ),
            ],
            const Divider(height: 28),
            _choiceQuestion(
              question: '你在「文件」App 里是否只看到「Music」文件夹，没有杂乱内部文件？',
              value: _visibleChoice,
              options: const [
                ('pass', '正常'),
                ('fail', '异常'),
                ('unsure', '无法判断'),
              ],
              onChanged: (v) => setState(() => _visibleChoice = v),
            ),
            const SizedBox(height: 12),
            _choiceQuestion(
              question: '是否能顺畅拷出测试音乐并保存歌单备份到外部？',
              value: _exportChoice,
              options: const [
                ('pass', '正常'),
                ('fail', '异常'),
                ('unsure', '无法判断'),
              ],
              onChanged: (v) => setState(() => _exportChoice = v),
            ),
            const SizedBox(height: 16),
            _primaryButton(
              label: '确认结果并进入锁屏测试',
              onPressed: _busy
                  ? null
                  : () => _invoke(
                        'guidedSubmitFilesObservations',
                        {
                          'visible': _visibleChoice,
                          'exported': _exportChoice,
                        },
                        '正在保存你的确认结果…',
                      ),
            ),
          ],
        );

      case 'lock_screen':
        final started = _state['lockTestStarted'] == true;
        final finished = _state['lockTestFinished'] == true;
        final passed = _state['lockTestPassed'] == true;
        final lockSummary = _state['lockTestSummary']?.toString();
        return _stageShell(
          icon: Icons.lock_clock_rounded,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 4 步：锁屏连续播放测试',
          children: [
            const Text(
              '请确认手机已设置锁屏密码（音量可调小一点）。\n'
              '点击下方「开始锁屏测试」后，立刻按电源键锁屏，静等约 45 秒再解锁回到这里，App 会自动检查锁屏切歌和读取是否正常。',
              style: TextStyle(fontSize: 14, height: 1.5),
            ),
            if (lockSummary != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: passed ? const Color(0xFFEAF7EE) : const Color(0xFFFFF6E5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  lockSummary,
                  style: TextStyle(
                    fontSize: 13,
                    color: passed ? const Color(0xFF1B5E20) : const Color(0xFF8A5300),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (!started || finished)
              _primaryButton(
                label: passed ? '重新测一次锁屏播放' : '开始锁屏测试（点完立刻锁屏等 45 秒）',
                onPressed: _busy
                    ? null
                    : () => _invoke(
                          'guidedStartLockScreenTest',
                          null,
                          '正在启动锁屏测试音频…',
                        ),
              ),
            if (started && !finished) ...[
              _primaryButton(
                label: '刷新查看锁屏检查结果',
                onPressed: _busy
                    ? null
                    : () => _invoke(
                          'guidedCheckLockScreenStatus',
                          null,
                          '正在读取锁屏测试结果…',
                        ),
              ),
              const SizedBox(height: 8),
              _primaryOutlinedButton(
                label: '停止测试声音',
                onPressed: _busy ? null : () => _invoke('guidedStopLockScreenTest'),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                if (passed)
                  Expanded(
                    child: _primaryButton(
                      label: '进入下一步',
                      onPressed: _busy
                          ? null
                          : () => _invoke('guidedAdvanceFromLockScreen', {'skipped': false}),
                    ),
                  )
                else
                  Expanded(
                    child: TextButton(
                      onPressed: _busy
                          ? null
                          : () => _invoke('guidedAdvanceFromLockScreen', {'skipped': true}),
                      child: const Text('暂时跳过锁屏测试，进入下一步'),
                    ),
                  ),
              ],
            ),
          ],
        );

      case 'restart_and_storage':
        final coldDone = _state['coldRestartChecked'] == true;
        final coldPass = _state['coldRestartPassed'] == true;
        return _stageShell(
          icon: Icons.restart_alt_rounded,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 5 步：重开核验与查看系统储存空间',
          children: [
            if (coldDone) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: coldPass ? const Color(0xFFEAF7EE) : const Color(0xFFFFECEC),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  coldPass
                      ? '重开后自动复查已通过：未对已扫描歌曲做任何重复解析。'
                      : '重开后检测到额外读取，已记录到报告中。',
                  style: TextStyle(
                    fontSize: 13,
                    color: coldPass ? const Color(0xFF1B5E20) : Colors.red.shade800,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            _numberedStep(
              1,
              '打开苹果「设置」→「通用」→「iPhone 储存空间」→「Fidelune P1-T3」，看一眼占用空间是否正常，同时留意页面里有没有蓝色的「卸载 App」按钮。',
            ),
            const SizedBox(height: 8),
            _numberedStep(
              2,
              coldDone
                  ? '你已完成关闭重开核验，选好下方两个观察结果即可继续。'
                  : '把本 App 从后台向上划掉彻底关闭，再重新打开（重开后会自动完成复查）。',
            ),
            const Divider(height: 24),
            _choiceQuestion(
              question: '系统「iPhone 储存空间」里显示的占用大小是否合理？',
              value: _storageChoice,
              options: const [
                ('pass', '正常'),
                ('fail', '偏大异常'),
                ('unsure', '无法判断'),
              ],
              onChanged: (v) => setState(() => _storageChoice = v),
            ),
            const SizedBox(height: 12),
            _choiceQuestion(
              question: '储存空间页面里是否显示了蓝色「卸载 App」按钮？',
              value: _offloadChoice,
              options: const [
                ('has_offload', '有卸载按钮'),
                ('delete_only', '只有删除 App'),
                ('unsure', '还没看'),
              ],
              onChanged: (v) => setState(() => _offloadChoice = v),
            ),
            const SizedBox(height: 16),
            _primaryButton(
              label: '保存记录并进入最后一步',
              onPressed: _busy
                  ? null
                  : () => _invoke(
                        'guidedSubmitStorageAndPrepareUpgrade',
                        {
                          'storage': _storageChoice,
                          'offload': _offloadChoice,
                        },
                        '正在锁定升级前数据快照…',
                      ),
            ),
          ],
        );

      case 'upgrade_check':
        return _stageShell(
          icon: Icons.system_update_rounded,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 6 步：验证覆盖升级后数据不丢失',
          children: [
            _safetyNote(
              '重要提醒：请保留手机上当前的测试 App（千万不要先删掉），也绝不要动 Build 20。',
            ),
            const SizedBox(height: 12),
            _numberedStep(1, '先点下方「先导出阶段报告」留存一份备份到手机文件夹。'),
            const SizedBox(height: 8),
            _numberedStep(
              2,
              '用电脑 Sideloadly，使用同一个免费 Apple ID，直接把电脑桌面上的第 2 版测试包覆盖安装到手机，装好后重新打开本 App，就会自动核对音乐和曲库是否 100% 完好！',
            ),
            const SizedBox(height: 14),
            _primaryButton(
              label: '先导出阶段验收报告',
              onPressed: _busy
                  ? null
                  : () => _invoke(
                        'exportAndShareAcceptanceReport',
                        null,
                        '正在打包阶段验收报告…',
                      ),
            ),
            const SizedBox(height: 8),
            _primaryOutlinedButton(
              label: '暂不测升级，直接结束并导出报告',
              onPressed: _busy
                  ? null
                  : () => _invoke('guidedSkipUpgrade', null, '正在整理最终结果…'),
            ),
          ],
        );

      case 'complete':
      default:
        final upSummary = _state['upgradeSummary']?.toString();
        final upFailed = _state['upgradePassed'] == false;
        return _stageShell(
          icon: upFailed ? Icons.error_rounded : Icons.check_circle_rounded,
          iconColor: upFailed ? Colors.red.shade700 : const Color(0xFF1E7E34),
          title: upFailed ? '测试流程结束（发现异常项）' : '全部测试流程已完成！',
          children: [
            if (upSummary != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: upFailed ? const Color(0xFFFFECEC) : const Color(0xFFEAF7EE),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  upSummary,
                  style: TextStyle(
                    fontSize: 13,
                    color: upFailed ? Colors.red.shade800 : const Color(0xFF1B5E20),
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            const Text(
              '所有机器检测指标与你的真机观察记录均已自动汇总。现在点击下方按钮一键导出完整验收报告，保存到「文件」App 或直接发回电脑即可。',
              style: TextStyle(fontSize: 14, height: 1.5),
            ),
            const SizedBox(height: 16),
            _primaryButton(
              label: '一键导出完整验收报告',
              onPressed: _busy
                  ? null
                  : () => _invoke(
                        'exportAndShareAcceptanceReport',
                        null,
                        '正在导出完整验收报告…',
                      ),
            ),
            const SizedBox(height: 14),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text(
                '可选收尾：验证删除测试 App（务必先导出报告）',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              children: [
                _safetyNote(
                  '安全红线：以下操作仅针对本测试 App，严禁触碰手机上的 Build 20 或任何个人曲库！',
                ),
                const SizedBox(height: 8),
                const Text(
                  '1. 确认你已把「验收报告」「歌单备份」和「请拷出我.wav」都保存在本 App 外部（例如「我的 iPhone」下）。\n'
                  '2. 回到手机桌面长按本测试 App 选择「删除 App」后，打开「文件」App 确认本测试 App 的文件夹已清空，而你保存在外部的备份与报告 100% 完好留存。',
                  style: TextStyle(fontSize: 13, height: 1.5),
                ),
              ],
            ),
          ],
        );
    }
  }

  Widget _buildChecklistCard(List<Map<String, dynamic>> checks) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '测试进度一览',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            for (final item in checks) _buildCheckRow(item),
          ],
        ),
      ),
    );
  }

  Widget _buildCheckRow(Map<String, dynamic> item) {
    final status = item['status']?.toString() ?? 'pending';
    final title = item['title']?.toString() ?? '';
    final summary = item['summary']?.toString() ?? '';

    IconData icon;
    Color color;
    switch (status) {
      case 'pass':
        icon = Icons.check_circle_rounded;
        color = const Color(0xFF1E7E34);
      case 'fail':
        icon = Icons.cancel_rounded;
        color = Colors.red.shade700;
      case 'waiting':
        icon = Icons.schedule_rounded;
        color = const Color(0xFF1B5E8A);
      case 'unsure':
      case 'skipped':
      case 'env_limited':
        icon = Icons.info_rounded;
        color = Colors.orange.shade700;
      default:
        icon = Icons.radio_button_unchecked_rounded;
        color = Colors.grey.shade400;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                ),
                if (summary.isNotEmpty)
                  Text(
                    summary,
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stageShell({
    required IconData icon,
    required Color iconColor,
    required String title,
    required List<Widget> children,
  }) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: iconColor, size: 26),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _safetyNote(String text) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4E5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFFCC80)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.shield_rounded, color: Colors.orange.shade800, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, height: 1.4, color: Colors.orange.shade900),
            ),
          ),
        ],
      ),
    );
  }

  Widget _numberedStep(int num, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 11,
          backgroundColor: const Color(0xFFE3F0FA),
          child: Text(
            '$num',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Color(0xFF1B5E8A),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: const TextStyle(fontSize: 13.5, height: 1.45)),
        ),
      ],
    );
  }

  Widget _choiceQuestion({
    required String question,
    required String value,
    required List<(String, String)> options,
    required ValueChanged<String> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          question,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final opt in options)
              ChoiceChip(
                label: Text(opt.$2),
                selected: value == opt.$1,
                onSelected: _busy ? null : (_) => onChanged(opt.$1),
              ),
          ],
        ),
      ],
    );
  }

  Widget _primaryButton({required String label, required VoidCallback? onPressed}) {
    return SizedBox(
      height: 48,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        child: Text(label),
      ),
    );
  }

  Widget _primaryOutlinedButton({
    required String label,
    required VoidCallback? onPressed,
  }) {
    return SizedBox(
      height: 44,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        child: Text(label),
      ),
    );
  }
}

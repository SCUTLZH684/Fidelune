import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class SupplementalVerifyPage extends StatefulWidget {
  const SupplementalVerifyPage({super.key});

  @override
  State<SupplementalVerifyPage> createState() => _SupplementalVerifyPageState();
}

class _SupplementalVerifyPageState extends State<SupplementalVerifyPage>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel('fidelune/p1t3');

  Map<String, dynamic> _state = {};
  bool _busy = false;
  String? _toastMessage;

  // Minimal human observation choices
  String _coexistChoice = 'pass';
  String _folderChoice = 'pass';
  String _deletedClearedChoice = 'pass';
  String _backupIntactChoice = 'pass';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final currentStage = _state['stage']?.toString();
      if (currentStage == 'external_lock_screen' &&
          _state['lockTestStarted'] == true &&
          _state['lockTestFinished'] != true) {
        _invoke('supplementCheckLockScreen');
      } else if (!_busy) {
        _loadState(silent: true);
      }
    }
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
    if (!silent) setState(() => _busy = true);
    try {
      final dynamic res =
          await _channel.invokeMethod<dynamic>('supplementGetState');
      if (!mounted) return;
      if (res is Map) {
        _applyState(_deepStringMap(res));
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _toastMessage = '读取当前进度失败，请稍后重试。');
      }
    } finally {
      if (!silent && mounted) setState(() => _busy = false);
    }
  }

  void _applyState(Map<String, dynamic> next) {
    setState(() {
      _state = next;
      _toastMessage = null;
      final c1 = next['obsCoexistSafe']?.toString();
      if (c1 != null && c1.isNotEmpty) _coexistChoice = c1;
      final c2 = next['obsIsolatedFolderVisible']?.toString();
      if (c2 != null && c2.isNotEmpty) _folderChoice = c2;
      final c3 = next['obsDeletedCleared']?.toString();
      if (c3 != null && c3.isNotEmpty) _deletedClearedChoice = c3;
      final c4 = next['obsBackupIntact']?.toString();
      if (c4 != null && c4.isNotEmpty) _backupIntactChoice = c4;
    });
  }

  Future<void> _invoke(
    String method, [
    Map<String, dynamic>? args,
    String? successToast,
  ]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _toastMessage = null;
    });
    try {
      final dynamic res = await _channel.invokeMethod<dynamic>(method, args);
      if (!mounted) return;
      if (res is Map) {
        final mapped = _deepStringMap(res);
        if (mapped.containsKey('stage')) {
          _applyState(mapped);
        }
      }
      if (successToast != null) {
        setState(() => _toastMessage = successToast);
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _toastMessage = '刚才的操作未完成，请稍后重试。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportReport() async {
    await _invoke(
      'supplementExportReport',
      null,
      '已弹出系统分享界面，请选择「存储到『文件』」保存完整补测报告。',
    );
  }

  Future<void> _confirmReset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重新开始补充测试？'),
        content: const Text('这会清空本补测应用里的记录，不影响手机上其他应用和外部备份。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('重新开始'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _invoke('supplementReset');
    }
  }

  @override
  Widget build(BuildContext context) {
    final stage = _state['stage']?.toString() ?? 'welcome';
    final stepIdx = (_state['currentStepIndex'] as num?)?.toInt() ?? 0;
    final totalSteps = (_state['totalSteps'] as num?)?.toInt() ?? 5;
    final banner = _state['bannerMessage']?.toString() ?? '';
    final bannerErr = _state['bannerIsError'] == true;
    final checks = (_state['checks'] as List?)
            ?.whereType<Map>()
            .map((e) => _deepStringMap(e))
            .toList() ??
        const <Map<String, dynamic>>[];

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Fidelune 补充验收',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        actions: [
          TextButton.icon(
            onPressed: _busy ? null : _exportReport,
            icon: const Icon(Icons.ios_share, size: 18),
            label: const Text('导出报告'),
          ),
          IconButton(
            tooltip: '重新开始',
            onPressed: _busy ? null : _confirmReset,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
          children: [
            _buildProgressHeader(stepIdx, totalSteps, stage),
            const SizedBox(height: 12),
            if (banner.isNotEmpty) _buildStatusBanner(banner, bannerErr),
            if (_toastMessage != null) ...[
              const SizedBox(height: 8),
              _buildInfoChip(_toastMessage!),
            ],
            const SizedBox(height: 14),
            _buildStageCard(stage),
            const SizedBox(height: 18),
            if (checks.isNotEmpty) _buildChecklistCard(checks),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressHeader(int stepIdx, int totalSteps, String stage) {
    final frac = totalSteps > 0 ? (stepIdx / totalSteps).clamp(0.0, 1.0) : 0.0;
    final label = stage == 'welcome'
        ? '准备就绪 · 仅测 3 项收尾内容'
        : stage == 'complete'
            ? '全部补充测试已完成'
            : '第 $stepIdx / $totalSteps 步';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0D000000),
            blurRadius: 10,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.verified_outlined,
                  size: 18, color: Color(0xFF1B5E8A)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              Text(
                '${(frac * 100).round()}%',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1B5E8A),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: _busy ? null : frac,
              minHeight: 7,
              backgroundColor: const Color(0xFFE7EEF4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBanner(String msg, bool isError) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isError ? const Color(0xFFFFF0F0) : const Color(0xFFEAF4FB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isError ? const Color(0xFFE5A4A4) : const Color(0xFFBBD8EC),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isError ? Icons.warning_amber_rounded : Icons.info_outline,
            size: 18,
            color: isError ? Colors.red.shade700 : const Color(0xFF1B5E8A),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              msg,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.4,
                color: isError ? Colors.red.shade900 : const Color(0xFF123C58),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoChip(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF7EE),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 13, color: Color(0xFF1B5E20)),
      ),
    );
  }

  Widget _buildStageCard(String stage) {
    switch (stage) {
      case 'welcome':
        return _stageShell(
          icon: Icons.rocket_launch_rounded,
          iconColor: const Color(0xFF1B5E8A),
          title: '专项补充测试',
          children: [
            const Text(
              '本应用与你手机上已有的测试版和正式播放器完全隔离，只验证最后 3 项未收尾内容：',
              style: TextStyle(fontSize: 14, height: 1.5),
            ),
            const SizedBox(height: 8),
            const Text(
              '1. 独立空间互不干扰\n'
              '2. 外部拷入音频锁屏读取与新增自动发现\n'
              '3. 删除本补测应用后重装并完整恢复',
              style: TextStyle(fontSize: 13.5, height: 1.55, color: Color(0xFF2D3A46)),
            ),
            const SizedBox(height: 14),
            _safetyNote(
              '全程不会修改或删除手机上已有的测试版与正式播放器，请放心操作。',
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : () => _invoke('supplementStartFresh'),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('开始补充测试'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _invoke('supplementEnterReinstallRestore'),
                icon: const Icon(Icons.restore_rounded),
                label: const Text('我已删掉重装，继续恢复验证'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
              ),
            ),
          ],
        );

      case 'isolation':
        final samplesExported = _state['samplesExported'] == true;
        return _stageShell(
          icon: Icons.layers_outlined,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 1 步：确认独立空间并准备外部音频',
          children: [
            const Text(
              '请快速确认以下两点，然后导出 3 首现成测试音频到苹果「文件」App 的外部文件夹（例如新建一个「补测素材」文件夹），供下一步拷入使用：',
              style: TextStyle(fontSize: 13.5, height: 1.5),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _invoke(
                          'supplementExportExternalSamples',
                          null,
                          '请选择「存储到『文件』」，存到「我的 iPhone」下的外部文件夹（如「补测素材」）。',
                        ),
                icon: Icon(
                  samplesExported
                      ? Icons.check_circle_outline
                      : Icons.library_music_outlined,
                ),
                label: Text(
                  samplesExported
                      ? '已导出外部测试音频（可重新导出）'
                      : '导出 3 首外部测试音频到「文件」App',
                ),
              ),
            ),
            const SizedBox(height: 14),
            _observationRow(
              label: '手机上原来的测试版和正式播放器都还在，没有被覆盖',
              value: _coexistChoice,
              onChanged: (v) => setState(() => _coexistChoice = v),
            ),
            const SizedBox(height: 10),
            _observationRow(
              label: '在「文件」App →「我的 iPhone」看到独立的「Fidelune 补测」且 Music 为空',
              value: _folderChoice,
              onChanged: (v) => setState(() => _folderChoice = v),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _busy
                    ? null
                    : () => _invoke('supplementSubmitIsolation', {
                          'coexist': _coexistChoice,
                          'folder': _folderChoice,
                        }),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text('确认无误，进入下一步'),
              ),
            ),
          ],
        );

      case 'external_lock_screen':
        final scanned = _state['externalInitialScanned'] == true;
        final started = _state['lockTestStarted'] == true;
        final finished = _state['lockTestFinished'] == true;
        final passed = _state['lockTestPassed'] == true;
        final lockSummary = _state['lockTestSummary']?.toString();
        return _stageShell(
          icon: Icons.lock_clock_outlined,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 2 步：外部拷入音频并做锁屏测试',
          children: [
            if (!scanned) ...[
              const Text(
                '1. 打开苹果「文件」App，从刚才保存的外部文件夹（或其他文件夹）复制 2 首测试音频（推荐「外部测试音频1」和「外部测试音频2」）。\n'
                '2. 粘贴到「我的 iPhone → Fidelune 补测 → Music」文件夹里。\n'
                '3. 回到本页面，点击下方按钮检查。',
                style: TextStyle(fontSize: 13.5, height: 1.55),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _invoke('supplementScanInitialExternal'),
                  icon: const Icon(Icons.search_rounded),
                  label: const Text('我已拷入 2 首音频，开始检查'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ] else ...[
              const Text(
                '外部音频已准备妥当！现在请：\n'
                '1. 点击下方「开始锁屏连续读取测试」；\n'
                '2. 立即按电源键锁屏，静等约 45 秒；\n'
                '3. 解锁回到本页面查看结果。',
                style: TextStyle(fontSize: 13.5, height: 1.55),
              ),
              if (lockSummary != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: passed
                        ? const Color(0xFFEAF7EE)
                        : const Color(0xFFFFF8E6),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    lockSummary,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (!started || (finished && !passed))
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _invoke('supplementStartLockScreen'),
                    icon: const Icon(Icons.play_circle_outline),
                    label: Text(
                      finished ? '重新开始锁屏测试' : '开始锁屏连续读取测试',
                    ),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
              if (started && !finished) ...[
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: _busy
                            ? null
                            : () => _invoke('supplementCheckLockScreen'),
                        child: const Text('刷新查看结果'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _invoke('supplementStopLockScreen'),
                        child: const Text('提前停止'),
                      ),
                    ),
                  ],
                ),
              ],
              if (finished) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _invoke('supplementAdvanceToExternalAdd'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: const Text('继续下一步'),
                  ),
                ),
              ],
            ],
          ],
        );

      case 'external_add':
        return _stageShell(
          icon: Icons.add_to_photos_outlined,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 3 步：验证外部新增音频自动发现',
          children: [
            const Text(
              '1. 再次打开苹果「文件」App，从外部文件夹把第 3 首新音频（如「外部新增音频3」）复制到「我的 iPhone → Fidelune 补测 → Music」里。\n'
              '2. 不要删除或改动刚才那 2 首旧音频。\n'
              '3. 回到本页面，点击下方按钮核验。',
              style: TextStyle(fontSize: 13.5, height: 1.55),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _invoke('supplementVerifyExternalAdd'),
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('我已新增 1 首音频，立即核验'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        );

      case 'backup_and_delete':
        final backedUp = _state['preDeleteBackupExported'] == true;
        return _stageShell(
          icon: Icons.delete_sweep_outlined,
          iconColor: Colors.red.shade700,
          title: '第 4 步：导出外部备份，然后删除并重装本应用',
          children: [
            const Text(
              '1. 先点下方按钮，把「歌单备份」和「进度检查点」存到「文件」App 的容器外文件夹（例如「我的 iPhone → 补测备份」）。\n'
              '2. 再打开「文件」App，把「Fidelune 补测 → Music」里的全部音频也复制一份放到同一个容器外文件夹里。\n'
              '3. 确认外部备份齐全后，回到手机桌面长按删除「Fidelune 补测」。\n'
              '4. 在「文件」App 确认原来的「Fidelune 补测」已消失、外部备份完好，然后用电脑重新安装同一个补测包。\n'
              '5. 重装打开后，点首页的「我已删掉重装，继续恢复验证」。',
              style: TextStyle(fontSize: 13.5, height: 1.55),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFEFEF),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFE8A6A6)),
              ),
              child: Text(
                '重要提醒：只能删除「Fidelune 补测」！切勿删除手机上原有的正式播放器和之前的测试版。',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.red.shade900,
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _invoke(
                          'supplementExportPreDeleteBackup',
                          null,
                          '请选择「存储到『文件』」，把两个恢复文件存到容器外的「补测备份」文件夹。',
                        ),
                icon: Icon(
                  backedUp ? Icons.check_circle_outline : Icons.backup_outlined,
                ),
                label: Text(
                  backedUp ? '恢复备份已导出（可重新导出）' : '导出歌单与进度恢复包',
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        );

      case 'reinstall_restore':
        final hasPl = _state['importedPlaylistReady'] == true;
        final hasCp = _state['importedCheckpointReady'] == true;
        final bothReady = hasPl && hasCp;
        return _stageShell(
          icon: Icons.restore_page_outlined,
          iconColor: const Color(0xFF1B5E8A),
          title: '第 5 步：放回音频并恢复全部数据',
          children: [
            const Text(
              '1. 打开苹果「文件」App，把刚才备份在容器外的全部音频复制回新安装的「Fidelune 补测 → Music」文件夹。\n'
              '2. 回到本页面，点下方按钮从外部备份文件夹选中之前导出的 2 个恢复文件（可多选，也可分两次选）。\n'
              '3. 确认下方两条观察记录，点「核验恢复完整性」。',
              style: TextStyle(fontSize: 13.5, height: 1.55),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _readyPill('歌单备份', hasPl),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _readyPill('进度检查点', hasCp),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _invoke('supplementPickBackupFiles'),
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(
                  bothReady ? '重新选择恢复备份文件' : '选择之前导出的恢复备份文件',
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
              ),
            ),
            const SizedBox(height: 14),
            _observationRow(
              label: '删除补测应用后，在「文件」App 确认原来的文件夹已清空',
              value: _deletedClearedChoice,
              onChanged: (v) => setState(() => _deletedClearedChoice = v),
            ),
            const SizedBox(height: 10),
            _observationRow(
              label: '删除后保存在容器外的音频副本与备份文件完好无损',
              value: _backupIntactChoice,
              onChanged: (v) => setState(() => _backupIntactChoice = v),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: (_busy || !bothReady)
                    ? null
                    : () => _invoke('supplementVerifyRestore', {
                          'deletedCleared': _deletedClearedChoice,
                          'backupIntact': _backupIntactChoice,
                        }),
                icon: const Icon(Icons.verified_outlined),
                label: const Text('核验恢复完整性'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        );

      case 'complete':
      default:
        final allOk = _state['overallAllPassed'] == true;
        final summary = _state['restoreSummary']?.toString();
        return _stageShell(
          icon: allOk ? Icons.check_circle_rounded : Icons.error_rounded,
          iconColor: allOk ? const Color(0xFF1E7E34) : Colors.red.shade700,
          title: allOk ? '全部补充测试已完成！' : '补充测试已结束（发现未通过项）',
          children: [
            if (summary != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: allOk
                      ? const Color(0xFFEAF7EE)
                      : const Color(0xFFFFECEC),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  summary,
                  style: TextStyle(
                    fontSize: 13.5,
                    color:
                        allOk ? const Color(0xFF1B5E20) : Colors.red.shade800,
                  ),
                ),
              ),
              const SizedBox(height: 14),
            ],
            const Text(
              '请点击下方按钮一键导出完整补测报告，然后保存到「文件」App 或发送回电脑归档。',
              style: TextStyle(fontSize: 13.5, height: 1.5),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : _exportReport,
                icon: const Icon(Icons.ios_share),
                label: const Text('一键导出完整补测报告'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        );
    }
  }

  Widget _readyPill(String title, bool ready) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: ready ? const Color(0xFFEAF7EE) : const Color(0xFFF3F5F7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: ready ? const Color(0xFF9DD4AA) : const Color(0xFFD5DDE5),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            ready ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 16,
            color: ready ? const Color(0xFF1E7E34) : Colors.grey.shade600,
          ),
          const SizedBox(width: 6),
          Text(
            ready ? '$title已就绪' : '待选$title',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: ready ? const Color(0xFF1B5E20) : Colors.grey.shade700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _safetyNote(String text) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF0F7EC),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Icons.shield_outlined, size: 18, color: Color(0xFF2E7D32)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF1B5E20)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _observationRow({
    required String label,
    required String value,
    required ValueChanged<String> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F9FB),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              _choiceChip('通过', 'pass', value, onChanged),
              _choiceChip('失败', 'fail', value, onChanged),
              _choiceChip('无法判断', 'unsure', value, onChanged),
            ],
          ),
        ],
      ),
    );
  }

  Widget _choiceChip(
    String text,
    String val,
    String groupValue,
    ValueChanged<String> onChanged,
  ) {
    final selected = val == groupValue;
    return ChoiceChip(
      label: Text(text),
      selected: selected,
      onSelected: (_) => onChanged(val),
    );
  }

  Widget _stageShell({
    required IconData icon,
    required Color iconColor,
    required String title,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0F000000),
            blurRadius: 14,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: iconColor, size: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }

  Widget _buildChecklistCard(List<Map<String, dynamic>> checks) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '补测进度清单',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          for (final c in checks) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _statusIcon(c['status']?.toString() ?? 'pending'),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c['title']?.toString() ?? '',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        c['summary']?.toString() ?? '',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _statusIcon(String status) {
    switch (status) {
      case 'pass':
        return const Icon(Icons.check_circle, color: Color(0xFF1E7E34), size: 19);
      case 'fail':
        return Icon(Icons.cancel, color: Colors.red.shade700, size: 19);
      case 'waiting':
        return const Icon(Icons.schedule, color: Color(0xFFD97706), size: 19);
      default:
        return Icon(Icons.radio_button_unchecked,
            color: Colors.grey.shade400, size: 19);
    }
  }
}

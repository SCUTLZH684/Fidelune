import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const P1T3ProbeApp());

class P1T3ProbeApp extends StatelessWidget {
  const P1T3ProbeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Fidelune P1-T3',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1D4E89),
        useMaterial3: true,
      ),
      home: const P1T3HomePage(),
    );
  }
}

class P1T3HomePage extends StatefulWidget {
  const P1T3HomePage({super.key});

  @override
  State<P1T3HomePage> createState() => _P1T3HomePageState();
}

class _P1T3HomePageState extends State<P1T3HomePage> {
  static const MethodChannel _channel = MethodChannel('fidelune/p1t3');

  Map<String, dynamic> _overview = {};
  final Map<String, String> _caseLogs = {};
  bool _busy = false;
  String? _statusBanner;
  String? _selectedTrackId;
  List<String> _lastSplitTrackIds = [];

  @override
  void initState() {
    super.initState();
    _refreshOverview();
  }

  Future<dynamic> _invoke(
    String method, [
    Map<String, dynamic>? args,
    String? caseId,
  ]) async {
    setState(() {
      _busy = true;
      _statusBanner = '执行中：$method …';
    });
    try {
      final dynamic res = await _channel.invokeMethod<dynamic>(method, args);
      if (!mounted) return res;
      final pretty = const JsonEncoder.withIndent('  ').convert(res);
      setState(() {
        _statusBanner = '完成：$method';
        if (caseId != null) {
          _caseLogs[caseId] = pretty;
        }
      });
      if (method != 'getOverview') {
        await _refreshOverview(silent: true);
      }
      return res;
    } on PlatformException catch (e) {
      if (!mounted) return null;
      final msg = '错误 [${e.code}]: ${e.message ?? '未知错误'}';
      setState(() {
        _statusBanner = msg;
        if (caseId != null) {
          _caseLogs[caseId] = msg;
        }
      });
      return null;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _refreshOverview({bool silent = false}) async {
    if (!silent) {
      setState(() => _busy = true);
    }
    try {
      final dynamic res = await _channel.invokeMethod<dynamic>('getOverview');
      if (!mounted) return;
      if (res is Map) {
        final mapped = _deepStringMap(res);
        final tracks = _trackListFrom(mapped);
        setState(() {
          _overview = mapped;
          if (_selectedTrackId == null && tracks.isNotEmpty) {
            _selectedTrackId = tracks.first['trackId']?.toString();
          }
        });
      }
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _statusBanner = '概览刷新失败 [${e.code}]: ${e.message}');
      }
    } finally {
      if (!silent && mounted) {
        setState(() => _busy = false);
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

  List<Map<String, dynamic>> _trackListFrom(Map<String, dynamic> ov) {
    final raw = ov['tracks'];
    if (raw is! List) return const [];
    return raw.whereType<Map<String, dynamic>>().toList();
  }

  List<Map<String, dynamic>> _cueImageList() {
    final raw = _overview['cue_images'];
    if (raw is! List) return const [];
    return raw.whereType<Map<String, dynamic>>().toList();
  }

  Future<void> _confirmAndDeleteOriginalFile(String trackId, String title) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 36),
        title: const Text('危险操作：永久删除原始音频文件'),
        content: Text(
          '你正在请求物理删除「$title」在 Documents/Music/ 中的原始音频文件。\n\n'
          '此操作不可撤销（不同于“从曲库移除”，后者会保留原始文件）。确认永久删除原始文件吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消（保留文件）'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认永久删除原始文件'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _invoke(
      'ft03DeleteOriginalFile',
      {'track_id': trackId, 'confirmed': true},
      'FT-03',
    );
  }

  String _formatBytes(dynamic value) {
    final int bytes = value is int ? value : int.tryParse('$value') ?? 0;
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  Widget _buildTelemetryBar() {
    final storage = (_overview['storage'] as Map<String, dynamic>?) ?? {};
    final counts = (_overview['counts'] as Map<String, dynamic>?) ?? {};
    final recentScans = (_overview['recent_scans'] as List?) ?? const [];
    final lastScan = recentScans.isNotEmpty && recentScans.first is Map<String, dynamic>
        ? recentScans.first as Map<String, dynamic>
        : <String, dynamic>{};

    final buildNum = _overview['build_number']?.toString() ?? '…';
    final digest = _overview['organization_digest']?.toString() ?? '…';
    final excluded = storage['musicExcludedFromBackup'] == true ? '是' : '否';
    final musicBytes = (storage['music'] as Map<String, dynamic>?)?['logicalBytes'] ?? 0;
    final extraBytes = storage['extraBytes'] ?? 0;
    final tmpBytes = (storage['tmpWork'] as Map<String, dynamic>?)?['logicalBytes'] ?? 0;
    final overhead = storage['overheadPercent'] is num
        ? (storage['overheadPercent'] as num).toStringAsFixed(2)
        : '0.00';

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Build $buildNum · Digest ${digest.length > 10 ? digest.substring(0, 10) : digest}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                Text('排除iCloud备份: $excluded'),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '空间: Music ${_formatBytes(musicBytes)} | 额外 ${_formatBytes(extraBytes)} ($overhead%) | tmp ${_formatBytes(tmpBytes)}',
              style: const TextStyle(fontSize: 12),
            ),
            Text(
              '曲库: 活跃曲目 ${counts['tracks_active'] ?? 0} | 专辑 ${counts['albums_total'] ?? 0} | 移除 ${counts['tracks_removed'] ?? 0} | 冲突 ${counts['tracks_conflict'] ?? 0} | 缺失 ${counts['tracks_missing'] ?? 0}',
              style: const TextStyle(fontSize: 12),
            ),
            Text(
              '最近扫描5项计数: stat=${lastScan['statEntriesInspected'] ?? 0}, opens=${lastScan['fileContentOpens'] ?? 0}, meta=${lastScan['metadataParseCount'] ?? 0}, art=${lastScan['artworkDecodeCount'] ?? 0}, dbW=${lastScan['dbWriteRows'] ?? 0}, StageA=${lastScan['stageAEnumMs'] ?? 0}ms',
              style: const TextStyle(fontSize: 12),
            ),
            if (_statusBanner != null) ...[
              const SizedBox(height: 4),
              Text(
                _statusBanner!,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCaseCard({
    required String caseId,
    required String title,
    required String subtitle,
    required List<Widget> actions,
  }) {
    final log = _caseLogs[caseId];
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ExpansionTile(
        title: Text('$caseId · $title', style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(spacing: 8, runSpacing: 8, children: actions),
          if (log != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(
                log,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tracks = _trackListFrom(_overview);
    final cueImages = _cueImageList();
    Map<String, dynamic>? selectedTrack;
    for (final t in tracks) {
      if (t['trackId']?.toString() == _selectedTrackId) {
        selectedTrack = t;
        break;
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Fidelune P1-T3 验收面板'),
        actions: [
          IconButton(
            tooltip: '导出验收报告',
            onPressed: _busy ? null : () => _invoke('exportAndShareAcceptanceReport', null, 'REPORT'),
            icon: const Icon(Icons.ios_share),
          ),
          IconButton(
            tooltip: '刷新概览',
            onPressed: _busy ? null : () => _refreshOverview(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildTelemetryBar(),
          Expanded(
            child: ListView(
              children: [
                _buildCaseCard(
                  caseId: 'FT-01',
                  title: 'Documents/Music 暴露、排除备份与零改写',
                  subtitle: '核验 isExcludedFromBackup、文件 App 导入/完整导出与扫描前后 SHA-256 一致',
                  actions: [
                    FilledButton(
                      onPressed: _busy ? null : () => _invoke('ft01Preflight', null, 'FT-01'),
                      child: const Text('FT-01 预检与记录基线哈希'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('seedSyntheticFixtures', null, 'FT-01'),
                      child: const Text('灌入内置合成素材包'),
                    ),
                    FilledButton.tonal(
                      onPressed: _busy
                          ? null
                          : () => _invoke('runIncrementalScan', {'trigger': 'ft01_initial'}, 'FT-01'),
                      child: const Text('执行首次全量扫描'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft01VerifySha256', null, 'FT-01'),
                      child: const Text('校验全部源文件 SHA-256'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-02',
                  title: '四维身份增量扫描、同名专辑独立与同字节覆写防误关联',
                  subtitle: '验证马勒第三交响曲双目录独立 album_id、无变化0重解析、同字节覆写 replaced_conflict',
                  actions: [
                    FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _invoke('ft02CheckSameTitleAlbumsAndCategories', null, 'FT-02'),
                      child: const Text('核验同名专辑独立性与多维分类'),
                    ),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _invoke('runIncrementalScan', {'trigger': 'ft02_unchanged'}, 'FT-02'),
                      child: const Text('无变化重扫（期望 opens=0）'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft02ApplyRetagC', null, 'FT-02'),
                      child: const Text('应用曲目C重打标签覆写'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft02ApplySameSizeOverwriteD', null, 'FT-02'),
                      child: const Text('应用曲目D严格同字节覆写'),
                    ),
                    FilledButton.tonal(
                      onPressed: _busy
                          ? null
                          : () => _invoke('runIncrementalScan', {'trigger': 'ft02_after_overwrite'}, 'FT-02'),
                      child: const Text('覆写后增量扫描'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-03',
                  title: '四类文件操作语义边界',
                  subtitle: '严格区分：移动物理文件 / 移动逻辑索引 / 从曲库移除（保原件） / 二次确认删除原始文件',
                  actions: [
                    if (tracks.isNotEmpty)
                      DropdownButton<String>(
                        value: selectedTrack?['trackId']?.toString(),
                        isExpanded: true,
                        items: tracks
                            .take(25)
                            .map(
                              (t) => DropdownMenuItem<String>(
                                value: t['trackId']?.toString(),
                                child: Text(
                                  '${t['titleRaw']} [${t['status']}]${(t['cueTrackNo'] ?? 0) != 0 ? ' (CUE#${t['cueTrackNo']})' : ''}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: _busy ? null : (v) => setState(() => _selectedTrackId = v),
                      ),
                    OutlinedButton(
                      onPressed: (_busy || selectedTrack == null)
                          ? null
                          : () => _invoke(
                                'ft03MovePhysicalFile',
                                {'track_id': selectedTrack!['trackId']},
                                'FT-03',
                              ),
                      child: const Text('1. 移动物理文件'),
                    ),
                    OutlinedButton(
                      onPressed: (_busy || selectedTrack == null)
                          ? null
                          : () => _invoke(
                                'ft03MoveLogicalIndex',
                                {
                                  'track_id': selectedTrack!['trackId'],
                                  'target_album_title': '自定义逻辑专辑',
                                },
                                'FT-03',
                              ),
                      child: const Text('2. 移动逻辑索引（0物理改动）'),
                    ),
                    OutlinedButton(
                      onPressed: (_busy || selectedTrack == null)
                          ? null
                          : () => _invoke(
                                'ft03RemoveFromLibrary',
                                {'track_id': selectedTrack!['trackId']},
                                'FT-03',
                              ),
                      child: const Text('3a. 从曲库移除（保留原文件）'),
                    ),
                    OutlinedButton(
                      onPressed: (_busy || selectedTrack == null)
                          ? null
                          : () => _invoke(
                                'ft03ReaddTrack',
                                {'track_id': selectedTrack!['trackId']},
                                'FT-03',
                              ),
                      child: const Text('3b. 重新加入曲库'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
                      onPressed: (_busy || selectedTrack == null)
                          ? null
                          : () => _confirmAndDeleteOriginalFile(
                                selectedTrack!['trackId'].toString(),
                                selectedTrack['titleRaw'].toString(),
                              ),
                      child: const Text('4. 删除原始文件（需二次确认）'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-04',
                  title: '歌单与收藏按 Music/ 相对路径独立导出与恢复',
                  subtitle: '验证无容器绝对路径、原结构 100% 恢复、外部篡改路径 0 误关联',
                  actions: [
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft04SeedSampleOrganization', null, 'FT-04'),
                      child: const Text('写入模拟收藏与歌单'),
                    ),
                    FilledButton(
                      onPressed: _busy ? null : () => _invoke('ft04ExportAndRoundTripTest', null, 'FT-04'),
                      child: const Text('执行导出与清库回环恢复校验'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('shareExportedPlaylists', null, 'FT-04'),
                      child: const Text('导出 playlists_export.json 到文件 App'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('pickAndImportPlaylists', null, 'FT-04'),
                      child: const Text('从文件 App 导入恢复'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-05',
                  title: 'CUE 整轨拆分与重新合并（WAV / FLAC / ALAC）',
                  subtitle: '验证 1 文件多曲目、失败回滚保原件、PCM 逐样本 SHA-256 精确一致、互斥删旧',
                  actions: [
                    if (cueImages.isEmpty)
                      const Text('当前未检测到待拆分 CUE 整轨（请先导入 cue_kit 或灌入合成素材并扫描）'),
                    for (final img in cueImages) ...[
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _invoke(
                                  'ft05SplitCue',
                                  {
                                    'file_id': img['fileId'],
                                    'simulate_failure': 'checksum_mismatch',
                                  },
                                  'FT-05',
                                ),
                        child: Text('模拟校验失败回滚 (${img['codec']})'),
                      ),
                      FilledButton(
                        onPressed: _busy
                            ? null
                            : () async {
                                final res = await _invoke(
                                  'ft05SplitCue',
                                  {'file_id': img['fileId']},
                                  'FT-05',
                                );
                                if (res is Map && res['preservedTrackIds'] is List) {
                                  setState(() {
                                    _lastSplitTrackIds = (res['preservedTrackIds'] as List)
                                        .map((e) => e.toString())
                                        .toList();
                                  });
                                }
                              },
                        child: Text('真实拆分整轨 (${img['relativePath']})'),
                      ),
                    ],
                    if (_lastSplitTrackIds.length >= 2)
                      FilledButton.tonal(
                        onPressed: _busy
                            ? null
                            : () => _invoke(
                                  'ft05MergeCue',
                                  {
                                    'track_ids': _lastSplitTrackIds,
                                    'output_base_name': 'remerged_image',
                                  },
                                  'FT-05',
                                ),
                        child: Text('重新合并 ${_lastSplitTrackIds.length} 首拆分单轨为整轨 + CUE'),
                      ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-06',
                  title: '容器内锁屏连续读取与跨曲新开验证',
                  subtitle: '记录 FileProtectionType；起播 2×20s 音频后立即锁屏等待 45s 再回查状态',
                  actions: [
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft06InspectProtection', null, 'FT-06'),
                      child: const Text('检查文件保护等级（预检）'),
                    ),
                    FilledButton(
                      onPressed: _busy ? null : () => _invoke('ft06StartLockScreenTest', null, 'FT-06'),
                      child: const Text('开始 2×20s 锁屏连续读取测试'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft06Status', null, 'FT-06'),
                      child: const Text('读取锁屏遥测结果'),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _invoke('ft06Stop', null, 'FT-06'),
                      child: const Text('停止播放'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-07',
                  title: '前台监听对照 + 500 微型文件压测与 30% 中断恢复',
                  subtitle: '对比 NSFilePresenter / DispatchSource 与切前台增量快照；测试 500 文件中断恢复',
                  actions: [
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft07StartMonitors', null, 'FT-07'),
                      child: const Text('开启目录监听实验'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft07StopMonitorsAndCompare', null, 'FT-07'),
                      child: const Text('停止监听并执行前台快照对比'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('seedBulk500', null, 'FT-07'),
                      child: const Text('生成 500 个微型 WAV (Bulk500)'),
                    ),
                    FilledButton(
                      onPressed: _busy ? null : () => _invoke('ft07RunBulk500InterruptAndResume', null, 'FT-07'),
                      child: const Text('执行 500 文件 30% 中断 + 续扫 + 无变化重扫'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-08',
                  title: '额外存储占用、5 轮重扫膨胀回归与一键清缓存',
                  subtitle: '核验封面去重、5 轮连续重扫 0 重复解析且额外增量 ≤64KB、清缓存不伤音频与索引',
                  actions: [
                    FilledButton(
                      onPressed: _busy ? null : () => _invoke('ft08RunFiveRoundRegression', null, 'FT-08'),
                      child: const Text('执行 5 轮连续无变化重扫回归'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _invoke('ft08ClearCacheAndVerify', null, 'FT-08'),
                      child: const Text('一键清理临时缓存并核验隔离性'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-09',
                  title: '覆盖安装（Build 1 → Build 2）与系统卸载（Offload）核验',
                  subtitle: '不重扫直接核验构建号、Organization Digest、音频数与数据库完整性',
                  actions: [
                    FilledButton(
                      onPressed: _busy ? null : () => _invoke('ft09IntegrityCheck', null, 'FT-09'),
                      child: const Text('执行覆盖安装 / Offload 完整性核对'),
                    ),
                  ],
                ),
                _buildCaseCard(
                  caseId: 'FT-10',
                  title: 'Delete App 销毁与临时独立 Bundle ID 隔离（真机手动）',
                  subtitle: '安全提示：仅操作可丢弃的 Fidelune P1-T3，严禁触碰 Build 20！',
                  actions: [
                    const Text(
                      '1. 保持本包数据完整，用同一免费 Apple ID 在 Sideloadly 将 Bundle ID 改为 '
                      'io.github.scutlzh684.fideluneP1t3Iso 安装临时隔离包，确认隔离包空库且原包不受影响，随即删除隔离包。\n'
                      '2. 确认 FT-01/FT-04 已将音频与 playlists_export.json 导出到容器外后，长按删除 Fidelune P1-T3，'
                      '确认容器清空而外部导出完好，再重装 Build 2 验证通过外部导出恢复。',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

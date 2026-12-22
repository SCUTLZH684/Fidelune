import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/backup/portable_backup_service.dart';
import '../../domain/identity/path_and_identity.dart';
import '../../domain/playlists/playlist_service.dart';
import '../../platform/platform_models.dart';

/// Optional test/override callback that returns raw `.fidelune-backup.json` text.
typedef PickBackupJsonCallback = Future<String?> Function();

/// Sugina V3.2 Portable Backup & Migration page (`设置 → 备份与迁移`).
///
/// Implements `DATA_AND_MODULE_DESIGN.md` §8 & `UX_INTERACTION_SPEC.md`:
/// - Explains that `.fidelune-backup.json` migrates ONLY native whole-album &
///   single-track favorites and custom playlists; original audio files are
///   exported separately via iOS「文件」App (`Documents/Music/`).
/// - Provides 4 export scopes (`导出收藏`, `导出全部自定义歌单`, `导出单个歌单`,
///   `导出全部可迁移资产`) with friendly alerts when unpromoted
///   `pending_album_favorites` or missing hash evidence block export.
/// - Provides read-only preflight restore (`选择备份文件恢复`) pushing
///   [BackupPreflightReviewPage].
class BackupRestorePage extends ConsumerStatefulWidget {
  const BackupRestorePage({
    super.key,
    this.highlightItemId,
    this.onPickBackupJson,
    this.bottomReservedPadding = 112,
  });

  final String? highlightItemId;
  final PickBackupJsonCallback? onPickBackupJson;
  final double bottomReservedPadding;

  @override
  ConsumerState<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends ConsumerState<BackupRestorePage> {
  static const Set<String> _kWatchedTables = <String>{
    'pending_album_favorites',
    'backup_restore_history',
    'playlists',
    'album_favorites',
    'playlist_items',
  };

  StreamSubscription<Set<String>>? _dbSub;
  int _pendingAlbumFavoriteCount = 0;
  List<BackupRestoreHistoryRow> _restoreHistory =
      const <BackupRestoreHistoryRow>[];
  bool _busy = false;
  String? _busyMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final AppServices services = ref.read(appServicesProvider);
      _dbSub = services.database.committedTableChanges.listen((Set<String> t) {
        if (t.any(_kWatchedTables.contains)) {
          unawaited(_refreshStatus());
        }
      });
      unawaited(_refreshStatus());
    });
  }

  @override
  void dispose() {
    unawaited(_dbSub?.cancel());
    super.dispose();
  }

  Future<void> _refreshStatus() async {
    final AppServices services = ref.read(appServicesProvider);
    final Map<String, Object?>? pendingRow = await services.database
        .selectSingleOrNullMap(
      'SELECT COUNT(*) AS cnt FROM pending_album_favorites;',
    );
    final List<Map<String, Object?>> historyRows = await services.database
        .selectMaps(
      'SELECT * FROM backup_restore_history '
      'ORDER BY restored_at_ms DESC LIMIT 5;',
    );
    if (!mounted) return;
    setState(() {
      _pendingAlbumFavoriteCount = (pendingRow?['cnt'] as int?) ?? 0;
      _restoreHistory = historyRows
          .map(BackupRestoreHistoryRow.fromMap)
          .toList(growable: false);
    });
  }

  Future<void> _runExport({
    required BackupExportScope scope,
    required String scopeTitle,
    String? singlePlaylistId,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _busyMessage = '正在准备$scopeTitle…';
    });

    try {
      final AppServices services = ref.read(appServicesProvider);
      final BackupExportResult result =
          await services.portableBackupService.exportBackup(
        scope: scope,
        singlePlaylistId: singlePlaylistId,
      );
      if (!mounted) return;

      if (result.success) {
        showToast(ref, '$scopeTitle已生成');
        final String shortSha = (result.contentSha256 ?? '').length >= 12
            ? result.contentSha256!.substring(0, 12)
            : (result.contentSha256 ?? '');
        await _showSuginaNoticeDialog(
          context,
          title: '$scopeTitle成功',
          icon: FideluneIconId.check,
          message: '备份文件已导出：\n'
              '${result.suggestedFileName ?? '.fidelune-backup.json'}\n'
              '${shortSha.isNotEmpty ? '校验摘要：$shortSha…\n\n' : '\n'}'
              '提醒：原始音频文件未打包进该 JSON，换机时请另行通过 iOS「文件」App 拷贝 Documents/Music/。',
        );
      } else {
        await _handleExportFailure(result, scopeTitle);
      }
    } catch (e) {
      if (!mounted) return;
      await _showSuginaNoticeDialog(
        context,
        title: '$scopeTitle失败',
        icon: FideluneIconId.warning,
        isWarning: true,
        message: '导出过程发生异常：$e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyMessage = null;
        });
      }
    }
  }

  Future<void> _handleExportFailure(
    BackupExportResult result,
    String scopeTitle,
  ) async {
    switch (result.blockReason) {
      case BackupExportBlockReason.unpromotedPendingAlbumFavorites:
        await _showSuginaNoticeDialog(
          context,
          title: '暂无法导出收藏',
          icon: FideluneIconId.warning,
          isWarning: true,
          message: '当前存在 ${result.pendingAlbumFavoriteCount} 条尚未补全的待转正整专收藏'
              '（来自此前恢复的备份，对应原始专辑文件尚未全部入库）。\n\n'
              '为防止导出不完整的收藏快照，请先将对应原专辑文件放入 Documents/Music/ 并完成扫描使待补全记录自动转正，'
              '然后再导出收藏或全部可迁移资产。自定义歌单仍可单独导出。',
        );
      case BackupExportBlockReason.missingHashEvidence:
        final String previewPaths = result.missingEvidencePaths
            .take(4)
            .join('\n');
        final String extra = result.missingEvidencePaths.length > 4
            ? '\n…等共 ${result.missingEvidencePaths.length} 个文件'
            : '';
        await _showSuginaNoticeDialog(
          context,
          title: '部分文件缺少完整校验摘要',
          icon: FideluneIconId.warning,
          isWarning: true,
          message: '以下关联曲目的原始文件当前缺失或存在冲突，无法生成可验证的便携备份：\n\n'
              '$previewPaths$extra\n\n'
              '请恢复原始文件并完成扫描后再重试。',
        );
      case BackupExportBlockReason.concurrentRevisionDrift:
        await _showSuginaNoticeDialog(
          context,
          title: '文件在导出期间发生变动',
          icon: FideluneIconId.warning,
          isWarning: true,
          message: '检测到音乐目录中的文件在计算校验期间发生变化，导出已自动中止。请稍后重试。',
        );
      case BackupExportBlockReason.invalidScopeOrPlaylistNotFound:
        await _showSuginaNoticeDialog(
          context,
          title: '无法导出指定歌单',
          icon: FideluneIconId.warning,
          isWarning: true,
          message: result.detail ?? '所选自定义歌单不存在或不可导出。',
        );
      case BackupExportBlockReason.fileGroupConsistencyError:
      case BackupExportBlockReason.ioOrPickerFailure:
      case BackupExportBlockReason.none:
        final String detail = result.detail ?? '操作未完成或已被取消。';
        if (detail.toLowerCase().contains('cancel')) {
          showToast(ref, '已取消导出');
        } else {
          await _showSuginaNoticeDialog(
            context,
            title: '$scopeTitle未完成',
            icon: FideluneIconId.warning,
            isWarning: true,
            message: detail,
          );
        }
    }
  }

  Future<void> _openSinglePlaylistExportPicker() async {
    if (_busy) return;
    final AppServices services = ref.read(appServicesProvider);
    final List<PlaylistSummary> all =
        await services.playlistService.listPlaylists();
    if (!mounted) return;
    final List<PlaylistSummary> customPlaylists = all
        .where((PlaylistSummary p) => p.kind == PlaylistEntryKind.custom)
        .toList(growable: false);

    if (customPlaylists.isEmpty) {
      await _showSuginaNoticeDialog(
        context,
        title: '暂无自定义歌单',
        icon: FideluneIconId.playlist,
        message: '您还没有创建自定义歌单。前往「资料库 → 歌单」创建后即可单独导出。',
      );
      return;
    }

    final PlaylistSummary? selected = await showModalBottomSheet<PlaylistSummary>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final SuginaColors colors = sheetContext.sugina;
        final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
        return Container(
          margin: EdgeInsets.fromLTRB(12, 48, 12, math.max(12.0, bottomInset)),
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.65,
          ),
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.dialog),
            ),
            border: Border.all(color: colors.thread, width: 1),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.shadow,
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '选择要导出的自定义歌单',
                        style: SuginaTypography.subhead.copyWith(
                          color: colors.ink,
                        ),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => Navigator.of(sheetContext).pop(),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.close,
                            size: 18,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SuginaRuleDivider(horizontalInset: 16),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  itemCount: customPlaylists.length,
                  separatorBuilder: (BuildContext _, int _) => Divider(
                    height: 1,
                    color: colors.line,
                  ),
                  itemBuilder: (BuildContext ctx, int index) {
                    final PlaylistSummary pl = customPlaylists[index];
                    return GestureDetector(
                      onTap: () => Navigator.of(sheetContext).pop(pl),
                      behavior: HitTestBehavior.opaque,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 54),
                        child: Row(
                          children: <Widget>[
                            Container(
                              width: 31,
                              height: 31,
                              decoration: BoxDecoration(
                                color: colors.petal,
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: FideluneIcon(
                                FideluneIconId.playlist,
                                size: 16,
                                color: colors.gold,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: <Widget>[
                                  Text(
                                    pl.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: SuginaTypography.body.copyWith(
                                      fontSize: 15,
                                      color: colors.text,
                                    ),
                                  ),
                                  Text(
                                    '${pl.itemCount} 首曲目',
                                    style: SuginaTypography.small.copyWith(
                                      color: colors.mut,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            FideluneIcon(
                              FideluneIconId.right,
                              size: 15,
                              color: colors.gold,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );

    if (selected == null || !mounted) return;
    await _runExport(
      scope: BackupExportScope.singlePlaylist,
      scopeTitle: '导出歌单「${selected.name}」',
      singlePlaylistId: selected.playlistId,
    );
  }

  Future<void> _handleSelectBackupToRestore() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _busyMessage = '正在读取并预检备份文件…';
    });

    try {
      final AppServices services = ref.read(appServicesProvider);
      final String? jsonText = await _pickAndReadBackupJson(services);
      if (!mounted) return;
      if (jsonText == null) {
        return;
      }

      // Strictly read-only preflight: ZERO database writes!
      final BackupPreflightPlan plan =
          await services.portableBackupService.preflightBackup(jsonText);
      if (!mounted) return;

      if (!plan.isValid) {
        await _showSuginaNoticeDialog(
          context,
          title: _rejectTitleForCode(plan.rejectCode),
          icon: FideluneIconId.warning,
          isWarning: true,
          message: _rejectMessageForPlan(plan),
        );
        return;
      }

      setState(() {
        _busy = false;
        _busyMessage = null;
      });

      final BackupRestoreResult? commitResult =
          await Navigator.of(context).push<BackupRestoreResult>(
        MaterialPageRoute<BackupRestoreResult>(
          builder: (BuildContext _) => BackupPreflightReviewPage(
            plan: plan,
            bottomReservedPadding: widget.bottomReservedPadding,
          ),
        ),
      );

      if (!mounted) return;
      if (commitResult != null && commitResult.isSuccess) {
        unawaited(_refreshStatus());
      }
    } catch (e) {
      if (!mounted) return;
      await _showSuginaNoticeDialog(
        context,
        title: '无法读取备份文件',
        icon: FideluneIconId.warning,
        isWarning: true,
        message: '读取或解析备份文件时发生错误：$e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyMessage = null;
        });
      }
    }
  }

  Future<String?> _pickAndReadBackupJson(AppServices services) async {
    if (widget.onPickBackupJson != null) {
      return widget.onPickBackupJson!();
    }

    final List<String> picked =
        await services.platform.sandbox.importFileViaPicker(
      allowedUtis: const <String>['public.json'],
    );
    if (picked.isEmpty) {
      return null;
    }

    final String rawSelected = picked.first.trim();
    if (rawSelected.isEmpty) {
      return null;
    }

    final File file;
    if (rawSelected.startsWith('file://')) {
      file = File(Uri.parse(rawSelected).toFilePath());
    } else if (p.isAbsolute(rawSelected)) {
      file = File(rawSelected);
    } else {
      final SandboxLayoutInfo layout = services.layout ??
          await services.platform.sandbox.initializeSandboxLayout();
      file = File(
        p.joinAll(<String>[layout.musicRootPath, ...rawSelected.split('/')]),
      );
    }

    if (!await file.exists()) {
      throw const FileSystemException('找不到所选的备份文件。');
    }

    final int byteLength = await file.length();
    if (byteLength > CanonicalJson.maxSizeBytes) {
      throw const CanonicalJsonException('备份文件大小超过 32 MB 上限。');
    }

    return file.readAsString(encoding: utf8);
  }

  String _rejectTitleForCode(BackupPreflightRejectCode code) {
    switch (code) {
      case BackupPreflightRejectCode.malformedJson:
        return '备份文件格式无效';
      case BackupPreflightRejectCode.invalidEnvelope:
        return '不是有效的 Fidelune 备份';
      case BackupPreflightRejectCode.checksumMismatch:
        return '备份校验和不匹配';
      case BackupPreflightRejectCode.unsupportedVersion:
        return '备份版本过高';
      case BackupPreflightRejectCode.invalidFileGroupOrSegment:
        return '备份轨道数据不合法';
      case BackupPreflightRejectCode.duplicateBackup:
        return '该备份已恢复过';
      case BackupPreflightRejectCode.noOpFavoritesBackup:
        return '无需重复恢复';
      case BackupPreflightRejectCode.none:
        return '备份校验未通过';
    }
  }

  String _rejectMessageForPlan(BackupPreflightPlan plan) {
    switch (plan.rejectCode) {
      case BackupPreflightRejectCode.duplicateBackup:
        return '系统检测到同一份备份（相同 backup_id 或内容校验和）此前已经成功恢复过，已阻止重复导入，数据库未做任何改动。';
      case BackupPreflightRejectCode.noOpFavoritesBackup:
        return '这份仅包含收藏的备份中，所有整专与单曲在本地都已处于收藏状态，没有需要新增的条目。';
      case BackupPreflightRejectCode.checksumMismatch:
        return '文件的 content_sha256 与载荷内容不一致，文件可能已损坏或被手动篡改。已拒绝恢复。';
      case BackupPreflightRejectCode.unsupportedVersion:
        return '该备份需要更高版本的 Fidelune 才能读取。请更新应用后再尝试恢复。\n\n${plan.rejectReason ?? ''}';
      default:
        return plan.rejectReason ?? '备份文件未通过完整性预检，未写入任何数据。';
    }
  }

  String _scopeLabel(String wireScope) {
    switch (wireScope) {
      case 'favorites':
        return '收藏';
      case 'single_playlist':
        return '单个自定义歌单';
      case 'playlists':
        return '全部自定义歌单';
      case 'all_portable':
        return '全部可迁移资产';
      default:
        return wireScope;
    }
  }

  String _formatDateTime(int ms) {
    if (ms <= 0) return '未知时间';
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final String y = dt.year.toString();
    final String m = dt.month.toString().padLeft(2, '0');
    final String d = dt.day.toString().padLeft(2, '0');
    final String hh = dt.hour.toString().padLeft(2, '0');
    final String mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Stack(
          children: <Widget>[
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(height: topInset + 6),
                const _BackupHeaderBar(title: '备份与迁移'),
                const SuginaRuleDivider(horizontalInset: 16),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(
                      18,
                      14,
                      18,
                      widget.bottomReservedPadding,
                    ),
                    children: <Widget>[
                      // Top boundary notice card
                      SuginaCardGroup.single(
                        margin: const EdgeInsets.only(top: 2, bottom: 16),
                        padding: const EdgeInsets.all(15),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: colors.petal,
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: FideluneIcon(
                                FideluneIconId.info,
                                size: 17,
                                color: colors.gold,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '便携备份边界说明',
                                    style: SuginaTypography.cardTitle.copyWith(
                                      color: colors.text,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    '.fidelune-backup.json 仅迁移「原生整张专辑收藏、独立单曲收藏」与「自定义歌单」。\n'
                                    '原始音乐文件不包含在备份文件内，请通过 iOS「文件」App（我的 iPhone → Fidelune → Music）单独拷贝或备份。',
                                    style: SuginaTypography.small.copyWith(
                                      color: colors.mut,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),

                      if (_pendingAlbumFavoriteCount > 0)
                        SuginaCardGroup.single(
                          margin: const EdgeInsets.only(bottom: 16),
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              FideluneIcon(
                                FideluneIconId.warning,
                                size: 19,
                                color: colors.star,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  '当前有 $_pendingAlbumFavoriteCount 张待补全整专收藏正在等待原始专辑文件入库。'
                                  '补全前系统会保护性阻止导出收藏，自定义歌单仍可单独导出。',
                                  style: SuginaTypography.small.copyWith(
                                    color: colors.text,
                                    height: 1.48,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                      // Export section
                      _SectionHeading(
                        title: '导出备份',
                        highlighted: widget.highlightItemId ==
                                'backup_migration.export_favorites' ||
                            widget.highlightItemId ==
                                'backup_migration.export_playlists',
                      ),
                      SuginaCardGroup(
                        padding: const EdgeInsets.symmetric(horizontal: 15),
                        margin: const EdgeInsets.only(top: 6, bottom: 18),
                        children: <Widget>[
                          _BackupActionRow(
                            key: const Key('backup_export_favorites'),
                            icon: FideluneIconId.star,
                            title: '导出收藏',
                            subtitle: '包含原生整张专辑收藏与独立单曲收藏',
                            enabled: !_busy,
                            onTap: () => unawaited(
                              _runExport(
                                scope: BackupExportScope.favorites,
                                scopeTitle: '导出收藏',
                              ),
                            ),
                          ),
                          _BackupActionRow(
                            key: const Key('backup_export_all_playlists'),
                            icon: FideluneIconId.playlist,
                            title: '导出全部自定义歌单',
                            subtitle: '保留每个歌单的名称、曲目与手动排序',
                            enabled: !_busy,
                            onTap: () => unawaited(
                              _runExport(
                                scope: BackupExportScope.playlists,
                                scopeTitle: '导出全部自定义歌单',
                              ),
                            ),
                          ),
                          _BackupActionRow(
                            key: const Key('backup_export_single_playlist'),
                            icon: FideluneIconId.list,
                            title: '导出单个歌单',
                            subtitle: '从自定义歌单中选择一个单独导出',
                            enabled: !_busy,
                            onTap: () => unawaited(
                              _openSinglePlaylistExportPicker(),
                            ),
                          ),
                          _BackupActionRow(
                            key: const Key('backup_export_all_portable'),
                            icon: FideluneIconId.share,
                            title: '导出全部可迁移资产',
                            subtitle: '一次导出全部收藏与自定义歌单',
                            enabled: !_busy,
                            onTap: () => unawaited(
                              _runExport(
                                scope: BackupExportScope.allPortable,
                                scopeTitle: '导出全部可迁移资产',
                              ),
                            ),
                          ),
                        ],
                      ),

                      // Restore section
                      _SectionHeading(
                        title: '恢复备份',
                        highlighted: widget.highlightItemId ==
                            'backup_migration.restore_backup',
                      ),
                      SuginaCardGroup.single(
                        padding: const EdgeInsets.all(15),
                        margin: const EdgeInsets.only(top: 6, bottom: 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Text(
                              '选择 .fidelune-backup.json 后将先执行只读预检（不改动数据库），'
                              '确认匹配结果并解决歌单重名或歧义后，再通过单事务原子写入。',
                              style: SuginaTypography.small.copyWith(
                                color: colors.mut,
                                height: 1.5,
                              ),
                            ),
                            const SizedBox(height: 14),
                            GestureDetector(
                              key: const Key('backup_select_restore_button'),
                              onTap: _busy
                                  ? null
                                  : () => unawaited(
                                        _handleSelectBackupToRestore(),
                                      ),
                              behavior: HitTestBehavior.opaque,
                              child: Opacity(
                                opacity: _busy
                                    ? SuginaMotion.disabledOpacity
                                    : 1.0,
                                child: const SuginaNightSurface(
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(SuginaRadii.primaryBtn),
                                  ),
                                  doubleGoldBorder: true,
                                  padding: EdgeInsets.symmetric(vertical: 13),
                                  child: Center(
                                    child: Text(
                                      '选择备份文件恢复',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        height: 1.36,
                                        color: Color(0xFFFFF8E9),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      // Restore history (read-only)
                      if (_restoreHistory.isNotEmpty) ...<Widget>[
                        const _SectionHeading(title: '最近恢复记录'),
                        SuginaCardGroup(
                          padding: const EdgeInsets.symmetric(horizontal: 15),
                          margin: const EdgeInsets.only(top: 6, bottom: 18),
                          children: _restoreHistory
                              .map((BackupRestoreHistoryRow row) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          _scopeLabel(row.exportScope),
                                          style: SuginaTypography.body.copyWith(
                                            fontSize: 15,
                                            color: colors.text,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _formatDateTime(row.restoredAtMs),
                                          style: SuginaTypography.small
                                              .copyWith(color: colors.mut),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    row.contentSha256.length >= 8
                                        ? row.contentSha256.substring(0, 8)
                                        : row.contentSha256,
                                    style: SuginaTypography.small.copyWith(
                                      color: colors.tone,
                                      fontFeatures: const <FontFeature>[
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }).toList(growable: false),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (_busy)
              Positioned.fill(
                child: ColoredBox(
                  color: const Color(0x440D1B2B),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 18,
                      ),
                      decoration: BoxDecoration(
                        gradient: colors.cardstockGradient,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(SuginaRadii.dialog),
                        ),
                        border: Border.all(color: colors.thread, width: 1),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: colors.tone,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _busyMessage ?? '处理中…',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 14,
                              color: colors.text,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum _ConflictResolutionTarget {
  renameIncoming,
  renameLocal,
  skipIncoming,
}

class _PlaylistConflictDraft {
  _PlaylistConflictDraft({
    required this.conflict,
    required this.incomingController,
    required this.localController,
    required this.target,
  });

  final PlaylistNameConflict conflict;
  final TextEditingController incomingController;
  final TextEditingController localController;
  _ConflictResolutionTarget target;
}

class _LocalPlaylistSnapshot {
  const _LocalPlaylistSnapshot({
    required this.playlistId,
    required this.name,
    required this.nameNorm,
    required this.isSystem,
  });

  final String playlistId;
  final String name;
  final String nameNorm;
  final bool isSystem;
}

/// Interactive read-only preflight review screen before atomic restore commit.
///
/// Displays exact summary counts, interactive playlist name conflict resolution
/// with live validation (rejecting duplicates and reserved names `'收藏'` /
/// `'播放历史'`), ambiguity target selectors, and `确认恢复` / `取消` actions.
class BackupPreflightReviewPage extends ConsumerStatefulWidget {
  const BackupPreflightReviewPage({
    required this.plan,
    super.key,
    this.bottomReservedPadding = 112,
  });

  final BackupPreflightPlan plan;
  final double bottomReservedPadding;

  @override
  ConsumerState<BackupPreflightReviewPage> createState() =>
      _BackupPreflightReviewPageState();
}

class _BackupPreflightReviewPageState
    extends ConsumerState<BackupPreflightReviewPage> {
  final Map<String, _PlaylistConflictDraft> _conflictDrafts =
      <String, _PlaylistConflictDraft>{};
  final Map<String, String> _disambiguations = <String, String>{};
  List<_LocalPlaylistSnapshot> _localPlaylists =
      const <_LocalPlaylistSnapshot>[];
  bool _loadingLocalPlaylists = true;
  bool _keepMissingAsPlaceholders = true;
  bool _committing = false;

  @override
  void initState() {
    super.initState();
    _initConflictDrafts();
    unawaited(_loadLocalPlaylists());
  }

  void _initConflictDrafts() {
    // Deduplicate conflicts by backupPlaylistId (a playlist could theoretically
    // collide with both local and intra-backup; one editor row controls it).
    for (final PlaylistNameConflict c in widget.plan.playlistConflicts) {
      if (_conflictDrafts.containsKey(c.backupPlaylistId)) continue;
      final String suggestedIncoming = _suggestSafeName(c.backupPlaylistName);
      final String suggestedLocal = c.conflictingLocalPlaylistName != null
          ? '${c.conflictingLocalPlaylistName}（本地）'
          : '';
      _conflictDrafts[c.backupPlaylistId] = _PlaylistConflictDraft(
        conflict: c,
        incomingController: TextEditingController(text: suggestedIncoming),
        localController: TextEditingController(text: suggestedLocal),
        target: _ConflictResolutionTarget.renameIncoming,
      );
    }
  }

  String _suggestSafeName(String base) {
    final String trimmed = base.trim();
    if (trimmed.isEmpty || kReservedPlaylistNamesNorm.contains(normalizeName(trimmed))) {
      return '导入歌单';
    }
    return '$trimmed（导入）';
  }

  Future<void> _loadLocalPlaylists() async {
    final AppServices services = ref.read(appServicesProvider);
    final List<Map<String, Object?>> rows = await services.database.selectMaps(
      'SELECT playlist_id, name, name_norm, is_system FROM playlists;',
    );
    if (!mounted) return;
    setState(() {
      _localPlaylists = rows
          .map(
            (Map<String, Object?> r) => _LocalPlaylistSnapshot(
              playlistId: (r['playlist_id'] as String?) ?? '',
              name: (r['name'] as String?) ?? '',
              nameNorm: (r['name_norm'] as String?) ?? '',
              isSystem: ((r['is_system'] as int?) ?? 0) != 0,
            ),
          )
          .toList(growable: false);
      _loadingLocalPlaylists = false;
    });
  }

  @override
  void dispose() {
    for (final _PlaylistConflictDraft draft in _conflictDrafts.values) {
      draft.incomingController.dispose();
      draft.localController.dispose();
    }
    super.dispose();
  }

  /// Validates all playlist conflict edits live against local playlists,
  /// reserved system names (`'收藏'`, `'播放历史'`), and other kept backup playlists.
  Map<String, String> _validateConflictDrafts() {
    final Map<String, String> errorsByBackupPlId = <String, String>{};
    final ParsedPortableBackup? backup = widget.plan.parsedBackup;
    if (backup == null) return errorsByBackupPlId;

    // 1. Compute effective local playlist normalized names after local renames.
    final Map<String, String> localRenamesById = <String, String>{};
    for (final _PlaylistConflictDraft draft in _conflictDrafts.values) {
      if (draft.target == _ConflictResolutionTarget.renameLocal &&
          draft.conflict.conflictingLocalPlaylistId != null) {
        localRenamesById[draft.conflict.conflictingLocalPlaylistId!] =
            draft.localController.text.trim();
      }
    }

    final Map<String, String> effectiveLocalNormOwners = <String, String>{};
    final Set<String> duplicateLocalNorms = <String>{};
    for (final _LocalPlaylistSnapshot local in _localPlaylists) {
      final String? rename = localRenamesById[local.playlistId];
      final String effectiveNorm =
          rename != null ? normalizeName(rename) : local.nameNorm;
      if (effectiveNorm.isNotEmpty) {
        if (effectiveLocalNormOwners.containsKey(effectiveNorm)) {
          duplicateLocalNorms.add(effectiveNorm);
        } else {
          effectiveLocalNormOwners[effectiveNorm] = local.playlistId;
        }
      }
    }

    // 2. Validate local rename inputs themselves.
    for (final _PlaylistConflictDraft draft in _conflictDrafts.values) {
      if (draft.target == _ConflictResolutionTarget.renameLocal) {
        final String raw = draft.localController.text.trim();
        final String norm = normalizeName(raw);
        if (raw.isEmpty) {
          errorsByBackupPlId[draft.conflict.backupPlaylistId] =
              '本地歌单新名称不能为空。';
        } else if (kReservedPlaylistNamesNorm.contains(norm)) {
          errorsByBackupPlId[draft.conflict.backupPlaylistId] =
              '「$raw」为系统保留名称（收藏 / 播放历史），请更换。';
        } else if (duplicateLocalNorms.contains(norm)) {
          errorsByBackupPlId[draft.conflict.backupPlaylistId] =
              '本地歌单新名称「$raw」与其他本地歌单重名。';
        }
      }
    }

    // 3. Validate all kept backup playlists (conflicting and non-conflicting).
    final Map<String, String> usedIncomingNorms = <String, String>{};
    for (final BackupPlaylist pl in backup.playlists) {
      final _PlaylistConflictDraft? draft = _conflictDrafts[pl.playlistId];
      if (draft != null &&
          draft.target == _ConflictResolutionTarget.skipIncoming) {
        continue;
      }

      final String effectiveName = (draft != null &&
              draft.target == _ConflictResolutionTarget.renameIncoming)
          ? draft.incomingController.text.trim()
          : pl.name.trim();
      final String norm = normalizeName(effectiveName);

      if (effectiveName.isEmpty) {
        errorsByBackupPlId[pl.playlistId] = '歌单名称不能为空。';
        continue;
      }
      if (kReservedPlaylistNamesNorm.contains(norm)) {
        errorsByBackupPlId[pl.playlistId] =
            '「$effectiveName」为系统保留名称（收藏 / 播放历史），请重新命名。';
        continue;
      }
      if (effectiveLocalNormOwners.containsKey(norm)) {
        errorsByBackupPlId[pl.playlistId] =
            '「$effectiveName」与本地已有歌单重名，请更换名称或重命名本地歌单。';
        continue;
      }
      if (usedIncomingNorms.containsKey(norm)) {
        errorsByBackupPlId[pl.playlistId] =
            '「$effectiveName」与本次备份中的另一个歌单重名。';
        continue;
      }
      usedIncomingNorms[norm] = pl.playlistId;
    }

    return errorsByBackupPlId;
  }

  /// Validates ambiguity resolutions (every ambiguous group must choose a
  /// distinct verified candidate file_id).
  Map<String, String> _validateAmbiguities() {
    final Map<String, String> errorsByRelPath = <String, String>{};
    final Set<String> usedFileIds = <String>{};

    for (final FileGroupMatchPlan m in widget.plan.fileGroupMatches) {
      if (m.isResolvedActive && m.matchedCandidate != null) {
        usedFileIds.add(m.matchedCandidate!.fileId);
      }
    }

    for (final FileGroupMatchPlan amb in widget.plan.ambiguities) {
      final String relPath = amb.group.relativePath;
      if (amb.ambiguousCandidates.isEmpty) {
        errorsByRelPath[relPath] = amb.matchKind ==
                FileGroupMatchKind.suppressedByCorrectionRule
            ? '该文件对应专辑当前处于纠错移除或重复抑制状态，请先在「资料库 → 更多 → 纠错与恢复」恢复后再导入。'
            : '当前没有可供绑定的本地候选文件。';
        continue;
      }
      final String? chosenId = _disambiguations[relPath];
      if (chosenId == null || chosenId.isEmpty) {
        errorsByRelPath[relPath] = '请选择要绑定的本地文件副本。';
        continue;
      }
      if (!usedFileIds.add(chosenId)) {
        errorsByRelPath[relPath] = '多个备份文件组不能绑定到同一个本地文件。';
      }
    }
    return errorsByRelPath;
  }

  BackupUserResolutions _buildResolutions() {
    final Map<String, String> backupRenames = <String, String>{};
    final Map<String, String> localRenames = <String, String>{};
    final Set<String> cancelledIds = <String>{};

    for (final _PlaylistConflictDraft draft in _conflictDrafts.values) {
      switch (draft.target) {
        case _ConflictResolutionTarget.renameIncoming:
          backupRenames[draft.conflict.backupPlaylistId] =
              draft.incomingController.text.trim();
        case _ConflictResolutionTarget.renameLocal:
          final String? localId = draft.conflict.conflictingLocalPlaylistId;
          if (localId != null && localId.isNotEmpty) {
            localRenames[localId] = draft.localController.text.trim();
          }
        case _ConflictResolutionTarget.skipIncoming:
          cancelledIds.add(draft.conflict.backupPlaylistId);
      }
    }

    return BackupUserResolutions(
      backupPlaylistRenames: backupRenames,
      localPlaylistRenames: localRenames,
      cancelledBackupPlaylistIds: cancelledIds,
      disambiguatedFileGroupTargets:
          Map<String, String>.unmodifiable(_disambiguations),
      keepMissingAsPlaceholders: _keepMissingAsPlaceholders,
    );
  }

  Future<void> _handleCommitRestore() async {
    if (_committing || _loadingLocalPlaylists) return;
    final Map<String, String> conflictErrors = _validateConflictDrafts();
    final Map<String, String> ambiguityErrors = _validateAmbiguities();
    if (conflictErrors.isNotEmpty || ambiguityErrors.isNotEmpty) {
      setState(() {});
      return;
    }

    setState(() {
      _committing = true;
    });

    try {
      final AppServices services = ref.read(appServicesProvider);
      final BackupUserResolutions resolutions = _buildResolutions();
      final BackupRestoreResult result = await services.portableBackupService
          .commitRestore(widget.plan, resolutions);
      if (!mounted) return;

      if (result.isSuccess) {
        showToast(ref, '备份恢复完成');
        await _showSuginaNoticeDialog(
          context,
          title: '恢复成功',
          icon: FideluneIconId.check,
          message: '本次事务恢复已完成：\n'
              '• 整专收藏：+${result.albumsFavorited}'
              '${result.pendingAlbumsCreated > 0 ? '（待补全 ${result.pendingAlbumsCreated}）' : ''}\n'
              '• 单曲收藏：+${result.tracksFavoritedAdded}\n'
              '• 新建歌单：+${result.playlistsCreated}\n'
              '• 缺失占位：新建 ${result.placeholdersCreated} / 复用 ${result.placeholdersReused}',
        );
        if (mounted) {
          Navigator.of(context).pop(result);
        }
      } else {
        await _showSuginaNoticeDialog(
          context,
          title: '恢复未提交（已回滚）',
          icon: FideluneIconId.warning,
          isWarning: true,
          message: '${_restoreStatusLabel(result.status)}\n\n'
              '${result.detail ?? '数据库保持原状，未产生任何部分写入。'}',
        );
      }
    } catch (e) {
      if (!mounted) return;
      await _showSuginaNoticeDialog(
        context,
        title: '恢复失败（已回滚）',
        icon: FideluneIconId.warning,
        isWarning: true,
        message: '提交事务时发生异常，所有变更已回滚：$e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _committing = false;
        });
      }
    }
  }

  String _restoreStatusLabel(BackupRestoreStatus status) {
    switch (status) {
      case BackupRestoreStatus.restored:
        return '恢复成功';
      case BackupRestoreStatus.rejectedInvalidPlan:
        return '预检计划无效';
      case BackupRestoreStatus.rejectedDuplicateBackup:
        return '该备份已恢复过，不可重复提交';
      case BackupRestoreStatus.rejectedUnresolvedConflicts:
        return '存在未解决的冲突或歧义';
      case BackupRestoreStatus.rejectedStaleFileVersion:
        return '本地文件在预检后发生变化，请重新选择备份预检';
      case BackupRestoreStatus.rejectedNoEffectiveChanges:
        return '当前选择下没有可提交的有效变更';
      case BackupRestoreStatus.failedRolledBack:
        return '事务执行出错，已完整回滚';
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;
    final double bottomSafe = math.max(12.0, MediaQuery.paddingOf(context).bottom);
    final BackupPreflightPlan plan = widget.plan;

    final int exactMatchedCount = plan.fileGroupMatches
        .where((FileGroupMatchPlan m) =>
            m.matchKind == FileGroupMatchKind.exactOriginalPath)
        .length;
    final int movedReboundCount = plan.fileGroupMatches
        .where((FileGroupMatchPlan m) =>
            m.matchKind == FileGroupMatchKind.movedCrossPath)
        .length;
    final int missingTrackCount = plan.missingTrackRefs.length;
    final int completeAlbumCount = plan.favoriteAlbumMatches
        .where((FavoriteAlbumMatchPlan a) => a.isCompleteMatch)
        .length;
    final int pendingAlbumCount = plan.incompleteAlbumAnchors.length;
    final int conflictCount = plan.playlistConflicts.length;
    final int ambiguityCount = plan.ambiguities.length;

    final Map<String, String> conflictErrors = _loadingLocalPlaylists
        ? const <String, String>{}
        : _validateConflictDrafts();
    final Map<String, String> ambiguityErrors = _validateAmbiguities();
    final bool canCommit = !_committing &&
        !_loadingLocalPlaylists &&
        conflictErrors.isEmpty &&
        ambiguityErrors.isEmpty;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(height: topInset + 6),
            const _BackupHeaderBar(title: '恢复预检确认'),
            const SuginaRuleDivider(horizontalInset: 16),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
                children: <Widget>[
                  if (plan.warnings.isNotEmpty)
                    SuginaCardGroup.single(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '兼容性提示',
                            style: SuginaTypography.cardTitle.copyWith(
                              color: colors.gold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          ...plan.warnings.map(
                            (String w) => Text(
                              '• $w',
                              style: SuginaTypography.small.copyWith(
                                color: colors.mut,
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                  const _SectionHeading(title: '预检匹配摘要（尚未写入数据库）'),
                  SuginaCardGroup(
                    padding: const EdgeInsets.symmetric(horizontal: 15),
                    margin: const EdgeInsets.only(top: 6, bottom: 18),
                    children: <Widget>[
                      _SummaryMetricRow(
                        label: '原路径精确匹配文件',
                        value: '$exactMatchedCount 组',
                        valueColor: colors.ink,
                      ),
                      _SummaryMetricRow(
                        label: '移动 / 重绑定匹配文件',
                        value: '$movedReboundCount 组',
                        valueColor: colors.tone,
                      ),
                      _SummaryMetricRow(
                        label: '本地缺失（灰显占位曲目）',
                        value: '$missingTrackCount 首',
                        valueColor: missingTrackCount > 0
                            ? colors.gold
                            : colors.mut,
                      ),
                      _SummaryMetricRow(
                        label: '完整匹配整专收藏',
                        value: '$completeAlbumCount 张',
                        valueColor: colors.ink,
                      ),
                      _SummaryMetricRow(
                        label: '待补全整专收藏',
                        value: '$pendingAlbumCount 张',
                        valueColor: pendingAlbumCount > 0
                            ? colors.gold
                            : colors.mut,
                      ),
                      _SummaryMetricRow(
                        label: '歌单名称冲突',
                        value: '$conflictCount 项',
                        valueColor: conflictCount > 0
                            ? colors.star
                            : colors.mut,
                      ),
                      _SummaryMetricRow(
                        label: '文件匹配歧义',
                        value: '$ambiguityCount 项',
                        valueColor: ambiguityCount > 0
                            ? colors.star
                            : colors.mut,
                      ),
                    ],
                  ),

                  if (missingTrackCount > 0)
                    SuginaCardGroup.single(
                      margin: const EdgeInsets.only(bottom: 18),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 12,
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '保留缺失曲目为灰显占位',
                                  style: SuginaTypography.body.copyWith(
                                    fontSize: 15,
                                    color: colors.text,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '待对应原始文件后续放入 Music/ 并扫描后自动无损转正',
                                  style: SuginaTypography.small.copyWith(
                                    color: colors.mut,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Switch.adaptive(
                            value: _keepMissingAsPlaceholders,
                            activeTrackColor: colors.tone,
                            onChanged: (bool val) {
                              setState(() {
                                _keepMissingAsPlaceholders = val;
                              });
                            },
                          ),
                        ],
                      ),
                    ),

                  // Interactive Playlist Name Conflict Editor
                  if (_conflictDrafts.isNotEmpty) ...<Widget>[
                    const _SectionHeading(title: '歌单重名与保留名处理'),
                    ..._conflictDrafts.values.map((_PlaylistConflictDraft draft) {
                      final String backupPlId = draft.conflict.backupPlaylistId;
                      final String? errorText = conflictErrors[backupPlId];
                      final bool canRenameLocal = draft.conflict.kind ==
                              PlaylistConflictKind.localNameCollision &&
                          draft.conflict.conflictingLocalPlaylistId != null &&
                          !_isSystemLocalPlaylist(
                            draft.conflict.conflictingLocalPlaylistId!,
                          );

                      return SuginaCardGroup.single(
                        key: Key('playlist_conflict_$backupPlId'),
                        margin: const EdgeInsets.only(top: 6, bottom: 14),
                        padding: const EdgeInsets.all(15),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                FideluneIcon(
                                  FideluneIconId.warning,
                                  size: 17,
                                  color: colors.star,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '导入歌单「${draft.conflict.backupPlaylistName}」',
                                    style: SuginaTypography.cardTitle.copyWith(
                                      color: colors.text,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _conflictKindDescription(draft.conflict),
                              style: SuginaTypography.small.copyWith(
                                color: colors.mut,
                                height: 1.45,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: <Widget>[
                                _ChoiceChipButton(
                                  label: '重命名导入歌单',
                                  selected: draft.target ==
                                      _ConflictResolutionTarget.renameIncoming,
                                  onTap: () => setState(() {
                                    draft.target = _ConflictResolutionTarget
                                        .renameIncoming;
                                  }),
                                ),
                                if (canRenameLocal)
                                  _ChoiceChipButton(
                                    label: '重命名本地歌单',
                                    selected: draft.target ==
                                        _ConflictResolutionTarget.renameLocal,
                                    onTap: () => setState(() {
                                      draft.target = _ConflictResolutionTarget
                                          .renameLocal;
                                    }),
                                  ),
                                _ChoiceChipButton(
                                  label: '跳过此歌单',
                                  selected: draft.target ==
                                      _ConflictResolutionTarget.skipIncoming,
                                  onTap: () => setState(() {
                                    draft.target =
                                        _ConflictResolutionTarget.skipIncoming;
                                  }),
                                ),
                              ],
                            ),
                            if (draft.target ==
                                _ConflictResolutionTarget.renameIncoming) ...<Widget>[
                              const SizedBox(height: 12),
                              _SuginaTextField(
                                key: Key('conflict_incoming_input_$backupPlId'),
                                controller: draft.incomingController,
                                hintText: '输入导入歌单的新名称',
                                onChanged: (String _) => setState(() {}),
                              ),
                            ],
                            if (draft.target ==
                                _ConflictResolutionTarget.renameLocal) ...<Widget>[
                              const SizedBox(height: 12),
                              Text(
                                '原本地歌单「${draft.conflict.conflictingLocalPlaylistName ?? ''}」将改为：',
                                style: SuginaTypography.small.copyWith(
                                  color: colors.mut,
                                ),
                              ),
                              const SizedBox(height: 6),
                              _SuginaTextField(
                                key: Key('conflict_local_input_$backupPlId'),
                                controller: draft.localController,
                                hintText: '输入本地歌单的新名称',
                                onChanged: (String _) => setState(() {}),
                              ),
                            ],
                            if (errorText != null) ...<Widget>[
                              const SizedBox(height: 8),
                              Text(
                                errorText,
                                style: SuginaTypography.small.copyWith(
                                  color: colors.danger,
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    }),
                  ],

                  // Interactive Ambiguity Resolver
                  if (plan.ambiguities.isNotEmpty) ...<Widget>[
                    const _SectionHeading(title: '文件匹配歧义确认'),
                    ...plan.ambiguities.map((FileGroupMatchPlan amb) {
                      final String relPath = amb.group.relativePath;
                      final String? selectedFileId = _disambiguations[relPath];
                      final String? errorText = ambiguityErrors[relPath];

                      return SuginaCardGroup.single(
                        key: Key('ambiguity_group_$relPath'),
                        margin: const EdgeInsets.only(top: 6, bottom: 14),
                        padding: const EdgeInsets.all(15),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              relPath,
                              style: SuginaTypography.cardTitle.copyWith(
                                color: colors.text,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '包含 ${amb.group.tracks.length} 首曲目 · '
                              '${_formatBytes(amb.group.fileSizeBytes)}',
                              style: SuginaTypography.small.copyWith(
                                color: colors.mut,
                              ),
                            ),
                            if (amb.ambiguousCandidates.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 10),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.glass,
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(8),
                                  ),
                                  border: Border.all(
                                    color: errorText != null
                                        ? colors.danger
                                        : colors.line,
                                  ),
                                ),
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    isExpanded: true,
                                    dropdownColor: colors.bg,
                                    value: amb.ambiguousCandidates.any(
                                      (LocalFileCandidate c) =>
                                          c.fileId == selectedFileId,
                                    )
                                        ? selectedFileId
                                        : null,
                                    hint: Text(
                                      '选择对应的本地文件副本',
                                      style: SuginaTypography.small.copyWith(
                                        color: colors.mut,
                                      ),
                                    ),
                                    items: amb.ambiguousCandidates
                                        .map((LocalFileCandidate cand) {
                                      return DropdownMenuItem<String>(
                                        value: cand.fileId,
                                        child: Text(
                                          cand.sourceUri,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: SuginaTypography.small
                                              .copyWith(
                                            fontSize: 14,
                                            color: colors.text,
                                          ),
                                        ),
                                      );
                                    }).toList(growable: false),
                                    onChanged: (String? value) {
                                      if (value == null) return;
                                      setState(() {
                                        _disambiguations[relPath] = value;
                                      });
                                    },
                                  ),
                                ),
                              ),
                            ],
                            if (errorText != null) ...<Widget>[
                              const SizedBox(height: 8),
                              Text(
                                errorText,
                                style: SuginaTypography.small.copyWith(
                                  color: colors.danger,
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    }),
                  ],
                ],
              ),
            ),

            // Bottom Commit / Cancel Bar
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.glass,
                border: Border(
                  top: BorderSide(color: colors.line, width: 1),
                ),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  18,
                  12,
                  18,
                  math.max(bottomSafe, widget.bottomReservedPadding * 0.25),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: GestureDetector(
                        key: const Key('backup_preflight_cancel'),
                        onTap: _committing
                            ? null
                            : () => Navigator.of(context).pop(),
                        behavior: HitTestBehavior.opaque,
                        child: Container(
                          height: 46,
                          decoration: BoxDecoration(
                            gradient: colors.cardstockGradient,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.primaryBtn),
                            ),
                            border: Border.all(color: colors.line, width: 1),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '取消',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: colors.text,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: GestureDetector(
                        key: const Key('backup_preflight_confirm'),
                        onTap: canCommit
                            ? () => unawaited(_handleCommitRestore())
                            : null,
                        behavior: HitTestBehavior.opaque,
                        child: Opacity(
                          opacity:
                              canCommit ? 1.0 : SuginaMotion.disabledOpacity,
                          child: SizedBox(
                            height: 46,
                            child: SuginaNightSurface(
                              borderRadius: const BorderRadius.all(
                                Radius.circular(SuginaRadii.primaryBtn),
                              ),
                              doubleGoldBorder: true,
                              child: Center(
                                child: _committing
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Color(0xFFFFF8E9),
                                        ),
                                      )
                                    : const Text(
                                        '确认恢复',
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFFFFF8E9),
                                        ),
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _isSystemLocalPlaylist(String playlistId) {
    for (final _LocalPlaylistSnapshot lp in _localPlaylists) {
      if (lp.playlistId == playlistId) {
        return lp.isSystem;
      }
    }
    return false;
  }

  String _conflictKindDescription(PlaylistNameConflict c) {
    switch (c.kind) {
      case PlaylistConflictKind.reservedSystemName:
        return '该名称与系统保留名称（收藏 / 播放历史）冲突，必须修改或跳过。';
      case PlaylistConflictKind.localNameCollision:
        return '本地已存在同名歌单「${c.conflictingLocalPlaylistName ?? c.backupPlaylistName}」，请重命名导入歌单、重命名本地歌单或跳过。';
      case PlaylistConflictKind.intraBackupDuplicate:
        return '备份文件内部存在多个同名歌单，请修改名称或跳过。';
    }
  }
}

class _BackupHeaderBar extends StatelessWidget {
  const _BackupHeaderBar({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
      child: Row(
        children: <Widget>[
          GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            behavior: HitTestBehavior.opaque,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: FideluneIcon(
                  FideluneIconId.back,
                  size: 21,
                  color: colors.ink,
                  semanticLabel: '返回',
                ),
              ),
            ),
          ),
          Expanded(
            child: Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SuginaTypography.subhead.copyWith(color: colors.text),
            ),
          ),
          const SizedBox(width: 44, height: 44),
        ],
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({
    required this.title,
    this.highlighted = false,
  });

  final String title;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 2),
      child: Text(
        title,
        style: SuginaTypography.small.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: highlighted ? colors.gold : colors.tone,
        ),
      ),
    );
  }
}

class _BackupActionRow extends StatelessWidget {
  const _BackupActionRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.onTap,
    super.key,
  });

  final FideluneIconId icon;
  final String title;
  final String subtitle;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Opacity(
      opacity: enabled ? 1.0 : SuginaMotion.disabledOpacity,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 58),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: Row(
              children: <Widget>[
                Container(
                  width: 31,
                  height: 31,
                  decoration: BoxDecoration(
                    color: colors.petal,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: FideluneIcon(icon, size: 16, color: colors.gold),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: SuginaTypography.body.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: colors.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FideluneIcon(
                  FideluneIconId.right,
                  size: 15,
                  color: colors.gold,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SummaryMetricRow extends StatelessWidget {
  const _SummaryMetricRow({
    required this.label,
    required this.value,
    required this.valueColor,
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: SuginaTypography.body.copyWith(
                fontSize: 14,
                color: colors.text,
              ),
            ),
          ),
          Text(
            value,
            style: SuginaTypography.body.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: valueColor,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceChipButton extends StatelessWidget {
  const _ChoiceChipButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? colors.tint : colors.glass,
          borderRadius: const BorderRadius.all(
            Radius.circular(SuginaRadii.pill),
          ),
          border: Border.all(
            color: selected ? colors.tone : colors.line,
            width: 1,
          ),
        ),
        child: Text(
          label,
          style: SuginaTypography.small.copyWith(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? colors.ink : colors.mut,
          ),
        ),
      ),
    );
  }
}

class _SuginaTextField extends StatelessWidget {
  const _SuginaTextField({
    required this.controller,
    required this.hintText,
    required this.onChanged,
    super.key,
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Container(
      decoration: BoxDecoration(
        color: colors.glass,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        border: Border.all(color: colors.line, width: 1),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        style: SuginaTypography.body.copyWith(
          fontSize: 15,
          color: colors.text,
        ),
        decoration: InputDecoration(
          hintText: hintText,
          hintStyle: SuginaTypography.small.copyWith(
            fontSize: 14,
            color: colors.mut,
          ),
          border: InputBorder.none,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
      ),
    );
  }
}

Future<void> _showSuginaNoticeDialog(
  BuildContext context, {
  required String title,
  required String message,
  required FideluneIconId icon,
  bool isWarning = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) {
      final SuginaColors colors = dialogContext.sugina;
      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 26),
        child: Container(
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.dialog),
            ),
            border: Border.all(color: colors.thread, width: 1),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.shadow,
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  FideluneIcon(
                    icon,
                    size: 20,
                    color: isWarning ? colors.star : colors.tone,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: SuginaTypography.subhead.copyWith(
                        fontSize: 17,
                        color: colors.text,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                message,
                style: SuginaTypography.small.copyWith(
                  fontSize: 14,
                  height: 1.52,
                  color: colors.mut,
                ),
              ),
              const SizedBox(height: 18),
              GestureDetector(
                onTap: () => Navigator.of(dialogContext).pop(),
                behavior: HitTestBehavior.opaque,
                child: const SuginaNightSurface(
                  borderRadius: BorderRadius.all(
                    Radius.circular(SuginaRadii.primaryBtn),
                  ),
                  doubleGoldBorder: true,
                  padding: EdgeInsets.symmetric(vertical: 11),
                  child: Center(
                    child: Text(
                      '我知道了',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFFFF8E9),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../domain/categories/category_service.dart';
import '../../domain/library/correction_and_recovery_service.dart';
import '../../domain/playback/playback_models.dart';
import '../shared/context_menus.dart';

/// Sugina V3.2 Correction & Recovery utility page (`SuginaPageScene.utility`).
///
/// - Search input + segmented `专辑` / `分类` tabs.
/// - Lists unexpired timed recovery records via
///   [CorrectionAndRecoveryService.listRecoveryRecords] displaying record name,
///   removal reason, remaining days (`剩余 X 天`) or `原文件缺失` badge, and a
///   `恢复` action.
/// - Album restore invokes [CorrectionAndRecoveryService.restoreAlbumRecord]
///   with clear feedback for restored / missing source / conflict states.
/// - Category restore invokes [CategoryService.restoreCategoryRecord] and
///   resolves [CategoryRestoreConflict] via a rename dialog.
class CorrectionRecoveryPage extends ConsumerStatefulWidget {
  const CorrectionRecoveryPage({super.key});

  @override
  ConsumerState<CorrectionRecoveryPage> createState() =>
      _CorrectionRecoveryPageState();
}

class _CorrectionRecoveryPageState
    extends ConsumerState<CorrectionRecoveryPage> {
  static const Set<String> _kWatchedTables = <String>{
    'recovery_records',
    'correction_rules',
    'albums',
    'categories',
    'app_settings',
  };

  final TextEditingController _searchController = TextEditingController();
  String _recordType = 'album';
  String _query = '';
  List<RecoveryRecordView> _records = const <RecoveryRecordView>[];
  bool _loading = true;
  String? _restoringRecordId;
  int _loadToken = 0;
  StreamSubscription<Set<String>>? _dbSub;

  @override
  void initState() {
    super.initState();
    _subscribeDb();
    unawaited(_loadRecords());
  }

  @override
  void dispose() {
    unawaited(_dbSub?.cancel());
    _searchController.dispose();
    super.dispose();
  }

  void _subscribeDb() {
    final AppServices services = ref.read(appServicesProvider);
    _dbSub = services.database.committedTableChanges.listen((Set<String> tables) {
      if (tables.any(_kWatchedTables.contains)) {
        unawaited(_loadRecords());
      }
    });
  }

  Future<void> _loadRecords() async {
    final int token = ++_loadToken;
    try {
      final List<RecoveryRecordView> rows = await ref
          .read(appServicesProvider)
          .correctionAndRecoveryService
          .listRecoveryRecords(
            recordType: _recordType,
            query: _query,
          );
      if (!mounted || token != _loadToken) return;
      setState(() {
        _records = rows;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _loading = false;
      });
    }
  }

  void _switchTab(String nextType) {
    if (_recordType == nextType) return;
    setState(() {
      _recordType = nextType;
      _loading = true;
    });
    unawaited(_loadRecords());
  }

  String _reasonLabel(RecoveryRecordView view) {
    final String code =
        view.record.reasonCode.isNotEmpty ? view.record.reasonCode : view.ruleType;
    switch (code) {
      case 'remove_album':
        return '从曲库移除';
      case 'dedup_suppress_album':
        return '重复专辑去重隐藏';
      case 'cancel_custom_album':
        return '取消自设专辑';
      case 'remove_category':
        return '删除分类';
      default:
        return code.isNotEmpty ? code : '纠错记录';
    }
  }

  Future<void> _handleRestore(RecoveryRecordView view) async {
    if (_restoringRecordId != null) return;
    setState(() => _restoringRecordId = view.record.recordId);

    try {
      if (view.record.recordType == 'album') {
        await _restoreAlbum(view);
      } else {
        await _restoreCategory(view);
      }
    } finally {
      if (mounted) {
        setState(() => _restoringRecordId = null);
      }
    }
  }

  Future<void> _restoreAlbum(RecoveryRecordView view) async {
    final AppServices services = ref.read(appServicesProvider);
    try {
      final RestoreAlbumResult res = await services.correctionAndRecoveryService
          .restoreAlbumRecord(view.record.recordId);
      if (!mounted) return;
      switch (res.status) {
        case RestoreAlbumStatus.restored:
          ref.invalidate(discoverSnapshotProvider);
          final List<String> extras = <String>[];
          if (res.restoredAlbumFavorite) {
            extras.add('整张收藏');
          }
          if (res.restoredTrackFavoriteCount > 0) {
            extras.add('${res.restoredTrackFavoriteCount} 首单曲收藏');
          }
          final String suffix =
              extras.isNotEmpty ? '（已恢复${extras.join('与')}）' : '';
          showToast(ref, '已恢复专辑「${view.record.displayName}」$suffix');
          await _loadRecords();

        case RestoreAlbumStatus.alreadyRestored:
          showToast(ref, '该专辑记录已恢复');
          await _loadRecords();

        case RestoreAlbumStatus.missingSource:
          showToast(ref, '原文件缺失，无法恢复专辑「${view.record.displayName}」');
          await _loadRecords();

        case RestoreAlbumStatus.sameRootAlreadyActive:
          await showSuginaConfirmDialog(
            context,
            title: '同目录存在活跃专辑',
            message: '该目录已存在生效中的自设专辑，无法直接恢复此记录。请先取消当前自设专辑后再试。',
            cancelLabel: '关闭',
            confirmLabel: '知道了',
          );

        case RestoreAlbumStatus.expiredOrNotFound:
          showToast(ref, '恢复记录已过期或不存在');
          await _loadRecords();

        case RestoreAlbumStatus.invalidSnapshot:
          showToast(ref, res.detail ?? '恢复快照数据异常，无法恢复');
      }
    } catch (e) {
      if (mounted) {
        showToast(ref, '恢复专辑失败：$e');
      }
    }
  }

  Future<void> _restoreCategory(RecoveryRecordView view) async {
    final AppServices services = ref.read(appServicesProvider);
    String? resolvedNewName;

    while (mounted) {
      try {
        final RestoreCategoryResult res =
            await services.categoryService.restoreCategoryRecord(
          view.record.recordId,
          resolvedNewName: resolvedNewName,
        );
        if (!mounted) return;

        switch (res.status) {
          case RestoreCategoryStatus.restored:
            ref.invalidate(discoverSnapshotProvider);
            final String name =
                res.restoredCategory?.nameDisplay ?? view.record.displayName;
            final String detail = res.restoredTrackCount > 0
                ? '（恢复 ${res.restoredTrackCount} 首曲目归属）'
                : '';
            showToast(ref, '已恢复分类「$name」$detail');
            await _loadRecords();
            return;

          case RestoreCategoryStatus.alreadyRestored:
            showToast(ref, '该分类记录已恢复');
            await _loadRecords();
            return;

          case RestoreCategoryStatus.nameConflict:
            final CategoryRestoreConflict? conflict = res.conflict;
            final String dimLabel =
                conflict?.dimension == CategoryDimensions.genre
                    ? '风格'
                    : '人物与团体';
            final String conflictName =
                conflict?.conflictingNameDisplay ?? view.record.displayName;
            final String? nextName = await showSuginaTextInputDialog(
              context,
              title: '分类名称冲突',
              message: '「$dimLabel」中已存在同名分类「$conflictName」。'
                  '请为待恢复分类输入一个新名称后继续恢复。',
              initialValue: '${conflict?.requestedName ?? view.record.displayName} (恢复)',
              hintText: '输入新的分类名称',
              confirmLabel: '重命名并恢复',
            );
            if (nextName == null || !mounted) {
              return;
            }
            resolvedNewName = nextName;
            continue;

          case RestoreCategoryStatus.expiredOrNotFound:
            showToast(ref, '恢复记录已过期或不存在');
            await _loadRecords();
            return;

          case RestoreCategoryStatus.invalidSnapshot:
            showToast(ref, res.detail ?? '恢复快照数据异常，无法恢复');
            return;
        }
      } on CategoryValidationException catch (e) {
        if (mounted) {
          showToast(ref, e.message);
        }
        return;
      } catch (e) {
        if (mounted) {
          showToast(ref, '恢复分类失败：$e');
        }
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final MediaQueryData mq = MediaQuery.of(context);
    final double topInset = mq.padding.top;
    final double bottomSafe = math.max(12.0, mq.padding.bottom);
    final AppServices services = ref.watch(appServicesProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            services.playbackController.currentState;
    final double bottomPadding =
        (playbackState.showMiniPlayer ? 124.0 : 68.0) + bottomSafe;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // Top bar
            Padding(
              padding: EdgeInsets.fromLTRB(8, topInset + 6, 12, 6),
              child: Row(
                children: <Widget>[
                  Semantics(
                    button: true,
                    label: '返回',
                    child: GestureDetector(
                      onTap: () => Navigator.of(context).pop(),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.back,
                            size: 22,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '纠错与恢复',
                      textAlign: TextAlign.center,
                      style: SuginaTypography.subhead.copyWith(
                        color: colors.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 44, height: 44),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 20),

            // Search box + Segmented tabs (专辑 / 分类)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
              child: Column(
                children: <Widget>[
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.glass,
                      borderRadius: const BorderRadius.all(Radius.circular(10)),
                      border: Border.all(color: colors.line, width: 1),
                    ),
                    child: Row(
                      children: <Widget>[
                        const SizedBox(width: 12),
                        FideluneIcon(
                          FideluneIconId.search,
                          size: 17,
                          color: colors.mut,
                        ),
                        Expanded(
                          child: TextField(
                            controller: _searchController,
                            onChanged: (String value) {
                              setState(() {
                                _query = value;
                              });
                              unawaited(_loadRecords());
                            },
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              color: colors.text,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 11,
                              ),
                              hintText: _recordType == 'album'
                                  ? '搜索已移除的专辑名称…'
                                  : '搜索已删除的分类名称…',
                              hintStyle: SuginaTypography.body.copyWith(
                                fontSize: 14.5,
                                color: colors.mut,
                              ),
                            ),
                          ),
                        ),
                        if (_query.isNotEmpty)
                          GestureDetector(
                            onTap: () {
                              _searchController.clear();
                              setState(() {
                                _query = '';
                              });
                              unawaited(_loadRecords());
                            },
                            behavior: HitTestBehavior.opaque,
                            child: SizedBox(
                              width: 40,
                              height: 40,
                              child: Center(
                                child: FideluneIcon(
                                  FideluneIconId.close,
                                  size: 15,
                                  color: colors.mut,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  _RecoverySegmentBar(
                    activeType: _recordType,
                    onSelect: _switchTab,
                  ),
                ],
              ),
            ),

            // Records list
            Expanded(
              child: _loading
                  ? Center(
                      child: CircularProgressIndicator(
                        color: colors.tone,
                        strokeWidth: 2,
                      ),
                    )
                  : _records.isEmpty
                      ? SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(
                            20,
                            30,
                            20,
                            bottomPadding,
                          ),
                          child: SuginaEmptyState(
                            icon: FideluneIconId.history,
                            title: _query.trim().isNotEmpty
                                ? '未找到匹配的恢复记录'
                                : (_recordType == 'album'
                                    ? '暂无可恢复的专辑记录'
                                    : '暂无可恢复的分类记录'),
                            message: '从曲库移除的专辑、去重隐藏的重复专辑及删除的分类，会在保留期限内列在此处供限期恢复。',
                          ),
                        )
                      : ListView.builder(
                          padding: EdgeInsets.fromLTRB(
                            20,
                            4,
                            20,
                            bottomPadding,
                          ),
                          itemCount: _records.length,
                          itemBuilder: (BuildContext context, int index) {
                            final RecoveryRecordView view = _records[index];
                            final bool isRestoring =
                                _restoringRecordId == view.record.recordId;
                            return _RecoveryRecordCard(
                              view: view,
                              reasonLabel: _reasonLabel(view),
                              isRestoring: isRestoring,
                              disabled: _restoringRecordId != null,
                              onRestore: () => unawaited(_handleRestore(view)),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecoverySegmentBar extends StatelessWidget {
  const _RecoverySegmentBar({
    required this.activeType,
    required this.onSelect,
  });

  final String activeType;
  final void Function(String type) onSelect;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.soft,
        borderRadius: const BorderRadius.all(Radius.circular(9)),
        border: Border.all(color: colors.line, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: <Widget>[
            _tab(
              context,
              label: '专辑',
              selected: activeType == 'album',
              onTap: () => onSelect('album'),
            ),
            _tab(
              context,
              label: '分类',
              selected: activeType == 'category',
              onTap: () => onSelect('category'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tab(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final SuginaColors colors = context.sugina;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 36,
          decoration: BoxDecoration(
            color: selected ? colors.ink : Colors.transparent,
            borderRadius: const BorderRadius.all(Radius.circular(6)),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: SuginaTypography.body.copyWith(
              fontSize: 14,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? colors.ivory : colors.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _RecoveryRecordCard extends StatelessWidget {
  const _RecoveryRecordCard({
    required this.view,
    required this.reasonLabel,
    required this.isRestoring,
    required this.disabled,
    required this.onRestore,
  });

  final RecoveryRecordView view;
  final String reasonLabel;
  final bool isRestoring;
  final bool disabled;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool isMissing = view.isMissingSource;
    final bool canTap = !disabled && !isMissing;

    return SuginaCardGroup.single(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(15, 13, 14, 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  view.record.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.cardTitle.copyWith(
                    color: colors.text,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      reasonLabel,
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12.5,
                        color: colors.mut,
                      ),
                    ),
                    if (isMissing)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.danger.withValues(alpha: 0.12),
                          borderRadius: const BorderRadius.all(
                            Radius.circular(SuginaRadii.badge),
                          ),
                          border: Border.all(
                            color: colors.danger.withValues(alpha: 0.45),
                            width: 1,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            '原文件缺失',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: colors.danger,
                              height: 1.15,
                            ),
                          ),
                        ),
                      )
                    else
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.tint,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(SuginaRadii.badge),
                          ),
                          border: Border.all(color: colors.line, width: 1),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            '剩余 ${view.remainingDays} 天',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 11.5,
                              color: colors.ink,
                              height: 1.15,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Opacity(
            opacity: canTap ? 1.0 : SuginaMotion.disabledOpacity,
            child: Semantics(
              button: true,
              enabled: canTap,
              label: '恢复 ${view.record.displayName}',
              child: GestureDetector(
                onTap: canTap ? onRestore : null,
                behavior: HitTestBehavior.opaque,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 64,
                    minHeight: 40,
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: isMissing ? colors.soft : colors.ink,
                      borderRadius: const BorderRadius.all(Radius.circular(8)),
                      border: isMissing
                          ? Border.all(color: colors.line, width: 1)
                          : null,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: isRestoring
                            ? SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colors.ivory,
                                ),
                              )
                            : Text(
                                '恢复',
                                style: SuginaTypography.small.copyWith(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: isMissing ? colors.mut : colors.ivory,
                                ),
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
    );
  }
}

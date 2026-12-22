import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/library/correction_and_recovery_service.dart';
import '../../domain/playback/playback_models.dart' show PlaybackUiState;
import '../info/read_only_info_pages.dart' show formatFileSizeBytes;
import '../shared/artwork_widget.dart';
import '../shared/context_menus.dart';

class _AlbumTrackPreview {
  const _AlbumTrackPreview({
    required this.trackCount,
    required this.trackTitles,
  });

  final int trackCount;
  final List<String> trackTitles;
}

/// Sugina V3.2 Duplicate Albums comparison page (`SuginaPageScene.utility`).
///
/// - Discovers exact-content duplicate native album groups via
///   [CorrectionAndRecoveryService.findDuplicateAlbumGroups].
/// - Empty state: `未发现重复原生专辑`.
/// - Displays each group (`第 i / N 组`, reason: `全部音频及 CUE 文件内容完全一致`)
///   with radio candidate cards showing cover, album title, folder path, track
///   count, and track titles.
/// - System NEVER auto-selects a retained album!
/// - Supports per-group `确认本组` and bottom `批量确认已选组` actions calling
///   [CorrectionAndRecoveryService.confirmDuplicateSelection], clearly stating
///   that only unretained album indices are removed while original files and
///   tags remain untouched.
class DuplicateAlbumsPage extends ConsumerStatefulWidget {
  const DuplicateAlbumsPage({super.key});

  @override
  ConsumerState<DuplicateAlbumsPage> createState() =>
      _DuplicateAlbumsPageState();
}

class _DuplicateAlbumsPageState extends ConsumerState<DuplicateAlbumsPage> {
  List<DuplicateAlbumGroup> _groups = const <DuplicateAlbumGroup>[];
  Map<String, _AlbumTrackPreview> _previewsByAlbumId =
      const <String, _AlbumTrackPreview>{};

  /// Maps `group.contentFullSig` -> user-chosen `keepAlbumId`.
  /// Strictly empty on load: system NEVER auto-selects!
  final Map<String, String> _selectedKeepBySig = <String, String>{};

  bool _loading = true;
  bool _submitting = false;
  String? _loadError;
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadGroups());
  }

  Future<void> _loadGroups() async {
    final int token = ++_loadToken;
    setState(() {
      _loading = true;
      _loadError = null;
    });

    final AppServices services = ref.read(appServicesProvider);
    try {
      final List<DuplicateAlbumGroup> groups =
          await services.correctionAndRecoveryService.findDuplicateAlbumGroups();

      final Map<String, _AlbumTrackPreview> previews =
          <String, _AlbumTrackPreview>{};
      for (final DuplicateAlbumGroup group in groups) {
        for (final AlbumRow album in group.albums) {
          if (previews.containsKey(album.albumId)) continue;
          final List<Map<String, Object?>> rows =
              await services.database.selectMaps(
            '''
SELECT title_raw
FROM tracks
WHERE native_album_id = ? AND status = 'active'
ORDER BY disc_number ASC, track_number ASC, track_id ASC;''',
            <Object?>[album.albumId],
          );
          final List<String> titles = rows
              .map((Map<String, Object?> r) {
                final String raw = (r['title_raw'] as String? ?? '').trim();
                return raw.isNotEmpty ? raw : '未命名曲目';
              })
              .toList(growable: false);
          previews[album.albumId] = _AlbumTrackPreview(
            trackCount: titles.length,
            trackTitles: titles,
          );
        }
      }

      if (!mounted || token != _loadToken) return;
      final Set<String> validSigs =
          groups.map((DuplicateAlbumGroup g) => g.contentFullSig).toSet();
      _selectedKeepBySig.removeWhere((String k, _) => !validSigs.contains(k));
      setState(() {
        _groups = groups;
        _previewsByAlbumId = previews;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _loading = false;
        _loadError = '检测重复原生专辑失败：$e';
      });
    }
  }

  DuplicateGroupSelection _buildSelectionForGroup(
    DuplicateAlbumGroup group,
    String keepAlbumId,
  ) {
    final List<String> suppressIds = group.albums
        .where((AlbumRow a) => a.albumId != keepAlbumId)
        .map((AlbumRow a) => a.albumId)
        .toList(growable: false);
    return DuplicateGroupSelection(
      keepAlbumId: keepAlbumId,
      suppressAlbumIds: suppressIds,
      expectedContentFullSig: group.contentFullSig,
    );
  }

  Future<void> _confirmSingleGroup(DuplicateAlbumGroup group) async {
    final String? keepId = _selectedKeepBySig[group.contentFullSig];
    if (keepId == null || _submitting) return;

    final AlbumRow keptAlbum = group.albums.firstWhere(
      (AlbumRow a) => a.albumId == keepId,
      orElse: () => group.albums.first,
    );
    final String keptTitle = keptAlbum.titleDisplay.isNotEmpty
        ? keptAlbum.titleDisplay
        : keptAlbum.titleRaw;
    final int removeCount = group.albums.length - 1;

    final bool? confirmed = await showSuginaConfirmDialog(
      context,
      title: '确认本组去重选择？',
      message: '将保留「$keptTitle」，并移除其余 $removeCount 张重复专辑的曲库索引。\n\n'
          '此操作仅移除未保留专辑的曲库索引，原始音频与 CUE 文件及内嵌标签均保持原样，绝不改动或删除。'
          '移除后将保留限期纠错恢复记录。',
      confirmLabel: '确认本组',
    );
    if (confirmed != true || !mounted) return;

    await _executeSelections(<DuplicateGroupSelection>[
      _buildSelectionForGroup(group, keepId),
    ]);
  }

  Future<void> _confirmBatchSelectedGroups() async {
    if (_submitting || _selectedKeepBySig.isEmpty) return;

    final List<DuplicateGroupSelection> selections =
        <DuplicateGroupSelection>[];
    int totalSuppressed = 0;
    for (final DuplicateAlbumGroup group in _groups) {
      final String? keepId = _selectedKeepBySig[group.contentFullSig];
      if (keepId == null) continue;
      final DuplicateGroupSelection sel =
          _buildSelectionForGroup(group, keepId);
      if (sel.suppressAlbumIds.isNotEmpty) {
        selections.add(sel);
        totalSuppressed += sel.suppressAlbumIds.length;
      }
    }
    if (selections.isEmpty) return;

    final bool? confirmed = await showSuginaConfirmDialog(
      context,
      title: '批量确认 ${selections.length} 组去重选择？',
      message: '共将移除 $totalSuppressed 张未保留重复专辑的曲库索引。\n\n'
          '此操作仅移除未保留专辑的曲库索引，所有原始音频与 CUE 文件及内嵌标签均保持只读、绝不改动或删除。'
          '移除后均保留限期纠错恢复记录。',
      confirmLabel: '批量确认',
    );
    if (confirmed != true || !mounted) return;

    await _executeSelections(selections);
  }

  Future<void> _executeSelections(
    List<DuplicateGroupSelection> selections,
  ) async {
    setState(() => _submitting = true);
    final AppServices services = ref.read(appServicesProvider);
    try {
      final List<NativeAlbumBanResult> results = await services
          .correctionAndRecoveryService
          .confirmDuplicateSelection(selections);
      final List<String> removedIds =
          results.map((NativeAlbumBanResult r) => r.albumId).toList();
      services.discoverService.evictRemovedAlbumsFromCache(removedIds);
      ref.invalidate(discoverSnapshotProvider);
      if (!mounted) return;
      _selectedKeepBySig.clear();
      showToast(
        ref,
        '已完成去重，已隐藏 ${results.length} 张重复专辑索引（原始文件未改动）',
      );
      await _loadGroups();
    } catch (e) {
      if (mounted) {
        showToast(ref, '确认去重失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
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
    final double dockClearance =
        (playbackState.showMiniPlayer ? 114.0 : 58.0) + bottomSafe;

    final int selectedGroupCount = _groups
        .where(
          (DuplicateAlbumGroup g) =>
              _selectedKeepBySig.containsKey(g.contentFullSig),
        )
        .length;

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
              padding: EdgeInsets.fromLTRB(8, topInset + 6, 8, 6),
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
                      '重复专辑候选',
                      textAlign: TextAlign.center,
                      style: SuginaTypography.subhead.copyWith(
                        color: colors.text,
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '重新检测',
                    child: GestureDetector(
                      onTap: _loading || _submitting
                          ? null
                          : () => unawaited(_loadGroups()),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.refresh,
                            size: 19,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 20),

            Expanded(
              child: _loading
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          CircularProgressIndicator(
                            color: colors.tone,
                            strokeWidth: 2,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '正在校验音频与 CUE 内容指纹…',
                            style: SuginaTypography.small.copyWith(
                              color: colors.mut,
                            ),
                          ),
                        ],
                      ),
                    )
                  : _loadError != null
                      ? SuginaEmptyState(
                          icon: FideluneIconId.warning,
                          title: '检测失败',
                          message: _loadError,
                          actionLabel: '重试',
                          onAction: () => unawaited(_loadGroups()),
                        )
                      : _groups.isEmpty
                          ? SingleChildScrollView(
                              padding: EdgeInsets.fromLTRB(
                                20,
                                36,
                                20,
                                dockClearance + 24,
                              ),
                              child: const SuginaEmptyState(
                                icon: FideluneIconId.album,
                                title: '未发现重复原生专辑',
                                message:
                                    '仅当多张原生专辑的全部音频及 CUE 文件内容完全一致时，才会出现在候选列表中供你人工对比。',
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                12,
                                20,
                                20,
                              ),
                              itemCount: _groups.length + 1,
                              itemBuilder: (BuildContext context, int index) {
                                if (index == 0) {
                                  return _buildSafetyNotice(context);
                                }
                                final int groupIdx = index - 1;
                                final DuplicateAlbumGroup group =
                                    _groups[groupIdx];
                                final String? selectedKeepId =
                                    _selectedKeepBySig[group.contentFullSig];

                                return _DuplicateGroupSection(
                                  groupIndex: groupIdx,
                                  totalGroups: _groups.length,
                                  group: group,
                                  previewsByAlbumId: _previewsByAlbumId,
                                  selectedKeepAlbumId: selectedKeepId,
                                  submitting: _submitting,
                                  onSelectKeep: (String albumId) {
                                    setState(() {
                                      _selectedKeepBySig[group.contentFullSig] =
                                          albumId;
                                    });
                                  },
                                  onConfirmGroup: () =>
                                      unawaited(_confirmSingleGroup(group)),
                                );
                              },
                            ),
            ),

            // Bottom batch confirm bar (shown when duplicate groups exist)
            if (!_loading && _loadError == null && _groups.isNotEmpty)
              Container(
                padding: EdgeInsets.fromLTRB(
                  20,
                  10,
                  20,
                  dockClearance + 10,
                ),
                decoration: BoxDecoration(
                  color: colors.glass,
                  border: Border(
                    top: BorderSide(color: colors.line, width: 1),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      '仅移除未保留专辑的曲库索引，原始音频与内嵌标签均不受影响。',
                      textAlign: TextAlign.center,
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12,
                        color: colors.mut,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Opacity(
                      opacity: selectedGroupCount > 0 && !_submitting
                          ? 1.0
                          : SuginaMotion.disabledOpacity,
                      child: Semantics(
                        button: true,
                        enabled: selectedGroupCount > 0 && !_submitting,
                        label: '批量确认已选组',
                        child: GestureDetector(
                          onTap: selectedGroupCount > 0 && !_submitting
                              ? () => unawaited(_confirmBatchSelectedGroups())
                              : null,
                          behavior: HitTestBehavior.opaque,
                          child: SuginaNightSurface(
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.primaryBtn),
                            ),
                            doubleGoldBorder: true,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Center(
                              child: Text(
                                _submitting
                                    ? '正在处理…'
                                    : (selectedGroupCount > 0
                                        ? '批量确认已选组（$selectedGroupCount / ${_groups.length} 组）'
                                        : '批量确认已选组（请先选择保留项）'),
                                style: SuginaTypography.body.copyWith(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: const Color(0xFFFFF8E9),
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
          ],
        ),
      ),
    );
  }

  Widget _buildSafetyNotice(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return SuginaCardGroup.single(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: FideluneIcon(
              FideluneIconId.info,
              size: 18,
              color: colors.tone,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '系统不会自动代你选择保留哪张专辑。确认后仅移除未保留专辑的曲库索引，所有原始音频与 CUE 文件及内嵌标签均保持只读、绝不删除或改动。',
              style: SuginaTypography.small.copyWith(
                fontSize: 13,
                height: 1.5,
                color: colors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DuplicateGroupSection extends StatelessWidget {
  const _DuplicateGroupSection({
    required this.groupIndex,
    required this.totalGroups,
    required this.group,
    required this.previewsByAlbumId,
    required this.selectedKeepAlbumId,
    required this.submitting,
    required this.onSelectKeep,
    required this.onConfirmGroup,
  });

  final int groupIndex;
  final int totalGroups;
  final DuplicateAlbumGroup group;
  final Map<String, _AlbumTrackPreview> previewsByAlbumId;
  final String? selectedKeepAlbumId;
  final bool submitting;
  final ValueChanged<String> onSelectKeep;
  final VoidCallback onConfirmGroup;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool hasSelection = selectedKeepAlbumId != null;
    final String fileStats = group.cueFileCount > 0
        ? '${group.audioFileCount} 个音频 · ${group.cueFileCount} 个 CUE · ${formatFileSizeBytes(group.totalSizeBytes)}'
        : '${group.audioFileCount} 个音频文件 · ${formatFileSizeBytes(group.totalSizeBytes)}';

    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '第 ${groupIndex + 1} / $totalGroups 组',
                style: SuginaTypography.subhead.copyWith(
                  color: colors.text,
                ),
              ),
              const SizedBox(width: 8),
              const SuginaSprigFlourish(width: 40, height: 12),
              const Spacer(),
              Text(
                '${group.albums.length} 张候选',
                style: SuginaTypography.small.copyWith(color: colors.mut),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '原因：全部音频及 CUE 文件内容完全一致（$fileStats）',
            style: SuginaTypography.small.copyWith(
              fontSize: 12.5,
              color: colors.tone,
            ),
          ),
          const SizedBox(height: 10),
          for (final AlbumRow album in group.albums)
            _DuplicateCandidateRadioCard(
              album: album,
              preview: previewsByAlbumId[album.albumId],
              isSelected: selectedKeepAlbumId == album.albumId,
              otherSelected:
                  hasSelection && selectedKeepAlbumId != album.albumId,
              onSelect: () => onSelectKeep(album.albumId),
            ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: Opacity(
              opacity: hasSelection && !submitting
                  ? 1.0
                  : SuginaMotion.disabledOpacity,
              child: Semantics(
                button: true,
                enabled: hasSelection && !submitting,
                label: '确认本组',
                child: GestureDetector(
                  onTap: hasSelection && !submitting ? onConfirmGroup : null,
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 96,
                      minHeight: 40,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: hasSelection ? colors.ink : colors.soft,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(8),
                        ),
                        border: Border.all(
                          color: hasSelection ? colors.ink : colors.line,
                          width: 1,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 9,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            '确认本组',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: hasSelection ? colors.ivory : colors.mut,
                            ),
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

class _DuplicateCandidateRadioCard extends StatefulWidget {
  const _DuplicateCandidateRadioCard({
    required this.album,
    required this.preview,
    required this.isSelected,
    required this.otherSelected,
    required this.onSelect,
  });

  final AlbumRow album;
  final _AlbumTrackPreview? preview;
  final bool isSelected;
  final bool otherSelected;
  final VoidCallback onSelect;

  @override
  State<_DuplicateCandidateRadioCard> createState() =>
      _DuplicateCandidateRadioCardState();
}

class _DuplicateCandidateRadioCardState
    extends State<_DuplicateCandidateRadioCard> {
  bool _tracksExpanded = false;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final AlbumRow album = widget.album;
    final String title =
        album.titleDisplay.isNotEmpty ? album.titleDisplay : album.titleRaw;
    final String folderText = album.folderRelPath.isEmpty
        ? 'Documents/Music/'
        : 'Documents/Music/${album.folderRelPath}';
    final int trackCount = widget.preview?.trackCount ?? 0;
    final List<String> trackTitles =
        widget.preview?.trackTitles ?? const <String>[];
    final List<String> shownTitles = _tracksExpanded
        ? trackTitles
        : trackTitles.take(4).toList(growable: false);

    return GestureDetector(
      onTap: widget.onSelect,
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          gradient: widget.isSelected ? null : colors.cardstockGradient,
          color: widget.isSelected ? colors.tint : null,
          borderRadius: const BorderRadius.all(
            Radius.circular(SuginaRadii.group),
          ),
          border: Border.all(
            color: widget.isSelected ? colors.gold : colors.line,
            width: widget.isSelected ? 1.5 : 1,
          ),
        ),
        padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // Radio circle
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color:
                          widget.isSelected ? colors.ink : Colors.transparent,
                      border: Border.all(
                        color: widget.isSelected ? colors.ink : colors.line,
                        width: 1.5,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: widget.isSelected
                        ? Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.ivory,
                            ),
                          )
                        : null,
                  ),
                ),
                const SizedBox(width: 11),
                FideluneArtwork(
                  artworkSha256: album.coverArtworkSha256,
                  seedTitle: title,
                  size: 56,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(SuginaRadii.cover),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: SuginaTypography.cardTitle.copyWith(
                                color: colors.text,
                              ),
                            ),
                          ),
                          if (widget.isSelected) ...<Widget>[
                            const SizedBox(width: 6),
                            _StatusChip(
                              label: '保留此专辑',
                              bg: colors.ink,
                              fg: colors.ivory,
                            ),
                          ] else if (widget.otherSelected) ...<Widget>[
                            const SizedBox(width: 6),
                            _StatusChip(
                              label: '移除索引',
                              bg: colors.soft,
                              fg: colors.mut,
                            ),
                          ],
                        ],
                      ),
                      if (album.artistDisplay.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          album.artistDisplay,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.small.copyWith(
                            color: colors.tone,
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        folderText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: SuginaTypography.small.copyWith(
                          fontSize: 12,
                          color: colors.mut,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '共 $trackCount 首曲目',
                        style: SuginaTypography.small.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: colors.mut,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (shownTitles.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Divider(height: 1, thickness: 1, color: colors.line),
              const SizedBox(height: 8),
              for (int i = 0; i < shownTitles.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(
                    '${i + 1}. ${shownTitles[i]}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.small.copyWith(
                      fontSize: 12.5,
                      color: colors.mut,
                    ),
                  ),
                ),
              if (trackTitles.length > 4)
                Align(
                  alignment: Alignment.centerLeft,
                  child: GestureDetector(
                    onTap: () => setState(
                      () => _tracksExpanded = !_tracksExpanded,
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        _tracksExpanded
                            ? '收起曲目列表'
                            : '展开其余 ${trackTitles.length - 4} 首曲目',
                        style: SuginaTypography.small.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: colors.tone,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.badge),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          style: SuginaTypography.small.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: fg,
            height: 1.15,
          ),
        ),
      ),
    );
  }
}

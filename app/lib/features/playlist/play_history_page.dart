import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/fidelune_queries.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../domain/playback/playback_models.dart';
import '../../domain/playlists/playlist_service.dart';
import '../file_management/file_management_page.dart';
import '../shared/context_menus.dart';
import '../shared/track_row.dart';

/// Play History page (`资料库 → 歌单 → 播放历史`, `SuginaPageScene.detail`):
/// - Reverse chronological order (`played_at_ms DESC`), up to 500 entries,
///   preserving duplicate tracks keyed by `historyId`
/// - Tapping an entry plays from the full history snapshot with
///   `ContextSourceKind.history`
/// - Single-entry `…` menu supports `删除该条记录` + standard track actions
/// - Multi-select (`选择`) supports batch `删除所选 (N)`
/// - `清空` requires explicit double confirmation noting `has_ever_played` /
///   `尚未聆听` is preserved, calling
///   `playlistService.clearAllHistory(playbackController.clearHistoryWithBoundary)`
class PlayHistoryPage extends ConsumerStatefulWidget {
  const PlayHistoryPage({
    super.key,
    this.onOpenAlbum,
    this.onOpenFileManagement,
  });

  final FutureOr<void> Function(String albumId)? onOpenAlbum;
  final FutureOr<void> Function(TrackWithFile track)? onOpenFileManagement;

  @override
  ConsumerState<PlayHistoryPage> createState() => _PlayHistoryPageState();
}

class _PlayHistoryPageState extends ConsumerState<PlayHistoryPage> {
  StreamSubscription<List<PlayHistoryItemView>>? _historySub;
  StreamSubscription<List<PlaylistTrackItem>>? _favoritesSub;

  List<PlayHistoryItemView> _entries = const <PlayHistoryItemView>[];
  Set<String> _favoritedTrackIds = const <String>{};
  bool _loading = true;
  Object? _loadError;

  bool _isSelectMode = false;
  final Set<int> _selectedHistoryIds = <int>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void dispose() {
    _historySub?.cancel();
    _favoritesSub?.cancel();
    super.dispose();
  }

  void _subscribe() {
    _historySub?.cancel();
    _favoritesSub?.cancel();
    final PlaylistService playlistService =
        ref.read(appServicesProvider).playlistService;

    _historySub =
        playlistService.watchPlayHistory(limit: kMaxPlayHistoryRows).listen(
      (List<PlayHistoryItemView> items) {
        if (!mounted) return;
        final Set<int> validIds =
            items.map((PlayHistoryItemView e) => e.historyId).toSet();
        setState(() {
          _entries = items;
          _loading = false;
          _loadError = null;
          _selectedHistoryIds.removeWhere((int id) => !validIds.contains(id));
          if (items.isEmpty && _isSelectMode) {
            _isSelectMode = false;
          }
        });
      },
      onError: (Object error, StackTrace _) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _loadError = error;
        });
      },
    );

    _favoritesSub = playlistService
        .watchPlaylistTracks(kSystemFavoritesPlaylistId)
        .listen((List<PlaylistTrackItem> favs) {
      if (!mounted) return;
      setState(() {
        _favoritedTrackIds =
            favs.map((PlaylistTrackItem item) => item.trackId).toSet();
      });
    });
  }

  // ---------------------------------------------------------------------------
  // Formatting & Availability Classification
  // ---------------------------------------------------------------------------

  static String _formatPlayedAt(int playedAtMs) {
    if (playedAtMs <= 0) return '';
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(playedAtMs).toLocal();
    final DateTime now = DateTime.now();
    final DateTime todayStart = DateTime(now.year, now.month, now.day);
    final DateTime entryDay = DateTime(dt.year, dt.month, dt.day);
    final int dayDiff = todayStart.difference(entryDay).inDays;

    final String hh = dt.hour.toString().padLeft(2, '0');
    final String mm = dt.minute.toString().padLeft(2, '0');
    if (dayDiff == 0) {
      return '今天 $hh:$mm';
    }
    if (dayDiff == 1) {
      return '昨天 $hh:$mm';
    }
    final String month = dt.month.toString().padLeft(2, '0');
    final String day = dt.day.toString().padLeft(2, '0');
    if (dt.year == now.year) {
      return '$month-$day $hh:$mm';
    }
    return '${dt.year}-$month-$day $hh:$mm';
  }

  static String? _unavailableLabelFor(PlayHistoryItemView entry) {
    if (entry.isPlayable) return null;
    if (entry.track.status == 'removed_from_library' ||
        entry.nativeAlbumStatus == 'removed_from_library' ||
        entry.nativeAlbumStatus == 'suppressed_duplicate') {
      return PlaylistUnavailableLabels.removedFromLibrary;
    }
    if (entry.file.status == 'missing_file' ||
        entry.file.status == 'replaced_conflict' ||
        entry.nativeAlbumStatus == 'missing_folder') {
      return PlaylistUnavailableLabels.missingSourceFile;
    }
    if (entry.file.status == 'corrupt_unreadable' ||
        entry.file.codec == 'unreadable') {
      return PlaylistUnavailableLabels.unreadableFile;
    }
    return PlaylistUnavailableLabels.unavailable;
  }

  // ---------------------------------------------------------------------------
  // Actions: Play Snapshot, Single Delete, Multi-Select Batch Delete, Clear All
  // ---------------------------------------------------------------------------

  Future<void> _playHistoryFromIndex(int index) async {
    if (index < 0 || index >= _entries.length) return;
    final AppServices services = ref.read(appServicesProvider);
    final List<String> snapshotTrackIds = _entries
        .map((PlayHistoryItemView e) => e.trackId)
        .toList(growable: false);

    final bool started = await services.playbackController.playFromContext(
      sourceKind: ContextSourceKind.history,
      sourceId: kVirtualPlayHistoryPlaylistId,
      title: kVirtualPlayHistoryDisplayName,
      subtitle: '${_entries.length} 条记录',
      trackIds: snapshotTrackIds,
      startIndex: index,
    );
    if (!started && mounted) {
      showToast(ref, '无法播放该条历史记录');
    }
  }

  Future<void> _openFileManagementForTrack(TrackWithFile track) async {
    if (widget.onOpenFileManagement != null) {
      await widget.onOpenFileManagement!(track);
      return;
    }
    if (!mounted) return;
    final AppServices services = ref.read(appServicesProvider);
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => FileManagementPage(
          database: services.database,
          fileManagementService: services.fileManagementService,
          correctionService: services.correctionAndRecoveryService,
          libraryService: services.libraryService,
          trackId: track.track.trackId,
        ),
      ),
    );
  }

  Future<void> _deleteSingleEntry(PlayHistoryItemView entry) async {
    final AppServices services = ref.read(appServicesProvider);
    try {
      final int deleted = await services.playlistService.deleteHistoryEntries(
        <int>[entry.historyId],
      );
      if (!mounted) return;
      if (deleted > 0) {
        showToast(ref, '已删除该条播放记录');
      }
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '删除记录失败：$e');
    }
  }

  Future<void> _openEntryMenu(
    PlayHistoryItemView entry,
    Rect anchorRect,
  ) async {
    final bool isFav = _favoritedTrackIds.contains(entry.trackId);
    final TrackWithFile trackWithFile = TrackWithFile(
      track: entry.track,
      file: entry.file,
      nativeAlbumTitle: entry.nativeAlbumTitle,
      nativeAlbumStatus: entry.nativeAlbumStatus,
      isFavorited: isFav,
    );

    await showTrackContextMenu(
      context,
      ref,
      trackWithFile: trackWithFile,
      anchorRect: anchorRect,
      isFavoritedOverride: isFav,
      onOpenAlbum: widget.onOpenAlbum,
      onOpenFileManagement: _openFileManagementForTrack,
      extraItems: <SuginaMenuItem>[
        SuginaMenuItem(
          icon: FideluneIconId.trash,
          label: '删除该条记录',
          isDestructive: true,
          onTap: () => _deleteSingleEntry(entry),
        ),
      ],
    );
  }

  void _enterSelectMode() {
    setState(() {
      _isSelectMode = true;
      _selectedHistoryIds.clear();
    });
  }

  void _exitSelectMode() {
    setState(() {
      _isSelectMode = false;
      _selectedHistoryIds.clear();
    });
  }

  void _toggleEntrySelection(int historyId) {
    setState(() {
      if (!_selectedHistoryIds.remove(historyId)) {
        _selectedHistoryIds.add(historyId);
      }
    });
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selectedHistoryIds.length == _entries.length) {
        _selectedHistoryIds.clear();
      } else {
        _selectedHistoryIds
          ..clear()
          ..addAll(_entries.map((PlayHistoryItemView e) => e.historyId));
      }
    });
  }

  Future<void> _deleteSelectedEntries() async {
    if (_selectedHistoryIds.isEmpty || _busy) return;
    final List<int> ids = _selectedHistoryIds.toList(growable: false);
    setState(() => _busy = true);
    final AppServices services = ref.read(appServicesProvider);
    try {
      final int deleted =
          await services.playlistService.deleteHistoryEntries(ids);
      if (!mounted) return;
      setState(() {
        _selectedHistoryIds.clear();
        _isSelectMode = false;
      });
      if (deleted > 0) {
        showToast(ref, '已删除 $deleted 条播放记录');
      }
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '批量删除失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _handleClearAllHistory() async {
    if (_entries.isEmpty || _busy) return;

    final bool? step1 = await showSuginaConfirmDialog(
      context,
      title: '清空全部播放历史？',
      message: '将清空全部 ${_entries.length} 条播放历史记录。'
          '此操作不会打断当前播放范围，且会保留曲目的「听过」标记（发现页「尚未聆听」保持不变）。',
      confirmLabel: '继续清空',
      isDestructive: true,
    );
    if (step1 != true || !mounted) return;

    final bool? step2 = await showSuginaConfirmDialog(
      context,
      title: '二次确认：清空播放历史',
      message: '清空后记录无法恢复，但历史已听过的曲目标记（has_ever_played）与发现页「尚未聆听」仍会完整保留。确认清空吗？',
      confirmLabel: '确认清空',
      isDestructive: true,
    );
    if (step2 != true || !mounted) return;

    setState(() => _busy = true);
    final AppServices services = ref.read(appServicesProvider);
    try {
      await services.playlistService.clearAllHistory(
        services.playbackController.clearHistoryWithBoundary,
      );
      if (!mounted) return;
      setState(() {
        _isSelectMode = false;
        _selectedHistoryIds.clear();
      });
      showToast(ref, '已清空播放历史');
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '清空播放历史失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;
    final double bottomSafe = math.max(12.0, safe.bottom);
    final double dockHeight =
        (playbackState.showMiniPlayer ? 109.0 : 52.0) + bottomSafe;
    final double listBottomPadding =
        dockHeight + (_isSelectMode ? 88.0 : 28.0);

    final bool allSelected = _entries.isNotEmpty &&
        _selectedHistoryIds.length == _entries.length;
    final String? activeTrackId = playbackState.currentTrack?.track.trackId;
    final bool isPlayingFromHistory =
        playbackState.contextSourceKind == ContextSourceKind.history;

    return PopScope(
      canPop: !_isSelectMode,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop && _isSelectMode) {
          _exitSelectMode();
        }
      },
      child: Scaffold(
        backgroundColor: colors.bg,
        body: SuginaPageCanvas(
          scene: SuginaPageScene.detail,
          showRootHeaderArt: false,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // Header
                  Padding(
                    padding: EdgeInsets.fromLTRB(8, safe.top + 6, 8, 8),
                    child: Row(
                      children: <Widget>[
                        if (_isSelectMode)
                          Semantics(
                            button: true,
                            label: '取消选择',
                            child: GestureDetector(
                              onTap: _exitSelectMode,
                              behavior: HitTestBehavior.opaque,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 44,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  child: Center(
                                    child: Text(
                                      '取消',
                                      style: SuginaTypography.body.copyWith(
                                        fontSize: 15,
                                        color: colors.ink,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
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
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                _isSelectMode
                                    ? '已选 ${_selectedHistoryIds.length} 条'
                                    : kVirtualPlayHistoryDisplayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: SuginaTypography.subhead.copyWith(
                                  color: colors.text,
                                ),
                              ),
                              if (!_isSelectMode && _entries.isNotEmpty)
                                Text(
                                  '最近 ${_entries.length} 条（上限 $kMaxPlayHistoryRows 条）',
                                  style: SuginaTypography.small.copyWith(
                                    fontSize: 11.5,
                                    color: colors.mut,
                                    fontFeatures: const <FontFeature>[
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (_isSelectMode)
                          Semantics(
                            button: true,
                            label: allSelected ? '取消全选' : '全选',
                            child: GestureDetector(
                              onTap: _toggleSelectAll,
                              behavior: HitTestBehavior.opaque,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 44,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  child: Center(
                                    child: Text(
                                      allSelected ? '全不选' : '全选',
                                      style: SuginaTypography.body.copyWith(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                        color: colors.tone,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          )
                        else if (_entries.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Semantics(
                                button: true,
                                label: '选择多条记录',
                                child: GestureDetector(
                                  onTap: _enterSelectMode,
                                  behavior: HitTestBehavior.opaque,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minWidth: 44,
                                      minHeight: 44,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                      ),
                                      child: Center(
                                        child: Text(
                                          '选择',
                                          style: SuginaTypography.body.copyWith(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w500,
                                            color: colors.ink,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Semantics(
                                button: true,
                                label: '清空全部播放历史',
                                child: GestureDetector(
                                  onTap: _handleClearAllHistory,
                                  behavior: HitTestBehavior.opaque,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minWidth: 44,
                                      minHeight: 44,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                      ),
                                      child: Center(
                                        child: Text(
                                          '清空',
                                          style: SuginaTypography.body.copyWith(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w500,
                                            color: colors.danger,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          )
                        else
                          const SizedBox(width: 44, height: 44),
                      ],
                    ),
                  ),
                  const SuginaRuleDivider(horizontalInset: 24),

                  // Body list
                  Expanded(
                    child: _loading
                        ? Center(
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.tone,
                            ),
                          )
                        : _loadError != null
                            ? Center(
                                child: SuginaEmptyState(
                                  icon: FideluneIconId.warning,
                                  title: '无法加载播放历史',
                                  message: '$_loadError',
                                  actionLabel: '重试',
                                  onAction: _subscribe,
                                ),
                              )
                            : _entries.isEmpty
                                ? const Center(
                                    child: SuginaEmptyState(
                                      icon: FideluneIconId.history,
                                      title: '暂无播放历史',
                                      message:
                                          '成功起播的曲目会按播放时间倒序记录于此，最多保留 500 条。',
                                    ),
                                  )
                                : ListView.builder(
                                    padding: EdgeInsets.fromLTRB(
                                      0,
                                      8,
                                      0,
                                      listBottomPadding,
                                    ),
                                    itemCount: _entries.length,
                                    itemBuilder:
                                        (BuildContext context, int index) {
                                      final PlayHistoryItemView entry =
                                          _entries[index];
                                      final bool isSelected =
                                          _selectedHistoryIds
                                              .contains(entry.historyId);
                                      final bool isCurrent =
                                          isPlayingFromHistory
                                              ? (playbackState.currentPosition ==
                                                      index &&
                                                  activeTrackId ==
                                                      entry.trackId)
                                              : activeTrackId == entry.trackId;
                                      final String formattedTime =
                                          _formatPlayedAt(entry.playedAtMs);
                                      final String artistLine =
                                          entry.track.artistRaw
                                                  .trim()
                                                  .isNotEmpty
                                              ? '${entry.track.artistRaw} · $formattedTime'
                                              : '未知艺术家 · $formattedTime';

                                      return SuginaRichTrackRow(
                                        key: ValueKey<int>(entry.historyId),
                                        title: entry.track.titleRaw,
                                        artist: artistLine,
                                        artworkSha256:
                                            entry.track.artworkSha256 ??
                                                entry.file.artworkSha256,
                                        sourceRelPath: entry.file.sourceUri,
                                        statusLabel:
                                            _unavailableLabelFor(entry),
                                        isFavorited: _favoritedTrackIds
                                            .contains(entry.trackId),
                                        isCurrent: isCurrent,
                                        isPlaying: playbackState.isPlaying,
                                        isUnavailable: !entry.isPlayable,
                                        isEditMode: _isSelectMode,
                                        isSelected: isSelected,
                                        onTap: () =>
                                            _playHistoryFromIndex(index),
                                        onToggleSelect: () =>
                                            _toggleEntrySelection(
                                          entry.historyId,
                                        ),
                                        onOpenMenu: (Rect anchor) =>
                                            _openEntryMenu(entry, anchor),
                                      );
                                    },
                                  ),
                  ),
                ],
              ),

              // Floating multi-select batch delete bar above dock
              if (_isSelectMode)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: dockHeight + 12,
                  child: _BatchDeleteHistoryBar(
                    selectedCount: _selectedHistoryIds.length,
                    busy: _busy,
                    onDelete: _deleteSelectedEntries,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BatchDeleteHistoryBar extends StatelessWidget {
  const _BatchDeleteHistoryBar({
    required this.selectedCount,
    required this.busy,
    required this.onDelete,
  });

  final int selectedCount;
  final bool busy;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool enabled = selectedCount > 0 && !busy;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.menu),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: colors.shadow,
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.menu),
        ),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.glass,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.menu),
              ),
              border: Border.all(color: colors.thread, width: 1),
            ),
            child: Opacity(
              opacity: enabled ? 1.0 : SuginaMotion.disabledOpacity,
              child: Semantics(
                button: true,
                enabled: enabled,
                label: '删除所选 $selectedCount 条记录',
                child: GestureDetector(
                  key: const Key('history_batch_delete_button'),
                  onTap: enabled ? onDelete : null,
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        FideluneIcon(
                          FideluneIconId.trash,
                          size: 18,
                          color: colors.danger,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '删除所选 ($selectedCount)',
                          style: SuginaTypography.body.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: colors.danger,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

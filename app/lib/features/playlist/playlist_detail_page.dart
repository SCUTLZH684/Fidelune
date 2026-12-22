import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:collection/collection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../domain/playback/playback_models.dart';
import '../../domain/playlists/playlist_service.dart';
import '../file_management/file_management_page.dart';
import '../shared/artwork_widget.dart';
import '../shared/context_menus.dart';
import '../shared/track_row.dart';

enum _EditGestureMode {
  none,
  pendingRow,
  scrollPan,
  swipeSelect,
  bundleDrag,
}

/// Playlist Detail page supporting BOTH `sys_favorites` (`收藏`) and custom
/// playlists (`SuginaPageScene.detail`):
/// - Blurred hero wash + 221px `PlaylistQuadArtwork` driven strictly by saved
///   custom order (`P12 A`, never temporary sorts)
/// - Title flanked by `✧` in `--gold`, `X 首 · Y 分 Z 秒`, centered `--night`
///   Play button, anchored Sort menu, and top-right `编辑` / `完成`
/// - Normal mode playback in current displayed sort order, gray unavailable
///   rows (`0.54` opacity with explicit status label), and conditional floating
///   **Locate Current Track** button when active track is offscreen
/// - Full Edit Mode (`UX_INTERACTION_SPEC.md` §歌单批量调序): auto-switches to
///   custom order, tap multi-select, continuous vertical swipe-to-select
///   (outside right 44px scroll gutter, additive only), long-press `#bundle`
///   grouped drag-reorder with 3px `--tone` insertion line + 5-second Undo
///   toast, and batch removal.
class PlaylistDetailPage extends ConsumerStatefulWidget {
  const PlaylistDetailPage({
    required this.playlistId,
    super.key,
    this.onOpenAlbum,
    this.onOpenFileManagement,
  });

  final String playlistId;
  final FutureOr<void> Function(String albumId)? onOpenAlbum;
  final FutureOr<void> Function(TrackWithFile track)? onOpenFileManagement;

  @override
  ConsumerState<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends ConsumerState<PlaylistDetailPage> {
  static const double _kScrollGutterWidth = 44.0;
  static const double _kMoveThresholdPx = 7.0;
  static const Duration _kBundleLongPressDelay = Duration(milliseconds: 390);
  static const double _kEstimatedHeroHeight = 408.0;
  static const double _kEstimatedRowHeight = 63.0;

  final ScrollController _scrollController = ScrollController();
  final GlobalKey _viewportKey = GlobalKey();
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};

  StreamSubscription<List<PlaylistTrackItem>>? _tracksSub;
  List<PlaylistTrackItem> _tracks = const <PlaylistTrackItem>[];
  bool _loadingTracks = true;
  Object? _tracksError;

  PlaylistSortOption _sortOption = PlaylistSortOption.customOrder;
  bool _isEditMode = false;
  final Set<String> _selectedTrackIds = <String>{};

  // Conditional Locate Current Track button state
  bool _showLocateButton = false;
  String? _locatedHighlightTrackId;
  Timer? _locatedHighlightTimer;

  // Edit-mode raw pointer gesture state
  _EditGestureMode _gestureMode = _EditGestureMode.none;
  int? _activePointerId;
  Offset _pointerDownGlobal = Offset.zero;
  Offset _lastPointerGlobal = Offset.zero;
  double _scrollStartOffset = 0.0;
  int _downRowIndex = -1;
  int _lastSwipeRowIndex = -1;
  Timer? _longPressTimer;
  Timer? _edgeScrollTimer;

  // Grouped bundle drag state
  List<PlaylistTrackItem> _dragChosen = const <PlaylistTrackItem>[];
  List<PlaylistTrackItem> _dragKeep = const <PlaylistTrackItem>[];
  int _dragTargetIndex = 0;

  bool get _isFavorites => widget.playlistId == kSystemFavoritesPlaylistId;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_scheduleLocateCheck);
    _subscribeToTracks();
  }

  @override
  void didUpdateWidget(PlaylistDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playlistId != widget.playlistId) {
      _cancelEditGesture();
      _isEditMode = false;
      _selectedTrackIds.clear();
      _sortOption = PlaylistSortOption.customOrder;
      _subscribeToTracks();
    }
  }

  @override
  void dispose() {
    _cancelEditGesture();
    _locatedHighlightTimer?.cancel();
    _tracksSub?.cancel();
    _scrollController
      ..removeListener(_scheduleLocateCheck)
      ..dispose();
    super.dispose();
  }

  void _subscribeToTracks() {
    _tracksSub?.cancel();
    final PlaylistService service = ref.read(appServicesProvider).playlistService;
    _tracksSub = service
        .watchPlaylistTracks(widget.playlistId, sort: _sortOption)
        .listen(
      (List<PlaylistTrackItem> items) {
        if (!mounted) return;
        final Set<String> validIds = items.map((PlaylistTrackItem e) => e.trackId).toSet();
        _rowKeys.removeWhere((String k, _) => !validIds.contains(k));
        setState(() {
          _tracks = items;
          _loadingTracks = false;
          _tracksError = null;
          _selectedTrackIds.removeWhere((String id) => !validIds.contains(id));
          if (items.isEmpty && _isEditMode) {
            _cancelEditGesture();
            _isEditMode = false;
          }
        });
        _scheduleLocateCheck();
      },
      onError: (Object error, StackTrace _) {
        if (!mounted) return;
        setState(() {
          _loadingTracks = false;
          _tracksError = error;
        });
      },
    );
  }

  GlobalKey _keyForTrack(String trackId) {
    return _rowKeys.putIfAbsent(trackId, GlobalKey.new);
  }

  // ---------------------------------------------------------------------------
  // Formatting & Sort Labels
  // ---------------------------------------------------------------------------

  static String _formatPlaylistSummaryMeta(int count, int totalDurationMs) {
    final int totalSeconds = math.max(0, (totalDurationMs / 1000).round());
    final int minutes = totalSeconds ~/ 60;
    final int seconds = totalSeconds % 60;
    return '$count 首 · $minutes 分 $seconds 秒';
  }

  static String _sortLabel(PlaylistSortOption option) {
    switch (option) {
      case PlaylistSortOption.customOrder:
        return '自定义顺序';
      case PlaylistSortOption.trackTitle:
        return '曲名';
      case PlaylistSortOption.artist:
        return '作者';
      case PlaylistSortOption.albumTitle:
        return '专辑';
      case PlaylistSortOption.addedAt:
        return '添加时间';
    }
  }

  // ---------------------------------------------------------------------------
  // Normal Mode Actions: Play, Sort, Context Menu, Locate Current Track
  // ---------------------------------------------------------------------------

  Future<void> _playAtIndex(
    int startIndex, {
    required String playlistName,
  }) async {
    if (_tracks.isEmpty || startIndex < 0 || startIndex >= _tracks.length) {
      return;
    }
    final AppServices services = ref.read(appServicesProvider);
    final List<String> trackIds =
        _tracks.map((PlaylistTrackItem item) => item.trackId).toList(
              growable: false,
            );
    final bool started = await services.playbackController.playFromContext(
      sourceKind:
          _isFavorites ? ContextSourceKind.favorites : ContextSourceKind.playlist,
      sourceId: widget.playlistId,
      title: playlistName,
      subtitle: _isFavorites ? kSystemFavoritesDisplayName : '歌单',
      trackIds: trackIds,
      startIndex: startIndex,
    );
    if (!started && mounted) {
      showToast(ref, '当前歌单没有可播放的曲目');
    }
  }

  Future<void> _playFromTop({required String playlistName}) async {
    final int firstPlayable =
        _tracks.indexWhere((PlaylistTrackItem item) => item.isPlayable);
    if (firstPlayable < 0) {
      showToast(ref, '当前歌单没有可播放的曲目');
      return;
    }
    await _playAtIndex(firstPlayable, playlistName: playlistName);
  }

  Future<void> _openSortMenu(Rect anchorRect) async {
    await showSuginaAnchorMenu(
      context,
      anchorRect: anchorRect,
      items: PlaylistSortOption.values.map((PlaylistSortOption opt) {
        final bool isSelected = opt == _sortOption;
        return SuginaMenuItem(
          icon: isSelected ? FideluneIconId.check : FideluneIconId.filter,
          label: _sortLabel(opt),
          onTap: () {
            if (_sortOption == opt || !mounted) return;
            setState(() {
              _sortOption = opt;
            });
            _subscribeToTracks();
          },
        );
      }).toList(growable: false),
    );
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

  Future<void> _removeSingleItemFromPlaylist(PlaylistTrackItem item) async {
    final AppServices services = ref.read(appServicesProvider);
    try {
      final bool removed = await services.playlistService.removeTrackFromPlaylist(
        widget.playlistId,
        item.trackId,
      );
      if (!mounted) return;
      if (removed) {
        showToast(ref, _isFavorites ? '已取消收藏' : '已移出本歌单');
      }
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '移除失败：$e');
    }
  }

  Future<void> _openTrackMenu(PlaylistTrackItem item, Rect anchorRect) async {
    final TrackWithFile trackWithFile = TrackWithFile(
      track: item.track,
      file: item.file,
      nativeAlbumTitle: item.nativeAlbumTitle,
      nativeAlbumStatus: item.nativeAlbumStatus,
      isFavorited: item.isFavorited,
    );

    if (item.isGrayed) {
      await showSuginaAnchorMenu(
        context,
        anchorRect: anchorRect,
        items: <SuginaMenuItem>[
          SuginaMenuItem(
            icon: FideluneIconId.trash,
            label: _isFavorites ? '取消收藏' : '移出本歌单',
            subtitle: _isFavorites
                ? '仅移出收藏列表，不清理共享索引'
                : '仅移出当前歌单，不清理共享索引',
            isDestructive: true,
            onTap: () => _removeSingleItemFromPlaylist(item),
          ),
          SuginaMenuItem(
            icon: FideluneIconId.folder,
            label: '文件管理',
            subtitle: '查看原件状态或清理缺失索引',
            onTap: () => _openFileManagementForTrack(trackWithFile),
          ),
        ],
      );
      return;
    }

    await showTrackContextMenu(
      context,
      ref,
      trackWithFile: trackWithFile,
      anchorRect: anchorRect,
      isFavoritedOverride: item.isFavorited,
      onOpenAlbum: widget.onOpenAlbum,
      onOpenFileManagement: _openFileManagementForTrack,
      extraItems: <SuginaMenuItem>[
        if (!_isFavorites)
          SuginaMenuItem(
            icon: FideluneIconId.trash,
            label: '移出本歌单',
            isDestructive: true,
            onTap: () => _removeSingleItemFromPlaylist(item),
          ),
      ],
    );
  }

  void _scheduleLocateCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _recomputeLocateButtonVisibility();
    });
  }

  void _recomputeLocateButtonVisibility() {
    if (_isEditMode || _tracks.isEmpty) {
      if (_showLocateButton) {
        setState(() => _showLocateButton = false);
      }
      return;
    }

    final PlaybackUiState playback =
        ref.read(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;
    final String? activeTrackId = playback.currentTrack?.track.trackId;
    if (activeTrackId == null) {
      if (_showLocateButton) {
        setState(() => _showLocateButton = false);
      }
      return;
    }

    final int activeIndex =
        _tracks.indexWhere((PlaylistTrackItem item) => item.trackId == activeTrackId);
    if (activeIndex < 0) {
      if (_showLocateButton) {
        setState(() => _showLocateButton = false);
      }
      return;
    }

    bool isOffscreen = true;
    final BuildContext? rowContext = _rowKeys[activeTrackId]?.currentContext;
    if (rowContext != null) {
      final RenderObject? ro = rowContext.findRenderObject();
      if (ro is RenderBox && ro.hasSize) {
        final Offset topLeft = ro.localToGlobal(Offset.zero);
        final double rowTop = topLeft.dy;
        final double rowBottom = rowTop + ro.size.height;
        final MediaQueryData mq = MediaQuery.of(context);
        final double visibleTop = mq.padding.top + 58.0;
        final double bottomSafe = math.max(12.0, mq.padding.bottom);
        final double visibleBottom = mq.size.height -
            ((playback.showMiniPlayer ? 109.0 : 52.0) + bottomSafe);
        // Consider onscreen if at least 24px of the row is within visible bounds.
        final double overlap =
            math.min(rowBottom, visibleBottom) - math.max(rowTop, visibleTop);
        isOffscreen = overlap < 24.0;
      }
    }

    if (_showLocateButton != isOffscreen) {
      setState(() => _showLocateButton = isOffscreen);
    }
  }

  Future<void> _locateCurrentTrack() async {
    final PlaybackUiState playback =
        ref.read(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;
    final String? activeTrackId = playback.currentTrack?.track.trackId;
    if (activeTrackId == null) return;
    final int activeIndex =
        _tracks.indexWhere((PlaylistTrackItem item) => item.trackId == activeTrackId);
    if (activeIndex < 0) return;

    final Duration animDuration =
        SuginaMotion.durationOf(context, SuginaMotion.standard);
    final BuildContext? existingCtx = _rowKeys[activeTrackId]?.currentContext;
    if (existingCtx != null) {
      await Scrollable.ensureVisible(
        existingCtx,
        alignment: 0.38,
        duration: animDuration,
        curve: SuginaMotion.curve,
      );
    } else if (_scrollController.hasClients) {
      final double viewportH = MediaQuery.sizeOf(context).height;
      final double targetOffset =
          (_kEstimatedHeroHeight + activeIndex * _kEstimatedRowHeight - viewportH * 0.35)
              .clamp(0.0, _scrollController.position.maxScrollExtent);
      if (animDuration == Duration.zero) {
        _scrollController.jumpTo(targetOffset);
      } else {
        await _scrollController.animateTo(
          targetOffset,
          duration: animDuration,
          curve: SuginaMotion.curve,
        );
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final BuildContext? builtCtx = _rowKeys[activeTrackId]?.currentContext;
        if (builtCtx != null) {
          unawaited(
            Scrollable.ensureVisible(
              builtCtx,
              alignment: 0.38,
              duration: SuginaMotion.durationOf(context, SuginaMotion.standard),
              curve: SuginaMotion.curve,
            ),
          );
        }
      });
    }

    if (!mounted) return;
    _locatedHighlightTimer?.cancel();
    setState(() => _locatedHighlightTrackId = activeTrackId);
    _locatedHighlightTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) {
        setState(() => _locatedHighlightTrackId = null);
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Edit Mode Lifecycle & Batch Removal
  // ---------------------------------------------------------------------------

  void _enterEditMode() {
    final bool needsSortSwitch = _sortOption != PlaylistSortOption.customOrder;
    setState(() {
      _isEditMode = true;
      _selectedTrackIds.clear();
      _showLocateButton = false;
      if (needsSortSwitch) {
        _sortOption = PlaylistSortOption.customOrder;
      }
    });
    if (needsSortSwitch) {
      _subscribeToTracks();
      showToast(ref, '已切换为自定义顺序以编辑排序');
    }
  }

  void _exitEditMode() {
    _cancelEditGesture();
    setState(() {
      _isEditMode = false;
      _selectedTrackIds.clear();
    });
    _scheduleLocateCheck();
  }

  void _toggleTrackSelection(String trackId) {
    setState(() {
      if (!_selectedTrackIds.remove(trackId)) {
        _selectedTrackIds.add(trackId);
      }
    });
  }

  void _addIndexRangeToSelection(int fromIndex, int toIndex) {
    if (_tracks.isEmpty) return;
    final int lo = math.min(fromIndex, toIndex).clamp(0, _tracks.length - 1);
    final int hi = math.max(fromIndex, toIndex).clamp(0, _tracks.length - 1);
    bool changed = false;
    for (int i = lo; i <= hi; i++) {
      if (_selectedTrackIds.add(_tracks[i].trackId)) {
        changed = true;
      }
    }
    if (changed) {
      setState(() {});
    }
  }

  Future<void> _handleBatchRemoveSelected() async {
    if (_selectedTrackIds.isEmpty) return;
    final List<String> toRemove = _tracks
        .where((PlaylistTrackItem item) => _selectedTrackIds.contains(item.trackId))
        .map((PlaylistTrackItem item) => item.trackId)
        .toList(growable: false);
    if (toRemove.isEmpty) return;

    final int count = toRemove.length;
    final bool? confirmed = await showSuginaConfirmDialog(
      context,
      title: _isFavorites ? '取消收藏所选 $count 首曲目？' : '移出所选 $count 首曲目？',
      message: _isFavorites
          ? '所选曲目将从「收藏」中移出，不会影响曲库索引或原始音频文件。'
          : '仅从当前歌单移出所选曲目，不会影响曲库索引、收藏或原始音频文件。',
      confirmLabel: _isFavorites ? '取消收藏' : '移出歌单',
      isDestructive: true,
    );
    if (confirmed != true || !mounted) return;

    final AppServices services = ref.read(appServicesProvider);
    int removedCount = 0;
    try {
      for (final String trackId in toRemove) {
        final bool ok = await services.playlistService.removeTrackFromPlaylist(
          widget.playlistId,
          trackId,
        );
        if (ok) removedCount++;
      }
      if (!mounted) return;
      setState(() {
        _selectedTrackIds.removeAll(toRemove);
      });
      if (removedCount > 0) {
        showToast(
          ref,
          _isFavorites ? '已取消收藏 $removedCount 首' : '已移出 $removedCount 首',
        );
      }
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '批量移出失败：$e');
    }
  }

  // ---------------------------------------------------------------------------
  // Edit Mode Gestures: Tap, Swipe-to-Select, Right-Gutter Scroll, Bundle Drag
  // ---------------------------------------------------------------------------

  void _cancelEditGesture() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _edgeScrollTimer?.cancel();
    _edgeScrollTimer = null;
    _activePointerId = null;
    _gestureMode = _EditGestureMode.none;
    _downRowIndex = -1;
    _lastSwipeRowIndex = -1;
    _dragChosen = const <PlaylistTrackItem>[];
    _dragKeep = const <PlaylistTrackItem>[];
    _dragTargetIndex = 0;
  }

  int _findRowIndexAtGlobalY(
    double globalY,
    List<PlaylistTrackItem> list, {
    bool clampToEdges = false,
  }) {
    if (list.isEmpty) return -1;
    int firstMounted = -1;
    double firstTop = double.infinity;
    int lastMounted = -1;
    double lastBottom = double.negativeInfinity;

    for (int i = 0; i < list.length; i++) {
      final BuildContext? ctx = _rowKeys[list[i].trackId]?.currentContext;
      if (ctx == null) continue;
      final RenderObject? ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize) continue;
      final double top = ro.localToGlobal(Offset.zero).dy;
      final double bottom = top + ro.size.height;
      if (firstMounted < 0) {
        firstMounted = i;
        firstTop = top;
      }
      lastMounted = i;
      lastBottom = bottom;
      if (globalY >= top && globalY <= bottom) {
        return i;
      }
    }

    if (!clampToEdges || firstMounted < 0) {
      return -1;
    }
    if (globalY < firstTop) return firstMounted;
    if (globalY > lastBottom) return lastMounted;
    return -1;
  }

  int _computeDragTargetIndex(double globalY) {
    if (_dragKeep.isEmpty) return 0;

    int firstMounted = -1;
    double firstTop = double.infinity;
    int lastMounted = -1;

    for (int i = 0; i < _dragKeep.length; i++) {
      final BuildContext? ctx = _rowKeys[_dragKeep[i].trackId]?.currentContext;
      if (ctx == null) continue;
      final RenderObject? ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize) continue;
      final double top = ro.localToGlobal(Offset.zero).dy;
      final double mid = top + ro.size.height * 0.5;
      if (firstMounted < 0) {
        firstMounted = i;
        firstTop = top;
      }
      lastMounted = i;
      if (globalY < mid) {
        return i;
      }
    }

    if (firstMounted < 0) return 0;
    if (globalY < firstTop) return firstMounted;
    return math.min(_dragKeep.length, lastMounted + 1);
  }

  void _startEdgeScrollTimer() {
    _edgeScrollTimer?.cancel();
    _edgeScrollTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!mounted ||
          (_gestureMode != _EditGestureMode.swipeSelect &&
              _gestureMode != _EditGestureMode.bundleDrag)) {
        _edgeScrollTimer?.cancel();
        _edgeScrollTimer = null;
        return;
      }
      if (!_scrollController.hasClients) return;

      final RenderObject? ro = _viewportKey.currentContext?.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize) return;
      final Rect bounds = ro.localToGlobal(Offset.zero) & ro.size;
      final double topThreshold = bounds.top + 48.0;
      final double bottomThreshold = bounds.bottom - 72.0;
      final double py = _lastPointerGlobal.dy;

      double delta = 0.0;
      if (py < topThreshold) {
        delta = ((py - topThreshold) * 0.28).clamp(-14.0, 0.0);
      } else if (py > bottomThreshold) {
        delta = ((py - bottomThreshold) * 0.28).clamp(0.0, 14.0);
      }

      if (delta != 0.0) {
        final ScrollPosition pos = _scrollController.position;
        final double next = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
        if (next != pos.pixels) {
          _scrollController.jumpTo(next);
          if (_gestureMode == _EditGestureMode.swipeSelect) {
            final int hit = _findRowIndexAtGlobalY(
              _lastPointerGlobal.dy,
              _tracks,
              clampToEdges: true,
            );
            if (hit >= 0) {
              _addIndexRangeToSelection(_lastSwipeRowIndex, hit);
              _lastSwipeRowIndex = hit;
            }
          } else if (_gestureMode == _EditGestureMode.bundleDrag) {
            final int nextTarget = _computeDragTargetIndex(_lastPointerGlobal.dy);
            if (nextTarget != _dragTargetIndex) {
              setState(() => _dragTargetIndex = nextTarget);
            }
          }
        }
      }
    });
  }

  void _startBundleDrag() {
    if (!mounted ||
        !_isEditMode ||
        _gestureMode != _EditGestureMode.pendingRow ||
        _downRowIndex < 0 ||
        _downRowIndex >= _tracks.length) {
      return;
    }

    final PlaylistTrackItem downItem = _tracks[_downRowIndex];
    if (!_selectedTrackIds.contains(downItem.trackId)) {
      return;
    }

    final List<PlaylistTrackItem> chosen = <PlaylistTrackItem>[];
    final List<PlaylistTrackItem> keep = <PlaylistTrackItem>[];
    for (final PlaylistTrackItem item in _tracks) {
      if (_selectedTrackIds.contains(item.trackId)) {
        chosen.add(item);
      } else {
        keep.add(item);
      }
    }
    if (chosen.isEmpty) return;

    unawaited(HapticFeedback.mediumImpact());
    setState(() {
      _gestureMode = _EditGestureMode.bundleDrag;
      _dragChosen = chosen;
      _dragKeep = keep;
      _dragTargetIndex = _computeDragTargetIndex(_lastPointerGlobal.dy);
    });
    _startEdgeScrollTimer();
  }

  Future<void> _commitBundleDrop() async {
    final List<PlaylistTrackItem> chosen = List<PlaylistTrackItem>.from(_dragChosen);
    final int targetIndex = _dragTargetIndex;

    _cancelEditGesture();
    if (!mounted) return;
    setState(() {
      _selectedTrackIds.clear();
    });

    if (chosen.isEmpty) return;

    final AppServices services = ref.read(appServicesProvider);
    try {
      final ReorderUndoToken token =
          await services.playlistService.reorderPlaylistBatch(
        playlistId: widget.playlistId,
        selectedTrackIds:
            chosen.map((PlaylistTrackItem e) => e.trackId).toList(growable: false),
        targetIndex: targetIndex,
      );
      if (!mounted) return;

      final bool changed = !const ListEquality<String>()
          .equals(token.previousOrder, token.expectedNewOrder);
      if (changed) {
        showToast(
          ref,
          '已调整顺序',
          actionLabel: '撤销',
          duration: SuginaMotion.undoToastDuration,
          onAction: () {
            dismissToast(ref);
            unawaited(_handleUndoReorder(token));
          },
        );
      }
    } on TargetDriftException catch (e) {
      if (!mounted) return;
      showToast(ref, '曲目列表已变动：${e.message}');
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '调整顺序失败：$e');
    }
  }

  Future<void> _handleUndoReorder(ReorderUndoToken token) async {
    final AppServices services = ref.read(appServicesProvider);
    try {
      final UndoReorderResult res =
          await services.playlistService.undoReorder(token);
      if (!mounted) return;
      switch (res.status) {
        case UndoReorderStatus.undone:
          showToast(ref, '已撤销顺序调整');
        case UndoReorderStatus.expired:
          showToast(ref, '撤销窗口已过');
        case UndoReorderStatus.conflict:
          showToast(ref, '歌单已发生变化，未能撤销');
        case UndoReorderStatus.playlistNotFound:
          showToast(ref, '歌单已不存在');
      }
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '撤销失败：$e');
    }
  }

  void _handleEditPointerDown(PointerDownEvent event) {
    if (!_isEditMode || _activePointerId != null) return;
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryMouseButton) == 0) {
      return;
    }

    _activePointerId = event.pointer;
    _pointerDownGlobal = event.position;
    _lastPointerGlobal = event.position;
    _scrollStartOffset =
        _scrollController.hasClients ? _scrollController.position.pixels : 0.0;

    final RenderObject? ro = _viewportKey.currentContext?.findRenderObject();
    final double viewportRight = (ro is RenderBox && ro.hasSize)
        ? ro.localToGlobal(Offset.zero).dx + ro.size.width
        : MediaQuery.sizeOf(context).width;

    final bool inRightScrollGutter =
        event.position.dx > viewportRight - _kScrollGutterWidth;
    final int rowIndex = _findRowIndexAtGlobalY(event.position.dy, _tracks);

    if (rowIndex < 0 || inRightScrollGutter) {
      _gestureMode = _EditGestureMode.scrollPan;
      return;
    }

    _gestureMode = _EditGestureMode.pendingRow;
    _downRowIndex = rowIndex;
    _lastSwipeRowIndex = rowIndex;

    final PlaylistTrackItem downItem = _tracks[rowIndex];
    if (_selectedTrackIds.contains(downItem.trackId)) {
      _longPressTimer?.cancel();
      _longPressTimer = Timer(_kBundleLongPressDelay, _startBundleDrag);
    }
  }

  void _handleEditPointerMove(PointerMoveEvent event) {
    if (!_isEditMode || _activePointerId != event.pointer) return;
    _lastPointerGlobal = event.position;

    final Offset delta = event.position - _pointerDownGlobal;

    switch (_gestureMode) {
      case _EditGestureMode.none:
        return;

      case _EditGestureMode.scrollPan:
        if (_scrollController.hasClients) {
          final ScrollPosition pos = _scrollController.position;
          final double next =
              (_scrollStartOffset - delta.dy).clamp(0.0, pos.maxScrollExtent);
          _scrollController.jumpTo(next);
        }
        return;

      case _EditGestureMode.pendingRow:
        if (delta.distance < _kMoveThresholdPx) {
          return;
        }
        _longPressTimer?.cancel();
        _longPressTimer = null;
        _gestureMode = _EditGestureMode.swipeSelect;
        _addIndexRangeToSelection(_downRowIndex, _downRowIndex);
        final int hit = _findRowIndexAtGlobalY(
          event.position.dy,
          _tracks,
          clampToEdges: true,
        );
        if (hit >= 0) {
          _addIndexRangeToSelection(_lastSwipeRowIndex, hit);
          _lastSwipeRowIndex = hit;
        }
        _startEdgeScrollTimer();
        return;

      case _EditGestureMode.swipeSelect:
        final int hit = _findRowIndexAtGlobalY(
          event.position.dy,
          _tracks,
          clampToEdges: true,
        );
        if (hit >= 0) {
          _addIndexRangeToSelection(_lastSwipeRowIndex, hit);
          _lastSwipeRowIndex = hit;
        }
        return;

      case _EditGestureMode.bundleDrag:
        final int nextTarget = _computeDragTargetIndex(event.position.dy);
        setState(() {
          _dragTargetIndex = nextTarget;
        });
        return;
    }
  }

  void _handleEditPointerUp(PointerUpEvent event) {
    if (!_isEditMode || _activePointerId != event.pointer) return;

    final _EditGestureMode mode = _gestureMode;
    final int tappedRow = _downRowIndex;

    if (mode == _EditGestureMode.bundleDrag) {
      unawaited(_commitBundleDrop());
      return;
    }

    _cancelEditGesture();
    if (mode == _EditGestureMode.pendingRow &&
        tappedRow >= 0 &&
        tappedRow < _tracks.length) {
      _toggleTrackSelection(_tracks[tappedRow].trackId);
    }
  }

  void _handleEditPointerCancel(PointerCancelEvent event) {
    if (_activePointerId != event.pointer) return;
    final bool wasDragging = _gestureMode == _EditGestureMode.bundleDrag;
    _cancelEditGesture();
    if (wasDragging && mounted) {
      setState(() {});
    }
  }

  void _handleEditPointerSignal(PointerSignalEvent event) {
    if (!_isEditMode || event is! PointerScrollEvent) return;
    if (!_scrollController.hasClients) return;
    final ScrollPosition pos = _scrollController.position;
    final double next =
        (pos.pixels + event.scrollDelta.dy).clamp(0.0, pos.maxScrollExtent);
    _scrollController.jumpTo(next);
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final Size screen = MediaQuery.sizeOf(context);
    final AsyncValue<List<PlaylistSummary>> playlistsAsync =
        ref.watch(playlistsProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;

    ref.listen<AsyncValue<PlaybackUiState>>(
      playbackUiStateProvider,
      (_, _) => _scheduleLocateCheck(),
    );

    final PlaylistSummary? summary =
        playlistsAsync.asData?.value.firstWhereOrNull(
      (PlaylistSummary p) => p.playlistId == widget.playlistId,
    );

    final String playlistName = summary?.name ??
        (_isFavorites ? kSystemFavoritesDisplayName : '歌单');
    final PlaylistCoverSpec coverSpec =
        summary?.coverSpec ?? const PlaylistCoverSpec.empty();
    final int trackCount = summary?.itemCount ?? _tracks.length;
    final int totalDurationMs = summary?.totalDurationMs ??
        _tracks.fold<int>(
          0,
          (int sum, PlaylistTrackItem e) => sum + e.track.durationMs,
        );
    final bool hasPlayable =
        _tracks.any((PlaylistTrackItem item) => item.isPlayable);

    final double bottomSafe = math.max(12.0, safe.bottom);
    final double dockHeight =
        (playbackState.showMiniPlayer ? 109.0 : 52.0) + bottomSafe;
    final double bottomClearance = dockHeight + (_isEditMode ? 84.0 : 66.0);

    final bool isDraggingBundle =
        _isEditMode && _gestureMode == _EditGestureMode.bundleDrag;
    final String? activeTrackId = playbackState.currentTrack?.track.trackId;

    return PopScope(
      canPop: !_isEditMode,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop && _isEditMode) {
          _exitEditMode();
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
              // Blurred hero wash behind top hero section
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: safe.top + 360,
                child: IgnorePointer(
                  child: _HeroBlurredWash(
                    coverSpec: coverSpec,
                    isFavorites: _isFavorites,
                  ),
                ),
              ),

              // Main scroll column with Edit Mode raw pointer listener
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _buildHeaderBar(
                    colors: colors,
                    safeTop: safe.top,
                    playlistName: playlistName,
                  ),
                  Expanded(
                    key: _viewportKey,
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: _isEditMode ? _handleEditPointerDown : null,
                      onPointerMove: _isEditMode ? _handleEditPointerMove : null,
                      onPointerUp: _isEditMode ? _handleEditPointerUp : null,
                      onPointerCancel:
                          _isEditMode ? _handleEditPointerCancel : null,
                      onPointerSignal:
                          _isEditMode ? _handleEditPointerSignal : null,
                      child: CustomScrollView(
                        controller: _scrollController,
                        physics: _isEditMode
                            ? const NeverScrollableScrollPhysics()
                            : const AlwaysScrollableScrollPhysics(),
                        slivers: <Widget>[
                          // Hero section
                          SliverToBoxAdapter(
                            child: _buildHeroSection(
                              colors: colors,
                              playlistName: playlistName,
                              coverSpec: coverSpec,
                              trackCount: trackCount,
                              totalDurationMs: totalDurationMs,
                              hasPlayable: hasPlayable,
                            ),
                          ),

                          // Edit mode status & action strip
                          if (_isEditMode)
                            SliverToBoxAdapter(
                              child: _buildEditToolbar(colors),
                            ),

                          // Tracks list / Loading / Error / Empty
                          if (_loadingTracks)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colors.tone,
                                ),
                              ),
                            )
                          else if (_tracksError != null)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: SuginaEmptyState(
                                icon: FideluneIconId.warning,
                                title: '无法加载曲目',
                                message: '$_tracksError',
                                actionLabel: '重试',
                                onAction: _subscribeToTracks,
                              ),
                            )
                          else if (_tracks.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: SuginaEmptyState(
                                icon: _isFavorites
                                    ? FideluneIconId.star
                                    : FideluneIconId.playlist,
                                title: _isFavorites ? '暂无收藏曲目' : '歌单还没有曲目',
                                message: _isFavorites
                                    ? '在专辑或播放器中轻点星标，将喜爱的单曲收入此处。'
                                    : '可在专辑或曲目菜单中选择「加入歌单」添加曲目。',
                              ),
                            )
                          else if (isDraggingBundle)
                            _buildDraggingKeepSliver(
                              colors: colors,
                              activeTrackId: activeTrackId,
                              isPlaying: playbackState.isPlaying,
                            )
                          else
                            SliverList.builder(
                              itemCount: _tracks.length,
                              itemBuilder: (BuildContext context, int index) {
                                final PlaylistTrackItem item = _tracks[index];
                                final bool isCurrent =
                                    activeTrackId == item.trackId;
                                final bool isSelected =
                                    _selectedTrackIds.contains(item.trackId);
                                final bool isLocated =
                                    _locatedHighlightTrackId == item.trackId;

                                return _buildTrackItemRow(
                                  colors: colors,
                                  item: item,
                                  index: index,
                                  playlistName: playlistName,
                                  isCurrent: isCurrent,
                                  isPlaying: playbackState.isPlaying,
                                  isSelected: isSelected,
                                  isLocated: isLocated,
                                );
                              },
                            ),

                          SliverPadding(
                            padding: EdgeInsets.only(bottom: bottomClearance),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),

              // Subtle right-edge scroll gutter indicator in Edit Mode
              if (_isEditMode && _tracks.isNotEmpty)
                Positioned(
                  top: safe.top + 58,
                  right: 0,
                  bottom: dockHeight,
                  width: _kScrollGutterWidth,
                  child: IgnorePointer(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Container(
                        width: 3,
                        height: 44,
                        margin: const EdgeInsets.only(right: 4),
                        decoration: BoxDecoration(
                          color: colors.thread.withValues(alpha: 0.45),
                          borderRadius:
                              const BorderRadius.all(Radius.circular(2)),
                        ),
                      ),
                    ),
                  ),
                ),

              // Floating #bundle overlay during grouped drag-reorder
              if (isDraggingBundle && _dragChosen.isNotEmpty)
                _buildFloatingBundleOverlay(
                  colors: colors,
                  screen: screen,
                  safeTop: safe.top,
                  dockHeight: dockHeight,
                ),

              // Conditional floating Locate Current Track button
              if (_showLocateButton && !_isEditMode)
                Positioned(
                  right: 16,
                  bottom: dockHeight + 16,
                  child: _LocateTrackFloatingButton(
                    onTap: _locateCurrentTrack,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderBar({
    required SuginaColors colors,
    required double safeTop,
    required String playlistName,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(8, safeTop + 6, 10, 4),
      child: Row(
        children: <Widget>[
          Semantics(
            button: true,
            label: _isEditMode ? '退出编辑' : '返回',
            child: GestureDetector(
              onTap: () {
                if (_isEditMode) {
                  _exitEditMode();
                } else {
                  Navigator.of(context).pop();
                }
              },
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: FideluneIcon(
                    FideluneIconId.back,
                    size: 22,
                    color: colors.text,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: _isEditMode
                ? Text(
                    '编辑「$playlistName」',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.subhead.copyWith(
                      fontSize: 16.5,
                      color: colors.text,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          if (_tracks.isNotEmpty || _isEditMode)
            Semantics(
              button: true,
              label: _isEditMode ? '完成编辑' : '编辑歌单',
              child: GestureDetector(
                onTap: _isEditMode ? _exitEditMode : _enterEditMode,
                behavior: HitTestBehavior.opaque,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Center(
                      child: Text(
                        _isEditMode ? '完成' : '编辑',
                        style: SuginaTypography.body.copyWith(
                          fontSize: 15.5,
                          fontWeight:
                              _isEditMode ? FontWeight.w600 : FontWeight.w500,
                          color: _isEditMode ? colors.ink : colors.text,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            const SizedBox(width: 44, height: 44),
        ],
      ),
    );
  }

  Widget _buildHeroSection({
    required SuginaColors colors,
    required String playlistName,
    required PlaylistCoverSpec coverSpec,
    required int trackCount,
    required int totalDurationMs,
    required bool hasPlayable,
  }) {
    final String metaText =
        _formatPlaylistSummaryMeta(trackCount, totalDurationMs);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
      child: Column(
        children: <Widget>[
          // 221px P12 A cover artwork (strictly along saved custom order)
          GestureDetector(
            onTap: coverSpec.kind == PlaylistCoverKind.single &&
                    coverSpec.primaryArtworkSha256 != null
                ? () => showFullscreenArtworkZoom(
                      context,
                      artworkSha256: coverSpec.primaryArtworkSha256,
                      title: playlistName,
                    )
                : null,
            child: PlaylistQuadArtwork(
              coverSpec: coverSpec,
              size: 221,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.heroCover),
              ),
              boxShadow: kSuginaHeroCoverShadow,
              emptyIcon: _isFavorites
                  ? FideluneIconId.star
                  : FideluneIconId.playlist,
              useNightEmptySurface: true,
            ),
          ),
          const SizedBox(height: 18),

          // Title flanked by ✧ in --gold
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(
                '✧',
                style: TextStyle(
                  fontSize: 13,
                  color: colors.gold,
                  height: 1.2,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  playlistName,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.sectionTitle.copyWith(
                    letterSpacing: 0.22,
                    color: colors.text,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '✧',
                style: TextStyle(
                  fontSize: 13,
                  color: colors.gold,
                  height: 1.2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          // X 首 · Y 分 Z 秒
          Text(
            metaText,
            style: SuginaTypography.small.copyWith(
              color: colors.mut,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 14),

          // Centered Play (--night) & Sort action row
          if (!_isEditMode)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 288),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  // Spacer to keep Play button visually balanced with Sort button
                  const SizedBox(width: 96),
                  Opacity(
                    opacity: hasPlayable ? 1.0 : SuginaMotion.disabledOpacity,
                    child: Semantics(
                      button: true,
                      enabled: hasPlayable,
                      label: '播放全部',
                      child: GestureDetector(
                        onTap: hasPlayable
                            ? () => _playFromTop(playlistName: playlistName)
                            : null,
                        behavior: HitTestBehavior.opaque,
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: SuginaNightSurface(
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.pill),
                            ),
                            borderColor: const Color(0x88DFBC7D),
                            borderWidth: 1,
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: colors.shadow,
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                            child: const Center(
                              child: Padding(
                                padding: EdgeInsets.only(left: 2),
                                child: FideluneIcon(
                                  FideluneIconId.play,
                                  size: 20,
                                  color: Color(0xFFFFF8E9),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 84,
                    child: Builder(
                      builder: (BuildContext sortCtx) {
                        return Semantics(
                          button: true,
                          label: '排序方式：${_sortLabel(_sortOption)}',
                          child: GestureDetector(
                            onTap: () {
                              final RenderObject? ro =
                                  sortCtx.findRenderObject();
                              final Rect rect = (ro is RenderBox && ro.hasSize)
                                  ? ro.localToGlobal(Offset.zero) & ro.size
                                  : Rect.zero;
                              unawaited(_openSortMenu(rect));
                            },
                            behavior: HitTestBehavior.opaque,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  FideluneIcon(
                                    FideluneIconId.filter,
                                    size: 16,
                                    color: colors.tone,
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      _sortLabel(_sortOption),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: SuginaTypography.small.copyWith(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: colors.tone,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          const SuginaRuleDivider(horizontalInset: 8),
        ],
      ),
    );
  }

  Widget _buildEditToolbar(SuginaColors colors) {
    final int selectedCount = _selectedTrackIds.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '已选 $selectedCount 首',
                style: SuginaTypography.body.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: colors.ink,
                ),
              ),
              const Spacer(),
              if (selectedCount > 0)
                Semantics(
                  button: true,
                  label: _isFavorites ? '取消收藏所选曲目' : '移出歌单所选曲目',
                  child: GestureDetector(
                    onTap: _handleBatchRemoveSelected,
                    behavior: HitTestBehavior.opaque,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Center(
                          child: Text(
                            _isFavorites
                                ? '取消收藏 ($selectedCount)'
                                : '移出歌单 ($selectedCount)',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: colors.danger,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          Text(
            '轻点或纵向滑过多行连续多选，长按已选项整组拖动调序；右侧边缘可上下滚动。',
            style: SuginaTypography.small.copyWith(
              fontSize: 12,
              color: colors.mut,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackItemRow({
    required SuginaColors colors,
    required PlaylistTrackItem item,
    required int index,
    required String playlistName,
    required bool isCurrent,
    required bool isPlaying,
    required bool isSelected,
    required bool isLocated,
  }) {
    final GlobalKey key = _keyForTrack(item.trackId);
    final String? effectiveArtworkSha =
        item.track.artworkSha256 ?? item.file.artworkSha256;

    Widget row = Container(
      key: key,
      decoration: isLocated
          ? BoxDecoration(
              borderRadius: const BorderRadius.all(Radius.circular(6)),
              border: Border.all(color: colors.gold, width: 1.5),
            )
          : null,
      child: SuginaRichTrackRow(
        title: item.track.titleRaw,
        artist: item.track.artistRaw,
        artworkSha256: effectiveArtworkSha,
        sourceRelPath: item.file.sourceUri,
        statusLabel: item.unavailableReasonLabel,
        isFavorited: !_isFavorites && item.isFavorited,
        isCurrent: isCurrent,
        isPlaying: isPlaying,
        isUnavailable: item.isGrayed,
        isEditMode: _isEditMode,
        isSelected: isSelected,
        // In Edit Mode, raw pointer listener owns tap/swipe/bundle-drag so we
        // avoid double-toggle on GestureDetector while keeping Semantics intact.
        onTap: _isEditMode
            ? null
            : () => _playAtIndex(index, playlistName: playlistName),
        onOpenMenu: _isEditMode
            ? null
            : (Rect anchor) => _openTrackMenu(item, anchor),
        onToggleSelect: null,
      ),
    );

    if (_isEditMode) {
      row = Semantics(
        selected: isSelected,
        onTap: () => _toggleTrackSelection(item.trackId),
        child: row,
      );
    }

    return row;
  }

  Widget _buildDraggingKeepSliver({
    required SuginaColors colors,
    required String? activeTrackId,
    required bool isPlaying,
  }) {
    if (_dragKeep.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          child: _InsertionLine(color: colors.tone),
        ),
      );
    }

    return SliverList.builder(
      itemCount: _dragKeep.length,
      itemBuilder: (BuildContext context, int i) {
        final PlaylistTrackItem item = _dragKeep[i];
        final bool showTopLine = _dragTargetIndex == i;
        final bool showBottomLine =
            i == _dragKeep.length - 1 && _dragTargetIndex == _dragKeep.length;
        final String? effectiveArtworkSha =
            item.track.artworkSha256 ?? item.file.artworkSha256;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (showTopLine)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: _InsertionLine(color: colors.tone),
              ),
            KeyedSubtree(
              key: _keyForTrack(item.trackId),
              child: SuginaRichTrackRow(
                title: item.track.titleRaw,
                artist: item.track.artistRaw,
                artworkSha256: effectiveArtworkSha,
                sourceRelPath: item.file.sourceUri,
                statusLabel: item.unavailableReasonLabel,
                isFavorited: !_isFavorites && item.isFavorited,
                isCurrent: activeTrackId == item.trackId,
                isPlaying: isPlaying,
                isUnavailable: item.isGrayed,
                isEditMode: true,
                isSelected: false,
              ),
            ),
            if (showBottomLine)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: _InsertionLine(color: colors.tone),
              ),
          ],
        );
      },
    );
  }

  Widget _buildFloatingBundleOverlay({
    required SuginaColors colors,
    required Size screen,
    required double safeTop,
    required double dockHeight,
  }) {
    final PlaylistTrackItem first = _dragChosen.first;
    final double bundleWidth = math.min(screen.width * 0.80, 320.0);
    final double clampedTop = (_lastPointerGlobal.dy - 46.0).clamp(
      safeTop + 56.0,
      math.max(safeTop + 56.0, screen.height - dockHeight - 72.0),
    );
    final double clampedLeft = (_lastPointerGlobal.dx - bundleWidth / 2).clamp(
      12.0,
      math.max(12.0, screen.width - bundleWidth - 12.0),
    );

    return Positioned(
      left: clampedLeft,
      top: clampedTop,
      width: bundleWidth,
      child: IgnorePointer(
        child: DecoratedBox(
          key: const Key('playlist_drag_bundle'),
          decoration: BoxDecoration(
            color: colors.bg,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.menu),
            ),
            border: Border.all(color: colors.thread, width: 1),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.soft,
                blurRadius: 0,
                offset: const Offset(0, 5),
              ),
              const BoxShadow(
                color: Color(0x33000000),
                blurRadius: 24,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: <Widget>[
                FideluneArtwork(
                  artworkSha256:
                      first.track.artworkSha256 ?? first.file.artworkSha256,
                  sourceRelPath: first.file.sourceUri,
                  seedTitle: first.track.titleRaw,
                  size: 40,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(SuginaRadii.miniCover),
                  ),
                  showShadow: false,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    first.track.titleRaw,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: colors.text,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.tint,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.pill),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    child: Text(
                      '${_dragChosen.length} 首',
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: colors.ink,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HeroBlurredWash extends StatelessWidget {
  const _HeroBlurredWash({
    required this.coverSpec,
    required this.isFavorites,
  });

  final PlaylistCoverSpec coverSpec;
  final bool isFavorites;

  @override
  Widget build(BuildContext context) {
    final bool isDark = context.isDark;
    if (coverSpec.kind == PlaylistCoverKind.empty) {
      return const SizedBox.shrink();
    }

    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (Rect bounds) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          Colors.black,
          Colors.black,
          Colors.transparent,
        ],
        stops: <double>[0.0, 0.42, 1.0],
      ).createShader(bounds),
      child: Opacity(
        opacity: isDark ? 0.24 : 0.28,
        child: ClipRect(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Transform.scale(
              scale: 1.22,
              child: PlaylistQuadArtwork(
                coverSpec: coverSpec,
                borderRadius: BorderRadius.zero,
                showShadow: false,
                emptyIcon:
                    isFavorites ? FideluneIconId.star : FideluneIconId.playlist,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InsertionLine extends StatelessWidget {
  const _InsertionLine({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('playlist_drag_insertion_line'),
      height: 3,
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.all(Radius.circular(3)),
      ),
    );
  }
}

class _LocateTrackFloatingButton extends StatelessWidget {
  const _LocateTrackFloatingButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: '定位当前播放曲目',
      child: GestureDetector(
        key: const Key('playlist_locate_current_track_button'),
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.pill),
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.shadow,
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.pill),
            ),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.glass,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(SuginaRadii.pill),
                  ),
                  border: Border.all(color: colors.thread, width: 1),
                ),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: FideluneIcon(
                      FideluneIconId.locate,
                      size: 20,
                      color: colors.tone,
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

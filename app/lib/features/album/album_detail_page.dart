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
import '../../domain/cache/artwork_cache_manager.dart';
import '../../domain/discover/discover_service.dart';
import '../../domain/library/library_service.dart';
import '../../domain/playback/playback_models.dart';
import '../file_management/file_management_page.dart' show FileManagementPage;
import '../shared/artwork_widget.dart';
import '../shared/context_menus.dart';
import '../shared/track_row.dart';

/// Sugina V3.2 Album Detail page (`SuginaPageScene.detail`).
///
/// Honors all Fidelune V1.0 rules (`V1_PRODUCT_RULES.md` M3.4, `P7 A`, `P11 A`,
/// `G2-M1`, and `B3-4`):
/// - Soft blurred `.wash` cover backdrop behind top bar and centered 221 px
///   hero cover (`radius 8`, tap -> fullscreen zoom).
/// - Centered serif album title, `--tone` artist, genre · year + `P7 A`
///   aggregated `CD` / `Hi-Res` badges, and live synchronized summary line.
/// - Collapsible read-only description (hidden when empty).
/// - Symmetric 3-button action bar (Shuffle, 46 px Play, 290 ms pulsing Star).
/// - Multi-disc `CD 1` / `CD 2` headers + `SuginaAlbumTrackRow` list with exact
///   `ContextSourceKind` playback start.
/// - View toggle button (`显示完整专辑` <-> `仅显示收藏曲目` / `返回分类结果`)
///   that never disturbs active playback context and cleanly preserves zero-match
///   category filters.
/// - `更多作品` horizontal local rail (up to 6 albums, hidden when empty).
/// - Footer metadata (`releaseDate`, `recordLabel`, `copyright`, hidden when empty).
/// - Conditional floating 45×45 frosted-glass Locate Current Track button
///   (auto-expands favorites fold if needed, scrolls smoothly, and flashes for
///   1100 ms; hidden when `notInAlbum`, `hiddenByCategoryFilter`, or already
///   visible on screen).
class AlbumDetailPage extends ConsumerStatefulWidget {
  const AlbumDetailPage({
    required this.albumId,
    required this.entryMode,
    super.key,
    this.categoryId,
    this.categoryName,
    this.onOpenFolder,
  });

  final String albumId;
  final AlbumEntryMode entryMode;
  final String? categoryId;
  final String? categoryName;
  final FutureOr<void> Function(String folderRelPath)? onOpenFolder;

  @override
  ConsumerState<AlbumDetailPage> createState() => _AlbumDetailPageState();
}

class _AlbumDetailPageState extends ConsumerState<AlbumDetailPage>
    with SingleTickerProviderStateMixin {
  static const Set<String> _kWatchedTables = <String>{
    'albums',
    'tracks',
    'album_links',
    'album_favorites',
    'playlist_items',
    'categories',
    'track_categories',
    'physical_files',
  };

  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _trackRowKeys = <String, GlobalKey>{};
  late final AnimationController _starPulseController;

  StreamSubscription<Set<String>>? _dbSub;
  AlbumDetailView? _detail;
  List<MoreWorksAlbum> _moreWorks = const <MoreWorksAlbum>[];
  bool _loading = true;
  bool _forceFullView = false;
  bool _descriptionExpanded = false;
  bool _isCurrentTrackRowVisible = false;
  bool _togglingFavorite = false;
  String? _locatedHighlightTrackId;
  Timer? _highlightTimer;
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    _starPulseController = AnimationController(
      vsync: this,
      duration: SuginaMotion.starPulse,
    );
    _scrollController.addListener(_scheduleVisibilityCheck);
    _subscribeDb();
    unawaited(_loadData());
  }

  @override
  void didUpdateWidget(AlbumDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.albumId != widget.albumId ||
        oldWidget.entryMode != widget.entryMode ||
        oldWidget.categoryId != widget.categoryId) {
      _forceFullView = false;
      _descriptionExpanded = false;
      _trackRowKeys.clear();
      unawaited(_loadData());
    }
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _highlightTimer = null;
    unawaited(_dbSub?.cancel());
    _scrollController.removeListener(_scheduleVisibilityCheck);
    _scrollController.dispose();
    _starPulseController.dispose();
    super.dispose();
  }

  void _subscribeDb() {
    final AppServices services = ref.read(appServicesProvider);
    _dbSub = services.database.committedTableChanges.listen((Set<String> tables) {
      if (tables.any(_kWatchedTables.contains)) {
        unawaited(_loadData());
      }
    });
  }

  Future<void> _loadData() async {
    final int token = ++_loadToken;
    final AppServices services = ref.read(appServicesProvider);
    final String? currentTrackId =
        services.playbackController.currentState.currentTrack?.track.trackId;

    try {
      final AlbumDetailView? detail =
          await services.libraryService.getAlbumDetail(
        widget.albumId,
        entryMode: widget.entryMode,
        categoryId: widget.categoryId,
        forceFullView: _forceFullView,
        currentPlayingTrackId: currentTrackId,
      );
      final List<MoreWorksAlbum> moreWorks = detail != null
          ? await services.discoverService.getMoreWorksForAlbum(widget.albumId)
          : const <MoreWorksAlbum>[];

      if (!mounted || token != _loadToken) return;
      setState(() {
        _detail = detail;
        _moreWorks = moreWorks;
        _loading = false;
      });
      _scheduleVisibilityCheck();
    } catch (_) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _loading = false;
      });
    }
  }

  GlobalKey _keyForTrack(String trackId) {
    return _trackRowKeys.putIfAbsent(trackId, GlobalKey.new);
  }

  LocateCurrentTrackState _computeLiveLocateState(
    AlbumDetailView detail,
    String? currentTrackId,
  ) {
    if (currentTrackId == null || currentTrackId.isEmpty) {
      return LocateCurrentTrackState.notInAlbum;
    }
    final bool inAlbum = detail.allActiveTracks
        .any((TrackWithFile t) => t.track.trackId == currentTrackId);
    if (!inAlbum) {
      return LocateCurrentTrackState.notInAlbum;
    }
    final bool inDisplayed = detail.displayedTracks
        .any((TrackWithFile t) => t.track.trackId == currentTrackId);
    if (inDisplayed) {
      return LocateCurrentTrackState.visible;
    }
    if (detail.isFavoritesFolded) {
      return LocateCurrentTrackState.hiddenByFavoritesFold;
    }
    if (detail.isCategoryFiltered) {
      return LocateCurrentTrackState.hiddenByCategoryFilter;
    }
    return LocateCurrentTrackState.notInAlbum;
  }

  void _scheduleVisibilityCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _recomputeCurrentTrackVisibility();
    });
  }

  void _recomputeCurrentTrackVisibility() {
    final AlbumDetailView? detail = _detail;
    if (detail == null) return;
    final AppServices services = ref.read(appServicesProvider);
    final PlaybackUiState playback =
        ref.read(playbackUiStateProvider).asData?.value ??
            services.playbackController.currentState;
    final String? currentTrackId = playback.currentTrack?.track.trackId;
    if (currentTrackId == null) {
      if (_isCurrentTrackRowVisible) {
        setState(() => _isCurrentTrackRowVisible = false);
      }
      return;
    }

    final LocateCurrentTrackState locateState =
        _computeLiveLocateState(detail, currentTrackId);
    if (locateState != LocateCurrentTrackState.visible) {
      if (_isCurrentTrackRowVisible) {
        setState(() => _isCurrentTrackRowVisible = false);
      }
      return;
    }

    final BuildContext? rowCtx = _trackRowKeys[currentTrackId]?.currentContext;
    bool visible = false;
    if (rowCtx != null) {
      final RenderObject? ro = rowCtx.findRenderObject();
      if (ro is RenderBox && ro.hasSize && ro.attached) {
        final double top = ro.localToGlobal(Offset.zero).dy;
        final double bottom = top + ro.size.height;
        final MediaQueryData mq = MediaQuery.of(context);
        final double minVisibleY = mq.padding.top + 52.0;
        final double bottomSafe = math.max(12.0, mq.padding.bottom);
        final double dockHeight =
            (playback.showMiniPlayer ? 114.0 : 58.0) + bottomSafe;
        final double maxVisibleY = mq.size.height - dockHeight;
        visible = bottom > minVisibleY + 8 && top < maxVisibleY - 8;
      }
    }

    if (visible != _isCurrentTrackRowVisible) {
      setState(() => _isCurrentTrackRowVisible = visible);
    }
  }

  Future<void> _handleLocateCurrentTrack(
    AlbumDetailView detail,
    String currentTrackId,
    LocateCurrentTrackState locateState,
  ) async {
    if (locateState == LocateCurrentTrackState.hiddenByFavoritesFold) {
      setState(() {
        _forceFullView = true;
      });
      await _loadData();
      if (!mounted) return;
      await _waitOneFrame();
    }

    if (!mounted) return;
    final AlbumDetailView? updatedDetail = _detail;
    if (updatedDetail == null) return;

    final int targetIndex = updatedDetail.displayedTracks.indexWhere(
      (TrackWithFile t) => t.track.trackId == currentTrackId,
    );
    if (targetIndex < 0) return;

    final Duration scrollDuration =
        SuginaMotion.durationOf(context, SuginaMotion.standard);
    final BuildContext? rowCtx = _trackRowKeys[currentTrackId]?.currentContext;
    if (rowCtx != null && rowCtx.mounted) {
      await Scrollable.ensureVisible(
        rowCtx,
        alignment: 0.35,
        duration: scrollDuration,
        curve: SuginaMotion.curve,
      );
    } else if (_scrollController.hasClients) {
      final double estimatedOffset = (420.0 + targetIndex * 56.0).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      if (scrollDuration == Duration.zero) {
        _scrollController.jumpTo(estimatedOffset);
      } else {
        await _scrollController.animateTo(
          estimatedOffset,
          duration: scrollDuration,
          curve: SuginaMotion.curve,
        );
      }
      await _waitOneFrame();
      final BuildContext? postCtx =
          _trackRowKeys[currentTrackId]?.currentContext;
      if (postCtx != null && postCtx.mounted && mounted) {
        await Scrollable.ensureVisible(
          postCtx,
          alignment: 0.35,
          duration: SuginaMotion.durationOf(context, SuginaMotion.standard),
          curve: SuginaMotion.curve,
        );
      }
    }

    if (!mounted) return;
    _triggerLocateHighlight(currentTrackId);
    _scheduleVisibilityCheck();
  }

  Future<void> _waitOneFrame() {
    final Completer<void> completer = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  void _triggerLocateHighlight(String trackId) {
    _highlightTimer?.cancel();
    setState(() {
      _locatedHighlightTrackId = trackId;
    });
    _highlightTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted && _locatedHighlightTrackId == trackId) {
        setState(() {
          _locatedHighlightTrackId = null;
        });
      }
    });
  }

  String _scopeLabel(AlbumDetailView detail) {
    if (detail.isFavoritesFolded) {
      return '收藏曲目';
    }
    if (detail.isCategoryFiltered) {
      final String? catName = detail.activeCategoryName ?? widget.categoryName;
      if (catName != null && catName.trim().isNotEmpty) {
        return catName.trim();
      }
      return '分类结果';
    }
    return '完整专辑';
  }

  String _formatSummaryDuration(int durationMs) {
    if (durationMs <= 0) return '0 分 0 秒';
    final int totalSeconds = (durationMs / 1000).round();
    final int hours = totalSeconds ~/ 3600;
    final int minutes = (totalSeconds % 3600) ~/ 60;
    final int seconds = totalSeconds % 60;
    if (hours > 0) {
      return '$hours 小时 $minutes 分 $seconds 秒';
    }
    return '$minutes 分 $seconds 秒';
  }

  String _resolveGenreYearLine(AlbumDetailView detail) {
    final List<String> parts = <String>[];
    String? genre;
    for (final TrackWithFile twf in detail.allActiveTracks) {
      final String g = twf.track.genreRaw.trim();
      if (g.isNotEmpty) {
        genre = g;
        break;
      }
    }
    if (genre != null) {
      parts.add(genre);
    }
    if (detail.album.year != null && detail.album.year! > 0) {
      parts.add('${detail.album.year}');
    }
    return parts.join(' · ');
  }

  bool _shouldShowDiscHeaders(List<TrackWithFile> tracks) {
    if (tracks.isEmpty) return false;
    final Set<int> discs = <int>{};
    for (final TrackWithFile t in tracks) {
      if ((t.track.discTotal ?? 0) > 1) return true;
      discs.add(t.track.discNumber);
      if (discs.length > 1) return true;
    }
    return false;
  }

  Future<void> _playDisplayed(
    AlbumDetailView detail, {
    required int startIndex,
    PlayMode? playModeOverride,
  }) async {
    if (!detail.canStartPlayback) return;
    final List<String> trackIds = detail.displayedTrackIds;
    if (trackIds.isEmpty) return;

    final ContextSourceKind sourceKind =
        ContextSourceKind.fromDbValue(detail.contextSourceKind) ??
            ContextSourceKind.albumFull;
    final String albumTitle = detail.album.titleDisplay.isNotEmpty
        ? detail.album.titleDisplay
        : detail.album.titleRaw;

    final AppServices services = ref.read(appServicesProvider);
    await services.playbackController.playFromContext(
      sourceKind: sourceKind,
      sourceId: detail.album.albumId,
      title: albumTitle,
      subtitle: _scopeLabel(detail),
      trackIds: trackIds,
      startIndex: startIndex.clamp(0, trackIds.length - 1),
      playModeOverride: playModeOverride,
    );
  }

  Future<void> _handleToggleAlbumFavorite(AlbumDetailView detail) async {
    if (_togglingFavorite) return;
    setState(() => _togglingFavorite = true);
    if (!SuginaMotion.isReduced(context)) {
      unawaited(_starPulseController.forward(from: 0));
    }
    try {
      final ToggleAlbumFavoriteResult res = await ref
          .read(appServicesProvider)
          .libraryService
          .toggleAlbumFavorite(detail.album.albumId);
      if (!mounted) return;
      showToast(ref, res.isFavorited ? '已收藏整张专辑' : '已取消专辑收藏');
      await _loadData();
    } catch (e) {
      if (mounted) {
        showToast(ref, '更新收藏失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _togglingFavorite = false);
      }
    }
  }

  void _toggleFullView(bool nextForceFull) {
    if (_forceFullView == nextForceFull) return;
    setState(() {
      _forceFullView = nextForceFull;
    });
    unawaited(_loadData());
  }

  Rect _rectFromContext(BuildContext anchorContext) {
    final RenderObject? ro = anchorContext.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      return ro.localToGlobal(Offset.zero) & ro.size;
    }
    return Rect.zero;
  }

  AlbumSummary _summaryFromDetail(AlbumDetailView detail) {
    int totalDurationMs = 0;
    for (final TrackWithFile t in detail.allActiveTracks) {
      totalDurationMs += t.track.durationMs;
    }
    return AlbumSummary(
      album: detail.album,
      isAlbumFavorited: detail.isAlbumFavorited,
      favoritedTrackCount: detail.favoritedTrackCount,
      activeTrackCount: detail.totalAlbumTrackCount,
      totalDurationMs: totalDurationMs,
      badgeFlagsOverride: detail.displayedBadgeFlags,
    );
  }

  void _pushAlbum(String albumId, AlbumEntryMode mode) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AlbumDetailPage(
            albumId: albumId,
            entryMode: mode,
            onOpenFolder: widget.onOpenFolder,
          ),
        ),
      ),
    );
  }

  void _openFileManagement(TrackWithFile track) {
    final AppServices services = ref.read(appServicesProvider);
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => FileManagementPage(
            database: services.database,
            fileManagementService: services.fileManagementService,
            correctionService: services.correctionAndRecoveryService,
            libraryService: services.libraryService,
            trackId: track.track.trackId,
            fileId: track.file.fileId,
            albumId: track.track.nativeAlbumId,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool isDark = context.isDark;
    final MediaQueryData mq = MediaQuery.of(context);
    final double topInset = mq.padding.top;
    final double bottomSafe = math.max(12.0, mq.padding.bottom);
    final AppServices services = ref.watch(appServicesProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            services.playbackController.currentState;
    final String? currentTrackId = playbackState.currentTrack?.track.trackId;
    final double dockClearance =
        (playbackState.showMiniPlayer ? 116.0 : 60.0) + bottomSafe;

    final AlbumDetailView? detail = _detail;
    final LocateCurrentTrackState? locateState = detail == null
        ? null
        : _computeLiveLocateState(detail, currentTrackId);
    final bool showLocateButton = detail != null &&
        currentTrackId != null &&
        (locateState == LocateCurrentTrackState.hiddenByFavoritesFold ||
            (locateState == LocateCurrentTrackState.visible &&
                !_isCurrentTrackRowVisible));

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.detail,
        showRootHeaderArt: false,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (_loading)
              Column(
                children: <Widget>[
                  _buildTopBar(context, detail: null, topInset: topInset),
                  Expanded(
                    child: Center(
                      child: CircularProgressIndicator(
                        color: colors.tone,
                        strokeWidth: 2,
                      ),
                    ),
                  ),
                ],
              )
            else if (detail == null)
              Column(
                children: <Widget>[
                  _buildTopBar(context, detail: null, topInset: topInset),
                  const Expanded(
                    child: SuginaEmptyState(
                      icon: FideluneIconId.album,
                      title: '专辑不可用',
                      message: '该专辑可能已从曲库移除或源文件已变更。',
                    ),
                  ),
                ],
              )
            else
              _buildContentScrollView(
                context,
                detail: detail,
                playbackState: playbackState,
                topInset: topInset,
                bottomPadding: dockClearance + 28,
                isDark: isDark,
              ),

            // Conditional floating Locate Current Track circular button (45x45)
            if (showLocateButton)
              Positioned(
                right: 16,
                bottom: dockClearance + 12,
                child: _LocateCurrentTrackFab(
                  onTap: () => unawaited(
                    _handleLocateCurrentTrack(
                      detail,
                      currentTrackId,
                      locateState!,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context, {
    required AlbumDetailView? detail,
    required double topInset,
  }) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: EdgeInsets.fromLTRB(8, topInset + 6, 8, 4),
      child: Row(
        children: <Widget>[
          Semantics(
            button: true,
            label: '返回',
            child: GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              behavior: HitTestBehavior.opaque,
              child: const SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: FideluneIcon(
                    FideluneIconId.back,
                    size: 22,
                  ),
                ),
              ),
            ),
          ),
          const Spacer(),
          if (detail != null)
            Builder(
              builder: (BuildContext btnCtx) {
                return Semantics(
                  button: true,
                  label: '专辑更多操作',
                  child: GestureDetector(
                    onTap: () => unawaited(
                      showAlbumContextMenu(
                        context,
                        ref,
                        albumSummary: _summaryFromDetail(detail),
                        anchorRect: _rectFromContext(btnCtx),
                        displayedTrackIds: detail.displayedTrackIds,
                        onOpenFolder: widget.onOpenFolder,
                        onAlbumRemovedOrCancelled: (_) {
                          if (mounted) {
                            Navigator.of(context).pop();
                          }
                        },
                      ),
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.more,
                          size: 21,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildContentScrollView(
    BuildContext context, {
    required AlbumDetailView detail,
    required PlaybackUiState playbackState,
    required double topInset,
    required double bottomPadding,
    required bool isDark,
  }) {
    final SuginaColors colors = context.sugina;
    final AlbumRow album = detail.album;
    final String albumTitle =
        album.titleDisplay.isNotEmpty ? album.titleDisplay : album.titleRaw;
    final String artist = album.artistDisplay;
    final String genreYear = _resolveGenreYearLine(detail);
    final String summaryLine =
        '${detail.displayedTrackCount} 首 · '
        '${_formatSummaryDuration(detail.displayedTotalDurationMs)} · '
        '${_scopeLabel(detail)}';
    final String description = (album.descriptionRaw ?? '').trim();
    final bool showDiscHeaders = _shouldShowDiscHeaders(detail.displayedTracks);
    final String? currentTrackId = playbackState.currentTrack?.track.trackId;

    // Determine bottom toggle button label and target state.
    String? toggleButtonLabel;
    bool? toggleTargetForceFull;
    if (widget.entryMode == AlbumEntryMode.libraryHome &&
        detail.favoritedTrackCount > 0 &&
        detail.favoritedTrackCount < detail.totalAlbumTrackCount) {
      if (detail.isFavoritesFolded) {
        toggleButtonLabel = '显示完整专辑';
        toggleTargetForceFull = true;
      } else if (detail.canCollapseToFavorites) {
        toggleButtonLabel = '仅显示收藏曲目';
        toggleTargetForceFull = false;
      }
    } else if (widget.entryMode == AlbumEntryMode.category &&
        detail.activeCategoryId != null) {
      if (detail.isCategoryFiltered) {
        toggleButtonLabel = '显示完整专辑';
        toggleTargetForceFull = true;
      } else if (detail.canCollapseToCategory) {
        toggleButtonLabel = '返回分类结果';
        toggleTargetForceFull = false;
      }
    }

    final bool hasFooterMeta =
        (album.releaseDateRaw != null &&
            album.releaseDateRaw!.trim().isNotEmpty) ||
        (album.recordLabelRaw != null &&
            album.recordLabelRaw!.trim().isNotEmpty) ||
        (album.copyrightRaw != null && album.copyrightRaw!.trim().isNotEmpty);

    return SingleChildScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Blurred .wash hero header + top bar + centered 221px cover
          Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: topInset + 330,
                child: IgnorePointer(
                  child: ClipRect(
                    child: ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (Rect bounds) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Colors.black,
                          Colors.black,
                          Colors.transparent,
                        ],
                        stops: <double>[0.0, 0.56, 1.0],
                      ).createShader(bounds),
                      child: Opacity(
                        opacity: isDark ? 0.28 : 0.30,
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(
                            sigmaX: 28,
                            sigmaY: 28,
                          ),
                          child: Transform.scale(
                            scale: 1.18,
                            child: FideluneArtwork(
                              artworkSha256: album.coverArtworkSha256,
                              bucket: ArtworkCacheBucket.thumb512,
                              seedTitle: albumTitle,
                              borderRadius: BorderRadius.zero,
                              showShadow: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _buildTopBar(context, detail: detail, topInset: topInset),
                  const SizedBox(height: 8),
                  Center(
                    child: GestureDetector(
                      onTap: () => unawaited(
                        showFullscreenArtworkZoom(
                          context,
                          artworkSha256: album.coverArtworkSha256,
                          title: albumTitle,
                        ),
                      ),
                      child: FideluneArtwork(
                        artworkSha256: album.coverArtworkSha256,
                        bucket: ArtworkCacheBucket.detail1200,
                        seedTitle: albumTitle,
                        size: 221,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(SuginaRadii.heroCover),
                        ),
                        boxShadow: kSuginaHeroCoverShadow,
                        semanticLabel: '$albumTitle 封面，轻点放大查看',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          // Centered title, artist, genre·year + P7 A badges, live summary
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Text(
                  albumTitle,
                  textAlign: TextAlign.center,
                  style: SuginaTypography.sectionTitle.copyWith(
                    color: colors.text,
                  ),
                ),
                if (artist.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    artist,
                    textAlign: TextAlign.center,
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w500,
                      color: colors.tone,
                    ),
                  ),
                ],
                if (genreYear.isNotEmpty ||
                    detail.hasDisplayedCdBadge ||
                    detail.hasDisplayedHiResBadge) ...<Widget>[
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 5,
                    children: <Widget>[
                      if (genreYear.isNotEmpty)
                        Text(
                          genreYear,
                          style: SuginaTypography.small.copyWith(
                            color: colors.mut,
                          ),
                        ),
                      if (detail.hasDisplayedHiResBadge)
                        const SuginaAudioBadge(
                          quality: SuginaAudioQuality.hiRes,
                        ),
                      if (detail.hasDisplayedCdBadge)
                        const SuginaAudioBadge(
                          quality: SuginaAudioQuality.cd,
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 7),
                Text(
                  summaryLine,
                  textAlign: TextAlign.center,
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                  ),
                ),
              ],
            ),
          ),

          // Collapsible read-only description (hidden when empty)
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
              child: GestureDetector(
                onTap: () => setState(
                  () => _descriptionExpanded = !_descriptionExpanded,
                ),
                behavior: HitTestBehavior.opaque,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      description,
                      textAlign: TextAlign.center,
                      maxLines: _descriptionExpanded ? null : 3,
                      overflow: _descriptionExpanded
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: SuginaTypography.small.copyWith(
                        fontSize: 13.5,
                        height: 1.55,
                        color: colors.mut,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _descriptionExpanded ? '收起简介' : '展开简介',
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: colors.tone,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Symmetric 3-button action bar: Shuffle / 46px Play / 290ms Star
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                _ActionCircleButton(
                  icon: FideluneIconId.shuffle,
                  label: '随机播放',
                  enabled: detail.canStartPlayback,
                  onTap: () {
                    final int count = detail.displayedTracks.length;
                    final int start =
                        count > 1 ? math.Random().nextInt(count) : 0;
                    unawaited(
                      _playDisplayed(
                        detail,
                        startIndex: start,
                        playModeOverride: PlayMode.shuffle,
                      ),
                    );
                  },
                ),
                const SizedBox(width: 28),
                _PrimaryPlayCircleButton(
                  enabled: detail.canStartPlayback,
                  onTap: () => unawaited(
                    _playDisplayed(
                      detail,
                      startIndex: 0,
                      playModeOverride: PlayMode.sequential,
                    ),
                  ),
                ),
                const SizedBox(width: 28),
                AnimatedBuilder(
                  animation: _starPulseController,
                  builder: (BuildContext context, Widget? child) {
                    final double v = _starPulseController.value;
                    // Smooth 290ms pulse peaking at 1.24x
                    final double scale = 1.0 + 0.24 * math.sin(v * math.pi);
                    return Transform.scale(scale: scale, child: child);
                  },
                  child: _ActionCircleButton(
                    icon: FideluneIconId.star,
                    label: detail.isAlbumFavorited ? '取消收藏整张专辑' : '收藏整张专辑',
                    filled: detail.isAlbumFavorited,
                    iconColor:
                        detail.isAlbumFavorited ? colors.star : colors.ink,
                    onTap: () => unawaited(_handleToggleAlbumFavorite(detail)),
                  ),
                ),
              ],
            ),
          ),

          const SuginaRuleDivider(horizontalInset: 20),

          // Track list (or zero-match preserved category notice)
          if (detail.displayedTracks.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: SuginaEmptyState(
                icon: FideluneIconId.music,
                title: detail.isCategoryFiltered
                    ? '当前分类下暂无匹配曲目'
                    : '暂无可播放曲目',
                message: detail.isCategoryFiltered
                    ? '已保留「${_scopeLabel(detail)}」筛选条件，你可以切换查看完整专辑。'
                    : '该专辑当前没有活跃曲目。',
                showFeathersBackdrop: false,
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _buildTrackRows(
                  context,
                  detail: detail,
                  showDiscHeaders: showDiscHeaders,
                  currentTrackId: currentTrackId,
                  isPlaying: playbackState.isPlaying,
                ),
              ),
            ),

          // Bottom view toggle text button
          if (toggleButtonLabel != null && toggleTargetForceFull != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Center(
                child: Semantics(
                  button: true,
                  label: toggleButtonLabel,
                  child: GestureDetector(
                    onTap: () => _toggleFullView(toggleTargetForceFull!),
                    behavior: HitTestBehavior.opaque,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: 44,
                        minWidth: 120,
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.soft.withValues(alpha: 0.72),
                          borderRadius: const BorderRadius.all(
                            Radius.circular(SuginaRadii.pill),
                          ),
                          border: Border.all(color: colors.line, width: 1),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          child: Center(
                            widthFactor: 1,
                            child: Text(
                              toggleButtonLabel,
                              style: SuginaTypography.body.copyWith(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: colors.tone,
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

          // 更多作品 horizontal rail (hidden when empty)
          if (_moreWorks.isNotEmpty) ...<Widget>[
            const SizedBox(height: 18),
            const SuginaRuleDivider(horizontalInset: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
              child: Row(
                children: <Widget>[
                  Text(
                    '更多作品',
                    style: SuginaTypography.sectionTitle.copyWith(
                      fontSize: 20,
                      color: colors.text,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const SuginaSprigFlourish(width: 50, height: 14),
                ],
              ),
            ),
            SizedBox(
              height: 196,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: _moreWorks.length,
                separatorBuilder: (_, _) => const SizedBox(width: 14),
                itemBuilder: (BuildContext context, int idx) {
                  final MoreWorksAlbum item = _moreWorks[idx];
                  final AlbumRow itemAlbum = item.album.album;
                  final String title = itemAlbum.titleDisplay.isNotEmpty
                      ? itemAlbum.titleDisplay
                      : itemAlbum.titleRaw;
                  return SizedBox(
                    width: 136,
                    child: GestureDetector(
                      onTap: () =>
                          _pushAlbum(item.albumId, AlbumEntryMode.moreWorks),
                      behavior: HitTestBehavior.opaque,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          FideluneArtwork(
                            artworkSha256: itemAlbum.coverArtworkSha256,
                            seedTitle: title,
                            size: 136,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.cover),
                            ),
                          ),
                          const SizedBox(height: 7),
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SuginaTypography.cardTitle.copyWith(
                              fontSize: 14,
                              color: colors.text,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            itemAlbum.artistDisplay.isNotEmpty
                                ? itemAlbum.artistDisplay
                                : '未知艺术家',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SuginaTypography.small.copyWith(
                              fontSize: 12.5,
                              color: colors.mut,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],

          // Footer metadata (releaseDate, recordLabel, copyright)
          if (hasFooterMeta) ...<Widget>[
            const SizedBox(height: 18),
            const SuginaRuleDivider(horizontalInset: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 22, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (album.releaseDateRaw != null &&
                      album.releaseDateRaw!.trim().isNotEmpty)
                    Text(
                      '发行日期：${album.releaseDateRaw!.trim()}',
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12.5,
                        color: colors.mut,
                      ),
                    ),
                  if (album.recordLabelRaw != null &&
                      album.recordLabelRaw!.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      '唱片厂牌：${album.recordLabelRaw!.trim()}',
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12.5,
                        color: colors.mut,
                      ),
                    ),
                  ],
                  if (album.copyrightRaw != null &&
                      album.copyrightRaw!.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      album.copyrightRaw!.trim(),
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12,
                        color: colors.mut,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildTrackRows(
    BuildContext context, {
    required AlbumDetailView detail,
    required bool showDiscHeaders,
    required String? currentTrackId,
    required bool isPlaying,
  }) {
    final List<Widget> widgets = <Widget>[];
    final String albumArtistNorm = detail.album.artistDisplay.trim().toLowerCase();
    int? lastDisc;

    for (int i = 0; i < detail.displayedTracks.length; i++) {
      final TrackWithFile twf = detail.displayedTracks[i];
      final TrackRow track = twf.track;
      if (showDiscHeaders && lastDisc != track.discNumber) {
        lastDisc = track.discNumber;
        widgets.add(SuginaDiscHeader(discNumber: track.discNumber));
      }

      final bool isCurrent =
          currentTrackId != null && currentTrackId == track.trackId;
      final bool showTrackArtist = track.artistRaw.trim().isNotEmpty &&
          track.artistRaw.trim().toLowerCase() != albumArtistNorm;

      widgets.add(
        KeyedSubtree(
          key: _keyForTrack(track.trackId),
          child: SuginaAlbumTrackRow(
            trackNumber:
                track.trackNumber > 0 ? track.trackNumber : (i + 1),
            title: track.titleRaw.isNotEmpty ? track.titleRaw : '未命名曲目',
            artist: showTrackArtist ? track.artistRaw : null,
            durationMs: track.durationMs,
            isFavorited: twf.isFavorited,
            isCurrent: isCurrent,
            isPlaying: isCurrent && isPlaying,
            isUnavailable: !twf.isPlayable,
            isLocatedHighlight: _locatedHighlightTrackId == track.trackId,
            onTap: () => unawaited(
              _playDisplayed(detail, startIndex: i),
            ),
            onOpenMenu: (Rect rect) {
              unawaited(
                showTrackContextMenu(
                  context,
                  ref,
                  trackWithFile: twf,
                  anchorRect: rect,
                  inNativeAlbum: detail.album.isNative,
                  onOpenAlbum: (String targetAlbumId) =>
                      _pushAlbum(targetAlbumId, AlbumEntryMode.goToAlbum),
                  onOpenFileManagement: _openFileManagement,
                  onFavoriteChanged: (_) => _loadData(),
                ),
              );
            },
          ),
        ),
      );
    }

    return widgets;
  }
}

class _PrimaryPlayCircleButton extends StatelessWidget {
  const _PrimaryPlayCircleButton({
    required this.enabled,
    required this.onTap,
  });

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Opacity(
      opacity: enabled ? 1.0 : SuginaMotion.disabledOpacity,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: '顺序播放',
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: colors.ink,
              shape: BoxShape.circle,
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: colors.shadow,
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.only(left: 2),
              child: FideluneIcon(
                FideluneIconId.play,
                size: 19,
                color: colors.ivory,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionCircleButton extends StatelessWidget {
  const _ActionCircleButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.enabled = true,
    this.filled = false,
    this.iconColor,
  });

  final FideluneIconId icon;
  final String label;
  final VoidCallback onTap;
  final bool enabled;
  final bool filled;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Opacity(
      opacity: enabled ? 1.0 : SuginaMotion.disabledOpacity,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: colors.cardstockGradient,
              shape: BoxShape.circle,
              border: Border.all(color: colors.line, width: 1),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: colors.shadow,
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: FideluneIcon(
              icon,
              size: 19,
              filled: filled,
              color: iconColor ?? colors.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _LocateCurrentTrackFab extends StatelessWidget {
  const _LocateCurrentTrackFab({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: '定位当前播放曲目',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: 45,
          height: 45,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.shadow,
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: ClipOval(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.glass,
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.thread, width: 1),
                ),
                child: Center(
                  child: FideluneIcon(
                    FideluneIconId.locate,
                    size: 20,
                    color: colors.ink,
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

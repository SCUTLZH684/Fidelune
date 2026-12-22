import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/cache/artwork_cache_manager.dart';
import '../../domain/lyrics/charset_and_lyrics.dart';
import '../../domain/lyrics/lyrics_service.dart';
import '../../domain/playback/playback_models.dart';
import '../../platform/platform_models.dart';
import '../shared/artwork_widget.dart';
import '../shared/context_menus.dart';
import '../shared/track_row.dart';
import 'mini_player_bar.dart';

/// Active view inside [FullPlayerDrawer].
///
/// Strictly switched by tapping the header back button or bottom aux bar icons
/// (never via horizontal swipes per `UX_INTERACTION_SPEC.md` §完整播放页).
enum PlayerAuxView {
  cover,
  lyrics,
  device,
  range,
}

/// Optional callback invoked when the user taps the track `…` menu button on
/// the main player cover view.
typedef PlayerTrackMenuCallback = void Function(
  BuildContext context,
  TrackWithFile track,
  Rect anchorRect,
);

/// Optional route callbacks used by the built-in fallback track menu when no
/// custom [PlayerTrackMenuCallback] is injected.
@immutable
class PlayerTrackNavigationHooks {
  const PlayerTrackNavigationHooks({
    this.onGoToAlbum,
    this.onOpenTrackInfo,
    this.onOpenFileManagement,
    this.onAssignCategories,
    this.onAddToPlaylists,
  });

  final void Function(String albumId)? onGoToAlbum;
  final void Function(TrackWithFile track)? onOpenTrackInfo;
  final void Function(TrackWithFile track)? onOpenFileManagement;
  final void Function(TrackWithFile track)? onAssignCategories;
  final void Function(TrackWithFile track)? onAddToPlaylists;
}

/// Sugina V3.2 Full-Screen Player overlay (`UX_INTERACTION_SPEC.md` §完整播放页
/// & `VISUAL_DESIGN_SYSTEM.md`).
///
/// Supports all 4 views:
/// - View 0 ([PlayerAuxView.cover]): Large square cover (scales to `0.87` over
///   `350ms` when paused, tap -> [showFullscreenArtworkZoom]), title + artist +
///   lossless badge & spec, side-by-side star (290ms pulse) + `…` track menu.
/// - View 1 ([PlayerAuxView.lyrics]): Immersive serif lyrics with vertical fade
///   mask, gold diamond active indicator, tap-to-seek, 5-second manual-scroll
///   auto-follow pause, plain text, missing lyrics, and decode-error recovery.
/// - View 2 ([PlayerAuxView.device]): Minimal system output device name and
///   native picker button (zero output-chain diagnostics / Bit-perfect claims),
///   plus mismatch protection warning banner when active.
/// - View 3 ([PlayerAuxView.range]): Context title/subtitle, 4 mode toggles,
///   and full non-reorderable frozen `contextItems` list scrolled to current.
class FullPlayerDrawer extends ConsumerStatefulWidget {
  const FullPlayerDrawer({
    required this.isOpen,
    required this.onClose,
    super.key,
    this.onOpenTrackMenu,
    this.navigationHooks = const PlayerTrackNavigationHooks(),
    this.lyricsAutoFollowPauseDuration = const Duration(seconds: 5),
  });

  final bool isOpen;
  final VoidCallback onClose;
  final PlayerTrackMenuCallback? onOpenTrackMenu;
  final PlayerTrackNavigationHooks navigationHooks;

  /// Manual-scroll auto-follow pause duration (5000 ms per UX spec, overridable
  /// in tests).
  final Duration lyricsAutoFollowPauseDuration;

  @override
  ConsumerState<FullPlayerDrawer> createState() => _FullPlayerDrawerState();
}

class _FullPlayerDrawerState extends ConsumerState<FullPlayerDrawer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sheetController;
  PlayerAuxView _view = PlayerAuxView.cover;
  double _dragOffsetY = 0;

  // Seek scrub preview state (prevents slider jitter during drag).
  double? _scrubPreviewMs;

  // Lyrics loading & 5-second manual scroll auto-follow state.
  String? _loadedLyricsTrackId;
  ResolvedLyrics? _resolvedLyrics;
  bool _loadingLyrics = false;
  bool _lyricsAutoFollow = true;
  Timer? _lyricsFollowTimer;
  int _lastFollowedLyricIndex = -1;
  final ScrollController _lyricsScrollController = ScrollController();
  final Map<int, GlobalKey> _lyricLineKeys = <int, GlobalKey>{};

  // Playback range scroll controller.
  final ScrollController _rangeScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _sheetController = AnimationController(
      vsync: this,
      duration: SuginaMotion.playerOpen,
      reverseDuration: SuginaMotion.playerClose,
      value: widget.isOpen ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(FullPlayerDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOpen != oldWidget.isOpen) {
      final bool reduced = SuginaMotion.isReduced(context);
      _sheetController.duration =
          reduced ? Duration.zero : SuginaMotion.playerOpen;
      _sheetController.reverseDuration =
          reduced ? Duration.zero : SuginaMotion.playerClose;
      if (widget.isOpen) {
        _dragOffsetY = 0;
        _view = PlayerAuxView.cover;
        _scrubPreviewMs = null;
        _resetLyricsAutoFollow();
        unawaited(_sheetController.forward());
      } else {
        _lyricsFollowTimer?.cancel();
        _lyricsFollowTimer = null;
        unawaited(_sheetController.reverse());
      }
    }
  }

  @override
  void dispose() {
    _lyricsFollowTimer?.cancel();
    _lyricsFollowTimer = null;
    _sheetController.dispose();
    _lyricsScrollController.dispose();
    _rangeScrollController.dispose();
    super.dispose();
  }

  void _resetLyricsAutoFollow() {
    _lyricsFollowTimer?.cancel();
    _lyricsFollowTimer = null;
    _lyricsAutoFollow = true;
    _lastFollowedLyricIndex = -1;
  }

  void _pauseLyricsAutoFollowForManualScroll() {
    _lyricsAutoFollow = false;
    _lyricsFollowTimer?.cancel();
    _lyricsFollowTimer = Timer(widget.lyricsAutoFollowPauseDuration, () {
      if (!mounted) return;
      _lyricsAutoFollow = true;
      if (_view == PlayerAuxView.lyrics) {
        final PlaybackUiState state = _currentPlaybackState();
        final ParsedLyrics? parsed = _resolvedLyrics?.parsed;
        if (parsed != null && parsed.isSynced) {
          final int activeIndex = parsed.activeLineIndexAt(state.positionMs);
          if (activeIndex >= 0) {
            _scrollToLyricLine(activeIndex);
          }
        }
      }
    });
  }

  void _scrollToLyricLine(int index) {
    final GlobalKey? lineKey = _lyricLineKeys[index];
    final BuildContext? lineCtx = lineKey?.currentContext;
    if (lineCtx == null) {
      return;
    }
    final Duration duration = SuginaMotion.isReduced(context)
        ? Duration.zero
        : const Duration(milliseconds: 320);
    unawaited(
      Scrollable.ensureVisible(
        lineCtx,
        alignment: 0.34,
        duration: duration,
        curve: SuginaMotion.curve,
      ),
    );
  }

  void _ensureLyricsLoaded(TrackWithFile? track, {bool forceReload = false}) {
    if (track == null) {
      if (_loadedLyricsTrackId != null) {
        _loadedLyricsTrackId = null;
        _resolvedLyrics = null;
        _loadingLyrics = false;
        _lyricLineKeys.clear();
      }
      return;
    }
    final String trackId = track.track.trackId;
    if (!forceReload && _loadedLyricsTrackId == trackId) {
      return;
    }
    _loadedLyricsTrackId = trackId;
    _loadingLyrics = true;
    _lyricLineKeys.clear();
    _resetLyricsAutoFollow();

    final AppServices services = ref.read(appServicesProvider);
    unawaited(
      services.lyricsService.loadLyricsForTrack(track).then((ResolvedLyrics r) {
        if (!mounted || _loadedLyricsTrackId != trackId) {
          return;
        }
        setState(() {
          _resolvedLyrics = r;
          _loadingLyrics = false;
        });
      }).catchError((Object e) {
        if (!mounted || _loadedLyricsTrackId != trackId) {
          return;
        }
        setState(() {
          _resolvedLyrics = ResolvedLyrics(
            source: LyricsSourceKind.none,
            error: '读取歌词失败：$e',
          );
          _loadingLyrics = false;
        });
      }),
    );
  }

  Future<void> _importManualLyrics(TrackWithFile track) async {
    final AppServices services = ref.read(appServicesProvider);
    final ManualLyricImportResult result =
        await services.lyricsService.importManualLyricForTrack(
      track.track.trackId,
    );
    if (!mounted || result.cancelled) {
      return;
    }
    if (!result.success) {
      showToast(ref, result.error ?? '歌词导入失败');
      return;
    }
    if (result.resolvedLyrics != null) {
      setState(() {
        _loadedLyricsTrackId = track.track.trackId;
        _resolvedLyrics = result.resolvedLyrics;
        _loadingLyrics = false;
        _lyricLineKeys.clear();
        _resetLyricsAutoFollow();
      });
      if (result.resolvedLyrics!.hasError) {
        showToast(ref, '歌词无法读取，请重新选择文件');
      } else {
        showToast(ref, '已导入歌词');
      }
    } else {
      _ensureLyricsLoaded(track, forceReload: true);
    }
  }

  Future<void> _removeManualLyrics(TrackWithFile track) async {
    final AppServices services = ref.read(appServicesProvider);
    final bool removed = await services.lyricsService.removeManualLyricForTrack(
      track.track.trackId,
    );
    if (!mounted) return;
    if (removed) {
      showToast(ref, '已移除手动导入歌词');
      _ensureLyricsLoaded(track, forceReload: true);
    }
  }

  void _selectView(PlayerAuxView target) {
    final PlayerAuxView next =
        (target != PlayerAuxView.cover && _view == target)
            ? PlayerAuxView.cover
            : target;
    if (_view == next) {
      return;
    }
    setState(() {
      _view = next;
    });
    if (next == PlayerAuxView.lyrics) {
      _resetLyricsAutoFollow();
      _ensureLyricsLoaded(_currentPlaybackState().currentTrack);
    } else if (next == PlayerAuxView.range) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_rangeScrollController.hasClients) return;
        final PlaybackUiState state = _currentPlaybackState();
        final int? currentPos = state.currentPosition;
        if (currentPos == null || state.contextItems.isEmpty) return;
        final int idx = state.contextItems.indexWhere(
          (PlaybackContextEntry e) => e.position == currentPos,
        );
        if (idx <= 0) return;
        final double estimatedOffset = math.max(0.0, idx * 63.0 - 140.0);
        final double maxExtent =
            _rangeScrollController.position.maxScrollExtent;
        _rangeScrollController.jumpTo(estimatedOffset.clamp(0.0, maxExtent));
      });
    }
  }

  PlaybackUiState _currentPlaybackState() {
    return ref.read(playbackUiStateProvider).asData?.value ??
        ref.read(appServicesProvider).playbackController.currentState;
  }

  void _handleDismissDragUpdate(DragUpdateDetails details) {
    final double delta = details.primaryDelta ?? 0;
    setState(() {
      _dragOffsetY = math.max(0.0, _dragOffsetY + delta);
    });
  }

  void _handleDismissDragEnd(DragEndDetails details) {
    final double velocity = details.primaryVelocity ?? 0;
    if (_dragOffsetY > 85.0 || velocity > 650.0) {
      setState(() {
        _dragOffsetY = 0;
      });
      widget.onClose();
    } else {
      setState(() {
        _dragOffsetY = 0;
      });
    }
  }

  void _handleDismissDragCancel() {
    if (_dragOffsetY != 0) {
      setState(() {
        _dragOffsetY = 0;
      });
    }
  }

  Future<void> _showLyricOptionsMenu(
    BuildContext btnContext,
    TrackWithFile track,
  ) async {
    final RenderObject? ro = btnContext.findRenderObject();
    final Rect anchor = (ro is RenderBox && ro.hasSize)
        ? (ro.localToGlobal(Offset.zero) & ro.size)
        : Rect.zero;
    final bool hasManual =
        _resolvedLyrics?.source == LyricsSourceKind.manualImported;

    await showSuginaAnchorMenu(
      context,
      anchorRect: anchor,
      items: <SuginaMenuItem>[
        SuginaMenuItem(
          icon: FideluneIconId.folder,
          label: '导入歌词',
          onTap: () => unawaited(_importManualLyrics(track)),
        ),
        if (hasManual)
          SuginaMenuItem(
            icon: FideluneIconId.trash,
            label: '移除手动导入歌词',
            isDestructive: true,
            onTap: () => unawaited(_removeManualLyrics(track)),
          ),
      ],
    );
  }

  Future<void> _openTrackMenu(
    BuildContext btnContext,
    TrackWithFile track,
    bool isFavorited,
  ) async {
    final RenderObject? ro = btnContext.findRenderObject();
    final Rect anchor = (ro is RenderBox && ro.hasSize)
        ? (ro.localToGlobal(Offset.zero) & ro.size)
        : Rect.zero;

    if (widget.onOpenTrackMenu != null) {
      widget.onOpenTrackMenu!(btnContext, track, anchor);
      return;
    }

    await showTrackContextMenu(
      context,
      ref,
      trackWithFile: track,
      anchorRect: anchor,
      isFavoritedOverride: isFavorited,
      onOpenAlbum: widget.navigationHooks.onGoToAlbum == null
          ? null
          : (String albumId) {
              widget.onClose();
              widget.navigationHooks.onGoToAlbum!(albumId);
            },
      onOpenTrackInfo: widget.navigationHooks.onOpenTrackInfo == null
          ? null
          : (TrackWithFile t) {
              widget.onClose();
              widget.navigationHooks.onOpenTrackInfo!(t);
            },
      onOpenFileManagement: widget.navigationHooks.onOpenFileManagement == null
          ? null
          : (TrackWithFile t) {
              widget.onClose();
              widget.navigationHooks.onOpenFileManagement!(t);
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;

    if (_view == PlayerAuxView.lyrics && widget.isOpen) {
      _ensureLyricsLoaded(playbackState.currentTrack);
    }

    return AnimatedBuilder(
      animation: _sheetController,
      builder: (BuildContext context, Widget? child) {
        if (_sheetController.isDismissed && !widget.isOpen) {
          return const SizedBox.shrink();
        }
        final double slideProgress = SuginaMotion.curve.transform(
          _sheetController.value,
        );
        final double height = MediaQuery.sizeOf(context).height;
        final double translateY = (1.0 - slideProgress) * height + _dragOffsetY;

        return IgnorePointer(
          ignoring: !widget.isOpen && _sheetController.status != AnimationStatus.forward,
          child: Transform.translate(
            offset: Offset(0, translateY),
            child: child,
          ),
        );
      },
      child: _buildSheetSurface(context, playbackState),
    );
  }

  Widget _buildSheetSurface(
    BuildContext context,
    PlaybackUiState playbackState,
  ) {
    final SuginaColors colors = context.sugina;
    final bool isDark = context.isDark;
    final Size viewport = MediaQuery.sizeOf(context);
    final EdgeInsets padding = MediaQuery.paddingOf(context);
    final bool compactHeight = viewport.height <= 700;
    final bool showControls =
        _view == PlayerAuxView.cover || _view == PlayerAuxView.lyrics;
    final TrackWithFile? currentTrack = playbackState.currentTrack;

    return Material(
      key: const Key('full_player_drawer'),
      color: Colors.transparent,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          _FullPlayerBackdrop(
            view: _view,
            isDark: isDark,
            colors: colors,
          ),
          SafeArea(
            top: true,
            bottom: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: math.max(12.0, padding.bottom)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // Grab handle + draggable header dismiss zone
                  GestureDetector(
                    onVerticalDragUpdate: _handleDismissDragUpdate,
                    onVerticalDragEnd: _handleDismissDragEnd,
                    onVerticalDragCancel: _handleDismissDragCancel,
                    behavior: HitTestBehavior.opaque,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 2),
                          child: Center(
                            child: Container(
                              width: 42,
                              height: 5,
                              decoration: BoxDecoration(
                                color: colors.playerDye.withValues(alpha: 0.52),
                                borderRadius: const BorderRadius.all(
                                  Radius.circular(5),
                                ),
                              ),
                            ),
                          ),
                        ),
                        _buildHeader(context, colors, currentTrack),
                      ],
                    ),
                  ),
                  // Stage body
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: SuginaMotion.durationOf(
                        context,
                        SuginaMotion.standard,
                      ),
                      switchInCurve: SuginaMotion.curve,
                      switchOutCurve: SuginaMotion.curve,
                      child: KeyedSubtree(
                        key: ValueKey<PlayerAuxView>(_view),
                        child: _buildStageView(
                          context,
                          playbackState,
                          compactHeight: compactHeight,
                          viewportWidth: viewport.width,
                        ),
                      ),
                    ),
                  ),
                  // Seek + Transport controls (Views 0 & 1 only, NO volume slider)
                  if (showControls)
                    _buildControls(
                      context,
                      playbackState,
                      compactHeight: compactHeight,
                    ),
                  // Persistent bottom aux bar (lyrics / device / range)
                  _buildAuxBar(
                    context,
                    colors,
                    compactHeight: compactHeight,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    SuginaColors colors,
    TrackWithFile? currentTrack,
  ) {
    final bool isCover = _view == PlayerAuxView.cover;
    final String trackTitle =
        (currentTrack?.track.titleRaw.trim().isNotEmpty ?? false)
            ? currentTrack!.track.titleRaw.trim()
            : 'Fidelune';

    Widget centerTitle;
    switch (_view) {
      case PlayerAuxView.cover:
        centerTitle = Text(
          'Fidelune',
          textAlign: TextAlign.center,
          style: SuginaTypography.playerWordmark.copyWith(
            color: colors.playerDye,
            shadows: <Shadow>[
              Shadow(
                color: colors.playerMainBg,
                blurRadius: 5,
              ),
            ],
          ),
        );
      case PlayerAuxView.lyrics:
        centerTitle = Text(
          trackTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: SuginaTypography.subhead.copyWith(
            color: colors.text,
            shadows: <Shadow>[
              Shadow(
                color: colors.playerBg,
                blurRadius: 10,
              ),
            ],
          ),
        );
      case PlayerAuxView.device:
        centerTitle = Text(
          '输出设备',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: SuginaTypography.subhead.copyWith(color: colors.text),
        );
      case PlayerAuxView.range:
        centerTitle = Text(
          '当前播放范围',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: SuginaTypography.subhead.copyWith(color: colors.text),
        );
    }

    return SizedBox(
      height: 50,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Align(
              alignment: Alignment.centerLeft,
              child: Semantics(
                button: true,
                label: isCover ? '收起播放页' : '返回播放主视图',
                child: GestureDetector(
                  key: const Key('full_player_header_leading_button'),
                  onTap: isCover
                      ? widget.onClose
                      : () => _selectView(PlayerAuxView.cover),
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: FideluneIcon(
                        isCover ? FideluneIconId.down : FideluneIconId.back,
                        size: 22,
                        color: colors.ink,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 56),
              child: centerTitle,
            ),
            if (_view == PlayerAuxView.lyrics && currentTrack != null)
              Align(
                alignment: Alignment.centerRight,
                child: Builder(
                  builder: (BuildContext btnContext) {
                    return Semantics(
                      button: true,
                      label: '歌词选项',
                      child: GestureDetector(
                        key: const Key('full_player_lyrics_menu_button'),
                        onTap: () => unawaited(
                          _showLyricOptionsMenu(btnContext, currentTrack),
                        ),
                        behavior: HitTestBehavior.opaque,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: FideluneIcon(
                              FideluneIconId.more,
                              size: 22,
                              color: colors.ink,
                            ),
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
    );
  }

  Widget _buildStageView(
    BuildContext context,
    PlaybackUiState playbackState, {
    required bool compactHeight,
    required double viewportWidth,
  }) {
    switch (_view) {
      case PlayerAuxView.cover:
        return _buildCoverView(
          context,
          playbackState,
          compactHeight: compactHeight,
          viewportWidth: viewportWidth,
        );
      case PlayerAuxView.lyrics:
        return _buildLyricsView(
          context,
          playbackState,
          viewportWidth: viewportWidth,
        );
      case PlayerAuxView.device:
        return _buildOutputDeviceView(context, playbackState);
      case PlayerAuxView.range:
        return _buildPlaybackRangeView(context, playbackState);
    }
  }

  // ---------------------------------------------------------------------------
  // View 0: Main Cover View
  // ---------------------------------------------------------------------------

  Widget _buildCoverView(
    BuildContext context,
    PlaybackUiState playbackState, {
    required bool compactHeight,
    required double viewportWidth,
  }) {
    final SuginaColors colors = context.sugina;
    final TrackWithFile? currentTrack = playbackState.currentTrack;

    if (currentTrack == null) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: viewportWidth * 0.07),
        child: Center(
          child: SuginaEmptyState(
            icon: FideluneIconId.music,
            title: playbackState.hasBanSkipAnchor ? '当前播放已停止' : '暂无正在播放的曲目',
            message: playbackState.hasBanSkipAnchor
                ? '原专辑已从曲库移除，可从下方播放范围选择其他曲目，或继续上次播放范围。'
                : '从曲库、发现或音源选择一首曲目开始聆听。',
            actionLabel: playbackState.hasBanSkipAnchor ? '继续播放' : null,
            onAction: playbackState.hasBanSkipAnchor
                ? () => unawaited(
                      ref
                          .read(appServicesProvider)
                          .playbackController
                          .continueFromBanAnchor(),
                    )
                : null,
            showFeathersBackdrop: false,
          ),
        ),
      );
    }

    final String trackId = currentTrack.track.trackId;
    final bool isFavorited =
        ref.watch(trackFavoritedProvider(trackId)).asData?.value ??
            currentTrack.isFavorited;
    final String title = currentTrack.track.titleRaw.trim().isNotEmpty
        ? currentTrack.track.titleRaw.trim()
        : '未知曲目';
    final String artist = currentTrack.track.artistRaw.trim().isNotEmpty
        ? currentTrack.track.artistRaw.trim()
        : '未知艺术家';
    final String? artworkSha =
        currentTrack.track.artworkSha256 ?? currentTrack.file.artworkSha256;

    final SuginaAudioQuality? badgeQuality = _resolveAudioBadgeQuality(
      currentTrack.track.audioBadge,
    );
    final String? losslessSpecLabel = _formatLosslessSpecLabel(currentTrack);

    final double titleFontSize = compactHeight
        ? 18.0
        : (viewportWidth * 0.058).clamp(19.0, 24.0);
    final double coverScale = playbackState.isPlaying ? 1.0 : 0.87;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: viewportWidth * 0.07),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: GestureDetector(
              onVerticalDragUpdate: _handleDismissDragUpdate,
              onVerticalDragEnd: _handleDismissDragEnd,
              onVerticalDragCancel: _handleDismissDragCancel,
              behavior: HitTestBehavior.translucent,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  final double side = math.min(
                    constraints.maxWidth * 0.99,
                    constraints.maxHeight * 0.94,
                  );
                  return Center(
                    child: Semantics(
                      button: true,
                      label: '放大查看专辑封面',
                      child: GestureDetector(
                        key: const Key('full_player_cover_artwork'),
                        onTap: () => unawaited(
                          showFullscreenArtworkZoom(
                            context,
                            artworkSha256: artworkSha,
                            sourceRelPath: currentTrack.file.sourceUri,
                            title: title,
                          ),
                        ),
                        child: AnimatedScale(
                          scale: coverScale,
                          duration: SuginaMotion.durationOf(
                            context,
                            SuginaMotion.lyricFade,
                          ),
                          curve: SuginaMotion.curve,
                          child: FideluneArtwork(
                            artworkSha256: artworkSha,
                            sourceRelPath: currentTrack.file.sourceUri,
                            bucket: ArtworkCacheBucket.detail1200,
                            size: side.clamp(120.0, 420.0),
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.heroCover),
                            ),
                            boxShadow: kSuginaHeroCoverShadow,
                            seedTitle: title,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          SizedBox(height: compactHeight ? 8 : 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.sectionTitle.copyWith(
                        fontSize: titleFontSize,
                        height: 1.25,
                        letterSpacing: 0.4,
                        color: colors.text,
                        shadows: <Shadow>[
                          Shadow(
                            color: colors.playerMainBg,
                            blurRadius: 5,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.cardTitle.copyWith(
                        fontSize: compactHeight ? 14 : 16,
                        fontWeight: FontWeight.w500,
                        height: 1.35,
                        color: colors.playerDye,
                      ),
                    ),
                    if (badgeQuality != null ||
                        losslessSpecLabel != null) ...<Widget>[
                      const SizedBox(height: 5),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (badgeQuality != null) ...<Widget>[
                            SuginaAudioBadge(quality: badgeQuality),
                            if (losslessSpecLabel != null)
                              const SizedBox(width: 7),
                          ],
                          if (losslessSpecLabel != null)
                            Flexible(
                              child: Text(
                                losslessSpecLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SuginaTypography.small.copyWith(
                                  fontSize: 12.5,
                                  color: colors.playerMut,
                                  fontFeatures: const <FontFeature>[
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              SuginaPulseStarButton(
                key: const Key('full_player_star_button'),
                isFavorited: isFavorited,
                activeColor: colors.star,
                inactiveColor: colors.ink,
                iconSize: 22,
                hitSize: 44,
                onTap: () => unawaited(
                  ref
                      .read(appServicesProvider)
                      .libraryService
                      .toggleTrackFavorite(trackId),
                ),
              ),
              Builder(
                builder: (BuildContext btnContext) {
                  return Semantics(
                    button: true,
                    label: '曲目更多操作',
                    child: GestureDetector(
                      key: const Key('full_player_more_button'),
                      onTap: () => unawaited(
                        _openTrackMenu(btnContext, currentTrack, isFavorited),
                      ),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.more,
                            size: 22,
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
          SizedBox(height: compactHeight ? 6 : 12),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // View 1: Immersive Lyrics View
  // ---------------------------------------------------------------------------

  Widget _buildLyricsView(
    BuildContext context,
    PlaybackUiState playbackState, {
    required double viewportWidth,
  }) {
    final SuginaColors colors = context.sugina;
    final TrackWithFile? currentTrack = playbackState.currentTrack;

    if (currentTrack == null) {
      return const Center(
        child: SuginaEmptyState(
          icon: FideluneIconId.lyrics,
          title: '暂无歌词',
          showFeathersBackdrop: false,
        ),
      );
    }

    if (_loadingLyrics && _resolvedLyrics == null) {
      return Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: colors.playerDye,
          ),
        ),
      );
    }

    final ResolvedLyrics? resolved = _resolvedLyrics;
    if (resolved != null && resolved.hasError) {
      return Center(
        child: SuginaEmptyState(
          key: const Key('lyrics_error_state'),
          icon: FideluneIconId.lyrics,
          title: '歌词无法读取',
          message: resolved.error ?? '无法识别歌词编码或读取文件，请重新选择可读取的 LRC 或纯文本文件。',
          actionLabel: '重新选择文件',
          onAction: () => unawaited(_importManualLyrics(currentTrack)),
          showFeathersBackdrop: false,
        ),
      );
    }

    final ParsedLyrics? parsed = resolved?.parsed;
    if (resolved == null || parsed == null || parsed.isEmpty) {
      return Center(
        child: SuginaEmptyState(
          key: const Key('lyrics_empty_state'),
          icon: FideluneIconId.lyrics,
          title: '暂无歌词',
          message: '可自动读取内嵌或同目录同名 .lrc / .txt 歌词，也可手动导入。',
          actionLabel: '导入歌词',
          onAction: () => unawaited(_importManualLyrics(currentTrack)),
          showFeathersBackdrop: false,
        ),
      );
    }

    final bool isSynced = parsed.isSynced;
    final int activeIndex = isSynced
        ? parsed.activeLineIndexAt(playbackState.positionMs)
        : -1;

    if (isSynced &&
        _lyricsAutoFollow &&
        activeIndex >= 0 &&
        activeIndex != _lastFollowedLyricIndex) {
      _lastFollowedLyricIndex = activeIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _view == PlayerAuxView.lyrics && _lyricsAutoFollow) {
          _scrollToLyricLine(activeIndex);
        }
      });
    }

    final double verseSize =
        isSynced ? (viewportWidth * 0.062).clamp(21.0, 26.0) : 21.0;

    return Listener(
      onPointerDown: (_) => _pauseLyricsAutoFollowForManualScroll(),
      onPointerSignal: (PointerSignalEvent event) {
        if (event is PointerScrollEvent) {
          _pauseLyricsAutoFollowForManualScroll();
        }
      },
      child: NotificationListener<ScrollStartNotification>(
        onNotification: (ScrollStartNotification notification) {
          if (notification.dragDetails != null) {
            _pauseLyricsAutoFollowForManualScroll();
          }
          return false;
        },
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (Rect bounds) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              Colors.transparent,
              Colors.black,
              Colors.black,
              Colors.transparent,
            ],
            stops: <double>[0.0, 0.14, 0.84, 1.0],
          ).createShader(bounds),
          child: SingleChildScrollView(
            key: const Key('lyrics_scroll_view'),
            controller: _lyricsScrollController,
            padding: EdgeInsets.fromLTRB(
              viewportWidth * 0.07,
              72,
              viewportWidth * 0.07,
              112,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: List<Widget>.generate(parsed.lines.length, (int i) {
                final LyricLine line = parsed.lines[i];
                final bool isActive = isSynced && i == activeIndex;
                final GlobalKey lineKey =
                    _lyricLineKeys.putIfAbsent(i, GlobalKey.new);

                return _LyricVerseTile(
                  key: lineKey,
                  line: line,
                  isSynced: isSynced,
                  isActive: isActive,
                  fontSize: verseSize,
                  colors: colors,
                  onTapSeek: isSynced && line.timestampMs != null
                      ? () {
                          _resetLyricsAutoFollow();
                          _lastFollowedLyricIndex = i;
                          unawaited(
                            ref
                                .read(appServicesProvider)
                                .playbackController
                                .seek(line.timestampMs!),
                          );
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _scrollToLyricLine(i);
                          });
                        }
                      : null,
                );
              }),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // View 2: Output Device View
  // ---------------------------------------------------------------------------

  Widget _buildOutputDeviceView(
    BuildContext context,
    PlaybackUiState playbackState,
  ) {
    final SuginaColors colors = context.sugina;
    final OutputRouteInfo route = playbackState.route;
    final OutputMismatchWarning? warning = playbackState.mismatchWarning;
    final bool isBuiltIn =
        route.routeKind == OutputRouteKindCode.builtInSpeaker ||
            route.routeKind == OutputRouteKindCode.builtInReceiver;
    final String displayName = _formatRouteDisplayName(route);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          if (warning != null) ...<Widget>[
            _OutputMismatchWarningBanner(
              warning: warning,
              colors: colors,
            ),
            const SizedBox(height: 22),
          ],
          FideluneIcon(
            isBuiltIn ? FideluneIconId.phone : FideluneIconId.device,
            size: 62,
            color: colors.tone,
          ),
          const SizedBox(height: 16),
          Text(
            displayName,
            key: const Key('output_device_name'),
            textAlign: TextAlign.center,
            style: SuginaTypography.sectionTitle.copyWith(
              color: colors.text,
            ),
          ),
          const SizedBox(height: 22),
          Semantics(
            button: true,
            label: '选择输出设备',
            child: GestureDetector(
              key: const Key('choose_output_device_button'),
              onTap: () => unawaited(
                ref
                    .read(appServicesProvider)
                    .playbackController
                    .presentSystemOutputPicker(),
              ),
              behavior: HitTestBehavior.opaque,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 46, minWidth: 152),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: colors.cardstockGradient,
                    borderRadius: const BorderRadius.all(Radius.circular(9)),
                    border: Border.all(color: colors.line, width: 1),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: colors.shadow,
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 11,
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        '选择输出设备',
                        style: SuginaTypography.body.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: colors.ink,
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

  // ---------------------------------------------------------------------------
  // View 3: Current Playback Range View (strictly non-reorderable)
  // ---------------------------------------------------------------------------

  Widget _buildPlaybackRangeView(
    BuildContext context,
    PlaybackUiState playbackState,
  ) {
    final SuginaColors colors = context.sugina;
    final List<PlaybackContextEntry> items = playbackState.contextItems;
    final String contextTitle =
        (playbackState.contextTitle?.trim().isNotEmpty ?? false)
            ? playbackState.contextTitle!.trim()
            : '当前播放范围';
    final List<String> subtitleParts = <String>[
      if (playbackState.contextSubtitle != null &&
          playbackState.contextSubtitle!.trim().isNotEmpty)
        playbackState.contextSubtitle!.trim(),
      '${items.length} 首',
      _playModeLabel(playbackState.playMode),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            contextTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SuginaTypography.sectionTitle.copyWith(
              fontSize: 21,
              color: colors.text,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitleParts.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SuginaTypography.small.copyWith(color: colors.playerMut),
          ),
          const SizedBox(height: 12),
          _PlayModeBar(
            activeMode: playbackState.playMode,
            onSelectMode: (PlayMode mode) => unawaited(
              ref
                  .read(appServicesProvider)
                  .playbackController
                  .setPlayMode(mode),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: items.isEmpty
                ? const Center(
                    child: SuginaEmptyState(
                      icon: FideluneIconId.list,
                      title: '当前播放范围为空',
                      showFeathersBackdrop: false,
                    ),
                  )
                : ListView.separated(
                    key: const Key('playback_range_list'),
                    controller: _rangeScrollController,
                    padding: const EdgeInsets.only(bottom: 16),
                    itemCount: items.length,
                    separatorBuilder: (BuildContext context, int index) {
                      return Divider(
                        height: 1,
                        thickness: 1,
                        indent: 56,
                        color: colors.line,
                      );
                    },
                    itemBuilder: (BuildContext context, int index) {
                      final PlaybackContextEntry entry = items[index];
                      final bool isCurrent =
                          playbackState.currentPosition == entry.position &&
                              playbackState.currentTrack != null;
                      final TrackWithFile? twf = entry.track;
                      final String title =
                          (twf?.track.titleRaw.trim().isNotEmpty ?? false)
                              ? twf!.track.titleRaw.trim()
                              : '未知曲目';
                      final String artist =
                          (twf?.track.artistRaw.trim().isNotEmpty ?? false)
                              ? twf!.track.artistRaw.trim()
                              : '未知艺术家';
                      final String? artSha =
                          twf?.track.artworkSha256 ?? twf?.file.artworkSha256;
                      final String? unavailableReason =
                          entry.isPlayable ? null : _unavailableReason(twf);

                      return _RangeItemRow(
                        key: ValueKey<int>(entry.position),
                        title: title,
                        artist: artist,
                        artworkSha256: artSha,
                        sourceRelPath: twf?.file.sourceUri,
                        durationMs: twf?.track.durationMs,
                        unavailableReason: unavailableReason,
                        isCurrent: isCurrent,
                        isPlaying: playbackState.isPlaying,
                        isPlayable: entry.isPlayable,
                        onTap: entry.isPlayable
                            ? () => unawaited(
                                  ref
                                      .read(appServicesProvider)
                                      .playbackController
                                      .jumpToPosition(entry.position),
                                )
                            : null,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Shared Controls (Views 0 & 1): Diamond Slider + Tabular Timestamps + Transport
  // ---------------------------------------------------------------------------

  Widget _buildControls(
    BuildContext context,
    PlaybackUiState playbackState, {
    required bool compactHeight,
  }) {
    final SuginaColors colors = context.sugina;
    final double viewportHeight = MediaQuery.sizeOf(context).height;
    final int durationMs = math.max(0, playbackState.durationMs);
    final double displayedPositionMs = (_scrubPreviewMs ??
            playbackState.positionMs.toDouble())
        .clamp(0.0, durationMs > 0 ? durationMs.toDouble() : 0.0);
    final double progress =
        durationMs > 0 ? (displayedPositionMs / durationMs).clamp(0.0, 1.0) : 0;
    final int remainingMs = math.max(0, durationMs - displayedPositionMs.round());

    final double playBtnDiameter = compactHeight
        ? 49.0
        : (viewportHeight * 0.08).clamp(52.0, 70.0);
    final double playIconSize = compactHeight ? 24.0 : 30.0;
    final double transportHeight = compactHeight
        ? 61.0
        : (viewportHeight * 0.115).clamp(64.0, 108.0);
    final double horizontalInset = MediaQuery.sizeOf(context).width * 0.07;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalInset,
        compactHeight ? 2 : 6,
        horizontalInset,
        compactHeight ? 2 : 6,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SuginaDiamondSlider(
            key: const Key('full_player_seek_slider'),
            value: progress,
            enabled: playbackState.currentTrack != null && durationMs > 0,
            onChangeStart: (double ratio) {
              setState(() {
                _scrubPreviewMs = ratio * durationMs;
              });
            },
            onChanged: (double ratio) {
              setState(() {
                _scrubPreviewMs = ratio * durationMs;
              });
            },
            onChangeEnd: (double ratio) {
              final int targetMs = (ratio * durationMs).round();
              setState(() {
                _scrubPreviewMs = null;
              });
              unawaited(
                ref
                    .read(appServicesProvider)
                    .playbackController
                    .seek(targetMs),
              );
            },
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(
                formatTrackDurationMs(displayedPositionMs.round()),
                key: const Key('full_player_elapsed_time'),
                style: SuginaTypography.small.copyWith(
                  fontSize: compactHeight ? 12 : 13,
                  color: colors.playerMut,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
              Text(
                '−${formatTrackDurationMs(remainingMs)}',
                key: const Key('full_player_remaining_time'),
                style: SuginaTypography.small.copyWith(
                  fontSize: compactHeight ? 12 : 13,
                  color: colors.playerMut,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(
            height: transportHeight,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Semantics(
                  button: true,
                  label: '上一首',
                  child: GestureDetector(
                    key: const Key('full_player_prev_button'),
                    onTap: () => unawaited(
                      ref
                          .read(appServicesProvider)
                          .playbackController
                          .skipPrevious(),
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 56,
                      height: 56,
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.prev,
                          size: 28,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 28),
                Semantics(
                  button: true,
                  label: playbackState.isPlaying ? '暂停' : '播放',
                  child: GestureDetector(
                    key: const Key('full_player_play_pause_button'),
                    onTap: () => unawaited(
                      ref
                          .read(appServicesProvider)
                          .playbackController
                          .togglePlayPause(),
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      width: playBtnDiameter + 8,
                      height: playBtnDiameter + 8,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colors.playerMainBg,
                        border: Border.all(color: colors.thread, width: 1),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: colors.shadow,
                            blurRadius: 17,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: colors.ink,
                        ),
                        child: Center(
                          child: FideluneIcon(
                            playbackState.isPlaying
                                ? FideluneIconId.pause
                                : FideluneIconId.play,
                            size: playIconSize,
                            color: colors.ivory,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 28),
                Semantics(
                  button: true,
                  label: '下一首',
                  child: GestureDetector(
                    key: const Key('full_player_next_button'),
                    onTap: () => unawaited(
                      ref
                          .read(appServicesProvider)
                          .playbackController
                          .skipNext(),
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 56,
                      height: 56,
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.next,
                          size: 28,
                          color: colors.ink,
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
    );
  }

  // ---------------------------------------------------------------------------
  // Bottom Aux Bar (always visible across all 4 views)
  // ---------------------------------------------------------------------------

  Widget _buildAuxBar(
    BuildContext context,
    SuginaColors colors, {
    required bool compactHeight,
  }) {
    const List<({PlayerAuxView view, FideluneIconId icon, String label})>
        items = <({PlayerAuxView view, FideluneIconId icon, String label})>[
      (view: PlayerAuxView.lyrics, icon: FideluneIconId.lyrics, label: '歌词'),
      (view: PlayerAuxView.device, icon: FideluneIconId.device, label: '输出设备'),
      (view: PlayerAuxView.range, icon: FideluneIconId.list, label: '当前播放范围'),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (!compactHeight) const SuginaRuleDivider(horizontalInset: 28),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: compactHeight ? 2 : 6,
          ),
          child: Row(
            children: items.map((item) {
              final bool isActive = _view == item.view;
              return Expanded(
                child: Semantics(
                  button: true,
                  selected: isActive,
                  label: item.label,
                  child: GestureDetector(
                    key: Key('player_aux_${item.view.name}'),
                    onTap: () => _selectView(item.view),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      height: 46,
                      child: Stack(
                        alignment: Alignment.center,
                        children: <Widget>[
                          if (isActive)
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(13),
                                  ),
                                  gradient: RadialGradient(
                                    colors: <Color>[
                                      colors.tint,
                                      colors.tint.withValues(alpha: 0.0),
                                    ],
                                    stops: const <double>[0.0, 0.72],
                                  ),
                                ),
                              ),
                            ),
                          FideluneIcon(
                            item.icon,
                            size: 25,
                            color: isActive ? colors.playerDye : colors.tone,
                          ),
                          if (isActive)
                            Positioned(
                              bottom: 1,
                              child: Transform.rotate(
                                angle: math.pi / 4,
                                child: Container(
                                  width: 5,
                                  height: 5,
                                  color: colors.gold,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(growable: false),
          ),
        ),
      ],
    );
  }

  static SuginaAudioQuality? _resolveAudioBadgeQuality(String badge) {
    switch (badge) {
      case 'hi_res':
        return SuginaAudioQuality.hiRes;
      case 'cd':
        return SuginaAudioQuality.cd;
      default:
        return null;
    }
  }

  /// Formats lossless PCM specs (`24-Bit / 96 kHz` or `16-Bit / 44.1 kHz`).
  /// Returns `null` for lossy or unknown-spec tracks per `VISUAL_DESIGN_SYSTEM` B6.
  static String? _formatLosslessSpecLabel(TrackWithFile track) {
    final PhysicalFileRow file = track.file;
    if (!file.isLossless || file.isDsd || file.sampleRate <= 0) {
      return null;
    }
    final double khz = file.sampleRate / 1000.0;
    final String khzStr = (file.sampleRate % 1000 == 0)
        ? '${file.sampleRate ~/ 1000} kHz'
        : '${khz.toStringAsFixed(1)} kHz';
    final int? bitDepth = file.bitDepth;
    if (bitDepth != null && bitDepth > 0) {
      return '$bitDepth-Bit / $khzStr';
    }
    return khzStr;
  }

  static String _formatRouteDisplayName(OutputRouteInfo route) {
    final String raw = route.deviceName.trim();
    if (raw.isEmpty || raw == 'Built-in Speaker') {
      return 'iPhone 扬声器';
    }
    return raw;
  }

  static String _playModeLabel(PlayMode mode) {
    switch (mode) {
      case PlayMode.sequential:
        return '顺序播放';
      case PlayMode.shuffle:
        return '随机播放';
      case PlayMode.repeatAll:
        return '列表循环';
      case PlayMode.repeatOne:
        return '单曲循环';
    }
  }

  static String _unavailableReason(TrackWithFile? track) {
    if (track == null) return '不可播放';
    if (track.file.status == 'missing_file') return '原始文件缺失';
    if (track.nativeAlbumStatus == 'removed_from_library' ||
        track.track.status == 'removed_from_library') {
      return '已从曲库移除';
    }
    return '暂不可播';
  }
}

/// Custom Sugina V3.2 progress slider:
/// - 4px rounded track (`colors.playerDye` elapsed, `colors.line` remaining)
/// - 12x12 rotated 45° diamond thumb with `colors.playerMainBg` + `colors.thread`
///   double ring, scaling `1.3x` while dragging.
class SuginaDiamondSlider extends StatefulWidget {
  const SuginaDiamondSlider({
    required this.value,
    super.key,
    this.enabled = true,
    this.onChangeStart,
    this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final bool enabled;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<SuginaDiamondSlider> createState() => _SuginaDiamondSliderState();
}

class _SuginaDiamondSliderState extends State<SuginaDiamondSlider> {
  bool _dragging = false;

  double _ratioForDx(double dx, double width) {
    if (width <= 0) return 0;
    return (dx / width).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double clamped = widget.value.clamp(0.0, 1.0);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double totalWidth = constraints.maxWidth;
        const double horizontalPad = 8.0;
        final double trackWidth = math.max(1.0, totalWidth - horizontalPad * 2);
        final double thumbCenterX = horizontalPad + trackWidth * clamped;

        return Semantics(
          slider: true,
          label: '播放进度',
          value: '${(clamped * 100).round()}%',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: !widget.enabled
                ? null
                : (TapDownDetails details) {
                    final double ratio = _ratioForDx(
                      details.localPosition.dx - horizontalPad,
                      trackWidth,
                    );
                    widget.onChangeStart?.call(ratio);
                    widget.onChanged?.call(ratio);
                    widget.onChangeEnd?.call(ratio);
                  },
            onHorizontalDragStart: !widget.enabled
                ? null
                : (DragStartDetails details) {
                    setState(() => _dragging = true);
                    final double ratio = _ratioForDx(
                      details.localPosition.dx - horizontalPad,
                      trackWidth,
                    );
                    widget.onChangeStart?.call(ratio);
                    widget.onChanged?.call(ratio);
                  },
            onHorizontalDragUpdate: !widget.enabled
                ? null
                : (DragUpdateDetails details) {
                    final double ratio = _ratioForDx(
                      details.localPosition.dx - horizontalPad,
                      trackWidth,
                    );
                    widget.onChanged?.call(ratio);
                  },
            onHorizontalDragEnd: !widget.enabled
                ? null
                : (_) {
                    setState(() => _dragging = false);
                    widget.onChangeEnd?.call(clamped);
                  },
            onHorizontalDragCancel: () {
              if (_dragging) {
                setState(() => _dragging = false);
                widget.onChangeEnd?.call(clamped);
              }
            },
            child: SizedBox(
              height: 38,
              width: double.infinity,
              child: Stack(
                alignment: Alignment.centerLeft,
                clipBehavior: Clip.none,
                children: <Widget>[
                  // Full track
                  Positioned(
                    left: horizontalPad,
                    right: horizontalPad,
                    child: ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(2)),
                      child: SizedBox(
                        height: 4,
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            ColoredBox(color: colors.line),
                            FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: clamped,
                              child: ColoredBox(color: colors.playerDye),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // 12x12 rotated 45° diamond thumb with double ring
                  Positioned(
                    left: thumbCenterX - 9,
                    child: AnimatedScale(
                      scale: _dragging ? 1.3 : 1.0,
                      duration: SuginaMotion.durationOf(
                        context,
                        const Duration(milliseconds: 140),
                      ),
                      curve: SuginaMotion.curve,
                      child: Transform.rotate(
                        angle: math.pi / 4,
                        child: Container(
                          width: 18,
                          height: 18,
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: colors.playerMainBg,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(4),
                            ),
                            border: Border.all(
                              color: colors.thread,
                              width: 1,
                            ),
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.playerDye,
                              borderRadius: const BorderRadius.all(
                                Radius.circular(2),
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
        );
      },
    );
  }
}

/// Atmospheric full-player backdrop matching `sugina.css` lines 293-319.
/// Strictly changes only by theme brightness and active view (never album color).
class _FullPlayerBackdrop extends StatelessWidget {
  const _FullPlayerBackdrop({
    required this.view,
    required this.isDark,
    required this.colors,
  });

  final PlayerAuxView view;
  final bool isDark;
  final SuginaColors colors;

  @override
  Widget build(BuildContext context) {
    final bool isCover = view == PlayerAuxView.cover;
    final bool isRange = view == PlayerAuxView.range;
    final bool isLyrics = view == PlayerAuxView.lyrics;

    return IgnorePointer(
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: colors.playerMistGradient(isMainArt: isCover),
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                image: DecorationImage(
                  image: AssetImage('assets/art/paper_grain.png'),
                  repeat: ImageRepeat.repeat,
                  alignment: Alignment.topLeft,
                ),
              ),
            ),
            if (isCover)
              Positioned.fill(
                bottom: MediaQuery.sizeOf(context).height * 0.27,
                child: Opacity(
                  opacity: isDark ? 0.92 : 0.68,
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (Rect bounds) => LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: isDark
                          ? const <Color>[
                              Color(0x77000000),
                              Colors.black,
                              Colors.black,
                              Color(0x99000000),
                              Colors.transparent,
                            ]
                          : const <Color>[
                              Colors.transparent,
                              Colors.black,
                              Color(0xDD000000),
                              Colors.transparent,
                            ],
                      stops: isDark
                          ? const <double>[0.0, 0.32, 0.58, 0.72, 0.98]
                          : const <double>[0.0, 0.31, 0.65, 0.99],
                    ).createShader(bounds),
                    child: Image.asset(
                      isDark
                          ? 'assets/art/crescent.webp'
                          : 'assets/art/feathers.jpg',
                      fit: BoxFit.cover,
                      alignment: isDark
                          ? const Alignment(0.72, 0.0)
                          : const Alignment(0.0, 0.16),
                    ),
                  ),
                ),
              )
            else if (isDark)
              Positioned.fill(
                child: Opacity(
                  opacity: isRange ? 0.43 : (isLyrics ? 0.60 : 0.82),
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (Rect bounds) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.transparent,
                        Colors.black,
                        Colors.black,
                        Colors.transparent,
                      ],
                      stops: <double>[0.0, 0.27, 0.61, 0.95],
                    ).createShader(bounds),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        Image.asset(
                          'assets/art/fireflies.webp',
                          fit: BoxFit.cover,
                          alignment: Alignment.centerRight,
                        ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: <Color>[
                                Color(0x6B132037),
                                Colors.transparent,
                              ],
                              stops: <double>[0.0, 0.9],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              Positioned.fill(
                child: Opacity(
                  opacity: isRange ? 0.26 : 0.41,
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (Rect bounds) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.transparent,
                        Colors.black,
                        Colors.black,
                        Colors.transparent,
                      ],
                      stops: <double>[0.15, 0.31, 0.69, 0.85],
                    ).createShader(bounds),
                    child: Image.asset(
                      'assets/art/feathers.jpg',
                      fit: BoxFit.cover,
                      alignment: const Alignment(-0.16, 0.0),
                      color: colors.playerBg.withValues(alpha: 0.25),
                      colorBlendMode: BlendMode.multiply,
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

class _LyricVerseTile extends StatelessWidget {
  const _LyricVerseTile({
    required this.line,
    required this.isSynced,
    required this.isActive,
    required this.fontSize,
    required this.colors,
    super.key,
    this.onTapSeek,
  });

  final LyricLine line;
  final bool isSynced;
  final bool isActive;
  final double fontSize;
  final SuginaColors colors;
  final VoidCallback? onTapSeek;

  @override
  Widget build(BuildContext context) {
    final String mainText = line.text.trim();
    if (mainText.isEmpty && line.translations.isEmpty) {
      return const SizedBox(height: 18);
    }

    final double targetOpacity = (!isSynced || isActive) ? 1.0 : 0.64;
    final TextStyle mainStyle = (isActive
            ? SuginaTypography.lyricLive
            : SuginaTypography.lyricLine)
        .copyWith(
      fontSize: fontSize,
      height: 1.56,
      color: isActive ? colors.playerDye : colors.text,
      shadows: isActive
          ? <Shadow>[
              Shadow(color: colors.playerBg, blurRadius: 10),
            ]
          : null,
    );

    final Widget content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: AnimatedOpacity(
        duration: SuginaMotion.durationOf(context, SuginaMotion.lyricFade),
        curve: SuginaMotion.curve,
        opacity: targetOpacity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  if (isActive)
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: const EdgeInsets.only(
                          left: 2,
                          right: 11,
                          bottom: 3,
                        ),
                        child: Transform.rotate(
                          angle: math.pi / 4,
                          child: Container(
                            width: 8,
                            height: 8,
                            color: colors.gold,
                          ),
                        ),
                      ),
                    ),
                  TextSpan(text: mainText, style: mainStyle),
                ],
              ),
            ),
            for (final String translation in line.translations)
              if (translation.trim().isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(
                    top: 4,
                    left: isActive ? 21 : 0,
                  ),
                  child: Text(
                    translation.trim(),
                    style: SuginaTypography.lyricLine.copyWith(
                      fontSize: (fontSize * 0.72).clamp(15.0, 18.0),
                      height: 1.48,
                      color: isActive ? colors.playerDye : colors.playerMut,
                    ),
                  ),
                ),
          ],
        ),
      ),
    );

    if (onTapSeek == null) {
      return content;
    }

    return GestureDetector(
      onTap: onTapSeek,
      behavior: HitTestBehavior.opaque,
      child: content,
    );
  }
}

class _OutputMismatchWarningBanner extends StatelessWidget {
  const _OutputMismatchWarningBanner({
    required this.warning,
    required this.colors,
  });

  final OutputMismatchWarning warning;
  final SuginaColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('output_mismatch_warning_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.glass,
        borderRadius: const BorderRadius.all(Radius.circular(10)),
        border: Border.all(color: colors.gold, width: 1),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: colors.shadow,
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: FideluneIcon(
              FideluneIconId.warning,
              size: 20,
              color: colors.gold,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '输出保护已暂停播放',
                  style: SuginaTypography.cardTitle.copyWith(
                    fontSize: 14,
                    color: colors.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  warning.detail,
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayModeBar extends StatelessWidget {
  const _PlayModeBar({
    required this.activeMode,
    required this.onSelectMode,
  });

  final PlayMode activeMode;
  final ValueChanged<PlayMode> onSelectMode;

  static const List<({PlayMode mode, FideluneIconId icon, String label})>
      _modes = <({PlayMode mode, FideluneIconId icon, String label})>[
    (mode: PlayMode.sequential, icon: FideluneIconId.sequence, label: '顺序播放'),
    (mode: PlayMode.shuffle, icon: FideluneIconId.shuffle, label: '随机播放'),
    (mode: PlayMode.repeatAll, icon: FideluneIconId.repeat, label: '列表循环'),
    (mode: PlayMode.repeatOne, icon: FideluneIconId.repeatOne, label: '单曲循环'),
  ];

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Row(
      children: _modes.map((item) {
        final bool selected = item.mode == activeMode;
        return Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: Semantics(
              button: true,
              selected: selected,
              label: item.label,
              child: GestureDetector(
                key: Key('play_mode_${item.mode.dbValue}'),
                onTap: () => onSelectMode(item.mode),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: SuginaMotion.durationOf(
                    context,
                    SuginaMotion.standard,
                  ),
                  height: 40,
                  decoration: BoxDecoration(
                    color: selected
                        ? colors.ink.withValues(alpha: 0.14)
                        : Colors.transparent,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.pill),
                    ),
                    border: selected
                        ? Border.all(
                            color: colors.thread.withValues(alpha: 0.65),
                            width: 1,
                          )
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: FideluneIcon(
                    item.icon,
                    size: 20,
                    color: selected ? colors.ink : colors.playerMut,
                  ),
                ),
              ),
            ),
          ),
        );
      }).toList(growable: false),
    );
  }
}

class _RangeItemRow extends StatelessWidget {
  const _RangeItemRow({
    required this.title,
    required this.artist,
    required this.isCurrent,
    required this.isPlaying,
    required this.isPlayable,
    super.key,
    this.artworkSha256,
    this.sourceRelPath,
    this.durationMs,
    this.unavailableReason,
    this.onTap,
  });

  final String title;
  final String artist;
  final String? artworkSha256;
  final String? sourceRelPath;
  final int? durationMs;
  final String? unavailableReason;
  final bool isCurrent;
  final bool isPlaying;
  final bool isPlayable;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;

    Widget row = Container(
      constraints: const BoxConstraints(minHeight: 60),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: isCurrent ? colors.tint : Colors.transparent,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
      ),
      child: Row(
        children: <Widget>[
          Stack(
            alignment: Alignment.center,
            children: <Widget>[
              FideluneArtwork(
                artworkSha256: artworkSha256,
                sourceRelPath: sourceRelPath,
                bucket: ArtworkCacheBucket.thumb512,
                size: 42,
                borderRadius: const BorderRadius.all(
                  Radius.circular(SuginaRadii.miniCover),
                ),
                showShadow: false,
                seedTitle: title,
              ),
              if (isCurrent)
                Container(
                  width: 42,
                  height: 42,
                  decoration: const BoxDecoration(
                    color: Color(0x78102235),
                    borderRadius: BorderRadius.all(
                      Radius.circular(SuginaRadii.miniCover),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: SuginaEqualizerBars(
                    isPlaying: isPlaying,
                    color: const Color(0xFFFFF8E9),
                    height: 15,
                    width: 16,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.body.copyWith(
                    fontSize: 15,
                    fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                    color: isCurrent ? colors.ink : colors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  unavailableReason != null
                      ? '$artist · $unavailableReason'
                      : artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.small.copyWith(
                    color: colors.playerMut,
                  ),
                ),
              ],
            ),
          ),
          if (durationMs != null && durationMs! > 0) ...<Widget>[
            const SizedBox(width: 8),
            Text(
              formatTrackDurationMs(durationMs!),
              style: SuginaTypography.small.copyWith(
                fontSize: 12.5,
                color: colors.playerMut,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ],
        ],
      ),
    );

    if (!isPlayable) {
      row = Opacity(opacity: 0.54, child: row);
    }

    return GestureDetector(
      onTap: isPlayable ? onTap : null,
      behavior: HitTestBehavior.opaque,
      child: row,
    );
  }
}

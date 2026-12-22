import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/fidelune_queries.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../domain/cache/artwork_cache_manager.dart';
import '../../domain/playback/playback_models.dart';
import '../shared/artwork_widget.dart';

/// Reactive single-track favorite status synced directly against SQLite
/// `sys_favorites` so Mini Player, Full Player, and track lists stay identical.
final trackFavoritedProvider =
    StreamProvider.family<bool, String>((Ref ref, String trackId) {
  final AppServices services = ref.watch(appServicesProvider);
  return services.database.watchTables<bool>(
    const <String>{'playlist_items'},
    () async {
      final Map<String, Object?>? row =
          await services.database.selectSingleOrNullMap(
        'SELECT 1 AS ok FROM playlist_items '
        'WHERE playlist_id = ? AND track_id = ? LIMIT 1;',
        <Object?>[kSystemFavoritesPlaylistId, trackId],
      );
      return row != null;
    },
  );
});

/// Animated star button implementing Sugina V3.2's `290ms` scale `1 -> 1.19 -> 1`
/// pulse feedback (automatically bypassed under Reduce Motion).
class SuginaPulseStarButton extends StatefulWidget {
  const SuginaPulseStarButton({
    required this.isFavorited,
    required this.onTap,
    super.key,
    this.activeColor,
    this.inactiveColor,
    this.iconSize = 20,
    this.hitSize = 44,
  });

  final bool isFavorited;
  final VoidCallback onTap;
  final Color? activeColor;
  final Color? inactiveColor;
  final double iconSize;
  final double hitSize;

  @override
  State<SuginaPulseStarButton> createState() => _SuginaPulseStarButtonState();
}

class _SuginaPulseStarButtonState extends State<SuginaPulseStarButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: SuginaMotion.starPulse,
    );
    _scale = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(begin: 1.0, end: 1.19)
            .chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 45,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(begin: 1.19, end: 1.0)
            .chain(CurveTween(curve: Curves.easeInOutCubic)),
        weight: 55,
      ),
    ]).animate(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleTap() {
    if (!SuginaMotion.isReduced(context)) {
      _controller
        ..stop()
        ..forward(from: 0);
    }
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final Color effectiveColor = widget.isFavorited
        ? (widget.activeColor ?? colors.star)
        : (widget.inactiveColor ?? colors.text);

    return Semantics(
      button: true,
      toggled: widget.isFavorited,
      label: widget.isFavorited ? '取消收藏' : '收藏',
      child: GestureDetector(
        onTap: _handleTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: widget.hitSize,
          height: widget.hitSize,
          child: Center(
            child: ScaleTransition(
              scale: _scale,
              child: FideluneIcon(
                FideluneIconId.star,
                size: widget.iconSize,
                filled: widget.isFavorited,
                color: effectiveColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sugina V3.2 52px floating `--night` Mini Player (`UX_INTERACTION_SPEC.md`
/// §全局小播放器, `VISUAL_DESIGN_SYSTEM.md` B4).
///
/// Behavioral guarantees:
/// - Hidden (`SizedBox.shrink()`) whenever `playbackState.currentTrack == null`.
/// - Left: 37x37 cover (radius 4), serif 14px title (`#FFF9ED`), 12px artist
///   (`#C9D8DE`).
/// - Right: single-track favorite star (`44x44`, `#F2CE8F`, 290ms pulse) +
///   Play/Pause (`44x44`, `#FFF1D1`).
/// - STRICTLY NO next button and NO horizontal swipe-to-skip.
/// - Tap cover/info OR vertical swipe-up (finger-following lift) opens
///   `FullPlayerDrawer`.
class MiniPlayerBar extends ConsumerStatefulWidget {
  const MiniPlayerBar({
    super.key,
    this.onOpenFullPlayer,
  });

  /// Optional override for opening the full-screen player drawer; defaults to
  /// calling `ref.read(playerOpenProvider.notifier).open()`.
  final VoidCallback? onOpenFullPlayer;

  @override
  ConsumerState<MiniPlayerBar> createState() => _MiniPlayerBarState();
}

class _MiniPlayerBarState extends ConsumerState<MiniPlayerBar> {
  static const Color _titleIvory = Color(0xFFFFF9ED);
  static const Color _artistMuted = Color(0xFFC9D8DE);
  static const Color _starGold = Color(0xFFF2CE8F);
  static const Color _playIvory = Color(0xFFFFF1D1);

  double _dragOffsetY = 0;

  void _openPlayer() {
    if (widget.onOpenFullPlayer != null) {
      widget.onOpenFullPlayer!();
    } else {
      ref.read(playerOpenProvider.notifier).open();
    }
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    final double delta = details.primaryDelta ?? 0;
    setState(() {
      _dragOffsetY = (_dragOffsetY + delta).clamp(-36.0, 6.0);
    });
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    final double velocity = details.primaryVelocity ?? 0;
    final bool shouldOpen = _dragOffsetY <= -22.0 || velocity <= -240.0;
    setState(() {
      _dragOffsetY = 0;
    });
    if (shouldOpen) {
      _openPlayer();
    }
  }

  void _handleVerticalDragCancel() {
    if (_dragOffsetY != 0) {
      setState(() {
        _dragOffsetY = 0;
      });
    }
  }

  Future<void> _toggleFavorite(String trackId) async {
    try {
      await ref.read(appServicesProvider).libraryService.toggleTrackFavorite(
            trackId,
          );
    } catch (_) {
      // Non-fatal: DB status guard rejected toggling an inactive track.
    }
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;
    final TrackWithFile? currentTrack = playbackState.currentTrack;
    if (currentTrack == null) {
      return const SizedBox.shrink();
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

    final Duration settleDuration = _dragOffsetY == 0
        ? SuginaMotion.durationOf(context, SuginaMotion.standard)
        : Duration.zero;

    return AnimatedContainer(
      duration: settleDuration,
      curve: SuginaMotion.curve,
      transform: Matrix4.translationValues(0, _dragOffsetY, 0),
      child: GestureDetector(
        key: const Key('mini_player_bar'),
        onVerticalDragUpdate: _handleVerticalDragUpdate,
        onVerticalDragEnd: _handleVerticalDragEnd,
        onVerticalDragCancel: _handleVerticalDragCancel,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          height: 52,
          child: SuginaNightSurface(
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.miniPlayer),
            ),
            showFeathersSheen: true,
            padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x21132C43),
                blurRadius: 10,
                offset: Offset(0, 3),
              ),
            ],
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Semantics(
                    button: true,
                    label: '展开完整播放页，$title，$artist',
                    child: GestureDetector(
                      key: const Key('mini_player_open_area'),
                      onTap: _openPlayer,
                      behavior: HitTestBehavior.opaque,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          FideluneArtwork(
                            artworkSha256: artworkSha,
                            sourceRelPath: currentTrack.file.sourceUri,
                            bucket: ArtworkCacheBucket.thumb512,
                            size: 37,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.miniCover),
                            ),
                            showShadow: false,
                            seedTitle: title,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SuginaTypography.cardTitle.copyWith(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                    letterSpacing: 0.42,
                                    color: _titleIvory,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SuginaTypography.small.copyWith(
                                    fontSize: 12,
                                    height: 1.2,
                                    color: _artistMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SuginaPulseStarButton(
                  key: const Key('mini_player_star_button'),
                  isFavorited: isFavorited,
                  activeColor: _starGold,
                  inactiveColor: _titleIvory.withValues(alpha: 0.85),
                  iconSize: 20,
                  hitSize: 44,
                  onTap: () => unawaited(_toggleFavorite(trackId)),
                ),
                Semantics(
                  button: true,
                  label: playbackState.isPlaying ? '暂停' : '播放',
                  child: GestureDetector(
                    key: const Key('mini_player_play_pause_button'),
                    onTap: () => unawaited(
                      ref
                          .read(appServicesProvider)
                          .playbackController
                          .togglePlayPause(),
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 44,
                      height: math.min(46, 44),
                      child: Center(
                        child: FideluneIcon(
                          playbackState.isPlaying
                              ? FideluneIconId.pause
                              : FideluneIconId.play,
                          size: 20,
                          color: _playIvory,
                        ),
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

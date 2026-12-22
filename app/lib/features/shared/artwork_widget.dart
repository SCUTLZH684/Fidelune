import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../domain/cache/artwork_cache_manager.dart';
import '../../domain/playlists/playlist_service.dart';

/// Default Sugina V3.2 card cover shadow (`#phone .card .art`).
const List<BoxShadow> kSuginaCoverShadow = <BoxShadow>[
  BoxShadow(
    color: Color(0x20152433),
    blurRadius: 8,
    offset: Offset(0, 3),
  ),
];

/// Hero / full-player Sugina V3.2 cover shadow (`#phone .hero .art`).
const List<BoxShadow> kSuginaHeroCoverShadow = <BoxShadow>[
  BoxShadow(
    color: Color(0x270C182F),
    blurRadius: 24,
    offset: Offset(0, 10),
  ),
  BoxShadow(
    color: Color(0x140C182F),
    blurRadius: 4,
    offset: Offset(0, 1),
  ),
];

/// Renders a 1:1 album or track cover resolved asynchronously via
/// [ArtworkCacheManager] (or from [directFilePath]), with a refined Sugina
/// watercolor & paper-linen placeholder whenever artwork is missing.
class FideluneArtwork extends ConsumerStatefulWidget {
  const FideluneArtwork({
    super.key,
    this.artworkSha256,
    this.sourceRelPath,
    this.directFilePath,
    this.bucket = ArtworkCacheBucket.thumb512,
    this.size,
    this.borderRadius,
    this.boxShadow,
    this.showShadow = true,
    this.seedTitle,
    this.semanticLabel,
    this.fit = BoxFit.cover,
  });

  final String? artworkSha256;
  final String? sourceRelPath;
  final String? directFilePath;
  final ArtworkCacheBucket bucket;
  final double? size;
  final BorderRadiusGeometry? borderRadius;
  final List<BoxShadow>? boxShadow;
  final bool showShadow;
  final String? seedTitle;
  final String? semanticLabel;
  final BoxFit fit;

  @override
  ConsumerState<FideluneArtwork> createState() => _FideluneArtworkState();
}

class _FideluneArtworkState extends ConsumerState<FideluneArtwork> {
  String? _resolvedPath;
  String? _pinnedCacheKey;
  ArtworkCacheManager? _pinnedManager;
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    _syncResolution();
  }

  @override
  void didUpdateWidget(FideluneArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artworkSha256 != widget.artworkSha256 ||
        oldWidget.sourceRelPath != widget.sourceRelPath ||
        oldWidget.directFilePath != widget.directFilePath ||
        oldWidget.bucket != widget.bucket) {
      _syncResolution();
    }
  }

  @override
  void dispose() {
    _unpinCurrentKey();
    super.dispose();
  }

  AppServices? _tryReadServices() {
    try {
      return ref.read(appServicesProvider);
    } catch (_) {
      return null;
    }
  }

  void _unpinCurrentKey() {
    if (_pinnedCacheKey != null && _pinnedManager != null) {
      _pinnedManager!.unpinActiveKey(_pinnedCacheKey!);
    }
    _pinnedCacheKey = null;
    _pinnedManager = null;
  }

  void _syncResolution() {
    _loadToken++;
    final int currentToken = _loadToken;
    _unpinCurrentKey();

    final String? direct = widget.directFilePath?.trim();
    if (direct != null && direct.isNotEmpty) {
      _resolvedPath = direct;
      return;
    }

    final String? sha = widget.artworkSha256?.trim();
    if (sha == null || sha.isEmpty) {
      _resolvedPath = null;
      return;
    }

    final AppServices? services = _tryReadServices();
    if (services == null) {
      _resolvedPath = null;
      return;
    }

    try {
      final String key = ArtworkCacheManager.cacheKeyFor(widget.bucket, sha);
      services.artworkCacheManager.pinActiveKey(key);
      _pinnedCacheKey = key;
      _pinnedManager = services.artworkCacheManager;
    } catch (_) {
      // Non-fatal if sha is non-standard.
    }

    unawaited(
      services
          .resolveArtworkFilePath(
        artworkSha256: sha,
        sourceRelativePath: widget.sourceRelPath,
        bucket: widget.bucket,
      )
          .then((String? path) {
        if (!mounted || currentToken != _loadToken) return;
        if (_resolvedPath != path) {
          setState(() {
            _resolvedPath = path;
          });
        }
      }).catchError((Object _) {
        // Fall back to Sugina watercolor placeholder cleanly.
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final BorderRadiusGeometry effectiveRadius = widget.borderRadius ??
        const BorderRadius.all(Radius.circular(SuginaRadii.cover));
    final List<BoxShadow>? effectiveShadow = widget.showShadow
        ? (widget.boxShadow ?? kSuginaCoverShadow)
        : null;

    Widget content;
    final String? path = _resolvedPath;
    if (path != null && path.isNotEmpty) {
      content = Image.file(
        File(path),
        fit: widget.fit,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder:
            (BuildContext context, Object error, StackTrace? stackTrace) {
          return _SuginaArtworkPlaceholder(
            seed: widget.seedTitle ?? widget.artworkSha256,
          );
        },
      );
    } else {
      content = _SuginaArtworkPlaceholder(
        seed: widget.seedTitle ?? widget.artworkSha256,
      );
    }

    Widget framed = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: effectiveRadius,
        boxShadow: effectiveShadow,
      ),
      child: ClipRRect(
        borderRadius: effectiveRadius,
        child: content,
      ),
    );

    if (widget.size != null) {
      framed = SizedBox.square(
        dimension: widget.size,
        child: framed,
      );
    } else {
      framed = AspectRatio(
        aspectRatio: 1,
        child: framed,
      );
    }

    if (widget.semanticLabel != null) {
      return Semantics(
        image: true,
        label: widget.semanticLabel,
        child: framed,
      );
    }
    return framed;
  }
}

/// Refined Sugina watercolor / paper-linen placeholder shown when an album or
/// track lacks embedded or external cover art.
class _SuginaArtworkPlaceholder extends StatelessWidget {
  const _SuginaArtworkPlaceholder({this.seed});

  final String? seed;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool isDark = context.isDark;
    final int variant = (seed?.hashCode.abs() ?? 0) % 3;

    final Color topTint;
    final Color bottomTint;
    switch (variant) {
      case 0:
        topTint = colors.cloud;
        bottomTint = colors.petal;
      case 1:
        topTint = colors.leaf;
        bottomTint = colors.snow;
      default:
        topTint = colors.snow;
        bottomTint = colors.petal;
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double side = constraints.biggest.shortestSide;
        final double iconSize = (side.isFinite && side > 0)
            ? (side * 0.34).clamp(16.0, 56.0)
            : 28.0;
        final bool showInnerFrame = !side.isFinite || side >= 56;

        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[
                    Color.lerp(topTint, colors.bg, isDark ? 0.25 : 0.15)!,
                    colors.bg,
                    Color.lerp(bottomTint, colors.soft, isDark ? 0.20 : 0.35)!,
                  ],
                  stops: const <double>[0.0, 0.54, 1.0],
                ),
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                image: DecorationImage(
                  image: AssetImage('assets/art/paper_grain.png'),
                  repeat: ImageRepeat.repeat,
                  opacity: 0.55,
                ),
              ),
            ),
            if (showInnerFrame)
              Padding(
                padding: EdgeInsets.all((side * 0.065).clamp(4.0, 10.0)),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: const BorderRadius.all(Radius.circular(2)),
                    border: Border.all(
                      color: colors.thread.withValues(alpha: isDark ? 0.5 : 0.65),
                      width: 1,
                    ),
                  ),
                ),
              ),
            Center(
              child: FideluneIcon(
                variant == 1 ? FideluneIconId.album : FideluneIconId.moon,
                size: iconSize,
                color: colors.tone.withValues(alpha: isDark ? 0.72 : 0.62),
                strokeWidth: 1.4,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Renders a playlist cover according to `P12 A`:
/// - 4 distinct covers -> 2x2 zero-gap quad
/// - 1–3 distinct covers -> single cover
/// - 0 covers -> Sugina night/gold tile icon
class PlaylistQuadArtwork extends StatelessWidget {
  const PlaylistQuadArtwork({
    required this.coverSpec,
    super.key,
    this.size,
    this.borderRadius,
    this.showShadow = true,
    this.boxShadow,
    this.emptyIcon = FideluneIconId.playlist,
    this.useNightEmptySurface = true,
    this.bucket = ArtworkCacheBucket.thumb512,
  });

  final PlaylistCoverSpec coverSpec;
  final double? size;
  final BorderRadiusGeometry? borderRadius;
  final bool showShadow;
  final List<BoxShadow>? boxShadow;
  final FideluneIconId emptyIcon;
  final bool useNightEmptySurface;
  final ArtworkCacheBucket bucket;

  @override
  Widget build(BuildContext context) {
    final BorderRadiusGeometry effectiveRadius = borderRadius ??
        const BorderRadius.all(Radius.circular(SuginaRadii.cover));
    final List<BoxShadow>? effectiveShadow =
        showShadow ? (boxShadow ?? kSuginaCoverShadow) : null;

    Widget inner;
    switch (coverSpec.kind) {
      case PlaylistCoverKind.quad:
        final List<String> shas = coverSpec.artworkSha256s;
        inner = Column(
          children: <Widget>[
            Expanded(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: FideluneArtwork(
                      artworkSha256: shas[0],
                      bucket: bucket,
                      borderRadius: BorderRadius.zero,
                      showShadow: false,
                    ),
                  ),
                  Expanded(
                    child: FideluneArtwork(
                      artworkSha256: shas[1],
                      bucket: bucket,
                      borderRadius: BorderRadius.zero,
                      showShadow: false,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: FideluneArtwork(
                      artworkSha256: shas[2],
                      bucket: bucket,
                      borderRadius: BorderRadius.zero,
                      showShadow: false,
                    ),
                  ),
                  Expanded(
                    child: FideluneArtwork(
                      artworkSha256: shas[3],
                      bucket: bucket,
                      borderRadius: BorderRadius.zero,
                      showShadow: false,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );

      case PlaylistCoverKind.single:
        inner = FideluneArtwork(
          artworkSha256: coverSpec.primaryArtworkSha256,
          bucket: bucket,
          borderRadius: BorderRadius.zero,
          showShadow: false,
        );

      case PlaylistCoverKind.empty:
        inner = _EmptyPlaylistTile(
          icon: emptyIcon,
          useNightSurface: useNightEmptySurface,
          borderRadius: effectiveRadius.resolve(Directionality.of(context)),
        );
    }

    Widget framed = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: effectiveRadius,
        boxShadow: effectiveShadow,
      ),
      child: ClipRRect(
        borderRadius: effectiveRadius,
        child: inner,
      ),
    );

    if (size != null) {
      return SizedBox.square(dimension: size, child: framed);
    }
    return AspectRatio(aspectRatio: 1, child: framed);
  }
}

class _EmptyPlaylistTile extends StatelessWidget {
  const _EmptyPlaylistTile({
    required this.icon,
    required this.useNightSurface,
    required this.borderRadius,
  });

  final FideluneIconId icon;
  final bool useNightSurface;
  final BorderRadius borderRadius;

  static const Color _nightGold = Color(0xFFEECE91);

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double side = constraints.biggest.shortestSide;
        final double iconSize = (side.isFinite && side > 0)
            ? (side * 0.42).clamp(18.0, 56.0)
            : 26.0;

        if (useNightSurface) {
          return SuginaNightSurface(
            borderRadius: borderRadius,
            borderColor: const Color(0x77DFBC7D),
            borderWidth: 1,
            child: Center(
              child: FideluneIcon(
                icon,
                size: iconSize,
                color: _nightGold,
              ),
            ),
          );
        }

        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: colors.mistGradient(),
            borderRadius: borderRadius,
            border: Border.all(color: colors.thread, width: 1),
          ),
          child: Center(
            child: FideluneIcon(
              icon,
              size: iconSize,
              color: colors.gold,
            ),
          ),
        );
      },
    );
  }
}

/// Opens the dark-paper `#zoom` fullscreen artwork modal with an edge-to-edge
/// [InteractiveViewer] and close button.
Future<void> showFullscreenArtworkZoom(
  BuildContext context, {
  String? artworkSha256,
  String? sourceRelPath,
  String? directFilePath,
  String? title,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭放大封面',
    barrierColor: const Color(0xF9070E18),
    transitionDuration: SuginaMotion.durationOf(context, SuginaMotion.standard),
    pageBuilder: (
      BuildContext dialogContext,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
    ) {
      return _FullscreenArtworkZoomDialog(
        artworkSha256: artworkSha256,
        sourceRelPath: sourceRelPath,
        directFilePath: directFilePath,
        title: title,
      );
    },
    transitionBuilder: (
      BuildContext dialogContext,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      Widget child,
    ) {
      final CurvedAnimation curved = CurvedAnimation(
        parent: animation,
        curve: SuginaMotion.curve,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _FullscreenArtworkZoomDialog extends StatelessWidget {
  const _FullscreenArtworkZoomDialog({
    this.artworkSha256,
    this.sourceRelPath,
    this.directFilePath,
    this.title,
  });

  final String? artworkSha256;
  final String? sourceRelPath;
  final String? directFilePath;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final EdgeInsets padding = MediaQuery.paddingOf(context);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // Dark paper backdrop (#zoom { background: var(--paper), #070e18f9 })
          GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            behavior: HitTestBehavior.opaque,
            child: const Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ColoredBox(color: Color(0xF9070E18)),
                DecoratedBox(
                  decoration: BoxDecoration(
                    image: DecorationImage(
                      image: AssetImage('assets/art/paper_grain.png'),
                      repeat: ImageRepeat.repeat,
                      opacity: 0.25,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Edge-to-edge InteractiveViewer cover
          Center(
            child: InteractiveViewer(
              minScale: 1.0,
              maxScale: 4.0,
              clipBehavior: Clip.none,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: FideluneArtwork(
                    artworkSha256: artworkSha256,
                    sourceRelPath: sourceRelPath,
                    directFilePath: directFilePath,
                    bucket: ArtworkCacheBucket.detail1200,
                    seedTitle: title,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.heroCover),
                    ),
                    boxShadow: const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x88000000),
                        blurRadius: 25,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (title != null && title!.trim().isNotEmpty)
            Positioned(
              left: 24,
              right: 24,
              bottom: padding.bottom + 28,
              child: IgnorePointer(
                child: Text(
                  title!,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.cardTitle.copyWith(
                    color: const Color(0xE6FFF8E9),
                    letterSpacing: 0.6,
                  ),
                ),
              ),
            ),
          Positioned(
            top: padding.top + 10,
            right: 14,
            child: Semantics(
              button: true,
              label: '关闭放大封面',
              child: GestureDetector(
                onTap: () => Navigator.of(context).pop(),
                behavior: HitTestBehavior.opaque,
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: const Color(0xAA16283B),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0x66DABB7C),
                      width: 1,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: const FideluneIcon(
                    FideluneIconId.close,
                    size: 20,
                    color: Color(0xFFFFF8E9),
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

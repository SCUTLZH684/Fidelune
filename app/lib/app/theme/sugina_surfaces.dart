import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'sugina_icons.dart';
import 'sugina_tokens.dart';

/// Page visual scene variants defined in `design/P2-T3/C2-Sugina-V3.2/sugina.css`.
enum SuginaPageScene {
  discover,
  sources,
  library,
  settings,
  welcome,
  playlists,
  searchEmpty,
  searchRecent,
  detail,
  utility,
  about,
  categoryRoot,
}

/// Proprietary Fidelune lossless PCM audio badge types (`VISUAL_DESIGN_SYSTEM.md` B6).
enum SuginaAudioQuality {
  cd,
  hiRes,
}

/// Full-page Sugina V3.2 paper canvas with mist gradient, tiled paper grain,
/// scene-specific atmospheric artwork, and masked root-header illustrations.
///
/// All decorative art layers are wrapped in [IgnorePointer] and painted behind
/// [child] inside an isolated backdrop stack so `multiply` / `screen` blend modes
/// composite strictly against the paper surface.
class SuginaPageCanvas extends StatelessWidget {
  const SuginaPageCanvas({
    required this.scene,
    required this.child,
    super.key,
    this.showRootHeaderArt = true,
  });

  final SuginaPageScene scene;
  final Widget child;

  /// Controls whether root tab scenes (`discover`, `sources`, `library`) render
  /// their top header illustration. Ignored for non-root scenes and `settings`.
  final bool showRootHeaderArt;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool isDark = context.isDark;
    final double topInset = MediaQuery.paddingOf(context).top;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        IgnorePointer(
          child: RepaintBoundary(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final Size viewport = constraints.biggest;
                return Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: _mistForScene(colors),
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
                    ..._buildBackgroundLayers(
                      isDark: isDark,
                      viewport: viewport,
                    ),
                    if (showRootHeaderArt)
                      ..._buildRootHeaderLayer(
                        isDark: isDark,
                        viewport: viewport,
                        topInset: topInset,
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        child,
      ],
    );
  }

  LinearGradient _mistForScene(SuginaColors colors) {
    switch (scene) {
      case SuginaPageScene.sources:
        return colors.mistGradient(topColor: colors.leaf);
      case SuginaPageScene.settings:
        return colors.mistGradient(topColor: colors.petal);
      case SuginaPageScene.welcome:
        return colors.welcomeMistGradient;
      case SuginaPageScene.discover:
      case SuginaPageScene.library:
      case SuginaPageScene.playlists:
      case SuginaPageScene.searchEmpty:
      case SuginaPageScene.searchRecent:
      case SuginaPageScene.detail:
      case SuginaPageScene.utility:
      case SuginaPageScene.about:
      case SuginaPageScene.categoryRoot:
        return colors.mistGradient();
    }
  }

  List<Widget> _buildBackgroundLayers({
    required bool isDark,
    required Size viewport,
  }) {
    final bool compactHeight = viewport.height <= 680;
    final List<Widget> layers = <Widget>[];

    switch (scene) {
      case SuginaPageScene.welcome:
        layers.add(
          _BlendLayer(
            blendMode: isDark ? BlendMode.srcOver : BlendMode.multiply,
            opacity: isDark ? 0.80 : 0.84,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (Rect bounds) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[Colors.black, Colors.transparent],
                stops: <double>[0.0, 0.43],
              ).createShader(bounds),
              child: Align(
                alignment: Alignment(isDark ? 0.68 : 0.52, -1.0),
                child: SizedBox(
                  height: viewport.height * (isDark ? 0.39 : 0.44),
                  child: Image.asset(
                    isDark
                        ? 'assets/art/crescent.webp'
                        : 'assets/art/sakura.png',
                    fit: BoxFit.fitHeight,
                    alignment: Alignment.topRight,
                  ),
                ),
              ),
            ),
          ),
        );
        break;

      case SuginaPageScene.sources:
      case SuginaPageScene.settings:
        layers.add(
          _buildFeathersBackdrop(
            isDark: isDark,
            viewport: viewport,
            opacity: compactHeight ? 0.16 : 0.34,
          ),
        );
        break;

      case SuginaPageScene.searchRecent:
        layers.add(
          _buildFeathersBackdrop(
            isDark: isDark,
            viewport: viewport,
            opacity: 0.15,
          ),
        );
        break;

      case SuginaPageScene.searchEmpty:
        layers.add(
          _BlendLayer(
            blendMode: isDark ? BlendMode.srcOver : BlendMode.multiply,
            opacity: 0.68,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (Rect bounds) {
                final double radius = math.max(
                  bounds.width * 0.68,
                  bounds.height * 0.30,
                );
                return RadialGradient(
                  center: const Alignment(-0.02, 0.02),
                  radius: bounds.shortestSide > 0
                      ? radius / bounds.shortestSide
                      : 0.68,
                  colors: const <Color>[Colors.black, Colors.transparent],
                  stops: const <double>[0.16, 0.98],
                ).createShader(bounds);
              },
              child: Align(
                alignment: Alignment(isDark ? 0.92 : -1.0, 0.12),
                child: SizedBox(
                  height: viewport.height * 0.53,
                  child: Image.asset(
                    isDark
                        ? 'assets/art/crescent.webp'
                        : 'assets/art/butterflies.webp',
                    fit: BoxFit.fitHeight,
                    alignment: isDark
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                  ),
                ),
              ),
            ),
          ),
        );
        break;

      case SuginaPageScene.playlists:
        layers.add(
          _BlendLayer(
            blendMode: isDark ? BlendMode.srcOver : BlendMode.multiply,
            opacity: isDark ? 0.56 : 0.41,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (Rect bounds) => const LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: <Color>[Colors.transparent, Colors.black],
                stops: <double>[0.18, 1.0],
              ).createShader(bounds),
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (Rect bounds) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[Colors.transparent, Colors.black],
                  stops: <double>[0.45, 0.81],
                ).createShader(bounds),
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: SizedBox(
                    height: viewport.height * 0.60,
                    child: Image.asset(
                      isDark
                          ? 'assets/art/crescent.webp'
                          : 'assets/art/sakura.png',
                      fit: BoxFit.fitHeight,
                      alignment: Alignment.bottomRight,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        break;

      case SuginaPageScene.about:
      case SuginaPageScene.categoryRoot:
        layers.add(
          _buildPathBackdrop(
            isDark: isDark,
            viewport: viewport,
            opacity: isDark ? 0.10 : 0.13,
          ),
        );
        layers.add(
          _BlendLayer(
            blendMode: isDark ? BlendMode.srcOver : BlendMode.multiply,
            opacity: isDark ? 0.44 : 0.48,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (Rect bounds) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[Colors.transparent, Colors.black],
                stops: <double>[0.49, 0.82],
              ).createShader(bounds),
              child: Align(
                alignment: Alignment.bottomRight,
                child: SizedBox(
                  height: viewport.height * 0.54,
                  child: Image.asset(
                    isDark
                        ? 'assets/art/crescent.webp'
                        : 'assets/art/sakura.png',
                    fit: BoxFit.fitHeight,
                    alignment: Alignment.bottomRight,
                  ),
                ),
              ),
            ),
          ),
        );
        break;

      case SuginaPageScene.utility:
        layers.add(
          _buildPathBackdrop(
            isDark: isDark,
            viewport: viewport,
            opacity: 0.04,
          ),
        );
        break;

      case SuginaPageScene.discover:
      case SuginaPageScene.library:
      case SuginaPageScene.detail:
        layers.add(
          _buildPathBackdrop(
            isDark: isDark,
            viewport: viewport,
            opacity: isDark ? 0.10 : 0.13,
          ),
        );
        break;
    }

    return layers;
  }

  Widget _buildPathBackdrop({
    required bool isDark,
    required Size viewport,
    required double opacity,
  }) {
    return _BlendLayer(
      blendMode: isDark ? BlendMode.screen : BlendMode.multiply,
      opacity: opacity,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (Rect bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Colors.transparent, Colors.black],
          stops: <double>[0.48, 1.0],
        ).createShader(bounds),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            height: viewport.height * 0.58,
            child: Image.asset(
              'assets/art/path.png',
              fit: BoxFit.fitHeight,
              alignment: Alignment.bottomCenter,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFeathersBackdrop({
    required bool isDark,
    required Size viewport,
    required double opacity,
  }) {
    return _BlendLayer(
      blendMode: isDark ? BlendMode.screen : BlendMode.multiply,
      opacity: opacity,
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
          stops: <double>[0.52, 0.68, 0.82, 0.94],
        ).createShader(bounds),
        child: Align(
          alignment: const Alignment(-0.18, 0.76),
          child: SizedBox(
            height: viewport.height * 0.42,
            child: Image.asset(
              'assets/art/feathers.jpg',
              fit: BoxFit.fitHeight,
            ),
          ),
        ),
      ),
    );
  }

  /// Root header illustration (`sugina.css` lines 73-89 & 402):
  /// Masked on both axes so it fades cleanly before the left title and right buttons.
  List<Widget> _buildRootHeaderLayer({
    required bool isDark,
    required Size viewport,
    required double topInset,
  }) {
    final bool isRootWithArt = scene == SuginaPageScene.discover ||
        scene == SuginaPageScene.library ||
        scene == SuginaPageScene.sources;
    if (!isRootWithArt || viewport.width <= 0) {
      return const <Widget>[];
    }

    final double bandHeight = topInset + 90.0;
    final double w = viewport.width;

    late final String asset;
    late final double imageWidth;
    late final double imageTop;
    late final double? imageLeft;
    late final double? imageRight;

    switch (scene) {
      case SuginaPageScene.discover:
        if (isDark) {
          asset = 'assets/art/crescent.webp';
          imageWidth = w * 1.10;
          imageTop = topInset - w * 0.06;
          imageLeft = null;
          imageRight = 0;
        } else {
          asset = 'assets/art/butterflies.webp';
          imageWidth = w * 1.28;
          imageTop = topInset - w * 0.03;
          imageLeft = w * 0.22;
          imageRight = null;
        }
        break;
      case SuginaPageScene.library:
        if (isDark) {
          asset = 'assets/art/night-sakura.webp';
          imageWidth = w * 0.87;
          imageTop = topInset + 32.0 - w * 0.135;
          imageLeft = null;
          imageRight = 0;
        } else {
          asset = 'assets/art/sakura.png';
          imageWidth = w * 0.85;
          imageTop = topInset - w * 0.16;
          imageLeft = null;
          imageRight = 0;
        }
        break;
      case SuginaPageScene.sources:
        if (isDark) {
          asset = 'assets/art/dusk.jpg';
          imageWidth = w * 0.88;
          imageTop = topInset - w * 0.25;
          imageLeft = null;
          imageRight = 0;
        } else {
          asset = 'assets/art/bluebird.jpg';
          imageWidth = w * 0.79;
          imageTop = topInset - w * 0.17;
          imageLeft = null;
          imageRight = -4.0;
        }
        break;
      default:
        return const <Widget>[];
    }

    final bool isDarkLibrary = isDark && scene == SuginaPageScene.library;
    final double opacity = isDarkLibrary ? 0.79 : (isDark ? 0.87 : 1.0);
    final BlendMode blend = isDark ? BlendMode.srcOver : BlendMode.multiply;
    final double bandWidth =
        scene == SuginaPageScene.library ? w * 0.96 : w;

    final List<double> vStops = isDarkLibrary
        ? <double>[
            ((topInset - 8.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
            ((topInset + 16.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
            ((topInset + 47.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
            ((topInset + 74.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
          ]
        : <double>[
            ((topInset - 11.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
            ((topInset + 16.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
            ((topInset + 40.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
            ((topInset + 87.0) / bandHeight).clamp(0.0, 1.0).toDouble(),
          ];

    final List<double> hStops = isDarkLibrary
        ? const <double>[0.30, 0.48, 0.65, 0.78]
        : const <double>[0.22, 0.51, 0.72, 0.97];

    return <Widget>[
      Positioned(
        top: 0,
        left: 0,
        width: bandWidth,
        height: bandHeight,
        child: _BlendLayer(
          blendMode: blend,
          opacity: opacity,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (Rect bounds) => LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: const <Color>[
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
              stops: hStops,
            ).createShader(bounds),
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (Rect bounds) => LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: const <Color>[
                  Colors.transparent,
                  Colors.black,
                  Colors.black,
                  Colors.transparent,
                ],
                stops: vStops,
              ).createShader(bounds),
              child: ClipRect(
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: <Widget>[
                    Positioned(
                      top: imageTop,
                      left: imageLeft,
                      right: imageRight,
                      width: imageWidth,
                      child: Image.asset(
                        asset,
                        fit: BoxFit.fitWidth,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }
}

/// Deep twilight card surface (`--night`) backed by `snow.png` and
/// [SuginaColors.nightOverlayGradient], with optional feathers sheen (mini player),
/// origami art (local source card), or double inset gold frame (primary button / hero card).
class SuginaNightSurface extends StatelessWidget {
  const SuginaNightSurface({
    required this.child,
    super.key,
    this.borderRadius =
        const BorderRadius.all(Radius.circular(SuginaRadii.miniPlayer)),
    this.padding,
    this.showFeathersSheen = false,
    this.showOrigamiOverlay = false,
    this.doubleGoldBorder = false,
    this.borderColor,
    this.borderWidth = 1.0,
    this.boxShadow,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool showFeathersSheen;
  final bool showOrigamiOverlay;
  final bool doubleGoldBorder;
  final Color? borderColor;
  final double borderWidth;
  final List<BoxShadow>? boxShadow;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: boxShadow,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      Image.asset(
                        'assets/art/snow.png',
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, 0.06),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: colors.nightOverlayGradient,
                        ),
                      ),
                      if (showOrigamiOverlay)
                        Opacity(
                          opacity: 0.90,
                          child: ShaderMask(
                            blendMode: BlendMode.dstIn,
                            shaderCallback: (Rect bounds) =>
                                const RadialGradient(
                              center: Alignment(0.48, 0.02),
                              radius: 0.65,
                              colors: <Color>[Colors.black, Colors.transparent],
                              stops: <double>[0.26, 0.85],
                            ).createShader(bounds),
                            child: Image.asset(
                              'assets/art/origami.png',
                              fit: BoxFit.cover,
                              alignment: const Alignment(0.02, 0.0),
                            ),
                          ),
                        ),
                      if (showFeathersSheen)
                        _BlendLayer(
                          blendMode: BlendMode.screen,
                          opacity: 0.46,
                          child: ShaderMask(
                            blendMode: BlendMode.dstIn,
                            shaderCallback: (Rect bounds) =>
                                const LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: <Color>[
                                Colors.transparent,
                                Colors.black,
                                Colors.transparent,
                              ],
                              stops: <double>[0.38, 0.65, 0.91],
                            ).createShader(bounds),
                            child: Image.asset(
                              'assets/art/feathers.jpg',
                              fit: BoxFit.cover,
                              alignment: const Alignment(0, 0.04),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (padding != null)
              Padding(padding: padding!, child: child)
            else
              child,
            if (doubleGoldBorder)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: borderRadius,
                      border: Border.all(
                        color: const Color(0xFF1D3F4C),
                        width: 4,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: _deflateRadius(borderRadius, 4),
                          border: Border.all(
                            color: const Color(0x77DFBC7D),
                            width: 1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              )
            else if (borderColor != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: borderRadius,
                      border: Border.all(
                        color: borderColor!,
                        width: borderWidth,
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

  static BorderRadius _deflateRadius(BorderRadius radius, double delta) {
    Radius shrink(Radius r) {
      return Radius.elliptical(
        math.max(0.0, r.x - delta),
        math.max(0.0, r.y - delta),
      );
    }

    return BorderRadius.only(
      topLeft: shrink(radius.topLeft),
      topRight: shrink(radius.topRight),
      bottomLeft: shrink(radius.bottomLeft),
      bottomRight: shrink(radius.bottomRight),
    );
  }
}

/// Botanical gold sprig ornament (`assets/art/sprig.svg`).
///
/// Automatically brightens to dark-mode gold (`#E3BF85`) in dark mode, matching
/// `.dark .between>h2:after, .dark #welcome h1:after { filter: brightness(1.55) }`.
class SuginaSprigFlourish extends StatelessWidget {
  const SuginaSprigFlourish({
    super.key,
    this.width = 58,
    this.height = 16,
    this.color,
  });

  /// Larger centered flourish used under the Welcome title (`120 × 12`).
  const SuginaSprigFlourish.welcome({
    super.key,
    this.width = 120,
    this.height = 12,
    this.color,
  });

  final double width;
  final double height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final bool isDark = context.isDark;
    final Color? tint = color ?? (isDark ? context.sugina.gold : null);

    return ExcludeSemantics(
      child: SvgPicture.asset(
        'assets/art/sprig.svg',
        width: width,
        height: height,
        fit: BoxFit.contain,
        colorFilter:
            tint != null ? ColorFilter.mode(tint, BlendMode.srcIn) : null,
      ),
    );
  }
}

/// Fidelune crescent moon & butterfly emblem (`assets/art/luna.svg`).
class SuginaLunaMark extends StatelessWidget {
  const SuginaLunaMark({
    super.key,
    this.size = 46,
  });

  final double size;

  /// Subtle brightness boost (`1.35x`) matching `.dark .mark`.
  static const ColorFilter _darkBrighten = ColorFilter.matrix(<double>[
    1.28, 0, 0, 0, 8,
    0, 1.28, 0, 0, 8,
    0, 0, 1.28, 0, 8,
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    final bool isDark = context.isDark;
    final Widget svg = SvgPicture.asset(
      'assets/art/luna.svg',
      width: size,
      height: size,
      fit: BoxFit.contain,
    );

    return ExcludeSemantics(
      child: isDark
          ? DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.white.withValues(alpha: 0.22),
                    blurRadius: 10,
                    spreadRadius: -4,
                  ),
                ],
              ),
              child: ColorFiltered(
                colorFilter: _darkBrighten,
                child: svg,
              ),
            )
          : svg,
    );
  }
}

/// Tapered golden thread divider (`--rule` or root header variant).
class SuginaRuleDivider extends StatelessWidget {
  const SuginaRuleDivider({
    super.key,
    this.height = 1,
    this.horizontalInset = 0,
    this.isRootHeader = false,
  });

  final double height;
  final double horizontalInset;
  final bool isRootHeader;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontalInset),
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: isRootHeader
                ? colors.rootHeaderRuleGradient
                : colors.ruleGradient,
          ),
        ),
      ),
    );
  }
}

/// Cardstock grouped container (`#phone .group`) with hairline border, soft shadow,
/// and faded row dividers (`linear-gradient(90deg, var(--line), var(--line) 68%, transparent)`).
class SuginaCardGroup extends StatelessWidget {
  const SuginaCardGroup({
    required this.children,
    super.key,
    this.padding = const EdgeInsets.symmetric(horizontal: 15),
    this.margin = const EdgeInsets.only(top: 8, bottom: 18),
    this.showDividers = true,
  });

  /// Creates a card group wrapping a single custom [child] widget.
  SuginaCardGroup.single({
    required Widget child,
    super.key,
    this.padding = const EdgeInsets.symmetric(horizontal: 15),
    this.margin = const EdgeInsets.only(top: 8, bottom: 18),
  })  : children = <Widget>[child],
        showDividers = false;

  final List<Widget> children;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final bool showDividers;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool isDark = context.isDark;

    final List<Widget> body = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      if (i > 0 && showDividers) {
        body.add(
          SizedBox(
            height: 1,
            width: double.infinity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: <Color>[
                    colors.line,
                    colors.line,
                    colors.line.withValues(alpha: 0.0),
                  ],
                  stops: const <double>[0.0, 0.68, 1.0],
                ),
              ),
            ),
          ),
        );
      }
      body.add(children[i]);
    }

    const BorderRadius radius =
        BorderRadius.all(Radius.circular(SuginaRadii.group));

    return Container(
      margin: margin,
      decoration: BoxDecoration(
        gradient: colors.cardstockGradient,
        borderRadius: radius,
        border: Border.all(color: colors.line, width: 1),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: isDark ? colors.shadow : const Color(0x09071B29),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Padding(
          padding: padding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: body,
          ),
        ),
      ),
    );
  }
}

/// Proprietary Fidelune lossless PCM audio badge (`CD` or `Hi-Res`).
///
/// Follows `VISUAL_DESIGN_SYSTEM.md` B6 and `sugina.css` line 280:
/// - `CD`: exact 16-bit / 44.1 kHz lossless PCM.
/// - `Hi-Res`: lossless PCM with bit depth > 16-bit or sample rate > 44.1 kHz.
class SuginaAudioBadge extends StatelessWidget {
  const SuginaAudioBadge({
    required this.quality,
    super.key,
  });

  final SuginaAudioQuality quality;

  String get _label => quality == SuginaAudioQuality.hiRes ? 'Hi-Res' : 'CD';

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.glass,
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.badge),
        ),
        border: Border.all(color: colors.gold, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FideluneIcon(
              FideluneIconId.album,
              size: 11,
              color: colors.gold,
            ),
            const SizedBox(width: 3),
            Text(
              _label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                height: 1.0,
                letterSpacing: 0.1,
                color: colors.gold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sugina V3.2 empty state with subtle radial-masked feathers texture (`#phone .empty`).
class SuginaEmptyState extends StatelessWidget {
  const SuginaEmptyState({
    required this.icon,
    required this.title,
    super.key,
    this.message,
    this.actionLabel,
    this.onAction,
    this.showFeathersBackdrop = true,
  });

  final FideluneIconId icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool showFeathersBackdrop;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool isDark = context.isDark;

    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        if (showFeathersBackdrop)
          Positioned.fill(
            child: IgnorePointer(
              child: _BlendLayer(
                blendMode: isDark ? BlendMode.screen : BlendMode.multiply,
                opacity: 0.14,
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (Rect bounds) => const RadialGradient(
                    colors: <Color>[Colors.black, Colors.transparent],
                    stops: <double>[0.0, 0.72],
                  ).createShader(bounds),
                  child: Image.asset(
                    'assets/art/feathers.jpg',
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FideluneIcon(
                icon,
                size: 43,
                color: colors.tone,
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: SuginaTypography.subhead.copyWith(
                  fontSize: 17,
                  color: colors.text,
                ),
              ),
              if (message != null && message!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: SuginaTypography.body.copyWith(
                    fontSize: 14,
                    height: 1.55,
                    color: colors.mut,
                  ),
                ),
              ],
              if (actionLabel != null && onAction != null) ...<Widget>[
                const SizedBox(height: 18),
                GestureDetector(
                  onTap: onAction,
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: 44,
                      minWidth: 44,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: colors.cardstockGradient,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(9),
                        ),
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
                          horizontal: 18,
                          vertical: 10,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            actionLabel!,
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
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Three-bar animated playing equalizer indicator (`.eq`).
///
/// Automatically halts animation when [isPlaying] is false or when system
/// Reduce Motion (`MediaQuery.disableAnimationsOf(context)`) is enabled.
class SuginaEqualizerBars extends StatefulWidget {
  const SuginaEqualizerBars({
    super.key,
    this.isPlaying = true,
    this.color,
    this.height = 16,
    this.width = 17,
  });

  final bool isPlaying;
  final Color? color;
  final double height;
  final double width;

  @override
  State<SuginaEqualizerBars> createState() => _SuginaEqualizerBarsState();
}

class _SuginaEqualizerBarsState extends State<SuginaEqualizerBars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  /// Phase offsets matching CSS `.eq i` delays (`0s`, `-0.34s`, `-0.20s` over `1.0s` full cycle).
  static const List<double> _phases = <double>[0.0, 0.34, 0.20];
  static const List<double> _baseFractions = <double>[0.75, 1.0, 0.75];
  static const List<double> _staticFractions = <double>[0.52, 0.86, 0.64];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(SuginaEqualizerBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final bool shouldAnimate =
        widget.isPlaying && !SuginaMotion.isReduced(context);
    if (shouldAnimate) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (_controller.isAnimating) {
      _controller.stop(canceled: false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _barScale(int index, double cycleValue) {
    final bool animate = widget.isPlaying && !SuginaMotion.isReduced(context);
    if (!animate) {
      return _staticFractions[index];
    }
    final double shifted = (cycleValue + _phases[index]) % 1.0;
    // Ping-pong triangle wave mapped through easeInOut to match `beat .5s alternate infinite ease-in-out`.
    final double tri = shifted <= 0.5 ? shifted * 2.0 : (1.0 - shifted) * 2.0;
    final double eased = Curves.easeInOut.transform(tri);
    return 1.0 - (1.0 - 0.29) * eased;
  }

  @override
  Widget build(BuildContext context) {
    final Color barColor = widget.color ?? context.sugina.tone;
    final double barWidth = (widget.width - 4) / 3;

    return Semantics(
      label: widget.isPlaying ? '正在播放' : '已暂停',
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (BuildContext context, Widget? _) {
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: List<Widget>.generate(3, (int i) {
                final double h = widget.height *
                    _baseFractions[i] *
                    _barScale(i, _controller.value);
                return Padding(
                  padding: EdgeInsets.only(left: i == 0 ? 0 : 2),
                  child: Container(
                    width: barWidth.clamp(2.0, 4.0).toDouble(),
                    height: h.clamp(3.0, widget.height).toDouble(),
                    decoration: BoxDecoration(
                      color: barColor,
                      borderRadius: const BorderRadius.all(Radius.circular(2)),
                    ),
                  ),
                );
              }),
            );
          },
        ),
      ),
    );
  }
}

/// Sugina V3.2 floating toast banner (`#phone #toast`):
/// Night surface with `#C7AC79` gold border, `#FFF8E9` text, and optional `#EFCD94` action.
class SuginaToastBanner extends StatelessWidget {
  const SuginaToastBanner({
    required this.message,
    super.key,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  static const Color _borderGold = Color(0xFFC7AC79);
  static const Color _textIvory = Color(0xFFFFF8E9);
  static const Color _actionGold = Color(0xFFEFCD94);

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;

    return Semantics(
      liveRegion: true,
      child: SuginaNightSurface(
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.toast),
        ),
        borderColor: _borderGold,
        borderWidth: 1,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: colors.shadow,
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ],
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: Text(
                message,
                style: SuginaTypography.body.copyWith(
                  fontSize: 14,
                  color: _textIvory,
                ),
              ),
            ),
            if (actionLabel != null && onAction != null) ...<Widget>[
              const SizedBox(width: 15),
              GestureDetector(
                onTap: onAction,
                behavior: HitTestBehavior.opaque,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 32,
                    minWidth: 32,
                  ),
                  child: Center(
                    widthFactor: 1,
                    child: Text(
                      actionLabel!,
                      style: SuginaTypography.body.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: _actionGold,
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

/// Internal compositing layer implementing CSS `mix-blend-mode` + `opacity`
/// via `Canvas.saveLayer`.
class _BlendLayer extends SingleChildRenderObjectWidget {
  const _BlendLayer({
    required this.blendMode,
    required this.opacity,
    required super.child,
  });

  final BlendMode blendMode;
  final double opacity;

  @override
  _RenderBlendLayer createRenderObject(BuildContext context) {
    return _RenderBlendLayer(blendMode: blendMode, opacity: opacity);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBlendLayer renderObject,
  ) {
    renderObject
      ..blendMode = blendMode
      ..opacity = opacity;
  }
}

class _RenderBlendLayer extends RenderProxyBox {
  _RenderBlendLayer({
    required BlendMode blendMode,
    required double opacity,
  })  : _blendMode = blendMode,
        _opacity = opacity;

  BlendMode _blendMode;
  BlendMode get blendMode => _blendMode;
  set blendMode(BlendMode value) {
    if (_blendMode == value) {
      return;
    }
    _blendMode = value;
    markNeedsPaint();
  }

  double _opacity;
  double get opacity => _opacity;
  set opacity(double value) {
    if (_opacity == value) {
      return;
    }
    _opacity = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child == null || _opacity <= 0.0) {
      return;
    }
    if (_blendMode == BlendMode.srcOver && _opacity >= 1.0) {
      context.paintChild(child, offset);
      return;
    }
    final Paint paint = Paint()
      ..blendMode = _blendMode
      ..color = Colors.white.withValues(
        alpha: _opacity.clamp(0.0, 1.0).toDouble(),
      );
    context.canvas.saveLayer(offset & size, paint);
    context.paintChild(child, offset);
    context.canvas.restore();
  }
}

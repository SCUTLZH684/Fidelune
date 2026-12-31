import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'fidelune_assets.dart';
import 'fidelune_buttons.dart';
import 'fidelune_icons.dart';
import 'fidelune_painting.dart';
import 'fidelune_panel.dart';
import 'fidelune_tokens.dart';

@immutable
class FideluneNavItem {
  const FideluneNavItem({required this.label, required this.icon});

  final String label;
  final FideluneGlyph icon;
}

/// 底部悬浮区：可选迷你播放器 + 四项导航；背景渐变不拦截触控。
class FideluneDock extends StatelessWidget {
  const FideluneDock({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onSelect,
    this.mini,
  });

  final List<FideluneNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onSelect;
  final Widget? mini;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final metrics = FideluneMetrics.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: FideluneGradients.dockFade(colors),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            FideluneMetrics.dockHorizontal,
            0,
            FideluneMetrics.dockHorizontal,
            metrics.bottomInset,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (mini != null) ...[mini!, const SizedBox(height: 5)],
              FideluneNavBar(
                items: items,
                currentIndex: currentIndex,
                onSelect: onSelect,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 四项底部导航（原型 `nav`）：圆角 14、纸色玻璃、选中金线与菱形。
class FideluneNavBar extends StatelessWidget {
  const FideluneNavBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onSelect,
  });

  final List<FideluneNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return SizedBox(
      height: FideluneMetrics.navHeight,
      child: FidelunePanel(
        radius: FideluneRadii.nav,
        color: colors.glass,
        paper: true,
        borderColor: colors.line,
        shadows: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 9,
            offset: const Offset(0, 2),
          ),
        ],
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: _NavButton(
                  item: items[i],
                  selected: i == currentIndex,
                  onTap: () => onSelect(i),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final FideluneNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final foreground = selected ? colors.ink : colors.mut;
    return FidelunePressable(
      onTap: onTap,
      semanticLabel: item.label,
      builder: (context, pressed) {
        return SizedBox(
          height: 44,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              if (selected)
                Positioned.fill(
                  child: CustomPaint(
                    painter: _NavGlowPainter(color: colors.tint),
                  ),
                ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FideluneIcon(item.icon, size: 20, color: foreground),
                  const SizedBox(height: 1),
                  Text(
                    item.label,
                    style: FideluneType.body(
                      size: 11,
                      weight: 550,
                      height: 1.36,
                      letterSpacing: 0.385,
                      color: foreground,
                    ),
                  ),
                ],
              ),
              if (selected) ...[
                Positioned(
                  top: -4,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Transform.rotate(
                      angle: math.pi / 4,
                      child: SizedBox(
                        width: 4,
                        height: 4,
                        child: ColoredBox(color: colors.gold),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: -3,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      width: 32,
                      height: 2,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            colors.gold.withValues(alpha: 0),
                            colors.gold,
                            colors.gold.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _NavGlowPainter extends CustomPainter {
  const _NavGlowPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rx = size.width / math.sqrt2;
    final ry = size.height / math.sqrt2;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(rx, ry);
    final shader = RadialGradient(
      colors: [color, color.withValues(alpha: 0)],
      stops: const [0.14, 0.70],
    ).createShader(Rect.fromCircle(center: Offset.zero, radius: 1));
    canvas.drawCircle(Offset.zero, 1, Paint()..shader = shader);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_NavGlowPainter old) => old.color != color;
}

/// 迷你播放器（原型 `.mini`）：圆角 13、夜景底、羽毛遮罩；星标与播放键独立。
class FideluneMiniPlayer extends StatelessWidget {
  const FideluneMiniPlayer({
    super.key,
    required this.title,
    required this.artist,
    required this.cover,
    required this.starred,
    this.playing = false,
    this.onOpen,
    this.onToggleStar,
    this.onTogglePlay,
  });

  final String title;
  final String artist;
  final Widget cover;
  final bool starred;
  final bool playing;
  final VoidCallback? onOpen;
  final VoidCallback? onToggleStar;
  final VoidCallback? onTogglePlay;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: FideluneMetrics.miniHeight,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(FideluneRadii.mini),
          boxShadow: [
            BoxShadow(
              color: FideluneFixedColors.miniShadow,
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            const Positioned.fill(child: FideluneNightBackground()),
            const Positioned.fill(
              child: IgnorePointer(child: _MiniFeathersOverlay()),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 3, 6, 3),
              child: Row(
                children: [
                  Expanded(
                    child: FidelunePressable(
                      onTap: onOpen,
                      semanticButton: false,
                      semanticLabel: '打开播放页',
                      builder: (context, pressed) {
                        return Row(
                          children: [
                            SizedBox(
                              width: 37,
                              height: 37,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  FideluneRadii.miniCover,
                                ),
                                child: cover,
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: FideluneType.book(
                                      size: 14,
                                      weight: 600,
                                      height: 1.27,
                                      letterSpacing: 0.42,
                                      color: FideluneFixedColors.miniText,
                                    ),
                                  ),
                                  Text(
                                    artist,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: FideluneType.body(
                                      size: 12,
                                      height: 1.25,
                                      color: FideluneFixedColors.miniMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  FideluneStarButton(
                    starred: starred,
                    size: 20,
                    color: FideluneFixedColors.miniText,
                    starredColor: FideluneFixedColors.miniFav,
                    onPressed: onToggleStar,
                  ),
                  FideluneIconButton(
                    icon: playing ? FideluneGlyph.pause : FideluneGlyph.play,
                    semanticLabel: playing ? '暂停' : '播放',
                    onPressed: onTogglePlay,
                    size: 20,
                    color: FideluneFixedColors.miniPlay,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniFeathersOverlay extends StatelessWidget {
  const _MiniFeathersOverlay();

  @override
  Widget build(BuildContext context) {
    return FideluneArtPaint(
      assets: const [FideluneAssets.feathers],
      painterBuilder: (images) =>
          _MiniFeathersPainter(images[FideluneAssets.feathers]),
    );
  }
}

class _MiniFeathersPainter extends CustomPainter {
  const _MiniFeathersPainter(this.image);

  final ui.Image? image;

  @override
  void paint(Canvas canvas, Size size) {
    final feathers = image;
    if (feathers == null) return;
    final box = Offset.zero & size;
    final width = size.width;
    final height =
        width / FideluneAssets.byAsset(FideluneAssets.feathers).aspectRatio;
    final dx = (size.width - width) / 2;
    final dy = (size.height - height) * 0.52;
    paintMaskedImage(
      canvas,
      feathers,
      box,
      dst: Rect.fromLTWH(dx, dy, width, height),
      opacity: 0.46,
      blendMode: BlendMode.screen,
      horizontalMask: const [
        AlphaStop(0.38, 0),
        AlphaStop(0.65, 1),
        AlphaStop(0.91, 0),
      ],
    );
  }

  @override
  bool shouldRepaint(_MiniFeathersPainter old) => old.image != image;
}

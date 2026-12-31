import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'fidelune_assets.dart';
import 'fidelune_buttons.dart';
import 'fidelune_icons.dart';
import 'fidelune_painting.dart';
import 'fidelune_panel.dart';
import 'fidelune_rows.dart';
import 'fidelune_tokens.dart';

/// 音源卡片（原型 `.source`）：本地音乐为夜景主卡，其余连接为未开放纸卡。
class FideluneSourceCard extends StatelessWidget {
  const FideluneSourceCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    this.onTap,
  });

  final String title;
  final String subtitle;
  final FideluneGlyph icon;

  /// 为空表示未开放：纸色禁用卡，不接收点击。
  final VoidCallback? onTap;

  bool get _primary => onTap != null;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    if (!_primary) {
      return Semantics(
        enabled: false,
        label: '$title，$subtitle',
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 110),
          child: FidelunePanel(
            radius: FideluneRadii.source,
            paper: true,
            borderColor: colors.line,
            insetShadowColor: colors.shadow,
            padding: const EdgeInsets.all(19),
            child: Row(
              children: [
                FideluneTileIcon(
                  icon: icon,
                  size: 56,
                  iconSize: 56 * 0.48,
                  color: colors.mut,
                  background: colors.soft,
                  radius: FideluneRadii.sourceTileIcon,
                  insetBorderColor: colors.thread,
                ),
                const SizedBox(width: 15),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: FideluneType.book(
                          size: 20,
                          weight: 620,
                          height: 1.27,
                          letterSpacing: 0.5,
                          color: colors.mut,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        subtitle,
                        style: FideluneType.body(size: 13, color: colors.mut),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final card = Container(
      constraints: const BoxConstraints(minHeight: 148),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(FideluneRadii.source),
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(FideluneRadii.source),
      ),
      child: Stack(
        children: [
          const Positioned.fill(child: FideluneNightBackground()),
          Positioned.fill(
            child: IgnorePointer(
              child: FideluneArtPaint(
                assets: const [FideluneAssets.origami],
                painterBuilder: (images) =>
                    _OrigamiPainter(images[FideluneAssets.origami]),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _SourcePrimaryRingsPainter()),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(19),
            child: Row(
              children: [
                FideluneTileIcon(
                  icon: icon,
                  size: 56,
                  iconSize: 56 * 0.48,
                  color: FideluneFixedColors.sourceIcon,
                  background: FideluneFixedColors.sourceIconBg,
                  circle: true,
                  insetBorderColor: colors.thread,
                ),
                const SizedBox(width: 15),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: FideluneType.book(
                          size: 20,
                          weight: 620,
                          height: 1.27,
                          letterSpacing: 0.5,
                          color: FideluneFixedColors.sourceText,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        subtitle,
                        style: FideluneType.body(
                          size: 13,
                          color: FideluneFixedColors.sourceSub,
                          shadows: const [
                            Shadow(
                              color: FideluneFixedColors.sourceSubShadow,
                              offset: Offset(0, 1),
                              blurRadius: 3,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                FideluneIcon(
                  FideluneGlyph.right,
                  size: 16,
                  color: const Color(0xFFFFFFFF),
                  shadows: const [
                    Shadow(color: Color(0xFF000000), blurRadius: 2),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return FidelunePressable(
      onTap: onTap,
      semanticLabel: '$title，$subtitle',
      builder: (context, pressed) => card,
    );
  }
}

class _OrigamiPainter extends CustomPainter {
  const _OrigamiPainter(this.image);

  final ui.Image? image;

  @override
  void paint(Canvas canvas, Size size) {
    final origami = image;
    if (origami == null) return;
    final box = Offset.zero & size;
    final height = size.height * 1.79;
    final width =
        height * FideluneAssets.byAsset(FideluneAssets.origami).aspectRatio;
    final dx = (size.width - width) * 0.51;
    final dy = (size.height - height) / 2;
    paintMaskedImage(
      canvas,
      origami,
      box,
      dst: Rect.fromLTWH(dx, dy, width, height),
      opacity: 0.9,
      ellipseMask: const EllipseMask(
        centerX: 0.74,
        centerY: 0.51,
        radiusX: 0.38,
        radiusY: 0.59,
        solidUntil: 0.26,
        transparentAt: 0.85,
      ),
    );
  }

  @override
  bool shouldRepaint(_OrigamiPainter old) => old.image != image;
}

class _SourcePrimaryRingsPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(
        rect,
        const Radius.circular(FideluneRadii.source),
      ),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        rect.deflate(2),
        const Radius.circular(FideluneRadii.source - 2),
      ),
      Paint()
        ..color = const Color(0xFF1D3F4C)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        rect.deflate(4.5),
        const Radius.circular(FideluneRadii.source - 4.5),
      ),
      Paint()
        ..color = const Color(0x77DFBC7D)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

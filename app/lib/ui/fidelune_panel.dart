import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'fidelune_assets.dart';
import 'fidelune_painting.dart';

/// 面板内嵌描边环（对应 CSS `box-shadow: inset ...`）。
@immutable
class FideluneInsetRing {
  const FideluneInsetRing({
    required this.inset,
    required this.width,
    required this.color,
  });

  final double inset;
  final double width;
  final Color color;
}

/// 共用面板：圆角、纸纹或渐变底、描边、内嵌环与阴影。
class FidelunePanel extends StatelessWidget {
  const FidelunePanel({
    super.key,
    required this.radius,
    this.color,
    this.gradientBuilder,
    this.paper = false,
    this.borderColor,
    this.rings = const [],
    this.shadows = const [],
    this.insetShadowColor,
    this.padding,
    this.child,
  });

  final double radius;
  final Color? color;
  final Gradient Function(Size size)? gradientBuilder;
  final bool paper;
  final Color? borderColor;
  final List<FideluneInsetRing> rings;
  final List<BoxShadow> shadows;
  final Color? insetShadowColor;
  final EdgeInsetsGeometry? padding;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final content = padding == null
        ? (child ?? const SizedBox.shrink())
        : Padding(padding: padding!, child: child);
    final painted = FideluneArtPaint(
      assets: paper ? const [FideluneAssets.paper] : const [],
      painterBuilder: (images) => _PanelBackgroundPainter(
        radius: radius,
        color: color,
        gradientBuilder: gradientBuilder,
        paperImage: paper ? images[FideluneAssets.paper] : null,
        insetShadowColor: insetShadowColor,
      ),
      foregroundPainterBuilder: (borderColor == null && rings.isEmpty)
          ? null
          : (images) => _PanelForegroundPainter(
              radius: radius,
              borderColor: borderColor,
              rings: rings,
            ),
      child: content,
    );
    final clipped = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: painted,
    );
    if (shadows.isEmpty) return clipped;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: shadows,
      ),
      clipBehavior: Clip.antiAlias,
      child: painted,
    );
  }
}

class _PanelBackgroundPainter extends CustomPainter {
  const _PanelBackgroundPainter({
    required this.radius,
    required this.color,
    required this.gradientBuilder,
    required this.paperImage,
    required this.insetShadowColor,
  });

  final double radius;
  final Color? color;
  final Gradient Function(Size size)? gradientBuilder;
  final ui.Image? paperImage;
  final Color? insetShadowColor;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    if (gradientBuilder != null) {
      canvas.drawRRect(
        rrect,
        Paint()..shader = gradientBuilder!(size).createShader(rect),
      );
    } else if (color != null) {
      canvas.drawRRect(rrect, Paint()..color = color!);
    }
    final paper = paperImage;
    if (paper != null) {
      canvas.save();
      canvas.clipRRect(rrect);
      final scale = 180 / paper.width;
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.ImageShader(
            paper,
            TileMode.repeated,
            TileMode.repeated,
            Matrix4.diagonal3Values(scale, scale, 1).storage,
          ),
      );
      canvas.restore();
    }
    if (insetShadowColor != null) {
      canvas.save();
      canvas.clipRRect(rrect);
      final paint = Paint()
        ..color = insetShadowColor!
        ..style = PaintingStyle.stroke
        ..strokeWidth = 16
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8);
      canvas.drawRRect(rrect.deflate(8), paint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_PanelBackgroundPainter old) {
    return old.radius != radius ||
        old.color != color ||
        old.gradientBuilder != gradientBuilder ||
        old.paperImage != paperImage ||
        old.insetShadowColor != insetShadowColor;
  }
}

class _PanelForegroundPainter extends CustomPainter {
  const _PanelForegroundPainter({
    required this.radius,
    required this.borderColor,
    required this.rings,
  });

  final double radius;
  final Color? borderColor;
  final List<FideluneInsetRing> rings;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    for (final ring in rings) {
      final inset = ring.inset + ring.width / 2;
      final rrect = RRect.fromRectAndRadius(
        rect.deflate(inset),
        Radius.circular((radius - inset).clamp(0, radius)),
      );
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = ring.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = ring.width,
      );
    }
    final border = borderColor;
    if (border != null) {
      final rrect = RRect.fromRectAndRadius(
        rect.deflate(0.5),
        Radius.circular((radius - 0.5).clamp(0, radius)),
      );
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = border
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(_PanelForegroundPainter old) {
    return old.radius != radius ||
        old.borderColor != borderColor ||
        old.rings != rings;
  }
}

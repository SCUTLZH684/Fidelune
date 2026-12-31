import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'fidelune_assets.dart';
import 'fidelune_painting.dart';
import 'fidelune_tokens.dart';

/// 页面场景类型；决定纸纹渐变、页底装饰与页眉插画。
enum FidelunePageKind { discover, source, library, settings }

/// 纸纹渐变、页底装饰与页眉插画；全部装饰层忽略触控。
class FideluneBackdrop extends StatelessWidget {
  const FideluneBackdrop({super.key, required this.kind, required this.child});

  final FidelunePageKind kind;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = FideluneThemeData.of(context);
    final metrics = FideluneMetrics.of(context);
    final scene = _sceneAsset(kind, theme.isDark);
    final before = _beforeAsset(kind);
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: RepaintBoundary(
            child: FideluneArtPaint(
              assets: [FideluneAssets.paper, before, ?scene],
              painterBuilder: (images) => _BackdropPainter(
                kind: kind,
                colors: theme.colors,
                dark: theme.isDark,
                topInset: metrics.topInset,
                images: images,
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

String? _sceneAsset(FidelunePageKind kind, bool dark) {
  return switch (kind) {
    FidelunePageKind.discover =>
      dark ? FideluneAssets.crescent : FideluneAssets.butterflies,
    FidelunePageKind.library =>
      dark ? FideluneAssets.nightSakura : FideluneAssets.sakura,
    FidelunePageKind.source =>
      dark ? FideluneAssets.dusk : FideluneAssets.bluebird,
    FidelunePageKind.settings => null,
  };
}

String _beforeAsset(FidelunePageKind kind) {
  return switch (kind) {
    FidelunePageKind.source ||
    FidelunePageKind.settings => FideluneAssets.feathers,
    _ => FideluneAssets.path,
  };
}

class _BackdropPainter extends CustomPainter {
  const _BackdropPainter({
    required this.kind,
    required this.colors,
    required this.dark,
    required this.topInset,
    required this.images,
  });

  final FidelunePageKind kind;
  final FideluneColors colors;
  final bool dark;
  final double topInset;
  final Map<String, ui.Image> images;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = FideluneGradients.mist(
          colors,
          size,
          leafSnow: kind == FidelunePageKind.source,
          petalSnow: kind == FidelunePageKind.settings,
        ).createShader(rect),
    );

    final paper = images[FideluneAssets.paper];
    if (paper != null) {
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
    }

    _paintBefore(canvas, size);
    _paintScene(canvas, size);
  }

  void _paintBefore(Canvas canvas, Size size) {
    final asset = _beforeAsset(kind);
    final image = images[asset];
    if (image == null) return;
    final aspect = FideluneAssets.byAsset(asset).aspectRatio;
    final isPath = asset == FideluneAssets.path;
    final height = (isPath ? 0.58 : 0.42) * size.height;
    final width = height * aspect;
    final dx = isPath ? (size.width - width) / 2 : (size.width - width) * 0.41;
    final dy = isPath ? size.height - height : (size.height - height) * 0.88;
    paintMaskedImage(
      canvas,
      image,
      Offset.zero & size,
      dst: Rect.fromLTWH(dx, dy, width, height),
      opacity: isPath ? (dark ? 0.10 : 0.13) : 0.34,
      blendMode: dark ? BlendMode.screen : BlendMode.multiply,
      verticalMask: isPath
          ? const [AlphaStop(0.48, 0), AlphaStop(1, 1)]
          : const [
              AlphaStop(0.52, 0),
              AlphaStop(0.68, 1),
              AlphaStop(0.82, 1),
              AlphaStop(0.94, 0),
            ],
    );
  }

  void _paintScene(Canvas canvas, Size size) {
    final asset = _sceneAsset(kind, dark);
    if (asset == null) return;
    final image = images[asset];
    if (image == null) return;
    final w = size.width;
    final top = topInset;
    final aspect = FideluneAssets.byAsset(asset).aspectRatio;
    final boxHeight = top + 90;
    final box = Rect.fromLTWH(0, 0, w, boxHeight);

    late final double widthFactor;
    late final double x;
    late final double y;
    late final double opacity;
    late final BlendMode blend;
    List<AlphaStop>? vertical;
    List<AlphaStop>? horizontal;

    if (!dark) {
      switch (kind) {
        case FidelunePageKind.discover:
          widthFactor = 1.28;
          x = 0.22 * w;
          y = top - 0.03 * w;
          opacity = 1;
          blend = BlendMode.multiply;
        case FidelunePageKind.library:
          widthFactor = 0.85;
          x = w - widthFactor * w;
          y = top - 0.16 * w;
          opacity = 1;
          blend = BlendMode.multiply;
        case FidelunePageKind.source:
          widthFactor = 0.79;
          x = w - widthFactor * w + 4;
          y = top - 0.17 * w;
          opacity = 1;
          blend = BlendMode.multiply;
        case FidelunePageKind.settings:
          return;
      }
    } else {
      switch (kind) {
        case FidelunePageKind.discover:
          widthFactor = 1.10;
          x = w - widthFactor * w;
          y = top - 0.06 * w;
          opacity = 0.87;
          blend = BlendMode.srcOver;
        case FidelunePageKind.library:
          widthFactor = 0.87;
          x = w - widthFactor * w;
          y = top + 32 - 0.135 * w;
          opacity = 0.79;
          blend = BlendMode.srcOver;
          vertical = [
            AlphaStop(((top - 8) / boxHeight).clamp(0, 1), 0),
            AlphaStop(((top + 16) / boxHeight).clamp(0, 1), 1),
            AlphaStop(((top + 47) / boxHeight).clamp(0, 1), 1),
            AlphaStop(((top + 74) / boxHeight).clamp(0, 1), 0),
          ];
          horizontal = const [
            AlphaStop(0.30, 0),
            AlphaStop(0.48, 1),
            AlphaStop(0.65, 1),
            AlphaStop(0.78, 0),
          ];
        case FidelunePageKind.source:
          widthFactor = 0.88;
          x = w - widthFactor * w;
          y = top - 0.25 * w;
          opacity = 0.87;
          blend = BlendMode.srcOver;
        case FidelunePageKind.settings:
          return;
      }
    }
    if (vertical == null) {
      vertical = [
        AlphaStop(((top - 11) / boxHeight).clamp(0, 1), 0),
        AlphaStop(((top + 16) / boxHeight).clamp(0, 1), 1),
        AlphaStop(((top + 40) / boxHeight).clamp(0, 1), 1),
        AlphaStop(((top + 87) / boxHeight).clamp(0, 1), 0),
      ];
      horizontal = const [
        AlphaStop(0.22, 0),
        AlphaStop(0.51, 1),
        AlphaStop(0.72, 1),
        AlphaStop(0.97, 0),
      ];
    }
    final width = widthFactor * w;
    final height = width / aspect;
    paintMaskedImage(
      canvas,
      image,
      box,
      dst: Rect.fromLTWH(x, y, width, height),
      opacity: opacity,
      blendMode: blend,
      verticalMask: vertical,
      horizontalMask: horizontal,
    );
  }

  @override
  bool shouldRepaint(_BackdropPainter old) {
    return old.kind != kind ||
        old.colors != colors ||
        old.dark != dark ||
        old.topInset != topInset ||
        old.images != images;
  }
}

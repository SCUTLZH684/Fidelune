import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'fidelune_assets.dart';
import 'fidelune_tokens.dart';

/// 透明度遮罩停靠点：位置为相对遮罩盒子的 0..1，alpha 为 0..1。
@immutable
class AlphaStop {
  const AlphaStop(this.position, this.alpha);

  final double position;
  final double alpha;
}

@immutable
class EllipseMask {
  const EllipseMask({
    required this.centerX,
    required this.centerY,
    required this.radiusX,
    required this.radiusY,
    this.solidUntil = 0.26,
    this.transparentAt = 0.85,
  });

  final double centerX;
  final double centerY;
  final double radiusX;
  final double radiusY;
  final double solidUntil;
  final double transparentAt;
}

/// 解析一组 [ImageProvider] 后以 [ui.Image] 交给 painter；供需要混合与遮罩的装饰层复用。
class FideluneArtPaint extends StatefulWidget {
  const FideluneArtPaint({
    super.key,
    required this.assets,
    required this.painterBuilder,
    this.foregroundPainterBuilder,
    this.child,
  });

  final List<String> assets;
  final CustomPainter Function(Map<String, ui.Image> images) painterBuilder;
  final CustomPainter Function(Map<String, ui.Image> images)?
  foregroundPainterBuilder;
  final Widget? child;

  @override
  State<FideluneArtPaint> createState() => _FideluneArtPaintState();
}

class _FideluneArtPaintState extends State<FideluneArtPaint> {
  final Map<String, ui.Image> _images = {};
  final List<ImageStreamListener> _listeners = [];
  final List<ImageStream> _streams = [];
  bool _disposed = false;
  bool _resolving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_streams.isEmpty) {
      _resolving = true;
      final configuration = createLocalImageConfiguration(context);
      for (final asset in widget.assets) {
        final stream = AssetImage(asset).resolve(configuration);
        final listener = ImageStreamListener((info, _) {
          if (_disposed) return;
          _images[asset] = info.image;
          if (!_resolving) setState(() {});
        }, onError: (_, _) {});
        stream.addListener(listener);
        _streams.add(stream);
        _listeners.add(listener);
      }
      _resolving = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (var i = 0; i < _streams.length; i++) {
      _streams[i].removeListener(_listeners[i]);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = Map<String, ui.Image>.of(_images);
    return CustomPaint(
      painter: widget.painterBuilder(snapshot),
      foregroundPainter: widget.foregroundPainterBuilder?.call(snapshot),
      size: widget.child == null ? Size.infinite : Size.zero,
      child: widget.child,
    );
  }
}

/// 在 [box] 内绘制图片：支持透明度、混合模式、纵向/横向渐变遮罩与椭圆径向遮罩。
void paintMaskedImage(
  Canvas canvas,
  ui.Image image,
  Rect box, {
  required Rect dst,
  double opacity = 1,
  BlendMode blendMode = BlendMode.srcOver,
  List<AlphaStop>? verticalMask,
  List<AlphaStop>? horizontalMask,
  EllipseMask? ellipseMask,
}) {
  final needsLayer =
      blendMode != BlendMode.srcOver ||
      opacity < 1 ||
      verticalMask != null ||
      horizontalMask != null ||
      ellipseMask != null;
  if (needsLayer) {
    canvas.saveLayer(box, Paint()..blendMode = blendMode);
  }
  canvas.save();
  canvas.clipRect(box);
  final paint = Paint()
    ..filterQuality = FilterQuality.medium
    ..isAntiAlias = true;
  if (opacity < 1) {
    paint.color = Color.fromRGBO(255, 255, 255, opacity);
  }
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    dst,
    paint,
  );
  if (verticalMask != null) {
    final gradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        for (final stop in verticalMask)
          Color.fromRGBO(255, 255, 255, stop.alpha),
      ],
      stops: [for (final stop in verticalMask) stop.position],
    );
    canvas.drawRect(
      box,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = gradient.createShader(box),
    );
  }
  if (horizontalMask != null) {
    final gradient = LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [
        for (final stop in horizontalMask)
          Color.fromRGBO(255, 255, 255, stop.alpha),
      ],
      stops: [for (final stop in horizontalMask) stop.position],
    );
    canvas.drawRect(
      box,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = gradient.createShader(box),
    );
  }
  if (ellipseMask != null) {
    canvas.save();
    canvas.translate(
      box.left + box.width * ellipseMask.centerX,
      box.top + box.height * ellipseMask.centerY,
    );
    canvas.scale(
      box.width * ellipseMask.radiusX,
      box.height * ellipseMask.radiusY,
    );
    final shader = RadialGradient(
      colors: const [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
      stops: [ellipseMask.solidUntil, ellipseMask.transparentAt],
    ).createShader(Rect.fromCircle(center: Offset.zero, radius: 1));
    // 覆盖整个盒子的局部矩形，使椭圆外区域也被 dstIn 清零。
    canvas.drawRect(
      const Rect.fromLTRB(-4, -4, 4, 4),
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = shader,
    );
    canvas.restore();
  }
  canvas.restore();
  if (needsLayer) {
    canvas.restore();
  }
}

/// 按 CSS `background-size: cover` 与 `background-position` 计算目标矩形。
Rect coverRect(Size imageSize, Rect box, Alignment alignment) {
  final scale = (box.width / imageSize.width) > (box.height / imageSize.height)
      ? box.width / imageSize.width
      : box.height / imageSize.height;
  final width = imageSize.width * scale;
  final height = imageSize.height * scale;
  final dx = (box.width - width) * (alignment.x + 1) / 2;
  final dy = (box.height - height) * (alignment.y + 1) / 2;
  return Rect.fromLTWH(box.left + dx, box.top + dy, width, height);
}

/// 夜景底（`--night`）：雪图 cover + 115° 渐变，用于迷你播放器、轻提示与主音源卡。
class FideluneNightBackground extends StatelessWidget {
  const FideluneNightBackground({super.key});

  @override
  Widget build(BuildContext context) {
    return FideluneArtPaint(
      assets: const [FideluneAssets.snow],
      painterBuilder: (images) =>
          _NightBackgroundPainter(images[FideluneAssets.snow]),
    );
  }
}

class _NightBackgroundPainter extends CustomPainter {
  const _NightBackgroundPainter(this.image);

  final ui.Image? image;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    final snow = image;
    if (snow != null) {
      final dst = coverRect(
        Size(snow.width.toDouble(), snow.height.toDouble()),
        box,
        const Alignment(0, 0.06),
      );
      canvas.drawImageRect(
        snow,
        Rect.fromLTWH(0, 0, snow.width.toDouble(), snow.height.toDouble()),
        dst,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
    canvas.drawRect(
      box,
      Paint()..shader = FideluneGradients.night(size).createShader(box),
    );
  }

  @override
  bool shouldRepaint(_NightBackgroundPainter old) => old.image != image;
}

/// 页面纸纹：`paper.svg` 栅格化为 180 × 180 逻辑尺寸平铺。
class FidelunePaperTexture extends StatelessWidget {
  const FidelunePaperTexture({super.key, this.tileSize = 180});

  final double tileSize;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: FideluneArtPaint(
        assets: const [FideluneAssets.paper],
        painterBuilder: (images) {
          final image = images[FideluneAssets.paper];
          if (image == null) return const _EmptyPainter();
          return _PaperPainter(image, tileSize);
        },
      ),
    );
  }
}

/// 按盒子尺寸生成 CSS 角度渐变背景。
class FideluneGradientFill extends StatelessWidget {
  const FideluneGradientFill({
    super.key,
    required this.gradientBuilder,
    this.child,
  });

  final Gradient Function(Size size) gradientBuilder;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _GradientFillPainter(gradientBuilder),
      child: child,
    );
  }
}

class _GradientFillPainter extends CustomPainter {
  const _GradientFillPainter(this.gradientBuilder);

  final Gradient Function(Size size) gradientBuilder;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()..shader = gradientBuilder(size).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_GradientFillPainter old) =>
      old.gradientBuilder != gradientBuilder;
}

class _EmptyPainter extends CustomPainter {
  const _EmptyPainter();

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _PaperPainter extends CustomPainter {
  const _PaperPainter(this.image, this.tileSize);

  final ui.Image image;
  final double tileSize;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = tileSize / image.width;
    final matrix = Matrix4.diagonal3Values(scale, scale, 1).storage;
    final shader = ui.ImageShader(
      image,
      TileMode.repeated,
      TileMode.repeated,
      matrix,
    );
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_PaperPainter old) =>
      old.image != image || old.tileSize != tileSize;
}

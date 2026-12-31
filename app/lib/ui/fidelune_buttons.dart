import 'package:flutter/widgets.dart';

import 'fidelune_icons.dart';
import 'fidelune_tokens.dart';

/// 通用可按压容器：按压透明度 0.62、禁用 0.4，无 Material 水波纹。
class FidelunePressable extends StatefulWidget {
  const FidelunePressable({
    super.key,
    required this.onTap,
    required this.builder,
    this.semanticLabel,
    this.semanticButton = true,
    this.disabledOpacity = 0.4,
  });

  final VoidCallback? onTap;
  final Widget Function(BuildContext context, bool pressed) builder;
  final String? semanticLabel;
  final bool semanticButton;
  final double disabledOpacity;

  @override
  State<FidelunePressable> createState() => _FidelunePressableState();
}

class _FidelunePressableState extends State<FidelunePressable> {
  bool _pressed = false;

  @override
  void didUpdateWidget(FidelunePressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null && _pressed) _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      button: widget.semanticButton,
      enabled: enabled,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: widget.onTap,
        child: AnimatedOpacity(
          opacity: !enabled ? widget.disabledOpacity : (_pressed ? 0.62 : 1.0),
          duration: FideluneMotion.resolve(context, FideluneMotion.pressFade),
          child: widget.builder(context, _pressed),
        ),
      ),
    );
  }
}

/// 图标按钮：最小 44 × 44 触控区。
class FideluneIconButton extends StatelessWidget {
  const FideluneIconButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    this.onPressed,
    this.size = 22,
    this.color,
    this.filled = false,
    this.shadows = const [],
  });

  final FideluneGlyph icon;
  final String semanticLabel;
  final VoidCallback? onPressed;
  final double size;
  final Color? color;
  final bool filled;
  final List<Shadow> shadows;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return FidelunePressable(
      onTap: onPressed,
      semanticLabel: semanticLabel,
      builder: (context, pressed) {
        return SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: FideluneIcon(
              icon,
              size: size,
              color: color ?? colors.text,
              filled: filled,
              shadows: shadows,
            ),
          ),
        );
      },
    );
  }
}

/// 文本链接按钮（原型 `.link`）：15 / 540，最小 44 触控。
class FideluneLinkButton extends StatelessWidget {
  const FideluneLinkButton({
    super.key,
    required this.label,
    this.onPressed,
    this.color,
    this.fontSize = 15,
    this.fontWeight = 540,
  });

  final String label;
  final VoidCallback? onPressed;
  final Color? color;
  final double fontSize;
  final int fontWeight;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return FidelunePressable(
      onTap: onPressed,
      semanticLabel: label,
      builder: (context, pressed) {
        return ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: FideluneMetrics.touchTarget,
            minHeight: FideluneMetrics.touchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                style: FideluneType.body(
                  size: fontSize,
                  weight: fontWeight,
                  color: color ?? colors.tone,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 主按钮（原型 `.primary`）：夜景底、金线内环、圆角 8。
class FidelunePrimaryButton extends StatelessWidget {
  const FidelunePrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.minHeight = 49,
    this.expand = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final FideluneGlyph? icon;
  final double minHeight;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return FidelunePressable(
      onTap: onPressed,
      semanticLabel: label,
      builder: (context, pressed) {
        return Container(
          width: expand ? double.infinity : null,
          constraints: BoxConstraints(
            minHeight: minHeight,
            minWidth: FideluneMetrics.touchTarget,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(FideluneRadii.primaryButton),
            boxShadow: [
              BoxShadow(
                color: colors.shadow,
                blurRadius: 9,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: CustomPaint(
            painter: _PrimaryButtonPainter(),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    FideluneIcon(
                      icon!,
                      size: 20,
                      color: FideluneFixedColors.primaryText,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    label,
                    style: FideluneType.body(
                      size: 15,
                      weight: 560,
                      color: FideluneFixedColors.primaryText,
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

class _PrimaryButtonPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    const radius = FideluneRadii.primaryButton;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(radius));
    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(
      rect,
      Paint()..shader = FideluneGradients.night(size).createShader(rect),
    );
    canvas.drawRRect(
      rrect.deflate(0.5),
      Paint()
        ..color = FideluneFixedColors.primaryRingOuter
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.drawRRect(
      rrect.deflate(2),
      Paint()
        ..color = FideluneFixedColors.primaryRingMid
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.drawRRect(
      rrect.deflate(3.5),
      Paint()
        ..color = FideluneFixedColors.primaryRingInner
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 次要按钮（原型 `.minor`）：纸色卡、圆角 9、细描边。
class FideluneMinorButton extends StatelessWidget {
  const FideluneMinorButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.color,
  });

  final String label;
  final VoidCallback? onPressed;
  final FideluneGlyph? icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return FidelunePressable(
      onTap: onPressed,
      semanticLabel: label,
      builder: (context, pressed) {
        return Container(
          constraints: const BoxConstraints(
            minHeight: FideluneMetrics.touchTarget,
            minWidth: FideluneMetrics.touchTarget,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(FideluneRadii.toast),
            boxShadow: [
              BoxShadow(
                color: colors.shadow,
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: CustomPaint(
            painter: _CardstockPainter(
              colors: colors,
              radius: FideluneRadii.toast,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    FideluneIcon(icon!, size: 20, color: color ?? colors.ink),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    label,
                    style: FideluneType.body(
                      size: 15,
                      weight: 560,
                      color: color ?? colors.ink,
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

class _CardstockPainter extends CustomPainter {
  const _CardstockPainter({required this.colors, required this.radius});

  final FideluneColors colors;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    canvas.drawRRect(
      rrect,
      Paint()
        ..shader = FideluneGradients.cardstock(colors, size).createShader(rect),
    );
    canvas.drawRRect(
      rrect.deflate(0.5),
      Paint()
        ..color = colors.line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_CardstockPainter old) =>
      old.colors != colors || old.radius != radius;
}

/// 标签（原型 `.pill`）：视觉高 36，触控区保持 44。
class FidelunePill extends StatelessWidget {
  const FidelunePill({
    super.key,
    required this.label,
    this.onPressed,
    this.selected = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final visual = Container(
      height: 36,
      constraints: const BoxConstraints(minWidth: 44),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(FideluneRadii.pill),
        color: selected ? colors.ink : null,
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: CustomPaint(
        painter: selected
            ? null
            : _CardstockPainter(colors: colors, radius: FideluneRadii.pill),
        foregroundPainter: selected
            ? _PillSelectedBorderPainter(color: colors.line)
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              style: FideluneType.body(
                size: 14,
                weight: 560,
                color: selected ? colors.ivory : colors.tone,
              ),
            ),
          ),
        ),
      ),
    );
    if (onPressed == null) return visual;
    return FidelunePressable(
      onTap: onPressed,
      semanticLabel: label,
      builder: (context, pressed) {
        return SizedBox(
          height: FideluneMetrics.touchTarget,
          child: Center(widthFactor: 1, child: visual),
        );
      },
    );
  }
}

class _PillSelectedBorderPainter extends CustomPainter {
  const _PillSelectedBorderPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.5),
      const Radius.circular(FideluneRadii.pill),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_PillSelectedBorderPainter old) => old.color != color;
}

/// 收藏星标按钮：状态变色，点按 290 ms 缩放反馈（减少动态效果时省略）。
class FideluneStarButton extends StatefulWidget {
  const FideluneStarButton({
    super.key,
    required this.starred,
    this.onPressed,
    this.size = 23,
    this.color,
    this.starredColor,
    this.semanticLabel,
  });

  final bool starred;
  final VoidCallback? onPressed;
  final double size;
  final Color? color;
  final Color? starredColor;
  final String? semanticLabel;

  @override
  State<FideluneStarButton> createState() => _FideluneStarButtonState();
}

class _FideluneStarButtonState extends State<FideluneStarButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: FideluneMotion.favoritePulse,
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.19), weight: 50),
    TweenSequenceItem(tween: Tween(begin: 1.19, end: 1.0), weight: 50),
  ]).animate(_controller);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final label = widget.semanticLabel ?? (widget.starred ? '取消收藏' : '收藏');
    return FidelunePressable(
      onTap: widget.onPressed == null
          ? null
          : () {
              if (!MediaQuery.disableAnimationsOf(context)) {
                _controller.forward(from: 0);
              }
              widget.onPressed!();
            },
      semanticLabel: label,
      builder: (context, pressed) {
        return SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: ScaleTransition(
              scale: _scale,
              child: FideluneIcon(
                FideluneGlyph.star,
                size: widget.size,
                filled: widget.starred,
                color: widget.starred
                    ? (widget.starredColor ?? colors.star)
                    : (widget.color ?? colors.text),
              ),
            ),
          ),
        );
      },
    );
  }
}

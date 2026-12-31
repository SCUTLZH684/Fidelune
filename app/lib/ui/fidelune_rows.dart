import 'package:flutter/widgets.dart';

import 'fidelune_buttons.dart';
import 'fidelune_icons.dart';
import 'fidelune_panel.dart';
import 'fidelune_tokens.dart';

/// 列表行（原型 `.row`）：最小高 54，水平留白由内容区提供。
class FideluneRow extends StatelessWidget {
  const FideluneRow({
    super.key,
    this.leading,
    this.title,
    this.subtitle,
    this.end,
    this.trailing,
    this.onTap,
    this.showChevron = false,
    this.showTopDivider = false,
    this.dividerGradient = false,
    this.danger = false,
    this.titleStyle,
    this.semanticLabel,
  });

  final Widget? leading;
  final String? title;
  final String? subtitle;
  final String? end;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool showChevron;
  final bool showTopDivider;
  final bool dividerGradient;
  final bool danger;
  final TextStyle? titleStyle;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final labelStyle =
        titleStyle ??
        FideluneType.body(
          size: 16,
          color: danger ? colors.danger : colors.text,
        );
    return LayoutBuilder(
      builder: (context, constraints) {
        final children = <Widget>[];
        if (leading != null) {
          children.add(leading!);
          children.add(const SizedBox(width: 13));
        }
        children.add(
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (title != null)
                  Text(
                    title!,
                    style: labelStyle,
                    softWrap: true,
                    overflow: TextOverflow.visible,
                  ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: FideluneType.body(
                      size: 14,
                      height: 1.45,
                      color: colors.mut,
                    ),
                  ),
              ],
            ),
          ),
        );
        if (end != null) {
          children.add(const SizedBox(width: 13));
          children.add(
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth * 0.55,
              ),
              child: Text(
                end!,
                textAlign: TextAlign.right,
                style: FideluneType.body(size: 14, color: colors.mut),
              ),
            ),
          );
        }
        if (trailing != null) {
          children.add(const SizedBox(width: 13));
          children.add(trailing!);
        }
        if (showChevron) {
          children.add(const SizedBox(width: 7));
          children.add(
            Opacity(
              opacity: 0.73,
              child: FideluneIcon(
                FideluneGlyph.right,
                size: 16,
                color: colors.gold,
              ),
            ),
          );
        }
        final baseContent = ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 54),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: children),
          ),
        );
        final Widget content;
        if (onTap != null) {
          content = FidelunePressable(
            onTap: onTap,
            semanticButton: false,
            semanticLabel: semanticLabel ?? title,
            builder: (context, pressed) => baseContent,
          );
        } else {
          content = baseContent;
        }
        if (!showTopDivider) return content;
        return Stack(
          children: [
            content,
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: dividerGradient ? null : colors.line,
                  gradient: dividerGradient
                      ? FideluneGradients.chevronRule(colors)
                      : null,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 分组容器（原型 `.group`）：圆角 10、纸色卡、内部分隔线。
class FideluneGroup extends StatelessWidget {
  const FideluneGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(
          SizedBox(
            height: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: FideluneGradients.chevronRule(colors),
              ),
            ),
          ),
        );
      }
      rows.add(children[i]);
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 18),
      child: FidelunePanel(
        radius: FideluneRadii.group,
        gradientBuilder: (size) => FideluneGradients.cardstock(colors, size),
        borderColor: colors.line,
        shadows: [
          BoxShadow(
            color: FideluneFixedColors.groupShadow,
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
        padding: const EdgeInsets.symmetric(horizontal: 15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: rows,
        ),
      ),
    );
  }
}

/// 图标方块（原型 `.tileIcon`）：圆角 6、雾色底、细描边，或分组内的圆形浅染底。
class FideluneTileIcon extends StatelessWidget {
  const FideluneTileIcon({
    super.key,
    required this.icon,
    this.size = 56,
    this.iconSize,
    this.color,
    this.background,
    this.gradientBuilder,
    this.radius = FideluneRadii.tileIcon,
    this.circle = false,
    this.insetBorderColor,
  });

  final FideluneGlyph icon;
  final double size;
  final double? iconSize;
  final Color? color;
  final Color? background;
  final Gradient Function(Size size)? gradientBuilder;
  final double radius;
  final bool circle;
  final Color? insetBorderColor;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final resolvedRadius = circle ? size / 2 : radius;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _TileIconPainter(
          colors: colors,
          radius: resolvedRadius,
          background: background,
          gradientBuilder: gradientBuilder,
          insetBorderColor: insetBorderColor ?? colors.thread,
        ),
        child: Center(
          child: FideluneIcon(
            icon,
            size: iconSize ?? size * 0.48,
            color: color ?? colors.tone,
          ),
        ),
      ),
    );
  }
}

class _TileIconPainter extends CustomPainter {
  const _TileIconPainter({
    required this.colors,
    required this.radius,
    required this.background,
    required this.gradientBuilder,
    required this.insetBorderColor,
  });

  final FideluneColors colors;
  final double radius;
  final Color? background;
  final Gradient Function(Size size)? gradientBuilder;
  final Color insetBorderColor;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    if (gradientBuilder != null) {
      canvas.drawRRect(
        rrect,
        Paint()..shader = gradientBuilder!(size).createShader(rect),
      );
    } else {
      canvas.drawRRect(rrect, Paint()..color = background ?? colors.soft);
    }
    canvas.drawRRect(
      rrect.deflate(0.5),
      Paint()
        ..color = insetBorderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_TileIconPainter old) {
    return old.radius != radius ||
        old.background != background ||
        old.gradientBuilder != gradientBuilder ||
        old.insetBorderColor != insetBorderColor ||
        old.colors != colors;
  }
}

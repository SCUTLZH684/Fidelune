import 'package:flutter/widgets.dart';

import 'fidelune_buttons.dart';
import 'fidelune_icons.dart';
import 'fidelune_tokens.dart';

/// 页眉（原型 `.head`）：一级页为根页眉（标题 30/25 + 操作），子页为返回页眉。
class FideluneHeader extends StatelessWidget {
  const FideluneHeader.root({
    super.key,
    required this.title,
    this.actions = const [],
  }) : isRoot = true,
       onBack = null;

  const FideluneHeader.sub({
    super.key,
    required this.title,
    this.onBack,
    this.actions = const [],
  }) : isRoot = false;

  final String title;
  final bool isRoot;
  final VoidCallback? onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final metrics = FideluneMetrics.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (isRoot) {
          final titleStyle = FideluneType.book(
            size: metrics.rootTitleSize,
            weight: 620,
            height: 1.27,
            letterSpacing: metrics.rootTitleSize * 0.11,
            color: colors.text,
          );
          return SizedBox(
            height: metrics.rootHeadHeight,
            child: Stack(
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: metrics.horizontalPadding,
                      right: 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: titleStyle,
                          ),
                        ),
                        ...actions,
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: width * 0.04,
                  right: width * 0.04,
                  bottom: 0,
                  height: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: FideluneGradients.rootHeadRule(colors),
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        final subTitleStyle = FideluneType.book(
          size: 18,
          weight: 620,
          height: 1.36,
          letterSpacing: 0.45,
          color: colors.text,
          shadows: [Shadow(color: colors.bg, blurRadius: 10)],
        );
        return SizedBox(
          height: FideluneMetrics.subHeadHeight,
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      if (onBack != null)
                        FideluneIconButton(
                          icon: FideluneGlyph.back,
                          semanticLabel: '返回',
                          onPressed: onBack,
                          size: 24,
                          color: colors.ink,
                        )
                      else
                        const SizedBox(width: 44),
                      const Spacer(),
                      ...actions,
                    ],
                  ),
                ),
              ),
              Positioned(
                left: width * 0.23,
                right: width * 0.23,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Text(
                      title,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: subTitleStyle,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: width * 0.12,
                right: width * 0.12,
                bottom: 1,
                height: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: FideluneGradients.rule(colors),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

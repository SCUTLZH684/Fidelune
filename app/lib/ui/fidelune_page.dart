import 'package:flutter/material.dart';

import 'fidelune_backdrop.dart';
import 'fidelune_tokens.dart';

/// 页面骨架：纸纹场景 + 页眉 + 可滚动内容 + 底部悬浮区。
class FidelunePage extends StatelessWidget {
  const FidelunePage({
    super.key,
    required this.kind,
    required this.header,
    required this.content,
    this.dock,
    this.hasMini = false,
    this.scrollController,
  });

  final FidelunePageKind kind;
  final Widget header;
  final Widget content;
  final Widget? dock;
  final bool hasMini;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    final metrics = FideluneMetrics.of(context);
    return FideluneBackdrop(
      kind: kind,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.only(top: metrics.topInset),
              child: Column(
                children: [
                  header,
                  Expanded(
                    child: SingleChildScrollView(
                      controller: scrollController,
                      padding: EdgeInsets.fromLTRB(
                        metrics.horizontalPadding,
                        0,
                        metrics.horizontalPadding,
                        metrics.contentBottomInset(hasMini: hasMini),
                      ),
                      child: content,
                    ),
                  ),
                ],
              ),
            ),
            if (dock != null)
              Positioned(left: 0, right: 0, bottom: 0, child: dock!),
          ],
        ),
      ),
    );
  }
}

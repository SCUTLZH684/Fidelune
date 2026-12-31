import 'package:flutter/widgets.dart';

import 'fidelune_buttons.dart';
import 'fidelune_tokens.dart';

/// 专辑卡片（原型 `.card`）：方形封面圆角 5，下方标题与艺术家。
class FideluneAlbumCard extends StatelessWidget {
  const FideluneAlbumCard({
    super.key,
    required this.title,
    required this.artist,
    required this.cover,
    this.onTap,
  });

  final String title;
  final String artist;
  final Widget cover;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return FidelunePressable(
      onTap: onTap,
      semanticButton: false,
      semanticLabel: '$title，$artist',
      builder: (context, pressed) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(FideluneRadii.cover),
                  boxShadow: const [
                    BoxShadow(
                      color: FideluneFixedColors.cardShadow,
                      blurRadius: 8,
                      offset: Offset(0, 3),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: SizedBox.expand(child: cover),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: FideluneType.book(
                size: 15,
                weight: 550,
                height: 1.32,
                letterSpacing: 0.15,
                color: colors.text,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              artist,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: FideluneType.body(
                size: 13,
                height: 1.32,
                color: colors.mut,
              ),
            ),
          ],
        );
      },
    );
  }
}

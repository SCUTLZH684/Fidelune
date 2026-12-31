import 'package:fidelune/ui/fidelune_icons.dart';
import 'package:fidelune/ui/fidelune_theme.dart';
import 'package:fidelune/ui/fidelune_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('全部原型图标路径可解析且落在各自 viewBox 内', () {
    expect(fideluneGlyphData.keys.toSet(), FideluneGlyph.values.toSet());
    for (final glyph in FideluneGlyph.values) {
      final data = fideluneGlyphData[glyph]!;
      final path = fideluneGlyphPath(glyph);
      final bounds = path.getBounds();
      expect(bounds.isEmpty, isFalse, reason: '$glyph 路径为空');
      expect(bounds.left, greaterThanOrEqualTo(data.viewBox.left - 0.6));
      expect(bounds.top, greaterThanOrEqualTo(data.viewBox.top - 0.6));
      expect(bounds.right, lessThanOrEqualTo(data.viewBox.right + 0.6));
      expect(bounds.bottom, lessThanOrEqualTo(data.viewBox.bottom + 0.6));
    }
  });

  test('发现图标使用 534×400 viewBox 且为实心；more/play/pause/next 为实心', () {
    final discover = fideluneGlyphData[FideluneGlyph.discover]!;
    expect(discover.viewBox, const Rect.fromLTWH(360, 437, 534, 400));
    expect(discover.solid, isTrue);
    final solids = FideluneGlyph.values
        .where((glyph) => fideluneGlyphData[glyph]!.solid)
        .toSet();
    expect(solids, {
      FideluneGlyph.discover,
      FideluneGlyph.more,
      FideluneGlyph.play,
      FideluneGlyph.pause,
      FideluneGlyph.next,
    });
  });

  test('圆弧近似正确：circle 外接矩形与 24 格圆弧范围一致', () {
    final bounds = fideluneGlyphPath(FideluneGlyph.circle).getBounds();
    expect(bounds.left, closeTo(2, 0.2));
    expect(bounds.top, closeTo(2, 0.2));
    expect(bounds.width, closeTo(20, 0.2));
    expect(bounds.height, closeTo(20, 0.2));
  });

  testWidgets('图标尺寸：发现图标宽 1.35 倍，其余为方形；不接收触控', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: FideluneTheme.light(),
        home: const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              FideluneIcon(FideluneGlyph.discover, size: 20),
              FideluneIcon(FideluneGlyph.signal, size: 20),
            ],
          ),
        ),
      ),
    );
    final sizes = tester
        .widgetList<SizedBox>(
          find.descendant(
            of: find.byType(FideluneIcon),
            matching: find.byType(SizedBox),
          ),
        )
        .toList();
    expect(sizes[0].width, 27);
    expect(sizes[0].height, 20);
    expect(sizes[1].width, 20);
    expect(sizes[1].height, 20);
    expect(FideluneMetrics.iconStroke, 1.55);
    final ignoring = tester.widgetList<IgnorePointer>(
      find.descendant(
        of: find.byType(FideluneIcon),
        matching: find.byType(IgnorePointer),
      ),
    );
    expect(ignoring.every((widget) => widget.ignoring), isTrue);
  });
}

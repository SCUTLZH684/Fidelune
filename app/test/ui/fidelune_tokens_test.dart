import 'package:fidelune/app/fidelune_app.dart';
import 'package:fidelune/ui/fidelune_theme.dart';
import 'package:fidelune/ui/fidelune_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('浅深 19 项全局颜色与 V §3 令牌表一致', () {
    const light = <String, int>{
      'bg': 0xFFFAF8F1,
      'text': 0xFF182E43,
      'tone': 0xFF245A73,
      'mut': 0xFF586571,
      'soft': 0xFFE9EDEB,
      'glass': 0xF5FCFAF3,
      'line': 0x2A465B67,
      'star': 0xFFA14039,
      'gold': 0xFF916531,
      'thread': 0x78AC8858,
      'shadow': 0x1B152C41,
      'tint': 0xFFDCE7E8,
      'ink': 0xFF163952,
      'ivory': 0xFFFFF9E9,
      'danger': 0xFFAA2E32,
      'snow': 0xFFE3EEEF,
      'leaf': 0xFFE1E9DD,
      'petal': 0xFFF7EBE7,
      'cloud': 0xFFCDDFE9,
    };
    const dark = <String, int>{
      'bg': 0xFF111C29,
      'text': 0xFFFBF4DF,
      'tone': 0xFFA1D8E9,
      'mut': 0xFFB0BFCB,
      'soft': 0xFF223445,
      'glass': 0xF518293A,
      'line': 0x29C7DCE6,
      'star': 0xFFF99384,
      'gold': 0xFFE3BF85,
      'thread': 0x77DABB7C,
      'shadow': 0x66020E1B,
      'tint': 0xFF29445A,
      'ink': 0xFFADD4DF,
      'ivory': 0xFF11293E,
      'danger': 0xFFFF9289,
      'snow': 0xFF1B3245,
      'leaf': 0xFF1A3339,
      'petal': 0xFF312535,
      'cloud': 0xFF1D354C,
    };
    Map<String, Color> actual(FideluneColors c) => {
      'bg': c.bg,
      'text': c.text,
      'tone': c.tone,
      'mut': c.mut,
      'soft': c.soft,
      'glass': c.glass,
      'line': c.line,
      'star': c.star,
      'gold': c.gold,
      'thread': c.thread,
      'shadow': c.shadow,
      'tint': c.tint,
      'ink': c.ink,
      'ivory': c.ivory,
      'danger': c.danger,
      'snow': c.snow,
      'leaf': c.leaf,
      'petal': c.petal,
      'cloud': c.cloud,
    };
    for (final entry in actual(FideluneColors.light).entries) {
      expect(
        entry.value.toARGB32(),
        light[entry.key],
        reason: 'light ${entry.key}',
      );
    }
    for (final entry in actual(FideluneColors.dark).entries) {
      expect(
        entry.value.toARGB32(),
        dark[entry.key],
        reason: 'dark ${entry.key}',
      );
    }
  });

  test('圆角、线宽与动效令牌与原型一致', () {
    expect(FideluneMetrics.iconStroke, 1.55);
    expect(FideluneMetrics.touchTarget, 44);
    expect(FideluneRadii.nav, 14);
    expect(FideluneRadii.mini, 13);
    expect(FideluneRadii.menu, 13);
    expect(FideluneRadii.dialog, 13);
    expect(FideluneRadii.toast, 9);
    expect(FideluneRadii.group, 10);
    expect(FideluneRadii.primaryButton, 8);
    expect(FideluneRadii.cover, 5);
    expect(FideluneRadii.miniCover, 4);
    expect(FideluneRadii.badge, 3);
    expect(FideluneMotion.general, const Duration(milliseconds: 230));
    expect(FideluneMotion.tabFade, const Duration(milliseconds: 205));
    expect(FideluneMotion.favoritePulse, const Duration(milliseconds: 290));
    expect(FideluneMotion.playerOpen, const Duration(milliseconds: 370));
    expect(FideluneMotion.playerClose, const Duration(milliseconds: 295));
  });

  test('CSS 角度渐变按盒子尺寸换算起止点', () {
    const size = Size(402, 874);
    final horizontal = fideluneCssGradient(90, size, const [
      Color(0xFF000000),
      Color(0xFFFFFFFF),
    ]);
    expect(horizontal.begin, const Alignment(-1, 0));
    expect(horizontal.end, const Alignment(1, 0));
    final vertical = fideluneCssGradient(180, size, const [
      Color(0xFF000000),
      Color(0xFFFFFFFF),
    ]);
    expect((vertical.begin as Alignment).x, closeTo(0, 1e-9));
    expect((vertical.begin as Alignment).y, closeTo(-1, 1e-9));
    expect((vertical.end as Alignment).y, closeTo(1, 1e-9));
    final mist = FideluneGradients.mist(FideluneColors.light, size);
    expect(mist.colors, [
      FideluneColors.light.snow,
      FideluneColors.light.bg,
      FideluneColors.light.petal,
    ]);
    expect(mist.stops, [0, 0.58, 1]);
    final cardstock = FideluneGradients.cardstock(FideluneColors.light, size);
    expect(cardstock.colors.first, FideluneColors.light.glass);
    expect(
      cardstock.colors.last,
      Color.lerp(FideluneColors.light.bg, FideluneColors.light.soft, 0.72),
    );
  });

  test('短屏（高度 ≤ 700）标题与留白降档，主题提供浅深两套', () {
    final short = FideluneMetrics(
      topInset: 48,
      bottomInset: 24,
      shortScreen: true,
    );
    expect(short.horizontalPadding, 16);
    expect(short.rootTitleSize, 25);
    expect(short.rootHeadHeight, 55);
    final normal = FideluneMetrics(
      topInset: 48,
      bottomInset: 24,
      shortScreen: false,
    );
    expect(normal.horizontalPadding, 20);
    expect(normal.rootTitleSize, 30);
    expect(normal.rootHeadHeight, 66);
    expect(normal.dockHeight(hasMini: false), 76);
    expect(normal.dockHeight(hasMini: true), 133);
    expect(normal.contentBottomInset(hasMini: true), 147);

    expect(FideluneTheme.light().brightness, Brightness.light);
    expect(FideluneTheme.dark().brightness, Brightness.dark);
    expect(
      FideluneTheme.light().extension<FideluneThemeData>()!.isDark,
      isFalse,
    );
    expect(FideluneTheme.dark().extension<FideluneThemeData>()!.isDark, isTrue);
  });

  testWidgets('FideluneMetrics.of 在短屏与常规屏返回对应值', (tester) async {
    Future<FideluneMetrics> metricsFor(Size size) async {
      late FideluneMetrics metrics;
      await tester.pumpWidget(
        MaterialApp(
          theme: FideluneTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: const EdgeInsets.only(top: 48, bottom: 24),
            ),
            child: Builder(
              builder: (context) {
                metrics = FideluneMetrics.of(context);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      return metrics;
    }

    final normal = await metricsFor(const Size(402, 874));
    expect(normal.shortScreen, isFalse);
    expect(normal.horizontalPadding, 20);
    final short = await metricsFor(const Size(402, 650));
    expect(short.shortScreen, isTrue);
    expect(short.horizontalPadding, 16);
  });

  testWidgets('FideluneApp 使用浅深主题并跟随系统明暗', (tester) async {
    await tester.pumpWidget(const FideluneApp());
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.system);
    expect(app.theme?.brightness, Brightness.light);
    expect(app.darkTheme?.brightness, Brightness.dark);
    expect(app.theme?.scaffoldBackgroundColor, FideluneColors.light.bg);
    expect(app.darkTheme?.scaffoldBackgroundColor, FideluneColors.dark.bg);
    expect(app.theme?.splashFactory, NoSplash.splashFactory);
  });
}

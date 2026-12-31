import 'dart:math' as math;

import 'package:flutter/material.dart';

/// V3.2 全局颜色（docs/specs/VISUAL_DESIGN_SYSTEM.md §3，`#phone` 与 `#phone.dark`）。
@immutable
class FideluneColors {
  const FideluneColors({
    required this.bg,
    required this.text,
    required this.tone,
    required this.mut,
    required this.soft,
    required this.glass,
    required this.line,
    required this.star,
    required this.gold,
    required this.thread,
    required this.shadow,
    required this.tint,
    required this.ink,
    required this.ivory,
    required this.danger,
    required this.snow,
    required this.leaf,
    required this.petal,
    required this.cloud,
  });

  final Color bg;
  final Color text;
  final Color tone;
  final Color mut;
  final Color soft;
  final Color glass;
  final Color line;
  final Color star;
  final Color gold;
  final Color thread;
  final Color shadow;
  final Color tint;
  final Color ink;
  final Color ivory;
  final Color danger;
  final Color snow;
  final Color leaf;
  final Color petal;
  final Color cloud;

  static const light = FideluneColors(
    bg: Color(0xFFFAF8F1),
    text: Color(0xFF182E43),
    tone: Color(0xFF245A73),
    mut: Color(0xFF586571),
    soft: Color(0xFFE9EDEB),
    glass: Color(0xF5FCFAF3),
    line: Color(0x2A465B67),
    star: Color(0xFFA14039),
    gold: Color(0xFF916531),
    thread: Color(0x78AC8858),
    shadow: Color(0x1B152C41),
    tint: Color(0xFFDCE7E8),
    ink: Color(0xFF163952),
    ivory: Color(0xFFFFF9E9),
    danger: Color(0xFFAA2E32),
    snow: Color(0xFFE3EEEF),
    leaf: Color(0xFFE1E9DD),
    petal: Color(0xFFF7EBE7),
    cloud: Color(0xFFCDDFE9),
  );

  static const dark = FideluneColors(
    bg: Color(0xFF111C29),
    text: Color(0xFFFBF4DF),
    tone: Color(0xFFA1D8E9),
    mut: Color(0xFFB0BFCB),
    soft: Color(0xFF223445),
    glass: Color(0xF518293A),
    line: Color(0x29C7DCE6),
    star: Color(0xFFF99384),
    gold: Color(0xFFE3BF85),
    thread: Color(0x77DABB7C),
    shadow: Color(0x66020E1B),
    tint: Color(0xFF29445A),
    ink: Color(0xFFADD4DF),
    ivory: Color(0xFF11293E),
    danger: Color(0xFFFF9289),
    snow: Color(0xFF1B3245),
    leaf: Color(0xFF1A3339),
    petal: Color(0xFF312535),
    cloud: Color(0xFF1D354C),
  );
}

/// 原型 CSS 中不随主题变化的局部颜色。
abstract final class FideluneFixedColors {
  static const primaryText = Color(0xFFFFF8E9);
  static const primaryRingOuter = Color(0xFF122638);
  static const primaryRingMid = Color(0xFF183347);
  static const primaryRingInner = Color(0x99BFA87A);

  static const sourceText = Color(0xFFFFF8E7);
  static const sourceSub = Color(0xFFE2E9EB);
  static const sourceSubShadow = Color(0xFF12263A);
  static const sourceIcon = Color(0xFFF4D594);
  static const sourceIconBg = Color(0x8717304A);

  static const miniText = Color(0xFFFFF9ED);
  static const miniMuted = Color(0xFFC9D8DE);
  static const miniFav = Color(0xFFF2CE8F);
  static const miniPlay = Color(0xFFFFF1D1);

  static const toastBorder = Color(0xFFC7AC79);
  static const toastText = Color(0xFFFFF8E9);
  static const toastAction = Color(0xFFEFCD94);

  static const veil = Color(0x550D1B2B);
  static const veilLight = Color(0x380D1B2B);

  static const nightStart = Color(0xF210283E);
  static const nightMid = Color(0xB81B4358);
  static const nightEnd = Color(0xED172B42);

  static const cardShadow = Color(0x20152433);
  static const groupShadow = Color(0x09071B29);
  static const miniShadow = Color(0x21132C43);
  static const sprig = Color(0xFFAA8250);
}

/// 圆角（V §3 与原型 CSS）。
abstract final class FideluneRadii {
  static const cover = 5.0;
  static const badge = 3.0;
  static const miniCover = 4.0;
  static const primaryButton = 8.0;
  static const toast = 9.0;
  static const group = 10.0;
  static const menu = 13.0;
  static const dialog = 13.0;
  static const mini = 13.0;
  static const nav = 14.0;
  static const source = 10.0;
  static const tileIcon = 6.0;
  static const sourceTileIcon = 16.0;
  static const pill = 99.0;
}

/// 动效（V §3 与原型 CSS）。
abstract final class FideluneMotion {
  static const curve = Cubic(0.2, 0.76, 0.25, 1.0);
  static const general = Duration(milliseconds: 230);
  static const tabFade = Duration(milliseconds: 205);
  static const pressFade = Duration(milliseconds: 130);
  static const menuPop = Duration(milliseconds: 200);
  static const veilFade = Duration(milliseconds: 160);
  static const toastFade = Duration(milliseconds: 180);
  static const favoritePulse = Duration(milliseconds: 290);
  static const playerOpen = Duration(milliseconds: 370);
  static const playerClose = Duration(milliseconds: 295);

  /// 减少动态效果时取消非必要动画，状态与结果保留。
  static Duration resolve(BuildContext context, Duration duration) {
    return MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;
  }
}

/// CSS 角度线性渐变（0deg 向上、90deg 向右、180deg 向下），按盒子尺寸换算起止点。
LinearGradient fideluneCssGradient(
  double angleDeg,
  Size size,
  List<Color> colors, [
  List<double>? stops,
]) {
  final rad = angleDeg * math.pi / 180;
  var dx = math.sin(rad);
  var dy = -math.cos(rad);
  if (dx.abs() < 1e-9) dx = 0;
  if (dy.abs() < 1e-9) dy = 0;
  final length = (size.width * dx.abs() + size.height * dy.abs()).clamp(
    1e-6,
    double.infinity,
  );
  final bx = dx * length / math.max(size.width, 1e-6);
  final by = dy * length / math.max(size.height, 1e-6);
  return LinearGradient(
    begin: Alignment(-bx, -by),
    end: Alignment(bx, by),
    colors: colors,
    stops: stops,
  );
}

abstract final class FideluneGradients {
  static LinearGradient mist(
    FideluneColors c,
    Size size, {
    bool leafSnow = false,
    bool petalSnow = false,
  }) {
    final snow = leafSnow ? c.leaf : (petalSnow ? c.petal : c.snow);
    return fideluneCssGradient(
      115,
      size,
      [snow, c.bg, c.petal],
      const [0, 0.58, 1],
    );
  }

  static LinearGradient cardstock(FideluneColors c, Size size) {
    return fideluneCssGradient(135, size, [
      c.glass,
      Color.lerp(c.bg, c.soft, 0.72)!,
    ]);
  }

  static LinearGradient night(Size size) {
    return fideluneCssGradient(
      115,
      size,
      const [
        FideluneFixedColors.nightStart,
        FideluneFixedColors.nightMid,
        FideluneFixedColors.nightEnd,
      ],
      const [0, 0.56, 1],
    );
  }

  static LinearGradient rule(FideluneColors c) {
    return LinearGradient(
      colors: [
        c.thread.withValues(alpha: 0),
        c.thread,
        c.thread,
        c.thread.withValues(alpha: 0),
      ],
      stops: const [0, 0.14, 0.86, 1],
    );
  }

  static LinearGradient chevronRule(FideluneColors c) {
    return LinearGradient(
      colors: [c.line, c.line, c.line.withValues(alpha: 0)],
      stops: const [0, 0.68, 1],
    );
  }

  static LinearGradient rootHeadRule(FideluneColors c) {
    return LinearGradient(
      colors: [c.thread, c.thread.withValues(alpha: 0), c.thread],
      stops: const [0, 0.55, 1],
    );
  }

  static LinearGradient dockFade(FideluneColors c) {
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [c.bg.withValues(alpha: 0), c.bg],
      stops: const [0, 0.66],
    );
  }
}

/// 由视口推导的布局尺寸；短屏（高度 ≤ 700）沿用原型媒体查询。
@immutable
class FideluneMetrics {
  const FideluneMetrics({
    required this.topInset,
    required this.bottomInset,
    required this.shortScreen,
  });

  final double topInset;
  final double bottomInset;
  final bool shortScreen;

  static FideluneMetrics of(BuildContext context) {
    final mq = MediaQuery.of(context);
    return FideluneMetrics(
      topInset: mq.padding.top,
      bottomInset: mq.padding.bottom,
      shortScreen: mq.size.height <= 700,
    );
  }

  double get horizontalPadding => shortScreen ? 16 : 20;
  double get rootHeadHeight => shortScreen ? 55 : 66;
  double get rootTitleSize => shortScreen ? 25 : 30;
  static const subHeadHeight = 52.0;
  static const navHeight = 52.0;
  static const miniHeight = 52.0;
  static const dockGap = 5.0;
  static const dockHorizontal = 12.0;
  static const contentBottomGap = 14.0;
  static const touchTarget = 44.0;
  static const iconStroke = 1.55;

  double dockHeight({required bool hasMini}) =>
      (hasMini ? 109 : 52) + bottomInset;
  double contentBottomInset({required bool hasMini}) =>
      dockHeight(hasMini: hasMini) + contentBottomGap;
}

/// CSS 任意字重映射到 Flutter 百档字重。
FontWeight fideluneWeight(int cssWeight) {
  if (cssWeight >= 650) return FontWeight.w700;
  if (cssWeight >= 550) return FontWeight.w600;
  if (cssWeight >= 500) return FontWeight.w500;
  return FontWeight.w400;
}

/// 排版令牌：衬线标题 `--book`、罗马字 `--roman` 与系统正文。
abstract final class FideluneType {
  static const bookFamily = 'Georgia';
  static const bookFallback = [
    'Songti SC',
    'Noto Serif SC',
    'Source Han Serif SC',
    'STSong',
    'SimSun',
  ];
  static const romanFamily = 'Garamond';
  static const romanFallback = ['Baskerville', 'Times New Roman'];
  static const bodyFamily = 'PingFang SC';
  static const bodyFallback = ['Helvetica Neue', 'Arial', 'Microsoft YaHei'];

  static TextStyle book({
    double size = 17,
    int weight = 620,
    double? height = 1.27,
    double? letterSpacing,
    Color? color,
    List<Shadow>? shadows,
  }) {
    return TextStyle(
      fontFamily: bookFamily,
      fontFamilyFallback: bookFallback,
      fontSize: size,
      fontWeight: fideluneWeight(weight),
      height: height,
      letterSpacing: letterSpacing,
      color: color,
      shadows: shadows,
    );
  }

  static TextStyle roman({
    double size = 17,
    int weight = 400,
    double? height = 1.0,
    double? letterSpacing,
    Color? color,
  }) {
    return TextStyle(
      fontFamily: romanFamily,
      fontFamilyFallback: romanFallback,
      fontSize: size,
      fontWeight: fideluneWeight(weight),
      height: height,
      letterSpacing: letterSpacing,
      color: color,
    );
  }

  static TextStyle body({
    double size = 16,
    int weight = 400,
    double? height = 1.36,
    double? letterSpacing,
    Color? color,
    List<Shadow>? shadows,
  }) {
    return TextStyle(
      fontFamily: bodyFamily,
      fontFamilyFallback: bodyFallback,
      fontSize: size,
      fontWeight: fideluneWeight(weight),
      height: height,
      letterSpacing: letterSpacing,
      color: color,
      shadows: shadows,
    );
  }
}

/// 主题扩展：颜色与明暗标记。
@immutable
class FideluneThemeData extends ThemeExtension<FideluneThemeData> {
  const FideluneThemeData({required this.colors, required this.isDark});

  final FideluneColors colors;
  final bool isDark;

  static FideluneThemeData of(BuildContext context) {
    final data = Theme.of(context).extension<FideluneThemeData>();
    assert(data != null, 'FideluneThemeData missing from ThemeData.extensions');
    return data!;
  }

  @override
  FideluneThemeData copyWith({FideluneColors? colors, bool? isDark}) {
    return FideluneThemeData(
      colors: colors ?? this.colors,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  FideluneThemeData lerp(ThemeExtension<FideluneThemeData>? other, double t) {
    if (other is! FideluneThemeData) return this;
    return t < 0.5 ? this : other;
  }
}

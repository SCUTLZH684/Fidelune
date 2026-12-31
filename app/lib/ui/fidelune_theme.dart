import 'package:flutter/material.dart';

import 'fidelune_tokens.dart';

/// V3.2 主题入口；只提供浅色与深色，跟随系统由调用方使用 ThemeMode.system。
abstract final class FideluneTheme {
  static ThemeData light() => _build(FideluneColors.light, Brightness.light);

  static ThemeData dark() => _build(FideluneColors.dark, Brightness.dark);

  static ThemeData _build(FideluneColors colors, Brightness brightness) {
    final base = ThemeData(
      brightness: brightness,
      useMaterial3: true,
      scaffoldBackgroundColor: colors.bg,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      splashColor: Colors.transparent,
      hoverColor: Colors.transparent,
      dividerColor: colors.line,
      colorScheme: ColorScheme.fromSeed(
        seedColor: colors.tone,
        brightness: brightness,
        surface: colors.bg,
        primary: colors.tone,
        secondary: colors.gold,
        error: colors.danger,
      ),
    );
    return base.copyWith(
      textTheme: base.textTheme.apply(
        bodyColor: colors.text,
        displayColor: colors.text,
        fontFamily: FideluneType.bodyFamily,
        fontFamilyFallback: FideluneType.bodyFallback,
      ),
      extensions: [
        FideluneThemeData(
          colors: colors,
          isDark: brightness == Brightness.dark,
        ),
      ],
    );
  }
}

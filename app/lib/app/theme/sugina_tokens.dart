import 'package:flutter/material.dart';

/// Complete Sugina V3.2 (`C2-Sugina-V3.2`) color tokens for Fidelune.
///
/// Exact hex values sourced from `design/P2-T3/C2-Sugina-V3.2/sugina.css`
/// and `docs/specs/VISUAL_DESIGN_SYSTEM.md`.
@immutable
class SuginaColors extends ThemeExtension<SuginaColors> {
  const SuginaColors({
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
    required this.playerBg,
    required this.playerAir,
    required this.playerSnow,
    required this.playerDye,
    required this.playerMut,
    required this.playerMainAir,
    required this.playerMainBg,
    required this.playerMainSnow,
  });

  /// Page paper base (`--bg`).
  final Color bg;

  /// Primary ink text (`--text`).
  final Color text;

  /// Accent / interactive tone (`--tone`).
  final Color tone;

  /// Secondary / muted text (`--mut`).
  final Color mut;

  /// Soft cardstock surface (`--soft`).
  final Color soft;

  /// Translucent panel glass (`--glass`).
  final Color glass;

  /// Hairline divider (`--line`).
  final Color line;

  /// Favorite / star vermilion (`--star`).
  final Color star;

  /// Gold foil mark (`--gold`).
  final Color gold;

  /// Decorative thread rule (`--thread`).
  final Color thread;

  /// Elevation shadow (`--shadow`).
  final Color shadow;

  /// Active / selected wash tint (`--tint`).
  final Color tint;

  /// Deep ink emphasis (`--ink`).
  final Color ink;

  /// Inverse ivory text on ink (`--ivory`).
  final Color ivory;

  /// Destructive / danger action (`--danger`).
  final Color danger;

  /// Snow wash accent (`--snow`).
  final Color snow;

  /// Leaf wash accent for Sources (`--leaf`).
  final Color leaf;

  /// Petal wash accent for Settings & mist tail (`--petal`).
  final Color petal;

  /// Cloud sky wash for Welcome & Player (`--cloud`).
  final Color cloud;

  /// Full player background base (`sugina.css` lines 293-298).
  final Color playerBg;

  /// Full player top sky air color (`--air` in lyrics/queue/device views).
  final Color playerAir;

  /// Full player bottom snow color (`--snow` in lyrics/queue/device views).
  final Color playerSnow;

  /// Full player accent dye (`--dye`).
  final Color playerDye;

  /// Full player muted text (`--mut`).
  final Color playerMut;

  /// Full player top sky air color on main cover art view (`:has(.playArt)`).
  final Color playerMainAir;

  /// Full player background base on main cover art view (`:has(.playArt)`).
  final Color playerMainBg;

  /// Full player bottom snow color on main cover art view (`:has(.playArt)`).
  final Color playerMainSnow;

  /// Sugina V3.2 Light palette (`#phone`).
  static const SuginaColors light = SuginaColors(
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
    playerBg: Color(0xFFFAF8F1),
    playerAir: Color(0xFFCDDFE9),
    playerSnow: Color(0xFFE3EEEF),
    playerDye: Color(0xFF245A73),
    playerMut: Color(0xFF586571),
    playerMainAir: Color(0xFFCDDFE9),
    playerMainBg: Color(0xFFFAF8F1),
    playerMainSnow: Color(0xFFE3EEEF),
  );

  /// Sugina V3.2 Dark palette (`#phone.dark`).
  static const SuginaColors dark = SuginaColors(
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
    playerBg: Color(0xFF1B2638),
    playerAir: Color(0xFF374763),
    playerSnow: Color(0xFF24384C),
    playerDye: Color(0xFFBBE2EF),
    playerMut: Color(0xFFCEDEEB),
    playerMainAir: Color(0xFF3C4967),
    playerMainBg: Color(0xFF242E41),
    playerMainSnow: Color(0xFF26394B),
  );

  /// Page mist gradient (`--mist`: `linear-gradient(115deg, var(--snow), var(--bg) 58%, var(--petal))`).
  ///
  /// Pass [topColor] as [leaf] for Sources or [petal] for Settings.
  LinearGradient mistGradient({Color? topColor}) {
    return LinearGradient(
      begin: const Alignment(-0.906, -0.423),
      end: const Alignment(0.906, 0.423),
      colors: <Color>[topColor ?? snow, bg, petal],
      stops: const <double>[0.0, 0.58, 1.0],
    );
  }

  /// Welcome frontispiece mist (`linear-gradient(156deg, var(--cloud), var(--bg) 43%, var(--petal))`).
  LinearGradient get welcomeMistGradient {
    return LinearGradient(
      begin: const Alignment(-0.407, -0.914),
      end: const Alignment(0.407, 0.914),
      colors: <Color>[cloud, bg, petal],
      stops: const <double>[0.0, 0.43, 1.0],
    );
  }

  /// Full player sky mist (`linear-gradient(166deg, var(--air), var(--bg) 66%, var(--snow))`).
  LinearGradient playerMistGradient({bool isMainArt = true}) {
    return LinearGradient(
      begin: const Alignment(-0.242, -0.970),
      end: const Alignment(0.242, 0.970),
      colors: <Color>[
        isMainArt ? playerMainAir : playerAir,
        isMainArt ? playerMainBg : playerBg,
        isMainArt ? playerMainSnow : playerSnow,
      ],
      stops: const <double>[0.0, 0.66, 1.0],
    );
  }

  /// Cardstock surface gradient (`--cardstock`:
  /// `linear-gradient(135deg, var(--glass), color-mix(in srgb, var(--soft) 72%, var(--bg)))`).
  LinearGradient get cardstockGradient {
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: <Color>[
        glass,
        Color.lerp(bg, soft, 0.72)!,
      ],
    );
  }

  /// Decorative thread hairline (`--rule`:
  /// `linear-gradient(90deg, transparent, var(--thread) 14%, var(--thread) 86%, transparent)`).
  LinearGradient get ruleGradient {
    final Color clear = thread.withValues(alpha: 0.0);
    return LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: <Color>[clear, thread, thread, clear],
      stops: const <double>[0.0, 0.14, 0.86, 1.0],
    );
  }

  /// Root header hairline (`linear-gradient(90deg, var(--thread), transparent 55%, var(--thread))`).
  LinearGradient get rootHeaderRuleGradient {
    return LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: <Color>[thread, thread.withValues(alpha: 0.0), thread],
      stops: const <double>[0.0, 0.55, 1.0],
    );
  }

  /// Night card overlay gradient (`--night`:
  /// `linear-gradient(115deg, #10283ef2, #1b4358b8 56%, #172b42ed)`).
  LinearGradient get nightOverlayGradient {
    return const LinearGradient(
      begin: Alignment(-0.906, -0.423),
      end: Alignment(0.906, 0.423),
      colors: <Color>[
        Color(0xF210283E),
        Color(0xB81B4358),
        Color(0xED172B42),
      ],
      stops: <double>[0.0, 0.56, 1.0],
    );
  }

  @override
  SuginaColors copyWith({
    Color? bg,
    Color? text,
    Color? tone,
    Color? mut,
    Color? soft,
    Color? glass,
    Color? line,
    Color? star,
    Color? gold,
    Color? thread,
    Color? shadow,
    Color? tint,
    Color? ink,
    Color? ivory,
    Color? danger,
    Color? snow,
    Color? leaf,
    Color? petal,
    Color? cloud,
    Color? playerBg,
    Color? playerAir,
    Color? playerSnow,
    Color? playerDye,
    Color? playerMut,
    Color? playerMainAir,
    Color? playerMainBg,
    Color? playerMainSnow,
  }) {
    return SuginaColors(
      bg: bg ?? this.bg,
      text: text ?? this.text,
      tone: tone ?? this.tone,
      mut: mut ?? this.mut,
      soft: soft ?? this.soft,
      glass: glass ?? this.glass,
      line: line ?? this.line,
      star: star ?? this.star,
      gold: gold ?? this.gold,
      thread: thread ?? this.thread,
      shadow: shadow ?? this.shadow,
      tint: tint ?? this.tint,
      ink: ink ?? this.ink,
      ivory: ivory ?? this.ivory,
      danger: danger ?? this.danger,
      snow: snow ?? this.snow,
      leaf: leaf ?? this.leaf,
      petal: petal ?? this.petal,
      cloud: cloud ?? this.cloud,
      playerBg: playerBg ?? this.playerBg,
      playerAir: playerAir ?? this.playerAir,
      playerSnow: playerSnow ?? this.playerSnow,
      playerDye: playerDye ?? this.playerDye,
      playerMut: playerMut ?? this.playerMut,
      playerMainAir: playerMainAir ?? this.playerMainAir,
      playerMainBg: playerMainBg ?? this.playerMainBg,
      playerMainSnow: playerMainSnow ?? this.playerMainSnow,
    );
  }

  @override
  SuginaColors lerp(ThemeExtension<SuginaColors>? other, double t) {
    if (other is! SuginaColors) {
      return this;
    }
    return SuginaColors(
      bg: Color.lerp(bg, other.bg, t)!,
      text: Color.lerp(text, other.text, t)!,
      tone: Color.lerp(tone, other.tone, t)!,
      mut: Color.lerp(mut, other.mut, t)!,
      soft: Color.lerp(soft, other.soft, t)!,
      glass: Color.lerp(glass, other.glass, t)!,
      line: Color.lerp(line, other.line, t)!,
      star: Color.lerp(star, other.star, t)!,
      gold: Color.lerp(gold, other.gold, t)!,
      thread: Color.lerp(thread, other.thread, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
      tint: Color.lerp(tint, other.tint, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      ivory: Color.lerp(ivory, other.ivory, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      snow: Color.lerp(snow, other.snow, t)!,
      leaf: Color.lerp(leaf, other.leaf, t)!,
      petal: Color.lerp(petal, other.petal, t)!,
      cloud: Color.lerp(cloud, other.cloud, t)!,
      playerBg: Color.lerp(playerBg, other.playerBg, t)!,
      playerAir: Color.lerp(playerAir, other.playerAir, t)!,
      playerSnow: Color.lerp(playerSnow, other.playerSnow, t)!,
      playerDye: Color.lerp(playerDye, other.playerDye, t)!,
      playerMut: Color.lerp(playerMut, other.playerMut, t)!,
      playerMainAir: Color.lerp(playerMainAir, other.playerMainAir, t)!,
      playerMainBg: Color.lerp(playerMainBg, other.playerMainBg, t)!,
      playerMainSnow: Color.lerp(playerMainSnow, other.playerMainSnow, t)!,
    );
  }
}

/// Sugina V3.2 typographic scale and font stacks.
abstract final class SuginaTypography {
  /// Book serif primary family (`--book`).
  static const String bookFamily = 'Georgia';

  /// Book serif CJK fallback stack (`--book`).
  static const List<String> bookFallback = <String>[
    'Songti SC',
    'Noto Serif SC',
    'Source Han Serif SC',
    'STSong',
    'SimSun',
    'serif',
  ];

  /// Roman display primary family (`--roman`).
  static const String romanFamily = 'Garamond';

  /// Roman display fallback stack (`--roman`).
  static const List<String> romanFallback = <String>[
    'Baskerville',
    'Times New Roman',
    'serif',
  ];

  static const List<FontVariation> _weight620 = <FontVariation>[
    FontVariation('wght', 620),
  ];

  static const List<FontVariation> _weight550 = <FontVariation>[
    FontVariation('wght', 550),
  ];

  /// Root page H1 title (30px, 0.11em tracking, 1.27 line height).
  static const TextStyle rootTitle = TextStyle(
    fontFamily: bookFamily,
    fontFamilyFallback: bookFallback,
    fontSize: 30,
    fontWeight: FontWeight.w600,
    fontVariations: _weight620,
    height: 1.27,
    letterSpacing: 3.3,
  );

  /// Compact root title for viewports with height <= 700 (25px, 0.11em tracking).
  static const TextStyle rootTitleCompact = TextStyle(
    fontFamily: bookFamily,
    fontFamilyFallback: bookFallback,
    fontSize: 25,
    fontWeight: FontWeight.w600,
    fontVariations: _weight620,
    height: 1.27,
    letterSpacing: 2.75,
  );

  /// Returns [rootTitleCompact] when [viewportHeight] <= 700, otherwise [rootTitle].
  static TextStyle rootTitleForHeight(double viewportHeight) {
    return viewportHeight <= 700 ? rootTitleCompact : rootTitle;
  }

  /// Section H2 heading (22px, 0.025em tracking, 1.27 line height).
  static const TextStyle sectionTitle = TextStyle(
    fontFamily: bookFamily,
    fontFamilyFallback: bookFallback,
    fontSize: 22,
    fontWeight: FontWeight.w600,
    fontVariations: _weight620,
    height: 1.27,
    letterSpacing: 0.55,
  );

  /// Header H3 / subhead (18px, 0.025em tracking, 1.27 line height).
  static const TextStyle subhead = TextStyle(
    fontFamily: bookFamily,
    fontFamilyFallback: bookFallback,
    fontSize: 18,
    fontWeight: FontWeight.w600,
    fontVariations: _weight620,
    height: 1.27,
    letterSpacing: 0.45,
  );

  /// Card title (`#phone .card b`: 15px, weight 550, 0.01em tracking, 1.32 line height).
  static const TextStyle cardTitle = TextStyle(
    fontFamily: bookFamily,
    fontFamilyFallback: bookFallback,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    fontVariations: _weight550,
    height: 1.32,
    letterSpacing: 0.15,
  );

  /// Standard sans-serif body (16px, 1.36 line height).
  static const TextStyle body = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w400,
    height: 1.36,
  );

  /// Secondary / caption small text (13px, 1.4 line height).
  static const TextStyle small = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 1.4,
  );

  /// Bottom navigation bar tab label (11px, weight 550, 0.035em tracking).
  static const TextStyle navLabel = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    fontVariations: _weight550,
    height: 1.2,
    letterSpacing: 0.385,
  );

  /// Inactive lyric verse line (23px, weight 500, 1.56 line height, 0.035em tracking).
  static const TextStyle lyricLine = TextStyle(
    fontFamily: bookFamily,
    fontFamilyFallback: bookFallback,
    fontSize: 23,
    fontWeight: FontWeight.w500,
    height: 1.56,
    letterSpacing: 0.805,
  );

  /// Active / live lyric verse line (23px, weight 700, 1.56 line height, 0.035em tracking).
  static const TextStyle lyricLive = TextStyle(
    fontFamily: bookFamily,
    fontFamilyFallback: bookFallback,
    fontSize: 23,
    fontWeight: FontWeight.w700,
    height: 1.56,
    letterSpacing: 0.805,
  );

  /// Roman brand wordmark (`#phone .brand`: 34px, -0.03em tracking).
  static const TextStyle brandWordmark = TextStyle(
    fontFamily: romanFamily,
    fontFamilyFallback: romanFallback,
    fontSize: 34,
    fontWeight: FontWeight.w400,
    height: 1.0,
    letterSpacing: -1.02,
  );

  /// Full player header wordmark (`italic 21px var(--roman)`).
  static const TextStyle playerWordmark = TextStyle(
    fontFamily: romanFamily,
    fontFamilyFallback: romanFallback,
    fontSize: 21,
    fontStyle: FontStyle.italic,
    fontWeight: FontWeight.w400,
    height: 1.2,
    letterSpacing: 0.84,
  );
}

/// Sugina V3.2 corner radii (in logical px).
abstract final class SuginaRadii {
  static const double wall = 0;
  static const double badge = 3;
  static const double miniCover = 4;
  static const double cover = 5;
  static const double heroCover = 8;
  static const double primaryBtn = 8;
  static const double toast = 9;
  static const double group = 10;
  static const double menu = 13;
  static const double dialog = 13;
  static const double miniPlayer = 13;
  static const double navBar = 14;
  static const double pill = 99;
}

/// Sugina V3.2 motion durations, easing curve, and reduced-motion helpers.
abstract final class SuginaMotion {
  /// Primary easing curve (`cubic-bezier(.2, .76, .25, 1)`).
  static const Curve curve = Cubic(0.2, 0.76, 0.25, 1.0);

  static const Duration standard = Duration(milliseconds: 230);
  static const Duration tabFade = Duration(milliseconds: 205);
  static const Duration playerOpen = Duration(milliseconds: 370);
  static const Duration playerClose = Duration(milliseconds: 295);
  static const Duration starPulse = Duration(milliseconds: 290);
  static const Duration lyricFade = Duration(milliseconds: 350);
  static const Duration pinchFlip = Duration(milliseconds: 260);
  static const Duration menuPop = Duration(milliseconds: 200);
  static const Duration toastDuration = Duration(milliseconds: 2300);
  static const Duration undoToastDuration = Duration(milliseconds: 5000);

  /// Pressed control opacity (`0.62`).
  static const double pressedOpacity = 0.62;

  /// Disabled control opacity (`0.40`).
  static const double disabledOpacity = 0.40;

  /// Returns [Duration.zero] when system Reduce Motion is enabled.
  static Duration durationOf(BuildContext context, Duration d) {
    return MediaQuery.disableAnimationsOf(context) ? Duration.zero : d;
  }

  /// Convenience check for system Reduce Motion.
  static bool isReduced(BuildContext context) {
    return MediaQuery.disableAnimationsOf(context);
  }
}

/// Factory for complete Light and Dark [ThemeData] configured with [SuginaColors].
abstract final class SuginaTheme {
  static ThemeData light() => _build(SuginaColors.light, Brightness.light);

  static ThemeData dark() => _build(SuginaColors.dark, Brightness.dark);

  static ThemeData _build(SuginaColors colors, Brightness brightness) {
    final bool isDark = brightness == Brightness.dark;
    final ColorScheme scheme = ColorScheme(
      brightness: brightness,
      primary: colors.ink,
      onPrimary: colors.ivory,
      secondary: colors.tone,
      onSecondary: colors.ivory,
      error: colors.danger,
      onError: colors.ivory,
      surface: colors.bg,
      onSurface: colors.text,
      surfaceContainerLowest: colors.bg,
      surfaceContainerLow: colors.soft,
      surfaceContainer: colors.soft,
      surfaceContainerHigh: colors.tint,
      surfaceContainerHighest: colors.glass,
      onSurfaceVariant: colors.mut,
      outline: colors.line,
      outlineVariant: colors.thread,
      shadow: colors.shadow,
      scrim: const Color(0x550D1B2B),
      inverseSurface: isDark ? SuginaColors.light.bg : SuginaColors.dark.bg,
      onInverseSurface:
          isDark ? SuginaColors.light.text : SuginaColors.dark.text,
      inversePrimary: colors.gold,
    );

    final TextTheme textTheme = TextTheme(
      displaySmall: SuginaTypography.rootTitle.copyWith(color: colors.text),
      headlineMedium: SuginaTypography.sectionTitle.copyWith(color: colors.text),
      headlineSmall: SuginaTypography.sectionTitle.copyWith(color: colors.text),
      titleLarge: SuginaTypography.subhead.copyWith(color: colors.text),
      titleMedium: SuginaTypography.cardTitle.copyWith(color: colors.text),
      titleSmall: SuginaTypography.cardTitle.copyWith(color: colors.text),
      bodyLarge: SuginaTypography.body.copyWith(color: colors.text),
      bodyMedium: SuginaTypography.body.copyWith(
        fontSize: 15,
        color: colors.text,
      ),
      bodySmall: SuginaTypography.small.copyWith(color: colors.mut),
      labelLarge: SuginaTypography.body.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: colors.tone,
      ),
      labelMedium: SuginaTypography.small.copyWith(color: colors.mut),
      labelSmall: SuginaTypography.navLabel.copyWith(color: colors.mut),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: colors.bg,
      canvasColor: colors.bg,
      dividerColor: colors.line,
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      textTheme: textTheme,
      iconTheme: IconThemeData(color: colors.text, size: 22),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: colors.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleTextStyle: SuginaTypography.subhead.copyWith(color: colors.text),
      ),
      dividerTheme: DividerThemeData(
        color: colors.line,
        thickness: 1,
        space: 1,
      ),
      extensions: <ThemeExtension<dynamic>>[colors],
    );
  }
}

/// Convenient accessors for Sugina tokens on [BuildContext].
extension SuginaThemeContext on BuildContext {
  /// Returns the active [SuginaColors] extension for the current [Theme].
  SuginaColors get sugina {
    final ThemeData theme = Theme.of(this);
    return theme.extension<SuginaColors>() ??
        (theme.brightness == Brightness.dark
            ? SuginaColors.dark
            : SuginaColors.light);
  }

  /// Whether the active theme brightness is dark.
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
}

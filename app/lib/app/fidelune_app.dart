import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db/db_models.dart';
import '../features/player/full_player_drawer.dart';
import '../features/welcome/welcome_page.dart';
import 'fidelune_shell.dart';
import 'providers.dart';
import 'routes.dart';
import 'theme/sugina_surfaces.dart';
import 'theme/sugina_tokens.dart';

/// Root Fidelune Flutter application wiring:
/// - Sugina V3.2 Light & Dark themes driven by [themeModeProvider].
/// - Simplified Chinese (`zh_CN`) Material & Cupertino localization.
/// - First-launch Welcome gate (`app_settings.welcome_completed`) ->
///   [FideluneShell] starting on `default_home_tab` (initially Sources = index 1).
class FideluneApp extends ConsumerStatefulWidget {
  const FideluneApp({
    super.key,
    this.tabBuilders = const FideluneTabBuilders(),
    this.onOpenTrackMenu,
    this.playerNavigationHooks = const PlayerTrackNavigationHooks(),
  });

  final FideluneTabBuilders tabBuilders;
  final PlayerTrackMenuCallback? onOpenTrackMenu;
  final PlayerTrackNavigationHooks playerNavigationHooks;

  @override
  ConsumerState<FideluneApp> createState() => _FideluneAppState();
}

class _FideluneAppState extends ConsumerState<FideluneApp>
    with WidgetsBindingObserver {
  bool _initialTabApplied = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref.read(appServicesProvider).playbackController.syncFromHostSnapshot(),
      );
    }
  }

  void _applyInitialHomeTabOnce(AppSettingsSnapshot settings) {
    if (_initialTabApplied) {
      return;
    }
    _initialTabApplied = true;
    final int homeIndex = mapHomeTabToIndex(settings.defaultHomeTab);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(currentTabProvider.notifier).setTab(homeIndex);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeMode themeMode = ref.watch(themeModeProvider);
    final AsyncValue<AppSettingsSnapshot> settingsAsync =
        ref.watch(appSettingsProvider);

    final AppSettingsSnapshot? resolvedSettings = settingsAsync.asData?.value;
    if (resolvedSettings != null) {
      _applyInitialHomeTabOnce(resolvedSettings);
    }

    return MaterialApp(
      title: 'Fidelune',
      debugShowCheckedModeBanner: false,
      theme: SuginaTheme.light(),
      darkTheme: SuginaTheme.dark(),
      themeMode: themeMode,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: settingsAsync.when(
        loading: () => const _BootstrapSplashView(),
        error: (Object _, StackTrace _) => FideluneShell(
          tabBuilders: widget.tabBuilders,
          onOpenTrackMenu: widget.onOpenTrackMenu,
          playerNavigationHooks: widget.playerNavigationHooks,
        ),
        data: (AppSettingsSnapshot settings) {
          if (!settings.welcomeCompleted) {
            return const WelcomePage();
          }
          return FideluneShell(
            tabBuilders: widget.tabBuilders,
            onOpenTrackMenu: widget.onOpenTrackMenu,
            playerNavigationHooks: widget.playerNavigationHooks,
          );
        },
      ),
    );
  }
}

class _BootstrapSplashView extends StatelessWidget {
  const _BootstrapSplashView();

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.welcome,
        showRootHeaderArt: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SuginaLunaMark(size: 56),
              const SizedBox(height: 12),
              Text(
                'Fidelune',
                style: SuginaTypography.brandWordmark.copyWith(
                  color: colors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/playback/playback_models.dart';
import '../features/player/full_player_drawer.dart';
import '../features/player/mini_player_bar.dart';
import 'providers.dart';
import 'routes.dart';
import 'theme/sugina_icons.dart';
import 'theme/sugina_surfaces.dart';
import 'theme/sugina_tokens.dart';

/// Root 4-stack navigation shell hosting:
/// - 4 independent [Navigator] stacks (`Discover`, `Sources`, `Library`, `Settings`)
///   preserved via [Offstage] + 205 ms cross-fade while `#dock` stays stationary.
/// - Floating `#dock` (`MiniPlayerBar` + 5 px gap + frosted paper-glass
///   [SuginaBottomNavBar]), smoothly hidden whenever `searchKeyboardOpenProvider`
///   is active without interrupting playback.
/// - Slide-up [FullPlayerDrawer] overlay (`playerOpenProvider`).
/// - Global [SuginaToastOverlay] rendering both normal/Undo toasts and the
///   06A (A) 5-second「继续播放」ban-recovery banner.
class FideluneShell extends ConsumerStatefulWidget {
  const FideluneShell({
    super.key,
    this.tabBuilders = const FideluneTabBuilders(),
    this.navigatorKeys,
    this.onOpenTrackMenu,
    this.playerNavigationHooks = const PlayerTrackNavigationHooks(),
  });

  final FideluneTabBuilders tabBuilders;
  final List<GlobalKey<NavigatorState>>? navigatorKeys;
  final PlayerTrackMenuCallback? onOpenTrackMenu;
  final PlayerTrackNavigationHooks playerNavigationHooks;

  @override
  ConsumerState<FideluneShell> createState() => _FideluneShellState();
}

class _FideluneShellState extends ConsumerState<FideluneShell> {
  late final List<GlobalKey<NavigatorState>> _navKeys;
  int? _fadingOutTab;

  @override
  void initState() {
    super.initState();
    _navKeys = widget.navigatorKeys != null && widget.navigatorKeys!.length == 4
        ? widget.navigatorKeys!
        : List<GlobalKey<NavigatorState>>.generate(
            4,
            (_) => GlobalKey<NavigatorState>(),
            growable: false,
          );
  }

  void _handleSelectTab(int targetIndex, int currentTab) {
    if (targetIndex == currentTab) {
      _navKeys[targetIndex].currentState?.popUntil(
        (Route<dynamic> route) => route.isFirst,
      );
      return;
    }
    if (!SuginaMotion.isReduced(context)) {
      setState(() {
        _fadingOutTab = currentTab;
      });
    } else if (_fadingOutTab != null) {
      setState(() {
        _fadingOutTab = null;
      });
    }
    ref.read(currentTabProvider.notifier).setTab(targetIndex);
  }

  bool _handlePopRequested(int currentTab, bool isPlayerOpen) {
    if (isPlayerOpen) {
      ref.read(playerOpenProvider.notifier).close();
      return true;
    }
    final NavigatorState? activeNav = _navKeys[currentTab].currentState;
    if (activeNav != null && activeNav.canPop()) {
      activeNav.pop();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final int currentTab = ref.watch(currentTabProvider);
    final bool isPlayerOpen = ref.watch(playerOpenProvider);
    final bool isSearchKeyboardOpen = ref.watch(searchKeyboardOpenProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;
    final bool hasMiniPlayer = playbackState.showMiniPlayer;
    final double bottomSafe = math.max(12.0, MediaQuery.paddingOf(context).bottom);
    final double dockClearance =
        (isSearchKeyboardOpen ? 0.0 : (hasMiniPlayer ? 109.0 : 52.0)) +
            bottomSafe;

    final Duration tabFadeDuration = SuginaMotion.durationOf(
      context,
      SuginaMotion.tabFade,
    );
    final Duration dockHideDuration = SuginaMotion.durationOf(
      context,
      SuginaMotion.standard,
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop) return;
        _handlePopRequested(currentTab, isPlayerOpen);
      },
      child: Scaffold(
        backgroundColor: colors.bg,
        resizeToAvoidBottomInset: false,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 4 independent preserved Navigator stacks with 205ms cross-fade
            for (int i = 0; i < FideluneTab.values.length; i++)
              _TabNavigatorHost(
                tab: FideluneTab.values[i],
                navigatorKey: _navKeys[i],
                isActive: i == currentTab,
                isFadingOut: i == _fadingOutTab && i != currentTab,
                fadeDuration: tabFadeDuration,
                builder: (BuildContext ctx) =>
                    widget.tabBuilders.buildTab(ctx, FideluneTab.values[i]),
                onFadeOutComplete: () {
                  if (mounted && _fadingOutTab == i) {
                    setState(() {
                      _fadingOutTab = null;
                    });
                  }
                },
              ),

            // Stationary floating #dock (MiniPlayerBar + 5px + SuginaBottomNavBar)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                ignoring: isSearchKeyboardOpen || isPlayerOpen,
                child: AnimatedSlide(
                  offset: isSearchKeyboardOpen
                      ? const Offset(0, 1.35)
                      : Offset.zero,
                  duration: dockHideDuration,
                  curve: SuginaMotion.curve,
                  child: AnimatedOpacity(
                    opacity: isSearchKeyboardOpen ? 0.0 : 1.0,
                    duration: dockHideDuration,
                    curve: SuginaMotion.curve,
                    child: DecoratedBox(
                      key: const Key('fidelune_dock'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            colors.bg.withValues(alpha: 0.0),
                            colors.bg,
                          ],
                          stops: const <double>[0.0, 0.68],
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(12, 8, 12, bottomSafe),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const MiniPlayerBar(),
                            if (hasMiniPlayer) const SizedBox(height: 5),
                            SuginaBottomNavBar(
                              currentIndex: currentTab,
                              onSelectTab: (int idx) =>
                                  _handleSelectTab(idx, currentTab),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Full-screen player slide-up overlay
            Positioned.fill(
              child: FullPlayerDrawer(
                isOpen: isPlayerOpen,
                onClose: () => ref.read(playerOpenProvider.notifier).close(),
                onOpenTrackMenu: widget.onOpenTrackMenu,
                navigationHooks: widget.playerNavigationHooks,
              ),
            ),

            // Global floating Sugina toast + 06A (A) 5-second ban continue banner
            Positioned(
              left: 16,
              right: 16,
              bottom: isPlayerOpen ? bottomSafe + 68 : dockClearance + 12,
              child: const SuginaToastOverlay(),
            ),
          ],
        ),
      ),
    );
  }
}

class _TabNavigatorHost extends StatelessWidget {
  const _TabNavigatorHost({
    required this.tab,
    required this.navigatorKey,
    required this.isActive,
    required this.isFadingOut,
    required this.fadeDuration,
    required this.builder,
    required this.onFadeOutComplete,
  });

  final FideluneTab tab;
  final GlobalKey<NavigatorState> navigatorKey;
  final bool isActive;
  final bool isFadingOut;
  final Duration fadeDuration;
  final WidgetBuilder builder;
  final VoidCallback onFadeOutComplete;

  @override
  Widget build(BuildContext context) {
    final bool offstage = !isActive && !isFadingOut;

    return Offstage(
      offstage: offstage,
      child: TickerMode(
        enabled: isActive,
        child: IgnorePointer(
          ignoring: !isActive,
          child: AnimatedOpacity(
            opacity: isActive ? 1.0 : 0.0,
            duration: fadeDuration,
            curve: SuginaMotion.curve,
            onEnd: isActive ? null : onFadeOutComplete,
            child: Navigator(
              key: navigatorKey,
              onGenerateRoute: (RouteSettings settings) {
                return MaterialPageRoute<void>(
                  settings: settings,
                  builder: builder,
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Sugina V3.2 52px frosted paper-glass bottom navigation bar (`sugina.css`
/// lines 131-135, `VISUAL_DESIGN_SYSTEM.md`).
///
/// Fixed tab order:
/// 0: 发现 (`discover`)
/// 1: 音源 (`signal`)
/// 2: 资料库 (`shelf`)
/// 3: 设置 (`settings`)
class SuginaBottomNavBar extends StatelessWidget {
  const SuginaBottomNavBar({
    required this.currentIndex,
    required this.onSelectTab,
    super.key,
  });

  final int currentIndex;
  final ValueChanged<int> onSelectTab;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    const BorderRadius radius = BorderRadius.all(
      Radius.circular(SuginaRadii.navBar),
    );

    return Container(
      key: const Key('sugina_bottom_nav_bar'),
      height: 52,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: colors.shadow,
            blurRadius: 9,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.glass,
              borderRadius: radius,
              border: Border.all(color: colors.line, width: 1),
              image: const DecorationImage(
                image: AssetImage('assets/art/paper_grain.png'),
                repeat: ImageRepeat.repeat,
                opacity: 0.45,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: FideluneTab.values.map((FideluneTab tab) {
                  final bool isSelected = tab.tabIndex == currentIndex;
                  return Expanded(
                    child: _NavTabButton(
                      tab: tab,
                      isSelected: isSelected,
                      onTap: () => onSelectTab(tab.tabIndex),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavTabButton extends StatelessWidget {
  const _NavTabButton({
    required this.tab,
    required this.isSelected,
    required this.onTap,
  });

  final FideluneTab tab;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final Color fg = isSelected ? colors.ink : colors.mut;

    return Semantics(
      button: true,
      selected: isSelected,
      label: tab.label,
      child: GestureDetector(
        key: Key('nav_tab_${tab.settingKey}'),
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: <Widget>[
            if (isSelected)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: const BorderRadius.all(Radius.circular(11)),
                    gradient: RadialGradient(
                      colors: <Color>[
                        colors.tint,
                        colors.tint.withValues(alpha: 0.0),
                      ],
                      stops: const <double>[0.14, 0.70],
                    ),
                  ),
                ),
              ),
            if (isSelected)
              Positioned(
                top: -2,
                child: SizedBox(
                  width: 32,
                  height: 2,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: <Color>[
                          colors.gold.withValues(alpha: 0.0),
                          colors.gold,
                          colors.gold.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (isSelected)
              Positioned(
                top: -3,
                child: Transform.rotate(
                  angle: math.pi / 4,
                  child: Container(
                    width: 4,
                    height: 4,
                    color: colors.gold,
                  ),
                ),
              ),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                FideluneIcon(
                  tab.icon,
                  size: 20,
                  color: fg,
                ),
                const SizedBox(height: 1),
                Text(
                  tab.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.navLabel.copyWith(color: fg),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Global floating toast overlay rendering:
/// - Standard & Undo toasts from [toastProvider].
/// - 06A (A) 5-second「继续播放」ban-recovery banner from
///   `playbackUiStateProvider.banContinueBanner`, calling
///   `playbackController.continueFromBanAnchor()`.
class SuginaToastOverlay extends ConsumerWidget {
  const SuginaToastOverlay({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SuginaToastMessage? toast = ref.watch(toastProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;
    final ContinuePlayingBannerState? banBanner =
        playbackState.banContinueBanner;

    if (toast == null && banBanner == null) {
      return const SizedBox.shrink();
    }

    final Duration animDuration = SuginaMotion.durationOf(
      context,
      SuginaMotion.menuPop,
    );

    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (banBanner != null)
              AnimatedSwitcher(
                duration: animDuration,
                child: SuginaToastBanner(
                  key: const Key('ban_continue_toast'),
                  message: '原专辑已移除，播放已停止',
                  actionLabel: '继续播放',
                  onAction: () => unawaited(
                    ref
                        .read(appServicesProvider)
                        .playbackController
                        .continueFromBanAnchor(),
                  ),
                ),
              ),
            if (banBanner != null && toast != null) const SizedBox(height: 8),
            if (toast != null)
              AnimatedSwitcher(
                duration: animDuration,
                child: SuginaToastBanner(
                  key: ValueKey<int>(toast.id),
                  message: toast.text,
                  actionLabel: toast.actionLabel,
                  onAction: toast.onAction == null
                      ? null
                      : () {
                          final VoidCallback callback = toast.onAction!;
                          ref.read(toastProvider.notifier).dismissToast();
                          callback();
                        },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/fidelune_queries.dart';
import '../../domain/scanner/scan_models.dart';

/// First-launch Sugina V3.2 Welcome frontispiece (`UX_INTERACTION_SPEC.md`
/// §首次打开与扫描反馈).
///
/// Explains:
/// - `Documents/Music/` media storage and management via iOS「文件」App.
/// - Separate export of favorites/playlists vs original audio files.
/// - Container data-loss risk contrasting「删除 App」vs「卸载 App」.
///
/// Enforces a mandatory countdown (15 s in production, overridable via
/// [welcomeCountdownSecondsProvider] in tests) before enabling entry.
class WelcomePage extends ConsumerStatefulWidget {
  const WelcomePage({
    super.key,
    this.onCompleted,
  });

  /// Optional callback invoked after `welcome_completed` is persisted.
  final VoidCallback? onCompleted;

  @override
  ConsumerState<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends ConsumerState<WelcomePage> {
  static const Color _starSparkleGold = Color(0xFFECCB91);
  static const Color _nightTextIvory = Color(0xFFFFF8E9);

  late int _remainingSeconds;
  Timer? _countdownTimer;
  bool _submitting = false;

  bool get _canProceed => _remainingSeconds <= 0 && !_submitting;

  @override
  void initState() {
    super.initState();
    final int configured = ref.read(welcomeCountdownSecondsProvider);
    _remainingSeconds = configured > 0 ? configured : 0;
    if (_remainingSeconds > 0) {
      _countdownTimer = Timer.periodic(
        const Duration(seconds: 1),
        (Timer timer) {
          if (!mounted) {
            timer.cancel();
            return;
          }
          setState(() {
            _remainingSeconds = math.max(0, _remainingSeconds - 1);
          });
          if (_remainingSeconds <= 0) {
            timer.cancel();
            _countdownTimer = null;
          }
        },
      );
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    super.dispose();
  }

  Future<void> _handleProceed() async {
    if (!_canProceed) {
      return;
    }
    setState(() {
      _submitting = true;
    });
    try {
      final AppServices services = ref.read(appServicesProvider);
      final String defaultTab = await services.database.getDefaultHomeTab();
      await services.database.setWelcomeCompleted(true);
      if (!mounted) {
        return;
      }
      ref
          .read(currentTabProvider.notifier)
          .setTab(mapHomeTabToIndex(defaultTab));
      unawaited(services.scanner.triggerScan(ScanTrigger.appLaunch));
      widget.onCompleted?.call();
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double viewportWidth = MediaQuery.sizeOf(context).width;
    final double viewportHeight = MediaQuery.sizeOf(context).height;
    final double titleFontSize = (viewportWidth * 0.066).clamp(21.0, 27.0);

    final String buttonLabel =
        _remainingSeconds > 0 ? '继续（$_remainingSeconds 秒）' : '进入 Fidelune';

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.welcome,
        showRootHeaderArt: false,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(25, 16, 25, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _buildBrandHeader(colors),
                      SizedBox(
                        height: (viewportHeight * 0.016).clamp(10.0, 18.0),
                      ),
                      _WelcomeArtworkFan(
                        viewportHeight: viewportHeight,
                        viewportWidth: viewportWidth,
                      ),
                      SizedBox(
                        height: (viewportHeight * 0.02).clamp(12.0, 22.0),
                      ),
                      Text(
                        '收藏你的音乐',
                        textAlign: TextAlign.center,
                        style: SuginaTypography.sectionTitle.copyWith(
                          fontSize: titleFontSize,
                          letterSpacing: titleFontSize * 0.06,
                          color: colors.text,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Center(
                        child: SuginaSprigFlourish.welcome(
                          width: 120,
                          height: 12,
                        ),
                      ),
                      const SizedBox(height: 18),
                      const SuginaCardGroup(
                        margin: EdgeInsets.only(top: 4, bottom: 16),
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        children: <Widget>[
                          _WelcomeGuideRow(
                            icon: FideluneIconId.folder,
                            title: '通过 iOS「文件」导入与管理',
                            description:
                                '在「文件」→ 我的 iPhone → Fidelune → Documents/Music/ 中放入音频或文件夹，返回后将自动扫描；原件可随时在「文件」中整理。',
                          ),
                          _WelcomeGuideRow(
                            icon: FideluneIconId.music,
                            title: '原始音乐单独导出',
                            description:
                                '所有音频原件均保存于本机 Documents/Music/ 目录，通过 iOS「文件」App 复制到其他位置或外接存储即可完整导出原件。',
                          ),
                          _WelcomeGuideRow(
                            icon: FideluneIconId.share,
                            title: '收藏与歌单分别导出',
                            description:
                                '在「设置 → 备份与迁移」中可分别导出收藏与自定义歌单。备份文件仅包含组织数据，不含原始音乐，恢复时请另行放回原件。',
                          ),
                        ],
                      ),
                      _WelcomeDeletionNotice(colors: colors),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 10),
                child: Semantics(
                  button: true,
                  enabled: _canProceed,
                  label: buttonLabel,
                  child: GestureDetector(
                    key: const Key('welcome_proceed_button'),
                    onTap: _canProceed ? _handleProceed : null,
                    behavior: HitTestBehavior.opaque,
                    child: AnimatedOpacity(
                      duration: SuginaMotion.durationOf(
                        context,
                        SuginaMotion.standard,
                      ),
                      opacity: _canProceed ? 1.0 : 0.68,
                      child: SuginaNightSurface(
                        borderRadius: const BorderRadius.all(
                          Radius.circular(SuginaRadii.primaryBtn),
                        ),
                        doubleGoldBorder: true,
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: colors.shadow,
                            blurRadius: 9,
                            offset: const Offset(0, 3),
                          ),
                        ],
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 50),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 12,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.max,
                              children: <Widget>[
                                const Text(
                                  '✦',
                                  style: TextStyle(
                                    color: _starSparkleGold,
                                    fontSize: 12,
                                    height: 1.0,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    buttonLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: SuginaTypography.body.copyWith(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: _nightTextIvory,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                const Text(
                                  '✦',
                                  style: TextStyle(
                                    color: _starSparkleGold,
                                    fontSize: 12,
                                    height: 1.0,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBrandHeader(SuginaColors colors) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const SuginaLunaMark(size: 46),
        const SizedBox(width: 10),
        Text(
          'Fidelune',
          style: SuginaTypography.brandWordmark.copyWith(
            color: colors.text,
            shadows: <Shadow>[
              Shadow(
                color: colors.bg,
                blurRadius: 10,
                offset: const Offset(0, 1),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 5-card tilted fan display using Sugina V3.2 bundled art assets:
/// `-18°, -9°, 0° (scale 1.12), +9°, +18°`.
class _WelcomeArtworkFan extends StatelessWidget {
  const _WelcomeArtworkFan({
    required this.viewportHeight,
    required this.viewportWidth,
  });

  final double viewportHeight;
  final double viewportWidth;

  static const List<({String asset, double degrees, double scale, int slot})>
      _cards = <({String asset, double degrees, double scale, int slot})>[
    (asset: 'assets/art/snow.png', degrees: -18.0, scale: 1.0, slot: -2),
    (asset: 'assets/art/afterglow.jpg', degrees: -9.0, scale: 1.0, slot: -1),
    (asset: 'assets/art/sakura.png', degrees: 0.0, scale: 1.12, slot: 0),
    (asset: 'assets/art/bluebird.jpg', degrees: 9.0, scale: 1.0, slot: 1),
    (asset: 'assets/art/crescent.webp', degrees: 18.0, scale: 1.0, slot: 2),
  ];

  /// Paint outer cards first, mid cards next, and center hero card on top.
  static const List<int> _paintOrder = <int>[0, 4, 1, 3, 2];

  @override
  Widget build(BuildContext context) {
    final double fanHeight = (viewportHeight * 0.20).clamp(115.0, 190.0);
    final double cardSize = math.min(
      fanHeight * 0.78,
      (viewportWidth - 50) * 0.34,
    );
    final double horizontalStep = cardSize * 0.56;

    return ExcludeSemantics(
      child: SizedBox(
        height: fanHeight,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: _paintOrder.map((int index) {
            final card = _cards[index];
            final double dx = card.slot * horizontalStep;
            final double dy = card.slot == 0
                ? 0.0
                : (card.slot.abs() == 1 ? cardSize * 0.09 : cardSize * 0.16);
            final double radians = card.degrees * math.pi / 180.0;

            return Transform.translate(
              offset: Offset(dx, dy),
              child: Transform.rotate(
                angle: radians,
                child: Transform.scale(
                  scale: card.scale,
                  child: Container(
                    width: cardSize,
                    height: cardSize,
                    decoration: const BoxDecoration(
                      borderRadius: BorderRadius.all(Radius.circular(3)),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Color(0x40142636),
                          blurRadius: 12,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(3)),
                      child: Image.asset(
                        card.asset,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      ),
    );
  }
}

class _WelcomeGuideRow extends StatelessWidget {
  const _WelcomeGuideRow({
    required this.icon,
    required this.title,
    required this.description,
  });

  final FideluneIconId icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: FideluneIcon(
              icon,
              size: 24,
              color: colors.tone,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: SuginaTypography.subhead.copyWith(
                    fontSize: 16,
                    color: colors.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: SuginaTypography.body.copyWith(
                    fontSize: 13.5,
                    height: 1.55,
                    color: colors.mut,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WelcomeDeletionNotice extends StatelessWidget {
  const _WelcomeDeletionNotice({required this.colors});

  final SuginaColors colors;

  @override
  Widget build(BuildContext context) {
    const BorderRadius radius = BorderRadius.only(
      topLeft: Radius.circular(1),
      topRight: Radius.circular(9),
      bottomRight: Radius.circular(9),
      bottomLeft: Radius.circular(1),
    );

    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: colors.shadow,
            blurRadius: 7,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.bg,
            gradient: LinearGradient(
              begin: const Alignment(-0.94, -0.34),
              end: const Alignment(0.94, 0.34),
              colors: <Color>[
                colors.soft,
                colors.soft.withValues(alpha: 0.25),
              ],
              stops: const <double>[0.0, 0.68],
            ),
            border: Border(
              left: BorderSide(color: colors.gold, width: 2.5),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '移除 App 前，请先备份',
                  style: SuginaTypography.cardTitle.copyWith(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: colors.gold,
                  ),
                ),
                const SizedBox(height: 5),
                Text.rich(
                  TextSpan(
                    style: SuginaTypography.body.copyWith(
                      fontSize: 13.5,
                      height: 1.55,
                      color: colors.text,
                    ),
                    children: <InlineSpan>[
                      TextSpan(
                        text: '「删除 App」',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: colors.danger,
                        ),
                      ),
                      const TextSpan(
                        text:
                            '会永久移除容器内的原始音乐、曲库索引与备份记录且无法找回；',
                      ),
                      TextSpan(
                        text: '「卸载 App」',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: colors.tone,
                        ),
                      ),
                      const TextSpan(
                        text: '通常会保留文稿与数据，但仍建议在操作前先完成原件与备份导出。',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

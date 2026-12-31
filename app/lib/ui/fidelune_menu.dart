import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'fidelune_buttons.dart';
import 'fidelune_icons.dart';
import 'fidelune_painting.dart';
import 'fidelune_panel.dart';
import 'fidelune_tokens.dart';

/// 菜单顶部快捷操作；[displayLabel] 为空时仅显示图标。
@immutable
class FideluneQuickAction {
  const FideluneQuickAction({
    required this.label,
    required this.icon,
    this.onSelected,
    this.displayLabel,
    this.fav = false,
    this.flex = 1,
    this.iconSize = 22,
  });

  final String label;
  final FideluneGlyph icon;
  final VoidCallback? onSelected;
  final String? displayLabel;
  final bool fav;
  final double flex;
  final double iconSize;
}

/// 锚定菜单条目：图标在左、文字在右。
@immutable
class FideluneMenuEntry {
  const FideluneMenuEntry({
    required this.label,
    required this.icon,
    this.onSelected,
    this.danger = false,
    this.fav = false,
  });

  final String label;
  final FideluneGlyph icon;
  final VoidCallback? onSelected;
  final bool danger;
  final bool fav;
}

OverlayEntry? _activeMenuEntry;

/// 关闭当前锚定菜单。
void dismissFideluneMenu() {
  final entry = _activeMenuEntry;
  _activeMenuEntry = null;
  if (entry != null && entry.mounted) {
    entry.remove();
  }
}

/// 在 [anchor]（全局坐标）附近显示锚定菜单，位置与原型 `menu()` 一致。
Future<void> showFideluneMenu({
  required BuildContext context,
  required Rect anchor,
  List<FideluneQuickAction> quick = const [],
  required List<FideluneMenuEntry> entries,
}) {
  dismissFideluneMenu();
  final overlay = Overlay.of(context, rootOverlay: true);
  final completer = Completer<void>();
  late final OverlayEntry entry;

  void dismiss() {
    if (_activeMenuEntry == entry) {
      _activeMenuEntry = null;
      if (entry.mounted) entry.remove();
    }
    if (!completer.isCompleted) completer.complete();
  }

  entry = OverlayEntry(
    builder: (context) => _MenuOverlay(
      anchor: anchor,
      quick: quick,
      entries: entries,
      onDismiss: dismiss,
    ),
  );
  _activeMenuEntry = entry;
  overlay.insert(entry);
  return completer.future;
}

class _MenuOverlay extends StatelessWidget {
  const _MenuOverlay({
    required this.anchor,
    required this.quick,
    required this.entries,
    required this.onDismiss,
  });

  final Rect anchor;
  final List<FideluneQuickAction> quick;
  final List<FideluneMenuEntry> entries;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final screen = MediaQuery.sizeOf(context);
    final menuWidth = math.min(280.0, screen.width * 0.83);
    final maxHeight = screen.height * 0.76;
    final veilDuration = FideluneMotion.resolve(
      context,
      FideluneMotion.veilFade,
    );
    final popDuration = FideluneMotion.resolve(context, FideluneMotion.menuPop);
    return Stack(
      children: [
        Positioned.fill(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: veilDuration,
            builder: (context, value, child) =>
                Opacity(opacity: value, child: child),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onDismiss,
              child: const ColoredBox(color: FideluneFixedColors.veilLight),
            ),
          ),
        ),
        Positioned.fill(
          child: CustomSingleChildLayout(
            delegate: _MenuLayoutDelegate(anchor: anchor, screenSize: screen),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: popDuration,
              curve: Curves.ease,
              builder: (context, value, child) {
                return Opacity(
                  opacity: value,
                  child: Transform.scale(
                    scale: 0.91 + 0.09 * value,
                    child: child,
                  ),
                );
              },
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: SizedBox(
                  width: menuWidth,
                  child: FidelunePanel(
                    radius: FideluneRadii.menu,
                    color: colors.glass,
                    paper: true,
                    borderColor: colors.thread,
                    shadows: [
                      BoxShadow(
                        color: colors.shadow,
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                    child: SingleChildScrollView(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(1, 7, 1, 7),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (quick.isNotEmpty)
                              _QuickRow(
                                quick: quick,
                                onSelected: (action) {
                                  onDismiss();
                                  action.onSelected?.call();
                                },
                              ),
                            for (var i = 0; i < entries.length; i++)
                              _MenuEntryButton(
                                entry: entries[i],
                                showTopDivider: i > 0,
                                onSelected: () {
                                  onDismiss();
                                  entries[i].onSelected?.call();
                                },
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
        ),
      ],
    );
  }
}

class _MenuLayoutDelegate extends SingleChildLayoutDelegate {
  const _MenuLayoutDelegate({required this.anchor, required this.screenSize});

  final Rect anchor;
  final Size screenSize;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return constraints.loosen();
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = anchor.right;
    final y = anchor.top;
    final maxLeft = math.max(12.0, size.width - childSize.width - 12.0);
    final left = (x - childSize.width + 6).clamp(12.0, maxLeft);
    final rawTop = y + childSize.height + 42 > size.height
        ? y - childSize.height - 3
        : y + anchor.height + 3;
    final maxTop = math.max(52.0, size.height - childSize.height - 25.0);
    final top = rawTop.clamp(52.0, maxTop);
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(_MenuLayoutDelegate oldDelegate) {
    return oldDelegate.anchor != anchor || oldDelegate.screenSize != screenSize;
  }
}

class _QuickRow extends StatelessWidget {
  const _QuickRow({required this.quick, required this.onSelected});

  final List<FideluneQuickAction> quick;
  final ValueChanged<FideluneQuickAction> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FideluneGradientFill(
          gradientBuilder: (size) => FideluneGradients.mist(colors, size),
          child: SizedBox(
            height: 50,
            child: Row(
              children: [
                for (final action in quick)
                  Expanded(
                    flex: (action.flex * 10).round(),
                    child: _QuickButton(
                      action: action,
                      onSelected: () => onSelected(action),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(height: 1, child: ColoredBox(color: colors.thread)),
      ],
    );
  }
}

class _QuickButton extends StatelessWidget {
  const _QuickButton({required this.action, required this.onSelected});

  final FideluneQuickAction action;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final iconColor = action.fav ? colors.star : colors.tone;
    return FidelunePressable(
      onTap: onSelected,
      semanticLabel: action.label,
      builder: (context, pressed) {
        return SizedBox(
          height: 50,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FideluneIcon(
                  action.icon,
                  size: action.iconSize,
                  color: iconColor,
                  filled: action.fav,
                ),
                if (action.displayLabel != null) ...[
                  const SizedBox(width: 5),
                  Text(
                    action.displayLabel!,
                    style: FideluneType.body(
                      size: 13,
                      color: action.fav ? colors.star : colors.text,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MenuEntryButton extends StatelessWidget {
  const _MenuEntryButton({
    required this.entry,
    required this.onSelected,
    required this.showTopDivider,
  });

  final FideluneMenuEntry entry;
  final VoidCallback onSelected;
  final bool showTopDivider;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final color = entry.danger
        ? colors.danger
        : (entry.fav ? colors.star : colors.text);
    final iconColor = entry.danger
        ? colors.danger
        : (entry.fav ? colors.star : colors.tone);
    return FidelunePressable(
      onTap: onSelected,
      semanticLabel: entry.label,
      builder: (context, pressed) {
        return Stack(
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 46),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 15),
                child: Row(
                  children: [
                    FideluneIcon(entry.icon, size: 19, color: iconColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        entry.label,
                        textAlign: TextAlign.right,
                        style: FideluneType.body(size: 15, color: color),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (showTopDivider)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 1,
                child: ColoredBox(color: colors.line),
              ),
          ],
        );
      },
    );
  }
}

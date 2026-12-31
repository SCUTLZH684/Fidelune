import 'dart:async';

import 'package:flutter/widgets.dart';

import 'fidelune_buttons.dart';
import 'fidelune_painting.dart';
import 'fidelune_tokens.dart';

/// 轻提示（原型 `toast()`）：同屏单条，新提示替换旧提示。
abstract final class FideluneToast {
  static OverlayEntry? _entry;
  static Timer? _timer;

  static const plainDuration = Duration(milliseconds: 2300);
  static const undoDuration = Duration(milliseconds: 5200);

  /// [aboveMini] 为真时避让迷你播放器（底栏 109 + 12），否则避让导航（52 + 12）。
  static void show(
    BuildContext context,
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
    bool aboveMini = false,
  }) {
    dismiss();
    final overlay = Overlay.of(context, rootOverlay: true);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final bottom = bottomInset + (aboveMini ? 109 : 52) + 12;
    final entry = OverlayEntry(
      builder: (context) => _ToastOverlay(
        message: message,
        actionLabel: actionLabel,
        onAction: onAction,
        bottom: bottom,
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    _timer = Timer(actionLabel != null ? undoDuration : plainDuration, dismiss);
  }

  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    final entry = _entry;
    _entry = null;
    if (entry != null && entry.mounted) {
      entry.remove();
    }
  }
}

class _ToastOverlay extends StatelessWidget {
  const _ToastOverlay({
    required this.message,
    required this.actionLabel,
    required this.onAction,
    required this.bottom,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final duration = FideluneMotion.resolve(context, FideluneMotion.toastFade);
    return Positioned(
      left: 0,
      right: 0,
      bottom: bottom,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: screenWidth * 0.9),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: duration,
            builder: (context, value, child) =>
                Opacity(opacity: value, child: child),
            child: _ToastCard(
              message: message,
              actionLabel: actionLabel,
              onAction: onAction,
            ),
          ),
        ),
      ),
    );
  }
}

class _ToastCard extends StatelessWidget {
  const _ToastCard({
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final hasAction = actionLabel != null;
    final text = Text(
      message,
      style: FideluneType.body(size: 14, color: FideluneFixedColors.toastText),
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(FideluneRadii.toast),
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(FideluneRadii.toast),
        border: Border.all(color: FideluneFixedColors.toastBorder, width: 1),
      ),
      child: Stack(
        children: [
          const Positioned.fill(child: FideluneNightBackground()),
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 19,
              vertical: hasAction ? 4 : 10,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasAction)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: text,
                    ),
                  )
                else
                  Flexible(child: text),
                if (hasAction) ...[
                  const SizedBox(width: 15),
                  FidelunePressable(
                    onTap: () {
                      FideluneToast.dismiss();
                      onAction?.call();
                    },
                    semanticLabel: actionLabel,
                    builder: (context, pressed) {
                      return ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: FideluneMetrics.touchTarget,
                          minHeight: FideluneMetrics.touchTarget,
                        ),
                        child: Center(
                          child: Text(
                            actionLabel!,
                            style: FideluneType.body(
                              size: 14,
                              weight: 700,
                              color: FideluneFixedColors.toastAction,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

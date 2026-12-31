import 'package:flutter/material.dart';

import 'fidelune_buttons.dart';
import 'fidelune_panel.dart';
import 'fidelune_tokens.dart';

/// 居中确认或输入弹窗（原型 `ask()`）。
///
/// 返回输入框去空白后的值；无输入框确认时返回空串；取消返回 `null`。
Future<String?> showFideluneAskDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool danger = false,
  String? initialValue,
  String? Function(String value)? validator,
}) {
  final duration = FideluneMotion.resolve(context, FideluneMotion.veilFade);
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: false,
    barrierColor: FideluneFixedColors.veil,
    barrierLabel: title,
    transitionDuration: duration,
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      return FadeTransition(opacity: animation, child: child);
    },
    pageBuilder: (context, animation, secondaryAnimation) => _FideluneDialog(
      title: title,
      message: message,
      confirmLabel: confirmLabel,
      danger: danger,
      hasInput: initialValue != null,
      initialValue: initialValue ?? '',
      validator: validator,
    ),
  );
}

/// 居中确认弹窗；确认返回 `true`，取消返回 `false`。
Future<bool> showFideluneConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool danger = false,
}) async {
  final result = await showFideluneAskDialog(
    context,
    title: title,
    message: message,
    confirmLabel: confirmLabel,
    danger: danger,
  );
  return result != null;
}

class _FideluneDialog extends StatefulWidget {
  const _FideluneDialog({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.danger,
    required this.hasInput,
    required this.initialValue,
    required this.validator,
  });

  final String title;
  final String message;
  final String confirmLabel;
  final bool danger;
  final bool hasInput;
  final String initialValue;
  final String? Function(String value)? validator;

  @override
  State<_FideluneDialog> createState() => _FideluneDialogState();
}

class _FideluneDialogState extends State<_FideluneDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.hasInput && widget.initialValue.isNotEmpty) {
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.initialValue.length,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!widget.hasInput) {
      Navigator.of(context).pop('');
      return;
    }
    final value = _controller.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '请输入名称');
      return;
    }
    final message = widget.validator?.call(value);
    if (message != null && message.isNotEmpty) {
      setState(() => _error = message);
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final media = MediaQuery.of(context);
    final width = media.size.width * 0.82;
    final errorText = _error == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 9, bottom: 12),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: FideluneType.body(
                size: 14,
                height: 1.6,
                color: colors.danger,
              ),
            ),
          );
    return Center(
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: width,
            maxHeight: media.size.height * 0.76,
          ),
          child: FidelunePanel(
            radius: FideluneRadii.dialog,
            gradientBuilder: (size) =>
                FideluneGradients.cardstock(colors, size),
            paper: true,
            borderColor: colors.thread,
            rings: [
              FideluneInsetRing(inset: 0, width: 4, color: colors.glass),
              FideluneInsetRing(inset: 4, width: 1, color: colors.line),
            ],
            shadows: [
              BoxShadow(
                color: colors.shadow,
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
            padding: const EdgeInsets.fromLTRB(17, 21, 17, 12),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    widget.title,
                    textAlign: TextAlign.center,
                    style: FideluneType.book(
                      size: 17,
                      weight: 620,
                      height: 1.36,
                      letterSpacing: 0.425,
                      color: colors.ink,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 9, bottom: 12),
                    child: Text(
                      widget.message,
                      textAlign: TextAlign.center,
                      style: FideluneType.body(
                        size: 14,
                        height: 1.6,
                        color: colors.text,
                      ),
                    ),
                  ),
                  if (widget.hasInput) ...[
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: TextField(
                        controller: _controller,
                        autofocus: true,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _submit(),
                        style: FideluneType.body(size: 16, color: colors.text),
                        cursorColor: colors.text,
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: colors.bg,
                          contentPadding: const EdgeInsets.all(10),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(
                              color: colors.line,
                              width: 1,
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(
                              color: colors.line,
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (errorText == null) const SizedBox(height: 12),
                  ],
                  ?errorText,
                  Row(
                    children: [
                      Expanded(
                        child: _DialogButton(
                          label: '取消',
                          color: colors.text,
                          fontSize: 16,
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: _DialogButton(
                          label: widget.confirmLabel,
                          color: widget.danger ? colors.danger : colors.tone,
                          fontSize: 15,
                          onTap: _submit,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DialogButton extends StatelessWidget {
  const _DialogButton({
    required this.label,
    required this.color,
    required this.fontSize,
    required this.onTap,
  });

  final String label;
  final Color color;
  final double fontSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FidelunePressable(
      onTap: onTap,
      semanticLabel: label,
      builder: (context, pressed) {
        return ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: FideluneMetrics.touchTarget,
            minWidth: FideluneMetrics.touchTarget,
          ),
          child: Center(
            child: Text(
              label,
              style: FideluneType.body(
                size: fontSize,
                weight: 560,
                color: color,
              ),
            ),
          ),
        );
      },
    );
  }
}

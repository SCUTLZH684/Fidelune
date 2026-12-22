import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/file_ops/file_management_service.dart';
import '../../domain/library/library_service.dart';
import '../../platform/platform_models.dart';
import '../info/read_only_info_pages.dart';
import 'batch_selection_pages.dart';

/// Quick action item displayed in the top `--mist` strip of a Sugina anchor menu.
@immutable
class SuginaQuickAction {
  const SuginaQuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isFavorited = false,
    this.filled = false,
    this.color,
    this.enabled = true,
  });

  final FideluneIconId icon;
  final String label;
  final FutureOr<void> Function() onTap;
  final bool isFavorited;
  final bool filled;
  final Color? color;
  final bool enabled;
}

/// Standard row item displayed inside a Sugina anchored context menu.
@immutable
class SuginaMenuItem {
  const SuginaMenuItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.isDestructive = false,
    this.enabled = true,
  });

  final FideluneIconId icon;
  final String label;
  final String? subtitle;
  final FutureOr<void> Function() onTap;
  final bool isDestructive;
  final bool enabled;
}

/// Displays a Sugina V3.2 frosted paper-glass anchored menu (`radius: 13`,
/// `width: min(280, 83%)`) that smartly flips above or below [anchorRect].
Future<void> showSuginaAnchorMenu(
  BuildContext context, {
  required Rect anchorRect,
  List<SuginaQuickAction>? quickActions,
  required List<SuginaMenuItem> items,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭操作菜单',
    barrierColor: const Color(0x380D1B2B),
    transitionDuration: SuginaMotion.durationOf(context, SuginaMotion.menuPop),
    pageBuilder: (
      BuildContext dialogContext,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
    ) {
      return _SuginaAnchorMenuOverlay(
        anchorRect: anchorRect,
        quickActions: quickActions,
        items: items,
        animation: animation,
      );
    },
  );
}

class _SuginaAnchorMenuOverlay extends StatelessWidget {
  const _SuginaAnchorMenuOverlay({
    required this.anchorRect,
    required this.items,
    required this.animation,
    this.quickActions,
  });

  final Rect anchorRect;
  final List<SuginaQuickAction>? quickActions;
  final List<SuginaMenuItem> items;
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final Size screen = MediaQuery.sizeOf(context);
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final double menuWidth = math.min(280.0, screen.width * 0.83);
    final bool hasQuick = quickActions != null && quickActions!.isNotEmpty;

    final double estimatedHeight =
        (hasQuick ? 74.0 : 0.0) +
        items.fold<double>(
          0.0,
          (double sum, SuginaMenuItem item) =>
              sum + (item.subtitle != null ? 58.0 : 48.0),
        ) +
        8.0;

    final Rect effectiveAnchor = anchorRect == Rect.zero
        ? Rect.fromCenter(
            center: Offset(screen.width / 2, screen.height / 2),
            width: 44,
            height: 44,
          )
        : anchorRect;

    final double topBound = safe.top + 12.0;
    final double bottomBound = screen.height - safe.bottom - 12.0;
    final double spaceBelow = bottomBound - effectiveAnchor.bottom - 6.0;
    final double spaceAbove = effectiveAnchor.top - topBound - 6.0;
    final bool openAbove =
        spaceBelow < estimatedHeight && spaceAbove > spaceBelow;

    final double top = openAbove
        ? math.max(
            topBound,
            effectiveAnchor.top - 6.0 - math.min(estimatedHeight, spaceAbove),
          )
        : math.min(
            math.max(topBound, bottomBound - estimatedHeight),
            effectiveAnchor.bottom + 6.0,
          );

    final double maxAvailableHeight = math.max(
      140.0,
      openAbove ? (effectiveAnchor.top - topBound - 6.0) : (bottomBound - top),
    );

    final double idealLeft = effectiveAnchor.right - menuWidth;
    final double left = idealLeft.clamp(
      12.0,
      math.max(12.0, screen.width - menuWidth - 12.0),
    );

    final Alignment scaleAlignment = Alignment(
      ((effectiveAnchor.center.dx - left) / menuWidth * 2 - 1).clamp(-1.0, 1.0),
      openAbove ? 1.0 : -1.0,
    );

    final CurvedAnimation curved = CurvedAnimation(
      parent: animation,
      curve: SuginaMotion.curve,
    );

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              behavior: HitTestBehavior.opaque,
            ),
          ),
          Positioned(
            left: left,
            top: top,
            width: menuWidth,
            child: FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.92, end: 1.0).animate(curved),
                alignment: scaleAlignment,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxAvailableHeight),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: const BorderRadius.all(
                        Radius.circular(SuginaRadii.menu),
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: colors.shadow,
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: const BorderRadius.all(
                        Radius.circular(SuginaRadii.menu),
                      ),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.glass,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.menu),
                            ),
                            border: Border.all(
                              color: colors.thread,
                              width: 1,
                            ),
                            image: const DecorationImage(
                              image: AssetImage('assets/art/paper_grain.png'),
                              repeat: ImageRepeat.repeat,
                              opacity: 0.35,
                            ),
                          ),
                          child: SingleChildScrollView(
                            physics: const ClampingScrollPhysics(),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                if (hasQuick)
                                  _QuickActionStrip(
                                    actions: quickActions!,
                                    onExecute: (SuginaQuickAction act) {
                                      Navigator.of(context).pop();
                                      Future<void>.microtask(act.onTap);
                                    },
                                  ),
                                for (int i = 0; i < items.length; i++) ...<Widget>[
                                  if (i > 0)
                                    Divider(
                                      height: 1,
                                      thickness: 1,
                                      indent: 14,
                                      endIndent: 14,
                                      color: colors.line,
                                    ),
                                  _AnchorMenuItemRow(
                                    item: items[i],
                                    onExecute: () {
                                      Navigator.of(context).pop();
                                      Future<void>.microtask(items[i].onTap);
                                    },
                                  ),
                                ],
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
          ),
        ],
      ),
    );
  }
}

class _QuickActionStrip extends StatelessWidget {
  const _QuickActionStrip({
    required this.actions,
    required this.onExecute,
  });

  final List<SuginaQuickAction> actions;
  final void Function(SuginaQuickAction action) onExecute;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: colors.mistGradient(),
        border: Border(
          bottom: BorderSide(color: colors.thread, width: 1),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Row(
          children: actions.map((SuginaQuickAction action) {
            final Color iconColor = action.color ??
                (action.isFavorited ? colors.star : colors.tone);
            return Expanded(
              child: Opacity(
                opacity: action.enabled ? 1.0 : SuginaMotion.disabledOpacity,
                child: Semantics(
                  button: true,
                  enabled: action.enabled,
                  label: action.label,
                  child: GestureDetector(
                    onTap: action.enabled ? () => onExecute(action) : null,
                    behavior: HitTestBehavior.opaque,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 54),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          FideluneIcon(
                            action.icon,
                            size: 20,
                            filled: action.filled || action.isFavorited,
                            color: iconColor,
                          ),
                          const SizedBox(height: 5),
                          Text(
                            action.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SuginaTypography.small.copyWith(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: action.isFavorited
                                  ? colors.star
                                  : colors.text,
                            ),
                          ),
                        ],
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

class _AnchorMenuItemRow extends StatelessWidget {
  const _AnchorMenuItemRow({
    required this.item,
    required this.onExecute,
  });

  final SuginaMenuItem item;
  final VoidCallback onExecute;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final Color fg = item.isDestructive ? colors.danger : colors.text;
    final Color iconColor = item.isDestructive ? colors.danger : colors.tone;

    return Opacity(
      opacity: item.enabled ? 1.0 : SuginaMotion.disabledOpacity,
      child: Semantics(
        button: true,
        enabled: item.enabled,
        label: item.label,
        child: GestureDetector(
          onTap: item.enabled ? onExecute : null,
          behavior: HitTestBehavior.opaque,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: <Widget>[
                  FideluneIcon(
                    item.icon,
                    size: 19,
                    color: iconColor,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.body.copyWith(
                            fontSize: 15,
                            fontWeight: item.isDestructive
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: fg,
                          ),
                        ),
                        if (item.subtitle != null &&
                            item.subtitle!.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            item.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SuginaTypography.small.copyWith(
                              fontSize: 12,
                              color: colors.mut,
                            ),
                          ),
                        ],
                      ],
                    ),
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

/// Sugina V3.2 double-framed cardstock centered confirmation dialog
/// (`width: 82%`, `radius: 13`, `--ink` title, cancel / confirm).
Future<bool?> showSuginaConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String cancelLabel = '取消',
  String confirmLabel = '确认',
  bool isDestructive = false,
}) {
  return showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: cancelLabel,
    barrierColor: const Color(0x550D1B2B),
    transitionDuration: SuginaMotion.durationOf(context, SuginaMotion.menuPop),
    pageBuilder: (
      BuildContext dialogContext,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
    ) {
      return _SuginaCardstockDialogShell(
        animation: animation,
        title: title,
        body: Text(
          message,
          style: SuginaTypography.body.copyWith(
            fontSize: 14.5,
            height: 1.55,
            color: dialogContext.sugina.text,
          ),
        ),
        cancelLabel: cancelLabel,
        confirmLabel: confirmLabel,
        isDestructive: isDestructive,
        onCancel: () => Navigator.of(dialogContext).pop(false),
        onConfirm: () => Navigator.of(dialogContext).pop(true),
      );
    },
  );
}

/// Sugina V3.2 double-framed cardstock centered text-input dialog.
Future<String?> showSuginaTextInputDialog(
  BuildContext context, {
  required String title,
  String? message,
  String? initialValue,
  String? hintText,
  String cancelLabel = '取消',
  String confirmLabel = '确定',
  String? Function(String value)? validator,
}) {
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: cancelLabel,
    barrierColor: const Color(0x550D1B2B),
    transitionDuration: SuginaMotion.durationOf(context, SuginaMotion.menuPop),
    pageBuilder: (
      BuildContext dialogContext,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
    ) {
      return _SuginaTextInputDialogBody(
        animation: animation,
        title: title,
        message: message,
        initialValue: initialValue,
        hintText: hintText,
        cancelLabel: cancelLabel,
        confirmLabel: confirmLabel,
        validator: validator,
      );
    },
  );
}

class _SuginaTextInputDialogBody extends StatefulWidget {
  const _SuginaTextInputDialogBody({
    required this.animation,
    required this.title,
    this.message,
    this.initialValue,
    this.hintText,
    required this.cancelLabel,
    required this.confirmLabel,
    this.validator,
  });

  final Animation<double> animation;
  final String title;
  final String? message;
  final String? initialValue;
  final String? hintText;
  final String cancelLabel;
  final String confirmLabel;
  final String? Function(String value)? validator;

  @override
  State<_SuginaTextInputDialogBody> createState() =>
      _SuginaTextInputDialogBodyState();
}

class _SuginaTextInputDialogBodyState
    extends State<_SuginaTextInputDialogBody> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String value = _controller.text.trim();
    final String? validationError = widget.validator?.call(value) ??
        (value.isEmpty ? '请输入名称' : null);
    if (validationError != null) {
      setState(() {
        _errorText = validationError;
      });
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return _SuginaCardstockDialogShell(
      animation: widget.animation,
      title: widget.title,
      cancelLabel: widget.cancelLabel,
      confirmLabel: widget.confirmLabel,
      onCancel: () => Navigator.of(context).pop(null),
      onConfirm: _submit,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.message != null && widget.message!.isNotEmpty) ...<Widget>[
            Text(
              widget.message!,
              style: SuginaTypography.small.copyWith(
                fontSize: 13.5,
                height: 1.45,
                color: colors.mut,
              ),
            ),
            const SizedBox(height: 12),
          ],
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.glass,
              borderRadius: const BorderRadius.all(Radius.circular(9)),
              border: Border.all(
                color: _errorText != null ? colors.danger : colors.line,
                width: 1,
              ),
            ),
            child: TextField(
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() {
                    _errorText = null;
                  });
                }
              },
              style: SuginaTypography.body.copyWith(
                fontSize: 15,
                color: colors.text,
              ),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                hintText: widget.hintText,
                hintStyle: SuginaTypography.body.copyWith(
                  fontSize: 15,
                  color: colors.mut,
                ),
              ),
            ),
          ),
          if (_errorText != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              _errorText!,
              style: SuginaTypography.small.copyWith(
                fontSize: 12.5,
                color: colors.danger,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SuginaCardstockDialogShell extends StatelessWidget {
  const _SuginaCardstockDialogShell({
    required this.animation,
    required this.title,
    required this.body,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.onCancel,
    required this.onConfirm,
    this.isDestructive = false,
  });

  final Animation<double> animation;
  final String title;
  final Widget body;
  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final Size screen = MediaQuery.sizeOf(context);
    final double dialogWidth = math.min(screen.width * 0.82, 360.0);
    final CurvedAnimation curved = CurvedAnimation(
      parent: animation,
      curve: SuginaMotion.curve,
    );

    return AnimatedPadding(
      duration: SuginaMotion.durationOf(context, SuginaMotion.standard),
      padding: MediaQuery.viewInsetsOf(context),
      child: Center(
        child: FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            child: Material(
              type: MaterialType.transparency,
              child: SizedBox(
                width: dialogWidth,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: colors.cardstockGradient,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.dialog),
                    ),
                    border: Border.all(color: colors.thread, width: 1),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: colors.shadow,
                        blurRadius: 20,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.dialog),
                    ),
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        image: DecorationImage(
                          image: AssetImage('assets/art/paper_grain.png'),
                          repeat: ImageRepeat.repeat,
                          opacity: 0.35,
                        ),
                      ),
                      // Double-framed cardstock inset (`4px --glass` + `1px --line`)
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(color: colors.glass, width: 4),
                          borderRadius: const BorderRadius.all(
                            Radius.circular(SuginaRadii.dialog - 1),
                          ),
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(color: colors.line, width: 1),
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.dialog - 4),
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(18, 18, 18, 10),
                                child: Text(
                                  title,
                                  style: SuginaTypography.subhead.copyWith(
                                    color: colors.ink,
                                  ),
                                ),
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(18, 0, 18, 18),
                                child: body,
                              ),
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: colors.line,
                              ),
                              IntrinsicHeight(
                                child: Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: onCancel,
                                        behavior: HitTestBehavior.opaque,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minHeight: 46,
                                          ),
                                          child: Center(
                                            child: Text(
                                              cancelLabel,
                                              style: SuginaTypography.body
                                                  .copyWith(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w500,
                                                color: colors.mut,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    VerticalDivider(
                                      width: 1,
                                      thickness: 1,
                                      color: colors.line,
                                    ),
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: onConfirm,
                                        behavior: HitTestBehavior.opaque,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minHeight: 46,
                                          ),
                                          child: Center(
                                            child: Text(
                                              confirmLabel,
                                              style: SuginaTypography.body
                                                  .copyWith(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                                color: isDestructive
                                                    ? colors.danger
                                                    : colors.ink,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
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
          ),
        ),
      ),
    );
  }
}

/// Opens the canonical Sugina V3.2 track context menu:
/// - Top quick strip: Share (with audit-03 CUE whole-image confirmation),
///   Add to Playlist, Star/Unstar.
/// - List: 修改所属分类, 前往所属专辑 (hidden when [inNativeAlbum] is true),
///   曲目信息, 文件管理 (+ optional [extraItems]).
Future<void> showTrackContextMenu(
  BuildContext context,
  WidgetRef ref, {
  required TrackWithFile trackWithFile,
  required Rect anchorRect,
  bool inNativeAlbum = false,
  bool? isFavoritedOverride,
  FutureOr<void> Function(String albumId)? onOpenAlbum,
  FutureOr<void> Function(TrackWithFile track)? onOpenFileManagement,
  FutureOr<void> Function(TrackWithFile track)? onOpenTrackInfo,
  FutureOr<void> Function(bool isFavorited)? onFavoriteChanged,
  List<SuginaMenuItem> extraItems = const <SuginaMenuItem>[],
}) async {
  final AppServices services = ref.read(appServicesProvider);
  final TrackRow track = trackWithFile.track;
  final bool isFavorited = isFavoritedOverride ?? trackWithFile.isFavorited;
  final bool isPlayable = trackWithFile.isPlayable;

  final List<SuginaQuickAction> quickActions = <SuginaQuickAction>[
    SuginaQuickAction(
      icon: FideluneIconId.share,
      label: '分享',
      enabled: isPlayable,
      onTap: () => _handleShareTrack(context, ref, trackWithFile),
    ),
    SuginaQuickAction(
      icon: FideluneIconId.playlist,
      label: '加入歌单',
      enabled: isPlayable,
      onTap: () async {
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => BatchPlaylistSelectionPage(
              trackIds: <String>[track.trackId],
              contextTitle: track.titleRaw,
            ),
          ),
        );
      },
    ),
    SuginaQuickAction(
      icon: FideluneIconId.star,
      label: isFavorited ? '已收藏' : '收藏',
      isFavorited: isFavorited,
      filled: isFavorited,
      enabled: isPlayable || isFavorited,
      onTap: () async {
        try {
          final ToggleTrackFavoriteResult result =
              await services.libraryService.toggleTrackFavorite(track.trackId);
          showToast(ref, result.isFavorited ? '已加入收藏' : '已取消收藏');
          await onFavoriteChanged?.call(result.isFavorited);
        } catch (e) {
          showToast(ref, '更新收藏失败：$e');
        }
      },
    ),
  ];

  final List<SuginaMenuItem> items = <SuginaMenuItem>[
    SuginaMenuItem(
      icon: FideluneIconId.category,
      label: '修改所属分类',
      enabled: isPlayable,
      onTap: () async {
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => BatchCategorySelectionPage(
              trackIds: <String>[track.trackId],
              title: track.titleRaw,
            ),
          ),
        );
      },
    ),
    if (!inNativeAlbum && track.nativeAlbumId.isNotEmpty)
      SuginaMenuItem(
        icon: FideluneIconId.album,
        label: '前往所属专辑',
        onTap: () async {
          await onOpenAlbum?.call(track.nativeAlbumId);
        },
      ),
    SuginaMenuItem(
      icon: FideluneIconId.info,
      label: '曲目信息',
      onTap: () async {
        if (onOpenTrackInfo != null) {
          await onOpenTrackInfo(trackWithFile);
          return;
        }
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => TrackInfoPage(trackWithFile: trackWithFile),
          ),
        );
      },
    ),
    SuginaMenuItem(
      icon: FideluneIconId.folder,
      label: '文件管理',
      onTap: () async {
        await onOpenFileManagement?.call(trackWithFile);
      },
    ),
    ...extraItems,
  ];

  if (!context.mounted) return;
  await showSuginaAnchorMenu(
    context,
    anchorRect: anchorRect,
    quickActions: quickActions,
    items: items,
  );
}

Future<void> _handleShareTrack(
  BuildContext context,
  WidgetRef ref,
  TrackWithFile trackWithFile,
) async {
  final AppServices services = ref.read(appServicesProvider);
  final WholeImageShareInfo? info = await services.fileManagementService
      .getWholeImageShareInfo(trackWithFile.track.trackId);

  if (info == null) {
    showToast(ref, '当前曲目原件不可用，无法分享');
    return;
  }

  // Audit 03: explicit whole-image confirmation for CUE multi-track images.
  if (info.isCueImage) {
    if (!context.mounted) return;
    final bool? confirmed = await showSuginaConfirmDialog(
      context,
      title: info.menuLabel,
      message: '该曲目来自整轨音频镜像「${info.fileName}」（共包含 ${info.activeTrackCount} 首有效曲目）。'
          '系统将直接分享整轨原始音频文件，而非单独拆出的单曲。确认继续分享吗？',
      confirmLabel: '分享整轨原件',
    );
    if (confirmed != true) return;
  }

  final FileOpResult result =
      await services.fileManagementService.shareTrackFileVerified(
    trackWithFile.track.trackId,
    expectedInfo: info,
  );
  if (!result.success && result.errorCode != PlatformErrorCode.cancelled) {
    showToast(ref, result.detail ?? '分享原件失败，请稍后重试');
  }
}

/// Opens the canonical Sugina V3.2 album context menu:
/// 1. 加入歌单 (with exact track count)
/// 2. 修改所属分类 (with exact track count)
/// 3. 专辑信息
/// 4. 前往音源文件夹
/// 5. Native `从曲库移除` OR Custom `取消自设专辑` (both with double confirmation!)
Future<void> showAlbumContextMenu(
  BuildContext context,
  WidgetRef ref, {
  required AlbumSummary albumSummary,
  required Rect anchorRect,
  List<String>? displayedTrackIds,
  FutureOr<void> Function(String folderRelPath)? onOpenFolder,
  FutureOr<void> Function(AlbumRow album)? onOpenAlbumInfo,
  FutureOr<void> Function(String albumId)? onAlbumRemovedOrCancelled,
}) async {
  final AppServices services = ref.read(appServicesProvider);
  final AlbumRow album = albumSummary.album;

  List<String> targetTrackIds = displayedTrackIds ?? const <String>[];
  if (targetTrackIds.isEmpty) {
    final AlbumDetailView? detail = await services.libraryService.getAlbumDetail(
      album.albumId,
      entryMode: AlbumEntryMode.sources,
    );
    if (detail != null) {
      targetTrackIds = detail.allActiveTracks
          .map((TrackWithFile t) => t.track.trackId)
          .toList(growable: false);
    }
  }

  final int trackCount = targetTrackIds.length;
  final String displayTitle =
      album.titleDisplay.isNotEmpty ? album.titleDisplay : album.titleRaw;

  final List<SuginaMenuItem> items = <SuginaMenuItem>[
    SuginaMenuItem(
      icon: FideluneIconId.playlist,
      label: '加入歌单（含 $trackCount 首）',
      enabled: trackCount > 0,
      onTap: () async {
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => BatchPlaylistSelectionPage(
              trackIds: targetTrackIds,
              contextTitle: displayTitle,
            ),
          ),
        );
      },
    ),
    SuginaMenuItem(
      icon: FideluneIconId.category,
      label: '修改所属分类（含 $trackCount 首）',
      enabled: trackCount > 0,
      onTap: () async {
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => BatchCategorySelectionPage(
              trackIds: targetTrackIds,
              title: displayTitle,
            ),
          ),
        );
      },
    ),
    SuginaMenuItem(
      icon: FideluneIconId.info,
      label: '专辑信息',
      onTap: () async {
        if (onOpenAlbumInfo != null) {
          await onOpenAlbumInfo(album);
          return;
        }
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => AlbumInfoPage(
              album: album,
              trackCount: albumSummary.activeTrackCount > 0
                  ? albumSummary.activeTrackCount
                  : trackCount,
              totalDurationMs: albumSummary.totalDurationMs,
            ),
          ),
        );
      },
    ),
    SuginaMenuItem(
      icon: FideluneIconId.folder,
      label: '前往音源文件夹',
      onTap: () async {
        await onOpenFolder?.call(album.folderRelPath);
      },
    ),
    if (album.isNative)
      SuginaMenuItem(
        icon: FideluneIconId.trash,
        label: '从曲库移除',
        isDestructive: true,
        onTap: () => _handleRemoveNativeAlbum(
          context,
          ref,
          album: album,
          onCompleted: onAlbumRemovedOrCancelled,
        ),
      )
    else
      SuginaMenuItem(
        icon: FideluneIconId.trash,
        label: '取消自设专辑',
        isDestructive: true,
        onTap: () => _handleCancelCustomAlbum(
          context,
          ref,
          album: album,
          onCompleted: onAlbumRemovedOrCancelled,
        ),
      ),
  ];

  if (!context.mounted) return;
  await showSuginaAnchorMenu(
    context,
    anchorRect: anchorRect,
    items: items,
  );
}

Future<void> _handleRemoveNativeAlbum(
  BuildContext context,
  WidgetRef ref, {
  required AlbumRow album,
  FutureOr<void> Function(String albumId)? onCompleted,
}) async {
  final String title =
      album.titleDisplay.isNotEmpty ? album.titleDisplay : album.titleRaw;

  if (!context.mounted) return;
  final bool? step1 = await showSuginaConfirmDialog(
    context,
    title: '从曲库移除「$title」？',
    message: '此操作会将整张原生专辑移出曲库并清除其关联收藏与播放索引，但不会删除您的原始音频文件。'
        '移除后将保留限期纠错恢复记录。',
    confirmLabel: '继续移除',
    isDestructive: true,
  );
  if (step1 != true || !context.mounted) return;

  final bool? step2 = await showSuginaConfirmDialog(
    context,
    title: '二次确认：从曲库移除',
    message: '请再次确认将「$title」从曲库移除。若当前正在播放该专辑曲目，播放将会停止。',
    confirmLabel: '确认移除',
    isDestructive: true,
  );
  if (step2 != true) return;

  final AppServices services = ref.read(appServicesProvider);
  try {
    await services.correctionAndRecoveryService
        .removeNativeAlbumFromLibrary(album.albumId);
    services.discoverService.evictRemovedAlbumsFromCache(<String>[album.albumId]);
    ref.invalidate(discoverSnapshotProvider);
    showToast(ref, '已从曲库移除「$title」');
    await onCompleted?.call(album.albumId);
  } catch (e) {
    showToast(ref, '从曲库移除失败：$e');
  }
}

Future<void> _handleCancelCustomAlbum(
  BuildContext context,
  WidgetRef ref, {
  required AlbumRow album,
  FutureOr<void> Function(String albumId)? onCompleted,
}) async {
  final String title =
      album.titleDisplay.isNotEmpty ? album.titleDisplay : album.titleRaw;

  if (!context.mounted) return;
  final bool? step1 = await showSuginaConfirmDialog(
    context,
    title: '取消自设专辑「$title」？',
    message: '此操作仅撤销该文件夹的自设专辑定义及其整张收藏状态，不会影响任何曲目、单曲收藏、歌单或原始文件。',
    confirmLabel: '继续取消',
    isDestructive: true,
  );
  if (step1 != true || !context.mounted) return;

  final bool? step2 = await showSuginaConfirmDialog(
    context,
    title: '二次确认：取消自设专辑',
    message: '请再次确认取消自设专辑「$title」。取消后可在恢复期限内从纠错记录中恢复。',
    confirmLabel: '确认取消',
    isDestructive: true,
  );
  if (step2 != true) return;

  final AppServices services = ref.read(appServicesProvider);
  try {
    await services.correctionAndRecoveryService
        .cancelCustomFolderAlbum(album.albumId);
    services.discoverService.evictRemovedAlbumsFromCache(<String>[album.albumId]);
    ref.invalidate(discoverSnapshotProvider);
    showToast(ref, '已取消自设专辑「$title」');
    await onCompleted?.call(album.albumId);
  } catch (e) {
    showToast(ref, '取消自设专辑失败：$e');
  }
}

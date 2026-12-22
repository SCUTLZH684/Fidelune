import 'package:flutter/material.dart';

import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import 'artwork_widget.dart';

/// Formats a track duration in milliseconds as `m:ss` or `h:mm:ss`.
String formatTrackDurationMs(int durationMs) {
  if (durationMs <= 0) return '0:00';
  final int totalSeconds = (durationMs / 1000).round();
  final int hours = totalSeconds ~/ 3600;
  final int minutes = (totalSeconds % 3600) ~/ 60;
  final int seconds = totalSeconds % 60;
  final String secStr = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final String minStr = minutes.toString().padLeft(2, '0');
    return '$hours:$minStr:$secStr';
  }
  return '$minutes:$secStr';
}

/// Multi-disc header pill (`CD 1`, `CD 2`, ...) matching Sugina V3.2 `.disc`.
class SuginaDiscHeader extends StatelessWidget {
  const SuginaDiscHeader({
    required this.discNumber,
    super.key,
    this.padding = const EdgeInsets.fromLTRB(20, 14, 20, 6),
  });

  final int discNumber;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: padding,
      child: Align(
        alignment: Alignment.centerLeft,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.tint,
            borderRadius: const BorderRadius.all(Radius.circular(2)),
            border: Border.all(color: colors.line, width: 1),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              'CD $discNumber',
              style: SuginaTypography.small.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.2,
                color: colors.ink,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Album-detail track row (`minHeight: 53`):
/// - Leading width-36 column: red filled star at left when favorited, Georgia
///   serif track number, or [SuginaEqualizerBars] when active.
/// - 2px `--gold` left accent bar + `--tint` background when [isCurrent].
/// - 0.54 opacity when missing/removed (`isUnavailable`).
/// - Trailing `…` button (`>= 44x44`); long-press on row and tapping `…` open
///   the exact same anchored context menu via [onOpenMenu].
class SuginaAlbumTrackRow extends StatelessWidget {
  const SuginaAlbumTrackRow({
    required this.trackNumber,
    required this.title,
    super.key,
    this.artist,
    this.durationMs,
    this.isFavorited = false,
    this.isCurrent = false,
    this.isPlaying = false,
    this.isUnavailable = false,
    this.isLocatedHighlight = false,
    this.onTap,
    this.onOpenMenu,
  });

  final int trackNumber;
  final String title;
  final String? artist;
  final int? durationMs;
  final bool isFavorited;
  final bool isCurrent;
  final bool isPlaying;
  final bool isUnavailable;
  final bool isLocatedHighlight;
  final VoidCallback? onTap;
  final void Function(Rect anchorRect)? onOpenMenu;

  void _openMenuFromContext(BuildContext anchorContext) {
    final void Function(Rect)? cb = onOpenMenu;
    if (cb == null) return;
    final RenderObject? ro = anchorContext.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      cb(ro.localToGlobal(Offset.zero) & ro.size);
    } else {
      cb(Rect.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool showArtist = artist != null && artist!.trim().isNotEmpty;

    Widget rowContent = Container(
      constraints: const BoxConstraints(minHeight: 53),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
      decoration: BoxDecoration(
        color: isCurrent ? colors.tint : Colors.transparent,
        borderRadius: const BorderRadius.all(Radius.circular(4)),
        border: isLocatedHighlight
            ? Border.all(color: colors.gold, width: 1.5)
            : null,
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.all(Radius.circular(4)),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              // 2px --gold left bar when current
              Container(
                width: 2,
                color: isCurrent ? colors.gold : Colors.transparent,
              ),
              const SizedBox(width: 6),
              // Width-36 Georgia serif track number / equalizer + red star
              SizedBox(
                width: 36,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    if (isFavorited) ...<Widget>[
                      FideluneIcon(
                        FideluneIconId.star,
                        size: 11,
                        filled: true,
                        color: colors.star,
                      ),
                      const SizedBox(width: 2),
                    ],
                    if (isCurrent)
                      SuginaEqualizerBars(
                        isPlaying: isPlaying,
                        color: colors.tone,
                        height: 14,
                        width: 15,
                      )
                    else
                      Flexible(
                        child: Text(
                          trackNumber > 0 ? '$trackNumber' : '–',
                          maxLines: 1,
                          overflow: TextOverflow.fade,
                          softWrap: false,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: SuginaTypography.bookFamily,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: colors.mut,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // Title & optional artist
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SuginaTypography.body.copyWith(
                          fontSize: 15.5,
                          fontWeight:
                              isCurrent ? FontWeight.w600 : FontWeight.w400,
                          letterSpacing: 0.15,
                          color: isCurrent ? colors.ink : colors.text,
                        ),
                      ),
                      if (showArtist) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          artist!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.small.copyWith(
                            color: colors.mut,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (durationMs != null && durationMs! > 0) ...<Widget>[
                const SizedBox(width: 6),
                Text(
                  formatTrackDurationMs(durationMs!),
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
              if (onOpenMenu != null)
                Builder(
                  builder: (BuildContext btnContext) {
                    return Semantics(
                      button: true,
                      label: '更多操作',
                      child: GestureDetector(
                        onTap: () => _openMenuFromContext(btnContext),
                        behavior: HitTestBehavior.opaque,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: FideluneIcon(
                              FideluneIconId.more,
                              size: 18,
                              color: colors.mut,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                )
              else
                const SizedBox(width: 12),
            ],
          ),
        ),
      ),
    );

    if (isUnavailable) {
      rowContent = Opacity(opacity: 0.54, child: rowContent);
    }

    return Builder(
      builder: (BuildContext rowContext) {
        return GestureDetector(
          onTap: isUnavailable ? null : onTap,
          onLongPress: onOpenMenu == null
              ? null
              : () => _openMenuFromContext(rowContext),
          behavior: HitTestBehavior.opaque,
          child: rowContent,
        );
      },
    );
  }
}

/// Rich track row (`minHeight: 61`) with 44x44 cover artwork, title, artist,
/// optional gray unavailable status label (`已从曲库移除` / `原始文件缺失`),
/// optional edit-mode checkbox/selection tint, and trailing `…` menu button.
class SuginaRichTrackRow extends StatelessWidget {
  const SuginaRichTrackRow({
    required this.title,
    super.key,
    this.artist,
    this.artworkSha256,
    this.sourceRelPath,
    this.statusLabel,
    this.isFavorited = false,
    this.isCurrent = false,
    this.isPlaying = false,
    this.isUnavailable = false,
    this.isEditMode = false,
    this.isSelected = false,
    this.trailing,
    this.onTap,
    this.onOpenMenu,
    this.onToggleSelect,
  });

  final String title;
  final String? artist;
  final String? artworkSha256;
  final String? sourceRelPath;
  final String? statusLabel;
  final bool isFavorited;
  final bool isCurrent;
  final bool isPlaying;
  final bool isUnavailable;
  final bool isEditMode;
  final bool isSelected;
  final Widget? trailing;
  final VoidCallback? onTap;
  final void Function(Rect anchorRect)? onOpenMenu;
  final VoidCallback? onToggleSelect;

  void _openMenuFromContext(BuildContext anchorContext) {
    final void Function(Rect)? cb = onOpenMenu;
    if (cb == null) return;
    final RenderObject? ro = anchorContext.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      cb(ro.localToGlobal(Offset.zero) & ro.size);
    } else {
      cb(Rect.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool highlightTint = isCurrent || (isEditMode && isSelected);
    final bool hasStatus = statusLabel != null && statusLabel!.trim().isNotEmpty;
    final String effectiveArtist =
        (artist != null && artist!.trim().isNotEmpty) ? artist! : '未知艺术家';

    Widget cover = FideluneArtwork(
      artworkSha256: artworkSha256,
      sourceRelPath: sourceRelPath,
      seedTitle: title,
      size: 44,
      borderRadius: const BorderRadius.all(
        Radius.circular(SuginaRadii.miniCover),
      ),
      showShadow: false,
    );

    if (isCurrent) {
      cover = Stack(
        alignment: Alignment.center,
        children: <Widget>[
          cover,
          Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(
              color: Color(0x78102235),
              borderRadius: BorderRadius.all(
                Radius.circular(SuginaRadii.miniCover),
              ),
            ),
            alignment: Alignment.center,
            child: SuginaEqualizerBars(
              isPlaying: isPlaying,
              color: const Color(0xFFFFF8E9),
              height: 15,
              width: 16,
            ),
          ),
        ],
      );
    }

    Widget infoBlock = Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                if (isFavorited) ...<Widget>[
                  FideluneIcon(
                    FideluneIconId.star,
                    size: 11,
                    filled: true,
                    color: colors.star,
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15.5,
                      fontWeight:
                          isCurrent ? FontWeight.w600 : FontWeight.w400,
                      letterSpacing: 0.15,
                      color: isCurrent ? colors.ink : colors.text,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Row(
              children: <Widget>[
                Flexible(
                  child: Text(
                    effectiveArtist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.small.copyWith(
                      color: colors.mut,
                    ),
                  ),
                ),
                if (hasStatus) ...<Widget>[
                  const SizedBox(width: 6),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.soft,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(SuginaRadii.badge),
                      ),
                      border: Border.all(color: colors.line, width: 1),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      child: Text(
                        statusLabel!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SuginaTypography.small.copyWith(
                          fontSize: 11,
                          color: colors.mut,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );

    if (isUnavailable) {
      cover = Opacity(opacity: 0.54, child: cover);
      infoBlock = Expanded(
        child: Opacity(
          opacity: 0.54,
          child: (infoBlock as Expanded).child,
        ),
      );
    }

    final Widget rowContainer = Container(
      constraints: const BoxConstraints(minHeight: 61),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
      decoration: BoxDecoration(
        color: highlightTint ? colors.tint : Colors.transparent,
        borderRadius: const BorderRadius.all(Radius.circular(4)),
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.all(Radius.circular(4)),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Container(
                width: 2,
                color: isCurrent ? colors.gold : Colors.transparent,
              ),
              const SizedBox(width: 8),
              if (isEditMode) ...<Widget>[
                _SuginaRowCheckbox(isSelected: isSelected),
                const SizedBox(width: 10),
              ],
              cover,
              const SizedBox(width: 12),
              infoBlock,
              if (trailing != null)
                trailing!
              else if (!isEditMode && onOpenMenu != null)
                Builder(
                  builder: (BuildContext btnContext) {
                    return Semantics(
                      button: true,
                      label: '更多操作',
                      child: GestureDetector(
                        onTap: () => _openMenuFromContext(btnContext),
                        behavior: HitTestBehavior.opaque,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: FideluneIcon(
                              FideluneIconId.more,
                              size: 18,
                              color: colors.mut,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                )
              else
                const SizedBox(width: 12),
            ],
          ),
        ),
      ),
    );

    return Builder(
      builder: (BuildContext rowContext) {
        return GestureDetector(
          onTap: isEditMode
              ? onToggleSelect
              : (isUnavailable ? null : onTap),
          onLongPress: (!isEditMode && onOpenMenu != null)
              ? () => _openMenuFromContext(rowContext)
              : null,
          behavior: HitTestBehavior.opaque,
          child: rowContainer,
        );
      },
    );
  }
}

class _SuginaRowCheckbox extends StatelessWidget {
  const _SuginaRowCheckbox({required this.isSelected});

  final bool isSelected;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: isSelected ? colors.ink : Colors.transparent,
        shape: BoxShape.circle,
        border: Border.all(
          color: isSelected ? colors.ink : colors.line,
          width: 1.5,
        ),
      ),
      alignment: Alignment.center,
      child: isSelected
          ? FideluneIcon(
              FideluneIconId.check,
              size: 13,
              color: colors.ivory,
              strokeWidth: 2.0,
            )
          : null,
    );
  }
}

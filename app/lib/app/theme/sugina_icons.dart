import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'sugina_tokens.dart';

/// Complete set of Fidelune icon identifiers matching `glyph` in
/// `design/P2-T3/C2-Sugina-V3.2/index.html`.
enum FideluneIconId {
  discover,
  signal,
  shelf,
  settings,
  play,
  pause,
  next,
  prev,
  star,
  lyrics,
  device,
  list,
  sequence,
  shuffle,
  repeat,
  repeatOne,
  search,
  more,
  back,
  right,
  down,
  close,
  check,
  plus,
  album,
  folder,
  music,
  category,
  playlist,
  person,
  cloud,
  phone,
  refresh,
  history,
  share,
  trash,
  edit,
  info,
  locate,
  moon,
  circle,
  filter,
  warning,
}

/// Renders a pixel-faithful Sugina V3.2 vector glyph using `flutter_svg`.
///
/// Honors all Sugina V3.2 conventions:
/// - Default stroke width `1.55` (`#phone svg[stroke-width="1.75"]{stroke-width:1.55}`).
/// - Solid glyphs (`discover`, `more`, `play`, `pause`, `next`, `prev`) fill cleanly with `stroke-width="0"`.
/// - `discover` uses `viewBox="360 437 534 400"` with width `size * 1.35`.
/// - `prev` mirrors `next` horizontally (`translate(24 0) scale(-1 1)`).
/// - `filled: true` fills stroke icons (such as favorited `star`) while keeping outer stroke dimensions.
class FideluneIcon extends StatelessWidget {
  const FideluneIcon(
    this.id, {
    super.key,
    this.size = 22,
    this.color,
    this.filled = false,
    this.strokeWidth = 1.55,
    this.semanticLabel,
  });

  final FideluneIconId id;
  final double size;
  final Color? color;
  final bool filled;
  final double strokeWidth;
  final String? semanticLabel;

  /// Raw glyph path dictionary extracted verbatim from `C2-Sugina-V3.2/index.html`.
  /// Entries prefixed with `!` are solid filled silhouettes.
  static const Map<FideluneIconId, String> _glyphs = <FideluneIconId, String>{
    FideluneIconId.discover:
        '!M573.5 683Q600 655 641 667.5L654.6 498C656 482 671 479 684 487C708 502 727 521 741 549C754 573 767 583 784 588C790 590 791 598 784 600C758 610 727 600 704 573Q689 554 679 548L666.5 708Q666 712 663 718Q621 693 573.5 683ZM677 712C706 696 761 661 790 682C816 704 843 726 884 748C841 750 785 740 782 702C781 689 774 686 752 693C726 701 669 726 677 712ZM370 792C435 738 482 686 559 693C651 699 694 774 809 792C708 811 646 721 563 713C496 708 430 780 370 792Z',
    FideluneIconId.signal:
        'M14 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0M8 7.5a6 6 0 0 1 8 0M5.5 4.5a10 10 0 0 1 13 0M6 11a6 6 0 0 0 4 6.7M2 10a10 10 0 0 0 6.5 11.5M18 11a6 6 0 0 1-4 6.7M22 10a10 10 0 0 1-6.5 11.5',
    FideluneIconId.shelf:
        'M2 3l8 3v13l-8 2zM22 3l-8 3v13l8 2zM2 10l8 1m4 0 8-1M2 16l8-1m4 0 8 1M5 6v4m2 3v2m10-8v3m2 2v3M5 18v2m13-3v3',
    FideluneIconId.settings:
        'M5 3v10m0 5v3M12 3v3m0 5v10m7-18v9m0 5v4M3 13h4v5H3zM10 6h4v5h-4zm7 6h4v5h-4z',
    FideluneIconId.search:
        'M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 1 1 15 0M16 16l5 5',
    FideluneIconId.back: 'M15 4 7 12l8 8',
    FideluneIconId.right: 'm9 5 7 7-7 7',
    FideluneIconId.down: 'm4 8 8 8 8-8',
    FideluneIconId.close: 'm6 6 12 12M6 18 18 6',
    FideluneIconId.check: 'm4 12 5 5L20 6',
    FideluneIconId.plus: 'M12 4v16M4 12h16',
    FideluneIconId.more:
        '!M6 12a2 2 0 1 0-4 0 2 2 0 1 0 4 0m8 0a2 2 0 1 0-4 0 2 2 0 1 0 4 0m8 0a2 2 0 1 0-4 0 2 2 0 1 0 4 0',
    FideluneIconId.star:
        'M12 2 15 8.4l7 1-5.1 4.9 1.2 7-6.1-3.4-6.2 3.4 1.2-7-5-4.9 7-1Z',
    FideluneIconId.play: '!M5 4Q5 1 8 3L21 11Q23 12 21 13L8 21Q5 23 5 20Z',
    FideluneIconId.pause:
        '!M5 3h4q1 0 1 1v16q0 1-1 1H5q-1 0-1-1V4Q4 3 5 3m10 0h4q1 0 1 1v16q0 1-1 1h-4q-1 0-1-1V4q0-1 1-1',
    FideluneIconId.next:
        '!M1 5q0-2 2-1l9 6V5q0-2 2-1l9 7q1 1 0 2l-9 7q-2 1-2-1v-5l-9 6q-2 1-2-1Z',
    FideluneIconId.shuffle:
        'M3 6h2c6 0 8 12 13 12h3m-3-3 3 3-3 3M3 18h2c2 0 4-2 5-4m4-5q2-3 4-3h3m-3-3 3 3-3 3',
    FideluneIconId.sequence: 'M3 5h18M3 12h9M3 19h9M16 10l6 4.5-6 4.5Z',
    FideluneIconId.repeatOne:
        'M3 10V9a3 3 0 0 1 3-3h14l-3-3m0 6 3-3M21 14v1a3 3 0 0 1-3 3H4l3 3m0-6-3 3M10.5 11l2-1.8v5.6',
    FideluneIconId.repeat:
        'M3 11V9a3 3 0 0 1 3-3h14l-3-3m0 6 3-3M21 13v2a3 3 0 0 1-3 3H4l3 3m0-6-3 3',
    FideluneIconId.list: 'M4 6h1m3 0h13M4 12h1m3 0h13M4 18h1m3 0h13',
    FideluneIconId.lyrics:
        'M6 18H5a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3h14a3 3 0 0 1 3 3v9a3 3 0 0 1-3 3h-7l-6 4ZM8 8v3h2l-2 3m6-6v3h2l-2 3',
    FideluneIconId.device:
        'M7 17H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2h-3M5 22l7-8 7 8ZM9 10q3-3 6 0',
    FideluneIconId.refresh: 'M21 10a9 9 0 1 0-2 8M21 4v6h-6',
    FideluneIconId.history: 'M3 10a9 9 0 1 1 1 7M3 4v6h6m3-3v6l4 2',
    FideluneIconId.folder:
        'M2 6q0-2 2-2h5l2 3h9q2 0 2 2v9q0 2-2 2H4q-2 0-2-2ZM2 10h20',
    FideluneIconId.music:
        'M9 17V5l12-3v12M9 8l12-3M9 17a3.5 2.7 0 1 1-7 0 3.5 2.7 0 1 1 7 0m12-3a3.5 2.7 0 1 1-7 0 3.5 2.7 0 1 1 7 0',
    FideluneIconId.album:
        'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0M5.5 12A6.5 6.5 0 0 1 12 5.5',
    FideluneIconId.category:
        'M3 3h7v7H3zm11 0h7v7h-7zM3 14h7v7H3zm11 0h7v7h-7z',
    FideluneIconId.playlist:
        'M3 5h17M3 10h9m-9 5h6m9 3V9l4 2m-4 7a3.5 2.5 0 1 1-7 0 3.5 2.5 0 1 1 7 0',
    FideluneIconId.person:
        'M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0M4 21a8 7 0 1 1 16 0Z',
    FideluneIconId.cloud:
        'M7 19a5 5 0 0 1-1-10 7 7 0 0 1 13 2 4 4 0 0 1 0 8Z',
    FideluneIconId.share: 'M5 9H3v12h18V9h-2M12 15V2l-5 5m5-5 5 5',
    FideluneIconId.trash:
        'M3 6h18m-13 0V3h8v3M5 6l1 15h12l1-15M10 10v7m4-7v7',
    FideluneIconId.edit: 'm4 16 13-13 4 4L8 20l-5 1Z M14 6l4 4',
    FideluneIconId.info:
        'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M12 11v6m0-10v.2',
    FideluneIconId.locate:
        'M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M12 2v4m0 12v4M2 12h4m12 0h4m-4 0a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
    FideluneIconId.moon:
        'M21 15A10 10 0 0 1 9 2a10 10 0 1 0 12 13ZM10 13v4m3-2v3m-6-8v5',
    FideluneIconId.circle: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0',
    FideluneIconId.phone:
        'M7 2h10q2 0 2 2v16q0 2-2 2H7q-2 0-2-2V4q0-2 2-2ZM10 19h4',
    FideluneIconId.filter: 'M3 6h18M6 12h12m-9 6h6',
    FideluneIconId.warning: 'M12 3 1.5 21h21ZM12 9v5m0 3v.2',
  };

  @override
  Widget build(BuildContext context) {
    final FideluneIconId lookup =
        id == FideluneIconId.prev ? FideluneIconId.next : id;
    final String raw = _glyphs[lookup]!;
    final bool isSolid = raw.startsWith('!');
    final String pathData = isSolid ? raw.substring(1) : raw;
    final bool isDiscover = id == FideluneIconId.discover;
    final String viewBox = isDiscover ? '360 437 534 400' : '0 0 24 24';
    final double width = isDiscover ? size * 1.35 : size;

    final String fillAttr = (filled || isSolid) ? '#000000' : 'none';
    final String strokeAttr = isSolid ? 'none' : '#000000';
    final String strokeWidthAttr = isSolid ? '0' : '$strokeWidth';
    final String transformAttr =
        id == FideluneIconId.prev ? ' transform="translate(24 0) scale(-1 1)"' : '';

    final String svgMarkup =
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="$viewBox" '
        'stroke-linecap="round" stroke-linejoin="round" '
        'fill="$fillAttr" stroke="$strokeAttr" stroke-width="$strokeWidthAttr">'
        '<path$transformAttr d="$pathData"/>'
        '</svg>';

    final Color effectiveColor =
        color ?? IconTheme.of(context).color ?? context.sugina.text;

    return SvgPicture.string(
      svgMarkup,
      width: width,
      height: size,
      fit: BoxFit.contain,
      colorFilter: ColorFilter.mode(effectiveColor, BlendMode.srcIn),
      semanticsLabel: semanticLabel,
      excludeFromSemantics: semanticLabel == null,
    );
  }
}

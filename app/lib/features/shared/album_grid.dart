import 'package:flutter/material.dart';

import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import 'artwork_widget.dart';

/// Computes the next valid album grid column density (`2`, `3`, or `5`) for a
/// two-finger pinch scale factor:
/// - `scale < 0.76`: zoom out `2 -> 3 -> 5`
/// - `scale > 1.29`: zoom in `5 -> 3 -> 2`
/// Returns `null` if no threshold was crossed or already at the bound.
int? computeNextPinchColumns(int currentColumns, double scale) {
  final int normalized = normalizeAlbumGridColumns(currentColumns);
  if (scale < 0.76) {
    if (normalized == 2) return 3;
    if (normalized == 3) return 5;
    return null;
  }
  if (scale > 1.29) {
    if (normalized == 5) return 3;
    if (normalized == 3) return 2;
    return null;
  }
  return null;
}

/// Normalizes an arbitrary column count to one of Fidelune's supported
/// densities: `2`, `3`, or `5`.
int normalizeAlbumGridColumns(int columns) {
  if (columns <= 2) return 2;
  if (columns <= 3) return 3;
  return 5;
}

/// Sugina V3.2 album grid supporting 2-column cardstock layout and seamless
/// 3-column / 5-column full-bleed cover walls with two-finger pinch-to-zoom.
class SuginaAlbumGrid extends StatefulWidget {
  const SuginaAlbumGrid({
    required this.albums,
    required this.columns,
    required this.onTapAlbum,
    super.key,
    this.onLongPressAlbum,
    this.onColumnsChanged,
    this.twoColumnHorizontalPadding = 20,
    this.bottomPadding = 0,
    this.physics,
    this.shrinkWrap = false,
    this.controller,
  });

  final List<AlbumSummary> albums;
  final int columns;
  final void Function(AlbumSummary album) onTapAlbum;
  final void Function(AlbumSummary album, Rect anchorRect)? onLongPressAlbum;
  final void Function(int newColumns)? onColumnsChanged;
  final double twoColumnHorizontalPadding;
  final double bottomPadding;
  final ScrollPhysics? physics;
  final bool shrinkWrap;
  final ScrollController? controller;

  @override
  State<SuginaAlbumGrid> createState() => _SuginaAlbumGridState();
}

class _SuginaAlbumGridState extends State<SuginaAlbumGrid> {
  bool _pinchConsumedInGesture = false;

  void _handleScaleStart(ScaleStartDetails details) {
    _pinchConsumedInGesture = false;
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    if (_pinchConsumedInGesture || widget.onColumnsChanged == null) {
      return;
    }
    if (details.pointerCount < 2) {
      return;
    }
    final int? nextCols = computeNextPinchColumns(widget.columns, details.scale);
    if (nextCols != null) {
      _pinchConsumedInGesture = true;
      widget.onColumnsChanged!(nextCols);
    }
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    _pinchConsumedInGesture = false;
  }

  @override
  Widget build(BuildContext context) {
    final int cols = normalizeAlbumGridColumns(widget.columns);
    final bool isWall = cols >= 3;

    final EdgeInsets padding = isWall
        ? EdgeInsets.only(bottom: widget.bottomPadding)
        : EdgeInsets.fromLTRB(
            widget.twoColumnHorizontalPadding,
            4,
            widget.twoColumnHorizontalPadding,
            widget.bottomPadding,
          );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onScaleStart: _handleScaleStart,
      onScaleUpdate: _handleScaleUpdate,
      onScaleEnd: _handleScaleEnd,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;

          final double tileAspectRatio;
          if (isWall) {
            tileAspectRatio = 1.0;
          } else {
            final double avail =
                (width - widget.twoColumnHorizontalPadding * 2 - 14) / 2;
            final double coverSide = avail > 40 ? avail : 160;
            // Title (20px) + spacing (7px) + artist (18px) + buffer (4px) = 49px
            tileAspectRatio = coverSide / (coverSide + 49);
          }

          return GridView.builder(
            controller: widget.controller,
            shrinkWrap: widget.shrinkWrap,
            physics: widget.physics,
            padding: padding,
            itemCount: widget.albums.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              crossAxisSpacing: isWall ? 0 : 14,
              mainAxisSpacing: isWall ? 0 : 20,
              childAspectRatio: tileAspectRatio,
            ),
            itemBuilder: (BuildContext context, int index) {
              final AlbumSummary summary = widget.albums[index];
              return _AlbumGridTile(
                summary: summary,
                isWall: isWall,
                onTap: () => widget.onTapAlbum(summary),
                onLongPress: widget.onLongPressAlbum == null
                    ? null
                    : (Rect rect) => widget.onLongPressAlbum!(summary, rect),
              );
            },
          );
        },
      ),
    );
  }
}

class _AlbumGridTile extends StatelessWidget {
  const _AlbumGridTile({
    required this.summary,
    required this.isWall,
    required this.onTap,
    this.onLongPress,
  });

  final AlbumSummary summary;
  final bool isWall;
  final VoidCallback onTap;
  final void Function(Rect anchorRect)? onLongPress;

  void _triggerLongPress(BuildContext context) {
    final void Function(Rect)? callback = onLongPress;
    if (callback == null) return;
    final RenderObject? renderObject = context.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      final Offset topLeft = renderObject.localToGlobal(Offset.zero);
      callback(topLeft & renderObject.size);
    } else {
      callback(Rect.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final AlbumRow album = summary.album;
    final String title =
        album.titleDisplay.isNotEmpty ? album.titleDisplay : album.titleRaw;
    final String artist = album.artistDisplay;

    return Semantics(
      button: true,
      label: artist.isNotEmpty ? '$title，$artist' : title,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress == null ? null : () => _triggerLongPress(context),
        behavior: HitTestBehavior.opaque,
        child: isWall
            ? FideluneArtwork(
                artworkSha256: album.coverArtworkSha256,
                seedTitle: title,
                borderRadius: BorderRadius.zero,
                showShadow: false,
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  FideluneArtwork(
                    artworkSha256: album.coverArtworkSha256,
                    seedTitle: title,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.cover),
                    ),
                    showShadow: true,
                  ),
                  const SizedBox(height: 7),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.cardTitle.copyWith(
                      color: colors.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    artist.isNotEmpty ? artist : '未知艺术家',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.small.copyWith(
                      color: colors.mut,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

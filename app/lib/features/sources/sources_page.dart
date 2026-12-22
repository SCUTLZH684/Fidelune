import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/fidelune_database.dart';
import '../../domain/file_ops/file_management_service.dart';
import '../../domain/library/correction_and_recovery_service.dart';
import '../../domain/library/library_service.dart';
import '../../domain/playback/playback_controller.dart';
import '../../domain/scanner/incremental_scanner.dart';
import '../../domain/search/search_service.dart';
import '../discover/discover_page.dart';
import '../search/in_place_search_overlay.dart';
import 'local_music_page.dart';

/// Sugina V3.2 Sources root tab page (`SuginaPageScene.sources`).
///
/// Renders:
/// - Bluebird/dusk root header + `--leaf` mist + in-place search icon
/// - Hero `--night` `本地音乐` card (`minHeight: 148`, `origami.png` overlay,
///   double inset gold border, circular `#F4D594` phone icon, live
///   `X 张专辑 · Y 首`, white chevron -> pushes [LocalMusicPage])
/// - Visible, non-interactive frosted cards: `第三方音源` (`暂未开放`) and
///   `其他连接` (`暂未开放`).
class SourcesPage extends StatefulWidget {
  const SourcesPage({
    required this.database,
    required this.searchService,
    required this.libraryService,
    required this.scanner,
    required this.fileManagementService,
    required this.correctionService,
    super.key,
    this.playbackController,
    this.onOpenLocalMusic,
    this.onOpenAlbum,
    this.onOpenCategory,
    this.onOpenPlaylist,
    this.onAlbumLongPress,
    this.onOpenImportGuide,
    this.onKeyboardOpenChanged,
    this.artworkBuilder,
    this.bottomReservedPadding = 112,
  });

  final FideluneDatabase database;
  final SearchService searchService;
  final LibraryService libraryService;
  final IncrementalScanner scanner;
  final FileManagementService fileManagementService;
  final CorrectionAndRecoveryService correctionService;
  final PlaybackController? playbackController;

  /// Optional navigation override; when null, pushes [LocalMusicPage] directly.
  final VoidCallback? onOpenLocalMusic;
  final OpenAlbumCallback? onOpenAlbum;
  final OpenCategoryCallback? onOpenCategory;
  final OpenPlaylistCallback? onOpenPlaylist;
  final AlbumLongPressCallback? onAlbumLongPress;
  final VoidCallback? onOpenImportGuide;
  final ValueChanged<bool>? onKeyboardOpenChanged;
  final SuginaArtworkBuilder? artworkBuilder;
  final double bottomReservedPadding;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  static const Set<String> _kCountTables = <String>{
    'albums',
    'tracks',
    'album_links',
  };

  late final InPlaceSearchController _searchController;
  StreamSubscription<Set<String>>? _dbSubscription;

  int _localAlbumCount = 0;
  int _localTrackCount = 0;

  @override
  void initState() {
    super.initState();
    _searchController = InPlaceSearchController(
      searchService: widget.searchService,
      isSettingsSearch: false,
      defaultScope: MusicSearchScope.all,
    )..addListener(_onSearchStateChanged);

    _dbSubscription = widget.database.committedTableChanges.listen(
      (Set<String> tables) {
        if (tables.any(_kCountTables.contains)) {
          unawaited(_refreshCounts());
        }
      },
    );
    unawaited(_refreshCounts());
  }

  @override
  void dispose() {
    unawaited(_dbSubscription?.cancel());
    _searchController.removeListener(_onSearchStateChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchStateChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _refreshCounts() async {
    final Map<String, Object?>? albumRow = await widget.database
        .selectSingleOrNullMap('''
SELECT COUNT(*) AS cnt
FROM albums a
WHERE a.source_type = 'local'
  AND a.status = 'active'
  AND EXISTS (
    SELECT 1 FROM album_tracks m
    JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
    WHERE m.album_id = a.album_id
  );''');

    final Map<String, Object?>? trackRow = await widget.database
        .selectSingleOrNullMap('''
SELECT COUNT(*) AS cnt
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.status = 'active'
  AND a.source_type = 'local'
  AND a.status = 'active';''');

    if (!mounted) return;
    setState(() {
      _localAlbumCount = (albumRow?['cnt'] as int?) ?? 0;
      _localTrackCount = (trackRow?['cnt'] as int?) ?? 0;
    });
  }

  void _handleOpenLocalMusic() {
    if (widget.onOpenLocalMusic != null) {
      widget.onOpenLocalMusic!();
      return;
    }
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => LocalMusicPage(
            database: widget.database,
            libraryService: widget.libraryService,
            scanner: widget.scanner,
            fileManagementService: widget.fileManagementService,
            correctionService: widget.correctionService,
            playbackController: widget.playbackController,
            onOpenAlbum: widget.onOpenAlbum,
            onAlbumLongPress: widget.onAlbumLongPress,
            onOpenImportGuide: widget.onOpenImportGuide,
            artworkBuilder: widget.artworkBuilder,
            bottomReservedPadding: widget.bottomReservedPadding,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_searchController.isActive) {
      return InPlaceSearchView(
        controller: _searchController,
        searchService: widget.searchService,
        playbackController: widget.playbackController,
        onOpenAlbum: widget.onOpenAlbum,
        onOpenCategory: widget.onOpenCategory,
        onOpenPlaylist: widget.onOpenPlaylist,
        onKeyboardOpenChanged: widget.onKeyboardOpenChanged,
        artworkBuilder: widget.artworkBuilder,
        bottomReservedPadding: widget.bottomReservedPadding,
      );
    }

    final SuginaColors colors = context.sugina;
    final Size viewport = MediaQuery.sizeOf(context);
    final double topInset = MediaQuery.paddingOf(context).top;

    return SuginaPageCanvas(
      scene: SuginaPageScene.sources,
      showRootHeaderArt: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(height: topInset + 10),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Text(
                  '音源',
                  style: SuginaTypography.rootTitleForHeight(viewport.height)
                      .copyWith(color: colors.text),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: () => _searchController.open(
                    initialScope: MusicSearchScope.all,
                  ),
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Center(
                      child: FideluneIcon(
                        FideluneIconId.search,
                        size: 21,
                        color: colors.ink,
                        semanticLabel: '搜索音乐',
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SuginaRuleDivider(isRootHeader: true, horizontalInset: 16),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                20,
                18,
                20,
                widget.bottomReservedPadding,
              ),
              children: <Widget>[
                // 1. Hero --night Local Music card
                _LocalMusicHeroCard(
                  albumCount: _localAlbumCount,
                  trackCount: _localTrackCount,
                  onTap: _handleOpenLocalMusic,
                ),
                const SizedBox(height: 16),
                // 2. Disabled frosted Third-party Source card
                const _DisabledSourceCard(
                  icon: FideluneIconId.cloud,
                  title: '第三方音源',
                  statusLabel: '暂未开放',
                ),
                const SizedBox(height: 14),
                // 3. Disabled frosted Other Connections card
                const _DisabledSourceCard(
                  icon: FideluneIconId.signal,
                  title: '其他连接',
                  statusLabel: '暂未开放',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LocalMusicHeroCard extends StatelessWidget {
  const _LocalMusicHeroCard({
    required this.albumCount,
    required this.trackCount,
    required this.onTap,
  });

  final int albumCount;
  final int trackCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: '本地音乐，$albumCount 张专辑，$trackCount 首',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 148),
          child: SuginaNightSurface(
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.group),
            ),
            showOrigamiOverlay: true,
            doubleGoldBorder: true,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.shadow,
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 56,
                  height: 56,
                  decoration: const BoxDecoration(
                    color: Color(0x8717304A),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: const FideluneIcon(
                    FideluneIconId.phone,
                    size: 26,
                    color: Color(0xFFF4D594),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '本地音乐',
                        style: SuginaTypography.sectionTitle.copyWith(
                          fontSize: 22,
                          color: const Color(0xFFFFF8E7),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '$albumCount 张专辑 · $trackCount 首',
                        style: SuginaTypography.small.copyWith(
                          fontSize: 13,
                          color: const Color(0xFFE2E9EB),
                          shadows: const <Shadow>[
                            Shadow(
                              color: Color(0xCC12263A),
                              blurRadius: 3,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Color(0x66000000),
                        blurRadius: 4,
                      ),
                    ],
                  ),
                  child: FideluneIcon(
                    FideluneIconId.right,
                    size: 20,
                    color: Colors.white,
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

class _DisabledSourceCard extends StatelessWidget {
  const _DisabledSourceCard({
    required this.icon,
    required this.title,
    required this.statusLabel,
  });

  final FideluneIconId icon;
  final String title;
  final String statusLabel;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return IgnorePointer(
      child: Semantics(
        enabled: false,
        label: '$title，$statusLabel',
        child: Opacity(
          opacity: 0.72,
          child: Container(
            constraints: const BoxConstraints(minHeight: 88),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            decoration: BoxDecoration(
              gradient: colors.cardstockGradient,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.group),
              ),
              border: Border.all(color: colors.line, width: 1),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: colors.shadow.withValues(alpha: 0.55),
                  blurRadius: 12,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: colors.mistGradient(),
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                    border: Border.all(color: colors.thread, width: 0.8),
                  ),
                  alignment: Alignment.center,
                  child: FideluneIcon(
                    icon,
                    size: 24,
                    color: colors.mut,
                  ),
                ),
                const SizedBox(width: 15),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: SuginaTypography.subhead.copyWith(
                          fontSize: 18,
                          color: colors.text.withValues(alpha: 0.72),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        statusLabel,
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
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
    );
  }
}

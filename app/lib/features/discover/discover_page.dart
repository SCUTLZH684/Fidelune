import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../domain/categories/category_service.dart';
import '../../domain/discover/discover_service.dart';
import '../../domain/library/library_service.dart';
import '../../domain/playback/playback_controller.dart';
import '../../domain/search/search_service.dart';
import '../search/in_place_search_overlay.dart';

/// Callback triggered when long-pressing an album card to open the album menu.
typedef AlbumLongPressCallback = void Function(
  AlbumSummary album,
  AlbumEntryMode entryMode,
);

/// Displays the Sugina V3.2 modal explaining how to import local music files
/// via iOS「文件」App -> 我的 iPhone -> Fidelune -> Music.
Future<void> showSuginaImportGuideModal(BuildContext context) {
  final SuginaColors colors = context.sugina;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
      return Container(
        margin: EdgeInsets.fromLTRB(12, 0, 12, math.max(12.0, bottomInset)),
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
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      '导入说明',
                      style: SuginaTypography.subhead.copyWith(
                        fontSize: 19,
                        color: colors.ink,
                      ),
                    ),
                    const Spacer(),
                    GestureDetector(
                      onTap: () => Navigator.of(sheetContext).pop(),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.close,
                            size: 20,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SuginaRuleDivider(),
                const SizedBox(height: 14),
                Text(
                  '通过 iOS「文件」App 导入本地音乐',
                  style: SuginaTypography.small.copyWith(
                    fontSize: 14,
                    color: colors.tone,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SuginaCardGroup(
                  padding: EdgeInsets.symmetric(horizontal: 14),
                  margin: EdgeInsets.only(top: 8, bottom: 12),
                  children: <Widget>[
                    _ImportGuideStepRow(
                      icon: FideluneIconId.music,
                      title: '1　找到音乐文件',
                      detail: '在 iOS「文件」中选择要导入的音频或专辑文件夹，轻点拷贝或移动。',
                    ),
                    _ImportGuideStepRow(
                      icon: FideluneIconId.folder,
                      title: '2　放入 Music 目录',
                      detail: '依次打开：我的 iPhone → Fidelune → Music，在空白处长按并粘贴。',
                    ),
                    _ImportGuideStepRow(
                      icon: FideluneIconId.refresh,
                      title: '3　返回 Fidelune',
                      detail: '返回应用或进入「音源 → 本地音乐」时自动增量扫描，也可轻点右上角手动刷新。',
                    ),
                  ],
                ),
                Text(
                  'Fidelune 始终保持您的音频原件只读，原件可通过同一路径随时整理、复制或备份。',
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 16),
                GestureDetector(
                  onTap: () => Navigator.of(sheetContext).pop(),
                  behavior: HitTestBehavior.opaque,
                  child: const SuginaNightSurface(
                    borderRadius: BorderRadius.all(
                      Radius.circular(SuginaRadii.primaryBtn),
                    ),
                    doubleGoldBorder: true,
                    padding: EdgeInsets.symmetric(vertical: 13),
                    child: Center(
                      child: Text(
                        '我知道了',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          height: 1.36,
                          color: Color(0xFFFFF8E9),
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
    },
  );
}

class _ImportGuideStepRow extends StatelessWidget {
  const _ImportGuideStepRow({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final FideluneIconId icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: colors.tint,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: FideluneIcon(icon, size: 17, color: colors.tone),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: SuginaTypography.cardTitle.copyWith(
                    color: colors.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  detail,
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    height: 1.45,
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

/// Sugina V3.2 Discover root tab page (`SuginaPageScene.discover`).
///
/// Strictly local-DB driven via [DiscoverService]:
/// - Pull-to-refresh calls [DiscoverService.pullToRefresh] ONLY (never scans disk).
/// - "换一批" refreshes ONLY the "重新发现" section via
///   [DiscoverService.reshuffleRediscover].
/// - Renders the 4 sections in canonical order:
///   1. 重新发现 (min 4, max 8; 56% width cards)
///   2. 最近添加 (min 1, max 8; 40% width cards)
///   3. 尚未聆听 (min 1, max 8; hidden when ID set equals 最近添加)
///   4. 探索音乐风格 (min 2, max 8; 100px tall genre art cards)
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    required this.discoverService,
    required this.searchService,
    super.key,
    this.database,
    this.libraryService,
    this.playbackController,
    this.onOpenAlbum,
    this.onOpenCategory,
    this.onOpenPlaylist,
    this.onAlbumLongPress,
    this.onOpenImportGuide,
    this.onKeyboardOpenChanged,
    this.artworkBuilder,
    this.bottomReservedPadding = 112,
  });

  final DiscoverService discoverService;
  final SearchService searchService;
  final FideluneDatabase? database;
  final LibraryService? libraryService;
  final PlaybackController? playbackController;
  final OpenAlbumCallback? onOpenAlbum;
  final OpenCategoryCallback? onOpenCategory;
  final OpenPlaylistCallback? onOpenPlaylist;
  final AlbumLongPressCallback? onAlbumLongPress;
  final VoidCallback? onOpenImportGuide;
  final ValueChanged<bool>? onKeyboardOpenChanged;
  final SuginaArtworkBuilder? artworkBuilder;
  final double bottomReservedPadding;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage>
    with SingleTickerProviderStateMixin {
  static const Set<String> _kWatchedTables = <String>{
    'albums',
    'tracks',
    'album_links',
    'album_favorites',
    'playlist_items',
    'categories',
    'track_categories',
  };

  late final InPlaceSearchController _searchController;
  late final AnimationController _reshuffleSpinController;
  final ScrollController _rediscoverRailController = ScrollController();

  StreamSubscription<Set<String>>? _dbSubscription;
  DiscoverSnapshot? _snapshot;
  bool _isLoading = true;
  bool _isReshuffling = false;

  @override
  void initState() {
    super.initState();
    _searchController = InPlaceSearchController(
      searchService: widget.searchService,
      isSettingsSearch: false,
      defaultScope: MusicSearchScope.all,
    )..addListener(_onSearchStateChanged);

    _reshuffleSpinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );

    _subscribeDatabase();
    unawaited(_loadInitial());
  }

  @override
  void didUpdateWidget(DiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.database != widget.database) {
      unawaited(_dbSubscription?.cancel());
      _subscribeDatabase();
    }
    if (oldWidget.discoverService != widget.discoverService) {
      unawaited(_loadInitial());
    }
  }

  void _subscribeDatabase() {
    final FideluneDatabase? db = widget.database;
    if (db == null) return;
    _dbSubscription = db.committedTableChanges.listen((Set<String> tables) {
      if (tables.any(_kWatchedTables.contains)) {
        unawaited(_refreshPreserveRediscover());
      }
    });
  }

  void _onSearchStateChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadInitial() async {
    final DiscoverSnapshot snap = await widget.discoverService.loadSnapshot();
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _isLoading = false;
    });
  }

  Future<void> _refreshPreserveRediscover() async {
    final DiscoverSnapshot snap = await widget.discoverService.loadSnapshot();
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _isLoading = false;
    });
  }

  Future<void> _handlePullToRefresh() async {
    // Strictly local DB only — NEVER triggers IncrementalScanner!
    final DiscoverSnapshot snap = await widget.discoverService.pullToRefresh();
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _isLoading = false;
    });
  }

  Future<void> _handleReshuffleRediscover() async {
    if (_isReshuffling) return;
    setState(() => _isReshuffling = true);
    if (!SuginaMotion.isReduced(context)) {
      unawaited(_reshuffleSpinController.forward(from: 0));
    }
    try {
      final DiscoverSnapshot snap =
          await widget.discoverService.reshuffleRediscover();
      if (!mounted) return;
      setState(() => _snapshot = snap);
      if (_rediscoverRailController.hasClients) {
        if (SuginaMotion.isReduced(context)) {
          _rediscoverRailController.jumpTo(0);
        } else {
          unawaited(
            _rediscoverRailController.animateTo(
              0,
              duration: SuginaMotion.standard,
              curve: SuginaMotion.curve,
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _isReshuffling = false);
      }
    }
  }

  void _openImportGuide() {
    if (widget.onOpenImportGuide != null) {
      widget.onOpenImportGuide!();
    } else {
      unawaited(showSuginaImportGuideModal(context));
    }
  }

  Future<void> _handleAlbumLongPress(AlbumSummary album) async {
    if (widget.onAlbumLongPress != null) {
      widget.onAlbumLongPress!(album, AlbumEntryMode.discover);
      return;
    }
    await _showDefaultAlbumContextMenu(album);
  }

  Future<void> _showDefaultAlbumContextMenu(AlbumSummary album) async {
    final SuginaColors colors = context.sugina;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
        return Container(
          margin: EdgeInsets.fromLTRB(12, 0, 12, math.max(12.0, bottomInset)),
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.menu),
            ),
            border: Border.all(color: colors.thread, width: 1),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.shadow,
                blurRadius: 18,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          album.album.titleDisplay,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.subhead.copyWith(
                            fontSize: 17,
                            color: colors.text,
                          ),
                        ),
                        if (album.album.artistDisplay.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            album.album.artistDisplay,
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
                  const SuginaRuleDivider(horizontalInset: 14),
                  _ContextMenuTile(
                    icon: FideluneIconId.album,
                    label: '查看完整专辑',
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      widget.onOpenAlbum?.call(
                        album.albumId,
                        AlbumEntryMode.discover,
                      );
                    },
                  ),
                  if (widget.libraryService != null)
                    _ContextMenuTile(
                      icon: FideluneIconId.star,
                      iconColor: album.isAlbumFavorited ? colors.star : null,
                      filledIcon: album.isAlbumFavorited,
                      label: album.isAlbumFavorited ? '取消整张收藏' : '收藏整张专辑',
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        await widget.libraryService!
                            .toggleAlbumFavorite(album.albumId);
                        await _refreshPreserveRediscover();
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    unawaited(_dbSubscription?.cancel());
    _searchController.removeListener(_onSearchStateChanged);
    _searchController.dispose();
    _reshuffleSpinController.dispose();
    _rediscoverRailController.dispose();
    super.dispose();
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
    final DiscoverSnapshot? snap = _snapshot;

    return SuginaPageCanvas(
      scene: SuginaPageScene.discover,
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
                  '发现',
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
            child: RefreshIndicator(
              color: colors.tone,
              backgroundColor: colors.glass,
              onRefresh: _handlePullToRefresh,
              child: _buildScrollBody(context, colors, viewport.width, snap),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScrollBody(
    BuildContext context,
    SuginaColors colors,
    double viewportWidth,
    DiscoverSnapshot? snap,
  ) {
    if (_isLoading && snap == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: <Widget>[
          const SizedBox(height: 120),
          Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.tone,
              ),
            ),
          ),
        ],
      );
    }

    if (snap == null || snap.isLibraryEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          20,
          48,
          20,
          widget.bottomReservedPadding,
        ),
        children: <Widget>[
          SuginaEmptyState(
            icon: FideluneIconId.folder,
            title: '还没有音乐',
            message: '通过 iOS「文件」将音乐放入 Fidelune 的 Music 文件夹。',
            actionLabel: '导入说明',
            onAction: _openImportGuide,
          ),
        ],
      );
    }

    final List<Widget> sectionWidgets = <Widget>[];
    final double largeCardWidth = (viewportWidth * 0.56).clamp(180.0, 280.0);
    final double standardCardWidth = (viewportWidth * 0.40).clamp(136.0, 210.0);

    // 1. 重新发现 (min 4, max 8; large 56% width cards + 换一批 button)
    if (snap.showRediscover) {
      sectionWidgets.add(
        _DiscoverAlbumRailSection(
          title: '重新发现',
          albums: snap.rediscover,
          cardWidth: largeCardWidth,
          titleFontSize: 17,
          railController: _rediscoverRailController,
          trailing: GestureDetector(
            onTap: _handleReshuffleRediscover,
            behavior: HitTestBehavior.opaque,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  RotationTransition(
                    turns: _reshuffleSpinController,
                    child: FideluneIcon(
                      FideluneIconId.refresh,
                      size: 18,
                      color: colors.tone,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '换一批',
                    style: SuginaTypography.small.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: colors.tone,
                    ),
                  ),
                ],
              ),
            ),
          ),
          artworkBuilder: widget.artworkBuilder,
          onTapAlbum: (AlbumSummary a) =>
              widget.onOpenAlbum?.call(a.albumId, AlbumEntryMode.discover),
          onLongPressAlbum: _handleAlbumLongPress,
        ),
      );
    }

    // 2. 最近添加 (min 1, max 8; 40% width cards)
    if (snap.showRecentlyAdded) {
      sectionWidgets.add(
        _DiscoverAlbumRailSection(
          title: '最近添加',
          albums: snap.recentlyAdded,
          cardWidth: standardCardWidth,
          titleFontSize: 15,
          artworkBuilder: widget.artworkBuilder,
          onTapAlbum: (AlbumSummary a) =>
              widget.onOpenAlbum?.call(a.albumId, AlbumEntryMode.discover),
          onLongPressAlbum: _handleAlbumLongPress,
        ),
      );
    }

    // 3. 尚未聆听 (min 1, max 8; hidden when ID set equals 最近添加)
    if (snap.showUnplayed) {
      sectionWidgets.add(
        _DiscoverAlbumRailSection(
          title: '尚未聆听',
          albums: snap.unplayed,
          cardWidth: standardCardWidth,
          titleFontSize: 15,
          artworkBuilder: widget.artworkBuilder,
          onTapAlbum: (AlbumSummary a) =>
              widget.onOpenAlbum?.call(a.albumId, AlbumEntryMode.discover),
          onLongPressAlbum: _handleAlbumLongPress,
        ),
      );
    }

    // 4. 探索音乐风格 (min 2, max 8; 100px tall genre art cards)
    if (snap.showGenres) {
      sectionWidgets.add(
        _DiscoverGenreRailSection(
          title: '探索音乐风格',
          genres: snap.genres,
          artworkBuilder: widget.artworkBuilder,
          onTapGenre: (DiscoverGenreItem item) => widget.onOpenCategory?.call(
            CategoryDimensions.genre,
            item.categoryId,
            item.nameDisplay,
          ),
        ),
      );
    }

    if (sectionWidgets.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          20,
          48,
          20,
          widget.bottomReservedPadding,
        ),
        children: const <Widget>[
          SuginaEmptyState(
            icon: FideluneIconId.discover,
            title: '正在整理你的曲库',
            message: '下拉刷新以查看最新本地专辑。',
          ),
        ],
      );
    }

    final List<Widget> interleaved = <Widget>[];
    for (int i = 0; i < sectionWidgets.length; i++) {
      if (i > 0) {
        interleaved.add(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: SuginaRuleDivider(horizontalInset: 20),
          ),
        );
      }
      interleaved.add(sectionWidgets[i]);
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(top: 14, bottom: widget.bottomReservedPadding),
      children: interleaved,
    );
  }
}

class _DiscoverAlbumRailSection extends StatelessWidget {
  const _DiscoverAlbumRailSection({
    required this.title,
    required this.albums,
    required this.cardWidth,
    required this.titleFontSize,
    required this.onTapAlbum,
    required this.onLongPressAlbum,
    this.trailing,
    this.railController,
    this.artworkBuilder,
  });

  final String title;
  final List<AlbumSummary> albums;
  final double cardWidth;
  final double titleFontSize;
  final ValueChanged<AlbumSummary> onTapAlbum;
  final ValueChanged<AlbumSummary> onLongPressAlbum;
  final Widget? trailing;
  final ScrollController? railController;
  final SuginaArtworkBuilder? artworkBuilder;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double cardHeight = cardWidth + 54;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 14, 12),
          child: Row(
            children: <Widget>[
              Text(
                title,
                style: SuginaTypography.sectionTitle.copyWith(
                  color: colors.text,
                ),
              ),
              const SizedBox(width: 10),
              const SuginaSprigFlourish(),
              const Spacer(),
              ?trailing,
            ],
          ),
        ),
        SizedBox(
          height: cardHeight,
          child: ListView.separated(
            controller: railController,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: albums.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (BuildContext context, int index) {
              final AlbumSummary item = albums[index];
              return _DiscoverAlbumCard(
                album: item,
                width: cardWidth,
                titleFontSize: titleFontSize,
                artworkBuilder: artworkBuilder,
                onTap: () => onTapAlbum(item),
                onLongPress: () => onLongPressAlbum(item),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _DiscoverAlbumCard extends StatelessWidget {
  const _DiscoverAlbumCard({
    required this.album,
    required this.width,
    required this.titleFontSize,
    required this.onTap,
    required this.onLongPress,
    this.artworkBuilder,
  });

  final AlbumSummary album;
  final double width;
  final double titleFontSize;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final SuginaArtworkBuilder? artworkBuilder;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    const BorderRadius radius = BorderRadius.all(
      Radius.circular(SuginaRadii.cover),
    );

    final Widget cover = artworkBuilder != null
        ? artworkBuilder!(
            context,
            album.album.coverArtworkSha256,
            width: width,
            height: width,
            borderRadius: radius,
            fallbackTitle: album.album.titleDisplay,
          )
        : buildDefaultSuginaArtwork(
            context,
            artworkSha256: album.album.coverArtworkSha256,
            width: width,
            height: width,
            borderRadius: radius,
            fallbackTitle: album.album.titleDisplay,
          );

    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: context.isDark
                        ? colors.shadow
                        : const Color(0x20152433),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Stack(
                children: <Widget>[
                  cover,
                  if (album.hasHiResBadge || album.hasCdBadge)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (album.hasCdBadge)
                            const SuginaAudioBadge(
                              quality: SuginaAudioQuality.cd,
                            ),
                          if (album.hasCdBadge && album.hasHiResBadge)
                            const SizedBox(width: 4),
                          if (album.hasHiResBadge)
                            const SuginaAudioBadge(
                              quality: SuginaAudioQuality.hiRes,
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              album.album.titleDisplay,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SuginaTypography.cardTitle.copyWith(
                fontSize: titleFontSize,
                color: colors.text,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              album.album.artistDisplay.isNotEmpty
                  ? album.album.artistDisplay
                  : '未知艺术家',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SuginaTypography.small.copyWith(color: colors.mut),
            ),
          ],
        ),
      ),
    );
  }
}

class _DiscoverGenreRailSection extends StatelessWidget {
  const _DiscoverGenreRailSection({
    required this.title,
    required this.genres,
    required this.onTapGenre,
    this.artworkBuilder,
  });

  final String title;
  final List<DiscoverGenreItem> genres;
  final ValueChanged<DiscoverGenreItem> onTapGenre;
  final SuginaArtworkBuilder? artworkBuilder;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Row(
            children: <Widget>[
              Text(
                title,
                style: SuginaTypography.sectionTitle.copyWith(
                  color: colors.text,
                ),
              ),
              const SizedBox(width: 10),
              const SuginaSprigFlourish(),
            ],
          ),
        ),
        SizedBox(
          height: 100,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: genres.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (BuildContext context, int index) {
              final DiscoverGenreItem item = genres[index];
              return _DiscoverGenreCard(
                item: item,
                artworkBuilder: artworkBuilder,
                onTap: () => onTapGenre(item),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _DiscoverGenreCard extends StatelessWidget {
  const _DiscoverGenreCard({
    required this.item,
    required this.onTap,
    this.artworkBuilder,
  });

  final DiscoverGenreItem item;
  final VoidCallback onTap;
  final SuginaArtworkBuilder? artworkBuilder;

  @override
  Widget build(BuildContext context) {
    const BorderRadius radius = BorderRadius.all(
      Radius.circular(SuginaRadii.cover),
    );

    final Widget art = artworkBuilder != null
        ? artworkBuilder!(
            context,
            item.sampleCoverArtworkSha256,
            width: 152,
            height: 100,
            borderRadius: radius,
            fallbackTitle: item.nameDisplay,
          )
        : buildDefaultSuginaArtwork(
            context,
            artworkSha256: item.sampleCoverArtworkSha256,
            width: 152,
            height: 100,
            borderRadius: radius,
            fallbackTitle: item.nameDisplay,
            fallbackIcon: FideluneIconId.music,
          );

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 152,
        height: 100,
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              art,
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: <Color>[
                      Color(0xCF0C1F33),
                      Colors.transparent,
                    ],
                    stops: <double>[0.0, 0.85],
                  ),
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 10,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      item.nameDisplay,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.subhead.copyWith(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.92,
                        color: const Color(0xFFFFF9E9),
                        shadows: const <Shadow>[
                          Shadow(
                            color: Color(0xCC040E24),
                            blurRadius: 5,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${item.activeAlbumCount} 张专辑 · ${item.activeTrackCount} 首',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.small.copyWith(
                        fontSize: 11,
                        color: const Color(0xFFE2E9EB),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContextMenuTile extends StatelessWidget {
  const _ContextMenuTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.iconColor,
    this.filledIcon = false,
  });

  final FideluneIconId icon;
  final String label;
  final VoidCallback onTap;
  final Color? iconColor;
  final bool filledIcon;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: <Widget>[
              FideluneIcon(
                icon,
                size: 20,
                color: iconColor ?? colors.tone,
                filled: filledIcon,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: SuginaTypography.body.copyWith(
                    fontSize: 15,
                    color: colors.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

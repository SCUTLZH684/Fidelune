import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/fidelune_queries.dart';
import '../../domain/library/library_service.dart';
import '../../domain/playback/playback_models.dart';
import '../../domain/search/search_service.dart';
import '../album/album_detail_page.dart';
import '../categories/categories_page.dart';
import '../correction/correction_recovery_page.dart';
import '../correction/duplicate_albums_page.dart';
import '../search/in_place_search_overlay.dart';
import '../shared/album_grid.dart';
import '../shared/context_menus.dart';

/// Sugina V3.2 Library root tab page (`SuginaPageScene.library`).
///
/// Features:
/// - Light sakura / dark night-sakura masked root header (`资料库`)
/// - In-place Search button (default scope `MusicSearchScope.personal`)
/// - `…` anchored More menu with conditional **06A (C)** `继续上次播放范围`,
///   `纠错与恢复`, and `重复专辑候选`
/// - Vertical hairline navigation rows (`分类`, `歌单`)
/// - `专辑` section header with [SuginaSprigFlourish] + pinch-zoom 2/3/5
///   [SuginaAlbumGrid] persisting `library_columns`
/// - Empty state (`还没有收藏` + `浏览音源` button switching to Sources tab)
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({
    super.key,
    this.onOpenPlaylists,
    this.onOpenPlaylist,
    this.onOpenAlbum,
    this.onOpenCategory,
    this.onOpenFolder,
    this.onKeyboardOpenChanged,
    this.bottomReservedPadding,
  });

  final VoidCallback? onOpenPlaylists;
  final OpenPlaylistCallback? onOpenPlaylist;
  final OpenAlbumCallback? onOpenAlbum;
  final OpenCategoryCallback? onOpenCategory;
  final FutureOr<void> Function(String folderRelPath)? onOpenFolder;
  final ValueChanged<bool>? onKeyboardOpenChanged;
  final double? bottomReservedPadding;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  late final InPlaceSearchController _searchController;
  int? _optimisticColumns;

  @override
  void initState() {
    super.initState();
    final AppServices services = ref.read(appServicesProvider);
    _searchController = InPlaceSearchController(
      searchService: services.searchService,
      isSettingsSearch: false,
      defaultScope: MusicSearchScope.personal,
    )..addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _openAlbum(
    String albumId,
    AlbumEntryMode entryMode, {
    String? categoryId,
  }) {
    if (widget.onOpenAlbum != null) {
      widget.onOpenAlbum!(albumId, entryMode, categoryId: categoryId);
      return;
    }
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AlbumDetailPage(
            albumId: albumId,
            entryMode: entryMode,
            categoryId: categoryId,
            onOpenFolder: widget.onOpenFolder,
          ),
        ),
      ),
    );
  }

  void _openCategory(String dimension, String categoryId, String displayName) {
    if (widget.onOpenCategory != null) {
      widget.onOpenCategory!(dimension, categoryId, displayName);
      return;
    }
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => CategoriesPage(
            initialDimension: dimension,
            initialCategoryId: categoryId,
            initialCategoryName: displayName,
            onOpenFolder: widget.onOpenFolder,
          ),
        ),
      ),
    );
  }

  void _openCategoriesRoot() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => CategoriesPage(
            onOpenFolder: widget.onOpenFolder,
          ),
        ),
      ),
    );
  }

  void _openCorrectionRecovery() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const CorrectionRecoveryPage(),
        ),
      ),
    );
  }

  void _openDuplicateAlbums() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const DuplicateAlbumsPage(),
        ),
      ),
    );
  }

  Future<void> _handleColumnsChanged(int newColumns) async {
    final int normalized = normalizeAlbumGridColumns(newColumns);
    setState(() {
      _optimisticColumns = normalized;
    });
    try {
      await ref.read(appServicesProvider).database.setLibraryColumns(normalized);
    } catch (e) {
      if (mounted) {
        showToast(ref, '保存网格密度失败：$e');
      }
    }
  }

  Rect _rectFromContext(BuildContext anchorContext) {
    final RenderObject? ro = anchorContext.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      return ro.localToGlobal(Offset.zero) & ro.size;
    }
    return Rect.zero;
  }

  Future<void> _openMoreMenu(
    BuildContext anchorContext,
    PlaybackUiState playbackState,
  ) async {
    final AppServices services = ref.read(appServicesProvider);
    final List<SuginaMenuItem> items = <SuginaMenuItem>[
      if (playbackState.hasBanSkipAnchor)
        SuginaMenuItem(
          icon: FideluneIconId.play,
          label: '继续上次播放范围',
          subtitle: playbackState.contextTitle,
          onTap: () async {
            final bool resumed =
                await services.playbackController.continueFromBanAnchor();
            if (!resumed && mounted) {
              showToast(ref, '上次播放范围内暂无可继续播放的曲目');
            }
          },
        ),
      SuginaMenuItem(
        icon: FideluneIconId.history,
        label: '纠错与恢复',
        onTap: _openCorrectionRecovery,
      ),
      SuginaMenuItem(
        icon: FideluneIconId.album,
        label: '重复专辑候选',
        onTap: _openDuplicateAlbums,
      ),
    ];

    await showSuginaAnchorMenu(
      context,
      anchorRect: _rectFromContext(anchorContext),
      items: items,
    );
  }

  double _resolveBottomPadding(
    BuildContext context,
    PlaybackUiState playbackState,
  ) {
    if (widget.bottomReservedPadding != null) {
      return widget.bottomReservedPadding!;
    }
    final double bottomSafe =
        math.max(12.0, MediaQuery.paddingOf(context).bottom);
    return (playbackState.showMiniPlayer ? 124.0 : 68.0) + bottomSafe;
  }

  @override
  Widget build(BuildContext context) {
    final AppServices services = ref.watch(appServicesProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            services.playbackController.currentState;
    final double bottomPadding = _resolveBottomPadding(context, playbackState);

    if (_searchController.isActive) {
      return InPlaceSearchView(
        controller: _searchController,
        searchService: services.searchService,
        playbackController: services.playbackController,
        onOpenAlbum: _openAlbum,
        onOpenCategory: _openCategory,
        onOpenPlaylist: widget.onOpenPlaylist,
        onKeyboardOpenChanged: widget.onKeyboardOpenChanged,
        bottomReservedPadding: bottomPadding,
      );
    }

    final SuginaColors colors = context.sugina;
    final Size viewport = MediaQuery.sizeOf(context);
    final double topInset = MediaQuery.paddingOf(context).top;
    final AppSettingsSnapshot? settings =
        ref.watch(appSettingsProvider).asData?.value;
    final int persistedColumns = settings?.libraryColumns ?? 2;
    final int effectiveColumns = normalizeAlbumGridColumns(
      _optimisticColumns ?? persistedColumns,
    );
    if (_optimisticColumns != null && _optimisticColumns == persistedColumns) {
      _optimisticColumns = null;
    }

    final AsyncValue<List<AlbumSummary>> albumsAsync =
        ref.watch(libraryHomeAlbumsProvider);
    final List<AlbumSummary> albums =
        albumsAsync.asData?.value ?? const <AlbumSummary>[];
    final bool isInitialLoading =
        albumsAsync.isLoading && albumsAsync.asData == null;

    return SuginaPageCanvas(
      scene: SuginaPageScene.library,
      showRootHeaderArt: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(height: topInset + 10),
          // Root Header: 资料库 + Search + More
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 10, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Text(
                  '资料库',
                  style: SuginaTypography.rootTitleForHeight(viewport.height)
                      .copyWith(color: colors.text),
                ),
                const Spacer(),
                Semantics(
                  button: true,
                  label: '搜索个人资料库',
                  child: GestureDetector(
                    onTap: () => _searchController.open(
                      initialScope: MusicSearchScope.personal,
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
                        ),
                      ),
                    ),
                  ),
                ),
                Builder(
                  builder: (BuildContext btnContext) {
                    return Semantics(
                      button: true,
                      label: '资料库更多选项',
                      child: GestureDetector(
                        onTap: () => unawaited(
                          _openMoreMenu(btnContext, playbackState),
                        ),
                        behavior: HitTestBehavior.opaque,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Center(
                            child: FideluneIcon(
                              FideluneIconId.more,
                              size: 21,
                              color: colors.ink,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const SuginaRuleDivider(isRootHeader: true, horizontalInset: 16),
          Expanded(
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.only(bottom: bottomPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // Two vertical hairline navigation rows: 分类 / 歌单
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                    child: Column(
                      children: <Widget>[
                        _LibraryNavRow(
                          icon: FideluneIconId.category,
                          label: '分类',
                          onTap: _openCategoriesRoot,
                        ),
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.line,
                        ),
                        _LibraryNavRow(
                          icon: FideluneIconId.playlist,
                          label: '歌单',
                          onTap: () => widget.onOpenPlaylists?.call(),
                        ),
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.line,
                        ),
                      ],
                    ),
                  ),

                  // 专辑 section header + SuginaSprigFlourish
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        Text(
                          '专辑',
                          style: SuginaTypography.sectionTitle.copyWith(
                            color: colors.text,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const SuginaSprigFlourish(),
                        const Spacer(),
                        if (albums.isNotEmpty)
                          Text(
                            '${albums.length} 张',
                            style: SuginaTypography.small.copyWith(
                              color: colors.mut,
                            ),
                          ),
                      ],
                    ),
                  ),

                  if (isInitialLoading)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 64),
                      child: Center(
                        child: CircularProgressIndicator(
                          color: colors.tone,
                          strokeWidth: 2,
                        ),
                      ),
                    )
                  else if (albums.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                      child: SuginaEmptyState(
                        icon: FideluneIconId.shelf,
                        title: '还没有收藏',
                        message: '在音源中点亮喜欢的专辑或单曲，它们会整理在这里。',
                        actionLabel: '浏览音源',
                        onAction: () =>
                            ref.read(currentTabProvider.notifier).setTab(1),
                      ),
                    )
                  else
                    SuginaAlbumGrid(
                      albums: albums,
                      columns: effectiveColumns,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      onColumnsChanged: (int nextCols) {
                        unawaited(_handleColumnsChanged(nextCols));
                      },
                      onTapAlbum: (AlbumSummary summary) => _openAlbum(
                        summary.albumId,
                        AlbumEntryMode.libraryHome,
                      ),
                      onLongPressAlbum: (AlbumSummary summary, Rect rect) {
                        unawaited(
                          showAlbumContextMenu(
                            context,
                            ref,
                            albumSummary: summary,
                            anchorRect: rect,
                            onOpenFolder: widget.onOpenFolder,
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LibraryNavRow extends StatelessWidget {
  const _LibraryNavRow({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final FideluneIconId icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 54),
          child: Row(
            children: <Widget>[
              FideluneIcon(
                icon,
                size: 20,
                color: colors.tone,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: SuginaTypography.subhead.copyWith(
                    fontSize: 17,
                    fontWeight: FontWeight.w500,
                    color: colors.text,
                  ),
                ),
              ),
              FideluneIcon(
                FideluneIconId.right,
                size: 16,
                color: colors.gold,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/categories/category_service.dart';
import '../../domain/library/library_service.dart';
import '../../domain/playback/playback_controller.dart';
import '../../domain/playback/playback_models.dart';
import '../../domain/search/search_service.dart';
import '../shared/artwork_widget.dart';

/// Shared navigation hook for opening an album detail page.
typedef OpenAlbumCallback = void Function(
  String albumId,
  AlbumEntryMode entryMode, {
  String? categoryId,
});

/// Shared navigation hook for opening a category detail page.
typedef OpenCategoryCallback = void Function(
  String dimension,
  String categoryId,
  String displayName,
);

/// Shared navigation hook for opening a playlist detail page.
typedef OpenPlaylistCallback = void Function(String playlistId);

/// Shared navigation hook for opening one of the 7 Settings subpages.
typedef OpenSettingsSubpageCallback = void Function(
  String routeKey,
  SettingsGroupId group, {
  String? highlightItemId,
});

/// Optional custom artwork renderer plugged in by the app shell / cache layer.
typedef SuginaArtworkBuilder = Widget Function(
  BuildContext context,
  String? artworkSha256, {
  double? width,
  double? height,
  BorderRadius borderRadius,
  String? fallbackTitle,
});

/// Notifies [searchKeyboardOpenProvider] safely whether or not a [ProviderScope]
/// ancestor is present (e.g. isolated widget tests).
void notifySearchKeyboardOpen(BuildContext context, bool isOpen) {
  try {
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    container.read(searchKeyboardOpenProvider.notifier).setOpen(isOpen);
  } on StateError {
    // Gracefully ignored when rendered outside a ProviderScope.
  }
}

/// Default Sugina V3.2 artwork renderer backed by [FideluneArtwork] (resolving
/// cached thumbnails via `ArtworkCacheManager` with Sugina watercolor fallback).
Widget buildDefaultSuginaArtwork(
  BuildContext context, {
  required String? artworkSha256,
  double? width,
  double? height,
  BorderRadius borderRadius = const BorderRadius.all(
    Radius.circular(SuginaRadii.cover),
  ),
  String? fallbackTitle,
  FideluneIconId fallbackIcon = FideluneIconId.album,
}) {
  if (width != null && height != null && width != height) {
    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: borderRadius,
        child: FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: FideluneArtwork(
            artworkSha256: artworkSha256,
            seedTitle: fallbackTitle,
            size: width > height ? width : height,
            borderRadius: BorderRadius.zero,
            showShadow: false,
          ),
        ),
      ),
    );
  }
  return FideluneArtwork(
    artworkSha256: artworkSha256,
    seedTitle: fallbackTitle,
    size: width ?? height,
    borderRadius: borderRadius,
    showShadow: false,
  );
}

/// Controller driving in-place search state for any root tab (Discover, Sources,
/// Library, or Settings).
class InPlaceSearchController extends ChangeNotifier {
  InPlaceSearchController({
    required SearchService searchService,
    this.isSettingsSearch = false,
    MusicSearchScope defaultScope = MusicSearchScope.all,
  })  : _searchService = searchService,
        _defaultScope = defaultScope,
        _scope = defaultScope;

  final SearchService _searchService;
  final bool isSettingsSearch;
  final MusicSearchScope _defaultScope;

  final TextEditingController textController = TextEditingController();
  final FocusNode focusNode = FocusNode();

  bool _isActive = false;
  bool _isLoading = false;
  bool _keyboardOpen = false;
  String _query = '';
  MusicSearchScope _scope;
  int _querySeq = 0;
  Timer? _debounceTimer;

  GroupedSearchResults? _musicResults;
  List<SettingsSearchItem> _settingsResults = const <SettingsSearchItem>[];
  List<RecentSearchRow> _recentSearches = const <RecentSearchRow>[];
  bool _disposed = false;

  bool get isActive => _isActive;
  bool get isLoading => _isLoading;
  bool get keyboardOpen => _keyboardOpen;
  String get query => _query;
  bool get hasQuery => _query.trim().isNotEmpty;
  MusicSearchScope get scope => _scope;
  MusicSearchScope get defaultScope => _defaultScope;
  GroupedSearchResults? get musicResults => _musicResults;
  List<SettingsSearchItem> get settingsResults => _settingsResults;
  List<RecentSearchRow> get recentSearches => _recentSearches;

  String get historyBucket => isSettingsSearch
      ? RecentSearchBuckets.settings
      : RecentSearchBuckets.music;

  /// Expands the in-place search overlay and loads recent searches.
  void open({MusicSearchScope? initialScope, bool clearPreviousQuery = false}) {
    if (_disposed) return;
    if (initialScope != null && !isSettingsSearch) {
      _scope = initialScope;
    }
    if (clearPreviousQuery) {
      _query = '';
      textController.clear();
      _musicResults = null;
      _settingsResults = const <SettingsSearchItem>[];
    }
    _isActive = true;
    notifyListeners();
    unawaited(refreshRecentSearches());
    if (_query.trim().isNotEmpty) {
      unawaited(_executeSearchNow(_query));
    }
  }

  /// Collapses the in-place search overlay and restores normal root header.
  void close({bool clearQuery = false}) {
    if (_disposed) return;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _isActive = false;
    _isLoading = false;
    _keyboardOpen = false;
    if (clearQuery) {
      _query = '';
      textController.clear();
      _musicResults = null;
      _settingsResults = const <SettingsSearchItem>[];
      _scope = _defaultScope;
    }
    if (focusNode.hasFocus) {
      focusNode.unfocus();
    }
    notifyListeners();
  }

  /// Updates keyboard/focus visibility state.
  void setKeyboardOpen(bool value) {
    if (_disposed || _keyboardOpen == value) return;
    _keyboardOpen = value;
    notifyListeners();
  }

  /// Switches the music search scope (`个人` / `非个人` / `全部`) and refreshes.
  void setScope(MusicSearchScope nextScope) {
    if (_disposed || isSettingsSearch || _scope == nextScope) return;
    _scope = nextScope;
    notifyListeners();
    if (_query.trim().isNotEmpty) {
      unawaited(_executeSearchNow(_query));
    }
  }

  /// Updates the live query string from user typing.
  void updateQuery(String rawQuery, {bool immediate = false}) {
    if (_disposed) return;
    if (textController.text != rawQuery) {
      textController.value = TextEditingValue(
        text: rawQuery,
        selection: TextSelection.collapsed(offset: rawQuery.length),
      );
    }
    _query = rawQuery;
    _debounceTimer?.cancel();
    _debounceTimer = null;

    if (rawQuery.trim().isEmpty) {
      _querySeq++;
      _isLoading = false;
      _musicResults = null;
      _settingsResults = const <SettingsSearchItem>[];
      notifyListeners();
      unawaited(refreshRecentSearches());
      return;
    }

    if (isSettingsSearch) {
      _settingsResults = _searchService.searchSettings(rawQuery);
      _isLoading = false;
      notifyListeners();
      return;
    }

    if (immediate) {
      unawaited(_executeSearchNow(rawQuery));
    } else {
      _isLoading = true;
      notifyListeners();
      _debounceTimer = Timer(const Duration(milliseconds: 120), () {
        unawaited(_executeSearchNow(rawQuery));
      });
    }
  }

  /// Clears only the text field while staying inside the search overlay.
  void clearQuery() {
    updateQuery('', immediate: true);
    if (!focusNode.hasFocus) {
      focusNode.requestFocus();
    }
  }

  /// Submits the current query (e.g. keyboard Search button) and records history.
  Future<void> submitQuery([String? explicitQuery]) async {
    if (_disposed) return;
    final String effective = (explicitQuery ?? _query).trim();
    if (effective.isEmpty) return;
    updateQuery(effective, immediate: true);
    await commitHistory(effective);
  }

  /// Persists a non-empty search query into the scoped recent-search bucket.
  Future<void> commitHistory([String? explicitQuery]) async {
    if (_disposed) return;
    final String effective = (explicitQuery ?? _query).trim();
    if (effective.isEmpty) return;
    if (isSettingsSearch) {
      await _searchService.recordSettingsSearch(effective);
    } else {
      await _searchService.recordMusicSearch(effective);
    }
    await refreshRecentSearches();
  }

  /// Reloads the scoped recent searches (`music`: 20, `settings`: 10).
  Future<void> refreshRecentSearches() async {
    if (_disposed) return;
    final List<RecentSearchRow> rows =
        await _searchService.getRecentSearches(historyBucket);
    if (_disposed) return;
    _recentSearches = rows;
    notifyListeners();
  }

  /// Deletes a single recent search entry from the current bucket only.
  Future<void> deleteRecentSearch(String queryNorm) async {
    if (_disposed) return;
    await _searchService.deleteRecentSearch(historyBucket, queryNorm);
    await refreshRecentSearches();
  }

  /// Clears all recent search entries in the current bucket only.
  Future<void> clearRecentSearches() async {
    if (_disposed) return;
    await _searchService.clearRecentSearches(historyBucket);
    await refreshRecentSearches();
  }

  Future<void> _executeSearchNow(String rawQuery) async {
    if (_disposed) return;
    final String trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return;

    if (isSettingsSearch) {
      _settingsResults = _searchService.searchSettings(trimmed);
      _isLoading = false;
      notifyListeners();
      return;
    }

    final int seq = ++_querySeq;
    _isLoading = true;
    notifyListeners();

    final GroupedSearchResults res = await _searchService.searchMusic(
      trimmed,
      scope: _scope,
      querySeq: seq,
      groupLimit: 5,
    );
    if (_disposed || seq != _querySeq) {
      return;
    }
    _musicResults = res;
    _isLoading = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    textController.dispose();
    focusNode.dispose();
    super.dispose();
  }
}

/// Complete Sugina V3.2 in-place search experience that expands directly inside
/// the root header and renders recent searches, scope switching, live grouped
/// results, and `查看全部 >` navigation.
class InPlaceSearchView extends StatefulWidget {
  const InPlaceSearchView({
    required this.controller,
    required this.searchService,
    super.key,
    this.playbackController,
    this.onOpenAlbum,
    this.onOpenCategory,
    this.onOpenPlaylist,
    this.onOpenSettingsSubpage,
    this.onKeyboardOpenChanged,
    this.artworkBuilder,
    this.bottomReservedPadding = 112,
  });

  final InPlaceSearchController controller;
  final SearchService searchService;
  final PlaybackController? playbackController;
  final OpenAlbumCallback? onOpenAlbum;
  final OpenCategoryCallback? onOpenCategory;
  final OpenPlaylistCallback? onOpenPlaylist;
  final OpenSettingsSubpageCallback? onOpenSettingsSubpage;
  final ValueChanged<bool>? onKeyboardOpenChanged;
  final SuginaArtworkBuilder? artworkBuilder;

  /// Bottom scroll clearance when dock/mini-player are visible.
  final double bottomReservedPadding;

  @override
  State<InPlaceSearchView> createState() => _InPlaceSearchViewState();
}

class _InPlaceSearchViewState extends State<InPlaceSearchView> {
  bool _lastReportedKeyboardOpen = false;
  bool _didRequestInitialFocus = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    widget.controller.focusNode.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_didRequestInitialFocus && widget.controller.isActive) {
        _didRequestInitialFocus = true;
        widget.controller.focusNode.requestFocus();
      }
      _syncKeyboardVisibility();
    });
  }

  @override
  void didUpdateWidget(InPlaceSearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      oldWidget.controller.focusNode.removeListener(_onFocusChanged);
      widget.controller.addListener(_onControllerChanged);
      widget.controller.focusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncKeyboardVisibility();
      }
    });
  }

  void _onControllerChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onFocusChanged() {
    if (mounted) {
      _syncKeyboardVisibility();
    }
  }

  void _syncKeyboardVisibility() {
    if (!mounted) return;
    final double insetBottom = MediaQuery.viewInsetsOf(context).bottom;
    final bool isOpen = widget.controller.isActive &&
        (widget.controller.focusNode.hasFocus || insetBottom > 24);
    if (isOpen != _lastReportedKeyboardOpen) {
      _lastReportedKeyboardOpen = isOpen;
      widget.controller.setKeyboardOpen(isOpen);
      notifySearchKeyboardOpen(context, isOpen);
      widget.onKeyboardOpenChanged?.call(isOpen);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.controller.focusNode.removeListener(_onFocusChanged);
    if (_lastReportedKeyboardOpen) {
      _lastReportedKeyboardOpen = false;
      final ValueChanged<bool>? cb = widget.onKeyboardOpenChanged;
      final BuildContext ctx = context;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        cb?.call(false);
        if (ctx.mounted) {
          notifySearchKeyboardOpen(ctx, false);
        }
      });
    }
    super.dispose();
  }

  SuginaPageScene _resolveScene() {
    if (!widget.controller.hasQuery) {
      return widget.controller.recentSearches.isEmpty
          ? SuginaPageScene.searchEmpty
          : SuginaPageScene.searchRecent;
    }
    return SuginaPageScene.utility;
  }

  String _scopeLabel(MusicSearchScope scope) {
    switch (scope) {
      case MusicSearchScope.personal:
        return '个人';
      case MusicSearchScope.nonPersonal:
        return '非个人';
      case MusicSearchScope.all:
        return '全部';
    }
  }

  String _sourceTag(String sourceType) {
    return sourceType == 'local' ? '本地' : sourceType;
  }

  Future<void> _handleTrackTap(
    SearchHitItem hit,
    GroupedSearchResults results,
  ) async {
    unawaited(widget.controller.commitHistory());
    widget.controller.focusNode.unfocus();
    final PlaybackController? playback = widget.playbackController;
    if (playback == null || results.allMatchedTrackIds.isEmpty) {
      return;
    }
    final int idx = results.allMatchedTrackIds.indexOf(hit.entityId);
    final int startIndex = idx >= 0 ? idx : 0;
    await playback.playFromContext(
      sourceKind: ContextSourceKind.searchTracks,
      sourceId: results.query.trim(),
      title: '搜索：${results.query.trim()}',
      subtitle: _scopeLabel(results.scope),
      trackIds: results.allMatchedTrackIds,
      startIndex: startIndex,
    );
  }

  void _handleAlbumTap(SearchHitItem hit) {
    unawaited(widget.controller.commitHistory());
    widget.controller.focusNode.unfocus();
    widget.onOpenAlbum?.call(hit.entityId, AlbumEntryMode.search);
  }

  void _handleCategoryTap(SearchHitItem hit, String dimension) {
    unawaited(widget.controller.commitHistory());
    widget.controller.focusNode.unfocus();
    widget.onOpenCategory?.call(dimension, hit.entityId, hit.title);
  }

  void _handlePlaylistTap(SearchHitItem hit) {
    unawaited(widget.controller.commitHistory());
    widget.controller.focusNode.unfocus();
    widget.onOpenPlaylist?.call(hit.entityId);
  }

  void _handleSettingsTap(SettingsSearchItem item) {
    unawaited(widget.controller.commitHistory());
    widget.controller.focusNode.unfocus();
    widget.onOpenSettingsSubpage?.call(
      item.routeKey,
      item.group,
      highlightItemId: item.id,
    );
  }

  void _openGroupAll(
    SearchEntityType entityType,
    String groupTitle,
    GroupedSearchResults results,
  ) {
    unawaited(widget.controller.commitHistory());
    widget.controller.focusNode.unfocus();
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => SearchGroupAllPage(
            searchService: widget.searchService,
            query: results.query,
            scope: results.scope,
            entityType: entityType,
            groupTitle: groupTitle,
            totalCount: results.totalCounts[entityType] ?? 0,
            allMatchedTrackIds: results.allMatchedTrackIds,
            playbackController: widget.playbackController,
            onOpenAlbum: widget.onOpenAlbum,
            onOpenCategory: widget.onOpenCategory,
            onOpenPlaylist: widget.onOpenPlaylist,
            artworkBuilder: widget.artworkBuilder,
          ),
        ),
      ),
    );
  }

  Widget _buildArt(
    String? sha, {
    required double size,
    BorderRadius borderRadius = const BorderRadius.all(
      Radius.circular(SuginaRadii.cover),
    ),
    String? title,
    FideluneIconId fallbackIcon = FideluneIconId.album,
  }) {
    if (widget.artworkBuilder != null) {
      return widget.artworkBuilder!(
        context,
        sha,
        width: size,
        height: size,
        borderRadius: borderRadius,
        fallbackTitle: title,
      );
    }
    return buildDefaultSuginaArtwork(
      context,
      artworkSha256: sha,
      width: size,
      height: size,
      borderRadius: borderRadius,
      fallbackTitle: title,
      fallbackIcon: fallbackIcon,
    );
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;
    final double keyboardBottom = MediaQuery.viewInsetsOf(context).bottom;
    final double effectiveBottomPadding = keyboardBottom > 0
        ? keyboardBottom + 24
        : widget.bottomReservedPadding;

    return SuginaPageCanvas(
      scene: _resolveScene(),
      showRootHeaderArt: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(height: topInset + 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: _InPlaceSearchHeaderBar(
              controller: widget.controller,
              onCancel: () {
                widget.controller.close();
                notifySearchKeyboardOpen(context, false);
                widget.onKeyboardOpenChanged?.call(false);
              },
            ),
          ),
          if (!widget.controller.isSettingsSearch) ...<Widget>[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _ScopeSegmentedControl(
                selected: widget.controller.scope,
                onChanged: widget.controller.setScope,
              ),
            ),
          ],
          const SizedBox(height: 10),
          const SuginaRuleDivider(horizontalInset: 20),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {
                if (widget.controller.focusNode.hasFocus) {
                  widget.controller.focusNode.unfocus();
                }
              },
              child: _buildBody(colors, effectiveBottomPadding),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(SuginaColors colors, double bottomPadding) {
    if (!widget.controller.hasQuery) {
      return _buildPreQueryBody(colors, bottomPadding);
    }
    if (widget.controller.isSettingsSearch) {
      return _buildSettingsResultsBody(colors, bottomPadding);
    }
    return _buildMusicResultsBody(colors, bottomPadding);
  }

  Widget _buildPreQueryBody(SuginaColors colors, double bottomPadding) {
    final List<RecentSearchRow> recents = widget.controller.recentSearches;
    if (recents.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 48, 20, bottomPadding),
        child: Column(
          children: <Widget>[
            Text(
              widget.controller.isSettingsSearch
                  ? '搜索设置项与功能说明'
                  : '搜索本地专辑、曲目、人物、风格与歌单',
              textAlign: TextAlign.center,
              style: SuginaTypography.body.copyWith(
                fontSize: 15,
                color: colors.mut,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              widget.controller.isSettingsSearch
                  ? '支持全部 7 组设置关键词检索'
                  : '提交或点击结果后自动记录最近搜索',
              textAlign: TextAlign.center,
              style: SuginaTypography.small.copyWith(color: colors.mut),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(20, 14, 20, bottomPadding),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              '最近搜索',
              style: SuginaTypography.subhead.copyWith(
                fontSize: 16,
                color: colors.text,
              ),
            ),
            const Spacer(),
            GestureDetector(
              onTap: () => unawaited(widget.controller.clearRecentSearches()),
              behavior: HitTestBehavior.opaque,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    '清空',
                    style: SuginaTypography.small.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: colors.tone,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: recents.map((RecentSearchRow row) {
            return _RecentSearchChip(
              label: row.queryRaw,
              onTap: () {
                widget.controller.updateQuery(row.queryRaw, immediate: true);
                unawaited(widget.controller.commitHistory(row.queryRaw));
              },
              onDelete: () => unawaited(
                widget.controller.deleteRecentSearch(row.queryNorm),
              ),
            );
          }).toList(growable: false),
        ),
      ],
    );
  }

  Widget _buildSettingsResultsBody(SuginaColors colors, double bottomPadding) {
    final List<SettingsSearchItem> hits = widget.controller.settingsResults;
    if (hits.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 36, 20, bottomPadding),
        child: const SuginaEmptyState(
          icon: FideluneIconId.search,
          title: '没有找到设置项',
          message: '换个关键词再试试。',
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(20, 14, 20, bottomPadding),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            '匹配设置项 · ${hits.length}',
            style: SuginaTypography.small.copyWith(
              fontSize: 14,
              color: colors.tone,
            ),
          ),
        ),
        SuginaCardGroup(
          padding: EdgeInsets.zero,
          children: hits.map((SettingsSearchItem item) {
            return GestureDetector(
              onTap: () => _handleSettingsTap(item),
              behavior: HitTestBehavior.opaque,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 12,
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: SuginaTypography.body.copyWith(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: colors.text,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _SourceBadge(label: item.group.displayTitle),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              item.subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: SuginaTypography.small.copyWith(
                                color: colors.mut,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      FideluneIcon(
                        FideluneIconId.right,
                        size: 16,
                        color: colors.gold.withValues(alpha: 0.78),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      ],
    );
  }

  Widget _buildMusicResultsBody(SuginaColors colors, double bottomPadding) {
    final GroupedSearchResults? results = widget.controller.musicResults;
    if (widget.controller.isLoading && results == null) {
      return Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: colors.tone,
          ),
        ),
      );
    }

    if (results == null || results.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 36, 20, bottomPadding),
        child: const SuginaEmptyState(
          icon: FideluneIconId.search,
          title: '没有找到音乐',
          message: '换个关键词或搜索范围。',
        ),
      );
    }

    final List<Widget> sections = <Widget>[];

    // Strict vertical group order: 专辑 -> 曲目 -> 人物与团体 -> 风格 -> 歌单
    if (results.albums.isNotEmpty) {
      sections.add(
        _buildGroupSection(
          colors: colors,
          title: '专辑',
          totalCount: results.totalCounts[SearchEntityType.album] ??
              results.albums.length,
          onViewAll: () => _openGroupAll(
            SearchEntityType.album,
            '专辑',
            results,
          ),
          children: results.albums
              .map(
                (SearchHitItem hit) => _SearchHitRow(
                  leading: _buildArt(
                    hit.artworkSha256,
                    size: 48,
                    title: hit.title,
                  ),
                  title: hit.title,
                  subtitle: hit.subtitle,
                  sourceTag: _sourceTag(hit.sourceType),
                  onTap: () => _handleAlbumTap(hit),
                ),
              )
              .toList(growable: false),
        ),
      );
    }

    if (results.tracks.isNotEmpty) {
      sections.add(
        _buildGroupSection(
          colors: colors,
          title: '曲目',
          totalCount: results.totalCounts[SearchEntityType.track] ??
              results.tracks.length,
          onViewAll: () => _openGroupAll(
            SearchEntityType.track,
            '曲目',
            results,
          ),
          children: results.tracks
              .map(
                (SearchHitItem hit) => _SearchHitRow(
                  leading: _buildArt(
                    hit.artworkSha256,
                    size: 44,
                    title: hit.title,
                    fallbackIcon: FideluneIconId.music,
                  ),
                  title: hit.title,
                  subtitle: hit.subtitle,
                  sourceTag: _sourceTag(hit.sourceType),
                  audioBadge: hit.audioBadge,
                  durationMs: hit.durationMs,
                  showChevron: false,
                  onTap: () => unawaited(_handleTrackTap(hit, results)),
                ),
              )
              .toList(growable: false),
        ),
      );
    }

    if (results.peopleAndGroups.isNotEmpty) {
      sections.add(
        _buildGroupSection(
          colors: colors,
          title: '人物与团体',
          totalCount: results.totalCounts[SearchEntityType.categoryPerson] ??
              results.peopleAndGroups.length,
          onViewAll: () => _openGroupAll(
            SearchEntityType.categoryPerson,
            '人物与团体',
            results,
          ),
          children: results.peopleAndGroups
              .map(
                (SearchHitItem hit) => _SearchHitRow(
                  leading: const _IconCircleTile(icon: FideluneIconId.person),
                  title: hit.title,
                  subtitle: hit.roleHint ?? hit.subtitle,
                  sourceTag: _sourceTag(hit.sourceType),
                  onTap: () => _handleCategoryTap(
                    hit,
                    CategoryDimensions.personGroup,
                  ),
                ),
              )
              .toList(growable: false),
        ),
      );
    }

    if (results.genres.isNotEmpty) {
      sections.add(
        _buildGroupSection(
          colors: colors,
          title: '风格',
          totalCount: results.totalCounts[SearchEntityType.categoryGenre] ??
              results.genres.length,
          onViewAll: () => _openGroupAll(
            SearchEntityType.categoryGenre,
            '风格',
            results,
          ),
          children: results.genres
              .map(
                (SearchHitItem hit) => _SearchHitRow(
                  leading: const _IconCircleTile(icon: FideluneIconId.music),
                  title: hit.title,
                  subtitle: hit.subtitle,
                  sourceTag: _sourceTag(hit.sourceType),
                  onTap: () => _handleCategoryTap(
                    hit,
                    CategoryDimensions.genre,
                  ),
                ),
              )
              .toList(growable: false),
        ),
      );
    }

    if (results.playlists.isNotEmpty) {
      sections.add(
        _buildGroupSection(
          colors: colors,
          title: '歌单',
          totalCount: results.totalCounts[SearchEntityType.playlist] ??
              results.playlists.length,
          onViewAll: () => _openGroupAll(
            SearchEntityType.playlist,
            '歌单',
            results,
          ),
          children: results.playlists
              .map(
                (SearchHitItem hit) => _SearchHitRow(
                  leading: _IconCircleTile(
                    icon: hit.isSystemPlaylist
                        ? FideluneIconId.star
                        : FideluneIconId.playlist,
                  ),
                  title: hit.title,
                  subtitle: hit.subtitle,
                  sourceTag: _sourceTag(hit.sourceType),
                  onTap: () => _handlePlaylistTap(hit),
                ),
              )
              .toList(growable: false),
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(20, 12, 20, bottomPadding),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: sections,
    );
  }

  Widget _buildGroupSection({
    required SuginaColors colors,
    required String title,
    required int totalCount,
    required VoidCallback onViewAll,
    required List<Widget> children,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                title,
                style: SuginaTypography.sectionTitle.copyWith(
                  fontSize: 20,
                  color: colors.text,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$totalCount',
                style: SuginaTypography.small.copyWith(
                  fontSize: 14,
                  color: colors.mut,
                ),
              ),
              const Spacer(),
              GestureDetector(
                onTap: onViewAll,
                behavior: HitTestBehavior.opaque,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 44,
                    minWidth: 44,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '查看全部',
                        style: SuginaTypography.small.copyWith(
                          fontSize: 13,
                          color: colors.tone,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 2),
                      FideluneIcon(
                        FideluneIconId.right,
                        size: 15,
                        color: colors.tone,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SuginaCardGroup(
            padding: EdgeInsets.zero,
            margin: const EdgeInsets.only(top: 4, bottom: 4),
            children: children,
          ),
        ],
      ),
    );
  }
}

/// Paginated full-group results page pushed from `查看全部 >` in
/// [InPlaceSearchView].
class SearchGroupAllPage extends StatefulWidget {
  const SearchGroupAllPage({
    required this.searchService,
    required this.query,
    required this.scope,
    required this.entityType,
    required this.groupTitle,
    required this.totalCount,
    this.allMatchedTrackIds = const <String>[],
    super.key,
    this.playbackController,
    this.onOpenAlbum,
    this.onOpenCategory,
    this.onOpenPlaylist,
    this.artworkBuilder,
  });

  final SearchService searchService;
  final String query;
  final MusicSearchScope scope;
  final SearchEntityType entityType;
  final String groupTitle;
  final int totalCount;
  final List<String> allMatchedTrackIds;
  final PlaybackController? playbackController;
  final OpenAlbumCallback? onOpenAlbum;
  final OpenCategoryCallback? onOpenCategory;
  final OpenPlaylistCallback? onOpenPlaylist;
  final SuginaArtworkBuilder? artworkBuilder;

  @override
  State<SearchGroupAllPage> createState() => _SearchGroupAllPageState();
}

class _SearchGroupAllPageState extends State<SearchGroupAllPage> {
  static const int _kPageSize = 50;

  final ScrollController _scrollController = ScrollController();
  final List<SearchHitItem> _items = <SearchHitItem>[];
  bool _isLoading = false;
  bool _hasMore = true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_loadNextPage());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _isLoading) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 280) {
      unawaited(_loadNextPage());
    }
  }

  Future<void> _loadNextPage() async {
    if (_isLoading || !_hasMore) return;
    setState(() => _isLoading = true);

    final List<SearchHitItem> page = await widget.searchService.searchMusicGroupAll(
      widget.query,
      widget.scope,
      widget.entityType,
      limit: _kPageSize,
      offset: _items.length,
    );

    if (!mounted) return;
    setState(() {
      _items.addAll(page);
      _hasMore = page.length == _kPageSize;
      _isLoading = false;
    });
  }

  Future<void> _onHitTap(SearchHitItem hit) async {
    switch (widget.entityType) {
      case SearchEntityType.album:
        widget.onOpenAlbum?.call(hit.entityId, AlbumEntryMode.search);
      case SearchEntityType.track:
        final PlaybackController? playback = widget.playbackController;
        if (playback == null) return;
        final List<String> trackIds = widget.allMatchedTrackIds.isNotEmpty
            ? widget.allMatchedTrackIds
            : _items.map((SearchHitItem e) => e.entityId).toList(growable: false);
        final int idx = trackIds.indexOf(hit.entityId);
        await playback.playFromContext(
          sourceKind: ContextSourceKind.searchTracks,
          sourceId: widget.query.trim(),
          title: '搜索：${widget.query.trim()}',
          trackIds: trackIds,
          startIndex: idx >= 0 ? idx : 0,
        );
      case SearchEntityType.categoryPerson:
        widget.onOpenCategory?.call(
          CategoryDimensions.personGroup,
          hit.entityId,
          hit.title,
        );
      case SearchEntityType.categoryGenre:
        widget.onOpenCategory?.call(
          CategoryDimensions.genre,
          hit.entityId,
          hit.title,
        );
      case SearchEntityType.playlist:
        widget.onOpenPlaylist?.call(hit.entityId);
    }
  }

  Widget _buildLeading(SearchHitItem hit) {
    switch (widget.entityType) {
      case SearchEntityType.album:
        return widget.artworkBuilder != null
            ? widget.artworkBuilder!(
                context,
                hit.artworkSha256,
                width: 48,
                height: 48,
                borderRadius: const BorderRadius.all(
                  Radius.circular(SuginaRadii.cover),
                ),
                fallbackTitle: hit.title,
              )
            : buildDefaultSuginaArtwork(
                context,
                artworkSha256: hit.artworkSha256,
                width: 48,
                height: 48,
                fallbackTitle: hit.title,
              );
      case SearchEntityType.track:
        return widget.artworkBuilder != null
            ? widget.artworkBuilder!(
                context,
                hit.artworkSha256,
                width: 44,
                height: 44,
                borderRadius: const BorderRadius.all(
                  Radius.circular(SuginaRadii.cover),
                ),
                fallbackTitle: hit.title,
              )
            : buildDefaultSuginaArtwork(
                context,
                artworkSha256: hit.artworkSha256,
                width: 44,
                height: 44,
                fallbackTitle: hit.title,
                fallbackIcon: FideluneIconId.music,
              );
      case SearchEntityType.categoryPerson:
        return const _IconCircleTile(icon: FideluneIconId.person);
      case SearchEntityType.categoryGenre:
        return const _IconCircleTile(icon: FideluneIconId.music);
      case SearchEntityType.playlist:
        return _IconCircleTile(
          icon: hit.isSystemPlaylist
              ? FideluneIconId.star
              : FideluneIconId.playlist,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(height: topInset),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: <Widget>[
                  GestureDetector(
                    onTap: () => Navigator.of(context).maybePop(),
                    behavior: HitTestBehavior.opaque,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.back,
                          size: 22,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: <Widget>[
                        Text(
                          '${widget.groupTitle}（${widget.totalCount}）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.subhead.copyWith(
                            color: colors.text,
                          ),
                        ),
                        Text(
                          '“${widget.query.trim()}”',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.small.copyWith(
                            fontSize: 12,
                            color: colors.mut,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 44),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 24),
            Expanded(
              child: _items.isEmpty && !_isLoading
                  ? const Center(
                      child: SuginaEmptyState(
                        icon: FideluneIconId.search,
                        title: '没有找到音乐',
                        message: '换个关键词或搜索范围。',
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      padding: EdgeInsets.fromLTRB(
                        20,
                        12,
                        20,
                        bottomInset + 112,
                      ),
                      itemCount: _items.length + (_isLoading ? 1 : 0),
                      itemBuilder: (BuildContext context, int index) {
                        if (index >= _items.length) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            child: Center(
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colors.tone,
                                ),
                              ),
                            ),
                          );
                        }
                        final SearchHitItem hit = _items[index];
                        return Column(
                          children: <Widget>[
                            _SearchHitRow(
                              leading: _buildLeading(hit),
                              title: hit.title,
                              subtitle: hit.roleHint ?? hit.subtitle,
                              sourceTag: hit.sourceType == 'local'
                                  ? '本地'
                                  : hit.sourceType,
                              audioBadge: hit.audioBadge,
                              durationMs: hit.durationMs,
                              showChevron:
                                  widget.entityType != SearchEntityType.track,
                              onTap: () => unawaited(_onHitTap(hit)),
                            ),
                            if (index + 1 < _items.length)
                              Divider(
                                height: 1,
                                color: colors.line,
                                indent: 64,
                              ),
                          ],
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InPlaceSearchHeaderBar extends StatelessWidget {
  const _InPlaceSearchHeaderBar({
    required this.controller,
    required this.onCancel,
  });

  final InPlaceSearchController controller;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool hasFocus = controller.focusNode.hasFocus;

    return Row(
      children: <Widget>[
        Expanded(
          child: Container(
            height: 44,
            decoration: BoxDecoration(
              color: colors.glass,
              borderRadius: const BorderRadius.all(Radius.circular(9)),
              border: Border.all(
                color: hasFocus ? colors.tone : colors.line,
                width: 1,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: colors.shadow,
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: <Widget>[
                FideluneIcon(
                  FideluneIconId.search,
                  size: 18,
                  color: colors.tone,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: controller.textController,
                    focusNode: controller.focusNode,
                    textInputAction: TextInputAction.search,
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15,
                      color: colors.text,
                    ),
                    cursorColor: colors.tone,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: controller.isSettingsSearch
                          ? '搜索设置项'
                          : '搜索专辑、曲目、人物、风格、歌单',
                      hintStyle: SuginaTypography.body.copyWith(
                        fontSize: 14,
                        color: colors.mut,
                      ),
                    ),
                    onChanged: controller.updateQuery,
                    onSubmitted: (String value) =>
                        unawaited(controller.submitQuery(value)),
                  ),
                ),
                if (controller.query.isNotEmpty)
                  GestureDetector(
                    onTap: controller.clearQuery,
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.close,
                          size: 15,
                          color: colors.mut,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: onCancel,
          behavior: HitTestBehavior.opaque,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              child: Text(
                '取消',
                style: SuginaTypography.body.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: colors.ink,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ScopeSegmentedControl extends StatelessWidget {
  const _ScopeSegmentedControl({
    required this.selected,
    required this.onChanged,
  });

  final MusicSearchScope selected;
  final ValueChanged<MusicSearchScope> onChanged;

  static const List<(MusicSearchScope, String)> _options =
      <(MusicSearchScope, String)>[
    (MusicSearchScope.personal, '个人'),
    (MusicSearchScope.nonPersonal, '非个人'),
    (MusicSearchScope.all, '全部'),
  ];

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.soft,
        borderRadius: const BorderRadius.all(Radius.circular(9)),
        border: Border.all(color: colors.line, width: 1),
      ),
      child: Row(
        children: _options.map(((MusicSearchScope, String) opt) {
          final bool active = opt.$1 == selected;
          return Expanded(
            child: GestureDetector(
              onTap: () => onChanged(opt.$1),
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                duration: SuginaMotion.durationOf(context, SuginaMotion.standard),
                curve: SuginaMotion.curve,
                height: 34,
                decoration: BoxDecoration(
                  color: active ? colors.ink : Colors.transparent,
                  borderRadius: const BorderRadius.all(Radius.circular(6)),
                ),
                alignment: Alignment.center,
                child: Text(
                  opt.$2,
                  style: SuginaTypography.small.copyWith(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    color: active ? colors.ivory : colors.text,
                  ),
                ),
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }
}

class _RecentSearchChip extends StatelessWidget {
  const _RecentSearchChip({
    required this.label,
    required this.onTap,
    required this.onDelete,
  });

  final String label;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: colors.cardstockGradient,
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.pill),
        ),
        border: Border.all(color: colors.line, width: 1),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: colors.shadow,
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(13, 8, 6, 8),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SuginaTypography.small.copyWith(
                  fontSize: 13,
                  color: colors.text,
                ),
              ),
            ),
          ),
          GestureDetector(
            onTap: onDelete,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 10, 8),
              child: FideluneIcon(
                FideluneIconId.close,
                size: 13,
                color: colors.mut,
                semanticLabel: '删除搜索记录',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchHitRow extends StatelessWidget {
  const _SearchHitRow({
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.sourceTag,
    required this.onTap,
    this.audioBadge,
    this.durationMs,
    this.showChevron = true,
  });

  final Widget leading;
  final String title;
  final String subtitle;
  final String sourceTag;
  final VoidCallback onTap;
  final String? audioBadge;
  final int? durationMs;
  final bool showChevron;

  String _formatDuration(int ms) {
    final int totalSeconds = (ms / 1000).floor();
    final int mins = totalSeconds ~/ 60;
    final int secs = totalSeconds % 60;
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final SuginaAudioQuality? quality = audioBadge == 'hi_res'
        ? SuginaAudioQuality.hiRes
        : (audioBadge == 'cd' ? SuginaAudioQuality.cd : null);

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 60),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: <Widget>[
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.cardTitle.copyWith(
                        color: colors.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: <Widget>[
                        if (subtitle.isNotEmpty) ...<Widget>[
                          Flexible(
                            child: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SuginaTypography.small.copyWith(
                                color: colors.mut,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        _SourceBadge(label: sourceTag),
                        if (quality != null) ...<Widget>[
                          const SizedBox(width: 6),
                          SuginaAudioBadge(quality: quality),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (durationMs != null && durationMs! > 0) ...<Widget>[
                const SizedBox(width: 8),
                Text(
                  _formatDuration(durationMs!),
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
              if (showChevron) ...<Widget>[
                const SizedBox(width: 6),
                FideluneIcon(
                  FideluneIconId.right,
                  size: 16,
                  color: colors.gold.withValues(alpha: 0.75),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _IconCircleTile extends StatelessWidget {
  const _IconCircleTile({required this.icon});

  final FideluneIconId icon;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: colors.tint,
        shape: BoxShape.circle,
        border: Border.all(color: colors.line, width: 0.8),
      ),
      alignment: Alignment.center,
      child: FideluneIcon(icon, size: 19, color: colors.tone),
    );
  }
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.soft,
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.badge),
        ),
        border: Border.all(color: colors.line, width: 0.8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            height: 1.2,
            color: colors.tone,
          ),
        ),
      ),
    );
  }
}

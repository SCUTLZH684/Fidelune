import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/categories/category_service.dart';
import '../../domain/library/library_service.dart';
import '../../domain/playback/playback_models.dart';
import '../album/album_detail_page.dart';
import '../shared/album_grid.dart';
import '../shared/artwork_widget.dart';
import '../shared/context_menus.dart';

/// Sugina V3.2 in-place 3-state Categories browser (`unselected` ->
/// `dimensionSelected` -> `itemSelected`).
///
/// - Uses [SuginaPageScene.categoryRoot] when unselected (State 0), and
///   [SuginaPageScene.detail] when a dimension or category item is selected.
/// - Accepts optional [initialDimension], [initialCategoryId], and
///   [initialCategoryName] so Discover genre cards and Search hits jump
///   directly to State 2.
/// - Strictly obeys `V1_PRODUCT_RULES.md` M2.2 (B3-4):
///   - Folder suggestions require explicit `采纳` / `忽略` confirmation.
///   - Clearing pills only navigates view state and NEVER modifies track
///     category ownership.
///   - Matching albums open [AlbumDetailPage] with `AlbumEntryMode.category`.
class CategoriesPage extends ConsumerStatefulWidget {
  const CategoriesPage({
    super.key,
    this.initialDimension,
    this.initialCategoryId,
    this.initialCategoryName,
    this.onOpenFolder,
  });

  final String? initialDimension;
  final String? initialCategoryId;
  final String? initialCategoryName;
  final FutureOr<void> Function(String folderRelPath)? onOpenFolder;

  @override
  ConsumerState<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends ConsumerState<CategoriesPage> {
  static const Set<String> _kWatchedTables = <String>{
    'categories',
    'track_categories',
    'folder_category_suggestions',
    'tracks',
    'albums',
    'album_links',
    'physical_files',
    'album_favorites',
    'playlist_items',
  };

  String? _selectedDimension;
  String? _selectedCategoryId;
  String? _selectedCategoryName;

  int _personCount = 0;
  int _genreCount = 0;
  List<FolderSuggestionRow> _pendingSuggestions =
      const <FolderSuggestionRow>[];
  List<CategorySummary> _dimensionItems = const <CategorySummary>[];
  List<AlbumSummary> _categoryAlbums = const <AlbumSummary>[];

  bool _loading = true;
  bool _busySuggestion = false;
  int _gridColumns = 2;
  int _loadToken = 0;
  StreamSubscription<Set<String>>? _dbSub;

  @override
  void initState() {
    super.initState();
    if (widget.initialDimension != null &&
        CategoryDimensions.isValid(widget.initialDimension!)) {
      _selectedDimension = widget.initialDimension;
      if (widget.initialCategoryId != null &&
          widget.initialCategoryId!.isNotEmpty) {
        _selectedCategoryId = widget.initialCategoryId;
        _selectedCategoryName = widget.initialCategoryName;
      }
    }
    _subscribeDb();
    unawaited(_loadCurrentState());
  }

  @override
  void dispose() {
    unawaited(_dbSub?.cancel());
    super.dispose();
  }

  void _subscribeDb() {
    final AppServices services = ref.read(appServicesProvider);
    _dbSub = services.database.committedTableChanges.listen((Set<String> tables) {
      if (tables.any(_kWatchedTables.contains)) {
        unawaited(_loadCurrentState());
      }
    });
  }

  Future<void> _loadCurrentState() async {
    final int token = ++_loadToken;
    final AppServices services = ref.read(appServicesProvider);
    final CategoryService catService = services.categoryService;

    try {
      if (_selectedDimension == null) {
        final List<CategorySummary> people = await catService
            .listCategoriesByDimension(CategoryDimensions.personGroup);
        final List<CategorySummary> genres = await catService
            .listCategoriesByDimension(CategoryDimensions.genre);
        final List<FolderSuggestionRow> suggestions =
            await catService.listPendingFolderSuggestions();
        if (!mounted || token != _loadToken) return;
        setState(() {
          _personCount = people.length;
          _genreCount = genres.length;
          _pendingSuggestions = suggestions;
          _loading = false;
        });
      } else if (_selectedCategoryId == null) {
        final List<CategorySummary> items =
            await catService.listCategoriesByDimension(_selectedDimension!);
        if (!mounted || token != _loadToken) return;
        setState(() {
          _dimensionItems = items;
          _loading = false;
        });
      } else {
        String? resolvedName = _selectedCategoryName;
        if (resolvedName == null || resolvedName.trim().isEmpty) {
          final Map<String, Object?>? catRow =
              await services.database.selectSingleOrNullMap(
            'SELECT name_display FROM categories WHERE category_id = ?;',
            <Object?>[_selectedCategoryId],
          );
          resolvedName = catRow?['name_display'] as String?;
        }
        final List<AlbumSummary> albums =
            await catService.getCategoryAlbums(_selectedCategoryId!);
        if (!mounted || token != _loadToken) return;
        setState(() {
          _selectedCategoryName = resolvedName;
          _categoryAlbums = albums;
          _loading = false;
        });
      }
    } catch (_) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _loading = false;
      });
    }
  }

  String _dimensionLabel(String dimension) {
    return dimension == CategoryDimensions.genre ? '风格' : '人物与团体';
  }

  void _selectDimension(String dimension) {
    setState(() {
      _selectedDimension = dimension;
      _selectedCategoryId = null;
      _selectedCategoryName = null;
      _loading = true;
    });
    unawaited(_loadCurrentState());
  }

  void _selectCategoryItem(CategorySummary summary) {
    setState(() {
      _selectedCategoryId = summary.categoryId;
      _selectedCategoryName = summary.nameDisplay;
      _loading = true;
    });
    unawaited(_loadCurrentState());
  }

  /// Clears item pill -> returns to State 1 without altering track ownership.
  void _clearSelectedItem() {
    setState(() {
      _selectedCategoryId = null;
      _selectedCategoryName = null;
      _loading = true;
    });
    unawaited(_loadCurrentState());
  }

  /// Clears dimension pill -> returns to State 0 without altering track ownership.
  void _clearSelectedDimension() {
    setState(() {
      _selectedDimension = null;
      _selectedCategoryId = null;
      _selectedCategoryName = null;
      _loading = true;
    });
    unawaited(_loadCurrentState());
  }

  Future<void> _handleAddCategory() async {
    final String? dim = _selectedDimension;
    if (dim == null) return;
    final String dimLabel = _dimensionLabel(dim);
    final String? name = await showSuginaTextInputDialog(
      context,
      title: '添加$dimLabel',
      hintText: '输入分类名称',
      confirmLabel: '添加',
    );
    if (name == null || !mounted) return;

    try {
      final CategoryRow created = await ref
          .read(appServicesProvider)
          .categoryService
          .createManualCategory(dim, name);
      if (!mounted) return;
      showToast(ref, '已添加分类「${created.nameDisplay}」');
      await _loadCurrentState();
    } on CategoryNameConflictException catch (e) {
      if (mounted) {
        showToast(ref, '分类「${e.nameDisplay}」已存在');
      }
    } on CategoryValidationException catch (e) {
      if (mounted) {
        showToast(ref, e.message);
      }
    } catch (e) {
      if (mounted) {
        showToast(ref, '添加分类失败：$e');
      }
    }
  }

  Future<void> _handleLongPressCategory(
    CategorySummary summary,
    Rect anchorRect,
  ) async {
    await showSuginaAnchorMenu(
      context,
      anchorRect: anchorRect,
      items: <SuginaMenuItem>[
        SuginaMenuItem(
          icon: FideluneIconId.trash,
          label: '删除分类',
          isDestructive: true,
          onTap: () => _confirmSuppressCategory(summary),
        ),
      ],
    );
  }

  Future<void> _confirmSuppressCategory(CategorySummary summary) async {
    final bool? confirmed = await showSuginaConfirmDialog(
      context,
      title: '删除分类「${summary.nameDisplay}」？',
      message: '删除后该分类及其自动/手动归类将不再显示，但不会影响您的原始音频文件与内嵌标签。'
          '删除后将保留限期纠错恢复记录。',
      confirmLabel: '删除分类',
      isDestructive: true,
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref
          .read(appServicesProvider)
          .categoryService
          .suppressCategory(summary.categoryId);
      ref.invalidate(discoverSnapshotProvider);
      if (!mounted) return;
      showToast(ref, '已删除分类「${summary.nameDisplay}」');
      await _loadCurrentState();
    } catch (e) {
      if (mounted) {
        showToast(ref, '删除分类失败：$e');
      }
    }
  }

  Future<void> _acceptSuggestion(FolderSuggestionRow suggestion) async {
    if (_busySuggestion) return;
    setState(() => _busySuggestion = true);
    try {
      final AcceptFolderSuggestionResult res = await ref
          .read(appServicesProvider)
          .categoryService
          .acceptFolderSuggestion(suggestion.suggestionId);
      ref.invalidate(discoverSnapshotProvider);
      if (!mounted) return;
      showToast(
        ref,
        '已采纳「${res.category.nameDisplay}」（归类 ${res.attachedTrackCount} 首曲目）',
      );
      await _loadCurrentState();
    } catch (e) {
      if (mounted) {
        showToast(ref, '采纳建议失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _busySuggestion = false);
      }
    }
  }

  Future<void> _dismissSuggestion(FolderSuggestionRow suggestion) async {
    if (_busySuggestion) return;
    setState(() => _busySuggestion = true);
    try {
      await ref
          .read(appServicesProvider)
          .categoryService
          .dismissFolderSuggestion(suggestion.suggestionId);
      if (!mounted) return;
      showToast(ref, '已忽略「${suggestion.suggestedName}」');
      await _loadCurrentState();
    } catch (e) {
      if (mounted) {
        showToast(ref, '忽略建议失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _busySuggestion = false);
      }
    }
  }

  void _openCategoryAlbum(AlbumSummary summary) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AlbumDetailPage(
            albumId: summary.albumId,
            entryMode: AlbumEntryMode.category,
            categoryId: _selectedCategoryId,
            categoryName: _selectedCategoryName,
            onOpenFolder: widget.onOpenFolder,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final MediaQueryData mq = MediaQuery.of(context);
    final double topInset = mq.padding.top;
    final double bottomSafe = math.max(12.0, mq.padding.bottom);
    final AppServices services = ref.watch(appServicesProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            services.playbackController.currentState;
    final double bottomPadding =
        (playbackState.showMiniPlayer ? 124.0 : 68.0) + bottomSafe;

    final bool isUnselected = _selectedDimension == null;
    final bool isDimensionSelected =
        _selectedDimension != null && _selectedCategoryId == null;
    final bool isItemSelected =
        _selectedDimension != null && _selectedCategoryId != null;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: isUnselected
            ? SuginaPageScene.categoryRoot
            : SuginaPageScene.detail,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // Top bar
            Padding(
              padding: EdgeInsets.fromLTRB(8, topInset + 6, 12, 6),
              child: Row(
                children: <Widget>[
                  Semantics(
                    button: true,
                    label: '返回',
                    child: GestureDetector(
                      onTap: () => Navigator.of(context).pop(),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.back,
                            size: 22,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '分类',
                      textAlign: TextAlign.center,
                      style: SuginaTypography.subhead.copyWith(
                        color: colors.text,
                      ),
                    ),
                  ),
                  if (isDimensionSelected)
                    Semantics(
                      button: true,
                      label: '添加分类',
                      child: GestureDetector(
                        onTap: () => unawaited(_handleAddCategory()),
                        behavior: HitTestBehavior.opaque,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                FideluneIcon(
                                  FideluneIconId.plus,
                                  size: 16,
                                  color: colors.tone,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '添加',
                                  style: SuginaTypography.body.copyWith(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                    color: colors.tone,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 44, height: 44),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 20),

            // Removable pill bar for State 1 & State 2
            if (!isUnselected)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    _RemovableFilterPill(
                      label: _dimensionLabel(_selectedDimension!),
                      onRemove: _clearSelectedDimension,
                    ),
                    if (isItemSelected)
                      _RemovableFilterPill(
                        label: _selectedCategoryName ?? '分类',
                        emphasized: true,
                        onRemove: _clearSelectedItem,
                      ),
                  ],
                ),
              ),

            // Main body per state
            Expanded(
              child: _loading
                  ? Center(
                      child: CircularProgressIndicator(
                        color: colors.tone,
                        strokeWidth: 2,
                      ),
                    )
                  : isUnselected
                      ? _buildState0Body(context, bottomPadding: bottomPadding)
                      : isDimensionSelected
                          ? _buildState1Body(
                              context,
                              bottomPadding: bottomPadding,
                            )
                          : _buildState2Body(
                              context,
                              bottomPadding: bottomPadding,
                            ),
            ),
          ],
        ),
      ),
    );
  }

  /// State 0: `人物与团体` + `风格` rows + pending `文件夹分类建议` cards.
  Widget _buildState0Body(
    BuildContext context, {
    required double bottomPadding,
  }) {
    final SuginaColors colors = context.sugina;
    return ListView(
      padding: EdgeInsets.fromLTRB(20, 10, 20, bottomPadding),
      children: <Widget>[
        _CategoryDimensionRow(
          icon: FideluneIconId.person,
          title: '人物与团体',
          countLabel: '$_personCount 项',
          onTap: () => _selectDimension(CategoryDimensions.personGroup),
        ),
        Divider(height: 1, thickness: 1, color: colors.line),
        _CategoryDimensionRow(
          icon: FideluneIconId.category,
          title: '风格',
          countLabel: '$_genreCount 项',
          onTap: () => _selectDimension(CategoryDimensions.genre),
        ),
        Divider(height: 1, thickness: 1, color: colors.line),

        if (_pendingSuggestions.isNotEmpty) ...<Widget>[
          const SizedBox(height: 26),
          Row(
            children: <Widget>[
              Text(
                '文件夹分类建议',
                style: SuginaTypography.sectionTitle.copyWith(
                  fontSize: 19,
                  color: colors.text,
                ),
              ),
              const SizedBox(width: 8),
              const SuginaSprigFlourish(width: 44, height: 12),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '扫描发现以下目录结构，需由你明确采纳后才会生成分类，绝不自动应用。',
            style: SuginaTypography.small.copyWith(color: colors.mut),
          ),
          const SizedBox(height: 10),
          for (final FolderSuggestionRow suggestion in _pendingSuggestions)
            _FolderSuggestionCard(
              suggestion: suggestion,
              dimensionLabel: _dimensionLabel(suggestion.dimension),
              busy: _busySuggestion,
              onAccept: () => unawaited(_acceptSuggestion(suggestion)),
              onDismiss: () => unawaited(_dismissSuggestion(suggestion)),
            ),
        ],
      ],
    );
  }

  /// State 1: 2-column `peopleTiles` (circular) or `genreTiles` (23% squircles).
  Widget _buildState1Body(
    BuildContext context, {
    required double bottomPadding,
  }) {
    final bool isPeople = _selectedDimension == CategoryDimensions.personGroup;
    if (_dimensionItems.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 28, 20, bottomPadding),
        child: SuginaEmptyState(
          icon: isPeople ? FideluneIconId.person : FideluneIconId.category,
          title: isPeople ? '暂无人物与团体分类' : '暂无风格分类',
          message: '扫描音频标签会自动归纳，也可以手动添加自定义分类。',
          actionLabel: '+ 添加分类',
          onAction: () => unawaited(_handleAddCategory()),
        ),
      );
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final double tileWidth = math.max(80.0, (width - 40 - 16) / 2);
        final double textHeight = isPeople ? 50.0 : 48.0;
        final double aspectRatio = tileWidth / (tileWidth + textHeight);

        return GridView.builder(
          padding: EdgeInsets.fromLTRB(20, 8, 20, bottomPadding),
          itemCount: _dimensionItems.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 16,
            mainAxisSpacing: 18,
            childAspectRatio: aspectRatio,
          ),
          itemBuilder: (BuildContext context, int index) {
            final CategorySummary item = _dimensionItems[index];
            return _CategoryTileCard(
              summary: item,
              isCircular: isPeople,
              tileWidth: tileWidth,
              onTap: () => _selectCategoryItem(item),
              onLongPress: (Rect rect) =>
                  unawaited(_handleLongPressCategory(item, rect)),
            );
          },
        );
      },
    );
  }

  /// State 2: Matching albums grid opening `AlbumDetailPage(entryMode: category)`.
  Widget _buildState2Body(
    BuildContext context, {
    required double bottomPadding,
  }) {
    if (_categoryAlbums.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 28, 20, bottomPadding),
        child: SuginaEmptyState(
          icon: FideluneIconId.album,
          title: '该分类下暂无专辑',
          message: '「${_selectedCategoryName ?? '当前分类'}」尚未关联到任何活跃专辑，你可以在曲目或专辑菜单中归类。',
        ),
      );
    }

    return SuginaAlbumGrid(
      albums: _categoryAlbums,
      columns: _gridColumns,
      bottomPadding: bottomPadding,
      onColumnsChanged: (int nextCols) {
        setState(() {
          _gridColumns = normalizeAlbumGridColumns(nextCols);
        });
      },
      onTapAlbum: _openCategoryAlbum,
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
    );
  }
}

class _CategoryDimensionRow extends StatelessWidget {
  const _CategoryDimensionRow({
    required this.icon,
    required this.title,
    required this.countLabel,
    required this.onTap,
  });

  final FideluneIconId icon;
  final String title;
  final String countLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: '$title，$countLabel',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 58),
          child: Row(
            children: <Widget>[
              FideluneIcon(icon, size: 21, color: colors.tone),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  title,
                  style: SuginaTypography.subhead.copyWith(
                    fontSize: 17,
                    color: colors.text,
                  ),
                ),
              ),
              Text(
                countLabel,
                style: SuginaTypography.small.copyWith(color: colors.mut),
              ),
              const SizedBox(width: 8),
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

class _RemovableFilterPill extends StatelessWidget {
  const _RemovableFilterPill({
    required this.label,
    required this.onRemove,
    this.emphasized = false,
  });

  final String label;
  final VoidCallback onRemove;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: '移除筛选 $label',
      child: GestureDetector(
        onTap: onRemove,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: emphasized ? colors.ink : colors.tint,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.pill),
              ),
              border: Border.all(
                color: emphasized ? colors.ink : colors.line,
                width: 1,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(13, 6, 9, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.small.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: emphasized ? colors.ivory : colors.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  FideluneIcon(
                    FideluneIconId.close,
                    size: 13,
                    color: emphasized ? colors.ivory : colors.tone,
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

class _CategoryTileCard extends StatelessWidget {
  const _CategoryTileCard({
    required this.summary,
    required this.isCircular,
    required this.tileWidth,
    required this.onTap,
    required this.onLongPress,
  });

  final CategorySummary summary;
  final bool isCircular;
  final double tileWidth;
  final VoidCallback onTap;
  final void Function(Rect anchorRect) onLongPress;

  void _triggerLongPress(BuildContext context) {
    final RenderObject? ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      onLongPress(ro.localToGlobal(Offset.zero) & ro.size);
    } else {
      onLongPress(Rect.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final BorderRadius artRadius = isCircular
        ? BorderRadius.circular(tileWidth / 2)
        : BorderRadius.circular(tileWidth * 0.23);

    final String subtitle = summary.roleHint != null &&
            summary.roleHint!.trim().isNotEmpty
        ? '${summary.roleHint!.trim()} · ${summary.albumCount} 张专辑'
        : '${summary.albumCount} 张专辑 · ${summary.trackCount} 首';

    return Semantics(
      button: true,
      label: '${summary.nameDisplay}，$subtitle',
      child: GestureDetector(
        onTap: onTap,
        onLongPress: () => _triggerLongPress(context),
        behavior: HitTestBehavior.opaque,
        child: Column(
          crossAxisAlignment:
              isCircular ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: <Widget>[
            FideluneArtwork(
              artworkSha256: summary.representativeCoverSha256,
              seedTitle: summary.nameDisplay,
              borderRadius: artRadius,
              showShadow: true,
            ),
            const SizedBox(height: 8),
            Text(
              summary.nameDisplay,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: isCircular ? TextAlign.center : TextAlign.start,
              style: SuginaTypography.cardTitle.copyWith(
                color: colors.text,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: isCircular ? TextAlign.center : TextAlign.start,
              style: SuginaTypography.small.copyWith(
                fontSize: 12,
                color: colors.mut,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FolderSuggestionCard extends StatelessWidget {
  const _FolderSuggestionCard({
    required this.suggestion,
    required this.dimensionLabel,
    required this.busy,
    required this.onAccept,
    required this.onDismiss,
  });

  final FolderSuggestionRow suggestion;
  final String dimensionLabel;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return SuginaCardGroup.single(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(15, 13, 15, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              FideluneIcon(
                FideluneIconId.folder,
                size: 18,
                color: colors.tone,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  suggestion.suggestedName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.cardTitle.copyWith(
                    color: colors.text,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.tint,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(SuginaRadii.badge),
                  ),
                  border: Border.all(color: colors.line, width: 1),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    dimensionLabel,
                    style: SuginaTypography.small.copyWith(
                      fontSize: 11,
                      color: colors.ink,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            suggestion.folderRelPath.isEmpty
                ? 'Documents/Music/'
                : 'Documents/Music/${suggestion.folderRelPath}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: SuginaTypography.small.copyWith(
              fontSize: 12.5,
              color: colors.mut,
            ),
          ),
          const SizedBox(height: 11),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              Opacity(
                opacity: busy ? SuginaMotion.disabledOpacity : 1.0,
                child: GestureDetector(
                  onTap: busy ? null : onDismiss,
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 64,
                      minHeight: 38,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.soft,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(8),
                        ),
                        border: Border.all(color: colors.line, width: 1),
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Text(
                            '忽略',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: colors.mut,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Opacity(
                opacity: busy ? SuginaMotion.disabledOpacity : 1.0,
                child: GestureDetector(
                  onTap: busy ? null : onAccept,
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 64,
                      minHeight: 38,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.ink,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(8),
                        ),
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Text(
                            '采纳',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: colors.ivory,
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
        ],
      ),
    );
  }
}

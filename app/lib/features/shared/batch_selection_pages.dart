import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../domain/categories/category_service.dart';
import '../../domain/playlists/playlist_service.dart';
import 'artwork_widget.dart';
import 'context_menus.dart';

/// Full-screen Audit-09 batch 3-state category editor supporting both
/// `人物与团体` (`person_group`) and `风格` (`genre`), inline category creation,
/// search filtering, and delta-only atomic commit with drift verification.
class BatchCategorySelectionPage extends ConsumerStatefulWidget {
  const BatchCategorySelectionPage({
    required this.trackIds,
    super.key,
    this.title,
  });

  final List<String> trackIds;
  final String? title;

  @override
  ConsumerState<BatchCategorySelectionPage> createState() =>
      _BatchCategorySelectionPageState();
}

class _BatchCategorySelectionPageState
    extends ConsumerState<BatchCategorySelectionPage> {
  final TextEditingController _searchController = TextEditingController();
  String _activeDimension = CategoryDimensions.personGroup;
  String _searchQuery = '';
  BatchCategoryEditPlan? _plan;
  final Map<String, BatchCategoryAction> _pendingChanges =
      <String, BatchCategoryAction>{};
  bool _loading = true;
  bool _submitting = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPlan());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPlan({bool preservePendingChanges = false}) async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final AppServices services = ref.read(appServicesProvider);
      final BatchCategoryEditPlan plan = await services.categoryService
          .prepareBatchCategoryEdit(widget.trackIds);
      if (!mounted) return;
      setState(() {
        _plan = plan;
        if (!preservePendingChanges) {
          _pendingChanges.clear();
        } else {
          final Set<String> validIds =
              plan.entries.map((BatchCategoryEntry e) => e.categoryId).toSet();
          _pendingChanges.removeWhere((String k, _) => !validIds.contains(k));
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '加载分类状态失败：$e';
      });
    }
  }

  BatchCategoryAction _actionFor(String categoryId) {
    return _pendingChanges[categoryId] ?? BatchCategoryAction.keep;
  }

  void _cycleEntry(BatchCategoryEntry entry) {
    final BatchCategoryAction current = _actionFor(entry.categoryId);
    final BatchCategoryAction next;
    switch (entry.state) {
      case BatchCategoryState.all:
        next = current == BatchCategoryAction.remove
            ? BatchCategoryAction.keep
            : BatchCategoryAction.remove;
      case BatchCategoryState.none:
        next = current == BatchCategoryAction.add
            ? BatchCategoryAction.keep
            : BatchCategoryAction.add;
      case BatchCategoryState.partial:
        if (current == BatchCategoryAction.keep) {
          next = BatchCategoryAction.add;
        } else if (current == BatchCategoryAction.add) {
          next = BatchCategoryAction.remove;
        } else {
          next = BatchCategoryAction.keep;
        }
    }
    setState(() {
      if (next == BatchCategoryAction.keep) {
        _pendingChanges.remove(entry.categoryId);
      } else {
        _pendingChanges[entry.categoryId] = next;
      }
    });
  }

  int get _deltaCount => _pendingChanges.values
      .where((BatchCategoryAction a) => a != BatchCategoryAction.keep)
      .length;

  Future<void> _createCategoryInline() async {
    final String dimLabel = _activeDimension == CategoryDimensions.genre
        ? '风格'
        : '人物与团体';
    final String? name = await showSuginaTextInputDialog(
      context,
      title: '新建$dimLabel分类',
      hintText: '输入分类名称',
      confirmLabel: '创建并选中',
    );
    if (name == null || !mounted) return;

    final AppServices services = ref.read(appServicesProvider);
    try {
      final CategoryRow created = await services.categoryService
          .createManualCategory(_activeDimension, name);
      await _loadPlan(preservePendingChanges: true);
      if (!mounted) return;
      setState(() {
        _pendingChanges[created.categoryId] = BatchCategoryAction.add;
      });
      showToast(ref, '已创建分类「${created.nameDisplay}」');
    } on CategoryNameConflictException catch (e) {
      showToast(ref, '分类「${e.nameDisplay}」已存在');
    } on CategoryValidationException catch (e) {
      showToast(ref, e.message);
    } catch (e) {
      showToast(ref, '创建分类失败：$e');
    }
  }

  Future<void> _commit() async {
    final BatchCategoryEditPlan? plan = _plan;
    if (plan == null || plan.isEmpty || _submitting) return;

    final Map<String, BatchCategoryAction> deltaOnly =
        <String, BatchCategoryAction>{
      for (final MapEntry<String, BatchCategoryAction> e
          in _pendingChanges.entries)
        if (e.value != BatchCategoryAction.keep) e.key: e.value,
    };

    if (deltaOnly.isEmpty) {
      Navigator.of(context).pop();
      return;
    }

    setState(() {
      _submitting = true;
    });

    final AppServices services = ref.read(appServicesProvider);
    try {
      final BatchCategoryCommitResult result = await services.categoryService
          .commitBatchCategoryEdit(plan, deltaOnly);
      if (!mounted) return;
      showToast(
        ref,
        '已更新 ${result.targetTrackCount} 首曲目的分类'
        '（新增 ${result.addedLinksCount}，移除 ${result.removedLinksCount}）',
      );
      Navigator.of(context).pop(result);
    } on TargetDriftException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
      });
      await showSuginaConfirmDialog(
        context,
        title: '分类状态已变化',
        message: '${e.message}\n\n请刷新最新归属状态后重新确认。',
        cancelLabel: '关闭',
        confirmLabel: '刷新预览',
      );
      if (mounted) {
        await _loadPlan();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
      });
      showToast(ref, '保存分类失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final BatchCategoryEditPlan? plan = _plan;
    final String lowerQuery = _searchQuery.trim().toLowerCase();

    final List<BatchCategoryEntry> visibleEntries = (plan?.entries ??
            const <BatchCategoryEntry>[])
        .where((BatchCategoryEntry entry) {
          if (entry.category.dimension != _activeDimension) return false;
          if (lowerQuery.isEmpty) return true;
          final String name = entry.category.nameDisplay.toLowerCase();
          final String role = (entry.category.roleHint ?? '').toLowerCase();
          return name.contains(lowerQuery) || role.contains(lowerQuery);
        })
        .toList(growable: false);

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          children: <Widget>[
            // Top bar
            Padding(
              padding: EdgeInsets.fromLTRB(8, safe.top + 6, 12, 8),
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
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '修改所属分类',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.subhead.copyWith(
                            color: colors.text,
                          ),
                        ),
                        if (plan != null)
                          Text(
                            widget.title != null && widget.title!.isNotEmpty
                                ? '${widget.title} · 共 ${plan.targetTrackIds.length} 首曲目'
                                : '已锁定 ${plan.targetTrackIds.length} 首曲目',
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
                  Semantics(
                    button: true,
                    label: '新建分类',
                    child: GestureDetector(
                      onTap: _createCategoryInline,
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.plus,
                            size: 20,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 24),
            // Search & Dimension tabs
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
              child: Column(
                children: <Widget>[
                  _SuginaInlineSearchBar(
                    controller: _searchController,
                    hintText: '搜索分类名称…',
                    onChanged: (String v) => setState(() => _searchQuery = v),
                  ),
                  const SizedBox(height: 10),
                  _DimensionSegmentBar(
                    activeDimension: _activeDimension,
                    onSelect: (String dim) =>
                        setState(() => _activeDimension = dim),
                  ),
                ],
              ),
            ),
            // List body
            Expanded(
              child: _loading
                  ? Center(
                      child: CircularProgressIndicator(
                        color: colors.tone,
                        strokeWidth: 2,
                      ),
                    )
                  : _loadError != null
                      ? SuginaEmptyState(
                          icon: FideluneIconId.warning,
                          title: '无法加载分类',
                          message: _loadError,
                          actionLabel: '重试',
                          onAction: _loadPlan,
                        )
                      : (plan == null || plan.isEmpty)
                          ? const SuginaEmptyState(
                              icon: FideluneIconId.category,
                              title: '没有可修改的有效曲目',
                              message: '目标曲目均已失效或不在当前曲库中。',
                            )
                          : visibleEntries.isEmpty
                              ? SuginaEmptyState(
                                  icon: FideluneIconId.category,
                                  title: _searchQuery.trim().isNotEmpty
                                      ? '未找到匹配分类'
                                      : '暂无分类',
                                  message: '点击下方按钮即可快速新建分类并归类。',
                                  actionLabel: '+ 新建分类',
                                  onAction: _createCategoryInline,
                                )
                              : ListView.separated(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    4,
                                    20,
                                    24,
                                  ),
                                  itemCount: visibleEntries.length,
                                  separatorBuilder: (_, _) => Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: colors.line,
                                  ),
                                  itemBuilder:
                                      (BuildContext context, int index) {
                                    final BatchCategoryEntry entry =
                                        visibleEntries[index];
                                    return _BatchCategoryTriStateRow(
                                      entry: entry,
                                      action: _actionFor(entry.categoryId),
                                      onTap: () => _cycleEntry(entry),
                                    );
                                  },
                                ),
            ),
            // Bottom sticky confirm bar
            Container(
              padding: EdgeInsets.fromLTRB(20, 12, 20, safe.bottom + 14),
              decoration: BoxDecoration(
                color: colors.glass,
                border: Border(
                  top: BorderSide(color: colors.line, width: 1),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _SuginaPrimaryActionButton(
                    label: _submitting
                        ? '正在保存…'
                        : (_deltaCount > 0
                            ? '确认保存（$_deltaCount 项变更 · ${plan?.targetTrackIds.length ?? 0} 首曲目）'
                            : '确认完成（无变更）'),
                    enabled: !_loading &&
                        !_submitting &&
                        plan != null &&
                        !plan.isEmpty,
                    onTap: _commit,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DimensionSegmentBar extends StatelessWidget {
  const _DimensionSegmentBar({
    required this.activeDimension,
    required this.onSelect,
  });

  final String activeDimension;
  final void Function(String dimension) onSelect;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.soft,
        borderRadius: const BorderRadius.all(Radius.circular(9)),
        border: Border.all(color: colors.line, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: <Widget>[
            _segTab(
              context,
              label: '人物与团体',
              selected: activeDimension == CategoryDimensions.personGroup,
              onTap: () => onSelect(CategoryDimensions.personGroup),
            ),
            _segTab(
              context,
              label: '风格',
              selected: activeDimension == CategoryDimensions.genre,
              onTap: () => onSelect(CategoryDimensions.genre),
            ),
          ],
        ),
      ),
    );
  }

  Widget _segTab(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final SuginaColors colors = context.sugina;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 36,
          decoration: BoxDecoration(
            color: selected ? colors.ink : Colors.transparent,
            borderRadius: const BorderRadius.all(Radius.circular(6)),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: SuginaTypography.body.copyWith(
              fontSize: 14,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? colors.ivory : colors.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _BatchCategoryTriStateRow extends StatelessWidget {
  const _BatchCategoryTriStateRow({
    required this.entry,
    required this.action,
    required this.onTap,
  });

  final BatchCategoryEntry entry;
  final BatchCategoryAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;

    final bool isChecked = action == BatchCategoryAction.add ||
        (action == BatchCategoryAction.keep &&
            entry.state == BatchCategoryState.all);
    final bool isIndeterminate = action == BatchCategoryAction.keep &&
        entry.state == BatchCategoryState.partial;

    String? deltaLabel;
    Color? deltaColor;
    if (action == BatchCategoryAction.add) {
      deltaLabel = '将全部归入';
      deltaColor = colors.tone;
    } else if (action == BatchCategoryAction.remove) {
      deltaLabel = '将全部移出';
      deltaColor = colors.danger;
    } else if (entry.state == BatchCategoryState.partial) {
      deltaLabel = '保持现状 (${entry.matchedTrackCount}/${entry.totalTargetCount})';
      deltaColor = colors.mut;
    }

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: <Widget>[
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: isChecked
                      ? colors.ink
                      : (isIndeterminate ? colors.tint : Colors.transparent),
                  borderRadius: const BorderRadius.all(Radius.circular(5)),
                  border: Border.all(
                    color: isChecked
                        ? colors.ink
                        : (isIndeterminate ? colors.tone : colors.line),
                    width: 1.5,
                  ),
                ),
                alignment: Alignment.center,
                child: isChecked
                    ? FideluneIcon(
                        FideluneIconId.check,
                        size: 13,
                        color: colors.ivory,
                        strokeWidth: 2.0,
                      )
                    : (isIndeterminate
                        ? Container(
                            width: 10,
                            height: 2,
                            decoration: BoxDecoration(
                              color: colors.tone,
                              borderRadius: const BorderRadius.all(
                                Radius.circular(1),
                              ),
                            ),
                          )
                        : null),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      entry.category.nameDisplay,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.body.copyWith(
                        fontSize: 15.5,
                        color: colors.text,
                      ),
                    ),
                    if (entry.category.roleHint != null &&
                        entry.category.roleHint!.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        entry.category.roleHint!,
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
              if (deltaLabel != null) ...<Widget>[
                const SizedBox(width: 8),
                Text(
                  deltaLabel,
                  style: SuginaTypography.small.copyWith(
                    fontSize: 12,
                    fontWeight: action != BatchCategoryAction.keep
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: deltaColor,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-screen Audit-09 batch playlist selection page:
/// - Search bar + `+ 新建歌单` dialog
/// - Multi-select ordinary custom playlists ONLY (strictly excluding
///   `sys_favorites` and virtual `播放历史`)
/// - Unified atomic confirm button displaying exact track count.
class BatchPlaylistSelectionPage extends ConsumerStatefulWidget {
  const BatchPlaylistSelectionPage({
    required this.trackIds,
    super.key,
    this.contextTitle,
  });

  final List<String> trackIds;
  final String? contextTitle;

  @override
  ConsumerState<BatchPlaylistSelectionPage> createState() =>
      _BatchPlaylistSelectionPageState();
}

class _BatchPlaylistSelectionPageState
    extends ConsumerState<BatchPlaylistSelectionPage> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<String> _selectedExistingIds = <String>{};
  final List<String> _stagedNewNames = <String>[];
  final Set<String> _selectedNewNames = <String>{};
  bool _submitting = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  int get _totalSelectedTargets =>
      _selectedExistingIds.length + _selectedNewNames.length;

  Future<void> _openCreatePlaylistDialog(
    List<PlaylistSummary> existingPlaylists,
  ) async {
    final Set<String> existingNorms = <String>{
      for (final PlaylistSummary p in existingPlaylists)
        p.name.trim().toLowerCase(),
      for (final String n in _stagedNewNames) n.trim().toLowerCase(),
    };

    final String? createdName = await showSuginaTextInputDialog(
      context,
      title: '新建歌单',
      hintText: '输入歌单名称',
      confirmLabel: '新建并勾选',
      validator: (String value) {
        final String trimmed = value.trim();
        if (trimmed.isEmpty) return '歌单名称不能为空';
        if (trimmed == kSystemFavoritesDisplayName ||
            trimmed == kVirtualPlayHistoryDisplayName) {
          return '不能使用系统保留名称「$trimmed」';
        }
        if (existingNorms.contains(trimmed.toLowerCase())) {
          return '已存在同名歌单「$trimmed」';
        }
        return null;
      },
    );
    if (createdName == null || !mounted) return;
    setState(() {
      _stagedNewNames.insert(0, createdName);
      _selectedNewNames.add(createdName);
    });
  }

  Future<void> _commit() async {
    if (_totalSelectedTargets == 0 || widget.trackIds.isEmpty || _submitting) {
      return;
    }
    setState(() {
      _submitting = true;
    });

    final AppServices services = ref.read(appServicesProvider);
    try {
      final BatchAddToPlaylistsResult result =
          await services.playlistService.addTracksToPlaylists(
        trackIds: widget.trackIds,
        playlistIds: _selectedExistingIds.toList(growable: false),
        createNewPlaylistNames: _stagedNewNames
            .where(_selectedNewNames.contains)
            .toList(growable: false),
      );
      if (!mounted) return;
      final String msg = result.totalSkippedCount > 0
          ? '已加入 ${result.totalAddedCount} 首（跳过 ${result.totalSkippedCount} 首重复）'
          : '已将 ${result.targetTrackCount} 首曲目加入歌单';
      showToast(ref, msg);
      Navigator.of(context).pop(result);
    } on TargetDriftException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
      });
      await showSuginaConfirmDialog(
        context,
        title: '歌单或曲目状态已变化',
        message: e.message,
        cancelLabel: '关闭',
        confirmLabel: '知道了',
      );
    } on PlaylistNameConflictException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
      });
      showToast(ref, '歌单「${e.name}」已存在，请更换名称');
    } on ProtectedPlaylistException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
      });
      showToast(ref, e.message);
    } on PlaylistValidationException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
      });
      showToast(ref, e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
      });
      showToast(ref, '加入歌单失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final AsyncValue<List<PlaylistSummary>> playlistsAsync =
        ref.watch(playlistsProvider);

    final List<PlaylistSummary> ordinaryPlaylists =
        (playlistsAsync.asData?.value ?? const <PlaylistSummary>[])
            .where(
              (PlaylistSummary p) =>
                  p.kind == PlaylistEntryKind.custom &&
                  !p.isSystem &&
                  !p.isVirtual &&
                  p.playlistId != kSystemFavoritesPlaylistId &&
                  p.playlistId != kVirtualPlayHistoryPlaylistId,
            )
            .toList(growable: false);

    final String lowerQuery = _searchQuery.trim().toLowerCase();
    final List<String> filteredStaged = _stagedNewNames
        .where(
          (String name) =>
              lowerQuery.isEmpty || name.toLowerCase().contains(lowerQuery),
        )
        .toList(growable: false);
    final List<PlaylistSummary> filteredExisting = ordinaryPlaylists
        .where(
          (PlaylistSummary p) =>
              lowerQuery.isEmpty || p.name.toLowerCase().contains(lowerQuery),
        )
        .toList(growable: false);

    final int trackCount = widget.trackIds.length;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          children: <Widget>[
            // Top bar
            Padding(
              padding: EdgeInsets.fromLTRB(8, safe.top + 6, 12, 8),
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
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '加入歌单',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.subhead.copyWith(
                            color: colors.text,
                          ),
                        ),
                        Text(
                          widget.contextTitle != null &&
                                  widget.contextTitle!.isNotEmpty
                              ? '${widget.contextTitle} · 共 $trackCount 首曲目'
                              : '共 $trackCount 首曲目',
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
            // Search bar & + 新建歌单 button
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
              child: Column(
                children: <Widget>[
                  _SuginaInlineSearchBar(
                    controller: _searchController,
                    hintText: '搜索自建歌单…',
                    onChanged: (String v) => setState(() => _searchQuery = v),
                  ),
                  const SizedBox(height: 10),
                  GestureDetector(
                    onTap: () => _openCreatePlaylistDialog(ordinaryPlaylists),
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        gradient: colors.cardstockGradient,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(9),
                        ),
                        border: Border.all(color: colors.line, width: 1),
                      ),
                      child: Row(
                        children: <Widget>[
                          FideluneIcon(
                            FideluneIconId.plus,
                            size: 18,
                            color: colors.tone,
                          ),
                          const SizedBox(width: 10),
                          Text(
                            '新建歌单',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: colors.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Playlist list
            Expanded(
              child: playlistsAsync.isLoading && ordinaryPlaylists.isEmpty
                  ? Center(
                      child: CircularProgressIndicator(
                        color: colors.tone,
                        strokeWidth: 2,
                      ),
                    )
                  : (filteredStaged.isEmpty && filteredExisting.isEmpty)
                      ? SuginaEmptyState(
                          icon: FideluneIconId.playlist,
                          title: _searchQuery.trim().isNotEmpty
                              ? '未找到匹配歌单'
                              : '还没有自建歌单',
                          message: '系统「收藏」与「播放历史」不参与批量加入，请先新建普通歌单。',
                          actionLabel: '+ 新建歌单',
                          onAction: () =>
                              _openCreatePlaylistDialog(ordinaryPlaylists),
                        )
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                          children: <Widget>[
                            for (final String stagedName
                                in filteredStaged) ...<Widget>[
                              _PlaylistSelectableRow(
                                name: stagedName,
                                subtitle: '新建歌单（确认后创建）',
                                coverSpec: const PlaylistCoverSpec.empty(),
                                isSelected:
                                    _selectedNewNames.contains(stagedName),
                                onTap: () {
                                  setState(() {
                                    if (!_selectedNewNames.remove(stagedName)) {
                                      _selectedNewNames.add(stagedName);
                                    }
                                  });
                                },
                              ),
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: colors.line,
                              ),
                            ],
                            for (int i = 0;
                                i < filteredExisting.length;
                                i++) ...<Widget>[
                              _PlaylistSelectableRow(
                                name: filteredExisting[i].name,
                                subtitle:
                                    '${filteredExisting[i].itemCount} 首曲目',
                                coverSpec: filteredExisting[i].coverSpec,
                                isSelected: _selectedExistingIds
                                    .contains(filteredExisting[i].playlistId),
                                onTap: () {
                                  final String pid =
                                      filteredExisting[i].playlistId;
                                  setState(() {
                                    if (!_selectedExistingIds.remove(pid)) {
                                      _selectedExistingIds.add(pid);
                                    }
                                  });
                                },
                              ),
                              if (i < filteredExisting.length - 1)
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.line,
                                ),
                            ],
                          ],
                        ),
            ),
            // Unified bottom confirm bar
            Container(
              padding: EdgeInsets.fromLTRB(20, 12, 20, safe.bottom + 14),
              decoration: BoxDecoration(
                color: colors.glass,
                border: Border(
                  top: BorderSide(color: colors.line, width: 1),
                ),
              ),
              child: _SuginaPrimaryActionButton(
                label: _submitting
                    ? '正在加入…'
                    : (_totalSelectedTargets > 0
                        ? '确认加入 $_totalSelectedTargets 个歌单（共 $trackCount 首）'
                        : '请选择目标歌单（共 $trackCount 首）'),
                enabled: !_submitting &&
                    _totalSelectedTargets > 0 &&
                    trackCount > 0,
                onTap: _commit,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlaylistSelectableRow extends StatelessWidget {
  const _PlaylistSelectableRow({
    required this.name,
    required this.subtitle,
    required this.coverSpec,
    required this.isSelected,
    required this.onTap,
  });

  final String name;
  final String subtitle;
  final PlaylistCoverSpec coverSpec;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 62),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: <Widget>[
              Container(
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
              ),
              const SizedBox(width: 12),
              PlaylistQuadArtwork(
                coverSpec: coverSpec,
                size: 44,
                borderRadius: const BorderRadius.all(
                  Radius.circular(SuginaRadii.miniCover),
                ),
                showShadow: false,
                useNightEmptySurface: false,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.body.copyWith(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w500,
                        color: colors.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
    );
  }
}

class _SuginaInlineSearchBar extends StatelessWidget {
  const _SuginaInlineSearchBar({
    required this.controller,
    required this.hintText,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.glass,
        borderRadius: const BorderRadius.all(Radius.circular(9)),
        border: Border.all(color: colors.line, width: 1),
      ),
      child: Row(
        children: <Widget>[
          const SizedBox(width: 12),
          FideluneIcon(
            FideluneIconId.search,
            size: 17,
            color: colors.tone,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              style: SuginaTypography.body.copyWith(
                fontSize: 15,
                color: colors.text,
              ),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                hintText: hintText,
                hintStyle: SuginaTypography.body.copyWith(
                  fontSize: 15,
                  color: colors.mut,
                ),
              ),
            ),
          ),
          if (controller.text.isNotEmpty)
            GestureDetector(
              onTap: () {
                controller.clear();
                onChanged('');
              },
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                width: 36,
                height: 36,
                child: Center(
                  child: FideluneIcon(
                    FideluneIconId.close,
                    size: 16,
                    color: colors.mut,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SuginaPrimaryActionButton extends StatelessWidget {
  const _SuginaPrimaryActionButton({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Opacity(
      opacity: enabled ? 1.0 : SuginaMotion.disabledOpacity,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: 48,
            decoration: BoxDecoration(
              color: colors.ink,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.primaryBtn),
              ),
            ),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SuginaTypography.body.copyWith(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: colors.ivory,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

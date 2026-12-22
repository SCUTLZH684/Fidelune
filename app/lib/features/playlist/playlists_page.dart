import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../domain/backup/portable_backup_service.dart';
import '../../domain/identity/path_and_identity.dart';
import '../../domain/playback/playback_models.dart';
import '../../domain/playlists/playlist_service.dart';
import '../shared/artwork_widget.dart';
import '../shared/context_menus.dart';
import 'play_history_page.dart';
import 'playlist_detail_page.dart';

/// Playlists index page (`资料库 → 歌单`):
/// - Scene `SuginaPageScene.playlists` (sakura/crescent bottom wash)
/// - Fixed top 2 system rows (`收藏`, `播放历史`), non-deletable
/// - Custom playlists ordered by `created_at_ms DESC` with `P12 A` quad cover,
///   trailing `…` & long-press anchored menu (`重命名`, `导出歌单`, `删除歌单`)
class PlaylistsPage extends ConsumerStatefulWidget {
  const PlaylistsPage({
    super.key,
    this.onOpenAlbum,
  });

  final FutureOr<void> Function(String albumId)? onOpenAlbum;

  @override
  ConsumerState<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends ConsumerState<PlaylistsPage> {
  static const Color _nightStarGold = Color(0xFFEECE91);
  static const Color _nightTileBorder = Color(0x77DFBC7D);

  bool _exporting = false;

  String? _validatePlaylistName(
    String rawValue, {
    required List<PlaylistSummary> existingCustom,
    String? ignorePlaylistId,
  }) {
    final String trimmed = rawValue.trim();
    if (trimmed.isEmpty) {
      return '歌单名称不能为空';
    }
    final String norm = normalizeName(trimmed);
    if (norm.isEmpty) {
      return '歌单名称不能为空';
    }
    if (kReservedPlaylistNamesNorm.contains(norm) ||
        norm == normalizeName(kSystemFavoritesDisplayName) ||
        norm == normalizeName(kVirtualPlayHistoryDisplayName)) {
      return '「$trimmed」为系统保留名称，请更换其他名称';
    }
    for (final PlaylistSummary existing in existingCustom) {
      if (existing.playlistId == ignorePlaylistId) continue;
      if (normalizeName(existing.name) == norm) {
        return '歌单「${existing.name}」已存在';
      }
    }
    return null;
  }

  Future<void> _handleCreatePlaylist(
    List<PlaylistSummary> customPlaylists,
  ) async {
    final String? name = await showSuginaTextInputDialog(
      context,
      title: '新建歌单',
      hintText: '输入歌单名称',
      confirmLabel: '创建',
      validator: (String value) => _validatePlaylistName(
        value,
        existingCustom: customPlaylists,
      ),
    );
    if (name == null || !mounted) return;

    final AppServices services = ref.read(appServicesProvider);
    try {
      final created = await services.playlistService.createPlaylist(name);
      if (!mounted) return;
      showToast(ref, '已创建歌单「${created.name}」');
    } on PlaylistValidationException catch (e) {
      if (!mounted) return;
      showToast(ref, e.message);
    } on PlaylistNameConflictException catch (e) {
      if (!mounted) return;
      showToast(ref, '歌单「${e.name}」已存在');
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '创建歌单失败：$e');
    }
  }

  Future<void> _handleRenamePlaylist(
    PlaylistSummary playlist,
    List<PlaylistSummary> customPlaylists,
  ) async {
    final String? newName = await showSuginaTextInputDialog(
      context,
      title: '重命名歌单',
      initialValue: playlist.name,
      hintText: '输入新的歌单名称',
      confirmLabel: '保存',
      validator: (String value) => _validatePlaylistName(
        value,
        existingCustom: customPlaylists,
        ignorePlaylistId: playlist.playlistId,
      ),
    );
    if (newName == null || !mounted) return;
    if (newName.trim() == playlist.name.trim()) return;

    final AppServices services = ref.read(appServicesProvider);
    try {
      final updated = await services.playlistService.renamePlaylist(
        playlist.playlistId,
        newName,
      );
      if (!mounted) return;
      showToast(ref, '已重命名为「${updated.name}」');
    } on ProtectedPlaylistException catch (e) {
      if (!mounted) return;
      showToast(ref, e.message);
    } on PlaylistValidationException catch (e) {
      if (!mounted) return;
      showToast(ref, e.message);
    } on PlaylistNameConflictException catch (e) {
      if (!mounted) return;
      showToast(ref, '歌单「${e.name}」已存在');
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '重命名失败：$e');
    }
  }

  Future<void> _handleExportPlaylist(PlaylistSummary playlist) async {
    if (_exporting) {
      showToast(ref, '正在导出，请稍候');
      return;
    }
    setState(() => _exporting = true);
    final AppServices services = ref.read(appServicesProvider);
    try {
      final BackupExportResult result =
          await services.portableBackupService.exportBackup(
        scope: BackupExportScope.singlePlaylist,
        singlePlaylistId: playlist.playlistId,
      );
      if (!mounted) return;
      if (result.success) {
        showToast(ref, '已导出歌单「${playlist.name}」');
        return;
      }

      final String detailLower = (result.detail ?? '').toLowerCase();
      if (result.blockReason == BackupExportBlockReason.ioOrPickerFailure &&
          detailLower.contains('cancelled')) {
        return;
      }

      final String reasonMessage;
      switch (result.blockReason) {
        case BackupExportBlockReason.missingHashEvidence:
          reasonMessage = '部分曲目原件缺失且缺少可信校验摘要，暂时无法导出';
        case BackupExportBlockReason.concurrentRevisionDrift:
          reasonMessage = '导出期间文件状态发生变化，请稍后重试';
        case BackupExportBlockReason.fileGroupConsistencyError:
          reasonMessage = '歌单曲目文件引用存在冲突，无法导出';
        case BackupExportBlockReason.invalidScopeOrPlaylistNotFound:
          reasonMessage = '未找到可导出的自建歌单';
        case BackupExportBlockReason.unpromotedPendingAlbumFavorites:
          reasonMessage = '存在待确认的整张收藏记录，请先处理后再导出';
        case BackupExportBlockReason.ioOrPickerFailure:
        case BackupExportBlockReason.none:
          reasonMessage = result.detail?.isNotEmpty == true
              ? '导出歌单失败：${result.detail}'
              : '导出歌单失败，请稍后重试';
      }
      showToast(ref, reasonMessage);
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '导出歌单失败：$e');
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  Future<void> _handleDeletePlaylist(PlaylistSummary playlist) async {
    final bool? confirmed = await showSuginaConfirmDialog(
      context,
      title: '删除歌单「${playlist.name}」？',
      message: '仅删除该歌单及其曲目列表，不会影响曲库中的曲目、收藏或原始音频文件。',
      confirmLabel: '删除',
      isDestructive: true,
    );
    if (confirmed != true || !mounted) return;

    final AppServices services = ref.read(appServicesProvider);
    try {
      await services.playlistService.deletePlaylist(playlist.playlistId);
      if (!mounted) return;
      showToast(ref, '已删除歌单「${playlist.name}」');
    } on ProtectedPlaylistException catch (e) {
      if (!mounted) return;
      showToast(ref, e.message);
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '删除歌单失败：$e');
    }
  }

  Future<void> _openCustomPlaylistMenu(
    PlaylistSummary playlist,
    List<PlaylistSummary> customPlaylists,
    Rect anchorRect,
  ) async {
    await showSuginaAnchorMenu(
      context,
      anchorRect: anchorRect,
      items: <SuginaMenuItem>[
        SuginaMenuItem(
          icon: FideluneIconId.edit,
          label: '重命名',
          onTap: () => _handleRenamePlaylist(playlist, customPlaylists),
        ),
        SuginaMenuItem(
          icon: FideluneIconId.share,
          label: '导出歌单',
          onTap: () => _handleExportPlaylist(playlist),
        ),
        SuginaMenuItem(
          icon: FideluneIconId.trash,
          label: '删除歌单',
          isDestructive: true,
          onTap: () => _handleDeletePlaylist(playlist),
        ),
      ],
    );
  }

  void _openPlaylistDetail(String playlistId) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PlaylistDetailPage(
          playlistId: playlistId,
          onOpenAlbum: widget.onOpenAlbum,
        ),
      ),
    );
  }

  void _openPlayHistory() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PlayHistoryPage(
          onOpenAlbum: widget.onOpenAlbum,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final AsyncValue<List<PlaylistSummary>> playlistsAsync =
        ref.watch(playlistsProvider);
    final PlaybackUiState playbackState =
        ref.watch(playbackUiStateProvider).asData?.value ??
            ref.read(appServicesProvider).playbackController.currentState;
    final double bottomSafe = math.max(12.0, safe.bottom);
    final double bottomClearance =
        (playbackState.showMiniPlayer ? 109.0 : 52.0) + bottomSafe + 24.0;

    final List<PlaylistSummary> allPlaylists =
        playlistsAsync.asData?.value ?? const <PlaylistSummary>[];

    PlaylistSummary? favorites;
    PlaylistSummary? history;
    final List<PlaylistSummary> customPlaylists = <PlaylistSummary>[];

    for (final PlaylistSummary summary in allPlaylists) {
      switch (summary.kind) {
        case PlaylistEntryKind.systemFavorites:
          favorites = summary;
        case PlaylistEntryKind.virtualPlayHistory:
          history = summary;
        case PlaylistEntryKind.custom:
          customPlaylists.add(summary);
      }
    }

    // Ensure custom playlists strictly follow created_at_ms DESC.
    customPlaylists.sort((PlaylistSummary a, PlaylistSummary b) {
      final int cmp = b.createdAtMs.compareTo(a.createdAtMs);
      if (cmp != 0) return cmp;
      return a.playlistId.compareTo(b.playlistId);
    });

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.playlists,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // Top bar: Back | 歌单 | +
            Padding(
              padding: EdgeInsets.fromLTRB(8, safe.top + 6, 8, 8),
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
                      '歌单',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.subhead.copyWith(
                        color: colors.text,
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '新建歌单',
                    child: GestureDetector(
                      onTap: () => _handleCreatePlaylist(customPlaylists),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.plus,
                            size: 21,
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
            Expanded(
              child: playlistsAsync.when(
                loading: () => Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.tone,
                  ),
                ),
                error: (Object error, StackTrace _) => Center(
                  child: SuginaEmptyState(
                    icon: FideluneIconId.warning,
                    title: '无法加载歌单',
                    message: '$error',
                    actionLabel: '重试',
                    onAction: () => ref.invalidate(playlistsProvider),
                  ),
                ),
                data: (_) => ListView(
                  padding: EdgeInsets.fromLTRB(16, 12, 16, bottomClearance),
                  children: <Widget>[
                    // Fixed top 2 system rows (non-deletable)
                    SuginaCardGroup(
                      margin: const EdgeInsets.only(top: 2, bottom: 18),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      children: <Widget>[
                        _SystemPlaylistRow(
                          title: kSystemFavoritesDisplayName,
                          subtitle: '${favorites?.itemCount ?? 0} 首',
                          leading: const SizedBox.square(
                            dimension: 56,
                            child: SuginaNightSurface(
                              borderRadius:
                                  BorderRadius.all(Radius.circular(6)),
                              borderColor: _nightTileBorder,
                              borderWidth: 1,
                              child: Center(
                                child: FideluneIcon(
                                  FideluneIconId.star,
                                  size: 24,
                                  filled: true,
                                  color: _nightStarGold,
                                ),
                              ),
                            ),
                          ),
                          onTap: () =>
                              _openPlaylistDetail(kSystemFavoritesPlaylistId),
                        ),
                        _SystemPlaylistRow(
                          title: kVirtualPlayHistoryDisplayName,
                          subtitle: '${history?.itemCount ?? 0} 条记录',
                          leading: Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              gradient: colors.mistGradient(),
                              borderRadius:
                                  const BorderRadius.all(Radius.circular(6)),
                              border:
                                  Border.all(color: colors.thread, width: 1),
                            ),
                            alignment: Alignment.center,
                            child: FideluneIcon(
                              FideluneIconId.history,
                              size: 24,
                              color: colors.gold,
                            ),
                          ),
                          onTap: _openPlayHistory,
                        ),
                      ],
                    ),

                    // Custom playlists section header
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                      child: Row(
                        children: <Widget>[
                          Text(
                            '自建歌单',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: colors.tone,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${customPlaylists.length}',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 13,
                              color: colors.mut,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    if (customPlaylists.isEmpty)
                      SuginaEmptyState(
                        icon: FideluneIconId.playlist,
                        title: '还没有自建歌单',
                        message: '轻点右上角「+」创建专属歌单，按自己的心意整理曲目与顺序。',
                        actionLabel: '新建歌单',
                        onAction: () => _handleCreatePlaylist(customPlaylists),
                        showFeathersBackdrop: false,
                      )
                    else
                      SuginaCardGroup(
                        margin: const EdgeInsets.only(top: 2, bottom: 12),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        children: customPlaylists
                            .map(
                              (PlaylistSummary playlist) => _CustomPlaylistRow(
                                playlist: playlist,
                                onTap: () =>
                                    _openPlaylistDetail(playlist.playlistId),
                                onOpenMenu: (Rect anchor) =>
                                    _openCustomPlaylistMenu(
                                  playlist,
                                  customPlaylists,
                                  anchor,
                                ),
                              ),
                            )
                            .toList(growable: false),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SystemPlaylistRow extends StatelessWidget {
  const _SystemPlaylistRow({
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final Widget leading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: '$title，$subtitle',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 11),
          child: Row(
            children: <Widget>[
              leading,
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.cardTitle.copyWith(
                        fontSize: 17,
                        letterSpacing: 0.51,
                        height: 1.36,
                        color: colors.text,
                      ),
                    ),
                    const SizedBox(height: 3),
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
              FideluneIcon(
                FideluneIconId.right,
                size: 16,
                color: colors.gold.withValues(alpha: 0.73),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CustomPlaylistRow extends StatelessWidget {
  const _CustomPlaylistRow({
    required this.playlist,
    required this.onTap,
    required this.onOpenMenu,
  });

  final PlaylistSummary playlist;
  final VoidCallback onTap;
  final void Function(Rect anchorRect) onOpenMenu;

  void _triggerMenu(BuildContext anchorContext) {
    final RenderObject? ro = anchorContext.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      onOpenMenu(ro.localToGlobal(Offset.zero) & ro.size);
    } else {
      onOpenMenu(Rect.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final String subtitle = '${playlist.itemCount} 首';

    return Builder(
      builder: (BuildContext rowContext) {
        return Semantics(
          button: true,
          label: '${playlist.name}，$subtitle',
          child: GestureDetector(
            onTap: onTap,
            onLongPress: () => _triggerMenu(rowContext),
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                children: <Widget>[
                  PlaylistQuadArtwork(
                    coverSpec: playlist.coverSpec,
                    size: 56,
                    borderRadius: const BorderRadius.all(Radius.circular(6)),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          playlist.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.cardTitle.copyWith(
                            fontSize: 17,
                            letterSpacing: 0.51,
                            height: 1.36,
                            color: colors.text,
                          ),
                        ),
                        const SizedBox(height: 3),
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
                  Builder(
                    builder: (BuildContext btnContext) {
                      return Semantics(
                        button: true,
                        label: '歌单操作菜单',
                        child: GestureDetector(
                          onTap: () => _triggerMenu(btnContext),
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
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

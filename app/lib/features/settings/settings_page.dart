import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/search/search_service.dart';
import '../search/in_place_search_overlay.dart';
import 'settings_subpages.dart';

export 'settings_subpages.dart'
    show
        AboutFidelunePage,
        AppearanceSettingsPage,
        FideluneBuildInfo,
        FideluneSettingsRoutes,
        FilesStorageSettingsPage,
        GeneralSettingsPage,
        LibrarySettingsPage,
        PlaybackAudioSettingsPage;

/// Sugina V3.2 Settings root tab page (`SuginaPageScene.settings`).
///
/// - Uses `--petal` top mist with NO root header art (`showRootHeaderArt: false`).
/// - Hosts in-place Settings search (NO music scope selector, independent
///   10-item `settings` recent search bucket; tapping a hit pushes the matching
///   Settings subpage).
/// - Displays 3 [SuginaCardGroup] sections containing all 7 Settings entries:
///   1. 通用、播放与音频、资料库、文件与存储 (31px `--tint` icon badges)
///   2. 外观与交互、备份与迁移 (31px `--petal` bg + `--gold` icon badges)
///   3. 关于 Fidelune
/// - Subtle version footer (`Fidelune 1.0.0-beta.1`).
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({
    super.key,
    this.searchService,
    this.onOpenSubpage,
    this.onOpenCorrectionRecovery,
    this.onKeyboardOpenChanged,
    this.bottomReservedPadding = 112,
  });

  /// Optional override for isolated widget tests; defaults to `appServicesProvider`.
  final SearchService? searchService;

  /// Optional custom navigation callback when opening a settings subpage.
  final OpenSettingsSubpageCallback? onOpenSubpage;

  /// Optional shortcut into `资料库 → 更多 → 纠错与恢复` from Library settings.
  final VoidCallback? onOpenCorrectionRecovery;

  /// Optional callback notified when the in-place search keyboard opens/closes.
  final ValueChanged<bool>? onKeyboardOpenChanged;

  /// Bottom scroll clearance for the floating dock / mini-player.
  final double bottomReservedPadding;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  InPlaceSearchController? _searchController;
  SearchService? _boundSearchService;

  InPlaceSearchController _ensureSearchController(SearchService service) {
    if (_searchController != null && identical(_boundSearchService, service)) {
      return _searchController!;
    }
    _searchController?.removeListener(_onSearchChanged);
    _searchController?.dispose();
    _boundSearchService = service;
    _searchController = InPlaceSearchController(
      searchService: service,
      isSettingsSearch: true,
    )..addListener(_onSearchChanged);
    return _searchController!;
  }

  void _onSearchChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _searchController?.removeListener(_onSearchChanged);
    _searchController?.dispose();
    super.dispose();
  }

  void _openSubpage(
    String routeKey,
    SettingsGroupId group, {
    String? highlightItemId,
  }) {
    if (widget.onOpenSubpage != null) {
      widget.onOpenSubpage!(
        routeKey,
        group,
        highlightItemId: highlightItemId,
      );
      return;
    }
    unawaited(
      FideluneSettingsRoutes.openSettingsSubpage(
        context,
        routeKey,
        highlightItemId: highlightItemId,
        onOpenCorrectionRecovery: widget.onOpenCorrectionRecovery,
        bottomReservedPadding: widget.bottomReservedPadding,
      ),
    );
  }

  String _homeTabLabel(String key) {
    switch (key) {
      case 'discover':
        return '发现';
      case 'sources':
        return '音源';
      case 'library':
        return '资料库';
      case 'settings':
        return '设置';
      default:
        return '音源';
    }
  }

  String _themeModeLabel(String mode) {
    switch (mode) {
      case 'light':
        return '浅色';
      case 'dark':
        return '深色';
      case 'system':
      default:
        return '跟随系统';
    }
  }

  @override
  Widget build(BuildContext context) {
    final SearchService searchService =
        widget.searchService ?? ref.watch(appServicesProvider).searchService;
    final InPlaceSearchController searchController =
        _ensureSearchController(searchService);

    if (searchController.isActive) {
      return InPlaceSearchView(
        controller: searchController,
        searchService: searchService,
        onOpenSettingsSubpage: (
          String routeKey,
          SettingsGroupId group, {
          String? highlightItemId,
        }) {
          _openSubpage(routeKey, group, highlightItemId: highlightItemId);
        },
        onKeyboardOpenChanged: widget.onKeyboardOpenChanged,
        bottomReservedPadding: widget.bottomReservedPadding,
      );
    }

    final SuginaColors colors = context.sugina;
    final Size viewport = MediaQuery.sizeOf(context);
    final double topInset = MediaQuery.paddingOf(context).top;
    final AppSettingsSnapshot settings =
        ref.watch(appSettingsProvider).asData?.value ??
            const AppSettingsSnapshot();

    return SuginaPageCanvas(
      scene: SuginaPageScene.settings,
      showRootHeaderArt: false,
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
                  '设置',
                  style: SuginaTypography.rootTitleForHeight(viewport.height)
                      .copyWith(color: colors.text),
                ),
                const Spacer(),
                GestureDetector(
                  key: const Key('settings_search_button'),
                  onTap: () => searchController.open(),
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
                        semanticLabel: '搜索设置',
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
                18,
                14,
                18,
                widget.bottomReservedPadding,
              ),
              children: <Widget>[
                // Group 1: 通用、播放与音频、资料库、文件与存储 (--tint circular 31px badges)
                SuginaCardGroup(
                  margin: const EdgeInsets.only(top: 4, bottom: 16),
                  children: <Widget>[
                    _SettingsEntryRow(
                      key: const Key('settings_entry_general'),
                      icon: FideluneIconId.settings,
                      badgeBg: colors.tint,
                      iconColor: colors.tone,
                      title: '通用',
                      trailingText: _homeTabLabel(settings.defaultHomeTab),
                      onTap: () => _openSubpage(
                        FideluneSettingsRoutes.general,
                        SettingsGroupId.general,
                      ),
                    ),
                    _SettingsEntryRow(
                      key: const Key('settings_entry_playback_audio'),
                      icon: FideluneIconId.music,
                      badgeBg: colors.tint,
                      iconColor: colors.tone,
                      title: '播放与音频',
                      trailingText: settings.resumeToPosition ? '记忆秒数' : '从头定位',
                      onTap: () => _openSubpage(
                        FideluneSettingsRoutes.playbackAudio,
                        SettingsGroupId.playbackAudio,
                      ),
                    ),
                    _SettingsEntryRow(
                      key: const Key('settings_entry_library'),
                      icon: FideluneIconId.shelf,
                      badgeBg: colors.tint,
                      iconColor: colors.tone,
                      title: '资料库',
                      trailingText: '${settings.recoveryRetentionDays} 天',
                      onTap: () => _openSubpage(
                        FideluneSettingsRoutes.library,
                        SettingsGroupId.library,
                      ),
                    ),
                    _SettingsEntryRow(
                      key: const Key('settings_entry_files_storage'),
                      icon: FideluneIconId.folder,
                      badgeBg: colors.tint,
                      iconColor: colors.tone,
                      title: '文件与存储',
                      onTap: () => _openSubpage(
                        FideluneSettingsRoutes.filesStorage,
                        SettingsGroupId.filesStorage,
                      ),
                    ),
                  ],
                ),

                // Group 2: 外观与交互、备份与迁移 (--petal bg + --gold icon 31px badges)
                SuginaCardGroup(
                  margin: const EdgeInsets.only(bottom: 16),
                  children: <Widget>[
                    _SettingsEntryRow(
                      key: const Key('settings_entry_appearance'),
                      icon: FideluneIconId.moon,
                      badgeBg: colors.petal,
                      iconColor: colors.gold,
                      title: '外观与交互',
                      trailingText: _themeModeLabel(settings.themeMode),
                      onTap: () => _openSubpage(
                        FideluneSettingsRoutes.appearance,
                        SettingsGroupId.appearance,
                      ),
                    ),
                    _SettingsEntryRow(
                      key: const Key('settings_entry_backup_migration'),
                      icon: FideluneIconId.share,
                      badgeBg: colors.petal,
                      iconColor: colors.gold,
                      title: '备份与迁移',
                      onTap: () => _openSubpage(
                        FideluneSettingsRoutes.backupMigration,
                        SettingsGroupId.backupMigration,
                      ),
                    ),
                  ],
                ),

                // Group 3: 关于 Fidelune
                SuginaCardGroup(
                  margin: const EdgeInsets.only(bottom: 20),
                  children: <Widget>[
                    _SettingsEntryRow(
                      key: const Key('settings_entry_about'),
                      icon: FideluneIconId.info,
                      badgeBg: colors.tint,
                      iconColor: colors.tone,
                      title: '关于 Fidelune',
                      onTap: () => _openSubpage(
                        FideluneSettingsRoutes.about,
                        SettingsGroupId.about,
                      ),
                    ),
                  ],
                ),

                // Subtle version footer
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 12),
                  child: Text(
                    'Fidelune ${FideluneBuildInfo.version}',
                    textAlign: TextAlign.center,
                    style: SuginaTypography.small.copyWith(
                      fontSize: 12,
                      letterSpacing: 0.4,
                      color: colors.mut.withValues(alpha: 0.78),
                    ),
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

class _SettingsEntryRow extends StatelessWidget {
  const _SettingsEntryRow({
    required this.icon,
    required this.badgeBg,
    required this.iconColor,
    required this.title,
    required this.onTap,
    super.key,
    this.trailingText,
  });

  final FideluneIconId icon;
  final Color badgeBg;
  final Color iconColor;
  final String title;
  final String? trailingText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Semantics(
      button: true,
      label: trailingText == null ? title : '$title，$trailingText',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 54),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: Row(
              children: <Widget>[
                Container(
                  width: 31,
                  height: 31,
                  decoration: BoxDecoration(
                    color: badgeBg,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: FideluneIcon(
                    icon,
                    size: 16,
                    color: iconColor,
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15.5,
                      color: colors.text,
                    ),
                  ),
                ),
                if (trailingText != null &&
                    trailingText!.isNotEmpty) ...<Widget>[
                  const SizedBox(width: 8),
                  Text(
                    trailingText!,
                    style: SuginaTypography.small.copyWith(
                      fontSize: 13,
                      color: colors.mut,
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                FideluneIcon(
                  FideluneIconId.right,
                  size: 15,
                  color: colors.gold,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

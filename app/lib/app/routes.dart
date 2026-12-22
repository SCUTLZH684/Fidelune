import 'package:flutter/material.dart';

import 'theme/sugina_icons.dart';
import 'theme/sugina_surfaces.dart';
import 'theme/sugina_tokens.dart';

/// Fixed order of the 4 root bottom-navigation tabs (`UX_INTERACTION_SPEC.md`).
enum FideluneTab {
  discover(0, 'discover', '发现', FideluneIconId.discover),
  sources(1, 'sources', '音源', FideluneIconId.signal),
  library(2, 'library', '资料库', FideluneIconId.shelf),
  settings(3, 'settings', '设置', FideluneIconId.settings);

  const FideluneTab(this.tabIndex, this.settingKey, this.label, this.icon);

  final int tabIndex;
  final String settingKey;
  final String label;
  final FideluneIconId icon;

  static FideluneTab fromIndex(int index) {
    for (final FideluneTab tab in FideluneTab.values) {
      if (tab.tabIndex == index) {
        return tab;
      }
    }
    return FideluneTab.sources;
  }

  static FideluneTab fromSettingKey(String? key) {
    for (final FideluneTab tab in FideluneTab.values) {
      if (tab.settingKey == key) {
        return tab;
      }
    }
    return FideluneTab.sources;
  }
}

/// Canonical named route constants shared across Fidelune's 4 nested navigators.
abstract final class FideluneRoutes {
  static const String root = '/';
  static const String discover = '/discover';
  static const String sources = '/sources';
  static const String library = '/library';
  static const String settings = '/settings';
  static const String localMedia = '/sources/local';
  static const String folderBrowser = '/sources/folder';
  static const String scanDetails = '/sources/scan-details';
  static const String importGuide = '/sources/import-guide';
  static const String albumDetail = '/album';
  static const String albumInfo = '/album/info';
  static const String categoryBrowser = '/library/categories';
  static const String playlists = '/library/playlists';
  static const String playlistDetail = '/library/playlist';
  static const String recovery = '/library/recovery';
  static const String duplicates = '/library/duplicates';
  static const String trackInfo = '/track/info';
  static const String fileManagement = '/track/file-management';
  static const String assignCategories = '/track/assign-categories';
  static const String addToPlaylists = '/track/add-to-playlists';
  static const String settingsSubpage = '/settings/subpage';
  static const String backupRestore = '/settings/backup-restore';
}

/// Builder bundle injecting the 4 root tab views into `FideluneShell` so the
/// shell maintains zero circular imports with feature modules.
@immutable
class FideluneTabBuilders {
  const FideluneTabBuilders({
    this.discover,
    this.sources,
    this.library,
    this.settings,
  });

  final WidgetBuilder? discover;
  final WidgetBuilder? sources;
  final WidgetBuilder? library;
  final WidgetBuilder? settings;

  Widget buildTab(BuildContext context, FideluneTab tab) {
    switch (tab) {
      case FideluneTab.discover:
        return discover?.call(context) ??
            const _PlaceholderTabPage(
              tab: FideluneTab.discover,
              scene: SuginaPageScene.discover,
            );
      case FideluneTab.sources:
        return sources?.call(context) ??
            const _PlaceholderTabPage(
              tab: FideluneTab.sources,
              scene: SuginaPageScene.sources,
            );
      case FideluneTab.library:
        return library?.call(context) ??
            const _PlaceholderTabPage(
              tab: FideluneTab.library,
              scene: SuginaPageScene.library,
            );
      case FideluneTab.settings:
        return settings?.call(context) ??
            const _PlaceholderTabPage(
              tab: FideluneTab.settings,
              scene: SuginaPageScene.settings,
            );
    }
  }
}

/// Thin placeholder root tab used only when a feature module has not yet been
/// wired into [FideluneTabBuilders].
class _PlaceholderTabPage extends StatelessWidget {
  const _PlaceholderTabPage({
    required this.tab,
    required this.scene,
  });

  final FideluneTab tab;
  final SuginaPageScene scene;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double viewportHeight = MediaQuery.sizeOf(context).height;

    return SuginaPageCanvas(
      scene: scene,
      showRootHeaderArt: tab != FideluneTab.settings,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
              child: Text(
                tab.label,
                style: SuginaTypography.rootTitleForHeight(viewportHeight)
                    .copyWith(color: colors.text),
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 16, isRootHeader: true),
            Expanded(
              child: Center(
                child: SuginaEmptyState(
                  icon: tab.icon,
                  title: tab.label,
                  message: '内容即将就绪',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

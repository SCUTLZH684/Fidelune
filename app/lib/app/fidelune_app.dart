import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db/db_models.dart';
import '../domain/library/library_service.dart';
import '../features/album/album_detail_page.dart';
import '../features/categories/categories_page.dart';
import '../features/correction/correction_recovery_page.dart';
import '../features/discover/discover_page.dart';
import '../features/file_management/file_management_page.dart';
import '../features/info/read_only_info_pages.dart';
import '../features/library/library_page.dart';
import '../features/player/full_player_drawer.dart';
import '../features/playlist/playlist_detail_page.dart';
import '../features/playlist/playlists_page.dart';
import '../features/settings/settings_page.dart';
import '../features/shared/batch_selection_pages.dart';
import '../features/shared/context_menus.dart';
import '../features/sources/local_music_page.dart';
import '../features/sources/sources_page.dart';
import '../features/welcome/welcome_page.dart';
import 'fidelune_shell.dart';
import 'providers.dart';
import 'routes.dart';
import 'theme/sugina_surfaces.dart';
import 'theme/sugina_tokens.dart';

/// Root Fidelune Flutter application wiring:
/// - Sugina V3.2 Light & Dark themes driven by [themeModeProvider].
/// - Simplified Chinese (`zh_CN`) Material & Cupertino localization.
/// - First-launch Welcome gate (`app_settings.welcome_completed`) ->
///   [FideluneShell] starting on `default_home_tab` (initially Sources = index 1).
/// - Complete 4-tab navigation & cross-screen route wiring connecting Discover,
///   Sources/Local, Library/Albums/Categories/Playlists/Correction, Settings/Backup,
///   File Management, and Full-Screen Player actions.
class FideluneApp extends ConsumerStatefulWidget {
  const FideluneApp({
    super.key,
    this.tabBuilders,
    this.onOpenTrackMenu,
    this.playerNavigationHooks,
  });

  final FideluneTabBuilders? tabBuilders;
  final PlayerTrackMenuCallback? onOpenTrackMenu;
  final PlayerTrackNavigationHooks? playerNavigationHooks;

  @override
  ConsumerState<FideluneApp> createState() => _FideluneAppState();
}

class _FideluneAppState extends ConsumerState<FideluneApp>
    with WidgetsBindingObserver {
  bool _initialTabApplied = false;
  late final List<GlobalKey<NavigatorState>> _navigatorKeys =
      List<GlobalKey<NavigatorState>>.generate(
    4,
    (_) => GlobalKey<NavigatorState>(),
    growable: false,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref.read(appServicesProvider).playbackController.syncFromHostSnapshot(),
      );
    }
  }

  void _applyInitialHomeTabOnce(AppSettingsSnapshot settings) {
    if (_initialTabApplied) {
      return;
    }
    _initialTabApplied = true;
    final int homeIndex = mapHomeTabToIndex(settings.defaultHomeTab);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(currentTabProvider.notifier).setTab(homeIndex);
    });
  }

  NavigatorState? _activeNavigator() {
    final int idx = ref.read(currentTabProvider).clamp(0, 3);
    return _navigatorKeys[idx].currentState;
  }

  void _openFolderInSources(String folderRelPath) {
    final AppServices services = ref.read(appServicesProvider);
    ref.read(playerOpenProvider.notifier).close();
    ref.read(currentTabProvider.notifier).setTab(FideluneTab.sources.tabIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final NavigatorState? sourcesNav =
          _navigatorKeys[FideluneTab.sources.tabIndex].currentState;
      if (sourcesNav == null) return;
      sourcesNav.popUntil((Route<dynamic> route) => route.isFirst);
      unawaited(
        sourcesNav.push<void>(
          MaterialPageRoute<void>(
            builder: (BuildContext ctx) => LocalMusicPage(
              database: services.database,
              libraryService: services.libraryService,
              scanner: services.scanner,
              fileManagementService: services.fileManagementService,
              correctionService: services.correctionAndRecoveryService,
              playbackController: services.playbackController,
              initialFolderPath: folderRelPath,
              onOpenAlbum: (String albumId, AlbumEntryMode mode,
                  {String? categoryId}) {
                _pushAlbumDetail(
                  ctx,
                  albumId: albumId,
                  entryMode: mode,
                  categoryId: categoryId,
                );
              },
              onAlbumLongPress: (AlbumSummary summary, AlbumEntryMode mode) {
                _showAlbumMenu(ctx, summary, mode);
              },
            ),
          ),
        ),
      );
    });
  }

  void _pushAlbumDetail(
    BuildContext navContext, {
    required String albumId,
    required AlbumEntryMode entryMode,
    String? categoryId,
    String? categoryName,
  }) {
    unawaited(
      Navigator.of(navContext).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AlbumDetailPage(
            albumId: albumId,
            entryMode: entryMode,
            categoryId: categoryId,
            categoryName: categoryName,
            onOpenFolder: _openFolderInSources,
          ),
        ),
      ),
    );
  }

  void _pushCategoryDetail(
    BuildContext navContext, {
    required String dimension,
    required String categoryId,
    required String displayName,
  }) {
    unawaited(
      Navigator.of(navContext).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => CategoriesPage(
            initialDimension: dimension,
            initialCategoryId: categoryId,
            initialCategoryName: displayName,
            onOpenFolder: _openFolderInSources,
          ),
        ),
      ),
    );
  }

  void _pushPlaylistDetail(BuildContext navContext, String playlistId) {
    final AppServices services = ref.read(appServicesProvider);
    unawaited(
      Navigator.of(navContext).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext ctx) => PlaylistDetailPage(
            playlistId: playlistId,
            onOpenAlbum: (String albumId) {
              _pushAlbumDetail(
                ctx,
                albumId: albumId,
                entryMode: AlbumEntryMode.goToAlbum,
              );
            },
            onOpenFileManagement: (TrackWithFile track) {
              unawaited(
                Navigator.of(ctx).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => FileManagementPage(
                      database: services.database,
                      fileManagementService: services.fileManagementService,
                      correctionService: services.correctionAndRecoveryService,
                      libraryService: services.libraryService,
                      trackId: track.track.trackId,
                      fileId: track.file.fileId,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  void _showAlbumMenu(
    BuildContext navContext,
    AlbumSummary summary,
    AlbumEntryMode entryMode,
  ) {
    final Size screen = MediaQuery.sizeOf(navContext);
    final Rect anchorRect = Rect.fromCenter(
      center: Offset(screen.width * 0.5, screen.height * 0.42),
      width: 44,
      height: 44,
    );
    unawaited(
      showAlbumContextMenu(
        navContext,
        ref,
        albumSummary: summary,
        anchorRect: anchorRect,
        onOpenFolder: _openFolderInSources,
      ),
    );
  }

  FideluneTabBuilders _buildDefaultTabBuilders() {
    final AppServices services = ref.read(appServicesProvider);
    return FideluneTabBuilders(
      discover: (BuildContext ctx) => DiscoverPage(
        discoverService: services.discoverService,
        searchService: services.searchService,
        database: services.database,
        libraryService: services.libraryService,
        playbackController: services.playbackController,
        onOpenAlbum: (String albumId, AlbumEntryMode mode,
            {String? categoryId}) {
          _pushAlbumDetail(
            ctx,
            albumId: albumId,
            entryMode: mode,
            categoryId: categoryId,
          );
        },
        onOpenCategory: (String dim, String catId, String name) {
          _pushCategoryDetail(
            ctx,
            dimension: dim,
            categoryId: catId,
            displayName: name,
          );
        },
        onOpenPlaylist: (String playlistId) {
          _pushPlaylistDetail(ctx, playlistId);
        },
        onAlbumLongPress: (AlbumSummary summary, AlbumEntryMode mode) {
          _showAlbumMenu(ctx, summary, mode);
        },
      ),
      sources: (BuildContext ctx) => SourcesPage(
        database: services.database,
        searchService: services.searchService,
        libraryService: services.libraryService,
        scanner: services.scanner,
        fileManagementService: services.fileManagementService,
        correctionService: services.correctionAndRecoveryService,
        playbackController: services.playbackController,
        onOpenAlbum: (String albumId, AlbumEntryMode mode,
            {String? categoryId}) {
          _pushAlbumDetail(
            ctx,
            albumId: albumId,
            entryMode: mode,
            categoryId: categoryId,
          );
        },
        onOpenCategory: (String dim, String catId, String name) {
          _pushCategoryDetail(
            ctx,
            dimension: dim,
            categoryId: catId,
            displayName: name,
          );
        },
        onOpenPlaylist: (String playlistId) {
          _pushPlaylistDetail(ctx, playlistId);
        },
        onAlbumLongPress: (AlbumSummary summary, AlbumEntryMode mode) {
          _showAlbumMenu(ctx, summary, mode);
        },
      ),
      library: (BuildContext ctx) => LibraryPage(
        onOpenPlaylists: () {
          unawaited(
            Navigator.of(ctx).push<void>(
              MaterialPageRoute<void>(
                builder: (BuildContext innerCtx) => PlaylistsPage(
                  onOpenAlbum: (String albumId) {
                    _pushAlbumDetail(
                      innerCtx,
                      albumId: albumId,
                      entryMode: AlbumEntryMode.goToAlbum,
                    );
                  },
                ),
              ),
            ),
          );
        },
        onOpenPlaylist: (String playlistId) {
          _pushPlaylistDetail(ctx, playlistId);
        },
        onOpenAlbum: (String albumId, AlbumEntryMode mode,
            {String? categoryId}) {
          _pushAlbumDetail(
            ctx,
            albumId: albumId,
            entryMode: mode,
            categoryId: categoryId,
          );
        },
        onOpenCategory: (String dim, String catId, String name) {
          _pushCategoryDetail(
            ctx,
            dimension: dim,
            categoryId: catId,
            displayName: name,
          );
        },
        onOpenFolder: _openFolderInSources,
      ),
      settings: (BuildContext ctx) => SettingsPage(
        onOpenCorrectionRecovery: () {
          unawaited(
            Navigator.of(ctx).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const CorrectionRecoveryPage(),
              ),
            ),
          );
        },
      ),
    );
  }

  PlayerTrackNavigationHooks _buildDefaultPlayerHooks() {
    final AppServices services = ref.read(appServicesProvider);
    return PlayerTrackNavigationHooks(
      onGoToAlbum: (String albumId) {
        ref.read(playerOpenProvider.notifier).close();
        final NavigatorState? nav = _activeNavigator();
        if (nav == null) return;
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => AlbumDetailPage(
                albumId: albumId,
                entryMode: AlbumEntryMode.goToAlbum,
                onOpenFolder: _openFolderInSources,
              ),
            ),
          ),
        );
      },
      onOpenTrackInfo: (TrackWithFile track) {
        ref.read(playerOpenProvider.notifier).close();
        final NavigatorState? nav = _activeNavigator();
        if (nav == null) return;
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => TrackInfoPage(trackWithFile: track),
            ),
          ),
        );
      },
      onOpenFileManagement: (TrackWithFile track) {
        ref.read(playerOpenProvider.notifier).close();
        final NavigatorState? nav = _activeNavigator();
        if (nav == null) return;
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => FileManagementPage(
                database: services.database,
                fileManagementService: services.fileManagementService,
                correctionService: services.correctionAndRecoveryService,
                libraryService: services.libraryService,
                trackId: track.track.trackId,
                fileId: track.file.fileId,
              ),
            ),
          ),
        );
      },
      onAssignCategories: (TrackWithFile track) {
        ref.read(playerOpenProvider.notifier).close();
        final NavigatorState? nav = _activeNavigator();
        if (nav == null) return;
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => BatchCategorySelectionPage(
                trackIds: <String>[track.track.trackId],
                title: track.track.titleRaw,
              ),
            ),
          ),
        );
      },
      onAddToPlaylists: (TrackWithFile track) {
        ref.read(playerOpenProvider.notifier).close();
        final NavigatorState? nav = _activeNavigator();
        if (nav == null) return;
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => BatchPlaylistSelectionPage(
                trackIds: <String>[track.track.trackId],
                contextTitle: track.track.titleRaw,
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeMode themeMode = ref.watch(themeModeProvider);
    final AsyncValue<AppSettingsSnapshot> settingsAsync =
        ref.watch(appSettingsProvider);

    final AppSettingsSnapshot? resolvedSettings = settingsAsync.asData?.value;
    if (resolvedSettings != null) {
      _applyInitialHomeTabOnce(resolvedSettings);
    }

    final FideluneTabBuilders effectiveTabBuilders =
        widget.tabBuilders ?? _buildDefaultTabBuilders();
    final PlayerTrackNavigationHooks effectivePlayerHooks =
        widget.playerNavigationHooks ?? _buildDefaultPlayerHooks();

    return MaterialApp(
      title: 'Fidelune',
      debugShowCheckedModeBanner: false,
      theme: SuginaTheme.light(),
      darkTheme: SuginaTheme.dark(),
      themeMode: themeMode,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: settingsAsync.when(
        loading: () => const _BootstrapSplashView(),
        error: (Object _, StackTrace _) => FideluneShell(
          tabBuilders: effectiveTabBuilders,
          navigatorKeys: _navigatorKeys,
          onOpenTrackMenu: widget.onOpenTrackMenu,
          playerNavigationHooks: effectivePlayerHooks,
        ),
        data: (AppSettingsSnapshot settings) {
          if (!settings.welcomeCompleted) {
            return const WelcomePage();
          }
          return FideluneShell(
            tabBuilders: effectiveTabBuilders,
            navigatorKeys: _navigatorKeys,
            onOpenTrackMenu: widget.onOpenTrackMenu,
            playerNavigationHooks: effectivePlayerHooks,
          );
        },
      ),
    );
  }
}

class _BootstrapSplashView extends StatelessWidget {
  const _BootstrapSplashView();

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.welcome,
        showRootHeaderArt: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SuginaLunaMark(size: 56),
              const SizedBox(height: 12),
              Text(
                'Fidelune',
                style: SuginaTypography.brandWordmark.copyWith(
                  color: colors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

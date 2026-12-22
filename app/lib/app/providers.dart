import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/db/db_models.dart';
import '../data/db/fidelune_database.dart';
import '../data/db/fidelune_queries.dart';
import '../domain/backup/portable_backup_service.dart';
import '../domain/cache/artwork_cache_manager.dart';
import '../domain/categories/category_service.dart';
import '../domain/discover/discover_service.dart';
import '../domain/file_ops/file_management_service.dart';
import '../domain/library/correction_and_recovery_service.dart';
import '../domain/library/library_service.dart';
import '../domain/lyrics/lyrics_service.dart';
import '../domain/playback/playback_controller.dart';
import '../domain/playback/playback_models.dart';
import '../domain/playlists/playlist_service.dart';
import '../domain/scanner/full_hash_queue.dart';
import '../domain/scanner/incremental_scanner.dart';
import '../domain/scanner/scan_models.dart';
import '../domain/search/search_service.dart';
import '../platform/platform_factory.dart';
import '../platform/platform_models.dart';
import 'theme/sugina_tokens.dart';

/// Root dependency container owning Fidelune's initialized database, platform
/// gateways, and domain services.
class AppServices {
  AppServices._({
    required this.database,
    required this.platform,
    required this.layout,
    required this.fullHashQueue,
    required this.artworkCacheManager,
    required this.scanner,
    required this.playbackController,
    required this.libraryService,
    required this.correctionAndRecoveryService,
    required this.categoryService,
    required this.playlistService,
    required this.fileManagementService,
    required this.searchService,
    required this.discoverService,
    required this.lyricsService,
    required this.portableBackupService,
  });

  /// Creates an [AppServices] graph around an already opened [database] and
  /// [platform] bundle (useful for widget tests and custom bootstrap setups).
  factory AppServices.create({
    required FideluneDatabase database,
    required PlatformServices platform,
    SandboxLayoutInfo? layout,
  }) {
    final Directory? cacheDir =
        (layout != null && layout.artworkCachePath.isNotEmpty)
            ? Directory(layout.artworkCachePath)
            : null;

    final ArtworkCacheManager artworkCacheManager = ArtworkCacheManager(
      database: database,
      fileGateway: platform.sandbox,
      artworkCacheDir: cacheDir,
    );

    late final PlaybackController playbackController;
    late final FullHashQueue fullHashQueue;
    late final IncrementalScanner scanner;

    fullHashQueue = FullHashQueue(
      database: database,
      fileGateway: platform.sandbox,
      isPlayingProvider: () => playbackController.isPlaying,
      identitySession: layout?.identitySession,
      onRevisionMismatch: (_) {
        unawaited(scanner.triggerScan(ScanTrigger.dirDirtyHint));
      },
    );

    playbackController = PlaybackController(
      db: database,
      playbackGateway: platform.playback,
      onPlayingStateChanged: fullHashQueue.notifyPlaybackStateChanged,
      artworkPathResolver: (TrackWithFile track) =>
          _resolveNowPlayingArtworkPath(
            artworkCacheManager: artworkCacheManager,
            layout: layout,
            track: track,
          ),
    );

    scanner = IncrementalScanner(
      db: database,
      fileGateway: platform.sandbox,
      metadataProbeGateway: platform.metadata,
      fullHashQueue: fullHashQueue,
      isPlayingProvider: () => playbackController.isPlaying,
      identitySession: layout?.identitySession,
      initialLayout: layout,
    );

    final LibraryService libraryService = LibraryService(database);
    final CorrectionAndRecoveryService correctionAndRecoveryService =
        CorrectionAndRecoveryService(
      db: database,
      banCoordinator: playbackController,
      fileGateway: platform.sandbox,
    );
    final CategoryService categoryService = CategoryService(database);
    final PlaylistService playlistService = PlaylistService(database);
    final FileManagementService fileManagementService = FileManagementService(
      db: database,
      fileGateway: platform.sandbox,
    );
    final SearchService searchService = SearchService(database);
    final DiscoverService discoverService = DiscoverService(database);
    final LyricsService lyricsService = LyricsService(
      db: database,
      sandboxGateway: platform.sandbox,
      metadataProbeGateway: platform.metadata,
      initialLayout: layout,
    );
    final PortableBackupService portableBackupService = PortableBackupService(
      db: database,
      fileGateway: platform.sandbox,
    );

    return AppServices._(
      database: database,
      platform: platform,
      layout: layout,
      fullHashQueue: fullHashQueue,
      artworkCacheManager: artworkCacheManager,
      scanner: scanner,
      playbackController: playbackController,
      libraryService: libraryService,
      correctionAndRecoveryService: correctionAndRecoveryService,
      categoryService: categoryService,
      playlistService: playlistService,
      fileManagementService: fileManagementService,
      searchService: searchService,
      discoverService: discoverService,
      lyricsService: lyricsService,
      portableBackupService: portableBackupService,
    );
  }

  /// Full application startup sequence:
  /// 1. Sandbox layout initialization
  /// 2. Database open & migration verification
  /// 3. Pending filesystem journal reconciliation
  /// 4. Expired recovery record purge
  /// 5. Last playback session restoration (always paused)
  /// 6. Platform lifecycle & directory-watcher hooks
  /// 7. Coalesced initial scan when local music or existing index exists
  static Future<AppServices> bootstrap({
    PlatformServices? platformServices,
    FideluneDatabase? databaseOverride,
    bool triggerInitialScan = true,
  }) async {
    final PlatformServices platform =
        platformServices ?? PlatformServices.createDefault();
    final SandboxLayoutInfo layout =
        await platform.sandbox.initializeSandboxLayout();

    final FideluneDatabase database =
        databaseOverride ?? FideluneDatabase.openFile(File(layout.databasePath));
    await database.ensureInitialized();

    final AppServices services = AppServices.create(
      database: database,
      platform: platform,
      layout: layout,
    );

    await services.fileManagementService.reconcilePendingJournals();
    await services.database.purgeExpiredRecoveryRecords();
    await services.playbackController.restoreLastSession();
    await services._attachLifecycleHooks();

    if (triggerInitialScan && await services._shouldRunInitialScan()) {
      unawaited(services.scanner.triggerScan(ScanTrigger.appLaunch));
    }

    return services;
  }

  final FideluneDatabase database;
  final PlatformServices platform;
  final SandboxLayoutInfo? layout;
  final FullHashQueue fullHashQueue;
  final ArtworkCacheManager artworkCacheManager;
  final IncrementalScanner scanner;
  final PlaybackController playbackController;
  final LibraryService libraryService;
  final CorrectionAndRecoveryService correctionAndRecoveryService;
  final CategoryService categoryService;
  final PlaylistService playlistService;
  final FileManagementService fileManagementService;
  final SearchService searchService;
  final DiscoverService discoverService;
  final LyricsService lyricsService;
  final PortableBackupService portableBackupService;

  /// Short alias for [database].
  FideluneDatabase get db => database;

  StreamSubscription<void>? _foregroundSub;
  StreamSubscription<void>? _backgroundSub;
  StreamSubscription<String>? _drainExpiringSub;
  StreamSubscription<void>? _dirtyHintSub;
  StreamSubscription<bool>? _protectedDataSub;
  bool _disposed = false;

  Future<void> _attachLifecycleHooks() async {
    _foregroundSub = platform.lifecycle.onForegroundResumed.listen((_) {
      if (_disposed) return;
      fullHashQueue.resume();
      scanner.resumeFromBackground();
      unawaited(playbackController.syncFromHostSnapshot());
      unawaited(scanner.triggerScan(ScanTrigger.foregroundResume));
    });

    _backgroundSub = platform.lifecycle.onWillEnterBackground.listen((_) {
      if (_disposed) return;
      unawaited(_handleEnterBackground());
    });

    _drainExpiringSub =
        platform.lifecycle.onBackgroundDrainExpiring.listen((String taskId) {
      if (_disposed) return;
      fullHashQueue.pause();
      unawaited(scanner.pauseForBackground());
      unawaited(platform.lifecycle.endShortBackgroundDrain(taskId));
    });

    _dirtyHintSub = platform.lifecycle.onMusicDirDirtyHint.listen((_) {
      if (_disposed) return;
      unawaited(scanner.triggerScan(ScanTrigger.dirDirtyHint));
    });

    _protectedDataSub =
        platform.lifecycle.onProtectedDataAvailabilityChanged.listen(
      (bool available) {
        if (_disposed || !available) return;
        unawaited(_handleProtectedDataRestored());
      },
    );

    try {
      await platform.lifecycle.setMusicRootWatcherEnabled(true);
    } catch (_) {
      // Non-fatal on platforms or test harnesses without live fs watchers.
    }
  }

  Future<void> _handleEnterBackground() async {
    String? taskId;
    try {
      taskId =
          await platform.lifecycle.beginShortBackgroundDrain('fidelune_drain');
    } catch (_) {
      taskId = null;
    }
    try {
      fullHashQueue.pause();
      await scanner.pauseForBackground();
      if (!database.isClosed) {
        await database.checkpointPassive();
      }
    } catch (_) {
      // Best-effort background drain.
    } finally {
      if (taskId != null && taskId.isNotEmpty) {
        try {
          await platform.lifecycle.endShortBackgroundDrain(taskId);
        } catch (_) {}
      }
    }
  }

  Future<void> _handleProtectedDataRestored() async {
    try {
      await fileManagementService.reconcilePendingJournals();
      await scanner.triggerScan(ScanTrigger.foregroundResume);
    } catch (_) {
      // Non-fatal recovery retry.
    }
  }

  Future<bool> _shouldRunInitialScan() async {
    final String? musicRoot = layout?.musicRootPath;
    if (musicRoot != null && musicRoot.isNotEmpty) {
      try {
        final Directory musicDir = Directory(musicRoot);
        if (await musicDir.exists()) {
          final bool hasEntry = await musicDir.list(followLinks: false).any(
                (_) => true,
              );
          if (hasEntry) return true;
        }
      } catch (_) {}
    }

    try {
      final Map<String, Object?>? countRow =
          await database.selectSingleOrNullMap(
        'SELECT COUNT(*) AS cnt FROM physical_files '
        "WHERE source_type = 'local' AND status <> 'deleted_physical';",
      );
      final int existingCount = (countRow?['cnt'] as int?) ?? 0;
      return existingCount > 0;
    } catch (_) {
      return false;
    }
  }

  /// Resolves an absolute cached file path for a given [artworkSha256],
  /// generating the requested cache [bucket] on demand if [sourceRelativePath]
  /// is supplied.
  Future<String?> resolveArtworkFilePath({
    required String? artworkSha256,
    String? sourceRelativePath,
    ArtworkCacheBucket bucket = ArtworkCacheBucket.thumb512,
  }) async {
    if (artworkSha256 == null || artworkSha256.isEmpty) {
      return null;
    }

    String? cacheRootPath = layout?.artworkCachePath;
    if (cacheRootPath == null || cacheRootPath.isEmpty) {
      try {
        final SandboxLayoutInfo resolved =
            await platform.sandbox.initializeSandboxLayout();
        cacheRootPath = resolved.artworkCachePath;
      } catch (_) {
        cacheRootPath = null;
      }
    }

    final String cacheKey = ArtworkCacheManager.cacheKeyFor(
      bucket,
      artworkSha256,
    );
    final Map<String, Object?>? existingRow =
        await database.selectSingleOrNullMap(
      'SELECT rel_path FROM cache_entries WHERE cache_key = ?;',
      <Object?>[cacheKey],
    );
    if (existingRow != null && cacheRootPath != null && cacheRootPath.isNotEmpty) {
      final String relPath = (existingRow['rel_path'] as String?) ?? '';
      if (relPath.isNotEmpty) {
        final File candidate = File(
          p.joinAll(<String>[cacheRootPath, ...relPath.split('/')]),
        );
        if (await candidate.exists()) {
          unawaited(artworkCacheManager.touchEntry(cacheKey));
          return candidate.path;
        }
      }
    }

    String? effectiveSourceRelPath = sourceRelativePath;
    if (effectiveSourceRelPath == null || effectiveSourceRelPath.isEmpty) {
      effectiveSourceRelPath =
          await _findSourceRelPathForArtwork(artworkSha256);
    }
    if (effectiveSourceRelPath == null || effectiveSourceRelPath.isEmpty) {
      return null;
    }

    final CacheEntryRow? entry = await artworkCacheManager.getOrGenerateArtwork(
      sourceRelativePath: effectiveSourceRelPath,
      artworkSha256: artworkSha256,
      bucket: bucket,
    );
    if (entry == null || cacheRootPath == null || cacheRootPath.isEmpty) {
      return null;
    }

    final File file = File(
      p.joinAll(<String>[cacheRootPath, ...entry.relPath.split('/')]),
    );
    if (await file.exists()) {
      return file.path;
    }
    return null;
  }

  Future<String?> _findSourceRelPathForArtwork(String artworkSha256) async {
    final Map<String, Object?>? fileRow = await database.selectSingleOrNullMap(
      'SELECT pf.source_uri '
      'FROM physical_files pf '
      "WHERE pf.artwork_sha256 = ? AND pf.status = 'active' "
      'LIMIT 1;',
      <Object?>[artworkSha256],
    );
    if (fileRow != null) {
      final String? uri = fileRow['source_uri'] as String?;
      if (uri != null && uri.isNotEmpty) return uri;
    }

    final Map<String, Object?>? trackRow = await database.selectSingleOrNullMap(
      'SELECT pf.source_uri '
      'FROM tracks t '
      'JOIN physical_files pf ON pf.file_id = t.file_id '
      "WHERE t.artwork_sha256 = ? AND t.status = 'active' AND pf.status = 'active' "
      'LIMIT 1;',
      <Object?>[artworkSha256],
    );
    if (trackRow != null) {
      final String? uri = trackRow['source_uri'] as String?;
      if (uri != null && uri.isNotEmpty) return uri;
    }

    final Map<String, Object?>? albumRow = await database.selectSingleOrNullMap(
      'SELECT pf.source_uri '
      'FROM albums a '
      'JOIN album_tracks atx ON atx.album_id = a.album_id '
      'JOIN tracks t ON t.track_id = atx.track_id '
      'JOIN physical_files pf ON pf.file_id = t.file_id '
      "WHERE a.cover_artwork_sha256 = ? AND pf.status = 'active' "
      'LIMIT 1;',
      <Object?>[artworkSha256],
    );
    return albumRow?['source_uri'] as String?;
  }

  static Future<String?> _resolveNowPlayingArtworkPath({
    required ArtworkCacheManager artworkCacheManager,
    required SandboxLayoutInfo? layout,
    required TrackWithFile track,
  }) async {
    final String? sha = track.track.artworkSha256 ?? track.file.artworkSha256;
    if (sha == null || sha.isEmpty || track.file.sourceUri.isEmpty) {
      return null;
    }
    final CacheEntryRow? entry = await artworkCacheManager.getOrGenerateArtwork(
      sourceRelativePath: track.file.sourceUri,
      artworkSha256: sha,
      bucket: ArtworkCacheBucket.thumb512,
    );
    if (entry == null) return null;
    final String? cacheRoot = layout?.artworkCachePath;
    if (cacheRoot == null || cacheRoot.isEmpty) return entry.relPath;
    return p.joinAll(<String>[cacheRoot, ...entry.relPath.split('/')]);
  }

  /// Releases all lifecycle subscriptions, workers, controllers, platform
  /// gateways, and the SQLite connection cleanly.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    await _foregroundSub?.cancel();
    await _backgroundSub?.cancel();
    await _drainExpiringSub?.cancel();
    await _dirtyHintSub?.cancel();
    await _protectedDataSub?.cancel();
    _foregroundSub = null;
    _backgroundSub = null;
    _drainExpiringSub = null;
    _dirtyHintSub = null;
    _protectedDataSub = null;

    try {
      await platform.lifecycle.setMusicRootWatcherEnabled(false);
    } catch (_) {}

    await scanner.dispose();
    await fullHashQueue.dispose();
    await playbackController.dispose();
    await platform.dispose();
    if (!database.isClosed) {
      await database.close();
    }
  }
}

/// Maps persisted `app_settings.theme_mode` string to Flutter [ThemeMode].
ThemeMode mapThemeModeSetting(String? mode) {
  switch (mode) {
    case 'light':
      return ThemeMode.light;
    case 'dark':
      return ThemeMode.dark;
    case 'system':
    default:
      return ThemeMode.system;
  }
}

/// Maps persisted `app_settings.default_home_tab` string to bottom nav tab index.
int mapHomeTabToIndex(String? tab) {
  switch (tab) {
    case 'discover':
      return 0;
    case 'sources':
      return 1;
    case 'library':
      return 2;
    case 'settings':
      return 3;
    default:
      return 1;
  }
}

/// Immutable toast payload rendered by the root toast overlay (`SuginaToastBanner`).
@immutable
class SuginaToastMessage {
  const SuginaToastMessage({
    required this.text,
    required this.id,
    this.actionLabel,
    this.onAction,
    this.duration = SuginaMotion.toastDuration,
  });

  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Duration duration;
  final int id;
}

/// Root provider holding the initialized [AppServices] container.
///
/// Must be overridden at the top-level [ProviderScope] in both production and
/// widget tests.
final Provider<AppServices> appServicesProvider = Provider<AppServices>(
  (Ref ref) => throw UnimplementedError(
    'appServicesProvider must be overridden inside ProviderScope.',
  ),
);

/// Configurable welcome-page countdown duration in seconds (default 15 s).
///
/// Override to `0` or `1` in widget tests to skip waiting.
final Provider<int> welcomeCountdownSecondsProvider = Provider<int>(
  (Ref ref) => 15,
);

/// Reactive stream of persisted `app_settings` values.
final StreamProvider<AppSettingsSnapshot> appSettingsProvider =
    StreamProvider<AppSettingsSnapshot>((Ref ref) {
  final AppServices services = ref.watch(appServicesProvider);
  return services.database.watchSettingsSnapshot();
});

/// Effective Flutter [ThemeMode] derived from [appSettingsProvider].
final Provider<ThemeMode> themeModeProvider = Provider<ThemeMode>((Ref ref) {
  final AppSettingsSnapshot? settings =
      ref.watch(appSettingsProvider).asData?.value;
  return mapThemeModeSetting(settings?.themeMode);
});

/// Live playback state stream starting immediately with [PlaybackController.currentState].
final StreamProvider<PlaybackUiState> playbackUiStateProvider =
    StreamProvider<PlaybackUiState>((Ref ref) async* {
  final PlaybackController controller =
      ref.watch(appServicesProvider).playbackController;
  yield controller.currentState;
  yield* controller.stateStream;
});

/// Live incremental scanner progress stream starting with [IncrementalScanner.currentProgress].
final StreamProvider<ScanProgressState> scanProgressProvider =
    StreamProvider<ScanProgressState>((Ref ref) async* {
  final IncrementalScanner scanner = ref.watch(appServicesProvider).scanner;
  yield scanner.currentProgress;
  yield* scanner.progressStream;
});

/// Reactive P1 A Library Home albums projection.
final StreamProvider<List<AlbumSummary>> libraryHomeAlbumsProvider =
    StreamProvider<List<AlbumSummary>>((Ref ref) {
  final LibraryService library = ref.watch(appServicesProvider).libraryService;
  return library.watchLibraryHomeAlbums();
});

/// Reactive list of system Favorites, virtual Play History, and custom playlists.
final StreamProvider<List<PlaylistSummary>> playlistsProvider =
    StreamProvider<List<PlaylistSummary>>((Ref ref) {
  final PlaylistService playlists =
      ref.watch(appServicesProvider).playlistService;
  return playlists.watchPlaylists();
});

/// Local-DB Discover snapshot provider (re-invalidatable on pull-to-refresh or reshuffle).
final FutureProvider<DiscoverSnapshot> discoverSnapshotProvider =
    FutureProvider<DiscoverSnapshot>((Ref ref) {
  final DiscoverService discover =
      ref.watch(appServicesProvider).discoverService;
  return discover.loadSnapshot();
});

/// Active bottom-navigation tab index:
/// `0 = Discover`, `1 = Sources`, `2 = Library`, `3 = Settings`.
class CurrentTabNotifier extends Notifier<int> {
  @override
  int build() => 1;

  void setTab(int index) {
    final int clamped = index.clamp(0, 3);
    if (state != clamped) {
      state = clamped;
    }
  }
}

final NotifierProvider<CurrentTabNotifier, int> currentTabProvider =
    NotifierProvider<CurrentTabNotifier, int>(CurrentTabNotifier.new);

/// Controls whether the full-screen playback sheet is currently presented.
class PlayerOpenNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void open() => state = true;

  void close() => state = false;

  void setOpen(bool value) => state = value;
}

final NotifierProvider<PlayerOpenNotifier, bool> playerOpenProvider =
    NotifierProvider<PlayerOpenNotifier, bool>(PlayerOpenNotifier.new);

/// Tracks whether an in-place search input keyboard is active (used to hide the
/// bottom nav bar and mini-player while typing, restoring them on dismiss).
class SearchKeyboardOpenNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setOpen(bool value) {
    if (state != value) {
      state = value;
    }
  }
}

final NotifierProvider<SearchKeyboardOpenNotifier, bool>
    searchKeyboardOpenProvider =
    NotifierProvider<SearchKeyboardOpenNotifier, bool>(
  SearchKeyboardOpenNotifier.new,
);

/// Manages the single floating Sugina toast message and its auto-dismiss timer.
class ToastNotifier extends Notifier<SuginaToastMessage?> {
  int _nextId = 0;
  Timer? _dismissTimer;

  @override
  SuginaToastMessage? build() {
    ref.onDispose(() {
      _dismissTimer?.cancel();
      _dismissTimer = null;
    });
    return null;
  }

  /// Displays a floating Sugina toast banner and schedules auto-dismissal.
  void showToast(
    String text, {
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration,
  }) {
    _dismissTimer?.cancel();
    final int id = ++_nextId;
    final Duration effectiveDuration = duration ??
        (actionLabel != null
            ? SuginaMotion.undoToastDuration
            : SuginaMotion.toastDuration);

    state = SuginaToastMessage(
      text: text,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: effectiveDuration,
      id: id,
    );

    _dismissTimer = Timer(effectiveDuration, () {
      if (state?.id == id) {
        state = null;
      }
    });
  }

  /// Immediately dismisses any visible toast banner.
  void dismissToast() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    state = null;
  }
}

final NotifierProvider<ToastNotifier, SuginaToastMessage?> toastProvider =
    NotifierProvider<ToastNotifier, SuginaToastMessage?>(ToastNotifier.new);

/// Convenience helper for showing a floating Sugina toast from any [WidgetRef].
void showToast(
  WidgetRef ref,
  String text, {
  String? actionLabel,
  VoidCallback? onAction,
  Duration? duration,
}) {
  ref.read(toastProvider.notifier).showToast(
        text,
        actionLabel: actionLabel,
        onAction: onAction,
        duration: duration,
      );
}

/// Convenience helper for dismissing any visible Sugina toast from [WidgetRef].
void dismissToast(WidgetRef ref) {
  ref.read(toastProvider.notifier).dismissToast();
}

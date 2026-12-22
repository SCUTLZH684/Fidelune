import 'dart:convert';
import 'dart:math' as math;

import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/data/db/fidelune_queries.dart';
import 'package:fidelune/data/db/schema_v1_ddl.dart';
import 'package:fidelune/domain/categories/category_service.dart';
import 'package:fidelune/domain/identity/path_and_identity.dart';
import 'package:fidelune/domain/library/correction_and_recovery_service.dart';
import 'package:fidelune/domain/library/library_service.dart';
import 'package:fidelune/domain/playback/playback_controller.dart';
import 'package:fidelune/domain/playback/playback_models.dart';
import 'package:fidelune/domain/playlists/playlist_service.dart';
import 'package:fidelune/platform/local_desktop_gateways.dart';
import 'package:fidelune/platform/platform_models.dart';
import 'package:flutter_test/flutter_test.dart';

const int _kMsPerDay = 86400000;

class _TrackSeed {
  const _TrackSeed({
    required this.trackId,
    required this.fileId,
    required this.fileName,
    required this.title,
    this.artist = 'Artist',
    required this.trackNo,
    this.durationMs = 180000,
    this.codec = 'flac',
    this.isLossless = true,
    this.sampleRate = 44100,
    this.bitDepth = 16,
    this.audioBadge = AudioBadgeClassifier.badgeCd,
    this.fileSizeBytes = 1048576,
    this.quickContentHash,
    this.fullContentHash,
    this.isCueImage = false,
    this.isCueTrack = false,
    this.cueTrackNo = 0,
    this.startFrame = 0,
    this.endFrame,
    this.cueRelativePath,
    this.cueSha256,
    this.cueSizeBytes,
  });

  final String trackId;
  final String fileId;
  final String fileName;
  final String title;
  final String artist;
  final int trackNo;
  final int durationMs;
  final String codec;
  final bool isLossless;
  final int sampleRate;
  final int? bitDepth;
  final String audioBadge;
  final int fileSizeBytes;
  final String? quickContentHash;
  final String? fullContentHash;
  final bool isCueImage;
  final bool isCueTrack;
  final int cueTrackNo;
  final int startFrame;
  final int? endFrame;
  final String? cueRelativePath;
  final String? cueSha256;
  final int? cueSizeBytes;
}

Future<void> _seedNativeAlbum(
  FideluneDatabase db, {
  required String albumId,
  required String folderRelPath,
  required String title,
  String artist = 'Artist',
  String? coverSha,
  int addedAtMs = 1000,
  String albumStatus = 'active',
  String? originKeyOverride,
  required List<_TrackSeed> tracks,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    final badgeFlags = AudioBadgeClassifier.aggregateAlbumBadgeFlags(
      tracks.map((t) => t.audioBadge),
    );
    await tx.insert(
      '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, artist_display, cover_artwork_sha256,
  badge_flags, status, added_at_ms, updated_at_ms
)
VALUES (?, 'local', 'native', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);''',
      <Object?>[
        albumId,
        originKeyOverride ?? OriginKeyBuilder.nativeDir(folderRelPath, title),
        folderRelPath,
        title,
        title,
        artist,
        coverSha,
        badgeFlags,
        albumStatus,
        addedAtMs,
        addedAtMs,
      ],
    );

    final insertedFiles = <String>{};
    for (final t in tracks) {
      if (insertedFiles.add(t.fileId)) {
        final uri = folderRelPath.isEmpty
            ? t.fileName
            : '$folderRelPath/${t.fileName}';
        await tx.insert(
          '''
INSERT INTO physical_files(
  file_id, source_type, source_uri, file_size_bytes, mtime_ns,
  codec, is_lossless, is_dsd, sample_rate, bit_depth, channels, duration_ms,
  quick_hash_algo, quick_content_hash, full_content_hash, artwork_sha256,
  is_cue_image, cue_relative_path, cue_sha256, cue_size_bytes,
  status, created_at_ms, updated_at_ms
)
VALUES (?, 'local', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);''',
          <Object?>[
            t.fileId,
            uri,
            t.fileSizeBytes,
            1000000,
            t.codec,
            t.isLossless ? 1 : 0,
            0,
            t.sampleRate,
            t.bitDepth,
            2,
            t.durationMs,
            ContentHashing.quickHashAlgorithm,
            t.quickContentHash,
            t.fullContentHash,
            null,
            t.isCueImage ? 1 : 0,
            t.cueRelativePath,
            t.cueSha256,
            t.cueSizeBytes,
            'active',
            addedAtMs,
            addedAtMs,
          ],
        );
      }

      await tx.insert(
        '''
INSERT INTO tracks(
  track_id, file_id, native_album_id,
  is_cue_track, cue_track_no, start_frame, end_frame,
  title_raw, artist_raw, album_raw,
  disc_number, track_number, duration_ms, audio_badge, artwork_sha256,
  status, added_at_ms, updated_at_ms
)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);''',
        <Object?>[
          t.trackId,
          t.fileId,
          albumId,
          t.isCueTrack ? 1 : 0,
          t.cueTrackNo,
          t.startFrame,
          t.endFrame,
          t.title,
          t.artist,
          title,
          1,
          t.trackNo,
          t.durationMs,
          t.audioBadge,
          null,
          'active',
          addedAtMs,
          addedAtMs,
        ],
      );
    }
  });
}

/// Yields to let broadcast [StreamController] control/fact events enter
/// [PlaybackController]'s serial queues, then drains both queues until idle.
Future<void> _settle(PlaybackController controller) async {
  for (var i = 0; i < 3; i++) {
    await Future<void>.delayed(Duration.zero);
    await controller.drainQueues();
  }
}

/// Spy subclass of [FakePlaybackGateway] that runs an assertion callback
/// synchronously inside [ackFact] to prove DB commits happen BEFORE acking.
class _SpyPlaybackGateway extends FakePlaybackGateway {
  _SpyPlaybackGateway({
    super.autoConfirmRenderOnPlay,
    super.clockMs,
    this.onAckFact,
  });

  final Future<void> Function(String token, PlaybackFactKind kind)? onAckFact;
  final List<({String token, PlaybackFactKind kind})> ackOrder = [];

  @override
  Future<void> ackFact({
    required String token,
    required PlaybackFactKind kind,
  }) async {
    ackOrder.add((token: token, kind: kind));
    if (onAckFact != null) {
      await onAckFact!(token, kind);
    }
    await super.ackFact(token: token, kind: kind);
  }
}

void main() {
  // ===========================================================================
  // 1. M3.4 Library Home (P1 A) & Album Detail View Coupling
  // ===========================================================================
  group('M3.4 Library Home (P1 A) & Album Detail View Coupling', () {
    late FideluneDatabase db;
    late LibraryService libraryService;
    late CategoryService categoryService;
    late FakePlaybackGateway gateway;
    late PlaybackController controller;

    setUp(() async {
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      libraryService = LibraryService(db);
      categoryService = CategoryService(db);
      gateway = FakePlaybackGateway(
        autoConfirmRenderOnPlay: true,
        clockMs: () => 50000,
      );
      controller = PlaybackController(
        db: db,
        playbackGateway: gateway,
        nowMsProvider: () => 50000,
      );

      await _seedNativeAlbum(
        db,
        albumId: 'alb-a',
        folderRelPath: 'Classical/AlbumA',
        title: 'Goldberg Variations',
        artist: 'Glenn Gould',
        addedAtMs: 1000,
        tracks: const [
          _TrackSeed(
            trackId: 't-a1',
            fileId: 'f-a1',
            fileName: '01.flac',
            title: 'Aria',
            artist: 'Glenn Gould',
            trackNo: 1,
            durationMs: 180000,
            sampleRate: 44100,
            bitDepth: 16,
            audioBadge: AudioBadgeClassifier.badgeCd,
          ),
          _TrackSeed(
            trackId: 't-a2',
            fileId: 'f-a2',
            fileName: '02.flac',
            title: 'Variation 1',
            artist: 'Glenn Gould',
            trackNo: 2,
            durationMs: 120000,
            sampleRate: 96000,
            bitDepth: 24,
            audioBadge: AudioBadgeClassifier.badgeHiRes,
          ),
          _TrackSeed(
            trackId: 't-a3',
            fileId: 'f-a3',
            fileName: '03.mp3',
            title: 'Variation 2',
            artist: 'Glenn Gould',
            trackNo: 3,
            durationMs: 90000,
            codec: 'mp3',
            isLossless: false,
            sampleRate: 44100,
            bitDepth: null,
            audioBadge: AudioBadgeClassifier.badgeNone,
          ),
        ],
      );

      await _seedNativeAlbum(
        db,
        albumId: 'alb-b',
        folderRelPath: 'Jazz/AlbumB',
        title: 'Kind of Blue',
        artist: 'Miles Davis',
        addedAtMs: 2000,
        tracks: const [
          _TrackSeed(
            trackId: 't-b1',
            fileId: 'f-b1',
            fileName: '01.flac',
            title: 'So What',
            artist: 'Miles Davis',
            trackNo: 1,
            durationMs: 200000,
          ),
          _TrackSeed(
            trackId: 't-b2',
            fileId: 'f-b2',
            fileName: '02.flac',
            title: 'Freddie Freeloader',
            artist: 'Miles Davis',
            trackNo: 2,
            durationMs: 210000,
          ),
        ],
      );
    });

    tearDown(() async {
      await controller.dispose();
      await gateway.dispose();
      await db.close();
    });

    test(
      'play-only album writes play_history & has_ever_played=1 but does NOT enter Library Home',
      () async {
        final started = await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-a',
          title: 'Goldberg Variations',
          trackIds: const ['t-a1', 't-a2', 't-a3'],
          startIndex: 0,
        );
        expect(started, isTrue);
        await _settle(controller);

        // Play history and track stats MUST be recorded.
        final history = await db.getPlayHistory();
        expect(history.length, 1);
        expect(history.first.trackId, 't-a1');

        final trackRow = await db.selectSingleOrNullMap(
          'SELECT has_ever_played, play_count FROM tracks WHERE track_id = ?;',
          const ['t-a1'],
        );
        expect(trackRow?['has_ever_played'], 1);
        expect(trackRow?['play_count'], 1);

        // P1 A: playing without favoriting MUST NOT enter Library Home.
        final homeAlbums = await libraryService.getLibraryHomeAlbums();
        expect(homeAlbums, isEmpty);
      },
    );

    test(
      'favoriting single track orders Library Home by effective favorite timestamp DESC, folds detail view, and toggling full view does NOT rebuild playback context',
      () async {
        // Favorite whole alb-a at 1000, single track t-b1 at 2000 -> [alb-b, alb-a].
        await libraryService.toggleAlbumFavorite('alb-a', nowMs: 1000);
        await libraryService.toggleTrackFavorite('t-b1', nowMs: 2000);

        var home = await libraryService.getLibraryHomeAlbums();
        expect(home.map((a) => a.album.albumId).toList(), ['alb-b', 'alb-a']);
        expect(home.map((a) => a.effectiveFavMs).toList(), [2000, 1000]);

        // Favorite single track t-a1 at 3000 -> alb-a rises to top [alb-a, alb-b].
        await libraryService.toggleTrackFavorite('t-a1', nowMs: 3000);
        home = await libraryService.getLibraryHomeAlbums();
        expect(home.map((a) => a.album.albumId).toList(), ['alb-a', 'alb-b']);
        expect(home.map((a) => a.effectiveFavMs).toList(), [3000, 2000]);

        // Opening alb-a from Library Home folds to favorited tracks only.
        final folded = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
        );
        expect(folded, isNotNull);
        expect(folded!.isFavoritesFolded, isTrue);
        expect(folded.displayedTrackIds, ['t-a1']);
        expect(folded.totalAlbumTrackCount, 3);
        expect(folded.favoritedTrackCount, 1);
        expect(folded.contextSourceKind, 'album_favorites');
        expect(folded.canExpandToFull, isTrue);

        // Start playback from the folded view.
        final started = await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFavorites,
          sourceId: 'alb-a',
          title: folded.album.titleDisplay,
          trackIds: folded.displayedTrackIds,
          startIndex: 0,
        );
        expect(started, isTrue);
        await _settle(controller);

        final seqBeforeToggle = controller.activeLoadSeq;
        final tokenBeforeToggle = controller.activePlaybackToken;

        // Toggle album detail to full album view -> MUST NOT rebuild active playback context!
        final expanded = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
          forceFullView: true,
          currentPlayingTrackId: controller.currentState.currentTrack?.track.trackId,
        );
        expect(expanded, isNotNull);
        expect(expanded!.isFavoritesFolded, isFalse);
        expect(expanded.displayedTrackIds, ['t-a1', 't-a2', 't-a3']);
        expect(expanded.contextSourceKind, 'album_full');
        expect(expanded.canCollapseToFavorites, isTrue);
        expect(expanded.locateCurrentTrackState, LocateCurrentTrackState.visible);

        // Verify PlaybackController and persisted DB context are completely unchanged.
        expect(controller.activeLoadSeq, seqBeforeToggle);
        expect(controller.activePlaybackToken, tokenBeforeToggle);
        expect(
          controller.currentState.contextSourceKind,
          ContextSourceKind.albumFavorites,
        );
        expect(
          controller.currentState.contextItems.map((e) => e.trackId).toList(),
          ['t-a1'],
        );
        final ctxRows = await db.selectMaps(
          'SELECT track_id FROM playback_context_items ORDER BY position ASC;',
        );
        expect(ctxRows.map((r) => r['track_id']).toList(), ['t-a1']);

        // Also check hiddenByFavoritesFold locate state when playing a non-favorited track.
        final hiddenFolded = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
          currentPlayingTrackId: 't-a2',
        );
        expect(
          hiddenFolded!.locateCurrentTrackState,
          LocateCurrentTrackState.hiddenByFavoritesFold,
        );
      },
    );

    test(
      'canceling last single-track favorite: whole-album-favorited switches to full view & stays on Home; non-whole-favorited leaves Home',
      () async {
        // Case A: alb-a has whole-album favorite + single track t-a1 favorite.
        await libraryService.toggleAlbumFavorite('alb-a', nowMs: 1000);
        await libraryService.toggleTrackFavorite('t-a1', nowMs: 2000);

        // Case B: alb-b has ONLY single track t-b1 favorite (no whole-album favorite).
        await libraryService.toggleTrackFavorite('t-b1', nowMs: 2500);

        final detailBefore = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
        );
        expect(detailBefore!.isFavoritesFolded, isTrue);
        expect(detailBefore.displayedTrackIds, ['t-a1']);

        // Cancel last single-track favorite on alb-a.
        await libraryService.toggleTrackFavorite('t-a1', nowMs: 3000);
        final detailAfterA = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
        );
        expect(detailAfterA!.isAlbumFavorited, isTrue);
        expect(detailAfterA.favoritedTrackCount, 0);
        expect(detailAfterA.isFavoritesFolded, isFalse);
        expect(detailAfterA.displayedTrackIds, ['t-a1', 't-a2', 't-a3']);
        expect(detailAfterA.contextSourceKind, 'album_full');

        // alb-a stays on Library Home.
        var home = await libraryService.getLibraryHomeAlbums();
        expect(home.map((a) => a.album.albumId).toList(), ['alb-b', 'alb-a']);

        // Cancel last single-track favorite on alb-b (not whole-album favorited).
        await libraryService.toggleTrackFavorite('t-b1', nowMs: 4000);
        home = await libraryService.getLibraryHomeAlbums();
        expect(home.map((a) => a.album.albumId).toList(), ['alb-a']);
      },
    );

    test(
      'canceling whole-album favorite keeps independent single-track favorites',
      () async {
        await libraryService.toggleAlbumFavorite('alb-a', nowMs: 1000);
        await libraryService.toggleTrackFavorite('t-a1', nowMs: 2000);
        await libraryService.toggleTrackFavorite('t-a2', nowMs: 2500);

        // Cancel whole-album favorite only.
        final res = await libraryService.toggleAlbumFavorite('alb-a', nowMs: 3000);
        expect(res.isFavorited, isFalse);

        // Independent single-track favorites remain intact, keeping alb-a on Home.
        final home = await libraryService.getLibraryHomeAlbums();
        expect(home.length, 1);
        expect(home.first.album.albumId, 'alb-a');
        expect(home.first.isAlbumFavorited, isFalse);
        expect(home.first.favoritedTrackCount, 2);

        final detail = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
        );
        expect(detail!.isAlbumFavorited, isFalse);
        expect(detail.isFavoritesFolded, isTrue);
        expect(detail.displayedTrackIds, ['t-a1', 't-a2']);
      },
    );

    test(
      'P7 A displayed badge aggregation updates dynamically across folded, full, and category views',
      () async {
        // alb-a tracks: t-a1 (cd), t-a2 (hi_res), t-a3 (none).
        await libraryService.toggleTrackFavorite('t-a1', nowMs: 1000);

        // 1. Library Home folded view -> only t-a1 -> CD only.
        final folded = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
        );
        expect(folded!.hasDisplayedCdBadge, isTrue);
        expect(folded.hasDisplayedHiResBadge, isFalse);
        expect(folded.displayedBadgeFlags, AudioBadgeClassifier.flagCd);

        // 2. Full album view -> t-a1 + t-a2 + t-a3 -> CD + Hi-Res.
        final full = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.libraryHome,
          forceFullView: true,
        );
        expect(full!.hasDisplayedCdBadge, isTrue);
        expect(full.hasDisplayedHiResBadge, isTrue);
        expect(full.displayedBadgeFlags, AudioBadgeClassifier.flagBoth);

        // 3. Category view matching ONLY t-a2 -> Hi-Res only.
        final catHiRes = await categoryService.createManualCategory(
          CategoryDimensions.genre,
          'Hi-Res Showcase',
          nowMs: 1500,
        );
        final planHiRes = await categoryService.prepareBatchCategoryEdit(['t-a2']);
        await categoryService.commitBatchCategoryEdit(
          planHiRes,
          {catHiRes.categoryId: BatchCategoryAction.add},
          nowMs: 1600,
        );

        final catHiResView = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.category,
          categoryId: catHiRes.categoryId,
        );
        expect(catHiResView!.isCategoryFiltered, isTrue);
        expect(catHiResView.contextSourceKind, 'category_album');
        expect(catHiResView.displayedTrackIds, ['t-a2']);
        expect(catHiResView.hasDisplayedCdBadge, isFalse);
        expect(catHiResView.hasDisplayedHiResBadge, isTrue);
        expect(catHiResView.displayedBadgeFlags, AudioBadgeClassifier.flagHiRes);

        // 4. Category view matching ONLY t-a3 (mp3 lossy) -> no badges.
        final catLossy = await categoryService.createManualCategory(
          CategoryDimensions.genre,
          'Lossy Archive',
          nowMs: 1700,
        );
        final planLossy = await categoryService.prepareBatchCategoryEdit(['t-a3']);
        await categoryService.commitBatchCategoryEdit(
          planLossy,
          {catLossy.categoryId: BatchCategoryAction.add},
          nowMs: 1800,
        );

        final catLossyView = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.category,
          categoryId: catLossy.categoryId,
        );
        expect(catLossyView!.displayedTrackIds, ['t-a3']);
        expect(catLossyView.hasDisplayedCdBadge, isFalse);
        expect(catLossyView.hasDisplayedHiResBadge, isFalse);
        expect(catLossyView.displayedBadgeFlags, AudioBadgeClassifier.flagNone);

        // 5. Category view with ZERO matching tracks preserves filter & hides locate.
        final catEmpty = await categoryService.createManualCategory(
          CategoryDimensions.genre,
          'Empty Filter',
          nowMs: 1900,
        );
        final catEmptyView = await libraryService.getAlbumDetail(
          'alb-a',
          entryMode: AlbumEntryMode.category,
          categoryId: catEmpty.categoryId,
          currentPlayingTrackId: 't-a1',
        );
        expect(catEmptyView!.isCategoryFiltered, isTrue);
        expect(catEmptyView.displayedTracks, isEmpty);
        expect(catEmptyView.displayedBadgeFlags, AudioBadgeClassifier.flagNone);
        expect(catEmptyView.canStartPlayback, isFalse);
        expect(
          catEmptyView.locateCurrentTrackState,
          LocateCurrentTrackState.hiddenByCategoryFilter,
        );
      },
    );
  });

  // ===========================================================================
  // 2. PlaybackController Context State Machine & Receipts (§6)
  // ===========================================================================
  group('PlaybackController Context State Machine & Receipts (§6)', () {
    late FideluneDatabase db;
    late FakePlaybackGateway gateway;
    late PlaybackController controller;
    late int fakeClock;

    setUp(() async {
      fakeClock = 100000;
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      gateway = FakePlaybackGateway(
        autoConfirmRenderOnPlay: true,
        defaultTrackDurationMs: 180000,
        clockMs: () => fakeClock,
      );
      controller = PlaybackController(
        db: db,
        playbackGateway: gateway,
        random: math.Random(42),
        nowMsProvider: () => fakeClock,
      );

      await _seedNativeAlbum(
        db,
        albumId: 'alb-p',
        folderRelPath: 'Playback/Set1',
        title: 'Playback Suite',
        artist: 'Ensemble',
        addedAtMs: 1000,
        tracks: const [
          _TrackSeed(
            trackId: 't1',
            fileId: 'f1',
            fileName: '01.flac',
            title: 'Track 1',
            trackNo: 1,
            sampleRate: 44100,
            bitDepth: 16,
          ),
          _TrackSeed(
            trackId: 't2',
            fileId: 'f2',
            fileName: '02.flac',
            title: 'Track 2',
            trackNo: 2,
            sampleRate: 44100,
            bitDepth: 16,
          ),
          _TrackSeed(
            trackId: 't3',
            fileId: 'f3',
            fileName: '03.flac',
            title: 'Track 3',
            trackNo: 3,
            sampleRate: 44100,
            bitDepth: 16,
          ),
          _TrackSeed(
            trackId: 't4',
            fileId: 'f4',
            fileName: '04.flac',
            title: 'Track 4',
            trackNo: 4,
            sampleRate: 96000, // Incompatible rate with 44100 (non-gapless)
            bitDepth: 24,
            audioBadge: AudioBadgeClassifier.badgeHiRes,
          ),
          _TrackSeed(
            trackId: 't5',
            fileId: 'f5',
            fileName: '05.flac',
            title: 'Track 5',
            trackNo: 5,
            sampleRate: 48000,
            bitDepth: 24,
            audioBadge: AudioBadgeClassifier.badgeHiRes,
          ),
        ],
      );
    });

    tearDown(() async {
      await controller.dispose();
      await gateway.dispose();
      await db.close();
    });

    test(
      'playFromContext freezes duplicate track_id rows from Play History and persists shuffle_order with clicked position at slot 0',
      () async {
        const historyTrackIds = ['t1', 't2', 't1', 't3', 't2'];
        const clickedIndex = 2; // second occurrence of t1

        final ok = await controller.playFromContext(
          sourceKind: ContextSourceKind.history,
          title: '播放历史',
          trackIds: historyTrackIds,
          startIndex: clickedIndex,
        );
        expect(ok, isTrue);
        await _settle(controller);

        expect(controller.currentState.currentPosition, clickedIndex);
        expect(controller.currentState.currentTrack?.track.trackId, 't1');

        final rows = await db.selectMaps(
          'SELECT position, track_id, shuffle_order '
          'FROM playback_context_items ORDER BY position ASC;',
        );
        expect(rows.length, 5);
        expect(rows.map((r) => r['position']).toList(), [0, 1, 2, 3, 4]);
        expect(rows.map((r) => r['track_id']).toList(), historyTrackIds);

        // shuffle_order MUST be a valid permutation of 0..4 with clicked position at slot 0.
        final shuffleOrders =
            rows.map((r) => r['shuffle_order']! as int).toList();
        expect(shuffleOrders[clickedIndex], 0);
        final sortedOrders = List<int>.from(shuffleOrders)..sort();
        expect(sortedOrders, [0, 1, 2, 3, 4]);
      },
    );

    test(
      'all 4 play modes: sequential stops at end, shuffle follows persisted shuffle_order, repeatAll wraps, repeatOne repeats & circuit-breaks if unplayable',
      () async {
        // --- 1. sequential: stops cleanly at end without wrapping ---
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'Seq',
          trackIds: const ['t4', 't5'], // distinct sample rates -> trackEnded drives advance
          startIndex: 0,
          playModeOverride: PlayMode.sequential,
        );
        await _settle(controller);
        expect(controller.currentState.currentPosition, 0);
        expect(controller.currentState.currentTrack?.track.trackId, 't4');

        gateway.simulateTrackEnded();
        await _settle(controller);
        expect(controller.currentState.currentPosition, 1);
        expect(controller.currentState.currentTrack?.track.trackId, 't5');

        gateway.simulateTrackEnded();
        await _settle(controller);
        expect(
          controller.currentState.playbackState,
          PlaybackStateCode.completed,
        );
        expect(controller.currentState.currentPosition, 1);

        // --- 2. shuffle: follows persisted shuffle_order strictly ---
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'Shuffle',
          trackIds: const ['t1', 't2', 't3', 't4', 't5'],
          startIndex: 2,
          playModeOverride: PlayMode.shuffle,
        );
        await _settle(controller);

        final shuffleRows = await db.selectMaps(
          'SELECT position, shuffle_order FROM playback_context_items '
          'ORDER BY shuffle_order ASC;',
        );
        final expectedOrder =
            shuffleRows.map((r) => r['position']! as int).toList();
        expect(expectedOrder.first, 2); // clicked position is slot 0

        final visited = <int>[controller.currentState.currentPosition!];
        for (var i = 1; i < expectedOrder.length; i++) {
          gateway.simulateTrackEnded();
          await _settle(controller);
          visited.add(controller.currentState.currentPosition!);
        }
        expect(visited, expectedOrder);

        // Reaching end of shuffle order stops at completed.
        gateway.simulateTrackEnded();
        await _settle(controller);
        expect(
          controller.currentState.playbackState,
          PlaybackStateCode.completed,
        );

        // --- 3. repeatAll: wraps from last position back to first ---
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'RepeatAll',
          trackIds: const ['t4', 't5'],
          startIndex: 1,
          playModeOverride: PlayMode.repeatAll,
        );
        await _settle(controller);
        expect(controller.currentState.currentPosition, 1);

        gateway.simulateTrackEnded();
        await _settle(controller);
        expect(controller.currentState.currentPosition, 0);
        expect(controller.currentState.currentTrack?.track.trackId, 't4');
        expect(controller.currentState.isPlaying, isTrue);

        // --- 4. repeatOne: repeats current with fresh seq/token, circuit-breaks if unplayable ---
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'RepeatOne',
          trackIds: const ['t4', 't5'],
          startIndex: 0,
          playModeOverride: PlayMode.repeatOne,
        );
        await _settle(controller);
        final firstSeq = controller.activeLoadSeq;
        final firstToken = controller.activePlaybackToken;

        gateway.simulateTrackEnded();
        await _settle(controller);
        expect(controller.currentState.currentPosition, 0);
        expect(controller.currentState.currentTrack?.track.trackId, 't4');
        expect(controller.currentState.isPlaying, isTrue);
        expect(controller.activeLoadSeq, greaterThan(firstSeq!));
        expect(controller.activePlaybackToken, isNot(firstToken));

        // Circuit breaker on playbackError in repeatOne (must NOT loop forever).
        gateway.simulatePlaybackError(
          errorCode: PlatformErrorCode.ioError,
          detail: 'Corrupt audio frame',
        );
        await _settle(controller);
        expect(controller.currentState.playbackState, PlaybackStateCode.error);
        expect(controller.currentState.lastError, isNotNull);
        expect(controller.currentState.lastError!.trackId, 't4');

        // Circuit breaker on trackEnded when track became unplayable in DB.
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'RepeatOne2',
          trackIds: const ['t5'],
          startIndex: 0,
          playModeOverride: PlayMode.repeatOne,
        );
        await _settle(controller);
        await db.runWriteTransaction<void>((tx) async {
          await tx.update(
            "UPDATE physical_files SET codec = 'unreadable' WHERE file_id = 'f5';",
          );
        });
        gateway.simulateTrackEnded();
        await _settle(controller);
        expect(controller.currentState.playbackState, PlaybackStateCode.stopped);
        expect(controller.currentState.lastError, isNotNull);
      },
    );

    test(
      'gapless handoff (onGaplessTransitioned) advances cursor once without double-advance on late/duplicate onTrackEnded',
      () async {
        // t1, t2, t3 all share 44100/16/2 lossless -> gapless compatible.
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'Gapless Trio',
          trackIds: const ['t1', 't2', 't3'],
          startIndex: 0,
        );
        await _settle(controller);

        final seq1 = controller.activeLoadSeq!;
        final tok1 = controller.activePlaybackToken!;
        final queuedTok2 = controller.queuedPlaybackToken;
        expect(queuedTok2, isNotNull);

        final snapBefore = await gateway.getPlaybackSnapshot();
        expect(snapBefore.queuedTrackId, 't2');

        // Trigger gapless transition t1 -> t2.
        gateway.simulateGaplessTransition();
        await _settle(controller);

        expect(controller.currentState.currentPosition, 1);
        expect(controller.currentState.currentTrack?.track.trackId, 't2');
        expect(controller.activePlaybackToken, queuedTok2);

        // Next gapless track (t3) should now be prefetched.
        final snapAfterHandoff = await gateway.getPlaybackSnapshot();
        expect(snapAfterHandoff.queuedTrackId, 't3');

        // Inject duplicate/late trackEnded for seq1 AND duplicate gaplessTransitioned.
        gateway.emitStaleControlEvent(
          PlaybackControlEvent(
            eventSeq: 99990,
            eventType: PlaybackControlEventType.trackEnded,
            loadSeq: seq1,
            token: tok1,
            trackId: 't1',
            state: PlaybackStateCode.completed,
          ),
        );
        gateway.emitStaleControlEvent(
          PlaybackControlEvent(
            eventSeq: 99991,
            eventType: PlaybackControlEventType.gaplessTransitioned,
            loadSeq: controller.activeLoadSeq,
            token: queuedTok2,
            trackId: 't2',
            fromSeq: seq1,
            toSeq: controller.activeLoadSeq,
            toToken: queuedTok2,
            state: PlaybackStateCode.playing,
          ),
        );
        await _settle(controller);

        // Cursor MUST still be at position 1 (t2) — zero double-advance!
        expect(controller.currentState.currentPosition, 1);
        expect(controller.currentState.currentTrack?.track.trackId, 't2');
      },
    );

    test(
      'stale loadSeq control events are dropped; out-of-order durable facts settle idempotently and call ackFact strictly AFTER DB commit',
      () async {
        // Use dedicated spy gateway with autoConfirmRenderOnPlay: false for full manual control.
        await controller.dispose();
        await gateway.dispose();

        final ackDbVerified = <String, bool>{};
        final spyGateway = _SpyPlaybackGateway(
          autoConfirmRenderOnPlay: false,
          clockMs: () => fakeClock,
          onAckFact: (token, kind) async {
            switch (kind) {
              case PlaybackFactKind.completion80Reached:
                final r = await db.selectSingleOrNullMap(
                  'SELECT completed FROM playback_receipts WHERE token = ?;',
                  [token],
                );
                final t = await db.selectSingleOrNullMap(
                  'SELECT has_completed_80pct FROM tracks WHERE track_id = ?;',
                  const ['t4'],
                );
                ackDbVerified['$token:${kind.name}'] =
                    (r?['completed'] == 1) && (t?['has_completed_80pct'] == 1);
              case PlaybackFactKind.renderConfirmed:
                final r = await db.selectSingleOrNullMap(
                  'SELECT rendered FROM playback_receipts WHERE token = ?;',
                  [token],
                );
                final t = await db.selectSingleOrNullMap(
                  'SELECT has_ever_played, play_count FROM tracks WHERE track_id = ?;',
                  const ['t4'],
                );
                final h = await db.selectSingleOrNullMap(
                  'SELECT COUNT(*) AS c FROM play_history WHERE playback_token = ?;',
                  [token],
                );
                ackDbVerified['$token:${kind.name}'] =
                    (r?['rendered'] == 1) &&
                    (t?['has_ever_played'] == 1) &&
                    ((t?['play_count'] as int? ?? 0) >= 1) &&
                    (h?['c'] == 1);
              case PlaybackFactKind.tokenClosed:
                final r = await db.selectSingleOrNullMap(
                  'SELECT 1 FROM playback_receipts WHERE token = ?;',
                  [token],
                );
                // Receipt MUST already be reclaimed before ackFact(tokenClosed)!
                ackDbVerified['$token:${kind.name}'] = (r == null);
            }
          },
        );
        gateway = spyGateway;
        controller = PlaybackController(
          db: db,
          playbackGateway: spyGateway,
          nowMsProvider: () => fakeClock,
        );

        // Start t4 (seq1, tok1), then immediately skip to t5 (seq2, tok2).
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'Stale & Out-of-order',
          trackIds: const ['t4', 't5'],
          startIndex: 0,
        );
        await _settle(controller);
        final seq1 = controller.activeLoadSeq!;
        final tok1 = controller.activePlaybackToken!;

        await controller.skipNext();
        await _settle(controller);
        expect(controller.currentState.currentTrack?.track.trackId, 't5');
        expect(controller.currentState.currentPosition, 1);

        // 1. Stale loadSeq control events for seq1 MUST be dropped.
        spyGateway.emitStaleControlEvent(
          PlaybackControlEvent(
            eventSeq: 9001,
            eventType: PlaybackControlEventType.uiPositionTick,
            loadSeq: seq1,
            token: tok1,
            trackId: 't4',
            positionMs: 77777,
          ),
        );
        spyGateway.emitStaleControlEvent(
          PlaybackControlEvent(
            eventSeq: 9002,
            eventType: PlaybackControlEventType.playbackError,
            loadSeq: seq1,
            token: tok1,
            trackId: 't4',
            errorCode: PlatformErrorCode.ioError,
            errorDetail: 'Stale error',
          ),
        );
        spyGateway.emitStaleControlEvent(
          PlaybackControlEvent(
            eventSeq: 9003,
            eventType: PlaybackControlEventType.trackEnded,
            loadSeq: seq1,
            token: tok1,
            trackId: 't4',
          ),
        );
        await _settle(controller);

        expect(controller.currentState.currentTrack?.track.trackId, 't5');
        expect(controller.currentState.positionMs, 0);
        expect(controller.currentState.lastError, isNull);
        expect(controller.currentState.isPlaying, isTrue);

        // 2. Out-of-order durable facts for tok1 (even though seq2 is active!):
        //    First re-register tok1 receipt? Wait: loadTrack(t5) emitted tokenClosed
        //    for tok1 with finalRendered=false, finalCompleted80=false which reclaimed
        //    tok1's receipt! Let's register a dedicated active receipt via playFromContext
        //    or simulate out-of-order delivery where tokenClosed arrives with finalRendered=true
        //    BEFORE renderConfirmed & completion80Reached!
        //    To test out-of-order cleanly, let's insert a fresh receipt for tokLate (simulating
        //    a previous token whose tokenClosed arrives first with finalRendered=true & finalCompleted80=true).
        const tokLate = 'tok-out-of-order-1';
        final seqLate = seq1 + 100;
        await db.registerPlaybackReceipt(
          token: tokLate,
          trackId: 't4',
          loadSeq: seqLate,
          sourceKind: 'album_full',
        );

        // (a) tokenClosed arrives FIRST (out-of-order!) requiring both rendered & completed80.
        spyGateway.emitLateFactEvent(
          PlaybackFactEvent(
            eventSeq: 9100,
            kind: PlaybackFactKind.tokenClosed,
            loadSeq: seqLate,
            token: tokLate,
            trackId: 't4',
            occurredAtMs: 105000,
            finalRendered: true,
            finalCompleted80: true,
          ),
        );
        await _settle(controller);
        // Receipt MUST remain and tokenClosed MUST NOT be acked yet.
        expect(
          spyGateway.ackedFactKeys.contains('$tokLate:tokenClosed'),
          isFalse,
        );
        expect(
          await db.selectSingleOrNullMap(
            'SELECT * FROM playback_receipts WHERE token = ?;',
            const [tokLate],
          ),
          isNotNull,
        );

        // (b) completion80Reached arrives BEFORE renderConfirmed!
        final compFact = PlaybackFactEvent(
          eventSeq: 9101,
          kind: PlaybackFactKind.completion80Reached,
          loadSeq: seqLate,
          token: tokLate,
          trackId: 't4',
          occurredAtMs: 104000,
        );
        spyGateway.emitLateFactEvent(compFact);
        await _settle(controller);

        expect(ackDbVerified['$tokLate:completion80Reached'], isTrue);
        var t4Row = await db.selectSingleOrNullMap(
          'SELECT has_completed_80pct, has_ever_played, play_count '
          'FROM tracks WHERE track_id = ?;',
          const ['t4'],
        );
        expect(t4Row?['has_completed_80pct'], 1);
        expect(t4Row?['has_ever_played'], 0);
        expect(t4Row?['play_count'], 0);

        // Duplicate delivery of completion80Reached -> idempotent!
        spyGateway.emitLateFactEvent(compFact);
        await _settle(controller);

        // Still waiting on renderConfirmed before tokenClosed can finalize.
        expect(
          spyGateway.ackedFactKeys.contains('$tokLate:tokenClosed'),
          isFalse,
        );

        // (c) renderConfirmed finally arrives -> commits stats & history, acks renderConfirmed,
        //     then reclaims receipt and acks tokenClosed!
        final renderFact = PlaybackFactEvent(
          eventSeq: 9102,
          kind: PlaybackFactKind.renderConfirmed,
          loadSeq: seqLate,
          token: tokLate,
          trackId: 't4',
          occurredAtMs: 101000,
        );
        spyGateway.emitLateFactEvent(renderFact);
        await _settle(controller);

        expect(ackDbVerified['$tokLate:renderConfirmed'], isTrue);
        expect(ackDbVerified['$tokLate:tokenClosed'], isTrue);
        expect(
          spyGateway.ackedFactKeys.contains('$tokLate:tokenClosed'),
          isTrue,
        );

        // (d) Duplicate delivery of renderConfirmed MUST NOT double-count play_count or play_history!
        spyGateway.emitLateFactEvent(renderFact);
        await _settle(controller);

        t4Row = await db.selectSingleOrNullMap(
          'SELECT has_ever_played, play_count FROM tracks WHERE track_id = ?;',
          const ['t4'],
        );
        expect(t4Row?['has_ever_played'], 1);
        expect(t4Row?['play_count'], 1);

        final historyForTok = await db.selectMaps(
          'SELECT * FROM play_history WHERE playback_token = ?;',
          const [tokLate],
        );
        expect(historyForTok.length, 1);
      },
    );

    test(
      'play_history trims strictly to 500 entries keeping newest played_at_ms',
      () async {
        const total = 505;
        for (var i = 1; i <= total; i++) {
          final tok = 'hist-tok-$i';
          await db.registerPlaybackReceipt(
            token: tok,
            trackId: 't1',
            loadSeq: i,
            sourceKind: 'album_full',
          );
          final outcome = await db.confirmPlaybackRendered(
            token: tok,
            trackId: 't1',
            loadSeq: i,
            startedAtMs: 1000 + i,
          );
          expect(outcome.applied, isTrue);
          expect(outcome.historyWritten, isTrue);
        }

        final countRow = await db.selectSingleOrNullMap(
          'SELECT COUNT(*) AS c FROM play_history;',
        );
        expect(countRow?['c'], 500);

        final history = await db.getPlayHistory(limit: 600);
        expect(history.length, 500);
        // Newest entry is #505, oldest surviving entry is #6 (1..5 trimmed).
        expect(history.first.playbackToken, 'hist-tok-505');
        expect(history.last.playbackToken, 'hist-tok-6');
      },
    );

    test(
      'clearHistoryWithBoundary marks in-flight receipts suppress_history=1, exempts unrendered active/prefetch, and NEVER resets has_ever_played',
      () async {
        await controller.dispose();
        await gateway.dispose();

        gateway = FakePlaybackGateway(
          autoConfirmRenderOnPlay: false,
          clockMs: () => fakeClock,
        );
        controller = PlaybackController(
          db: db,
          playbackGateway: gateway,
          nowMsProvider: () => fakeClock,
        );

        // 1. Play t1 & confirm render -> writes play_history & sets has_ever_played=1.
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'Boundary Test',
          trackIds: const ['t1', 't2', 't3'],
          startIndex: 0,
        );
        await _settle(controller);
        gateway.simulateRenderConfirmed(occurredAtMs: 200000);
        await _settle(controller);

        expect((await db.getPlayHistory()).length, 1);

        // 2. Register an in-flight pre-boundary receipt (e.g. previous token whose
        //    renderConfirmed hasn't arrived yet) while t2 is active (unrendered) and
        //    t3 is prefetched (unrendered).
        await controller.skipNext(); // t2 active (unrendered), t3 queued (unrendered)
        await _settle(controller);
        final activeTok2 = controller.activePlaybackToken!;
        final queuedTok3 = controller.queuedPlaybackToken!;

        const inFlightTok = 'in-flight-pre-boundary';
        await db.registerPlaybackReceipt(
          token: inFlightTok,
          trackId: 't4',
          loadSeq: 999,
          sourceKind: 'album_full',
        );

        // 3. Clear history across boundary.
        final deleted = await controller.clearHistoryWithBoundary();
        expect(deleted, 1);
        expect(await db.getPlayHistory(), isEmpty);

        // In-flight receipt MUST be marked suppress_history = 1.
        final inFlightRow = await db.selectSingleOrNullMap(
          'SELECT suppress_history FROM playback_receipts WHERE token = ?;',
          const [inFlightTok],
        );
        expect(inFlightRow?['suppress_history'], 1);

        // Unrendered active (t2) & unrendered prefetch (t3) MUST remain suppress_history = 0.
        final activeRow = await db.selectSingleOrNullMap(
          'SELECT suppress_history FROM playback_receipts WHERE token = ?;',
          [activeTok2],
        );
        final queuedRow = await db.selectSingleOrNullMap(
          'SELECT suppress_history FROM playback_receipts WHERE token = ?;',
          [queuedTok3],
        );
        expect(activeRow?['suppress_history'], 0);
        expect(queuedRow?['suppress_history'], 0);

        // t1.has_ever_played MUST NEVER be reset by clearing history!
        final t1Row = await db.selectSingleOrNullMap(
          'SELECT has_ever_played, play_count FROM tracks WHERE track_id = ?;',
          const ['t1'],
        );
        expect(t1Row?['has_ever_played'], 1);
        expect(t1Row?['play_count'], 1);

        // 4. Late renderConfirmed for suppressed in-flight receipt settles stats
        //    WITHOUT re-inserting into cleared play_history!
        gateway.emitLateFactEvent(
          const PlaybackFactEvent(
            eventSeq: 9500,
            kind: PlaybackFactKind.renderConfirmed,
            loadSeq: 999,
            token: inFlightTok,
            trackId: 't4',
            occurredAtMs: 201000,
          ),
        );
        await _settle(controller);

        expect(await db.getPlayHistory(), isEmpty);
        final t4Row = await db.selectSingleOrNullMap(
          'SELECT has_ever_played, play_count FROM tracks WHERE track_id = ?;',
          const ['t4'],
        );
        expect(t4Row?['has_ever_played'], 1);
        expect(t4Row?['play_count'], 1);

        // 5. Confirming unrendered active t2 AFTER boundary DOES write history!
        gateway.simulateRenderConfirmed(occurredAtMs: 202000);
        await _settle(controller);
        final postHistory = await db.getPlayHistory();
        expect(postHistory.length, 1);
        expect(postHistory.first.trackId, 't2');
      },
    );

    test(
      'cold-start restoreLastSession defaults to 0ms or saved position_ms when resume_to_position==true and ALWAYS starts paused',
      () async {
        // --- Case A: default resume_to_position == false -> restores at 0ms, PAUSED ---
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: 'alb-p',
          title: 'Cold Start',
          trackIds: const ['t1', 't2'],
          startIndex: 0,
        );
        await _settle(controller);
        await controller.seek(45000);
        await controller.pause();
        await _settle(controller);

        // Simulate app restart (fresh gateway & fresh controller on same DB).
        await controller.dispose();
        await gateway.dispose();

        gateway = FakePlaybackGateway(clockMs: () => fakeClock);
        controller = PlaybackController(
          db: db,
          playbackGateway: gateway,
          nowMsProvider: () => fakeClock,
        );

        final restoredDefault = await controller.restoreLastSession();
        expect(restoredDefault.playbackState, PlaybackStateCode.paused);
        expect(restoredDefault.isPlaying, isFalse);
        expect(restoredDefault.positionMs, 0);
        expect(restoredDefault.currentTrack?.track.trackId, 't1');
        expect(restoredDefault.currentPosition, 0);
        expect(gateway.commandLog.where((c) => c.startsWith('loadTrack')), isEmpty);

        // --- Case B: resume_to_position == true -> restores saved position_ms, STILL PAUSED ---
        await controller.setResumeToPositionEnabled(true);
        await controller.play();
        await _settle(controller);
        await controller.seek(67890);
        await controller.pause();
        await _settle(controller);

        await controller.dispose();
        await gateway.dispose();

        gateway = FakePlaybackGateway(clockMs: () => fakeClock);
        controller = PlaybackController(
          db: db,
          playbackGateway: gateway,
          nowMsProvider: () => fakeClock,
        );

        final restoredResume = await controller.restoreLastSession();
        expect(restoredResume.playbackState, PlaybackStateCode.paused);
        expect(restoredResume.isPlaying, isFalse);
        expect(restoredResume.positionMs, 67890);
        expect(restoredResume.currentTrack?.track.trackId, 't1');

        // Explicitly pressing play resumes host from saved 67890ms.
        await controller.play();
        await _settle(controller);
        expect(controller.currentState.isPlaying, isTrue);
        final snap = await gateway.getPlaybackSnapshot();
        expect(snap.positionMs, 67890);
      },
    );
  });

  // ===========================================================================
  // 3. 06A (A+C) Native Album Ban & Prefetch Handoff (§6 & G2 Final Review)
  // ===========================================================================
  group('06A (A+C) Native Album Ban & Prefetch Handoff (§6 & G2)', () {
    late FideluneDatabase db;
    late FakePlaybackGateway gateway;
    late PlaybackController controller;
    late CorrectionAndRecoveryService correctionService;
    late int fakeClock;

    setUp(() async {
      fakeClock = 500000;
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      gateway = FakePlaybackGateway(
        autoConfirmRenderOnPlay: true,
        clockMs: () => fakeClock,
      );
      controller = PlaybackController(
        db: db,
        playbackGateway: gateway,
        random: math.Random(7),
        nowMsProvider: () => fakeClock,
      );
      correctionService = CorrectionAndRecoveryService(
        db: db,
        banCoordinator: controller,
      );

      // Seed 3 native albums with identical 44100/16/2 lossless format so gapless prefetch triggers.
      await _seedNativeAlbum(
        db,
        albumId: 'alb-t',
        folderRelPath: 'Ban/AlbT',
        title: 'Album T',
        addedAtMs: 1000,
        tracks: const [
          _TrackSeed(
            trackId: 't',
            fileId: 'f-t',
            fileName: 't.flac',
            title: 'Track T',
            trackNo: 1,
          ),
        ],
      );
      await _seedNativeAlbum(
        db,
        albumId: 'alb-b',
        folderRelPath: 'Ban/AlbB',
        title: 'Album B',
        addedAtMs: 2000,
        tracks: const [
          _TrackSeed(
            trackId: 'b',
            fileId: 'f-b',
            fileName: 'b.flac',
            title: 'Track B',
            trackNo: 1,
          ),
        ],
      );
      await _seedNativeAlbum(
        db,
        albumId: 'alb-w',
        folderRelPath: 'Ban/AlbW',
        title: 'Album W',
        addedAtMs: 3000,
        tracks: const [
          _TrackSeed(
            trackId: 'w',
            fileId: 'f-w',
            fileName: 'w.flac',
            title: 'Track W',
            trackNo: 1,
          ),
        ],
      );
    });

    tearDown(() async {
      await controller.dispose();
      await gateway.dispose();
      await db.close();
    });

    test(
      'Case 1 (Prefetch-only ban): removing prefetched native album cancels prefetch WITHOUT pausing active track, writes ZERO history for banned track, and does NOT trigger 06A banner',
      () async {
        await controller.playFromContext(
          sourceKind: ContextSourceKind.playlist,
          sourceId: 'pl-1',
          title: 'Mixed Queue',
          trackIds: const ['t', 'b', 'w'],
          startIndex: 0,
        );
        await _settle(controller);

        final activeTokenBefore = controller.activePlaybackToken;
        final snapBefore = await gateway.getPlaybackSnapshot();
        expect(snapBefore.activeTrackId, 't');
        expect(snapBefore.queuedTrackId, 'b');
        expect(controller.currentState.isPlaying, isTrue);

        // Remove b's native album while t is playing and b is prefetched.
        final banRes = await correctionService.removeNativeAlbumFromLibrary(
          'alb-b',
          nowMs: fakeClock,
        );
        await _settle(controller);

        expect(banRes.activePlaybackInvalidated, isFalse);
        expect(banRes.confirmedAnchorPos, isNull);

        // Track t MUST continue playing uninterrupted with the exact same token.
        expect(controller.currentState.isPlaying, isTrue);
        expect(controller.currentState.currentTrack?.track.trackId, 't');
        expect(controller.activePlaybackToken, activeTokenBefore);

        // Prefetch of b was cancelled and replanned to w!
        expect(
          gateway.commandLog.any((c) => c.startsWith('clearGaplessNext:')),
          isTrue,
        );
        final snapAfter = await gateway.getPlaybackSnapshot();
        expect(snapAfter.activeTrackId, 't');
        expect(snapAfter.state, PlaybackStateCode.playing);
        expect(snapAfter.queuedTrackId, 'w');

        // ZERO play_history and has_ever_played == 0 for b.
        final historyForB = await db.selectMaps(
          'SELECT * FROM play_history WHERE track_id = ?;',
          const ['b'],
        );
        expect(historyForB, isEmpty);
        final bTrackRow = await db.selectSingleOrNullMap(
          'SELECT has_ever_played, status FROM tracks WHERE track_id = ?;',
          const ['b'],
        );
        expect(bTrackRow?['has_ever_played'], 0);
        expect(bTrackRow?['status'], 'removed_from_library');

        // MUST NOT trigger 06A (A) banner or 06A (C) skip anchor!
        expect(controller.currentState.banContinueBanner, isNull);
        expect(controller.currentState.hasBanSkipAnchor, isFalse);
      },
    );

    test(
      'Case 2 & Case 3 (Active-track ban with duplicate positions [t, b, b, w] + Cold-start 06A C & continueFromBanAnchor)',
      () async {
        // Start playing duplicate-position context [t, b, b, w] at position 1 (first b).
        await controller.playFromContext(
          sourceKind: ContextSourceKind.history,
          title: '播放历史',
          trackIds: const ['t', 'b', 'b', 'w'],
          startIndex: 1,
          playModeOverride: PlayMode.sequential,
        );
        await _settle(controller);

        expect(controller.currentState.currentPosition, 1);
        expect(controller.currentState.currentTrack?.track.trackId, 'b');

        // Capture exact persisted context rows + shuffle_order before ban.
        final ctxBeforeBan = await db.selectMaps(
          'SELECT position, track_id, shuffle_order '
          'FROM playback_context_items ORDER BY position ASC;',
        );
        expect(ctxBeforeBan.length, 4);

        // --- Case 2: Remove b's native album while b is playing at position 1 ---
        final banRes = await correctionService.removeNativeAlbumFromLibrary(
          'alb-b',
          nowMs: fakeClock,
        );
        await _settle(controller);

        expect(banRes.activePlaybackInvalidated, isTrue);
        expect(banRes.confirmedAnchorPos, 1);

        // Host stopped immediately.
        final hostSnap = await gateway.getPlaybackSnapshot();
        expect(hostSnap.state, PlaybackStateCode.stopped);
        expect(hostSnap.activeTrackId, isNull);

        // UI state reflects 06A (A) 5-second banner AND 06A (C) persistent skip anchor.
        final ui = controller.currentState;
        expect(ui.playbackState, PlaybackStateCode.stopped);
        expect(ui.currentTrack, isNull);
        expect(ui.currentPosition, 1);
        expect(ui.hasBanSkipAnchor, isTrue);
        expect(ui.banSkipAnchorPosition, 1);
        expect(ui.banContinueBanner, isNotNull);
        expect(ui.banContinueBanner!.anchorPosition, 1);
        expect(ui.banContinueBanner!.durationMs, 5000);

        // DB playback_state: current_track_id IS NULL, current_position == 1.
        final stateRow = await db.selectSingleOrNullMap(
          'SELECT current_track_id, current_position, position_ms '
          'FROM playback_state WHERE singleton_id = 1;',
        );
        expect(stateRow?['current_track_id'], isNull);
        expect(stateRow?['current_position'], 1);
        expect(stateRow?['position_ms'], 0);

        // DB playback_context_items: ALL 4 rows + exact shuffle_order preserved!
        final ctxAfterBan = await db.selectMaps(
          'SELECT position, track_id, shuffle_order '
          'FROM playback_context_items ORDER BY position ASC;',
        );
        expect(ctxAfterBan, ctxBeforeBan);

        // --- Case 3: Cold-start 06A C restore & continueFromBanAnchor ---
        await controller.dispose();
        await gateway.dispose();

        final freshGateway = FakePlaybackGateway(
          autoConfirmRenderOnPlay: true,
          clockMs: () => fakeClock + 10000,
        );
        final freshController = PlaybackController(
          db: db,
          playbackGateway: freshGateway,
          nowMsProvider: () => fakeClock + 10000,
        );
        // Reassign so tearDown disposes the fresh instances cleanly.
        gateway = freshGateway;
        controller = freshController;

        final restored = await freshController.restoreLastSession();
        expect(restored.hasBanSkipAnchor, isTrue);
        expect(restored.currentTrack, isNull);
        expect(restored.currentPosition, 1);
        expect(restored.playbackState, PlaybackStateCode.stopped);
        // Ephemeral 5-second 06A (A) banner is runtime-only (NOT restored on cold start).
        expect(restored.banContinueBanner, isNull);
        expect(restored.contextItems.length, 4);
        expect(restored.contextItems[1].isPlayable, isFalse);
        expect(restored.contextItems[2].isPlayable, isFalse);

        // Calling continueFromBanAnchor() skips duplicate banned position 2 (b) and plays w at position 3!
        final continued = await freshController.continueFromBanAnchor();
        await _settle(freshController);
        expect(continued, isTrue);
        expect(freshController.currentState.currentPosition, 3);
        expect(freshController.currentState.currentTrack?.track.trackId, 'w');
        expect(freshController.currentState.isPlaying, isTrue);
        expect(freshController.currentState.hasBanSkipAnchor, isFalse);
      },
    );

    test(
      '06A (A) ephemeral Continue Playing banner auto-dismisses after timeout without clearing 06A (C) persistent ban skip anchor',
      () async {
        await controller.dispose();
        controller = PlaybackController(
          db: db,
          playbackGateway: gateway,
          banContinueBannerDuration: const Duration(milliseconds: 40),
          nowMsProvider: () => fakeClock,
        );
        correctionService = CorrectionAndRecoveryService(
          db: db,
          banCoordinator: controller,
        );

        await controller.playFromContext(
          sourceKind: ContextSourceKind.playlist,
          sourceId: 'pl-banner',
          title: 'Banner Expiry',
          trackIds: const ['t', 'b', 'w'],
          startIndex: 1,
        );
        await _settle(controller);

        await correctionService.removeNativeAlbumFromLibrary(
          'alb-b',
          nowMs: fakeClock,
        );
        await _settle(controller);

        expect(controller.currentState.banContinueBanner, isNotNull);
        expect(controller.currentState.hasBanSkipAnchor, isTrue);

        // Wait past the short test banner duration.
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await _settle(controller);

        // Banner expires automatically, while 06A (C) anchor remains intact!
        expect(controller.currentState.banContinueBanner, isNull);
        expect(controller.currentState.hasBanSkipAnchor, isTrue);
        expect(controller.currentState.currentPosition, 1);
        expect(controller.currentState.playbackState, PlaybackStateCode.stopped);
      },
    );
  });

  // ===========================================================================
  // 4. Correction & Recovery + Custom Folder Albums (P4-T1/T2, Audit 01)
  // ===========================================================================
  group('Correction & Recovery + Custom Folder Albums (P4-T1/T2, Audit 01)', () {
    late FideluneDatabase db;
    late LibraryService libraryService;
    late PlaylistService playlistService;
    late FakePlaybackGateway gateway;
    late PlaybackController controller;
    late CorrectionAndRecoveryService correctionService;

    setUp(() async {
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      libraryService = LibraryService(db);
      playlistService = PlaylistService(db);
      gateway = FakePlaybackGateway(autoConfirmRenderOnPlay: true);
      controller = PlaybackController(db: db, playbackGateway: gateway);
      correctionService = CorrectionAndRecoveryService(
        db: db,
        banCoordinator: controller,
      );
    });

    tearDown(() async {
      await controller.dispose();
      await gateway.dispose();
      await db.close();
    });

    test(
      'exact-content duplicate detection groups identical-content native albums (including CUE) while rejecting same-title / different-content albums',
      () async {
        // Pair 1: Identical 2-track FLAC native albums in different folders.
        await _seedNativeAlbum(
          db,
          albumId: 'dup-a1',
          folderRelPath: 'Copy1/Mozart',
          title: 'Requiem',
          addedAtMs: 1000,
          tracks: const [
            _TrackSeed(
              trackId: 'da1-1',
              fileId: 'fda1-1',
              fileName: '01.flac',
              title: 'Introitus',
              trackNo: 1,
              fileSizeBytes: 500000,
              quickContentHash: 'qhash-1',
              fullContentHash: 'fhash-1',
            ),
            _TrackSeed(
              trackId: 'da1-2',
              fileId: 'fda1-2',
              fileName: '02.flac',
              title: 'Kyrie',
              trackNo: 2,
              fileSizeBytes: 600000,
              quickContentHash: 'qhash-2',
              fullContentHash: 'fhash-2',
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'dup-a2',
          folderRelPath: 'Copy2/MozartBackup',
          title: 'Requiem (Backup)',
          addedAtMs: 2000,
          tracks: const [
            _TrackSeed(
              trackId: 'da2-1',
              fileId: 'fda2-1',
              fileName: 'track_a.flac',
              title: 'Introitus',
              trackNo: 1,
              fileSizeBytes: 500000,
              quickContentHash: 'qhash-1',
              fullContentHash: 'fhash-1',
            ),
            _TrackSeed(
              trackId: 'da2-2',
              fileId: 'fda2-2',
              fileName: 'track_b.flac',
              title: 'Kyrie',
              trackNo: 2,
              fileSizeBytes: 600000,
              quickContentHash: 'qhash-2',
              fullContentHash: 'fhash-2',
            ),
          ],
        );

        // Reject: Same title & same file sizes, but DIFFERENT content hashes!
        await _seedNativeAlbum(
          db,
          albumId: 'same-title-diff-content',
          folderRelPath: 'Other/MozartRemaster',
          title: 'Requiem',
          addedAtMs: 3000,
          tracks: const [
            _TrackSeed(
              trackId: 'st-1',
              fileId: 'fst-1',
              fileName: '01.flac',
              title: 'Introitus',
              trackNo: 1,
              fileSizeBytes: 500000,
              quickContentHash: 'qhash-1',
              fullContentHash: 'fhash-DIFFERENT-1',
            ),
            _TrackSeed(
              trackId: 'st-2',
              fileId: 'fst-2',
              fileName: '02.flac',
              title: 'Kyrie',
              trackNo: 2,
              fileSizeBytes: 600000,
              quickContentHash: 'qhash-2',
              fullContentHash: 'fhash-2',
            ),
          ],
        );

        // Pair 2: Identical CUE image native albums (same audio hash + same CUE SHA-256).
        await _seedNativeAlbum(
          db,
          albumId: 'cue-dup-1',
          folderRelPath: 'Cue1/Live',
          title: 'Live in Tokyo',
          addedAtMs: 4000,
          originKeyOverride: OriginKeyBuilder.nativeCue('Cue1/Live/cd.cue'),
          tracks: const [
            _TrackSeed(
              trackId: 'c1-1',
              fileId: 'fc1',
              fileName: 'cd.flac',
              title: 'Part 1',
              trackNo: 1,
              fileSizeBytes: 9000000,
              quickContentHash: 'qhash-cue-img',
              fullContentHash: 'fhash-cue-img',
              isCueImage: true,
              isCueTrack: true,
              cueTrackNo: 1,
              startFrame: 0,
              endFrame: 441000,
              cueRelativePath: 'Cue1/Live/cd.cue',
              cueSha256: 'cue-sha-same',
              cueSizeBytes: 512,
            ),
            _TrackSeed(
              trackId: 'c1-2',
              fileId: 'fc1',
              fileName: 'cd.flac',
              title: 'Part 2',
              trackNo: 2,
              fileSizeBytes: 9000000,
              quickContentHash: 'qhash-cue-img',
              fullContentHash: 'fhash-cue-img',
              isCueImage: true,
              isCueTrack: true,
              cueTrackNo: 2,
              startFrame: 441000,
              endFrame: 882000,
              cueRelativePath: 'Cue1/Live/cd.cue',
              cueSha256: 'cue-sha-same',
              cueSizeBytes: 512,
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'cue-dup-2',
          folderRelPath: 'Cue2/Live',
          title: 'Live in Tokyo',
          addedAtMs: 5000,
          originKeyOverride: OriginKeyBuilder.nativeCue('Cue2/Live/cd.cue'),
          tracks: const [
            _TrackSeed(
              trackId: 'c2-1',
              fileId: 'fc2',
              fileName: 'cd.flac',
              title: 'Part 1',
              trackNo: 1,
              fileSizeBytes: 9000000,
              quickContentHash: 'qhash-cue-img',
              fullContentHash: 'fhash-cue-img',
              isCueImage: true,
              isCueTrack: true,
              cueTrackNo: 1,
              startFrame: 0,
              endFrame: 441000,
              cueRelativePath: 'Cue2/Live/cd.cue',
              cueSha256: 'cue-sha-same',
              cueSizeBytes: 512,
            ),
            _TrackSeed(
              trackId: 'c2-2',
              fileId: 'fc2',
              fileName: 'cd.flac',
              title: 'Part 2',
              trackNo: 2,
              fileSizeBytes: 9000000,
              quickContentHash: 'qhash-cue-img',
              fullContentHash: 'fhash-cue-img',
              isCueImage: true,
              isCueTrack: true,
              cueTrackNo: 2,
              startFrame: 441000,
              endFrame: 882000,
              cueRelativePath: 'Cue2/Live/cd.cue',
              cueSha256: 'cue-sha-same',
              cueSizeBytes: 512,
            ),
          ],
        );

        // Reject: Same CUE audio image & size, but DIFFERENT deciding CUE sheet SHA-256!
        await _seedNativeAlbum(
          db,
          albumId: 'cue-diff-sheet',
          folderRelPath: 'Cue3/Live',
          title: 'Live in Tokyo',
          addedAtMs: 6000,
          originKeyOverride: OriginKeyBuilder.nativeCue('Cue3/Live/cd.cue'),
          tracks: const [
            _TrackSeed(
              trackId: 'c3-1',
              fileId: 'fc3',
              fileName: 'cd.flac',
              title: 'Part 1',
              trackNo: 1,
              fileSizeBytes: 9000000,
              quickContentHash: 'qhash-cue-img',
              fullContentHash: 'fhash-cue-img',
              isCueImage: true,
              isCueTrack: true,
              cueTrackNo: 1,
              startFrame: 0,
              endFrame: 441000,
              cueRelativePath: 'Cue3/Live/cd.cue',
              cueSha256: 'cue-sha-DIFFERENT',
              cueSizeBytes: 512,
            ),
          ],
        );

        final groups = await correctionService.findDuplicateAlbumGroups();
        expect(groups.length, 2);

        final groupAlbumIdLists = groups
            .map((g) => g.albums.map((a) => a.albumId).toList()..sort())
            .toList();
        expect(
          groupAlbumIdLists,
          containsAll([
            ['dup-a1', 'dup-a2'],
            ['cue-dup-1', 'cue-dup-2'],
          ]),
        );

        // Same-title / different-content and differing-CUE albums MUST be rejected.
        for (final g in groups) {
          final ids = g.albums.map((a) => a.albumId).toSet();
          expect(ids.contains('same-title-diff-content'), isFalse);
          expect(ids.contains('cue-diff-sheet'), isFalse);
        }

        // Confirm duplicate selection suppresses dup-a2 cleanly.
        final audioGroup = groups.firstWhere(
          (g) => g.albums.any((a) => a.albumId == 'dup-a1'),
        );
        final supResults = await correctionService.confirmDuplicateSelection(
          [
            DuplicateGroupSelection(
              keepAlbumId: 'dup-a1',
              suppressAlbumIds: const ['dup-a2'],
              expectedContentFullSig: audioGroup.contentFullSig,
            ),
          ],
          nowMs: 10000,
        );
        expect(supResults.length, 1);
        expect(supResults.first.albumId, 'dup-a2');

        final dup2Row = await db.selectSingleOrNullMap(
          'SELECT status FROM albums WHERE album_id = ?;',
          const ['dup-a2'],
        );
        expect(dup2Row?['status'], 'suppressed_duplicate');
      },
    );

    test(
      'native album removal freezes whole & single-track favorites with relative order; changing retention (30 -> 7 days) immediately recalculates and purges expired records from deleted_at_ms',
      () async {
        await _seedNativeAlbum(
          db,
          albumId: 'alb-keep',
          folderRelPath: 'Rec/Keep',
          title: 'Keep Album',
          tracks: const [
            _TrackSeed(
              trackId: 'k1',
              fileId: 'fk1',
              fileName: '01.flac',
              title: 'K1',
              trackNo: 1,
            ),
            _TrackSeed(
              trackId: 'k2',
              fileId: 'fk2',
              fileName: '02.flac',
              title: 'K2',
              trackNo: 2,
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'alb-old',
          folderRelPath: 'Rec/Old',
          title: 'Old Removed Album',
          tracks: const [
            _TrackSeed(
              trackId: 'o1',
              fileId: 'fo1',
              fileName: '01.flac',
              title: 'O1',
              trackNo: 1,
            ),
            _TrackSeed(
              trackId: 'o2',
              fileId: 'fo2',
              fileName: '02.flac',
              title: 'O2',
              trackNo: 2,
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'alb-recent',
          folderRelPath: 'Rec/Recent',
          title: 'Recent Removed Album',
          tracks: const [
            _TrackSeed(
              trackId: 'r1',
              fileId: 'fr1',
              fileName: '01.flac',
              title: 'R1',
              trackNo: 1,
            ),
          ],
        );

        // Favorite order in sys_favorites: k1 -> o1 (ts 1100) -> k2 -> o2 (ts 1200)
        await libraryService.toggleTrackFavorite('k1', nowMs: 1000);
        await libraryService.toggleTrackFavorite('o1', nowMs: 1100);
        await libraryService.toggleTrackFavorite('k2', nowMs: 1150);
        await libraryService.toggleTrackFavorite('o2', nowMs: 1200);
        await libraryService.toggleAlbumFavorite('alb-old', nowMs: 1250);

        const tNow = 1700000000000;
        const tTenDaysAgo = tNow - 10 * _kMsPerDay;
        const tThreeDaysAgo = tNow - 3 * _kMsPerDay;

        // Remove alb-old 10 days ago and alb-recent 3 days ago (default retention = 30 days).
        final oldBan = await correctionService.removeNativeAlbumFromLibrary(
          'alb-old',
          nowMs: tTenDaysAgo,
        );
        final recentBan = await correctionService.removeNativeAlbumFromLibrary(
          'alb-recent',
          nowMs: tThreeDaysAgo,
        );

        // Verify alb-old favorites were cleared & frozen in snapshot with neighbor anchors.
        final favTrackRows = await db.selectMaps(
          'SELECT track_id FROM playlist_items WHERE playlist_id = ? '
          'ORDER BY sort_order ASC;',
          const [kSystemFavoritesPlaylistId],
        );
        expect(favTrackRows.map((r) => r['track_id']).toList(), ['k1', 'k2']);

        final recRow = await db.selectSingleOrNullMap(
          'SELECT snapshot_json FROM recovery_records WHERE record_id = ?;',
          [oldBan.recordId],
        );
        final snap = jsonDecode(recRow!['snapshot_json']! as String)
            as Map<String, dynamic>;
        expect(snap['album_favorite']['was_favorited'], isTrue);
        expect(snap['album_favorite']['favorited_at_ms'], 1250);
        final frozenTracks = snap['track_favorites'] as List<dynamic>;
        expect(frozenTracks.length, 2);
        expect(frozenTracks[0]['track_id'], 'o1');
        expect(frozenTracks[0]['prev_anchor_track_id'], 'k1');
        expect(frozenTracks[0]['next_anchor_track_id'], 'k2');
        expect(frozenTracks[1]['track_id'], 'o2');
        expect(frozenTracks[1]['prev_anchor_track_id'], 'k2');

        // At 30-day retention, BOTH records are listed.
        final listed30 = await correctionService.listRecoveryRecords(
          recordType: 'album',
          nowMs: tNow,
        );
        expect(listed30.length, 2);

        // Shrink retention window 30 -> 7 days: immediately purges alb-old (10d >= 7d)!
        final expiry = await correctionService.updateRecoveryRetentionDays(
          7,
          nowMs: tNow,
        );
        expect(expiry.deletedRecoveryRecords, 1);

        final listed7 = await correctionService.listRecoveryRecords(
          recordType: 'album',
          nowMs: tNow,
        );
        expect(listed7.length, 1);
        expect(listed7.first.record.recordId, recentBan.recordId);
        expect(listed7.first.remainingDays, 4); // 7 - 3 = 4 days left
        expect(listed7.first.retentionDays, 7);

        // Persistent native correction rule for expired alb-old MUST remain active!
        final oldRule = await db.selectSingleOrNullMap(
          'SELECT is_active FROM correction_rules WHERE rule_id = ?;',
          [oldBan.ruleId],
        );
        expect(oldRule?['is_active'], 1);
      },
    );

    test(
      'restoring within window restores favorites, timestamps, and relative order without overwriting subsequent user edits; rejoinNativeAlbumFromFileManagement restores index ONLY',
      () async {
        await _seedNativeAlbum(
          db,
          albumId: 'alb-anchor',
          folderRelPath: 'Res/Anchor',
          title: 'Anchor Album',
          tracks: const [
            _TrackSeed(
              trackId: 'a1',
              fileId: 'fa1',
              fileName: '01.flac',
              title: 'A1',
              trackNo: 1,
            ),
            _TrackSeed(
              trackId: 'a2',
              fileId: 'fa2',
              fileName: '02.flac',
              title: 'A2',
              trackNo: 2,
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'alb-restore',
          folderRelPath: 'Res/Restore',
          title: 'Restore Album',
          tracks: const [
            _TrackSeed(
              trackId: 's1',
              fileId: 'fs1',
              fileName: '01.flac',
              title: 'S1',
              trackNo: 1,
            ),
            _TrackSeed(
              trackId: 's2',
              fileId: 'fs2',
              fileName: '02.flac',
              title: 'S2',
              trackNo: 2,
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'alb-edited',
          folderRelPath: 'Res/Edited',
          title: 'Edited Album',
          tracks: const [
            _TrackSeed(
              trackId: 'e1',
              fileId: 'fe1',
              fileName: '01.flac',
              title: 'E1',
              trackNo: 1,
            ),
            _TrackSeed(
              trackId: 'e2',
              fileId: 'fe2',
              fileName: '02.flac',
              title: 'E2',
              trackNo: 2,
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'alb-rejoin',
          folderRelPath: 'Res/Rejoin',
          title: 'Rejoin Album',
          tracks: const [
            _TrackSeed(
              trackId: 'j1',
              fileId: 'fj1',
              fileName: '01.flac',
              title: 'J1',
              trackNo: 1,
            ),
          ],
        );

        // --- Part A1: Exact favorites, timestamps, and relative order restoration ---
        await libraryService.toggleTrackFavorite('a1', nowMs: 1000);
        await libraryService.toggleTrackFavorite('s1', nowMs: 1100);
        await libraryService.toggleTrackFavorite('a2', nowMs: 1200);
        await libraryService.toggleTrackFavorite('s2', nowMs: 1300);
        await libraryService.toggleAlbumFavorite('alb-restore', nowMs: 1400);

        final banRestore = await correctionService.removeNativeAlbumFromLibrary(
          'alb-restore',
          nowMs: 5000,
        );
        final restored = await correctionService.restoreAlbumRecord(
          banRestore.recordId,
          nowMs: 6000,
        );
        expect(restored.status, RestoreAlbumStatus.restored);
        expect(restored.restoredAlbumFavorite, isTrue);
        expect(restored.restoredTrackFavoriteCount, 2);

        // Check whole-album favorite exact original timestamp.
        final albFav = await db.selectSingleOrNullMap(
          'SELECT favorited_at_ms FROM album_favorites WHERE album_id = ?;',
          const ['alb-restore'],
        );
        expect(albFav?['favorited_at_ms'], 1400);

        // Check sys_favorites exact relative order [a1, s1, a2, s2] and original added_at_ms!
        final favOrder = await db.selectMaps(
          'SELECT track_id, added_at_ms FROM playlist_items '
          'WHERE playlist_id = ? ORDER BY sort_order ASC;',
          const [kSystemFavoritesPlaylistId],
        );
        expect(
          favOrder.map((r) => r['track_id']).toList(),
          ['a1', 's1', 'a2', 's2'],
        );
        expect(favOrder[1]['added_at_ms'], 1100);
        expect(favOrder[3]['added_at_ms'], 1300);

        // --- Part A2: Subsequent user edit (favorite_rev changed) is NOT overwritten ---
        await libraryService.toggleAlbumFavorite('alb-edited', nowMs: 2000);
        await libraryService.toggleTrackFavorite('e1', nowMs: 2100);
        await libraryService.toggleTrackFavorite('e2', nowMs: 2200);

        final banEdited = await correctionService.removeNativeAlbumFromLibrary(
          'alb-edited',
          nowMs: 7000,
        );

        // Simulate subsequent user favorite edits on alb-edited & e2 (bumping favorite_rev).
        await db.runWriteTransaction<void>((tx) async {
          await tx.update(
            'UPDATE albums SET favorite_rev = favorite_rev + 1 '
            'WHERE album_id = ?;',
            const ['alb-edited'],
          );
          await tx.update(
            'UPDATE tracks SET favorite_rev = favorite_rev + 1 '
            'WHERE track_id = ?;',
            const ['e2'],
          );
        });

        final restoredEdited = await correctionService.restoreAlbumRecord(
          banEdited.recordId,
          nowMs: 8000,
        );
        expect(restoredEdited.status, RestoreAlbumStatus.restored);
        // Only untouched e1 is restored; alb-edited whole-star and e2 are NOT overwritten!
        expect(restoredEdited.restoredAlbumFavorite, isFalse);
        expect(restoredEdited.restoredTrackFavoriteCount, 1);

        final editedAlbFav = await db.selectSingleOrNullMap(
          'SELECT 1 FROM album_favorites WHERE album_id = ?;',
          const ['alb-edited'],
        );
        expect(editedAlbFav, isNull);
        final e1Fav = await db.selectSingleOrNullMap(
          'SELECT added_at_ms FROM playlist_items '
          'WHERE playlist_id = ? AND track_id = ?;',
          const [kSystemFavoritesPlaylistId, 'e1'],
        );
        final e2Fav = await db.selectSingleOrNullMap(
          'SELECT added_at_ms FROM playlist_items '
          'WHERE playlist_id = ? AND track_id = ?;',
          const [kSystemFavoritesPlaylistId, 'e2'],
        );
        expect(e1Fav?['added_at_ms'], 2100);
        expect(e2Fav, isNull);

        // --- Part B: File Management rejoin restores index ONLY (NO old favorites!) ---
        await libraryService.toggleAlbumFavorite('alb-rejoin', nowMs: 3000);
        await libraryService.toggleTrackFavorite('j1', nowMs: 3100);
        final banRejoin = await correctionService.removeNativeAlbumFromLibrary(
          'alb-rejoin',
          nowMs: 9000,
        );

        final rejoined =
            await correctionService.rejoinNativeAlbumFromFileManagement(
          'alb-rejoin',
          nowMs: 10000,
        );
        expect(rejoined.status, RejoinAlbumStatus.rejoined);
        expect(rejoined.restoredTrackCount, 1);

        final rejoinedAlb = await db.selectSingleOrNullMap(
          'SELECT status FROM albums WHERE album_id = ?;',
          const ['alb-rejoin'],
        );
        final rejoinedTrack = await db.selectSingleOrNullMap(
          'SELECT status FROM tracks WHERE track_id = ?;',
          const ['j1'],
        );
        expect(rejoinedAlb?['status'], 'active');
        expect(rejoinedTrack?['status'], 'active');

        // Old whole-album & single-track favorites MUST NOT be restored!
        expect(
          await db.selectSingleOrNullMap(
            'SELECT 1 FROM album_favorites WHERE album_id = ?;',
            const ['alb-rejoin'],
          ),
          isNull,
        );
        expect(
          await db.selectSingleOrNullMap(
            'SELECT 1 FROM playlist_items '
            'WHERE playlist_id = ? AND track_id = ?;',
            const [kSystemFavoritesPlaylistId, 'j1'],
          ),
          isNull,
        );
        // Recovery record is consumed so it can't restore old favorites later.
        final consumedRec = await db.selectSingleOrNullMap(
          'SELECT status FROM recovery_records WHERE record_id = ?;',
          [banRejoin.recordId],
        );
        expect(consumedRec?['status'], 'restored');
      },
    );

    test(
      'custom folder album cancel removes ONLY that definition & its whole-album star (leaving single-track stars, native album, parent/child custom albums, playlists, playback untouched)',
      () async {
        // Seed nested folders: BoxSet/Disc1/01.flac and BoxSet/Disc1/Bonus/02.flac.
        await _seedNativeAlbum(
          db,
          albumId: 'native-disc1',
          folderRelPath: 'BoxSet/Disc1',
          title: 'Disc 1 Native',
          tracks: const [
            _TrackSeed(
              trackId: 't-sub',
              fileId: 'f-sub',
              fileName: '01.flac',
              title: 'Sub Track',
              trackNo: 1,
            ),
          ],
        );
        await _seedNativeAlbum(
          db,
          albumId: 'native-bonus',
          folderRelPath: 'BoxSet/Disc1/Bonus',
          title: 'Bonus Native',
          tracks: const [
            _TrackSeed(
              trackId: 't-deep',
              fileId: 'f-deep',
              fileName: '02.flac',
              title: 'Deep Track',
              trackNo: 1,
            ),
          ],
        );

        // Create parent, target, and child custom folder albums.
        final parentRes = await correctionService.createCustomFolderAlbum(
          'BoxSet',
          customTitle: 'BoxSet Custom',
          nowMs: 1000,
        );
        final midRes = await correctionService.createCustomFolderAlbum(
          'BoxSet/Disc1',
          customTitle: 'Disc1 Custom',
          nowMs: 1100,
        );
        final childRes = await correctionService.createCustomFolderAlbum(
          'BoxSet/Disc1/Bonus',
          customTitle: 'Bonus Custom',
          nowMs: 1200,
        );
        expect(parentRes.isCreated, isTrue);
        expect(midRes.isCreated, isTrue);
        expect(childRes.isCreated, isTrue);
        expect(midRes.linkedTrackCount, 2); // recursive: t-sub + t-deep

        final parentId = parentRes.album!.albumId;
        final midId = midRes.album!.albumId;
        final childId = childRes.album!.albumId;

        // Favorite whole albums (parent, mid, child, native) + single tracks.
        await libraryService.toggleAlbumFavorite(parentId, nowMs: 2000);
        await libraryService.toggleAlbumFavorite(midId, nowMs: 2100);
        await libraryService.toggleAlbumFavorite(childId, nowMs: 2200);
        await libraryService.toggleAlbumFavorite('native-disc1', nowMs: 2300);
        await libraryService.toggleTrackFavorite('t-sub', nowMs: 2400);
        await libraryService.toggleTrackFavorite('t-deep', nowMs: 2500);

        // Add tracks to a user playlist.
        final pl = await playlistService.createPlaylist('Roadtrip', nowMs: 2600);
        await playlistService.addTracksToPlaylists(
          trackIds: const ['t-sub', 't-deep'],
          playlistIds: [pl.playlistId],
          nowMs: 2700,
        );

        // Start playback of t-sub!
        await controller.playFromContext(
          sourceKind: ContextSourceKind.albumFull,
          sourceId: midId,
          title: 'Disc1 Custom',
          trackIds: const ['t-sub', 't-deep'],
          startIndex: 0,
        );
        await _settle(controller);
        final activeTokenBefore = controller.activePlaybackToken;

        // Cancel ONLY mid custom folder album (`BoxSet/Disc1`).
        final cancelRes = await correctionService.cancelCustomFolderAlbum(
          midId,
          nowMs: 5000,
        );
        expect(cancelRes.hadAlbumFavorite, isTrue);

        // 1. Mid custom album is cancelled, its album_links and own whole-album star removed.
        final midRow = await db.selectSingleOrNullMap(
          'SELECT status FROM albums WHERE album_id = ?;',
          [midId],
        );
        expect(midRow?['status'], 'cancelled_custom');
        expect(
          await db.selectMaps(
            'SELECT * FROM album_links WHERE album_id = ?;',
            [midId],
          ),
          isEmpty,
        );
        expect(
          await db.selectSingleOrNullMap(
            'SELECT 1 FROM album_favorites WHERE album_id = ?;',
            [midId],
          ),
          isNull,
        );

        // 2. Single-track stars are completely UNTOUCHED.
        final favTracks = await db.selectMaps(
          'SELECT track_id FROM playlist_items WHERE playlist_id = ? '
          'ORDER BY sort_order ASC;',
          const [kSystemFavoritesPlaylistId],
        );
        expect(favTracks.map((r) => r['track_id']).toList(), ['t-sub', 't-deep']);

        // 3. Native albums remain active & whole-album favorited.
        final nativeRow = await db.selectSingleOrNullMap(
          'SELECT status FROM albums WHERE album_id = ?;',
          const ['native-disc1'],
        );
        expect(nativeRow?['status'], 'active');
        expect(
          await db.selectSingleOrNullMap(
            'SELECT 1 FROM album_favorites WHERE album_id = ?;',
            const ['native-disc1'],
          ),
          isNotNull,
        );

        // 4. Parent & child custom folder albums remain active, linked, and favorited!
        for (final survivingId in [parentId, childId]) {
          final row = await db.selectSingleOrNullMap(
            'SELECT status FROM albums WHERE album_id = ?;',
            [survivingId],
          );
          expect(row?['status'], 'active');
          expect(
            await db.selectSingleOrNullMap(
              'SELECT 1 FROM album_favorites WHERE album_id = ?;',
              [survivingId],
            ),
            isNotNull,
          );
          final links = await db.selectMaps(
            'SELECT track_id FROM album_links WHERE album_id = ?;',
            [survivingId],
          );
          expect(links, isNotEmpty);
        }

        // 5. User playlist remains intact.
        final plItems = await db.selectMaps(
          'SELECT track_id FROM playlist_items WHERE playlist_id = ? '
          'ORDER BY sort_order ASC;',
          [pl.playlistId],
        );
        expect(plItems.map((r) => r['track_id']).toList(), ['t-sub', 't-deep']);

        // 6. Active playback continues completely uninterrupted!
        expect(controller.currentState.isPlaying, isTrue);
        expect(controller.currentState.currentTrack?.track.trackId, 't-sub');
        expect(controller.activePlaybackToken, activeTokenBefore);
      },
    );

    test(
      'rebuilding custom folder album on same root while recovery is active detects CustomAlbumRebuildConflict and supports both Restore Old and Abandon+Create New',
      () async {
        await _seedNativeAlbum(
          db,
          albumId: 'nat-root',
          folderRelPath: 'Collections/BestOf',
          title: 'Best Of Native',
          tracks: const [
            _TrackSeed(
              trackId: 'bo-1',
              fileId: 'fbo-1',
              fileName: '01.flac',
              title: 'Best 1',
              trackNo: 1,
            ),
            _TrackSeed(
              trackId: 'bo-2',
              fileId: 'fbo-2',
              fileName: '02.flac',
              title: 'Best 2',
              trackNo: 2,
            ),
          ],
        );

        // Create, favorite, then cancel custom folder album on Collections/BestOf.
        final created = await correctionService.createCustomFolderAlbum(
          'Collections/BestOf',
          customTitle: 'Original Best Of',
          nowMs: 1000,
        );
        expect(created.isCreated, isTrue);
        final origAlbumId = created.album!.albumId;
        await libraryService.toggleAlbumFavorite(origAlbumId, nowMs: 1500);

        final cancel1 = await correctionService.cancelCustomFolderAlbum(
          origAlbumId,
          nowMs: 2000,
        );

        // Attempting to rebuild on same root while recovery is active detects collision!
        final conflictRes = await correctionService.createCustomFolderAlbum(
          'Collections/BestOf',
          nowMs: 3000,
        );
        expect(conflictRes.status, CreateCustomAlbumStatus.rebuildConflict);
        expect(conflictRes.rebuildConflict, isNotNull);
        expect(conflictRes.rebuildConflict!.recoveryRecordId, cancel1.recordId);
        expect(conflictRes.rebuildConflict!.cancelledAlbumId, origAlbumId);
        expect(conflictRes.rebuildConflict!.folderRelPath, 'Collections/BestOf');

        // --- Option 1: Restore Old ---
        final restored = await correctionService.restoreAlbumRecord(
          conflictRes.rebuildConflict!.recoveryRecordId,
          nowMs: 3500,
        );
        expect(restored.status, RestoreAlbumStatus.restored);
        expect(restored.albumId, origAlbumId);
        expect(restored.restoredAlbumFavorite, isTrue);

        final restoredFav = await db.selectSingleOrNullMap(
          'SELECT favorited_at_ms FROM album_favorites WHERE album_id = ?;',
          [origAlbumId],
        );
        expect(restoredFav?['favorited_at_ms'], 1500);
        final restoredLinks = await db.selectMaps(
          'SELECT track_id FROM album_links WHERE album_id = ?;',
          [origAlbumId],
        );
        expect(restoredLinks.length, 2);

        // --- Option 2: Cancel again, detect collision, then Abandon + Create New ---
        final cancel2 = await correctionService.cancelCustomFolderAlbum(
          origAlbumId,
          nowMs: 4000,
        );
        final conflict2 = await correctionService.createCustomFolderAlbum(
          'Collections/BestOf',
          nowMs: 4500,
        );
        expect(conflict2.status, CreateCustomAlbumStatus.rebuildConflict);

        final fresh = await correctionService.createCustomFolderAlbum(
          'Collections/BestOf',
          customTitle: 'Fresh Best Of',
          abandonExistingRecovery: true,
          nowMs: 5000,
        );
        expect(fresh.status, CreateCustomAlbumStatus.created);
        expect(fresh.album, isNotNull);
        expect(fresh.album!.albumId, isNot(origAlbumId));
        expect(fresh.album!.titleDisplay, 'Fresh Best Of');
        expect(fresh.linkedTrackCount, 2);

        // New custom album does NOT inherit the old whole-album star.
        expect(
          await db.selectSingleOrNullMap(
            'SELECT 1 FROM album_favorites WHERE album_id = ?;',
            [fresh.album!.albumId],
          ),
          isNull,
        );

        // Old cancel_custom rule is released & old recovery record is deleted.
        final oldRule = await db.selectSingleOrNullMap(
          'SELECT is_active FROM correction_rules WHERE rule_id = ?;',
          [cancel2.ruleId],
        );
        expect(oldRule?['is_active'], 0);
        final oldRec = await db.selectSingleOrNullMap(
          'SELECT 1 FROM recovery_records WHERE record_id = ?;',
          [cancel2.recordId],
        );
        expect(oldRec, isNull);
      },
    );
  });
}

import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/data/db/fidelune_queries.dart';
import 'package:fidelune/data/db/schema_v1_ddl.dart';
import 'package:fidelune/domain/categories/category_service.dart';
import 'package:fidelune/domain/identity/path_and_identity.dart';
import 'package:fidelune/domain/playlists/playlist_service.dart';
import 'package:fidelune/domain/search/search_service.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _seedAlbumAndTracks(
  FideluneDatabase db, {
  required String albumId,
  required String folderRelPath,
  required String title,
  String artist = 'Artist',
  String? coverSha,
  int addedAtMs = 1000,
  String albumStatus = 'active',
  required List<
      ({
        String trackId,
        String fileId,
        String fileName,
        String title,
        String artist,
        int trackNo,
        int durationMs,
        String? trackArtSha,
        String trackStatus,
        String fileStatus,
      })> tracks,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, artist_display, cover_artwork_sha256,
  status, added_at_ms, updated_at_ms
)
VALUES (?, 'local', 'native', ?, ?, ?, ?, ?, ?, ?, ?, ?);''',
      <Object?>[
        albumId,
        OriginKeyBuilder.nativeDir(folderRelPath, title),
        folderRelPath,
        title,
        title,
        artist,
        coverSha,
        albumStatus,
        addedAtMs,
        addedAtMs,
      ],
    );

    for (final t in tracks) {
      final uri = folderRelPath.isEmpty
          ? t.fileName
          : '$folderRelPath/${t.fileName}';
      await tx.insert(
        '''
INSERT INTO physical_files(
  file_id, source_type, source_uri, file_size_bytes, mtime_ns,
  codec, is_lossless, sample_rate, bit_depth, channels, duration_ms,
  artwork_sha256, status, created_at_ms, updated_at_ms
)
VALUES (?, 'local', ?, 1024, 100, 'flac', 1, 44100, 16, 2, ?, ?, ?, ?, ?);''',
        <Object?>[
          t.fileId,
          uri,
          t.durationMs,
          t.trackArtSha,
          t.fileStatus,
          addedAtMs,
          addedAtMs,
        ],
      );

      await tx.insert(
        '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, title_raw, artist_raw, album_raw,
  disc_number, track_number, duration_ms, audio_badge, artwork_sha256,
  status, added_at_ms, updated_at_ms
)
VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?, 'cd', ?, ?, ?, ?);''',
        <Object?>[
          t.trackId,
          t.fileId,
          albumId,
          t.title,
          t.artist,
          title,
          t.trackNo,
          t.durationMs,
          t.trackArtSha,
          t.trackStatus,
          addedAtMs,
          addedAtMs,
        ],
      );
    }
  });
}

void main() {
  group('CategoryService', () {
    late FideluneDatabase db;
    late CategoryService categoryService;
    late SearchService searchService;

    setUp(() async {
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      categoryService = CategoryService(db);
      searchService = SearchService(db);

      await _seedAlbumAndTracks(
        db,
        albumId: 'alb-1',
        folderRelPath: 'Classical/Mahler',
        title: 'Symphony No. 5',
        artist: 'Gustav Mahler',
        coverSha: 'sha_alb_1',
        addedAtMs: 2000,
        tracks: const [
          (
            trackId: 't-1',
            fileId: 'f-1',
            fileName: '01.flac',
            title: 'I. Trauermarsch',
            artist: 'Gustav Mahler',
            trackNo: 1,
            durationMs: 700000,
            trackArtSha: 'sha_t_1',
            trackStatus: 'active',
            fileStatus: 'active',
          ),
          (
            trackId: 't-2',
            fileId: 'f-2',
            fileName: '02.flac',
            title: 'II. Stürmisch bewegt',
            artist: 'Gustav Mahler',
            trackNo: 2,
            durationMs: 800000,
            trackArtSha: null,
            trackStatus: 'active',
            fileStatus: 'active',
          ),
        ],
      );

      await _seedAlbumAndTracks(
        db,
        albumId: 'alb-2',
        folderRelPath: 'Jazz/Evans',
        title: 'Waltz for Debby',
        artist: 'Bill Evans',
        coverSha: 'sha_alb_2',
        addedAtMs: 3000,
        tracks: const [
          (
            trackId: 't-3',
            fileId: 'f-3',
            fileName: '01.flac',
            title: 'My Foolish Heart',
            artist: 'Bill Evans',
            trackNo: 1,
            durationMs: 296000,
            trackArtSha: null,
            trackStatus: 'active',
            fileStatus: 'active',
          ),
        ],
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('createManualCategory validates uniqueness, syncs FTS, and lists with counts & cover', () async {
      // Rejects empty name & invalid dimension.
      await expectLater(
        categoryService.createManualCategory(CategoryDimensions.genre, '   '),
        throwsA(isA<CategoryValidationException>()),
      );
      await expectLater(
        categoryService.createManualCategory('invalid_dim', 'Rock'),
        throwsA(isA<CategoryValidationException>()),
      );

      final mahler = await categoryService.createManualCategory(
        CategoryDimensions.personGroup,
        '  Gustav Mahler  ',
        roleHint: 'Composer',
        nowMs: 5000,
      );
      expect(mahler.nameDisplay, 'Gustav Mahler');
      expect(mahler.nameNorm, 'gustav mahler');
      expect(mahler.roleHint, 'Composer');
      expect(mahler.source, 'manual');

      // Duplicate normalized name in same dimension rejected.
      await expectLater(
        categoryService.createManualCategory(
          CategoryDimensions.personGroup,
          'gustav   MAHLER',
        ),
        throwsA(isA<CategoryNameConflictException>()),
      );

      // Same name in different dimension is allowed.
      final genreSameName = await categoryService.createManualCategory(
        CategoryDimensions.genre,
        'Gustav Mahler',
      );
      expect(genreSameName.dimension, CategoryDimensions.genre);

      // Searchable via FTS immediately.
      final searchRes = await searchService.searchMusic(
        'mahler',
        scope: MusicSearchScope.personal,
        querySeq: 1,
      );
      expect(searchRes.peopleAndGroups.map((e) => e.entityId), [mahler.categoryId]);

      // Attach t-1 (no favorites anywhere!).
      final plan = await categoryService.prepareBatchCategoryEdit(['t-1']);
      await categoryService.commitBatchCategoryEdit(
        plan,
        {mahler.categoryId: BatchCategoryAction.add},
        nowMs: 5100,
      );

      final listed = await categoryService
          .listCategoriesByDimension(CategoryDimensions.personGroup);
      expect(listed.length, 1);
      expect(listed.first.albumCount, 1);
      expect(listed.first.trackCount, 1);
      expect(listed.first.representativeCoverSha256, 'sha_t_1');

      // B3-4: Matching albums & tracks shown with NO favorite filter.
      final albums = await categoryService.getCategoryAlbums(mahler.categoryId);
      expect(albums.map((a) => a.albumId), ['alb-1']);
      final tracks = await categoryService.getCategoryTracks(mahler.categoryId);
      expect(tracks.map((t) => t.track.trackId), ['t-1']);
    });

    test('suppressCategory + restoreCategoryRecord handles conflict, rename, expiry & FTS', () async {
      final classical = await categoryService.createManualCategory(
        CategoryDimensions.genre,
        'Classical',
        nowMs: 10000,
      );

      final plan = await categoryService.prepareBatchCategoryEdit(['t-1', 't-2']);
      await categoryService.commitBatchCategoryEdit(
        plan,
        {classical.categoryId: BatchCategoryAction.add},
        nowMs: 10100,
      );

      final suppressed = await categoryService.suppressCategory(
        classical.categoryId,
        nowMs: 20000,
      );
      expect(suppressed.frozenTrackCount, 2);

      // Suppressed category disappears from active list & search.
      final activeGenres =
          await categoryService.listCategoriesByDimension(CategoryDimensions.genre);
      expect(activeGenres, isEmpty);
      final searchAfterSuppress = await searchService.searchMusic(
        'classical',
        scope: MusicSearchScope.personal,
        querySeq: 2,
      );
      expect(searchAfterSuppress.genres, isEmpty);

      // Creating a new active category with the same name causes restore conflict.
      final replacement = await categoryService.createManualCategory(
        CategoryDimensions.genre,
        'CLASSICAL',
        nowMs: 21000,
      );

      final conflictRes = await categoryService.restoreCategoryRecord(
        suppressed.recordId,
        nowMs: 22000,
      );
      expect(conflictRes.status, RestoreCategoryStatus.nameConflict);
      expect(conflictRes.conflict, isNotNull);
      expect(conflictRes.conflict!.conflictingCategoryId, replacement.categoryId);

      // Resolve with a new name -> restores category, associations, releases rule, syncs FTS.
      final restored = await categoryService.restoreCategoryRecord(
        suppressed.recordId,
        resolvedNewName: 'Late Romantic',
        nowMs: 23000,
      );
      expect(restored.status, RestoreCategoryStatus.restored);
      expect(restored.restoredCategory!.nameDisplay, 'Late Romantic');
      expect(restored.restoredTrackCount, 2);

      final tracksAfterRestore =
          await categoryService.getCategoryTracks(classical.categoryId);
      expect(tracksAfterRestore.map((t) => t.track.trackId), ['t-1', 't-2']);

      final searchAfterRestore = await searchService.searchMusic(
        'romantic',
        scope: MusicSearchScope.personal,
        querySeq: 3,
      );
      expect(
        searchAfterRestore.genres.map((e) => e.entityId),
        [classical.categoryId],
      );

      // Verify rule released and record marked restored.
      final ruleRow = await db.selectSingleOrNullMap(
        'SELECT is_active, released_at_ms FROM correction_rules WHERE rule_id = ?;',
        [suppressed.ruleId],
      );
      expect(ruleRow!['is_active'], 0);
      expect(ruleRow['released_at_ms'], 23000);

      // Verify expiry blocks restore.
      final tempCat = await categoryService.createManualCategory(
        CategoryDimensions.genre,
        'TempGenre',
        nowMs: 30000,
      );
      final sup2 = await categoryService.suppressCategory(
        tempCat.categoryId,
        nowMs: 31000,
      );
      final expiredRes = await categoryService.restoreCategoryRecord(
        sup2.recordId,
        nowMs: 31000 + 31 * 86400000, // beyond default 30-day retention
      );
      expect(expiredRes.status, RestoreCategoryStatus.expiredOrNotFound);
    });

    test('folder suggestions: list, accept (create & reuse), dismiss', () async {
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          '''
INSERT INTO folder_category_suggestions(
  suggestion_id, folder_rel_path, dimension, suggested_name, suggested_norm,
  status, created_at_ms
)
VALUES
  ('sug-1', 'Classical/Mahler', 'person_group', 'Mahler', 'mahler', 'pending', 100),
  ('sug-2', 'Jazz/Evans', 'genre', 'Jazz', 'jazz', 'pending', 200);''',
        );
      });

      final pending = await categoryService.listPendingFolderSuggestions();
      expect(pending.map((s) => s.suggestionId), ['sug-2', 'sug-1']);

      final accepted = await categoryService.acceptFolderSuggestion(
        'sug-1',
        nowMs: 40000,
      );
      expect(accepted.createdNewCategory, isTrue);
      expect(accepted.attachedTrackCount, 2); // t-1 and t-2 under Classical/Mahler

      final tracks =
          await categoryService.getCategoryTracks(accepted.category.categoryId);
      expect(tracks.map((t) => t.track.trackId), ['t-1', 't-2']);

      // Dismiss sug-2.
      await categoryService.dismissFolderSuggestion('sug-2');
      final remainingPending =
          await categoryService.listPendingFolderSuggestions();
      expect(remainingPending, isEmpty);
    });

    test('audit 09 batch 3-state editor writes ONLY delta and aborts on TargetDriftException', () async {
      final cAll = await categoryService.createManualCategory(
        CategoryDimensions.genre,
        'AllCat',
        nowMs: 1000,
      );
      final cPartial = await categoryService.createManualCategory(
        CategoryDimensions.genre,
        'PartialCat',
        nowMs: 1001,
      );
      final cNone = await categoryService.createManualCategory(
        CategoryDimensions.genre,
        'NoneCat',
        nowMs: 1002,
      );

      // Seed initial auto_tag links: cAll on t-1,t-2; cPartial on t-1 only.
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          '''
INSERT INTO track_categories(track_id, category_id, source, is_excluded, updated_at_ms)
VALUES
  ('t-1', ?, 'auto_tag', 0, 1500),
  ('t-2', ?, 'auto_tag', 0, 1500),
  ('t-1', ?, 'auto_tag', 0, 1500);''',
          [cAll.categoryId, cAll.categoryId, cPartial.categoryId],
        );
      });

      final plan = await categoryService.prepareBatchCategoryEdit(
        ['t-1', 't-2', 't-1'], // duplicate deduped!
      );
      expect(plan.targetTrackIds, ['t-1', 't-2']);
      expect(plan.stateByCategoryId[cAll.categoryId], BatchCategoryState.all);
      expect(
        plan.stateByCategoryId[cPartial.categoryId],
        BatchCategoryState.partial,
      );
      expect(plan.stateByCategoryId[cNone.categoryId], BatchCategoryState.none);

      // Commit: keep cPartial, add cNone, remove cAll (and add cPartial? no, test remove cPartial!).
      final res = await categoryService.commitBatchCategoryEdit(
        plan,
        {
          cAll.categoryId: BatchCategoryAction.remove,
          cPartial.categoryId: BatchCategoryAction.keep,
          cNone.categoryId: BatchCategoryAction.add,
        },
        nowMs: 5000,
      );
      expect(res.addedLinksCount, 2); // cNone added to t-1, t-2
      expect(res.removedLinksCount, 2); // cAll explicitly excluded on t-1, t-2

      // Verify cPartial was untouched (still auto_tag @ 1500, no row on t-2).
      final partialRows = await db.selectMaps(
        'SELECT track_id, source, is_excluded, updated_at_ms '
        'FROM track_categories WHERE category_id = ? ORDER BY track_id;',
        [cPartial.categoryId],
      );
      expect(partialRows.length, 1);
      expect(partialRows.first['track_id'], 't-1');
      expect(partialRows.first['source'], 'auto_tag');
      expect(partialRows.first['updated_at_ms'], 1500);

      // Verify cAll has explicit manual exclusion (source='manual', is_excluded=1).
      final allRows = await db.selectMaps(
        'SELECT track_id, source, is_excluded FROM track_categories '
        'WHERE category_id = ? ORDER BY track_id;',
        [cAll.categoryId],
      );
      expect(allRows.length, 2);
      for (final r in allRows) {
        expect(r['source'], 'manual');
        expect(r['is_excluded'], 1);
      }

      // Verify cNone has manual inclusion (source='manual', is_excluded=0).
      final noneRows = await db.selectMaps(
        'SELECT track_id, source, is_excluded FROM track_categories '
        'WHERE category_id = ? ORDER BY track_id;',
        [cNone.categoryId],
      );
      expect(noneRows.length, 2);
      for (final r in noneRows) {
        expect(r['source'], 'manual');
        expect(r['is_excluded'], 0);
      }

      // Prepare another plan, then mutate t-2 status -> TargetDriftException!
      final plan2 =
          await categoryService.prepareBatchCategoryEdit(['t-1', 't-2']);
      await db.runWriteTransaction<void>((tx) async {
        await tx.update(
          "UPDATE tracks SET status = 'removed_from_library' WHERE track_id = 't-2';",
        );
      });

      await expectLater(
        categoryService.commitBatchCategoryEdit(
          plan2,
          {cAll.categoryId: BatchCategoryAction.add},
        ),
        throwsA(isA<TargetDriftException>()),
      );
    });
  });

  group('PlaylistService', () {
    late FideluneDatabase db;
    late PlaylistService playlistService;
    late SearchService searchService;

    setUp(() async {
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      playlistService = PlaylistService(db);
      searchService = SearchService(db);

      await _seedAlbumAndTracks(
        db,
        albumId: 'alb-a',
        folderRelPath: 'Pop/A',
        title: 'Album A',
        artist: 'Artist A',
        coverSha: 'cov_a',
        addedAtMs: 1000,
        tracks: const [
          (
            trackId: 't1',
            fileId: 'f1',
            fileName: '01.flac',
            title: 'Delta',
            artist: 'Zeta',
            trackNo: 1,
            durationMs: 180000,
            trackArtSha: 'cov_1',
            trackStatus: 'active',
            fileStatus: 'active',
          ),
          (
            trackId: 't2',
            fileId: 'f2',
            fileName: '02.flac',
            title: 'Alpha',
            artist: 'Beta',
            trackNo: 2,
            durationMs: 200000,
            trackArtSha: 'cov_1', // duplicate artwork SHA!
            trackStatus: 'active',
            fileStatus: 'active',
          ),
          (
            trackId: 't3',
            fileId: 'f3',
            fileName: '03.flac',
            title: 'Charlie',
            artist: 'Alpha',
            trackNo: 3,
            durationMs: 210000,
            trackArtSha: 'cov_2',
            trackStatus: 'active',
            fileStatus: 'active',
          ),
        ],
      );

      await _seedAlbumAndTracks(
        db,
        albumId: 'alb-b',
        folderRelPath: 'Pop/B',
        title: 'Album B',
        artist: 'Artist B',
        coverSha: null,
        addedAtMs: 2000,
        tracks: const [
          (
            trackId: 't4',
            fileId: 'f4',
            fileName: '01.flac',
            title: 'Bravo',
            artist: 'Gamma',
            trackNo: 1,
            durationMs: 220000,
            trackArtSha: 'cov_3',
            trackStatus: 'active',
            fileStatus: 'active',
          ),
          (
            trackId: 't5',
            fileId: 'f5',
            fileName: '02.flac',
            title: 'Echo',
            artist: 'Delta',
            trackNo: 2,
            durationMs: 230000,
            trackArtSha: null, // missing artwork!
            trackStatus: 'active',
            fileStatus: 'active',
          ),
          (
            trackId: 't6',
            fileId: 'f6',
            fileName: '03.flac',
            title: 'Foxtrot',
            artist: 'Epsilon',
            trackNo: 3,
            durationMs: 240000,
            trackArtSha: 'cov_4',
            trackStatus: 'active',
            fileStatus: 'active',
          ),
        ],
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('protects sys_favorites & reserved names, CRUD syncs FTS, lists in order', () async {
      await expectLater(
        playlistService.createPlaylist('   '),
        throwsA(isA<PlaylistValidationException>()),
      );
      await expectLater(
        playlistService.createPlaylist('收藏'),
        throwsA(isA<PlaylistValidationException>()),
      );
      await expectLater(
        playlistService.createPlaylist('播放历史'),
        throwsA(isA<PlaylistValidationException>()),
      );
      await expectLater(
        playlistService.renamePlaylist(kSystemFavoritesPlaylistId, 'Renamed'),
        throwsA(isA<ProtectedPlaylistException>()),
      );
      await expectLater(
        playlistService.deletePlaylist(kSystemFavoritesPlaylistId),
        throwsA(isA<ProtectedPlaylistException>()),
      );

      final p1 = await playlistService.createPlaylist('Late Night', nowMs: 100);
      final p2 = await playlistService.createPlaylist('Morning Fog', nowMs: 200);

      await expectLater(
        playlistService.createPlaylist('  late   night '),
        throwsA(isA<PlaylistNameConflictException>()),
      );

      final listed = await playlistService.listPlaylists();
      expect(listed.map((p) => p.playlistId), [
        kSystemFavoritesPlaylistId,
        kVirtualPlayHistoryPlaylistId,
        p2.playlistId, // created_at_ms DESC
        p1.playlistId,
      ]);

      final renamed = await playlistService.renamePlaylist(
        p1.playlistId,
        'Midnight Rain',
        nowMs: 300,
      );
      expect(renamed.name, 'Midnight Rain');

      final searchAfterRename = await searchService.searchMusic(
        'midnight',
        scope: MusicSearchScope.personal,
        querySeq: 1,
      );
      expect(
        searchAfterRename.playlists.map((e) => e.entityId),
        [p1.playlistId],
      );

      await playlistService.deletePlaylist(p1.playlistId);
      final searchAfterDelete = await searchService.searchMusic(
        'midnight',
        scope: MusicSearchScope.personal,
        querySeq: 2,
      );
      expect(searchAfterDelete.playlists, isEmpty);
    });

    test('P12 A cover spec follows saved sort_order, skips missing & duplicate SHAs, unaffected by temp sort', () async {
      final pl = await playlistService.createPlaylist('Covers', nowMs: 1000);
      expect(
        await playlistService.getPlaylistCoverSpec(pl.playlistId),
        const PlaylistCoverSpec.empty(),
      );

      // Add t5 (missing cover) -> still empty.
      await playlistService.addTracksToPlaylists(
        trackIds: ['t5'],
        playlistIds: [pl.playlistId],
        nowMs: 1100,
      );
      expect(
        await playlistService.getPlaylistCoverSpec(pl.playlistId),
        const PlaylistCoverSpec.empty(),
      );

      // Add t1 (cov_1), t2 (cov_1 dup), t3 (cov_2), t4 (cov_3) -> 3 distinct -> single(cov_1).
      await playlistService.addTracksToPlaylists(
        trackIds: ['t1', 't2', 't3', 't4'],
        playlistIds: [pl.playlistId],
        nowMs: 1200,
      );
      expect(
        await playlistService.getPlaylistCoverSpec(pl.playlistId),
        PlaylistCoverSpec.single('cov_1'),
      );

      // Add t6 (cov_4) -> 4 distinct -> quad([cov_1, cov_2, cov_3, cov_4]).
      await playlistService.addTracksToPlaylists(
        trackIds: ['t6'],
        playlistIds: [pl.playlistId],
        nowMs: 1300,
      );
      expect(
        await playlistService.getPlaylistCoverSpec(pl.playlistId),
        PlaylistCoverSpec.quad(const ['cov_1', 'cov_2', 'cov_3', 'cov_4']),
      );

      // Viewing with temporary trackTitle sort does NOT alter saved cover spec.
      final titleSorted = await playlistService.getPlaylistTracks(
        pl.playlistId,
        sort: PlaylistSortOption.trackTitle,
      );
      expect(
        titleSorted.map((e) => e.track.titleRaw),
        ['Alpha', 'Bravo', 'Charlie', 'Delta', 'Echo', 'Foxtrot'],
      );
      expect(
        await playlistService.getPlaylistCoverSpec(pl.playlistId),
        PlaylistCoverSpec.quad(const ['cov_1', 'cov_2', 'cov_3', 'cov_4']),
      );
    });

    test('getPlaylistTracks surfaces grayed rows with exact P6 C labels & removeTrackFromPlaylist removes only that row', () async {
      final p1 = await playlistService.createPlaylist('P1', nowMs: 1000);
      final p2 = await playlistService.createPlaylist('P2', nowMs: 1001);

      await playlistService.addTracksToPlaylists(
        trackIds: ['t1', 't2', 't3'],
        playlistIds: [p1.playlistId, p2.playlistId],
        nowMs: 1100,
      );

      // Mark t1 removed_from_library, f2 missing_file, f3 replaced_conflict.
      await db.runWriteTransaction<void>((tx) async {
        await tx.update(
          "UPDATE tracks SET status = 'removed_from_library' WHERE track_id = 't1';",
        );
        await tx.update(
          "UPDATE physical_files SET status = 'missing_file' WHERE file_id = 'f2';",
        );
        await tx.update(
          "UPDATE physical_files SET status = 'replaced_conflict' WHERE file_id = 'f3';",
        );
      });

      final items = await playlistService.getPlaylistTracks(p1.playlistId);
      expect(items.length, 3);
      expect(items[0].isGrayed, isTrue);
      expect(items[0].unavailableReasonLabel, '已从曲库移除');
      expect(items[1].isGrayed, isTrue);
      expect(items[1].unavailableReasonLabel, '原始文件缺失');
      expect(items[2].isGrayed, isTrue);
      expect(items[2].unavailableReasonLabel, '原始文件缺失');

      // Remove t1 from p1 ONLY -> p2 still has t1 and tracks table still has t1!
      final removed =
          await playlistService.removeTrackFromPlaylist(p1.playlistId, 't1');
      expect(removed, isTrue);

      final p1After = await playlistService.getPlaylistTracks(p1.playlistId);
      final p2After = await playlistService.getPlaylistTracks(p2.playlistId);
      expect(p1After.map((e) => e.trackId), ['t2', 't3']);
      expect(p2After.map((e) => e.trackId), ['t1', 't2', 't3']);
    });

    test('audit 09 addTracksToPlaylists rejects sys_favorites, dedups preserving position & added_at_ms, rolls back on drift', () async {
      final p1 = await playlistService.createPlaylist('Target1', nowMs: 100);
      final p2 = await playlistService.createPlaylist('Target2', nowMs: 101);

      await expectLater(
        playlistService.addTracksToPlaylists(
          trackIds: ['t1'],
          playlistIds: [kSystemFavoritesPlaylistId],
        ),
        throwsA(isA<ProtectedPlaylistException>()),
      );

      // Seed t2 in p1 at ts=500.
      await playlistService.addTracksToPlaylists(
        trackIds: ['t2'],
        playlistIds: [p1.playlistId],
        nowMs: 500,
      );

      // Batch append [t1, t2, t3] to [p1, p2] at ts=900.
      final res = await playlistService.addTracksToPlaylists(
        trackIds: ['t1', 't2', 't3'],
        playlistIds: [p1.playlistId, p2.playlistId],
        nowMs: 900,
      );
      expect(res.addedCountByPlaylistId[p1.playlistId], 2);
      expect(res.skippedCountByPlaylistId[p1.playlistId], 1);
      expect(res.addedCountByPlaylistId[p2.playlistId], 3);

      // p1 keeps t2 FIRST with original added_at_ms=500, appends t1, t3 at end!
      final p1Items = await playlistService.getPlaylistTracks(p1.playlistId);
      expect(p1Items.map((e) => e.trackId), ['t2', 't1', 't3']);
      expect(p1Items[0].addedAtMs, 500);
      expect(p1Items[0].sortOrder, 1024);
      expect(p1Items[1].sortOrder, 2048);
      expect(p1Items[2].sortOrder, 3072);

      // Rollback entirely if one target playlist is missing!
      await expectLater(
        playlistService.addTracksToPlaylists(
          trackIds: ['t4'],
          playlistIds: [p1.playlistId, 'non-existent-playlist'],
          nowMs: 1000,
        ),
        throwsA(isA<TargetDriftException>()),
      );
      final p1AfterRollback =
          await playlistService.getPlaylistTracks(p1.playlistId);
      expect(p1AfterRollback.map((e) => e.trackId), ['t2', 't1', 't3']);
    });

    test('reorderPlaylistBatch preserves relative order, handles gap exhaustion, and undoReorder checks window & conflicts', () async {
      final pl = await playlistService.createPlaylist('Reorderable', nowMs: 100);
      await playlistService.addTracksToPlaylists(
        trackIds: ['t1', 't2', 't3', 't4', 't5'],
        playlistIds: [pl.playlistId],
        nowMs: 200,
      );

      // Move non-contiguous [t4, t2] (passed out of order!) to targetIndex=1.
      // Relative order in playlist is [t2, t4]; unselected is [t1, t3, t5].
      // Inserting at index 1 yields [t1, t2, t4, t3, t5].
      final token = await playlistService.reorderPlaylistBatch(
        playlistId: pl.playlistId,
        selectedTrackIds: ['t4', 't2'],
        targetIndex: 1,
        nowMs: 1000,
      );
      expect(token.previousOrder, ['t1', 't2', 't3', 't4', 't5']);
      expect(token.expectedNewOrder, ['t1', 't2', 't4', 't3', 't5']);

      var current = await playlistService.getPlaylistTracks(pl.playlistId);
      expect(current.map((e) => e.trackId), ['t1', 't2', 't4', 't3', 't5']);

      // Expired undo fails cleanly.
      final expired = await playlistService.undoReorder(token, nowMs: 7000);
      expect(expired.status, UndoReorderStatus.expired);

      // Valid undo within 5s restores exact previousOrder!
      final undone = await playlistService.undoReorder(token, nowMs: 3000);
      expect(undone.status, UndoReorderStatus.undone);
      current = await playlistService.getPlaylistTracks(pl.playlistId);
      expect(current.map((e) => e.trackId), ['t1', 't2', 't3', 't4', 't5']);

      // Force gap exhaustion (consecutive sort_orders 1,2,3,4,5) -> clean renumber step 1024!
      await db.runWriteTransaction<void>((tx) async {
        final ids = ['t1', 't2', 't3', 't4', 't5'];
        for (var i = 0; i < ids.length; i++) {
          await tx.update(
            'UPDATE playlist_items SET sort_order = ? '
            'WHERE playlist_id = ? AND track_id = ?;',
            [i + 1, pl.playlistId, ids[i]],
          );
        }
      });

      final token2 = await playlistService.reorderPlaylistBatch(
        playlistId: pl.playlistId,
        selectedTrackIds: ['t5'],
        targetIndex: 1, // between t1 (1) and t2 (2) -> gap exhausted!
        nowMs: 10000,
      );
      current = await playlistService.getPlaylistTracks(pl.playlistId);
      expect(current.map((e) => e.trackId), ['t1', 't5', 't2', 't3', 't4']);
      expect(current.map((e) => e.sortOrder), [1024, 2048, 3072, 4096, 5120]);

      // Concurrent modification invalidates undo (conflict, does not overwrite).
      await playlistService.addTracksToPlaylists(
        trackIds: ['t6'],
        playlistIds: [pl.playlistId],
        nowMs: 10500,
      );
      final conflictUndo =
          await playlistService.undoReorder(token2, nowMs: 11000);
      expect(conflictUndo.status, UndoReorderStatus.conflict);
      current = await playlistService.getPlaylistTracks(pl.playlistId);
      expect(
        current.map((e) => e.trackId),
        ['t1', 't5', 't2', 't3', 't4', 't6'],
      );
    });

    test('Play History delete & clearAllHistory coordinate receipt boundary and NEVER reset has_ever_played', () async {
      await db.registerPlaybackReceipt(
        token: 'tok-1',
        trackId: 't1',
        loadSeq: 1,
        sourceKind: 'album_full',
      );
      await db.confirmPlaybackRendered(
        token: 'tok-1',
        trackId: 't1',
        loadSeq: 1,
        startedAtMs: 1000,
      );
      await db.registerPlaybackReceipt(
        token: 'tok-2',
        trackId: 't2',
        loadSeq: 2,
        sourceKind: 'album_full',
      );
      await db.confirmPlaybackRendered(
        token: 'tok-2',
        trackId: 't2',
        loadSeq: 2,
        startedAtMs: 2000,
      );
      // In-flight unrendered receipt before clear boundary.
      await db.registerPlaybackReceipt(
        token: 'tok-3',
        trackId: 't3',
        loadSeq: 3,
        sourceKind: 'album_full',
      );

      final history = await playlistService.getPlayHistory();
      expect(history.length, 2);
      expect(history.map((h) => h.trackId), ['t2', 't1']);

      // Delete single entry.
      final deletedOne =
          await playlistService.deleteHistoryEntries([history.first.historyId]);
      expect(deletedOne, 1);

      // Clear all history with receipt boundary callback.
      var boundaryCalled = false;
      final cleared = await playlistService.clearAllHistory(() async {
        boundaryCalled = true;
      });
      expect(boundaryCalled, isTrue);
      expect(cleared, 1);
      expect(await playlistService.getPlayHistory(), isEmpty);

      // Late render of pre-clear receipt tok-3 MUST NOT write history!
      final lateOutcome = await db.confirmPlaybackRendered(
        token: 'tok-3',
        trackId: 't3',
        loadSeq: 3,
        startedAtMs: 2500,
      );
      expect(lateOutcome.applied, isTrue);
      expect(lateOutcome.suppressHistory, isTrue);
      expect(lateOutcome.historyWritten, isFalse);
      expect(await playlistService.getPlayHistory(), isEmpty);

      // Tracks' has_ever_played MUST remain 1 (P4 A)!
      final trackRows = await db.selectMaps(
        "SELECT track_id, has_ever_played FROM tracks WHERE track_id IN ('t1', 't2', 't3') ORDER BY track_id;",
      );
      for (final row in trackRows) {
        expect(row['has_ever_played'], 1);
      }
    });
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:charset/charset.dart' as cs;
import 'package:fidelune/data/db/db_models.dart';
import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/data/db/schema_v1_ddl.dart';
import 'package:fidelune/domain/backup/portable_backup_service.dart';
import 'package:fidelune/domain/discover/discover_service.dart';
import 'package:fidelune/domain/identity/path_and_identity.dart';
import 'package:fidelune/domain/lyrics/charset_and_lyrics.dart';
import 'package:fidelune/domain/lyrics/lyrics_service.dart';
import 'package:fidelune/domain/search/search_service.dart';
import 'package:fidelune/platform/local_desktop_gateways.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// ---------------------------------------------------------------------------
// Shared test fixture builders
// ---------------------------------------------------------------------------

/// Builds a valid uncompressed 16-bit stereo 44.1 kHz PCM WAV buffer.
Uint8List _buildPcmWav({
  required int frameCount,
  int sampleRate = 44100,
  int channels = 2,
  int bitDepth = 16,
  int seed = 1,
}) {
  final bytesPerSample = bitDepth ~/ 8;
  final blockAlign = channels * bytesPerSample;
  final dataSize = frameCount * blockAlign;
  final byteRate = sampleRate * blockAlign;
  final out = Uint8List(44 + dataSize);
  final bd = ByteData.sublistView(out);

  out.setRange(0, 4, ascii.encode('RIFF'));
  bd.setUint32(4, 36 + dataSize, Endian.little);
  out.setRange(8, 12, ascii.encode('WAVE'));
  out.setRange(12, 16, ascii.encode('fmt '));
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little);
  bd.setUint16(22, channels, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, byteRate, Endian.little);
  bd.setUint16(32, blockAlign, Endian.little);
  bd.setUint16(34, bitDepth, Endian.little);
  out.setRange(36, 40, ascii.encode('data'));
  bd.setUint32(40, dataSize, Endian.little);

  for (var i = 0; i < dataSize; i++) {
    out[44 + i] = ((i * 29 + seed * 13) & 0xFF);
  }
  return out;
}

Future<({File file, int size, int mtimeNs, String quickHash, String fullHash})>
    _writeMusicFile(
  LocalSandboxFileGateway gateway,
  String relPath,
  Uint8List bytes,
) async {
  final fullPath = p.joinAll(<String>[
    gateway.musicRootDir.path,
    ...relPath.split('/'),
  ]);
  final file = File(fullPath);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  final info = await gateway.computeHashes(
    relPath,
    computeQuickHash: true,
    computeFullHash: true,
  );
  return (
    file: file,
    size: info.fileSizeBytes!,
    mtimeNs: info.mtimeNs!,
    quickHash: info.quickContentHash!,
    fullHash: info.fullContentHash!,
  );
}

Future<void> _seedAlbum(
  FideluneDatabase db, {
  required String albumId,
  required String folderRelPath,
  required String title,
  String? originKey,
  String artist = 'Artist',
  String sourceType = 'local',
  String albumKind = 'native',
  String status = 'active',
  String? recordLabel,
  String? coverSha,
  int? year,
  int addedAtMs = 1000,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, artist_display, record_label_raw,
  cover_artwork_sha256, year, status, added_at_ms, updated_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);''',
      <Object?>[
        albumId,
        sourceType,
        albumKind,
        originKey ?? OriginKeyBuilder.nativeDir(folderRelPath, title),
        folderRelPath,
        title,
        title,
        artist,
        recordLabel,
        coverSha,
        year,
        status,
        addedAtMs,
        addedAtMs,
      ],
    );
  });
}

Future<void> _seedFile(
  FideluneDatabase db, {
  required String fileId,
  required String sourceUri,
  String sourceType = 'local',
  int fileSizeBytes = 4096,
  int mtimeNs = 100,
  String codec = 'flac',
  bool isLossless = true,
  int sampleRate = 44100,
  int? bitDepth = 16,
  int channels = 2,
  int totalPcmFrames = 44100,
  int durationMs = 180000,
  String? quickHash,
  String? fullHash,
  bool isCueImage = false,
  String? cueRelativePath,
  String? artworkSha,
  String status = 'active',
  int nowMs = 1000,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO physical_files(
  file_id, source_type, source_uri, path_spelling, file_size_bytes, mtime_ns,
  revision, codec, is_lossless, is_dsd, sample_rate, bit_depth, channels,
  total_pcm_frames, duration_ms, quick_hash_algo, quick_content_hash,
  full_content_hash, is_cue_image, cue_relative_path, artwork_sha256,
  status, created_at_ms, updated_at_ms
) VALUES (
  ?, ?, ?, ?, ?, ?, 1, ?, ?, 0, ?, ?, ?, ?, ?, '4pt_192k_v1', ?, ?,
  ?, ?, ?, ?, ?, ?
);''',
      <Object?>[
        fileId,
        sourceType,
        sourceUri,
        sourceUri,
        fileSizeBytes,
        mtimeNs,
        codec,
        isLossless ? 1 : 0,
        sampleRate,
        bitDepth,
        channels,
        totalPcmFrames,
        durationMs,
        quickHash,
        fullHash,
        isCueImage ? 1 : 0,
        cueRelativePath,
        artworkSha,
        status,
        nowMs,
        nowMs,
      ],
    );
  });
}

Future<void> _seedTrack(
  FideluneDatabase db, {
  required String trackId,
  required String fileId,
  required String nativeAlbumId,
  required String title,
  String artist = 'Artist',
  String album = 'Album',
  String albumArtist = '',
  String composer = '',
  String genre = '',
  bool isCueTrack = false,
  int cueTrackNo = 0,
  int startFrame = 0,
  int? endFrame = 44100,
  int? pregapStartFrame,
  int discNumber = 1,
  int trackNumber = 1,
  int durationMs = 180000,
  bool hasEmbeddedLyrics = false,
  String? rawTagsJson,
  String? artworkSha,
  bool hasEverPlayed = false,
  int playCount = 0,
  String status = 'active',
  int addedAtMs = 1000,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, is_cue_track, cue_track_no,
  start_frame, end_frame, pregap_start_frame,
  title_raw, artist_raw, album_raw, album_artist_raw, composer_raw, genre_raw,
  disc_number, track_number, duration_ms, audio_badge, has_embedded_lyrics,
  raw_tags_json, artwork_sha256, play_count, has_ever_played, status,
  added_at_ms, updated_at_ms
) VALUES (
  ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'cd', ?, ?, ?, ?, ?, ?, ?, ?
);''',
      <Object?>[
        trackId,
        fileId,
        nativeAlbumId,
        isCueTrack ? 1 : 0,
        cueTrackNo,
        startFrame,
        endFrame,
        pregapStartFrame,
        title,
        artist,
        album,
        albumArtist,
        composer,
        genre,
        discNumber,
        trackNumber,
        durationMs,
        hasEmbeddedLyrics ? 1 : 0,
        rawTagsJson,
        artworkSha,
        playCount,
        hasEverPlayed ? 1 : 0,
        status,
        addedAtMs,
        addedAtMs,
      ],
    );
  });
}

Future<void> _seedCategory(
  FideluneDatabase db, {
  required String categoryId,
  required String dimension,
  required String name,
  String? roleHint,
  String status = 'active',
  int nowMs = 1000,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO categories(
  category_id, dimension, name_display, name_norm, role_hint, source, status,
  created_at_ms, updated_at_ms
) VALUES (?, ?, ?, ?, ?, 'auto_tag', ?, ?, ?);''',
      <Object?>[
        categoryId,
        dimension,
        name,
        normalizeName(name),
        roleHint,
        status,
        nowMs,
        nowMs,
      ],
    );
  });
}

Future<void> _linkTrackCategory(
  FideluneDatabase db, {
  required String trackId,
  required String categoryId,
  String source = 'auto_tag',
  bool isExcluded = false,
  int nowMs = 1000,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO track_categories(track_id, category_id, source, is_excluded, updated_at_ms)
VALUES (?, ?, ?, ?, ?);''',
      <Object?>[trackId, categoryId, source, isExcluded ? 1 : 0, nowMs],
    );
  });
}

/// Builds a canonical portable backup JSON string with valid `content_sha256`.
String _buildSignedBackupJson({
  required String backupId,
  required BackupExportScope scope,
  required List<Map<String, Object?>> favoriteAlbums,
  required List<Map<String, Object?>> favoriteTracks,
  required List<Map<String, Object?>> playlists,
}) {
  final payload = <String, Object?>{
    'favorite_albums': favoriteAlbums,
    'favorite_tracks': favoriteTracks,
    'playlists': playlists,
  };
  final contentSha = CanonicalJson.computePayloadSha256(payload);
  final envelope = <String, Object?>{
    'format': kPortableBackupFormat,
    'schema_version': kPortableBackupSchemaVersion,
    'min_supported_reader_version': kPortableBackupMinSupportedReaderVersion,
    'backup_id': backupId,
    'exported_at': '2026-01-01T00:00:00Z',
    'app_version': '1.0.0-beta.1',
    'export_scope': scope.wireValue,
    'root_anchor': kPortableBackupRootAnchor,
    'quick_hash_algo': kPortableBackupQuickHashAlgo,
    'content_sha256': contentSha,
    'payload': payload,
  };
  return CanonicalJson.encode(envelope);
}

void main() {
  // =========================================================================
  // 1. SearchService (Audit 08)
  // =========================================================================
  group('SearchService (Audit 08)', () {
    late FideluneDatabase db;
    late SearchService search;

    setUp(() async {
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      search = SearchService(db);

      // Seed active albums, tracks, categories, playlists, and non-visible rows.
      await _seedAlbum(
        db,
        albumId: 'alb_nocturne',
        folderRelPath: 'Nocturne',
        title: 'Nocturne Reflections',
        artist: 'Luna Ensemble',
        recordLabel: 'Sugina Records',
        year: 2024,
      );
      await _seedAlbum(
        db,
        albumId: 'alb_special',
        folderRelPath: 'Special',
        title: '100%_Pure!Mix',
        artist: 'A_B!C',
        year: 2025,
      );
      await _seedAlbum(
        db,
        albumId: 'alb_cjk',
        folderRelPath: 'CJK',
        title: '月光奏鸣曲集',
        artist: '星月室内乐团',
        year: 2023,
      );
      // Hidden/removed/restore_anchor albums must NEVER appear in search.
      await _seedAlbum(
        db,
        albumId: 'alb_removed',
        folderRelPath: 'Removed',
        title: 'Nocturne Removed',
        artist: 'Luna Ensemble',
        status: 'removed_from_library',
      );
      await _seedAlbum(
        db,
        albumId: 'alb_anchor',
        folderRelPath: 'Anchor',
        title: 'Nocturne Anchor',
        artist: 'Luna Ensemble',
        status: 'restore_anchor',
      );

      // Seed 7 playable tracks matching "Nocturne" to test preview vs allMatchedTrackIds
      // and multi-page pagination.
      for (var i = 1; i <= 7; i++) {
        final fid = 'f_noc_$i';
        final tid = 'tr_noc_${i.toString().padLeft(2, '0')}';
        await _seedFile(
          db,
          fileId: fid,
          sourceUri: 'Nocturne/0$i.flac',
          durationMs: 120000 + i * 1000,
        );
        await _seedTrack(
          db,
          trackId: tid,
          fileId: fid,
          nativeAlbumId: 'alb_nocturne',
          title: i <= 2
              ? 'Nocturne Prelude $i'
              : (i <= 4 ? 'Echoes of Nocturne $i' : 'Calm Suite $i'),
          artist: i <= 4 ? 'Luna Ensemble' : 'Nocturne Quartet',
          album: 'Nocturne Reflections',
          composer: i == 7 ? 'Nocturne Composer' : 'Sugina',
          trackNumber: i,
          durationMs: 120000 + i * 1000,
        );
      }

      // Track with literal %, _, ! characters and mixed short/long tokens.
      await _seedFile(db, fileId: 'f_spec', sourceUri: 'Special/01.flac');
      await _seedTrack(
        db,
        trackId: 'tr_special',
        fileId: 'f_spec',
        nativeAlbumId: 'alb_special',
        title: '100%_Pure!Mix',
        artist: 'A_B!C',
        album: '100%_Pure!Mix',
      );

      // Track with CJK single-char & mixed CJK + Latin terms.
      await _seedFile(db, fileId: 'f_cjk', sourceUri: 'CJK/01.flac');
      await _seedTrack(
        db,
        trackId: 'tr_cjk',
        fileId: 'f_cjk',
        nativeAlbumId: 'alb_cjk',
        title: '月下 Nocturne 变奏',
        artist: '星月室内乐团',
        album: '月光奏鸣曲集',
      );

      // Non-playable unreadable file track & missing_file track -> MUST be hidden.
      await _seedFile(
        db,
        fileId: 'f_unreadable',
        sourceUri: 'Nocturne/bad.flac',
        codec: 'unreadable',
      );
      await _seedTrack(
        db,
        trackId: 'tr_unreadable',
        fileId: 'f_unreadable',
        nativeAlbumId: 'alb_nocturne',
        title: 'Nocturne Unreadable',
      );
      await _seedFile(
        db,
        fileId: 'f_missing',
        sourceUri: 'Nocturne/missing.flac',
        status: 'missing_file',
      );
      await _seedTrack(
        db,
        trackId: 'tr_missing',
        fileId: 'f_missing',
        nativeAlbumId: 'alb_nocturne',
        title: 'Nocturne Missing',
      );

      // Categories (person_group & genre) + hidden category.
      await _seedCategory(
        db,
        categoryId: 'cat_person_luna',
        dimension: 'person_group',
        name: 'Luna Nocturne Project',
        roleHint: 'artist',
      );
      await _seedCategory(
        db,
        categoryId: 'cat_person_hidden',
        dimension: 'person_group',
        name: 'Nocturne Hidden Artist',
        status: 'suppressed',
      );
      await _seedCategory(
        db,
        categoryId: 'cat_genre_noc',
        dimension: 'genre',
        name: 'Nocturne Ambient',
      );

      // Custom playlist.
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          "INSERT INTO playlists VALUES ('pl_noc', 'Nocturne Night', 'nocturne night', 0, NULL, 1000, 1000);",
        );
      });

      await search.rebuildSearchIndexFromBusinessTables();

      // Inject stale search_docs_meta entries for hidden/removed/unreadable entities
      // to confirm live visibility joins filter them out!
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          'INSERT INTO search_docs_meta(entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm) '
          "VALUES ('album', 'alb_removed', 'local', 'nocturne removed', 'luna ensemble', '');",
        );
        await tx.insert(
          'INSERT INTO search_docs_meta(entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm) '
          "VALUES ('track', 'tr_unreadable', 'local', 'nocturne unreadable', '', '');",
        );
        await tx.insert(
          'INSERT INTO search_docs_meta(entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm) '
          "VALUES ('track', 'tr_missing', 'local', 'nocturne missing', '', '');",
        );
        await tx.insert(
          'INSERT INTO search_docs_meta(entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm) '
          "VALUES ('category_person', 'cat_person_hidden', 'local', 'nocturne hidden artist', '', '');",
        );
        await tx.execute(
          "INSERT INTO search_docs_fts(search_docs_fts) VALUES('rebuild');",
        );
      });
    });

    tearDown(() async {
      await db.close();
    });

    test('FTS5 trigram (>=3 chars) searches all 5 groups, respects live visibility, binds full allMatchedTrackIds, and preserves querySeq', () async {
      final res = await search.searchMusic(
        'Nocturne',
        scope: MusicSearchScope.all,
        querySeq: 42,
        groupLimit: 2,
      );

      expect(res.querySeq, 42);
      expect(res.scope, MusicSearchScope.all);

      // Albums: only active alb_nocturne (removed & restore_anchor excluded).
      expect(res.albums.map((e) => e.entityId), <String>['alb_nocturne']);
      expect(res.totalCounts[SearchEntityType.album], 1);

      // Tracks: 8 playable active tracks match "nocturne" (7 in alb_nocturne + tr_cjk),
      // while tr_unreadable and tr_missing are excluded!
      expect(res.tracks.length, 2); // preview limited to groupLimit=2
      expect(res.allMatchedTrackIds.length, 8);
      expect(res.totalCounts[SearchEntityType.track], 8);
      expect(res.allMatchedTrackIds, isNot(contains('tr_unreadable')));
      expect(res.allMatchedTrackIds, isNot(contains('tr_missing')));
      // Preview order matches exact prefix of allMatchedTrackIds.
      expect(
        res.tracks.map((t) => t.entityId).toList(),
        res.allMatchedTrackIds.take(2).toList(),
      );

      // Categories & playlists: hidden category excluded.
      expect(
        res.peopleAndGroups.map((e) => e.entityId),
        <String>['cat_person_luna'],
      );
      expect(res.genres.map((e) => e.entityId), <String>['cat_genre_noc']);
      expect(res.playlists.map((e) => e.entityId), <String>['pl_noc']);

      // CJK >= 3 chars also runs through FTS5 trigram cleanly.
      final cjkRes = await search.searchMusic(
        '奏鸣曲',
        scope: MusicSearchScope.personal,
        querySeq: 43,
      );
      expect(cjkRes.querySeq, 43);
      expect(cjkRes.albums.map((e) => e.entityId), <String>['alb_cjk']);
      expect(cjkRes.tracks.map((e) => e.entityId), <String>['tr_cjk']);
    });

    test('LIKE ESCAPE "!" fallback handles 1-2 chars, CJK single char, literal %/_/!, and mixed short+long terms', () async {
      // 1-char CJK
      final singleCjk = await search.searchMusic(
        '月',
        scope: MusicSearchScope.personal,
        querySeq: 1,
      );
      expect(singleCjk.albums.map((a) => a.entityId), <String>['alb_cjk']);
      expect(singleCjk.tracks.map((t) => t.entityId), <String>['tr_cjk']);

      // 2-char Latin
      final twoChar = await search.searchMusic(
        'no',
        scope: MusicSearchScope.all,
        querySeq: 2,
      );
      expect(twoChar.albums.map((a) => a.entityId), contains('alb_nocturne'));
      expect(twoChar.allMatchedTrackIds, hasLength(8));

      // Literal wildcard characters %, _, ! must NOT match arbitrary rows!
      final pct = await search.searchMusic(
        '%',
        scope: MusicSearchScope.all,
        querySeq: 3,
      );
      expect(pct.albums.map((a) => a.entityId), <String>['alb_special']);
      expect(pct.allMatchedTrackIds, <String>['tr_special']);

      final underscore = await search.searchMusic(
        '_',
        scope: MusicSearchScope.all,
        querySeq: 4,
      );
      expect(underscore.albums.map((a) => a.entityId), <String>['alb_special']);
      expect(underscore.allMatchedTrackIds, <String>['tr_special']);

      final bang = await search.searchMusic(
        '!',
        scope: MusicSearchScope.all,
        querySeq: 5,
      );
      expect(bang.albums.map((a) => a.entityId), <String>['alb_special']);
      expect(bang.allMatchedTrackIds, <String>['tr_special']);

      // Combined literal sequence "100%_Pure!Mix" (>=3 chars, FTS5 trigram OR LIKE)
      final literalCombo = await search.searchMusic(
        '100%_Pure!Mix',
        scope: MusicSearchScope.all,
        querySeq: 6,
      );
      expect(literalCombo.albums.map((a) => a.entityId), <String>['alb_special']);
      expect(literalCombo.allMatchedTrackIds, <String>['tr_special']);

      // Mixed short (1 char) + long (>=3 chars) terms -> uses LIKE fallback with AND
      final mixed = await search.searchMusic(
        '月 nocturne',
        scope: MusicSearchScope.all,
        querySeq: 7,
      );
      expect(mixed.allMatchedTrackIds, <String>['tr_cjk']);
      expect(mixed.albums, isEmpty);
    });

    test('stable deterministic pagination across FTS5 and LIKE paths + out-of-order querySeq', () async {
      // FTS5 path (>=3 chars): paginate 8 matched tracks in pages of 3.
      final fullFts = await search.searchMusic(
        'Nocturne',
        scope: MusicSearchScope.all,
        querySeq: 100,
        groupLimit: 20,
      );
      final p1 = await search.searchMusicGroupAll(
        'Nocturne',
        MusicSearchScope.all,
        SearchEntityType.track,
        limit: 3,
        offset: 0,
      );
      final p2 = await search.searchMusicGroupAll(
        'Nocturne',
        MusicSearchScope.all,
        SearchEntityType.track,
        limit: 3,
        offset: 3,
      );
      final p3 = await search.searchMusicGroupAll(
        'Nocturne',
        MusicSearchScope.all,
        SearchEntityType.track,
        limit: 3,
        offset: 6,
      );
      final combinedFts = <String>[
        ...p1.map((e) => e.entityId),
        ...p2.map((e) => e.entityId),
        ...p3.map((e) => e.entityId),
      ];
      expect(combinedFts, fullFts.allMatchedTrackIds);
      expect(combinedFts.toSet().length, combinedFts.length);

      // LIKE path (2 chars): paginate 8 matched tracks in pages of 3.
      final fullLike = await search.searchMusic(
        'no',
        scope: MusicSearchScope.all,
        querySeq: 101,
        groupLimit: 20,
      );
      final lp1 = await search.searchMusicGroupAll(
        'no',
        MusicSearchScope.all,
        SearchEntityType.track,
        limit: 3,
        offset: 0,
      );
      final lp2 = await search.searchMusicGroupAll(
        'no',
        MusicSearchScope.all,
        SearchEntityType.track,
        limit: 3,
        offset: 3,
      );
      final lp3 = await search.searchMusicGroupAll(
        'no',
        MusicSearchScope.all,
        SearchEntityType.track,
        limit: 3,
        offset: 6,
      );
      expect(
        <String>[
          ...lp1.map((e) => e.entityId),
          ...lp2.map((e) => e.entityId),
          ...lp3.map((e) => e.entityId),
        ],
        fullLike.allMatchedTrackIds,
      );

      // Concurrent requests echo exact querySeq cleanly.
      final batch = await Future.wait<GroupedSearchResults>(<Future<GroupedSearchResults>>[
        search.searchMusic('Nocturne', scope: MusicSearchScope.all, querySeq: 10),
        search.searchMusic('月', scope: MusicSearchScope.personal, querySeq: 11),
        search.searchMusic('   ', scope: MusicSearchScope.all, querySeq: 12),
      ]);
      expect(batch.map((r) => r.querySeq).toList(), <int>[10, 11, 12]);
      expect(batch[2].isEmpty, isTrue);
    });

    test('scope filtering: personal vs nonPersonal empty vs all', () async {
      // Add a remote_personal album to confirm personal includes it while all is local-only in V1.
      await _seedAlbum(
        db,
        albumId: 'alb_remote',
        folderRelPath: 'Remote',
        title: 'Nocturne Cloud',
        sourceType: 'remote_personal',
      );
      await search.rebuildSearchIndexFromBusinessTables();

      final personalRes = await search.searchMusic(
        'Nocturne',
        scope: MusicSearchScope.personal,
        querySeq: 20,
      );
      final allRes = await search.searchMusic(
        'Nocturne',
        scope: MusicSearchScope.all,
        querySeq: 21,
      );
      final nonPersonalRes = await search.searchMusic(
        'Nocturne',
        scope: MusicSearchScope.nonPersonal,
        querySeq: 22,
      );
      final nonPersonalGroup = await search.searchMusicGroupAll(
        'Nocturne',
        MusicSearchScope.nonPersonal,
        SearchEntityType.album,
      );

      expect(
        personalRes.albums.map((e) => e.entityId),
        containsAll(<String>['alb_nocturne', 'alb_remote']),
      );
      expect(allRes.albums.map((e) => e.entityId), <String>['alb_nocturne']);
      expect(nonPersonalRes.isEmpty, isTrue);
      expect(nonPersonalRes.querySeq, 22);
      expect(nonPersonalRes.allMatchedTrackIds, isEmpty);
      expect(nonPersonalGroup, isEmpty);
    });

    test('recent searches enforce independent 20-item music bucket vs 10-item settings bucket', () async {
      // Insert 25 music queries -> retains newest 20.
      for (var i = 1; i <= 25; i++) {
        await search.recordMusicSearch('Music Query $i', nowMs: 1000 + i);
      }
      // Re-record Query 6 with newer timestamp -> deduped & promoted to top.
      await search.recordMusicSearch('  music   query   6  ', nowMs: 2000);
      // Whitespace-only ignored.
      await search.recordMusicSearch('   ', nowMs: 2001);

      // Insert 15 settings queries -> retains newest 10.
      for (var i = 1; i <= 15; i++) {
        await search.recordSettingsSearch('Settings Query $i', nowMs: 3000 + i);
      }

      final musicRecent = await search.getRecentSearches(RecentSearchBuckets.music);
      final settingsRecent = await search.getRecentSearches(RecentSearchBuckets.settings);

      expect(musicRecent.length, 20);
      expect(musicRecent.first.queryNorm, 'music query 6');
      expect(musicRecent.any((r) => r.queryNorm == 'music query 1'), isFalse);
      expect(musicRecent.any((r) => r.queryNorm == 'music query 5'), isFalse);

      expect(settingsRecent.length, 10);
      expect(settingsRecent.first.queryNorm, 'settings query 15');
      expect(settingsRecent.last.queryNorm, 'settings query 6');

      // Delete one item in music -> settings untouched.
      await search.deleteRecentSearch(RecentSearchBuckets.music, 'Music Query 6');
      expect(
        (await search.getRecentSearches(RecentSearchBuckets.music)).length,
        19,
      );
      expect(
        (await search.getRecentSearches(RecentSearchBuckets.settings)).length,
        10,
      );

      // Clear settings -> music untouched.
      await search.clearRecentSearches(RecentSearchBuckets.settings);
      expect(
        await search.getRecentSearches(RecentSearchBuckets.settings),
        isEmpty,
      );
      expect(
        (await search.getRecentSearches(RecentSearchBuckets.music)).length,
        19,
      );

      // Invalid bucket throws ArgumentError.
      expect(
        () => search.getRecentSearches('invalid_bucket'),
        throwsArgumentError,
      );
    });

    test('Settings 7-group search covers all 7 groups without touching DB', () {
      // Every single SettingsGroupId is discoverable by its display title.
      for (final group in SettingsGroupId.values) {
        final hits = search.searchSettings(group.displayTitle);
        expect(
          hits.any((item) => item.group == group),
          isTrue,
          reason: 'Expected hits for group ${group.displayTitle}',
        );
      }
      expect(SettingsGroupId.values.length, 7);

      // Specific keyword lookups across groups.
      expect(
        search.searchSettings('原生规格').map((e) => e.id),
        contains('playback_audio.native_spec_policy'),
      );
      expect(
        search.searchSettings('恢复期限').map((e) => e.id),
        contains('library.recovery_retention'),
      );
      expect(
        search.searchSettings('杉菜水姬').map((e) => e.id),
        contains('appearance.visual_theme'),
      );
      expect(
        search.searchSettings('fidelune-backup').map((e) => e.id),
        contains('backup_migration.export_favorites'),
      );
      expect(
        search.searchSettings('支持开发者').map((e) => e.id),
        contains('about.support_developer'),
      );
      expect(search.searchSettings('   '), isEmpty);
      expect(search.searchSettings('nonexistent_setting_xyz'), isEmpty);
    });
  });

  // =========================================================================
  // 2. DiscoverService
  // =========================================================================
  group('DiscoverService', () {
    late FideluneDatabase db;
    late DiscoverService discover;

    Future<void> addLocalAlbumWithTrack({
      required String albumId,
      required int addedAtMs,
      bool played = false,
      String? genreCatId,
      String? personCatId,
      String? coverSha,
    }) async {
      await _seedAlbum(
        db,
        albumId: albumId,
        folderRelPath: 'Disc/$albumId',
        title: 'Album $albumId',
        coverSha: coverSha,
        addedAtMs: addedAtMs,
      );
      await _seedFile(
        db,
        fileId: 'file_$albumId',
        sourceUri: 'Disc/$albumId/01.flac',
      );
      await _seedTrack(
        db,
        trackId: 'tr_$albumId',
        fileId: 'file_$albumId',
        nativeAlbumId: albumId,
        title: 'Track $albumId',
        hasEverPlayed: played,
        playCount: played ? 1 : 0,
        addedAtMs: addedAtMs,
      );
      if (genreCatId != null) {
        await _linkTrackCategory(
          db,
          trackId: 'tr_$albumId',
          categoryId: genreCatId,
        );
      }
      if (personCatId != null) {
        await _linkTrackCategory(
          db,
          trackId: 'tr_$albumId',
          categoryId: personCatId,
        );
      }
    }

    setUp(() async {
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      discover = DiscoverService(db, random: math.Random(42));
    });

    tearDown(() async {
      await db.close();
    });

    test('enforces exact 4-section thresholds (>=4, >=1, >=1, >=2)', () async {
      // 0 albums -> empty snapshot.
      final snap0 = await discover.loadSnapshot();
      expect(snap0.isLibraryEmpty, isTrue);
      expect(snap0.showRediscover, isFalse);
      expect(snap0.showRecentlyAdded, isFalse);
      expect(snap0.showUnplayed, isFalse);
      expect(snap0.showGenres, isFalse);

      // 1 album, 1 genre -> only recentlyAdded shown (unplayed == recentlyAdded -> hidden; genres < 2; rediscover < 4).
      await _seedCategory(db, categoryId: 'g1', dimension: 'genre', name: 'Classical');
      await addLocalAlbumWithTrack(albumId: 'a1', addedAtMs: 100, genreCatId: 'g1');
      final snap1 = await discover.loadSnapshot();
      expect(snap1.isLibraryEmpty, isFalse);
      expect(snap1.showRediscover, isFalse);
      expect(snap1.showRecentlyAdded, isTrue);
      expect(snap1.recentlyAdded.length, 1);
      expect(snap1.showUnplayed, isFalse); // Identical ID set to recentlyAdded
      expect(snap1.showGenres, isFalse); // 1 < 2

      // 3 albums, 2 genres, 1 played -> recentlyAdded(3), unplayed(2), genres(2), rediscover STILL hidden (3 < 4).
      await _seedCategory(db, categoryId: 'g2', dimension: 'genre', name: 'Jazz');
      await addLocalAlbumWithTrack(
        albumId: 'a2',
        addedAtMs: 200,
        played: true,
        genreCatId: 'g2',
      );
      await addLocalAlbumWithTrack(albumId: 'a3', addedAtMs: 300, genreCatId: 'g2');
      final snap3 = await discover.loadSnapshot();
      expect(snap3.showRediscover, isFalse);
      expect(snap3.rediscover, isEmpty);
      expect(snap3.showRecentlyAdded, isTrue);
      expect(snap3.recentlyAdded.length, 3);
      expect(snap3.showUnplayed, isTrue);
      expect(snap3.unplayed.map((a) => a.albumId), <String>['a3', 'a1']);
      expect(snap3.showGenres, isTrue);
      expect(snap3.genres.length, 2);

      // 4th album -> rediscover threshold (>=4) met!
      await addLocalAlbumWithTrack(albumId: 'a4', addedAtMs: 400, genreCatId: 'g1');
      final snap4 = await discover.loadSnapshot();
      expect(snap4.showRediscover, isTrue);
      expect(snap4.rediscover.length, 4);
    });

    test('unplayed auto-hides when post-truncation ID set equals recentlyAdded (ignoring order)', () async {
      // Seed 10 unplayed albums -> both recentlyAdded and unplayed truncate to the exact same top-8 IDs.
      for (var i = 1; i <= 10; i++) {
        await addLocalAlbumWithTrack(
          albumId: 'alb_${i.toString().padLeft(2, '0')}',
          addedAtMs: i * 100,
          played: false,
        );
      }

      final allUnplayedSnap = await discover.loadSnapshot();
      expect(allUnplayedSnap.recentlyAdded.length, 8);
      expect(allUnplayedSnap.showUnplayed, isFalse);
      expect(allUnplayedSnap.unplayed, isEmpty);

      // Mark one of the top-8 albums as played -> now unplayed shifts to include alb_02,
      // making post-truncation sets differ -> unplayed becomes visible!
      await db.runWriteTransaction<void>((tx) async {
        await tx.update(
          "UPDATE tracks SET has_ever_played = 1, play_count = 1 WHERE track_id = 'tr_alb_09';",
        );
      });

      final partialPlayedSnap = await discover.loadSnapshot();
      expect(partialPlayedSnap.showUnplayed, isTrue);
      expect(partialPlayedSnap.unplayed.length, 8);
      expect(
        partialPlayedSnap.unplayed.map((a) => a.albumId),
        contains('alb_02'),
      );
      expect(
        partialPlayedSnap.unplayed.map((a) => a.albumId),
        isNot(contains('alb_09')),
      );
    });

    test('reshuffleRediscover updates ONLY rediscover and leaves other 3 sections intact', () async {
      await _seedCategory(db, categoryId: 'g1', dimension: 'genre', name: 'Ambient');
      await _seedCategory(db, categoryId: 'g2', dimension: 'genre', name: 'Folk');

      for (var i = 1; i <= 10; i++) {
        await addLocalAlbumWithTrack(
          albumId: 'alb_${i.toString().padLeft(2, '0')}',
          addedAtMs: i * 100,
          played: i == 10,
          genreCatId: i.isEven ? 'g1' : 'g2',
        );
      }

      final initial = await discover.loadSnapshot();
      expect(initial.rediscover.length, 8);
      expect(initial.showRecentlyAdded, isTrue);
      expect(initial.showUnplayed, isTrue);
      expect(initial.showGenres, isTrue);

      // Mutate DB AFTER initial load (add an 11th album and a 3rd genre).
      await _seedCategory(db, categoryId: 'g3', dimension: 'genre', name: 'Electronic');
      await addLocalAlbumWithTrack(
        albumId: 'alb_11',
        addedAtMs: 9999,
        played: false,
        genreCatId: 'g3',
      );

      // reshuffleRediscover MUST keep recentlyAdded, unplayed, genres strictly identical!
      final reshuffled = await discover.reshuffleRediscover();
      expect(reshuffled.recentlyAdded, initial.recentlyAdded);
      expect(reshuffled.unplayed, initial.unplayed);
      expect(reshuffled.genres, initial.genres);
      expect(
        reshuffled.rediscover.map((a) => a.albumId).toList(),
        isNot(equals(initial.rediscover.map((a) => a.albumId).toList())),
      );

      // pullToRefresh refreshes ALL 4 sections from local DB!
      final refreshed = await discover.pullToRefresh();
      expect(refreshed.recentlyAdded.first.albumId, 'alb_11');
      expect(refreshed.genres.length, 3);
    });

    test('getMoreWorksForAlbum ranks cross-role deduplicated person_group DESC, genre DESC, addedAt DESC, max 6', () async {
      // Categories: 2 person_groups, 2 genres.
      await _seedCategory(db, categoryId: 'p1', dimension: 'person_group', name: 'Sugina');
      await _seedCategory(db, categoryId: 'p2', dimension: 'person_group', name: 'Luna');
      await _seedCategory(db, categoryId: 'g1', dimension: 'genre', name: 'OST');
      await _seedCategory(db, categoryId: 'g2', dimension: 'genre', name: 'Piano');

      // Source album with 2 tracks carrying p1, p2, g1, g2.
      await _seedAlbum(
        db,
        albumId: 'src',
        folderRelPath: 'Src',
        title: 'Source Album',
        addedAtMs: 5000,
      );
      await _seedFile(db, fileId: 'f_src1', sourceUri: 'Src/01.flac');
      await _seedFile(db, fileId: 'f_src2', sourceUri: 'Src/02.flac');
      await _seedTrack(
        db,
        trackId: 't_src1',
        fileId: 'f_src1',
        nativeAlbumId: 'src',
        title: 'S1',
      );
      await _seedTrack(
        db,
        trackId: 't_src2',
        fileId: 'f_src2',
        nativeAlbumId: 'src',
        title: 'S2',
      );
      await _linkTrackCategory(db, trackId: 't_src1', categoryId: 'p1');
      await _linkTrackCategory(db, trackId: 't_src1', categoryId: 'g1');
      await _linkTrackCategory(db, trackId: 't_src2', categoryId: 'p2');
      await _linkTrackCategory(db, trackId: 't_src2', categoryId: 'g2');

      // Candidate helper supporting multiple tracks & category links on one album.
      Future<void> seedCandidate({
        required String albumId,
        required int addedAtMs,
        required List<List<String>> trackCatLists,
        String status = 'active',
      }) async {
        await _seedAlbum(
          db,
          albumId: albumId,
          folderRelPath: 'Cand/$albumId',
          title: 'Cand $albumId',
          status: status,
          addedAtMs: addedAtMs,
        );
        for (var i = 0; i < trackCatLists.length; i++) {
          final fid = 'f_${albumId}_$i';
          final tid = 't_${albumId}_$i';
          await _seedFile(db, fileId: fid, sourceUri: 'Cand/$albumId/$i.flac');
          await _seedTrack(
            db,
            trackId: tid,
            fileId: fid,
            nativeAlbumId: albumId,
            title: 'T$i',
          );
          for (final cid in trackCatLists[i]) {
            await _linkTrackCategory(db, trackId: tid, categoryId: cid);
          }
        }
      }

      // 1. Shares 2 persons + 1 genre -> Rank #1
      await seedCandidate(
        albumId: 'c_2p_1g',
        addedAtMs: 100,
        trackCatLists: <List<String>>[
          <String>['p1', 'g1'],
          <String>['p2'],
        ],
      );
      // 2. Shares 2 persons + 0 genres -> Rank #2
      await seedCandidate(
        albumId: 'c_2p_0g',
        addedAtMs: 900,
        trackCatLists: <List<String>>[
          <String>['p1', 'p2'],
        ],
      );
      // 3. Shares 1 person (linked on BOTH tracks -> must dedup to count=1!) + 2 genres -> Rank #3
      await seedCandidate(
        albumId: 'c_1p_2g',
        addedAtMs: 100,
        trackCatLists: <List<String>>[
          <String>['p1', 'g1'],
          <String>['p1', 'g2'],
        ],
      );
      // 4-7. Four albums sharing 1 person + 1 genre with varying addedAtMs (tests recency & max 6 cap)
      await seedCandidate(
        albumId: 'c_1p_1g_newest',
        addedAtMs: 400,
        trackCatLists: <List<String>>[
          <String>['p1', 'g1'],
        ],
      );
      await seedCandidate(
        albumId: 'c_1p_1g_mid',
        addedAtMs: 300,
        trackCatLists: <List<String>>[
          <String>['p2', 'g2'],
        ],
      );
      await seedCandidate(
        albumId: 'c_1p_1g_old',
        addedAtMs: 200,
        trackCatLists: <List<String>>[
          <String>['p1', 'g1'],
        ],
      );
      await seedCandidate(
        albumId: 'c_1p_1g_oldest',
        addedAtMs: 100,
        trackCatLists: <List<String>>[
          <String>['p1', 'g1'],
        ],
      );
      // Excluded: shares ONLY genre (0 persons)
      await seedCandidate(
        albumId: 'c_genre_only',
        addedAtMs: 9999,
        trackCatLists: <List<String>>[
          <String>['g1', 'g2'],
        ],
      );
      // Excluded: removed album
      await seedCandidate(
        albumId: 'c_removed',
        addedAtMs: 9999,
        status: 'removed_from_library',
        trackCatLists: <List<String>>[
          <String>['p1', 'p2', 'g1', 'g2'],
        ],
      );

      final more = await discover.getMoreWorksForAlbum('src');
      expect(more.length, DiscoverService.kMaxMoreWorks);
      expect(
        more.map((m) => m.albumId).toList(),
        <String>[
          'c_2p_1g',
          'c_2p_0g',
          'c_1p_2g',
          'c_1p_1g_newest',
          'c_1p_1g_mid',
          'c_1p_1g_old',
        ],
      );
      // Verify cross-role/multi-track dedup counts!
      expect(more[2].sharedPersonGroupCount, 1);
      expect(more[2].sharedGenreCount, 2);
      expect(more.any((m) => m.albumId == 'src'), isFalse);
      expect(more.any((m) => m.albumId == 'c_genre_only'), isFalse);
      expect(more.any((m) => m.albumId == 'c_removed'), isFalse);
    });
  });

  // =========================================================================
  // 3. LyricsService
  // =========================================================================
  group('LyricsService', () {
    late Directory tempRoot;
    late LocalSandboxFileGateway sandbox;
    late LocalMetadataProbeGateway probe;
    late FideluneDatabase db;
    late LyricsService lyricsService;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('fidelune_lyrics_');
      sandbox = LocalSandboxFileGateway(sandboxRoot: tempRoot);
      final layout = await sandbox.initializeSandboxLayout();
      probe = LocalMetadataProbeGateway.fromSandbox(sandbox);
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      lyricsService = LyricsService(
        db: db,
        sandboxGateway: sandbox,
        metadataProbeGateway: probe,
        initialLayout: layout,
      );
    });

    tearDown(() async {
      await db.close();
      await probe.dispose();
      await sandbox.dispose();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    Future<TrackWithFile> loadTrackWithFile(String trackId) async {
      final tRow = await db.selectSingleOrNullMap(
        'SELECT * FROM tracks WHERE track_id = ?;',
        <Object?>[trackId],
      );
      final track = TrackRow.fromMap(tRow!);
      final fRow = await db.selectSingleOrNullMap(
        'SELECT * FROM physical_files WHERE file_id = ?;',
        <Object?>[track.fileId],
      );
      return TrackWithFile(
        track: track,
        file: PhysicalFileRow.fromMap(fRow!),
      );
    }

    Future<TrackWithFile> seedTrackWithAudio({
      required String albumId,
      required String fileId,
      required String trackId,
      required String audioRelPath,
      bool hasEmbeddedLyrics = false,
      String? embeddedLyricsInRawTags,
    }) async {
      final f = await _writeMusicFile(
        sandbox,
        audioRelPath,
        _buildPcmWav(frameCount: 4410, seed: 3),
      );
      final folder = SafePathNormalizer.parentFolder(audioRelPath);
      await _seedAlbum(
        db,
        albumId: albumId,
        folderRelPath: folder,
        title: 'Lyrics Album $albumId',
      );
      await _seedFile(
        db,
        fileId: fileId,
        sourceUri: audioRelPath,
        fileSizeBytes: f.size,
        mtimeNs: f.mtimeNs,
        codec: 'wav',
        quickHash: f.quickHash,
        fullHash: f.fullHash,
      );
      await _seedTrack(
        db,
        trackId: trackId,
        fileId: fileId,
        nativeAlbumId: albumId,
        title: 'Song $trackId',
        hasEmbeddedLyrics: hasEmbeddedLyrics,
        rawTagsJson: embeddedLyricsInRawTags == null
            ? null
            : jsonEncode(<String, Object?>{'LYRICS': embeddedLyricsInRawTags}),
      );
      return loadTrackWithFile(trackId);
    }

    test('enforces strict priority: (1) manual private copy > (2) embedded > (3) auto external .lrc > .txt', () async {
      final twf = await seedTrackWithAudio(
        albumId: 'alb_prio',
        fileId: 'f_prio',
        trackId: 'tr_prio',
        audioRelPath: 'Prio/01_song.wav',
        hasEmbeddedLyrics: true,
        embeddedLyricsInRawTags: '[00:05.00]Embedded Verse Line',
      );

      // Create BOTH auto external .lrc and .txt alongside audio.
      await _writeMusicFile(
        sandbox,
        'Prio/01_song.lrc',
        Uint8List.fromList(utf8.encode('[00:02.00]Auto External LRC Line')),
      );
      await _writeMusicFile(
        sandbox,
        'Prio/01_song.txt',
        Uint8List.fromList(utf8.encode('Auto External TXT Line')),
      );

      // Prepare an external picker file for manual import.
      final manualSrc = File(p.join(tempRoot.path, 'picked_manual.lrc'));
      await manualSrc.writeAsString('[00:01.00]Manual Private Copy Line');
      sandbox.enqueueImportFiles(<File>[manualSrc]);

      final imported = await lyricsService.importManualLyricForTrack('tr_prio');
      expect(imported.success, isTrue, reason: imported.error);

      // (1) Manual private copy wins over embedded and auto external.
      final res1 = await lyricsService.loadLyricsForTrack(twf);
      expect(res1.source, LyricsSourceKind.manualImported);
      expect(res1.hasLyrics, isTrue);
      expect(res1.parsed!.lines.first.text, 'Manual Private Copy Line');

      // Remove manual copy -> (2) Embedded wins over auto external!
      final removed = await lyricsService.removeManualLyricForTrack('tr_prio');
      expect(removed, isTrue);

      final res2 = await lyricsService.loadLyricsForTrack(twf);
      expect(res2.source, LyricsSourceKind.embedded);
      expect(res2.hasLyrics, isTrue);
      expect(res2.parsed!.lines.first.text, 'Embedded Verse Line');

      // Clear embedded flag -> (3a) Auto external .lrc wins over .txt!
      await db.runWriteTransaction<void>((tx) async {
        await tx.update(
          "UPDATE tracks SET has_embedded_lyrics = 0, raw_tags_json = NULL WHERE track_id = 'tr_prio';",
        );
      });
      final twfNoEmbed = await loadTrackWithFile('tr_prio');
      final res3 = await lyricsService.loadLyricsForTrack(twfNoEmbed);
      expect(res3.source, LyricsSourceKind.externalAuto);
      expect(res3.resolvedExternalRelPath, 'Prio/01_song.lrc');
      expect(res3.parsed!.lines.first.text, 'Auto External LRC Line');

      // Delete .lrc -> (3b) Falls back to auto external .txt!
      await File(p.join(sandbox.musicRootDir.path, 'Prio', '01_song.lrc')).delete();
      final res4 = await lyricsService.loadLyricsForTrack(twfNoEmbed);
      expect(res4.source, LyricsSourceKind.externalAuto);
      expect(res4.resolvedExternalRelPath, 'Prio/01_song.txt');
      expect(res4.parsed!.lines.first.text, 'Auto External TXT Line');
    });

    test('decodes GBK and 4-byte GB18030 external lyrics accurately', () async {
      // 1. 2-byte GBK .lrc
      final twfGbk = await seedTrackWithAudio(
        albumId: 'alb_gbk',
        fileId: 'f_gbk',
        trackId: 'tr_gbk',
        audioRelPath: 'Enc/gbk_song.wav',
      );
      final gbkBytes = Uint8List.fromList(
        cs.gbk.encode('[00:01.00]月光下的旋律\n[00:04.50]微风轻拂和纸\n'),
      );
      await _writeMusicFile(sandbox, 'Enc/gbk_song.lrc', gbkBytes);

      final gbkRes = await lyricsService.loadLyricsForTrack(twfGbk);
      expect(gbkRes.hasLyrics, isTrue, reason: gbkRes.error);
      expect(gbkRes.source, LyricsSourceKind.externalAuto);
      expect(gbkRes.encoding, anyOf('gbk', 'gb18030'));
      expect(gbkRes.parsed!.lines[0].text, '月光下的旋律');
      expect(gbkRes.parsed!.lines[1].text, '微风轻拂和纸');

      // 2. 4-byte GB18030 sequence:
      //    - Supplementary plane U+1F319 (🌙 crescent moon):
      //      pointer = 189000 + (0x1F319 - 0x10000) = 189000 + 62233 = 251233
      //      b4 = 251233 % 10 = 3 -> 0x33
      //      q1 = 25123
      //      b3 = 25123 % 126 = 49 -> 0x81 + 49 = 0xB2
      //      q2 = 199
      //      b2 = 199 % 10 = 9 -> 0x39
      //      b1 = 199 ~/ 10 = 19 -> 0x81 + 19 = 0x94
      //    Verify round-trip through CharsetDecoderService & LyricsService!
      final twfGb18030 = await seedTrackWithAudio(
        albumId: 'alb_gb18030',
        fileId: 'f_gb18030',
        trackId: 'tr_gb18030',
        audioRelPath: 'Enc/gb18030_song.wav',
      );
      final gb18030Bytes = Uint8List.fromList(<int>[
        ...ascii.encode('[00:02.00]'),
        ...cs.gbk.encode('夜色'),
        0x94, 0x39, 0xB2, 0x33, // 4-byte GB18030 for U+1F319 ('🌙')
        ...cs.gbk.encode('静谧\n'),
      ]);
      await _writeMusicFile(sandbox, 'Enc/gb18030_song.lrc', gb18030Bytes);

      final gb18030Res = await lyricsService.loadLyricsForTrack(twfGb18030);
      expect(gb18030Res.hasLyrics, isTrue, reason: gb18030Res.error);
      expect(gb18030Res.encoding, 'gb18030');
      expect(gb18030Res.parsed!.lines.first.text, '夜色🌙静谧');
    });

    test('distinguishes unreadable-encoding error explicitly from missing lyrics', () async {
      // Track A: genuinely no lyrics anywhere -> LyricsSourceKind.none, NO error!
      final twfMissing = await seedTrackWithAudio(
        albumId: 'alb_nolyric',
        fileId: 'f_nolyric',
        trackId: 'tr_nolyric',
        audioRelPath: 'NoLyric/quiet.wav',
      );
      final missingRes = await lyricsService.loadLyricsForTrack(twfMissing);
      expect(missingRes.source, LyricsSourceKind.none);
      expect(missingRes.hasLyrics, isFalse);
      expect(missingRes.hasError, isFalse);
      expect(missingRes.error, isNull);

      // Track B: external .lrc with malformed UTF-8 BOM + illegal bytes -> explicit error!
      final twfCorrupt = await seedTrackWithAudio(
        albumId: 'alb_badenc',
        fileId: 'f_badenc',
        trackId: 'tr_badenc',
        audioRelPath: 'BadEnc/corrupt.wav',
      );
      await _writeMusicFile(
        sandbox,
        'BadEnc/corrupt.lrc',
        Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, 0xFF, 0xFE, 0x80, 0xC0, 0xAF]),
      );
      final corruptRes = await lyricsService.loadLyricsForTrack(twfCorrupt);
      expect(corruptRes.source, LyricsSourceKind.externalAuto);
      expect(corruptRes.hasLyrics, isFalse);
      expect(corruptRes.hasError, isTrue);
      expect(corruptRes.error, isNotNull);
      expect(corruptRes.error, isNotEmpty);

      // Track C: binary NUL payload (non-UTF16) -> explicit error distinct from missing!
      final twfBinary = await seedTrackWithAudio(
        albumId: 'alb_bin',
        fileId: 'f_bin',
        trackId: 'tr_bin',
        audioRelPath: 'BinEnc/binary.wav',
      );
      await _writeMusicFile(
        sandbox,
        'BinEnc/binary.lrc',
        Uint8List.fromList(<int>[0x00, 0x01, 0x02, 0xFF, 0x00, 0x07, 0x80]),
      );
      final binRes = await lyricsService.loadLyricsForTrack(twfBinary);
      expect(binRes.source, LyricsSourceKind.externalAuto);
      expect(binRes.hasLyrics, isFalse);
      expect(binRes.hasError, isTrue);
      expect(binRes.error, isNotNull);
    });
  });

  // =========================================================================
  // 4. PortableBackupService (Audit 07 + G2 Final Review cross-backup edge cases)
  // =========================================================================
  group('PortableBackupService (Audit 07 + G2 Final Review)', () {
    late Directory tempRoot;
    late Directory exportDir;
    late LocalSandboxFileGateway gateway;
    late FideluneDatabase srcDb;
    late FideluneDatabase dstDb;
    late PortableBackupService srcBackup;
    late PortableBackupService dstBackup;
    var nowMs = 1710000000000;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('fidelune_bk_edge_');
      exportDir = Directory(p.join(tempRoot.path, 'exports'));
      gateway = LocalSandboxFileGateway(
        sandboxRoot: tempRoot,
        exportOutputDir: exportDir,
      );
      await gateway.initializeSandboxLayout();

      srcDb = FideluneDatabase.inMemory();
      await srcDb.ensureInitialized();
      dstDb = FideluneDatabase.inMemory();
      await dstDb.ensureInitialized();

      srcBackup = PortableBackupService(
        db: srcDb,
        fileGateway: gateway,
        nowMsProvider: () => nowMs,
      );
      dstBackup = PortableBackupService(
        db: dstDb,
        fileGateway: gateway,
        nowMsProvider: () => nowMs + 10000,
      );
    });

    tearDown(() async {
      await srcDb.close();
      await dstDb.close();
      await gateway.dispose();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('G2 cross-backup edge case: two sequential playlist backups with DIFFERENT CUE segments of SAME whole-image reuse one missing placeholder and promote cleanly together', () async {
      // Source library has ONE 2-second whole-image WAV (88200 frames @ 44.1kHz)
      // with two non-overlapping CUE segments:
      //   Segment 1: [0, 44100)     -> in Playlist "Side A"
      //   Segment 2: [44100, 88200) -> in Playlist "Side B"
      final wholeImg = await _writeMusicFile(
        gateway,
        'Concert/live_disc.wav',
        _buildPcmWav(frameCount: 88200, sampleRate: 44100, seed: 77),
      );

      await _seedAlbum(
        srcDb,
        albumId: 'src_alb_cue',
        folderRelPath: 'Concert',
        title: 'Live Concert Disc',
        originKey: OriginKeyBuilder.nativeCue('Concert/live_disc.cue'),
      );
      await _seedFile(
        srcDb,
        fileId: 'src_f_img',
        sourceUri: 'Concert/live_disc.wav',
        fileSizeBytes: wholeImg.size,
        mtimeNs: wholeImg.mtimeNs,
        codec: 'wav',
        sampleRate: 44100,
        totalPcmFrames: 88200,
        durationMs: 2000,
        quickHash: wholeImg.quickHash,
        fullHash: wholeImg.fullHash,
        isCueImage: true,
        cueRelativePath: 'Concert/live_disc.cue',
      );
      await _seedTrack(
        srcDb,
        trackId: 'src_seg1',
        fileId: 'src_f_img',
        nativeAlbumId: 'src_alb_cue',
        isCueTrack: true,
        cueTrackNo: 1,
        startFrame: 0,
        endFrame: 44100,
        title: 'Movement I',
        durationMs: 1000,
      );
      await _seedTrack(
        srcDb,
        trackId: 'src_seg2',
        fileId: 'src_f_img',
        nativeAlbumId: 'src_alb_cue',
        isCueTrack: true,
        cueTrackNo: 2,
        startFrame: 44100,
        endFrame: 88200,
        title: 'Movement II',
        durationMs: 1000,
      );
      await srcDb.runWriteTransaction<void>((tx) async {
        await tx.insert(
          "INSERT INTO playlists VALUES ('pl_side_a', 'Side A', 'side a', 0, NULL, 1000, 1000);",
        );
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('pl_side_a', 'src_seg1', 1024, 1001);",
        );
        await tx.insert(
          "INSERT INTO playlists VALUES ('pl_side_b', 'Side B', 'side b', 0, NULL, 2000, 2000);",
        );
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('pl_side_b', 'src_seg2', 1024, 2002);",
        );
      });

      final exp1 = await srcBackup.exportBackup(
        scope: BackupExportScope.singlePlaylist,
        singlePlaylistId: 'pl_side_a',
      );
      final exp2 = await srcBackup.exportBackup(
        scope: BackupExportScope.singlePlaylist,
        singlePlaylistId: 'pl_side_b',
      );
      expect(exp1.success, isTrue, reason: exp1.detail);
      expect(exp2.success, isTrue, reason: exp2.detail);

      // Step 1: Import Backup #1 (Segment 1) into empty dstDb.
      final plan1 = await dstBackup.preflightBackup(exp1.canonicalJson!);
      expect(plan1.isValid, isTrue, reason: plan1.rejectReason);
      expect(plan1.fileGroupMatches.single.matchKind, FileGroupMatchKind.missing);

      final commit1 = await dstBackup.commitRestore(
        plan1,
        const BackupUserResolutions(),
      );
      expect(commit1.isSuccess, isTrue, reason: commit1.detail);
      expect(commit1.placeholdersCreated, 1);

      final missingFilesAfter1 = await dstDb.selectMaps(
        "SELECT file_id FROM physical_files WHERE status = 'missing_file';",
      );
      expect(missingFilesAfter1, hasLength(1));
      final placeholderFileId = missingFilesAfter1.single['file_id']! as String;

      // Step 2: Import Backup #2 (Segment 2 of the SAME whole-image) sequentially!
      // Must detect reusableMissingPlaceholder & reuse the exact same placeholder file
      // with ZERO duplicate missing_file rows and ZERO old-side competition!
      final plan2 = await dstBackup.preflightBackup(exp2.canonicalJson!);
      expect(plan2.isValid, isTrue, reason: plan2.rejectReason);
      expect(
        plan2.fileGroupMatches.single.matchKind,
        FileGroupMatchKind.reusableMissingPlaceholder,
      );

      final commit2 = await dstBackup.commitRestore(
        plan2,
        const BackupUserResolutions(),
      );
      expect(commit2.isSuccess, isTrue, reason: commit2.detail);
      // Segment 2 is a brand-new CUE segment added onto the REUSED missing_file
      // placeholder (no duplicate missing_file row created!).
      expect(commit2.placeholdersCreated, 1);
      expect(commit2.placeholdersReused, 0);

      final missingFilesAfter2 = await dstDb.selectMaps(
        "SELECT file_id FROM physical_files WHERE status = 'missing_file';",
      );
      expect(missingFilesAfter2, hasLength(1));
      expect(missingFilesAfter2.single['file_id'], placeholderFileId);

      // Both placeholder CUE segments now hang off the single placeholder file!
      final placeholderTracks = await dstDb.selectMaps(
        'SELECT cue_track_no, start_frame, end_frame FROM tracks '
        'WHERE file_id = ? ORDER BY start_frame ASC;',
        <Object?>[placeholderFileId],
      );
      expect(placeholderTracks, hasLength(2));
      expect(placeholderTracks[0]['start_frame'], 0);
      expect(placeholderTracks[0]['end_frame'], 44100);
      expect(placeholderTracks[1]['start_frame'], 44100);
      expect(placeholderTracks[1]['end_frame'], 88200);

      // Step 3: Real whole-image arrives in dstDb with both active CUE segments!
      await _seedAlbum(
        dstDb,
        albumId: 'dst_real_alb',
        folderRelPath: 'RestoredConcert',
        title: 'Live Concert Disc',
        originKey: OriginKeyBuilder.nativeCue('RestoredConcert/live_disc.cue'),
      );
      await _seedFile(
        dstDb,
        fileId: 'dst_real_img',
        sourceUri: 'RestoredConcert/live_disc.wav',
        fileSizeBytes: wholeImg.size,
        mtimeNs: wholeImg.mtimeNs,
        codec: 'wav',
        sampleRate: 44100,
        totalPcmFrames: 88200,
        durationMs: 2000,
        quickHash: wholeImg.quickHash,
        fullHash: wholeImg.fullHash,
        isCueImage: true,
        cueRelativePath: 'RestoredConcert/live_disc.cue',
      );
      await _seedTrack(
        dstDb,
        trackId: 'dst_real_seg1',
        fileId: 'dst_real_img',
        nativeAlbumId: 'dst_real_alb',
        isCueTrack: true,
        cueTrackNo: 1,
        startFrame: 0,
        endFrame: 44100,
        title: 'Movement I',
        durationMs: 1000,
      );
      await _seedTrack(
        dstDb,
        trackId: 'dst_real_seg2',
        fileId: 'dst_real_img',
        nativeAlbumId: 'dst_real_alb',
        isCueTrack: true,
        cueTrackNo: 2,
        startFrame: 44100,
        endFrame: 88200,
        title: 'Movement II',
        durationMs: 1000,
      );

      final promo = await dstBackup.promotePlaceholdersForFile('dst_real_img');
      expect(promo.promotedFileCount, 1);
      expect(promo.promotedTrackCount, 2);
      expect(promo.skippedConflictFileCount, 0);

      // Placeholder file & restore_anchor shell completely cleaned up!
      expect(
        await dstDb.selectMaps("SELECT * FROM physical_files WHERE status = 'missing_file';"),
        isEmpty,
      );
      expect(
        await dstDb.selectMaps("SELECT * FROM albums WHERE status = 'restore_anchor';"),
        isEmpty,
      );

      // Both Side A and Side B now point directly to the real active CUE tracks!
      final sideA = await dstDb.selectMaps('''
SELECT pi.track_id, pi.added_at_ms
FROM playlist_items pi
JOIN playlists p ON p.playlist_id = pi.playlist_id
WHERE p.name = 'Side A';''');
      final sideB = await dstDb.selectMaps('''
SELECT pi.track_id, pi.added_at_ms
FROM playlist_items pi
JOIN playlists p ON p.playlist_id = pi.playlist_id
WHERE p.name = 'Side B';''');
      expect(sideA.single['track_id'], 'dst_real_seg1');
      expect(sideA.single['added_at_ms'], 1001);
      expect(sideB.single['track_id'], 'dst_real_seg2');
      expect(sideB.single['added_at_ms'], 2002);
    });

    test('corrupt content_sha256 is rejected with 0 DB writes', () async {
      final validJson = _buildSignedBackupJson(
        backupId: 'bk-corrupt-1',
        scope: BackupExportScope.playlists,
        favoriteAlbums: const <Map<String, Object?>>[],
        favoriteTracks: const <Map<String, Object?>>[],
        playlists: <Map<String, Object?>>[
          <String, Object?>{
            'playlist_id': 'pl_1',
            'name': 'Valid Mix',
            'created_at_ms': 1000,
            'items': const <Object?>[],
          },
        ],
      );

      // Corrupt the content_sha256 field (flip first hex char).
      final map = CanonicalJson.parse(validJson)! as Map<String, Object?>;
      final origSha = map['content_sha256']! as String;
      final flipped = (origSha[0] == 'a' ? 'b' : 'a') + origSha.substring(1);
      map['content_sha256'] = flipped;
      final tamperedJson = CanonicalJson.encode(map);

      final plan = await dstBackup.preflightBackup(tamperedJson);
      expect(plan.isValid, isFalse);
      expect(plan.rejectCode, BackupPreflightRejectCode.checksumMismatch);

      final commitRes = await dstBackup.commitRestore(
        plan,
        const BackupUserResolutions(),
      );
      expect(commitRes.status, BackupRestoreStatus.rejectedInvalidPlan);

      // Strictly 0 DB writes!
      expect(
        await dstDb.selectMaps('SELECT * FROM playlists WHERE is_system = 0;'),
        isEmpty,
      );
      expect(
        await dstDb.selectMaps('SELECT * FROM backup_restore_history;'),
        isEmpty,
      );
      expect(await dstDb.selectMaps('SELECT * FROM physical_files;'), isEmpty);
      expect(await dstDb.selectMaps('SELECT * FROM albums;'), isEmpty);
      expect(await dstDb.selectMaps('SELECT * FROM tracks;'), isEmpty);
    });

    test('duplicate backup_id OR duplicate content_sha256 is rejected', () async {
      final jsonA = _buildSignedBackupJson(
        backupId: 'bk-dup-alpha',
        scope: BackupExportScope.playlists,
        favoriteAlbums: const <Map<String, Object?>>[],
        favoriteTracks: const <Map<String, Object?>>[],
        playlists: <Map<String, Object?>>[
          <String, Object?>{
            'playlist_id': 'pl_orig',
            'name': 'Original Mix',
            'created_at_ms': 1000,
            'items': const <Object?>[],
          },
        ],
      );

      final planA = await dstBackup.preflightBackup(jsonA);
      expect(planA.isValid, isTrue, reason: planA.rejectReason);
      final commitA = await dstBackup.commitRestore(
        planA,
        const BackupUserResolutions(),
      );
      expect(commitA.isSuccess, isTrue);

      // Case 1: Same backup_id, DIFFERENT payload & valid new content_sha256 -> REJECTED!
      final sameIdDiffPayload = _buildSignedBackupJson(
        backupId: 'bk-dup-alpha',
        scope: BackupExportScope.playlists,
        favoriteAlbums: const <Map<String, Object?>>[],
        favoriteTracks: const <Map<String, Object?>>[],
        playlists: <Map<String, Object?>>[
          <String, Object?>{
            'playlist_id': 'pl_other',
            'name': 'Different Mix',
            'created_at_ms': 2000,
            'items': const <Object?>[],
          },
        ],
      );
      final dupById = await dstBackup.preflightBackup(sameIdDiffPayload);
      expect(dupById.isValid, isFalse);
      expect(dupById.rejectCode, BackupPreflightRejectCode.duplicateBackup);

      // Case 2: NEW backup_id, SAME payload (identical content_sha256) -> REJECTED!
      final diffIdSamePayload = _buildSignedBackupJson(
        backupId: 'bk-dup-beta',
        scope: BackupExportScope.playlists,
        favoriteAlbums: const <Map<String, Object?>>[],
        favoriteTracks: const <Map<String, Object?>>[],
        playlists: <Map<String, Object?>>[
          <String, Object?>{
            'playlist_id': 'pl_orig',
            'name': 'Original Mix',
            'created_at_ms': 1000,
            'items': const <Object?>[],
          },
        ],
      );
      final dupBySha = await dstBackup.preflightBackup(diffIdSamePayload);
      expect(dupBySha.isValid, isFalse);
      expect(dupBySha.rejectCode, BackupPreflightRejectCode.duplicateBackup);
    });

    test('detects system reserved playlist name conflicts ("收藏" / "播放历史") and allows clean rename', () async {
      final reservedJson = _buildSignedBackupJson(
        backupId: 'bk-reserved-1',
        scope: BackupExportScope.playlists,
        favoriteAlbums: const <Map<String, Object?>>[],
        favoriteTracks: const <Map<String, Object?>>[],
        playlists: <Map<String, Object?>>[
          <String, Object?>{
            'playlist_id': 'pl_res_fav',
            'name': '收藏',
            'created_at_ms': 1000,
            'items': const <Object?>[],
          },
          <String, Object?>{
            'playlist_id': 'pl_res_hist',
            'name': '播放历史',
            'created_at_ms': 1001,
            'items': const <Object?>[],
          },
        ],
      );

      final plan = await dstBackup.preflightBackup(reservedJson);
      expect(plan.isValid, isTrue, reason: plan.rejectReason);
      expect(plan.playlistConflicts, hasLength(2));
      expect(
        plan.playlistConflicts.every(
          (c) => c.kind == PlaylistConflictKind.reservedSystemName,
        ),
        isTrue,
      );

      // Attempting to commit without renaming -> rejected!
      final rejected = await dstBackup.commitRestore(
        plan,
        const BackupUserResolutions(),
      );
      expect(rejected.status, BackupRestoreStatus.rejectedUnresolvedConflicts);

      // Attempting to rename into another reserved name -> still rejected!
      final stillRejected = await dstBackup.commitRestore(
        plan,
        const BackupUserResolutions(
          backupPlaylistRenames: <String, String>{
            'pl_res_fav': '播放历史',
            'pl_res_hist': '我的历史',
          },
        ),
      );
      expect(
        stillRejected.status,
        BackupRestoreStatus.rejectedUnresolvedConflicts,
      );

      // Valid non-reserved renames -> commits cleanly!
      final committed = await dstBackup.commitRestore(
        plan,
        const BackupUserResolutions(
          backupPlaylistRenames: <String, String>{
            'pl_res_fav': '导入的收藏歌单',
            'pl_res_hist': '导入的历史歌单',
          },
        ),
      );
      expect(committed.isSuccess, isTrue, reason: committed.detail);
      expect(committed.playlistsCreated, 2);
    });

    test('failed commit rolls back ALL writes atomically', () async {
      final trackHash = 'd' * 64;
      final quickHash = 'e' * 64;
      final rollbackJson = _buildSignedBackupJson(
        backupId: 'bk-rollback-1',
        scope: BackupExportScope.playlists,
        favoriteAlbums: const <Map<String, Object?>>[],
        favoriteTracks: const <Map<String, Object?>>[],
        playlists: <Map<String, Object?>>[
          <String, Object?>{
            'playlist_id': 'pl_atomic',
            'name': 'Atomic Playlist',
            'created_at_ms': 1000,
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'track_id': 'tr_atomic_1',
                'relative_path': 'Atomic/01.flac',
                'file_size_bytes': 12345,
                'quick_content_hash': quickHash,
                'full_content_hash': trackHash,
                'is_cue_track': false,
                'cue_track_no': 0,
                'start_frame': 0,
                'end_frame': 44100,
                'pregap_start_frame': null,
                'sample_rate': 44100,
                'duration_ms': 1000,
                'title_raw': 'Atomic Song',
                'artist_raw': 'Atomic Artist',
                'album_raw': 'Atomic Album',
                'position': 0,
                'added_at_ms': 1005,
              },
            ],
          },
        ],
      );

      final plan = await dstBackup.preflightBackup(rollbackJson);
      expect(plan.isValid, isTrue, reason: plan.rejectReason);

      // Install a SQLite trigger that aborts at the FINAL step (inserting
      // backup_restore_history) AFTER placeholders, albums, tracks, playlists,
      // and playlist_items have all been inserted inside the write transaction.
      await dstDb.runWriteTransaction<void>((tx) async {
        await tx.execute('''
CREATE TRIGGER test_abort_backup_history
BEFORE INSERT ON backup_restore_history
BEGIN
  SELECT RAISE(ABORT, 'simulated_commit_failure');
END;''');
      });

      final failedRes = await dstBackup.commitRestore(
        plan,
        const BackupUserResolutions(),
      );
      expect(failedRes.status, BackupRestoreStatus.failedRolledBack);

      // Verify COMPLETE atomic rollback across every affected table!
      expect(
        await dstDb.selectMaps('SELECT * FROM playlists WHERE is_system = 0;'),
        isEmpty,
      );
      expect(await dstDb.selectMaps('SELECT * FROM playlist_items;'), isEmpty);
      expect(await dstDb.selectMaps('SELECT * FROM physical_files;'), isEmpty);
      expect(await dstDb.selectMaps('SELECT * FROM albums;'), isEmpty);
      expect(await dstDb.selectMaps('SELECT * FROM tracks;'), isEmpty);
      expect(
        await dstDb.selectMaps('SELECT * FROM backup_restore_history;'),
        isEmpty,
      );
      expect(
        await dstDb.selectMaps(
          "SELECT * FROM search_docs_meta WHERE entity_type = 'playlist' AND entity_id <> '$kSystemFavoritesPlaylistId';",
        ),
        isEmpty,
      );
    });
  });
}

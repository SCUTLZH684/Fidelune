import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fidelune/data/db/db_models.dart';
import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/data/db/fidelune_queries.dart';
import 'package:fidelune/data/db/schema_v1_ddl.dart';
import 'package:fidelune/domain/cache/artwork_cache_manager.dart';
import 'package:fidelune/domain/identity/path_and_identity.dart';
import 'package:fidelune/domain/scanner/full_hash_queue.dart';
import 'package:fidelune/domain/scanner/incremental_scanner.dart';
import 'package:fidelune/domain/scanner/scan_models.dart';
import 'package:fidelune/platform/local_desktop_gateways.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sq;

// =============================================================================
// Deterministic Synthetic Media & Harness Helpers
// =============================================================================

/// Builds a valid uncompressed PCM WAV buffer with an optional RIFF `id3 `
/// chunk containing ID3v2.3 UTF-8 metadata frames.
Uint8List buildTaggedWav({
  required int frameCount,
  int sampleRate = 44100,
  int channels = 2,
  int bitDepth = 16,
  int seed = 1,
  String? title,
  String? artist,
  String? album,
  String? albumArtist,
  String? composer,
  String? genre,
  String? year,
  String? trackPos,
  String? discPos,
  String? recordLabel,
  Uint8List? coverPngBytes,
}) {
  final bytesPerSample = bitDepth ~/ 8;
  final blockAlign = channels * bytesPerSample;
  final dataSize = frameCount * blockAlign;
  final byteRate = sampleRate * blockAlign;

  final id3Payload = _buildId3v23Tag(
    title: title,
    artist: artist,
    album: album,
    albumArtist: albumArtist,
    composer: composer,
    genre: genre,
    year: year,
    trackPos: trackPos,
    discPos: discPos,
    recordLabel: recordLabel,
    coverPngBytes: coverPngBytes,
  );

  final id3ChunkSize =
      id3Payload == null ? 0 : 8 + id3Payload.length + (id3Payload.length.isOdd ? 1 : 0);
  final dataPad = dataSize.isOdd ? 1 : 0;
  final totalSize = 44 + dataSize + dataPad + id3ChunkSize;

  final out = Uint8List(totalSize);
  final bd = ByteData.sublistView(out);

  out.setRange(0, 4, ascii.encode('RIFF'));
  bd.setUint32(4, totalSize - 8, Endian.little);
  out.setRange(8, 12, ascii.encode('WAVE'));

  // fmt chunk
  out.setRange(12, 16, ascii.encode('fmt '));
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, channels, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, byteRate, Endian.little);
  bd.setUint16(32, blockAlign, Endian.little);
  bd.setUint16(34, bitDepth, Endian.little);

  // data chunk
  out.setRange(36, 40, ascii.encode('data'));
  bd.setUint32(40, dataSize, Endian.little);
  for (var i = 0; i < dataSize; i++) {
    out[44 + i] = ((i * 29 + seed * 73 + (i >> 5)) & 0xFF);
  }

  if (id3Payload != null) {
    final chunkOffset = 44 + dataSize + dataPad;
    out.setRange(chunkOffset, chunkOffset + 4, ascii.encode('id3 '));
    bd.setUint32(chunkOffset + 4, id3Payload.length, Endian.little);
    out.setRange(chunkOffset + 8, chunkOffset + 8 + id3Payload.length, id3Payload);
  }

  return out;
}

Uint8List? _buildId3v23Tag({
  String? title,
  String? artist,
  String? album,
  String? albumArtist,
  String? composer,
  String? genre,
  String? year,
  String? trackPos,
  String? discPos,
  String? recordLabel,
  Uint8List? coverPngBytes,
}) {
  final frames = BytesBuilder(copy: false);

  void addTextFrame(String id, String? value) {
    if (value == null || value.isEmpty) return;
    final textBytes = utf8.encode(value);
    final payloadSize = 1 + textBytes.length;
    final header = Uint8List(10);
    header.setRange(0, 4, ascii.encode(id));
    ByteData.sublistView(header).setUint32(4, payloadSize, Endian.big);
    frames.add(header);
    frames.addByte(3); // UTF-8
    frames.add(textBytes);
  }

  addTextFrame('TIT2', title);
  addTextFrame('TPE1', artist);
  addTextFrame('TALB', album);
  addTextFrame('TPE2', albumArtist);
  addTextFrame('TCOM', composer);
  addTextFrame('TCON', genre);
  addTextFrame('TYER', year);
  addTextFrame('TRCK', trackPos);
  addTextFrame('TPOS', discPos);
  addTextFrame('TPUB', recordLabel);

  if (coverPngBytes != null && coverPngBytes.isNotEmpty) {
    final mime = ascii.encode('image/png');
    // encoding(1) + mime + NUL + picType(3=front) + desc(NUL) + imageBytes
    final payloadSize = 1 + mime.length + 1 + 1 + 1 + coverPngBytes.length;
    final header = Uint8List(10);
    header.setRange(0, 4, ascii.encode('APIC'));
    ByteData.sublistView(header).setUint32(4, payloadSize, Endian.big);
    frames.add(header);
    frames.addByte(0); // ISO-8859-1
    frames.add(mime);
    frames.addByte(0);
    frames.addByte(3); // Cover (front)
    frames.addByte(0); // empty description
    frames.add(coverPngBytes);
  }

  final frameBytes = frames.toBytes();
  if (frameBytes.isEmpty) return null;

  final tagSize = frameBytes.length;
  final out = Uint8List(10 + tagSize);
  out.setRange(0, 3, ascii.encode('ID3'));
  out[3] = 3; // ID3v2.3
  out[4] = 0;
  out[5] = 0;
  out[6] = (tagSize >> 21) & 0x7F;
  out[7] = (tagSize >> 14) & 0x7F;
  out[8] = (tagSize >> 7) & 0x7F;
  out[9] = tagSize & 0x7F;
  out.setRange(10, 10 + tagSize, frameBytes);
  return out;
}

/// Builds a valid PNG signature + IHDR chunk padded to [totalBytes].
Uint8List buildSyntheticPng({
  int width = 512,
  int height = 512,
  int totalBytes = 1024,
  int seed = 1,
}) {
  final effectiveLen = totalBytes < 64 ? 64 : totalBytes;
  final out = Uint8List(effectiveLen);
  final bd = ByteData.sublistView(out);
  // PNG magic signature
  out.setRange(0, 8, const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  // IHDR chunk length = 13
  bd.setUint32(8, 13, Endian.big);
  out.setRange(12, 16, ascii.encode('IHDR'));
  bd.setUint32(16, width, Endian.big);
  bd.setUint32(20, height, Endian.big);
  out[24] = 8; // bit depth
  out[25] = 2; // RGB
  for (var i = 33; i < effectiveLen; i++) {
    out[i] = (i * 13 + seed * 41) & 0xFF;
  }
  return out;
}

class _TestHarness {
  _TestHarness._({
    required this.tempRoot,
    required this.gateway,
    required this.probeGateway,
    required this.db,
    required this.scanner,
    required this.clock,
  });

  final Directory tempRoot;
  final LocalSandboxFileGateway gateway;
  final LocalMetadataProbeGateway probeGateway;
  final FideluneDatabase db;
  final IncrementalScanner scanner;
  final _ManualClock clock;

  static Future<_TestHarness> create({
    String identitySession = 'session-test-01',
    bool Function()? isPlayingProvider,
  }) async {
    final tempRoot = await Directory.systemTemp.createTemp(
      'fidelune_p3_t2_test_',
    );
    final gateway = LocalSandboxFileGateway(
      sandboxRoot: tempRoot,
      identitySession: identitySession,
    );
    final layout = await gateway.initializeSandboxLayout();
    final db = FideluneDatabase.openFile(
      File(layout.databasePath),
      allowCreateIfMissing: true,
    );
    await db.ensureInitialized();

    final probeGateway = LocalMetadataProbeGateway.fromSandbox(gateway);
    final clock = _ManualClock(1_700_000_000_000);
    final scanner = IncrementalScanner(
      db: db,
      fileGateway: gateway,
      metadataProbeGateway: probeGateway,
      isPlayingProvider: isPlayingProvider,
      identitySession: identitySession,
      initialLayout: layout,
      nowMsProvider: clock.next,
    );

    return _TestHarness._(
      tempRoot: tempRoot,
      gateway: gateway,
      probeGateway: probeGateway,
      db: db,
      scanner: scanner,
      clock: clock,
    );
  }

  File musicFile(String relPath) {
    return File(p.joinAll(<String>[gateway.musicRootDir.path, ...relPath.split('/')]));
  }

  Future<File> writeMusic(
    String relPath,
    Uint8List bytes, {
    DateTime? mtimeUtc,
  }) async {
    final file = musicFile(relPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    if (mtimeUtc != null) {
      await file.setLastModified(mtimeUtc);
    }
    return file;
  }

  Future<void> favoriteTrack(String trackId, {int? addedAtMs}) async {
    final ts = addedAtMs ?? clock.next();
    await db.runWriteTransaction<void>((tx) async {
      await tx.insert(
        'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
        'VALUES (?, ?, 0, ?);',
        <Object?>[kSystemFavoritesPlaylistId, trackId, ts],
      );
      await tx.update(
        'UPDATE tracks SET favorite_rev = favorite_rev + 1, updated_at_ms = ? '
        'WHERE track_id = ?;',
        <Object?>[ts, trackId],
      );
    }, notifyTables: const <String>{'playlist_items', 'tracks'});
  }

  Future<Set<String>> getFavoritedTrackIds() async {
    final rows = await db.selectMaps(
      'SELECT track_id FROM playlist_items WHERE playlist_id = ?;',
      const <Object?>[kSystemFavoritesPlaylistId],
    );
    return <String>{for (final r in rows) r['track_id']! as String};
  }

  Future<PhysicalFileRow> requireFileByUri(String uri) async {
    final row = await db.selectSingleOrNullMap(
      'SELECT * FROM physical_files WHERE source_uri = ? '
      "AND status IN ('active', 'corrupt_unreadable');",
      <Object?>[uri],
    );
    expect(row, isNotNull, reason: 'Expected active physical_file at $uri');
    return PhysicalFileRow.fromMap(row!);
  }

  Future<PhysicalFileRow> requireFileById(String fileId) async {
    final row = await db.selectSingleOrNullMap(
      'SELECT * FROM physical_files WHERE file_id = ?;',
      <Object?>[fileId],
    );
    expect(row, isNotNull, reason: 'Expected physical_file $fileId');
    return PhysicalFileRow.fromMap(row!);
  }

  Future<TrackRow> requireSingleTrackForFile(String fileId) async {
    final rows = await db.selectMaps(
      'SELECT * FROM tracks WHERE file_id = ?;',
      <Object?>[fileId],
    );
    expect(rows.length, 1, reason: 'Expected 1 track for file_id=$fileId');
    return TrackRow.fromMap(rows.first);
  }

  Future<void> dispose() async {
    await scanner.dispose();
    await db.close();
    await gateway.dispose();
    await probeGateway.dispose();
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  }
}

class _ManualClock {
  _ManualClock(this._currentMs);

  int _currentMs;

  int now() => _currentMs;

  int next([int stepMs = 1000]) {
    _currentMs += stepMs;
    return _currentMs;
  }
}

// =============================================================================
// Test Suite
// =============================================================================

void main() {
  // ---------------------------------------------------------------------------
  // 1. Schema v1, Compile Options, Migrations & Non-Implicit Open (§7 & §9)
  // ---------------------------------------------------------------------------
  group('1. Schema v1, Compile Options, Migrations & Non-Implicit Open (§7 & §9)', () {
    test(
      'verifyCompileOptions asserts ENABLE_FTS5, trigram tokenizer, and RETURNING are genuinely enabled',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final report = await harness.db.verifyCompileOptions(
          throwIfUnsupported: true,
        );
        expect(report.hasFts5, isTrue);
        expect(report.hasTrigramTokenizer, isTrue);
        expect(report.hasReturning, isTrue);
        expect(report.isAllRequiredSupported, isTrue);
        expect(report.compileOptions, contains('ENABLE_FTS5'));

        // Verify SQLite version >= 3.35.0 (bundled sqlite3 3.5.2 ships SQLite 3.50+).
        final versionParts = report.sqliteVersion
            .split('.')
            .map(int.parse)
            .toList(growable: false);
        expect(versionParts.length, greaterThanOrEqualTo(2));
        expect(
          versionParts[0] > 3 || (versionParts[0] == 3 && versionParts[1] >= 35),
          isTrue,
          reason: 'Expected SQLite >= 3.35.0, got ${report.sqliteVersion}',
        );

        // Verify user_version == Schema v1 and every Schema v1 table exists.
        final userVersionRow = await harness.db.selectSingleOrNullMap(
          'PRAGMA user_version;',
        );
        expect(userVersionRow?.values.first, kFideluneSchemaVersion);

        final tables = await harness.db.selectMaps(
          "SELECT name FROM sqlite_master WHERE type IN ('table', 'view');",
        );
        final tableNames = <String>{
          for (final r in tables) r['name']! as String,
        };
        for (final expectedTable in kSchemaV1TableNames) {
          expect(
            tableNames,
            contains(expectedTable),
            reason: 'Missing Schema v1 table $expectedTable',
          );
        }
        expect(tableNames, contains('album_tracks'));
      },
    );

    test(
      'verifyIntegrityAndForeignKeys returns ok and zero FK violations on populated DB',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        await harness.writeMusic(
          'Jazz/KindOfBlue/01_SoWhat.wav',
          buildTaggedWav(
            frameCount: 4410,
            seed: 7,
            title: 'So What',
            artist: 'Miles Davis',
            album: 'Kind of Blue',
            genre: 'Jazz',
            year: '1959',
          ),
        );
        final summary = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(summary?.filesAdded, 1);

        final health = await harness.db.verifyIntegrityAndForeignKeys();
        expect(health.isIntegrityOk, isTrue);
        expect(health.integrityMessages, const <String>['ok']);
        expect(health.foreignKeyViolations, isEmpty);
        expect(health.isHealthy, isTrue);
      },
    );

    test(
      'FideluneDatabase.openFile with allowCreateIfMissing: false refuses missing file and uninitialized empty file',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'fidelune_non_implicit_open_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        // Case A: Non-existent DB file must throw without implicitly creating a file.
        final missingFile = File(p.join(tempDir.path, 'missing_library.sqlite'));
        expect(missingFile.existsSync(), isFalse);
        expect(
          () => FideluneDatabase.openFile(
            missingFile,
            allowCreateIfMissing: false,
          ),
          throwsA(isA<sq.SqliteException>()),
        );
        expect(
          missingFile.existsSync(),
          isFalse,
          reason: 'openFile(allowCreateIfMissing: false) must NEVER create a missing DB file',
        );

        // Case B: Pre-existing 0-byte empty file must refuse to initialize an empty schema.
        final emptyFile = File(p.join(tempDir.path, 'empty_library.sqlite'));
        await emptyFile.writeAsBytes(const <int>[], flush: true);
        final openedEmpty = FideluneDatabase.openFile(
          emptyFile,
          allowCreateIfMissing: false,
        );
        try {
          await expectLater(
            openedEmpty.ensureInitialized(),
            throwsA(isA<FideluneDatabaseException>()),
          );
        } finally {
          await openedEmpty.close();
        }
      },
    );

    test(
      'createVerifiedPreMigrationBackup runs VACUUM INTO and produces verified SHA-256 snapshot',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        await harness.writeMusic(
          'Classical/Goldberg/01_Aria.wav',
          buildTaggedWav(
            frameCount: 4410,
            seed: 19,
            title: 'Aria',
            artist: 'Glenn Gould',
            album: 'Goldberg Variations',
            genre: 'Classical',
            year: '1981',
          ),
        );
        await harness.scanner.triggerScan(ScanTrigger.initial);
        final pf = await harness.requireFileByUri('Classical/Goldberg/01_Aria.wav');
        final track = await harness.requireSingleTrackForFile(pf.fileId);
        await harness.favoriteTrack(track.trackId);

        final verifiedSnapshot = File(
          p.join(
            harness.gateway.migrationStagingDir.path,
            'verified_v1_to_v2.sqlite',
          ),
        );

        final backup = await harness.db.createVerifiedPreMigrationBackup(
          verifiedTargetFile: verifiedSnapshot,
          targetVersion: 2,
          migrationBatchId: 'batch-test-001',
        );

        expect(backup.migrationBatchId, 'batch-test-001');
        expect(backup.dbInstanceId, isNotEmpty);
        expect(backup.sourceVersion, 1);
        expect(backup.targetVersion, 2);
        expect(backup.verifiedFilePath, verifiedSnapshot.path);
        expect(verifiedSnapshot.existsSync(), isTrue);
        expect(backup.sizeBytes, verifiedSnapshot.lengthSync());
        expect(backup.sizeBytes, greaterThan(0));

        // Independently recompute SHA-256 of the verified snapshot file.
        final independentSha =
            (await sha256.bind(verifiedSnapshot.openRead()).first).toString();
        expect(backup.sha256, independentSha);
        expect(backup.orgCounts['physical_files'], 1);
        expect(backup.orgCounts['albums'], 1);
        expect(backup.orgCounts['tracks'], 1);
        expect(backup.orgCounts['playlists'], 1); // sys_favorites
        expect(backup.orgCounts['playlist_items'], 1);

        // Verify no leftover .tmp-* staging file exists.
        final stagingEntries = harness.gateway.migrationStagingDir
            .listSync()
            .map((e) => p.basename(e.path))
            .toList();
        expect(stagingEntries, <String>['verified_v1_to_v2.sqlite']);

        // Independently open snapshot read-only and verify integrity + track data.
        final snapDb = sq.sqlite3.open(
          verifiedSnapshot.path,
          mode: sq.OpenMode.readOnly,
        );
        try {
          expect(
            snapDb.select('PRAGMA integrity_check;').first.values.first,
            'ok',
          );
          expect(snapDb.select('PRAGMA foreign_key_check;'), isEmpty);
          expect(snapDb.userVersion, 1);
          final snapTracks = snapDb.select('SELECT title_raw FROM tracks;');
          expect(snapTracks.length, 1);
          expect(snapTracks.first['title_raw'], 'Aria');
        } finally {
          snapDb.close();
        }
      },
    );

    test(
      'sys_favorites triggers keep_favorites and lock_favorites reject deletion and rename',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final seeded = await harness.db.selectSingleOrNullMap(
          'SELECT * FROM playlists WHERE playlist_id = ?;',
          const <Object?>[kSystemFavoritesPlaylistId],
        );
        expect(seeded, isNotNull);
        expect(seeded!['name'], '收藏');
        expect(seeded['is_system'], 1);
        expect(seeded['system_kind'], 'favorites');

        // keep_favorites: reject DELETE on sys_favorites.
        await expectLater(
          harness.db.runWriteTransaction<void>((tx) async {
            await tx.update(
              'DELETE FROM playlists WHERE playlist_id = ?;',
              const <Object?>[kSystemFavoritesPlaylistId],
            );
          }),
          throwsA(
            predicate<Object>(
              (e) => e.toString().contains('protected playlist'),
            ),
          ),
        );

        // lock_favorites: reject rename (name / name_norm) on sys_favorites.
        await expectLater(
          harness.db.runWriteTransaction<void>((tx) async {
            await tx.update(
              'UPDATE playlists SET name = ?, name_norm = ? WHERE playlist_id = ?;',
              const <Object?>['My Renamed Favs', 'my renamed favs', kSystemFavoritesPlaylistId],
            );
          }),
          throwsA(
            predicate<Object>(
              (e) => e.toString().contains('protected playlist'),
            ),
          ),
        );

        // lock_favorites: reject clearing is_system / changing playlist_id / system_kind.
        await expectLater(
          harness.db.runWriteTransaction<void>((tx) async {
            await tx.update(
              'UPDATE playlists SET is_system = 0 WHERE playlist_id = ?;',
              const <Object?>[kSystemFavoritesPlaylistId],
            );
          }),
          throwsA(
            predicate<Object>(
              (e) => e.toString().contains('protected playlist'),
            ),
          ),
        );

        // Verify sys_favorites row remains completely intact.
        final after = await harness.db.selectSingleOrNullMap(
          'SELECT * FROM playlists WHERE playlist_id = ?;',
          const <Object?>[kSystemFavoritesPlaylistId],
        );
        expect(after?['name'], '收藏');
        expect(after?['name_norm'], '收藏');
        expect(after?['is_system'], 1);
      },
    );

    test(
      'FsMutationLock enforces strict lock ordering before DB write transaction (§4)',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        await expectLater(
          harness.db.runWriteTransaction<void>((tx) async {
            await harness.db.runWithFsLock<void>(() async {});
          }),
          throwsA(isA<StateError>()),
        );
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 2. Incremental Scanner Stage A / A.5 / B / C (§3 & G2 Audit 05 / §9)
  // ---------------------------------------------------------------------------
  group('2. Incremental Scanner Stage A / A.5 / B / C (§3 & G2 Audit 05 / §9)', () {
    test(
      'initial scan discovers WAV files, extracts metadata, computes 4pt_192k_v1, creates native album, auto-categories, pending folder suggestions (NOT auto-applied), and syncs FTS5',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        // Small WAV (<= 192 KiB): quick hash == full hash computed on initial scan.
        final smallWav = buildTaggedWav(
          frameCount: 4410, // ~17.6 KiB PCM
          sampleRate: 44100,
          channels: 2,
          bitDepth: 16,
          seed: 11,
          title: 'Moonlight Sonata',
          artist: 'Ludwig van Beethoven; Maurizio Pollini',
          album: 'Late Piano Sonatas',
          albumArtist: 'Maurizio Pollini',
          composer: 'Ludwig van Beethoven',
          genre: 'Classical; Piano',
          year: '1995',
          trackPos: '1/2',
          recordLabel: 'Deutsche Grammophon',
        );

        // Large WAV (> 192 KiB): 4pt_192k_v1 samples 4 offsets without computing full hash yet.
        final largeWav = buildTaggedWav(
          frameCount: 56000, // 224,000 bytes PCM > 196,608 threshold
          sampleRate: 96000,
          channels: 2,
          bitDepth: 24,
          seed: 22,
          title: 'Hammerklavier Adagio',
          artist: 'Maurizio Pollini',
          album: 'Late Piano Sonatas',
          albumArtist: 'Maurizio Pollini',
          composer: 'Ludwig van Beethoven',
          genre: 'Classical',
          year: '1995',
          trackPos: '2/2',
          recordLabel: 'Deutsche Grammophon',
        );

        await harness.writeMusic(
          'ClassicalCollection/Beethoven_Sonatas/01_Moonlight.wav',
          smallWav,
        );
        await harness.writeMusic(
          'ClassicalCollection/Beethoven_Sonatas/02_Hammerklavier.wav',
          largeWav,
        );

        final summary = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(summary, isNotNull);
        expect(summary!.completedFullEnum, isTrue);
        expect(summary.filesAdded, 2);
        expect(summary.filesRebound, 0);
        expect(summary.filesConflicts, 0);
        expect(summary.filesMissing, 0);
        expect(summary.errorsCount, 0);
        expect(summary.fileOpens, 2);
        expect(summary.metadataParses, 2);

        // Verify physical_files rows & 4pt_192k_v1 hashing.
        final pf1 = await harness.requireFileByUri(
          'ClassicalCollection/Beethoven_Sonatas/01_Moonlight.wav',
        );
        final pf2 = await harness.requireFileByUri(
          'ClassicalCollection/Beethoven_Sonatas/02_Hammerklavier.wav',
        );

        expect(pf1.codec, 'wav');
        expect(pf1.isLossless, isTrue);
        expect(pf1.sampleRate, 44100);
        expect(pf1.bitDepth, 16);
        expect(pf1.channels, 2);
        expect(pf1.quickHashAlgo, '4pt_192k_v1');
        expect(pf1.quickContentHash, isNotNull);
        expect(pf1.quickContentHash!.length, 64);
        expect(pf1.fullContentHash, pf1.quickContentHash);

        expect(pf2.fileSizeBytes, greaterThan(ContentHashing.quickHashThresholdBytes));
        expect(pf2.sampleRate, 96000);
        expect(pf2.bitDepth, 24);
        expect(pf2.quickHashAlgo, '4pt_192k_v1');
        expect(pf2.quickContentHash, isNotNull);
        expect(pf2.quickContentHash!.length, 64);
        expect(pf2.fullContentHash, isNull); // deferred to FullHashQueue

        // Verify single native album created with both tracks and CD + Hi-Res badges.
        final albums = await harness.db.selectMaps(
          "SELECT * FROM albums WHERE album_kind = 'native' AND status = 'active';",
        );
        expect(albums.length, 1);
        final album = AlbumRow.fromMap(albums.first);
        expect(album.titleDisplay, 'Late Piano Sonatas');
        expect(album.artistDisplay, 'Maurizio Pollini');
        expect(album.year, 1995);
        expect(album.hasCdBadge, isTrue);
        expect(album.hasHiResBadge, isTrue);

        // Verify auto-categories (`person_group` and `genre`).
        final catRows = await harness.db.selectMaps(
          "SELECT dimension, name_norm, source, status FROM categories WHERE status = 'active';",
        );
        final personNorms = <String>{
          for (final r in catRows)
            if (r['dimension'] == 'person_group') r['name_norm']! as String,
        };
        final genreNorms = <String>{
          for (final r in catRows)
            if (r['dimension'] == 'genre') r['name_norm']! as String,
        };
        expect(
          personNorms,
          containsAll(<String>['ludwig van beethoven', 'maurizio pollini']),
        );
        expect(genreNorms, containsAll(<String>['classical', 'piano']));

        // Verify `pending` folder category suggestion created for ancestor
        // folder `ClassicalCollection` and NOT auto-applied to `categories`!
        final suggestions = await harness.db.selectMaps(
          'SELECT folder_rel_path, suggested_name, suggested_norm, status '
          'FROM folder_category_suggestions;',
        );
        expect(
          suggestions.any(
            (s) =>
                s['folder_rel_path'] == 'ClassicalCollection' &&
                s['suggested_norm'] == 'classicalcollection' &&
                s['status'] == 'pending',
          ),
          isTrue,
        );
        expect(personNorms, isNot(contains('classicalcollection')));
        expect(
          catRows.where((r) => r['source'] == 'folder_suggestion'),
          isEmpty,
        );

        // Verify FTS5 trigram index synced for tracks, album, and categories.
        final trackHits = await harness.db.searchLibrary(rawQuery: 'Moonlight');
        expect(
          trackHits.any((h) => h.entityType == SearchEntityType.track),
          isTrue,
        );
        final albumHits = await harness.db.searchLibrary(rawQuery: 'Sonatas');
        expect(
          albumHits.any((h) => h.entityType == SearchEntityType.album),
          isTrue,
        );
        final catHits = await harness.db.searchLibrary(rawQuery: 'Pollini');
        expect(
          catHits.any((h) => h.entityType == SearchEntityType.categoryPerson),
          isTrue,
        );
      },
    );

    test(
      'unchanged rescan opens ZERO audio files (fileOpens == 0, metadataParses == 0)',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        await harness.writeMusic(
          'AlbumA/01.wav',
          buildTaggedWav(frameCount: 4000, seed: 1, title: 'Track 1', album: 'Album A'),
        );
        await harness.writeMusic(
          'AlbumA/02.wav',
          buildTaggedWav(frameCount: 5000, seed: 2, title: 'Track 2', album: 'Album A'),
        );

        final first = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(first!.filesAdded, 2);
        expect(first.fileOpens, 2);
        expect(first.metadataParses, 2);

        final second = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(second, isNotNull);
        expect(second!.completedFullEnum, isTrue);
        expect(second.fileOpens, 0);
        expect(second.metadataParses, 0);
        expect(second.filesAdded, 0);
        expect(second.filesRebound, 0);
        expect(second.filesModified, 0);
        expect(second.filesConflicts, 0);
        expect(second.filesMissing, 0);
        expect(second.errorsCount, 0);

        // Verify scan_runs telemetry persisted the zero-open run.
        final runRow = await harness.db.selectSingleOrNullMap(
          'SELECT file_opens, metadata_parses, completed_full_enum '
          'FROM scan_runs WHERE scan_run_id = ?;',
          <Object?>[second.scanRunId],
        );
        expect(runRow?['file_opens'], 0);
        expect(runRow?['metadata_parses'], 0);
        expect(runRow?['completed_full_enum'], 1);
      },
    );

    test(
      'displaced old path (X moves a->b, Y takes a) preserves X file_id/track_id/favorites and creates fresh Y without inheriting favorites',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final wavX = buildTaggedWav(
          frameCount: 4410,
          seed: 101,
          title: 'Song X',
          artist: 'Artist X',
          album: 'Displaced Album',
        );
        final wavY = buildTaggedWav(
          frameCount: 6000,
          seed: 202,
          title: 'Song Y',
          artist: 'Artist Y',
          album: 'Displaced Album',
        );

        await harness.writeMusic('Displaced/a.wav', wavX);
        final init = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(init!.filesAdded, 1);

        final oldXFile = await harness.requireFileByUri('Displaced/a.wav');
        final oldXTrack = await harness.requireSingleTrackForFile(oldXFile.fileId);
        await harness.favoriteTrack(oldXTrack.trackId);

        // Move X from a -> b, and place completely new Y at a.
        await harness.musicFile('Displaced/a.wav').rename(
          harness.musicFile('Displaced/b.wav').path,
        );
        await harness.writeMusic('Displaced/a.wav', wavY);

        final rescan = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(rescan, isNotNull);
        expect(rescan!.completedFullEnum, isTrue);
        expect(rescan.filesRebound, 1);
        expect(rescan.filesAdded, 1);
        expect(rescan.filesConflicts, 0);
        expect(rescan.errorsCount, 0);

        // X at b kept exact file_id, track_id, and sys_favorites entry.
        final newXFile = await harness.requireFileByUri('Displaced/b.wav');
        expect(newXFile.fileId, oldXFile.fileId);
        expect(newXFile.status, 'active');
        final newXTrack = await harness.requireSingleTrackForFile(newXFile.fileId);
        expect(newXTrack.trackId, oldXTrack.trackId);

        // Y at a received brand-new file_id & track_id and did NOT inherit X's favorite!
        final yFile = await harness.requireFileByUri('Displaced/a.wav');
        expect(yFile.fileId, isNot(oldXFile.fileId));
        final yTrack = await harness.requireSingleTrackForFile(yFile.fileId);
        expect(yTrack.trackId, isNot(oldXTrack.trackId));
        expect(yTrack.titleRaw, 'Song Y');

        final favs = await harness.getFavoritedTrackIds();
        expect(favs, contains(oldXTrack.trackId));
        expect(favs, isNot(contains(yTrack.trackId)));
        expect(favs.length, 1);

        final health = await harness.db.verifyIntegrityAndForeignKeys();
        expect(health.isHealthy, isTrue);
      },
    );

    test(
      'swap cycle (X at a, Y at b -> a=Y, b=X) commits atomically via temporary replaced_conflict without unique constraint crash, preserving both file_ids & favorites',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final wavX = buildTaggedWav(
          frameCount: 4000,
          seed: 31,
          title: 'Track X',
          artist: 'Duo',
          album: 'Swap Album',
        );
        final wavY = buildTaggedWav(
          frameCount: 5200,
          seed: 47,
          title: 'Track Y',
          artist: 'Duo',
          album: 'Swap Album',
        );

        await harness.writeMusic('Swap/a.wav', wavX);
        await harness.writeMusic('Swap/b.wav', wavY);

        final init = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(init!.filesAdded, 2);

        final oldX = await harness.requireFileByUri('Swap/a.wav');
        final oldY = await harness.requireFileByUri('Swap/b.wav');
        final trackX = await harness.requireSingleTrackForFile(oldX.fileId);
        final trackY = await harness.requireSingleTrackForFile(oldY.fileId);
        await harness.favoriteTrack(trackX.trackId);
        await harness.favoriteTrack(trackY.trackId);

        // Swap files atomically on disk: a <-> b.
        final fileA = harness.musicFile('Swap/a.wav');
        final fileB = harness.musicFile('Swap/b.wav');
        final tmp = harness.musicFile('Swap/_swap_tmp.bin');
        await fileA.rename(tmp.path);
        await fileB.rename(fileA.path);
        await tmp.rename(fileB.path);

        final rescan = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(rescan, isNotNull);
        expect(rescan!.completedFullEnum, isTrue);
        expect(rescan.filesRebound, 2);
        expect(rescan.filesAdded, 0);
        expect(rescan.filesConflicts, 0);
        expect(rescan.errorsCount, 0);

        // Verify X is now at Swap/b.wav and Y is now at Swap/a.wav with original IDs & favorites.
        final afterAtB = await harness.requireFileByUri('Swap/b.wav');
        final afterAtA = await harness.requireFileByUri('Swap/a.wav');
        expect(afterAtB.fileId, oldX.fileId);
        expect(afterAtA.fileId, oldY.fileId);
        expect(afterAtB.status, 'active');
        expect(afterAtA.status, 'active');

        final favs = await harness.getFavoritedTrackIds();
        expect(favs, <String>{trackX.trackId, trackY.trackId});

        // No leftover replaced_conflict rows remain.
        final conflictRows = await harness.db.selectMaps(
          "SELECT file_id FROM physical_files WHERE status = 'replaced_conflict';",
        );
        expect(conflictRows, isEmpty);

        final health = await harness.db.verifyIntegrityAndForeignKeys();
        expect(health.isHealthy, isTrue);
      },
    );

    test(
      'duplicate-copy competition (X at a -> a=Y, b=X, c=X) isolates into scan_issues and preserves X identity; deleting one copy disambiguates & rebinds cleanly',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final wavX = buildTaggedWav(
          frameCount: 4800,
          seed: 55,
          title: 'Original X',
          artist: 'Soloist',
          album: 'Dup Competition',
        );
        final wavY = buildTaggedWav(
          frameCount: 6400,
          seed: 66,
          title: 'Intruder Y',
          artist: 'Other',
          album: 'Dup Competition',
        );

        await harness.writeMusic('Dup/a.wav', wavX);
        final init = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(init!.filesAdded, 1);

        final oldX = await harness.requireFileByUri('Dup/a.wav');
        final trackX = await harness.requireSingleTrackForFile(oldX.fileId);
        await harness.favoriteTrack(trackX.trackId);

        // Replace a with Y and place two identical copies of X at b and c.
        await harness.writeMusic('Dup/a.wav', wavY);
        await harness.writeMusic('Dup/b.wav', wavX);
        await harness.writeMusic('Dup/c.wav', wavX);

        final conflictScan = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(conflictScan, isNotNull);
        expect(conflictScan!.completedFullEnum, isTrue);
        expect(conflictScan.filesRebound, 0);
        expect(conflictScan.filesAdded, 1); // Y at a
        expect(conflictScan.filesConflicts, greaterThanOrEqualTo(2));

        // X's old identity & favorite are preserved in `replaced_conflict` state.
        final isolatedX = await harness.requireFileById(oldX.fileId);
        expect(isolatedX.status, 'replaced_conflict');
        expect(isolatedX.fullContentHash, oldX.fullContentHash);

        // Y at a is active with a fresh ID and no favorite.
        final yFile = await harness.requireFileByUri('Dup/a.wav');
        expect(yFile.fileId, isNot(oldX.fileId));
        final yTrack = await harness.requireSingleTrackForFile(yFile.fileId);
        final favsDuringConflict = await harness.getFavoritedTrackIds();
        expect(favsDuringConflict, <String>{trackX.trackId});
        expect(favsDuringConflict, isNot(contains(yTrack.trackId)));

        // Neither b nor c was guessed or added as an active file.
        final bOrC = await harness.db.selectMaps(
          "SELECT file_id FROM physical_files WHERE source_uri IN ('Dup/b.wav', 'Dup/c.wav');",
        );
        expect(bOrC, isEmpty);

        // scan_issues recorded the ambiguity isolation.
        final issues = await harness.db.selectMaps(
          'SELECT issue_code, detail_message FROM scan_issues WHERE scan_run_id = ?;',
          <Object?>[conflictScan.scanRunId],
        );
        expect(
          issues.any((i) => i['issue_code'] == 'ambiguous_content_match'),
          isTrue,
        );

        // Now remove one competing copy (Dup/b.wav), leaving only Dup/c.wav.
        await harness.musicFile('Dup/b.wav').delete();

        final resolveScan = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(resolveScan, isNotNull);
        expect(resolveScan!.completedFullEnum, isTrue);
        expect(resolveScan.filesRebound, 1);
        expect(resolveScan.filesConflicts, 0);
        expect(resolveScan.errorsCount, 0);

        // X cleanly rebound to Dup/c.wav preserving exact file_id, track_id, and favorite!
        final reboundX = await harness.requireFileByUri('Dup/c.wav');
        expect(reboundX.fileId, oldX.fileId);
        expect(reboundX.status, 'active');
        final reboundTrack = await harness.requireSingleTrackForFile(reboundX.fileId);
        expect(reboundTrack.trackId, trackX.trackId);
        expect(await harness.getFavoritedTrackIds(), <String>{trackX.trackId});
      },
    );

    test(
      'same-size + same-mtime replacement (G2 Final Review §5) never falsely treats different content as unchanged or rebound',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final fixedTime = DateTime.utc(2026, 6, 15, 12, 0, 0);
        // Build two WAVs with IDENTICAL byte length (same frameCount & equal-length tags)
        // but completely different PCM audio bytes.
        final wavX1 = buildTaggedWav(
          frameCount: 4410,
          seed: 10,
          title: 'TrackAAA',
          artist: 'ArtistAA',
          album: 'SameStat',
        );
        final wavY1 = buildTaggedWav(
          frameCount: 4410,
          seed: 99,
          title: 'TrackBBB',
          artist: 'ArtistBB',
          album: 'SameStat',
        );
        expect(wavX1.length, wavY1.length);

        // --- Sub-case A: Active file replaced in-place with identical size & identical mtime
        //     (detected via APFS generation/resource identity change). ---
        const pathA = 'SameStat/active_slot.wav';
        harness.gateway.simulatedApfsMetadata[pathA] =
            const SimulatedApfsFileIdentity(
              fsResourceKey: 'apfs-res-1',
              generationId: 'gen-1',
            );
        await harness.writeMusic(pathA, wavX1, mtimeUtc: fixedTime);

        final scan1 = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(scan1!.filesAdded, 1);
        final oldActiveFile = await harness.requireFileByUri(pathA);
        final oldActiveTrack =
            await harness.requireSingleTrackForFile(oldActiveFile.fileId);
        await harness.favoriteTrack(oldActiveTrack.trackId);

        // Overwrite pathA with wavY1 (EXACT same size & EXACT same mtime),
        // with a new APFS generationId reflecting file replacement.
        await harness.writeMusic(pathA, wavY1, mtimeUtc: fixedTime);
        harness.gateway.simulatedApfsMetadata[pathA] =
            const SimulatedApfsFileIdentity(
              fsResourceKey: 'apfs-res-2',
              generationId: 'gen-2',
            );

        final scan2 = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(scan2!.completedFullEnum, isTrue);
        expect(scan2.filesAdded, 1);
        expect(scan2.filesRebound, 0);

        // Old X must be preserved as replaced_conflict with its favorite;
        // New Y must NOT steal X's file_id, track_id, or favorite!
        final oldActiveAfter = await harness.requireFileById(oldActiveFile.fileId);
        expect(oldActiveAfter.status, 'replaced_conflict');
        final newActiveFile = await harness.requireFileByUri(pathA);
        expect(newActiveFile.fileId, isNot(oldActiveFile.fileId));
        expect(newActiveFile.fileSizeBytes, oldActiveFile.fileSizeBytes);
        expect(newActiveFile.mtimeNs, oldActiveFile.mtimeNs);
        expect(newActiveFile.fullContentHash, isNot(oldActiveFile.fullContentHash));
        final newActiveTrack =
            await harness.requireSingleTrackForFile(newActiveFile.fileId);
        expect(newActiveTrack.trackId, isNot(oldActiveTrack.trackId));
        expect(
          await harness.getFavoritedTrackIds(),
          isNot(contains(newActiveTrack.trackId)),
        );

        // --- Sub-case B: Prior missing_file X at pathB, then Y with IDENTICAL path,
        //     IDENTICAL size, and IDENTICAL mtime (no APFS metadata) takes pathB! ---
        const pathB = 'SameStat/missing_slot.wav';
        final wavX2 = buildTaggedWav(
          frameCount: 4410,
          seed: 120,
          title: 'GoneAAA1',
          artist: 'ArtistCC',
          album: 'SameStat',
        );
        final wavY2 = buildTaggedWav(
          frameCount: 4410,
          seed: 220,
          title: 'TakeBBB2',
          artist: 'ArtistDD',
          album: 'SameStat',
        );
        expect(wavX2.length, wavY2.length);

        await harness.writeMusic(pathB, wavX2, mtimeUtc: fixedTime);
        await harness.scanner.triggerScan(ScanTrigger.manual);
        final oldMissingFile = await harness.requireFileByUri(pathB);
        final oldMissingTrack =
            await harness.requireSingleTrackForFile(oldMissingFile.fileId);
        await harness.favoriteTrack(oldMissingTrack.trackId);

        // Delete pathB and scan so X transitions to `missing_file`.
        await harness.musicFile(pathB).delete();
        final missingScan = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(missingScan!.filesMissing, 1);
        expect(
          (await harness.requireFileById(oldMissingFile.fileId)).status,
          'missing_file',
        );

        // Place Y2 at the EXACT same pathB with IDENTICAL byte size & IDENTICAL mtime!
        await harness.writeMusic(pathB, wavY2, mtimeUtc: fixedTime);
        final replaceScan = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(replaceScan!.filesRebound, 0);
        expect(replaceScan.filesAdded, 1);

        // X must remain `missing_file` with its favorite; Y2 must be a brand-new row!
        expect(
          (await harness.requireFileById(oldMissingFile.fileId)).status,
          'missing_file',
        );
        final y2File = await harness.requireFileByUri(pathB);
        expect(y2File.fileId, isNot(oldMissingFile.fileId));
        expect(y2File.fileSizeBytes, oldMissingFile.fileSizeBytes);
        expect(y2File.mtimeNs, oldMissingFile.mtimeNs);
        final y2Track = await harness.requireSingleTrackForFile(y2File.fileId);
        expect(
          await harness.getFavoritedTrackIds(),
          contains(oldMissingTrack.trackId),
        );
        expect(
          await harness.getFavoritedTrackIds(),
          isNot(contains(y2Track.trackId)),
        );
      },
    );

    test(
      'P3 B multi-disc grouping merges consistent CD 1 / CD 2 into ONE native album and keeps conflicting release evidence separate',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        // Consistent multi-disc release under AlbumRoot/CD 1 and AlbumRoot/CD 2.
        await harness.writeMusic(
          'MergedBox/CD 1/01_Part1.wav',
          buildTaggedWav(
            frameCount: 4000,
            seed: 1,
            title: 'Part I',
            artist: 'Orchestra',
            album: 'Complete Symphonies',
            albumArtist: 'Berlin Philharmonic',
            year: '1988',
            discPos: '1/2',
            trackPos: '1/1',
            recordLabel: 'Decca',
          ),
        );
        await harness.writeMusic(
          'MergedBox/CD 2/01_Part2.wav',
          buildTaggedWav(
            frameCount: 4000,
            seed: 2,
            title: 'Part II',
            artist: 'Orchestra',
            album: 'Complete Symphonies',
            albumArtist: 'Berlin Philharmonic',
            year: '1988',
            discPos: '2/2',
            trackPos: '1/1',
            recordLabel: 'Decca',
          ),
        );

        // Conflicting release evidence (year 1991 vs 2004) under ConflictBox/CD 1 & CD 2.
        await harness.writeMusic(
          'ConflictBox/CD 1/01_Old.wav',
          buildTaggedWav(
            frameCount: 4000,
            seed: 3,
            title: 'Old Edition Track',
            artist: 'Quartet',
            album: 'Anthology',
            albumArtist: 'Quartet',
            year: '1991',
            discPos: '1/2',
            trackPos: '1/1',
          ),
        );
        await harness.writeMusic(
          'ConflictBox/CD 2/01_Remaster.wav',
          buildTaggedWav(
            frameCount: 4000,
            seed: 4,
            title: 'Remaster Track',
            artist: 'Quartet',
            album: 'Anthology',
            albumArtist: 'Quartet',
            year: '2004', // conflicts with CD 1's year 1991!
            discPos: '2/2',
            trackPos: '1/1',
          ),
        );

        final summary = await harness.scanner.triggerScan(ScanTrigger.initial);
        expect(summary!.filesAdded, 4);
        expect(summary.errorsCount, 0);

        // MergedBox -> exactly ONE native album with folder_rel_path == 'MergedBox' and disc 1 + disc 2.
        final mergedAlbums = await harness.db.selectMaps(
          "SELECT * FROM albums WHERE title_display = 'Complete Symphonies' AND status = 'active';",
        );
        expect(mergedAlbums.length, 1);
        final mergedAlbum = AlbumRow.fromMap(mergedAlbums.first);
        expect(mergedAlbum.folderRelPath, 'MergedBox');

        final mergedTracks = await harness.db.selectMaps(
          'SELECT title_raw, disc_number FROM tracks '
          'WHERE native_album_id = ? ORDER BY disc_number ASC;',
          <Object?>[mergedAlbum.albumId],
        );
        expect(mergedTracks.length, 2);
        expect(mergedTracks[0]['disc_number'], 1);
        expect(mergedTracks[0]['title_raw'], 'Part I');
        expect(mergedTracks[1]['disc_number'], 2);
        expect(mergedTracks[1]['title_raw'], 'Part II');

        // ConflictBox -> stayed TWO separate native albums (ConflictBox/CD 1 and ConflictBox/CD 2).
        final conflictAlbums = await harness.db.selectMaps(
          "SELECT folder_rel_path FROM albums WHERE title_display = 'Anthology' "
          "AND status = 'active' ORDER BY folder_rel_path ASC;",
        );
        expect(conflictAlbums.length, 2);
        expect(conflictAlbums[0]['folder_rel_path'], 'ConflictBox/CD 1');
        expect(conflictAlbums[1]['folder_rel_path'], 'ConflictBox/CD 2');
      },
    );

    test(
      'persistent correction_rules keep removed native album and suppressed category blocked across rescans',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        await harness.writeMusic(
          'BlockedAlbum/01_Track.wav',
          buildTaggedWav(
            frameCount: 4000,
            seed: 71,
            title: 'Blocked Song 1',
            artist: 'Suppressed Artist',
            album: 'Removed Album',
            genre: 'BlockedGenre',
          ),
        );
        await harness.scanner.triggerScan(ScanTrigger.initial);

        final albumRow = await harness.db.selectSingleOrNullMap(
          "SELECT album_id, origin_key FROM albums WHERE title_display = 'Removed Album';",
        );
        expect(albumRow, isNotNull);
        final removedAlbumId = albumRow!['album_id']! as String;
        final removedOriginKey = albumRow['origin_key']! as String;

        final genreRow = await harness.db.selectSingleOrNullMap(
          "SELECT category_id FROM categories WHERE dimension = 'genre' AND name_norm = 'blockedgenre';",
        );
        expect(genreRow, isNotNull);
        final suppressedGenreId = genreRow!['category_id']! as String;

        // Apply persistent `remove_album` and `remove_category` correction rules.
        final nowMs = harness.clock.next();
        await harness.db.runWriteTransaction<void>((tx) async {
          await tx.update(
            "UPDATE albums SET status = 'removed_from_library', updated_at_ms = ? WHERE album_id = ?;",
            <Object?>[nowMs, removedAlbumId],
          );
          await tx.update(
            "UPDATE tracks SET status = 'removed_from_library', updated_at_ms = ? WHERE native_album_id = ?;",
            <Object?>[nowMs, removedAlbumId],
          );
          await tx.insert(
            '''
INSERT INTO correction_rules(
  rule_id, rule_type, target_album_id, target_origin_key, is_active, created_at_ms
) VALUES ('rule-rem-alb', 'remove_album', ?, ?, 1, ?);''',
            <Object?>[removedAlbumId, removedOriginKey, nowMs],
          );

          await tx.update(
            "UPDATE categories SET status = 'suppressed', updated_at_ms = ? WHERE category_id = ?;",
            <Object?>[nowMs, suppressedGenreId],
          );
          await tx.insert(
            '''
INSERT INTO correction_rules(
  rule_id, rule_type, target_category_id, target_dimension, target_name_norm,
  is_active, created_at_ms
) VALUES ('rule-rem-cat', 'remove_category', ?, 'genre', 'blockedgenre', 1, ?);''',
            <Object?>[suppressedGenreId, nowMs],
          );
        });

        // Add a new file inside the removed album folder AND another album's
        // track tagged with the suppressed genre, then rescan.
        await harness.writeMusic(
          'BlockedAlbum/02_NewTrack.wav',
          buildTaggedWav(
            frameCount: 4000,
            seed: 72,
            title: 'Blocked Song 2',
            artist: 'Suppressed Artist',
            album: 'Removed Album',
            genre: 'BlockedGenre',
          ),
        );
        await harness.writeMusic(
          'AllowedAlbum/01_Ok.wav',
          buildTaggedWav(
            frameCount: 4000,
            seed: 73,
            title: 'Allowed Song',
            artist: 'Active Artist',
            album: 'Allowed Album',
            genre: 'BlockedGenre; Jazz',
          ),
        );

        final rescan = await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(rescan!.errorsCount, 0);

        // Removed native album must remain blocked (never re-created as active!).
        final activeRemovedAlbums = await harness.db.selectMaps(
          "SELECT album_id FROM albums WHERE origin_key = ? AND status = 'active';",
          <Object?>[removedOriginKey],
        );
        expect(activeRemovedAlbums, isEmpty);

        final blockedTracks = await harness.db.selectMaps(
          'SELECT status FROM tracks WHERE native_album_id = ?;',
          <Object?>[removedAlbumId],
        );
        expect(blockedTracks.length, 2);
        for (final t in blockedTracks) {
          expect(t['status'], 'removed_from_library');
        }

        // Suppressed genre must remain suppressed and NOT linked to Allowed Song,
        // while non-suppressed genre 'Jazz' IS auto-created & linked!
        final activeBlockedGenres = await harness.db.selectMaps(
          "SELECT category_id FROM categories WHERE dimension = 'genre' "
          "AND name_norm = 'blockedgenre' AND status = 'active';",
        );
        expect(activeBlockedGenres, isEmpty);

        final allowedFile = await harness.requireFileByUri('AllowedAlbum/01_Ok.wav');
        final allowedTrack =
            await harness.requireSingleTrackForFile(allowedFile.fileId);
        final allowedGenreLinks = await harness.db.selectMaps(
          '''
SELECT c.name_norm
FROM track_categories tc
JOIN categories c ON c.category_id = tc.category_id
WHERE tc.track_id = ? AND c.dimension = 'genre';''',
          <Object?>[allowedTrack.trackId],
        );
        final linkedGenreNorms =
            allowedGenreLinks.map((r) => r['name_norm']! as String).toSet();
        expect(linkedGenreNorms, contains('jazz'));
        expect(linkedGenreNorms, isNot(contains('blockedgenre')));
      },
    );

    test(
      'custom_folder album recursively syncs album_links on subfolder add/move-out and marks missing_folder when folder disappears',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        await harness.writeMusic(
          'MixRoot/top.wav',
          buildTaggedWav(frameCount: 4000, seed: 1, title: 'Top Track', album: 'T'),
        );
        await harness.writeMusic(
          'MixRoot/SubA/nested1.wav',
          buildTaggedWav(frameCount: 4000, seed: 2, title: 'Nested 1', album: 'S1'),
        );
        // Sibling with shared prefix (`MixRoot2`) verifies BINARY range never matches it!
        await harness.writeMusic(
          'MixRoot2/outside.wav',
          buildTaggedWav(frameCount: 4000, seed: 3, title: 'Outside Prefix', album: 'Out'),
        );

        // Register a custom_folder album anchored at `MixRoot`.
        const customAlbumId = 'custom-mixroot-1';
        final nowMs = harness.clock.next();
        await harness.db.runWriteTransaction<void>((tx) async {
          await tx.insert(
            '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, status, added_at_ms, updated_at_ms
) VALUES (?, 'local', 'custom_folder', ?, 'MixRoot', 'MixRoot', 'MixRoot', 'active', ?, ?);''',
            <Object?>[
              customAlbumId,
              OriginKeyBuilder.customFolder('MixRoot'),
              nowMs,
              nowMs,
            ],
          );
        });

        // Scan 1: recursively links MixRoot/top.wav and MixRoot/SubA/nested1.wav (excludes MixRoot2).
        await harness.scanner.triggerScan(ScanTrigger.initial);
        Future<Set<String>> linkedUris() async {
          final rows = await harness.db.selectMaps(
            '''
SELECT pf.source_uri
FROM album_links al
JOIN tracks t ON t.track_id = al.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE al.album_id = ?;''',
            const <Object?>[customAlbumId],
          );
          return <String>{for (final r in rows) r['source_uri']! as String};
        }

        expect(
          await linkedUris(),
          <String>{'MixRoot/top.wav', 'MixRoot/SubA/nested1.wav'},
        );

        // Scan 2: add deeper subfolder file -> automatically linked!
        await harness.writeMusic(
          'MixRoot/SubA/Deep/nested2.wav',
          buildTaggedWav(frameCount: 4000, seed: 4, title: 'Nested 2', album: 'S2'),
        );
        await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(
          await linkedUris(),
          <String>{
            'MixRoot/top.wav',
            'MixRoot/SubA/nested1.wav',
            'MixRoot/SubA/Deep/nested2.wav',
          },
        );

        // Scan 3: move nested1.wav out of MixRoot into MixRoot2 -> removed from album_links!
        await harness.musicFile('MixRoot/SubA/nested1.wav').rename(
          harness.musicFile('MixRoot2/nested1.wav').path,
        );
        await harness.scanner.triggerScan(ScanTrigger.manual);
        expect(
          await linkedUris(),
          <String>{'MixRoot/top.wav', 'MixRoot/SubA/Deep/nested2.wav'},
        );

        // Scan 4: remove entire MixRoot directory -> custom album marked `missing_folder`
        // and its album_links cleared!
        await Directory(p.join(harness.gateway.musicRootDir.path, 'MixRoot'))
            .delete(recursive: true);
        await harness.scanner.triggerScan(ScanTrigger.manual);

        final customRow = await harness.db.selectSingleOrNullMap(
          'SELECT status FROM albums WHERE album_id = ?;',
          const <Object?>[customAlbumId],
        );
        expect(customRow?['status'], 'missing_folder');
        expect(await linkedUris(), isEmpty);
      },
    );

    test(
      'FullHashQueue backfills full_content_hash for protected large files (>192 KiB) and yields while playing',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final largeWav = buildTaggedWav(
          frameCount: 55000, // 220,000 bytes > 196,608 threshold
          seed: 88,
          title: 'Large Protected Track',
          album: 'HiRes Album',
        );
        await harness.writeMusic('HiRes/large.wav', largeWav);
        await harness.scanner.triggerScan(ScanTrigger.initial);

        final pfBefore = await harness.requireFileByUri('HiRes/large.wav');
        expect(pfBefore.fullContentHash, isNull);
        final track = await harness.requireSingleTrackForFile(pfBefore.fileId);
        await harness.favoriteTrack(track.trackId);

        var isPlaying = true;
        final queue = FullHashQueue(
          database: harness.db,
          fileGateway: harness.gateway,
          isPlayingProvider: () => isPlaying,
          identitySession: harness.gateway.identitySession,
          playingYieldDelay: const Duration(milliseconds: 20),
          interFileYieldDelay: Duration.zero,
          nowMsProvider: harness.clock.next,
        );
        addTearDown(queue.dispose);

        final enqueued = await queue.scheduleProtectedBackfill();
        expect(enqueued, 1);

        // While playing, queue yields without completing the file.
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(queue.completedCount, 0);
        expect(queue.currentStatus.isYieldingToPlayback, isTrue);

        // Stop playback -> queue wakes and completes full SHA-256 backfill.
        isPlaying = false;
        queue.notifyPlaybackStateChanged(false);
        await queue.drain();

        expect(queue.completedCount, 1);
        final pfAfter = await harness.requireFileById(pfBefore.fileId);
        final expectedSha = sha256.convert(largeWav).toString();
        expect(pfAfter.fullContentHash, expectedSha);

        // Verify native album's content_full_sig is also populated now.
        final albumRow = await harness.db.selectSingleOrNullMap(
          'SELECT content_full_sig FROM albums WHERE album_id = ?;',
          <Object?>[track.nativeAlbumId],
        );
        expect(albumRow?['content_full_sig'], isNotNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 3. ArtworkCacheManager (§7)
  // ---------------------------------------------------------------------------
  group('3. ArtworkCacheManager (§7)', () {
    test(
      'tracks 512 and 1200 cache entries and updates LRU timestamp on cache hit',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final pngBytes = buildSyntheticPng(width: 600, height: 600, totalBytes: 1200);
        final artSha = sha256.convert(pngBytes).toString();
        await harness.writeMusic('ArtAlbum/cover.png', pngBytes);

        final cacheManager = ArtworkCacheManager(
          database: harness.db,
          fileGateway: harness.gateway,
          artworkCacheDir: harness.gateway.artworkCacheDir,
          nowMsProvider: harness.clock.next,
        );

        final thumb = await cacheManager.getOrGenerateArtwork(
          sourceRelativePath: 'ArtAlbum/cover.png',
          artworkSha256: artSha,
          bucket: ArtworkCacheBucket.thumb512,
        );
        final detail = await cacheManager.getOrGenerateArtwork(
          sourceRelativePath: 'ArtAlbum/cover.png',
          artworkSha256: artSha,
          bucket: ArtworkCacheBucket.detail1200,
        );

        expect(thumb, isNotNull);
        expect(detail, isNotNull);
        expect(thumb!.bucket, 'artwork_thumb_512');
        expect(detail!.bucket, 'artwork_detail_1200');
        expect(thumb.sizeBytes, pngBytes.length);
        expect(detail.sizeBytes, pngBytes.length);

        // Verify physical cache files exist in 512/ and 1200/ directories.
        expect(
          File(p.join(harness.gateway.artworkCacheDir.path, thumb.relPath)).existsSync(),
          isTrue,
        );
        expect(
          File(p.join(harness.gateway.artworkCacheDir.path, detail.relPath)).existsSync(),
          isTrue,
        );

        final entries = await cacheManager.listCacheEntries();
        expect(entries.length, 2);
        expect(await cacheManager.getTotalCacheBytes(), pngBytes.length * 2);

        // Cache hit on thumb512 refreshes last_accessed_at_ms without recreating file.
        final thumbHit = await cacheManager.getOrGenerateArtwork(
          sourceRelativePath: 'ArtAlbum/cover.png',
          artworkSha256: artSha,
          bucket: ArtworkCacheBucket.thumb512,
        );
        expect(thumbHit, isNotNull);
        expect(thumbHit!.lastAccessedAtMs, greaterThan(thumb.lastAccessedAtMs));
      },
    );

    test(
      'evicts oldest LRU entries down to ~85% when over limit while skipping pinned and active keys',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        final externalActiveKeys = <String>{};
        final cacheManager = ArtworkCacheManager(
          database: harness.db,
          fileGateway: harness.gateway,
          artworkCacheDir: harness.gateway.artworkCacheDir,
          activeKeysProvider: () => externalActiveKeys,
          nowMsProvider: harness.clock.next,
        );

        // Create 10 real 1,000-byte cache files (total = 10,000 B) across 512 & 1200 buckets.
        final keys = <String>[];
        final filesByKey = <String, File>{};
        for (var i = 0; i < 10; i++) {
          final bucket = i.isEven
              ? ArtworkCacheBucket.thumb512
              : ArtworkCacheBucket.detail1200;
          final fakeSha = sha256.convert(utf8.encode('art-$i')).toString();
          final relPath = '${bucket.maxPx}/$fakeSha.png';
          final file = File(p.join(harness.gateway.artworkCacheDir.path, relPath));
          await file.parent.create(recursive: true);
          await file.writeAsBytes(buildSyntheticPng(totalBytes: 1000, seed: i), flush: true);

          final entry = await cacheManager.recordCacheEntry(
            bucket: bucket,
            artworkSha256: fakeSha,
            relPath: relPath,
            sizeBytes: 1000,
          );
          keys.add(entry.cacheKey);
          filesByKey[entry.cacheKey] = file;
        }
        expect(await cacheManager.getTotalCacheBytes(), 10000);

        // Protect the 2 oldest entries: key[0] via pinActiveKey, key[1] via activeKeysProvider.
        cacheManager.pinActiveKey(keys[0]);
        externalActiveKeys.add(keys[1]);

        // Enforce 8,000-byte limit -> target is floor(8000 * 0.85) = 6,800 bytes.
        // Should skip keys[0] and keys[1], and evict keys[2], keys[3], keys[4], keys[5]
        // (4 * 1000 = 4000 B evicted, leaving 6000 B <= 6800 B).
        final res = await cacheManager.enforceCacheLimit(limitBytesOverride: 8000);
        expect(res.limitBytes, 8000);
        expect(res.targetBytes, 6800);
        expect(res.evictedCount, 4);
        expect(res.evictedBytes, 4000);
        expect(res.remainingBytes, 6000);
        expect(res.remainingBytes, lessThanOrEqualTo(res.targetBytes));

        final remainingKeys =
            (await cacheManager.listCacheEntries()).map((e) => e.cacheKey).toSet();
        // Protected oldest keys survived both in DB and on disk.
        expect(remainingKeys, containsAll(<String>[keys[0], keys[1]]));
        expect(filesByKey[keys[0]]!.existsSync(), isTrue);
        expect(filesByKey[keys[1]]!.existsSync(), isTrue);

        // Evicted oldest unpinned keys were removed from BOTH DB and disk.
        for (final evictedKey in keys.sublist(2, 6)) {
          expect(remainingKeys, isNot(contains(evictedKey)));
          expect(filesByKey[evictedKey]!.existsSync(), isFalse);
        }

        // Newest 4 entries survived both in DB and on disk.
        for (final keptKey in keys.sublist(6)) {
          expect(remainingKeys, contains(keptKey));
          expect(filesByKey[keptKey]!.existsSync(), isTrue);
        }

        // Unpinning key[0] allows it to be evicted on a tighter limit.
        cacheManager.unpinActiveKey(keys[0]);
        final res2 = await cacheManager.enforceCacheLimit(limitBytesOverride: 5500);
        expect(res2.evictedCount, greaterThanOrEqualTo(1));
        expect(filesByKey[keys[0]]!.existsSync(), isFalse);
        expect(filesByKey[keys[1]]!.existsSync(), isTrue); // still externally active
      },
    );

    test(
      'clearRebuildableCache removes artwork cache and orphan tmp jobs while leaving originals, DB org tables, recovery_records, and imported_lyrics 100% intact',
      () async {
        final harness = await _TestHarness.create();
        addTearDown(harness.dispose);

        // 1. Populate real Music/ original + scan + favorites + recovery_records + imported_lyrics.
        final originalBytes = buildTaggedWav(
          frameCount: 4410,
          seed: 42,
          title: 'Precious Original',
          artist: 'Master',
          album: 'Protected Album',
          genre: 'Chamber',
        );
        final originalFile = await harness.writeMusic(
          'Protected/01_Original.wav',
          originalBytes,
        );
        final coverBytes = buildSyntheticPng(totalBytes: 1500, seed: 9);
        final coverSha = sha256.convert(coverBytes).toString();
        await harness.writeMusic('Protected/cover.png', coverBytes);

        await harness.scanner.triggerScan(ScanTrigger.initial);
        final pf = await harness.requireFileByUri('Protected/01_Original.wav');
        final track = await harness.requireSingleTrackForFile(pf.fileId);
        await harness.favoriteTrack(track.trackId);

        // Create a recovery_record + correction_rule + imported_lyrics file.
        final nowMs = harness.clock.next();
        final importedLyricFile = File(
          p.join(harness.gateway.importedLyricsDir.path, '${track.trackId}.lrc'),
        );
        await importedLyricFile.writeAsString('[00:01.00]Hello Fidelune\n', flush: true);

        await harness.db.runWriteTransaction<void>((tx) async {
          await tx.insert(
            '''
INSERT INTO track_lyrics(
  track_id, manual_imported_filename, manual_imported_at_ms, updated_at_ms
) VALUES (?, ?, ?, ?);''',
            <Object?>[track.trackId, '${track.trackId}.lrc', nowMs, nowMs],
          );
          await tx.insert(
            '''
INSERT INTO correction_rules(
  rule_id, rule_type, target_album_id, target_origin_key, is_active, created_at_ms
) VALUES ('rule-rec-1', 'remove_album', ?, 'v1:native_dir|f=Other|a=x|d=', 1, ?);''',
            <Object?>[track.nativeAlbumId, nowMs],
          );
          await tx.insert(
            '''
INSERT INTO recovery_records(
  record_id, record_type, rule_id, display_name, display_name_norm,
  reason_code, snapshot_json, status, deleted_at_ms
) VALUES ('rec-1', 'album', 'rule-rec-1', 'Protected Album', 'protected album', 'user_remove', '{}', 'recoverable', ?);''',
            <Object?>[nowMs],
          );
          // Seed an active fs_operation_journal entry so its tmp job dir is protected.
          await tx.insert(
            '''
INSERT INTO fs_operation_journal(
  op_id, op_type, phase, work_dir_rel, payload_json, created_at_ms, updated_at_ms
) VALUES ('journal-active-job', 'move_file', 'prepared', 'journal-active-job', '{}', ?, ?);''',
            <Object?>[nowMs, nowMs],
          );
        });

        // 2. Populate rebuildable artwork cache entries + orphan & active tmp job dirs.
        final cacheManager = ArtworkCacheManager(
          database: harness.db,
          fileGateway: harness.gateway,
          artworkCacheDir: harness.gateway.artworkCacheDir,
          nowMsProvider: harness.clock.next,
        );
        final cached512 = await cacheManager.getOrGenerateArtwork(
          sourceRelativePath: 'Protected/cover.png',
          artworkSha256: coverSha,
          bucket: ArtworkCacheBucket.thumb512,
        );
        final cached1200 = await cacheManager.getOrGenerateArtwork(
          sourceRelativePath: 'Protected/cover.png',
          artworkSha256: coverSha,
          bucket: ArtworkCacheBucket.detail1200,
        );
        expect(cached512, isNotNull);
        expect(cached1200, isNotNull);
        expect((await cacheManager.listCacheEntries()).length, 2);

        final orphanJobDir = Directory(
          p.join(harness.gateway.tmpWorkDir.path, 'orphan-job-999'),
        );
        await orphanJobDir.create(recursive: true);
        await File(p.join(orphanJobDir.path, 'temp.bin')).writeAsBytes(<int>[1, 2, 3]);

        final activeJobDir = Directory(
          p.join(harness.gateway.tmpWorkDir.path, 'caller-active-job'),
        );
        await activeJobDir.create(recursive: true);

        final journalJobDir = Directory(
          p.join(harness.gateway.tmpWorkDir.path, 'journal-active-job'),
        );
        await journalJobDir.create(recursive: true);

        // 3. Execute one-click rebuildable cache clear.
        final clearRes = await cacheManager.clearRebuildableCache(
          const <String>['caller-active-job'],
        );
        expect(clearRes.success, isTrue);

        // 4. Verify rebuildable cache rows, files, and orphan jobs are gone.
        expect(await cacheManager.listCacheEntries(), isEmpty);
        expect(await cacheManager.getTotalCacheBytes(), 0);
        expect(
          File(p.join(harness.gateway.artworkCacheDir.path, cached512!.relPath)).existsSync(),
          isFalse,
        );
        expect(
          File(p.join(harness.gateway.artworkCacheDir.path, cached1200!.relPath)).existsSync(),
          isFalse,
        );
        expect(orphanJobDir.existsSync(), isFalse);
        expect(activeJobDir.existsSync(), isTrue);
        expect(journalJobDir.existsSync(), isTrue);

        // 5. Verify originals, DB org tables, recovery_records, and imported_lyrics are 100% intact!
        expect(originalFile.existsSync(), isTrue);
        expect(await originalFile.readAsBytes(), originalBytes);
        expect(harness.musicFile('Protected/cover.png').existsSync(), isTrue);

        expect(importedLyricFile.existsSync(), isTrue);
        expect(await importedLyricFile.readAsString(), '[00:01.00]Hello Fidelune\n');

        expect((await harness.db.selectMaps('SELECT * FROM physical_files;')).length, 1);
        expect((await harness.db.selectMaps('SELECT * FROM albums;')).length, 1);
        expect((await harness.db.selectMaps('SELECT * FROM tracks;')).length, 1);
        expect(await harness.getFavoritedTrackIds(), <String>{track.trackId});
        expect((await harness.db.selectMaps('SELECT * FROM recovery_records;')).length, 1);
        expect((await harness.db.selectMaps('SELECT * FROM correction_rules;')).length, 1);
        expect((await harness.db.selectMaps('SELECT * FROM track_lyrics;')).length, 1);

        final health = await harness.db.verifyIntegrityAndForeignKeys();
        expect(health.isHealthy, isTrue);
      },
    );
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/domain/backup/portable_backup_service.dart';
import 'package:fidelune/domain/file_ops/file_management_service.dart';
import 'package:fidelune/domain/identity/path_and_identity.dart';
import 'package:fidelune/platform/local_desktop_gateways.dart';
import 'package:fidelune/platform/platform_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Builds a valid uncompressed 16-bit stereo 44.1 kHz PCM WAV buffer with
/// [frameCount] frames filled deterministically from [seed].
Uint8List buildSyntheticPcmWav({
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
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, channels, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, byteRate, Endian.little);
  bd.setUint16(32, blockAlign, Endian.little);
  bd.setUint16(34, bitDepth, Endian.little);
  out.setRange(36, 40, ascii.encode('data'));
  bd.setUint32(40, dataSize, Endian.little);

  for (var i = 0; i < dataSize; i++) {
    out[44 + i] = ((i * 31 + seed * 17) & 0xFF);
  }
  return out;
}

Future<({File file, int size, int mtimeNs, String quickHash, String fullHash})>
    writeMusicFile(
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

Future<void> seedAlbum(
  FideluneDatabase db, {
  required String albumId,
  String albumKind = 'native',
  required String originKey,
  required String folderRelPath,
  required String title,
  String artist = 'Artist',
  String status = 'active',
  int nowMs = 1000,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, artist_display, status, added_at_ms, updated_at_ms
)
VALUES (?, 'local', ?, ?, ?, ?, ?, ?, ?, ?, ?);''',
      <Object?>[
        albumId,
        albumKind,
        originKey,
        folderRelPath,
        title,
        title,
        artist,
        status,
        nowMs,
        nowMs,
      ],
    );
  });
}

Future<void> seedPhysicalFile(
  FideluneDatabase db, {
  required String fileId,
  required String sourceUri,
  required int fileSizeBytes,
  required int mtimeNs,
  String codec = 'wav',
  bool isLossless = true,
  int sampleRate = 44100,
  int? bitDepth = 16,
  int channels = 2,
  int totalPcmFrames = 44100,
  int durationMs = 1000,
  String? quickHash,
  String? fullHash,
  bool isCueImage = false,
  String? cueRelativePath,
  String? cueSha256,
  int? cueSizeBytes,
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
  full_content_hash, is_cue_image, cue_relative_path, cue_sha256,
  cue_size_bytes, status, created_at_ms, updated_at_ms
)
VALUES (
  ?, 'local', ?, ?, ?, ?, 1, ?, ?, 0, ?, ?, ?, ?, ?, '4pt_192k_v1', ?, ?,
  ?, ?, ?, ?, ?, ?, ?
);''',
      <Object?>[
        fileId,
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
        cueSha256,
        cueSizeBytes,
        status,
        nowMs,
        nowMs,
      ],
    );
  });
}

Future<void> seedTrack(
  FideluneDatabase db, {
  required String trackId,
  required String fileId,
  required String nativeAlbumId,
  bool isCueTrack = false,
  int cueTrackNo = 0,
  int startFrame = 0,
  int? endFrame = 44100,
  int? pregapStartFrame,
  required String title,
  String artist = 'Artist',
  String album = 'Album',
  int discNumber = 1,
  int trackNumber = 1,
  int durationMs = 1000,
  String status = 'active',
  int playCount = 0,
  int nowMs = 1000,
}) async {
  await db.runWriteTransaction<void>((tx) async {
    await tx.insert(
      '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, is_cue_track, cue_track_no,
  start_frame, end_frame, pregap_start_frame,
  title_raw, artist_raw, album_raw, disc_number, track_number, duration_ms,
  audio_badge, play_count, has_ever_played, status, added_at_ms, updated_at_ms
)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'cd', ?, ?, ?, ?, ?);''',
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
        discNumber,
        trackNumber,
        durationMs,
        playCount,
        playCount > 0 ? 1 : 0,
        status,
        nowMs,
        nowMs,
      ],
    );
  });
}

void main() {
  group('CanonicalJson strict encoder & parser (§8)', () {
    test('sorts keys by Unicode scalar code points and escapes 0x00..0x1F as \\uXXXX', () {
      // U+E000 (57344) < U+1F600 (128512) by Unicode scalar order,
      // even though UTF-16 code unit 0xD83D < 0xE000!
      final input = <String, Object?>{
        '😀': 2,
        '\uE000': 1,
        'a': 'line1\nline2\t"q"\\b\u0000',
      };
      final encoded = CanonicalJson.encode(input);
      expect(
        encoded,
        '{"a":"line1\\u000aline2\\u0009\\"q\\"\\\\b\\u0000","\uE000":1,"😀":2}',
      );
      final parsed = CanonicalJson.parse(encoded) as Map<String, Object?>;
      expect(parsed['a'], 'line1\nline2\t"q"\\b\u0000');
      expect(parsed['\uE000'], 1);
      expect(parsed['😀'], 2);
    });

    test('rejects double, NaN, -0, leading zeros, duplicate keys, and depth > 16', () {
      expect(
        () => CanonicalJson.encode(<String, Object?>{'x': 1.5}),
        throwsA(isA<CanonicalJsonException>()),
      );
      expect(
        () => CanonicalJson.encode(<String, Object?>{'x': double.nan}),
        throwsA(isA<CanonicalJsonException>()),
      );
      expect(
        () => CanonicalJson.parse('{"x":1.0}'),
        throwsA(isA<CanonicalJsonException>()),
      );
      expect(
        () => CanonicalJson.parse('{"x":-0}'),
        throwsA(isA<CanonicalJsonException>()),
      );
      expect(
        () => CanonicalJson.parse('{"x":01}'),
        throwsA(isA<CanonicalJsonException>()),
      );
      expect(
        () => CanonicalJson.parse('{"a":1,"a":2}'),
        throwsA(isA<CanonicalJsonException>()),
      );
      final depth16 = '${'[' * 16}1${']' * 16}';
      expect(CanonicalJson.parse(depth16), isA<List<Object?>>());
      final depth17 = '${'[' * 17}1${']' * 17}';
      expect(
        () => CanonicalJson.parse(depth17),
        throwsA(isA<CanonicalJsonException>()),
      );
    });
  });

  group('FileManagementService (§§4, 5, audit 02, audit 03)', () {
    late Directory tempRoot;
    late LocalSandboxFileGateway gateway;
    late FideluneDatabase db;
    late FileManagementService service;
    var nowMs = 1700000000000;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('fidelune_file_ops_');
      gateway = LocalSandboxFileGateway(sandboxRoot: tempRoot);
      await gateway.initializeSandboxLayout();
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      service = FileManagementService(
        db: db,
        fileGateway: gateway,
        nowMsProvider: () => nowMs,
      );
    });

    tearDown(() async {
      await db.close();
      await gateway.dispose();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('moveOrRenameFolder cascades BINARY-range across wildcard dirs & all tables', () async {
      const oldDir = '100%_Live!_Mix';
      const newDir = 'Archive/Renamed_Live';
      const rel = '$oldDir/01.wav';
      const siblingRel = '100%_Live!_Mix_Other/01.wav';

      final f1 = await writeMusicFile(
        gateway,
        rel,
        buildSyntheticPcmWav(frameCount: 4410, seed: 1),
      );
      final f2 = await writeMusicFile(
        gateway,
        siblingRel,
        buildSyntheticPcmWav(frameCount: 4410, seed: 2),
      );

      final origin1 = OriginKeyBuilder.nativeDir(oldDir, 'live album');
      final origin2 = OriginKeyBuilder.nativeDir('100%_Live!_Mix_Other', 'other');
      await seedAlbum(
        db,
        albumId: 'alb1',
        originKey: origin1,
        folderRelPath: oldDir,
        title: 'Live Album',
      );
      await seedAlbum(
        db,
        albumId: 'alb2',
        originKey: origin2,
        folderRelPath: '100%_Live!_Mix_Other',
        title: 'Other',
      );
      await seedPhysicalFile(
        db,
        fileId: 'f1',
        sourceUri: rel,
        fileSizeBytes: f1.size,
        mtimeNs: f1.mtimeNs,
        quickHash: f1.quickHash,
        fullHash: f1.fullHash,
        totalPcmFrames: 4410,
      );
      await seedPhysicalFile(
        db,
        fileId: 'f2',
        sourceUri: siblingRel,
        fileSizeBytes: f2.size,
        mtimeNs: f2.mtimeNs,
        quickHash: f2.quickHash,
        fullHash: f2.fullHash,
        totalPcmFrames: 4410,
      );
      await seedTrack(
        db,
        trackId: 't1',
        fileId: 'f1',
        nativeAlbumId: 'alb1',
        endFrame: 4410,
        title: 'Song One',
      );
      await seedTrack(
        db,
        trackId: 't2',
        fileId: 'f2',
        nativeAlbumId: 'alb2',
        endFrame: 4410,
        title: 'Song Two',
      );

      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          'INSERT INTO track_lyrics(track_id, auto_external_relpath, updated_at_ms) '
          'VALUES (?, ?, ?);',
          <Object?>['t1', '$oldDir/01.lrc', nowMs],
        );
        await tx.insert(
          'INSERT INTO album_aux_files(aux_id, album_id, aux_kind, relative_path, file_size_bytes, mtime_ns) '
          "VALUES ('aux1', 'alb1', 'rip_log', ?, 100, 10);",
          <Object?>['$oldDir/rip.log'],
        );
        await tx.insert(
          'INSERT INTO folder_category_suggestions(suggestion_id, folder_rel_path, dimension, suggested_name, suggested_norm, created_at_ms) '
          "VALUES ('sug1', ?, 'genre', 'Live', 'live', ?);",
          <Object?>[oldDir, nowMs],
        );
        await tx.insert(
          'INSERT INTO correction_rules(rule_id, rule_type, target_album_id, target_origin_key, is_active, created_at_ms) '
          "VALUES ('r1', 'remove_album', 'alb1', ?, 1, ?);",
          <Object?>[origin1, nowMs],
        );
        await tx.insert(
          'INSERT INTO recovery_records(record_id, record_type, rule_id, display_name, display_name_norm, reason_code, snapshot_json, status, deleted_at_ms) '
          "VALUES ('rec1', 'album', 'r1', 'Live Album', 'live album', 'remove_album', ?, 'recoverable', ?);",
          <Object?>[
            jsonEncode(<String, Object?>{
              'kind': 'native_album',
              'album_id': 'alb1',
              'origin_key': origin1,
              'folder_rel_path': oldDir,
              'file_anchors': <Object?>[
                <String, Object?>{'file_id': 'f1', 'source_uri': rel},
              ],
            }),
            nowMs,
          ],
        );
      });

      // Reject self-subtree move first.
      final bad = await service.moveOrRenameFolder(oldDir, '$oldDir/sub');
      expect(bad.success, isFalse);

      final res = await service.moveOrRenameFolder(oldDir, newDir);
      expect(res.success, isTrue, reason: res.detail);

      // Verify target cascaded and sibling with same prefix untouched!
      final pf1 = await db.selectSingleOrNullMap(
        "SELECT source_uri FROM physical_files WHERE file_id = 'f1';",
      );
      final pf2 = await db.selectSingleOrNullMap(
        "SELECT source_uri FROM physical_files WHERE file_id = 'f2';",
      );
      expect(pf1!['source_uri'], '$newDir/01.wav');
      expect(pf2!['source_uri'], siblingRel);

      final alb1 = await db.selectSingleOrNullMap(
        "SELECT folder_rel_path, origin_key FROM albums WHERE album_id = 'alb1';",
      );
      expect(alb1!['folder_rel_path'], newDir);
      expect(
        alb1['origin_key'],
        OriginKeyBuilder.nativeDir(newDir, 'live album'),
      );

      final lyr = await db.selectSingleOrNullMap(
        "SELECT auto_external_relpath FROM track_lyrics WHERE track_id = 't1';",
      );
      expect(lyr!['auto_external_relpath'], '$newDir/01.lrc');

      final aux = await db.selectSingleOrNullMap(
        "SELECT relative_path FROM album_aux_files WHERE aux_id = 'aux1';",
      );
      expect(aux!['relative_path'], '$newDir/rip.log');

      final sug = await db.selectSingleOrNullMap(
        "SELECT folder_rel_path FROM folder_category_suggestions WHERE suggestion_id = 'sug1';",
      );
      expect(sug!['folder_rel_path'], newDir);

      final rule = await db.selectSingleOrNullMap(
        "SELECT target_origin_key FROM correction_rules WHERE rule_id = 'r1';",
      );
      expect(
        rule!['target_origin_key'],
        OriginKeyBuilder.nativeDir(newDir, 'live album'),
      );

      final rec = await db.selectSingleOrNullMap(
        "SELECT snapshot_json FROM recovery_records WHERE record_id = 'rec1';",
      );
      final snap = jsonDecode(rec!['snapshot_json']! as String) as Map<String, dynamic>;
      expect(snap['folder_rel_path'], newDir);
      expect(
        (snap['file_anchors'] as List).first['source_uri'],
        '$newDir/01.wav',
      );

      // Journal cleaned up after commit.
      final journals = await db.selectMaps('SELECT * FROM fs_operation_journal;');
      expect(journals, isEmpty);
    });

    test('deletePhysicalFileExplicit runs 3-phase crash-safe purge with NO recovery record', () async {
      final f = await writeMusicFile(
        gateway,
        'Del/01.wav',
        buildSyntheticPcmWav(frameCount: 4410, seed: 3),
      );
      await seedAlbum(
        db,
        albumId: 'alb_del',
        originKey: OriginKeyBuilder.nativeDir('Del', 'del'),
        folderRelPath: 'Del',
        title: 'Del Album',
      );
      await seedPhysicalFile(
        db,
        fileId: 'f_del',
        sourceUri: 'Del/01.wav',
        fileSizeBytes: f.size,
        mtimeNs: f.mtimeNs,
        quickHash: f.quickHash,
        fullHash: f.fullHash,
        totalPcmFrames: 4410,
      );
      await seedTrack(
        db,
        trackId: 't_del',
        fileId: 'f_del',
        nativeAlbumId: 'alb_del',
        endFrame: 4410,
        title: 'Delete Me',
      );
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          "INSERT INTO album_favorites VALUES ('alb_del', 1000);",
        );
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('sys_favorites', 't_del', 1024, 1000);",
        );
        await tx.insert(
          "INSERT INTO playback_context_items VALUES (0, 't_del', 0);",
        );
        await tx.insert(
          'INSERT INTO playback_state(singleton_id, current_track_id, current_position, position_ms, updated_at_ms) '
          "VALUES (1, 't_del', 0, 500, 1000);",
        );
        await tx.insert(
          'INSERT INTO play_history(track_id, playback_token, played_at_ms, source_kind) '
          "VALUES ('t_del', 'tok1', 1000, 'album_full');",
        );
        await tx.insert(
          "INSERT INTO playback_receipts VALUES ('tok1', 't_del', 1, 'album_full', 1, 0, 0);",
        );
      });

      final res = await service.deletePhysicalFileExplicit('f_del');
      expect(res.success, isTrue, reason: res.detail);
      expect(await f.file.exists(), isFalse);

      final pf = await db.selectSingleOrNullMap(
        "SELECT status FROM physical_files WHERE file_id = 'f_del';",
      );
      expect(pf!['status'], 'deleted_physical');

      final tr = await db.selectSingleOrNullMap(
        "SELECT status FROM tracks WHERE track_id = 't_del';",
      );
      expect(tr!['status'], 'deleted_physical');

      final alb = await db.selectSingleOrNullMap(
        "SELECT status FROM albums WHERE album_id = 'alb_del';",
      );
      expect(alb!['status'], 'deleted_physical');

      expect(await db.selectMaps('SELECT * FROM album_favorites;'), isEmpty);
      expect(await db.selectMaps('SELECT * FROM playlist_items;'), isEmpty);
      expect(await db.selectMaps('SELECT * FROM play_history;'), isEmpty);
      expect(await db.selectMaps('SELECT * FROM playback_context_items;'), isEmpty);
      expect(await db.selectMaps('SELECT * FROM playback_receipts;'), isEmpty);
      expect(await db.selectMaps('SELECT * FROM recovery_records;'), isEmpty);
      expect(await db.selectMaps('SELECT * FROM fs_operation_journal;'), isEmpty);

      final pb = await db.selectSingleOrNullMap(
        'SELECT current_track_id, current_position, position_ms FROM playback_state WHERE singleton_id = 1;',
      );
      expect(pb!['current_track_id'], isNull);
      expect(pb['current_position'], isNull);
      expect(pb['position_ms'], 0);
    });

    test('reconcilePendingJournals rolls back uncommitted staged delete & isolates ambiguous state', () async {
      final f = await writeMusicFile(
        gateway,
        'Crash/01.wav',
        buildSyntheticPcmWav(frameCount: 4410, seed: 9),
      );
      // Simulate crash after stageDeleteToAppSupport (`fs_applied`), BEFORE DB commit.
      final stageRes = await gateway.stageDeleteToAppSupport(
        srcRelPath: 'Crash/01.wav',
        opId: 'op_crash_del',
        entryId: 'audio_0',
        expected: ExpectedFileVersion(
          fileSizeBytes: f.size,
          mtimeNs: f.mtimeNs,
          fullContentHash: f.fullHash,
        ),
      );
      expect(stageRes.success, isTrue);
      expect(await f.file.exists(), isFalse);

      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          '''
INSERT INTO fs_operation_journal(
  op_id, op_type, phase, work_dir_rel, payload_json, created_at_ms, updated_at_ms
) VALUES ('op_crash_del', 'delete_file', 'fs_applied', 'delete_staging/op_crash_del', ?, 1000, 1000);''',
          <Object?>[
            jsonEncode(<String, Object?>{
              'version': 1,
              'op_id': 'op_crash_del',
              'file_id': 'f_crash',
              'entries': <Object?>[
                <String, Object?>{
                  'entry_id': 'audio_0',
                  'src_rel_path': 'Crash/01.wav',
                  'file_size_bytes': f.size,
                  'full_content_hash': f.fullHash,
                  'quick_content_hash': f.quickHash,
                },
              ],
            }),
          ],
        );
      });

      final report = await service.reconcilePendingJournals();
      expect(report.rolledBackCount, 1);
      expect(await f.file.exists(), isTrue);
      expect(await db.selectMaps('SELECT * FROM fs_operation_journal;'), isEmpty);

      // Ambiguous move_file (both src and dst exist): must isolate without blind deletes!
      final dstF = await writeMusicFile(
        gateway,
        'Crash/02.wav',
        buildSyntheticPcmWav(frameCount: 4410, seed: 9),
      );
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          '''
INSERT INTO fs_operation_journal(
  op_id, op_type, phase, work_dir_rel, payload_json, created_at_ms, updated_at_ms
) VALUES ('op_ambig', 'move_file', 'prepared', NULL, ?, 1000, 1000);''',
          <Object?>[
            jsonEncode(<String, Object?>{
              'version': 1,
              'op_id': 'op_ambig',
              'file_id': 'f_crash',
              'expected_revision': 1,
              'entries': <Object?>[
                <String, Object?>{
                  'entry_id': 'audio_0',
                  'src_rel_path': 'Crash/01.wav',
                  'dst_rel_path': 'Crash/02.wav',
                  'file_size_bytes': f.size,
                  'full_content_hash': f.fullHash,
                },
              ],
            }),
          ],
        );
      });

      final report2 = await service.reconcilePendingJournals();
      expect(report2.isolatedCount, 1);
      expect(await f.file.exists(), isTrue);
      expect(await dstF.file.exists(), isTrue);
      final issues = await db.selectMaps(
        "SELECT * FROM scan_issues WHERE group_key = 'fs_op:op_ambig';",
      );
      expect(issues, isNotEmpty);
    });

    test('getWholeImageShareInfo & shareTrackFileVerified count ALL active tracks & verify version', () async {
      final f = await writeMusicFile(
        gateway,
        'CueImg/album.wav',
        buildSyntheticPcmWav(frameCount: 8820, seed: 5),
      );
      await seedAlbum(
        db,
        albumId: 'alb_cue',
        originKey: OriginKeyBuilder.nativeCue('CueImg/album.cue'),
        folderRelPath: 'CueImg',
        title: 'Cue Album',
      );
      await seedPhysicalFile(
        db,
        fileId: 'f_cue',
        sourceUri: 'CueImg/album.wav',
        fileSizeBytes: f.size,
        mtimeNs: f.mtimeNs,
        quickHash: f.quickHash,
        fullHash: f.fullHash,
        totalPcmFrames: 8820,
        isCueImage: true,
        cueRelativePath: 'CueImg/album.cue',
      );
      await seedTrack(
        db,
        trackId: 't_c1',
        fileId: 'f_cue',
        nativeAlbumId: 'alb_cue',
        isCueTrack: true,
        cueTrackNo: 1,
        startFrame: 0,
        endFrame: 4410,
        title: 'Part 1',
      );
      await seedTrack(
        db,
        trackId: 't_c2',
        fileId: 'f_cue',
        nativeAlbumId: 'alb_cue',
        isCueTrack: true,
        cueTrackNo: 2,
        startFrame: 4410,
        endFrame: 8820,
        title: 'Part 2',
      );

      final info = await service.getWholeImageShareInfo('t_c2');
      expect(info, isNotNull);
      expect(info!.activeTrackCount, 2);
      expect(info.fileName, 'album.wav');
      expect(info.menuLabel, '分享整轨原件（含 2 首）');

      final shareOk = await service.shareTrackFileVerified(
        't_c2',
        expectedInfo: info,
      );
      expect(shareOk.success, isTrue);
      expect(gateway.sharedRelativePaths, <String>['CueImg/album.wav']);

      // Drift revision -> must reject stale confirmation.
      await db.runWriteTransaction<void>((tx) async {
        await tx.update(
          "UPDATE physical_files SET revision = revision + 1 WHERE file_id = 'f_cue';",
        );
      });
      final shareStale = await service.shareTrackFileVerified(
        't_c2',
        expectedInfo: info,
      );
      expect(shareStale.success, isFalse);
      expect(shareStale.errorCode, PlatformErrorCode.versionMismatch);
    });

    test('previewMissingTrackCleanup & commitMissingTrackCleanup enforce full protection graph (audit 02)', () async {
      await seedAlbum(
        db,
        albumId: 'alb_miss',
        originKey: OriginKeyBuilder.nativeDir('Missing', 'miss'),
        folderRelPath: 'Missing',
        title: 'Missing Album',
      );
      await seedPhysicalFile(
        db,
        fileId: 'f_miss',
        sourceUri: 'Missing/01.wav',
        fileSizeBytes: 1234,
        mtimeNs: 100,
        quickHash: 'a' * 64,
        fullHash: 'b' * 64,
        status: 'missing_file',
      );
      await seedTrack(
        db,
        trackId: 't_m1',
        fileId: 'f_miss',
        nativeAlbumId: 'alb_miss',
        isCueTrack: true,
        cueTrackNo: 1,
        startFrame: 0,
        endFrame: 1000,
        title: 'Missing Track 1',
      );
      await seedTrack(
        db,
        trackId: 't_m2',
        fileId: 'f_miss',
        nativeAlbumId: 'alb_miss',
        isCueTrack: true,
        cueTrackNo: 2,
        startFrame: 1000,
        endFrame: 2000,
        title: 'Missing Track 2',
      );
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          "INSERT INTO playlists VALUES ('pl1', 'My Mix', 'my mix', 0, NULL, 1000, 1000);",
        );
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('sys_favorites', 't_m1', 1024, 1000);",
        );
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('pl1', 't_m1', 1024, 1000);",
        );
        await tx.insert(
          "INSERT INTO album_favorites VALUES ('alb_miss', 1000);",
        );
        await tx.insert(
          "INSERT INTO backup_restore_history VALUES ('rst1', 'bk1', '${'c' * 64}', 'favorites', 1000, '{}');",
        );
        await tx.insert(
          'INSERT INTO pending_album_favorites VALUES (?, ?, ?, ?);',
          <Object?>[
            'pend1',
            'rst1',
            jsonEncode(<String, Object?>{
              'title_raw': 'Pending Whole Album',
              'anchor_tracks': <Object?>[
                <String, Object?>{
                  'relative_path': 'Missing/01.wav',
                  'file_size_bytes': 1234,
                  'quick_content_hash': 'a' * 64,
                  'full_content_hash': 'b' * 64,
                  'is_cue_track': true,
                  'cue_track_no': 1,
                  'start_frame': 0,
                  'end_frame': 1000,
                  'pregap_start_frame': null,
                },
              ],
            }),
            1000,
          ],
        );
      });

      // Blocked by BOTH active whole-album favorite AND pending_album_favorites anchor!
      final blocked = await service.previewMissingTrackCleanup('t_m1');
      expect(blocked, isNotNull);
      expect(blocked!.canCommit, isFalse);
      expect(
        blocked.protectionReasons.map((r) => r.kind),
        containsAll(<MissingCleanupProtectionKind>[
          MissingCleanupProtectionKind.activeWholeAlbumFavorite,
          MissingCleanupProtectionKind.pendingAlbumFavoriteAnchor,
        ]),
      );

      final refused = await service.commitMissingTrackCleanup(blocked);
      expect(refused.status, MissingTrackCleanupStatus.blockedByProtection);

      // Remove protections -> now eligible & commits cleanly, touching ONLY t_m1!
      await db.runWriteTransaction<void>((tx) async {
        await tx.update("DELETE FROM album_favorites WHERE album_id = 'alb_miss';");
        await tx.update("DELETE FROM pending_album_favorites WHERE pending_id = 'pend1';");
      });

      final allowed = await service.previewMissingTrackCleanup('t_m1');
      expect(allowed!.canCommit, isTrue);
      expect(allowed.isSingleTrackFavorited, isTrue);
      expect(allowed.ordinaryPlaylists.length, 1);
      expect(allowed.siblingTrackCountOnFile, 1);

      final cleaned = await service.commitMissingTrackCleanup(allowed);
      expect(cleaned.status, MissingTrackCleanupStatus.cleaned);

      // t_m1 deleted, t_m2 sibling intact, file still missing_file (NEVER deleted_physical!),
      // backup_restore_history intact!
      expect(
        await db.selectSingleOrNullMap("SELECT * FROM tracks WHERE track_id = 't_m1';"),
        isNull,
      );
      expect(
        await db.selectSingleOrNullMap("SELECT * FROM tracks WHERE track_id = 't_m2';"),
        isNotNull,
      );
      final pfAfter = await db.selectSingleOrNullMap(
        "SELECT status FROM physical_files WHERE file_id = 'f_miss';",
      );
      expect(pfAfter!['status'], 'missing_file');
      expect(
        await db.selectMaps('SELECT * FROM backup_restore_history;'),
        hasLength(1),
      );
    });

    test('splitCueImageLossless & mergeAlbumToCueLossless preserve track_id & all user assets', () async {
      // 1. Seed a 2-track WAV CUE image and split it (1 -> 2), then merge back (2 -> 1)!
      final wavBytes = buildSyntheticPcmWav(frameCount: 8820, seed: 7);
      final f = await writeMusicFile(gateway, 'SplitTest/disc.wav', wavBytes);
      const cueText = 'TITLE "Test Disc"\r\n'
          'FILE "disc.wav" WAVE\r\n'
          '  TRACK 01 AUDIO\r\n'
          '    TITLE "Alpha"\r\n'
          '    INDEX 01 00:00:00\r\n'
          '  TRACK 02 AUDIO\r\n'
          '    TITLE "Beta"\r\n'
          '    INDEX 01 00:00:08\r\n';
      final cueInfo = await writeMusicFile(
        gateway,
        'SplitTest/disc.cue',
        Uint8List.fromList(utf8.encode(cueText)),
      );

      await seedAlbum(
        db,
        albumId: 'alb_split',
        originKey: OriginKeyBuilder.nativeCue('SplitTest/disc.cue'),
        folderRelPath: 'SplitTest',
        title: 'Test Disc',
      );
      await seedPhysicalFile(
        db,
        fileId: 'f_disc',
        sourceUri: 'SplitTest/disc.wav',
        fileSizeBytes: f.size,
        mtimeNs: f.mtimeNs,
        quickHash: f.quickHash,
        fullHash: f.fullHash,
        totalPcmFrames: 8820,
        isCueImage: true,
        cueRelativePath: 'SplitTest/disc.cue',
        cueSha256: cueInfo.fullHash,
        cueSizeBytes: cueInfo.size,
      );
      await seedTrack(
        db,
        trackId: 'tr_alpha',
        fileId: 'f_disc',
        nativeAlbumId: 'alb_split',
        isCueTrack: true,
        cueTrackNo: 1,
        startFrame: 0,
        endFrame: 4410,
        title: 'Alpha',
        playCount: 5,
      );
      await seedTrack(
        db,
        trackId: 'tr_beta',
        fileId: 'f_disc',
        nativeAlbumId: 'alb_split',
        isCueTrack: true,
        cueTrackNo: 2,
        startFrame: 4410,
        endFrame: 8820,
        title: 'Beta',
        playCount: 3,
      );
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('sys_favorites', 'tr_alpha', 1024, 5555);",
        );
      });

      final splitRes = await service.splitCueImageLossless(
        'f_disc',
        targetDirRel: 'SplitTest/Out',
      );
      expect(splitRes.success, isTrue, reason: splitRes.detail);
      expect(splitRes.newFileIds, hasLength(2));
      expect(splitRes.reboundTrackIds, <String>['tr_alpha', 'tr_beta']);
      expect(splitRes.isolated, isFalse);

      // Old CUE image retired as deleted_physical; track IDs & favorite preserved!
      final oldPf = await db.selectSingleOrNullMap(
        "SELECT status FROM physical_files WHERE file_id = 'f_disc';",
      );
      expect(oldPf!['status'], 'deleted_physical');

      final alpha = await db.selectSingleOrNullMap(
        "SELECT file_id, is_cue_track, play_count FROM tracks WHERE track_id = 'tr_alpha';",
      );
      expect(alpha!['file_id'], splitRes.newFileIds.first);
      expect(alpha['is_cue_track'], 0);
      expect(alpha['play_count'], 5);

      final favAfterSplit = await db.selectSingleOrNullMap(
        "SELECT added_at_ms FROM playlist_items WHERE playlist_id = 'sys_favorites' AND track_id = 'tr_alpha';",
      );
      expect(favAfterSplit!['added_at_ms'], 5555);
      expect(await db.selectMaps('SELECT * FROM fs_operation_journal;'), isEmpty);

      // 2. Now merge the 2 standalone tracks back into a CUE image (2 -> 1)!
      final mergeRes = await service.mergeAlbumToCueLossless(
        'alb_split',
        targetBaseName: 'MergedDisc',
        targetDirRel: 'SplitTest/Merged',
      );
      expect(mergeRes.success, isTrue, reason: mergeRes.detail);
      expect(mergeRes.newFileIds, hasLength(1));
      expect(mergeRes.outputCueRelPath, 'SplitTest/Merged/MergedDisc.cue');
      expect(mergeRes.isolated, isFalse);

      final alphaMerged = await db.selectSingleOrNullMap(
        "SELECT file_id, is_cue_track, cue_track_no, start_frame, end_frame, play_count FROM tracks WHERE track_id = 'tr_alpha';",
      );
      expect(alphaMerged!['file_id'], mergeRes.newFileIds.single);
      expect(alphaMerged['is_cue_track'], 1);
      expect(alphaMerged['cue_track_no'], 1);
      expect(alphaMerged['start_frame'], 0);
      expect(alphaMerged['end_frame'], 4410);
      expect(alphaMerged['play_count'], 5);
      expect(await db.selectMaps('SELECT * FROM fs_operation_journal;'), isEmpty);
    });
  });

  group('PortableBackupService (§8, audit 07)', () {
    late Directory tempRoot;
    late Directory exportDir;
    late LocalSandboxFileGateway gateway;
    late FideluneDatabase db;
    late PortableBackupService backupService;
    var nowMs = 1700000000000;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('fidelune_backup_');
      exportDir = Directory(p.join(tempRoot.path, 'exports'));
      gateway = LocalSandboxFileGateway(
        sandboxRoot: tempRoot,
        exportOutputDir: exportDir,
      );
      await gateway.initializeSandboxLayout();
      db = FideluneDatabase.inMemory();
      await db.ensureInitialized();
      backupService = PortableBackupService(
        db: db,
        fileGateway: gateway,
        nowMsProvider: () => nowMs,
      );
    });

    tearDown(() async {
      await db.close();
      await gateway.dispose();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('exportBackup blocks on pending_album_favorites, backfills hashes, and round-trips into clean DB with placeholders + atomic promotion', () async {
      // Source library: 1 native album with 2 tracks (1 favorited + whole album favorited),
      // 1 custom playlist containing both tracks.
      final f1 = await writeMusicFile(
        gateway,
        'AlbumA/01.wav',
        buildSyntheticPcmWav(frameCount: 4410, seed: 11),
      );
      final f2 = await writeMusicFile(
        gateway,
        'AlbumA/02.wav',
        buildSyntheticPcmWav(frameCount: 4410, seed: 22),
      );

      await seedAlbum(
        db,
        albumId: 'alb_a',
        originKey: OriginKeyBuilder.nativeDir('AlbumA', 'album a'),
        folderRelPath: 'AlbumA',
        title: 'Album A',
      );
      // Intentionally omit full_content_hash on f1 to test automatic backfill!
      await seedPhysicalFile(
        db,
        fileId: 'fa1',
        sourceUri: 'AlbumA/01.wav',
        fileSizeBytes: f1.size,
        mtimeNs: f1.mtimeNs,
        quickHash: f1.quickHash,
        fullHash: null,
        totalPcmFrames: 4410,
      );
      await seedPhysicalFile(
        db,
        fileId: 'fa2',
        sourceUri: 'AlbumA/02.wav',
        fileSizeBytes: f2.size,
        mtimeNs: f2.mtimeNs,
        quickHash: f2.quickHash,
        fullHash: f2.fullHash,
        totalPcmFrames: 4410,
      );
      await seedTrack(
        db,
        trackId: 'ta1',
        fileId: 'fa1',
        nativeAlbumId: 'alb_a',
        endFrame: 4410,
        title: 'Track 1',
      );
      await seedTrack(
        db,
        trackId: 'ta2',
        fileId: 'fa2',
        nativeAlbumId: 'alb_a',
        endFrame: 4410,
        title: 'Track 2',
      );
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert("INSERT INTO album_favorites VALUES ('alb_a', 2000);");
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('sys_favorites', 'ta1', 1024, 3000);",
        );
        await tx.insert(
          "INSERT INTO playlists VALUES ('pl_a', 'Roadtrip', 'roadtrip', 0, NULL, 4000, 4000);",
        );
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('pl_a', 'ta1', 1024, 4001);",
        );
        await tx.insert(
          'INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms) '
          "VALUES ('pl_a', 'ta2', 2048, 4002);",
        );
      });

      // Verify export blocks when pending_album_favorites exists.
      await db.runWriteTransaction<void>((tx) async {
        await tx.insert(
          "INSERT INTO backup_restore_history VALUES ('r_blk', 'b_blk', '${'1' * 64}', 'favorites', 1000, '{}');",
        );
        await tx.insert(
          "INSERT INTO pending_album_favorites VALUES ('p_blk', 'r_blk', '{}', 1000);",
        );
      });
      final blockedExport = await backupService.exportBackup(
        scope: BackupExportScope.allPortable,
      );
      expect(blockedExport.success, isFalse);
      expect(
        blockedExport.blockReason,
        BackupExportBlockReason.unpromotedPendingAlbumFavorites,
      );

      // Clear pending blocker -> export succeeds & backfills fa1 full hash!
      await db.runWriteTransaction<void>((tx) async {
        await tx.update('DELETE FROM pending_album_favorites;');
      });
      final exported = await backupService.exportBackup(
        scope: BackupExportScope.allPortable,
      );
      expect(exported.success, isTrue, reason: exported.detail);
      expect(exported.canonicalJson, isNotNull);
      expect(gateway.exportedFilePaths, hasLength(1));

      // Now restore into a SECOND clean database that has ONLY track 1 (moved to
      // a DIFFERENT path) and an existing conflicting playlist named 'Roadtrip'!
      final db2 = FideluneDatabase.inMemory();
      await db2.ensureInitialized();
      addTearDown(db2.close);

      final backupService2 = PortableBackupService(
        db: db2,
        fileGateway: gateway,
        nowMsProvider: () => nowMs + 5000,
      );

      await seedAlbum(
        db2,
        albumId: 'local_alb_partial',
        originKey: OriginKeyBuilder.nativeDir('Moved', 'album a'),
        folderRelPath: 'Moved',
        title: 'Album A',
      );
      // Track 1 exists at Moved/01.wav (cross-path match!). Track 2 is MISSING!
      final f1Moved = await writeMusicFile(
        gateway,
        'Moved/01.wav',
        buildSyntheticPcmWav(frameCount: 4410, seed: 11),
      );
      await seedPhysicalFile(
        db2,
        fileId: 'local_f1',
        sourceUri: 'Moved/01.wav',
        fileSizeBytes: f1Moved.size,
        mtimeNs: f1Moved.mtimeNs,
        quickHash: f1Moved.quickHash,
        fullHash: f1Moved.fullHash,
        totalPcmFrames: 4410,
      );
      await seedTrack(
        db2,
        trackId: 'local_t1',
        fileId: 'local_f1',
        nativeAlbumId: 'local_alb_partial',
        endFrame: 4410,
        title: 'Track 1',
      );
      await db2.runWriteTransaction<void>((tx) async {
        await tx.insert(
          "INSERT INTO playlists VALUES ('local_pl', 'Roadtrip', 'roadtrip', 0, NULL, 1000, 1000);",
        );
      });

      // Preflight: ZERO DB writes, detects moved match, missing track 2,
      // incomplete whole-album anchor, and local playlist conflict!
      final plan = await backupService2.preflightBackup(exported.canonicalJson!);
      expect(plan.isValid, isTrue, reason: plan.rejectReason);
      expect(plan.playlistConflicts, hasLength(1));
      expect(
        plan.playlistConflicts.single.kind,
        PlaylistConflictKind.localNameCollision,
      );
      expect(plan.incompleteAlbumAnchors, hasLength(1));
      expect(plan.missingTrackRefs, hasLength(1));

      // Commit without resolving playlist conflict -> rejected!
      final failCommit = await backupService2.commitRestore(
        plan,
        const BackupUserResolutions(),
      );
      expect(failCommit.status, BackupRestoreStatus.rejectedUnresolvedConflicts);

      // Commit with user rename -> succeeds atomically!
      final okCommit = await backupService2.commitRestore(
        plan,
        const BackupUserResolutions(
          backupPlaylistRenames: <String, String>{'pl_a': 'Roadtrip (Imported)'},
        ),
      );
      expect(okCommit.isSuccess, isTrue, reason: okCommit.detail);
      expect(okCommit.albumsFavorited, 0); // NEVER stars partial album!
      expect(okCommit.pendingAlbumsCreated, 1);
      expect(okCommit.tracksFavoritedAdded, 1);
      expect(okCommit.playlistsCreated, 1);
      expect(okCommit.placeholdersCreated, 1);

      // Re-importing same backup is rejected by backup_restore_history!
      final dupPlan = await backupService2.preflightBackup(exported.canonicalJson!);
      expect(dupPlan.isValid, isFalse);
      expect(dupPlan.rejectCode, BackupPreflightRejectCode.duplicateBackup);

      // Now Track 2 arrives in local_alb_partial! Call tryPromotePlaceholdersForFile!
      final f2Arrived = await writeMusicFile(
        gateway,
        'Moved/02.wav',
        buildSyntheticPcmWav(frameCount: 4410, seed: 22),
      );
      await seedPhysicalFile(
        db2,
        fileId: 'local_f2',
        sourceUri: 'Moved/02.wav',
        fileSizeBytes: f2Arrived.size,
        mtimeNs: f2Arrived.mtimeNs,
        quickHash: f2Arrived.quickHash,
        fullHash: f2Arrived.fullHash,
        totalPcmFrames: 4410,
      );
      await seedTrack(
        db2,
        trackId: 'local_t2',
        fileId: 'local_f2',
        nativeAlbumId: 'local_alb_partial',
        endFrame: 4410,
        title: 'Track 2',
      );

      final promo = await backupService2.promotePlaceholdersForFile('local_f2');
      expect(promo.promotedFileCount, 1);
      expect(promo.promotedTrackCount, 1);
      expect(promo.promotedPendingAlbumCount, 1);

      // Verify placeholder shell & pending_album_favorites cleaned, real album starred,
      // and imported playlist now points directly to local_t1 + local_t2!
      expect(
        await db2.selectMaps("SELECT * FROM albums WHERE status = 'restore_anchor';"),
        isEmpty,
      );
      expect(
        await db2.selectMaps('SELECT * FROM pending_album_favorites;'),
        isEmpty,
      );
      final albumFav = await db2.selectSingleOrNullMap(
        "SELECT favorited_at_ms FROM album_favorites WHERE album_id = 'local_alb_partial';",
      );
      expect(albumFav!['favorited_at_ms'], 2000);

      final importedItems = await db2.selectMaps(
        '''
SELECT pi.track_id, pi.added_at_ms
FROM playlist_items pi
JOIN playlists p ON p.playlist_id = pi.playlist_id
WHERE p.name = 'Roadtrip (Imported)'
ORDER BY pi.sort_order ASC;''',
      );
      expect(
        importedItems.map((r) => r['track_id']).toList(),
        <String>['local_t1', 'local_t2'],
      );
      expect(
        importedItems.map((r) => r['added_at_ms']).toList(),
        <int>[4001, 4002],
      );
    });
  });
}

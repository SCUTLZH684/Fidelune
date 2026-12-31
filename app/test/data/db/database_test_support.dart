import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:flutter_test/flutter_test.dart';

/// 用正式入口在临时目录打开真实文件库，并触发首次打开（迁移）。
Future<FideluneDatabase> openFixtureDatabase(
  Directory root, {
  String relativePath = 'private/library.sqlite',
}) async {
  final dbFile = File('${root.path}/$relativePath');
  await dbFile.parent.create(recursive: true);
  final tempDir = Directory('${root.path}/sqlite-tmp')
    ..createSync(recursive: true);
  final db = FideluneDatabase.open(
    databasePath: dbFile.path,
    tempDirectory: tempDir.path,
  );
  await db.customSelect('SELECT 1').get();
  return db;
}

Future<void> insertPhysicalFile(
  FideluneDatabase db,
  String fileId, {
  String uri = 'a.flac',
  String status = 'active',
  int size = 1,
}) => db.customStatement(
  'INSERT INTO physical_files '
  '(file_id, source_uri, file_size_bytes, mtime_ns, codec, status, created_at_ms, updated_at_ms) '
  'VALUES (?, ?, ?, 1, ?, ?, 1, 1)',
  [fileId, uri, size, 'flac', status],
);

Future<void> insertAlbum(
  FideluneDatabase db,
  String albumId, {
  String kind = 'native',
  String originKey = 'origin',
  String status = 'active',
}) => db.customStatement(
  'INSERT INTO albums '
  '(album_id, album_kind, origin_key, folder_rel_path, title_raw, title_display, status, added_at_ms, updated_at_ms) '
  "VALUES (?, ?, ?, 'Music', 't', 't', ?, 1, 1)",
  [albumId, kind, originKey, status],
);

Future<void> insertTrack(
  FideluneDatabase db,
  String trackId, {
  String fileId = 'f1',
  String albumId = 'al1',
  int discNumber = 1,
  int trackNumber = 1,
  int addedAtMs = 1,
}) => db.customStatement(
  'INSERT INTO tracks '
  '(track_id, file_id, native_album_id, disc_number, track_number, title_raw, added_at_ms, updated_at_ms) '
  'VALUES (?, ?, ?, ?, ?, ?, ?, 1)',
  [trackId, fileId, albumId, discNumber, trackNumber, 't', addedAtMs],
);

/// 执行预期失败的 SQL，返回错误文本以便核对 SQLite 的约束/触发器类型。
Future<String> databaseError(Future<void> Function() action) async {
  try {
    await action();
  } catch (error) {
    return error.toString();
  }
  fail('预期数据库拒绝该操作，但执行成功');
}

Future<int> scalarInt(
  FideluneDatabase db,
  String sql, [
  List<Object> args = const [],
]) async {
  final rows = await db
      .customSelect(sql, variables: [for (final a in args) Variable<Object>(a)])
      .get();
  return rows.single.data.values.first! as int;
}

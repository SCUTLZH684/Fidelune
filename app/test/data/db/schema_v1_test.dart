import 'dart:convert';
import 'dart:io';

import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/data/db/schema_v1.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'database_test_support.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fidelune-d03-schema-');
  });

  tearDown(() async {
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  test('schemaV1Ddl 与冻结架构文档 §7 Schema v1 逐字一致', () {
    final doc = File(
      '../docs/architecture/DATA_AND_MODULE_DESIGN.md',
    ).readAsStringSync();
    final match = RegExp(
      r'### Schema v1.*?```sql\r?\n(.*?)\r?\n```',
      dotAll: true,
    ).firstMatch(doc);
    expect(match, isNotNull);
    expect(
      schemaV1Ddl.trim(),
      match!.group(1)!.replaceAll('\r\n', '\n').trim(),
    );
    expect(schemaVersionV1, 1);
  });

  test('初建库的对象、视图、索引、触发器与独立参照和快照一致', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    Future<List<Map<String, Object?>>> schemaOf(FideluneDatabase db) async {
      final rows = await db
          .customSelect(
            'SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name',
          )
          .get();
      return [
        for (final row in rows)
          {
            'type': row.data['type'],
            'name': row.data['name'],
            'tbl_name': row.data['tbl_name'],
            'sql': row.data['sql'],
          },
      ];
    }

    final live = await schemaOf(db);

    // 独立参照：不经 Drift，直接用打包的 sqlite3 执行冻结 DDL。
    final reference = sqlite.sqlite3.openInMemory();
    reference.execute('PRAGMA foreign_keys = ON');
    reference.execute(schemaV1Ddl);
    reference.userVersion = 1;
    final referenceRows = [
      for (final row in reference.select(
        'SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name',
      ))
        {
          'type': row['type'],
          'name': row['name'],
          'tbl_name': row['tbl_name'],
          'sql': row['sql'],
        },
    ];
    reference.close();
    expect(live, referenceRows);

    final snapshot =
        jsonDecode(
              File('test/data/db/schema_v1_snapshot.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    final nonShadow = [
      for (final row in live)
        if (!(row['name']! as String).startsWith('search_docs_fts_')) row,
    ];
    expect(nonShadow, snapshot['objects']);
    expect([
      for (final row in live)
        if ((row['name']! as String).startsWith('search_docs_fts_'))
          row['name'],
    ], snapshot['fts_shadow_tables']);
    expect(
      await scalarInt(db, 'PRAGMA user_version'),
      snapshot['user_version'],
    );
    expect(
      (await db.customSelect('PRAGMA integrity_check').get())
          .single
          .data
          .values
          .single,
      'ok',
    );
    expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('系统收藏内置项受唯一约束与触发器保护', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    expect(
      await databaseError(
        () => db.customStatement(
          "DELETE FROM playlists WHERE playlist_id = 'sys_favorites'",
        ),
      ),
      contains('protected playlist'),
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "UPDATE playlists SET name = '改名' WHERE playlist_id = 'sys_favorites'",
        ),
      ),
      contains('protected playlist'),
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "UPDATE playlists SET name_norm = '改名' WHERE playlist_id = 'sys_favorites'",
        ),
      ),
      contains('protected playlist'),
    );
    // 非保护列（时间戳）允许更新。
    await db.customStatement(
      "UPDATE playlists SET updated_at_ms = 5 WHERE playlist_id = 'sys_favorites'",
    );

    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
          "VALUES ('p1', '收藏', '收藏', 0, NULL, 1, 1)",
        ),
      ),
      contains('CHECK constraint failed'),
      reason: '系统保留名 收藏 不得作为普通歌单名',
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
          "VALUES ('p1', '播放历史', '播放历史', 0, NULL, 1, 1)",
        ),
      ),
      contains('CHECK constraint failed'),
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
          "VALUES ('p1', '收藏', '收藏', 1, 'favorites', 1, 1)",
        ),
      ),
      contains('CHECK constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
      "VALUES ('p1', '歌单1', '歌单1', 0, NULL, 1, 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
          "VALUES ('p2', '歌单1', '歌单1', 0, NULL, 1, 1)",
        ),
      ),
      contains('UNIQUE constraint failed: playlists.name_norm'),
    );
  });

  test('CHECK 约束拒绝各表非法取值', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    await insertPhysicalFile(db, 'f1');
    await insertAlbum(db, 'al1');
    await insertTrack(db, 't1');
    await db.customStatement(
      "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
      "VALUES ('p1', '歌单1', '歌单1', 0, NULL, 1, 1)",
    );
    await db.customStatement(
      "INSERT INTO categories (category_id, dimension, name_display, name_norm, source, status, created_at_ms, updated_at_ms) "
      "VALUES ('c1', 'person_group', '贝多芬', '贝多芬', 'auto_tag', 'active', 1, 1)",
    );

    Future<void> rejected(
      String sql,
      String needle, [
      List<Object> args = const [],
    ]) async {
      expect(
        await databaseError(() => db.customStatement(sql, args)),
        contains(needle),
        reason: sql,
      );
    }

    const physicalFile =
        'INSERT INTO physical_files (file_id, source_type, source_uri, file_size_bytes, mtime_ns, codec, ';
    await rejected(
      "${physicalFile}is_lossless, is_dsd, status, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'cloud', 'b.flac', 1, 1, 'flac', 0, 0, 'active', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${physicalFile}created_at_ms, updated_at_ms) VALUES ('bad', 'local', 'b.flac', -1, 1, 'flac', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO physical_files (file_id, source_uri, file_size_bytes, mtime_ns, codec, is_lossless, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'b.flac', 1, 1, 'flac', 2, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO physical_files (file_id, source_uri, file_size_bytes, mtime_ns, codec, is_dsd, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'b.flac', 1, 1, 'flac', 2, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO physical_files (file_id, source_uri, file_size_bytes, mtime_ns, codec, status, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'b.flac', 1, 1, 'flac', 'gone', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO physical_files (file_id, source_uri, file_size_bytes, mtime_ns, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'b.flac', 1, 1, 1, 1)",
      'NOT NULL constraint failed: physical_files.codec',
    );

    const album =
        'INSERT INTO albums (album_id, album_kind, origin_key, folder_rel_path, title_raw, title_display, status, added_at_ms, updated_at_ms) ';
    await rejected(
      "${album}VALUES ('bad', 'bad', 'o', 'Music', 't', 't', 'active', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${album}VALUES ('bad', 'custom_folder', 'o', 'Music', 't', 't', 'restore_anchor', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${album}VALUES ('bad', 'native', 'o', 'Music', 't', 't', 'cancelled_custom', 1, 1)",
      'CHECK constraint failed',
    );

    const track =
        'INSERT INTO tracks (track_id, file_id, native_album_id, title_raw, ';
    await rejected(
      "${track}is_cue_track, added_at_ms, updated_at_ms) VALUES ('bad', 'f1', 'al1', 't', 2, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${track}start_frame, added_at_ms, updated_at_ms) VALUES ('bad', 'f1', 'al1', 't', -1, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${track}start_frame, end_frame, added_at_ms, updated_at_ms) VALUES ('bad', 'f1', 'al1', 't', 5, 5, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${track}audio_badge, added_at_ms, updated_at_ms) VALUES ('bad', 'f1', 'al1', 't', 'lossy', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${track}has_ever_played, added_at_ms, updated_at_ms) VALUES ('bad', 'f1', 'al1', 't', 2, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${track}has_completed_80pct, added_at_ms, updated_at_ms) VALUES ('bad', 'f1', 'al1', 't', 2, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${track}status, added_at_ms, updated_at_ms) VALUES ('bad', 'f1', 'al1', 't', 'gone', 1, 1)",
      'CHECK constraint failed',
    );

    await rejected(
      "INSERT INTO categories (category_id, dimension, name_display, name_norm, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'mood', 'x', 'x', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO categories (category_id, dimension, name_display, name_norm, source, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'genre', 'x', 'x', 'bad', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO categories (category_id, dimension, name_display, name_norm, status, created_at_ms, updated_at_ms) "
          "VALUES ('bad', 'genre', 'x', 'x', 'gone', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO track_categories (track_id, category_id, source, is_excluded, updated_at_ms) "
          "VALUES ('t1', 'c1', 'auto_tag', 2, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO track_categories (track_id, category_id, source, updated_at_ms) VALUES ('t1', 'c1', 'bad', 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO folder_category_suggestions (suggestion_id, folder_rel_path, dimension, suggested_name, suggested_norm, status, created_at_ms) "
          "VALUES ('s1', 'Music', 'genre', 'x', 'x', 'bad', 1)",
      'CHECK constraint failed',
    );

    const rule =
        'INSERT INTO correction_rules (rule_id, rule_type, target_album_id, target_category_id, target_dimension, target_name_norm, is_active, created_at_ms) ';
    await rejected(
      "${rule}VALUES ('rbad', 'bad', 'al1', NULL, NULL, NULL, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${rule}VALUES ('rbad', 'remove_category', NULL, 'c1', NULL, '贝多芬', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "${rule}VALUES ('rbad', 'remove_album', 'al1', 'c1', NULL, NULL, 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO recovery_records (record_id, record_type, rule_id, display_name, display_name_norm, reason_code, snapshot_json, deleted_at_ms) "
          "VALUES ('recbad', 'bad', 'r1', 'x', 'x', 'user', '{}', 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO recovery_records (record_id, record_type, rule_id, display_name, display_name_norm, reason_code, snapshot_json, status, deleted_at_ms) "
          "VALUES ('recbad', 'album', 'missing-rule', 'x', 'x', 'user', '{}', 'bad', 1)",
      'CHECK constraint failed',
    );

    await rejected(
      "INSERT INTO album_aux_files (aux_id, album_id, aux_kind, relative_path, file_size_bytes, mtime_ns) "
          "VALUES ('auxbad', 'al1', 'bad', 'x.jpg', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO playback_state (singleton_id, play_mode, updated_at_ms) VALUES (2, 'sequential', 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO playback_state (singleton_id, play_mode, updated_at_ms) VALUES (1, 'bad', 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO playback_state (singleton_id, current_track_id, current_position, updated_at_ms) VALUES (1, 't1', NULL, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO playback_receipts (token, track_id, load_seq, source_kind, rendered) VALUES ('bad', 't1', 1, 'x', 2)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO search_docs_meta (entity_type, entity_id, title_norm) VALUES ('bad', 'x', 'x')",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO recent_searches (scope_bucket, query_norm, query_raw, searched_at_ms) VALUES ('bad', 'q', 'q', 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO fs_operation_journal (op_id, op_type, phase, payload_json, created_at_ms, updated_at_ms) "
          "VALUES ('op', 'bad', 'prepared', '{}', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO fs_operation_journal (op_id, op_type, phase, payload_json, created_at_ms, updated_at_ms) "
          "VALUES ('op', 'move_file', 'bad', '{}', 1, 1)",
      'CHECK constraint failed',
    );
    await rejected(
      "INSERT INTO cache_entries (cache_key, bucket, rel_path, size_bytes, last_accessed_at_ms) "
          "VALUES ('k', 'bad', 'p', 1, 1)",
      'CHECK constraint failed',
    );
  });

  test('唯一约束、部分唯一索引与外键约束按冻结规则生效', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    await insertPhysicalFile(db, 'f1', uri: 'a.flac');
    await insertAlbum(db, 'al1', originKey: 'origin-a');
    await insertTrack(db, 't1');
    await insertTrack(db, 't2', trackNumber: 2);
    await db.customStatement(
      "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
      "VALUES ('p1', '歌单1', '歌单1', 0, NULL, 1, 1)",
    );
    await db.customStatement(
      "INSERT INTO categories (category_id, dimension, name_display, name_norm, status, created_at_ms, updated_at_ms) "
      "VALUES ('c1', 'person_group', '贝多芬', '贝多芬', 'active', 1, 1)",
    );

    // physical_files 活跃路径唯一（active 与 corrupt_unreadable 共占），非活跃状态可复用同路径。
    expect(
      await databaseError(() => insertPhysicalFile(db, 'f2', uri: 'a.flac')),
      contains('UNIQUE constraint failed'),
    );
    await insertPhysicalFile(db, 'f3', uri: 'a.flac', status: 'missing_file');
    await insertPhysicalFile(
      db,
      'f4',
      uri: 'a.flac',
      status: 'deleted_physical',
    );
    expect(
      await databaseError(
        () => insertPhysicalFile(
          db,
          'f5',
          uri: 'a.flac',
          status: 'corrupt_unreadable',
        ),
      ),
      contains('UNIQUE constraint failed'),
    );

    // albums 活跃 origin_key 唯一，非 active 可复用。
    expect(
      await databaseError(() => insertAlbum(db, 'al2', originKey: 'origin-a')),
      contains('UNIQUE constraint failed'),
    );
    await insertAlbum(
      db,
      'al2',
      originKey: 'origin-a',
      status: 'removed_from_library',
    );
    await insertAlbum(
      db,
      'al3',
      originKey: 'origin-a',
      status: 'suppressed_duplicate',
    );

    // categories 活跃 (dimension, name_norm) 唯一，suppressed 不占索引。
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO categories (category_id, dimension, name_display, name_norm, status, created_at_ms, updated_at_ms) "
          "VALUES ('c2', 'person_group', '贝多芬', '贝多芬', 'active', 1, 1)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO categories (category_id, dimension, name_display, name_norm, status, created_at_ms, updated_at_ms) "
      "VALUES ('c2', 'person_group', '贝多芬', '贝多芬', 'suppressed', 1, 1)",
    );

    // playlist_items：同歌单同曲唯一，sort_order 不设硬唯一（批量调序可临时碰撞）。
    await db.customStatement(
      "INSERT INTO playlist_items (playlist_id, track_id, sort_order, added_at_ms) VALUES ('p1', 't1', 1024, 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO playlist_items (playlist_id, track_id, sort_order, added_at_ms) VALUES ('p1', 't1', 2048, 1)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO playlist_items (playlist_id, track_id, sort_order, added_at_ms) VALUES ('p1', 't2', 1024, 1)",
    );

    // track_categories 主键去重。
    await db.customStatement(
      "INSERT INTO track_categories (track_id, category_id, updated_at_ms) VALUES ('t1', 'c1', 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO track_categories (track_id, category_id, updated_at_ms) VALUES ('t1', 'c1', 2)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );

    // correction_rules 同一目标仅一条活跃规则。
    await db.customStatement(
      "INSERT INTO correction_rules (rule_id, rule_type, target_album_id, is_active, created_at_ms) "
      "VALUES ('r1', 'remove_album', 'al1', 1, 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO correction_rules (rule_id, rule_type, target_album_id, is_active, created_at_ms) "
          "VALUES ('r2', 'remove_album', 'al1', 1, 1)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO correction_rules (rule_id, rule_type, target_album_id, is_active, created_at_ms) "
      "VALUES ('r3', 'remove_album', 'al1', 0, 1)",
    );
    await db.customStatement(
      "INSERT INTO correction_rules (rule_id, rule_type, target_category_id, target_dimension, target_name_norm, is_active, created_at_ms) "
      "VALUES ('rc1', 'remove_category', 'c1', 'person_group', '贝多芬', 1, 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO correction_rules (rule_id, rule_type, target_category_id, target_dimension, target_name_norm, is_active, created_at_ms) "
          "VALUES ('rc2', 'remove_category', 'c1', 'person_group', '贝多芬', 1, 1)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );

    // 恢复记录、历史令牌、备份防重、设置与搜索元数据的唯一性。
    await db.customStatement(
      "INSERT INTO recovery_records (record_id, record_type, rule_id, display_name, display_name_norm, reason_code, snapshot_json, deleted_at_ms) "
      "VALUES ('rec1', 'album', 'r1', 'x', 'x', 'user', '{}', 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO recovery_records (record_id, record_type, rule_id, display_name, display_name_norm, reason_code, snapshot_json, deleted_at_ms) "
          "VALUES ('rec2', 'album', 'r1', 'x', 'x', 'user', '{}', 1)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO recovery_records (record_id, record_type, rule_id, display_name, display_name_norm, reason_code, snapshot_json, deleted_at_ms) "
          "VALUES ('rec3', 'album', 'missing-rule', 'x', 'x', 'user', '{}', 1)",
        ),
      ),
      contains('FOREIGN KEY constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO play_history (track_id, playback_token, played_at_ms) VALUES ('t1', 'tok1', 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO play_history (track_id, playback_token, played_at_ms) VALUES ('t2', 'tok1', 2)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO backup_restore_history (restore_id, backup_id, content_sha256, export_scope, restored_at_ms, summary_json) "
      "VALUES ('r1', 'b1', 'h1', 'favorites', 1, '{}')",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO backup_restore_history (restore_id, backup_id, content_sha256, export_scope, restored_at_ms, summary_json) "
          "VALUES ('r2', 'b1', 'h2', 'favorites', 1, '{}')",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO backup_restore_history (restore_id, backup_id, content_sha256, export_scope, restored_at_ms, summary_json) "
          "VALUES ('r3', 'b3', 'h1', 'favorites', 1, '{}')",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('k', '1', 1)",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('k', '2', 1)",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );
    await db.customStatement(
      "INSERT INTO search_docs_meta (entity_type, entity_id, title_norm) VALUES ('album', 'al1', 'x')",
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO search_docs_meta (entity_type, entity_id, title_norm) VALUES ('album', 'al1', 'y')",
        ),
      ),
      contains('UNIQUE constraint failed'),
    );

    // 外键缺失即拒绝。
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO tracks (track_id, file_id, native_album_id, title_raw, added_at_ms, updated_at_ms) "
          "VALUES ('bad', 'missing-file', 'al1', 't', 1, 1)",
        ),
      ),
      contains('FOREIGN KEY constraint failed'),
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO tracks (track_id, file_id, native_album_id, title_raw, added_at_ms, updated_at_ms) "
          "VALUES ('bad', 'f1', 'missing-album', 't', 1, 1)",
        ),
      ),
      contains('FOREIGN KEY constraint failed'),
    );
    expect(
      await databaseError(
        () => db.customStatement(
          "INSERT INTO playlist_items (playlist_id, track_id, sort_order, added_at_ms) "
          "VALUES ('missing-playlist', 't1', 1, 1)",
        ),
      ),
      contains('FOREIGN KEY constraint failed'),
    );
  });

  test('外键动作：RESTRICT、级联、SET NULL 与延迟外键', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    await insertPhysicalFile(db, 'f1');
    await insertAlbum(db, 'al1');
    await insertTrack(db, 't1');
    await insertTrack(db, 't2', trackNumber: 2);
    await db.customStatement(
      "INSERT INTO playlists (playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms) "
      "VALUES ('p1', '歌单1', '歌单1', 0, NULL, 1, 1)",
    );
    await db.customStatement(
      "INSERT INTO categories (category_id, dimension, name_display, name_norm, created_at_ms, updated_at_ms) "
      "VALUES ('c1', 'person_group', '贝多芬', '贝多芬', 1, 1)",
    );
    await insertAlbum(
      db,
      'cal1',
      kind: 'custom_folder',
      originKey: 'folder:Music/cal1',
    );
    await db.customStatement(
      "INSERT INTO playlist_items (playlist_id, track_id, sort_order, added_at_ms) VALUES ('p1', 't1', 1024, 1)",
    );
    await db.customStatement(
      "INSERT INTO track_categories (track_id, category_id, updated_at_ms) VALUES ('t1', 'c1', 1)",
    );
    await db.customStatement(
      "INSERT INTO track_lyrics (track_id, updated_at_ms) VALUES ('t1', 1)",
    );
    await db.customStatement(
      "INSERT INTO playback_context_items (position, track_id, shuffle_order) VALUES (0, 't1', 0)",
    );
    await db.customStatement(
      "INSERT INTO play_history (track_id, playback_token, played_at_ms) VALUES ('t1', 'tok1', 1)",
    );
    await db.customStatement(
      "INSERT INTO playback_receipts (token, track_id, load_seq, source_kind) VALUES ('tok1', 't1', 1, 'user')",
    );
    await db.customStatement(
      "INSERT INTO album_links (album_id, track_id, added_at_ms) VALUES ('cal1', 't1', 1)",
    );
    await db.customStatement(
      "INSERT INTO album_favorites (album_id, favorited_at_ms) VALUES ('al1', 1)",
    );
    await db.customStatement(
      "INSERT INTO album_aux_files (aux_id, album_id, aux_kind, relative_path, file_size_bytes, mtime_ns) "
      "VALUES ('aux1', 'al1', 'rip_log', 'album.log', 1, 1)",
    );
    await db.customStatement(
      "INSERT INTO playback_state (singleton_id, current_track_id, current_position, updated_at_ms) "
      "VALUES (1, 't2', 0, 1)",
    );
    await db.customStatement(
      "INSERT INTO scan_runs (scan_run_id, trigger_source, started_at_ms, finished_at_ms, completed_full_enum, "
      "stat_inspected, file_opens, metadata_parses, artwork_decodes, files_added, files_rebound, files_modified, "
      "files_conflicts, files_missing, errors_count, stage_a_ms, stage_b_ms, db_commit_ms) "
      "VALUES ('sr1', 'startup', 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)",
    );
    await db.customStatement(
      "INSERT INTO scan_issues (scan_run_id, issue_code, relative_path, detail_message, created_at_ms) "
      "VALUES ('sr1', 'bad', 'a.flac', 'x', 1)",
    );

    // RESTRICT：被曲目引用的文件/专辑不能删除。
    expect(
      await databaseError(
        () => db.customStatement(
          "DELETE FROM physical_files WHERE file_id = 'f1'",
        ),
      ),
      contains('FOREIGN KEY constraint failed'),
    );
    expect(
      await databaseError(
        () => db.customStatement("DELETE FROM albums WHERE album_id = 'al1'"),
      ),
      contains('FOREIGN KEY constraint failed'),
    );

    // 删除歌单/分类/自设专辑级联清理关系行。
    await db.customStatement("DELETE FROM playlists WHERE playlist_id = 'p1'");
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM playlist_items'), 0);
    await db.customStatement("DELETE FROM categories WHERE category_id = 'c1'");
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM track_categories'), 0);
    await db.customStatement("DELETE FROM albums WHERE album_id = 'cal1'");
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM album_links'), 0);

    // 删除曲目级联清理曲目关系、歌词、播放上下文、历史与回执。
    await db.customStatement("DELETE FROM tracks WHERE track_id = 't1'");
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM track_lyrics'), 0);
    expect(
      await scalarInt(db, 'SELECT COUNT(*) FROM playback_context_items'),
      0,
    );
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM play_history'), 0);
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM playback_receipts'), 0);

    // 删除当前曲目：playback_state.current_track_id 置空，位置保留。
    await db.customStatement("DELETE FROM tracks WHERE track_id = 't2'");
    final state =
        (await db
                .customSelect(
                  'SELECT current_track_id, current_position FROM playback_state',
                )
                .get())
            .single
            .data;
    expect(state, {'current_track_id': null, 'current_position': 0});

    // 扫描运行删除后问题行保留且外键置空。
    await db.customStatement("DELETE FROM scan_runs WHERE scan_run_id = 'sr1'");
    expect(
      (await db.customSelect('SELECT scan_run_id FROM scan_issues').get())
          .single
          .data['scan_run_id'],
      isNull,
    );

    // 备份防重表删除后整星可级联清理：另建一张无曲目专辑验证 favorites/aux 级联。
    await insertAlbum(db, 'al9', originKey: 'origin-9');
    await db.customStatement(
      "INSERT INTO album_favorites (album_id, favorited_at_ms) VALUES ('al9', 1)",
    );
    await db.customStatement(
      "INSERT INTO album_aux_files (aux_id, album_id, aux_kind, relative_path, file_size_bytes, mtime_ns) "
      "VALUES ('aux9', 'al9', 'folder_cover', 'cover.jpg', 1, 1)",
    );
    await db.customStatement("DELETE FROM albums WHERE album_id = 'al9'");
    expect(
      await scalarInt(
        db,
        "SELECT COUNT(*) FROM album_favorites WHERE album_id = 'al9'",
      ),
      0,
    );
    expect(
      await scalarInt(
        db,
        "SELECT COUNT(*) FROM album_aux_files WHERE album_id = 'al9'",
      ),
      0,
    );
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM album_favorites'), 1);
    expect(await scalarInt(db, 'SELECT COUNT(*) FROM album_aux_files'), 1);

    // 延迟外键：同一事务先写待核整星、再写恢复回执可提交；缺少回执则提交失败并回滚。
    await db.transaction(() async {
      await db.customStatement(
        "INSERT INTO backup_restore_history (restore_id, backup_id, content_sha256, export_scope, restored_at_ms, summary_json) "
        "VALUES ('r1', 'b1', 'h1', 'favorites', 1, '{}')",
      );
      await db.customStatement(
        "INSERT INTO pending_album_favorites (pending_id, restore_id, anchor_json, favorited_at_ms) "
        "VALUES ('pend1', 'r1', '{}', 1)",
      );
    });
    expect(
      await scalarInt(db, 'SELECT COUNT(*) FROM pending_album_favorites'),
      1,
    );

    expect(
      await databaseError(
        () => db.transaction(() async {
          await db.customStatement(
            "INSERT INTO pending_album_favorites (pending_id, restore_id, anchor_json, favorited_at_ms) "
            "VALUES ('pend2', 'missing-restore', '{}', 1)",
          );
        }),
      ),
      contains('FOREIGN KEY constraint failed'),
    );
    expect(
      await scalarInt(db, 'SELECT COUNT(*) FROM pending_album_favorites'),
      1,
    );
  });

  test('视图 album_tracks 合并原生归属与自设附加关系并随数据变化', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    await insertPhysicalFile(db, 'f1');
    await insertAlbum(db, 'al1', originKey: 'native-1');
    await insertTrack(db, 't1', discNumber: 1, trackNumber: 1, addedAtMs: 10);
    await insertTrack(db, 't2', discNumber: 2, trackNumber: 1, addedAtMs: 20);
    await insertAlbum(
      db,
      'cal1',
      kind: 'custom_folder',
      originKey: 'folder:Music/cal1',
    );
    await db.customStatement(
      "INSERT INTO album_links (album_id, track_id, added_at_ms) VALUES ('cal1', 't1', 30)",
    );

    Future<List<Map<String, Object?>>> rows() async => [
      for (final row
          in await db
              .customSelect(
                'SELECT album_id, track_id, disc_number, track_number, added_at_ms '
                'FROM album_tracks ORDER BY album_id, disc_number, track_number, track_id',
              )
              .get())
        row.data,
    ];

    expect(await rows(), [
      {
        'album_id': 'al1',
        'track_id': 't1',
        'disc_number': 1,
        'track_number': 1,
        'added_at_ms': 10,
      },
      {
        'album_id': 'al1',
        'track_id': 't2',
        'disc_number': 2,
        'track_number': 1,
        'added_at_ms': 20,
      },
      {
        'album_id': 'cal1',
        'track_id': 't1',
        'disc_number': 1,
        'track_number': 1,
        'added_at_ms': 30,
      },
    ]);

    await db.customStatement(
      "UPDATE tracks SET disc_number = 3 WHERE track_id = 't1'",
    );
    expect(
      (await rows()).firstWhere(
        (r) => r['album_id'] == 'al1' && r['track_id'] == 't1',
      ),
      {
        'album_id': 'al1',
        'track_id': 't1',
        'disc_number': 3,
        'track_number': 1,
        'added_at_ms': 10,
      },
    );

    await db.customStatement("DELETE FROM album_links WHERE album_id = 'cal1'");
    expect((await rows()).where((r) => r['album_id'] == 'cal1'), isEmpty);
  });
}

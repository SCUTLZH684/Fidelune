import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'database_test_support.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fidelune-d03-db-');
  });

  tearDown(() async {
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  test('打包库版本、架构与 compile_options 可读且 FTS5 trigram 可用', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    final info =
        (await db
                .customSelect(
                  'SELECT sqlite_version() AS version, sqlite_source_id() AS source',
                )
                .get())
            .single
            .data;
    final version = info['version']! as String;
    final majorMinor = version.split('.').map(int.parse).toList();
    expect(
      majorMinor[0] > 3 || (majorMinor[0] == 3 && majorMinor[1] >= 34),
      isTrue,
      reason: 'trigram 需要 SQLite >= 3.34，实际 $version',
    );
    expect(
      await scalarInt(db, "SELECT sqlite_compileoption_used('ENABLE_FTS5')"),
      1,
    );

    final options =
        (await db.customSelect('PRAGMA compile_options').get())
            .map((row) => row.data.values.single! as String)
            .toList()
          ..sort();
    expect(options, contains('ENABLE_FTS5'));
    expect(options.where((o) => o.contains('OMIT_FTS5')), isEmpty);
    // ignore: avoid_print
    print(
      'D03 evidence sqlite: version=$version abi=${Abi.current()} '
      'source=${info['source']} options=${options.join(',')}',
    );

    // trigram 分词器随打包库可用（初建 DDL 已创建 trigram FTS5 表）。
    await db.customStatement(
      'INSERT INTO search_docs_meta (entity_type, entity_id, title_norm) '
      "VALUES ('album', 'trigram-probe', '贝多芬第九交响曲')",
    );
    final hits = await db
        .customSelect(
          'SELECT m.entity_id FROM search_docs_fts f '
          'JOIN search_docs_meta m ON m.doc_rowid = f.rowid '
          'WHERE search_docs_fts MATCH ?',
          variables: [Variable.withString('贝多芬')],
        )
        .get();
    expect(hits.map((r) => r.data['entity_id']), ['trigram-probe']);
  });

  test('外键、WAL、FULL、有界忙等待与只读读池按连接角色生效', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    // 写连接（事务内固定路由到 writer）：WAL、synchronous=FULL(2)、外键开、忙等待 5000。
    final writer = await db.transaction(() async {
      return (
        journalMode: (await db.customSelect('PRAGMA journal_mode').get())
            .single
            .data
            .values
            .single,
        synchronous: (await db.customSelect('PRAGMA synchronous').get())
            .single
            .data
            .values
            .single,
        foreignKeys: (await db.customSelect('PRAGMA foreign_keys').get())
            .single
            .data
            .values
            .single,
        busyTimeout: (await db.customSelect('PRAGMA busy_timeout').get())
            .single
            .data
            .values
            .single,
        queryOnly: (await db.customSelect('PRAGMA query_only').get())
            .single
            .data
            .values
            .single,
      );
    });
    expect(writer.journalMode, 'wal');
    expect(writer.synchronous, 2);
    expect(writer.foreignKeys, 1);
    expect(writer.busyTimeout, busyTimeoutMs);
    expect(writer.queryOnly, 0);

    // 事务外的 SELECT 分流到读池连接：只读、外键开、忙等待有界。
    final reader = (
      journalMode: (await db.customSelect('PRAGMA journal_mode').get())
          .single
          .data
          .values
          .single,
      foreignKeys: (await db.customSelect('PRAGMA foreign_keys').get())
          .single
          .data
          .values
          .single,
      busyTimeout: (await db.customSelect('PRAGMA busy_timeout').get())
          .single
          .data
          .values
          .single,
      queryOnly: (await db.customSelect('PRAGMA query_only').get())
          .single
          .data
          .values
          .single,
    );
    expect(reader.journalMode, 'wal');
    expect(reader.foreignKeys, 1);
    expect(reader.busyTimeout, busyTimeoutMs);
    expect(reader.queryOnly, 1);
  });

  test('重复初始化不多建：系统收藏唯一、版本保持 1、已写数据保留', () async {
    final first = await openFixtureDatabase(tmp);
    await first.customStatement(
      "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('marker', '\"kept\"', 1)",
    );
    final objectCount = await scalarInt(
      first,
      'SELECT COUNT(*) FROM sqlite_master',
    );
    await first.close();

    final second = await openFixtureDatabase(tmp);
    addTearDown(second.close);

    expect(await scalarInt(second, 'PRAGMA user_version'), 1);
    expect(
      await scalarInt(second, 'SELECT COUNT(*) FROM sqlite_master'),
      objectCount,
    );
    expect(
      await scalarInt(
        second,
        "SELECT COUNT(*) FROM playlists WHERE playlist_id = 'sys_favorites'",
      ),
      1,
    );
    final favorites =
        (await second.customSelect('SELECT * FROM playlists').get())
            .single
            .data;
    expect(favorites, {
      'playlist_id': 'sys_favorites',
      'name': '收藏',
      'name_norm': '收藏',
      'is_system': 1,
      'system_kind': 'favorites',
      'created_at_ms': 0,
      'updated_at_ms': 0,
    });
    expect(
      (await second
              .customSelect(
                "SELECT value_json FROM app_settings WHERE key = 'marker'",
              )
              .get())
          .single
          .data['value_json'],
      '"kept"',
    );
  });

  test('搜索投影触发器随 INSERT/UPDATE/DELETE 同步且通过 FTS 一致性校验', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    Future<List<String>> match(String term) async {
      final rows = await db
          .customSelect(
            'SELECT m.entity_id FROM search_docs_fts f '
            'JOIN search_docs_meta m ON m.doc_rowid = f.rowid '
            'WHERE search_docs_fts MATCH ? ORDER BY m.entity_id',
            variables: [Variable.withString(term)],
          )
          .get();
      return [for (final row in rows) row.data['entity_id']! as String];
    }

    await db.customStatement(
      'INSERT INTO search_docs_meta (entity_type, entity_id, title_norm, subtitle_norm, extra_norm) VALUES '
      "('album', 'al1', '贝多芬 第九交响曲', '路德维希', '古典'),"
      "('track', 't1', '欢乐颂 合唱', '贝多芬', '交响乐'),"
      "('album', 'al2', 'Fidelune Player', 'Local', 'Music')",
    );
    expect(await match('贝多芬'), ['al1', 't1']);
    expect(await match('欢乐颂'), ['t1']);
    expect(await match('fidelune'), ['al2']);

    // UPDATE 触发器先删旧索引再写新索引。
    await db.customStatement(
      "UPDATE search_docs_meta SET title_norm = '莫扎特 安魂曲' WHERE entity_id = 'al1'",
    );
    expect(await match('贝多芬'), ['t1']);
    expect(await match('莫扎特'), ['al1']);
    expect(await match('第九交'), isEmpty);

    // DELETE 触发器同步移除。
    await db.customStatement(
      "DELETE FROM search_docs_meta WHERE entity_id = 't1'",
    );
    expect(await match('欢乐颂'), isEmpty);
    expect(await match('贝多芬'), isEmpty);

    await db.customStatement(
      "INSERT INTO search_docs_fts(search_docs_fts) VALUES('integrity-check')",
    );
  });

  test('RETURNING 经写连接执行并立即对读连接可见', () async {
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);

    final inserted = await db
        .customSelect(
          'INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES (?, ?, ?) '
          'RETURNING key, value_json',
          variables: [
            Variable.withString('k1'),
            Variable.withString('"v1"'),
            Variable.withInt(1),
          ],
        )
        .get();
    expect(inserted.single.data, {'key': 'k1', 'value_json': '"v1"'});

    final updated = await db
        .customSelect(
          'UPDATE app_settings SET value_json = ? WHERE key = ? RETURNING value_json',
          variables: [Variable.withString('"v2"'), Variable.withString('k1')],
        )
        .get();
    expect(updated.single.data['value_json'], '"v2"');

    final readBack = await db
        .customSelect("SELECT value_json FROM app_settings WHERE key = 'k1'")
        .get();
    expect(readBack.single.data['value_json'], '"v2"');

    final deleted = await db
        .customSelect(
          'DELETE FROM app_settings WHERE key = ? RETURNING key',
          variables: [Variable.withString('k1')],
        )
        .get();
    expect(deleted.single.data['key'], 'k1');
    expect(
      await db
          .customSelect("SELECT key FROM app_settings WHERE key = 'k1'")
          .get(),
      isEmpty,
    );
  });

  test('单写读池跨连接：未提交不可见、提交可见、回滚不残留', () async {
    final dbPath = '${tmp.path}/private/library.sqlite';
    final db = await openFixtureDatabase(tmp);
    addTearDown(db.close);
    await db.customStatement(
      "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('base', '\"0\"', 1)",
    );

    final writerSaw = Completer<List<Map<String, Object?>>>();
    final release = Completer<void>();
    final tx = db.transaction(() async {
      await db.customStatement(
        "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('tx', '\"1\"', 1)",
      );
      writerSaw.complete(
        (await db
                .customSelect(
                  "SELECT value_json FROM app_settings WHERE key = 'tx'",
                )
                .get())
            .map((r) => r.data)
            .toList(),
      );
      await release.future;
    });

    expect(
      (await writerSaw.future).single['value_json'],
      '"1"',
      reason: '事务内查询留在写连接，应看到未提交行',
    );

    // 事务外 SELECT 走读池连接：WAL 快照下看不到未提交行。
    final readerDuringTx = await db
        .customSelect("SELECT value_json FROM app_settings WHERE key = 'tx'")
        .get();
    expect(readerDuringTx, isEmpty);

    // 独立原生连接同样看不到未提交行，但能看到已提交基线行。
    final external = sqlite.sqlite3.open(dbPath);
    expect(
      external.select("SELECT value_json FROM app_settings WHERE key = 'tx'"),
      isEmpty,
    );
    expect(
      external
          .select("SELECT value_json FROM app_settings WHERE key = 'base'")
          .single['value_json'],
      '"0"',
    );

    release.complete();
    await tx;
    external.close();

    expect(
      (await db
              .customSelect(
                "SELECT value_json FROM app_settings WHERE key = 'tx'",
              )
              .get())
          .single
          .data['value_json'],
      '"1"',
    );

    // 回滚：事务内写入后抛错，提交点前撤销，读连接与外部连接都查不到。
    await expectLater(
      db.transaction(() async {
        await db.customStatement(
          "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('rb', '\"2\"', 1)",
        );
        expect(
          await db
              .customSelect(
                "SELECT value_json FROM app_settings WHERE key = 'rb'",
              )
              .get(),
          hasLength(1),
        );
        throw StateError('force rollback');
      }),
      throwsA(isA<StateError>()),
    );
    expect(
      await db
          .customSelect("SELECT value_json FROM app_settings WHERE key = 'rb'")
          .get(),
      isEmpty,
    );
    final externalAfterRollback = sqlite.sqlite3.open(dbPath);
    expect(
      externalAfterRollback.select(
        "SELECT value_json FROM app_settings WHERE key = 'rb'",
      ),
      isEmpty,
    );
    externalAfterRollback.close();
  });
}

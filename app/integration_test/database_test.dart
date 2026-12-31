import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:fidelune/data/db/fidelune_database.dart';
import 'package:fidelune/platform/platform_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'packaged sqlite on real app database path: schema, pragmas, trigram, RETURNING, read pool',
    (tester) async {
      final host = PlatformHost();
      addTearDown(host.dispose);
      final layout = await host.initializeSandboxLayout();
      expect(
        layout.databasePath,
        endsWith('/Library/Application Support/Fidelune/library.sqlite'),
      );
      expect(layout.tmpWorkPath, endsWith('/tmp/fidelune-work'));

      var db = FideluneDatabase.open(
        databasePath: layout.databasePath,
        tempDirectory: layout.tmpWorkPath,
      );

      Future<int> scalar(String sql, [List<Object> args = const []]) async {
        final rows = await db
            .customSelect(
              sql,
              variables: [for (final a in args) Variable<Object>(a)],
            )
            .get();
        return rows.single.data.values.first! as int;
      }

      Future<void> cleanupProbe() async {
        await db.customStatement(
          "DELETE FROM search_docs_meta WHERE entity_id = '__d03_probe__'",
        );
        await db.customStatement(
          "DELETE FROM app_settings WHERE key LIKE '__d03_probe%'",
        );
      }

      // 首次打开（或重复打开既有库）：版本、对象数、系统收藏与完整性。
      final info =
          (await db
                  .customSelect(
                    'SELECT sqlite_version() AS version, sqlite_source_id() AS source',
                  )
                  .get())
              .single
              .data;
      final options =
          (await db.customSelect('PRAGMA compile_options').get())
              .map((row) => row.data.values.single! as String)
              .toList()
            ..sort();
      expect(
        await scalar("SELECT sqlite_compileoption_used('ENABLE_FTS5')"),
        1,
      );
      expect(options, contains('ENABLE_FTS5'));
      expect(await scalar('PRAGMA user_version'), 1);
      expect(
        (await db.customSelect('PRAGMA integrity_check').get())
            .single
            .data
            .values
            .single,
        'ok',
      );
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
      final objectCount = await scalar('SELECT COUNT(*) FROM sqlite_master');
      expect(
        await scalar(
          "SELECT COUNT(*) FROM playlists WHERE playlist_id = 'sys_favorites'",
        ),
        1,
      );
      expect(
        (await db
                .customSelect(
                  "SELECT name, name_norm, is_system, system_kind FROM playlists",
                )
                .get())
            .single
            .data,
        {
          'name': '收藏',
          'name_norm': '收藏',
          'is_system': 1,
          'system_kind': 'favorites',
        },
      );
      // ignore: avoid_print
      print(
        'D03 evidence ios sqlite: version=${info['version']} abi=${Abi.current()} '
        'source=${info['source']} objects=$objectCount '
        'options=${options.join(',')}',
      );
      expect(File(layout.databasePath).existsSync(), isTrue);
      final sqliteInDocuments = Directory(layout.documentsPath)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.sqlite'))
          .map((f) => f.path)
          .toList();
      expect(sqliteInDocuments, isEmpty, reason: '私有库不得落在 Documents');

      // 连接角色 PRAGMA。
      final writer = await db.transaction(() async {
        return (
          journal: (await db.customSelect('PRAGMA journal_mode').get())
              .single
              .data
              .values
              .single,
          sync: (await db.customSelect('PRAGMA synchronous').get())
              .single
              .data
              .values
              .single,
          fk: (await db.customSelect('PRAGMA foreign_keys').get())
              .single
              .data
              .values
              .single,
          busy: (await db.customSelect('PRAGMA busy_timeout').get())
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
      expect(writer.journal, 'wal');
      expect(writer.sync, 2);
      expect(writer.fk, 1);
      expect(writer.busy, busyTimeoutMs);
      expect(writer.queryOnly, 0);
      expect(
        (await db.customSelect('PRAGMA journal_mode').get())
            .single
            .data
            .values
            .single,
        'wal',
      );
      expect(
        (await db.customSelect('PRAGMA foreign_keys').get())
            .single
            .data
            .values
            .single,
        1,
      );
      expect(
        (await db.customSelect('PRAGMA busy_timeout').get())
            .single
            .data
            .values
            .single,
        busyTimeoutMs,
      );
      expect(
        (await db.customSelect('PRAGMA query_only').get())
            .single
            .data
            .values
            .single,
        1,
      );

      await cleanupProbe();

      // trigram MATCH 与搜索投影触发器。
      await db.customStatement(
        'INSERT INTO search_docs_meta (entity_type, entity_id, title_norm) '
        "VALUES ('album', '__d03_probe__', '贝多芬 第九交响曲')",
      );
      Future<List<String>> match(String term) async {
        final rows = await db
            .customSelect(
              'SELECT m.entity_id FROM search_docs_fts f '
              'JOIN search_docs_meta m ON m.doc_rowid = f.rowid '
              'WHERE search_docs_fts MATCH ?',
              variables: [Variable.withString(term)],
            )
            .get();
        return [for (final row in rows) row.data['entity_id']! as String];
      }

      expect(await match('贝多芬'), ['__d03_probe__']);
      await db.customStatement(
        "UPDATE search_docs_meta SET title_norm = '莫扎特 安魂曲' WHERE entity_id = '__d03_probe__'",
      );
      expect(await match('贝多芬'), isEmpty);
      expect(await match('莫扎特'), ['__d03_probe__']);
      await db.customStatement(
        "INSERT INTO search_docs_fts(search_docs_fts) VALUES('integrity-check')",
      );

      // RETURNING 经写连接执行并对读连接可见。
      final inserted = await db
          .customSelect(
            'INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES (?, ?, ?) '
            'RETURNING key, value_json',
            variables: [
              Variable.withString('__d03_probe__k'),
              Variable.withString('"v1"'),
              Variable.withInt(1),
            ],
          )
          .get();
      expect(inserted.single.data, {
        'key': '__d03_probe__k',
        'value_json': '"v1"',
      });
      final updated = await db
          .customSelect(
            'UPDATE app_settings SET value_json = ? WHERE key = ? RETURNING value_json',
            variables: [
              Variable.withString('"v2"'),
              Variable.withString('__d03_probe__k'),
            ],
          )
          .get();
      expect(updated.single.data['value_json'], '"v2"');
      expect(
        (await db
                .customSelect(
                  "SELECT value_json FROM app_settings WHERE key = '__d03_probe__k'",
                )
                .get())
            .single
            .data['value_json'],
        '"v2"',
      );

      // 跨连接：事务内未提交对读连接不可见；提交可见；回滚不残留。
      final writerSaw = Completer<List<Map<String, Object?>>>();
      final release = Completer<void>();
      final tx = db.transaction(() async {
        await db.customStatement(
          "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('__d03_probe_tx__', '\"1\"', 1)",
        );
        writerSaw.complete(
          (await db
                  .customSelect(
                    "SELECT value_json FROM app_settings WHERE key = '__d03_probe_tx__'",
                  )
                  .get())
              .map((r) => r.data)
              .toList(),
        );
        await release.future;
      });
      expect((await writerSaw.future).single['value_json'], '"1"');
      expect(
        await db
            .customSelect(
              "SELECT value_json FROM app_settings WHERE key = '__d03_probe_tx__'",
            )
            .get(),
        isEmpty,
      );
      final external = sqlite.sqlite3.open(layout.databasePath);
      expect(
        external.select(
          "SELECT value_json FROM app_settings WHERE key = '__d03_probe_tx__'",
        ),
        isEmpty,
      );
      release.complete();
      await tx;
      external.close();
      expect(
        (await db
                .customSelect(
                  "SELECT value_json FROM app_settings WHERE key = '__d03_probe_tx__'",
                )
                .get())
            .single
            .data['value_json'],
        '"1"',
      );
      await expectLater(
        db.transaction(() async {
          await db.customStatement(
            "INSERT INTO app_settings (key, value_json, updated_at_ms) VALUES ('__d03_probe_rb__', '\"2\"', 1)",
          );
          throw StateError('force rollback');
        }),
        throwsA(isA<StateError>()),
      );
      expect(
        await db
            .customSelect(
              "SELECT value_json FROM app_settings WHERE key = '__d03_probe_rb__'",
            )
            .get(),
        isEmpty,
      );
      final deleted = await db
          .customSelect(
            'DELETE FROM app_settings WHERE key = ? RETURNING key',
            variables: [Variable.withString('__d03_probe__k')],
          )
          .get();
      expect(deleted.single.data['key'], '__d03_probe__k');

      // 重复初始化不多建：关闭后重开既有库，版本、对象数、系统收藏保持不变。
      await cleanupProbe();
      await db.close();
      db = FideluneDatabase.open(
        databasePath: layout.databasePath,
        tempDirectory: layout.tmpWorkPath,
      );
      expect(await scalar('PRAGMA user_version'), 1);
      expect(await scalar('SELECT COUNT(*) FROM sqlite_master'), objectCount);
      expect(
        await scalar(
          "SELECT COUNT(*) FROM playlists WHERE playlist_id = 'sys_favorites'",
        ),
        1,
      );
      await db.close();
    },
  );
}

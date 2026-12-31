import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;

import 'schema_v1.dart';

/// 受控短读池初值（A §7）：1 个写 Isolate + [readPoolSize] 个只读 Isolate。
const int readPoolSize = 2;

/// 有界忙等待，避免写锁竞争无限阻塞；UI 不直接访问数据库。
const int busyTimeoutMs = 5000;

/// 写连接：外键、WAL、synchronous=FULL（A §7）。
void _setupWriter(CommonDatabase db) {
  db.execute('PRAGMA busy_timeout = $busyTimeoutMs');
  db.execute('PRAGMA foreign_keys = ON');
  db.execute('PRAGMA journal_mode = WAL');
  db.execute('PRAGMA synchronous = FULL');
}

/// 读连接：同样开启外键与有界忙等待，并在 SQLite 层禁止写入。
void _setupReader(CommonDatabase db) {
  db.execute('PRAGMA busy_timeout = $busyTimeoutMs');
  db.execute('PRAGMA foreign_keys = ON');
  db.execute('PRAGMA query_only = ON');
}

/// Fidelune 唯一 Drift 数据库入口（D03）。
///
/// Schema v1 以冻结 DDL 快照为唯一来源，由 Drift 在迁移事务内初建并写入
/// user_version=1；系统收藏 `sys_favorites`、视图、索引、约束与 FTS 触发器随
/// DDL 一并建立。写入全部经单一写连接，只读查询分流到短读池。
class FideluneDatabase extends GeneratedDatabase {
  FideluneDatabase._(super.connection) : super.connect();

  factory FideluneDatabase.open({
    required String databasePath,
    required String tempDirectory,
  }) {
    DatabaseConnection connect(void Function(CommonDatabase) setup) =>
        driftDatabase(
          name: 'fidelune_library',
          native: DriftNativeOptions(
            databasePath: () async => databasePath,
            tempDirectoryPath: () async => tempDirectory,
            setup: setup,
          ),
        );

    final writer = connect(_setupWriter);
    final readers = [
      for (var i = 0; i < readPoolSize; i++) connect(_setupReader),
    ];
    return FideluneDatabase._(
      DatabaseConnection(
        MultiExecutor.withReadPool(
          reads: [for (final reader in readers) reader.executor],
          write: writer.executor,
        ),
        streamQueries: writer.streamQueries,
        connectionData: writer.connectionData,
      ),
    );
  }

  @override
  int get schemaVersion => schemaVersionV1;

  @override
  Iterable<TableInfo> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await transaction(() async {
        await customStatement(schemaV1Ddl);
      });
    },
    onUpgrade: (m, from, to) async {
      // D04 接入逐版迁移；在此之前拒绝未知升级，不得静默重建空库。
      throw UnsupportedError('未实现从 schema v$from 到 v$to 的迁移（D04）');
    },
  );
}

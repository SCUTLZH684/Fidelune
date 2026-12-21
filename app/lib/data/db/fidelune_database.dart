import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:meta/meta.dart';
import 'package:sqlite3/sqlite3.dart' as sq;
import 'package:uuid/uuid.dart';

import 'db_models.dart';
import 'schema_v1_ddl.dart';

const Object _fsLockZoneKey = #fidelune_fs_mutation_lock;
const Object _dbWriteLockZoneKey = #fidelune_db_write_lock;
const Object _dbWriteTouchedTablesZoneKey = #fidelune_db_write_touched_tables;

const Uuid _uuid = Uuid();

/// Exception thrown when a Fidelune database invariant, open guard, or
/// capability check fails.
class FideluneDatabaseException implements Exception {
  const FideluneDatabaseException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null
          ? 'FideluneDatabaseException: $message'
          : 'FideluneDatabaseException: $message (cause: $cause)';
}

/// Fair FIFO async mutex used to serialize filesystem mutations and DB writes.
class _AsyncMutex {
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  bool _locked = false;

  bool get isLocked => _locked;

  Future<T> synchronized<T>(Future<T> Function() action) async {
    if (_locked) {
      final waiter = Completer<void>();
      _waiters.addLast(waiter);
      await waiter.future;
    } else {
      _locked = true;
    }

    try {
      return await action();
    } finally {
      if (_waiters.isNotEmpty) {
        final next = _waiters.removeFirst();
        next.complete();
      } else {
        _locked = false;
      }
    }
  }
}

/// Shared filesystem mutation lock (`FsMutationLock` per §4).
///
/// Enforces the strict global lock order:
/// **FsMutationLock MUST always be acquired BEFORE the DB single-writer lock.**
/// Attempting to acquire [FsMutationLock] while already inside a database write
/// transaction throws a [StateError].
class FsMutationLock {
  final _AsyncMutex _mutex = _AsyncMutex();

  bool get isLocked => _mutex.isLocked;

  bool get isHeldInCurrentZone => identical(Zone.current[_fsLockZoneKey], this);

  Future<T> runWithFsLock<T>(Future<T> Function() action) async {
    if (Zone.current[_dbWriteLockZoneKey] != null) {
      throw StateError(
        'Lock ordering violation (§4): FsMutationLock must be acquired '
        'BEFORE the database write lock.',
      );
    }

    if (isHeldInCurrentZone) {
      return action();
    }

    return _mutex.synchronized(() {
      return runZoned(
        action,
        zoneValues: <Object?, Object?>{_fsLockZoneKey: this},
      );
    });
  }
}

/// Converts a plain Dart SQL argument to a Drift [Variable].
Variable<Object> toDriftVariable(Object? value) {
  if (value == null) return const Variable<Object>(null);
  if (value is String) return Variable<String>(value);
  if (value is int) return Variable<int>(value);
  if (value is double) return Variable<double>(value);
  if (value is bool) return Variable<int>(value ? 1 : 0);
  if (value is Uint8List) return Variable<Uint8List>(value);
  return Variable<Object>(value);
}

List<Variable<Object>> toDriftVariables(List<Object?> args) {
  if (args.isEmpty) return const <Variable<Object>>[];
  return args.map(toDriftVariable).toList(growable: false);
}

/// Active write-transaction handle passed to [FideluneDatabase.runWriteTransaction].
///
/// Tracks modified table names so table-invalidation notifications are emitted
/// **only after** the outermost `COMMIT` succeeds.
class FideluneWriteTx {
  FideluneWriteTx._(this.db, this._touchedTables);

  final FideluneDatabase db;
  final Set<String> _touchedTables;

  /// Direct handle to the underlying `sqlite3.Database` inside the active
  /// `BEGIN IMMEDIATE` transaction.
  sq.Database get rawDb => db.rawSqliteDatabase;

  void markTableChanged(String table) {
    _touchedTables.add(table);
  }

  void markTablesChanged(Iterable<String> tables) {
    _touchedTables.addAll(tables);
  }

  Future<void> execute(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) async {
    final normalizedArgs = args.isEmpty
        ? null
        : args.map((v) => v is bool ? (v ? 1 : 0) : v).toList(growable: false);
    await db.customStatement(sql, normalizedArgs);
  }

  Future<int> insert(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) {
    return db.customInsert(sql, variables: toDriftVariables(args));
  }

  Future<int> update(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) {
    return db.customUpdate(sql, variables: toDriftVariables(args));
  }

  Future<List<Map<String, Object?>>> writeReturning(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) async {
    final rows = await db.customWriteReturning(
      sql,
      variables: toDriftVariables(args),
    );
    return rows.map((r) => Map<String, Object?>.of(r.data)).toList();
  }

  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) async {
    final rows = await db
        .customSelect(sql, variables: toDriftVariables(args))
        .get();
    return rows.map((r) => Map<String, Object?>.of(r.data)).toList();
  }
}

/// Single-instance SQLite + Drift database engine for Fidelune (D2).
///
/// Uses `package:drift` (`GeneratedDatabase` + `NativeDatabase.opened`) and
/// `package:sqlite3` directly without `sqlite3_flutter_libs` or `drift_flutter`.
class FideluneDatabase extends GeneratedDatabase {
  FideluneDatabase._({
    required sq.Database rawDb,
    required QueryExecutor executor,
    required this.isInMemory,
    required bool allowInitializeEmptySchema,
    required this.busyTimeoutMs,
    this.dbFile,
    FsMutationLock? fsMutationLock,
  }) : _rawDb = rawDb,
       _allowInitializeEmptySchema = allowInitializeEmptySchema,
       fsMutationLock = fsMutationLock ?? FsMutationLock(),
       super(executor);

  /// Opens a file-backed Fidelune SQLite database.
  ///
  /// Enforces §7 open invariants:
  /// - When [allowCreateIfMissing] is `false` (existing library), strictly uses
  ///   [sq.OpenMode.readWrite] and refuses to create or initialize an empty
  ///   database on access/lock/missing errors.
  /// - Sets `PRAGMA foreign_keys = ON`, `PRAGMA busy_timeout = 5000`,
  ///   `PRAGMA journal_mode = WAL`, and default `PRAGMA synchronous = NORMAL`
  ///   (upgraded to `FULL` for critical commits via [runWriteTransaction]).
  factory FideluneDatabase.openFile(
    File dbFile, {
    bool allowCreateIfMissing = true,
    int busyTimeoutMs = 5000,
    FsMutationLock? fsMutationLock,
    bool logStatements = false,
  }) {
    final bool fileExists = dbFile.existsSync();
    final sq.OpenMode mode;
    if (!allowCreateIfMissing) {
      mode = sq.OpenMode.readWrite;
    } else if (fileExists) {
      mode = sq.OpenMode.readWrite;
    } else {
      if (!dbFile.parent.existsSync()) {
        dbFile.parent.createSync(recursive: true);
      }
      mode = sq.OpenMode.readWriteCreate;
    }

    final rawDb = sq.sqlite3.open(dbFile.path, mode: mode);
    try {
      final executor = NativeDatabase.opened(
        rawDb,
        logStatements: logStatements,
        closeUnderlyingOnClose: true,
        setup: (db) => _configureConnectionPragmas(
          db,
          isInMemory: false,
          busyTimeoutMs: busyTimeoutMs,
        ),
      );
      return FideluneDatabase._(
        rawDb: rawDb,
        executor: executor,
        isInMemory: false,
        allowInitializeEmptySchema: allowCreateIfMissing,
        busyTimeoutMs: busyTimeoutMs,
        dbFile: dbFile,
        fsMutationLock: fsMutationLock,
      );
    } catch (_) {
      rawDb.close();
      rethrow;
    }
  }

  /// Opens an isolated in-memory SQLite database for deterministic tests.
  factory FideluneDatabase.inMemory({
    int busyTimeoutMs = 5000,
    FsMutationLock? fsMutationLock,
    bool logStatements = false,
  }) {
    final rawDb = sq.sqlite3.openInMemory();
    try {
      final executor = NativeDatabase.opened(
        rawDb,
        logStatements: logStatements,
        closeUnderlyingOnClose: true,
        setup: (db) => _configureConnectionPragmas(
          db,
          isInMemory: true,
          busyTimeoutMs: busyTimeoutMs,
        ),
      );
      return FideluneDatabase._(
        rawDb: rawDb,
        executor: executor,
        isInMemory: true,
        allowInitializeEmptySchema: true,
        busyTimeoutMs: busyTimeoutMs,
        fsMutationLock: fsMutationLock,
      );
    } catch (_) {
      rawDb.close();
      rethrow;
    }
  }

  final sq.Database _rawDb;
  final bool _allowInitializeEmptySchema;
  final bool isInMemory;
  final int busyTimeoutMs;
  final File? dbFile;

  /// Shared filesystem mutation lock enforcing `FsMutationLock` -> DB write
  /// lock ordering (§4).
  final FsMutationLock fsMutationLock;

  final _AsyncMutex _writeMutex = _AsyncMutex();
  final StreamController<Set<String>> _tableChangesController =
      StreamController<Set<String>>.broadcast();
  bool _isClosed = false;

  /// Underlying `sqlite3.Database` connection (for internal DB utilities).
  @visibleForTesting
  sq.Database get rawSqliteDatabase => _rawDb;

  bool get isClosed => _isClosed;

  /// Broadcast stream of committed table-name sets for reactive UI watchers.
  Stream<Set<String>> get committedTableChanges =>
      _tableChangesController.stream;

  @override
  int get schemaVersion => kFideluneSchemaVersion;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      const <TableInfo<Table, Object?>>[];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      if (!_allowInitializeEmptySchema) {
        throw const FideluneDatabaseException(
          'Refusing to initialize empty schema when allowCreateIfMissing is '
          'false (§7 existing-database protection).',
        );
      }
      for (final statement in kSchemaV1Statements) {
        await customStatement(statement);
      }
      await _seedDbInstanceIdIfMissing();
    },
    onUpgrade: (m, from, to) async {
      if (from > to) {
        throw FideluneDatabaseException(
          'Database schema version $from is newer than supported version $to '
          '(§7: refusing to downgrade or overwrite).',
        );
      }
      // Schema v1 is the initial frozen contract; future v2+ step-by-step
      // migrations will run atomically here.
    },
    beforeOpen: (details) async {
      // Re-assert foreign keys outside any transaction on every open (§7).
      await customStatement('PRAGMA foreign_keys = ON;');
      if (!details.wasCreated) {
        await _seedDbInstanceIdIfMissing();
      }
    },
  );

  static void _configureConnectionPragmas(
    sq.Database db, {
    required bool isInMemory,
    required int busyTimeoutMs,
  }) {
    db.execute('PRAGMA foreign_keys = ON;');
    db.execute('PRAGMA busy_timeout = $busyTimeoutMs;');
    if (!isInMemory) {
      db.execute('PRAGMA journal_mode = WAL;');
      db.execute('PRAGMA synchronous = NORMAL;');
    }
  }

  Future<void> _seedDbInstanceIdIfMissing() async {
    final existing = await customSelect(
      'SELECT value_json FROM app_settings WHERE key = ?;',
      variables: <Variable<Object>>[
        const Variable<String>(AppSettingKeys.dbInstanceId),
      ],
    ).get();
    if (existing.isEmpty) {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final idJson = jsonEncode(_uuid.v4());
      await customStatement(
        'INSERT OR IGNORE INTO app_settings(key, value_json, updated_at_ms) '
        'VALUES (?, ?, ?);',
        <Object?>[AppSettingKeys.dbInstanceId, idJson, nowMs],
      );
    }
  }

  /// Ensures Drift has opened the database and executed [migration].
  Future<void> ensureInitialized() async {
    _ensureOpen();
    await doWhenOpened((_) {});
  }

  /// Acquires the shared [FsMutationLock] before running [action].
  Future<T> runWithFsLock<T>(Future<T> Function() action) {
    return fsMutationLock.runWithFsLock(action);
  }

  /// Runs a serialized single-writer `BEGIN IMMEDIATE` transaction.
  ///
  /// - Automatically rolls back on exception and suppresses notifications.
  /// - Emits table-invalidation events ONLY AFTER the outermost `COMMIT`
  ///   succeeds.
  /// - When [fullSync] is `true` (default, required for FS journal, migrations,
  ///   organization mutations, and playback receipts per §7), sets
  ///   `PRAGMA synchronous = FULL` outside the transaction before `BEGIN
  ///   IMMEDIATE`, and restores `NORMAL` on file-backed DBs after commit.
  Future<T> runWriteTransaction<T>(
    Future<T> Function(FideluneWriteTx tx) action, {
    Set<String> notifyTables = const <String>{},
    bool fullSync = true,
  }) async {
    _ensureOpen();
    await ensureInitialized();

    // Support safe nesting via SQLite SAVEPOINT while keeping notification
    // emission strictly deferred until the outermost COMMIT succeeds.
    if (identical(Zone.current[_dbWriteLockZoneKey], this)) {
      final outerTouched =
          Zone.current[_dbWriteTouchedTablesZoneKey]! as Set<String>;
      final nestedTouched = <String>{...notifyTables};
      final result = await transaction(() async {
        final tx = FideluneWriteTx._(this, nestedTouched);
        return action(tx);
      });
      outerTouched.addAll(nestedTouched);
      return result;
    }

    return _writeMutex.synchronized(() async {
      _ensureOpen();
      final touchedTables = <String>{...notifyTables};
      final bool toggleSync = !isInMemory && fullSync;

      if (toggleSync) {
        await customStatement('PRAGMA synchronous = FULL;');
      }

      late final T result;
      try {
        result = await runZoned(
          () => transaction(() async {
            final tx = FideluneWriteTx._(this, touchedTables);
            return action(tx);
          }),
          zoneValues: <Object?, Object?>{
            _dbWriteLockZoneKey: this,
            _dbWriteTouchedTablesZoneKey: touchedTables,
          },
        );
      } finally {
        if (toggleSync && !_isClosed) {
          try {
            await customStatement('PRAGMA synchronous = NORMAL;');
          } catch (_) {
            // Preserve the primary transaction exception if one occurred.
          }
        }
      }

      // Emit invalidation strictly AFTER commit succeeded.
      if (touchedTables.isNotEmpty && !_isClosed) {
        final frozen = Set<String>.unmodifiable(touchedTables);
        notifyUpdates(
          frozen.map((table) => TableUpdate(table)).toSet(),
        );
        if (!_tableChangesController.isClosed) {
          _tableChangesController.add(frozen);
        }
      }

      return result;
    });
  }

  /// Executes a read-only SQL SELECT and returns plain row maps.
  Future<List<Map<String, Object?>>> selectMaps(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) async {
    _ensureOpen();
    final rows = await customSelect(
      sql,
      variables: toDriftVariables(args),
    ).get();
    return rows.map((r) => Map<String, Object?>.of(r.data)).toList();
  }

  /// Executes a single-row read-only SQL SELECT, returning `null` if empty.
  Future<Map<String, Object?>?> selectSingleOrNullMap(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) async {
    final rows = await selectMaps(sql, args);
    if (rows.isEmpty) return null;
    return rows.first;
  }

  /// Verifies required SQLite compile options and runtime features (§7 & §9):
  /// - `ENABLE_FTS5`
  /// - `trigram` FTS5 tokenizer
  /// - `RETURNING` clause support (SQLite >= 3.35.0)
  ///
  /// Throws [FideluneDatabaseException] when [throwIfUnsupported] is `true`
  /// and any required capability is missing.
  Future<CompileOptionsReport> verifyCompileOptions({
    bool throwIfUnsupported = true,
  }) async {
    _ensureOpen();
    await ensureInitialized();

    final versionRow = await selectSingleOrNullMap(
      'SELECT sqlite_version() AS v;',
    );
    final sqliteVersion = (versionRow?['v'] as String?) ?? '0.0.0';

    final optionRows = await selectMaps('PRAGMA compile_options;');
    final options = <String>{
      for (final row in optionRows)
        if (row.values.isNotEmpty && row.values.first is String)
          row.values.first! as String,
    };

    final hasFts5 = options.contains('ENABLE_FTS5');

    bool hasTrigram = false;
    if (hasFts5) {
      try {
        await selectMaps(
          'SELECT count(*) AS c FROM search_docs_fts '
          'WHERE search_docs_fts MATCH ?;',
          const <Object?>['"abc"'],
        );
        hasTrigram = true;
      } catch (_) {
        hasTrigram = false;
      }
    }

    bool hasReturning = false;
    try {
      final probeDb = sq.sqlite3.openInMemory();
      try {
        probeDb.execute('CREATE TABLE _p (id INTEGER PRIMARY KEY, v INT);');
        final res = probeDb.select(
          'INSERT INTO _p(v) VALUES (1) RETURNING id, v;',
        );
        hasReturning = res.length == 1 && res.first['v'] == 1;
      } finally {
        probeDb.close();
      }
    } catch (_) {
      hasReturning = false;
    }

    final report = CompileOptionsReport(
      sqliteVersion: sqliteVersion,
      hasFts5: hasFts5,
      hasTrigramTokenizer: hasTrigram,
      hasReturning: hasReturning,
      compileOptions: Set<String>.unmodifiable(options),
    );

    if (throwIfUnsupported && !report.isAllRequiredSupported) {
      throw FideluneDatabaseException(
        'SQLite build is missing required Fidelune capabilities: '
        'version=$sqliteVersion, fts5=$hasFts5, trigram=$hasTrigram, '
        'returning=$hasReturning.',
      );
    }

    return report;
  }

  /// Runs `PRAGMA integrity_check` and `PRAGMA foreign_key_check` (§7).
  Future<IntegrityCheckResult> verifyIntegrityAndForeignKeys() async {
    _ensureOpen();
    await ensureInitialized();

    final integrityRows = await selectMaps('PRAGMA integrity_check;');
    final messages = <String>[
      for (final row in integrityRows)
        if (row.values.isNotEmpty) row.values.first.toString(),
    ];

    final fkRows = await selectMaps('PRAGMA foreign_key_check;');
    final violations = fkRows.map(ForeignKeyViolation.fromMap).toList();

    return IntegrityCheckResult(
      integrityMessages: List<String>.unmodifiable(messages),
      foreignKeyViolations: List<ForeignKeyViolation>.unmodifiable(violations),
    );
  }

  /// Rebuilds the external-content FTS5 index from `search_docs_meta` and runs
  /// FTS5 `integrity-check` (§7).
  Future<void> rebuildSearchFts() async {
    await runWriteTransaction<void>(
      (tx) async {
        await tx.execute(
          "INSERT INTO search_docs_fts(search_docs_fts) VALUES('rebuild');",
        );
        await tx.execute(
          "INSERT INTO search_docs_fts(search_docs_fts) VALUES('integrity-check');",
        );
      },
      notifyTables: const <String>{'search_docs_fts', 'search_docs_meta'},
      fullSync: true,
    );
  }

  /// Attempts a non-blocking `PRAGMA wal_checkpoint(PASSIVE)` for background
  /// drain (§7).
  Future<WalCheckpointResult> checkpointPassive() async {
    _ensureOpen();
    await ensureInitialized();

    final row = await selectSingleOrNullMap(
      'PRAGMA wal_checkpoint(PASSIVE);',
    );
    if (row == null) {
      return const WalCheckpointResult(
        busy: -1,
        logFrames: -1,
        checkpointedFrames: -1,
      );
    }
    return WalCheckpointResult(
      busy: (row['busy'] as int?) ?? -1,
      logFrames: (row['log'] as int?) ?? -1,
      checkpointedFrames: (row['checkpointed'] as int?) ?? -1,
    );
  }

  /// Creates and independently verifies a pre-migration snapshot using
  /// `VACUUM INTO` outside any transaction (§7).
  ///
  /// Flow:
  /// 1. Acquires the single-writer lock to drain all in-flight writes.
  /// 2. Checks live `integrity_check`, `foreign_key_check`, and `user_version`.
  /// 3. Runs `VACUUM INTO <tempPath>` into a brand-new temp file.
  /// 4. Opens the snapshot in read-only mode to independently verify
  ///    `integrity_check` == `ok`, empty `foreign_key_check`, matching
  ///    `user_version`, and identical key organization counts.
  /// 5. Computes exact size and SHA-256, then atomically renames the temp file
  ///    to [verifiedTargetFile] on the same volume.
  Future<PreMigrationBackupResult> createVerifiedPreMigrationBackup({
    required File verifiedTargetFile,
    required int targetVersion,
    String? migrationBatchId,
  }) async {
    _ensureOpen();
    await ensureInitialized();

    return _writeMutex.synchronized(() async {
      _ensureOpen();

      // Step 1: Verify live DB health before snapshotting.
      final liveHealth = await verifyIntegrityAndForeignKeys();
      if (!liveHealth.isHealthy) {
        throw FideluneDatabaseException(
          'Live database failed pre-migration health check: '
          'integrity=${liveHealth.integrityMessages}, '
          'fkViolations=${liveHealth.foreignKeyViolations.length}.',
        );
      }

      final liveVersionRow = await selectSingleOrNullMap(
        'PRAGMA user_version;',
      );
      final sourceVersion =
          (liveVersionRow?.values.first as int?) ?? kFideluneSchemaVersion;

      final instanceRow = await selectSingleOrNullMap(
        'SELECT value_json FROM app_settings WHERE key = ?;',
        const <Object?>[AppSettingKeys.dbInstanceId],
      );
      final String dbInstanceId;
      if (instanceRow != null && instanceRow['value_json'] is String) {
        final decoded = jsonDecode(instanceRow['value_json']! as String);
        dbInstanceId = decoded is String ? decoded : decoded.toString();
      } else {
        dbInstanceId = _uuid.v4();
      }

      final liveCounts = await _collectKeyOrgCounts(_rawDb);

      // Step 2: VACUUM INTO a fresh temporary file on the same directory/volume.
      final batchId = migrationBatchId ?? _uuid.v4();
      final parentDir = verifiedTargetFile.parent;
      if (!parentDir.existsSync()) {
        parentDir.createSync(recursive: true);
      }
      final tempFile = File(
        '${verifiedTargetFile.path}.tmp-$batchId',
      );
      if (tempFile.existsSync()) {
        tempFile.deleteSync();
      }
      if (verifiedTargetFile.existsSync()) {
        throw FideluneDatabaseException(
          'Verified pre-migration backup target already exists: '
          '${verifiedTargetFile.path}',
        );
      }

      try {
        // VACUUM INTO must execute outside any transaction.
        await customStatement('VACUUM INTO ?;', <Object?>[tempFile.path]);

        // Step 3: Independently open snapshot read-only and verify everything.
        final verifyDb = sq.sqlite3.open(
          tempFile.path,
          mode: sq.OpenMode.readOnly,
        );
        try {
          final snapIntegrity = verifyDb.select('PRAGMA integrity_check;');
          if (snapIntegrity.length != 1 ||
              snapIntegrity.first.values.first.toString().toLowerCase() !=
                  'ok') {
            throw const FideluneDatabaseException(
              'Pre-migration snapshot failed independent integrity_check.',
            );
          }

          final snapFk = verifyDb.select('PRAGMA foreign_key_check;');
          if (snapFk.isNotEmpty) {
            throw FideluneDatabaseException(
              'Pre-migration snapshot has ${snapFk.length} FK violations.',
            );
          }

          if (verifyDb.userVersion != sourceVersion) {
            throw FideluneDatabaseException(
              'Pre-migration snapshot user_version mismatch: '
              'expected=$sourceVersion, actual=${verifyDb.userVersion}.',
            );
          }

          final snapCounts = await _collectKeyOrgCounts(verifyDb);
          for (final entry in liveCounts.entries) {
            if (snapCounts[entry.key] != entry.value) {
              throw FideluneDatabaseException(
                'Pre-migration snapshot row count mismatch on ${entry.key}: '
                'live=${entry.value}, snapshot=${snapCounts[entry.key]}.',
              );
            }
          }
        } finally {
          verifyDb.close();
        }

        // Step 4: Compute full SHA-256 and exact byte length.
        final sizeBytes = tempFile.lengthSync();
        final digest = await sha256.bind(tempFile.openRead()).first;
        final hashHex = digest.toString();

        // Step 5: Same-volume atomic rename to verified path.
        tempFile.renameSync(verifiedTargetFile.path);

        return PreMigrationBackupResult(
          migrationBatchId: batchId,
          dbInstanceId: dbInstanceId,
          sourceVersion: sourceVersion,
          targetVersion: targetVersion,
          verifiedFilePath: verifiedTargetFile.path,
          sizeBytes: sizeBytes,
          sha256: hashHex,
          orgCounts: Map<String, int>.unmodifiable(liveCounts),
        );
      } catch (e) {
        // Interrupted/unverified temporary files must never serve as recovery sources.
        if (tempFile.existsSync()) {
          try {
            tempFile.deleteSync();
          } catch (_) {}
        }
        rethrow;
      }
    });
  }

  static Future<Map<String, int>> _collectKeyOrgCounts(sq.Database db) async {
    const tables = <String>[
      'physical_files',
      'albums',
      'tracks',
      'album_links',
      'album_favorites',
      'playlists',
      'playlist_items',
      'categories',
      'track_categories',
      'correction_rules',
      'recovery_records',
    ];
    final counts = <String, int>{};
    for (final table in tables) {
      final res = db.select('SELECT COUNT(*) AS c FROM $table;');
      counts[table] = (res.first['c'] as int?) ?? 0;
    }
    return counts;
  }

  void _ensureOpen() {
    if (_isClosed) {
      throw StateError('FideluneDatabase has already been closed.');
    }
  }

  @override
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    if (!_tableChangesController.isClosed) {
      await _tableChangesController.close();
    }
    await super.close();
  }
}

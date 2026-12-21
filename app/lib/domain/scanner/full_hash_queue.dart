import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../platform/platform_gateways.dart';
import '../../platform/platform_models.dart';
import '../identity/path_and_identity.dart';

/// Immutable snapshot of [FullHashQueue] execution state.
@immutable
class FullHashQueueStatus {
  const FullHashQueueStatus({
    this.isRunning = false,
    this.isPaused = false,
    this.isYieldingToPlayback = false,
    this.pendingCount = 0,
    this.completedCount = 0,
    this.discardedRevisionMismatchCount = 0,
    this.failedCount = 0,
  });

  final bool isRunning;
  final bool isPaused;
  final bool isYieldingToPlayback;
  final int pendingCount;
  final int completedCount;
  final int discardedRevisionMismatchCount;
  final int failedCount;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FullHashQueueStatus &&
            isRunning == other.isRunning &&
            isPaused == other.isPaused &&
            isYieldingToPlayback == other.isYieldingToPlayback &&
            pendingCount == other.pendingCount &&
            completedCount == other.completedCount &&
            discardedRevisionMismatchCount ==
                other.discardedRevisionMismatchCount &&
            failedCount == other.failedCount;
  }

  @override
  int get hashCode => Object.hash(
        isRunning,
        isPaused,
        isYieldingToPlayback,
        pendingCount,
        completedCount,
        discardedRevisionMismatchCount,
        failedCount,
      );

  @override
  String toString() =>
      'FullHashQueueStatus(running=$isRunning, paused=$isPaused, '
      'yielding=$isYieldingToPlayback, pending=$pendingCount, '
      'done=$completedCount, mismatch=$discardedRevisionMismatchCount, '
      'failed=$failedCount)';
}

/// Single-concurrency low-priority background full-SHA-256 backfill queue (§2).
///
/// Triggered for protected assets (favorited albums/tracks, playlist members,
/// manual categories/exclusions, manual lyrics, active correction rule
/// targets), as well as on-demand requests (export / duplicate verification).
///
/// Strictly enforces §2 invariants:
/// - Single concurrency; never floods disk I/O.
/// - Yields while playback is active (`isPlayingProvider() == true`).
/// - Reads from a single stable open handle via [SandboxFileGateway.computeHashes]
///   outside any DB transaction.
/// - Performs conditional DB writeback gated by `(file_id, revision, size, mtime)`;
///   if the row changed concurrently, discards the stale hash and invokes
///   [onRevisionMismatch] so the scanner can re-evaluate the file.
class FullHashQueue {
  FullHashQueue({
    required FideluneDatabase database,
    required SandboxFileGateway fileGateway,
    bool Function()? isPlayingProvider,
    String? identitySession,
    this.playingYieldDelay = const Duration(milliseconds: 500),
    this.interFileYieldDelay = const Duration(milliseconds: 20),
    this.onRevisionMismatch,
    int Function()? nowMsProvider,
  })  : _db = database,
        _fileGateway = fileGateway,
        _isPlayingProvider = isPlayingProvider ?? _neverPlaying,
        _identitySession = identitySession,
        _nowMs = nowMsProvider ?? _defaultNowMs;

  final FideluneDatabase _db;
  final SandboxFileGateway _fileGateway;
  final bool Function() _isPlayingProvider;
  final String? _identitySession;
  final Duration playingYieldDelay;
  final Duration interFileYieldDelay;
  final void Function(String fileId)? onRevisionMismatch;
  final int Function() _nowMs;

  final Queue<String> _queue = Queue<String>();
  final Set<String> _queuedSet = <String>{};
  final StreamController<FullHashQueueStatus> _statusController =
      StreamController<FullHashQueueStatus>.broadcast();

  bool _isRunning = false;
  bool _isPaused = false;
  bool _isYieldingToPlayback = false;
  bool _disposed = false;

  int _completedCount = 0;
  int _discardedMismatchCount = 0;
  int _failedCount = 0;

  Completer<void>? _wakeCompleter;
  Completer<void>? _idleCompleter;

  static bool _neverPlaying() => false;
  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Stream<FullHashQueueStatus> get statusStream => _statusController.stream;

  FullHashQueueStatus get currentStatus => FullHashQueueStatus(
        isRunning: _isRunning,
        isPaused: _isPaused,
        isYieldingToPlayback: _isYieldingToPlayback,
        pendingCount: _queue.length,
        completedCount: _completedCount,
        discardedRevisionMismatchCount: _discardedMismatchCount,
        failedCount: _failedCount,
      );

  bool get isRunning => _isRunning;
  bool get isPaused => _isPaused;
  int get pendingCount => _queue.length;
  int get completedCount => _completedCount;

  /// Queries all protected assets missing `full_content_hash` (§2) and
  /// enqueues their `file_id`s for low-priority single-concurrency backfill.
  Future<int> scheduleProtectedBackfill() async {
    if (_disposed || _db.isClosed) {
      return 0;
    }

    final rows = await _db.selectMaps('''
SELECT DISTINCT pf.file_id
FROM physical_files pf
JOIN tracks t ON t.file_id = pf.file_id
WHERE pf.status IN ('active', 'corrupt_unreadable')
  AND (pf.full_content_hash IS NULL OR pf.full_content_hash = '')
  AND (
    -- 1. Favorited albums (whole-album favorites across all member files)
    EXISTS (
      SELECT 1 FROM album_tracks atx
      JOIN album_favorites af ON af.album_id = atx.album_id
      WHERE atx.track_id = t.track_id
    )
    -- 2. Favorited tracks (sys_favorites) and all custom playlist members
    OR EXISTS (
      SELECT 1 FROM playlist_items pi
      WHERE pi.track_id = t.track_id
    )
    -- 3. Manual categories or explicit exclusions
    OR EXISTS (
      SELECT 1 FROM track_categories tc
      WHERE tc.track_id = t.track_id
        AND (tc.source = 'manual' OR tc.is_excluded = 1)
    )
    -- 4. Manually imported lyrics
    OR EXISTS (
      SELECT 1 FROM track_lyrics tl
      WHERE tl.track_id = t.track_id
        AND tl.manual_imported_filename IS NOT NULL
    )
    -- 5. Active correction rule targets (album rules & category rules)
    OR EXISTS (
      SELECT 1 FROM correction_rules cr
      WHERE cr.is_active = 1
        AND (
          cr.target_album_id = t.native_album_id
          OR EXISTS (
            SELECT 1 FROM album_links al
            WHERE al.album_id = cr.target_album_id
              AND al.track_id = t.track_id
          )
          OR EXISTS (
            SELECT 1 FROM track_categories tc2
            WHERE tc2.track_id = t.track_id
              AND tc2.category_id = cr.target_category_id
          )
        )
    )
  )
ORDER BY pf.file_size_bytes ASC, pf.file_id ASC;
''');

    final fileIds = <String>[
      for (final row in rows)
        if (row['file_id'] is String && (row['file_id']! as String).isNotEmpty)
          row['file_id']! as String,
    ];
    return enqueueFileIds(fileIds);
  }

  /// Enqueues specific [fileIds] (deduplicated) for background full SHA-256
  /// computation and starts the single-concurrency worker if idle.
  int enqueueFileIds(Iterable<String> fileIds) {
    if (_disposed) {
      return 0;
    }
    var added = 0;
    for (final fileId in fileIds) {
      if (fileId.isEmpty) {
        continue;
      }
      if (_queuedSet.add(fileId)) {
        _queue.addLast(fileId);
        added++;
      }
    }
    if (added > 0) {
      _emitStatus();
      _ensureWorkerRunning();
    }
    return added;
  }

  /// Notifies the queue that playback state changed so a yielding worker can
  /// resume promptly when playback stops/pauses.
  void notifyPlaybackStateChanged(bool isPlaying) {
    if (!isPlaying) {
      _wakeWorker();
    }
  }

  /// Pauses background processing cleanly (e.g. when entering background).
  void pause() {
    if (_isPaused) {
      return;
    }
    _isPaused = true;
    _emitStatus();
  }

  /// Resumes background processing and wakes the worker if work is queued.
  void resume() {
    if (!_isPaused) {
      return;
    }
    _isPaused = false;
    _emitStatus();
    _wakeWorker();
    if (_queue.isNotEmpty) {
      _ensureWorkerRunning();
    }
  }

  /// Waits until all currently queued items have been processed (or until the
  /// queue is paused or disposed).
  Future<void> drain() async {
    if (!_isRunning && (_queue.isEmpty || _isPaused || _disposed)) {
      return;
    }
    final completer = _idleCompleter ??= Completer<void>();
    await completer.future;
  }

  /// Stops the worker and closes internal resources.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _isPaused = true;
    _queue.clear();
    _queuedSet.clear();
    _wakeWorker();
    if (_idleCompleter != null && !_idleCompleter!.isCompleted) {
      _idleCompleter!.complete();
    }
    await _statusController.close();
  }

  void _ensureWorkerRunning() {
    if (_disposed || _isRunning || _isPaused || _queue.isEmpty) {
      return;
    }
    _isRunning = true;
    _idleCompleter ??= Completer<void>();
    _emitStatus();
    unawaited(_runLoop());
  }

  void _wakeWorker() {
    final wake = _wakeCompleter;
    if (wake != null && !wake.isCompleted) {
      wake.complete();
    }
  }

  Future<void> _waitOrWake(Duration duration) async {
    if (duration <= Duration.zero) {
      await Future<void>.delayed(Duration.zero);
      return;
    }
    final wake = Completer<void>();
    _wakeCompleter = wake;
    Timer? timer;
    try {
      timer = Timer(duration, () {
        if (!wake.isCompleted) {
          wake.complete();
        }
      });
      await wake.future;
    } finally {
      timer?.cancel();
      if (identical(_wakeCompleter, wake)) {
        _wakeCompleter = null;
      }
    }
  }

  Future<void> _runLoop() async {
    try {
      while (!_disposed && !_isPaused && !_db.isClosed && _queue.isNotEmpty) {
        if (_isPlayingProvider()) {
          if (!_isYieldingToPlayback) {
            _isYieldingToPlayback = true;
            _emitStatus();
          }
          await _waitOrWake(playingYieldDelay);
          continue;
        }
        if (_isYieldingToPlayback) {
          _isYieldingToPlayback = false;
          _emitStatus();
        }

        final fileId = _queue.removeFirst();
        _queuedSet.remove(fileId);
        _emitStatus();

        await _processSingleFile(fileId);

        if (!_disposed && !_isPaused && _queue.isNotEmpty) {
          await _waitOrWake(interFileYieldDelay);
        }
      }
    } finally {
      _isRunning = false;
      _isYieldingToPlayback = false;
      _emitStatus();
      final idle = _idleCompleter;
      _idleCompleter = null;
      if (idle != null && !idle.isCompleted) {
        idle.complete();
      }
    }
  }

  Future<void> _processSingleFile(String fileId) async {
    if (_disposed || _db.isClosed) {
      return;
    }
    final rowMap = await _db.selectSingleOrNullMap(
      'SELECT * FROM physical_files WHERE file_id = ?;',
      <Object?>[fileId],
    );
    if (rowMap == null) {
      return;
    }
    final file = PhysicalFileRow.fromMap(rowMap);
    if (file.status != 'active' && file.status != 'corrupt_unreadable') {
      return;
    }
    if (file.fullContentHash != null && file.fullContentHash!.isNotEmpty) {
      return;
    }

    final sameSession = _identitySession != null &&
        file.identitySession != null &&
        file.identitySession == _identitySession;

    final expected = ExpectedFileVersion(
      fileSizeBytes: file.fileSizeBytes,
      mtimeNs: file.mtimeNs,
      volumeKey: sameSession ? file.volumeKey : null,
      fsResourceKey: sameSession ? file.fsResourceId : null,
      generationId: sameSession ? file.generationId : null,
    );

    final needQuick =
        file.quickContentHash == null || file.quickContentHash!.isEmpty;

    final hashResult = await _fileGateway.computeHashes(
      file.sourceUri,
      expected: expected,
      computeQuickHash: needQuick,
      computeFullHash: true,
    );

    if (_disposed || _db.isClosed) {
      return;
    }

    if (hashResult.errorCode == PlatformErrorCode.versionMismatch) {
      _discardedMismatchCount++;
      _emitStatus();
      onRevisionMismatch?.call(fileId);
      return;
    }

    if (hashResult.errorCode != PlatformErrorCode.none ||
        hashResult.fullContentHash == null ||
        hashResult.fullContentHash!.isEmpty) {
      _failedCount++;
      _emitStatus();
      return;
    }

    final fullHash = hashResult.fullContentHash!;
    final quickHash = hashResult.quickContentHash;
    final nowMs = _nowMs();

    final updated = await _db.runWriteTransaction<int>(
      (tx) async {
        final affected = await tx.update(
          '''
UPDATE physical_files
SET full_content_hash = ?,
    quick_content_hash = COALESCE(NULLIF(quick_content_hash, ''), ?),
    quick_hash_algo = CASE
      WHEN (quick_content_hash IS NULL OR quick_content_hash = '') AND ? IS NOT NULL
      THEN ?
      ELSE quick_hash_algo
    END,
    updated_at_ms = MAX(updated_at_ms, ?)
WHERE file_id = ?
  AND revision = ?
  AND file_size_bytes = ?
  AND mtime_ns = ?
  AND status IN ('active', 'corrupt_unreadable');''',
          <Object?>[
            fullHash,
            quickHash,
            quickHash,
            ContentHashing.quickHashAlgorithm,
            nowMs,
            file.fileId,
            file.revision,
            file.fileSizeBytes,
            file.mtimeNs,
          ],
        );
        if (affected == 0) {
          return 0;
        }
        tx.markTableChanged('physical_files');

        // Recompute `content_full_sig` on any active native album backed by
        // this file now that its full SHA-256 is available.
        final albumRows = await tx.select(
          '''
SELECT DISTINCT a.album_id
FROM albums a
JOIN tracks t ON t.native_album_id = a.album_id
WHERE t.file_id = ?
  AND t.status = 'active'
  AND a.album_kind = 'native'
  AND a.status = 'active';''',
          <Object?>[file.fileId],
        );

        for (final albumRow in albumRows) {
          final albumId = albumRow['album_id'] as String?;
          if (albumId == null || albumId.isEmpty) {
            continue;
          }
          final sig = await computeNativeAlbumFullSig(tx, albumId);
          await tx.update(
            'UPDATE albums SET content_full_sig = ?, updated_at_ms = MAX(updated_at_ms, ?) '
            'WHERE album_id = ?;',
            <Object?>[sig, nowMs, albumId],
          );
          tx.markTableChanged('albums');
        }
        return affected;
      },
      fullSync: false,
    );

    if (updated == 0) {
      _discardedMismatchCount++;
      onRevisionMismatch?.call(fileId);
    } else {
      _completedCount++;
    }
    _emitStatus();
  }

  /// Computes deterministic `albums.content_full_sig` for an active native
  /// album (§5): returns `null` if the album has no active tracks, any
  /// non-active/conflict file, or any file/CUE missing its full SHA-256.
  static Future<String?> computeNativeAlbumFullSig(
    FideluneWriteTx tx,
    String albumId,
  ) async {
    final rows = await tx.select(
      '''
SELECT DISTINCT pf.file_id,
       pf.status,
       pf.full_content_hash,
       pf.is_cue_image,
       pf.cue_sha256
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.native_album_id = ?
  AND t.status = 'active';''',
      <Object?>[albumId],
    );
    if (rows.isEmpty) {
      return null;
    }
    final tokens = <String>[];
    for (final row in rows) {
      final status = row['status'] as String?;
      final fullHash = row['full_content_hash'] as String?;
      final isCue = ((row['is_cue_image'] as int?) ?? 0) != 0;
      final cueSha = row['cue_sha256'] as String?;
      if (status != 'active' || fullHash == null || fullHash.isEmpty) {
        return null;
      }
      if (isCue) {
        if (cueSha == null || cueSha.isEmpty) {
          return null;
        }
        tokens.add('cue:$fullHash:$cueSha');
      } else {
        tokens.add('file:$fullHash');
      }
    }
    tokens.sort();
    return sha256.convert(utf8.encode(tokens.join('|'))).toString();
  }

  void _emitStatus() {
    if (!_statusController.isClosed) {
      _statusController.add(currentStatus);
    }
  }
}

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../../platform/platform_gateways.dart';
import '../../platform/platform_models.dart';
import '../identity/path_and_identity.dart';

/// Rebuildable artwork cache buckets persisted in `cache_entries` (§7).
enum ArtworkCacheBucket {
  thumb512('artwork_thumb_512', 512),
  detail1200('artwork_detail_1200', 1200);

  const ArtworkCacheBucket(this.dbValue, this.maxPx);

  final String dbValue;
  final int maxPx;

  static ArtworkCacheBucket fromDbValue(String value) {
    for (final bucket in ArtworkCacheBucket.values) {
      if (bucket.dbValue == value) {
        return bucket;
      }
    }
    throw ArgumentError.value(value, 'value', 'Unknown artwork cache bucket.');
  }
}

/// Fair FIFO mutex (`CacheMutex` per §7) serializing artwork cache writes,
/// LRU eviction, and one-click rebuildable cache clears.
class CacheMutex {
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

/// Summary returned after an LRU eviction pass.
@immutable
class CacheEvictionResult {
  const CacheEvictionResult({
    required this.evictedCount,
    required this.evictedBytes,
    required this.remainingBytes,
    required this.limitBytes,
    required this.targetBytes,
  });

  final int evictedCount;
  final int evictedBytes;
  final int remainingBytes;
  final int limitBytes;
  final int targetBytes;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CacheEvictionResult &&
            evictedCount == other.evictedCount &&
            evictedBytes == other.evictedBytes &&
            remainingBytes == other.remainingBytes &&
            limitBytes == other.limitBytes &&
            targetBytes == other.targetBytes;
  }

  @override
  int get hashCode => Object.hash(
        evictedCount,
        evictedBytes,
        remainingBytes,
        limitBytes,
        targetBytes,
      );

  @override
  String toString() =>
      'CacheEvictionResult(evicted=$evictedCount ($evictedBytes B), '
      'remaining=$remainingBytes B, limit=$limitBytes B, target=$targetBytes B)';
}

/// Manages rebuildable artwork thumbnail/detail cache entries (`cache_entries`),
/// `CacheMutex` serialization, active-key protection, LRU eviction to 85% of
/// `cache_limit_mb` (256 MB–8 GB), and safe one-click rebuildable cache
/// clearing (§7).
class ArtworkCacheManager {
  ArtworkCacheManager({
    required FideluneDatabase database,
    required SandboxFileGateway fileGateway,
    Directory? artworkCacheDir,
    CacheMutex? mutex,
    Set<String> Function()? activeKeysProvider,
    int Function()? nowMsProvider,
  })  : _db = database,
        _fileGateway = fileGateway,
        _artworkCacheDir = artworkCacheDir,
        mutex = mutex ?? CacheMutex(),
        _activeKeysProvider = activeKeysProvider,
        _nowMs = nowMsProvider ?? _defaultNowMs;

  static const double kEvictionTargetRatio = 0.85;
  static const int _bytesPerMb = 1024 * 1024;

  final FideluneDatabase _db;
  final SandboxFileGateway _fileGateway;
  Directory? _artworkCacheDir;
  final CacheMutex mutex;
  final Set<String> Function()? _activeKeysProvider;
  final int Function() _nowMs;

  /// Reference-counted active keys currently displayed or playing.
  final Map<String, int> _pinnedKeyRefCounts = <String, int>{};

  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  /// Canonical `cache_entries.cache_key` deduplicated by bucket + artwork hash.
  static String cacheKeyFor(ArtworkCacheBucket bucket, String artworkSha256) {
    final safeSha = SafePathNormalizer.validateSingleSegment(artworkSha256);
    return '${bucket.dbValue}:$safeSha';
  }

  /// Marks [cacheKey] as actively displayed or playing so LRU eviction skips it.
  void pinActiveKey(String cacheKey) {
    _pinnedKeyRefCounts[cacheKey] = (_pinnedKeyRefCounts[cacheKey] ?? 0) + 1;
  }

  /// Releases one active-display/playback reference on [cacheKey].
  void unpinActiveKey(String cacheKey) {
    final current = _pinnedKeyRefCounts[cacheKey];
    if (current == null) {
      return;
    }
    if (current <= 1) {
      _pinnedKeyRefCounts.remove(cacheKey);
    } else {
      _pinnedKeyRefCounts[cacheKey] = current - 1;
    }
  }

  /// Snapshot of all currently protected active cache keys.
  Set<String> get activeProtectedKeys {
    final keys = <String>{..._pinnedKeyRefCounts.keys};
    final external = _activeKeysProvider?.call();
    if (external != null && external.isNotEmpty) {
      keys.addAll(external);
    }
    return Set<String>.unmodifiable(keys);
  }

  Future<Directory?> _resolveArtworkCacheDir() async {
    if (_artworkCacheDir != null) {
      return _artworkCacheDir;
    }
    try {
      final layout = await _fileGateway.initializeSandboxLayout();
      if (layout.artworkCachePath.isNotEmpty) {
        _artworkCacheDir = Directory(layout.artworkCachePath);
      }
    } catch (_) {
      // Non-fatal: cache operations still proceed via gateway & DB index.
    }
    return _artworkCacheDir;
  }

  /// Returns the cached artwork entry for `(artworkSha256, bucket)` or
  /// generates it on demand via [SandboxFileGateway.generateArtworkThumbnail],
  /// updating `cache_entries` and enforcing the LRU budget under [mutex].
  Future<CacheEntryRow?> getOrGenerateArtwork({
    required String sourceRelativePath,
    required String artworkSha256,
    required ArtworkCacheBucket bucket,
  }) {
    final cacheKey = cacheKeyFor(bucket, artworkSha256);
    return mutex.synchronized(() async {
      final nowMs = _nowMs();
      final existingRow = await _db.selectSingleOrNullMap(
        'SELECT cache_key, bucket, rel_path, size_bytes, last_accessed_at_ms '
        'FROM cache_entries WHERE cache_key = ?;',
        <Object?>[cacheKey],
      );

      if (existingRow != null) {
        final existing = CacheEntryRow.fromMap(existingRow);
        final cacheDir = await _resolveArtworkCacheDir();
        final fileExists = cacheDir == null ||
            await _safeCachedFileExists(cacheDir, existing.relPath);
        if (fileExists) {
          await _db.runWriteTransaction<void>(
            (tx) async {
              await tx.update(
                'UPDATE cache_entries SET last_accessed_at_ms = ? '
                'WHERE cache_key = ?;',
                <Object?>[nowMs, cacheKey],
              );
            },
            notifyTables: const <String>{'cache_entries'},
            fullSync: false,
          );
          return CacheEntryRow(
            cacheKey: existing.cacheKey,
            bucket: existing.bucket,
            relPath: existing.relPath,
            sizeBytes: existing.sizeBytes,
            lastAccessedAtMs: nowMs,
          );
        }
      }

      final generated = await _fileGateway.generateArtworkThumbnail(
        relativePath: sourceRelativePath,
        artworkSha256: artworkSha256,
        maxPx: bucket.maxPx,
      );
      if (!generated.success ||
          generated.cacheRelPath == null ||
          generated.cacheRelPath!.isEmpty) {
        return null;
      }

      final normalizedRelPath = SafePathNormalizer.normalize(
        generated.cacheRelPath!,
        allowRoot: false,
      );
      final entry = CacheEntryRow(
        cacheKey: cacheKey,
        bucket: bucket.dbValue,
        relPath: normalizedRelPath,
        sizeBytes: generated.sizeBytes,
        lastAccessedAtMs: nowMs,
      );

      await _db.runWriteTransaction<void>(
        (tx) async {
          await tx.execute(
            '''
INSERT INTO cache_entries(cache_key, bucket, rel_path, size_bytes, last_accessed_at_ms)
VALUES (?, ?, ?, ?, ?)
ON CONFLICT(cache_key) DO UPDATE SET
  bucket = excluded.bucket,
  rel_path = excluded.rel_path,
  size_bytes = excluded.size_bytes,
  last_accessed_at_ms = excluded.last_accessed_at_ms;''',
            <Object?>[
              entry.cacheKey,
              entry.bucket,
              entry.relPath,
              entry.sizeBytes,
              entry.lastAccessedAtMs,
            ],
          );
        },
        notifyTables: const <String>{'cache_entries'},
        fullSync: false,
      );

      await _evictIfNeededLocked(extraProtectedKeys: <String>{cacheKey});
      return entry;
    });
  }

  /// Registers or updates a pre-generated artwork cache entry in `cache_entries`
  /// and triggers LRU eviction if over budget.
  Future<CacheEntryRow> recordCacheEntry({
    required ArtworkCacheBucket bucket,
    required String artworkSha256,
    required String relPath,
    required int sizeBytes,
  }) {
    final cacheKey = cacheKeyFor(bucket, artworkSha256);
    final normalizedRelPath = SafePathNormalizer.normalize(
      relPath,
      allowRoot: false,
    );
    return mutex.synchronized(() async {
      final nowMs = _nowMs();
      final entry = CacheEntryRow(
        cacheKey: cacheKey,
        bucket: bucket.dbValue,
        relPath: normalizedRelPath,
        sizeBytes: sizeBytes < 0 ? 0 : sizeBytes,
        lastAccessedAtMs: nowMs,
      );
      await _db.runWriteTransaction<void>(
        (tx) async {
          await tx.execute(
            '''
INSERT INTO cache_entries(cache_key, bucket, rel_path, size_bytes, last_accessed_at_ms)
VALUES (?, ?, ?, ?, ?)
ON CONFLICT(cache_key) DO UPDATE SET
  bucket = excluded.bucket,
  rel_path = excluded.rel_path,
  size_bytes = excluded.size_bytes,
  last_accessed_at_ms = excluded.last_accessed_at_ms;''',
            <Object?>[
              entry.cacheKey,
              entry.bucket,
              entry.relPath,
              entry.sizeBytes,
              entry.lastAccessedAtMs,
            ],
          );
        },
        notifyTables: const <String>{'cache_entries'},
        fullSync: false,
      );
      await _evictIfNeededLocked(extraProtectedKeys: <String>{cacheKey});
      return entry;
    });
  }

  /// Updates `last_accessed_at_ms` for an existing cached artwork entry.
  Future<bool> touchEntry(String cacheKey) {
    return mutex.synchronized(() async {
      final nowMs = _nowMs();
      final updated = await _db.runWriteTransaction<int>(
        (tx) async {
          return tx.update(
            'UPDATE cache_entries SET last_accessed_at_ms = ? '
            'WHERE cache_key = ?;',
            <Object?>[nowMs, cacheKey],
          );
        },
        notifyTables: const <String>{'cache_entries'},
        fullSync: false,
      );
      return updated > 0;
    });
  }

  /// Enforces the persisted `cache_limit_mb` (clamped 256 MB–8 GB per §7),
  /// evicting oldest non-active LRU entries until remaining size is <= 85%
  /// of the limit.
  Future<CacheEvictionResult> enforceCacheLimit({int? limitBytesOverride}) {
    return mutex.synchronized(
      () => _evictIfNeededLocked(limitBytesOverride: limitBytesOverride),
    );
  }

  Future<CacheEvictionResult> _evictIfNeededLocked({
    int? limitBytesOverride,
    Set<String> extraProtectedKeys = const <String>{},
  }) async {
    final int limitBytes;
    if (limitBytesOverride != null && limitBytesOverride > 0) {
      limitBytes = limitBytesOverride;
    } else {
      final limitMb = (await _db.getCacheLimitMb())
          .clamp(kMinCacheLimitMb, kMaxCacheLimitMb);
      limitBytes = limitMb * _bytesPerMb;
    }
    final targetBytes = (limitBytes * kEvictionTargetRatio).floor();

    final rows = await _db.selectMaps(
      'SELECT cache_key, bucket, rel_path, size_bytes, last_accessed_at_ms '
      'FROM cache_entries ORDER BY last_accessed_at_ms ASC, cache_key ASC;',
    );
    final entries = rows.map(CacheEntryRow.fromMap).toList(growable: false);
    var totalBytes = 0;
    for (final entry in entries) {
      totalBytes += entry.sizeBytes;
    }

    if (totalBytes <= limitBytes) {
      return CacheEvictionResult(
        evictedCount: 0,
        evictedBytes: 0,
        remainingBytes: totalBytes,
        limitBytes: limitBytes,
        targetBytes: targetBytes,
      );
    }

    final protected = <String>{
      ...activeProtectedKeys,
      ...extraProtectedKeys,
    };
    final toEvict = <CacheEntryRow>[];
    var evictedBytes = 0;

    for (final entry in entries) {
      if (totalBytes - evictedBytes <= targetBytes) {
        break;
      }
      if (protected.contains(entry.cacheKey)) {
        continue;
      }
      toEvict.add(entry);
      evictedBytes += entry.sizeBytes;
    }

    if (toEvict.isEmpty) {
      return CacheEvictionResult(
        evictedCount: 0,
        evictedBytes: 0,
        remainingBytes: totalBytes,
        limitBytes: limitBytes,
        targetBytes: targetBytes,
      );
    }

    final cacheDir = await _resolveArtworkCacheDir();
    if (cacheDir != null) {
      for (final entry in toEvict) {
        await _deleteSafeCachedFile(cacheDir, entry.relPath);
      }
    }

    await _db.runWriteTransaction<void>(
      (tx) async {
        const chunkSize = 100;
        for (var i = 0; i < toEvict.length; i += chunkSize) {
          final end =
              i + chunkSize < toEvict.length ? i + chunkSize : toEvict.length;
          final slice = toEvict.sublist(i, end);
          final placeholders = List<String>.filled(slice.length, '?').join(',');
          await tx.update(
            'DELETE FROM cache_entries WHERE cache_key IN ($placeholders);',
            slice.map((e) => e.cacheKey).toList(growable: false),
          );
        }
      },
      notifyTables: const <String>{'cache_entries'},
      fullSync: false,
    );

    return CacheEvictionResult(
      evictedCount: toEvict.length,
      evictedBytes: evictedBytes,
      remainingBytes: totalBytes - evictedBytes,
      limitBytes: limitBytes,
      targetBytes: targetBytes,
    );
  }

  /// One-click rebuildable cache clear (§7):
  /// - Serialized via [CacheMutex].
  /// - Merges [activeJobIds] with any in-flight `fs_operation_journal.op_id`
  ///   so leased/journaled temp directories are never removed.
  /// - Calls [SandboxFileGateway.clearArtworkCacheAndOrphanJobs].
  /// - Clears ONLY `cache_entries` in SQLite; NEVER touches originals,
  ///   database organization data, recovery records, or `imported_lyrics/`.
  Future<FileOpResult> clearRebuildableCache(List<String> activeJobIds) {
    return mutex.synchronized(() async {
      final journalRows = await _db.selectMaps(
        'SELECT op_id FROM fs_operation_journal;',
      );
      final protectedJobIds = <String>{
        ...activeJobIds.where((id) => id.isNotEmpty),
        for (final row in journalRows)
          if (row['op_id'] is String && (row['op_id']! as String).isNotEmpty)
            row['op_id']! as String,
      }.toList(growable: false);

      final result = await _fileGateway.clearArtworkCacheAndOrphanJobs(
        activeJobIds: protectedJobIds,
      );
      if (!result.success) {
        return result;
      }

      await _db.runWriteTransaction<void>(
        (tx) async {
          await tx.update('DELETE FROM cache_entries;');
        },
        notifyTables: const <String>{'cache_entries'},
        fullSync: false,
      );

      return result;
    });
  }

  /// Returns total tracked size in bytes across all `cache_entries`.
  Future<int> getTotalCacheBytes() async {
    final row = await _db.selectSingleOrNullMap(
      'SELECT COALESCE(SUM(size_bytes), 0) AS total FROM cache_entries;',
    );
    return (row?['total'] as int?) ?? 0;
  }

  /// Lists all tracked `cache_entries` ordered from oldest to newest LRU.
  Future<List<CacheEntryRow>> listCacheEntries() async {
    final rows = await _db.selectMaps(
      'SELECT cache_key, bucket, rel_path, size_bytes, last_accessed_at_ms '
      'FROM cache_entries ORDER BY last_accessed_at_ms ASC, cache_key ASC;',
    );
    return rows.map(CacheEntryRow.fromMap).toList(growable: false);
  }

  Future<bool> _safeCachedFileExists(Directory cacheDir, String relPath) async {
    final file = _resolveSafeCacheFile(cacheDir, relPath);
    if (file == null) {
      return false;
    }
    return file.exists();
  }

  Future<void> _deleteSafeCachedFile(Directory cacheDir, String relPath) async {
    final file = _resolveSafeCacheFile(cacheDir, relPath);
    if (file == null) {
      return;
    }
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Best-effort cleanup of rebuildable cache file.
    }
  }

  File? _resolveSafeCacheFile(Directory cacheDir, String relPath) {
    final parsed = SafePathNormalizer.tryNormalize(relPath, allowRoot: false);
    if (parsed == null) {
      return null;
    }
    final segments = parsed.split('/');
    final candidate = File(p.joinAll(<String>[cacheDir.path, ...segments]));
    if (!cacheDir.existsSync()) {
      return candidate;
    }
    try {
      final rootCanonical = p.canonicalize(cacheDir.resolveSymbolicLinksSync());
      final candidateNorm = p.canonicalize(candidate.path);
      if (!p.isWithin(rootCanonical, candidateNorm)) {
        return null;
      }
      return candidate;
    } on FileSystemException {
      return null;
    }
  }
}

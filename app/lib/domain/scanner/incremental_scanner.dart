import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../platform/platform_gateways.dart';
import '../../platform/platform_models.dart';
import '../cue/cue_parser.dart';
import '../identity/path_and_identity.dart';
import '../lyrics/charset_and_lyrics.dart';
import 'full_hash_queue.dart';
import 'scan_models.dart';

const Uuid _uuid = Uuid();

/// Supported local audio file extensions recognized during Stage A (§3).
const Set<String> kSupportedAudioExtensions = <String>{
  '.flac',
  '.wav',
  '.m4a',
  '.alac',
  '.wv',
  '.mp3',
  '.aac',
  '.opus',
  '.ogg',
  '.aiff',
  '.aif',
  '.ape',
  '.dsf',
  '.dff',
};

const Set<String> _kCoverImageExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.bmp',
  '.gif',
};

const Set<String> _kLyricFileExtensions = <String>{
  '.lrc',
  '.txt',
};

final RegExp _kMultiValueTagSplitter = RegExp(r'\s*[;；、/]\s*');

final RegExp _kGenreSplitter = RegExp(r'\s*[;；、/,]\s*');

class _PendingScanIssue {
  const _PendingScanIssue({
    this.groupKey,
    required this.issueCode,
    required this.relativePath,
    required this.detailMessage,
    required this.createdAtMs,
  });

  final String? groupKey;
  final String issueCode;
  final String relativePath;
  final String detailMessage;
  final int createdAtMs;
}

class _StageASnapshot {
  _StageASnapshot({
    required this.completedFullEnum,
    required this.audioEntries,
    required this.cueEntries,
    required this.lyricEntries,
    required this.ripLogEntries,
    required this.coverEntries,
    required this.directories,
    required this.inaccessiblePaths,
    required this.statInspected,
    required this.errorsCount,
  });

  final bool completedFullEnum;
  final Map<String, SnapshotEntry> audioEntries;
  final Map<String, SnapshotEntry> cueEntries;
  final Map<String, SnapshotEntry> lyricEntries;
  final Map<String, SnapshotEntry> ripLogEntries;
  final Map<String, SnapshotEntry> coverEntries;
  final Set<String> directories;
  final Set<String> inaccessiblePaths;
  final int statInspected;
  final int errorsCount;
}

class _OldFileBucket {
  _OldFileBucket(this.bucketKey);

  final String bucketKey;
  final Map<String, List<String>> byFull = <String, List<String>>{};
  final List<String> unknown = <String>[];
  bool isProtected = false;
  String? unknownGroupKey;
  final Map<String, String> knownGroupKeys = <String, String>{};

  bool get hasKnown => byFull.isNotEmpty;
  bool get hasUnknown => unknown.isNotEmpty;

  void freeze(Set<String> protectedFileIds) {
    isProtected = unknown.any(protectedFileIds.contains);
    if (unknown.isNotEmpty) {
      unknown.sort();
      unknownGroupKey = _hashGroupKey('unk|$bucketKey|${unknown.join(',')}');
    }
    for (final entry in byFull.entries) {
      entry.value.sort();
      knownGroupKeys[entry.key] = _hashGroupKey(
        'known|$bucketKey|${entry.key}|${entry.value.join(',')}',
      );
    }
  }

  static String _hashGroupKey(String raw) {
    final digest = sha256.convert(utf8.encode(raw)).toString();
    return 'grp_${digest.substring(0, 16)}';
  }
}

class _NewFullHashGroup {
  _NewFullHashGroup({
    required this.sizeBytes,
    required this.fullHash,
    this.quickBucket,
    this.fallbackBucket,
  });

  final int sizeBytes;
  final String fullHash;
  final _OldFileBucket? quickBucket;
  final _OldFileBucket? fallbackBucket;
  final List<_VerifiedNewCandidate> items = <_VerifiedNewCandidate>[];
  bool hasReadFailure = false;
}

class _VerifiedNewCandidate {
  const _VerifiedNewCandidate({
    required this.entry,
    this.quickHash,
    this.fullHash,
    this.probed,
  });

  final SnapshotEntry entry;
  final String? quickHash;
  final String? fullHash;
  final ProbedTrackMetadata? probed;
}

enum _PairMatchKind {
  tier1Move,
  samePathHashMatch,
  samePathRetag,
  contentRebind,
}

class _ReservedPair {
  const _ReservedPair({
    required this.oldFile,
    required this.newEntry,
    required this.kind,
    this.quickHash,
    this.fullHash,
    this.probed,
  });

  final PhysicalFileRow oldFile;
  final SnapshotEntry newEntry;
  final _PairMatchKind kind;
  final String? quickHash;
  final String? fullHash;
  final ProbedTrackMetadata? probed;
}

class _ProbedAudioWork {
  const _ProbedAudioWork({
    required this.entry,
    required this.probed,
    this.quickHash,
    this.fullHash,
    this.reboundFrom,
    this.matchKind,
    this.isTransientError = false,
  });

  final SnapshotEntry entry;
  final ProbedTrackMetadata probed;
  final String? quickHash;
  final String? fullHash;
  final PhysicalFileRow? reboundFrom;
  final _PairMatchKind? matchKind;
  final bool isTransientError;
}

class _AlbumGroupingCandidate {
  const _AlbumGroupingCandidate({
    required this.effectiveFolderRelPath,
    required this.originKey,
    required this.titleRaw,
    required this.titleDisplay,
    required this.artistDisplay,
    this.year,
    this.releaseDateRaw,
    this.recordLabelRaw,
    this.copyrightRaw,
    this.descriptionRaw,
    this.coverArtworkSha256,
  });

  final String effectiveFolderRelPath;
  final String originKey;
  final String titleRaw;
  final String titleDisplay;
  final String artistDisplay;
  final int? year;
  final String? releaseDateRaw;
  final String? recordLabelRaw;
  final String? copyrightRaw;
  final String? descriptionRaw;
  final String? coverArtworkSha256;
}

class _ParsedCueBundle {
  const _ParsedCueBundle({
    required this.cueEntry,
    required this.cueSha256,
    required this.sheet,
  });

  final SnapshotEntry cueEntry;
  final String cueSha256;
  final CueSheet sheet;
}

/// Incremental local music scanner implementing `DATA_AND_MODULE_DESIGN.md` §3
/// (Coalescing Scheduler, Stage A chunked snapshot, Stage A.5 global matching
/// & atomic swap-cycle commit, Stage B read-only probing / P3 B multi-disc /
/// CUE rebind / correction rules / categories / lyrics / aux / FTS / §8
/// placeholder promotion, and Stage C missing-file & custom_folder sync).
class IncrementalScanner {
  IncrementalScanner({
    required FideluneDatabase db,
    required SandboxFileGateway fileGateway,
    required MetadataProbeGateway metadataProbeGateway,
    FullHashQueue? fullHashQueue,
    bool Function()? isPlayingProvider,
    String? identitySession,
    SandboxLayoutInfo? initialLayout,
    this.autoCoalesceDelay = const Duration(milliseconds: 1500),
    this.cleanCooldownDuration = const Duration(seconds: 5),
    this.pendingFollowUpDelay = const Duration(milliseconds: 500),
    this.snapshotChunkSize = 200,
    this.commitBatchSize = 50,
    int Function()? nowMsProvider,
  })  : _db = db,
        _fileGateway = fileGateway,
        _probeGateway = metadataProbeGateway,
        _fullHashQueue = fullHashQueue,
        _isPlayingProvider = isPlayingProvider ?? _neverPlaying,
        _identitySessionOverride = identitySession,
        _cachedLayout = initialLayout,
        _nowMs = nowMsProvider ?? _defaultNowMs;

  static bool _neverPlaying() => false;
  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  final FideluneDatabase _db;
  final SandboxFileGateway _fileGateway;
  final MetadataProbeGateway _probeGateway;
  final FullHashQueue? _fullHashQueue;
  final bool Function() _isPlayingProvider;
  final String? _identitySessionOverride;
  SandboxLayoutInfo? _cachedLayout;
  final Duration autoCoalesceDelay;
  final Duration cleanCooldownDuration;
  final Duration pendingFollowUpDelay;
  final int snapshotChunkSize;
  final int commitBatchSize;
  final int Function() _nowMs;

  final StreamController<ScanProgressState> _progressController =
      StreamController<ScanProgressState>.broadcast();

  ScanProgressState _progress = ScanProgressState.initial;
  bool _isRunning = false;
  bool _pendingFollowUp = false;
  ScanTrigger _pendingFollowUpTrigger = ScanTrigger.dirDirtyHint;
  bool _hasDirtyHint = false;
  bool _pauseRequested = false;
  bool _disposed = false;

  String? _activeRunId;
  int? _lastCompletedCleanScanAtMs;

  Timer? _coalesceTimer;
  Timer? _followUpTimer;
  ScanTrigger? _coalescingTrigger;
  Completer<ScanSummary?>? _activeRunCompleter;
  final List<Completer<ScanSummary?>> _coalescedWaiters =
      <Completer<ScanSummary?>>[];

  /// Non-blocking live scan progress stream for local library pages (§3).
  Stream<ScanProgressState> get progressStream => _progressController.stream;

  /// Current scan progress snapshot.
  ScanProgressState get currentProgress => _progress;

  bool get isScanning => _isRunning;

  /// Requests an incremental scan from [trigger].
  ///
  /// - `initial` & `manual` bypass auto-coalescing and 5 s cooldown.
  /// - Auto triggers debounce by [autoCoalesceDelay] (default 1500 ms) and skip
  ///   when `< 5 s` since the last complete clean scan with no dirty hint.
  /// - While a scan is already running, sets a single `pending` flag and
  ///   schedules a follow-up 500 ms after completion.
  Future<ScanSummary?> triggerScan(ScanTrigger trigger) {
    if (_disposed || _db.isClosed) {
      return Future<ScanSummary?>.value(_progress.lastSummary);
    }

    if (trigger == ScanTrigger.dirDirtyHint) {
      _hasDirtyHint = true;
    }

    // Running scan: set single pending flag (§3).
    if (_isRunning) {
      _pendingFollowUp = true;
      if (trigger.isImmediate) {
        _pendingFollowUpTrigger = trigger;
      } else if (!_pendingFollowUpTrigger.isImmediate) {
        _pendingFollowUpTrigger = trigger;
      }
      return _activeRunCompleter?.future ??
          Future<ScanSummary?>.value(_progress.lastSummary);
    }

    // Immediate triggers bypass debounce & 5 s cooldown (§3).
    if (trigger.isImmediate) {
      _pauseRequested = false;
      _coalesceTimer?.cancel();
      _coalesceTimer = null;
      _followUpTimer?.cancel();
      _followUpTimer = null;
      _coalescingTrigger = null;

      final waiter = Completer<ScanSummary?>();
      _coalescedWaiters.add(waiter);
      unawaited(_startRun(trigger));
      return waiter.future;
    }

    // Auto triggers: skip if < 5 s since last complete clean scan & not dirty.
    if (!_hasDirtyHint && _lastCompletedCleanScanAtMs != null) {
      final elapsed = _nowMs() - _lastCompletedCleanScanAtMs!;
      if (elapsed >= 0 && elapsed < cleanCooldownDuration.inMilliseconds) {
        return Future<ScanSummary?>.value(_progress.lastSummary);
      }
    }

    if (_pauseRequested) {
      _pendingFollowUp = true;
      _pendingFollowUpTrigger = trigger;
      return Future<ScanSummary?>.value(_progress.lastSummary);
    }

    final waiter = Completer<ScanSummary?>();
    _coalescedWaiters.add(waiter);
    _coalescingTrigger = trigger;
    _coalesceTimer?.cancel();
    _emitProgress(_progress.copyWith(phase: ScanPhase.coalescing));

    _coalesceTimer = Timer(autoCoalesceDelay, () {
      _coalesceTimer = null;
      final effective = _coalescingTrigger ?? trigger;
      _coalescingTrigger = null;
      if (_disposed || _pauseRequested) {
        _pendingFollowUp = true;
        _pendingFollowUpTrigger = effective;
        _resolveCoalescedWaiters(_progress.lastSummary);
        if (!_isRunning) {
          _emitProgress(_progress.copyWith(phase: ScanPhase.idle));
        }
        return;
      }
      unawaited(_startRun(effective));
    });

    return waiter.future;
  }

  /// Pauses any in-flight scan cleanly for background entry, cancels active
  /// directory enumeration, drains the active short transaction, releases
  /// `FsMutationLock`, and preserves a pending re-run flag (§3 & §7).
  Future<void> pauseForBackground() async {
    _pauseRequested = true;
    _coalesceTimer?.cancel();
    _coalesceTimer = null;
    _followUpTimer?.cancel();
    _followUpTimer = null;

    if (_coalescingTrigger != null) {
      _pendingFollowUp = true;
      _pendingFollowUpTrigger = _coalescingTrigger!;
      _coalescingTrigger = null;
      _resolveCoalescedWaiters(_progress.lastSummary);
    }

    final runId = _activeRunId;
    if (runId != null) {
      _pendingFollowUp = true;
      try {
        await _fileGateway.cancelMusicDirectorySnapshot(runId: runId);
      } catch (_) {}
    }

    final activeCompleter = _activeRunCompleter;
    if (activeCompleter != null) {
      await activeCompleter.future;
    }

    if (!_isRunning) {
      _emitProgress(
        _progress.copyWith(phase: ScanPhase.idle, activeRunId: null),
      );
    }
  }

  /// Clears background pause and schedules a follow-up scan if one was pending.
  void resumeFromBackground() {
    if (_disposed) return;
    _pauseRequested = false;
    if (_pendingFollowUp && !_isRunning) {
      final trigger = _pendingFollowUpTrigger;
      _pendingFollowUp = false;
      unawaited(triggerScan(trigger));
    }
  }

  /// Releases timers and streams cleanly.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await pauseForBackground();
    _resolveCoalescedWaiters(_progress.lastSummary);
    await _progressController.close();
  }

  // ---------------------------------------------------------------------------
  // Core Scan Execution Pipeline
  // ---------------------------------------------------------------------------

  Future<void> _startRun(ScanTrigger trigger) async {
    if (_isRunning || _disposed || _db.isClosed) {
      return;
    }

    _isRunning = true;
    final runCompleter = Completer<ScanSummary?>();
    _activeRunCompleter = runCompleter;
    final waiters = List<Completer<ScanSummary?>>.from(_coalescedWaiters);
    _coalescedWaiters.clear();

    final runId = _uuid.v4();
    _activeRunId = runId;
    _hasDirtyHint = false;

    ScanSummary? summary;
    try {
      _emitProgress(
        _progress.copyWith(
          phase: ScanPhase.waitingForLock,
          activeRunId: runId,
          inspectedCount: 0,
          parsedCount: 0,
          totalToParse: 0,
        ),
      );

      summary = await _db.runWithFsLock<ScanSummary?>(() async {
        if (_disposed || _pauseRequested || _db.isClosed) {
          return null;
        }
        return _executeLockedScanRun(runId: runId, trigger: trigger);
      });

      if (summary != null &&
          summary.completedFullEnum &&
          summary.errorsCount == 0 &&
          !_pauseRequested) {
        _lastCompletedCleanScanAtMs = summary.finishedAtMs;
      }
    } finally {
      _activeRunId = null;
      _isRunning = false;
      _activeRunCompleter = null;

      _emitProgress(
        _progress.copyWith(
          phase: ScanPhase.idle,
          activeRunId: null,
          lastSummary: summary ?? _progress.lastSummary,
        ),
      );

      if (!runCompleter.isCompleted) {
        runCompleter.complete(summary);
      }
      for (final w in waiters) {
        if (!w.isCompleted) {
          w.complete(summary);
        }
      }

      // Schedule background full-hash backfill for protected assets after scan.
      if (!_disposed && !_pauseRequested && summary != null) {
        unawaited(_fullHashQueue?.scheduleProtectedBackfill());
      }

      // Single 500 ms follow-up if pending flag was raised during execution (§3).
      if (_pendingFollowUp && !_disposed && !_pauseRequested) {
        final nextTrigger = _pendingFollowUpTrigger;
        _pendingFollowUp = false;
        _followUpTimer?.cancel();
        _followUpTimer = Timer(pendingFollowUpDelay, () {
          _followUpTimer = null;
          if (!_disposed && !_pauseRequested && !_isRunning) {
            unawaited(_startRun(nextTrigger));
          }
        });
      }
    }
  }

  Future<ScanSummary> _executeLockedScanRun({
    required String runId,
    required ScanTrigger trigger,
  }) async {
    final startedAtMs = _nowMs();
    final layout = await _getLayout();
    final identitySession = _identitySessionOverride ?? layout.identitySession;

    final issues = <_PendingScanIssue>[];
    var fileOpens = 0;
    var metadataParses = 0;
    const artworkDecodes = 0;
    var filesAdded = 0;
    var filesRebound = 0;
    var filesModified = 0;
    var filesConflicts = 0;
    var filesMissing = 0;
    var errorsCount = 0;
    var dbCommitMs = 0;

    // Step 0: Check incomplete fs_operation_journal entries (§3).
    final journalIsolatedPaths = await _loadJournalIsolatedPaths();

    // =========================================================================
    // STAGE A: Chunked 200-item Snapshot Enumeration
    // =========================================================================
    _emitProgress(
      _progress.copyWith(phase: ScanPhase.enumerating, activeRunId: runId),
    );
    final stageAStart = _nowMs();
    final snapshot = await _runStageASnapshot(
      runId: runId,
      issues: issues,
      journalIsolatedPaths: journalIsolatedPaths,
    );
    final stageAMs = math.max(0, _nowMs() - stageAStart);
    errorsCount += snapshot.errorsCount;

    // Load frozen DB state for Stage A.5 global matching.
    final oldFilesList = await _loadNonDeletedLocalFiles();
    final oldFilesById = <String, PhysicalFileRow>{
      for (final f in oldFilesList) f.fileId: f,
    };
    final activeOrCorruptByUri = <String, PhysicalFileRow>{};
    for (final f in oldFilesList) {
      if (f.status == 'active' || f.status == 'corrupt_unreadable') {
        activeOrCorruptByUri[f.sourceUri] = f;
      }
    }

    // =========================================================================
    // STAGE A.5: Global Matching (§3 Exact Algorithm)
    // =========================================================================
    _emitProgress(
      _progress.copyWith(
        phase: ScanPhase.matching,
        inspectedCount: snapshot.statInspected,
      ),
    );

    final reservedPairs = <_ReservedPair>[];
    final claimedOldIds = <String>{};
    final claimedNewUris = <String>{};
    final cueOnlyRefreshFileIds = <String>{};
    final isolatedNewUris = <String>{};
    final displacedOldIds = <String>{};

    // 1. Reserve unchanged same-path pairs (ZERO-OPEN SKIP for active & corrupt_unreadable).
    for (final entry in snapshot.audioEntries.entries) {
      final uri = entry.key;
      final newEntry = entry.value;
      final oldFile = activeOrCorruptByUri[uri];
      if (oldFile == null) continue;

      if (_isSamePathUnchanged(
        oldFile: oldFile,
        newEntry: newEntry,
        currentSession: identitySession,
      )) {
        claimedOldIds.add(oldFile.fileId);
        claimedNewUris.add(uri);
        // Check if a CUE sheet associated with this unchanged audio changed.
        if (oldFile.isCueImage) {
          final cueRel = oldFile.cueRelativePath;
          final cueSnap = cueRel != null ? snapshot.cueEntries[cueRel] : null;
          if (cueSnap == null ||
              cueSnap.fileSizeBytes != oldFile.cueSizeBytes ||
              cueSnap.mtimeNs != oldFile.cueMtimeNs) {
            cueOnlyRefreshFileIds.add(oldFile.fileId);
          }
        }
      }
    }

    // 2. Reserve Tier 1 zero-open unique continuous same-volume/same-session moves
    //    (including continuous swaps).
    final tier1OldByKey = <String, List<PhysicalFileRow>>{};
    final tier1NewByKey = <String, List<SnapshotEntry>>{};

    for (final f in oldFilesList) {
      if (claimedOldIds.contains(f.fileId)) continue;
      if (f.status != 'active' && f.status != 'corrupt_unreadable') continue;
      if (f.identitySession != null &&
          f.identitySession == identitySession &&
          f.volumeKey != null &&
          f.volumeKey!.isNotEmpty &&
          f.fsResourceId != null &&
          f.fsResourceId!.isNotEmpty &&
          f.generationId != null &&
          f.generationId!.isNotEmpty) {
        final key = '${f.volumeKey}|${f.fsResourceId}';
        tier1OldByKey
            .putIfAbsent(key, () => <PhysicalFileRow>[])
            .add(f);
      }
    }

    for (final entry in snapshot.audioEntries.values) {
      if (claimedNewUris.contains(entry.relativePath)) continue;
      if (entry.volumeKey != null &&
          entry.volumeKey!.isNotEmpty &&
          entry.fsResourceKey != null &&
          entry.fsResourceKey!.isNotEmpty &&
          entry.generationId != null &&
          entry.generationId!.isNotEmpty) {
        final key = '${entry.volumeKey}|${entry.fsResourceKey}';
        tier1NewByKey
            .putIfAbsent(key, () => <SnapshotEntry>[])
            .add(entry);
      }
    }

    for (final kv in tier1OldByKey.entries) {
      if (kv.value.length != 1) continue;
      final newCandidates = tier1NewByKey[kv.key];
      if (newCandidates == null || newCandidates.length != 1) continue;

      final oldFile = kv.value.first;
      final newEntry = newCandidates.first;
      if (oldFile.generationId == newEntry.generationId &&
          oldFile.fileSizeBytes == newEntry.fileSizeBytes &&
          oldFile.mtimeNs == newEntry.mtimeNs) {
        claimedOldIds.add(oldFile.fileId);
        claimedNewUris.add(newEntry.relativePath);
        reservedPairs.add(
          _ReservedPair(
            oldFile: oldFile,
            newEntry: newEntry,
            kind: _PairMatchKind.tier1Move,
          ),
        );
      }
    }

    // 3. Reserve verified same-path rewrites ONLY after excluding competitors:
    //    (a) identical full_content_hash (e.g. mtime-only touch)
    //    (b) verified lossless Retag ONLY when audio_digest_v1 & segments match.
    final cachedHashesByUri = <String, FileIdentityResult>{};
    final samePathModifiedUris = <String>[];
    for (final entry in snapshot.audioEntries.entries) {
      final uri = entry.key;
      if (claimedNewUris.contains(uri)) continue;
      final oldFile = activeOrCorruptByUri[uri];
      if (oldFile != null && !claimedOldIds.contains(oldFile.fileId)) {
        samePathModifiedUris.add(uri);
      }
    }

    // Precompute digest frequency across unclaimed old files to exclude competitors.
    final digestCountsInOld = <String, int>{};
    final fullHashCountsInOld = <String, int>{};
    for (final f in oldFilesList) {
      if (claimedOldIds.contains(f.fileId)) continue;
      if (f.audioDigestV1 != null && f.audioDigestV1!.isNotEmpty) {
        digestCountsInOld[f.audioDigestV1!] =
            (digestCountsInOld[f.audioDigestV1!] ?? 0) + 1;
      }
      if (f.fullContentHash != null && f.fullContentHash!.isNotEmpty) {
        fullHashCountsInOld[f.fullContentHash!] =
            (fullHashCountsInOld[f.fullContentHash!] ?? 0) + 1;
      }
    }

    for (final uri in samePathModifiedUris) {
      if (_pauseRequested || _disposed) break;
      final oldFile = activeOrCorruptByUri[uri]!;
      final newEntry = snapshot.audioEntries[uri]!;

      fileOpens++;
      final hashRes = await _fileGateway.computeHashes(
        uri,
        expected: ExpectedFileVersion(
          fileSizeBytes: newEntry.fileSizeBytes,
          mtimeNs: newEntry.mtimeNs,
        ),
        computeQuickHash: true,
        computeFullHash: true,
      );
      cachedHashesByUri[uri] = hashRes;

      if (hashRes.errorCode != PlatformErrorCode.none ||
          hashRes.fullContentHash == null) {
        // Transient read failure: isolate without classifying as conflict or new.
        errorsCount++;
        isolatedNewUris.add(uri);
        claimedOldIds.add(oldFile.fileId);
        claimedNewUris.add(uri);
        issues.add(
          _PendingScanIssue(
            issueCode: 'transient_read_error',
            relativePath: uri,
            detailMessage:
                hashRes.errorDetail ?? 'Failed to hash modified file.',
            createdAtMs: _nowMs(),
          ),
        );
        continue;
      }

      // Case 3a: Exact full_content_hash matches old file -> attribute refresh.
      if (oldFile.fullContentHash != null &&
          oldFile.fullContentHash == hashRes.fullContentHash &&
          (fullHashCountsInOld[oldFile.fullContentHash!] ?? 0) == 1) {
        claimedOldIds.add(oldFile.fileId);
        claimedNewUris.add(uri);
        reservedPairs.add(
          _ReservedPair(
            oldFile: oldFile,
            newEntry: newEntry,
            kind: _PairMatchKind.samePathHashMatch,
            quickHash: hashRes.quickContentHash,
            fullHash: hashRes.fullContentHash,
          ),
        );
        continue;
      }

      // Case 3b: Verified lossless Retag ONLY when old & new have matching
      // non-empty `audio_digest_v1`, no competitor shares that digest, and
      // CUE segments (if CUE image) remain valid/unchanged.
      final cueConsistentForRetag = !oldFile.isCueImage ||
          (oldFile.cueRelativePath != null &&
              snapshot.cueEntries.containsKey(oldFile.cueRelativePath) &&
              snapshot.cueEntries[oldFile.cueRelativePath]!.fileSizeBytes ==
                  oldFile.cueSizeBytes &&
              snapshot.cueEntries[oldFile.cueRelativePath]!.mtimeNs ==
                  oldFile.cueMtimeNs);
      if (oldFile.isLossless &&
          !oldFile.isDsd &&
          cueConsistentForRetag &&
          oldFile.audioDigestV1 != null &&
          oldFile.audioDigestV1!.isNotEmpty &&
          (digestCountsInOld[oldFile.audioDigestV1!] ?? 0) == 1) {
        metadataParses++;
        final probed = await _probeGateway.probeAudioFile(
          uri,
          computeAudioDigest: true,
        );
        if (probed.success &&
            probed.isLossless &&
            !probed.isDsd &&
            probed.audioDigestV1 != null &&
            probed.audioDigestV1 == oldFile.audioDigestV1 &&
            probed.sampleRate == oldFile.sampleRate &&
            probed.totalPcmFrames == oldFile.totalPcmFrames) {
          claimedOldIds.add(oldFile.fileId);
          claimedNewUris.add(uri);
          reservedPairs.add(
            _ReservedPair(
              oldFile: oldFile,
              newEntry: newEntry,
              kind: _PairMatchKind.samePathRetag,
              quickHash: hashRes.quickContentHash,
              fullHash: hashRes.fullContentHash,
              probed: probed,
            ),
          );
          continue;
        }
      }

      // Unverified same-path replacement: DO NOT consume newEntry or oldFile!
      // oldFile enters unpaired D as displaced; newEntry enters unpaired k.
      displacedOldIds.add(oldFile.fileId);
    }

    // 4. Collect unpaired D (confirmed gone, displaced old rows, prior
    //    missing_file / replaced_conflict, backup placeholders) and unpaired k.
    final unpairedD = <PhysicalFileRow>[];
    final confirmedGoneIds = <String>{};

    for (final f in oldFilesList) {
      if (claimedOldIds.contains(f.fileId)) continue;
      if (f.status == 'active' || f.status == 'corrupt_unreadable') {
        if (displacedOldIds.contains(f.fileId)) {
          unpairedD.add(f);
        } else if (snapshot.completedFullEnum &&
            !_isUnderInaccessible(f.sourceUri, snapshot.inaccessiblePaths) &&
            !journalIsolatedPaths.contains(f.sourceUri)) {
          // Secondary existence check before entering disappeared pool (§3).
          final check = await _fileGateway.inspectFileIdentity(f.sourceUri);
          if (!check.exists &&
              (check.errorCode == PlatformErrorCode.notFound ||
                  check.errorCode == PlatformErrorCode.none)) {
            confirmedGoneIds.add(f.fileId);
            unpairedD.add(f);
          }
        }
      } else if (f.status == 'missing_file' ||
          f.status == 'replaced_conflict') {
        unpairedD.add(f);
      }
    }

    final unpairedK = <SnapshotEntry>[
      for (final entry in snapshot.audioEntries.values)
        if (!claimedNewUris.contains(entry.relativePath) &&
            !isolatedNewUris.contains(entry.relativePath))
          entry,
    ];

    // 5. Build single-pass `hasAssets[fileId]` projection and buckets over D.
    final hasAssetsFileIds = await _loadProtectedAssetFileIds();
    final bucketsByQuick = <String, _OldFileBucket>{};
    final fallbackBySize = <int, _OldFileBucket>{};
    final sizesInD = <int>{};

    for (final oldFile in unpairedD) {
      sizesInD.add(oldFile.fileSizeBytes);
      final _OldFileBucket bucket;
      if (oldFile.quickContentHash != null &&
          oldFile.quickContentHash!.isNotEmpty &&
          oldFile.quickHashAlgo == ContentHashing.quickHashAlgorithm) {
        final key =
            '${oldFile.fileSizeBytes}|${oldFile.quickHashAlgo}|${oldFile.quickContentHash}';
        bucket = bucketsByQuick.putIfAbsent(key, () => _OldFileBucket(key));
      } else {
        bucket = fallbackBySize.putIfAbsent(
          oldFile.fileSizeBytes,
          () => _OldFileBucket('fb|${oldFile.fileSizeBytes}'),
        );
      }

      if (oldFile.fullContentHash != null &&
          oldFile.fullContentHash!.isNotEmpty) {
        bucket.byFull
            .putIfAbsent(oldFile.fullContentHash!, () => <String>[])
            .add(oldFile.fileId);
      } else {
        bucket.unknown.add(oldFile.fileId);
      }
    }

    for (final b in bucketsByQuick.values) {
      b.freeze(hasAssetsFileIds);
    }
    for (final f in fallbackBySize.values) {
      f.freeze(hasAssetsFileIds);
    }

    // 6. Match remaining new files `n` in `k` against buckets + fallback[size].
    final newByFull = <String, _NewFullHashGroup>{};
    final classifiedNewCandidates = <_VerifiedNewCandidate>[];
    final emittedUnknownGroupKeys = <String>{};

    for (final newEntry in unpairedK) {
      if (_pauseRequested || _disposed) break;
      final size = newEntry.fileSizeBytes;
      if (!sizesInD.contains(size)) {
        classifiedNewCandidates.add(_VerifiedNewCandidate(entry: newEntry));
        continue;
      }

      // Reuse already computed hash if available from step 3.
      var hashRes = cachedHashesByUri[newEntry.relativePath];
      if (hashRes == null || hashRes.quickContentHash == null) {
        fileOpens++;
        hashRes = await _fileGateway.computeHashes(
          newEntry.relativePath,
          expected: ExpectedFileVersion(
            fileSizeBytes: newEntry.fileSizeBytes,
            mtimeNs: newEntry.mtimeNs,
          ),
          computeQuickHash: true,
          computeFullHash: false,
        );
        cachedHashesByUri[newEntry.relativePath] = hashRes;
      }

      if (hashRes.errorCode != PlatformErrorCode.none ||
          hashRes.quickContentHash == null) {
        // Unreadable quick hash -> suspend/isolate affected item, never guess.
        errorsCount++;
        isolatedNewUris.add(newEntry.relativePath);
        issues.add(
          _PendingScanIssue(
            issueCode: 'quick_hash_read_failed',
            relativePath: newEntry.relativePath,
            detailMessage:
                hashRes.errorDetail ?? 'Unable to compute 4pt_192k_v1 quick hash.',
            createdAtMs: _nowMs(),
          ),
        );
        continue;
      }

      final qHash = hashRes.quickContentHash!;
      final qKey = '$size|${ContentHashing.quickHashAlgorithm}|$qHash';
      final b = bucketsByQuick[qKey];
      final f = fallbackBySize[size];

      final hasKnown = (b?.hasKnown ?? false) || (f?.hasKnown ?? false);
      final hasUnknown = (b?.hasUnknown ?? false) || (f?.hasUnknown ?? false);

      if (hasKnown) {
        if (hashRes.fullContentHash == null) {
          fileOpens++;
          hashRes = await _fileGateway.computeHashes(
            newEntry.relativePath,
            expected: ExpectedFileVersion(
              fileSizeBytes: newEntry.fileSizeBytes,
              mtimeNs: newEntry.mtimeNs,
            ),
            computeQuickHash: false,
            computeFullHash: true,
          );
          cachedHashesByUri[newEntry.relativePath] = hashRes;
        }

        if (hashRes.errorCode != PlatformErrorCode.none ||
            hashRes.fullContentHash == null) {
          errorsCount++;
          isolatedNewUris.add(newEntry.relativePath);
          issues.add(
            _PendingScanIssue(
              issueCode: 'full_hash_read_failed',
              relativePath: newEntry.relativePath,
              detailMessage:
                  hashRes.errorDetail ?? 'Unable to compute full SHA-256 hash.',
              createdAtMs: _nowMs(),
            ),
          );
          continue;
        }

        final fullHash = hashRes.fullContentHash!;
        final fullKey = '$size|$fullHash';
        final group = newByFull.putIfAbsent(
          fullKey,
          () => _NewFullHashGroup(
            sizeBytes: size,
            fullHash: fullHash,
            quickBucket: b,
            fallbackBucket: f,
          ),
        );
        group.items.add(
          _VerifiedNewCandidate(
            entry: newEntry,
            quickHash: qHash,
            fullHash: fullHash,
          ),
        );
      } else if (hasUnknown) {
        // Only unknown-evidence old files match: isolate and emit shared group
        // references once without guessing!
        filesConflicts++;
        isolatedNewUris.add(newEntry.relativePath);
        final refs = <String>[
          if (b?.unknownGroupKey != null) b!.unknownGroupKey!,
          if (f?.unknownGroupKey != null) f!.unknownGroupKey!,
        ];
        final isProtected = (b?.isProtected ?? false) || (f?.isProtected ?? false);
        final combinedKey = refs.join('+');
        if (emittedUnknownGroupKeys.add(combinedKey)) {
          issues.add(
            _PendingScanIssue(
              groupKey: combinedKey,
              issueCode: 'ambiguous_missing_full_hash_group',
              relativePath: newEntry.relativePath,
              detailMessage: jsonEncode(<String, Object?>{
                'refs': refs,
                'protected': isProtected,
                'b_unknown_count': b?.unknown.length ?? 0,
                'f_unknown_count': f?.unknown.length ?? 0,
              }),
              createdAtMs: _nowMs(),
            ),
          );
        }
        issues.add(
          _PendingScanIssue(
            groupKey: combinedKey,
            issueCode: 'ambiguous_new_candidate_ref',
            relativePath: newEntry.relativePath,
            detailMessage: 'Refers to shared ambiguous group $combinedKey '
                '(protected=$isProtected).',
            createdAtMs: _nowMs(),
          ),
        );
      } else {
        classifiedNewCandidates.add(
          _VerifiedNewCandidate(
            entry: newEntry,
            quickHash: qHash,
          ),
        );
      }
    }

    // 7. Resolve each `(size, h)` group `g` in `newByFull` (§3 exact counts).
    for (final g in newByFull.values) {
      final bKnown = g.quickBucket?.byFull[g.fullHash];
      final fKnown = g.fallbackBucket?.byFull[g.fullHash];
      final knownCount = (bKnown?.length ?? 0) + (fKnown?.length ?? 0);
      final unknownCount = (g.quickBucket?.unknown.length ?? 0) +
          (g.fallbackBucket?.unknown.length ?? 0);

      if (knownCount == 1 &&
          g.items.length == 1 &&
          unknownCount == 0 &&
          !g.hasReadFailure) {
        final matchedOldId =
            (bKnown != null && bKnown.isNotEmpty) ? bKnown.first : fKnown!.first;
        final oldFile = oldFilesById[matchedOldId]!;
        final cand = g.items.first;
        reservedPairs.add(
          _ReservedPair(
            oldFile: oldFile,
            newEntry: cand.entry,
            kind: _PairMatchKind.contentRebind,
            quickHash: cand.quickHash,
            fullHash: cand.fullHash,
          ),
        );
      } else if (knownCount + unknownCount > 0) {
        // Ambiguity isolation into scan_issues (§3): never guess!
        filesConflicts += g.items.length;
        final groupRefs = <String>[
          if (g.quickBucket?.knownGroupKeys[g.fullHash] != null)
            g.quickBucket!.knownGroupKeys[g.fullHash]!,
          if (g.fallbackBucket?.knownGroupKeys[g.fullHash] != null)
            g.fallbackBucket!.knownGroupKeys[g.fullHash]!,
          if (g.quickBucket?.unknownGroupKey != null)
            g.quickBucket!.unknownGroupKey!,
          if (g.fallbackBucket?.unknownGroupKey != null)
            g.fallbackBucket!.unknownGroupKey!,
        ];
        final isProtected = (g.quickBucket?.isProtected ?? false) ||
            (g.fallbackBucket?.isProtected ?? false);
        final groupKey = groupRefs.isNotEmpty
            ? groupRefs.join('+')
            : 'amb_${g.fullHash.substring(0, 16)}';

        issues.add(
          _PendingScanIssue(
            groupKey: groupKey,
            issueCode: 'ambiguous_content_match',
            relativePath: g.items.first.entry.relativePath,
            detailMessage: jsonEncode(<String, Object?>{
              'size': g.sizeBytes,
              'full_hash': g.fullHash,
              'known_count': knownCount,
              'unknown_count': unknownCount,
              'new_count': g.items.length,
              'protected': isProtected,
              'refs': groupRefs,
              'paths': g.items.map((e) => e.entry.relativePath).toList(),
            }),
            createdAtMs: _nowMs(),
          ),
        );
        for (final item in g.items) {
          isolatedNewUris.add(item.entry.relativePath);
        }
      } else {
        classifiedNewCandidates.addAll(g.items);
      }
    }

    // Track paired old IDs so remaining displaced old rows stay replaced_conflict.
    final pairedOldIds = <String>{for (final p in reservedPairs) p.oldFile.fileId};
    final unpairedDisplacedOldIds = displacedOldIds.difference(pairedOldIds);

    // =========================================================================
    // STAGE A.5 ATOMIC SWAP-CYCLE & DEPENDENCY-GROUP COMMIT
    // =========================================================================
    final commitSwStart1 = _nowMs();
    final placeholderRebindPairs = <_ReservedPair>[];
    final nonPlaceholderPairs = <_ReservedPair>[];

    final restoreAnchorAlbumIds = await _loadRestoreAnchorAlbumIds();
    final fileToNativeAlbumIds = await _loadFileNativeAlbumIds();

    for (final pair in reservedPairs) {
      final albumsForFile = fileToNativeAlbumIds[pair.oldFile.fileId];
      final isPlaceholder = pair.oldFile.status == 'missing_file' &&
          albumsForFile != null &&
          albumsForFile.any(restoreAnchorAlbumIds.contains);
      if (isPlaceholder) {
        placeholderRebindPairs.add(pair);
      } else {
        nonPlaceholderPairs.add(pair);
      }
    }

    // Commit non-placeholder rebinds/retags & displaced conflict releases in
    // atomic connected-path dependency groups (handling swap cycles a <-> b!).
    final committedRebindCounts = await _commitSwapAwareRebindGroups(
      pairs: nonPlaceholderPairs,
      unpairedDisplacedOldIds: unpairedDisplacedOldIds,
      oldFilesById: oldFilesById,
      identitySession: identitySession,
      issues: issues,
    );
    filesRebound += committedRebindCounts.rebound;
    filesModified += committedRebindCounts.modified;
    filesConflicts += committedRebindCounts.conflicts;
    dbCommitMs += math.max(0, _nowMs() - commitSwStart1);

    // =========================================================================
    // STAGE B: Read-Only Probing, Multi-Disc, CUE, Rules, Categories, Lyrics,
    //          Aux, Search, Signatures, and §8 Placeholder Promotion
    // =========================================================================
    final stageBStart = _nowMs();

    // Parse all discovered CUE sheets in snapshot (read-only).
    final parsedCueBundles = await _parseSnapshotCueSheets(
      layout: layout,
      cueEntries: snapshot.cueEntries,
      issues: issues,
    );
    final cueBundleByAudioPath = <String, _ParsedCueBundle>{};
    for (final bundle in parsedCueBundles.values) {
      for (final fileEntry in bundle.sheet.files) {
        cueBundleByAudioPath[fileEntry.resolvedRelPath] = bundle;
      }
    }

    // Build Stage B probing queue: new files + backup placeholder files that
    // need full metadata probing for atomic promotion.
    final probeTargets = <_VerifiedNewCandidate>[
      ...classifiedNewCandidates,
      for (final pair in placeholderRebindPairs)
        _VerifiedNewCandidate(
          entry: pair.newEntry,
          quickHash: pair.quickHash,
          fullHash: pair.fullHash,
          probed: pair.probed,
        ),
    ];

    final placeholderPairByUri = <String, _ReservedPair>{
      for (final pair in placeholderRebindPairs) pair.newEntry.relativePath: pair,
    };

    _emitProgress(
      _progress.copyWith(
        phase: ScanPhase.parsing,
        parsedCount: 0,
        totalToParse: probeTargets.length,
      ),
    );

    final probedWorks = await _probeBatchWithConcurrency(
      targets: probeTargets,
      placeholderPairByUri: placeholderPairByUri,
      issues: issues,
      onFileOpened: () => fileOpens++,
      onMetadataParsed: () => metadataParses++,
      onProgress: (done) {
        _emitProgress(
          _progress.copyWith(
            phase: ScanPhase.parsing,
            parsedCount: done,
            totalToParse: probeTargets.length,
          ),
        );
      },
    );

    // Compute P3 B native multi-disc album groupings for all successfully
    // probed non-CUE audio files.
    final normalWorks = probedWorks
        .where(
          (w) =>
              !w.isTransientError &&
              !cueBundleByAudioPath.containsKey(w.entry.relativePath),
        )
        .toList(growable: false);
    final multiDiscGroups = _computeP3bMultiDiscGroupings(normalWorks);

    final stageBMs = math.max(0, _nowMs() - stageBStart);

    // Commit Stage B results in ~50-item batches (keeping CUE images and
    // placeholder groups atomic).
    final commitSwStart2 = _nowMs();
    final affectedAlbumIds = <String>{};

    // 1. Commit normal & placeholder-promoted works in bounded batches.
    for (var i = 0; i < probedWorks.length; i += commitBatchSize) {
      if (_pauseRequested || _disposed) break;
      final end = math.min(i + commitBatchSize, probedWorks.length);
      final batch = probedWorks.sublist(i, end);

      final batchRes = await _commitProbedBatch(
        batch: batch,
        multiDiscGroups: multiDiscGroups,
        cueBundleByAudioPath: cueBundleByAudioPath,
        snapshot: snapshot,
        identitySession: identitySession,
        issues: issues,
        affectedAlbumIds: affectedAlbumIds,
      );
      filesAdded += batchRes.added;
      filesRebound += batchRes.promoted;
      errorsCount += batchRes.errors;
    }

    // 2. Refresh CUE-only changed files (audio unchanged, CUE sheet edited).
    if (cueOnlyRefreshFileIds.isNotEmpty && !_pauseRequested && !_disposed) {
      await _refreshCueOnlyFiles(
        fileIds: cueOnlyRefreshFileIds,
        oldFilesById: oldFilesById,
        cueBundleByAudioPath: cueBundleByAudioPath,
        affectedAlbumIds: affectedAlbumIds,
        issues: issues,
      );
      filesModified += cueOnlyRefreshFileIds.length;
    }

    // 3. Refresh auto external lyrics & album_aux_files for active albums/tracks.
    if (!_pauseRequested && !_disposed) {
      await _syncAuxFilesAndAutoLyrics(
        snapshot: snapshot,
        affectedAlbumIds: affectedAlbumIds,
      );
    }

    // 4. Promote complete pending_album_favorites (§8).
    if (!_pauseRequested && !_disposed) {
      await _promoteEligiblePendingAlbumFavorites(
        affectedAlbumIds: affectedAlbumIds,
      );
    }

    // =========================================================================
    // STAGE C: Confirmed-Gone Missing Files, Custom Folder Sync, Signatures,
    //          Search Docs & scan_runs Telemetry
    // =========================================================================
    _emitProgress(_progress.copyWith(phase: ScanPhase.finalizing));

    // Only mark confirmed-gone files missing_file when completedFullEnum == true,
    // NEVER overwriting replaced_conflict!
    final unrecoveredGoneIds = confirmedGoneIds.difference(pairedOldIds);
    if (snapshot.completedFullEnum &&
        unrecoveredGoneIds.isNotEmpty &&
        !_pauseRequested &&
        !_disposed) {
      final markedMissing = await _markFilesMissing(
        fileIds: unrecoveredGoneIds,
        affectedAlbumIds: affectedAlbumIds,
      );
      filesMissing += markedMissing;
    }

    // Sync custom_folder albums recursively (marking missing folder `missing_folder`).
    if (!_pauseRequested && !_disposed) {
      await _syncCustomFolderAlbums(
        snapshot: snapshot,
        affectedAlbumIds: affectedAlbumIds,
      );
    }

    // Recompute badge_flags, content_size_sig, content_full_sig, and search_docs_meta
    // for all affected albums.
    if (affectedAlbumIds.isNotEmpty && !_db.isClosed) {
      await _refreshAlbumDerivedState(affectedAlbumIds);
    }

    dbCommitMs += math.max(0, _nowMs() - commitSwStart2);
    final finishedAtMs = _nowMs();

    final summary = ScanSummary(
      scanRunId: runId,
      trigger: trigger,
      completedFullEnum: snapshot.completedFullEnum && !_pauseRequested,
      filesAdded: filesAdded,
      filesRebound: filesRebound,
      filesModified: filesModified,
      filesConflicts: filesConflicts,
      filesMissing: filesMissing,
      errorsCount: errorsCount,
      stageAMs: stageAMs,
      stageBMs: stageBMs,
      dbCommitMs: dbCommitMs,
      finishedAtMs: finishedAtMs,
      startedAtMs: startedAtMs,
      statInspected: snapshot.statInspected,
      fileOpens: fileOpens,
      metadataParses: metadataParses,
      artworkDecodes: artworkDecodes,
    );

    // Persist scan_runs FIRST, then scan_issues (respecting FK scan_run_id).
    if (!_db.isClosed) {
      await _persistScanRunAndIssues(summary: summary, issues: issues);
    }

    return summary;
  }

  // ---------------------------------------------------------------------------
  // Stage A Helpers
  // ---------------------------------------------------------------------------

  Future<_StageASnapshot> _runStageASnapshot({
    required String runId,
    required List<_PendingScanIssue> issues,
    required Set<String> journalIsolatedPaths,
  }) async {
    final audioEntries = <String, SnapshotEntry>{};
    final cueEntries = <String, SnapshotEntry>{};
    final lyricEntries = <String, SnapshotEntry>{};
    final ripLogEntries = <String, SnapshotEntry>{};
    final coverEntries = <String, SnapshotEntry>{};
    final directories = <String>{};
    final inaccessiblePaths = <String>{};
    var statInspected = 0;
    var errorsCount = 0;
    var completedFullEnum = false;

    final doneCompleter = Completer<void>();
    late final StreamSubscription<SnapshotChunk> sub;
    sub = _fileGateway.snapshotChunks.listen(
      (chunk) async {
        if (chunk.runId != runId) return;
        try {
          for (final entry in chunk.entries) {
            statInspected++;
            if (entry.kind == SnapshotEntryKind.inaccessible) {
              errorsCount++;
              final normInacc =
                  SafePathNormalizer.tryNormalize(entry.relativePath, allowRoot: true) ??
                      entry.relativePath;
              inaccessiblePaths.add(normInacc);
              issues.add(
                _PendingScanIssue(
                  issueCode: entry.errorCode?.name ?? 'inaccessible',
                  relativePath: normInacc,
                  detailMessage: entry.errorDetail ?? 'Inaccessible entry.',
                  createdAtMs: _nowMs(),
                ),
              );
              continue;
            }

            final parsedPath = _tryParseEntryPath(entry);
            if (parsedPath == null) {
              errorsCount++;
              issues.add(
                _PendingScanIssue(
                  issueCode: 'invalid_relative_path',
                  relativePath: entry.relativePath,
                  detailMessage: 'Rejected unsafe relative path during Stage A.',
                  createdAtMs: _nowMs(),
                ),
              );
              continue;
            }

            final normRel = parsedPath.normalizedPath;
            if (journalIsolatedPaths.contains(normRel)) {
              continue;
            }

            final normalizedEntry = SnapshotEntry(
              kind: _resolveEffectiveEntryKind(entry, normRel),
              relativePath: normRel,
              pathSpelling: entry.pathSpelling ?? parsedPath.rawSpelling,
              fileSizeBytes: entry.fileSizeBytes,
              mtimeNs: entry.mtimeNs,
              volumeKey: entry.volumeKey,
              fsResourceKey: entry.fsResourceKey,
              documentId: entry.documentId,
              generationId: entry.generationId,
              fileProtection: entry.fileProtection,
              errorCode: entry.errorCode,
              errorDetail: entry.errorDetail,
            );

            switch (normalizedEntry.kind) {
              case SnapshotEntryKind.directory:
                directories.add(normRel);
              case SnapshotEntryKind.audioFile:
                audioEntries[normRel] = normalizedEntry;
              case SnapshotEntryKind.cueSheet:
                cueEntries[normRel] = normalizedEntry;
              case SnapshotEntryKind.lyricFile:
                lyricEntries[normRel] = normalizedEntry;
              case SnapshotEntryKind.ripLog:
                ripLogEntries[normRel] = normalizedEntry;
              case SnapshotEntryKind.coverImage:
                coverEntries[normRel] = normalizedEntry;
              case SnapshotEntryKind.otherFile:
              case SnapshotEntryKind.inaccessible:
                break;
            }
          }

          _emitProgress(
            _progress.copyWith(
              phase: ScanPhase.enumerating,
              inspectedCount: statInspected,
            ),
          );

          if (!chunk.isLast) {
            await _fileGateway.ackSnapshotChunk(
              runId: runId,
              chunkSeq: chunk.chunkSeq,
            );
          } else {
            completedFullEnum = chunk.completedFullEnum;
            if (chunk.errorMessage != null && chunk.errorMessage!.isNotEmpty) {
              errorsCount++;
            }
            if (!doneCompleter.isCompleted) {
              doneCompleter.complete();
            }
          }
        } catch (e) {
          errorsCount++;
          if (!doneCompleter.isCompleted) {
            doneCompleter.complete();
          }
        }
      },
      onError: (_) {
        errorsCount++;
        if (!doneCompleter.isCompleted) {
          doneCompleter.complete();
        }
      },
    );

    try {
      final startRes = await _fileGateway.startMusicDirectorySnapshot(
        runId: runId,
        chunkSize: snapshotChunkSize,
      );
      if (!startRes.success) {
        errorsCount++;
        issues.add(
          _PendingScanIssue(
            issueCode: startRes.errorCode.name,
            relativePath: '',
            detailMessage:
                startRes.detail ?? 'Failed to start Stage A directory snapshot.',
            createdAtMs: _nowMs(),
          ),
        );
      } else {
        await doneCompleter.future;
      }
    } finally {
      await sub.cancel();
    }

    return _StageASnapshot(
      completedFullEnum: completedFullEnum,
      audioEntries: audioEntries,
      cueEntries: cueEntries,
      lyricEntries: lyricEntries,
      ripLogEntries: ripLogEntries,
      coverEntries: coverEntries,
      directories: directories,
      inaccessiblePaths: inaccessiblePaths,
      statInspected: statInspected,
      errorsCount: errorsCount,
    );
  }

  NormalizedRelativePath? _tryParseEntryPath(SnapshotEntry entry) {
    try {
      return SafePathNormalizer.parse(
        entry.relativePath,
        allowRoot: entry.kind == SnapshotEntryKind.directory,
      );
    } on SafePathException {
      return null;
    }
  }

  SnapshotEntryKind _resolveEffectiveEntryKind(
    SnapshotEntry entry,
    String normRel,
  ) {
    if (entry.kind == SnapshotEntryKind.directory ||
        entry.kind == SnapshotEntryKind.inaccessible) {
      return entry.kind;
    }
    final ext = SafePathNormalizer.fileExtension(normRel);
    if (kSupportedAudioExtensions.contains(ext)) {
      return SnapshotEntryKind.audioFile;
    }
    if (ext == '.cue') {
      return SnapshotEntryKind.cueSheet;
    }
    if (_kLyricFileExtensions.contains(ext)) {
      return SnapshotEntryKind.lyricFile;
    }
    if (ext == '.log') {
      return SnapshotEntryKind.ripLog;
    }
    if (_kCoverImageExtensions.contains(ext)) {
      return SnapshotEntryKind.coverImage;
    }
    return entry.kind;
  }

  bool _isSamePathUnchanged({
    required PhysicalFileRow oldFile,
    required SnapshotEntry newEntry,
    required String currentSession,
  }) {
    if (oldFile.fileSizeBytes != newEntry.fileSizeBytes ||
        oldFile.mtimeNs != newEntry.mtimeNs) {
      return false;
    }
    // Check APFS session identity & generation if available on both sides.
    final sameSession = oldFile.identitySession != null &&
        oldFile.identitySession == currentSession;
    if (sameSession) {
      if (oldFile.volumeKey != null &&
          newEntry.volumeKey != null &&
          oldFile.volumeKey != newEntry.volumeKey) {
        return false;
      }
      if (oldFile.fsResourceId != null &&
          newEntry.fsResourceKey != null &&
          oldFile.fsResourceId != newEntry.fsResourceKey) {
        return false;
      }
      if (oldFile.generationId != null &&
          newEntry.generationId != null &&
          oldFile.generationId != newEntry.generationId) {
        return false;
      }
    }
    return true;
  }

  bool _isUnderInaccessible(String relPath, Set<String> inaccessiblePaths) {
    if (inaccessiblePaths.isEmpty) return false;
    if (inaccessiblePaths.contains('') || inaccessiblePaths.contains(relPath)) {
      return true;
    }
    for (final inacc in inaccessiblePaths) {
      if (inacc.isNotEmpty && relPath.startsWith('$inacc/')) {
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Stage A.5 Atomic Swap-Cycle & Dependency-Group Commit (§3)
  // ---------------------------------------------------------------------------

  Future<({int rebound, int modified, int conflicts})>
      _commitSwapAwareRebindGroups({
    required List<_ReservedPair> pairs,
    required Set<String> unpairedDisplacedOldIds,
    required Map<String, PhysicalFileRow> oldFilesById,
    required String identitySession,
    required List<_PendingScanIssue> issues,
  }) async {
    var rebound = 0;
    var modified = 0;
    var conflicts = 0;

    if (pairs.isEmpty && unpairedDisplacedOldIds.isEmpty) {
      return (rebound: 0, modified: 0, conflicts: 0);
    }

    // Build connected path dependency groups (handles swap cycles a <-> b and
    // chains X: a -> b, Y: -> a atomically in one transaction per component).
    final pairByOldId = <String, _ReservedPair>{
      for (final p in pairs) p.oldFile.fileId: p,
    };
    final activeByUri = <String, String>{};
    for (final f in oldFilesById.values) {
      if (f.status == 'active' || f.status == 'corrupt_unreadable') {
        activeByUri[f.sourceUri] = f.fileId;
      }
    }

    final adj = <String, Set<String>>{};
    void connect(String a, String b) {
      adj.putIfAbsent(a, () => <String>{}).add(b);
      adj.putIfAbsent(b, () => <String>{}).add(a);
    }

    final allNodes = <String>{...pairByOldId.keys, ...unpairedDisplacedOldIds};
    for (final p in pairs) {
      final dstOwnerId = activeByUri[p.newEntry.relativePath];
      if (dstOwnerId != null && dstOwnerId != p.oldFile.fileId) {
        allNodes.add(dstOwnerId);
        connect(p.oldFile.fileId, dstOwnerId);
      }
    }

    final visited = <String>{};
    final components = <List<String>>[];
    for (final node in allNodes) {
      if (!visited.add(node)) continue;
      final comp = <String>[];
      final queue = Queue<String>()..add(node);
      while (queue.isNotEmpty) {
        final cur = queue.removeFirst();
        comp.add(cur);
        for (final nb in adj[cur] ?? const <String>{}) {
          if (visited.add(nb)) {
            queue.add(nb);
          }
        }
      }
      components.add(comp);
    }

    final nowMs = _nowMs();

    for (final comp in components) {
      final compPairs = <_ReservedPair>[
        for (final id in comp)
          if (pairByOldId.containsKey(id)) pairByOldId[id]!,
      ];
      final compDisplacedIds = <String>[
        for (final id in comp)
          if (!pairByOldId.containsKey(id) &&
              (unpairedDisplacedOldIds.contains(id) ||
                  compPairs.any(
                    (p) => oldFilesById[id]?.sourceUri == p.newEntry.relativePath,
                  )))
            id,
      ];

      try {
        await _db.runWriteTransaction<void>(
          (tx) async {
            // 1. Re-verify revisions of all participating old files inside tx.
            for (final id in comp) {
              final expectedOld = oldFilesById[id];
              if (expectedOld == null) continue;
              final curRows = await tx.select(
                'SELECT revision FROM physical_files WHERE file_id = ?;',
                <Object?>[id],
              );
              if (curRows.isEmpty ||
                  (curRows.first['revision'] as int?) != expectedOld.revision) {
                throw StateError(
                  'Concurrent revision mismatch on file $id during swap commit.',
                );
              }
            }

            // 2. Release unique active URI keys via temporary `replaced_conflict`
            //    status for every moving/swapping/displaced active row (§3).
            final idsToReleaseKey = <String>{
              ...compDisplacedIds,
              for (final p in compPairs)
                if (p.oldFile.status == 'active' ||
                    p.oldFile.status == 'corrupt_unreadable')
                  p.oldFile.fileId,
            };

            for (final fid in idsToReleaseKey) {
              await tx.update(
                '''
UPDATE physical_files
SET status = 'replaced_conflict',
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ?;''',
                <Object?>[nowMs, fid],
              );
            }

            // 3. Apply all verified paired updates cleanly with freed unique keys.
            for (final pair in compPairs) {
              final old = pair.oldFile;
              final entry = pair.newEntry;
              final nextStatus =
                  old.codec == 'unreadable' ? 'corrupt_unreadable' : 'active';

              final newQuickHash = pair.quickHash ?? old.quickContentHash;
              final newFullHash = pair.fullHash ?? old.fullContentHash;

              await tx.update(
                '''
UPDATE physical_files
SET source_uri = ?,
    path_spelling = ?,
    file_size_bytes = ?,
    mtime_ns = ?,
    revision = revision + 1,
    volume_key = ?,
    identity_session = ?,
    fs_resource_id = ?,
    document_id = ?,
    generation_id = ?,
    file_protection = ?,
    quick_content_hash = ?,
    full_content_hash = ?,
    artwork_sha256 = COALESCE(?, artwork_sha256),
    status = ?,
    updated_at_ms = ?
WHERE file_id = ?;''',
                <Object?>[
                  entry.relativePath,
                  entry.pathSpelling,
                  entry.fileSizeBytes,
                  entry.mtimeNs,
                  entry.volumeKey,
                  identitySession,
                  entry.fsResourceKey,
                  entry.documentId,
                  entry.generationId,
                  entry.fileProtection,
                  newQuickHash,
                  newFullHash,
                  pair.probed?.artworkSha256,
                  nextStatus,
                  nowMs,
                  old.fileId,
                ],
              );

              // If this was a verified Retag, refresh track metadata and
              // invalidate album content signatures.
              if (pair.kind == _PairMatchKind.samePathRetag &&
                  pair.probed != null) {
                final pr = pair.probed!;
                await tx.update(
                  '''
UPDATE tracks
SET title_raw = COALESCE(NULLIF(?, ''), title_raw),
    artist_raw = COALESCE(?, artist_raw),
    album_raw = COALESCE(?, album_raw),
    album_artist_raw = COALESCE(?, album_artist_raw),
    composer_raw = COALESCE(?, composer_raw),
    genre_raw = COALESCE(?, genre_raw),
    year = COALESCE(?, year),
    disc_number = COALESCE(?, disc_number),
    disc_total = COALESCE(?, disc_total),
    track_number = COALESCE(?, track_number),
    track_total = COALESCE(?, track_total),
    artwork_sha256 = COALESCE(?, artwork_sha256),
    has_embedded_lyrics = ?,
    raw_tags_json = COALESCE(?, raw_tags_json),
    updated_at_ms = ?
WHERE file_id = ? AND is_cue_track = 0;''',
                  <Object?>[
                    pr.title,
                    pr.artist,
                    pr.album,
                    pr.albumArtist,
                    pr.composer,
                    pr.genre,
                    pr.year,
                    pr.discNumber,
                    pr.discTotal,
                    pr.trackNumber,
                    pr.trackTotal,
                    pr.artworkSha256,
                    (pr.embeddedLyrics != null &&
                            pr.embeddedLyrics!.trim().isNotEmpty)
                        ? 1
                        : 0,
                    pr.rawTagsJson,
                    nowMs,
                    old.fileId,
                  ],
                );
                await tx.update(
                  '''
UPDATE albums
SET content_size_sig = NULL,
    content_full_sig = NULL,
    updated_at_ms = ?
WHERE album_id IN (
  SELECT DISTINCT native_album_id FROM tracks WHERE file_id = ?
);''',
                  <Object?>[nowMs, old.fileId],
                );
                tx.markTablesChanged(const <String>['tracks', 'albums']);
              }

              // Re-sync search_docs_meta for rebound tracks whose file returned active.
              if (nextStatus == 'active') {
                await _syncSearchDocsForFileTracksTx(tx, old.fileId);
              }
            }

            // Remove search_docs_meta for displaced unrecovered conflict files.
            for (final fid in compDisplacedIds) {
              await _deleteTrackSearchDocsForFileTx(tx, fid);
            }

            tx.markTablesChanged(
              const <String>['physical_files', 'search_docs_meta'],
            );
          },
          fullSync: true,
        );

        for (final pair in compPairs) {
          if (pair.kind == _PairMatchKind.samePathRetag ||
              pair.kind == _PairMatchKind.samePathHashMatch) {
            modified++;
          } else {
            rebound++;
          }
        }
        conflicts += compDisplacedIds.length;
      } catch (e) {
        // Defer whole group cleanly on conflict/revision mismatch (§3).
        conflicts += comp.length;
        issues.add(
          _PendingScanIssue(
            issueCode: 'dependency_group_commit_deferred',
            relativePath: compPairs.isNotEmpty
                ? compPairs.first.newEntry.relativePath
                : (oldFilesById[comp.first]?.sourceUri ?? ''),
            detailMessage: 'Deferred dependency group commit: $e',
            createdAtMs: _nowMs(),
          ),
        );
      }
    }

    return (rebound: rebound, modified: modified, conflicts: conflicts);
  }

  // ---------------------------------------------------------------------------
  // Stage B: Probing (Concurrency 2, Throttled to 1 While Playing, Yield / 5)
  // ---------------------------------------------------------------------------

  Future<List<_ProbedAudioWork>> _probeBatchWithConcurrency({
    required List<_VerifiedNewCandidate> targets,
    required Map<String, _ReservedPair> placeholderPairByUri,
    required List<_PendingScanIssue> issues,
    required void Function() onFileOpened,
    required void Function() onMetadataParsed,
    required void Function(int parsedCount) onProgress,
  }) async {
    if (targets.isEmpty) return const <_ProbedAudioWork>[];

    final results = <_ProbedAudioWork>[];
    var nextIdx = 0;
    var completedCount = 0;
    var inFlight = 0;

    final allDone = Completer<void>();

    void scheduleMore() {
      if (_pauseRequested || _disposed) {
        if (inFlight == 0 && !allDone.isCompleted) {
          allDone.complete();
        }
        return;
      }

      // Concurrency 2 by default, throttled to 1 while playing (§3).
      final maxConcurrency = _isPlayingProvider() ? 1 : 2;
      while (inFlight < maxConcurrency && nextIdx < targets.length) {
        final target = targets[nextIdx++];
        inFlight++;
        unawaited(() async {
          try {
            final work = await _probeSingleTarget(
              target: target,
              placeholderPair: placeholderPairByUri[target.entry.relativePath],
              issues: issues,
              onFileOpened: onFileOpened,
              onMetadataParsed: onMetadataParsed,
            );
            if (work != null) {
              results.add(work);
            }
          } finally {
            completedCount++;
            inFlight--;
            onProgress(completedCount);
            // Yield cooperatively every 5 tracks (§3).
            if (completedCount % 5 == 0) {
              await Future<void>.delayed(Duration.zero);
            }
            if ((nextIdx >= targets.length || _pauseRequested || _disposed) &&
                inFlight == 0) {
              if (!allDone.isCompleted) {
                allDone.complete();
              }
            } else {
              scheduleMore();
            }
          }
        }());
      }
    }

    scheduleMore();
    await allDone.future;
    return results;
  }

  Future<_ProbedAudioWork?> _probeSingleTarget({
    required _VerifiedNewCandidate target,
    required _ReservedPair? placeholderPair,
    required List<_PendingScanIssue> issues,
    required void Function() onFileOpened,
    required void Function() onMetadataParsed,
  }) async {
    final entry = target.entry;
    var quickHash = target.quickHash;
    var fullHash = target.fullHash;

    if (quickHash == null) {
      onFileOpened();
      final hashRes = await _fileGateway.computeHashes(
        entry.relativePath,
        expected: ExpectedFileVersion(
          fileSizeBytes: entry.fileSizeBytes,
          mtimeNs: entry.mtimeNs,
        ),
        computeQuickHash: true,
        computeFullHash: entry.fileSizeBytes <=
            ContentHashing.quickHashThresholdBytes,
      );
      if (_isTransientErrorCode(hashRes.errorCode)) {
        issues.add(
          _PendingScanIssue(
            issueCode: hashRes.errorCode.name,
            relativePath: entry.relativePath,
            detailMessage:
                hashRes.errorDetail ?? 'Transient error reading file.',
            createdAtMs: _nowMs(),
          ),
        );
        return _ProbedAudioWork(
          entry: entry,
          probed: ProbedTrackMetadata.unreadable(
            errorCode: hashRes.errorCode,
            description: hashRes.errorDetail,
          ),
          isTransientError: true,
        );
      }
      quickHash = hashRes.quickContentHash;
      fullHash ??= hashRes.fullContentHash;
    }

    onMetadataParsed();
    final probed = target.probed ??
        await _probeGateway.probeAudioFile(
          entry.relativePath,
          computeAudioDigest: false,
        );

    if (!probed.success && _isTransientErrorCode(probed.errorCode)) {
      issues.add(
        _PendingScanIssue(
          issueCode: probed.errorCode.name,
          relativePath: entry.relativePath,
          detailMessage:
              probed.description ?? 'Transient error probing audio metadata.',
          createdAtMs: _nowMs(),
        ),
      );
      return _ProbedAudioWork(
        entry: entry,
        probed: probed,
        quickHash: quickHash,
        fullHash: fullHash,
        isTransientError: true,
      );
    }

    return _ProbedAudioWork(
      entry: entry,
      probed: probed,
      quickHash: quickHash,
      fullHash: fullHash,
      reboundFrom: placeholderPair?.oldFile,
      matchKind: placeholderPair?.kind,
    );
  }

  static bool _isTransientErrorCode(PlatformErrorCode code) {
    return code == PlatformErrorCode.protectedDataUnavailable ||
        code == PlatformErrorCode.permissionDenied ||
        code == PlatformErrorCode.busy ||
        code == PlatformErrorCode.timeout ||
        code == PlatformErrorCode.versionMismatch ||
        code == PlatformErrorCode.ioError;
  }

  // ---------------------------------------------------------------------------
  // P3 B Native Multi-Disc Grouping (`CD1` / `Disc 2`)
  // ---------------------------------------------------------------------------

  Map<String, _AlbumGroupingCandidate> _computeP3bMultiDiscGroupings(
    List<_ProbedAudioWork> works,
  ) {
    final result = <String, _AlbumGroupingCandidate>{};
    if (works.isEmpty) return result;

    // Group candidate disc subfolders under their shared non-root parent folder.
    final byParentDir = <String, Map<String, List<_ProbedAudioWork>>>{};
    for (final w in works) {
      if (!w.probed.success) continue;
      final folder = SafePathNormalizer.parentFolder(w.entry.relativePath);
      if (folder.isEmpty) continue;
      final split = DiscFolderClassifier.splitDiscFolderPath(folder);
      if (split == null) continue;

      byParentDir
          .putIfAbsent(
            split.albumParentRelPath,
            () => <String, List<_ProbedAudioWork>>{},
          )
          .putIfAbsent(folder, () => <_ProbedAudioWork>[])
          .add(w);
    }

    for (final parentEntry in byParentDir.entries) {
      final parentDir = parentEntry.key;
      final discFoldersMap = parentEntry.value;
      if (discFoldersMap.length < 2) continue;

      // Validate all P3 B requirements across sibling disc folders:
      // 1. Non-empty consistent album tag across all tracks
      // 2. Distinct disc numbers matching each subfolder's disc number
      // 3. Consistent release evidence (albumArtist, year, recordLabel, discTotal)
      String? sharedAlbumNorm;
      String? sharedAlbumRaw;
      String? sharedAlbumArtistNorm;
      String? sharedAlbumArtistRaw;
      int? sharedYear;
      String? sharedLabelNorm;
      String? sharedLabelRaw;
      int? sharedDiscTotal;
      String? sampleCoverSha;
      final seenDiscNumbers = <int>{};
      var validGroup = true;

      for (final discEntry in discFoldersMap.entries) {
        final discFolderName = SafePathNormalizer.fileName(discEntry.key);
        final discMatch = DiscFolderClassifier.parse(discFolderName);
        final folderDiscNo = discMatch?.discNumber;
        if (folderDiscNo == null || !seenDiscNumbers.add(folderDiscNo)) {
          validGroup = false;
          break;
        }
        if (discMatch!.discTotal != null) {
          if (sharedDiscTotal == null) {
            sharedDiscTotal = discMatch.discTotal;
          } else if (sharedDiscTotal != discMatch.discTotal) {
            validGroup = false;
            break;
          }
        }

        for (final w in discEntry.value) {
          final pr = w.probed;
          final rawAlbum = (pr.album ?? '').trim();
          final normAlbum = normalizeName(rawAlbum);
          if (normAlbum.isEmpty) {
            validGroup = false;
            break;
          }
          if (sharedAlbumNorm == null) {
            sharedAlbumNorm = normAlbum;
            sharedAlbumRaw = rawAlbum;
          } else if (sharedAlbumNorm != normAlbum) {
            validGroup = false;
            break;
          }

          // If discNumber tag is present, it must match folderDiscNo!
          if (pr.discNumber != null &&
              pr.discNumber! > 0 &&
              pr.discNumber != folderDiscNo) {
            validGroup = false;
            break;
          }

          // Release evidence consistency checks (non-empty values must agree).
          final aaRaw = (pr.albumArtist ?? '').trim();
          final aaNorm = normalizeName(aaRaw);
          if (aaNorm.isNotEmpty) {
            if (sharedAlbumArtistNorm == null) {
              sharedAlbumArtistNorm = aaNorm;
              sharedAlbumArtistRaw = aaRaw;
            } else if (sharedAlbumArtistNorm != aaNorm) {
              validGroup = false;
              break;
            }
          }

          if (pr.year != null && pr.year! > 0) {
            if (sharedYear == null) {
              sharedYear = pr.year;
            } else if (sharedYear != pr.year) {
              validGroup = false;
              break;
            }
          }

          final lblRaw = (pr.recordLabel ?? '').trim();
          final lblNorm = normalizeName(lblRaw);
          if (lblNorm.isNotEmpty) {
            if (sharedLabelNorm == null) {
              sharedLabelNorm = lblNorm;
              sharedLabelRaw = lblRaw;
            } else if (sharedLabelNorm != lblNorm) {
              validGroup = false;
              break;
            }
          }

          if (pr.discTotal != null && pr.discTotal! > 0) {
            if (sharedDiscTotal == null) {
              sharedDiscTotal = pr.discTotal;
            } else if (sharedDiscTotal != pr.discTotal) {
              validGroup = false;
              break;
            }
          }

          sampleCoverSha ??= pr.artworkSha256;
        }
        if (!validGroup) break;
      }

      if (!validGroup || sharedAlbumNorm == null || sharedAlbumRaw == null) {
        continue;
      }

      // Require at least one release evidence field (albumArtist, year, label,
      // or discTotal) per P3 B ("并有同一发行证据").
      final hasReleaseEvidence = sharedAlbumArtistNorm != null ||
          sharedYear != null ||
          sharedLabelNorm != null ||
          sharedDiscTotal != null;
      if (!hasReleaseEvidence) {
        continue;
      }

      final originKey = OriginKeyBuilder.nativeDir(parentDir, sharedAlbumNorm);
      final candidate = _AlbumGroupingCandidate(
        effectiveFolderRelPath: parentDir,
        originKey: originKey,
        titleRaw: sharedAlbumRaw,
        titleDisplay: sharedAlbumRaw,
        artistDisplay: sharedAlbumArtistRaw ?? '',
        year: sharedYear,
        recordLabelRaw: sharedLabelRaw,
        coverArtworkSha256: sampleCoverSha,
      );

      for (final discWorks in discFoldersMap.values) {
        for (final w in discWorks) {
          result[w.entry.relativePath] = candidate;
        }
      }
    }

    return result;
  }

  // ---------------------------------------------------------------------------
  // CUE Sheet Parsing & Resolution
  // ---------------------------------------------------------------------------

  Future<Map<String, _ParsedCueBundle>> _parseSnapshotCueSheets({
    required SandboxLayoutInfo layout,
    required Map<String, SnapshotEntry> cueEntries,
    required List<_PendingScanIssue> issues,
  }) async {
    final result = <String, _ParsedCueBundle>{};
    for (final entry in cueEntries.values) {
      final normPath = entry.relativePath;
      final file = File(
        p.joinAll(<String>[layout.musicRootPath, ...normPath.split('/')]),
      );
      if (!await file.exists()) continue;

      try {
        final bytes = await file.readAsBytes();
        final cueSha = sha256.convert(bytes).toString();
        String? hint;
        double? conf;
        // Quick UTF-8 check; call uchardet only when non-UTF-8 bytes present.
        try {
          utf8.decode(bytes, allowMalformed: false);
        } on FormatException {
          try {
            final det = await _probeGateway.detectCharset(normPath);
            if (det.encoding.trim().isNotEmpty && det.confidence > 0) {
              hint = det.encoding;
              conf = det.confidence;
            }
          } catch (_) {}
        }

        final parsed = CueParser.parseBytes(
          bytes,
          cueRelPath: normPath,
          uchardetHint: hint,
          uchardetConfidence: conf,
        );
        if (!parsed.isSuccess || parsed.sheet == null) {
          issues.add(
            _PendingScanIssue(
              issueCode: 'cue_parse_error',
              relativePath: normPath,
              detailMessage: parsed.errors.join('; '),
              createdAtMs: _nowMs(),
            ),
          );
          continue;
        }
        result[normPath] = _ParsedCueBundle(
          cueEntry: entry,
          cueSha256: cueSha,
          sheet: parsed.sheet!,
        );
      } catch (e) {
        issues.add(
          _PendingScanIssue(
            issueCode: 'cue_read_error',
            relativePath: normPath,
            detailMessage: '$e',
            createdAtMs: _nowMs(),
          ),
        );
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Stage B Batch DB Commit (New Files, CUE, Rules, Categories, Placeholders)
  // ---------------------------------------------------------------------------

  Future<({int added, int promoted, int errors})> _commitProbedBatch({
    required List<_ProbedAudioWork> batch,
    required Map<String, _AlbumGroupingCandidate> multiDiscGroups,
    required Map<String, _ParsedCueBundle> cueBundleByAudioPath,
    required _StageASnapshot snapshot,
    required String identitySession,
    required List<_PendingScanIssue> issues,
    required Set<String> affectedAlbumIds,
  }) async {
    var added = 0;
    var promoted = 0;
    var errors = 0;
    final nowMs = _nowMs();

    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final work in batch) {
          if (work.isTransientError) {
            errors++;
            continue;
          }

          final entry = work.entry;
          final probed = work.probed;
          final cueBundle = cueBundleByAudioPath[entry.relativePath];

          // Resolve CUE intervals if a CUE sheet references this audio file.
          CueResolutionResult? cueRes;
          if (cueBundle != null &&
              probed.success &&
              probed.sampleRate > 0 &&
              probed.totalPcmFrames > 0) {
            cueRes = CueParser.resolveIntervals(
              cueBundle.sheet,
              <String, CueAudioFileMetrics>{
                entry.relativePath: CueAudioFileMetrics(
                  sampleRate: probed.sampleRate,
                  totalPcmFrames: probed.totalPcmFrames,
                  isExactFrameCount: true,
                ),
              },
            );
            if (!cueRes.isSuccess) {
              issues.add(
                _PendingScanIssue(
                  issueCode: 'cue_interval_error',
                  relativePath: cueBundle.cueEntry.relativePath,
                  detailMessage: cueRes.errors.join('; '),
                  createdAtMs: nowMs,
                ),
              );
              cueRes = null;
            }
          }

          final isCueImage = cueRes != null && cueRes.isSuccess;
          final fileStatus = probed.success ? 'active' : 'corrupt_unreadable';
          final codec = probed.success ? probed.codec : 'unreadable';

          // Determine target native album candidate (P3 B multi-disc / CUE / folder+tag).
          final albumCand = _buildAlbumCandidateForWork(
            work: work,
            multiDiscGroups: multiDiscGroups,
            cueBundle: isCueImage ? cueBundle : null,
          );

          // Check persistent correction_rules (`remove_album` / `dedup_suppress_album`).
          final albumOutcome = await _resolveOrCreateNativeAlbumTx(
            tx,
            candidate: albumCand,
            nowMs: nowMs,
          );
          final nativeAlbumId = albumOutcome.albumId;
          final isAlbumSuppressed = albumOutcome.isSuppressed;
          affectedAlbumIds.add(nativeAlbumId);

          // Check if this is an atomic §8 backup placeholder promotion!
          if (work.reboundFrom != null) {
            final didPromote = await _promotePlaceholderFileTx(
              tx,
              placeholderFile: work.reboundFrom!,
              entry: entry,
              probed: probed,
              quickHash: work.quickHash,
              fullHash: work.fullHash,
              identitySession: identitySession,
              nativeAlbumId: nativeAlbumId,
              isAlbumSuppressed: isAlbumSuppressed,
              isCueImage: isCueImage,
              cueBundle: isCueImage ? cueBundle : null,
              cueRes: cueRes,
              nowMs: nowMs,
              issues: issues,
            );
            if (didPromote) {
              promoted++;
              continue;
            }
            // If placeholder promotion could not verify every referenced track
            // segment, keep placeholder intact and isolate (do not partial-promote!).
            errors++;
            continue;
          }

          // Guard against duplicate active URI insertion on retries.
          final existingAtUri = await tx.select(
            'SELECT file_id FROM physical_files '
            "WHERE source_type = 'local' AND source_uri = ? "
            "AND status IN ('active', 'corrupt_unreadable');",
            <Object?>[entry.relativePath],
          );
          if (existingAtUri.isNotEmpty) {
            continue;
          }

          final fileId = _uuid.v4();
          await tx.insert(
            '''
INSERT INTO physical_files(
  file_id, source_type, source_uri, path_spelling, file_size_bytes, mtime_ns,
  revision, volume_key, identity_session, fs_resource_id, document_id,
  generation_id, file_protection, codec, is_lossless, is_dsd, sample_rate,
  bit_depth, channels, bitrate_kbps, total_pcm_frames, duration_ms,
  quick_hash_algo, quick_content_hash, full_content_hash, audio_digest_v1,
  artwork_sha256, is_cue_image, cue_relative_path, cue_sha256,
  cue_size_bytes, cue_mtime_ns, status, created_at_ms, updated_at_ms
) VALUES (
  ?, 'local', ?, ?, ?, ?,
  1, ?, ?, ?, ?,
  ?, ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?,
  ?, ?, ?, ?,
  ?, ?, ?, ?, ?
);''',
            <Object?>[
              fileId,
              entry.relativePath,
              entry.pathSpelling,
              entry.fileSizeBytes,
              entry.mtimeNs,
              entry.volumeKey,
              identitySession,
              entry.fsResourceKey,
              entry.documentId,
              entry.generationId,
              entry.fileProtection,
              codec,
              probed.isLossless ? 1 : 0,
              probed.isDsd ? 1 : 0,
              probed.sampleRate,
              probed.bitDepth,
              probed.channels,
              probed.bitrateKbps,
              probed.totalPcmFrames,
              probed.durationMs,
              ContentHashing.quickHashAlgorithm,
              work.quickHash,
              work.fullHash,
              probed.audioDigestV1,
              probed.artworkSha256,
              isCueImage ? 1 : 0,
              isCueImage ? cueBundle!.cueEntry.relativePath : null,
              isCueImage ? cueBundle!.cueSha256 : null,
              isCueImage ? cueBundle!.cueEntry.fileSizeBytes : null,
              isCueImage ? cueBundle!.cueEntry.mtimeNs : null,
              fileStatus,
              nowMs,
              nowMs,
            ],
          );

          final audioBadge = AudioBadgeClassifier.classifyTrack(
            isLossless: probed.isLossless,
            isDsd: probed.isDsd,
            sampleRate: probed.sampleRate,
            bitDepth: probed.bitDepth,
          );
          final trackStatus =
              isAlbumSuppressed ? 'removed_from_library' : 'active';

          final createdTrackIds = <String>[];
          if (isCueImage) {
            final resolvedCue = cueRes;
            final discNo = cueBundle!.sheet.discNumber ??
                probed.discNumber ??
                _inferDiscNumberFromPath(entry.relativePath) ??
                1;
            final discTot = cueBundle.sheet.totalDiscs ?? probed.discTotal;
            for (final ct in resolvedCue.tracks) {
              if (ct.audioRelPath != entry.relativePath) continue;
              final trackId = _uuid.v4();
              final title = ct.title.trim().isNotEmpty
                  ? ct.title.trim()
                  : 'Track ${ct.cueTrackNo.toString().padLeft(2, '0')}';
              final artist = ct.performer.trim().isNotEmpty
                  ? ct.performer.trim()
                  : (probed.artist ?? '');
              final albumTitle = (cueBundle.sheet.title ?? probed.album ?? '')
                  .trim();
              final genre = (cueBundle.sheet.genre ?? probed.genre ?? '').trim();

              await tx.insert(
                '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, is_cue_track, cue_track_no,
  start_frame, end_frame, pregap_start_frame, title_raw, artist_raw,
  album_raw, album_artist_raw, composer_raw, genre_raw, year,
  disc_number, disc_total, track_number, track_total, duration_ms,
  audio_badge, artwork_sha256, has_embedded_lyrics, raw_tags_json,
  status, added_at_ms, updated_at_ms
) VALUES (
  ?, ?, ?, 1, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, 0, ?,
  ?, ?, ?
);''',
                <Object?>[
                  trackId,
                  fileId,
                  nativeAlbumId,
                  ct.cueTrackNo,
                  ct.startFrame,
                  ct.endFrame,
                  ct.pregapStartFrame,
                  title,
                  artist,
                  albumTitle,
                  (cueBundle.sheet.performer ?? probed.albumArtist ?? '').trim(),
                  (ct.songwriter ?? probed.composer ?? '').trim(),
                  genre,
                  cueBundle.sheet.year ?? probed.year,
                  discNo,
                  discTot,
                  ct.cueTrackNo,
                  resolvedCue.tracks.length,
                  ct.durationMs,
                  audioBadge,
                  probed.artworkSha256,
                  probed.rawTagsJson,
                  trackStatus,
                  nowMs,
                  nowMs,
                ],
              );
              createdTrackIds.add(trackId);
              await _autoExtractTrackCategoriesTx(
                tx,
                trackId: trackId,
                artistRaw: artist,
                albumArtistRaw:
                    (cueBundle.sheet.performer ?? probed.albumArtist ?? '')
                        .trim(),
                composerRaw: (ct.songwriter ?? probed.composer ?? '').trim(),
                genreRaw: genre,
                nowMs: nowMs,
              );
            }
          } else {
            final trackId = _uuid.v4();
            final fallbackTitle = SafePathNormalizer.fileStem(entry.relativePath);
            final title = (probed.title != null && probed.title!.trim().isNotEmpty)
                ? probed.title!.trim()
                : fallbackTitle;
            final discNo = probed.discNumber ??
                _inferDiscNumberFromPath(entry.relativePath) ??
                1;
            final endFrame =
                probed.totalPcmFrames > 0 ? probed.totalPcmFrames : null;
            final hasEmbeddedLyrics = probed.embeddedLyrics != null &&
                probed.embeddedLyrics!.trim().isNotEmpty;

            await tx.insert(
              '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, is_cue_track, cue_track_no,
  start_frame, end_frame, pregap_start_frame, title_raw, artist_raw,
  album_raw, album_artist_raw, composer_raw, genre_raw, year,
  disc_number, disc_total, track_number, track_total, duration_ms,
  audio_badge, artwork_sha256, has_embedded_lyrics, raw_tags_json,
  status, added_at_ms, updated_at_ms
) VALUES (
  ?, ?, ?, 0, 0,
  0, ?, NULL, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?,
  ?, ?, ?
);''',
              <Object?>[
                trackId,
                fileId,
                nativeAlbumId,
                endFrame,
                title,
                (probed.artist ?? '').trim(),
                (probed.album ?? '').trim(),
                (probed.albumArtist ?? '').trim(),
                (probed.composer ?? '').trim(),
                (probed.genre ?? '').trim(),
                probed.year,
                discNo,
                probed.discTotal,
                probed.trackNumber ?? 0,
                probed.trackTotal,
                probed.durationMs,
                audioBadge,
                probed.artworkSha256,
                hasEmbeddedLyrics ? 1 : 0,
                probed.rawTagsJson,
                trackStatus,
                nowMs,
                nowMs,
              ],
            );
            createdTrackIds.add(trackId);

            if (probed.success) {
              await _autoExtractTrackCategoriesTx(
                tx,
                trackId: trackId,
                artistRaw: (probed.artist ?? '').trim(),
                albumArtistRaw: (probed.albumArtist ?? '').trim(),
                composerRaw: (probed.composer ?? '').trim(),
                genreRaw: (probed.genre ?? '').trim(),
                nowMs: nowMs,
              );
            }
          }

          // Insert pending folder category suggestions only (never auto-create).
          await _insertPendingFolderSuggestionsTx(
            tx,
            audioRelPath: entry.relativePath,
            nowMs: nowMs,
          );

          if (!isAlbumSuppressed && fileStatus == 'active') {
            await _syncSearchDocsForFileTracksTx(tx, fileId);
          }

          if (!probed.success) {
            issues.add(
              _PendingScanIssue(
                issueCode: 'corrupt_unreadable',
                relativePath: entry.relativePath,
                detailMessage:
                    probed.description ?? 'Audio container unreadable/corrupt.',
                createdAtMs: nowMs,
              ),
            );
            errors++;
          } else {
            added++;
          }
        }

        tx.markTablesChanged(
          const <String>[
            'physical_files',
            'albums',
            'tracks',
            'categories',
            'track_categories',
            'folder_category_suggestions',
            'search_docs_meta',
          ],
        );
      },
      fullSync: true,
    );

    return (added: added, promoted: promoted, errors: errors);
  }

  _AlbumGroupingCandidate _buildAlbumCandidateForWork({
    required _ProbedAudioWork work,
    required Map<String, _AlbumGroupingCandidate> multiDiscGroups,
    required _ParsedCueBundle? cueBundle,
  }) {
    final entry = work.entry;
    final probed = work.probed;
    final parentDir = SafePathNormalizer.parentFolder(entry.relativePath);

    if (cueBundle != null) {
      final cueRel = cueBundle.cueEntry.relativePath;
      final cueDir = SafePathNormalizer.parentFolder(cueRel);
      final title = (cueBundle.sheet.title ?? '').trim().isNotEmpty
          ? cueBundle.sheet.title!.trim()
          : ((probed.album ?? '').trim().isNotEmpty
              ? probed.album!.trim()
              : SafePathNormalizer.fileStem(cueRel));
      final artist = (cueBundle.sheet.performer ?? '').trim().isNotEmpty
          ? cueBundle.sheet.performer!.trim()
          : (probed.albumArtist ?? probed.artist ?? '').trim();
      final discDisc = cueBundle.sheet.discNumber != null
          ? 'd${cueBundle.sheet.discNumber}'
          : '';
      return _AlbumGroupingCandidate(
        effectiveFolderRelPath: cueDir,
        originKey: OriginKeyBuilder.nativeCue(cueRel, discDisc),
        titleRaw: title,
        titleDisplay: title,
        artistDisplay: artist,
        year: cueBundle.sheet.year ?? probed.year,
        releaseDateRaw: cueBundle.sheet.dateRaw ?? probed.releaseDate,
        recordLabelRaw: probed.recordLabel,
        copyrightRaw: probed.copyright,
        descriptionRaw: cueBundle.sheet.comment ?? probed.description,
        coverArtworkSha256: probed.artworkSha256,
      );
    }

    final multiDisc = multiDiscGroups[entry.relativePath];
    if (multiDisc != null) {
      return multiDisc;
    }

    final rawAlbumTag = (probed.album ?? '').trim();
    final folderDisplay = parentDir.isEmpty
        ? SafePathNormalizer.fileStem(entry.relativePath)
        : SafePathNormalizer.fileName(parentDir);
    final effectiveTitle =
        rawAlbumTag.isNotEmpty ? rawAlbumTag : folderDisplay;
    final albumTagNorm = normalizeName(rawAlbumTag);
    final discriminator =
        rawAlbumTag.isEmpty && parentDir.isEmpty ? entry.relativePath : '';

    return _AlbumGroupingCandidate(
      effectiveFolderRelPath: parentDir,
      originKey: OriginKeyBuilder.nativeDir(
        parentDir,
        albumTagNorm,
        discriminator,
      ),
      titleRaw: effectiveTitle,
      titleDisplay: effectiveTitle,
      artistDisplay: (probed.albumArtist ?? probed.artist ?? '').trim(),
      year: probed.year,
      releaseDateRaw: probed.releaseDate,
      recordLabelRaw: probed.recordLabel,
      copyrightRaw: probed.copyright,
      descriptionRaw: probed.description,
      coverArtworkSha256: probed.artworkSha256,
    );
  }

  /// Resolves an existing native album (active or suppressed by persistent
  /// `correction_rules`) or creates a fresh active native album.
  Future<({String albumId, bool isSuppressed})> _resolveOrCreateNativeAlbumTx(
    FideluneWriteTx tx, {
    required _AlbumGroupingCandidate candidate,
    required int nowMs,
  }) async {
    // 1. Honor active persistent correction rules (`remove_album`,
    //    `dedup_suppress_album`) so removed/suppressed albums are NEVER
    //    re-imported by ordinary scans (§3 & §5).
    final ruleRows = await tx.select(
      '''
SELECT target_album_id
FROM correction_rules
WHERE is_active = 1
  AND rule_type IN ('remove_album', 'dedup_suppress_album')
  AND target_origin_key = ?
LIMIT 1;''',
      <Object?>[candidate.originKey],
    );
    if (ruleRows.isNotEmpty && ruleRows.first['target_album_id'] is String) {
      return (
        albumId: ruleRows.first['target_album_id']! as String,
        isSuppressed: true,
      );
    }

    // 2. Reuse active native album with matching origin_key.
    final activeRows = await tx.select(
      '''
SELECT album_id, artist_display, year, cover_artwork_sha256
FROM albums
WHERE source_type = 'local'
  AND album_kind = 'native'
  AND origin_key = ?
  AND status = 'active'
LIMIT 1;''',
      <Object?>[candidate.originKey],
    );
    if (activeRows.isNotEmpty) {
      final row = activeRows.first;
      final albumId = row['album_id']! as String;
      // Fill missing album metadata opportunistically without overwriting
      // already-populated fields.
      final curArtist = (row['artist_display'] as String?) ?? '';
      final curYear = row['year'] as int?;
      final curCover = row['cover_artwork_sha256'] as String?;
      if ((curArtist.isEmpty && candidate.artistDisplay.isNotEmpty) ||
          (curYear == null && candidate.year != null) ||
          (curCover == null && candidate.coverArtworkSha256 != null)) {
        await tx.update(
          '''
UPDATE albums
SET artist_display = CASE WHEN artist_display = '' THEN ? ELSE artist_display END,
    year = COALESCE(year, ?),
    cover_artwork_sha256 = COALESCE(cover_artwork_sha256, ?),
    updated_at_ms = ?
WHERE album_id = ?;''',
          <Object?>[
            candidate.artistDisplay,
            candidate.year,
            candidate.coverArtworkSha256,
            nowMs,
            albumId,
          ],
        );
      }
      return (albumId: albumId, isSuppressed: false);
    }

    // 3. Create new active native album.
    final newAlbumId = _uuid.v4();
    await tx.insert(
      '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, artist_display, year, release_date_raw,
  record_label_raw, copyright_raw, description_raw, cover_artwork_sha256,
  badge_flags, status, added_at_ms, updated_at_ms
) VALUES (
  ?, 'local', 'native', ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?,
  0, 'active', ?, ?
);''',
      <Object?>[
        newAlbumId,
        candidate.originKey,
        candidate.effectiveFolderRelPath,
        candidate.titleRaw,
        candidate.titleDisplay,
        candidate.artistDisplay,
        candidate.year,
        candidate.releaseDateRaw,
        candidate.recordLabelRaw,
        candidate.copyrightRaw,
        candidate.descriptionRaw,
        candidate.coverArtworkSha256,
        nowMs,
        nowMs,
      ],
    );
    return (albumId: newAlbumId, isSuppressed: false);
  }

  // ---------------------------------------------------------------------------
  // §8 Atomic Backup Placeholder Promotion & pending_album_favorites Promotion
  // ---------------------------------------------------------------------------

  Future<bool> _promotePlaceholderFileTx(
    FideluneWriteTx tx, {
    required PhysicalFileRow placeholderFile,
    required SnapshotEntry entry,
    required ProbedTrackMetadata probed,
    required String? quickHash,
    required String? fullHash,
    required String identitySession,
    required String nativeAlbumId,
    required bool isAlbumSuppressed,
    required bool isCueImage,
    required _ParsedCueBundle? cueBundle,
    required CueResolutionResult? cueRes,
    required int nowMs,
    required List<_PendingScanIssue> issues,
  }) async {
    if (!probed.success) {
      return false;
    }

    final placeholderTracks = await tx.select(
      "SELECT * FROM tracks WHERE file_id = ? AND status = 'active';",
      <Object?>[placeholderFile.fileId],
    );
    if (placeholderTracks.isEmpty) {
      return false;
    }

    final parsedPlaceholderTracks =
        placeholderTracks.map(TrackRow.fromMap).toList(growable: false);
    final oldAnchorAlbumIds = <String>{
      for (final t in parsedPlaceholderTracks) t.nativeAlbumId,
    };

    // Verify EVERY referenced placeholder track segment strictly before
    // mutating anything (§8: never partially promote!).
    final matchedCueByPlaceholderTrackId = <String, ResolvedCueTrack>{};
    if (isCueImage && cueRes != null) {
      for (final pt in parsedPlaceholderTracks) {
        if (!pt.isCueTrack) {
          return false;
        }
        final matches = cueRes.tracks.where(
          (ct) =>
              ct.audioRelPath == entry.relativePath &&
              ct.cueTrackNo == pt.cueTrackNo &&
              ct.startFrame == pt.startFrame &&
              ct.endFrame == pt.endFrame &&
              ct.pregapStartFrame == pt.pregapStartFrame,
        );
        if (matches.length != 1) {
          issues.add(
            _PendingScanIssue(
              issueCode: 'placeholder_segment_mismatch',
              relativePath: entry.relativePath,
              detailMessage:
                  'Placeholder CUE track ${pt.trackId} (no=${pt.cueTrackNo}) '
                  'did not uniquely match resolved CUE segments.',
              createdAtMs: nowMs,
            ),
          );
          return false;
        }
        matchedCueByPlaceholderTrackId[pt.trackId] = matches.first;
      }
    } else {
      // Normal non-CUE file: every placeholder track must be non-CUE with
      // valid startFrame=0 and matching endFrame (or null endFrame).
      if (parsedPlaceholderTracks.length != 1) {
        return false;
      }
      final pt = parsedPlaceholderTracks.first;
      if (pt.isCueTrack || pt.cueTrackNo != 0 || pt.startFrame != 0) {
        return false;
      }
      if (pt.endFrame != null &&
          probed.totalPcmFrames > 0 &&
          pt.endFrame != probed.totalPcmFrames) {
        return false;
      }
    }

    // Check if an active real physical_files row already occupies this URI.
    final existingRealRows = await tx.select(
      'SELECT file_id FROM physical_files '
      "WHERE source_type = 'local' AND source_uri = ? "
      "AND status IN ('active', 'corrupt_unreadable') "
      'AND file_id <> ?;',
      <Object?>[entry.relativePath, placeholderFile.fileId],
    );

    if (existingRealRows.isNotEmpty) {
      // Real file already indexed: atomically migrate all playlist/favorite/
      // category/lyrics/history references from placeholder tracks to real tracks
      // and retire the empty placeholder (§8 step 3).
      final realFileId = existingRealRows.first['file_id']! as String;
      final realTrackRows = await tx.select(
        "SELECT * FROM tracks WHERE file_id = ? AND status = 'active';",
        <Object?>[realFileId],
      );
      final realTracks =
          realTrackRows.map(TrackRow.fromMap).toList(growable: false);

      final trackMigrationMap = <String, String>{};
      for (final pt in parsedPlaceholderTracks) {
        final candidates = realTracks.where((rt) {
          if (pt.isCueTrack != rt.isCueTrack) return false;
          if (pt.isCueTrack) {
            return rt.cueTrackNo == pt.cueTrackNo &&
                rt.startFrame == pt.startFrame &&
                rt.endFrame == pt.endFrame &&
                rt.pregapStartFrame == pt.pregapStartFrame;
          }
          return rt.cueTrackNo == 0 && rt.startFrame == 0;
        }).toList(growable: false);
        if (candidates.length != 1) {
          return false;
        }
        trackMigrationMap[pt.trackId] = candidates.first.trackId;
      }

      for (final m in trackMigrationMap.entries) {
        await _migrateTrackReferencesTx(
          tx,
          fromTrackId: m.key,
          toTrackId: m.value,
          nowMs: nowMs,
        );
        await tx.update(
          'DELETE FROM tracks WHERE track_id = ?;',
          <Object?>[m.key],
        );
      }

      await tx.update(
        'DELETE FROM physical_files WHERE file_id = ?;',
        <Object?>[placeholderFile.fileId],
      );
      await _cleanupEmptyRestoreAnchorsTx(tx, oldAnchorAlbumIds);
      tx.markTablesChanged(
        const <String>[
          'physical_files',
          'tracks',
          'albums',
          'playlist_items',
          'track_categories',
          'track_lyrics',
          'play_history',
          'playback_context_items',
        ],
      );
      return true;
    }

    // No conflicting real row at URI: promote the placeholder physical_files row
    // and its tracks in-place, preserving local track_ids, playlist positions,
    // and favorite timestamps!
    await tx.update(
      '''
UPDATE physical_files
SET source_uri = ?,
    path_spelling = ?,
    file_size_bytes = ?,
    mtime_ns = ?,
    revision = revision + 1,
    volume_key = ?,
    identity_session = ?,
    fs_resource_id = ?,
    document_id = ?,
    generation_id = ?,
    file_protection = ?,
    codec = ?,
    is_lossless = ?,
    is_dsd = ?,
    sample_rate = ?,
    bit_depth = ?,
    channels = ?,
    bitrate_kbps = ?,
    total_pcm_frames = ?,
    duration_ms = ?,
    quick_hash_algo = ?,
    quick_content_hash = COALESCE(?, quick_content_hash),
    full_content_hash = COALESCE(?, full_content_hash),
    audio_digest_v1 = COALESCE(?, audio_digest_v1),
    artwork_sha256 = COALESCE(?, artwork_sha256),
    is_cue_image = ?,
    cue_relative_path = ?,
    cue_sha256 = ?,
    cue_size_bytes = ?,
    cue_mtime_ns = ?,
    status = 'active',
    updated_at_ms = ?
WHERE file_id = ?;''',
      <Object?>[
        entry.relativePath,
        entry.pathSpelling,
        entry.fileSizeBytes,
        entry.mtimeNs,
        entry.volumeKey,
        identitySession,
        entry.fsResourceKey,
        entry.documentId,
        entry.generationId,
        entry.fileProtection,
        probed.codec,
        probed.isLossless ? 1 : 0,
        probed.isDsd ? 1 : 0,
        probed.sampleRate,
        probed.bitDepth,
        probed.channels,
        probed.bitrateKbps,
        probed.totalPcmFrames,
        probed.durationMs,
        ContentHashing.quickHashAlgorithm,
        quickHash,
        fullHash,
        probed.audioDigestV1,
        probed.artworkSha256,
        isCueImage ? 1 : 0,
        isCueImage ? cueBundle!.cueEntry.relativePath : null,
        isCueImage ? cueBundle!.cueSha256 : null,
        isCueImage ? cueBundle!.cueEntry.fileSizeBytes : null,
        isCueImage ? cueBundle!.cueEntry.mtimeNs : null,
        nowMs,
        placeholderFile.fileId,
      ],
    );

    final audioBadge = AudioBadgeClassifier.classifyTrack(
      isLossless: probed.isLossless,
      isDsd: probed.isDsd,
      sampleRate: probed.sampleRate,
      bitDepth: probed.bitDepth,
    );
    final trackStatus =
        isAlbumSuppressed ? 'removed_from_library' : 'active';

    if (isCueImage && cueRes != null) {
      final promotedCueNos = <int>{};
      final discNo = cueBundle!.sheet.discNumber ??
          probed.discNumber ??
          _inferDiscNumberFromPath(entry.relativePath) ??
          1;
      for (final pt in parsedPlaceholderTracks) {
        final ct = matchedCueByPlaceholderTrackId[pt.trackId]!;
        promotedCueNos.add(ct.cueTrackNo);
        final title = ct.title.trim().isNotEmpty ? ct.title.trim() : pt.titleRaw;
        final artist = ct.performer.trim().isNotEmpty
            ? ct.performer.trim()
            : (probed.artist ?? pt.artistRaw);
        final albumTitle =
            (cueBundle.sheet.title ?? probed.album ?? pt.albumRaw).trim();
        final genre = (cueBundle.sheet.genre ?? probed.genre ?? '').trim();

        await tx.update(
          '''
UPDATE tracks
SET native_album_id = ?,
    title_raw = ?,
    artist_raw = ?,
    album_raw = ?,
    album_artist_raw = ?,
    composer_raw = ?,
    genre_raw = ?,
    year = ?,
    disc_number = ?,
    disc_total = ?,
    track_number = ?,
    track_total = ?,
    duration_ms = ?,
    audio_badge = ?,
    artwork_sha256 = ?,
    raw_tags_json = ?,
    status = ?,
    updated_at_ms = ?
WHERE track_id = ?;''',
          <Object?>[
            nativeAlbumId,
            title,
            artist,
            albumTitle,
            (cueBundle.sheet.performer ?? probed.albumArtist ?? '').trim(),
            (ct.songwriter ?? probed.composer ?? '').trim(),
            genre,
            cueBundle.sheet.year ?? probed.year,
            discNo,
            cueBundle.sheet.totalDiscs ?? probed.discTotal,
            ct.cueTrackNo,
            cueRes.tracks.length,
            ct.durationMs,
            audioBadge,
            probed.artworkSha256,
            probed.rawTagsJson,
            trackStatus,
            nowMs,
            pt.trackId,
          ],
        );

        await _autoExtractTrackCategoriesTx(
          tx,
          trackId: pt.trackId,
          artistRaw: artist,
          albumArtistRaw:
              (cueBundle.sheet.performer ?? probed.albumArtist ?? '').trim(),
          composerRaw: (ct.songwriter ?? probed.composer ?? '').trim(),
          genreRaw: genre,
          nowMs: nowMs,
        );
      }

      // Create new track_ids for any remaining CUE segments not covered by the
      // partial backup placeholder (§8 step 3).
      for (final ct in cueRes.tracks) {
        if (ct.audioRelPath != entry.relativePath ||
            promotedCueNos.contains(ct.cueTrackNo)) {
          continue;
        }
        final newTrackId = _uuid.v4();
        final title = ct.title.trim().isNotEmpty
            ? ct.title.trim()
            : 'Track ${ct.cueTrackNo.toString().padLeft(2, '0')}';
        final artist = ct.performer.trim().isNotEmpty
            ? ct.performer.trim()
            : (probed.artist ?? '');
        final albumTitle =
            (cueBundle.sheet.title ?? probed.album ?? '').trim();
        final genre = (cueBundle.sheet.genre ?? probed.genre ?? '').trim();
        await tx.insert(
          '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, is_cue_track, cue_track_no,
  start_frame, end_frame, pregap_start_frame, title_raw, artist_raw,
  album_raw, album_artist_raw, composer_raw, genre_raw, year,
  disc_number, disc_total, track_number, track_total, duration_ms,
  audio_badge, artwork_sha256, has_embedded_lyrics, raw_tags_json,
  status, added_at_ms, updated_at_ms
) VALUES (
  ?, ?, ?, 1, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, 0, ?,
  ?, ?, ?
);''',
          <Object?>[
            newTrackId,
            placeholderFile.fileId,
            nativeAlbumId,
            ct.cueTrackNo,
            ct.startFrame,
            ct.endFrame,
            ct.pregapStartFrame,
            title,
            artist,
            albumTitle,
            (cueBundle.sheet.performer ?? probed.albumArtist ?? '').trim(),
            (ct.songwriter ?? probed.composer ?? '').trim(),
            genre,
            cueBundle.sheet.year ?? probed.year,
            discNo,
            cueBundle.sheet.totalDiscs ?? probed.discTotal,
            ct.cueTrackNo,
            cueRes.tracks.length,
            ct.durationMs,
            audioBadge,
            probed.artworkSha256,
            probed.rawTagsJson,
            trackStatus,
            nowMs,
            nowMs,
          ],
        );
      }
    } else {
      final pt = parsedPlaceholderTracks.first;
      final fallbackTitle = SafePathNormalizer.fileStem(entry.relativePath);
      final title = (probed.title != null && probed.title!.trim().isNotEmpty)
          ? probed.title!.trim()
          : (pt.titleRaw.isNotEmpty ? pt.titleRaw : fallbackTitle);
      final discNo = probed.discNumber ??
          _inferDiscNumberFromPath(entry.relativePath) ??
          1;
      final endFrame = probed.totalPcmFrames > 0 ? probed.totalPcmFrames : null;
      final hasEmbeddedLyrics = probed.embeddedLyrics != null &&
          probed.embeddedLyrics!.trim().isNotEmpty;

      await tx.update(
        '''
UPDATE tracks
SET native_album_id = ?,
    end_frame = ?,
    title_raw = ?,
    artist_raw = ?,
    album_raw = ?,
    album_artist_raw = ?,
    composer_raw = ?,
    genre_raw = ?,
    year = ?,
    disc_number = ?,
    disc_total = ?,
    track_number = ?,
    track_total = ?,
    duration_ms = ?,
    audio_badge = ?,
    artwork_sha256 = ?,
    has_embedded_lyrics = ?,
    raw_tags_json = ?,
    status = ?,
    updated_at_ms = ?
WHERE track_id = ?;''',
        <Object?>[
          nativeAlbumId,
          endFrame,
          title,
          (probed.artist ?? '').trim(),
          (probed.album ?? '').trim(),
          (probed.albumArtist ?? '').trim(),
          (probed.composer ?? '').trim(),
          (probed.genre ?? '').trim(),
          probed.year,
          discNo,
          probed.discTotal,
          probed.trackNumber ?? 0,
          probed.trackTotal,
          probed.durationMs,
          audioBadge,
          probed.artworkSha256,
          hasEmbeddedLyrics ? 1 : 0,
          probed.rawTagsJson,
          trackStatus,
          nowMs,
          pt.trackId,
        ],
      );

      await _autoExtractTrackCategoriesTx(
        tx,
        trackId: pt.trackId,
        artistRaw: (probed.artist ?? '').trim(),
        albumArtistRaw: (probed.albumArtist ?? '').trim(),
        composerRaw: (probed.composer ?? '').trim(),
        genreRaw: (probed.genre ?? '').trim(),
        nowMs: nowMs,
      );
    }

    await _cleanupEmptyRestoreAnchorsTx(tx, oldAnchorAlbumIds);
    if (!isAlbumSuppressed) {
      await _syncSearchDocsForFileTracksTx(tx, placeholderFile.fileId);
    }

    tx.markTablesChanged(
      const <String>[
        'physical_files',
        'tracks',
        'albums',
        'categories',
        'track_categories',
        'search_docs_meta',
      ],
    );
    return true;
  }

  Future<void> _migrateTrackReferencesTx(
    FideluneWriteTx tx, {
    required String fromTrackId,
    required String toTrackId,
    required int nowMs,
  }) async {
    // 1. playlist_items: preserve existing destination rows/timestamps on conflict.
    final pRows = await tx.select(
      'SELECT playlist_id, sort_order, added_at_ms '
      'FROM playlist_items WHERE track_id = ?;',
      <Object?>[fromTrackId],
    );
    for (final r in pRows) {
      await tx.execute(
        '''
INSERT OR IGNORE INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms)
VALUES (?, ?, ?, ?);''',
        <Object?>[
          r['playlist_id'],
          toTrackId,
          r['sort_order'],
          r['added_at_ms'],
        ],
      );
    }
    await tx.update(
      'DELETE FROM playlist_items WHERE track_id = ?;',
      <Object?>[fromTrackId],
    );

    // 2. track_categories: preserve manual/exclusion choices.
    final tcRows = await tx.select(
      'SELECT category_id, source, is_excluded, updated_at_ms '
      'FROM track_categories WHERE track_id = ?;',
      <Object?>[fromTrackId],
    );
    for (final r in tcRows) {
      await tx.execute(
        '''
INSERT OR IGNORE INTO track_categories(track_id, category_id, source, is_excluded, updated_at_ms)
VALUES (?, ?, ?, ?, ?);''',
        <Object?>[
          toTrackId,
          r['category_id'],
          r['source'],
          r['is_excluded'],
          r['updated_at_ms'],
        ],
      );
    }
    await tx.update(
      'DELETE FROM track_categories WHERE track_id = ?;',
      <Object?>[fromTrackId],
    );

    // 3. play_history & playback_context_items.
    await tx.update(
      'UPDATE play_history SET track_id = ? WHERE track_id = ?;',
      <Object?>[toTrackId, fromTrackId],
    );
    await tx.update(
      'UPDATE playback_context_items SET track_id = ? WHERE track_id = ?;',
      <Object?>[toTrackId, fromTrackId],
    );

    // 4. track_lyrics (preserve manual copy if destination has none).
    final srcLyrics = await tx.select(
      'SELECT * FROM track_lyrics WHERE track_id = ?;',
      <Object?>[fromTrackId],
    );
    if (srcLyrics.isNotEmpty) {
      final dstLyrics = await tx.select(
        'SELECT manual_imported_filename FROM track_lyrics WHERE track_id = ?;',
        <Object?>[toTrackId],
      );
      if (dstLyrics.isEmpty) {
        final s = srcLyrics.first;
        await tx.execute(
          '''
INSERT OR IGNORE INTO track_lyrics(
  track_id, manual_imported_filename, manual_imported_at_ms,
  auto_external_relpath, auto_file_mtime_ns, detected_encoding,
  last_parse_error, updated_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?);''',
          <Object?>[
            toTrackId,
            s['manual_imported_filename'],
            s['manual_imported_at_ms'],
            s['auto_external_relpath'],
            s['auto_file_mtime_ns'],
            s['detected_encoding'],
            s['last_parse_error'],
            nowMs,
          ],
        );
      }
      await tx.update(
        'DELETE FROM track_lyrics WHERE track_id = ?;',
        <Object?>[fromTrackId],
      );
    }
  }

  Future<void> _cleanupEmptyRestoreAnchorsTx(
    FideluneWriteTx tx,
    Set<String> anchorAlbumIds,
  ) async {
    for (final anchorId in anchorAlbumIds) {
      final rem = await tx.select(
        'SELECT COUNT(*) AS cnt FROM tracks WHERE native_album_id = ?;',
        <Object?>[anchorId],
      );
      final count = (rem.first['cnt'] as int?) ?? 0;
      if (count == 0) {
        await tx.update(
          "DELETE FROM albums WHERE album_id = ? AND status = 'restore_anchor';",
          <Object?>[anchorId],
        );
      }
    }
  }

  /// Atomically promotes `pending_album_favorites` ONLY when 100% of an anchor's
  /// tracks match 1-to-1 with ALL active tracks of a single active native album
  /// (§8: never promotes partial matches!).
  Future<void> _promoteEligiblePendingAlbumFavorites({
    required Set<String> affectedAlbumIds,
  }) async {
    final pendingRows = await _db.selectMaps(
      'SELECT pending_id, restore_id, anchor_json, favorited_at_ms '
      'FROM pending_album_favorites;',
    );
    if (pendingRows.isEmpty) return;

    final nowMs = _nowMs();

    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final row in pendingRows) {
          final pendingId = row['pending_id']! as String;
          final anchorJson = row['anchor_json']! as String;
          final favAtMs = (row['favorited_at_ms'] as int?) ?? nowMs;

          Map<String, Object?> decoded;
          try {
            final raw = jsonDecode(anchorJson);
            if (raw is! Map<String, Object?>) continue;
            decoded = raw;
          } catch (_) {
            continue;
          }

          final rawAnchors = decoded['anchor_tracks'];
          if (rawAnchors is! List || rawAnchors.isEmpty) {
            continue;
          }

          final anchorTracks = <Map<String, Object?>>[
            for (final item in rawAnchors)
              if (item is Map<String, Object?>) item,
          ];
          if (anchorTracks.length != rawAnchors.length) continue;

          // Match each anchor track to active native tracks by verified full
          // content hash + size + track type + CUE segment boundaries.
          final candidateAlbumSets = <Set<String>>[];
          final matchedTrackIdsPerAnchor = <Set<String>>[];
          var allMatched = true;

          for (final anchor in anchorTracks) {
            final fullHash = anchor['full_content_hash'] as String?;
            final sizeBytes = anchor['file_size_bytes'] as int?;
            final isCue = (anchor['is_cue_track'] as bool?) ?? false;
            final cueTrackNo = (anchor['cue_track_no'] as int?) ?? 0;
            final startFrame = (anchor['start_frame'] as int?) ?? 0;
            final endFrame = anchor['end_frame'] as int?;
            final pregapStart = anchor['pregap_start_frame'] as int?;
            final sampleRate = anchor['sample_rate'] as int?;

            if (fullHash == null || fullHash.isEmpty || sizeBytes == null) {
              allMatched = false;
              break;
            }

            final matchingRows = await tx.select(
              '''
SELECT t.track_id, t.native_album_id, t.is_cue_track, t.cue_track_no,
       t.start_frame, t.end_frame, t.pregap_start_frame, pf.sample_rate
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.status = 'active'
  AND pf.status = 'active'
  AND pf.file_size_bytes = ?
  AND pf.full_content_hash = ?
  AND a.album_kind = 'native'
  AND a.status = 'active';''',
              <Object?>[sizeBytes, fullHash],
            );

            final albumIds = <String>{};
            final trackIds = <String>{};
            for (final mr in matchingRows) {
              final rIsCue = ((mr['is_cue_track'] as int?) ?? 0) != 0;
              final rCueNo = (mr['cue_track_no'] as int?) ?? 0;
              final rStart = (mr['start_frame'] as int?) ?? 0;
              final rEnd = mr['end_frame'] as int?;
              final rPregap = mr['pregap_start_frame'] as int?;
              final rSr = (mr['sample_rate'] as int?) ?? 0;

              if (rIsCue != isCue) continue;
              if (sampleRate != null && sampleRate > 0 && rSr != sampleRate) {
                continue;
              }
              if (isCue) {
                if (rCueNo != cueTrackNo ||
                    rStart != startFrame ||
                    rEnd != endFrame ||
                    rPregap != pregapStart) {
                  continue;
                }
              } else {
                if (rCueNo != 0 || rStart != 0) continue;
                if (endFrame != null && rEnd != null && rEnd != endFrame) {
                  continue;
                }
              }
              albumIds.add(mr['native_album_id']! as String);
              trackIds.add(mr['track_id']! as String);
            }

            if (albumIds.isEmpty) {
              allMatched = false;
              break;
            }
            candidateAlbumSets.add(albumIds);
            matchedTrackIdsPerAnchor.add(trackIds);
          }

          if (!allMatched || candidateAlbumSets.isEmpty) {
            continue;
          }

          // Compute intersection of native albums containing all anchor tracks.
          var commonAlbums = Set<String>.of(candidateAlbumSets.first);
          for (var i = 1; i < candidateAlbumSets.length; i++) {
            commonAlbums = commonAlbums.intersection(candidateAlbumSets[i]);
          }
          // Must resolve to a SINGLE unambiguous native album whose complete
          // active track set matches 1-to-1 with anchorTracks!
          if (commonAlbums.length != 1) {
            continue;
          }
          final targetAlbumId = commonAlbums.first;

          final albumTrackCountRows = await tx.select(
            'SELECT COUNT(*) AS cnt FROM tracks '
            "WHERE native_album_id = ? AND status = 'active';",
            <Object?>[targetAlbumId],
          );
          final totalActiveTracks =
              (albumTrackCountRows.first['cnt'] as int?) ?? 0;
          if (totalActiveTracks != anchorTracks.length) {
            continue;
          }

          // Verify distinct tracks in targetAlbumId cover all anchorTracks.
          final targetTrackIds = <String>{};
          for (final tSet in matchedTrackIdsPerAnchor) {
            final inAlbum = await tx.select(
              '''
SELECT track_id FROM tracks
WHERE native_album_id = ? AND status = 'active'
  AND track_id IN (${List<String>.filled(tSet.length, '?').join(', ')});''',
              <Object?>[targetAlbumId, ...tSet],
            );
            if (inAlbum.isEmpty) {
              targetTrackIds.clear();
              break;
            }
            targetTrackIds.add(inAlbum.first['track_id']! as String);
          }
          if (targetTrackIds.length != anchorTracks.length) {
            continue;
          }

          // Complete 1-to-1 match verified: atomically promote!
          final existingFav = await tx.select(
            'SELECT album_id FROM album_favorites WHERE album_id = ?;',
            <Object?>[targetAlbumId],
          );
          if (existingFav.isEmpty) {
            await tx.insert(
              'INSERT INTO album_favorites(album_id, favorited_at_ms) '
              'VALUES (?, ?);',
              <Object?>[targetAlbumId, favAtMs],
            );
            await tx.update(
              'UPDATE albums SET favorite_rev = favorite_rev + 1, '
              'updated_at_ms = ? WHERE album_id = ?;',
              <Object?>[nowMs, targetAlbumId],
            );
          }

          await tx.update(
            'DELETE FROM pending_album_favorites WHERE pending_id = ?;',
            <Object?>[pendingId],
          );
          affectedAlbumIds.add(targetAlbumId);
          tx.markTablesChanged(
            const <String>[
              'album_favorites',
              'albums',
              'pending_album_favorites',
            ],
          );
        }
      },
      fullSync: true,
    );
  }

  // ---------------------------------------------------------------------------
  // CUE-Only Re-Parse & Segment Rebind Preservation (§4)
  // ---------------------------------------------------------------------------

  Future<void> _refreshCueOnlyFiles({
    required Set<String> fileIds,
    required Map<String, PhysicalFileRow> oldFilesById,
    required Map<String, _ParsedCueBundle> cueBundleByAudioPath,
    required Set<String> affectedAlbumIds,
    required List<_PendingScanIssue> issues,
  }) async {
    final nowMs = _nowMs();

    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final fid in fileIds) {
          final file = oldFilesById[fid];
          if (file == null) continue;
          final bundle = cueBundleByAudioPath[file.sourceUri];
          if (bundle == null) {
            // CUE sheet temporarily missing/unreadable: do not destroy valid
            // track mapping (§4).
            issues.add(
              _PendingScanIssue(
                issueCode: 'cue_sheet_missing_or_invalid',
                relativePath: file.cueRelativePath ?? file.sourceUri,
                detailMessage:
                    'CUE sheet missing or invalid; preserving last valid track mapping.',
                createdAtMs: nowMs,
              ),
            );
            continue;
          }

          final resolved = CueParser.resolveIntervals(
            bundle.sheet,
            <String, CueAudioFileMetrics>{
              file.sourceUri: CueAudioFileMetrics(
                sampleRate: file.sampleRate,
                totalPcmFrames: file.totalPcmFrames,
                isExactFrameCount: true,
              ),
            },
          );
          if (!resolved.isSuccess) {
            issues.add(
              _PendingScanIssue(
                issueCode: 'cue_reparse_failed',
                relativePath: bundle.cueEntry.relativePath,
                detailMessage: resolved.errors.join('; '),
                createdAtMs: nowMs,
              ),
            );
            continue;
          }

          final existingRows = await tx.select(
            "SELECT * FROM tracks WHERE file_id = ? AND status = 'active';",
            <Object?>[fid],
          );
          final existingTracks =
              existingRows.map(TrackRow.fromMap).toList(growable: false);
          if (existingTracks.isEmpty) continue;

          final nativeAlbumId = existingTracks.first.nativeAlbumId;
          affectedAlbumIds.add(nativeAlbumId);

          final newSegments = resolved.tracks
              .where((t) => t.audioRelPath == file.sourceUri)
              .toList(growable: false);
          final matchedOldIds = <String>{};
          final audioBadge = AudioBadgeClassifier.classifyTrack(
            isLossless: file.isLossless,
            isDsd: file.isDsd,
            sampleRate: file.sampleRate,
            bitDepth: file.bitDepth,
          );

          for (final seg in newSegments) {
            final exactOld = existingTracks.where(
              (ot) =>
                  ot.isCueTrack &&
                  ot.cueTrackNo == seg.cueTrackNo &&
                  ot.startFrame == seg.startFrame &&
                  ot.endFrame == seg.endFrame &&
                  ot.pregapStartFrame == seg.pregapStartFrame,
            );
            if (exactOld.length == 1) {
              // Exact segment match -> preserve track_id & all org assets (§4).
              final keep = exactOld.first;
              matchedOldIds.add(keep.trackId);
              await tx.update(
                '''
UPDATE tracks
SET title_raw = ?,
    artist_raw = ?,
    duration_ms = ?,
    updated_at_ms = ?
WHERE track_id = ?;''',
                <Object?>[
                  seg.title.trim().isNotEmpty ? seg.title.trim() : keep.titleRaw,
                  seg.performer.trim().isNotEmpty
                      ? seg.performer.trim()
                      : keep.artistRaw,
                  seg.durationMs,
                  nowMs,
                  keep.trackId,
                ],
              );
            } else {
              // Changed boundary or new segment -> create fresh track_id (§4).
              final newTrackId = _uuid.v4();
              await tx.insert(
                '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, is_cue_track, cue_track_no,
  start_frame, end_frame, pregap_start_frame, title_raw, artist_raw,
  album_raw, album_artist_raw, composer_raw, genre_raw, year,
  disc_number, disc_total, track_number, track_total, duration_ms,
  audio_badge, artwork_sha256, has_embedded_lyrics, status,
  added_at_ms, updated_at_ms
) VALUES (
  ?, ?, ?, 1, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, ?, ?, ?,
  ?, ?, 0, 'active',
  ?, ?
);''',
                <Object?>[
                  newTrackId,
                  fid,
                  nativeAlbumId,
                  seg.cueTrackNo,
                  seg.startFrame,
                  seg.endFrame,
                  seg.pregapStartFrame,
                  seg.title.trim().isNotEmpty
                      ? seg.title.trim()
                      : 'Track ${seg.cueTrackNo.toString().padLeft(2, '0')}',
                  seg.performer.trim(),
                  (bundle.sheet.title ?? '').trim(),
                  (bundle.sheet.performer ?? '').trim(),
                  (seg.songwriter ?? '').trim(),
                  (bundle.sheet.genre ?? '').trim(),
                  bundle.sheet.year,
                  bundle.sheet.discNumber ?? 1,
                  bundle.sheet.totalDiscs,
                  seg.cueTrackNo,
                  newSegments.length,
                  seg.durationMs,
                  audioBadge,
                  file.artworkSha256,
                  nowMs,
                  nowMs,
                ],
              );
            }
          }

          // Retire unmatched old segments without deleting references (§4).
          for (final ot in existingTracks) {
            if (!matchedOldIds.contains(ot.trackId)) {
              await tx.update(
                "UPDATE tracks SET status = 'retired', updated_at_ms = ? "
                'WHERE track_id = ?;',
                <Object?>[nowMs, ot.trackId],
              );
              await tx.update(
                'DELETE FROM search_docs_meta '
                "WHERE entity_type = 'track' AND entity_id = ?;",
                <Object?>[ot.trackId],
              );
            }
          }

          await tx.update(
            '''
UPDATE physical_files
SET cue_relative_path = ?,
    cue_sha256 = ?,
    cue_size_bytes = ?,
    cue_mtime_ns = ?,
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ?;''',
            <Object?>[
              bundle.cueEntry.relativePath,
              bundle.cueSha256,
              bundle.cueEntry.fileSizeBytes,
              bundle.cueEntry.mtimeNs,
              nowMs,
              fid,
            ],
          );

          await _syncSearchDocsForFileTracksTx(tx, fid);
        }

        tx.markTablesChanged(
          const <String>['physical_files', 'tracks', 'search_docs_meta'],
        );
      },
      fullSync: true,
    );
  }

  // ---------------------------------------------------------------------------
  // Auto Categories, Folder Suggestions, External Lyrics & Aux Files
  // ---------------------------------------------------------------------------

  Future<void> _autoExtractTrackCategoriesTx(
    FideluneWriteTx tx, {
    required String trackId,
    required String artistRaw,
    required String albumArtistRaw,
    required String composerRaw,
    required String genreRaw,
    required int nowMs,
  }) async {
    final personTokens = <String, ({String display, String roleHint})>{};
    void addPersons(String raw, String role) {
      if (raw.trim().isEmpty) return;
      for (final part in raw.split(_kMultiValueTagSplitter)) {
        final trimmed = part.trim();
        final norm = normalizeName(trimmed);
        if (norm.isEmpty) continue;
        personTokens.putIfAbsent(
          norm,
          () => (display: trimmed, roleHint: role),
        );
      }
    }

    addPersons(artistRaw, 'artist');
    addPersons(albumArtistRaw, 'album_artist');
    addPersons(composerRaw, 'composer');

    for (final entry in personTokens.entries) {
      await _linkAutoCategoryTx(
        tx,
        trackId: trackId,
        dimension: 'person_group',
        nameDisplay: entry.value.display,
        nameNorm: entry.key,
        roleHint: entry.value.roleHint,
        nowMs: nowMs,
      );
    }

    if (genreRaw.trim().isNotEmpty) {
      final seenGenres = <String>{};
      for (final part in genreRaw.split(_kGenreSplitter)) {
        final trimmed = part.trim();
        final norm = normalizeName(trimmed);
        if (norm.isEmpty || !seenGenres.add(norm)) continue;
        await _linkAutoCategoryTx(
          tx,
          trackId: trackId,
          dimension: 'genre',
          nameDisplay: trimmed,
          nameNorm: norm,
          roleHint: null,
          nowMs: nowMs,
        );
      }
    }
  }

  Future<void> _linkAutoCategoryTx(
    FideluneWriteTx tx, {
    required String trackId,
    required String dimension,
    required String nameDisplay,
    required String nameNorm,
    required String? roleHint,
    required int nowMs,
  }) async {
    // Honor persistent `remove_category` correction rule (§3 & §5).
    final suppressedRule = await tx.select(
      '''
SELECT rule_id FROM correction_rules
WHERE is_active = 1
  AND rule_type = 'remove_category'
  AND target_dimension = ?
  AND target_name_norm = ?
LIMIT 1;''',
      <Object?>[dimension, nameNorm],
    );
    if (suppressedRule.isNotEmpty) {
      return;
    }

    // Check existing active category.
    final catRows = await tx.select(
      '''
SELECT category_id FROM categories
WHERE dimension = ? AND name_norm = ? AND status = 'active'
LIMIT 1;''',
      <Object?>[dimension, nameNorm],
    );

    final String categoryId;
    if (catRows.isNotEmpty) {
      categoryId = catRows.first['category_id']! as String;
    } else {
      // Double-check suppressed categories table directly too.
      final supCat = await tx.select(
        '''
SELECT category_id FROM categories
WHERE dimension = ? AND name_norm = ? AND status = 'suppressed'
LIMIT 1;''',
        <Object?>[dimension, nameNorm],
      );
      if (supCat.isNotEmpty) {
        return;
      }

      categoryId = _uuid.v4();
      await tx.insert(
        '''
INSERT INTO categories(
  category_id, dimension, name_display, name_norm, role_hint,
  source, status, created_at_ms, updated_at_ms
) VALUES (?, ?, ?, ?, ?, 'auto_tag', 'active', ?, ?);''',
        <Object?>[
          categoryId,
          dimension,
          nameDisplay,
          nameNorm,
          roleHint,
          nowMs,
          nowMs,
        ],
      );

      final entityType =
          dimension == 'genre' ? 'category_genre' : 'category_person';
      await tx.execute(
        '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
) VALUES (?, ?, 'local', ?, ?, '')
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm;''',
        <Object?>[
          entityType,
          categoryId,
          nameNorm,
          normalizeName(roleHint ?? ''),
        ],
      );
    }

    // Honor `is_excluded = 1` and `source = 'manual'` via INSERT OR IGNORE!
    await tx.execute(
      '''
INSERT OR IGNORE INTO track_categories(
  track_id, category_id, source, is_excluded, updated_at_ms
) VALUES (?, ?, 'auto_tag', 0, ?);''',
      <Object?>[trackId, categoryId, nowMs],
    );
  }

  Future<void> _insertPendingFolderSuggestionsTx(
    FideluneWriteTx tx, {
    required String audioRelPath,
    required int nowMs,
  }) async {
    final parentDir = SafePathNormalizer.parentFolder(audioRelPath);
    if (parentDir.isEmpty) return;

    final segments = parentDir.split('/');
    // Suggest ancestor folder names (e.g. top-level artist/genre folder) as
    // `pending` ONLY — never auto-creating categories (§5).
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i].trim();
      if (seg.isEmpty || DiscFolderClassifier.isCanonicalDiscFolder(seg)) {
        continue;
      }
      // Only suggest ancestor directories above the album leaf folder (or
      // single top-level directory if depth >= 2).
      if (segments.length >= 2 && i == segments.length - 1) continue;

      final norm = normalizeName(seg);
      if (norm.isEmpty) continue;
      final folderPath = segments.sublist(0, i + 1).join('/');

      await tx.execute(
        '''
INSERT OR IGNORE INTO folder_category_suggestions(
  suggestion_id, folder_rel_path, dimension, suggested_name, suggested_norm,
  status, created_at_ms
) VALUES (?, ?, 'person_group', ?, ?, 'pending', ?);''',
        <Object?>[_uuid.v4(), folderPath, seg, norm, nowMs],
      );
    }
  }

  Future<void> _syncAuxFilesAndAutoLyrics({
    required _StageASnapshot snapshot,
    required Set<String> affectedAlbumIds,
  }) async {
    final nowMs = _nowMs();

    // Group snapshot lyric, ripLog, and cover entries by parent directory.
    final lyricsByDir = <String, List<SnapshotEntry>>{};
    for (final e in snapshot.lyricEntries.values) {
      final dir = SafePathNormalizer.parentFolder(e.relativePath);
      lyricsByDir.putIfAbsent(dir, () => <SnapshotEntry>[]).add(e);
    }

    final auxByDir = <String, List<({String kind, SnapshotEntry entry})>>{};
    for (final e in snapshot.ripLogEntries.values) {
      final dir = SafePathNormalizer.parentFolder(e.relativePath);
      auxByDir
          .putIfAbsent(dir, () => <({String kind, SnapshotEntry entry})>[])
          .add((kind: 'rip_log', entry: e));
    }
    for (final e in snapshot.coverEntries.values) {
      final dir = SafePathNormalizer.parentFolder(e.relativePath);
      auxByDir
          .putIfAbsent(dir, () => <({String kind, SnapshotEntry entry})>[])
          .add((kind: 'folder_cover', entry: e));
    }

    await _db.runWriteTransaction<void>(
      (tx) async {
        // 1. Sync auto external lyrics for active local tracks (never touching
        //    `manual_imported_filename`!).
        final activeTrackRows = await tx.select('''
SELECT t.track_id, pf.source_uri
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status = 'active';
''');

        for (final row in activeTrackRows) {
          final trackId = row['track_id']! as String;
          final audioRel = row['source_uri']! as String;
          final dir = SafePathNormalizer.parentFolder(audioRel);
          final dirLyrics = lyricsByDir[dir];
          if (dirLyrics == null || dirLyrics.isEmpty) {
            if (snapshot.completedFullEnum) {
              await tx.update(
                '''
UPDATE track_lyrics
SET auto_external_relpath = NULL,
    auto_file_mtime_ns = NULL,
    updated_at_ms = ?
WHERE track_id = ? AND auto_external_relpath IS NOT NULL;''',
                <Object?>[nowMs, trackId],
              );
            }
            continue;
          }

          final selection = LyricsResolver.selectSource(
            trackAudioRelPath: audioRel,
            externalCandidateRelPaths: dirLyrics.map((e) => e.relativePath),
          );
          if (selection.sourceKind == LyricsSourceKind.externalAuto &&
              selection.resolvedExternalRelPath != null) {
            final matched = snapshot.lyricEntries[selection.resolvedExternalRelPath!];
            await tx.execute(
              '''
INSERT INTO track_lyrics(
  track_id, auto_external_relpath, auto_file_mtime_ns, updated_at_ms
) VALUES (?, ?, ?, ?)
ON CONFLICT(track_id) DO UPDATE SET
  auto_external_relpath = excluded.auto_external_relpath,
  auto_file_mtime_ns = excluded.auto_file_mtime_ns,
  updated_at_ms = excluded.updated_at_ms;''',
              <Object?>[
                trackId,
                selection.resolvedExternalRelPath,
                matched?.mtimeNs,
                nowMs,
              ],
            );
          } else if (selection.isAmbiguous) {
            await tx.execute(
              '''
INSERT INTO track_lyrics(
  track_id, auto_external_relpath, auto_file_mtime_ns, last_parse_error, updated_at_ms
) VALUES (?, NULL, NULL, 'ambiguous_external_lyrics', ?)
ON CONFLICT(track_id) DO UPDATE SET
  auto_external_relpath = NULL,
  auto_file_mtime_ns = NULL,
  last_parse_error = excluded.last_parse_error,
  updated_at_ms = excluded.updated_at_ms;''',
              <Object?>[trackId, nowMs],
            );
          }
        }

        // 2. Sync album_aux_files (`rip_log`, `folder_cover`) for active native albums.
        final albumRows = await tx.select('''
SELECT album_id, folder_rel_path
FROM albums
WHERE source_type = 'local'
  AND album_kind = 'native'
  AND status = 'active';
''');
        for (final row in albumRows) {
          final albumId = row['album_id']! as String;
          final folderRel = (row['folder_rel_path'] as String?) ?? '';
          final auxItems = auxByDir[folderRel];
          final seenPaths = <String>{};

          if (auxItems != null) {
            for (final item in auxItems) {
              seenPaths.add(item.entry.relativePath);
              await tx.execute(
                '''
INSERT INTO album_aux_files(
  aux_id, album_id, aux_kind, relative_path, file_size_bytes, mtime_ns
) VALUES (?, ?, ?, ?, ?, ?)
ON CONFLICT(album_id, relative_path) DO UPDATE SET
  aux_kind = excluded.aux_kind,
  file_size_bytes = excluded.file_size_bytes,
  mtime_ns = excluded.mtime_ns;''',
                <Object?>[
                  _uuid.v4(),
                  albumId,
                  item.kind,
                  item.entry.relativePath,
                  item.entry.fileSizeBytes,
                  item.entry.mtimeNs,
                ],
              );
            }
          }

          if (snapshot.completedFullEnum &&
              !_isUnderInaccessible(folderRel, snapshot.inaccessiblePaths)) {
            final existingAux = await tx.select(
              'SELECT aux_id, relative_path FROM album_aux_files '
              'WHERE album_id = ?;',
              <Object?>[albumId],
            );
            for (final ex in existingAux) {
              final rel = ex['relative_path']! as String;
              if (!seenPaths.contains(rel)) {
                await tx.update(
                  'DELETE FROM album_aux_files WHERE aux_id = ?;',
                  <Object?>[ex['aux_id']],
                );
              }
            }
          }
        }

        tx.markTablesChanged(const <String>['track_lyrics', 'album_aux_files']);
      },
      fullSync: false,
    );
  }

  // ---------------------------------------------------------------------------
  // Stage C: Missing Files, Custom Folder Sync, Derived Album State, scan_runs
  // ---------------------------------------------------------------------------

  Future<int> _markFilesMissing({
    required Set<String> fileIds,
    required Set<String> affectedAlbumIds,
  }) async {
    if (fileIds.isEmpty) return 0;
    final nowMs = _nowMs();
    var marked = 0;

    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final fid in fileIds) {
          // NEVER overwrite replaced_conflict or deleted_physical (§3)!
          final updated = await tx.update(
            '''
UPDATE physical_files
SET status = 'missing_file',
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ?
  AND status IN ('active', 'corrupt_unreadable');''',
            <Object?>[nowMs, fid],
          );
          if (updated > 0) {
            marked++;
            await _deleteTrackSearchDocsForFileTx(tx, fid);
            final albumRows = await tx.select(
              'SELECT DISTINCT native_album_id FROM tracks WHERE file_id = ?;',
              <Object?>[fid],
            );
            for (final ar in albumRows) {
              if (ar['native_album_id'] is String) {
                affectedAlbumIds.add(ar['native_album_id']! as String);
              }
            }
          }
        }
        if (marked > 0) {
          tx.markTablesChanged(
            const <String>['physical_files', 'search_docs_meta'],
          );
        }
      },
      fullSync: true,
    );

    return marked;
  }

  Future<void> _syncCustomFolderAlbums({
    required _StageASnapshot snapshot,
    required Set<String> affectedAlbumIds,
  }) async {
    final customRows = await _db.selectMaps('''
SELECT album_id, folder_rel_path, status
FROM albums
WHERE source_type = 'local'
  AND album_kind = 'custom_folder'
  AND status IN ('active', 'missing_folder');
''');
    if (customRows.isEmpty) return;

    final nowMs = _nowMs();
    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final row in customRows) {
          final albumId = row['album_id']! as String;
          final folderRel = (row['folder_rel_path'] as String?) ?? '';
          final currentStatus = row['status']! as String;

          final folderExists = folderRel.isEmpty ||
              snapshot.directories.contains(folderRel);

          if (!folderExists) {
            if (snapshot.completedFullEnum &&
                !_isUnderInaccessible(folderRel, snapshot.inaccessiblePaths)) {
              if (currentStatus != 'missing_folder') {
                await tx.update(
                  "UPDATE albums SET status = 'missing_folder', updated_at_ms = ? "
                  'WHERE album_id = ?;',
                  <Object?>[nowMs, albumId],
                );
              }
              await tx.update(
                'DELETE FROM album_links WHERE album_id = ?;',
                <Object?>[albumId],
              );
              await tx.update(
                'DELETE FROM search_docs_meta '
                "WHERE entity_type = 'album' AND entity_id = ?;",
                <Object?>[albumId],
              );
              affectedAlbumIds.add(albumId);
            }
            continue;
          }

          // Folder exists -> restore active status if previously missing_folder.
          if (currentStatus != 'active') {
            await tx.update(
              "UPDATE albums SET status = 'active', updated_at_ms = ? "
              'WHERE album_id = ?;',
              <Object?>[nowMs, albumId],
            );
          }

          // Recursively sync `album_links` using BINARY range (NEVER LIKE!).
          await tx.update(
            'DELETE FROM album_links WHERE album_id = ?;',
            <Object?>[albumId],
          );

          final List<Map<String, Object?>> memberTracks;
          if (folderRel.isEmpty) {
            memberTracks = await tx.select('''
SELECT t.track_id
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status <> 'deleted_physical'
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;
''');
          } else {
            memberTracks = await tx.select(
              '''
SELECT t.track_id
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status <> 'deleted_physical'
  AND pf.source_uri >= ? || '/'
  AND pf.source_uri < ? || '0'
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;''',
              <Object?>[folderRel, folderRel],
            );
          }

          for (final mt in memberTracks) {
            await tx.insert(
              'INSERT OR IGNORE INTO album_links(album_id, track_id, added_at_ms) '
              'VALUES (?, ?, ?);',
              <Object?>[albumId, mt['track_id'], nowMs],
            );
          }

          affectedAlbumIds.add(albumId);
        }

        tx.markTablesChanged(
          const <String>['albums', 'album_links', 'search_docs_meta'],
        );
      },
      fullSync: true,
    );
  }

  Future<void> _refreshAlbumDerivedState(Set<String> albumIds) async {
    if (albumIds.isEmpty) return;
    final nowMs = _nowMs();

    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final albumId in albumIds) {
          final albumRows = await tx.select(
            'SELECT * FROM albums WHERE album_id = ?;',
            <Object?>[albumId],
          );
          if (albumRows.isEmpty) continue;
          final album = AlbumRow.fromMap(albumRows.first);

          final trackRows = await tx.select(
            '''
SELECT t.audio_badge,
       t.artwork_sha256,
       pf.file_id,
       pf.status AS pf_status,
       pf.codec AS pf_codec,
       pf.file_size_bytes,
       pf.full_content_hash,
       pf.is_cue_image,
       pf.cue_relative_path,
       pf.cue_size_bytes,
       pf.cue_sha256,
       pf.artwork_sha256 AS pf_art
FROM album_tracks m
JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE m.album_id = ?
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;''',
            <Object?>[albumId],
          );

          final badges = <String>[];
          String? coverSha = album.coverArtworkSha256;
          for (final r in trackRows) {
            badges.add((r['audio_badge'] as String?) ?? 'none');
            coverSha ??=
                (r['artwork_sha256'] as String?) ?? (r['pf_art'] as String?);
          }
          final badgeFlags =
              AudioBadgeClassifier.aggregateAlbumBadgeFlags(badges);

          String? contentSizeSig;
          String? contentFullSig;

          if (album.isNative && album.status == 'active' && trackRows.isNotEmpty) {
            final sigs = _computeNativeAlbumSignatures(trackRows);
            contentSizeSig = sigs.sizeSig;
            contentFullSig = sigs.fullSig;
          }

          await tx.update(
            '''
UPDATE albums
SET badge_flags = ?,
    cover_artwork_sha256 = ?,
    content_size_sig = ?,
    content_full_sig = ?,
    updated_at_ms = MAX(updated_at_ms, ?)
WHERE album_id = ?;''',
            <Object?>[
              badgeFlags,
              coverSha,
              contentSizeSig,
              contentFullSig,
              nowMs,
              albumId,
            ],
          );

          // Sync album entry in `search_docs_meta`.
          if (album.status == 'active') {
            final extraParts = <String>[
              if (album.titleRaw.isNotEmpty &&
                  album.titleRaw != album.titleDisplay)
                album.titleRaw,
              if (album.recordLabelRaw != null &&
                  album.recordLabelRaw!.isNotEmpty)
                album.recordLabelRaw!,
              if (album.year != null) '${album.year}',
            ];
            await tx.execute(
              '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
) VALUES ('album', ?, ?, ?, ?, ?)
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  source_type = excluded.source_type,
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm,
  extra_norm = excluded.extra_norm;''',
              <Object?>[
                albumId,
                album.sourceType,
                normalizeName(album.titleDisplay),
                normalizeName(album.artistDisplay),
                normalizeName(extraParts.join(' ')),
              ],
            );
          } else {
            await tx.update(
              'DELETE FROM search_docs_meta '
              "WHERE entity_type = 'album' AND entity_id = ?;",
              <Object?>[albumId],
            );
          }
        }

        tx.markTablesChanged(const <String>['albums', 'search_docs_meta']);
      },
      fullSync: false,
    );
  }

  /// Computes Level-1 `content_size_sig` and Level-3 `content_full_sig` aligned
  /// with `CorrectionAndRecoveryService` (§5).
  static ({String? sizeSig, String? fullSig}) _computeNativeAlbumSignatures(
    List<Map<String, Object?>> trackRows,
  ) {
    final audioSizeByFileId = <String, int>{};
    final audioFullByFileId = <String, String?>{};
    final cueSizeByPath = <String, int?>{};
    final cueShaByPath = <String, String?>{};

    for (final r in trackRows) {
      final status = r['pf_status'] as String?;
      final codec = r['pf_codec'] as String?;
      if (status != 'active' || codec == 'unreadable') {
        return (sizeSig: null, fullSig: null);
      }
      final fid = r['file_id']! as String;
      audioSizeByFileId[fid] = (r['file_size_bytes'] as int?) ?? 0;
      audioFullByFileId[fid] = r['full_content_hash'] as String?;

      final isCue = ((r['is_cue_image'] as int?) ?? 0) != 0;
      if (isCue) {
        final cuePath = r['cue_relative_path'] as String?;
        if (cuePath == null || cuePath.isEmpty) {
          return (sizeSig: null, fullSig: null);
        }
        cueSizeByPath[cuePath] = r['cue_size_bytes'] as int?;
        cueShaByPath[cuePath] = r['cue_sha256'] as String?;
      }
    }

    if (audioSizeByFileId.isEmpty) {
      return (sizeSig: null, fullSig: null);
    }

    final audioSizes = audioSizeByFileId.values.toList()..sort();
    final cueSizes = <int>[];
    for (final s in cueSizeByPath.values) {
      if (s == null) return (sizeSig: null, fullSig: null);
      cueSizes.add(s);
    }
    cueSizes.sort();

    final canonicalSizeKey =
        'v1|a=${audioSizes.length}:${audioSizes.join(',')}'
        '|c=${cueSizes.length}:${cueSizes.join(',')}';
    final sizeSig = sha256.convert(utf8.encode(canonicalSizeKey)).toString();

    final audioTokens = <String>[];
    for (final e in audioSizeByFileId.entries) {
      final full = audioFullByFileId[e.key];
      if (full == null || full.isEmpty) {
        return (sizeSig: sizeSig, fullSig: null);
      }
      audioTokens.add('${e.value}:$full');
    }
    audioTokens.sort();

    final cueTokens = <String>[];
    for (final e in cueSizeByPath.entries) {
      final sha = cueShaByPath[e.key];
      if (sha == null || sha.isEmpty) {
        return (sizeSig: sizeSig, fullSig: null);
      }
      cueTokens.add('${e.value}:$sha');
    }
    cueTokens.sort();

    final canonicalFullKey =
        'v1|a=${audioTokens.join(',')}|c=${cueTokens.join(',')}';
    final fullSig = sha256.convert(utf8.encode(canonicalFullKey)).toString();
    return (sizeSig: sizeSig, fullSig: fullSig);
  }

  Future<void> _persistScanRunAndIssues({
    required ScanSummary summary,
    required List<_PendingScanIssue> issues,
  }) async {
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.insert(
          '''
INSERT INTO scan_runs(
  scan_run_id, trigger_source, started_at_ms, finished_at_ms,
  completed_full_enum, stat_inspected, file_opens, metadata_parses,
  artwork_decodes, files_added, files_rebound, files_modified,
  files_conflicts, files_missing, errors_count, stage_a_ms, stage_b_ms,
  db_commit_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);''',
          <Object?>[
            summary.scanRunId,
            summary.trigger.wireName,
            summary.startedAtMs,
            summary.finishedAtMs,
            summary.completedFullEnum ? 1 : 0,
            summary.statInspected,
            summary.fileOpens,
            summary.metadataParses,
            summary.artworkDecodes,
            summary.filesAdded,
            summary.filesRebound,
            summary.filesModified,
            summary.filesConflicts,
            summary.filesMissing,
            summary.errorsCount,
            summary.stageAMs,
            summary.stageBMs,
            summary.dbCommitMs,
          ],
        );

        for (final issue in issues) {
          await tx.insert(
            '''
INSERT INTO scan_issues(
  scan_run_id, group_key, issue_code, relative_path, detail_message, created_at_ms
) VALUES (?, ?, ?, ?, ?, ?);''',
            <Object?>[
              summary.scanRunId,
              issue.groupKey,
              issue.issueCode,
              issue.relativePath,
              issue.detailMessage,
              issue.createdAtMs,
            ],
          );
        }

        tx.markTablesChanged(const <String>['scan_runs', 'scan_issues']);
      },
      fullSync: false,
    );
  }

  // ---------------------------------------------------------------------------
  // DB Queries & Utility Helpers
  // ---------------------------------------------------------------------------

  Future<SandboxLayoutInfo> _getLayout() async {
    return _cachedLayout ??= await _fileGateway.initializeSandboxLayout();
  }

  Future<Set<String>> _loadJournalIsolatedPaths() async {
    final rows = await _db.selectMaps(
      'SELECT payload_json FROM fs_operation_journal '
      "WHERE phase IN ('prepared', 'fs_applied');",
    );
    final paths = <String>{};
    for (final row in rows) {
      final raw = row['payload_json'] as String?;
      if (raw == null || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        _collectRelativePathsFromJson(decoded, paths);
      } catch (_) {}
    }
    return paths;
  }

  static void _collectRelativePathsFromJson(Object? node, Set<String> out) {
    if (node is Map<String, Object?>) {
      for (final entry in node.entries) {
        final key = entry.key.toLowerCase();
        final val = entry.value;
        if (val is String &&
            (key.contains('path') || key.contains('uri')) &&
            SafePathNormalizer.isValid(val)) {
          out.add(SafePathNormalizer.normalize(val));
        } else {
          _collectRelativePathsFromJson(val, out);
        }
      }
    } else if (node is List<Object?>) {
      for (final item in node) {
        _collectRelativePathsFromJson(item, out);
      }
    }
  }

  Future<List<PhysicalFileRow>> _loadNonDeletedLocalFiles() async {
    final rows = await _db.selectMaps('''
SELECT * FROM physical_files
WHERE source_type = 'local'
  AND status <> 'deleted_physical';
''');
    return rows.map(PhysicalFileRow.fromMap).toList(growable: false);
  }

  Future<Set<String>> _loadProtectedAssetFileIds() async {
    final rows = await _db.selectMaps('''
SELECT DISTINCT t.file_id
FROM tracks t
WHERE EXISTS (
    SELECT 1 FROM album_tracks atx
    JOIN album_favorites af ON af.album_id = atx.album_id
    WHERE atx.track_id = t.track_id
  )
  OR EXISTS (
    SELECT 1 FROM playlist_items pi WHERE pi.track_id = t.track_id
  )
  OR EXISTS (
    SELECT 1 FROM track_categories tc
    WHERE tc.track_id = t.track_id AND (tc.source = 'manual' OR tc.is_excluded = 1)
  )
  OR EXISTS (
    SELECT 1 FROM track_lyrics tl
    WHERE tl.track_id = t.track_id AND tl.manual_imported_filename IS NOT NULL
  )
  OR EXISTS (
    SELECT 1 FROM play_history ph WHERE ph.track_id = t.track_id
  )
  OR t.has_ever_played = 1
  OR EXISTS (
    SELECT 1 FROM correction_rules cr
    WHERE cr.is_active = 1 AND cr.target_album_id = t.native_album_id
  );
''');
    return <String>{
      for (final r in rows)
        if (r['file_id'] is String) r['file_id']! as String,
    };
  }

  Future<Set<String>> _loadRestoreAnchorAlbumIds() async {
    final rows = await _db.selectMaps(
      "SELECT album_id FROM albums WHERE status = 'restore_anchor';",
    );
    return <String>{
      for (final r in rows)
        if (r['album_id'] is String) r['album_id']! as String,
    };
  }

  Future<Map<String, Set<String>>> _loadFileNativeAlbumIds() async {
    final rows = await _db.selectMaps(
      'SELECT DISTINCT file_id, native_album_id FROM tracks;',
    );
    final map = <String, Set<String>>{};
    for (final r in rows) {
      final fid = r['file_id'] as String?;
      final aid = r['native_album_id'] as String?;
      if (fid != null && aid != null) {
        map.putIfAbsent(fid, () => <String>{}).add(aid);
      }
    }
    return map;
  }

  Future<void> _syncSearchDocsForFileTracksTx(
    FideluneWriteTx tx,
    String fileId,
  ) async {
    final rows = await tx.select(
      '''
SELECT t.track_id,
       pf.source_type,
       t.title_raw,
       t.artist_raw,
       t.album_raw,
       t.album_artist_raw,
       t.composer_raw,
       t.genre_raw,
       a.title_display AS native_album_title
FROM tracks t
JOIN physical_files pf
  ON pf.file_id = t.file_id
 AND pf.status = 'active'
 AND pf.codec <> 'unreadable'
JOIN albums a
  ON a.album_id = t.native_album_id
 AND a.status = 'active'
WHERE t.file_id = ?
  AND t.status = 'active';''',
      <Object?>[fileId],
    );

    for (final row in rows) {
      final id = row['track_id']! as String;
      final sourceType = (row['source_type'] as String?) ?? 'local';
      final titleRaw = (row['title_raw'] as String?) ?? '';
      final artistRaw = (row['artist_raw'] as String?) ?? '';
      final albumRaw = (row['album_raw'] as String?) ?? '';
      final albumArtist = (row['album_artist_raw'] as String?) ?? '';
      final composer = (row['composer_raw'] as String?) ?? '';
      final genre = (row['genre_raw'] as String?) ?? '';
      final nativeAlbumTitle = (row['native_album_title'] as String?) ?? '';

      final subtitleParts = <String>[
        if (artistRaw.isNotEmpty) artistRaw,
        if (nativeAlbumTitle.isNotEmpty)
          nativeAlbumTitle
        else if (albumRaw.isNotEmpty)
          albumRaw,
      ];
      final extraParts = <String>[
        if (albumRaw.isNotEmpty && albumRaw != nativeAlbumTitle) albumRaw,
        if (albumArtist.isNotEmpty) albumArtist,
        if (composer.isNotEmpty) composer,
        if (genre.isNotEmpty) genre,
      ];

      await tx.execute(
        '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
) VALUES ('track', ?, ?, ?, ?, ?)
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  source_type = excluded.source_type,
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm,
  extra_norm = excluded.extra_norm;''',
        <Object?>[
          id,
          sourceType,
          normalizeName(titleRaw),
          normalizeName(subtitleParts.join(' ')),
          normalizeName(extraParts.join(' ')),
        ],
      );
    }
  }

  Future<void> _deleteTrackSearchDocsForFileTx(
    FideluneWriteTx tx,
    String fileId,
  ) async {
    await tx.update(
      '''
DELETE FROM search_docs_meta
WHERE entity_type = 'track'
  AND entity_id IN (SELECT track_id FROM tracks WHERE file_id = ?);''',
      <Object?>[fileId],
    );
  }

  static int? _inferDiscNumberFromPath(String relPath) {
    final parent = SafePathNormalizer.parentFolder(relPath);
    if (parent.isEmpty) return null;
    final folderName = SafePathNormalizer.fileName(parent);
    return DiscFolderClassifier.extractDiscNumber(folderName);
  }

  void _emitProgress(ScanProgressState next) {
    if (_disposed) return;
    _progress = next;
    if (!_progressController.isClosed) {
      _progressController.add(next);
    }
  }

  void _resolveCoalescedWaiters(ScanSummary? summary) {
    final waiters = List<Completer<ScanSummary?>>.from(_coalescedWaiters);
    _coalescedWaiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) {
        w.complete(summary);
      }
    }
  }
}

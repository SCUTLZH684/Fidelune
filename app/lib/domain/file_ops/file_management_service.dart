import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:uuid/uuid.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../platform/platform_gateways.dart';
import '../../platform/platform_models.dart';
import '../identity/path_and_identity.dart';

const Uuid _uuid = Uuid();
const int _kJournalSchemaVersion = 1;
const int _kMsPerDay = 86400000;

const Set<String> _kSupportedLosslessCueCodecs = <String>{
  'wav',
  'flac',
  'alac',
};

/// Outcome classification for a single journal entry processed during startup
/// crash reconciliation (§4).
enum JournalReconcileAction {
  rolledBack,
  rolledForward,
  completed,
  isolated,
  deferred,
}

@immutable
class JournalReconcileEntryResult {
  const JournalReconcileEntryResult({
    required this.opId,
    required this.opType,
    required this.initialPhase,
    required this.action,
    this.detail,
  });

  final String opId;
  final String opType;
  final String initialPhase;
  final JournalReconcileAction action;
  final String? detail;

  @override
  String toString() =>
      'JournalReconcileEntryResult(op=$opId, type=$opType, phase=$initialPhase, action=$action, detail=$detail)';
}

@immutable
class JournalReconcileReport {
  const JournalReconcileReport({
    required this.entries,
  });

  final List<JournalReconcileEntryResult> entries;

  int get rolledBackCount => entries
      .where((e) => e.action == JournalReconcileAction.rolledBack)
      .length;
  int get rolledForwardCount => entries
      .where((e) => e.action == JournalReconcileAction.rolledForward)
      .length;
  int get completedCount => entries
      .where((e) => e.action == JournalReconcileAction.completed)
      .length;
  int get isolatedCount => entries
      .where((e) => e.action == JournalReconcileAction.isolated)
      .length;
  int get deferredCount => entries
      .where((e) => e.action == JournalReconcileAction.deferred)
      .length;

  bool get hasIsolatedIssues => isolatedCount > 0;
}

/// Generic result for crash-journaled file/folder mutation operations.
@immutable
class FileMutationResult {
  const FileMutationResult({
    required this.success,
    required this.opId,
    this.errorCode = PlatformErrorCode.none,
    this.detail,
    this.affectedFileIds = const <String>[],
    this.affectedTrackIds = const <String>[],
    this.affectedAlbumIds = const <String>[],
    this.isolated = false,
  });

  final bool success;
  final String opId;
  final PlatformErrorCode errorCode;
  final String? detail;
  final List<String> affectedFileIds;
  final List<String> affectedTrackIds;
  final List<String> affectedAlbumIds;
  final bool isolated;

  @override
  String toString() =>
      'FileMutationResult(ok=$success, op=$opId, err=$errorCode, isolated=$isolated, detail=$detail)';
}

/// Verified share metadata per audit 03 (`分享整轨原件（含 N 首）`).
@immutable
class WholeImageShareInfo {
  const WholeImageShareInfo({
    required this.trackId,
    required this.fileId,
    required this.relativePath,
    required this.fileName,
    required this.isCueImage,
    required this.activeTrackCount,
    required this.fileSizeBytes,
    required this.mtimeNs,
    required this.revision,
    this.quickContentHash,
    this.fullContentHash,
  });

  final String trackId;
  final String fileId;
  final String relativePath;
  final String fileName;
  final bool isCueImage;

  /// Total active tracks backed by [fileId] across the entire library (NEVER
  /// just the currently displayed subset).
  final int activeTrackCount;
  final int fileSizeBytes;
  final int mtimeNs;
  final int revision;
  final String? quickContentHash;
  final String? fullContentHash;

  String get menuLabel => isCueImage
      ? '分享整轨原件（含 $activeTrackCount 首）'
      : '分享原件';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is WholeImageShareInfo &&
            trackId == other.trackId &&
            fileId == other.fileId &&
            relativePath == other.relativePath &&
            fileName == other.fileName &&
            isCueImage == other.isCueImage &&
            activeTrackCount == other.activeTrackCount &&
            fileSizeBytes == other.fileSizeBytes &&
            mtimeNs == other.mtimeNs &&
            revision == other.revision &&
            quickContentHash == other.quickContentHash &&
            fullContentHash == other.fullContentHash;
  }

  @override
  int get hashCode => Object.hash(
        trackId,
        fileId,
        relativePath,
        fileName,
        isCueImage,
        activeTrackCount,
        fileSizeBytes,
        mtimeNs,
        revision,
        quickContentHash,
        fullContentHash,
      );
}

enum MissingCleanupProtectionKind {
  activeWholeAlbumFavorite,
  unexpiredRecoverySnapshot,
  pendingAlbumFavoriteAnchor,
  unableToVerifyProtection,
}

@immutable
class MissingCleanupProtectionReason {
  const MissingCleanupProtectionReason({
    required this.kind,
    required this.entityId,
    required this.displayName,
    required this.detail,
  });

  final MissingCleanupProtectionKind kind;
  final String entityId;
  final String displayName;
  final String detail;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MissingCleanupProtectionReason &&
            kind == other.kind &&
            entityId == other.entityId &&
            displayName == other.displayName &&
            detail == other.detail;
  }

  @override
  int get hashCode => Object.hash(kind, entityId, displayName, detail);

  @override
  String toString() =>
      'MissingCleanupProtectionReason($kind, id=$entityId, name=$displayName: $detail)';
}

@immutable
class MissingCleanupPlaylistImpact {
  const MissingCleanupPlaylistImpact({
    required this.playlistId,
    required this.playlistName,
    required this.itemId,
    required this.sortOrder,
  });

  final String playlistId;
  final String playlistName;
  final int itemId;
  final int sortOrder;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MissingCleanupPlaylistImpact &&
            playlistId == other.playlistId &&
            playlistName == other.playlistName &&
            itemId == other.itemId &&
            sortOrder == other.sortOrder;
  }

  @override
  int get hashCode => Object.hash(playlistId, playlistName, itemId, sortOrder);
}

@immutable
class MissingCleanupCategoryImpact {
  const MissingCleanupCategoryImpact({
    required this.categoryId,
    required this.dimension,
    required this.nameDisplay,
    required this.isExcluded,
  });

  final String categoryId;
  final String dimension;
  final String nameDisplay;
  final bool isExcluded;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MissingCleanupCategoryImpact &&
            categoryId == other.categoryId &&
            dimension == other.dimension &&
            nameDisplay == other.nameDisplay &&
            isExcluded == other.isExcluded;
  }

  @override
  int get hashCode => Object.hash(categoryId, dimension, nameDisplay, isExcluded);
}

/// Complete read-only preview for `清理缺失索引` (audit 02 / §5).
@immutable
class MissingTrackCleanupPreview {
  const MissingTrackCleanupPreview({
    required this.trackId,
    required this.fileId,
    required this.nativeAlbumId,
    required this.sourceUri,
    required this.fileStatus,
    required this.fileRevision,
    required this.trackTitle,
    required this.isSingleTrackFavorited,
    required this.ordinaryPlaylists,
    required this.categories,
    required this.playHistoryCount,
    required this.playbackContextPositions,
    required this.hitsCurrentPlaybackCursor,
    required this.hasTrackLyrics,
    required this.isBackupPlaceholderGrayRow,
    required this.siblingTrackCountOnFile,
    required this.protectionReasons,
    required this.expiredRecoveryRecordCount,
    required this.retentionDays,
    required this.previewedAtMs,
    this.ineligibleReason,
  });

  final String trackId;
  final String fileId;
  final String nativeAlbumId;
  final String sourceUri;
  final String fileStatus;
  final int fileRevision;
  final String trackTitle;
  final bool isSingleTrackFavorited;
  final List<MissingCleanupPlaylistImpact> ordinaryPlaylists;
  final List<MissingCleanupCategoryImpact> categories;
  final int playHistoryCount;
  final List<int> playbackContextPositions;
  final bool hitsCurrentPlaybackCursor;
  final bool hasTrackLyrics;
  final bool isBackupPlaceholderGrayRow;
  final int siblingTrackCountOnFile;
  final List<MissingCleanupProtectionReason> protectionReasons;
  final int expiredRecoveryRecordCount;
  final int retentionDays;
  final int previewedAtMs;
  final String? ineligibleReason;

  bool get isEligibleStatus =>
      fileStatus == 'missing_file' && ineligibleReason == null;

  bool get isProtected => protectionReasons.isNotEmpty;

  bool get canCommit => isEligibleStatus && !isProtected;
}

enum MissingTrackCleanupStatus {
  cleaned,
  blockedByProtection,
  refusedFileStatus,
  refusedFileReturnedOnDisk,
  refusedScopeDrifted,
  refusedInFlightPlayback,
  refusedProtectedDataUnavailable,
  notFound,
}

@immutable
class MissingTrackCleanupResult {
  const MissingTrackCleanupResult({
    required this.status,
    required this.trackId,
    this.protectionReasons = const <MissingCleanupProtectionReason>[],
    this.expiredRecordsPurged = 0,
    this.reclaimedRestoreAnchorAlbum = false,
    this.reclaimedPlaceholderFile = false,
    this.detail,
  });

  final MissingTrackCleanupStatus status;
  final String trackId;
  final List<MissingCleanupProtectionReason> protectionReasons;
  final int expiredRecordsPurged;
  final bool reclaimedRestoreAnchorAlbum;
  final bool reclaimedPlaceholderFile;
  final String? detail;

  bool get isSuccess => status == MissingTrackCleanupStatus.cleaned;
}

@immutable
class CueTransformOperationResult {
  const CueTransformOperationResult({
    required this.success,
    required this.opId,
    this.errorCode = PlatformErrorCode.none,
    this.detail,
    this.newFileIds = const <String>[],
    this.reboundTrackIds = const <String>[],
    this.outputRelPaths = const <String>[],
    this.outputCueRelPath,
    this.pcmDigestSha256,
    this.isolated = false,
  });

  final bool success;
  final String opId;
  final PlatformErrorCode errorCode;
  final String? detail;
  final List<String> newFileIds;
  final List<String> reboundTrackIds;
  final List<String> outputRelPaths;
  final String? outputCueRelPath;
  final String? pcmDigestSha256;
  final bool isolated;
}

/// Crash-safe physical file management, CUE lossless split/merge, verified
/// whole-image sharing, and protected missing-index cleanup service
/// (`DATA_AND_MODULE_DESIGN.md` §§4, 5, audit 02, audit 03).
class FileManagementService {
  FileManagementService({
    required FideluneDatabase db,
    required SandboxFileGateway fileGateway,
    int Function()? nowMsProvider,
    String Function()? idGenerator,
  })  : _db = db,
        _fileGateway = fileGateway,
        _nowMs = nowMsProvider ?? _defaultNowMs,
        _nextId = idGenerator ?? _defaultUuid;

  final FideluneDatabase _db;
  final SandboxFileGateway _fileGateway;
  final int Function() _nowMs;
  final String Function() _nextId;

  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;
  static String _defaultUuid() => _uuid.v4();

  // -------------------------------------------------------------------------
  // §4 Startup Crash Recovery: Reconcile Pending FS Journals
  // -------------------------------------------------------------------------

  /// Inspects all pending rows in `fs_operation_journal` under `FsMutationLock`
  /// and reconciles disk state vs DB commit point per §4 matrix.
  ///
  /// Never blindly deletes or overwrites ambiguous files; ambiguous states are
  /// preserved alongside their journal and isolated into `scan_issues`.
  Future<JournalReconcileReport> reconcilePendingJournals() {
    return _db.runWithFsLock(() async {
      final rows = await _db.selectMaps(
        'SELECT * FROM fs_operation_journal '
        'ORDER BY created_at_ms ASC, op_id ASC;',
      );
      if (rows.isEmpty) {
        return const JournalReconcileReport(
          entries: <JournalReconcileEntryResult>[],
        );
      }

      final results = <JournalReconcileEntryResult>[];
      for (final rowMap in rows) {
        final journal = FsJournalRow.fromMap(rowMap);
        final res = await _reconcileSingleJournal(journal);
        results.add(res);
      }
      return JournalReconcileReport(
        entries: List<JournalReconcileEntryResult>.unmodifiable(results),
      );
    });
  }

  Future<JournalReconcileEntryResult> _reconcileSingleJournal(
    FsJournalRow journal,
  ) async {
    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(journal.payloadJson);
      if (decoded is! Map<String, dynamic>) {
        await _recordScanIssue(
          groupKey: 'fs_op:${journal.opId}',
          issueCode: 'fs_journal_corrupt_payload',
          relativePath: journal.workDirRel ?? '',
          detail: 'Journal payload is not a JSON object.',
        );
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.isolated,
          detail: 'Corrupt journal payload.',
        );
      }
      payload = decoded;
    } catch (e) {
      await _recordScanIssue(
        groupKey: 'fs_op:${journal.opId}',
        issueCode: 'fs_journal_corrupt_payload',
        relativePath: journal.workDirRel ?? '',
        detail: 'Failed to parse journal JSON: $e',
      );
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.isolated,
        detail: 'Unparseable journal JSON.',
      );
    }

    switch (journal.opType) {
      case 'delete_file':
        return _reconcileDeleteFileJournal(journal, payload);
      case 'move_file':
        return _reconcileMoveFileJournal(journal, payload);
      case 'move_folder':
        return _reconcileMoveFolderJournal(journal, payload);
      case 'cue_split':
      case 'cue_merge':
        return _reconcileCueTransformJournal(journal, payload);
      default:
        await _recordScanIssue(
          groupKey: 'fs_op:${journal.opId}',
          issueCode: 'fs_journal_unknown_op_type',
          relativePath: journal.workDirRel ?? '',
          detail: 'Unsupported op_type "${journal.opType}".',
        );
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.isolated,
          detail: 'Unsupported op_type "${journal.opType}".',
        );
    }
  }

  Future<JournalReconcileEntryResult> _reconcileDeleteFileJournal(
    FsJournalRow journal,
    Map<String, dynamic> payload,
  ) async {
    final entries = (payload['entries'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);
    final fileId = payload['file_id'] as String?;
    if (entries.isEmpty || fileId == null) {
      return _isolateJournal(
        journal,
        issueCode: 'delete_journal_incomplete',
        relativePath: '',
        detail: 'delete_file journal missing entries or file_id.',
      );
    }

    if (journal.phase == 'db_committed') {
      // Confirm DB actually reflects deleted_physical.
      final pfRow = await _db.selectSingleOrNullMap(
        'SELECT status FROM physical_files WHERE file_id = ?;',
        <Object?>[fileId],
      );
      if (pfRow != null && pfRow['status'] != 'deleted_physical') {
        return _isolateJournal(
          journal,
          issueCode: 'delete_db_commit_mismatch',
          relativePath: (entries.first['src_rel_path'] as String?) ?? '',
          detail: 'Journal marked db_committed but physical_files.status='
              '${pfRow['status']}.',
        );
      }

      // NEVER delete any reappearing source file; ONLY unlink verified private
      // staging entries owned by this opId!
      for (final entry in entries) {
        final entryId = entry['entry_id'] as String?;
        final size = entry['file_size_bytes'] as int?;
        final fullHash = entry['full_content_hash'] as String?;
        if (entryId == null || size == null || fullHash == null) {
          return _isolateJournal(
            journal,
            issueCode: 'delete_stage_metadata_missing',
            relativePath: (entry['src_rel_path'] as String?) ?? '',
            detail: 'Staged delete entry missing verification digest.',
          );
        }
        final unlinkRes = await _fileGateway.unlinkVerifiedStage(
          opId: journal.opId,
          entryId: entryId,
          expectedSizeBytes: size,
          expectedFullHash: fullHash,
        );
        if (unlinkRes.errorCode == PlatformErrorCode.protectedDataUnavailable) {
          return JournalReconcileEntryResult(
            opId: journal.opId,
            opType: journal.opType,
            initialPhase: journal.phase,
            action: JournalReconcileAction.deferred,
            detail: 'Protected data unavailable during staged unlink.',
          );
        }
        if (!unlinkRes.success) {
          return _isolateJournal(
            journal,
            issueCode: 'delete_stage_unlink_failed',
            relativePath: (entry['src_rel_path'] as String?) ?? '',
            detail: 'Failed to unlink verified stage "$entryId": '
                '${unlinkRes.errorCode} ${unlinkRes.detail ?? ''}',
          );
        }
      }

      // Clean up any private manual lyrics recorded in payload if unreferenced.
      final privateLyrics =
          (payload['private_lyric_filenames'] as List<dynamic>? ??
                  const <dynamic>[])
              .whereType<String>()
              .toList(growable: false);
      await _cleanupUnreferencedPrivateLyrics(privateLyrics);

      await _deleteJournalRow(journal.opId);
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.completed,
        detail: 'Completed committed delete staging cleanup.',
      );
    }

    // Uncommitted (`prepared` or `fs_applied`): roll back safely!
    for (final entry in entries) {
      final entryId = entry['entry_id'] as String?;
      final srcRel = entry['src_rel_path'] as String?;
      final size = entry['file_size_bytes'] as int?;
      final fullHash = entry['full_content_hash'] as String?;
      final quickHash = entry['quick_content_hash'] as String?;
      if (entryId == null || srcRel == null || size == null || fullHash == null) {
        return _isolateJournal(
          journal,
          issueCode: 'delete_journal_invalid_entry',
          relativePath: srcRel ?? '',
          detail: 'Missing required fields in delete_file journal entry.',
        );
      }

      final srcInfo = await _fileGateway.inspectFileIdentity(srcRel);
      if (srcInfo.errorCode == PlatformErrorCode.protectedDataUnavailable) {
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.deferred,
          detail: 'Protected data unavailable.',
        );
      }
      if (srcInfo.errorCode != PlatformErrorCode.none) {
        return _isolateJournal(
          journal,
          issueCode: 'delete_reconcile_inspect_error',
          relativePath: srcRel,
          detail: 'Failed to inspect source: ${srcInfo.errorCode}.',
        );
      }

      if (srcInfo.exists) {
        if (journal.phase == 'fs_applied') {
          // Ambiguous: journal claims fs_applied (staged), yet source exists.
          return _isolateJournal(
            journal,
            issueCode: 'delete_ambiguous_source_and_stage',
            relativePath: srcRel,
            detail: 'Source exists on disk while delete journal is fs_applied.',
          );
        }
        final verify = await _fileGateway.computeHashes(
          srcRel,
          expected: ExpectedFileVersion(
            fileSizeBytes: size,
            quickContentHash: quickHash,
            fullContentHash: fullHash,
          ),
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
          return _isolateJournal(
            journal,
            issueCode: 'delete_source_mismatch',
            relativePath: srcRel,
            detail: 'Source at "$srcRel" does not match journal digest: '
                '${verify.errorCode} ${verify.errorDetail ?? ''}',
          );
        }
      } else {
        // Source absent: restore non-overwriting from private staging!
        final restore = await _fileGateway.restoreStagedDelete(
          opId: journal.opId,
          entryId: entryId,
          dstRelPath: srcRel,
          expected: ExpectedFileVersion(
            fileSizeBytes: size,
            quickContentHash: quickHash,
            fullContentHash: fullHash,
          ),
        );
        if (restore.errorCode == PlatformErrorCode.protectedDataUnavailable) {
          return JournalReconcileEntryResult(
            opId: journal.opId,
            opType: journal.opType,
            initialPhase: journal.phase,
            action: JournalReconcileAction.deferred,
            detail: 'Protected data unavailable during restore.',
          );
        }
        if (!restore.success) {
          return _isolateJournal(
            journal,
            issueCode: 'delete_rollback_restore_failed',
            relativePath: srcRel,
            detail: 'Failed to restore staged delete "$entryId": '
                '${restore.errorCode} ${restore.detail ?? ''}',
          );
        }
        // Re-verify restored source.
        final verify = await _fileGateway.computeHashes(
          srcRel,
          expected: ExpectedFileVersion(
            fileSizeBytes: size,
            fullContentHash: fullHash,
          ),
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
          return _isolateJournal(
            journal,
            issueCode: 'delete_rollback_verify_failed',
            relativePath: srcRel,
            detail: 'Restored source failed post-restore verification.',
          );
        }
      }
    }

    await _deleteJournalRow(journal.opId);
    return JournalReconcileEntryResult(
      opId: journal.opId,
      opType: journal.opType,
      initialPhase: journal.phase,
      action: JournalReconcileAction.rolledBack,
      detail: 'Rolled back uncommitted delete_file operation.',
    );
  }

  Future<JournalReconcileEntryResult> _reconcileMoveFileJournal(
    FsJournalRow journal,
    Map<String, dynamic> payload,
  ) async {
    final entries = (payload['entries'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);
    final fileId = payload['file_id'] as String?;
    if (entries.isEmpty || fileId == null) {
      return _isolateJournal(
        journal,
        issueCode: 'move_file_journal_incomplete',
        relativePath: '',
        detail: 'move_file journal missing entries or file_id.',
      );
    }

    if (journal.phase == 'db_committed') {
      final primary = entries.first;
      final dstRel = primary['dst_rel_path'] as String?;
      final pfRow = await _db.selectSingleOrNullMap(
        'SELECT source_uri FROM physical_files WHERE file_id = ?;',
        <Object?>[fileId],
      );
      if (pfRow == null || pfRow['source_uri'] != dstRel) {
        return _isolateJournal(
          journal,
          issueCode: 'move_file_db_commit_mismatch',
          relativePath: dstRel ?? '',
          detail: 'Committed move_file DB path does not match journal target.',
        );
      }
      await _deleteJournalRow(journal.opId);
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.completed,
        detail: 'Finalized committed move_file journal.',
      );
    }

    // Inspect each entry at both src and dst.
    var allAtSrc = true;
    var allAtDst = true;
    final movedIndices = <int>[];

    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final srcRel = entry['src_rel_path'] as String?;
      final dstRel = entry['dst_rel_path'] as String?;
      final size = entry['file_size_bytes'] as int?;
      final fullHash = entry['full_content_hash'] as String?;
      if (srcRel == null || dstRel == null || size == null || fullHash == null) {
        return _isolateJournal(
          journal,
          issueCode: 'move_file_journal_invalid_entry',
          relativePath: srcRel ?? dstRel ?? '',
          detail: 'move_file journal entry missing required fields.',
        );
      }

      final srcInfo = await _fileGateway.inspectFileIdentity(srcRel);
      final dstInfo = await _fileGateway.inspectFileIdentity(dstRel);
      if (srcInfo.errorCode == PlatformErrorCode.protectedDataUnavailable ||
          dstInfo.errorCode == PlatformErrorCode.protectedDataUnavailable) {
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.deferred,
          detail: 'Protected data unavailable.',
        );
      }
      if (srcInfo.errorCode != PlatformErrorCode.none ||
          dstInfo.errorCode != PlatformErrorCode.none) {
        return _isolateJournal(
          journal,
          issueCode: 'move_file_inspect_error',
          relativePath: srcRel,
          detail: 'Error inspecting src/dst during reconciliation.',
        );
      }

      if (srcInfo.exists && dstInfo.exists) {
        return _isolateJournal(
          journal,
          issueCode: 'move_file_both_exist',
          relativePath: dstRel,
          detail: 'Both source "$srcRel" and destination "$dstRel" exist.',
        );
      }
      if (!srcInfo.exists && !dstInfo.exists) {
        return _isolateJournal(
          journal,
          issueCode: 'move_file_both_missing',
          relativePath: srcRel,
          detail: 'Neither source "$srcRel" nor destination "$dstRel" exists.',
        );
      }

      if (srcInfo.exists) {
        allAtDst = false;
        final verify = await _fileGateway.computeHashes(
          srcRel,
          expected: ExpectedFileVersion(
            fileSizeBytes: size,
            fullContentHash: fullHash,
          ),
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
          return _isolateJournal(
            journal,
            issueCode: 'move_file_src_mismatch',
            relativePath: srcRel,
            detail: 'Source content mismatch at "$srcRel".',
          );
        }
      } else {
        allAtSrc = false;
        movedIndices.add(i);
        final verify = await _fileGateway.computeHashes(
          dstRel,
          expected: ExpectedFileVersion(
            fileSizeBytes: size,
            fullContentHash: fullHash,
          ),
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
          return _isolateJournal(
            journal,
            issueCode: 'move_file_dst_mismatch',
            relativePath: dstRel,
            detail: 'Destination content mismatch at "$dstRel".',
          );
        }
      }
    }

    if (allAtSrc) {
      await _deleteJournalRow(journal.opId);
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.rolledBack,
        detail: 'All sources intact; cancelled uncommitted move_file.',
      );
    }

    if (allAtDst) {
      // Roll forward DB commit!
      try {
        await _commitMoveFileDb(
          opId: journal.opId,
          fileId: fileId,
          srcRelPath: entries.first['src_rel_path']! as String,
          dstRelPath: entries.first['dst_rel_path']! as String,
          dstRawSpelling: (entries.first['dst_raw_spelling'] as String?) ??
              (entries.first['dst_rel_path']! as String),
          expectedRevision: payload['expected_revision']! as int,
          quickHash: entries.first['quick_content_hash'] as String?,
          fullHash: entries.first['full_content_hash'] as String?,
          oldCueRelPath: payload['old_cue_rel_path'] as String?,
          newCueRelPath: payload['new_cue_rel_path'] as String?,
          nowMs: _nowMs(),
        );
        await _deleteJournalRow(journal.opId);
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.rolledForward,
          detail: 'Rolled forward verified move_file into DB.',
        );
      } catch (e) {
        return _isolateJournal(
          journal,
          issueCode: 'move_file_rollforward_failed',
          relativePath: (entries.first['dst_rel_path'] as String?) ?? '',
          detail: 'Roll-forward DB commit failed: $e',
        );
      }
    }

    // Partial move: roll back moved items to their verified empty sources.
    for (final idx in movedIndices) {
      final entry = entries[idx];
      final srcRel = entry['src_rel_path']! as String;
      final dstRel = entry['dst_rel_path']! as String;
      final size = entry['file_size_bytes']! as int;
      final fullHash = entry['full_content_hash']! as String;
      final rb = await _fileGateway.movePhysicalFile(
        opId: '${journal.opId}_rb$idx',
        srcRelPath: dstRel,
        dstRelPath: srcRel,
        expected: ExpectedFileVersion(
          fileSizeBytes: size,
          fullContentHash: fullHash,
        ),
      );
      if (!rb.success) {
        return _isolateJournal(
          journal,
          issueCode: 'move_file_partial_rollback_failed',
          relativePath: dstRel,
          detail: 'Failed rolling back partial move "$dstRel" -> "$srcRel": '
              '${rb.errorCode} ${rb.detail ?? ''}',
        );
      }
    }

    await _deleteJournalRow(journal.opId);
    return JournalReconcileEntryResult(
      opId: journal.opId,
      opType: journal.opType,
      initialPhase: journal.phase,
      action: JournalReconcileAction.rolledBack,
      detail: 'Rolled back partial multi-entry move_file safely.',
    );
  }

  Future<JournalReconcileEntryResult> _reconcileMoveFolderJournal(
    FsJournalRow journal,
    Map<String, dynamic> payload,
  ) async {
    final oldDir = payload['old_dir_rel'] as String?;
    final newDir = payload['new_dir_rel'] as String?;
    final manifest =
        (payload['manifest'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);

    if (oldDir == null || newDir == null) {
      return _isolateJournal(
        journal,
        issueCode: 'move_folder_journal_incomplete',
        relativePath: oldDir ?? newDir ?? '',
        detail: 'move_folder journal missing old_dir_rel or new_dir_rel.',
      );
    }

    if (journal.phase == 'db_committed') {
      for (final item in manifest) {
        final fid = item['file_id'] as String?;
        final dstRel = item['dst_rel_path'] as String?;
        if (fid == null || dstRel == null) continue;
        final row = await _db.selectSingleOrNullMap(
          'SELECT source_uri FROM physical_files WHERE file_id = ?;',
          <Object?>[fid],
        );
        if (row == null || row['source_uri'] != dstRel) {
          return _isolateJournal(
            journal,
            issueCode: 'move_folder_db_commit_mismatch',
            relativePath: dstRel,
            detail: 'Committed move_folder DB path mismatch for $fid.',
          );
        }
      }
      await _deleteJournalRow(journal.opId);
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.completed,
        detail: 'Finalized committed move_folder journal.',
      );
    }

    if (manifest.isEmpty) {
      return _isolateJournal(
        journal,
        issueCode: 'move_folder_empty_manifest_ambiguous',
        relativePath: oldDir,
        detail: 'Cannot verify uncommitted empty-folder move without manifest.',
      );
    }

    var allAtSrc = true;
    var allAtDst = true;
    for (final item in manifest) {
      final srcRel = item['src_rel_path'] as String?;
      final dstRel = item['dst_rel_path'] as String?;
      final size = item['file_size_bytes'] as int?;
      final fullHash = item['full_content_hash'] as String?;
      if (srcRel == null || dstRel == null || size == null || fullHash == null) {
        return _isolateJournal(
          journal,
          issueCode: 'move_folder_invalid_manifest_item',
          relativePath: srcRel ?? dstRel ?? oldDir,
          detail: 'Manifest item missing required fields.',
        );
      }

      final srcInfo = await _fileGateway.inspectFileIdentity(srcRel);
      final dstInfo = await _fileGateway.inspectFileIdentity(dstRel);
      if (srcInfo.errorCode == PlatformErrorCode.protectedDataUnavailable ||
          dstInfo.errorCode == PlatformErrorCode.protectedDataUnavailable) {
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.deferred,
          detail: 'Protected data unavailable.',
        );
      }
      if (srcInfo.errorCode != PlatformErrorCode.none ||
          dstInfo.errorCode != PlatformErrorCode.none) {
        return _isolateJournal(
          journal,
          issueCode: 'move_folder_inspect_error',
          relativePath: srcRel,
          detail: 'Error inspecting folder manifest paths.',
        );
      }

      if (srcInfo.exists && dstInfo.exists) {
        return _isolateJournal(
          journal,
          issueCode: 'move_folder_both_exist',
          relativePath: dstRel,
          detail: 'Both "$srcRel" and "$dstRel" exist on disk.',
        );
      }
      if (!srcInfo.exists && !dstInfo.exists) {
        return _isolateJournal(
          journal,
          issueCode: 'move_folder_both_missing',
          relativePath: srcRel,
          detail: 'Neither "$srcRel" nor "$dstRel" exists on disk.',
        );
      }

      if (srcInfo.exists) {
        allAtDst = false;
        final verify = await _fileGateway.computeHashes(
          srcRel,
          expected: ExpectedFileVersion(
            fileSizeBytes: size,
            fullContentHash: fullHash,
          ),
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
          return _isolateJournal(
            journal,
            issueCode: 'move_folder_src_mismatch',
            relativePath: srcRel,
            detail: 'Source verification failed for "$srcRel".',
          );
        }
      } else {
        allAtSrc = false;
        final verify = await _fileGateway.computeHashes(
          dstRel,
          expected: ExpectedFileVersion(
            fileSizeBytes: size,
            fullContentHash: fullHash,
          ),
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
          return _isolateJournal(
            journal,
            issueCode: 'move_folder_dst_mismatch',
            relativePath: dstRel,
            detail: 'Destination verification failed for "$dstRel".',
          );
        }
      }
    }

    if (allAtSrc) {
      await _deleteJournalRow(journal.opId);
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.rolledBack,
        detail: 'Folder remained at source; cancelled move_folder journal.',
      );
    }

    if (allAtDst) {
      try {
        final verifiedManifest = <_VerifiedFolderManifestItem>[
          for (final item in manifest)
            _VerifiedFolderManifestItem(
              fileId: item['file_id']! as String,
              srcRelPath: item['src_rel_path']! as String,
              dstRelPath: item['dst_rel_path']! as String,
              expectedRevision: item['expected_revision']! as int,
              fileSizeBytes: item['file_size_bytes']! as int,
              mtimeNs: (item['mtime_ns'] as int?) ?? 0,
              quickContentHash: item['quick_content_hash'] as String?,
              fullContentHash: item['full_content_hash']! as String,
              cueRelativePath: item['cue_relative_path'] as String?,
            ),
        ];
        await _commitMoveFolderDb(
          opId: journal.opId,
          oldDirNorm: oldDir,
          newDirNorm: newDir,
          verifiedManifest: verifiedManifest,
          nowMs: _nowMs(),
        );
        await _deleteJournalRow(journal.opId);
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.rolledForward,
          detail: 'Rolled forward verified move_folder cascade into DB.',
        );
      } catch (e) {
        return _isolateJournal(
          journal,
          issueCode: 'move_folder_rollforward_failed',
          relativePath: newDir,
          detail: 'Roll-forward folder cascade failed: $e',
        );
      }
    }

    return _isolateJournal(
      journal,
      issueCode: 'move_folder_partial_state',
      relativePath: oldDir,
      detail: 'Folder manifest split across source and destination; isolated.',
    );
  }

  Future<JournalReconcileEntryResult> _reconcileCueTransformJournal(
    FsJournalRow journal,
    Map<String, dynamic> payload,
  ) async {
    final oldFiles =
        (payload['old_files'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);
    final newFiles =
        (payload['new_files'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);
    final rebindMap =
        (payload['track_rebind_map'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);

    if (journal.phase == 'db_committed') {
      final gateResult = await _runCueFourGateVerifyAndCleanup(
        opId: journal.opId,
        payload: payload,
        newFiles: newFiles,
        rebindMap: rebindMap,
      );
      if (gateResult.deferred) {
        return JournalReconcileEntryResult(
          opId: journal.opId,
          opType: journal.opType,
          initialPhase: journal.phase,
          action: JournalReconcileAction.deferred,
          detail: gateResult.detail,
        );
      }
      if (!gateResult.ok) {
        return _isolateJournal(
          journal,
          issueCode: 'cue_committed_cleanup_gate_failed',
          relativePath: journal.workDirRel ?? '',
          detail: gateResult.detail ?? '4-gate verification failed.',
        );
      }
      await _deleteJournalRow(journal.opId);
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.completed,
        detail: 'Verified all 4 gates and cleaned up committed CUE staging.',
      );
    }

    // Uncommitted (`prepared` or `fs_applied`):
    // Restore original inputs BEFORE touching published outputs!
    final rb = await _fileGateway.rollbackCueStaging(journal.opId);
    if (rb.errorCode == PlatformErrorCode.protectedDataUnavailable) {
      return JournalReconcileEntryResult(
        opId: journal.opId,
        opType: journal.opType,
        initialPhase: journal.phase,
        action: JournalReconcileAction.deferred,
        detail: 'Protected data unavailable during CUE rollback.',
      );
    }
    if (!rb.success) {
      return _isolateJournal(
        journal,
        issueCode: 'cue_rollback_failed',
        relativePath: journal.workDirRel ?? '',
        detail: 'CUE staging rollback failed: ${rb.errorCode} ${rb.detail ?? ''}',
      );
    }

    // Independently verify all original inputs are intact on disk.
    for (final orig in oldFiles) {
      final relPath = orig['relative_path'] as String?;
      final size = orig['file_size_bytes'] as int?;
      final fullHash = orig['full_content_hash'] as String?;
      if (relPath == null || size == null || fullHash == null) {
        continue;
      }
      final verify = await _fileGateway.computeHashes(
        relPath,
        expected: ExpectedFileVersion(
          fileSizeBytes: size,
          fullContentHash: fullHash,
        ),
        computeQuickHash: false,
        computeFullHash: true,
      );
      if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
        return _isolateJournal(
          journal,
          issueCode: 'cue_rollback_original_missing',
          relativePath: relPath,
          detail: 'Original input "$relPath" failed verification after rollback.',
        );
      }
    }

    await _deleteJournalRow(journal.opId);
    return JournalReconcileEntryResult(
      opId: journal.opId,
      opType: journal.opType,
      initialPhase: journal.phase,
      action: JournalReconcileAction.rolledBack,
      detail: 'Rolled back uncommitted ${journal.opType} and verified originals.',
    );
  }

  // -------------------------------------------------------------------------
  // §4 Move / Rename Single Physical File (with Exclusive CUE Support)
  // -------------------------------------------------------------------------

  /// Crash-journaled physical file move/rename under `FsMutationLock`.
  Future<FileMutationResult> movePhysicalFile(
    String fileId,
    String dstRelPath, {
    bool moveExclusiveCue = true,
  }) {
    return _db.runWithFsLock(() async {
      final opId = _nextId();
      final NormalizedRelativePath dstParsed;
      try {
        dstParsed = SafePathNormalizer.parse(dstRelPath, allowRoot: false);
      } on SafePathException catch (e) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: e.message,
        );
      }
      final dstNorm = dstParsed.normalizedPath;

      final pfMap = await _db.selectSingleOrNullMap(
        'SELECT * FROM physical_files WHERE file_id = ?;',
        <Object?>[fileId],
      );
      if (pfMap == null) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.notFound,
          detail: 'Physical file "$fileId" not found.',
        );
      }
      final pf = PhysicalFileRow.fromMap(pfMap);
      if (pf.sourceType != 'local') {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidArgument,
          detail: 'Only local files can be moved.',
        );
      }
      if (pf.status != 'active' && pf.status != 'corrupt_unreadable') {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail: 'Cannot move physical file in status "${pf.status}".',
        );
      }
      final srcNorm = pf.sourceUri;
      if (srcNorm == dstNorm) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail: 'Destination path matches current source path.',
        );
      }

      // Check DB active URI collision.
      final dbConflict = await _db.selectSingleOrNullMap(
        '''
SELECT file_id FROM physical_files
WHERE source_type = 'local'
  AND source_uri = ?
  AND status IN ('active', 'corrupt_unreadable');''',
        <Object?>[dstNorm],
      );
      if (dbConflict != null) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.alreadyExists,
          detail: 'Another indexed file already occupies "$dstNorm".',
        );
      }

      // Check disk destination is empty.
      final dstCheck = await _fileGateway.inspectFileIdentity(dstNorm);
      if (dstCheck.errorCode != PlatformErrorCode.none) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: dstCheck.errorCode,
          detail: dstCheck.errorDetail,
        );
      }
      if (dstCheck.exists) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.alreadyExists,
          detail: 'Destination "$dstNorm" already exists on disk.',
        );
      }

      // Verify source file identity & obtain full SHA-256.
      final srcHash = await _fileGateway.computeHashes(
        srcNorm,
        expected: ExpectedFileVersion(
          fileSizeBytes: pf.fileSizeBytes,
          mtimeNs: pf.mtimeNs,
          quickContentHash: pf.quickContentHash,
          fullContentHash: pf.fullContentHash,
        ),
        computeQuickHash: true,
        computeFullHash: true,
      );
      if (!srcHash.exists ||
          srcHash.errorCode != PlatformErrorCode.none ||
          srcHash.fullContentHash == null) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: srcHash.errorCode == PlatformErrorCode.none
              ? PlatformErrorCode.notFound
              : srcHash.errorCode,
          detail: srcHash.errorDetail ?? 'Source verification failed.',
        );
      }

      final journalEntries = <Map<String, Object?>>[
        <String, Object?>{
          'entry_id': 'audio_0',
          'role': 'audio',
          'file_id': pf.fileId,
          'src_rel_path': srcNorm,
          'dst_rel_path': dstNorm,
          'dst_raw_spelling': dstParsed.rawSpelling,
          'file_size_bytes': srcHash.fileSizeBytes ?? pf.fileSizeBytes,
          'mtime_ns': srcHash.mtimeNs ?? pf.mtimeNs,
          'quick_content_hash': srcHash.quickContentHash ?? pf.quickContentHash,
          'full_content_hash': srcHash.fullContentHash,
        },
      ];

      String? oldCueRel;
      String? newCueRel;
      if (pf.isCueImage && pf.cueRelativePath != null) {
        oldCueRel = pf.cueRelativePath!;
        // Verify CUE exclusivity and relative layout safety (§4).
        final sharedCueRows = await _db.selectMaps(
          '''
SELECT file_id FROM physical_files
WHERE source_type = 'local'
  AND status IN ('active', 'corrupt_unreadable')
  AND cue_relative_path = ?
  AND file_id <> ?;''',
          <Object?>[oldCueRel, pf.fileId],
        );
        if (sharedCueRows.isNotEmpty) {
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail:
                'CUE sheet "$oldCueRel" is shared with other audio files; refusing to break references.',
          );
        }

        final srcName = SafePathNormalizer.fileName(srcNorm);
        final dstName = SafePathNormalizer.fileName(dstNorm);
        if (srcName != dstName) {
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail:
                'Renaming a CUE-backed audio file would break FILE references in "$oldCueRel" (silent CUE rewrite is forbidden).',
          );
        }

        final srcParent = SafePathNormalizer.parentFolder(srcNorm);
        final dstParent = SafePathNormalizer.parentFolder(dstNorm);
        if (srcParent != dstParent) {
          if (!moveExclusiveCue) {
            return FileMutationResult(
              success: false,
              opId: opId,
              errorCode: PlatformErrorCode.conflict,
              detail:
                  'Moving CUE audio to another folder without its exclusive CUE sheet would break FILE references.',
            );
          }
          final cueParent = SafePathNormalizer.parentFolder(oldCueRel);
          if (cueParent != srcParent) {
            return FileMutationResult(
              success: false,
              opId: opId,
              errorCode: PlatformErrorCode.conflict,
              detail:
                  'CUE sheet "$oldCueRel" is not co-located with audio "$srcNorm"; cannot preserve FILE reference layout safely.',
            );
          }
          final cueName = SafePathNormalizer.fileName(oldCueRel);
          newCueRel = dstParent.isEmpty ? cueName : '$dstParent/$cueName';
          final dstCueCheck = await _fileGateway.inspectFileIdentity(newCueRel);
          if (dstCueCheck.errorCode != PlatformErrorCode.none ||
              dstCueCheck.exists) {
            return FileMutationResult(
              success: false,
              opId: opId,
              errorCode: dstCueCheck.exists
                  ? PlatformErrorCode.alreadyExists
                  : dstCueCheck.errorCode,
              detail: 'Destination CUE path "$newCueRel" is occupied or invalid.',
            );
          }
          final cueHash = await _fileGateway.computeHashes(
            oldCueRel,
            computeQuickHash: false,
            computeFullHash: true,
          );
          if (!cueHash.exists ||
              cueHash.errorCode != PlatformErrorCode.none ||
              cueHash.fullContentHash == null) {
            return FileMutationResult(
              success: false,
              opId: opId,
              errorCode: cueHash.errorCode == PlatformErrorCode.none
                  ? PlatformErrorCode.notFound
                  : cueHash.errorCode,
              detail: 'Exclusive CUE sheet "$oldCueRel" could not be verified.',
            );
          }
          journalEntries.add(<String, Object?>{
            'entry_id': 'cue_0',
            'role': 'cue',
            'src_rel_path': oldCueRel,
            'dst_rel_path': newCueRel,
            'file_size_bytes': cueHash.fileSizeBytes ?? 0,
            'mtime_ns': cueHash.mtimeNs ?? 0,
            'full_content_hash': cueHash.fullContentHash,
          });
        } else {
          newCueRel = oldCueRel;
        }
      }

      final payload = <String, Object?>{
        'version': _kJournalSchemaVersion,
        'op_id': opId,
        'file_id': pf.fileId,
        'expected_revision': pf.revision,
        'old_cue_rel_path': oldCueRel,
        'new_cue_rel_path': newCueRel,
        'entries': journalEntries,
      };

      // Phase 1: persist `prepared` journal (synchronous=FULL).
      await _insertJournalRow(
        opId: opId,
        opType: 'move_file',
        phase: 'prepared',
        payload: payload,
      );

      // Phase 2: move files on disk.
      final movedEntries = <Map<String, Object?>>[];
      for (var i = 0; i < journalEntries.length; i++) {
        final entry = journalEntries[i];
        final moveRes = await _fileGateway.movePhysicalFile(
          opId: '${opId}_$i',
          srcRelPath: entry['src_rel_path']! as String,
          dstRelPath: entry['dst_rel_path']! as String,
          expected: ExpectedFileVersion(
            fileSizeBytes: entry['file_size_bytes']! as int,
            mtimeNs: entry['mtime_ns'] as int?,
            fullContentHash: entry['full_content_hash']! as String,
          ),
        );
        if (!moveRes.success) {
          // Roll back any previously moved entries non-overwriting.
          var allRolledBack = true;
          for (var r = movedEntries.length - 1; r >= 0; r--) {
            final prev = movedEntries[r];
            final rb = await _fileGateway.movePhysicalFile(
              opId: '${opId}_rb$r',
              srcRelPath: prev['dst_rel_path']! as String,
              dstRelPath: prev['src_rel_path']! as String,
              expected: ExpectedFileVersion(
                fileSizeBytes: prev['file_size_bytes']! as int,
                fullContentHash: prev['full_content_hash']! as String,
              ),
            );
            if (!rb.success) {
              allRolledBack = false;
            }
          }
          if (allRolledBack) {
            await _deleteJournalRow(opId);
            return FileMutationResult(
              success: false,
              opId: opId,
              errorCode: moveRes.errorCode,
              detail: moveRes.detail ?? 'Physical move failed; rolled back.',
            );
          }
          await _recordScanIssue(
            groupKey: 'fs_op:$opId',
            issueCode: 'move_file_rollback_failed',
            relativePath: entry['src_rel_path']! as String,
            detail: 'Move failed and partial rollback was incomplete.',
          );
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: moveRes.errorCode,
            detail: 'Move failed and rollback incomplete; journal preserved.',
            isolated: true,
          );
        }
        movedEntries.add(entry);
      }

      // Phase 3: update journal -> `fs_applied`.
      await _updateJournalPhase(opId: opId, phase: 'fs_applied');

      // Phase 4: single DB commit transaction + `db_committed`.
      try {
        final affected = await _commitMoveFileDb(
          opId: opId,
          fileId: pf.fileId,
          srcRelPath: srcNorm,
          dstRelPath: dstNorm,
          dstRawSpelling: dstParsed.rawSpelling,
          expectedRevision: pf.revision,
          quickHash: srcHash.quickContentHash ?? pf.quickContentHash,
          fullHash: srcHash.fullContentHash,
          oldCueRelPath: oldCueRel,
          newCueRelPath: newCueRel,
          nowMs: _nowMs(),
        );
        await _deleteJournalRow(opId);
        return FileMutationResult(
          success: true,
          opId: opId,
          affectedFileIds: <String>[pf.fileId],
          affectedTrackIds: affected.trackIds,
          affectedAlbumIds: affected.albumIds,
        );
      } catch (e) {
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'move_file_db_commit_error',
          relativePath: dstNorm,
          detail: 'DB commit after move_file failed (journal retained): $e',
        );
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail: 'DB commit failed after file move; journal retained: $e',
          isolated: true,
        );
      }
    });
  }

  Future<({List<String> trackIds, List<String> albumIds})> _commitMoveFileDb({
    required String opId,
    required String fileId,
    required String srcRelPath,
    required String dstRelPath,
    required String dstRawSpelling,
    required int expectedRevision,
    required String? quickHash,
    required String? fullHash,
    required String? oldCueRelPath,
    required String? newCueRelPath,
    required int nowMs,
  }) {
    return _db.runWriteTransaction<
        ({List<String> trackIds, List<String> albumIds})>(
      (tx) async {
        final curRows = await tx.select(
          'SELECT * FROM physical_files WHERE file_id = ?;',
          <Object?>[fileId],
        );
        if (curRows.isEmpty) {
          throw StateError('Physical file $fileId disappeared.');
        }
        final cur = PhysicalFileRow.fromMap(curRows.first);
        if (cur.revision != expectedRevision || cur.sourceUri != srcRelPath) {
          throw StateError(
            'Concurrent modification on $fileId (expected rev=$expectedRevision '
            'uri=$srcRelPath, actual rev=${cur.revision} uri=${cur.sourceUri}).',
          );
        }

        await tx.update(
          '''
UPDATE physical_files
SET source_uri = ?,
    path_spelling = ?,
    cue_relative_path = COALESCE(?, cue_relative_path),
    quick_hash_algo = CASE WHEN ? IS NOT NULL THEN ? ELSE quick_hash_algo END,
    quick_content_hash = COALESCE(?, quick_content_hash),
    full_content_hash = COALESCE(?, full_content_hash),
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ? AND revision = ?;''',
          <Object?>[
            dstRelPath,
            dstRawSpelling,
            newCueRelPath,
            quickHash,
            ContentHashing.quickHashAlgorithm,
            quickHash,
            fullHash,
            nowMs,
            fileId,
            expectedRevision,
          ],
        );

        final trackRows = await tx.select(
          'SELECT track_id, native_album_id FROM tracks WHERE file_id = ?;',
          <Object?>[fileId],
        );
        final trackIds = <String>[];
        final albumIds = <String>{};
        for (final r in trackRows) {
          final tid = r['track_id']! as String;
          final aid = r['native_album_id']! as String;
          trackIds.add(tid);
          albumIds.add(aid);
        }

        final srcParent = SafePathNormalizer.parentFolder(srcRelPath);
        final dstParent = SafePathNormalizer.parentFolder(dstRelPath);

        // If the audio moved to a different folder or stem, clear stale
        // auto_external_relpath (manual private lyrics stay completely intact!).
        if (srcParent != dstParent ||
            SafePathNormalizer.fileStem(srcRelPath) !=
                SafePathNormalizer.fileStem(dstRelPath)) {
          for (final tid in trackIds) {
            await tx.update(
              '''
UPDATE track_lyrics
SET auto_external_relpath = NULL,
    auto_file_mtime_ns = NULL,
    updated_at_ms = ?
WHERE track_id = ? AND auto_external_relpath IS NOT NULL;''',
              <Object?>[nowMs, tid],
            );
          }
          tx.markTableChanged('track_lyrics');
        }

        // Update native album folder_rel_path & origin_key if CUE moved or all
        // remaining active files of that native album now live in dstParent.
        for (final aid in albumIds) {
          final albRows = await tx.select(
            'SELECT * FROM albums WHERE album_id = ?;',
            <Object?>[aid],
          );
          if (albRows.isEmpty) continue;
          final alb = AlbumRow.fromMap(albRows.first);
          if (!alb.isNative) continue;

          String? newOriginKey;
          String? newFolderPath;
          if (oldCueRelPath != null &&
              newCueRelPath != null &&
              oldCueRelPath != newCueRelPath) {
            final parsedKey = OriginKeyBuilder.tryParse(alb.originKey);
            if (parsedKey != null &&
                parsedKey.kind == OriginKeyKind.nativeCue &&
                parsedKey.cueRelPath == oldCueRelPath) {
              newOriginKey = OriginKeyBuilder.nativeCue(
                newCueRelPath,
                parsedKey.discriminator ?? '',
              );
              newFolderPath = SafePathNormalizer.parentFolder(newCueRelPath);
            }
          } else if (srcParent != dstParent) {
            // Check whether every active file in this native album is now in dstParent.
            final otherDirs = await tx.select(
              '''
SELECT DISTINCT pf.source_uri
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.native_album_id = ?
  AND t.status = 'active'
  AND pf.status IN ('active', 'corrupt_unreadable');''',
              <Object?>[aid],
            );
            final allInDst = otherDirs.isNotEmpty &&
                otherDirs.every(
                  (r) =>
                      SafePathNormalizer.parentFolder(
                        r['source_uri']! as String,
                      ) ==
                      dstParent,
                );
            if (allInDst) {
              final parsedKey = OriginKeyBuilder.tryParse(alb.originKey);
              if (parsedKey != null &&
                  parsedKey.kind == OriginKeyKind.nativeDir) {
                newOriginKey = OriginKeyBuilder.nativeDir(
                  dstParent,
                  parsedKey.albumTagNorm ?? '',
                  parsedKey.discriminator ?? '',
                );
              }
              newFolderPath = dstParent;
            }
          }

          if (newOriginKey != null || newFolderPath != null) {
            final effectiveOrigin = newOriginKey ?? alb.originKey;
            final effectiveFolder = newFolderPath ?? alb.folderRelPath;
            // Ensure no active origin_key collision before updating.
            final collision = await tx.select(
              "SELECT 1 FROM albums WHERE source_type = 'local' "
              "AND origin_key = ? AND status = 'active' AND album_id <> ?;",
              <Object?>[effectiveOrigin, aid],
            );
            if (collision.isEmpty) {
              await tx.update(
                'UPDATE albums SET origin_key = ?, folder_rel_path = ?, '
                'updated_at_ms = ? WHERE album_id = ?;',
                <Object?>[effectiveOrigin, effectiveFolder, nowMs, aid],
              );
              await tx.update(
                'UPDATE correction_rules SET target_origin_key = ? '
                'WHERE target_album_id = ?;',
                <Object?>[effectiveOrigin, aid],
              );
              tx.markTablesChanged(const <String>['albums', 'correction_rules']);
            }
          }
          await _syncAlbumAndTracksSearchDocs(tx, aid);
        }

        // Re-sync any custom_folder albums covering srcParent or dstParent.
        await _resyncAffectedCustomFolderAlbums(
          tx,
          folders: <String>{srcParent, dstParent},
          nowMs: nowMs,
        );

        await _updateJournalPhaseInTx(tx, opId: opId, phase: 'db_committed', nowMs: nowMs);

        tx.markTablesChanged(
          const <String>[
            'physical_files',
            'albums',
            'tracks',
            'album_links',
            'search_docs_meta',
            'fs_operation_journal',
          ],
        );

        return (
          trackIds: List<String>.unmodifiable(trackIds),
          albumIds: List<String>.unmodifiable(albumIds),
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // §4 Move / Rename Folder with BINARY-Range Cascade Intersected with Manifest
  // -------------------------------------------------------------------------

  /// Crash-journaled folder move/rename under `FsMutationLock`.
  ///
  /// Rejects root, self/subtree moves, and any target collision. Executes exact
  /// §4 BINARY-range cascade update intersected with the verified subtree
  /// manifest across `physical_files`, `albums`, `correction_rules`,
  /// `recovery_records`, `track_lyrics`, `album_aux_files`,
  /// `folder_category_suggestions`, custom folder links, and FTS.
  Future<FileMutationResult> moveOrRenameFolder(
    String oldDirRel,
    String newDirRel,
  ) {
    return _db.runWithFsLock(() async {
      final opId = _nextId();
      final String oldNorm;
      final String newNorm;
      try {
        oldNorm = SafePathNormalizer.normalize(oldDirRel, allowRoot: false);
        newNorm = SafePathNormalizer.normalize(newDirRel, allowRoot: false);
      } on SafePathException catch (e) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: e.message,
        );
      }

      if (oldNorm == newNorm ||
          SafePathNormalizer.isDescendantOf(newNorm, oldNorm)) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail:
              'Cannot move directory "$oldNorm" into itself or its subtree "$newNorm".',
        );
      }

      // Query BINARY-range cascade candidates (§4, never LIKE).
      final candidates = await _db.findDirectoryCascadeCandidates(
        oldDir: oldNorm,
        newDir: newNorm,
      );

      // Check for DB collisions at destination subtree.
      final destCollision = await _db.selectMaps(
        '''
SELECT file_id, source_uri FROM physical_files
WHERE source_type = 'local'
  AND status IN ('active', 'corrupt_unreadable')
  AND (source_uri = ? OR (source_uri >= ? || '/' AND source_uri < ? || '0'))
LIMIT 1;''',
        <Object?>[newNorm, newNorm, newNorm],
      );
      if (destCollision.isNotEmpty) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.alreadyExists,
          detail: 'Destination subtree "$newNorm" already contains indexed files.',
        );
      }

      // Build and verify complete subtree manifest on disk.
      final verifiedManifest = <_VerifiedFolderManifestItem>[];
      final gatewayManifest = <FolderMoveManifestItem>[];

      for (final cand in candidates) {
        final pfMap = await _db.selectSingleOrNullMap(
          'SELECT * FROM physical_files WHERE file_id = ?;',
          <Object?>[cand.fileId],
        );
        if (pfMap == null) {
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail: 'Candidate file "${cand.fileId}" disappeared before move.',
          );
        }
        final pf = PhysicalFileRow.fromMap(pfMap);
        final hashRes = await _fileGateway.computeHashes(
          pf.sourceUri,
          expected: ExpectedFileVersion(
            fileSizeBytes: pf.fileSizeBytes,
            mtimeNs: pf.mtimeNs,
            quickContentHash: pf.quickContentHash,
            fullContentHash: pf.fullContentHash,
          ),
          computeQuickHash: true,
          computeFullHash: true,
        );
        if (!hashRes.exists ||
            hashRes.errorCode != PlatformErrorCode.none ||
            hashRes.fullContentHash == null) {
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: hashRes.errorCode == PlatformErrorCode.none
                ? PlatformErrorCode.notFound
                : hashRes.errorCode,
            detail:
                'Failed verifying subtree file "${pf.sourceUri}": ${hashRes.errorDetail ?? ''}',
          );
        }

        verifiedManifest.add(
          _VerifiedFolderManifestItem(
            fileId: pf.fileId,
            srcRelPath: pf.sourceUri,
            dstRelPath: cand.newUri,
            expectedRevision: pf.revision,
            fileSizeBytes: hashRes.fileSizeBytes ?? pf.fileSizeBytes,
            mtimeNs: hashRes.mtimeNs ?? pf.mtimeNs,
            quickContentHash: hashRes.quickContentHash ?? pf.quickContentHash,
            fullContentHash: hashRes.fullContentHash!,
            cueRelativePath: pf.cueRelativePath,
          ),
        );
        gatewayManifest.add(
          FolderMoveManifestItem(
            srcRelPath: pf.sourceUri,
            dstRelPath: cand.newUri,
            expected: ExpectedFileVersion(
              fileSizeBytes: hashRes.fileSizeBytes ?? pf.fileSizeBytes,
              mtimeNs: hashRes.mtimeNs ?? pf.mtimeNs,
              fullContentHash: hashRes.fullContentHash,
            ),
          ),
        );
      }

      // Phase 1: write `prepared` journal with full verified manifest.
      await _insertJournalRow(
        opId: opId,
        opType: 'move_folder',
        phase: 'prepared',
        payload: <String, Object?>{
          'version': _kJournalSchemaVersion,
          'op_id': opId,
          'old_dir_rel': oldNorm,
          'new_dir_rel': newNorm,
          'manifest': verifiedManifest
              .map(
                (m) => <String, Object?>{
                  'file_id': m.fileId,
                  'src_rel_path': m.srcRelPath,
                  'dst_rel_path': m.dstRelPath,
                  'expected_revision': m.expectedRevision,
                  'file_size_bytes': m.fileSizeBytes,
                  'mtime_ns': m.mtimeNs,
                  'quick_content_hash': m.quickContentHash,
                  'full_content_hash': m.fullContentHash,
                  'cue_relative_path': m.cueRelativePath,
                },
              )
              .toList(growable: false),
        },
      );

      // Phase 2: execute atomic folder move on disk.
      final moveRes = await _fileGateway.moveOrRenameFolder(
        opId: opId,
        srcRelPath: oldNorm,
        dstRelPath: newNorm,
        manifest: gatewayManifest,
      );
      if (!moveRes.success) {
        // Verify if all source files are still intact; if so clean journal.
        var allStillAtSrc = true;
        for (final item in verifiedManifest) {
          final info = await _fileGateway.inspectFileIdentity(item.srcRelPath);
          if (!info.exists || info.errorCode != PlatformErrorCode.none) {
            allStillAtSrc = false;
            break;
          }
        }
        if (allStillAtSrc) {
          await _deleteJournalRow(opId);
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: moveRes.errorCode,
            detail: moveRes.detail ?? 'Folder move rejected by filesystem.',
          );
        }
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'move_folder_fs_failed_ambiguous',
          relativePath: oldNorm,
          detail: 'Folder move failed in ambiguous state: ${moveRes.detail}',
        );
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: moveRes.errorCode,
          detail: moveRes.detail,
          isolated: true,
        );
      }

      // Phase 3: mark `fs_applied`.
      await _updateJournalPhase(opId: opId, phase: 'fs_applied');

      // Phase 4: single FULL-sync DB cascade transaction + `db_committed`.
      try {
        final affected = await _commitMoveFolderDb(
          opId: opId,
          oldDirNorm: oldNorm,
          newDirNorm: newNorm,
          verifiedManifest: verifiedManifest,
          nowMs: _nowMs(),
        );
        await _deleteJournalRow(opId);
        return FileMutationResult(
          success: true,
          opId: opId,
          affectedFileIds: verifiedManifest
              .map((m) => m.fileId)
              .toList(growable: false),
          affectedTrackIds: affected.trackIds,
          affectedAlbumIds: affected.albumIds,
        );
      } catch (e) {
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'move_folder_db_commit_failed',
          relativePath: newNorm,
          detail: 'Folder DB cascade commit failed (journal retained): $e',
        );
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail: 'DB cascade commit failed: $e',
          isolated: true,
        );
      }
    });
  }

  Future<({List<String> trackIds, List<String> albumIds})> _commitMoveFolderDb({
    required String opId,
    required String oldDirNorm,
    required String newDirNorm,
    required List<_VerifiedFolderManifestItem> verifiedManifest,
    required int nowMs,
  }) {
    return _db.runWriteTransaction<
        ({List<String> trackIds, List<String> albumIds})>(
      (tx) async {
        // Exact §4 BINARY-range query inside transaction, intersected with
        // verified manifest by (file_id, source_uri, revision)!
        final txCandidates = await tx.select(
          '''
SELECT file_id, source_uri, path_spelling, revision, cue_relative_path,
       ? || substr(source_uri, length(?) + 1) AS new_uri
FROM physical_files
WHERE source_type = 'local'
  AND status IN ('active', 'corrupt_unreadable')
  AND (
    source_uri = ?
    OR (source_uri >= ? || '/' AND source_uri < ? || '0')
  )
ORDER BY source_uri ASC, file_id ASC;''',
          <Object?>[
            newDirNorm,
            oldDirNorm,
            oldDirNorm,
            oldDirNorm,
            oldDirNorm,
          ],
        );

        final manifestById = <String, _VerifiedFolderManifestItem>{
          for (final item in verifiedManifest) item.fileId: item,
        };

        if (txCandidates.length != manifestById.length) {
          throw StateError(
            'Directory cascade candidate count drifted inside tx '
            '(expected=${manifestById.length}, actual=${txCandidates.length}).',
          );
        }

        final affectedTrackIds = <String>{};
        final affectedAlbumIds = <String>{};

        // 1. Update `physical_files` (intersected strictly with verified manifest).
        for (final row in txCandidates) {
          final fid = row['file_id']! as String;
          final curUri = row['source_uri']! as String;
          final curRev = row['revision']! as int;
          final computedNewUri = row['new_uri']! as String;
          final manifestItem = manifestById[fid];
          if (manifestItem == null ||
              manifestItem.srcRelPath != curUri ||
              manifestItem.dstRelPath != computedNewUri ||
              manifestItem.expectedRevision != curRev) {
            throw StateError(
              'Manifest mismatch inside tx for file "$fid" '
              '(uri=$curUri, rev=$curRev).',
            );
          }

          final oldSpelling = row['path_spelling'] as String?;
          final newSpelling = oldSpelling != null
              ? (SafePathNormalizer.reparentPrefix(
                    oldSpelling,
                    oldDirNorm,
                    newDirNorm,
                  ) ??
                  computedNewUri)
              : computedNewUri;

          final oldCue = row['cue_relative_path'] as String?;
          final newCue = oldCue != null
              ? (SafePathNormalizer.reparentPrefix(
                    oldCue,
                    oldDirNorm,
                    newDirNorm,
                  ) ??
                  oldCue)
              : null;

          await tx.update(
            '''
UPDATE physical_files
SET source_uri = ?,
    path_spelling = ?,
    cue_relative_path = ?,
    quick_hash_algo = CASE WHEN ? IS NOT NULL THEN ? ELSE quick_hash_algo END,
    quick_content_hash = COALESCE(?, quick_content_hash),
    full_content_hash = COALESCE(?, full_content_hash),
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ? AND revision = ?;''',
            <Object?>[
              computedNewUri,
              newSpelling,
              newCue,
              manifestItem.quickContentHash,
              ContentHashing.quickHashAlgorithm,
              manifestItem.quickContentHash,
              manifestItem.fullContentHash,
              nowMs,
              fid,
              curRev,
            ],
          );

          final tRows = await tx.select(
            'SELECT track_id, native_album_id FROM tracks WHERE file_id = ?;',
            <Object?>[fid],
          );
          for (final t in tRows) {
            affectedTrackIds.add(t['track_id']! as String);
            affectedAlbumIds.add(t['native_album_id']! as String);
          }
        }

        // 2. Update `albums` (BINARY range on folder_rel_path + origin_key).
        final albumRows = await tx.select(
          '''
SELECT album_id, origin_key, folder_rel_path, status
FROM albums
WHERE source_type = 'local'
  AND (
    folder_rel_path = ?
    OR (folder_rel_path >= ? || '/' AND folder_rel_path < ? || '0')
  );''',
          <Object?>[oldDirNorm, oldDirNorm, oldDirNorm],
        );

        for (final row in albumRows) {
          final aid = row['album_id']! as String;
          final oldFolder = row['folder_rel_path']! as String;
          final oldOrigin = row['origin_key']! as String;
          final newFolder = SafePathNormalizer.reparentPrefix(
                oldFolder,
                oldDirNorm,
                newDirNorm,
              ) ??
              oldFolder;
          final newOrigin = OriginKeyBuilder.reparentDirectoryPrefix(
                oldOrigin,
                oldDirNorm,
                newDirNorm,
              ) ??
              oldOrigin;

          await tx.update(
            'UPDATE albums SET folder_rel_path = ?, origin_key = ?, '
            'updated_at_ms = ? WHERE album_id = ?;',
            <Object?>[newFolder, newOrigin, nowMs, aid],
          );
          affectedAlbumIds.add(aid);
        }

        // 3. Update `correction_rules.target_origin_key`.
        final ruleRows = await tx.select(
          'SELECT rule_id, target_origin_key FROM correction_rules '
          'WHERE target_origin_key IS NOT NULL;',
        );
        for (final r in ruleRows) {
          final rid = r['rule_id']! as String;
          final oldOrigin = r['target_origin_key']! as String;
          final newOrigin = OriginKeyBuilder.reparentDirectoryPrefix(
            oldOrigin,
            oldDirNorm,
            newDirNorm,
          );
          if (newOrigin != null && newOrigin != oldOrigin) {
            await tx.update(
              'UPDATE correction_rules SET target_origin_key = ? '
              'WHERE rule_id = ?;',
              <Object?>[newOrigin, rid],
            );
          }
        }

        // 4. Update location fields in active `recovery_records.snapshot_json`.
        final recRows = await tx.select(
          '''
SELECT record_id, snapshot_json FROM recovery_records
WHERE record_type = 'album'
  AND status IN ('recoverable', 'missing_source');''',
        );
        for (final r in recRows) {
          final recId = r['record_id']! as String;
          final rawJson = r['snapshot_json']! as String;
          final updatedJson = _reparentRecoverySnapshotJson(
            rawJson,
            oldDirNorm,
            newDirNorm,
          );
          if (updatedJson != null && updatedJson != rawJson) {
            await tx.update(
              'UPDATE recovery_records SET snapshot_json = ? '
              'WHERE record_id = ?;',
              <Object?>[updatedJson, recId],
            );
          }
        }

        // 5. Update `track_lyrics.auto_external_relpath` (BINARY range).
        final lyricRows = await tx.select(
          '''
SELECT track_id, auto_external_relpath FROM track_lyrics
WHERE auto_external_relpath IS NOT NULL
  AND (
    auto_external_relpath = ?
    OR (auto_external_relpath >= ? || '/' AND auto_external_relpath < ? || '0')
  );''',
          <Object?>[oldDirNorm, oldDirNorm, oldDirNorm],
        );
        for (final r in lyricRows) {
          final tid = r['track_id']! as String;
          final oldPath = r['auto_external_relpath']! as String;
          final newPath = SafePathNormalizer.reparentPrefix(
            oldPath,
            oldDirNorm,
            newDirNorm,
          );
          if (newPath != null) {
            await tx.update(
              'UPDATE track_lyrics SET auto_external_relpath = ?, '
              'updated_at_ms = ? WHERE track_id = ?;',
              <Object?>[newPath, nowMs, tid],
            );
          }
        }

        // 6. Update `album_aux_files.relative_path` (BINARY range).
        final auxRows = await tx.select(
          '''
SELECT aux_id, relative_path FROM album_aux_files
WHERE relative_path = ?
   OR (relative_path >= ? || '/' AND relative_path < ? || '0');''',
          <Object?>[oldDirNorm, oldDirNorm, oldDirNorm],
        );
        for (final r in auxRows) {
          final auxId = r['aux_id']! as String;
          final oldPath = r['relative_path']! as String;
          final newPath = SafePathNormalizer.reparentPrefix(
            oldPath,
            oldDirNorm,
            newDirNorm,
          );
          if (newPath != null) {
            await tx.update(
              'UPDATE album_aux_files SET relative_path = ? WHERE aux_id = ?;',
              <Object?>[newPath, auxId],
            );
          }
        }

        // 7. Update `folder_category_suggestions.folder_rel_path` (BINARY range).
        final sugRows = await tx.select(
          '''
SELECT suggestion_id, folder_rel_path, dimension, suggested_norm
FROM folder_category_suggestions
WHERE folder_rel_path = ?
   OR (folder_rel_path >= ? || '/' AND folder_rel_path < ? || '0');''',
          <Object?>[oldDirNorm, oldDirNorm, oldDirNorm],
        );
        for (final r in sugRows) {
          final sid = r['suggestion_id']! as String;
          final oldPath = r['folder_rel_path']! as String;
          final dim = r['dimension']! as String;
          final norm = r['suggested_norm']! as String;
          final newPath = SafePathNormalizer.reparentPrefix(
            oldPath,
            oldDirNorm,
            newDirNorm,
          );
          if (newPath != null && newPath != oldPath) {
            final dup = await tx.select(
              'SELECT 1 FROM folder_category_suggestions '
              'WHERE folder_rel_path = ? AND dimension = ? AND suggested_norm = ?;',
              <Object?>[newPath, dim, norm],
            );
            if (dup.isEmpty) {
              await tx.update(
                'UPDATE folder_category_suggestions SET folder_rel_path = ? '
                'WHERE suggestion_id = ?;',
                <Object?>[newPath, sid],
              );
            } else {
              await tx.update(
                'DELETE FROM folder_category_suggestions WHERE suggestion_id = ?;',
                <Object?>[sid],
              );
            }
          }
        }

        // 8. Re-sync custom folder album links for old & new ancestor scopes.
        await _resyncAffectedCustomFolderAlbums(
          tx,
          folders: <String>{
            oldDirNorm,
            newDirNorm,
            SafePathNormalizer.parentFolder(oldDirNorm),
            SafePathNormalizer.parentFolder(newDirNorm),
          },
          nowMs: nowMs,
        );

        // 9. Sync FTS for all affected albums & tracks.
        for (final aid in affectedAlbumIds) {
          await _syncAlbumAndTracksSearchDocs(tx, aid);
        }

        await _updateJournalPhaseInTx(
          tx,
          opId: opId,
          phase: 'db_committed',
          nowMs: nowMs,
        );

        tx.markTablesChanged(
          const <String>[
            'physical_files',
            'albums',
            'tracks',
            'album_links',
            'correction_rules',
            'recovery_records',
            'track_lyrics',
            'album_aux_files',
            'folder_category_suggestions',
            'search_docs_meta',
            'fs_operation_journal',
          ],
        );

        return (
          trackIds: List<String>.unmodifiable(affectedTrackIds),
          albumIds: List<String>.unmodifiable(affectedAlbumIds),
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // §4 & §5 Explicit 3-Phase Crash-Safe Physical Deletion (NO Recovery Record!)
  // -------------------------------------------------------------------------

  /// 3-phase crash-safe explicit deletion of a physical file under
  /// `FsMutationLock`:
  /// `prepared` -> `stageDeleteToAppSupport` -> `fs_applied` -> single DB tx
  /// marking file & tracks `deleted_physical` and purging all associated
  /// relations + `db_committed` -> `unlinkVerifiedStage` -> delete journal.
  ///
  /// Explicitly creates NO `recovery_records` or `correction_rules` (§5).
  Future<FileMutationResult> deletePhysicalFileExplicit(
    String fileId, {
    bool deleteExclusiveCue = false,
  }) {
    return _db.runWithFsLock(() async {
      final opId = _nextId();
      final pfMap = await _db.selectSingleOrNullMap(
        'SELECT * FROM physical_files WHERE file_id = ?;',
        <Object?>[fileId],
      );
      if (pfMap == null) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.notFound,
          detail: 'Physical file "$fileId" not found.',
        );
      }
      final pf = PhysicalFileRow.fromMap(pfMap);
      if (pf.sourceType != 'local') {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidArgument,
          detail: 'Only local physical files can be deleted.',
        );
      }
      // Strictly refuse deleting via replaced_conflict / missing_file / deleted_physical!
      if (pf.status != 'active' && pf.status != 'corrupt_unreadable') {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail:
              'Refusing to delete physical file in status "${pf.status}" (must be active or corrupt_unreadable).',
        );
      }

      // Verify audio file identity & compute exact full SHA-256.
      final audioHash = await _fileGateway.computeHashes(
        pf.sourceUri,
        expected: ExpectedFileVersion(
          fileSizeBytes: pf.fileSizeBytes,
          mtimeNs: pf.mtimeNs,
          quickContentHash: pf.quickContentHash,
          fullContentHash: pf.fullContentHash,
        ),
        computeQuickHash: true,
        computeFullHash: true,
      );
      if (!audioHash.exists ||
          audioHash.errorCode != PlatformErrorCode.none ||
          audioHash.fullContentHash == null) {
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: audioHash.errorCode == PlatformErrorCode.none
              ? PlatformErrorCode.notFound
              : audioHash.errorCode,
          detail: audioHash.errorDetail ?? 'Audio file verification failed.',
        );
      }

      final entries = <Map<String, Object?>>[
        <String, Object?>{
          'entry_id': 'audio_0',
          'role': 'audio',
          'src_rel_path': pf.sourceUri,
          'file_size_bytes': audioHash.fileSizeBytes ?? pf.fileSizeBytes,
          'mtime_ns': audioHash.mtimeNs ?? pf.mtimeNs,
          'quick_content_hash':
              audioHash.quickContentHash ?? pf.quickContentHash,
          'full_content_hash': audioHash.fullContentHash!,
        },
      ];

      if (deleteExclusiveCue &&
          pf.isCueImage &&
          pf.cueRelativePath != null &&
          pf.cueRelativePath!.isNotEmpty) {
        final cueRel = pf.cueRelativePath!;
        final shared = await _db.selectMaps(
          '''
SELECT file_id FROM physical_files
WHERE source_type = 'local'
  AND status IN ('active', 'corrupt_unreadable')
  AND cue_relative_path = ?
  AND file_id <> ?;''',
          <Object?>[cueRel, pf.fileId],
        );
        if (shared.isNotEmpty) {
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail:
                'CUE sheet "$cueRel" is shared by other physical files; refusing to delete.',
          );
        }
        final cueHash = await _fileGateway.computeHashes(
          cueRel,
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!cueHash.exists ||
            cueHash.errorCode != PlatformErrorCode.none ||
            cueHash.fullContentHash == null) {
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: cueHash.errorCode == PlatformErrorCode.none
                ? PlatformErrorCode.notFound
                : cueHash.errorCode,
            detail: 'Exclusive CUE "$cueRel" could not be verified.',
          );
        }
        entries.add(<String, Object?>{
          'entry_id': 'cue_0',
          'role': 'cue',
          'src_rel_path': cueRel,
          'file_size_bytes': cueHash.fileSizeBytes ?? 0,
          'mtime_ns': cueHash.mtimeNs ?? 0,
          'full_content_hash': cueHash.fullContentHash!,
        });
      }

      // Collect private lyric filenames for post-commit cleanup.
      final lyricRows = await _db.selectMaps(
        '''
SELECT tl.manual_imported_filename
FROM track_lyrics tl
JOIN tracks t ON t.track_id = tl.track_id
WHERE t.file_id = ? AND tl.manual_imported_filename IS NOT NULL;''',
        <Object?>[pf.fileId],
      );
      final privateLyrics = <String>[
        for (final r in lyricRows)
          if (r['manual_imported_filename'] is String)
            r['manual_imported_filename']! as String,
      ];

      final payload = <String, Object?>{
        'version': _kJournalSchemaVersion,
        'op_id': opId,
        'file_id': pf.fileId,
        'expected_revision': pf.revision,
        'entries': entries,
        'private_lyric_filenames': privateLyrics,
      };

      // Phase 1: persist `prepared` journal (synchronous=FULL).
      await _insertJournalRow(
        opId: opId,
        opType: 'delete_file',
        phase: 'prepared',
        workDirRel: 'delete_staging/$opId',
        payload: payload,
      );

      // Phase 2: stage verified originals into private delete_staging/<opId>.
      final stagedEntries = <Map<String, Object?>>[];
      for (final entry in entries) {
        final stageRes = await _fileGateway.stageDeleteToAppSupport(
          srcRelPath: entry['src_rel_path']! as String,
          opId: opId,
          entryId: entry['entry_id']! as String,
          expected: ExpectedFileVersion(
            fileSizeBytes: entry['file_size_bytes']! as int,
            mtimeNs: entry['mtime_ns'] as int?,
            quickContentHash: entry['quick_content_hash'] as String?,
            fullContentHash: entry['full_content_hash']! as String,
          ),
        );
        if (!stageRes.success) {
          // Restore any already staged entries.
          var allRestored = true;
          for (final prev in stagedEntries.reversed) {
            final rb = await _fileGateway.restoreStagedDelete(
              opId: opId,
              entryId: prev['entry_id']! as String,
              dstRelPath: prev['src_rel_path']! as String,
              expected: ExpectedFileVersion(
                fileSizeBytes: prev['file_size_bytes']! as int,
                fullContentHash: prev['full_content_hash']! as String,
              ),
            );
            if (!rb.success) {
              allRestored = false;
            }
          }
          if (allRestored) {
            await _deleteJournalRow(opId);
            return FileMutationResult(
              success: false,
              opId: opId,
              errorCode: stageRes.errorCode,
              detail: stageRes.detail ?? 'Failed to stage file for deletion.',
            );
          }
          await _recordScanIssue(
            groupKey: 'fs_op:$opId',
            issueCode: 'delete_stage_partial_rollback_failed',
            relativePath: entry['src_rel_path']! as String,
            detail: 'Delete staging failed and rollback was incomplete.',
          );
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: stageRes.errorCode,
            detail: 'Delete staging failed and rollback incomplete.',
            isolated: true,
          );
        }
        stagedEntries.add(entry);
      }

      // Confirm sources are empty before `fs_applied`.
      for (final entry in entries) {
        final check = await _fileGateway.inspectFileIdentity(
          entry['src_rel_path']! as String,
        );
        if (check.errorCode != PlatformErrorCode.none || check.exists) {
          await _recordScanIssue(
            groupKey: 'fs_op:$opId',
            issueCode: 'delete_source_still_present_after_stage',
            relativePath: entry['src_rel_path']! as String,
            detail: 'Source still present after staging; aborting DB commit.',
          );
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail: 'Source still present after staging; journal preserved.',
            isolated: true,
          );
        }
      }

      await _updateJournalPhase(opId: opId, phase: 'fs_applied');

      // Phase 3: single FULL-sync DB transaction marking deleted_physical,
      // purging all track relations, fixing cursor, cleaning empty native
      // albums & dead recovery snapshots, and advancing journal to db_committed.
      final nowMs = _nowMs();
      late final ({List<String> trackIds, List<String> albumIds}) dbAffected;
      try {
        dbAffected = await _db.runWriteTransaction<
            ({List<String> trackIds, List<String> albumIds})>(
          (tx) async {
            final curRows = await tx.select(
              'SELECT revision, status, full_content_hash, file_size_bytes, '
              'source_uri FROM physical_files WHERE file_id = ?;',
              <Object?>[pf.fileId],
            );
            if (curRows.isEmpty) {
              throw StateError('Physical file ${pf.fileId} vanished.');
            }
            final curRev = curRows.first['revision']! as int;
            if (curRev != pf.revision) {
              throw StateError(
                'Physical file revision drifted ($curRev != ${pf.revision}).',
              );
            }

            await tx.update(
              '''
UPDATE physical_files
SET status = 'deleted_physical',
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ? AND revision = ?;''',
              <Object?>[nowMs, pf.fileId, pf.revision],
            );

            final trackRows = await tx.select(
              'SELECT track_id, native_album_id FROM tracks WHERE file_id = ?;',
              <Object?>[pf.fileId],
            );
            final affectedTrackIds = <String>[];
            final affectedNativeAlbums = <String>{};
            final affectedCustomAlbums = <String>{};

            for (final r in trackRows) {
              affectedTrackIds.add(r['track_id']! as String);
              affectedNativeAlbums.add(r['native_album_id']! as String);
            }

            final deletedContextPositions = <int>{};
            for (final tid in affectedTrackIds) {
              final customLinks = await tx.select(
                'SELECT album_id FROM album_links WHERE track_id = ?;',
                <Object?>[tid],
              );
              for (final cl in customLinks) {
                affectedCustomAlbums.add(cl['album_id']! as String);
              }

              final ctxPosRows = await tx.select(
                'SELECT position FROM playback_context_items WHERE track_id = ?;',
                <Object?>[tid],
              );
              for (final p in ctxPosRows) {
                deletedContextPositions.add(p['position']! as int);
              }

              await tx.update(
                'DELETE FROM playlist_items WHERE track_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                'DELETE FROM track_categories WHERE track_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                'DELETE FROM track_lyrics WHERE track_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                'DELETE FROM play_history WHERE track_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                'DELETE FROM playback_context_items WHERE track_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                'DELETE FROM playback_receipts WHERE track_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                'DELETE FROM album_links WHERE track_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                "DELETE FROM search_docs_meta WHERE entity_type = 'track' "
                'AND entity_id = ?;',
                <Object?>[tid],
              );
              await tx.update(
                "UPDATE tracks SET status = 'deleted_physical', "
                'updated_at_ms = ? WHERE track_id = ?;',
                <Object?>[nowMs, tid],
              );
            }

            // Fix playback_state cursor if current track or anchor position hit.
            await _fixPlaybackCursorIfHit(
              tx,
              removedTrackIds: affectedTrackIds.toSet(),
              removedPositions: deletedContextPositions,
              nowMs: nowMs,
            );

            // Handle affected native albums: retire empty ones, recompute
            // non-empty ones.
            for (final aid in affectedNativeAlbums) {
              final remaining = await tx.select(
                '''
SELECT track_id, audio_badge, artwork_sha256
FROM tracks
WHERE native_album_id = ?
  AND status NOT IN ('deleted_physical', 'retired');''',
                <Object?>[aid],
              );
              if (remaining.isEmpty) {
                await tx.update(
                  'DELETE FROM album_favorites WHERE album_id = ?;',
                  <Object?>[aid],
                );
                await tx.update(
                  '''
UPDATE albums
SET status = 'deleted_physical',
    badge_flags = 0,
    content_size_sig = NULL,
    content_full_sig = NULL,
    updated_at_ms = ?
WHERE album_id = ?;''',
                  <Object?>[nowMs, aid],
                );
                await tx.update(
                  "DELETE FROM search_docs_meta WHERE entity_type = 'album' "
                  'AND entity_id = ?;',
                  <Object?>[aid],
                );
                // Release now-targetless rules & delete dead recovery records.
                final rules = await tx.select(
                  'SELECT rule_id FROM correction_rules WHERE target_album_id = ?;',
                  <Object?>[aid],
                );
                for (final rule in rules) {
                  final rid = rule['rule_id']! as String;
                  await tx.update(
                    'DELETE FROM recovery_records WHERE rule_id = ?;',
                    <Object?>[rid],
                  );
                  await tx.update(
                    'UPDATE correction_rules SET is_active = 0, '
                    'released_at_ms = COALESCE(released_at_ms, ?) '
                    'WHERE rule_id = ?;',
                    <Object?>[nowMs, rid],
                  );
                }
              } else {
                final badgeFlags = AudioBadgeClassifier.aggregateAlbumBadgeFlags(
                  remaining.map((r) => (r['audio_badge'] as String?) ?? 'none'),
                );
                String? coverSha;
                for (final r in remaining) {
                  if (r['artwork_sha256'] is String) {
                    coverSha = r['artwork_sha256']! as String;
                    break;
                  }
                }
                await tx.update(
                  '''
UPDATE albums
SET badge_flags = ?,
    cover_artwork_sha256 = COALESCE(?, cover_artwork_sha256),
    content_size_sig = NULL,
    content_full_sig = NULL,
    updated_at_ms = ?
WHERE album_id = ?;''',
                  <Object?>[badgeFlags, coverSha, nowMs, aid],
                );
                await _syncAlbumSearchDocOnly(tx, aid);
              }
            }

            // Recompute badges for affected custom folder albums.
            for (final cid in affectedCustomAlbums) {
              await _recomputeAlbumBadgesAndCover(tx, cid, nowMs);
            }

            // Clean dead references inside remaining recovery_records snapshots
            // and invalidate affected pending_album_favorites anchors (§5 & §8).
            await _purgeDeletedFileFromRecoverySnapshots(
              tx,
              deletedFileId: pf.fileId,
              deletedTrackIds: affectedTrackIds.toSet(),
              nowMs: nowMs,
            );
            await _invalidatePendingAlbumFavoritesForDeletedFile(
              tx,
              deletedFileId: pf.fileId,
              deletedSourceUri: pf.sourceUri,
              deletedFullHash: audioHash.fullContentHash!,
              deletedTrackIds: affectedTrackIds.toSet(),
            );

            await _updateJournalPhaseInTx(
              tx,
              opId: opId,
              phase: 'db_committed',
              nowMs: nowMs,
            );

            tx.markTablesChanged(
              const <String>[
                'physical_files',
                'albums',
                'tracks',
                'album_links',
                'album_favorites',
                'playlist_items',
                'track_categories',
                'track_lyrics',
                'play_history',
                'playback_context_items',
                'playback_receipts',
                'playback_state',
                'correction_rules',
                'recovery_records',
                'pending_album_favorites',
                'search_docs_meta',
                'fs_operation_journal',
              ],
            );

            return (
              trackIds: List<String>.unmodifiable(affectedTrackIds),
              albumIds: List<String>.unmodifiable(
                <String>{...affectedNativeAlbums, ...affectedCustomAlbums},
              ),
            );
          },
          fullSync: true,
        );
      } catch (e) {
        // DB failed BEFORE commit: restore staged files back to Music/!
        var allRestored = true;
        for (final entry in entries.reversed) {
          final rb = await _fileGateway.restoreStagedDelete(
            opId: opId,
            entryId: entry['entry_id']! as String,
            dstRelPath: entry['src_rel_path']! as String,
            expected: ExpectedFileVersion(
              fileSizeBytes: entry['file_size_bytes']! as int,
              fullContentHash: entry['full_content_hash']! as String,
            ),
          );
          if (!rb.success) {
            allRestored = false;
          }
        }
        if (allRestored) {
          await _deleteJournalRow(opId);
          return FileMutationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail: 'DB commit aborted and staged file restored: $e',
          );
        }
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'delete_db_failed_restore_failed',
          relativePath: pf.sourceUri,
          detail: 'DB commit failed ($e) and staged file restore failed.',
        );
        return FileMutationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.ioError,
          detail: 'DB commit failed and restore incomplete; journal retained.',
          isolated: true,
        );
      }

      // Phase 4: unlink verified staged files and delete journal.
      var allUnlinked = true;
      for (final entry in entries) {
        final unlinkRes = await _fileGateway.unlinkVerifiedStage(
          opId: opId,
          entryId: entry['entry_id']! as String,
          expectedSizeBytes: entry['file_size_bytes']! as int,
          expectedFullHash: entry['full_content_hash']! as String,
        );
        if (!unlinkRes.success) {
          allUnlinked = false;
          await _recordScanIssue(
            groupKey: 'fs_op:$opId',
            issueCode: 'delete_unlink_stage_failed',
            relativePath: entry['src_rel_path']! as String,
            detail: 'Failed to unlink verified stage "${entry['entry_id']}": '
                '${unlinkRes.errorCode} ${unlinkRes.detail ?? ''}',
          );
        }
      }

      await _cleanupUnreferencedPrivateLyrics(privateLyrics);

      if (allUnlinked) {
        await _deleteJournalRow(opId);
      }

      return FileMutationResult(
        success: true,
        opId: opId,
        affectedFileIds: <String>[pf.fileId],
        affectedTrackIds: dbAffected.trackIds,
        affectedAlbumIds: dbAffected.albumIds,
        isolated: !allUnlinked,
      );
    });
  }

  // -------------------------------------------------------------------------
  // Audit 03: Whole-Image Share Info & Verified Share
  // -------------------------------------------------------------------------

  /// Computes verified share info for [trackId], counting ALL active tracks
  /// backed by its physical audio file (never just displayed subset count).
  Future<WholeImageShareInfo?> getWholeImageShareInfo(String trackId) async {
    final row = await _db.selectSingleOrNullMap(
      '''
SELECT t.track_id,
       t.status AS track_status,
       pf.*
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.track_id = ?;''',
      <Object?>[trackId],
    );
    if (row == null) return null;
    if (row['track_status'] != 'active') return null;

    final pf = PhysicalFileRow.fromMap(row);
    if (!pf.isPlayableStatus) return null;

    final countRow = await _db.selectSingleOrNullMap(
      "SELECT COUNT(*) AS cnt FROM tracks WHERE file_id = ? AND status = 'active';",
      <Object?>[pf.fileId],
    );
    final activeTrackCount = (countRow?['cnt'] as int?) ?? 0;
    if (activeTrackCount <= 0) return null;

    return WholeImageShareInfo(
      trackId: trackId,
      fileId: pf.fileId,
      relativePath: pf.sourceUri,
      fileName: SafePathNormalizer.fileName(pf.sourceUri),
      isCueImage: pf.isCueImage || activeTrackCount > 1,
      activeTrackCount: activeTrackCount,
      fileSizeBytes: pf.fileSizeBytes,
      mtimeNs: pf.mtimeNs,
      revision: pf.revision,
      quickContentHash: pf.quickContentHash,
      fullContentHash: pf.fullContentHash,
    );
  }

  /// Re-verifies exact physical file version (and optional [expectedInfo])
  /// before invoking [SandboxFileGateway.shareFile] on ONLY the audio file.
  Future<FileOpResult> shareTrackFileVerified(
    String trackId, {
    WholeImageShareInfo? expectedInfo,
  }) async {
    final info = await getWholeImageShareInfo(trackId);
    if (info == null) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.notFound,
        detail: 'Track or active backing physical file is unavailable.',
      );
    }

    if (expectedInfo != null) {
      if (expectedInfo.fileId != info.fileId ||
          expectedInfo.relativePath != info.relativePath ||
          expectedInfo.revision != info.revision ||
          expectedInfo.fileSizeBytes != info.fileSizeBytes ||
          expectedInfo.mtimeNs != info.mtimeNs ||
          expectedInfo.activeTrackCount != info.activeTrackCount) {
        return FileOpResult.failure(
          errorCode: PlatformErrorCode.versionMismatch,
          relativePath: info.relativePath,
          detail:
              'File version or track scope changed after confirmation; please re-confirm.',
        );
      }
    }

    final pfRow = await _db.selectSingleOrNullMap(
      'SELECT volume_key, fs_resource_id, generation_id '
      'FROM physical_files WHERE file_id = ?;',
      <Object?>[info.fileId],
    );

    return _fileGateway.shareFile(
      relativePath: info.relativePath,
      expected: ExpectedFileVersion(
        fileSizeBytes: info.fileSizeBytes,
        mtimeNs: info.mtimeNs,
        quickContentHash: info.quickContentHash,
        fullContentHash: info.fullContentHash,
        volumeKey: pfRow?['volume_key'] as String?,
        fsResourceKey: pfRow?['fs_resource_id'] as String?,
        generationId: pfRow?['generation_id'] as String?,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Audit 02 / §5: Missing Track Index Cleanup (Preview & Protected Commit)
  // -------------------------------------------------------------------------

  /// Read-only preview of `清理缺失索引` for a single missing `track_id`.
  ///
  /// Lists all impacted references and evaluates the complete protection graph
  /// (active whole-album favorites, unexpired recovery snapshots by local ID OR
  /// file evidence + segment, and `pending_album_favorites` anchors).
  Future<MissingTrackCleanupPreview?> previewMissingTrackCleanup(
    String trackId, {
    int? nowMs,
  }) async {
    final effectiveNowMs = nowMs ?? _nowMs();
    final retentionDays = await _db.getRecoveryRetentionDays();

    final row = await _db.selectSingleOrNullMap(
      '''
SELECT t.track_id,
       t.file_id,
       t.native_album_id,
       t.is_cue_track,
       t.cue_track_no,
       t.start_frame,
       t.end_frame,
       t.pregap_start_frame,
       t.title_raw,
       t.status AS track_status,
       pf.source_uri,
       pf.status AS file_status,
       pf.revision AS file_revision,
       pf.file_size_bytes,
       pf.quick_content_hash,
       pf.full_content_hash,
       pf.sample_rate,
       a.status AS native_album_status,
       a.title_display AS native_album_title
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.track_id = ?;''',
      <Object?>[trackId],
    );
    if (row == null) return null;

    final fileId = row['file_id']! as String;
    final nativeAlbumId = row['native_album_id']! as String;
    final fileStatus = row['file_status']! as String;
    final fileRevision = row['file_revision']! as int;
    final sourceUri = row['source_uri']! as String;
    final nativeAlbumStatus = row['native_album_status']! as String;

    String? ineligibleReason;
    if (fileStatus == 'replaced_conflict') {
      ineligibleReason =
          'File is in replaced_conflict state; resolve conflict before cleanup.';
    } else if (fileStatus != 'missing_file') {
      ineligibleReason =
          'Only missing_file tracks are eligible for missing index cleanup '
          '(current status: $fileStatus).';
    }

    final impact = await _collectMissingTrackImpact(
      selectFn: _db.selectMaps,
      trackId: trackId,
      fileId: fileId,
    );

    final protection = await _evaluateProtectionGraph(
      selectFn: _db.selectMaps,
      trackId: trackId,
      fileId: fileId,
      nativeAlbumId: nativeAlbumId,
      sourceUri: sourceUri,
      fileSizeBytes: (row['file_size_bytes'] as int?) ?? 0,
      quickContentHash: row['quick_content_hash'] as String?,
      fullContentHash: row['full_content_hash'] as String?,
      isCueTrack: ((row['is_cue_track'] as int?) ?? 0) != 0,
      cueTrackNo: (row['cue_track_no'] as int?) ?? 0,
      startFrame: (row['start_frame'] as int?) ?? 0,
      endFrame: row['end_frame'] as int?,
      pregapStartFrame: row['pregap_start_frame'] as int?,
      nowMs: effectiveNowMs,
      retentionDays: retentionDays,
    );

    return MissingTrackCleanupPreview(
      trackId: trackId,
      fileId: fileId,
      nativeAlbumId: nativeAlbumId,
      sourceUri: sourceUri,
      fileStatus: fileStatus,
      fileRevision: fileRevision,
      trackTitle: (row['title_raw'] as String?) ?? '',
      isSingleTrackFavorited: impact.isSingleTrackFavorited,
      ordinaryPlaylists: impact.ordinaryPlaylists,
      categories: impact.categories,
      playHistoryCount: impact.playHistoryCount,
      playbackContextPositions: impact.playbackContextPositions,
      hitsCurrentPlaybackCursor: impact.hitsCurrentPlaybackCursor,
      hasTrackLyrics: impact.hasTrackLyrics,
      isBackupPlaceholderGrayRow: nativeAlbumStatus == 'restore_anchor',
      siblingTrackCountOnFile: impact.siblingTrackCountOnFile,
      protectionReasons: protection.reasons,
      expiredRecoveryRecordCount: protection.expiredCount,
      retentionDays: retentionDays,
      previewedAtMs: effectiveNowMs,
      ineligibleReason: ineligibleReason,
    );
  }

  /// Commits a previously previewed `清理缺失索引` operation under
  /// `FsMutationLock`.
  ///
  /// Re-verifies disk absence, `missing_file` status, settled playback
  /// receipts, unchanged impact scope, and protection graph inside a single
  /// FULL-sync transaction alongside expired recovery cleanup.
  ///
  /// NEVER touches disk, NEVER writes `deleted_physical`, NEVER creates
  /// correction rules or recovery records, and NEVER deletes
  /// `backup_restore_history`.
  Future<MissingTrackCleanupResult> commitMissingTrackCleanup(
    MissingTrackCleanupPreview preview, {
    int? nowMs,
  }) {
    if (!preview.isEligibleStatus) {
      return Future<MissingTrackCleanupResult>.value(
        MissingTrackCleanupResult(
          status: MissingTrackCleanupStatus.refusedFileStatus,
          trackId: preview.trackId,
          detail: preview.ineligibleReason ??
              'Preview is not eligible (status=${preview.fileStatus}).',
        ),
      );
    }
    if (preview.isProtected) {
      return Future<MissingTrackCleanupResult>.value(
        MissingTrackCleanupResult(
          status: MissingTrackCleanupStatus.blockedByProtection,
          trackId: preview.trackId,
          protectionReasons: preview.protectionReasons,
          detail: 'Protected by active album favorite, recovery snapshot, or '
              'pending album favorite anchor.',
        ),
      );
    }

    return _db.runWithFsLock(() async {
      final effectiveNowMs = nowMs ?? _nowMs();
      final retentionDays = await _db.getRecoveryRetentionDays();

      // Outside tx: verify DB still shows missing_file and disk does NOT have
      // a file at sourceUri (nor a protection lock / temp read error!).
      final preRow = await _db.selectSingleOrNullMap(
        '''
SELECT t.track_id, pf.file_id, pf.status AS file_status, pf.revision,
       pf.source_uri
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.track_id = ?;''',
        <Object?>[preview.trackId],
      );
      if (preRow == null) {
        return MissingTrackCleanupResult(
          status: MissingTrackCleanupStatus.notFound,
          trackId: preview.trackId,
          detail: 'Track no longer exists.',
        );
      }
      final curFileStatus = preRow['file_status']! as String;
      final curRevision = preRow['revision']! as int;
      final curSourceUri = preRow['source_uri']! as String;
      if (curFileStatus != 'missing_file' ||
          curRevision != preview.fileRevision ||
          curSourceUri != preview.sourceUri) {
        return MissingTrackCleanupResult(
          status: MissingTrackCleanupStatus.refusedFileStatus,
          trackId: preview.trackId,
          detail:
              'File state changed (status=$curFileStatus, rev=$curRevision).',
        );
      }

      // Check disk outside transaction.
      final diskInfo = await _fileGateway.inspectFileIdentity(curSourceUri);
      if (diskInfo.errorCode == PlatformErrorCode.protectedDataUnavailable ||
          diskInfo.errorCode == PlatformErrorCode.permissionDenied ||
          diskInfo.errorCode == PlatformErrorCode.ioError) {
        return MissingTrackCleanupResult(
          status: MissingTrackCleanupStatus.refusedProtectedDataUnavailable,
          trackId: preview.trackId,
          detail:
              'Temporary read/protection error (${diskInfo.errorCode}) is not treated as missing.',
        );
      }
      if (diskInfo.exists) {
        return MissingTrackCleanupResult(
          status: MissingTrackCleanupStatus.refusedFileReturnedOnDisk,
          trackId: preview.trackId,
          detail:
              'A file now exists at "$curSourceUri"; run scanner before any cleanup.',
        );
      }

      // Check for in-flight unsettled playback receipts.
      final unsettledReceipts = await _db.selectMaps(
        'SELECT token FROM playback_receipts '
        'WHERE track_id = ? AND rendered = 0;',
        <Object?>[preview.trackId],
      );
      if (unsettledReceipts.isNotEmpty) {
        return MissingTrackCleanupResult(
          status: MissingTrackCleanupStatus.refusedInFlightPlayback,
          trackId: preview.trackId,
          detail:
              'Unsettled playback receipts exist for "${preview.trackId}"; aborting cleanup.',
        );
      }

      String? privateLyricToCleanup;

      final result = await _db.runWriteTransaction<MissingTrackCleanupResult>(
        (tx) async {
          // 1. Purge expired recovery records in the SAME transaction (§5)
          //    so future retention increases cannot resurrect expired snapshots.
          await tx.update(
            '''
UPDATE correction_rules SET is_active = 0, released_at_ms = ?
WHERE rule_type = 'cancel_custom' AND is_active = 1 AND rule_id IN (
  SELECT rule_id FROM recovery_records
  WHERE status IN ('recoverable', 'missing_source')
    AND ? - deleted_at_ms >= ? * $_kMsPerDay
);''',
            <Object?>[effectiveNowMs, effectiveNowMs, retentionDays],
          );
          final expiredDeleted = await tx.update(
            '''
DELETE FROM recovery_records
WHERE status IN ('recoverable', 'missing_source')
  AND ? - deleted_at_ms >= ? * $_kMsPerDay;''',
            <Object?>[effectiveNowMs, retentionDays],
          );

          // 2. Re-check target track, physical file, revision & status.
          final txRows = await tx.select(
            '''
SELECT t.track_id,
       t.file_id,
       t.native_album_id,
       t.is_cue_track,
       t.cue_track_no,
       t.start_frame,
       t.end_frame,
       t.pregap_start_frame,
       pf.source_uri,
       pf.status AS file_status,
       pf.revision AS file_revision,
       pf.file_size_bytes,
       pf.quick_content_hash,
       pf.full_content_hash,
       a.status AS native_album_status
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.track_id = ?;''',
            <Object?>[preview.trackId],
          );
          if (txRows.isEmpty) {
            return MissingTrackCleanupResult(
              status: MissingTrackCleanupStatus.notFound,
              trackId: preview.trackId,
            );
          }
          final row = txRows.first;
          final fileId = row['file_id']! as String;
          final nativeAlbumId = row['native_album_id']! as String;
          final fileStatus = row['file_status']! as String;
          final fileRev = row['file_revision']! as int;
          final nativeAlbumStatus = row['native_album_status']! as String;

          if (fileStatus != 'missing_file' ||
              fileRev != preview.fileRevision ||
              fileId != preview.fileId) {
            throw _CleanupAbortSignal(
              MissingTrackCleanupResult(
                status: MissingTrackCleanupStatus.refusedFileStatus,
                trackId: preview.trackId,
                detail: 'File status or revision drifted inside transaction.',
              ),
            );
          }

          // Re-check unsettled playback receipts inside tx.
          final txUnsettled = await tx.select(
            'SELECT 1 FROM playback_receipts '
            'WHERE track_id = ? AND rendered = 0 LIMIT 1;',
            <Object?>[preview.trackId],
          );
          if (txUnsettled.isNotEmpty) {
            throw _CleanupAbortSignal(
              MissingTrackCleanupResult(
                status: MissingTrackCleanupStatus.refusedInFlightPlayback,
                trackId: preview.trackId,
                detail: 'Unsettled playback receipt appeared concurrently.',
              ),
            );
          }

          // 3. Re-verify protection graph inside tx.
          final protection = await _evaluateProtectionGraph(
            selectFn: tx.select,
            trackId: preview.trackId,
            fileId: fileId,
            nativeAlbumId: nativeAlbumId,
            sourceUri: row['source_uri']! as String,
            fileSizeBytes: (row['file_size_bytes'] as int?) ?? 0,
            quickContentHash: row['quick_content_hash'] as String?,
            fullContentHash: row['full_content_hash'] as String?,
            isCueTrack: ((row['is_cue_track'] as int?) ?? 0) != 0,
            cueTrackNo: (row['cue_track_no'] as int?) ?? 0,
            startFrame: (row['start_frame'] as int?) ?? 0,
            endFrame: row['end_frame'] as int?,
            pregapStartFrame: row['pregap_start_frame'] as int?,
            nowMs: effectiveNowMs,
            retentionDays: retentionDays,
          );
          if (protection.reasons.isNotEmpty) {
            throw _CleanupAbortSignal(
              MissingTrackCleanupResult(
                status: MissingTrackCleanupStatus.blockedByProtection,
                trackId: preview.trackId,
                protectionReasons: protection.reasons,
                detail: 'Protection condition triggered during commit.',
              ),
            );
          }

          // 4. Re-verify impacted scope has not drifted since preview!
          final currentImpact = await _collectMissingTrackImpact(
            selectFn: tx.select,
            trackId: preview.trackId,
            fileId: fileId,
          );
          if (!_isSameCleanupScope(preview, currentImpact)) {
            throw _CleanupAbortSignal(
              MissingTrackCleanupResult(
                status: MissingTrackCleanupStatus.refusedScopeDrifted,
                trackId: preview.trackId,
                detail:
                    'Impacted references changed since preview; refresh preview and re-confirm.',
              ),
            );
          }

          // Capture private lyric filename if any.
          final lyrRows = await tx.select(
            'SELECT manual_imported_filename FROM track_lyrics '
            'WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          if (lyrRows.isNotEmpty &&
              lyrRows.first['manual_imported_filename'] is String) {
            privateLyricToCleanup =
                lyrRows.first['manual_imported_filename']! as String;
          }

          // Capture linked custom albums for badge/cover refresh.
          final linkedCustom = await tx.select(
            'SELECT album_id FROM album_links WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          final customAlbumIds = <String>[
            for (final r in linkedCustom) r['album_id']! as String,
          ];

          // 5. Explicitly clear ALL references for ONLY this track_id.
          await tx.update(
            'DELETE FROM playlist_items WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          await tx.update(
            'DELETE FROM track_categories WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          await tx.update(
            'DELETE FROM track_lyrics WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          await tx.update(
            'DELETE FROM play_history WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          await tx.update(
            'DELETE FROM playback_receipts WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          await tx.update(
            'DELETE FROM playback_context_items WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          await tx.update(
            'DELETE FROM album_links WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );
          await tx.update(
            "DELETE FROM search_docs_meta WHERE entity_type = 'track' "
            'AND entity_id = ?;',
            <Object?>[preview.trackId],
          );

          await _fixPlaybackCursorIfHit(
            tx,
            removedTrackIds: <String>{preview.trackId},
            removedPositions: currentImpact.playbackContextPositions.toSet(),
            nowMs: effectiveNowMs,
          );

          // 6. Delete the track row itself (sibling tracks on same file stay intact!).
          await tx.update(
            'DELETE FROM tracks WHERE track_id = ?;',
            <Object?>[preview.trackId],
          );

          // 7. Recompute native album / clean empty unreferenced restore_anchor
          //    shells (NEVER write deleted_physical or touch backup_restore_history!).
          var reclaimedAnchor = false;
          var reclaimedPlaceholderFile = false;

          final remainingTracksOnAlbum = await tx.select(
            'SELECT COUNT(*) AS cnt FROM tracks WHERE native_album_id = ?;',
            <Object?>[nativeAlbumId],
          );
          final albumTrackCount =
              (remainingTracksOnAlbum.first['cnt'] as int?) ?? 0;

          if (albumTrackCount == 0 && nativeAlbumStatus == 'restore_anchor') {
            final hasRule = await tx.select(
              'SELECT 1 FROM correction_rules WHERE target_album_id = ? LIMIT 1;',
              <Object?>[nativeAlbumId],
            );
            final hasFav = await tx.select(
              'SELECT 1 FROM album_favorites WHERE album_id = ? LIMIT 1;',
              <Object?>[nativeAlbumId],
            );
            if (hasRule.isEmpty && hasFav.isEmpty) {
              await tx.update(
                "DELETE FROM search_docs_meta WHERE entity_type = 'album' "
                'AND entity_id = ?;',
                <Object?>[nativeAlbumId],
              );
              await tx.update(
                'DELETE FROM albums WHERE album_id = ?;',
                <Object?>[nativeAlbumId],
              );
              reclaimedAnchor = true;
            }
          } else {
            await tx.update(
              'UPDATE albums SET content_size_sig = NULL, '
              'content_full_sig = NULL, updated_at_ms = ? WHERE album_id = ?;',
              <Object?>[effectiveNowMs, nativeAlbumId],
            );
            await _recomputeAlbumBadgesAndCover(tx, nativeAlbumId, effectiveNowMs);
            await _syncAlbumSearchDocOnly(tx, nativeAlbumId);
          }

          final remainingTracksOnFile = await tx.select(
            'SELECT COUNT(*) AS cnt FROM tracks WHERE file_id = ?;',
            <Object?>[fileId],
          );
          final fileTrackCount =
              (remainingTracksOnFile.first['cnt'] as int?) ?? 0;
          if (fileTrackCount == 0 && nativeAlbumStatus == 'restore_anchor') {
            await tx.update(
              'DELETE FROM physical_files WHERE file_id = ?;',
              <Object?>[fileId],
            );
            reclaimedPlaceholderFile = true;
          }

          for (final cid in customAlbumIds) {
            await _recomputeAlbumBadgesAndCover(tx, cid, effectiveNowMs);
          }

          tx.markTablesChanged(
            const <String>[
              'tracks',
              'physical_files',
              'albums',
              'album_links',
              'playlist_items',
              'track_categories',
              'track_lyrics',
              'play_history',
              'playback_receipts',
              'playback_context_items',
              'playback_state',
              'correction_rules',
              'recovery_records',
              'search_docs_meta',
            ],
          );

          return MissingTrackCleanupResult(
            status: MissingTrackCleanupStatus.cleaned,
            trackId: preview.trackId,
            expiredRecordsPurged: expiredDeleted,
            reclaimedRestoreAnchorAlbum: reclaimedAnchor,
            reclaimedPlaceholderFile: reclaimedPlaceholderFile,
          );
        },
        fullSync: true,
      ).catchError((Object e) {
        if (e is _CleanupAbortSignal) {
          return e.result;
        }
        throw e;
      });

      if (result.isSuccess && privateLyricToCleanup != null) {
        await _cleanupUnreferencedPrivateLyrics(<String>[privateLyricToCleanup!]);
      }

      return result;
    });
  }

  // -------------------------------------------------------------------------
  // §4 CUE Lossless Split (1 -> N) & Merge (N -> 1)
  // -------------------------------------------------------------------------

  /// Crash-journaled lossless CUE split (`1 -> N`) under `FsMutationLock`.
  ///
  /// Atomically inserts new `physical_files`, rebinds ALL existing `tracks`
  /// preserving `track_id` and every user relation (favorites, playlists,
  /// categories, manual lyrics, play stats), retires old `physical_files` as
  /// `deleted_physical`, and completes 4-gate `verifyCueStagingAndCleanup`.
  Future<CueTransformOperationResult> splitCueImageLossless(
    String fileId, {
    required String targetDirRel,
    String? targetBaseName,
  }) {
    return _db.runWithFsLock(() async {
      final opId = _nextId();
      final String normTargetDir;
      try {
        normTargetDir = SafePathNormalizer.normalize(
          targetDirRel,
          allowRoot: true,
        );
      } on SafePathException catch (e) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: e.message,
        );
      }

      final pfMap = await _db.selectSingleOrNullMap(
        'SELECT * FROM physical_files WHERE file_id = ?;',
        <Object?>[fileId],
      );
      if (pfMap == null) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.notFound,
          detail: 'Physical file "$fileId" not found.',
        );
      }
      final pf = PhysicalFileRow.fromMap(pfMap);
      if (pf.sourceType != 'local' || !pf.isPlayableStatus) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail: 'File "$fileId" is not an active local audio file.',
        );
      }
      if (!pf.isCueImage) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidArgument,
          detail: 'File "$fileId" is not a CUE image.',
        );
      }
      final codecLower = pf.codec.toLowerCase();
      if (!_kSupportedLosslessCueCodecs.contains(codecLower) || !pf.isLossless) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.unsupportedFormat,
          detail:
              'Lossless CUE split only supports WAV/FLAC/ALAC (got ${pf.codec}).',
        );
      }

      // Check CUE exclusivity if present.
      if (pf.cueRelativePath != null && pf.cueRelativePath!.isNotEmpty) {
        final shared = await _db.selectMaps(
          '''
SELECT file_id FROM physical_files
WHERE source_type = 'local'
  AND status IN ('active', 'corrupt_unreadable')
  AND cue_relative_path = ?
  AND file_id <> ?;''',
          <Object?>[pf.cueRelativePath, pf.fileId],
        );
        if (shared.isNotEmpty) {
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail: 'Shared CUE sheet "${pf.cueRelativePath}" has other dependencies.',
          );
        }
      }

      // Load all active tracks belonging to this CUE image.
      final trackRows = await _db.selectMaps(
        '''
SELECT * FROM tracks
WHERE file_id = ? AND status = 'active'
ORDER BY cue_track_no ASC, start_frame ASC, track_id ASC;''',
        <Object?>[pf.fileId],
      );
      if (trackRows.isEmpty) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidArgument,
          detail: 'No active tracks found on CUE image "$fileId".',
        );
      }
      final tracks = trackRows.map(TrackRow.fromMap).toList(growable: false);

      // Validate track segments before touching disk.
      var prevEnd = 0;
      for (final tr in tracks) {
        if (!tr.isCueTrack ||
            tr.cueTrackNo <= 0 ||
            tr.endFrame == null ||
            tr.endFrame! <= tr.startFrame ||
            tr.startFrame < prevEnd) {
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail:
                'Track "${tr.trackId}" has invalid or overlapping CUE bounds.',
          );
        }
        prevEnd = tr.endFrame!;
      }

      // Verify original audio & CUE hashes.
      final audioHash = await _fileGateway.computeHashes(
        pf.sourceUri,
        expected: ExpectedFileVersion(
          fileSizeBytes: pf.fileSizeBytes,
          mtimeNs: pf.mtimeNs,
          quickContentHash: pf.quickContentHash,
          fullContentHash: pf.fullContentHash,
        ),
        computeQuickHash: true,
        computeFullHash: true,
      );
      if (!audioHash.exists ||
          audioHash.errorCode != PlatformErrorCode.none ||
          audioHash.fullContentHash == null) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: audioHash.errorCode == PlatformErrorCode.none
              ? PlatformErrorCode.notFound
              : audioHash.errorCode,
          detail: audioHash.errorDetail ?? 'Source audio verification failed.',
        );
      }

      final oldFilesPayload = <Map<String, Object?>>[
        <String, Object?>{
          'entry_id': 'input_0',
          'role': 'audio',
          'file_id': pf.fileId,
          'relative_path': pf.sourceUri,
          'file_size_bytes': audioHash.fileSizeBytes ?? pf.fileSizeBytes,
          'full_content_hash': audioHash.fullContentHash!,
        },
      ];

      if (pf.cueRelativePath != null && pf.cueRelativePath!.isNotEmpty) {
        final cueHash = await _fileGateway.computeHashes(
          pf.cueRelativePath!,
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (cueHash.exists &&
            cueHash.errorCode == PlatformErrorCode.none &&
            cueHash.fullContentHash != null) {
          oldFilesPayload.add(<String, Object?>{
            'entry_id': 'input_cue',
            'role': 'cue',
            'relative_path': pf.cueRelativePath!,
            'file_size_bytes': cueHash.fileSizeBytes ?? 0,
            'full_content_hash': cueHash.fullContentHash!,
          });
        }
      }

      final baseName = targetBaseName != null && targetBaseName.trim().isNotEmpty
          ? SafePathNormalizer.validateSingleSegment(targetBaseName.trim())
          : SafePathNormalizer.fileStem(pf.sourceUri);
      final ext = SafePathNormalizer.fileExtension(pf.sourceUri).isNotEmpty
          ? SafePathNormalizer.fileExtension(pf.sourceUri)
          : '.$codecLower';

      final specs = <CueTransformTrackSpec>[];
      for (final tr in tracks) {
        final safeTitle = _sanitizeFileNameSegment(
          tr.titleRaw.isNotEmpty ? tr.titleRaw : baseName,
        );
        final outName =
            '${tr.cueTrackNo.toString().padLeft(2, '0')} - $safeTitle$ext';
        specs.add(
          CueTransformTrackSpec(
            trackId: tr.trackId,
            cueTrackNo: tr.cueTrackNo,
            title: tr.titleRaw,
            artist: tr.artistRaw,
            album: tr.albumRaw,
            startFrame: tr.startFrame,
            endFrame: tr.endFrame!,
            pregapStartFrame: tr.pregapStartFrame,
            outputFileName: outName,
          ),
        );
      }

      final task = CueTransformTask(
        opId: opId,
        kind: CueTransformKind.split1ToN,
        codec: codecLower,
        sourceRelPaths: <String>[pf.sourceUri],
        sourceCueRelPath: pf.cueRelativePath,
        targetDirRelPath: normTargetDir,
        targetBaseName: baseName,
        tracks: specs,
        expectedInputs: <ExpectedFileVersion>[
          ExpectedFileVersion(
            fileSizeBytes: audioHash.fileSizeBytes ?? pf.fileSizeBytes,
            mtimeNs: audioHash.mtimeNs ?? pf.mtimeNs,
            fullContentHash: audioHash.fullContentHash,
          ),
        ],
      );

      // Phase 1: persist `prepared` journal.
      await _insertJournalRow(
        opId: opId,
        opType: 'cue_split',
        phase: 'prepared',
        workDirRel: 'cue_staging/$opId',
        payload: <String, Object?>{
          'version': _kJournalSchemaVersion,
          'op_id': opId,
          'old_file_id': pf.fileId,
          'expected_revision': pf.revision,
          'target_dir_rel': normTargetDir,
          'old_files': oldFilesPayload,
          'new_files': const <Object?>[],
          'pcm_verification': const <String, Object?>{'verified': false},
          'track_rebind_map': const <Object?>[],
        },
      );

      // Phase 2: execute lossless split & independent PCM re-decode verification.
      final res = await _fileGateway.startCueTransform(task);
      if (!res.success ||
          !res.pcmVerified ||
          res.outputFiles.length != tracks.length) {
        final rb = await _fileGateway.rollbackCueStaging(opId);
        if (rb.success) {
          await _deleteJournalRow(opId);
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: res.errorCode == PlatformErrorCode.none
                ? PlatformErrorCode.corruptFormat
                : res.errorCode,
            detail: res.detail ?? 'CUE split failed or PCM verification failed.',
          );
        }
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'cue_split_rollback_failed',
          relativePath: pf.sourceUri,
          detail: 'CUE split failed and rollback failed: ${rb.detail}',
        );
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: res.errorCode,
          detail: 'CUE split failed and rollback failed; journal retained.',
          isolated: true,
        );
      }

      // Inspect published outputs to collect exact mtime & quick hashes.
      final newFilesPayload = <Map<String, Object?>>[];
      final rebindMapPayload = <Map<String, Object?>>[];
      final newFileIds = <String>[];

      for (var i = 0; i < tracks.length; i++) {
        final tr = tracks[i];
        final out = res.outputFiles[i];
        final newFid = _nextId();
        newFileIds.add(newFid);

        final outId = await _fileGateway.computeHashes(
          out.relativePath,
          expected: ExpectedFileVersion(
            fileSizeBytes: out.fileSizeBytes,
            fullContentHash: out.fullContentHash,
          ),
          computeQuickHash: true,
          computeFullHash: false,
        );
        if (!outId.exists || outId.errorCode != PlatformErrorCode.none) {
          final rb = await _fileGateway.rollbackCueStaging(opId);
          if (rb.success) {
            await _deleteJournalRow(opId);
          }
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: outId.errorCode,
            detail: 'Published split output failed identity check.',
            isolated: !rb.success,
          );
        }

        final durationMs = pf.sampleRate > 0
            ? ((out.totalPcmFrames * 1000) + (pf.sampleRate ~/ 2)) ~/
                pf.sampleRate
            : tr.durationMs;

        newFilesPayload.add(<String, Object?>{
          'file_id': newFid,
          'role': 'audio',
          'relative_path': out.relativePath,
          'file_size_bytes': out.fileSizeBytes,
          'mtime_ns': outId.mtimeNs ?? _nowMs() * 1000000,
          'quick_content_hash': outId.quickContentHash,
          'full_content_hash': out.fullContentHash,
          'total_pcm_frames': out.totalPcmFrames,
          'duration_ms': durationMs,
        });
        rebindMapPayload.add(<String, Object?>{
          'track_id': tr.trackId,
          'old_file_id': pf.fileId,
          'new_file_id': newFid,
          'is_cue_track': false,
          'cue_track_no': 0,
          'start_frame': 0,
          'end_frame': out.totalPcmFrames,
          'pregap_start_frame': null,
          'duration_ms': durationMs,
        });
      }

      final appliedPayload = <String, Object?>{
        'version': _kJournalSchemaVersion,
        'op_id': opId,
        'old_file_id': pf.fileId,
        'expected_revision': pf.revision,
        'target_dir_rel': normTargetDir,
        'old_files': oldFilesPayload,
        'new_files': newFilesPayload,
        'pcm_verification': <String, Object?>{
          'verified': res.pcmVerified,
          'pcm_digest_sha256': res.pcmDigestSha256,
        },
        'track_rebind_map': rebindMapPayload,
        'staged_input_entry_ids': oldFilesPayload
            .map((e) => e['entry_id']! as String)
            .toList(growable: false),
      };

      // Phase 3: persist `fs_applied`.
      await _updateJournalPhase(
        opId: opId,
        phase: 'fs_applied',
        payload: appliedPayload,
      );

      // Phase 4: single FULL-sync DB transaction rebinding tracks preserving
      // track_id & all user relations, retiring old physical file, updating
      // native album origin_key & FTS, and marking journal `db_committed`.
      final nowMs = _nowMs();
      try {
        await _db.runWriteTransaction<void>(
          (tx) async {
            final curPf = await tx.select(
              'SELECT revision, status FROM physical_files WHERE file_id = ?;',
              <Object?>[pf.fileId],
            );
            if (curPf.isEmpty ||
                curPf.first['revision'] != pf.revision ||
                curPf.first['status'] != 'active') {
              throw StateError('Source physical file changed concurrently.');
            }

            // Retire old CUE image from active path (NOT business purge!).
            await tx.update(
              '''
UPDATE physical_files
SET status = 'deleted_physical',
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ? AND revision = ?;''',
              <Object?>[nowMs, pf.fileId, pf.revision],
            );

            // Insert new standalone physical_files rows.
            for (final nf in newFilesPayload) {
              await tx.insert(
                '''
INSERT INTO physical_files(
  file_id, source_type, source_uri, path_spelling, file_size_bytes, mtime_ns,
  revision, codec, is_lossless, is_dsd, sample_rate, bit_depth, channels,
  bitrate_kbps, total_pcm_frames, duration_ms, quick_hash_algo,
  quick_content_hash, full_content_hash, artwork_sha256,
  is_cue_image, status, created_at_ms, updated_at_ms
)
VALUES (?, 'local', ?, ?, ?, ?, 1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 'active', ?, ?);''',
                <Object?>[
                  nf['file_id'],
                  nf['relative_path'],
                  nf['relative_path'],
                  nf['file_size_bytes'],
                  nf['mtime_ns'],
                  pf.codec,
                  pf.isLossless ? 1 : 0,
                  pf.isDsd ? 1 : 0,
                  pf.sampleRate,
                  pf.bitDepth,
                  pf.channels,
                  pf.bitrateKbps,
                  nf['total_pcm_frames'],
                  nf['duration_ms'],
                  ContentHashing.quickHashAlgorithm,
                  nf['quick_content_hash'],
                  nf['full_content_hash'],
                  pf.artworkSha256,
                  nowMs,
                  nowMs,
                ],
              );
            }

            // Rebind existing tracks preserving track_id & ALL user assets!
            final affectedAlbumIds = <String>{};
            for (var i = 0; i < rebindMapPayload.length; i++) {
              final rm = rebindMapPayload[i];
              affectedAlbumIds.add(tracks[i].nativeAlbumId);
              await tx.update(
                '''
UPDATE tracks
SET file_id = ?,
    is_cue_track = 0,
    cue_track_no = 0,
    start_frame = 0,
    end_frame = ?,
    pregap_start_frame = NULL,
    duration_ms = ?,
    updated_at_ms = ?
WHERE track_id = ?;''',
                <Object?>[
                  rm['new_file_id'],
                  rm['end_frame'],
                  rm['duration_ms'],
                  nowMs,
                  rm['track_id'],
                ],
              );
            }

            // Update native album origin_key / folder_rel_path & invalidate sigs.
            for (final aid in affectedAlbumIds) {
              final albRows = await tx.select(
                'SELECT * FROM albums WHERE album_id = ?;',
                <Object?>[aid],
              );
              if (albRows.isEmpty) continue;
              final alb = AlbumRow.fromMap(albRows.first);
              final candidateOrigin = OriginKeyBuilder.nativeDir(
                normTargetDir,
                alb.titleRaw,
              );
              final originCollision = await tx.select(
                "SELECT 1 FROM albums WHERE source_type = 'local' "
                "AND origin_key = ? AND status = 'active' AND album_id <> ?;",
                <Object?>[candidateOrigin, aid],
              );
              final finalOrigin = originCollision.isEmpty
                  ? candidateOrigin
                  : OriginKeyBuilder.nativeDir(normTargetDir, alb.titleRaw, aid);

              await tx.update(
                '''
UPDATE albums
SET origin_key = ?,
    folder_rel_path = ?,
    content_size_sig = NULL,
    content_full_sig = NULL,
    updated_at_ms = ?
WHERE album_id = ?;''',
                <Object?>[finalOrigin, normTargetDir, nowMs, aid],
              );
              await tx.update(
                'UPDATE correction_rules SET target_origin_key = ? '
                'WHERE target_album_id = ?;',
                <Object?>[finalOrigin, aid],
              );
              await _syncAlbumAndTracksSearchDocs(tx, aid);
            }

            await _resyncAffectedCustomFolderAlbums(
              tx,
              folders: <String>{
                SafePathNormalizer.parentFolder(pf.sourceUri),
                normTargetDir,
              },
              nowMs: nowMs,
            );

            await _updateJournalPhaseInTx(
              tx,
              opId: opId,
              phase: 'db_committed',
              nowMs: nowMs,
            );

            tx.markTablesChanged(
              const <String>[
                'physical_files',
                'tracks',
                'albums',
                'album_links',
                'correction_rules',
                'search_docs_meta',
                'fs_operation_journal',
              ],
            );
          },
          fullSync: true,
        );
      } catch (e) {
        final rb = await _fileGateway.rollbackCueStaging(opId);
        if (rb.success) {
          await _deleteJournalRow(opId);
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail: 'CUE split DB commit failed and rolled back: $e',
          );
        }
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'cue_split_db_and_rollback_failed',
          relativePath: pf.sourceUri,
          detail: 'DB commit failed ($e) and rollback failed (${rb.detail}).',
        );
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.ioError,
          detail: 'DB commit failed and rollback incomplete; journal retained.',
          isolated: true,
        );
      }

      // Phase 5: 4-gate verifyCueStagingAndCleanup -> delete journal.
      final gate = await _runCueFourGateVerifyAndCleanup(
        opId: opId,
        payload: appliedPayload,
        newFiles: newFilesPayload,
        rebindMap: rebindMapPayload,
      );
      if (gate.ok) {
        await _deleteJournalRow(opId);
      } else {
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'cue_split_cleanup_gate_failed',
          relativePath: normTargetDir,
          detail: gate.detail ?? 'Post-commit 4-gate verification failed.',
        );
      }

      return CueTransformOperationResult(
        success: true,
        opId: opId,
        newFileIds: List<String>.unmodifiable(newFileIds),
        reboundTrackIds: tracks.map((t) => t.trackId).toList(growable: false),
        outputRelPaths:
            res.outputFiles.map((f) => f.relativePath).toList(growable: false),
        pcmDigestSha256: res.pcmDigestSha256,
        isolated: !gate.ok,
      );
    });
  }

  /// Crash-journaled lossless album merge to CUE image (`N -> 1`) under
  /// `FsMutationLock`.
  ///
  /// Atomically inserts the new CUE image `physical_files` row, rebinds ALL
  /// existing `tracks` preserving `track_id` & all user relations, retires old
  /// `physical_files` rows as `deleted_physical`, and completes 4-gate
  /// `verifyCueStagingAndCleanup`.
  Future<CueTransformOperationResult> mergeAlbumToCueLossless(
    String albumId, {
    required String targetBaseName,
    String? targetDirRel,
  }) {
    return _db.runWithFsLock(() async {
      final opId = _nextId();
      final String safeBase;
      try {
        safeBase = SafePathNormalizer.validateSingleSegment(
          targetBaseName.trim(),
        );
      } on SafePathException catch (e) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: e.message,
        );
      }

      final albumMap = await _db.selectSingleOrNullMap(
        'SELECT * FROM albums WHERE album_id = ?;',
        <Object?>[albumId],
      );
      if (albumMap == null) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.notFound,
          detail: 'Album "$albumId" not found.',
        );
      }
      final album = AlbumRow.fromMap(albumMap);
      if (!album.isNative ||
          album.sourceType != 'local' ||
          album.status != 'active') {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.conflict,
          detail: 'Only active local native albums can be merged to CUE.',
        );
      }

      final String normTargetDir;
      try {
        normTargetDir = SafePathNormalizer.normalize(
          targetDirRel ?? album.folderRelPath,
          allowRoot: true,
        );
      } on SafePathException catch (e) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: e.message,
        );
      }

      // Load ALL tracks of this album (lock full track set before merge).
      final trackFileRows = await _db.selectMaps(
        '''
SELECT t.track_id AS t_track_id,
       t.file_id AS t_file_id,
       t.native_album_id AS t_native_album_id,
       t.is_cue_track AS t_is_cue_track,
       t.cue_track_no AS t_cue_track_no,
       t.start_frame AS t_start_frame,
       t.end_frame AS t_end_frame,
       t.pregap_start_frame AS t_pregap_start_frame,
       t.title_raw AS t_title_raw,
       t.artist_raw AS t_artist_raw,
       t.album_raw AS t_album_raw,
       t.album_artist_raw AS t_album_artist_raw,
       t.composer_raw AS t_composer_raw,
       t.genre_raw AS t_genre_raw,
       t.year AS t_year,
       t.disc_number AS t_disc_number,
       t.disc_total AS t_disc_total,
       t.track_number AS t_track_number,
       t.track_total AS t_track_total,
       t.duration_ms AS t_duration_ms,
       t.audio_badge AS t_audio_badge,
       t.artwork_sha256 AS t_artwork_sha256,
       t.has_embedded_lyrics AS t_has_embedded_lyrics,
       t.raw_tags_json AS t_raw_tags_json,
       t.favorite_rev AS t_favorite_rev,
       t.has_ever_played AS t_has_ever_played,
       t.has_completed_80pct AS t_has_completed_80pct,
       t.play_count AS t_play_count,
       t.first_played_at_ms AS t_first_played_at_ms,
       t.last_played_at_ms AS t_last_played_at_ms,
       t.status AS t_status,
       t.added_at_ms AS t_added_at_ms,
       t.updated_at_ms AS t_updated_at_ms,
       pf.file_id AS pf_file_id,
       pf.source_type AS pf_source_type,
       pf.source_uri AS pf_source_uri,
       pf.path_spelling AS pf_path_spelling,
       pf.file_size_bytes AS pf_file_size_bytes,
       pf.mtime_ns AS pf_mtime_ns,
       pf.revision AS pf_revision,
       pf.codec AS pf_codec,
       pf.is_lossless AS pf_is_lossless,
       pf.is_dsd AS pf_is_dsd,
       pf.sample_rate AS pf_sample_rate,
       pf.bit_depth AS pf_bit_depth,
       pf.channels AS pf_channels,
       pf.bitrate_kbps AS pf_bitrate_kbps,
       pf.total_pcm_frames AS pf_total_pcm_frames,
       pf.duration_ms AS pf_duration_ms,
       pf.quick_hash_algo AS pf_quick_hash_algo,
       pf.quick_content_hash AS pf_quick_content_hash,
       pf.full_content_hash AS pf_full_content_hash,
       pf.artwork_sha256 AS pf_artwork_sha256,
       pf.is_cue_image AS pf_is_cue_image,
       pf.status AS pf_status,
       pf.created_at_ms AS pf_created_at_ms,
       pf.updated_at_ms AS pf_updated_at_ms
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.native_album_id = ?
  AND t.status = 'active'
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;''',
        <Object?>[albumId],
      );

      if (trackFileRows.isEmpty) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.invalidArgument,
          detail: 'Album "$albumId" has no active tracks to merge.',
        );
      }

      final pairs = <({TrackRow track, PhysicalFileRow file})>[
        for (final r in trackFileRows)
          (
            track: TrackRow.fromMap(r, prefix: 't_'),
            file: PhysicalFileRow.fromMap(r, prefix: 'pf_'),
          ),
      ];

      // Validate homogeneous lossless spec, standalone files, no external sharing.
      final firstFile = pairs.first.file;
      final codecLower = firstFile.codec.toLowerCase();
      if (!_kSupportedLosslessCueCodecs.contains(codecLower) ||
          !firstFile.isLossless) {
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.unsupportedFormat,
          detail:
              'Lossless CUE merge only supports WAV/FLAC/ALAC (got ${firstFile.codec}).',
        );
      }

      final seenFileIds = <String>{};
      for (final pair in pairs) {
        final f = pair.file;
        final t = pair.track;
        if (!f.isPlayableStatus || f.isCueImage || t.isCueTrack) {
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail:
                'Track "${t.trackId}" is not a standalone active audio file.',
          );
        }
        if (!seenFileIds.add(f.fileId)) {
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail: 'Duplicate physical file "${f.fileId}" among merge inputs.',
          );
        }
        if (f.codec.toLowerCase() != codecLower ||
            f.sampleRate != firstFile.sampleRate ||
            f.bitDepth != firstFile.bitDepth ||
            f.channels != firstFile.channels ||
            f.totalPcmFrames <= 0) {
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail:
                'Incompatible PCM specifications or unknown frame count on "${f.sourceUri}".',
          );
        }

        // Reject if any input file is shared with tracks outside this album.
        final extTracks = await _db.selectMaps(
          "SELECT track_id FROM tracks WHERE file_id = ? AND status = 'active' "
          'AND native_album_id <> ?;',
          <Object?>[f.fileId, albumId],
        );
        if (extTracks.isNotEmpty) {
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail:
                'Input file "${f.sourceUri}" is shared with another album; refusing merge.',
          );
        }
      }

      // Verify all input hashes & build task specs.
      final sourceRelPaths = <String>[];
      final expectedInputs = <ExpectedFileVersion>[];
      final specs = <CueTransformTrackSpec>[];
      final oldFilesPayload = <Map<String, Object?>>[];
      final expectedTrackBounds = <({int startFrame, int endFrame})>[];

      var cumulativeFrames = 0;
      for (var i = 0; i < pairs.length; i++) {
        final pair = pairs[i];
        final f = pair.file;
        final t = pair.track;

        final hashRes = await _fileGateway.computeHashes(
          f.sourceUri,
          expected: ExpectedFileVersion(
            fileSizeBytes: f.fileSizeBytes,
            mtimeNs: f.mtimeNs,
            quickContentHash: f.quickContentHash,
            fullContentHash: f.fullContentHash,
          ),
          computeQuickHash: true,
          computeFullHash: true,
        );
        if (!hashRes.exists ||
            hashRes.errorCode != PlatformErrorCode.none ||
            hashRes.fullContentHash == null) {
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: hashRes.errorCode == PlatformErrorCode.none
                ? PlatformErrorCode.notFound
                : hashRes.errorCode,
            detail:
                'Failed verifying merge input "${f.sourceUri}": ${hashRes.errorDetail ?? ''}',
          );
        }

        final startFrame = cumulativeFrames;
        final endFrame = startFrame + f.totalPcmFrames;
        cumulativeFrames = endFrame;
        expectedTrackBounds.add((startFrame: startFrame, endFrame: endFrame));

        sourceRelPaths.add(f.sourceUri);
        expectedInputs.add(
          ExpectedFileVersion(
            fileSizeBytes: hashRes.fileSizeBytes ?? f.fileSizeBytes,
            mtimeNs: hashRes.mtimeNs ?? f.mtimeNs,
            fullContentHash: hashRes.fullContentHash,
          ),
        );
        specs.add(
          CueTransformTrackSpec(
            trackId: t.trackId,
            cueTrackNo: i + 1,
            title: t.titleRaw,
            artist: t.artistRaw,
            album: t.albumRaw.isNotEmpty ? t.albumRaw : album.titleRaw,
            startFrame: startFrame,
            endFrame: endFrame,
          ),
        );
        oldFilesPayload.add(<String, Object?>{
          'entry_id': 'input_$i',
          'role': 'audio',
          'file_id': f.fileId,
          'expected_revision': f.revision,
          'relative_path': f.sourceUri,
          'file_size_bytes': hashRes.fileSizeBytes ?? f.fileSizeBytes,
          'full_content_hash': hashRes.fullContentHash!,
        });
      }

      final task = CueTransformTask(
        opId: opId,
        kind: CueTransformKind.mergeNTo1,
        codec: codecLower,
        sourceRelPaths: sourceRelPaths,
        targetDirRelPath: normTargetDir,
        targetBaseName: safeBase,
        tracks: specs,
        expectedInputs: expectedInputs,
      );

      // Phase 1: write `prepared` journal.
      await _insertJournalRow(
        opId: opId,
        opType: 'cue_merge',
        phase: 'prepared',
        workDirRel: 'cue_staging/$opId',
        payload: <String, Object?>{
          'version': _kJournalSchemaVersion,
          'op_id': opId,
          'album_id': albumId,
          'target_dir_rel': normTargetDir,
          'old_files': oldFilesPayload,
          'new_files': const <Object?>[],
          'pcm_verification': const <String, Object?>{'verified': false},
          'track_rebind_map': const <Object?>[],
        },
      );

      // Phase 2: execute lossless merge & independent PCM re-decode check.
      final res = await _fileGateway.startCueTransform(task);
      if (!res.success ||
          !res.pcmVerified ||
          res.outputFiles.isEmpty ||
          res.outputCueRelPath == null) {
        final rb = await _fileGateway.rollbackCueStaging(opId);
        if (rb.success) {
          await _deleteJournalRow(opId);
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: res.errorCode == PlatformErrorCode.none
                ? PlatformErrorCode.corruptFormat
                : res.errorCode,
            detail: res.detail ?? 'CUE merge failed or PCM verification failed.',
          );
        }
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'cue_merge_rollback_failed',
          relativePath: normTargetDir,
          detail: 'CUE merge failed and rollback failed: ${rb.detail}',
        );
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: res.errorCode,
          detail: 'CUE merge failed and rollback incomplete; journal retained.',
          isolated: true,
        );
      }

      final outAudio = res.outputFiles.firstWhere(
        (f) => f.relativePath != res.outputCueRelPath,
        orElse: () => res.outputFiles.first,
      );
      final outCue = res.outputFiles.firstWhereOrNull(
        (f) => f.relativePath == res.outputCueRelPath,
      );
      final outCueRel = res.outputCueRelPath!;

      final outAudioHash = await _fileGateway.computeHashes(
        outAudio.relativePath,
        expected: ExpectedFileVersion(
          fileSizeBytes: outAudio.fileSizeBytes,
          fullContentHash: outAudio.fullContentHash,
        ),
        computeQuickHash: true,
        computeFullHash: false,
      );
      final outCueHash = await _fileGateway.computeHashes(
        outCueRel,
        computeQuickHash: false,
        computeFullHash: true,
      );
      if (!outAudioHash.exists ||
          outAudioHash.errorCode != PlatformErrorCode.none ||
          !outCueHash.exists ||
          outCueHash.errorCode != PlatformErrorCode.none) {
        final rb = await _fileGateway.rollbackCueStaging(opId);
        if (rb.success) {
          await _deleteJournalRow(opId);
        }
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.ioError,
          detail: 'Published merge outputs failed identity check.',
          isolated: !rb.success,
        );
      }

      final newImageFileId = _nextId();
      final totalDurationMs = firstFile.sampleRate > 0
          ? ((outAudio.totalPcmFrames * 1000) + (firstFile.sampleRate ~/ 2)) ~/
              firstFile.sampleRate
          : 0;

      final newFilesPayload = <Map<String, Object?>>[
        <String, Object?>{
          'file_id': newImageFileId,
          'role': 'audio',
          'relative_path': outAudio.relativePath,
          'file_size_bytes': outAudio.fileSizeBytes,
          'mtime_ns': outAudioHash.mtimeNs ?? _nowMs() * 1000000,
          'quick_content_hash': outAudioHash.quickContentHash,
          'full_content_hash': outAudio.fullContentHash,
          'total_pcm_frames': outAudio.totalPcmFrames,
          'duration_ms': totalDurationMs,
        },
        <String, Object?>{
          'role': 'cue',
          'relative_path': outCueRel,
          'file_size_bytes':
              outCue?.fileSizeBytes ?? outCueHash.fileSizeBytes ?? 0,
          'mtime_ns': outCueHash.mtimeNs ?? _nowMs() * 1000000,
          'full_content_hash':
              outCue?.fullContentHash ?? outCueHash.fullContentHash ?? '',
        },
      ];

      final rebindMapPayload = <Map<String, Object?>>[];
      for (var i = 0; i < pairs.length; i++) {
        final bounds = expectedTrackBounds[i];
        final t = pairs[i].track;
        final segFrames = bounds.endFrame - bounds.startFrame;
        final segDurationMs = firstFile.sampleRate > 0
            ? ((segFrames * 1000) + (firstFile.sampleRate ~/ 2)) ~/
                firstFile.sampleRate
            : t.durationMs;
        rebindMapPayload.add(<String, Object?>{
          'track_id': t.trackId,
          'old_file_id': pairs[i].file.fileId,
          'new_file_id': newImageFileId,
          'is_cue_track': true,
          'cue_track_no': i + 1,
          'start_frame': bounds.startFrame,
          'end_frame': bounds.endFrame,
          'pregap_start_frame': null,
          'duration_ms': segDurationMs,
        });
      }

      final appliedPayload = <String, Object?>{
        'version': _kJournalSchemaVersion,
        'op_id': opId,
        'album_id': albumId,
        'target_dir_rel': normTargetDir,
        'old_files': oldFilesPayload,
        'new_files': newFilesPayload,
        'pcm_verification': <String, Object?>{
          'verified': res.pcmVerified,
          'pcm_digest_sha256': res.pcmDigestSha256,
        },
        'track_rebind_map': rebindMapPayload,
        'staged_input_entry_ids': oldFilesPayload
            .map((e) => e['entry_id']! as String)
            .toList(growable: false),
      };

      // Phase 3: persist `fs_applied`.
      await _updateJournalPhase(
        opId: opId,
        phase: 'fs_applied',
        payload: appliedPayload,
      );

      // Phase 4: single FULL-sync DB transaction inserting new CUE image file,
      // rebinding all tracks preserving track_id & all assets, retiring old
      // files, updating album origin_key & FTS, and setting `db_committed`.
      final nowMs = _nowMs();
      try {
        await _db.runWriteTransaction<void>(
          (tx) async {
            // Re-verify all input revisions.
            for (final old in oldFilesPayload) {
              final fid = old['file_id']! as String;
              final expRev = old['expected_revision']! as int;
              final cur = await tx.select(
                'SELECT revision, status FROM physical_files WHERE file_id = ?;',
                <Object?>[fid],
              );
              if (cur.isEmpty ||
                  cur.first['revision'] != expRev ||
                  cur.first['status'] != 'active') {
                throw StateError('Merge input "$fid" changed concurrently.');
              }
            }

            // Retire old standalone physical_files rows.
            for (final old in oldFilesPayload) {
              final fid = old['file_id']! as String;
              final expRev = old['expected_revision']! as int;
              await tx.update(
                '''
UPDATE physical_files
SET status = 'deleted_physical',
    revision = revision + 1,
    updated_at_ms = ?
WHERE file_id = ? AND revision = ?;''',
                <Object?>[nowMs, fid, expRev],
              );
            }

            // Insert new merged CUE image physical_files row.
            await tx.insert(
              '''
INSERT INTO physical_files(
  file_id, source_type, source_uri, path_spelling, file_size_bytes, mtime_ns,
  revision, codec, is_lossless, is_dsd, sample_rate, bit_depth, channels,
  bitrate_kbps, total_pcm_frames, duration_ms, quick_hash_algo,
  quick_content_hash, full_content_hash, artwork_sha256,
  is_cue_image, cue_relative_path, cue_sha256, cue_size_bytes, cue_mtime_ns,
  status, created_at_ms, updated_at_ms
)
VALUES (
  ?, 'local', ?, ?, ?, ?, 1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
  1, ?, ?, ?, ?, 'active', ?, ?
);''',
              <Object?>[
                newImageFileId,
                outAudio.relativePath,
                outAudio.relativePath,
                outAudio.fileSizeBytes,
                outAudioHash.mtimeNs ?? nowMs * 1000000,
                firstFile.codec,
                firstFile.isLossless ? 1 : 0,
                firstFile.isDsd ? 1 : 0,
                firstFile.sampleRate,
                firstFile.bitDepth,
                firstFile.channels,
                firstFile.bitrateKbps,
                outAudio.totalPcmFrames,
                totalDurationMs,
                ContentHashing.quickHashAlgorithm,
                outAudioHash.quickContentHash,
                outAudio.fullContentHash,
                firstFile.artworkSha256,
                outCueRel,
                outCue?.fullContentHash ?? outCueHash.fullContentHash,
                outCue?.fileSizeBytes ?? outCueHash.fileSizeBytes,
                outCueHash.mtimeNs,
                nowMs,
                nowMs,
              ],
            );

            // Rebind ALL existing tracks preserving track_id & user assets!
            for (final rm in rebindMapPayload) {
              await tx.update(
                '''
UPDATE tracks
SET file_id = ?,
    is_cue_track = 1,
    cue_track_no = ?,
    start_frame = ?,
    end_frame = ?,
    pregap_start_frame = NULL,
    duration_ms = ?,
    updated_at_ms = ?
WHERE track_id = ?;''',
                <Object?>[
                  newImageFileId,
                  rm['cue_track_no'],
                  rm['start_frame'],
                  rm['end_frame'],
                  rm['duration_ms'],
                  nowMs,
                  rm['track_id'],
                ],
              );
            }

            // Update native album origin_key -> nativeCue & invalidate sigs.
            final candidateOrigin = OriginKeyBuilder.nativeCue(outCueRel);
            final collision = await tx.select(
              "SELECT 1 FROM albums WHERE source_type = 'local' "
              "AND origin_key = ? AND status = 'active' AND album_id <> ?;",
              <Object?>[candidateOrigin, albumId],
            );
            final finalOrigin = collision.isEmpty
                ? candidateOrigin
                : OriginKeyBuilder.nativeCue(outCueRel, albumId);

            await tx.update(
              '''
UPDATE albums
SET origin_key = ?,
    folder_rel_path = ?,
    content_size_sig = NULL,
    content_full_sig = NULL,
    updated_at_ms = ?
WHERE album_id = ?;''',
              <Object?>[finalOrigin, normTargetDir, nowMs, albumId],
            );
            await tx.update(
              'UPDATE correction_rules SET target_origin_key = ? '
              'WHERE target_album_id = ?;',
              <Object?>[finalOrigin, albumId],
            );
            await _syncAlbumAndTracksSearchDocs(tx, albumId);

            final touchedFolders = <String>{
              album.folderRelPath,
              normTargetDir,
              for (final p in pairs)
                SafePathNormalizer.parentFolder(p.file.sourceUri),
            };
            await _resyncAffectedCustomFolderAlbums(
              tx,
              folders: touchedFolders,
              nowMs: nowMs,
            );

            await _updateJournalPhaseInTx(
              tx,
              opId: opId,
              phase: 'db_committed',
              nowMs: nowMs,
            );

            tx.markTablesChanged(
              const <String>[
                'physical_files',
                'tracks',
                'albums',
                'album_links',
                'correction_rules',
                'search_docs_meta',
                'fs_operation_journal',
              ],
            );
          },
          fullSync: true,
        );
      } catch (e) {
        final rb = await _fileGateway.rollbackCueStaging(opId);
        if (rb.success) {
          await _deleteJournalRow(opId);
          return CueTransformOperationResult(
            success: false,
            opId: opId,
            errorCode: PlatformErrorCode.conflict,
            detail: 'CUE merge DB commit failed and rolled back: $e',
          );
        }
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'cue_merge_db_and_rollback_failed',
          relativePath: normTargetDir,
          detail: 'DB commit failed ($e) and rollback failed (${rb.detail}).',
        );
        return CueTransformOperationResult(
          success: false,
          opId: opId,
          errorCode: PlatformErrorCode.ioError,
          detail: 'DB commit failed and rollback incomplete; journal retained.',
          isolated: true,
        );
      }

      // Phase 5: 4-gate verifyCueStagingAndCleanup -> delete journal.
      final gate = await _runCueFourGateVerifyAndCleanup(
        opId: opId,
        payload: appliedPayload,
        newFiles: newFilesPayload,
        rebindMap: rebindMapPayload,
      );
      if (gate.ok) {
        await _deleteJournalRow(opId);
      } else {
        await _recordScanIssue(
          groupKey: 'fs_op:$opId',
          issueCode: 'cue_merge_cleanup_gate_failed',
          relativePath: normTargetDir,
          detail: gate.detail ?? 'Post-commit 4-gate verification failed.',
        );
      }

      return CueTransformOperationResult(
        success: true,
        opId: opId,
        newFileIds: <String>[newImageFileId],
        reboundTrackIds:
            pairs.map((p) => p.track.trackId).toList(growable: false),
        outputRelPaths:
            res.outputFiles.map((f) => f.relativePath).toList(growable: false),
        outputCueRelPath: outCueRel,
        pcmDigestSha256: res.pcmDigestSha256,
        isolated: !gate.ok,
      );
    });
  }

  // -------------------------------------------------------------------------
  // 4-Gate CUE Staging Verification & Cleanup Helper (§4)
  // -------------------------------------------------------------------------

  Future<({bool ok, bool deferred, String? detail})>
      _runCueFourGateVerifyAndCleanup({
    required String opId,
    required Map<String, dynamic> payload,
    required List<Map<String, dynamic>> newFiles,
    required List<Map<String, dynamic>> rebindMap,
  }) async {
    // Gate 1: PCM verification & complete track_rebind_map valid.
    final pcmVer = payload['pcm_verification'] as Map<String, dynamic>?;
    if (pcmVer == null ||
        pcmVer['verified'] != true ||
        newFiles.isEmpty ||
        rebindMap.isEmpty) {
      return (
        ok: false,
        deferred: false,
        detail: 'Gate 1 failed: PCM verification or track_rebind_map incomplete.',
      );
    }

    // Gate 2: Every output file (including CUE) exists on disk with exact size
    // and full SHA-256.
    final expectedOutputs = <CueTransformOutputFile>[];
    for (final nf in newFiles) {
      final relPath = nf['relative_path'] as String?;
      final size = nf['file_size_bytes'] as int?;
      final fullHash = nf['full_content_hash'] as String?;
      final frames = (nf['total_pcm_frames'] as int?) ?? 0;
      if (relPath == null || size == null || fullHash == null || fullHash.isEmpty) {
        return (
          ok: false,
          deferred: false,
          detail: 'Gate 2 failed: missing output metadata in journal.',
        );
      }
      final verify = await _fileGateway.computeHashes(
        relPath,
        expected: ExpectedFileVersion(
          fileSizeBytes: size,
          fullContentHash: fullHash,
        ),
        computeQuickHash: false,
        computeFullHash: true,
      );
      if (verify.errorCode == PlatformErrorCode.protectedDataUnavailable) {
        return (
          ok: false,
          deferred: true,
          detail: 'Protected data unavailable during Gate 2 check.',
        );
      }
      if (!verify.exists || verify.errorCode != PlatformErrorCode.none) {
        return (
          ok: false,
          deferred: false,
          detail:
              'Gate 2 failed: output "$relPath" verification failed (${verify.errorCode}).',
        );
      }
      expectedOutputs.add(
        CueTransformOutputFile(
          relativePath: relPath,
          fileSizeBytes: size,
          fullContentHash: fullHash,
          totalPcmFrames: frames,
        ),
      );
    }

    // Gate 3: Every track_id in DB points to its active new file_id and exact
    // frame bounds.
    for (final rm in rebindMap) {
      final tid = rm['track_id'] as String?;
      final newFid = rm['new_file_id'] as String?;
      final expectedIsCue = rm['is_cue_track'] == true;
      final expectedCueNo = (rm['cue_track_no'] as int?) ?? 0;
      final expectedStart = (rm['start_frame'] as int?) ?? 0;
      final expectedEnd = rm['end_frame'] as int?;
      final expectedPregap = rm['pregap_start_frame'] as int?;
      if (tid == null || newFid == null) {
        return (
          ok: false,
          deferred: false,
          detail: 'Gate 3 failed: malformed track_rebind_map entry.',
        );
      }
      final row = await _db.selectSingleOrNullMap(
        '''
SELECT t.file_id, t.is_cue_track, t.cue_track_no, t.start_frame, t.end_frame,
       t.pregap_start_frame, pf.status AS file_status
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.track_id = ?;''',
        <Object?>[tid],
      );
      if (row == null) {
        return (
          ok: false,
          deferred: false,
          detail: 'Gate 3 failed: track "$tid" not found in DB.',
        );
      }
      final actualIsCue = ((row['is_cue_track'] as int?) ?? 0) != 0;
      if (row['file_id'] != newFid ||
          row['file_status'] != 'active' ||
          actualIsCue != expectedIsCue ||
          row['cue_track_no'] != expectedCueNo ||
          row['start_frame'] != expectedStart ||
          row['end_frame'] != expectedEnd ||
          row['pregap_start_frame'] != expectedPregap) {
        return (
          ok: false,
          deferred: false,
          detail: 'Gate 3 failed: track "$tid" DB binding does not match rebind map.',
        );
      }
    }

    // Gate 4: Persist cleanup intent in journal BEFORE invoking gateway
    // verifyCueStagingAndCleanup (which verifies outputs & cleans private stage).
    final stagedInputEntryIds =
        (payload['staged_input_entry_ids'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<String>()
            .toList(growable: false);

    final updatedPayload = Map<String, Object?>.of(payload)
      ..['cleanup_intent_recorded_at_ms'] = _nowMs();
    await _updateJournalPhase(
      opId: opId,
      phase: 'db_committed',
      payload: updatedPayload,
    );

    final cleanupRes = await _fileGateway.verifyCueStagingAndCleanup(
      opId: opId,
      expectedOutputs: expectedOutputs,
      stagedInputEntryIds: stagedInputEntryIds,
    );
    if (cleanupRes.errorCode == PlatformErrorCode.protectedDataUnavailable) {
      return (
        ok: false,
        deferred: true,
        detail: 'Protected data unavailable during Gate 4 cleanup.',
      );
    }
    if (!cleanupRes.success) {
      return (
        ok: false,
        deferred: false,
        detail:
            'Gate 4 failed: ${cleanupRes.errorCode} ${cleanupRes.detail ?? ''}',
      );
    }

    return (ok: true, deferred: false, detail: null);
  }

  // -------------------------------------------------------------------------
  // Protection Graph & Impact Helpers (Audit 02 / §5)
  // -------------------------------------------------------------------------

  Future<_MissingTrackImpact> _collectMissingTrackImpact({
    required Future<List<Map<String, Object?>>> Function(
      String sql, [
      List<Object?> args,
    ]) selectFn,
    required String trackId,
    required String fileId,
  }) async {
    final playlistRows = await selectFn(
      '''
SELECT pi.item_id, pi.playlist_id, pi.sort_order, p.name, p.is_system
FROM playlist_items pi
JOIN playlists p ON p.playlist_id = pi.playlist_id
WHERE pi.track_id = ?
ORDER BY p.is_system DESC, p.playlist_id ASC, pi.sort_order ASC, pi.item_id ASC;''',
      <Object?>[trackId],
    );

    var isFav = false;
    final ordinaryPlaylists = <MissingCleanupPlaylistImpact>[];
    for (final r in playlistRows) {
      final pid = r['playlist_id']! as String;
      final isSys = ((r['is_system'] as int?) ?? 0) != 0;
      if (pid == kSystemFavoritesPlaylistId || isSys) {
        isFav = true;
      } else {
        ordinaryPlaylists.add(
          MissingCleanupPlaylistImpact(
            playlistId: pid,
            playlistName: (r['name'] as String?) ?? '',
            itemId: r['item_id']! as int,
            sortOrder: r['sort_order']! as int,
          ),
        );
      }
    }

    final catRows = await selectFn(
      '''
SELECT tc.category_id, tc.is_excluded, c.dimension, c.name_display
FROM track_categories tc
JOIN categories c ON c.category_id = tc.category_id
WHERE tc.track_id = ?
ORDER BY c.dimension ASC, tc.category_id ASC;''',
      <Object?>[trackId],
    );
    final categories = <MissingCleanupCategoryImpact>[
      for (final r in catRows)
        MissingCleanupCategoryImpact(
          categoryId: r['category_id']! as String,
          dimension: (r['dimension'] as String?) ?? '',
          nameDisplay: (r['name_display'] as String?) ?? '',
          isExcluded: ((r['is_excluded'] as int?) ?? 0) != 0,
        ),
    ];

    final histRows = await selectFn(
      'SELECT COUNT(*) AS cnt FROM play_history WHERE track_id = ?;',
      <Object?>[trackId],
    );
    final playHistoryCount = (histRows.first['cnt'] as int?) ?? 0;

    final ctxRows = await selectFn(
      'SELECT position FROM playback_context_items WHERE track_id = ? '
      'ORDER BY position ASC;',
      <Object?>[trackId],
    );
    final ctxPositions = <int>[
      for (final r in ctxRows) r['position']! as int,
    ];

    final pbStateRows = await selectFn(
      'SELECT current_track_id, current_position FROM playback_state '
      'WHERE singleton_id = 1;',
    );
    var hitsCursor = false;
    if (pbStateRows.isNotEmpty) {
      final curTid = pbStateRows.first['current_track_id'] as String?;
      final curPos = pbStateRows.first['current_position'] as int?;
      if (curTid == trackId ||
          (curTid == null && curPos != null && ctxPositions.contains(curPos))) {
        hitsCursor = true;
      }
    }

    final lyrRows = await selectFn(
      'SELECT 1 FROM track_lyrics WHERE track_id = ? LIMIT 1;',
      <Object?>[trackId],
    );

    final sibRows = await selectFn(
      'SELECT COUNT(*) AS cnt FROM tracks WHERE file_id = ? AND track_id <> ?;',
      <Object?>[fileId, trackId],
    );
    final siblingCount = (sibRows.first['cnt'] as int?) ?? 0;

    return _MissingTrackImpact(
      isSingleTrackFavorited: isFav,
      ordinaryPlaylists: List<MissingCleanupPlaylistImpact>.unmodifiable(
        ordinaryPlaylists,
      ),
      categories: List<MissingCleanupCategoryImpact>.unmodifiable(categories),
      playHistoryCount: playHistoryCount,
      playbackContextPositions: List<int>.unmodifiable(ctxPositions),
      hitsCurrentPlaybackCursor: hitsCursor,
      hasTrackLyrics: lyrRows.isNotEmpty,
      siblingTrackCountOnFile: siblingCount,
    );
  }

  bool _isSameCleanupScope(
    MissingTrackCleanupPreview preview,
    _MissingTrackImpact current,
  ) {
    if (preview.isSingleTrackFavorited != current.isSingleTrackFavorited) {
      return false;
    }
    if (preview.playHistoryCount != current.playHistoryCount) {
      return false;
    }
    if (preview.hitsCurrentPlaybackCursor !=
        current.hitsCurrentPlaybackCursor) {
      return false;
    }
    if (preview.hasTrackLyrics != current.hasTrackLyrics) {
      return false;
    }
    if (!const ListEquality<MissingCleanupPlaylistImpact>().equals(
      preview.ordinaryPlaylists,
      current.ordinaryPlaylists,
    )) {
      return false;
    }
    if (!const ListEquality<MissingCleanupCategoryImpact>().equals(
      preview.categories,
      current.categories,
    )) {
      return false;
    }
    if (!const ListEquality<int>().equals(
      preview.playbackContextPositions,
      current.playbackContextPositions,
    )) {
      return false;
    }
    return true;
  }

  Future<({List<MissingCleanupProtectionReason> reasons, int expiredCount})>
      _evaluateProtectionGraph({
    required Future<List<Map<String, Object?>>> Function(
      String sql, [
      List<Object?> args,
    ]) selectFn,
    required String trackId,
    required String fileId,
    required String nativeAlbumId,
    required String sourceUri,
    required int fileSizeBytes,
    required String? quickContentHash,
    required String? fullContentHash,
    required bool isCueTrack,
    required int cueTrackNo,
    required int startFrame,
    required int? endFrame,
    required int? pregapStartFrame,
    required int nowMs,
    required int retentionDays,
  }) async {
    final reasons = <MissingCleanupProtectionReason>[];

    // 1. Active whole-album favorites (native OR custom_folder via album_links).
    final favAlbumRows = await selectFn(
      '''
SELECT a.album_id, a.album_kind, a.title_display
FROM album_favorites af
JOIN albums a ON a.album_id = af.album_id
WHERE a.status IN ('active', 'missing_folder')
  AND (
    a.album_id = ?
    OR EXISTS (
      SELECT 1 FROM album_links al
      WHERE al.album_id = a.album_id AND al.track_id = ?
    )
  );''',
      <Object?>[nativeAlbumId, trackId],
    );
    for (final r in favAlbumRows) {
      final aid = r['album_id']! as String;
      final kind = (r['album_kind'] as String?) ?? 'native';
      final title = (r['title_display'] as String?) ?? aid;
      reasons.add(
        MissingCleanupProtectionReason(
          kind: MissingCleanupProtectionKind.activeWholeAlbumFavorite,
          entityId: aid,
          displayName: title,
          detail: 'Track belongs to an active favorited $kind album "$title".',
        ),
      );
    }

    // 2. Unexpired recovery snapshots (`recoverable` or `missing_source`).
    //    Check BOTH local IDs AND file evidence + segment!
    final recRows = await selectFn(
      '''
SELECT record_id, record_type, display_name, snapshot_json, deleted_at_ms
FROM recovery_records
WHERE status IN ('recoverable', 'missing_source');''',
    );
    final retentionMs = retentionDays * _kMsPerDay;
    var expiredCount = 0;

    for (final r in recRows) {
      final deletedAtMs = r['deleted_at_ms']! as int;
      if (nowMs - deletedAtMs >= retentionMs) {
        expiredCount++;
        continue;
      }
      final recordId = r['record_id']! as String;
      final displayName = (r['display_name'] as String?) ?? recordId;
      final rawJson = r['snapshot_json']! as String;

      Map<String, dynamic> snap;
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map<String, dynamic>) {
          reasons.add(
            MissingCleanupProtectionReason(
              kind: MissingCleanupProtectionKind.unableToVerifyProtection,
              entityId: recordId,
              displayName: displayName,
              detail: 'Unparseable recovery snapshot; refusing blind cleanup.',
            ),
          );
          continue;
        }
        snap = decoded;
      } catch (_) {
        reasons.add(
          MissingCleanupProtectionReason(
            kind: MissingCleanupProtectionKind.unableToVerifyProtection,
            entityId: recordId,
            displayName: displayName,
            detail: 'Corrupt recovery snapshot JSON; refusing blind cleanup.',
          ),
        );
        continue;
      }

      if (_recoverySnapshotProtectsTrack(
        snapshot: snap,
        trackId: trackId,
        fileId: fileId,
        nativeAlbumId: nativeAlbumId,
        sourceUri: sourceUri,
        fileSizeBytes: fileSizeBytes,
        quickContentHash: quickContentHash,
        fullContentHash: fullContentHash,
        isCueTrack: isCueTrack,
        cueTrackNo: cueTrackNo,
        startFrame: startFrame,
        endFrame: endFrame,
        pregapStartFrame: pregapStartFrame,
      )) {
        reasons.add(
          MissingCleanupProtectionReason(
            kind: MissingCleanupProtectionKind.unexpiredRecoverySnapshot,
            entityId: recordId,
            displayName: displayName,
            detail: 'Track is referenced by unexpired recovery record "$displayName".',
          ),
        );
      }
    }

    // 3. `pending_album_favorites` anchors (by local ID OR file evidence + segment).
    final pendingRows = await selectFn(
      'SELECT pending_id, anchor_json FROM pending_album_favorites;',
    );
    for (final r in pendingRows) {
      final pendingId = r['pending_id']! as String;
      final rawJson = r['anchor_json']! as String;
      Map<String, dynamic> anchor;
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map<String, dynamic>) {
          reasons.add(
            MissingCleanupProtectionReason(
              kind: MissingCleanupProtectionKind.unableToVerifyProtection,
              entityId: pendingId,
              displayName: pendingId,
              detail: 'Invalid pending_album_favorites JSON; refusing cleanup.',
            ),
          );
          continue;
        }
        anchor = decoded;
      } catch (_) {
        reasons.add(
          MissingCleanupProtectionReason(
            kind: MissingCleanupProtectionKind.unableToVerifyProtection,
            entityId: pendingId,
            displayName: pendingId,
            detail: 'Corrupt pending_album_favorites JSON; refusing cleanup.',
          ),
        );
        continue;
      }

      final title = (anchor['title_raw'] as String?) ?? pendingId;
      if (_pendingAlbumAnchorProtectsTrack(
        anchor: anchor,
        trackId: trackId,
        fileId: fileId,
        nativeAlbumId: nativeAlbumId,
        sourceUri: sourceUri,
        fileSizeBytes: fileSizeBytes,
        quickContentHash: quickContentHash,
        fullContentHash: fullContentHash,
        isCueTrack: isCueTrack,
        cueTrackNo: cueTrackNo,
        startFrame: startFrame,
        endFrame: endFrame,
        pregapStartFrame: pregapStartFrame,
      )) {
        reasons.add(
          MissingCleanupProtectionReason(
            kind: MissingCleanupProtectionKind.pendingAlbumFavoriteAnchor,
            entityId: pendingId,
            displayName: title,
            detail:
                'Track is anchored by pending whole-album favorite "$title".',
          ),
        );
      }
    }

    return (
      reasons: List<MissingCleanupProtectionReason>.unmodifiable(reasons),
      expiredCount: expiredCount,
    );
  }

  static bool _recoverySnapshotProtectsTrack({
    required Map<String, dynamic> snapshot,
    required String trackId,
    required String fileId,
    required String nativeAlbumId,
    required String sourceUri,
    required int fileSizeBytes,
    required String? quickContentHash,
    required String? fullContentHash,
    required bool isCueTrack,
    required int cueTrackNo,
    required int startFrame,
    required int? endFrame,
    required int? pregapStartFrame,
  }) {
    // 1. Direct local album ID match.
    if (snapshot['album_id'] == nativeAlbumId) {
      return true;
    }

    // 2. Direct track_favorites local ID match.
    final trackFavs = snapshot['track_favorites'];
    if (trackFavs is List) {
      for (final item in trackFavs) {
        if (item is Map && item['track_id'] == trackId) {
          return true;
        }
      }
    }

    // 3. Category recovery snapshots (`track_ids` / `track_links`).
    final catTrackIds = snapshot['track_ids'];
    if (catTrackIds is List && catTrackIds.contains(trackId)) {
      return true;
    }

    // 4. File anchors + track anchors (local ID OR file evidence + segment!).
    final fileAnchorsById = <String, Map<String, dynamic>>{};
    final rawFileAnchors = snapshot['file_anchors'];
    if (rawFileAnchors is List) {
      for (final fa in rawFileAnchors.whereType<Map<String, dynamic>>()) {
        final faId = fa['file_id'] as String?;
        if (faId == fileId) {
          return true;
        }
        if (faId != null) {
          fileAnchorsById[faId] = fa;
        }
      }
    }

    final rawTrackAnchors = snapshot['track_anchors'];
    if (rawTrackAnchors is List) {
      for (final ta in rawTrackAnchors.whereType<Map<String, dynamic>>()) {
        if (ta['track_id'] == trackId || ta['file_id'] == fileId) {
          return true;
        }
        final taFileId = ta['file_id'] as String?;
        final fa = taFileId != null ? fileAnchorsById[taFileId] : null;
        if (fa != null &&
            _matchesFileEvidence(
              candidateSize: fa['file_size_bytes'] as int?,
              candidateQuickHash: fa['quick_content_hash'] as String?,
              candidateFullHash: fa['full_content_hash'] as String?,
              candidatePath: fa['source_uri'] as String?,
              targetSize: fileSizeBytes,
              targetQuickHash: quickContentHash,
              targetFullHash: fullContentHash,
              targetPath: sourceUri,
            ) &&
            _matchesTrackSegment(
              candidateIsCue: ta['is_cue_track'] == true,
              candidateCueNo: (ta['cue_track_no'] as int?) ?? 0,
              candidateStart: (ta['start_frame'] as int?) ?? 0,
              candidateEnd: ta['end_frame'] as int?,
              candidatePregap: ta['pregap_start_frame'] as int?,
              targetIsCue: isCueTrack,
              targetCueNo: cueTrackNo,
              targetStart: startFrame,
              targetEnd: endFrame,
              targetPregap: pregapStartFrame,
            )) {
          return true;
        }
      }
    }

    // 5. Custom folder snapshot referencing a descendant file.
    if (snapshot['kind'] == 'custom_folder') {
      final folder = snapshot['folder_rel_path'] as String?;
      if (folder != null &&
          folder.isNotEmpty &&
          SafePathNormalizer.isValid(sourceUri) &&
          SafePathNormalizer.isValid(folder) &&
          SafePathNormalizer.isDescendantOf(sourceUri, folder)) {
        return true;
      }
    }

    return false;
  }

  static bool _pendingAlbumAnchorProtectsTrack({
    required Map<String, dynamic> anchor,
    required String trackId,
    required String fileId,
    required String nativeAlbumId,
    required String sourceUri,
    required int fileSizeBytes,
    required String? quickContentHash,
    required String? fullContentHash,
    required bool isCueTrack,
    required int cueTrackNo,
    required int startFrame,
    required int? endFrame,
    required int? pregapStartFrame,
  }) {
    if (anchor['local_album_id'] == nativeAlbumId ||
        anchor['album_id'] == nativeAlbumId) {
      return true;
    }

    final anchorTracks = anchor['anchor_tracks'];
    if (anchorTracks is! List) return false;
    for (final raw in anchorTracks.whereType<Map<String, dynamic>>()) {
      if (raw['local_track_id'] == trackId ||
          raw['track_id'] == trackId ||
          raw['local_file_id'] == fileId ||
          raw['file_id'] == fileId) {
        return true;
      }
      final fileMatch = _matchesFileEvidence(
        candidateSize: raw['file_size_bytes'] as int?,
        candidateQuickHash: raw['quick_content_hash'] as String?,
        candidateFullHash: raw['full_content_hash'] as String?,
        candidatePath: raw['relative_path'] as String?,
        targetSize: fileSizeBytes,
        targetQuickHash: quickContentHash,
        targetFullHash: fullContentHash,
        targetPath: sourceUri,
      );
      if (!fileMatch) continue;

      final segMatch = _matchesTrackSegment(
        candidateIsCue: raw['is_cue_track'] == true,
        candidateCueNo: (raw['cue_track_no'] as int?) ?? 0,
        candidateStart: (raw['start_frame'] as int?) ?? 0,
        candidateEnd: raw['end_frame'] as int?,
        candidatePregap: raw['pregap_start_frame'] as int?,
        targetIsCue: isCueTrack,
        targetCueNo: cueTrackNo,
        targetStart: startFrame,
        targetEnd: endFrame,
        targetPregap: pregapStartFrame,
      );
      if (segMatch) {
        return true;
      }
    }
    return false;
  }

  static bool _matchesFileEvidence({
    required int? candidateSize,
    required String? candidateQuickHash,
    required String? candidateFullHash,
    required String? candidatePath,
    required int targetSize,
    required String? targetQuickHash,
    required String? targetFullHash,
    required String targetPath,
  }) {
    if (candidateFullHash != null &&
        candidateFullHash.isNotEmpty &&
        targetFullHash != null &&
        targetFullHash.isNotEmpty) {
      if (candidateFullHash == targetFullHash &&
          (candidateSize == null || candidateSize == targetSize)) {
        return true;
      }
      return false;
    }
    if (candidateSize != null &&
        candidateSize == targetSize &&
        candidateQuickHash != null &&
        candidateQuickHash.isNotEmpty &&
        targetQuickHash != null &&
        targetQuickHash.isNotEmpty &&
        candidateQuickHash == targetQuickHash) {
      return true;
    }
    if (candidatePath != null &&
        candidatePath == targetPath &&
        (candidateSize == null || candidateSize == targetSize)) {
      return true;
    }
    return false;
  }

  static bool _matchesTrackSegment({
    required bool candidateIsCue,
    required int candidateCueNo,
    required int candidateStart,
    required int? candidateEnd,
    required int? candidatePregap,
    required bool targetIsCue,
    required int targetCueNo,
    required int targetStart,
    required int? targetEnd,
    required int? targetPregap,
  }) {
    if (candidateIsCue != targetIsCue) return false;
    if (!candidateIsCue) {
      if (candidateCueNo != 0 || targetCueNo != 0) return false;
      if (candidateStart != 0 || targetStart != 0) return false;
      if (candidatePregap != null || targetPregap != null) return false;
      if (candidateEnd != null && targetEnd != null) {
        return candidateEnd == targetEnd;
      }
      return true;
    }
    return candidateCueNo == targetCueNo &&
        candidateStart == targetStart &&
        candidateEnd == targetEnd &&
        candidatePregap == targetPregap;
  }

  // -------------------------------------------------------------------------
  // Internal Journal, DB & Cleanup Helpers
  // -------------------------------------------------------------------------

  Future<void> _insertJournalRow({
    required String opId,
    required String opType,
    required String phase,
    String? workDirRel,
    required Map<String, Object?> payload,
  }) async {
    final nowMs = _nowMs();
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.insert(
          '''
INSERT INTO fs_operation_journal(
  op_id, op_type, phase, work_dir_rel, payload_json, created_at_ms, updated_at_ms
)
VALUES (?, ?, ?, ?, ?, ?, ?);''',
          <Object?>[
            opId,
            opType,
            phase,
            workDirRel,
            jsonEncode(payload),
            nowMs,
            nowMs,
          ],
        );
      },
      notifyTables: const <String>{'fs_operation_journal'},
      fullSync: true,
    );
  }

  Future<void> _updateJournalPhase({
    required String opId,
    required String phase,
    Map<String, Object?>? payload,
  }) async {
    final nowMs = _nowMs();
    await _db.runWriteTransaction<void>(
      (tx) async {
        if (payload != null) {
          await tx.update(
            'UPDATE fs_operation_journal SET phase = ?, payload_json = ?, '
            'updated_at_ms = ? WHERE op_id = ?;',
            <Object?>[phase, jsonEncode(payload), nowMs, opId],
          );
        } else {
          await _updateJournalPhaseInTx(
            tx,
            opId: opId,
            phase: phase,
            nowMs: nowMs,
          );
        }
      },
      notifyTables: const <String>{'fs_operation_journal'},
      fullSync: true,
    );
  }

  Future<void> _updateJournalPhaseInTx(
    FideluneWriteTx tx, {
    required String opId,
    required String phase,
    required int nowMs,
  }) async {
    await tx.update(
      'UPDATE fs_operation_journal SET phase = ?, updated_at_ms = ? '
      'WHERE op_id = ?;',
      <Object?>[phase, nowMs, opId],
    );
  }

  Future<void> _deleteJournalRow(String opId) async {
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.update(
          'DELETE FROM fs_operation_journal WHERE op_id = ?;',
          <Object?>[opId],
        );
      },
      notifyTables: const <String>{'fs_operation_journal'},
      fullSync: true,
    );
  }

  Future<JournalReconcileEntryResult> _isolateJournal(
    FsJournalRow journal, {
    required String issueCode,
    required String relativePath,
    required String detail,
  }) async {
    await _recordScanIssue(
      groupKey: 'fs_op:${journal.opId}',
      issueCode: issueCode,
      relativePath: relativePath,
      detail: detail,
    );
    return JournalReconcileEntryResult(
      opId: journal.opId,
      opType: journal.opType,
      initialPhase: journal.phase,
      action: JournalReconcileAction.isolated,
      detail: detail,
    );
  }

  Future<void> _recordScanIssue({
    required String groupKey,
    required String issueCode,
    required String relativePath,
    required String detail,
  }) async {
    final nowMs = _nowMs();
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.insert(
          '''
INSERT INTO scan_issues(
  scan_run_id, group_key, issue_code, relative_path, detail_message, created_at_ms
)
VALUES (NULL, ?, ?, ?, ?, ?);''',
          <Object?>[groupKey, issueCode, relativePath, detail, nowMs],
        );
      },
      notifyTables: const <String>{'scan_issues'},
      fullSync: true,
    );
  }

  Future<void> _cleanupUnreferencedPrivateLyrics(List<String> filenames) async {
    for (final name in filenames.toSet()) {
      if (name.isEmpty) continue;
      final stillUsed = await _db.selectMaps(
        'SELECT 1 FROM track_lyrics WHERE manual_imported_filename = ? LIMIT 1;',
        <Object?>[name],
      );
      if (stillUsed.isEmpty) {
        await _fileGateway.deletePrivateLyric(name);
      }
    }
  }

  Future<void> _fixPlaybackCursorIfHit(
    FideluneWriteTx tx, {
    required Set<String> removedTrackIds,
    required Set<int> removedPositions,
    required int nowMs,
  }) async {
    final stateRows = await tx.select(
      'SELECT current_track_id, current_position FROM playback_state '
      'WHERE singleton_id = 1;',
    );
    if (stateRows.isEmpty) return;
    final curTrack = stateRows.first['current_track_id'] as String?;
    final curPos = stateRows.first['current_position'] as int?;
    final hitsCurrent =
        curTrack != null && removedTrackIds.contains(curTrack);
    final hitsAnchor =
        curTrack == null && curPos != null && removedPositions.contains(curPos);
    if (hitsCurrent || hitsAnchor) {
      await tx.update(
        '''
UPDATE playback_state
SET current_track_id = NULL,
    current_position = NULL,
    position_ms = 0,
    updated_at_ms = ?
WHERE singleton_id = 1;''',
        <Object?>[nowMs],
      );
    }
  }

  Future<void> _purgeDeletedFileFromRecoverySnapshots(
    FideluneWriteTx tx, {
    required String deletedFileId,
    required Set<String> deletedTrackIds,
    required int nowMs,
  }) async {
    final recRows = await tx.select(
      '''
SELECT record_id, rule_id, snapshot_json FROM recovery_records
WHERE status IN ('recoverable', 'missing_source');''',
    );
    for (final r in recRows) {
      final recId = r['record_id']! as String;
      final ruleId = r['rule_id']! as String;
      final raw = r['snapshot_json']! as String;
      Map<String, dynamic> snap;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) continue;
        snap = Map<String, dynamic>.of(decoded);
      } catch (_) {
        continue;
      }

      var mutated = false;
      final fa = snap['file_anchors'];
      if (fa is List) {
        final filtered = fa
            .where((e) => e is! Map || e['file_id'] != deletedFileId)
            .toList(growable: false);
        if (filtered.length != fa.length) {
          snap['file_anchors'] = filtered;
          mutated = true;
        }
      }
      final ta = snap['track_anchors'];
      if (ta is List) {
        final filtered = ta
            .where(
              (e) =>
                  e is! Map ||
                  (e['file_id'] != deletedFileId &&
                      !deletedTrackIds.contains(e['track_id'])),
            )
            .toList(growable: false);
        if (filtered.length != ta.length) {
          snap['track_anchors'] = filtered;
          mutated = true;
        }
      }
      final tf = snap['track_favorites'];
      if (tf is List) {
        final filtered = tf
            .where((e) => e is! Map || !deletedTrackIds.contains(e['track_id']))
            .toList(growable: false);
        if (filtered.length != tf.length) {
          snap['track_favorites'] = filtered;
          mutated = true;
        }
      }

      if (!mutated) continue;

      final remainingFileAnchors =
          (snap['file_anchors'] as List<dynamic>? ?? const <dynamic>[]);
      if (snap['kind'] == 'native_album' && remainingFileAnchors.isEmpty) {
        await tx.update(
          'DELETE FROM recovery_records WHERE record_id = ?;',
          <Object?>[recId],
        );
        await tx.update(
          'UPDATE correction_rules SET is_active = 0, '
          'released_at_ms = COALESCE(released_at_ms, ?) WHERE rule_id = ?;',
          <Object?>[nowMs, ruleId],
        );
      } else {
        await tx.update(
          'UPDATE recovery_records SET snapshot_json = ? WHERE record_id = ?;',
          <Object?>[jsonEncode(snap), recId],
        );
      }
    }
  }

  Future<void> _invalidatePendingAlbumFavoritesForDeletedFile(
    FideluneWriteTx tx, {
    required String deletedFileId,
    required String deletedSourceUri,
    required String deletedFullHash,
    required Set<String> deletedTrackIds,
  }) async {
    final rows = await tx.select(
      'SELECT pending_id, anchor_json FROM pending_album_favorites;',
    );
    for (final r in rows) {
      final pid = r['pending_id']! as String;
      final raw = r['anchor_json']! as String;
      Map<String, dynamic> anchor;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) continue;
        anchor = decoded;
      } catch (_) {
        continue;
      }
      final tracks = anchor['anchor_tracks'];
      if (tracks is! List) continue;
      final hit = tracks.any((e) {
        if (e is! Map) return false;
        if (deletedTrackIds.contains(e['local_track_id']) ||
            deletedTrackIds.contains(e['track_id'])) {
          return true;
        }
        if (e['local_file_id'] == deletedFileId ||
            e['file_id'] == deletedFileId) {
          return true;
        }
        if (e['relative_path'] == deletedSourceUri &&
            e['full_content_hash'] == deletedFullHash) {
          return true;
        }
        return false;
      });
      if (hit) {
        await tx.update(
          'DELETE FROM pending_album_favorites WHERE pending_id = ?;',
          <Object?>[pid],
        );
      }
    }
  }

  static String? _reparentRecoverySnapshotJson(
    String rawJson,
    String oldDirNorm,
    String newDirNorm,
  ) {
    Map<String, dynamic> snap;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      snap = Map<String, dynamic>.of(decoded);
    } catch (_) {
      return null;
    }

    var changed = false;
    final folder = snap['folder_rel_path'] as String?;
    if (folder != null && folder.isNotEmpty) {
      final updated =
          SafePathNormalizer.reparentPrefix(folder, oldDirNorm, newDirNorm);
      if (updated != null && updated != folder) {
        snap['folder_rel_path'] = updated;
        changed = true;
      }
    }

    final origin = snap['origin_key'] as String?;
    if (origin != null && origin.isNotEmpty) {
      final updated = OriginKeyBuilder.reparentDirectoryPrefix(
        origin,
        oldDirNorm,
        newDirNorm,
      );
      if (updated != null && updated != origin) {
        snap['origin_key'] = updated;
        changed = true;
      }
    }

    final fileAnchors = snap['file_anchors'];
    if (fileAnchors is List) {
      final updatedList = <Object?>[];
      for (final item in fileAnchors) {
        if (item is Map<String, dynamic>) {
          final copy = Map<String, dynamic>.of(item);
          final uri = copy['source_uri'] as String?;
          if (uri != null && uri.isNotEmpty) {
            final rep =
                SafePathNormalizer.reparentPrefix(uri, oldDirNorm, newDirNorm);
            if (rep != null && rep != uri) {
              copy['source_uri'] = rep;
              changed = true;
            }
          }
          final cue = copy['cue_relative_path'] as String?;
          if (cue != null && cue.isNotEmpty) {
            final rep =
                SafePathNormalizer.reparentPrefix(cue, oldDirNorm, newDirNorm);
            if (rep != null && rep != cue) {
              copy['cue_relative_path'] = rep;
              changed = true;
            }
          }
          updatedList.add(copy);
        } else {
          updatedList.add(item);
        }
      }
      if (changed) {
        snap['file_anchors'] = updatedList;
      }
    }

    return changed ? jsonEncode(snap) : null;
  }

  Future<void> _resyncAffectedCustomFolderAlbums(
    FideluneWriteTx tx, {
    required Set<String> folders,
    required int nowMs,
  }) async {
    final customAlbums = await tx.select(
      '''
SELECT album_id, folder_rel_path FROM albums
WHERE album_kind = 'custom_folder'
  AND status IN ('active', 'missing_folder');''',
    );
    for (final row in customAlbums) {
      final cid = row['album_id']! as String;
      final cFolder = row['folder_rel_path']! as String;
      final affected = folders.any((f) {
        if (f.isEmpty) return cFolder.isEmpty;
        if (cFolder.isEmpty) return true;
        return f == cFolder ||
            SafePathNormalizer.isDescendantOf(f, cFolder) ||
            SafePathNormalizer.isDescendantOf(cFolder, f);
      });
      if (!affected) continue;

      await tx.update(
        'DELETE FROM album_links WHERE album_id = ?;',
        <Object?>[cid],
      );
      final matchingTracks = await tx.select(
        cFolder.isEmpty
            ? '''
SELECT t.track_id, t.audio_badge, t.artwork_sha256, pf.artwork_sha256 AS pf_art
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status <> 'deleted_physical';'''
            : '''
SELECT t.track_id, t.audio_badge, t.artwork_sha256, pf.artwork_sha256 AS pf_art
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status <> 'deleted_physical'
  AND pf.source_uri >= ? || '/'
  AND pf.source_uri < ? || '0';''',
        cFolder.isEmpty ? const <Object?>[] : <Object?>[cFolder, cFolder],
      );
      final badges = <String>[];
      String? coverSha;
      for (final t in matchingTracks) {
        await tx.insert(
          'INSERT OR IGNORE INTO album_links(album_id, track_id, added_at_ms) '
          'VALUES (?, ?, ?);',
          <Object?>[cid, t['track_id'], nowMs],
        );
        badges.add((t['audio_badge'] as String?) ?? 'none');
        coverSha ??=
            (t['artwork_sha256'] as String?) ?? (t['pf_art'] as String?);
      }
      final badgeFlags = AudioBadgeClassifier.aggregateAlbumBadgeFlags(badges);
      await tx.update(
        'UPDATE albums SET badge_flags = ?, cover_artwork_sha256 = ?, '
        'updated_at_ms = ? WHERE album_id = ?;',
        <Object?>[badgeFlags, coverSha, nowMs, cid],
      );
    }
  }

  Future<void> _recomputeAlbumBadgesAndCover(
    FideluneWriteTx tx,
    String albumId,
    int nowMs,
  ) async {
    final trackRows = await tx.select(
      '''
SELECT t.audio_badge, t.artwork_sha256, pf.artwork_sha256 AS pf_art
FROM album_tracks m
JOIN tracks t ON t.track_id = m.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE m.album_id = ? AND t.status = 'active';''',
      <Object?>[albumId],
    );
    final badges = <String>[];
    String? coverSha;
    for (final r in trackRows) {
      badges.add((r['audio_badge'] as String?) ?? 'none');
      coverSha ??= (r['artwork_sha256'] as String?) ?? (r['pf_art'] as String?);
    }
    final flags = AudioBadgeClassifier.aggregateAlbumBadgeFlags(badges);
    await tx.update(
      'UPDATE albums SET badge_flags = ?, cover_artwork_sha256 = ?, '
      'updated_at_ms = ? WHERE album_id = ?;',
      <Object?>[flags, coverSha, nowMs, albumId],
    );
  }

  Future<void> _syncAlbumSearchDocOnly(
    FideluneWriteTx tx,
    String albumId,
  ) async {
    final rows = await tx.select(
      'SELECT source_type, title_display, title_raw, artist_display, '
      'record_label_raw, year, status FROM albums WHERE album_id = ?;',
      <Object?>[albumId],
    );
    if (rows.isEmpty) return;
    final row = rows.first;
    final status = row['status'] as String;
    if (status != 'active') {
      await tx.update(
        "DELETE FROM search_docs_meta WHERE entity_type = 'album' "
        'AND entity_id = ?;',
        <Object?>[albumId],
      );
      return;
    }
    final titleDisp = (row['title_display'] as String?) ?? '';
    final titleRaw = (row['title_raw'] as String?) ?? '';
    final artistDisp = (row['artist_display'] as String?) ?? '';
    final labelRaw = (row['record_label_raw'] as String?) ?? '';
    final year = row['year'] as int?;
    final extraParts = <String>[
      if (titleRaw.isNotEmpty && titleRaw != titleDisp) titleRaw,
      if (labelRaw.isNotEmpty) labelRaw,
      if (year != null) '$year',
    ];
    await tx.execute(
      '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
)
VALUES ('album', ?, ?, ?, ?, ?)
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  source_type = excluded.source_type,
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm,
  extra_norm = excluded.extra_norm;''',
      <Object?>[
        albumId,
        (row['source_type'] as String?) ?? 'local',
        normalizeName(titleDisp),
        normalizeName(artistDisp),
        normalizeName(extraParts.join(' ')),
      ],
    );
  }

  Future<void> _syncAlbumAndTracksSearchDocs(
    FideluneWriteTx tx,
    String albumId,
  ) async {
    await _syncAlbumSearchDocOnly(tx, albumId);
    final trackRows = await tx.select(
      '''
SELECT t.track_id, t.title_raw, t.artist_raw, t.album_raw, t.album_artist_raw,
       t.composer_raw, t.genre_raw, t.status AS track_status,
       pf.source_type, pf.status AS file_status, pf.codec,
       a.title_display AS native_album_title, a.status AS album_status
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.native_album_id = ?;''',
      <Object?>[albumId],
    );
    for (final r in trackRows) {
      final tid = r['track_id']! as String;
      final isVisible = r['track_status'] == 'active' &&
          r['file_status'] == 'active' &&
          r['codec'] != 'unreadable' &&
          r['album_status'] == 'active';
      if (!isVisible) {
        await tx.update(
          "DELETE FROM search_docs_meta WHERE entity_type = 'track' "
          'AND entity_id = ?;',
          <Object?>[tid],
        );
        continue;
      }
      final titleRaw = (r['title_raw'] as String?) ?? '';
      final artistRaw = (r['artist_raw'] as String?) ?? '';
      final albumRaw = (r['album_raw'] as String?) ?? '';
      final albumArtist = (r['album_artist_raw'] as String?) ?? '';
      final composer = (r['composer_raw'] as String?) ?? '';
      final genre = (r['genre_raw'] as String?) ?? '';
      final nativeTitle = (r['native_album_title'] as String?) ?? '';
      final subtitleParts = <String>[
        if (artistRaw.isNotEmpty) artistRaw,
        if (nativeTitle.isNotEmpty)
          nativeTitle
        else if (albumRaw.isNotEmpty)
          albumRaw,
      ];
      final extraParts = <String>[
        if (albumRaw.isNotEmpty && albumRaw != nativeTitle) albumRaw,
        if (albumArtist.isNotEmpty) albumArtist,
        if (composer.isNotEmpty) composer,
        if (genre.isNotEmpty) genre,
      ];
      await tx.execute(
        '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
)
VALUES ('track', ?, ?, ?, ?, ?)
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  source_type = excluded.source_type,
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm,
  extra_norm = excluded.extra_norm;''',
        <Object?>[
          tid,
          (r['source_type'] as String?) ?? 'local',
          normalizeName(titleRaw),
          normalizeName(subtitleParts.join(' ')),
          normalizeName(extraParts.join(' ')),
        ],
      );
    }
  }

  static String _sanitizeFileNameSegment(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1F]'), '_')
        .trim();
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'Track';
    }
    return SafePathNormalizer.nfcNormalize(cleaned);
  }
}

class _VerifiedFolderManifestItem {
  const _VerifiedFolderManifestItem({
    required this.fileId,
    required this.srcRelPath,
    required this.dstRelPath,
    required this.expectedRevision,
    required this.fileSizeBytes,
    required this.mtimeNs,
    this.quickContentHash,
    required this.fullContentHash,
    this.cueRelativePath,
  });

  final String fileId;
  final String srcRelPath;
  final String dstRelPath;
  final int expectedRevision;
  final int fileSizeBytes;
  final int mtimeNs;
  final String? quickContentHash;
  final String fullContentHash;
  final String? cueRelativePath;
}

class _MissingTrackImpact {
  const _MissingTrackImpact({
    required this.isSingleTrackFavorited,
    required this.ordinaryPlaylists,
    required this.categories,
    required this.playHistoryCount,
    required this.playbackContextPositions,
    required this.hitsCurrentPlaybackCursor,
    required this.hasTrackLyrics,
    required this.siblingTrackCountOnFile,
  });

  final bool isSingleTrackFavorited;
  final List<MissingCleanupPlaylistImpact> ordinaryPlaylists;
  final List<MissingCleanupCategoryImpact> categories;
  final int playHistoryCount;
  final List<int> playbackContextPositions;
  final bool hitsCurrentPlaybackCursor;
  final bool hasTrackLyrics;
  final int siblingTrackCountOnFile;
}

class _CleanupAbortSignal implements Exception {
  const _CleanupAbortSignal(this.result);

  final MissingTrackCleanupResult result;
}

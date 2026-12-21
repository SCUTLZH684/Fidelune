import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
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
const int _kMsPerDay = 86400000;
const int _kSparseSortStep = 1024;
const int _kSnapshotVersion = 1;

/// Callback / coordinator interface implemented by `PlaybackController` and
/// injected into [CorrectionAndRecoveryService] to execute §6 native ban &
/// prefetch cancellation without circular coupling.
abstract interface class NativeBanCoordinator {
  Future<T> coordinateNativeBan<T>(
    Set<String> affectedTrackIds,
    Future<T> Function(
      FideluneWriteTx tx,
      int? confirmedAnchorPos,
      bool activeAffected,
    ) dbCommit,
  );
}

/// Default standalone [NativeBanCoordinator] for tests and headless contexts
/// where no live `PlaybackController` is mounted.
class DefaultNativeBanCoordinator implements NativeBanCoordinator {
  const DefaultNativeBanCoordinator(this._db);

  final FideluneDatabase _db;

  @override
  Future<T> coordinateNativeBan<T>(
    Set<String> affectedTrackIds,
    Future<T> Function(
      FideluneWriteTx tx,
      int? confirmedAnchorPos,
      bool activeAffected,
    ) dbCommit,
  ) {
    return _db.runWriteTransaction<T>(
      (tx) async {
        final stateRows = await tx.select(
          'SELECT current_track_id, current_position '
          'FROM playback_state WHERE singleton_id = 1;',
        );
        int? anchorPos;
        var activeAffected = false;
        if (stateRows.isNotEmpty) {
          final currentTrackId = stateRows.first['current_track_id'] as String?;
          final currentPos = stateRows.first['current_position'] as int?;
          if (currentTrackId != null &&
              affectedTrackIds.contains(currentTrackId)) {
            activeAffected = true;
            anchorPos = currentPos;
          }
        }
        return dbCommit(tx, anchorPos, activeAffected);
      },
      fullSync: true,
    );
  }
}

/// Group of complete, active, conflict-free native albums proven to contain
/// identical file-content multisets (audio + CUE) across Levels 1, 2, and 3
/// (`DATA_AND_MODULE_DESIGN.md` §5).
@immutable
class DuplicateAlbumGroup {
  const DuplicateAlbumGroup({
    required this.contentSizeSig,
    required this.contentFullSig,
    required this.albums,
    required this.audioFileCount,
    required this.cueFileCount,
    required this.totalSizeBytes,
  });

  final String contentSizeSig;
  final String contentFullSig;
  final List<AlbumRow> albums;
  final int audioFileCount;
  final int cueFileCount;
  final int totalSizeBytes;
}

/// User selection for a single duplicate native album group.
@immutable
class DuplicateGroupSelection {
  const DuplicateGroupSelection({
    required this.keepAlbumId,
    required this.suppressAlbumIds,
    required this.expectedContentFullSig,
  });

  final String keepAlbumId;
  final List<String> suppressAlbumIds;
  final String expectedContentFullSig;
}

@immutable
class NativeAlbumBanResult {
  const NativeAlbumBanResult({
    required this.albumId,
    required this.ruleId,
    required this.recordId,
    required this.affectedTrackIds,
    required this.activePlaybackInvalidated,
    required this.confirmedAnchorPos,
  });

  final String albumId;
  final String ruleId;
  final String recordId;
  final Set<String> affectedTrackIds;

  /// Per `06A (A+C)`: true ONLY when the active track was invalidated (never
  /// when only prefetch was cancelled), signaling the UI to show the 5-second
  /// "继续播放" banner.
  final bool activePlaybackInvalidated;
  final int? confirmedAnchorPos;
}

enum RejoinAlbumStatus {
  rejoined,
  alreadyActive,
  notFound,
  notNativeAlbum,
  missingSource,
}

@immutable
class RejoinAlbumResult {
  const RejoinAlbumResult({
    required this.status,
    required this.albumId,
    this.restoredTrackCount = 0,
    this.detail,
  });

  final RejoinAlbumStatus status;
  final String albumId;
  final int restoredTrackCount;
  final String? detail;

  bool get isSuccess =>
      status == RejoinAlbumStatus.rejoined ||
      status == RejoinAlbumStatus.alreadyActive;
}

@immutable
class RecoveryRecordView {
  const RecoveryRecordView({
    required this.record,
    required this.ruleType,
    required this.remainingMs,
    required this.remainingDays,
    required this.retentionDays,
  });

  final RecoveryRecordRow record;
  final String ruleType;
  final int remainingMs;
  final int remainingDays;
  final int retentionDays;

  bool get isMissingSource => record.status == 'missing_source';
}

enum RestoreAlbumStatus {
  restored,
  alreadyRestored,
  expiredOrNotFound,
  missingSource,
  sameRootAlreadyActive,
  invalidSnapshot,
}

@immutable
class RestoreAlbumResult {
  const RestoreAlbumResult({
    required this.status,
    required this.recordId,
    this.albumId,
    this.restoredAlbumFavorite = false,
    this.restoredTrackFavoriteCount = 0,
    this.detail,
  });

  final RestoreAlbumStatus status;
  final String recordId;
  final String? albumId;
  final bool restoredAlbumFavorite;
  final int restoredTrackFavoriteCount;
  final String? detail;

  bool get isSuccess =>
      status == RestoreAlbumStatus.restored ||
      status == RestoreAlbumStatus.alreadyRestored;
}

/// Returned when creating a custom folder album on a root directory that has an
/// unexpired cancelled custom album recovery record (§5).
@immutable
class CustomAlbumRebuildConflict {
  const CustomAlbumRebuildConflict({
    required this.recoveryRecordId,
    required this.cancelledAlbumId,
    required this.folderRelPath,
    required this.displayName,
    required this.deletedAtMs,
    required this.remainingDays,
  });

  final String recoveryRecordId;
  final String cancelledAlbumId;
  final String folderRelPath;
  final String displayName;
  final int deletedAtMs;
  final int remainingDays;
}

enum CreateCustomAlbumStatus {
  created,
  alreadyActive,
  rebuildConflict,
}

@immutable
class CreateCustomAlbumResult {
  const CreateCustomAlbumResult({
    required this.status,
    this.album,
    this.linkedTrackCount = 0,
    this.existingAlbumId,
    this.rebuildConflict,
  });

  final CreateCustomAlbumStatus status;
  final AlbumRow? album;
  final int linkedTrackCount;
  final String? existingAlbumId;
  final CustomAlbumRebuildConflict? rebuildConflict;

  bool get isCreated => status == CreateCustomAlbumStatus.created;
}

@immutable
class CancelCustomAlbumResult {
  const CancelCustomAlbumResult({
    required this.albumId,
    required this.ruleId,
    required this.recordId,
    required this.hadAlbumFavorite,
  });

  final String albumId;
  final String ruleId;
  final String recordId;
  final bool hadAlbumFavorite;
}

class _AlbumContentBundle {
  const _AlbumContentBundle({
    required this.album,
    required this.audioFiles,
    required this.cueEntries,
    required this.sizeSig,
    required this.totalSizeBytes,
  });

  final AlbumRow album;
  final List<PhysicalFileRow> audioFiles;
  final List<({String relPath, int sizeBytes, String? sha256})> cueEntries;
  final String sizeSig;
  final int totalSizeBytes;
}

/// Service handling exact-content duplicate native album detection, dual-track
/// native removal & suppression, timed recovery, retention recalculation,
/// File Management rejoin, and custom folder albums (§2, §5, §6).
class CorrectionAndRecoveryService {
  CorrectionAndRecoveryService({
    required FideluneDatabase db,
    NativeBanCoordinator? banCoordinator,
    SandboxFileGateway? fileGateway,
  })  : _db = db,
        _banCoordinator = banCoordinator ?? DefaultNativeBanCoordinator(db),
        _fileGateway = fileGateway;

  final FideluneDatabase _db;
  final NativeBanCoordinator _banCoordinator;
  final SandboxFileGateway? _fileGateway;

  // -------------------------------------------------------------------------
  // §5 Exact-Content Duplicate Native Album Detection (Level 1 -> 2 -> 3)
  // -------------------------------------------------------------------------

  /// Finds exact-content duplicate groups among complete, active, non-empty,
  /// conflict-free native albums:
  /// - Level 1: file count + sorted byte-size multiset (audio + CUE).
  /// - Level 2: `4pt_192k_v1` quick-hash multiset.
  /// - Level 3: full SHA-256 multiset including deciding CUE files.
  Future<List<DuplicateAlbumGroup>> findDuplicateAlbumGroups() async {
    final eligible = await _loadEligibleNativeAlbumBundles();
    if (eligible.length < 2) {
      return const <DuplicateAlbumGroup>[];
    }

    // Persist Level 1 `content_size_sig` where missing/changed.
    await _cacheSizeSignatures(eligible);

    // Level 1 grouping: exact file counts + sorted size multiset (audio + CUE).
    final level1Groups = <String, List<_AlbumContentBundle>>{};
    for (final bundle in eligible) {
      level1Groups
          .putIfAbsent(bundle.sizeSig, () => <_AlbumContentBundle>[])
          .add(bundle);
    }

    final level1Candidates = level1Groups.values
        .where((group) => group.length >= 2)
        .toList(growable: false);
    if (level1Candidates.isEmpty) {
      return const <DuplicateAlbumGroup>[];
    }

    // Level 2: `4pt_192k_v1` quick-hash multiset.
    final level2Groups = <String, List<_AlbumContentBundle>>{};
    for (final group in level1Candidates) {
      for (final bundle in group) {
        final quickSig = await _computeQuickSignature(bundle);
        if (quickSig == null) {
          // Incomplete or unreadable evidence -> exclude from recommendations.
          continue;
        }
        level2Groups
            .putIfAbsent(quickSig, () => <_AlbumContentBundle>[])
            .add(bundle);
      }
    }

    final level2Candidates = level2Groups.values
        .where((group) => group.length >= 2)
        .toList(growable: false);
    if (level2Candidates.isEmpty) {
      return const <DuplicateAlbumGroup>[];
    }

    // Level 3: full SHA-256 multiset (audio files + deciding CUE files).
    final level3Groups = <String, List<_AlbumContentBundle>>{};
    final fullSigByAlbumId = <String, String>{};
    for (final group in level2Candidates) {
      for (final bundle in group) {
        final fullSig = await _computeFullSignature(bundle);
        if (fullSig == null) {
          continue;
        }
        fullSigByAlbumId[bundle.album.albumId] = fullSig;
        level3Groups
            .putIfAbsent(fullSig, () => <_AlbumContentBundle>[])
            .add(bundle);
      }
    }

    if (fullSigByAlbumId.isNotEmpty) {
      await _cacheFullSignatures(fullSigByAlbumId);
    }

    final result = <DuplicateAlbumGroup>[];
    for (final entry in level3Groups.entries) {
      if (entry.value.length < 2) continue;
      final sortedBundles = List<_AlbumContentBundle>.from(entry.value)
        ..sort((a, b) {
          final tsCmp = a.album.addedAtMs.compareTo(b.album.addedAtMs);
          if (tsCmp != 0) return tsCmp;
          return a.album.albumId.compareTo(b.album.albumId);
        });
      final rep = sortedBundles.first;
      result.add(
        DuplicateAlbumGroup(
          contentSizeSig: rep.sizeSig,
          contentFullSig: entry.key,
          albums: sortedBundles
              .map((b) => b.album)
              .toList(growable: false),
          audioFileCount: rep.audioFiles.length,
          cueFileCount: rep.cueEntries.length,
          totalSizeBytes: rep.totalSizeBytes,
        ),
      );
    }

    result.sort((a, b) => a.contentFullSig.compareTo(b.contentFullSig));
    return List<DuplicateAlbumGroup>.unmodifiable(result);
  }

  Future<List<_AlbumContentBundle>> _loadEligibleNativeAlbumBundles() async {
    final albumRows = await _db.selectMaps('''
SELECT * FROM albums
WHERE source_type = 'local'
  AND album_kind = 'native'
  AND status = 'active'
ORDER BY added_at_ms ASC, album_id ASC;''');

    final bundles = <_AlbumContentBundle>[];
    for (final row in albumRows) {
      final album = AlbumRow.fromMap(row);
      final bundle = await _buildAlbumBundleIfEligible(album);
      if (bundle != null) {
        bundles.add(bundle);
      }
    }
    return bundles;
  }

  Future<_AlbumContentBundle?> _buildAlbumBundleIfEligible(
    AlbumRow album,
  ) async {
    if (album.sourceType != 'local' ||
        album.albumKind != 'native' ||
        album.status != 'active') {
      return null;
    }

    final trackFileRows = await _db.selectMaps(
      '''
SELECT t.status AS track_status,
       pf.*
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.native_album_id = ?
  AND t.status <> 'deleted_physical';''',
      <Object?>[album.albumId],
    );

    if (trackFileRows.isEmpty) {
      return null;
    }

    final audioFilesById = <String, PhysicalFileRow>{};
    final cueEntriesByPath =
        <String, ({String relPath, int sizeBytes, String? sha256})>{};

    for (final row in trackFileRows) {
      final trackStatus = row['track_status'] as String?;
      final pf = PhysicalFileRow.fromMap(row);
      // Must be complete, active, and conflict-free.
      if (trackStatus != 'active' || pf.status != 'active') {
        return null;
      }
      if (pf.codec == 'unreadable') {
        return null;
      }
      audioFilesById[pf.fileId] = pf;

      if (pf.isCueImage) {
        final cuePath = pf.cueRelativePath;
        if (cuePath == null || cuePath.isEmpty) {
          return null;
        }
        if (!cueEntriesByPath.containsKey(cuePath)) {
          int? cueSize = pf.cueSizeBytes;
          String? cueSha = pf.cueSha256;
          if (cueSize == null && _fileGateway != null) {
            final info = await _fileGateway.inspectFileIdentity(cuePath);
            if (!info.exists || info.errorCode != PlatformErrorCode.none) {
              return null;
            }
            cueSize = info.fileSizeBytes;
          }
          if (cueSize == null) {
            return null;
          }
          cueEntriesByPath[cuePath] = (
            relPath: cuePath,
            sizeBytes: cueSize,
            sha256: cueSha,
          );
        }
      }
    }

    if (audioFilesById.isEmpty) {
      return null;
    }

    final audioFiles = audioFilesById.values.toList(growable: false);
    final cueEntries = cueEntriesByPath.values.toList(growable: false);

    final audioSizes = audioFiles.map((f) => f.fileSizeBytes).toList()..sort();
    final cueSizes = cueEntries.map((c) => c.sizeBytes).toList()..sort();

    // Include auxiliary manifest count/sizes? Only audio + deciding CUE files
    // define exact-content duplicate eligibility; ensure auxiliary files don't
    // have broken references.
    final canonicalSizeKey =
        'v1|a=${audioSizes.length}:${audioSizes.join(',')}'
        '|c=${cueSizes.length}:${cueSizes.join(',')}';
    final sizeSig = sha256.convert(utf8.encode(canonicalSizeKey)).toString();

    var totalBytes = 0;
    for (final s in audioSizes) {
      totalBytes += s;
    }
    for (final s in cueSizes) {
      totalBytes += s;
    }

    return _AlbumContentBundle(
      album: album,
      audioFiles: audioFiles,
      cueEntries: cueEntries,
      sizeSig: sizeSig,
      totalSizeBytes: totalBytes,
    );
  }

  Future<String?> _computeQuickSignature(_AlbumContentBundle bundle) async {
    final audioTokens = <String>[];
    for (final pf in bundle.audioFiles) {
      String? quick = pf.quickHashAlgo == ContentHashing.quickHashAlgorithm
          ? pf.quickContentHash
          : null;
      if (quick == null || quick.isEmpty) {
        if (_fileGateway == null) {
          return null;
        }
        final res = await _fileGateway.computeHashes(
          pf.sourceUri,
          expected: ExpectedFileVersion(
            fileSizeBytes: pf.fileSizeBytes,
            mtimeNs: pf.mtimeNs,
          ),
          computeQuickHash: true,
          computeFullHash: false,
        );
        if (!res.exists ||
            res.errorCode != PlatformErrorCode.none ||
            res.quickContentHash == null) {
          return null;
        }
        quick = res.quickContentHash!;
        await _writeBackHashesIfRevisionMatches(
          fileId: pf.fileId,
          expectedRevision: pf.revision,
          quickHash: quick,
        );
      }
      audioTokens.add('${pf.fileSizeBytes}:$quick');
    }
    audioTokens.sort();

    final cueSizes = bundle.cueEntries.map((c) => c.sizeBytes).toList()..sort();
    final canonical =
        'v1|algo=${ContentHashing.quickHashAlgorithm}|a=${audioTokens.join(',')}'
        '|c=${cueSizes.join(',')}';
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  Future<String?> _computeFullSignature(_AlbumContentBundle bundle) async {
    final audioTokens = <String>[];
    for (final pf in bundle.audioFiles) {
      String? full = pf.fullContentHash;
      if (full == null || full.isEmpty) {
        if (_fileGateway == null) {
          return null;
        }
        final res = await _fileGateway.computeHashes(
          pf.sourceUri,
          expected: ExpectedFileVersion(
            fileSizeBytes: pf.fileSizeBytes,
            mtimeNs: pf.mtimeNs,
          ),
          computeQuickHash: pf.quickContentHash == null,
          computeFullHash: true,
        );
        if (!res.exists ||
            res.errorCode != PlatformErrorCode.none ||
            res.fullContentHash == null) {
          return null;
        }
        full = res.fullContentHash!;
        await _writeBackHashesIfRevisionMatches(
          fileId: pf.fileId,
          expectedRevision: pf.revision,
          quickHash: res.quickContentHash,
          fullHash: full,
        );
      }
      audioTokens.add('${pf.fileSizeBytes}:$full');
    }
    audioTokens.sort();

    final cueTokens = <String>[];
    for (final cue in bundle.cueEntries) {
      String? cueSha = cue.sha256;
      if (cueSha == null || cueSha.isEmpty) {
        if (_fileGateway == null) {
          return null;
        }
        final res = await _fileGateway.computeHashes(
          cue.relPath,
          expected: ExpectedFileVersion(fileSizeBytes: cue.sizeBytes),
          computeQuickHash: false,
          computeFullHash: true,
        );
        if (!res.exists ||
            res.errorCode != PlatformErrorCode.none ||
            res.fullContentHash == null) {
          return null;
        }
        cueSha = res.fullContentHash!;
      }
      cueTokens.add('${cue.sizeBytes}:$cueSha');
    }
    cueTokens.sort();

    final canonical =
        'v1|a=${audioTokens.join(',')}|c=${cueTokens.join(',')}';
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  Future<void> _writeBackHashesIfRevisionMatches({
    required String fileId,
    required int expectedRevision,
    String? quickHash,
    String? fullHash,
  }) async {
    if (quickHash == null && fullHash == null) return;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.update(
          '''
UPDATE physical_files
SET quick_hash_algo = CASE WHEN ? IS NOT NULL THEN ? ELSE quick_hash_algo END,
    quick_content_hash = COALESCE(?, quick_content_hash),
    full_content_hash = COALESCE(?, full_content_hash),
    updated_at_ms = ?
WHERE file_id = ? AND revision = ?;''',
          <Object?>[
            quickHash,
            ContentHashing.quickHashAlgorithm,
            quickHash,
            fullHash,
            nowMs,
            fileId,
            expectedRevision,
          ],
        );
      },
      notifyTables: const <String>{'physical_files'},
      fullSync: false,
    );
  }

  Future<void> _cacheSizeSignatures(List<_AlbumContentBundle> bundles) async {
    final toUpdate = bundles
        .where((b) => b.album.contentSizeSig != b.sizeSig)
        .toList(growable: false);
    if (toUpdate.isEmpty) return;
    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final b in toUpdate) {
          await tx.update(
            'UPDATE albums SET content_size_sig = ? WHERE album_id = ?;',
            <Object?>[b.sizeSig, b.album.albumId],
          );
        }
      },
      notifyTables: const <String>{'albums'},
      fullSync: false,
    );
  }

  Future<void> _cacheFullSignatures(Map<String, String> fullSigByAlbumId) async {
    await _db.runWriteTransaction<void>(
      (tx) async {
        for (final entry in fullSigByAlbumId.entries) {
          await tx.update(
            'UPDATE albums SET content_full_sig = ? WHERE album_id = ?;',
            <Object?>[entry.value, entry.key],
          );
        }
      },
      notifyTables: const <String>{'albums'},
      fullSync: false,
    );
  }

  // -------------------------------------------------------------------------
  // §5 Native Album Removal & Duplicate Suppression
  // -------------------------------------------------------------------------

  /// Confirms user duplicate selections across one or more groups.
  ///
  /// Re-verifies exact Level-3 content equality for every group before
  /// suppressing non-kept native albums (`suppressed_duplicate`).
  Future<List<NativeAlbumBanResult>> confirmDuplicateSelection(
    List<DuplicateGroupSelection> selections, {
    int? nowMs,
  }) async {
    final results = <NativeAlbumBanResult>[];
    for (final selection in selections) {
      if (selection.suppressAlbumIds.isEmpty) {
        continue;
      }
      if (selection.suppressAlbumIds.contains(selection.keepAlbumId)) {
        throw ArgumentError(
          'keepAlbumId "${selection.keepAlbumId}" cannot also be suppressed.',
        );
      }

      // Re-verify 1-to-1 full content equality prior to committing (§5).
      final keepRow = await _db.selectSingleOrNullMap(
        'SELECT * FROM albums WHERE album_id = ?;',
        <Object?>[selection.keepAlbumId],
      );
      if (keepRow == null) {
        throw StateError('Kept album not found: ${selection.keepAlbumId}');
      }
      final keepBundle =
          await _buildAlbumBundleIfEligible(AlbumRow.fromMap(keepRow));
      if (keepBundle == null) {
        throw StateError(
          'Kept album "${selection.keepAlbumId}" is no longer eligible for '
          'duplicate verification.',
        );
      }
      final keepFullSig = await _computeFullSignature(keepBundle);
      if (keepFullSig == null ||
          keepFullSig != selection.expectedContentFullSig) {
        throw StateError(
          'Duplicate content signature drifted for kept album '
          '"${selection.keepAlbumId}".',
        );
      }

      for (final suppressId in selection.suppressAlbumIds) {
        final supRow = await _db.selectSingleOrNullMap(
          'SELECT * FROM albums WHERE album_id = ?;',
          <Object?>[suppressId],
        );
        if (supRow == null) {
          throw StateError('Suppressed album not found: $suppressId');
        }
        final supBundle =
            await _buildAlbumBundleIfEligible(AlbumRow.fromMap(supRow));
        if (supBundle == null) {
          throw StateError(
            'Album "$suppressId" is no longer eligible for duplicate suppression.',
          );
        }
        final supFullSig = await _computeFullSignature(supBundle);
        if (supFullSig != keepFullSig) {
          throw StateError(
            'Exact content mismatch between kept album '
            '"${selection.keepAlbumId}" and "$suppressId"; refusing to suppress.',
          );
        }
      }

      for (final suppressId in selection.suppressAlbumIds) {
        final res = await _banNativeAlbum(
          albumId: suppressId,
          targetAlbumStatus: 'suppressed_duplicate',
          ruleType: 'dedup_suppress_album',
          reasonCode: 'dedup_suppress_album',
          verifiedContentSig: keepFullSig,
          nowMs: nowMs,
        );
        results.add(res);
      }
    }
    return List<NativeAlbumBanResult>.unmodifiable(results);
  }

  /// Removes a whole native album from the library (`removed_from_library`).
  ///
  /// Coordinates §6 native ban, freezes whole-album & all single-track
  /// favorites (timestamps, relative order, neighbor anchors, post-removal
  /// `favorite_rev`), clears those favorites, writes `correction_rules` +
  /// `recovery_records`, and leaves physical files & ordinary playlists
  /// (gray rows) completely untouched!
  Future<NativeAlbumBanResult> removeNativeAlbumFromLibrary(
    String albumId, {
    int? nowMs,
  }) {
    return _banNativeAlbum(
      albumId: albumId,
      targetAlbumStatus: 'removed_from_library',
      ruleType: 'remove_album',
      reasonCode: 'remove_album',
      nowMs: nowMs,
    );
  }

  Future<NativeAlbumBanResult> _banNativeAlbum({
    required String albumId,
    required String targetAlbumStatus,
    required String ruleType,
    required String reasonCode,
    String? verifiedContentSig,
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    // Pre-read active native tracks outside the coordinator so PlaybackController
    // can freeze & cancel prefetch/active playback BEFORE the DB transaction.
    final preAlbum = await _db.selectSingleOrNullMap(
      'SELECT album_kind, status FROM albums WHERE album_id = ?;',
      <Object?>[albumId],
    );
    if (preAlbum == null) {
      throw StateError('Album not found: $albumId');
    }
    if (preAlbum['album_kind'] != 'native') {
      throw StateError(
        'Native library removal/suppression only supports native albums '
        '(got ${preAlbum['album_kind']} for $albumId).',
      );
    }
    if (preAlbum['status'] != 'active') {
      throw StateError(
        'Album "$albumId" is not active (status=${preAlbum['status']}).',
      );
    }

    final preTracks = await _db.selectMaps(
      "SELECT track_id FROM tracks WHERE native_album_id = ? AND status = 'active';",
      <Object?>[albumId],
    );
    final affectedTrackIds = <String>{
      for (final r in preTracks)
        if (r['track_id'] is String) r['track_id']! as String,
    };

    return _banCoordinator.coordinateNativeBan<NativeAlbumBanResult>(
      affectedTrackIds,
      (tx, confirmedAnchorPos, activeAffected) async {
        // §6 step 3: Re-check album, tracks, and ownership inside the single tx.
        final albumRows = await tx.select(
          'SELECT * FROM albums WHERE album_id = ?;',
          <Object?>[albumId],
        );
        if (albumRows.isEmpty) {
          throw StateError('Album disappeared during ban transaction: $albumId');
        }
        final album = AlbumRow.fromMap(albumRows.first);
        if (!album.isNative || album.status != 'active') {
          throw StateError(
            'Album "$albumId" state changed concurrently (kind=${album.albumKind}, '
            'status=${album.status}).',
          );
        }

        final txTrackRows = await tx.select(
          '''
SELECT t.*,
       pf.source_uri, pf.file_size_bytes, pf.quick_content_hash,
       pf.full_content_hash, pf.cue_relative_path, pf.cue_sha256,
       pf.cue_size_bytes
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.native_album_id = ? AND t.status = 'active'
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;''',
          <Object?>[albumId],
        );

        final currentTrackIds = <String>{
          for (final r in txTrackRows) r['track_id']! as String,
        };
        if (!const SetEquality<String>()
            .equals(currentTrackIds, affectedTrackIds)) {
          throw StateError(
            'Album "$albumId" track membership changed concurrently during '
            'native ban; aborting commit.',
          );
        }

        // 1. Freeze whole-album favorite & increment album favorite_rev.
        final albumFavRows = await tx.select(
          'SELECT favorited_at_ms FROM album_favorites WHERE album_id = ?;',
          <Object?>[albumId],
        );
        final wasAlbumFavorited = albumFavRows.isNotEmpty;
        final origAlbumFavAtMs = wasAlbumFavorited
            ? albumFavRows.first['favorited_at_ms'] as int
            : null;
        final postAlbumFavRev = album.favoriteRev + 1;

        if (wasAlbumFavorited) {
          await tx.update(
            'DELETE FROM album_favorites WHERE album_id = ?;',
            <Object?>[albumId],
          );
        }

        // 2. Freeze single-track favorites with saved relative order & neighbor
        //    anchors from `sys_favorites`, then remove them & bump favorite_rev.
        final allFavRows = await tx.select(
          '''
SELECT item_id, track_id, sort_order, added_at_ms
FROM playlist_items
WHERE playlist_id = ?
ORDER BY sort_order ASC, item_id ASC;''',
          const <Object?>[kSystemFavoritesPlaylistId],
        );

        final trackRowById = <String, Map<String, Object?>>{
          for (final r in txTrackRows) r['track_id']! as String: r,
        };

        final frozenTrackFavorites = <Map<String, Object?>>[];
        var relativeIndex = 0;
        for (var i = 0; i < allFavRows.length; i++) {
          final fav = allFavRows[i];
          final tid = fav['track_id']! as String;
          if (!currentTrackIds.contains(tid)) continue;

          // Nearest preceding/following track NOT in this album.
          String? prevAnchorTrackId;
          for (var p = i - 1; p >= 0; p--) {
            final cand = allFavRows[p]['track_id']! as String;
            if (!currentTrackIds.contains(cand)) {
              prevAnchorTrackId = cand;
              break;
            }
          }
          String? nextAnchorTrackId;
          for (var n = i + 1; n < allFavRows.length; n++) {
            final cand = allFavRows[n]['track_id']! as String;
            if (!currentTrackIds.contains(cand)) {
              nextAnchorTrackId = cand;
              break;
            }
          }

          final prevTrackRev =
              (trackRowById[tid]?['favorite_rev'] as int?) ?? 0;
          final postTrackRev = prevTrackRev + 1;

          await tx.update(
            'DELETE FROM playlist_items WHERE playlist_id = ? AND track_id = ?;',
            <Object?>[kSystemFavoritesPlaylistId, tid],
          );
          await tx.update(
            'UPDATE tracks SET favorite_rev = ?, updated_at_ms = ? '
            'WHERE track_id = ?;',
            <Object?>[postTrackRev, effectiveNowMs, tid],
          );

          frozenTrackFavorites.add(<String, Object?>{
            'track_id': tid,
            'added_at_ms': fav['added_at_ms'] as int,
            'sort_order': fav['sort_order'] as int,
            'relative_index': relativeIndex,
            'prev_anchor_track_id': prevAnchorTrackId,
            'next_anchor_track_id': nextAnchorTrackId,
            'post_removal_favorite_rev': postTrackRev,
          });
          relativeIndex++;
        }

        if (frozenTrackFavorites.isNotEmpty) {
          await tx.update(
            'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
            <Object?>[effectiveNowMs, kSystemFavoritesPlaylistId],
          );
        }

        // 3. Build immutable file & track anchors for restore verification.
        final fileAnchorsById = <String, Map<String, Object?>>{};
        final trackAnchors = <Map<String, Object?>>[];
        for (final r in txTrackRows) {
          final fid = r['file_id']! as String;
          fileAnchorsById.putIfAbsent(
            fid,
            () => <String, Object?>{
              'file_id': fid,
              'source_uri': r['source_uri'],
              'file_size_bytes': r['file_size_bytes'],
              'quick_content_hash': r['quick_content_hash'],
              'full_content_hash': r['full_content_hash'],
              'cue_relative_path': r['cue_relative_path'],
              'cue_sha256': r['cue_sha256'],
              'cue_size_bytes': r['cue_size_bytes'],
            },
          );
          trackAnchors.add(<String, Object?>{
            'track_id': r['track_id'],
            'file_id': fid,
            'is_cue_track': ((r['is_cue_track'] as int?) ?? 0) != 0,
            'cue_track_no': r['cue_track_no'],
            'start_frame': r['start_frame'],
            'end_frame': r['end_frame'],
            'pregap_start_frame': r['pregap_start_frame'],
          });
        }

        // 4. Transition album & tracks out of active index (physical files and
        //    ordinary playlists stay untouched!).
        await tx.update(
          'UPDATE albums SET status = ?, favorite_rev = ?, updated_at_ms = ? '
          'WHERE album_id = ?;',
          <Object?>[targetAlbumStatus, postAlbumFavRev, effectiveNowMs, albumId],
        );
        await tx.update(
          "UPDATE tracks SET status = 'removed_from_library', updated_at_ms = ? "
          "WHERE native_album_id = ? AND status = 'active';",
          <Object?>[effectiveNowMs, albumId],
        );

        // Remove album and its tracks from active FTS search projection.
        await tx.update(
          "DELETE FROM search_docs_meta WHERE entity_type = 'album' "
          'AND entity_id = ?;',
          <Object?>[albumId],
        );
        for (final tid in currentTrackIds) {
          await tx.update(
            "DELETE FROM search_docs_meta WHERE entity_type = 'track' "
            'AND entity_id = ?;',
            <Object?>[tid],
          );
        }

        // 5. Update playback_state cursor if active playback was affected (§6).
        //    Retains all playback_context_items and shuffle_order!
        if (activeAffected) {
          await tx.update(
            '''
UPDATE playback_state
SET current_track_id = NULL,
    current_position = ?,
    position_ms = 0,
    updated_at_ms = ?
WHERE singleton_id = 1;''',
            <Object?>[confirmedAnchorPos, effectiveNowMs],
          );
          tx.markTableChanged('playback_state');
        }

        // 6. Write persistent correction_rules & timed recovery_records.
        final ruleId = _uuid.v4();
        final recordId = _uuid.v4();
        final contentSig =
            verifiedContentSig ?? album.contentFullSig ?? album.contentSizeSig;

        await tx.insert(
          '''
INSERT INTO correction_rules(
  rule_id, rule_type, target_album_id, target_origin_key, target_content_sig,
  is_active, created_at_ms
)
VALUES (?, ?, ?, ?, ?, 1, ?);''',
          <Object?>[
            ruleId,
            ruleType,
            albumId,
            album.originKey,
            contentSig,
            effectiveNowMs,
          ],
        );

        final snapshotJson = jsonEncode(<String, Object?>{
          'version': _kSnapshotVersion,
          'kind': 'native_album',
          'album_id': albumId,
          'origin_key': album.originKey,
          'folder_rel_path': album.folderRelPath,
          'album_favorite': <String, Object?>{
            'was_favorited': wasAlbumFavorited,
            'favorited_at_ms': origAlbumFavAtMs,
            'post_removal_favorite_rev': postAlbumFavRev,
          },
          'track_favorites': frozenTrackFavorites,
          'file_anchors': fileAnchorsById.values.toList(growable: false),
          'track_anchors': trackAnchors,
        });

        await tx.insert(
          '''
INSERT INTO recovery_records(
  record_id, record_type, rule_id, display_name, display_name_norm,
  reason_code, snapshot_json, status, deleted_at_ms
)
VALUES (?, 'album', ?, ?, ?, ?, ?, 'recoverable', ?);''',
          <Object?>[
            recordId,
            ruleId,
            album.titleDisplay,
            normalizeName(album.titleDisplay),
            reasonCode,
            snapshotJson,
            effectiveNowMs,
          ],
        );

        tx.markTablesChanged(
          const <String>[
            'albums',
            'tracks',
            'album_favorites',
            'playlist_items',
            'playlists',
            'correction_rules',
            'recovery_records',
            'search_docs_meta',
          ],
        );

        return NativeAlbumBanResult(
          albumId: albumId,
          ruleId: ruleId,
          recordId: recordId,
          affectedTrackIds: Set<String>.unmodifiable(currentTrackIds),
          activePlaybackInvalidated: activeAffected,
          confirmedAnchorPos: confirmedAnchorPos,
        );
      },
    );
  }

  // -------------------------------------------------------------------------
  // §5 File Management → Rejoin Native Album (Index ONLY, NEVER Favorites!)
  // -------------------------------------------------------------------------

  /// Rejoins a removed or duplicate-suppressed native album from File
  /// Management (`P5 B`).
  ///
  /// Releases `correction_rules`, consumes any active `recovery_records` &
  /// snapshot, and restores ONLY the index — NEVER restores old whole-album or
  /// single-track favorites!
  Future<RejoinAlbumResult> rejoinNativeAlbumFromFileManagement(
    String albumId, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    final albumMap = await _db.selectSingleOrNullMap(
      'SELECT * FROM albums WHERE album_id = ?;',
      <Object?>[albumId],
    );
    if (albumMap == null) {
      return RejoinAlbumResult(
        status: RejoinAlbumStatus.notFound,
        albumId: albumId,
        detail: 'Album not found.',
      );
    }
    final album = AlbumRow.fromMap(albumMap);
    if (!album.isNative) {
      return RejoinAlbumResult(
        status: RejoinAlbumStatus.notNativeAlbum,
        albumId: albumId,
        detail: 'Rejoin from File Management only applies to native albums.',
      );
    }
    if (album.status == 'active') {
      return RejoinAlbumResult(
        status: RejoinAlbumStatus.alreadyActive,
        albumId: albumId,
      );
    }
    if (album.status != 'removed_from_library' &&
        album.status != 'suppressed_duplicate') {
      return RejoinAlbumResult(
        status: RejoinAlbumStatus.missingSource,
        albumId: albumId,
        detail: 'Album cannot be rejoined from status "${album.status}".',
      );
    }

    // Verify backing files are available before rejoining.
    final trackFiles = await _db.selectMaps(
      '''
SELECT t.track_id, t.status AS track_status, pf.file_id, pf.source_uri,
       pf.status AS file_status
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.native_album_id = ?
  AND t.status = 'removed_from_library';''',
      <Object?>[albumId],
    );
    if (trackFiles.isEmpty) {
      return RejoinAlbumResult(
        status: RejoinAlbumStatus.missingSource,
        albumId: albumId,
        detail: 'No restorable tracks remain for this album.',
      );
    }

    final checkedPaths = <String>{};
    for (final row in trackFiles) {
      final fileStatus = row['file_status'] as String?;
      if (fileStatus != 'active') {
        return RejoinAlbumResult(
          status: RejoinAlbumStatus.missingSource,
          albumId: albumId,
          detail: 'Underlying physical file is "$fileStatus".',
        );
      }
      final uri = row['source_uri'] as String?;
      if (_fileGateway != null && uri != null && checkedPaths.add(uri)) {
        final identity = await _fileGateway.inspectFileIdentity(uri);
        if (!identity.exists || identity.errorCode != PlatformErrorCode.none) {
          return RejoinAlbumResult(
            status: RejoinAlbumStatus.missingSource,
            albumId: albumId,
            detail: 'Source file "$uri" is missing on disk.',
          );
        }
      }
    }

    return _db.runWriteTransaction<RejoinAlbumResult>(
      (tx) async {
        final curAlbumRows = await tx.select(
          'SELECT * FROM albums WHERE album_id = ?;',
          <Object?>[albumId],
        );
        if (curAlbumRows.isEmpty) {
          return RejoinAlbumResult(
            status: RejoinAlbumStatus.notFound,
            albumId: albumId,
          );
        }
        final curAlbum = AlbumRow.fromMap(curAlbumRows.first);
        if (curAlbum.status == 'active') {
          return RejoinAlbumResult(
            status: RejoinAlbumStatus.alreadyActive,
            albumId: albumId,
          );
        }

        // Release active native correction rules and consume recovery records.
        final activeRules = await tx.select(
          'SELECT rule_id FROM correction_rules '
          'WHERE target_album_id = ? AND is_active = 1;',
          <Object?>[albumId],
        );
        for (final r in activeRules) {
          final rid = r['rule_id']! as String;
          await tx.update(
            'UPDATE correction_rules SET is_active = 0, released_at_ms = ? '
            'WHERE rule_id = ?;',
            <Object?>[effectiveNowMs, rid],
          );
          await tx.update(
            '''
UPDATE recovery_records
SET status = 'restored',
    restored_at_ms = ?,
    snapshot_json = '{}'
WHERE rule_id = ? AND status IN ('recoverable', 'missing_source');''',
            <Object?>[effectiveNowMs, rid],
          );
        }

        await tx.update(
          "UPDATE albums SET status = 'active', updated_at_ms = ? "
          'WHERE album_id = ?;',
          <Object?>[effectiveNowMs, albumId],
        );

        final restoredTracks = await tx.update(
          "UPDATE tracks SET status = 'active', updated_at_ms = ? "
          "WHERE native_album_id = ? AND status = 'removed_from_library';",
          <Object?>[effectiveNowMs, albumId],
        );

        await _syncAlbumAndTracksSearchDocs(tx, albumId);

        tx.markTablesChanged(
          const <String>[
            'albums',
            'tracks',
            'correction_rules',
            'recovery_records',
            'search_docs_meta',
          ],
        );

        return RejoinAlbumResult(
          status: RejoinAlbumStatus.rejoined,
          albumId: albumId,
          restoredTrackCount: restoredTracks,
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // §5 Recovery Retention & Timed Recovery Queries / Restore
  // -------------------------------------------------------------------------

  /// Persists `recovery_retention_days` (7 / 30 / 90 / 180) and immediately
  /// recalculates & purges expired recovery records from `deleted_at_ms` (§5).
  Future<RecoveryExpiryResult> updateRecoveryRetentionDays(
    int days, {
    int? nowMs,
  }) async {
    if (!kValidRecoveryRetentionDays.contains(days)) {
      throw ArgumentError.value(
        days,
        'days',
        'recovery_retention_days must be one of 7, 30, 90, or 180.',
      );
    }
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<RecoveryExpiryResult>(
      (tx) async {
        await tx.execute(
          '''
INSERT INTO app_settings(key, value_json, updated_at_ms)
VALUES (?, ?, ?)
ON CONFLICT(key) DO UPDATE SET
  value_json = excluded.value_json,
  updated_at_ms = excluded.updated_at_ms;''',
          <Object?>[
            AppSettingKeys.recoveryRetentionDays,
            jsonEncode(days),
            effectiveNowMs,
          ],
        );
        tx.markTableChanged('app_settings');

        return _purgeExpiredInsideTx(
          tx,
          nowMs: effectiveNowMs,
          retentionDays: days,
        );
      },
      fullSync: true,
    );
  }

  /// Lists unexpired recovery records for [recordType] (`'album'` or
  /// `'category'`), optionally filtered by [query], with computed remaining
  /// days (§5).
  Future<List<RecoveryRecordView>> listRecoveryRecords({
    required String recordType,
    String query = '',
    int? nowMs,
  }) async {
    if (recordType != 'album' && recordType != 'category') {
      throw ArgumentError.value(
        recordType,
        'recordType',
        'recordType must be "album" or "category".',
      );
    }
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final retentionDays = await _db.getRecoveryRetentionDays();

    // Always purge expired records prior to listing (§5).
    await _db.purgeExpiredRecoveryRecords(
      nowMs: effectiveNowMs,
      retentionDays: retentionDays,
    );

    final args = <Object?>[recordType];
    final sql = StringBuffer('''
SELECT rr.*, cr.rule_type
FROM recovery_records rr
JOIN correction_rules cr ON cr.rule_id = rr.rule_id
WHERE rr.record_type = ?
  AND rr.status IN ('recoverable', 'missing_source')
''');

    final normQuery = normalizeName(query);
    if (normQuery.isNotEmpty) {
      sql.write(" AND rr.display_name_norm LIKE ? ESCAPE '!'");
      args.add('%${escapeLikePattern(normQuery)}%');
    }

    sql.write(' ORDER BY rr.deleted_at_ms DESC, rr.record_id ASC;');

    final rows = await _db.selectMaps(sql.toString(), args);
    final retentionMs = retentionDays * _kMsPerDay;

    return rows.map((row) {
      final rec = RecoveryRecordRow.fromMap(row);
      final elapsed = effectiveNowMs - rec.deletedAtMs;
      final remainingMs =
          elapsed >= retentionMs ? 0 : retentionMs - elapsed;
      final remainingDays = remainingMs <= 0
          ? 0
          : ((remainingMs + _kMsPerDay - 1) ~/ _kMsPerDay);
      return RecoveryRecordView(
        record: rec,
        ruleType: (row['rule_type'] as String?) ?? '',
        remainingMs: remainingMs,
        remainingDays: remainingDays,
        retentionDays: retentionDays,
      );
    }).toList(growable: false);
  }

  /// Restores an album recovery record (`record_type = 'album'`), handling both
  /// native album restore (with exact `P5 B` favorites restoration where
  /// `favorite_rev` is unchanged) and custom folder album restore (§5).
  Future<RestoreAlbumResult> restoreAlbumRecord(
    String recordId, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final retentionDays = await _db.getRecoveryRetentionDays();

    // Enforce retention expiry before any restore attempt (§5).
    await _db.purgeExpiredRecoveryRecords(
      nowMs: effectiveNowMs,
      retentionDays: retentionDays,
    );

    final row = await _db.selectSingleOrNullMap(
      '''
SELECT rr.*, cr.rule_type, cr.target_album_id, cr.is_active AS rule_is_active
FROM recovery_records rr
JOIN correction_rules cr ON cr.rule_id = rr.rule_id
WHERE rr.record_id = ? AND rr.record_type = 'album';''',
      <Object?>[recordId],
    );
    if (row == null) {
      return RestoreAlbumResult(
        status: RestoreAlbumStatus.expiredOrNotFound,
        recordId: recordId,
        detail: 'Recovery record not found or expired.',
      );
    }

    final record = RecoveryRecordRow.fromMap(row);
    if (record.status == 'restored') {
      return RestoreAlbumResult(
        status: RestoreAlbumStatus.alreadyRestored,
        recordId: recordId,
        albumId: row['target_album_id'] as String?,
      );
    }

    Map<String, dynamic> snapshot;
    try {
      final decoded = jsonDecode(record.snapshotJson);
      if (decoded is! Map<String, dynamic>) {
        return RestoreAlbumResult(
          status: RestoreAlbumStatus.invalidSnapshot,
          recordId: recordId,
          detail: 'Recovery snapshot JSON is not an object.',
        );
      }
      snapshot = decoded;
    } catch (e) {
      return RestoreAlbumResult(
        status: RestoreAlbumStatus.invalidSnapshot,
        recordId: recordId,
        detail: 'Corrupt recovery snapshot JSON: $e',
      );
    }

    final kind = snapshot['kind'] as String?;
    if (kind == 'native_album') {
      return _restoreNativeAlbumFromSnapshot(
        record: record,
        ruleId: record.ruleId,
        targetAlbumId: row['target_album_id'] as String?,
        snapshot: snapshot,
        nowMs: effectiveNowMs,
        retentionDays: retentionDays,
      );
    }
    if (kind == 'custom_folder') {
      return _restoreCustomFolderAlbumFromSnapshot(
        record: record,
        ruleId: record.ruleId,
        targetAlbumId: row['target_album_id'] as String?,
        snapshot: snapshot,
        nowMs: effectiveNowMs,
        retentionDays: retentionDays,
      );
    }

    return RestoreAlbumResult(
      status: RestoreAlbumStatus.invalidSnapshot,
      recordId: recordId,
      detail: 'Unknown album recovery snapshot kind: $kind',
    );
  }

  Future<RestoreAlbumResult> _restoreNativeAlbumFromSnapshot({
    required RecoveryRecordRow record,
    required String ruleId,
    required String? targetAlbumId,
    required Map<String, dynamic> snapshot,
    required int nowMs,
    required int retentionDays,
  }) async {
    final albumId = (snapshot['album_id'] as String?) ?? targetAlbumId;
    if (albumId == null || albumId.isEmpty) {
      return RestoreAlbumResult(
        status: RestoreAlbumStatus.invalidSnapshot,
        recordId: record.recordId,
        detail: 'Missing album_id in recovery snapshot.',
      );
    }

    final fileAnchors = (snapshot['file_anchors'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);
    if (fileAnchors.isEmpty) {
      return RestoreAlbumResult(
        status: RestoreAlbumStatus.invalidSnapshot,
        recordId: record.recordId,
        albumId: albumId,
        detail: 'Missing file anchors in native album snapshot.',
      );
    }

    // Verify ALL file anchors exist and are active (never create gray album on
    // missing source — mark recovery record `missing_source` instead!).
    for (final anchor in fileAnchors) {
      final fid = anchor['file_id'] as String?;
      if (fid == null) {
        return _markRecoveryRecordMissingSource(
          recordId: record.recordId,
          albumId: albumId,
          detail: 'Missing file_id in snapshot anchor.',
        );
      }
      final pfRow = await _db.selectSingleOrNullMap(
        'SELECT status, source_uri, file_size_bytes FROM physical_files '
        'WHERE file_id = ?;',
        <Object?>[fid],
      );
      if (pfRow == null || pfRow['status'] != 'active') {
        return _markRecoveryRecordMissingSource(
          recordId: record.recordId,
          albumId: albumId,
          detail: 'Anchored file "$fid" is unavailable '
              '(${pfRow?['status'] ?? 'not_found'}).',
        );
      }
      if (_fileGateway != null) {
        final uri = pfRow['source_uri'] as String;
        final diskInfo = await _fileGateway.inspectFileIdentity(uri);
        if (!diskInfo.exists || diskInfo.errorCode != PlatformErrorCode.none) {
          return _markRecoveryRecordMissingSource(
            recordId: record.recordId,
            albumId: albumId,
            detail: 'Anchored file "$uri" is missing on disk.',
          );
        }
      }
    }

    return _db.runWriteTransaction<RestoreAlbumResult>(
      (tx) async {
        // Re-verify expiry & active rule inside the single write transaction.
        final recRows = await tx.select(
          '''
SELECT rr.status, rr.deleted_at_ms, cr.is_active
FROM recovery_records rr
JOIN correction_rules cr ON cr.rule_id = rr.rule_id
WHERE rr.record_id = ?;''',
          <Object?>[record.recordId],
        );
        if (recRows.isEmpty) {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.expiredOrNotFound,
            recordId: record.recordId,
          );
        }
        final recStatus = recRows.first['status'] as String;
        final deletedAtMs = recRows.first['deleted_at_ms'] as int;
        final ruleActive = ((recRows.first['is_active'] as int?) ?? 0) != 0;
        if (recStatus == 'restored') {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.alreadyRestored,
            recordId: record.recordId,
            albumId: albumId,
          );
        }
        if (nowMs - deletedAtMs >= retentionDays * _kMsPerDay || !ruleActive) {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.expiredOrNotFound,
            recordId: record.recordId,
            detail: 'Recovery record expired or rule already released.',
          );
        }

        // Re-verify all anchored files are still active inside tx.
        for (final anchor in fileAnchors) {
          final fid = anchor['file_id']! as String;
          final pfRows = await tx.select(
            'SELECT status FROM physical_files WHERE file_id = ?;',
            <Object?>[fid],
          );
          if (pfRows.isEmpty || pfRows.first['status'] != 'active') {
            await tx.update(
              "UPDATE recovery_records SET status = 'missing_source' "
              'WHERE record_id = ?;',
              <Object?>[record.recordId],
            );
            tx.markTableChanged('recovery_records');
            return RestoreAlbumResult(
              status: RestoreAlbumStatus.missingSource,
              recordId: record.recordId,
              albumId: albumId,
              detail: 'Anchored file "$fid" became unavailable.',
            );
          }
        }

        // 1. Restore album & tracks index.
        await tx.update(
          "UPDATE albums SET status = 'active', updated_at_ms = ? "
          'WHERE album_id = ?;',
          <Object?>[nowMs, albumId],
        );
        await tx.update(
          "UPDATE tracks SET status = 'active', updated_at_ms = ? "
          "WHERE native_album_id = ? AND status = 'removed_from_library';",
          <Object?>[nowMs, albumId],
        );

        // 2. Restore whole-album favorite ONLY if favorite_rev is unchanged and
        //    slot is still vacant.
        var restoredAlbumFav = false;
        final albumFavSnap =
            snapshot['album_favorite'] as Map<String, dynamic>?;
        if (albumFavSnap != null && albumFavSnap['was_favorited'] == true) {
          final expectedRev =
              albumFavSnap['post_removal_favorite_rev'] as int?;
          final origFavAtMs = albumFavSnap['favorited_at_ms'] as int?;
          final albRow = (await tx.select(
            'SELECT favorite_rev FROM albums WHERE album_id = ?;',
            <Object?>[albumId],
          ))
              .first;
          final curFavRev = albRow['favorite_rev'] as int;
          final existingFav = await tx.select(
            'SELECT 1 FROM album_favorites WHERE album_id = ?;',
            <Object?>[albumId],
          );
          if (expectedRev != null &&
              origFavAtMs != null &&
              curFavRev == expectedRev &&
              existingFav.isEmpty) {
            await tx.insert(
              'INSERT INTO album_favorites(album_id, favorited_at_ms) '
              'VALUES (?, ?);',
              <Object?>[albumId, origFavAtMs],
            );
            await tx.update(
              'UPDATE albums SET favorite_rev = ?, updated_at_ms = ? '
              'WHERE album_id = ?;',
              <Object?>[curFavRev + 1, nowMs, albumId],
            );
            restoredAlbumFav = true;
          }
        }

        // 3. Restore single-track favorites ONLY where favorite_rev is
        //    unchanged and slot is still vacant, preserving original
        //    `added_at_ms` and relative order between surviving anchors!
        final rawTrackFavs =
            (snapshot['track_favorites'] as List<dynamic>? ?? const [])
                .whereType<Map<String, dynamic>>()
                .toList();
        rawTrackFavs.sort((a, b) {
          final ra = (a['relative_index'] as int?) ?? 0;
          final rb = (b['relative_index'] as int?) ?? 0;
          return ra.compareTo(rb);
        });

        final eligibleToRestore = <Map<String, dynamic>>[];
        for (final tf in rawTrackFavs) {
          final tid = tf['track_id'] as String?;
          final expectedRev = tf['post_removal_favorite_rev'] as int?;
          final origAddedAt = tf['added_at_ms'] as int?;
          if (tid == null || expectedRev == null || origAddedAt == null) {
            continue;
          }
          final tRows = await tx.select(
            'SELECT status, favorite_rev FROM tracks WHERE track_id = ?;',
            <Object?>[tid],
          );
          if (tRows.isEmpty || tRows.first['status'] != 'active') continue;
          final curRev = tRows.first['favorite_rev'] as int;
          if (curRev != expectedRev) continue;

          final existingItem = await tx.select(
            'SELECT 1 FROM playlist_items '
            'WHERE playlist_id = ? AND track_id = ?;',
            <Object?>[kSystemFavoritesPlaylistId, tid],
          );
          if (existingItem.isNotEmpty) continue;

          eligibleToRestore.add(tf);
        }

        if (eligibleToRestore.isNotEmpty) {
          await _insertRestoredFavoritesBetweenAnchors(
            tx: tx,
            restorableTracks: eligibleToRestore,
            nowMs: nowMs,
          );
        }

        // 4. Release correction rule & consume recovery record.
        await tx.update(
          'UPDATE correction_rules SET is_active = 0, released_at_ms = ? '
          'WHERE rule_id = ?;',
          <Object?>[nowMs, ruleId],
        );
        await tx.update(
          '''
UPDATE recovery_records
SET status = 'restored',
    restored_at_ms = ?,
    snapshot_json = '{}'
WHERE record_id = ?;''',
          <Object?>[nowMs, record.recordId],
        );

        await _syncAlbumAndTracksSearchDocs(tx, albumId);

        tx.markTablesChanged(
          const <String>[
            'albums',
            'tracks',
            'album_favorites',
            'playlist_items',
            'playlists',
            'correction_rules',
            'recovery_records',
            'search_docs_meta',
          ],
        );

        return RestoreAlbumResult(
          status: RestoreAlbumStatus.restored,
          recordId: record.recordId,
          albumId: albumId,
          restoredAlbumFavorite: restoredAlbumFav,
          restoredTrackFavoriteCount: eligibleToRestore.length,
        );
      },
      fullSync: true,
    );
  }

  /// Inserts restored `sys_favorites` entries in their saved relative order
  /// between surviving neighbor anchors without reordering existing items.
  Future<void> _insertRestoredFavoritesBetweenAnchors({
    required FideluneWriteTx tx,
    required List<Map<String, dynamic>> restorableTracks,
    required int nowMs,
  }) async {
    final currentRows = await tx.select(
      '''
SELECT item_id, track_id, sort_order, added_at_ms
FROM playlist_items
WHERE playlist_id = ?
ORDER BY sort_order ASC, item_id ASC;''',
      const <Object?>[kSystemFavoritesPlaylistId],
    );

    // Working ordered sequence of existing & newly inserted entries.
    final working = <({
      int? existingItemId,
      String trackId,
      int addedAtMs,
      int? newFavoriteRev,
    })>[
      for (final r in currentRows)
        (
          existingItemId: r['item_id']! as int,
          trackId: r['track_id']! as String,
          addedAtMs: r['added_at_ms']! as int,
          newFavoriteRev: null,
        ),
    ];

    var lastInsertedIdx = -1;
    for (final tf in restorableTracks) {
      final tid = tf['track_id']! as String;
      final addedAtMs = tf['added_at_ms']! as int;
      final postRev = tf['post_removal_favorite_rev']! as int;
      final prevAnchor = tf['prev_anchor_track_id'] as String?;
      final nextAnchor = tf['next_anchor_track_id'] as String?;

      final prevIdx = prevAnchor == null
          ? -1
          : working.indexWhere((e) => e.trackId == prevAnchor);
      final nextIdx = nextAnchor == null
          ? -1
          : working.indexWhere((e) => e.trackId == nextAnchor);

      int insertIdx;
      if (prevIdx >= 0 && nextIdx >= 0 && prevIdx < nextIdx) {
        insertIdx = (prevIdx + 1) > (lastInsertedIdx + 1)
            ? (prevIdx + 1)
            : (lastInsertedIdx + 1);
        if (insertIdx > nextIdx) {
          insertIdx = nextIdx;
        }
      } else if (prevIdx >= 0) {
        insertIdx = (prevIdx + 1) > (lastInsertedIdx + 1)
            ? (prevIdx + 1)
            : (lastInsertedIdx + 1);
      } else if (nextIdx >= 0) {
        if (lastInsertedIdx >= 0 && lastInsertedIdx >= nextIdx) {
          insertIdx = lastInsertedIdx + 1;
        } else {
          insertIdx = nextIdx;
        }
      } else {
        insertIdx = working.length;
      }

      if (insertIdx < 0) insertIdx = 0;
      if (insertIdx > working.length) insertIdx = working.length;

      working.insert(
        insertIdx,
        (
          existingItemId: null,
          trackId: tid,
          addedAtMs: addedAtMs,
          newFavoriteRev: postRev + 1,
        ),
      );
      lastInsertedIdx = insertIdx;
    }

    // Write back sparse step-1024 sort orders preserving exact sequence.
    for (var i = 0; i < working.length; i++) {
      final entry = working[i];
      final sortOrder = (i + 1) * _kSparseSortStep;
      if (entry.existingItemId != null) {
        await tx.update(
          'UPDATE playlist_items SET sort_order = ? WHERE item_id = ?;',
          <Object?>[sortOrder, entry.existingItemId],
        );
      } else {
        await tx.insert(
          '''
INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms)
VALUES (?, ?, ?, ?);''',
          <Object?>[
            kSystemFavoritesPlaylistId,
            entry.trackId,
            sortOrder,
            entry.addedAtMs,
          ],
        );
        await tx.update(
          'UPDATE tracks SET favorite_rev = ?, updated_at_ms = ? '
          'WHERE track_id = ?;',
          <Object?>[entry.newFavoriteRev, nowMs, entry.trackId],
        );
      }
    }

    await tx.update(
      'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
      <Object?>[nowMs, kSystemFavoritesPlaylistId],
    );
  }

  Future<RestoreAlbumResult> _restoreCustomFolderAlbumFromSnapshot({
    required RecoveryRecordRow record,
    required String ruleId,
    required String? targetAlbumId,
    required Map<String, dynamic> snapshot,
    required int nowMs,
    required int retentionDays,
  }) async {
    final albumId = (snapshot['album_id'] as String?) ?? targetAlbumId;
    final folderRelPath = snapshot['folder_rel_path'] as String?;
    if (albumId == null ||
        albumId.isEmpty ||
        folderRelPath == null ||
        folderRelPath.isEmpty) {
      return RestoreAlbumResult(
        status: RestoreAlbumStatus.invalidSnapshot,
        recordId: record.recordId,
        detail: 'Missing album_id or folder_rel_path in custom album snapshot.',
      );
    }

    // Verify directory exists (either via active indexed files under the
    // directory or via gateway check when available).
    final hasIndexedDescendant = await _hasAnyIndexedFileInFolder(folderRelPath);
    if (!hasIndexedDescendant && _fileGateway != null) {
      // Check directory presence by trying inspectFileIdentity / folder check.
      final info = await _fileGateway.inspectFileIdentity(folderRelPath);
      // Note: inspectFileIdentity returns invalidPath when target is a folder
      // on LocalSandboxFileGateway, or notFound when absent.
      final folderMissing =
          !info.exists && info.errorCode == PlatformErrorCode.none;
      if (folderMissing) {
        return _markRecoveryRecordMissingSource(
          recordId: record.recordId,
          albumId: albumId,
          detail: 'Custom album folder "$folderRelPath" is missing.',
        );
      }
    } else if (!hasIndexedDescendant && _fileGateway == null) {
      // Check if the album row itself was marked missing_folder.
      final albumRow = await _db.selectSingleOrNullMap(
        'SELECT status FROM albums WHERE album_id = ?;',
        <Object?>[albumId],
      );
      if (albumRow == null) {
        return _markRecoveryRecordMissingSource(
          recordId: record.recordId,
          albumId: albumId,
          detail: 'Custom album definition not found.',
        );
      }
    }

    return _db.runWriteTransaction<RestoreAlbumResult>(
      (tx) async {
        final recRows = await tx.select(
          '''
SELECT rr.status, rr.deleted_at_ms, cr.is_active, cr.rule_type
FROM recovery_records rr
JOIN correction_rules cr ON cr.rule_id = rr.rule_id
WHERE rr.record_id = ?;''',
          <Object?>[record.recordId],
        );
        if (recRows.isEmpty) {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.expiredOrNotFound,
            recordId: record.recordId,
          );
        }
        final recStatus = recRows.first['status'] as String;
        final deletedAtMs = recRows.first['deleted_at_ms'] as int;
        final ruleActive = ((recRows.first['is_active'] as int?) ?? 0) != 0;
        if (recStatus == 'restored') {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.alreadyRestored,
            recordId: record.recordId,
            albumId: albumId,
          );
        }
        if (nowMs - deletedAtMs >= retentionDays * _kMsPerDay || !ruleActive) {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.expiredOrNotFound,
            recordId: record.recordId,
          );
        }

        // Verify no other active custom_folder album occupies the same root.
        final sameRoot = await tx.select(
          '''
SELECT album_id FROM albums
WHERE album_kind = 'custom_folder'
  AND status IN ('active', 'missing_folder')
  AND folder_rel_path = ?
  AND album_id <> ?;''',
          <Object?>[folderRelPath, albumId],
        );
        if (sameRoot.isNotEmpty) {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.sameRootAlreadyActive,
            recordId: record.recordId,
            albumId: albumId,
            detail: 'Another active custom folder album already exists on '
                '"$folderRelPath".',
          );
        }

        // Verify directory identity matches if folder_fs_res_id was captured
        // in the same identity session.
        final albumRows = await tx.select(
          'SELECT * FROM albums WHERE album_id = ?;',
          <Object?>[albumId],
        );
        if (albumRows.isEmpty) {
          return RestoreAlbumResult(
            status: RestoreAlbumStatus.invalidSnapshot,
            recordId: record.recordId,
          );
        }
        final album = AlbumRow.fromMap(albumRows.first);

        await tx.update(
          "UPDATE albums SET status = 'active', updated_at_ms = ? "
          'WHERE album_id = ?;',
          <Object?>[nowMs, albumId],
        );

        // Recursively re-sync `album_links` from current directory contents.
        await _syncCustomFolderAlbumLinks(
          tx: tx,
          albumId: albumId,
          folderRelPath: folderRelPath,
          nowMs: nowMs,
        );

        // Restore whole-album favorite ONLY if `favorite_rev` is unchanged!
        var restoredAlbumFav = false;
        final albumFavSnap =
            snapshot['album_favorite'] as Map<String, dynamic>?;
        if (albumFavSnap != null && albumFavSnap['was_favorited'] == true) {
          final expectedRev =
              albumFavSnap['post_removal_favorite_rev'] as int?;
          final origFavAtMs = albumFavSnap['favorited_at_ms'] as int?;
          final existingFav = await tx.select(
            'SELECT 1 FROM album_favorites WHERE album_id = ?;',
            <Object?>[albumId],
          );
          if (expectedRev != null &&
              origFavAtMs != null &&
              album.favoriteRev == expectedRev &&
              existingFav.isEmpty) {
            await tx.insert(
              'INSERT INTO album_favorites(album_id, favorited_at_ms) '
              'VALUES (?, ?);',
              <Object?>[albumId, origFavAtMs],
            );
            await tx.update(
              'UPDATE albums SET favorite_rev = ?, updated_at_ms = ? '
              'WHERE album_id = ?;',
              <Object?>[album.favoriteRev + 1, nowMs, albumId],
            );
            restoredAlbumFav = true;
          }
        }

        // Release cancel_custom rule & consume recovery record.
        await tx.update(
          'UPDATE correction_rules SET is_active = 0, released_at_ms = ? '
          'WHERE rule_id = ?;',
          <Object?>[nowMs, ruleId],
        );
        await tx.update(
          '''
UPDATE recovery_records
SET status = 'restored',
    restored_at_ms = ?,
    snapshot_json = '{}'
WHERE record_id = ?;''',
          <Object?>[nowMs, record.recordId],
        );

        await _syncAlbumSearchDocOnly(tx, albumId);

        tx.markTablesChanged(
          const <String>[
            'albums',
            'album_links',
            'album_favorites',
            'correction_rules',
            'recovery_records',
            'search_docs_meta',
          ],
        );

        return RestoreAlbumResult(
          status: RestoreAlbumStatus.restored,
          recordId: record.recordId,
          albumId: albumId,
          restoredAlbumFavorite: restoredAlbumFav,
        );
      },
      fullSync: true,
    );
  }

  Future<RestoreAlbumResult> _markRecoveryRecordMissingSource({
    required String recordId,
    required String albumId,
    required String detail,
  }) async {
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.update(
          "UPDATE recovery_records SET status = 'missing_source' "
          'WHERE record_id = ?;',
          <Object?>[recordId],
        );
        tx.markTableChanged('recovery_records');
      },
      fullSync: true,
    );
    return RestoreAlbumResult(
      status: RestoreAlbumStatus.missingSource,
      recordId: recordId,
      albumId: albumId,
      detail: detail,
    );
  }

  // -------------------------------------------------------------------------
  // §5 Custom Folder Albums: Create & Cancel
  // -------------------------------------------------------------------------

  /// Creates a custom folder album anchored at [folderRelPath].
  ///
  /// - Rejects if an active/missing_folder custom album already exists on the
  ///   same root.
  /// - If an unexpired cancelled custom album recovery record exists on the
  ///   same root and [abandonExistingRecovery] is `false`, returns
  ///   [CreateCustomAlbumStatus.rebuildConflict] with a
  ///   [CustomAlbumRebuildConflict] so the user can choose Restore vs
  ///   Abandon+CreateNew!
  /// - When [abandonExistingRecovery] is `true`, releases the old
  ///   `cancel_custom` rule, clears its recovery record, and inserts the new
  ///   UUIDv4 custom album in ONE atomic transaction (§5).
  Future<CreateCustomAlbumResult> createCustomFolderAlbum(
    String folderRelPath, {
    String? customTitle,
    bool abandonExistingRecovery = false,
    int? nowMs,
  }) async {
    final normPath =
        SafePathNormalizer.normalize(folderRelPath, allowRoot: false);
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final retentionDays = await _db.getRecoveryRetentionDays();

    // First purge expired recovery records so expired cancelled definitions
    // never block fresh creation (§5).
    await _db.purgeExpiredRecoveryRecords(
      nowMs: effectiveNowMs,
      retentionDays: retentionDays,
    );

    return _db.runWriteTransaction<CreateCustomAlbumResult>(
      (tx) async {
        // 1. Check active/missing_folder custom album on the same root.
        final activeSameRoot = await tx.select(
          '''
SELECT album_id FROM albums
WHERE album_kind = 'custom_folder'
  AND status IN ('active', 'missing_folder')
  AND folder_rel_path = ?;''',
          <Object?>[normPath],
        );
        if (activeSameRoot.isNotEmpty) {
          return CreateCustomAlbumResult(
            status: CreateCustomAlbumStatus.alreadyActive,
            existingAlbumId: activeSameRoot.first['album_id']! as String,
          );
        }

        // 2. Check unexpired cancelled custom album recovery record on the same
        //    root.
        final pendingCancelled = await tx.select(
          '''
SELECT rr.record_id, rr.rule_id, rr.display_name, rr.deleted_at_ms,
       a.album_id
FROM recovery_records rr
JOIN correction_rules cr ON cr.rule_id = rr.rule_id
JOIN albums a ON a.album_id = cr.target_album_id
WHERE rr.record_type = 'album'
  AND rr.status IN ('recoverable', 'missing_source')
  AND cr.rule_type = 'cancel_custom'
  AND cr.is_active = 1
  AND a.album_kind = 'custom_folder'
  AND a.folder_rel_path = ?
ORDER BY rr.deleted_at_ms DESC
LIMIT 1;''',
          <Object?>[normPath],
        );

        if (pendingCancelled.isNotEmpty) {
          final prev = pendingCancelled.first;
          final recId = prev['record_id']! as String;
          final ruleId = prev['rule_id']! as String;
          final oldAlbumId = prev['album_id']! as String;
          final deletedAtMs = prev['deleted_at_ms']! as int;
          final retentionMs = retentionDays * _kMsPerDay;
          final remainingMs = (effectiveNowMs - deletedAtMs) >= retentionMs
              ? 0
              : retentionMs - (effectiveNowMs - deletedAtMs);
          final remainingDays = remainingMs <= 0
              ? 0
              : ((remainingMs + _kMsPerDay - 1) ~/ _kMsPerDay);

          if (!abandonExistingRecovery) {
            return CreateCustomAlbumResult(
              status: CreateCustomAlbumStatus.rebuildConflict,
              rebuildConflict: CustomAlbumRebuildConflict(
                recoveryRecordId: recId,
                cancelledAlbumId: oldAlbumId,
                folderRelPath: normPath,
                displayName: (prev['display_name'] as String?) ??
                    SafePathNormalizer.fileName(normPath),
                deletedAtMs: deletedAtMs,
                remainingDays: remainingDays,
              ),
            );
          }

          // Abandon old cancelled record & release cancel_custom rule in the
          // SAME transaction as creating the new UUID custom album (§5).
          await tx.update(
            'UPDATE correction_rules SET is_active = 0, released_at_ms = ? '
            'WHERE rule_id = ?;',
            <Object?>[effectiveNowMs, ruleId],
          );
          await tx.update(
            'DELETE FROM recovery_records WHERE record_id = ?;',
            <Object?>[recId],
          );
          tx.markTablesChanged(
            const <String>['correction_rules', 'recovery_records'],
          );
        }

        // 3. Create brand-new custom folder album with new UUIDv4 & NO old
        //    whole-album star.
        final newAlbumId = _uuid.v4();
        final originKey = OriginKeyBuilder.customFolder(normPath);
        final defaultTitle = SafePathNormalizer.fileName(normPath);
        final title = (customTitle != null && customTitle.trim().isNotEmpty)
            ? customTitle.trim()
            : defaultTitle;

        await tx.insert(
          '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, artist_display, status, added_at_ms, updated_at_ms
)
VALUES (?, 'local', 'custom_folder', ?, ?, ?, ?, '', 'active', ?, ?);''',
          <Object?>[
            newAlbumId,
            originKey,
            normPath,
            title,
            title,
            effectiveNowMs,
            effectiveNowMs,
          ],
        );

        final linkedCount = await _syncCustomFolderAlbumLinks(
          tx: tx,
          albumId: newAlbumId,
          folderRelPath: normPath,
          nowMs: effectiveNowMs,
        );

        await _syncAlbumSearchDocOnly(tx, newAlbumId);

        final createdRow = (await tx.select(
          'SELECT * FROM albums WHERE album_id = ?;',
          <Object?>[newAlbumId],
        ))
            .first;

        tx.markTablesChanged(
          const <String>['albums', 'album_links', 'search_docs_meta'],
        );

        return CreateCustomAlbumResult(
          status: CreateCustomAlbumStatus.created,
          album: AlbumRow.fromMap(createdRow),
          linkedTrackCount: linkedCount,
        );
      },
      fullSync: true,
    );
  }

  /// Cancels ONLY this custom folder album definition and its own whole-album
  /// star. Leaves `tracks`, single-track stars, parent/child custom albums,
  /// native albums, playlists, history, playback, and physical files completely
  /// untouched (§5).
  Future<CancelCustomAlbumResult> cancelCustomFolderAlbum(
    String albumId, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<CancelCustomAlbumResult>(
      (tx) async {
        final albumRows = await tx.select(
          'SELECT * FROM albums WHERE album_id = ?;',
          <Object?>[albumId],
        );
        if (albumRows.isEmpty) {
          throw StateError('Custom folder album not found: $albumId');
        }
        final album = AlbumRow.fromMap(albumRows.first);
        if (!album.isCustomFolder) {
          throw StateError(
            'cancelCustomFolderAlbum only supports custom_folder albums '
            '(got ${album.albumKind} for $albumId).',
          );
        }
        if (album.status != 'active' && album.status != 'missing_folder') {
          throw StateError(
            'Custom folder album "$albumId" is not active/missing_folder '
            '(status=${album.status}).',
          );
        }

        // Snapshot own whole-album star ONLY, revoke it, and bump favorite_rev.
        final favRows = await tx.select(
          'SELECT favorited_at_ms FROM album_favorites WHERE album_id = ?;',
          <Object?>[albumId],
        );
        final hadAlbumFav = favRows.isNotEmpty;
        final origFavAtMs =
            hadAlbumFav ? favRows.first['favorited_at_ms'] as int : null;
        final postFavRev = album.favoriteRev + 1;

        if (hadAlbumFav) {
          await tx.update(
            'DELETE FROM album_favorites WHERE album_id = ?;',
            <Object?>[albumId],
          );
        }

        await tx.update(
          "UPDATE albums SET status = 'cancelled_custom', favorite_rev = ?, "
          'updated_at_ms = ? WHERE album_id = ?;',
          <Object?>[postFavRev, effectiveNowMs, albumId],
        );

        // Clear ONLY this custom album's album_links!
        await tx.update(
          'DELETE FROM album_links WHERE album_id = ?;',
          <Object?>[albumId],
        );

        await tx.update(
          "DELETE FROM search_docs_meta WHERE entity_type = 'album' "
          'AND entity_id = ?;',
          <Object?>[albumId],
        );

        final ruleId = _uuid.v4();
        final recordId = _uuid.v4();
        await tx.insert(
          '''
INSERT INTO correction_rules(
  rule_id, rule_type, target_album_id, target_origin_key, is_active,
  created_at_ms
)
VALUES (?, 'cancel_custom', ?, ?, 1, ?);''',
          <Object?>[ruleId, albumId, album.originKey, effectiveNowMs],
        );

        final snapshotJson = jsonEncode(<String, Object?>{
          'version': _kSnapshotVersion,
          'kind': 'custom_folder',
          'album_id': albumId,
          'origin_key': album.originKey,
          'folder_rel_path': album.folderRelPath,
          'folder_fs_res_id': album.folderFsResId,
          'folder_session': album.folderSession,
          'folder_volume_key': album.folderVolumeKey,
          'album_favorite': <String, Object?>{
            'was_favorited': hadAlbumFav,
            'favorited_at_ms': origFavAtMs,
            'post_removal_favorite_rev': postFavRev,
          },
        });

        await tx.insert(
          '''
INSERT INTO recovery_records(
  record_id, record_type, rule_id, display_name, display_name_norm,
  reason_code, snapshot_json, status, deleted_at_ms
)
VALUES (?, 'album', ?, ?, ?, 'cancel_custom', ?, 'recoverable', ?);''',
          <Object?>[
            recordId,
            ruleId,
            album.titleDisplay,
            normalizeName(album.titleDisplay),
            snapshotJson,
            effectiveNowMs,
          ],
        );

        tx.markTablesChanged(
          const <String>[
            'albums',
            'album_links',
            'album_favorites',
            'correction_rules',
            'recovery_records',
            'search_docs_meta',
          ],
        );

        return CancelCustomAlbumResult(
          albumId: albumId,
          ruleId: ruleId,
          recordId: recordId,
          hadAlbumFavorite: hadAlbumFav,
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Internal helpers
  // -------------------------------------------------------------------------

  Future<bool> _hasAnyIndexedFileInFolder(String folderRelPath) async {
    final rows = await _db.selectMaps(
      '''
SELECT 1 FROM physical_files
WHERE source_type = 'local'
  AND status IN ('active', 'corrupt_unreadable')
  AND source_uri >= ? || '/'
  AND source_uri < ? || '0'
LIMIT 1;''',
      <Object?>[folderRelPath, folderRelPath],
    );
    return rows.isNotEmpty;
  }

  Future<int> _syncCustomFolderAlbumLinks({
    required FideluneWriteTx tx,
    required String albumId,
    required String folderRelPath,
    required int nowMs,
  }) async {
    await tx.update(
      'DELETE FROM album_links WHERE album_id = ?;',
      <Object?>[albumId],
    );

    final trackRows = await tx.select(
      '''
SELECT t.track_id, t.audio_badge, t.artwork_sha256, pf.artwork_sha256 AS pf_art
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status <> 'deleted_physical'
  AND pf.source_uri >= ? || '/'
  AND pf.source_uri < ? || '0'
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;''',
      <Object?>[folderRelPath, folderRelPath],
    );

    String? coverSha;
    final badges = <String>[];
    for (final r in trackRows) {
      final tid = r['track_id']! as String;
      final badge = (r['audio_badge'] as String?) ?? 'none';
      badges.add(badge);
      coverSha ??=
          (r['artwork_sha256'] as String?) ?? (r['pf_art'] as String?);
      await tx.insert(
        'INSERT OR IGNORE INTO album_links(album_id, track_id, added_at_ms) '
        'VALUES (?, ?, ?);',
        <Object?>[albumId, tid, nowMs],
      );
    }

    final badgeFlags = AudioBadgeClassifier.aggregateAlbumBadgeFlags(badges);
    await tx.update(
      'UPDATE albums SET badge_flags = ?, cover_artwork_sha256 = ?, '
      'updated_at_ms = ? WHERE album_id = ?;',
      <Object?>[badgeFlags, coverSha, nowMs, albumId],
    );

    return trackRows.length;
  }

  Future<RecoveryExpiryResult> _purgeExpiredInsideTx(
    FideluneWriteTx tx, {
    required int nowMs,
    required int retentionDays,
  }) async {
    final released = await tx.update(
      '''
UPDATE correction_rules SET is_active = 0, released_at_ms = ?
WHERE rule_type = 'cancel_custom' AND is_active = 1 AND rule_id IN (
  SELECT rule_id FROM recovery_records
  WHERE status IN ('recoverable', 'missing_source')
    AND ? - deleted_at_ms >= ? * $_kMsPerDay
);''',
      <Object?>[nowMs, nowMs, retentionDays],
    );

    final deleted = await tx.update(
      '''
DELETE FROM recovery_records
WHERE status IN ('recoverable', 'missing_source')
  AND ? - deleted_at_ms >= ? * $_kMsPerDay;''',
      <Object?>[nowMs, retentionDays],
    );

    if (released > 0) {
      tx.markTableChanged('correction_rules');
    }
    if (deleted > 0) {
      tx.markTableChanged('recovery_records');
    }

    return RecoveryExpiryResult(
      releasedCancelCustomRules: released,
      deletedRecoveryRecords: deleted,
    );
  }

  Future<void> _syncAlbumSearchDocOnly(
    FideluneWriteTx tx,
    String albumId,
  ) async {
    final rows = await tx.select(
      'SELECT source_type, title_display, artist_display, status '
      'FROM albums WHERE album_id = ?;',
      <Object?>[albumId],
    );
    if (rows.isEmpty) return;
    final row = rows.first;
    final status = row['status'] as String;
    if (status != 'active' && status != 'missing_folder') {
      await tx.update(
        "DELETE FROM search_docs_meta WHERE entity_type = 'album' "
        'AND entity_id = ?;',
        <Object?>[albumId],
      );
      return;
    }
    await tx.execute(
      '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
)
VALUES ('album', ?, ?, ?, ?, '')
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  source_type = excluded.source_type,
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm;''',
      <Object?>[
        albumId,
        (row['source_type'] as String?) ?? 'local',
        normalizeName((row['title_display'] as String?) ?? ''),
        normalizeName((row['artist_display'] as String?) ?? ''),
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
SELECT t.track_id, t.title_raw, t.artist_raw, t.album_raw, a.source_type
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.native_album_id = ? AND t.status = 'active';''',
      <Object?>[albumId],
    );
    for (final r in trackRows) {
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
          r['track_id'],
          (r['source_type'] as String?) ?? 'local',
          normalizeName((r['title_raw'] as String?) ?? ''),
          normalizeName((r['artist_raw'] as String?) ?? ''),
          normalizeName((r['album_raw'] as String?) ?? ''),
        ],
      );
    }
  }
}

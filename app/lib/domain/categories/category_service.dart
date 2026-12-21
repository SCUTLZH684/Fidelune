import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:uuid/uuid.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../identity/path_and_identity.dart';

const Uuid _uuid = Uuid();
const int _kMsPerDay = 86400000;
const int _kSnapshotVersion = 1;

/// Valid `categories.dimension` wire values (`DATA_AND_MODULE_DESIGN.md` §7).
abstract final class CategoryDimensions {
  static const String personGroup = 'person_group';
  static const String genre = 'genre';

  static const Set<String> all = <String>{personGroup, genre};

  static bool isValid(String dimension) => all.contains(dimension);

  static String searchEntityTypeFor(String dimension) {
    return dimension == genre ? 'category_genre' : 'category_person';
  }
}

/// Thrown when category input fails validation (empty name, invalid dimension,
/// etc.).
@immutable
class CategoryValidationException implements Exception {
  const CategoryValidationException(this.message);

  final String message;

  @override
  String toString() => 'CategoryValidationException: $message';
}

/// Thrown when creating a category collides with an active category of the same
/// `(dimension, name_norm)`.
@immutable
class CategoryNameConflictException implements Exception {
  const CategoryNameConflictException({
    required this.dimension,
    required this.nameDisplay,
    required this.nameNorm,
    required this.existingCategoryId,
  });

  final String dimension;
  final String nameDisplay;
  final String nameNorm;
  final String existingCategoryId;

  @override
  String toString() =>
      'CategoryNameConflictException: Active category "$nameDisplay" '
      '(norm="$nameNorm") already exists in dimension "$dimension" '
      '(id=$existingCategoryId).';
}

/// Thrown when an audit-09 batch commit detects that target tracks, target
/// playlists, active categories, or prior memberships drifted since preview.
@immutable
class TargetDriftException implements Exception {
  const TargetDriftException(
    this.message, {
    this.missingOrInactiveTrackIds = const <String>[],
    this.driftedEntityIds = const <String>[],
  });

  final String message;
  final List<String> missingOrInactiveTrackIds;
  final List<String> driftedEntityIds;

  @override
  String toString() => 'TargetDriftException: $message';
}

/// Active category summary with album/track counts and representative cover
/// artwork SHA-256 (`DATA_AND_MODULE_DESIGN.md` §5, `V1_PRODUCT_RULES.md` M2.2).
@immutable
class CategorySummary {
  const CategorySummary({
    required this.category,
    required this.albumCount,
    required this.trackCount,
    this.representativeCoverSha256,
  });

  final CategoryRow category;
  final int albumCount;
  final int trackCount;
  final String? representativeCoverSha256;

  String get categoryId => category.categoryId;
  String get dimension => category.dimension;
  String get nameDisplay => category.nameDisplay;
  String get nameNorm => category.nameNorm;
  String? get roleHint => category.roleHint;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CategorySummary &&
            category == other.category &&
            albumCount == other.albumCount &&
            trackCount == other.trackCount &&
            representativeCoverSha256 == other.representativeCoverSha256;
  }

  @override
  int get hashCode => Object.hash(
        category,
        albumCount,
        trackCount,
        representativeCoverSha256,
      );
}

/// Result of suppressing an active category into dual-track correction +
/// timed recovery (`DATA_AND_MODULE_DESIGN.md` §5).
@immutable
class SuppressCategoryResult {
  const SuppressCategoryResult({
    required this.categoryId,
    required this.ruleId,
    required this.recordId,
    required this.frozenTrackCount,
  });

  final String categoryId;
  final String ruleId;
  final String recordId;
  final int frozenTrackCount;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SuppressCategoryResult &&
            categoryId == other.categoryId &&
            ruleId == other.ruleId &&
            recordId == other.recordId &&
            frozenTrackCount == other.frozenTrackCount;
  }

  @override
  int get hashCode =>
      Object.hash(categoryId, ruleId, recordId, frozenTrackCount);
}

/// Dimension-scoped name conflict surfaced when restoring a suppressed
/// category whose normalized name collides with an active category.
@immutable
class CategoryRestoreConflict {
  const CategoryRestoreConflict({
    required this.recordId,
    required this.categoryId,
    required this.dimension,
    required this.requestedName,
    required this.requestedNameNorm,
    required this.conflictingCategoryId,
    required this.conflictingNameDisplay,
  });

  final String recordId;
  final String categoryId;
  final String dimension;
  final String requestedName;
  final String requestedNameNorm;
  final String conflictingCategoryId;
  final String conflictingNameDisplay;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CategoryRestoreConflict &&
            recordId == other.recordId &&
            categoryId == other.categoryId &&
            dimension == other.dimension &&
            requestedName == other.requestedName &&
            requestedNameNorm == other.requestedNameNorm &&
            conflictingCategoryId == other.conflictingCategoryId &&
            conflictingNameDisplay == other.conflictingNameDisplay;
  }

  @override
  int get hashCode => Object.hash(
        recordId,
        categoryId,
        dimension,
        requestedName,
        requestedNameNorm,
        conflictingCategoryId,
        conflictingNameDisplay,
      );
}

enum RestoreCategoryStatus {
  restored,
  alreadyRestored,
  expiredOrNotFound,
  nameConflict,
  invalidSnapshot,
}

@immutable
class RestoreCategoryResult {
  const RestoreCategoryResult({
    required this.status,
    required this.recordId,
    this.categoryId,
    this.restoredCategory,
    this.restoredTrackCount = 0,
    this.skippedTrackCount = 0,
    this.conflict,
    this.detail,
  });

  final RestoreCategoryStatus status;
  final String recordId;
  final String? categoryId;
  final CategoryRow? restoredCategory;
  final int restoredTrackCount;
  final int skippedTrackCount;
  final CategoryRestoreConflict? conflict;
  final String? detail;

  bool get isSuccess =>
      status == RestoreCategoryStatus.restored ||
      status == RestoreCategoryStatus.alreadyRestored;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is RestoreCategoryResult &&
            status == other.status &&
            recordId == other.recordId &&
            categoryId == other.categoryId &&
            restoredCategory == other.restoredCategory &&
            restoredTrackCount == other.restoredTrackCount &&
            skippedTrackCount == other.skippedTrackCount &&
            conflict == other.conflict &&
            detail == other.detail;
  }

  @override
  int get hashCode => Object.hash(
        status,
        recordId,
        categoryId,
        restoredCategory,
        restoredTrackCount,
        skippedTrackCount,
        conflict,
        detail,
      );
}

@immutable
class AcceptFolderSuggestionResult {
  const AcceptFolderSuggestionResult({
    required this.suggestionId,
    required this.category,
    required this.createdNewCategory,
    required this.attachedTrackCount,
  });

  final String suggestionId;
  final CategoryRow category;
  final bool createdNewCategory;
  final int attachedTrackCount;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is AcceptFolderSuggestionResult &&
            suggestionId == other.suggestionId &&
            category == other.category &&
            createdNewCategory == other.createdNewCategory &&
            attachedTrackCount == other.attachedTrackCount;
  }

  @override
  int get hashCode => Object.hash(
        suggestionId,
        category,
        createdNewCategory,
        attachedTrackCount,
      );
}

/// 3-state membership summary for a category across a frozen target track set
/// (audit 09).
enum BatchCategoryState {
  all,
  partial,
  none,
}

/// User intent for a single category inside the batch 3-state editor.
enum BatchCategoryAction {
  add,
  remove,
  keep,
}

/// Per-category frozen membership snapshot in [BatchCategoryEditPlan].
@immutable
class BatchCategoryEntry {
  const BatchCategoryEntry({
    required this.category,
    required this.state,
    required this.assignedTrackIds,
    required this.totalTargetCount,
  });

  final CategoryRow category;
  final BatchCategoryState state;
  final Set<String> assignedTrackIds;
  final int totalTargetCount;

  String get categoryId => category.categoryId;
  int get matchedTrackCount => assignedTrackIds.length;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is BatchCategoryEntry &&
            category == other.category &&
            state == other.state &&
            const SetEquality<String>().equals(
              assignedTrackIds,
              other.assignedTrackIds,
            ) &&
            totalTargetCount == other.totalTargetCount;
  }

  @override
  int get hashCode => Object.hash(
        category,
        state,
        const SetEquality<String>().hash(assignedTrackIds),
        totalTargetCount,
      );
}

/// Frozen preview plan returned by [CategoryService.prepareBatchCategoryEdit]
/// and verified atomically in [CategoryService.commitBatchCategoryEdit].
@immutable
class BatchCategoryEditPlan {
  const BatchCategoryEditPlan({
    required this.targetTrackIds,
    required this.droppedInputTrackIds,
    required this.entries,
  });

  /// Deduped, order-preserved valid active target `track_id`s frozen at
  /// prepare time.
  final List<String> targetTrackIds;

  /// Any input track IDs that were missing or inactive when preparing.
  final List<String> droppedInputTrackIds;

  /// 3-state membership summary for every active category.
  final List<BatchCategoryEntry> entries;

  bool get isEmpty => targetTrackIds.isEmpty;

  Map<String, BatchCategoryState> get stateByCategoryId =>
      Map<String, BatchCategoryState>.unmodifiable(<String, BatchCategoryState>{
        for (final entry in entries) entry.categoryId: entry.state,
      });

  BatchCategoryEntry? entryFor(String categoryId) {
    for (final entry in entries) {
      if (entry.categoryId == categoryId) return entry;
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is BatchCategoryEditPlan &&
            const ListEquality<String>().equals(
              targetTrackIds,
              other.targetTrackIds,
            ) &&
            const ListEquality<String>().equals(
              droppedInputTrackIds,
              other.droppedInputTrackIds,
            ) &&
            const ListEquality<BatchCategoryEntry>().equals(
              entries,
              other.entries,
            );
  }

  @override
  int get hashCode => Object.hash(
        const ListEquality<String>().hash(targetTrackIds),
        const ListEquality<String>().hash(droppedInputTrackIds),
        const ListEquality<BatchCategoryEntry>().hash(entries),
      );
}

@immutable
class BatchCategoryCommitResult {
  const BatchCategoryCommitResult({
    required this.targetTrackCount,
    required this.addedLinksCount,
    required this.removedLinksCount,
    required this.updatedCategoryIds,
  });

  final int targetTrackCount;
  final int addedLinksCount;
  final int removedLinksCount;
  final Set<String> updatedCategoryIds;

  int get totalChangesWritten => addedLinksCount + removedLinksCount;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is BatchCategoryCommitResult &&
            targetTrackCount == other.targetTrackCount &&
            addedLinksCount == other.addedLinksCount &&
            removedLinksCount == other.removedLinksCount &&
            const SetEquality<String>().equals(
              updatedCategoryIds,
              other.updatedCategoryIds,
            );
  }

  @override
  int get hashCode => Object.hash(
        targetTrackCount,
        addedLinksCount,
        removedLinksCount,
        const SetEquality<String>().hash(updatedCategoryIds),
      );
}

/// Multi-dimension category, folder suggestion, category correction/recovery,
/// and audit-09 3-state batch editor service (`DATA_AND_MODULE_DESIGN.md` §5,
/// `V1_PRODUCT_RULES.md` M2.2).
class CategoryService {
  CategoryService(this._db);

  final FideluneDatabase _db;

  static const Set<String> _categoryWatchTables = <String>{
    'categories',
    'track_categories',
    'tracks',
    'albums',
    'album_links',
    'physical_files',
  };

  static const String _kTrackJoinColumnsSql = '''
    t.track_id            AS t_track_id,
    t.file_id             AS t_file_id,
    t.native_album_id     AS t_native_album_id,
    t.is_cue_track        AS t_is_cue_track,
    t.cue_track_no        AS t_cue_track_no,
    t.start_frame         AS t_start_frame,
    t.end_frame           AS t_end_frame,
    t.pregap_start_frame  AS t_pregap_start_frame,
    t.title_raw           AS t_title_raw,
    t.artist_raw          AS t_artist_raw,
    t.album_raw           AS t_album_raw,
    t.album_artist_raw    AS t_album_artist_raw,
    t.composer_raw        AS t_composer_raw,
    t.genre_raw           AS t_genre_raw,
    t.year                AS t_year,
    t.disc_number         AS t_disc_number,
    t.disc_total          AS t_disc_total,
    t.track_number        AS t_track_number,
    t.track_total         AS t_track_total,
    t.duration_ms         AS t_duration_ms,
    t.audio_badge         AS t_audio_badge,
    t.artwork_sha256      AS t_artwork_sha256,
    t.has_embedded_lyrics AS t_has_embedded_lyrics,
    t.raw_tags_json       AS t_raw_tags_json,
    t.favorite_rev        AS t_favorite_rev,
    t.has_ever_played     AS t_has_ever_played,
    t.has_completed_80pct AS t_has_completed_80pct,
    t.play_count          AS t_play_count,
    t.first_played_at_ms  AS t_first_played_at_ms,
    t.last_played_at_ms   AS t_last_played_at_ms,
    t.status              AS t_status,
    t.added_at_ms         AS t_added_at_ms,
    t.updated_at_ms       AS t_updated_at_ms,
    pf.file_id            AS pf_file_id,
    pf.source_type        AS pf_source_type,
    pf.source_uri         AS pf_source_uri,
    pf.path_spelling      AS pf_path_spelling,
    pf.file_size_bytes    AS pf_file_size_bytes,
    pf.mtime_ns           AS pf_mtime_ns,
    pf.revision           AS pf_revision,
    pf.volume_key         AS pf_volume_key,
    pf.identity_session   AS pf_identity_session,
    pf.fs_resource_id     AS pf_fs_resource_id,
    pf.document_id        AS pf_document_id,
    pf.generation_id      AS pf_generation_id,
    pf.file_protection    AS pf_file_protection,
    pf.codec              AS pf_codec,
    pf.is_lossless        AS pf_is_lossless,
    pf.is_dsd             AS pf_is_dsd,
    pf.sample_rate        AS pf_sample_rate,
    pf.bit_depth          AS pf_bit_depth,
    pf.channels           AS pf_channels,
    pf.bitrate_kbps       AS pf_bitrate_kbps,
    pf.total_pcm_frames   AS pf_total_pcm_frames,
    pf.duration_ms        AS pf_duration_ms,
    pf.quick_hash_algo    AS pf_quick_hash_algo,
    pf.quick_content_hash AS pf_quick_content_hash,
    pf.full_content_hash  AS pf_full_content_hash,
    pf.audio_digest_v1    AS pf_audio_digest_v1,
    pf.artwork_sha256     AS pf_artwork_sha256,
    pf.is_cue_image       AS pf_is_cue_image,
    pf.cue_relative_path  AS pf_cue_relative_path,
    pf.cue_sha256         AS pf_cue_sha256,
    pf.cue_size_bytes     AS pf_cue_size_bytes,
    pf.cue_mtime_ns       AS pf_cue_mtime_ns,
    pf.status             AS pf_status,
    pf.created_at_ms      AS pf_created_at_ms,
    pf.updated_at_ms      AS pf_updated_at_ms
  ''';

  // -------------------------------------------------------------------------
  // Listing Active Categories & Matching Albums / Tracks (NO favorite filter!)
  // -------------------------------------------------------------------------

  /// Lists active categories for [dimension] (`'person_group'` or `'genre'`)
  /// along with active album count, active track count, and deterministic
  /// representative cover artwork SHA-256.
  Future<List<CategorySummary>> listCategoriesByDimension(
    String dimension, {
    String query = '',
  }) async {
    _validateDimension(dimension);
    final args = <Object?>[dimension];
    final sql = StringBuffer('''
SELECT c.*,
       (
         SELECT COUNT(DISTINCT a.album_id)
         FROM track_categories tc
         JOIN tracks t ON t.track_id = tc.track_id AND t.status = 'active'
         JOIN albums na ON na.album_id = t.native_album_id AND na.status = 'active'
         JOIN album_tracks m ON m.track_id = t.track_id
         JOIN albums a ON a.album_id = m.album_id AND a.status = 'active'
         WHERE tc.category_id = c.category_id
           AND tc.is_excluded = 0
       ) AS album_count,
       (
         SELECT COUNT(DISTINCT t.track_id)
         FROM track_categories tc
         JOIN tracks t ON t.track_id = tc.track_id AND t.status = 'active'
         JOIN albums na ON na.album_id = t.native_album_id AND na.status = 'active'
         WHERE tc.category_id = c.category_id
           AND tc.is_excluded = 0
       ) AS track_count,
       (
         SELECT COALESCE(
                  NULLIF(t_cov.artwork_sha256, ''),
                  NULLIF(pf_cov.artwork_sha256, ''),
                  NULLIF(a_cov.cover_artwork_sha256, '')
                )
         FROM track_categories tc_cov
         JOIN tracks t_cov
           ON t_cov.track_id = tc_cov.track_id
          AND t_cov.status = 'active'
         JOIN physical_files pf_cov ON pf_cov.file_id = t_cov.file_id
         JOIN albums a_cov
           ON a_cov.album_id = t_cov.native_album_id
          AND a_cov.status = 'active'
         WHERE tc_cov.category_id = c.category_id
           AND tc_cov.is_excluded = 0
           AND COALESCE(
                 NULLIF(t_cov.artwork_sha256, ''),
                 NULLIF(pf_cov.artwork_sha256, ''),
                 NULLIF(a_cov.cover_artwork_sha256, '')
               ) IS NOT NULL
         ORDER BY a_cov.added_at_ms DESC,
                  t_cov.disc_number ASC,
                  t_cov.track_number ASC,
                  t_cov.track_id ASC
         LIMIT 1
       ) AS representative_cover_sha256
FROM categories c
WHERE c.dimension = ?
  AND c.status = 'active'
''');

    final normQuery = normalizeName(query);
    if (normQuery.isNotEmpty) {
      final likePattern = '%${escapeLikePattern(normQuery)}%';
      sql.write(
        " AND (c.name_norm LIKE ? ESCAPE '!' "
        "OR LOWER(COALESCE(c.role_hint, '')) LIKE ? ESCAPE '!')",
      );
      args.addAll(<Object?>[likePattern, likePattern]);
    }

    sql.write(' ORDER BY c.name_display COLLATE NOCASE ASC, c.category_id ASC;');

    final rows = await _db.selectMaps(sql.toString(), args);
    return List<CategorySummary>.unmodifiable(
      rows.map(
        (r) => CategorySummary(
          category: CategoryRow.fromMap(r),
          albumCount: (r['album_count'] as int?) ?? 0,
          trackCount: (r['track_count'] as int?) ?? 0,
          representativeCoverSha256: r['representative_cover_sha256'] as String?,
        ),
      ),
    );
  }

  /// Reactive stream of active categories for [dimension].
  Stream<List<CategorySummary>> watchCategoriesByDimension(
    String dimension, {
    String query = '',
  }) {
    _validateDimension(dimension);
    return _db.watchTables<List<CategorySummary>>(
      _categoryWatchTables,
      () => listCategoriesByDimension(dimension, query: query),
    );
  }

  /// Lists active albums containing at least 1 active, non-excluded track
  /// matching active [categoryId].
  ///
  /// Strictly obeys `V1_PRODUCT_RULES.md` M2.2 (B3-4): NEVER applies a
  /// favorite filter!
  Future<List<AlbumSummary>> getCategoryAlbums(String categoryId) async {
    final rows = await _db.selectMaps(
      '''
SELECT a.*,
       EXISTS(
         SELECT 1 FROM album_favorites af WHERE af.album_id = a.album_id
       ) AS is_album_favorited,
       (
         SELECT COUNT(*)
         FROM album_tracks m2
         JOIN tracks t2 ON t2.track_id = m2.track_id AND t2.status = 'active'
         JOIN playlist_items p2
           ON p2.track_id = t2.track_id
          AND p2.playlist_id = '$kSystemFavoritesPlaylistId'
         WHERE m2.album_id = a.album_id
       ) AS favorited_track_count,
       (
         SELECT COUNT(*)
         FROM album_tracks m3
         JOIN tracks t3 ON t3.track_id = m3.track_id AND t3.status = 'active'
         WHERE m3.album_id = a.album_id
       ) AS active_track_count,
       (
         SELECT COALESCE(SUM(t4.duration_ms), 0)
         FROM album_tracks m4
         JOIN tracks t4 ON t4.track_id = m4.track_id AND t4.status = 'active'
         WHERE m4.album_id = a.album_id
       ) AS total_duration_ms
FROM albums a
WHERE a.status = 'active'
  AND EXISTS (
    SELECT 1
    FROM album_tracks m
    JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
    JOIN albums na ON na.album_id = t.native_album_id AND na.status = 'active'
    JOIN track_categories tc
      ON tc.track_id = t.track_id
     AND tc.category_id = ?
     AND tc.is_excluded = 0
    JOIN categories c
      ON c.category_id = tc.category_id
     AND c.status = 'active'
    WHERE m.album_id = a.album_id
  )
ORDER BY a.added_at_ms DESC, a.album_id ASC;''',
      <Object?>[categoryId],
    );
    return List<AlbumSummary>.unmodifiable(rows.map(AlbumSummary.fromMap));
  }

  /// Reactive stream of matching albums for [categoryId].
  Stream<List<AlbumSummary>> watchCategoryAlbums(String categoryId) {
    return _db.watchTables<List<AlbumSummary>>(
      <String>{..._categoryWatchTables, 'album_favorites', 'playlist_items'},
      () => getCategoryAlbums(categoryId),
    );
  }

  /// Lists all active, non-excluded tracks matching active [categoryId].
  ///
  /// Strictly obeys `V1_PRODUCT_RULES.md` M2.2 (B3-4): NEVER applies a
  /// favorite filter!
  Future<List<TrackWithFile>> getCategoryTracks(String categoryId) async {
    final rows = await _db.selectMaps(
      '''
SELECT $_kTrackJoinColumnsSql,
       na.title_display AS native_album_title,
       na.status        AS native_album_status,
       EXISTS(
         SELECT 1 FROM playlist_items pi
         WHERE pi.playlist_id = '$kSystemFavoritesPlaylistId'
           AND pi.track_id = t.track_id
       ) AS is_favorited
FROM track_categories tc
JOIN categories c
  ON c.category_id = tc.category_id
 AND c.status = 'active'
JOIN tracks t
  ON t.track_id = tc.track_id
 AND t.status = 'active'
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na
  ON na.album_id = t.native_album_id
 AND na.status = 'active'
WHERE tc.category_id = ?
  AND tc.is_excluded = 0
ORDER BY na.added_at_ms DESC,
         na.album_id ASC,
         t.disc_number ASC,
         t.track_number ASC,
         t.track_id ASC;''',
      <Object?>[categoryId],
    );
    return List<TrackWithFile>.unmodifiable(
      rows.map(
        (row) => TrackWithFile(
          track: TrackRow.fromMap(row, prefix: 't_'),
          file: PhysicalFileRow.fromMap(row, prefix: 'pf_'),
          nativeAlbumTitle: row['native_album_title'] as String?,
          nativeAlbumStatus: row['native_album_status'] as String?,
          isFavorited: ((row['is_favorited'] as int?) ?? 0) != 0,
        ),
      ),
    );
  }

  /// Reactive stream of matching tracks for [categoryId].
  Stream<List<TrackWithFile>> watchCategoryTracks(String categoryId) {
    return _db.watchTables<List<TrackWithFile>>(
      <String>{..._categoryWatchTables, 'playlist_items'},
      () => getCategoryTracks(categoryId),
    );
  }

  // -------------------------------------------------------------------------
  // Manual Category Creation, Suppression & Timed Recovery
  // -------------------------------------------------------------------------

  /// Creates a manual active category in [dimension] (`'person_group'` or
  /// `'genre'`), validating non-empty & unique `(dimension, name_norm)` among
  /// active categories and syncing `search_docs_meta`.
  Future<CategoryRow> createManualCategory(
    String dimension,
    String name, {
    String? roleHint,
    int? nowMs,
  }) async {
    _validateDimension(dimension);
    final displayName = name.trim();
    final nameNorm = normalizeName(displayName);
    if (nameNorm.isEmpty) {
      throw const CategoryValidationException(
        'Category name must not be empty.',
      );
    }

    final trimmedRole = roleHint?.trim();
    final cleanRoleHint =
        (trimmedRole == null || trimmedRole.isEmpty) ? null : trimmedRole;
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<CategoryRow>(
      (tx) async {
        final existing = await tx.select(
          'SELECT category_id FROM categories '
          "WHERE dimension = ? AND name_norm = ? AND status = 'active';",
          <Object?>[dimension, nameNorm],
        );
        if (existing.isNotEmpty) {
          throw CategoryNameConflictException(
            dimension: dimension,
            nameDisplay: displayName,
            nameNorm: nameNorm,
            existingCategoryId: existing.first['category_id']! as String,
          );
        }

        final categoryId = _uuid.v4();
        await tx.insert(
          '''
INSERT INTO categories(
  category_id, dimension, name_display, name_norm, role_hint,
  source, status, created_at_ms, updated_at_ms
)
VALUES (?, ?, ?, ?, ?, 'manual', 'active', ?, ?);''',
          <Object?>[
            categoryId,
            dimension,
            displayName,
            nameNorm,
            cleanRoleHint,
            effectiveNowMs,
            effectiveNowMs,
          ],
        );

        await _upsertCategorySearchDoc(
          tx,
          categoryId: categoryId,
          dimension: dimension,
          nameNorm: nameNorm,
          roleHint: cleanRoleHint,
        );

        tx.markTablesChanged(const <String>['categories', 'search_docs_meta']);

        return CategoryRow(
          categoryId: categoryId,
          dimension: dimension,
          nameDisplay: displayName,
          nameNorm: nameNorm,
          roleHint: cleanRoleHint,
          source: 'manual',
          status: 'active',
          createdAtMs: effectiveNowMs,
          updatedAtMs: effectiveNowMs,
        );
      },
      fullSync: true,
    );
  }

  /// Suppresses an active category (`status = 'suppressed'`), writes persistent
  /// `correction_rules(rule_type='remove_category')` and timed
  /// `recovery_records(record_type='category')` with a frozen `snapshot_json`
  /// of its active track associations, and removes it from `search_docs_meta`.
  Future<SuppressCategoryResult> suppressCategory(
    String categoryId, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<SuppressCategoryResult>(
      (tx) async {
        final catRows = await tx.select(
          'SELECT * FROM categories WHERE category_id = ?;',
          <Object?>[categoryId],
        );
        if (catRows.isEmpty) {
          throw StateError('Category not found: $categoryId');
        }
        final category = CategoryRow.fromMap(catRows.first);
        if (category.status != 'active') {
          throw StateError(
            'Category "$categoryId" is not active (status=${category.status}).',
          );
        }

        // Freeze all active non-excluded track associations.
        final assocRows = await tx.select(
          '''
SELECT tc.track_id, tc.source, tc.updated_at_ms
FROM track_categories tc
JOIN tracks t ON t.track_id = tc.track_id
WHERE tc.category_id = ?
  AND tc.is_excluded = 0
  AND t.status = 'active'
ORDER BY tc.track_id ASC;''',
          <Object?>[categoryId],
        );

        final frozenAssociations = <Map<String, Object?>>[
          for (final r in assocRows)
            <String, Object?>{
              'track_id': r['track_id']! as String,
              'source': (r['source'] as String?) ?? 'auto_tag',
              'is_excluded': false,
              'updated_at_ms': (r['updated_at_ms'] as int?) ?? effectiveNowMs,
            },
        ];

        // Remove the frozen active track associations so restore genuinely
        // reconstructs from snapshot_json while preserving manual exclusions.
        for (final assoc in frozenAssociations) {
          await tx.update(
            'DELETE FROM track_categories '
            'WHERE track_id = ? AND category_id = ? AND is_excluded = 0;',
            <Object?>[assoc['track_id'], categoryId],
          );
        }

        await tx.update(
          "UPDATE categories SET status = 'suppressed', updated_at_ms = ? "
          'WHERE category_id = ?;',
          <Object?>[effectiveNowMs, categoryId],
        );

        await tx.update(
          'DELETE FROM search_docs_meta '
          'WHERE entity_type = ? AND entity_id = ?;',
          <Object?>[
            CategoryDimensions.searchEntityTypeFor(category.dimension),
            categoryId,
          ],
        );

        final ruleId = _uuid.v4();
        final recordId = _uuid.v4();

        await tx.insert(
          '''
INSERT INTO correction_rules(
  rule_id, rule_type, target_category_id, target_dimension, target_name_norm,
  is_active, created_at_ms
)
VALUES (?, 'remove_category', ?, ?, ?, 1, ?);''',
          <Object?>[
            ruleId,
            categoryId,
            category.dimension,
            category.nameNorm,
            effectiveNowMs,
          ],
        );

        final snapshotJson = jsonEncode(<String, Object?>{
          'version': _kSnapshotVersion,
          'kind': 'category',
          'category_id': categoryId,
          'dimension': category.dimension,
          'name_display': category.nameDisplay,
          'name_norm': category.nameNorm,
          'role_hint': category.roleHint,
          'source': category.source,
          'track_associations': frozenAssociations,
        });

        await tx.insert(
          '''
INSERT INTO recovery_records(
  record_id, record_type, rule_id, display_name, display_name_norm,
  reason_code, snapshot_json, status, deleted_at_ms
)
VALUES (?, 'category', ?, ?, ?, 'remove_category', ?, 'recoverable', ?);''',
          <Object?>[
            recordId,
            ruleId,
            category.nameDisplay,
            category.nameNorm,
            snapshotJson,
            effectiveNowMs,
          ],
        );

        tx.markTablesChanged(
          const <String>[
            'categories',
            'track_categories',
            'correction_rules',
            'recovery_records',
            'search_docs_meta',
          ],
        );

        return SuppressCategoryResult(
          categoryId: categoryId,
          ruleId: ruleId,
          recordId: recordId,
          frozenTrackCount: frozenAssociations.length,
        );
      },
      fullSync: true,
    );
  }

  /// Restores a category recovery record (`record_type = 'category'`).
  ///
  /// Checks retention expiry and dimension-level active name conflicts:
  /// - Returns [RestoreCategoryStatus.nameConflict] with
  ///   [CategoryRestoreConflict] if an active category with the same
  ///   `name_norm` exists in the same dimension (unless [resolvedNewName]
  ///   resolves the collision).
  /// - Atomically restores the category and non-conflicting track associations,
  ///   releases `correction_rules`, marks `recovery_records` as `restored`
  ///   (clearing old snapshot), and syncs `search_docs_meta` / FTS.
  Future<RestoreCategoryResult> restoreCategoryRecord(
    String recordId, {
    String? resolvedNewName,
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final retentionDays = await _db.getRecoveryRetentionDays();

    if (resolvedNewName != null) {
      final resolvedNorm = normalizeName(resolvedNewName.trim());
      if (resolvedNorm.isEmpty) {
        throw const CategoryValidationException(
          'Resolved category name must not be empty.',
        );
      }
    }

    // Purge expired records prior to restore attempt (§5).
    await _db.purgeExpiredRecoveryRecords(
      nowMs: effectiveNowMs,
      retentionDays: retentionDays,
    );

    return _db.runWriteTransaction<RestoreCategoryResult>(
      (tx) async {
        final rows = await tx.select(
          '''
SELECT rr.*, cr.rule_type, cr.target_category_id, cr.is_active AS rule_is_active
FROM recovery_records rr
JOIN correction_rules cr ON cr.rule_id = rr.rule_id
WHERE rr.record_id = ? AND rr.record_type = 'category';''',
          <Object?>[recordId],
        );
        if (rows.isEmpty) {
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.expiredOrNotFound,
            recordId: recordId,
            detail: 'Category recovery record not found or expired.',
          );
        }

        final row = rows.first;
        final record = RecoveryRecordRow.fromMap(row);
        final targetCategoryId = row['target_category_id'] as String?;
        final ruleActive = ((row['rule_is_active'] as int?) ?? 0) != 0;

        if (record.status == 'restored') {
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.alreadyRestored,
            recordId: recordId,
            categoryId: targetCategoryId,
          );
        }

        // Re-verify retention expiry inside the write transaction.
        if (effectiveNowMs - record.deletedAtMs >= retentionDays * _kMsPerDay) {
          await tx.update(
            'DELETE FROM recovery_records WHERE record_id = ?;',
            <Object?>[recordId],
          );
          tx.markTableChanged('recovery_records');
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.expiredOrNotFound,
            recordId: recordId,
            detail: 'Category recovery record has expired.',
          );
        }

        if (!ruleActive) {
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.expiredOrNotFound,
            recordId: recordId,
            categoryId: targetCategoryId,
            detail: 'Associated category correction rule is no longer active.',
          );
        }

        Map<String, dynamic> snapshot;
        try {
          final decoded = jsonDecode(record.snapshotJson);
          if (decoded is! Map<String, dynamic>) {
            return RestoreCategoryResult(
              status: RestoreCategoryStatus.invalidSnapshot,
              recordId: recordId,
              categoryId: targetCategoryId,
              detail: 'Category recovery snapshot JSON is not an object.',
            );
          }
          snapshot = decoded;
        } catch (e) {
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.invalidSnapshot,
            recordId: recordId,
            categoryId: targetCategoryId,
            detail: 'Corrupt category recovery snapshot JSON: $e',
          );
        }

        final categoryId =
            (snapshot['category_id'] as String?) ?? targetCategoryId;
        if (categoryId == null || categoryId.isEmpty) {
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.invalidSnapshot,
            recordId: recordId,
            detail: 'Missing category_id in recovery snapshot.',
          );
        }

        final catRows = await tx.select(
          'SELECT * FROM categories WHERE category_id = ?;',
          <Object?>[categoryId],
        );
        if (catRows.isEmpty) {
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.invalidSnapshot,
            recordId: recordId,
            categoryId: categoryId,
            detail: 'Target category row no longer exists.',
          );
        }

        final category = CategoryRow.fromMap(catRows.first);
        final targetDisplayName = resolvedNewName != null
            ? resolvedNewName.trim()
            : category.nameDisplay;
        final targetNameNorm = normalizeName(targetDisplayName);

        // Check active name conflict within the same dimension.
        final conflictRows = await tx.select(
          '''
SELECT category_id, name_display
FROM categories
WHERE dimension = ?
  AND name_norm = ?
  AND status = 'active'
  AND category_id <> ?;''',
          <Object?>[category.dimension, targetNameNorm, categoryId],
        );
        if (conflictRows.isNotEmpty) {
          final conflictRow = conflictRows.first;
          return RestoreCategoryResult(
            status: RestoreCategoryStatus.nameConflict,
            recordId: recordId,
            categoryId: categoryId,
            conflict: CategoryRestoreConflict(
              recordId: recordId,
              categoryId: categoryId,
              dimension: category.dimension,
              requestedName: targetDisplayName,
              requestedNameNorm: targetNameNorm,
              conflictingCategoryId: conflictRow['category_id']! as String,
              conflictingNameDisplay: conflictRow['name_display']! as String,
            ),
            detail:
                'An active category with normalized name "$targetNameNorm" '
                'already exists in dimension "${category.dimension}".',
          );
        }

        // Restore category row.
        await tx.update(
          '''
UPDATE categories
SET status = 'active',
    name_display = ?,
    name_norm = ?,
    updated_at_ms = ?
WHERE category_id = ?;''',
          <Object?>[
            targetDisplayName,
            targetNameNorm,
            effectiveNowMs,
            categoryId,
          ],
        );

        // Restore non-conflicting track associations from snapshot.
        final rawAssociations =
            (snapshot['track_associations'] as List<dynamic>? ??
                    const <dynamic>[])
                .whereType<Map<String, dynamic>>()
                .toList(growable: false);

        var restoredTrackCount = 0;
        var skippedTrackCount = 0;
        for (final entry in rawAssociations) {
          final trackId = entry['track_id'] as String?;
          if (trackId == null || trackId.isEmpty) {
            skippedTrackCount++;
            continue;
          }
          final trackRows = await tx.select(
            'SELECT status FROM tracks WHERE track_id = ?;',
            <Object?>[trackId],
          );
          if (trackRows.isEmpty) {
            skippedTrackCount++;
            continue;
          }
          final trackStatus = trackRows.first['status'] as String;
          if (trackStatus == 'deleted_physical' || trackStatus == 'retired') {
            skippedTrackCount++;
            continue;
          }

          // Never overwrite an explicit exclusion conflict.
          final existingAssoc = await tx.select(
            'SELECT is_excluded FROM track_categories '
            'WHERE track_id = ? AND category_id = ?;',
            <Object?>[trackId, categoryId],
          );
          if (existingAssoc.isNotEmpty) {
            final isExcluded =
                ((existingAssoc.first['is_excluded'] as int?) ?? 0) != 0;
            if (isExcluded) {
              skippedTrackCount++;
              continue;
            }
            // Already actively associated.
            restoredTrackCount++;
            continue;
          }

          final rawSource = entry['source'] as String?;
          final assocSource = rawSource == 'manual' ? 'manual' : 'auto_tag';
          final assocUpdatedMs =
              (entry['updated_at_ms'] as int?) ?? effectiveNowMs;

          await tx.insert(
            '''
INSERT INTO track_categories(
  track_id, category_id, source, is_excluded, updated_at_ms
)
VALUES (?, ?, ?, 0, ?);''',
            <Object?>[trackId, categoryId, assocSource, assocUpdatedMs],
          );
          restoredTrackCount++;
        }

        // Release correction rule and mark recovery record restored.
        await tx.update(
          'UPDATE correction_rules SET is_active = 0, released_at_ms = ? '
          'WHERE rule_id = ?;',
          <Object?>[effectiveNowMs, record.ruleId],
        );
        await tx.update(
          '''
UPDATE recovery_records
SET status = 'restored',
    restored_at_ms = ?,
    snapshot_json = '{}'
WHERE record_id = ?;''',
          <Object?>[effectiveNowMs, recordId],
        );

        // Sync FTS search projection.
        await _upsertCategorySearchDoc(
          tx,
          categoryId: categoryId,
          dimension: category.dimension,
          nameNorm: targetNameNorm,
          roleHint: category.roleHint,
        );

        tx.markTablesChanged(
          const <String>[
            'categories',
            'track_categories',
            'correction_rules',
            'recovery_records',
            'search_docs_meta',
          ],
        );

        final restoredCategory = CategoryRow(
          categoryId: category.categoryId,
          dimension: category.dimension,
          nameDisplay: targetDisplayName,
          nameNorm: targetNameNorm,
          roleHint: category.roleHint,
          source: category.source,
          status: 'active',
          createdAtMs: category.createdAtMs,
          updatedAtMs: effectiveNowMs,
        );

        return RestoreCategoryResult(
          status: RestoreCategoryStatus.restored,
          recordId: recordId,
          categoryId: categoryId,
          restoredCategory: restoredCategory,
          restoredTrackCount: restoredTrackCount,
          skippedTrackCount: skippedTrackCount,
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Folder Category Suggestions
  // -------------------------------------------------------------------------

  /// Lists all pending folder-name category suggestions, optionally filtered
  /// by [dimension].
  Future<List<FolderSuggestionRow>> listPendingFolderSuggestions({
    String? dimension,
  }) async {
    if (dimension != null) {
      _validateDimension(dimension);
    }
    final args = <Object?>[];
    final sql = StringBuffer(
      "SELECT * FROM folder_category_suggestions WHERE status = 'pending'",
    );
    if (dimension != null) {
      sql.write(' AND dimension = ?');
      args.add(dimension);
    }
    sql.write(' ORDER BY created_at_ms DESC, suggestion_id ASC;');

    final rows = await _db.selectMaps(sql.toString(), args);
    return List<FolderSuggestionRow>.unmodifiable(
      rows.map(FolderSuggestionRow.fromMap),
    );
  }

  /// Reactive stream of pending folder category suggestions.
  Stream<List<FolderSuggestionRow>> watchPendingFolderSuggestions({
    String? dimension,
  }) {
    if (dimension != null) {
      _validateDimension(dimension);
    }
    return _db.watchTables<List<FolderSuggestionRow>>(
      const <String>{'folder_category_suggestions'},
      () => listPendingFolderSuggestions(dimension: dimension),
    );
  }

  /// Accepts a pending folder category suggestion:
  /// - Reuses an existing active category matching `(dimension, suggested_norm)`
  ///   or creates a new active category with `source = 'folder_suggestion'`
  ///   and syncs `search_docs_meta`.
  /// - Attaches matching active tracks inside `folder_rel_path` (using BINARY
  ///   prefix range matching, never `LIKE`), respecting existing manual
  ///   exclusions (`is_excluded = 1`).
  /// - Marks the suggestion `accepted`.
  Future<AcceptFolderSuggestionResult> acceptFolderSuggestion(
    String suggestionId, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<AcceptFolderSuggestionResult>(
      (tx) async {
        final suggRows = await tx.select(
          'SELECT * FROM folder_category_suggestions WHERE suggestion_id = ?;',
          <Object?>[suggestionId],
        );
        if (suggRows.isEmpty) {
          throw StateError('Folder suggestion not found: $suggestionId');
        }
        final suggestion = FolderSuggestionRow.fromMap(suggRows.first);
        if (suggestion.status == 'dismissed') {
          throw StateError(
            'Folder suggestion "$suggestionId" was already dismissed.',
          );
        }

        final displayName = suggestion.suggestedName.trim();
        final nameNorm = normalizeName(displayName);
        if (nameNorm.isEmpty) {
          throw const CategoryValidationException(
            'Folder suggestion name must not be empty.',
          );
        }

        // Reuse active category if present; otherwise create a new one.
        final existingCats = await tx.select(
          'SELECT * FROM categories '
          "WHERE dimension = ? AND name_norm = ? AND status = 'active';",
          <Object?>[suggestion.dimension, nameNorm],
        );

        late final CategoryRow category;
        late final bool createdNewCategory;
        if (existingCats.isNotEmpty) {
          category = CategoryRow.fromMap(existingCats.first);
          createdNewCategory = false;
        } else {
          final categoryId = _uuid.v4();
          await tx.insert(
            '''
INSERT INTO categories(
  category_id, dimension, name_display, name_norm, role_hint,
  source, status, created_at_ms, updated_at_ms
)
VALUES (?, ?, ?, ?, NULL, 'folder_suggestion', 'active', ?, ?);''',
            <Object?>[
              categoryId,
              suggestion.dimension,
              displayName,
              nameNorm,
              effectiveNowMs,
              effectiveNowMs,
            ],
          );
          await _upsertCategorySearchDoc(
            tx,
            categoryId: categoryId,
            dimension: suggestion.dimension,
            nameNorm: nameNorm,
            roleHint: null,
          );
          category = CategoryRow(
            categoryId: categoryId,
            dimension: suggestion.dimension,
            nameDisplay: displayName,
            nameNorm: nameNorm,
            source: 'folder_suggestion',
            status: 'active',
            createdAtMs: effectiveNowMs,
            updatedAtMs: effectiveNowMs,
          );
          createdNewCategory = true;
        }

        // Match active tracks under `folder_rel_path` via BINARY range.
        final normFolder = SafePathNormalizer.normalize(
          suggestion.folderRelPath,
          allowRoot: true,
        );
        final List<Map<String, Object?>> folderTracks;
        if (normFolder.isEmpty) {
          folderTracks = await tx.select('''
SELECT DISTINCT t.track_id
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
WHERE t.status = 'active'
  AND na.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status <> 'deleted_physical'
  AND pf.source_uri <> ''
ORDER BY t.track_id ASC;''');
        } else {
          folderTracks = await tx.select(
            '''
SELECT DISTINCT t.track_id
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
WHERE t.status = 'active'
  AND na.status = 'active'
  AND pf.source_type = 'local'
  AND pf.status <> 'deleted_physical'
  AND pf.source_uri >= ? || '/'
  AND pf.source_uri < ? || '0'
ORDER BY t.track_id ASC;''',
            <Object?>[normFolder, normFolder],
          );
        }

        var attachedCount = 0;
        for (final row in folderTracks) {
          final trackId = row['track_id']! as String;
          final inserted = await tx.update(
            '''
INSERT INTO track_categories(
  track_id, category_id, source, is_excluded, updated_at_ms
)
VALUES (?, ?, 'manual', 0, ?)
ON CONFLICT(track_id, category_id) DO NOTHING;''',
            <Object?>[trackId, category.categoryId, effectiveNowMs],
          );
          if (inserted > 0) {
            attachedCount++;
          }
        }

        await tx.update(
          "UPDATE folder_category_suggestions SET status = 'accepted' "
          'WHERE suggestion_id = ?;',
          <Object?>[suggestionId],
        );

        tx.markTablesChanged(
          const <String>[
            'folder_category_suggestions',
            'categories',
            'track_categories',
            'search_docs_meta',
          ],
        );

        return AcceptFolderSuggestionResult(
          suggestionId: suggestionId,
          category: category,
          createdNewCategory: createdNewCategory,
          attachedTrackCount: attachedCount,
        );
      },
      fullSync: true,
    );
  }

  /// Dismisses a pending folder category suggestion.
  Future<void> dismissFolderSuggestion(String suggestionId) async {
    await _db.runWriteTransaction<void>(
      (tx) async {
        final rows = await tx.select(
          'SELECT status FROM folder_category_suggestions '
          'WHERE suggestion_id = ?;',
          <Object?>[suggestionId],
        );
        if (rows.isEmpty) {
          throw StateError('Folder suggestion not found: $suggestionId');
        }
        final status = rows.first['status'] as String;
        if (status == 'accepted') {
          throw StateError(
            'Folder suggestion "$suggestionId" was already accepted.',
          );
        }
        if (status != 'dismissed') {
          await tx.update(
            "UPDATE folder_category_suggestions SET status = 'dismissed' "
            'WHERE suggestion_id = ?;',
            <Object?>[suggestionId],
          );
          tx.markTableChanged('folder_category_suggestions');
        }
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Audit 09: Batch 3-State Category Editor
  // -------------------------------------------------------------------------

  /// Freezes deduped valid active target `trackIds` and computes
  /// [BatchCategoryState.all], [BatchCategoryState.partial], or
  /// [BatchCategoryState.none] for every active category.
  Future<BatchCategoryEditPlan> prepareBatchCategoryEdit(
    List<String> trackIds,
  ) async {
    final dedupedInput = _dedupePreservingOrder(trackIds);
    final activeIds = await _selectActiveTrackIdSet(_db.selectMaps, dedupedInput);

    final frozenTargets = <String>[];
    final droppedTargets = <String>[];
    for (final tid in dedupedInput) {
      if (activeIds.contains(tid)) {
        frozenTargets.add(tid);
      } else {
        droppedTargets.add(tid);
      }
    }

    final catRows = await _db.selectMaps('''
SELECT * FROM categories
WHERE status = 'active'
ORDER BY dimension ASC, name_display COLLATE NOCASE ASC, category_id ASC;''');
    final activeCategories =
        catRows.map(CategoryRow.fromMap).toList(growable: false);

    final assignedByCategory = <String, Set<String>>{};
    if (frozenTargets.isNotEmpty && activeCategories.isNotEmpty) {
      final assocRows = await _db.selectMaps(
        '''
SELECT tc.category_id, tc.track_id
FROM track_categories tc
JOIN categories c
  ON c.category_id = tc.category_id
 AND c.status = 'active'
WHERE tc.is_excluded = 0
  AND tc.track_id IN (${_placeholders(frozenTargets.length)});''',
        frozenTargets,
      );
      for (final row in assocRows) {
        final cid = row['category_id']! as String;
        final tid = row['track_id']! as String;
        assignedByCategory.putIfAbsent(cid, () => <String>{}).add(tid);
      }
    }

    final entries = <BatchCategoryEntry>[];
    for (final cat in activeCategories) {
      final assigned = Set<String>.unmodifiable(
        assignedByCategory[cat.categoryId] ?? const <String>{},
      );
      final BatchCategoryState state;
      if (frozenTargets.isEmpty || assigned.isEmpty) {
        state = BatchCategoryState.none;
      } else if (assigned.length == frozenTargets.length) {
        state = BatchCategoryState.all;
      } else {
        state = BatchCategoryState.partial;
      }
      entries.add(
        BatchCategoryEntry(
          category: cat,
          state: state,
          assignedTrackIds: assigned,
          totalTargetCount: frozenTargets.length,
        ),
      );
    }

    return BatchCategoryEditPlan(
      targetTrackIds: List<String>.unmodifiable(frozenTargets),
      droppedInputTrackIds: List<String>.unmodifiable(droppedTargets),
      entries: List<BatchCategoryEntry>.unmodifiable(entries),
    );
  }

  /// Commits a batch 3-state category edit in a SINGLE write transaction:
  /// - Rechecks all frozen target tracks remain active (aborts with
  ///   [TargetDriftException] if scope changed).
  /// - Rechecks all changed categories remain active and their membership
  ///   snapshot has not drifted since [plan] was prepared (aborts with
  ///   [TargetDriftException] on drift).
  /// - Writes ONLY the actual delta:
  ///   - [BatchCategoryAction.add]: writes `source='manual', is_excluded=0` ONLY
  ///     for target tracks not already actively assigned.
  ///   - [BatchCategoryAction.remove]: writes `source='manual', is_excluded=1`
  ///     ONLY for target tracks currently actively assigned.
  ///   - [BatchCategoryAction.keep]: writes nothing.
  Future<BatchCategoryCommitResult> commitBatchCategoryEdit(
    BatchCategoryEditPlan plan,
    Map<String, BatchCategoryAction> changes, {
    int? nowMs,
  }) async {
    if (plan.targetTrackIds.isEmpty) {
      throw StateError(
        'Cannot commit batch category edit with an empty target track set.',
      );
    }

    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    final effectiveChanges = <String, BatchCategoryAction>{
      for (final entry in changes.entries)
        if (entry.value != BatchCategoryAction.keep) entry.key: entry.value,
    };

    return _db.runWriteTransaction<BatchCategoryCommitResult>(
      (tx) async {
        // 1. Recheck all frozen target tracks are still valid & active.
        final currentActiveTracks = await _selectActiveTrackIdSet(
          tx.select,
          plan.targetTrackIds,
        );
        if (currentActiveTracks.length != plan.targetTrackIds.length) {
          final missing = plan.targetTrackIds
              .where((id) => !currentActiveTracks.contains(id))
              .toList(growable: false);
          throw TargetDriftException(
            'Batch category edit aborted: ${missing.length} target track(s) '
            'are no longer active.',
            missingOrInactiveTrackIds: missing,
          );
        }

        if (effectiveChanges.isEmpty) {
          return BatchCategoryCommitResult(
            targetTrackCount: plan.targetTrackIds.length,
            addedLinksCount: 0,
            removedLinksCount: 0,
            updatedCategoryIds: const <String>{},
          );
        }

        // 2. Recheck every changed category exists in plan and is still active.
        final changedIds = effectiveChanges.keys.toList(growable: false);
        final activeCatRows = await tx.select(
          'SELECT category_id FROM categories '
          "WHERE status = 'active' "
          'AND category_id IN (${_placeholders(changedIds.length)});',
          changedIds,
        );
        final activeCatSet = <String>{
          for (final r in activeCatRows) r['category_id']! as String,
        };
        final missingCats = changedIds
            .where((id) => !activeCatSet.contains(id))
            .toList(growable: false);
        if (missingCats.isNotEmpty) {
          throw TargetDriftException(
            'Batch category edit aborted: ${missingCats.length} target '
            'category(ies) are no longer active.',
            driftedEntityIds: missingCats,
          );
        }

        // 3. Recheck frozen membership snapshot for every changed category.
        final driftedCats = <String>[];
        final currentAssignedByCat = <String, Set<String>>{};
        for (final cid in changedIds) {
          final planEntry = plan.entryFor(cid);
          if (planEntry == null) {
            driftedCats.add(cid);
            continue;
          }
          final rows = await tx.select(
            '''
SELECT track_id
FROM track_categories
WHERE category_id = ?
  AND is_excluded = 0
  AND track_id IN (${_placeholders(plan.targetTrackIds.length)});''',
            <Object?>[cid, ...plan.targetTrackIds],
          );
          final currentAssigned = <String>{
            for (final r in rows) r['track_id']! as String,
          };
          if (!const SetEquality<String>()
              .equals(currentAssigned, planEntry.assignedTrackIds)) {
            driftedCats.add(cid);
          } else {
            currentAssignedByCat[cid] = currentAssigned;
          }
        }
        if (driftedCats.isNotEmpty) {
          throw TargetDriftException(
            'Batch category edit aborted: category membership drifted for '
            '${driftedCats.length} category(ies); please refresh preview.',
            driftedEntityIds: driftedCats,
          );
        }

        // 4. Write ONLY the actual delta.
        var addedLinksCount = 0;
        var removedLinksCount = 0;
        final updatedCategories = <String>{};

        for (final entry in effectiveChanges.entries) {
          final categoryId = entry.key;
          final action = entry.value;
          final currentAssigned = currentAssignedByCat[categoryId]!;

          switch (action) {
            case BatchCategoryAction.add:
              for (final trackId in plan.targetTrackIds) {
                if (currentAssigned.contains(trackId)) {
                  continue;
                }
                await tx.execute(
                  '''
INSERT INTO track_categories(
  track_id, category_id, source, is_excluded, updated_at_ms
)
VALUES (?, ?, 'manual', 0, ?)
ON CONFLICT(track_id, category_id) DO UPDATE SET
  source = 'manual',
  is_excluded = 0,
  updated_at_ms = excluded.updated_at_ms;''',
                  <Object?>[trackId, categoryId, effectiveNowMs],
                );
                addedLinksCount++;
                updatedCategories.add(categoryId);
              }
            case BatchCategoryAction.remove:
              for (final trackId in plan.targetTrackIds) {
                if (!currentAssigned.contains(trackId)) {
                  continue;
                }
                await tx.execute(
                  '''
INSERT INTO track_categories(
  track_id, category_id, source, is_excluded, updated_at_ms
)
VALUES (?, ?, 'manual', 1, ?)
ON CONFLICT(track_id, category_id) DO UPDATE SET
  source = 'manual',
  is_excluded = 1,
  updated_at_ms = excluded.updated_at_ms;''',
                  <Object?>[trackId, categoryId, effectiveNowMs],
                );
                removedLinksCount++;
                updatedCategories.add(categoryId);
              }
            case BatchCategoryAction.keep:
              break;
          }
        }

        if (addedLinksCount > 0 || removedLinksCount > 0) {
          tx.markTableChanged('track_categories');
        }

        return BatchCategoryCommitResult(
          targetTrackCount: plan.targetTrackIds.length,
          addedLinksCount: addedLinksCount,
          removedLinksCount: removedLinksCount,
          updatedCategoryIds: Set<String>.unmodifiable(updatedCategories),
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Internal helpers
  // -------------------------------------------------------------------------

  static void _validateDimension(String dimension) {
    if (!CategoryDimensions.isValid(dimension)) {
      throw CategoryValidationException(
        'Invalid category dimension "$dimension"; must be "person_group" or '
        '"genre".',
      );
    }
  }

  static String _placeholders(int count) =>
      List<String>.filled(count, '?').join(', ');

  static List<String> _dedupePreservingOrder(List<String> ids) {
    final seen = <String>{};
    final out = <String>[];
    for (final raw in ids) {
      if (raw.isEmpty) continue;
      if (seen.add(raw)) {
        out.add(raw);
      }
    }
    return out;
  }

  static Future<Set<String>> _selectActiveTrackIdSet(
    Future<List<Map<String, Object?>>> Function(String sql, [List<Object?> args])
        selectFn,
    List<String> trackIds,
  ) async {
    if (trackIds.isEmpty) {
      return const <String>{};
    }
    final rows = await selectFn(
      '''
SELECT t.track_id
FROM tracks t
JOIN albums na ON na.album_id = t.native_album_id
WHERE t.track_id IN (${_placeholders(trackIds.length)})
  AND t.status = 'active'
  AND na.status = 'active';''',
      trackIds,
    );
    return <String>{
      for (final r in rows) r['track_id']! as String,
    };
  }

  static Future<void> _upsertCategorySearchDoc(
    FideluneWriteTx tx, {
    required String categoryId,
    required String dimension,
    required String nameNorm,
    required String? roleHint,
  }) async {
    await tx.execute(
      '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
)
VALUES (?, ?, 'local', ?, ?, '')
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  source_type = excluded.source_type,
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm,
  extra_norm = excluded.extra_norm;''',
      <Object?>[
        CategoryDimensions.searchEntityTypeFor(dimension),
        categoryId,
        nameNorm,
        normalizeName(roleHint ?? ''),
      ],
    );
  }
}

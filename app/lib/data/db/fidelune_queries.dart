import 'dart:async';
import 'dart:convert';

import 'db_models.dart';
import 'fidelune_database.dart';
import 'schema_v1_ddl.dart';

/// Valid persisted values for `default_home_tab` (P8 B).
const Set<String> kValidHomeTabs = <String>{
  'discover',
  'sources',
  'library',
  'settings',
};

/// Valid persisted values for `library_columns` and `sources_columns` (P8 B).
const Set<int> kValidGridColumns = <int>{2, 3, 5};

/// Valid persisted values for `theme_mode` (P9 A).
const Set<String> kValidThemeModes = <String>{'system', 'light', 'dark'};

/// Valid persisted values for `recovery_retention_days` (§5).
const Set<int> kValidRecoveryRetentionDays = <int>{7, 30, 90, 180};

/// Bounds for `cache_limit_mb` (256 MB .. 8 GB per §7).
const int kMinCacheLimitMb = 256;
const int kMaxCacheLimitMb = 8192;

/// Maximum retained entries in `play_history` (§6).
const int kMaxPlayHistoryRows = 500;

/// Escapes `!`, `%`, and `_` for SQL `LIKE ... ESCAPE '!'` (§7).
String escapeLikePattern(String input) {
  return input
      .replaceAll('!', '!!')
      .replaceAll('%', '!%')
      .replaceAll('_', '!_');
}

/// Normalizes a search query by trimming, lowercasing, and splitting into
/// whitespace-delimited non-empty terms.
List<String> tokenizeSearchTerms(String rawQuery) {
  final trimmed = rawQuery.trim().toLowerCase();
  if (trimmed.isEmpty) return const <String>[];
  return trimmed
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList(growable: false);
}

/// Builds an FTS5 trigram MATCH expression where each term is bound as a
/// properly escaped literal double-quoted phrase (§7).
String buildFtsTrigramQuery(List<String> terms) {
  return terms
      .map((term) => '"${term.replaceAll('"', '""')}"')
      .join(' ');
}

/// Selects all `tracks` columns with a `t_` prefix and `physical_files`
/// columns with a `pf_` prefix to avoid column-name collisions on joins.
const String _kTrackAndFileColumnsSql = '''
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

/// High-level query, reactive stream, and mutation helpers on [FideluneDatabase].
extension FideluneQueries on FideluneDatabase {
  // -------------------------------------------------------------------------
  // Reactive Stream Infrastructure (Riverpod-ready)
  // -------------------------------------------------------------------------

  /// Watches [query] and re-emits whenever a committed write transaction marks
  /// any table in [tables] as updated.
  ///
  /// Coalesces rapid bursts with single-flight execution so emissions always
  /// reflect committed snapshots in strict order.
  Stream<T> watchTables<T>(
    Set<String> tables,
    Future<T> Function() query,
  ) {
    final watched = Set<String>.unmodifiable(tables);
    late final StreamController<T> controller;
    StreamSubscription<Set<String>>? subscription;
    var inFlight = false;
    var pendingRefresh = false;

    Future<void> runQuery() async {
      if (controller.isClosed || isClosed) return;
      if (inFlight) {
        pendingRefresh = true;
        return;
      }
      inFlight = true;
      try {
        do {
          pendingRefresh = false;
          if (controller.isClosed || isClosed) break;
          final result = await query();
          if (!controller.isClosed) {
            controller.add(result);
          }
        } while (pendingRefresh && !controller.isClosed && !isClosed);
      } catch (e, st) {
        if (!controller.isClosed) {
          controller.addError(e, st);
        }
      } finally {
        inFlight = false;
      }
    }

    controller = StreamController<T>(
      onListen: () {
        subscription = committedTableChanges.listen(
          (changedTables) {
            if (watched.isEmpty ||
                changedTables.any(watched.contains)) {
              unawaited(runQuery());
            }
          },
          onDone: () {
            if (!controller.isClosed) {
              unawaited(controller.close());
            }
          },
        );
        unawaited(runQuery());
      },
      onCancel: () async {
        await subscription?.cancel();
        subscription = null;
      },
    );

    return controller.stream;
  }

  // -------------------------------------------------------------------------
  // §5 P1 A: Library Home Projection
  // -------------------------------------------------------------------------

  static const Set<String> _libraryHomeTables = <String>{
    'albums',
    'tracks',
    'album_links',
    'album_favorites',
    'playlist_items',
  };

  /// Exact P1 A Library Home SQL projection (§5).
  ///
  /// Combines whole-album favorites (`album_favorites`) and active single-track
  /// favorites (`playlist_items` for `sys_favorites` joined through
  /// `album_tracks`), keeping `active` and `missing_folder` albums (excluding
  /// `restore_anchor`, `removed_from_library`, `suppressed_duplicate`,
  /// `cancelled_custom`, `deleted_physical`), ordered by
  /// `effective_fav_ms DESC, album_id ASC`.
  Future<List<AlbumSummary>> getLibraryHomeAlbums() async {
    final rows = await selectMaps('''
WITH stars(album_id, ts) AS (
  SELECT album_id, favorited_at_ms FROM album_favorites
  UNION ALL
  SELECT m.album_id, p.added_at_ms FROM album_tracks m
  JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
  JOIN playlist_items p ON p.track_id = t.track_id AND p.playlist_id = '$kSystemFavoritesPlaylistId'
)
SELECT a.*,
       MAX(s.ts) AS effective_fav_ms,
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
JOIN stars s ON s.album_id = a.album_id
WHERE a.status IN ('active', 'missing_folder')
GROUP BY a.album_id
ORDER BY effective_fav_ms DESC, a.album_id ASC;
''');
    return rows.map(AlbumSummary.fromMap).toList(growable: false);
  }

  /// Reactive stream of P1 A Library Home album cards.
  Stream<List<AlbumSummary>> watchLibraryHomeAlbums() {
    return watchTables<List<AlbumSummary>>(
      _libraryHomeTables,
      getLibraryHomeAlbums,
    );
  }

  // -------------------------------------------------------------------------
  // §7 P10 A: Local Albums & Local Tracks Multi-Dimension Filter + Sort
  // -------------------------------------------------------------------------

  static const Set<String> _localMediaTables = <String>{
    'albums',
    'tracks',
    'album_links',
    'physical_files',
    'categories',
    'track_categories',
    'album_favorites',
    'playlist_items',
  };

  static String _placeholders(int count) =>
      List<String>.filled(count, '?').join(', ');

  static void _appendSameTrackFilterPredicates(
    StringBuffer where,
    List<Object?> args,
    LocalMediaFilter filter,
  ) {
    if (filter.codecs.isNotEmpty) {
      final normalized = filter.codecs
          .map((c) => c.trim().toLowerCase())
          .where((c) => c.isNotEmpty)
          .toList(growable: false);
      if (normalized.isNotEmpty) {
        where.write(
          ' AND LOWER(pf.codec) IN (${_placeholders(normalized.length)})',
        );
        args.addAll(normalized);
      }
    }

    if (filter.audioBadges.isNotEmpty) {
      final badges = filter.audioBadges.toList(growable: false);
      where.write(
        ' AND t.audio_badge IN (${_placeholders(badges.length)})',
      );
      args.addAll(badges);
    }

    if (filter.years.isNotEmpty) {
      final years = filter.years.toList(growable: false);
      where.write(' AND t.year IN (${_placeholders(years.length)})');
      args.addAll(years);
    }

    if (filter.personGroupIds.isNotEmpty) {
      final ids = filter.personGroupIds.toList(growable: false);
      where.write(
        ' AND EXISTS ('
        'SELECT 1 FROM track_categories tc_p '
        'JOIN categories c_p ON c_p.category_id = tc_p.category_id '
        'WHERE tc_p.track_id = t.track_id '
        'AND tc_p.is_excluded = 0 '
        "AND c_p.status = 'active' "
        "AND c_p.dimension = 'person_group' "
        'AND tc_p.category_id IN (${_placeholders(ids.length)})'
        ')',
      );
      args.addAll(ids);
    }

    if (filter.genreIds.isNotEmpty) {
      final ids = filter.genreIds.toList(growable: false);
      where.write(
        ' AND EXISTS ('
        'SELECT 1 FROM track_categories tc_g '
        'JOIN categories c_g ON c_g.category_id = tc_g.category_id '
        'WHERE tc_g.track_id = t.track_id '
        'AND tc_g.is_excluded = 0 '
        "AND c_g.status = 'active' "
        "AND c_g.dimension = 'genre' "
        'AND tc_g.category_id IN (${_placeholders(ids.length)})'
        ')',
      );
      args.addAll(ids);
    }
  }

  /// Exact P10 A Local Albums query:
  /// - Hidden source filter: `a.source_type = 'local'`.
  /// - Multi-dimension filter (OR within dimension, AND across dimensions)
  ///   evaluated inside ONE `EXISTS` over the SAME track (never stitched across
  ///   separate tracks).
  /// - Sort by `recentAdded`, `albumTitle`, or `artist`, tie-breaking by
  ///   `a.album_id ASC`.
  Future<List<AlbumSummary>> getLocalAlbums({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalAlbumSort sort = LocalAlbumSort.recentAdded,
  }) async {
    final args = <Object?>[];
    final sql = StringBuffer('''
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
WHERE a.source_type = 'local'
''');

    if (filter.includeMissingFolders) {
      sql.write(" AND a.status IN ('active', 'missing_folder')");
    } else {
      sql.write(" AND a.status = 'active'");
    }

    // Require at least one active track matching ALL active dimensions on the
    // SAME track (P10 A: 禁止跨曲拼条件).
    sql.write('''
 AND EXISTS (
   SELECT 1
   FROM album_tracks m
   JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
   JOIN physical_files pf ON pf.file_id = t.file_id
   WHERE m.album_id = a.album_id
''');
    _appendSameTrackFilterPredicates(sql, args, filter);
    sql.write(')');

    switch (sort) {
      case LocalAlbumSort.recentAdded:
        sql.write(' ORDER BY a.added_at_ms DESC, a.album_id ASC;');
      case LocalAlbumSort.albumTitle:
        sql.write(
          ' ORDER BY a.title_display COLLATE NOCASE ASC, a.album_id ASC;',
        );
      case LocalAlbumSort.artist:
        sql.write(
          ' ORDER BY a.artist_display COLLATE NOCASE ASC, '
          'a.title_display COLLATE NOCASE ASC, a.album_id ASC;',
        );
    }

    final rows = await selectMaps(sql.toString(), args);
    return rows.map(AlbumSummary.fromMap).toList(growable: false);
  }

  /// Reactive stream of P10 A Local Albums.
  Stream<List<AlbumSummary>> watchLocalAlbums({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalAlbumSort sort = LocalAlbumSort.recentAdded,
  }) {
    return watchTables<List<AlbumSummary>>(
      _localMediaTables,
      () => getLocalAlbums(filter: filter, sort: sort),
    );
  }

  /// Exact P10 A Local Tracks query with same-track multi-dimension filtering
  /// and deterministic sorting (`recentAdded`, `albumTitle`, `artist`,
  /// `trackTitle`, tie-breaking by `t.track_id ASC`).
  Future<List<TrackWithFile>> getLocalTracks({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalTrackSort sort = LocalTrackSort.recentAdded,
  }) async {
    final args = <Object?>[];
    final sql = StringBuffer('''
SELECT $_kTrackAndFileColumnsSql,
       a.title_display AS native_album_title,
       a.status        AS native_album_status,
       EXISTS(
         SELECT 1 FROM playlist_items pi
         WHERE pi.playlist_id = '$kSystemFavoritesPlaylistId'
           AND pi.track_id = t.track_id
       ) AS is_favorited
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.status = 'active'
  AND a.source_type = 'local'
  AND a.status = 'active'
''');

    _appendSameTrackFilterPredicates(sql, args, filter);

    switch (sort) {
      case LocalTrackSort.recentAdded:
        sql.write(' ORDER BY t.added_at_ms DESC, t.track_id ASC;');
      case LocalTrackSort.albumTitle:
        sql.write(
          ' ORDER BY a.title_display COLLATE NOCASE ASC, '
          't.disc_number ASC, t.track_number ASC, t.track_id ASC;',
        );
      case LocalTrackSort.artist:
        sql.write(
          ' ORDER BY t.artist_raw COLLATE NOCASE ASC, '
          't.title_raw COLLATE NOCASE ASC, t.track_id ASC;',
        );
      case LocalTrackSort.trackTitle:
        sql.write(
          ' ORDER BY t.title_raw COLLATE NOCASE ASC, t.track_id ASC;',
        );
    }

    final rows = await selectMaps(sql.toString(), args);
    return rows.map(_mapTrackWithFile).toList(growable: false);
  }

  /// Reactive stream of P10 A Local Tracks.
  Stream<List<TrackWithFile>> watchLocalTracks({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalTrackSort sort = LocalTrackSort.recentAdded,
  }) {
    return watchTables<List<TrackWithFile>>(
      _localMediaTables,
      () => getLocalTracks(filter: filter, sort: sort),
    );
  }

  static TrackWithFile _mapTrackWithFile(Map<String, Object?> row) {
    return TrackWithFile(
      track: TrackRow.fromMap(row, prefix: 't_'),
      file: PhysicalFileRow.fromMap(row, prefix: 'pf_'),
      nativeAlbumTitle: row['native_album_title'] as String?,
      nativeAlbumStatus: row['native_album_status'] as String?,
      isFavorited: (row['is_favorited'] as int? ?? 0) != 0,
    );
  }

  // -------------------------------------------------------------------------
  // §5: Recovery Expiry Cleanup
  // -------------------------------------------------------------------------

  /// Exact §5 Recovery expiry SQL executed atomically in a single FULL-sync
  /// write transaction:
  /// 1. Releases expired `cancel_custom` rules (`is_active = 0`).
  /// 2. Deletes expired `recovery_records` (leaving persistent native/category
  ///    `correction_rules` untouched).
  Future<RecoveryExpiryResult> purgeExpiredRecoveryRecords({
    int? nowMs,
    int? retentionDays,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final effectiveDays = retentionDays ?? await getRecoveryRetentionDays();

    return runWriteTransaction<RecoveryExpiryResult>(
      (tx) async {
        final released = await tx.update(
          '''
UPDATE correction_rules SET is_active = 0, released_at_ms = ?
WHERE rule_type = 'cancel_custom' AND is_active = 1 AND rule_id IN (
  SELECT rule_id FROM recovery_records
  WHERE status IN ('recoverable', 'missing_source')
    AND ? - deleted_at_ms >= ? * 86400000
);''',
          <Object?>[effectiveNowMs, effectiveNowMs, effectiveDays],
        );

        final deleted = await tx.update(
          '''
DELETE FROM recovery_records
WHERE status IN ('recoverable', 'missing_source')
  AND ? - deleted_at_ms >= ? * 86400000;''',
          <Object?>[effectiveNowMs, effectiveDays],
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
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // §6: Idempotent Playback Receipts & 500-Item History Trim
  // -------------------------------------------------------------------------

  /// Registers a newly issued playback/prefetch receipt prior to loading on
  /// the native host (§6 step 1).
  Future<void> registerPlaybackReceipt({
    required String token,
    required String trackId,
    required int loadSeq,
    required String sourceKind,
  }) async {
    await runWriteTransaction<void>(
      (tx) async {
        await tx.insert(
          '''
INSERT INTO playback_receipts(token, track_id, load_seq, source_kind)
VALUES (?, ?, ?, ?);''',
          <Object?>[token, trackId, loadSeq, sourceKind],
        );
      },
      notifyTables: const <String>{'playback_receipts'},
      fullSync: true,
    );
  }

  /// Exact §6 idempotent render-confirmed fact settlement:
  /// - Atomically flips `rendered = 0 -> 1` via `RETURNING source_kind,
  ///   suppress_history`.
  /// - Only when a row is actually updated: increments `tracks.play_count`,
  ///   sets `has_ever_played = 1`, updates `first_played_at_ms` (MIN) and
  ///   `last_played_at_ms` (MAX), and (when `suppress_history == 0`) inserts
  ///   into `play_history` and trims `play_history` to the latest 500 rows
  ///   ordered by `played_at_ms DESC, history_id DESC`.
  Future<ReceiptRenderOutcome> confirmPlaybackRendered({
    required String token,
    required String trackId,
    required int loadSeq,
    required int startedAtMs,
  }) async {
    return runWriteTransaction<ReceiptRenderOutcome>(
      (tx) async {
        final returned = await tx.writeReturning(
          '''
UPDATE playback_receipts SET rendered = 1
WHERE token = ? AND track_id = ? AND load_seq = ? AND rendered = 0
RETURNING source_kind, suppress_history;''',
          <Object?>[token, trackId, loadSeq],
        );

        if (returned.isEmpty) {
          return const ReceiptRenderOutcome(applied: false);
        }

        final row = returned.first;
        final sourceKind = (row['source_kind'] as String?) ?? 'unknown';
        final suppressHistory = ((row['suppress_history'] as int?) ?? 0) != 0;

        await tx.update(
          '''
UPDATE tracks
SET has_ever_played = 1,
    play_count = play_count + 1,
    first_played_at_ms = CASE
      WHEN first_played_at_ms IS NULL THEN ?
      ELSE MIN(first_played_at_ms, ?)
    END,
    last_played_at_ms = CASE
      WHEN last_played_at_ms IS NULL THEN ?
      ELSE MAX(last_played_at_ms, ?)
    END,
    updated_at_ms = MAX(updated_at_ms, ?)
WHERE track_id = ?;''',
          <Object?>[
            startedAtMs,
            startedAtMs,
            startedAtMs,
            startedAtMs,
            startedAtMs,
            trackId,
          ],
        );

        var historyWritten = false;
        if (!suppressHistory) {
          await tx.insert(
            '''
INSERT INTO play_history(track_id, playback_token, played_at_ms, source_kind)
VALUES (?, ?, ?, ?);''',
            <Object?>[trackId, token, startedAtMs, sourceKind],
          );

          await tx.update(
            '''
DELETE FROM play_history
WHERE history_id NOT IN (
  SELECT history_id FROM play_history
  ORDER BY played_at_ms DESC, history_id DESC
  LIMIT $kMaxPlayHistoryRows
);''',
          );
          historyWritten = true;
          tx.markTableChanged('play_history');
        }

        tx.markTablesChanged(const <String>['playback_receipts', 'tracks']);

        return ReceiptRenderOutcome(
          applied: true,
          sourceKind: sourceKind,
          suppressHistory: suppressHistory,
          historyWritten: historyWritten,
        );
      },
      fullSync: true,
    );
  }

  /// Exact §6 idempotent 80% completion fact settlement.
  ///
  /// Independent of `rendered` (completion may arrive first without counting as
  /// render/history). Returns `true` if the receipt transitioned `0 -> 1`.
  Future<bool> confirmPlaybackCompleted80Pct({
    required String token,
    required String trackId,
    required int loadSeq,
    required int reachedAtMs,
  }) async {
    return runWriteTransaction<bool>(
      (tx) async {
        final returned = await tx.writeReturning(
          '''
UPDATE playback_receipts SET completed = 1
WHERE token = ? AND track_id = ? AND load_seq = ? AND completed = 0
RETURNING source_kind;''',
          <Object?>[token, trackId, loadSeq],
        );

        if (returned.isEmpty) {
          return false;
        }

        await tx.update(
          '''
UPDATE tracks
SET has_completed_80pct = 1,
    updated_at_ms = MAX(updated_at_ms, ?)
WHERE track_id = ?;''',
          <Object?>[reachedAtMs, trackId],
        );

        tx.markTablesChanged(const <String>['playback_receipts', 'tracks']);
        return true;
      },
      fullSync: true,
    );
  }

  /// Marks unrendered/in-flight receipts with `suppress_history = 1` when
  /// clearing history across the host serial barrier (§6 step 3), without
  /// resetting `has_ever_played`.
  Future<int> suppressHistoryForTokens(Iterable<String> tokens) async {
    final tokenList = tokens.toList(growable: false);
    if (tokenList.isEmpty) return 0;
    return runWriteTransaction<int>(
      (tx) async {
        final count = await tx.update(
          'UPDATE playback_receipts SET suppress_history = 1 '
          'WHERE token IN (${_placeholders(tokenList.length)});',
          tokenList,
        );
        if (count > 0) {
          tx.markTableChanged('playback_receipts');
        }
        return count;
      },
      fullSync: true,
    );
  }

  /// Reclaims a closed & fully-acknowledged playback token receipt (§6 step 4).
  Future<int> deletePlaybackReceipt(String token) async {
    return runWriteTransaction<int>(
      (tx) async {
        final deleted = await tx.update(
          'DELETE FROM playback_receipts WHERE token = ?;',
          <Object?>[token],
        );
        if (deleted > 0) {
          tx.markTableChanged('playback_receipts');
        }
        return deleted;
      },
      fullSync: false,
    );
  }

  /// Returns recent playback history joined with track & physical file details.
  Future<List<PlayHistoryItemView>> getPlayHistory({
    int limit = kMaxPlayHistoryRows,
  }) async {
    final rows = await selectMaps(
      '''
SELECT h.history_id,
       h.track_id,
       h.playback_token,
       h.played_at_ms,
       h.source_kind,
       $_kTrackAndFileColumnsSql,
       a.title_display AS native_album_title,
       a.status        AS native_album_status
FROM play_history h
JOIN tracks t ON t.track_id = h.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
ORDER BY h.played_at_ms DESC, h.history_id DESC
LIMIT ?;''',
      <Object?>[limit],
    );
    return rows
        .map(
          (row) => PlayHistoryItemView(
            historyId: (row['history_id'] as int?) ?? 0,
            trackId: (row['track_id'] as String?) ?? '',
            playbackToken: (row['playback_token'] as String?) ?? '',
            playedAtMs: (row['played_at_ms'] as int?) ?? 0,
            sourceKind: (row['source_kind'] as String?) ?? 'unknown',
            track: TrackRow.fromMap(row, prefix: 't_'),
            file: PhysicalFileRow.fromMap(row, prefix: 'pf_'),
            nativeAlbumTitle: row['native_album_title'] as String?,
            nativeAlbumStatus: row['native_album_status'] as String?,
          ),
        )
        .toList(growable: false);
  }

  Stream<List<PlayHistoryItemView>> watchPlayHistory({
    int limit = kMaxPlayHistoryRows,
  }) {
    return watchTables<List<PlayHistoryItemView>>(
      const <String>{'play_history', 'tracks', 'physical_files', 'albums'},
      () => getPlayHistory(limit: limit),
    );
  }

  // -------------------------------------------------------------------------
  // §4: Directory Prefix Cascade Query (BINARY Range, NEVER LIKE)
  // -------------------------------------------------------------------------

  /// Exact §4 directory prefix cascade candidate query.
  ///
  /// Uses BINARY range `[oldDir || '/', oldDir || '0')` so directory names
  /// containing `%`, `_`, `!`, or brackets are matched safely without `LIKE`.
  /// Rejects empty root paths and self/subtree targets per §4.
  Future<List<DirectoryCascadeCandidate>> findDirectoryCascadeCandidates({
    required String oldDir,
    required String newDir,
  }) async {
    final normalizedOld = _normalizeRelativeDirPath(oldDir, 'oldDir');
    final normalizedNew = _normalizeRelativeDirPath(newDir, 'newDir');

    if (normalizedNew == normalizedOld ||
        normalizedNew.startsWith('$normalizedOld/')) {
      throw ArgumentError(
        'Cannot move directory "$normalizedOld" into itself or its subtree '
        '"$normalizedNew" (§4).',
      );
    }

    final rows = await selectMaps(
      '''
SELECT file_id, ? || substr(source_uri, length(?) + 1) AS new_uri
FROM physical_files
WHERE source_type = 'local'
  AND status IN ('active', 'corrupt_unreadable')
  AND (
    source_uri = ?
    OR (source_uri >= ? || '/' AND source_uri < ? || '0')
  )
ORDER BY source_uri ASC, file_id ASC;''',
      <Object?>[
        normalizedNew,
        normalizedOld,
        normalizedOld,
        normalizedOld,
        normalizedOld,
      ],
    );
    return rows.map(DirectoryCascadeCandidate.fromMap).toList(growable: false);
  }

  static String _normalizeRelativeDirPath(String raw, String paramName) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '/' || trimmed == '.') {
      throw ArgumentError.value(
        raw,
        paramName,
        'Root directory operations are forbidden (§4).',
      );
    }
    if (trimmed.startsWith('/') ||
        trimmed.contains('\\') ||
        trimmed.contains('\u0000')) {
      throw ArgumentError.value(
        raw,
        paramName,
        'Directory path must be a relative POSIX path under Music/ (§2).',
      );
    }
    var cleaned = trimmed;
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    final segments = cleaned.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        throw ArgumentError.value(
          raw,
          paramName,
          'Invalid path segment in relative directory path (§2).',
        );
      }
    }
    return cleaned;
  }

  // -------------------------------------------------------------------------
  // §7: Search (FTS5 Trigram MATCH + Parameterized LIKE Fallback)
  // -------------------------------------------------------------------------

  /// Searches `search_docs_meta` / `search_docs_fts` strictly per §7:
  /// - When every whitespace-separated term has >= 3 Unicode scalar values:
  ///   uses FTS5 trigram `MATCH` with escaped literal phrases and
  ///   `bm25(search_docs_fts, 10.0, 4.0, 1.0)`.
  /// - When any term has 1 or 2 Unicode scalar values: falls back to
  ///   parameterized `LIKE ... ESCAPE '!'` (escaping `!`, `%`, `_`) across the
  ///   exact same three normalized fields (`title_norm`, `subtitle_norm`,
  ///   `extra_norm`), ranking exact > prefix > title contains > subtitle
  ///   contains > extra contains, tie-breaking by stable `(entity_type,
  ///   entity_id)`.
  Future<List<SearchMatchRow>> searchLibrary({
    required String rawQuery,
    SearchScope scope = SearchScope.all,
    SearchEntityType? entityType,
    int limit = 50,
    int offset = 0,
  }) async {
    final terms = tokenizeSearchTerms(rawQuery);
    if (terms.isEmpty) return const <SearchMatchRow>[];

    // Per P13 A: V1 only has local personal sources; non_personal yields empty.
    if (scope == SearchScope.nonPersonal) {
      return const <SearchMatchRow>[];
    }

    final useFtsTrigram = terms.every((t) => t.runes.length >= 3);
    final args = <Object?>[];

    if (useFtsTrigram) {
      final ftsExpr = buildFtsTrigramQuery(terms);
      final sql = StringBuffer('''
SELECT m.doc_rowid,
       m.entity_type,
       m.entity_id,
       m.source_type,
       m.title_norm,
       m.subtitle_norm,
       m.extra_norm,
       bm25(search_docs_fts, 10.0, 4.0, 1.0) AS rank_score
FROM search_docs_fts
JOIN search_docs_meta m ON m.doc_rowid = search_docs_fts.rowid
WHERE search_docs_fts MATCH ?
''');
      args.add(ftsExpr);

      if (scope == SearchScope.personal) {
        sql.write(" AND m.source_type = 'local'");
      }
      if (entityType != null) {
        sql.write(' AND m.entity_type = ?');
        args.add(entityType.dbValue);
      }

      sql.write(
        ' ORDER BY rank_score ASC, m.entity_type ASC, m.entity_id ASC '
        'LIMIT ? OFFSET ?;',
      );
      args.addAll(<Object?>[limit, offset]);

      final rows = await selectMaps(sql.toString(), args);
      return rows.map(SearchMatchRow.fromMap).toList(growable: false);
    }

    // Short-term / mixed-term fallback using parameterized LIKE ESCAPE '!'.
    final fullNormalized = terms.join(' ');
    final escapedFull = escapeLikePattern(fullNormalized);
    final sql = StringBuffer('''
SELECT m.doc_rowid,
       m.entity_type,
       m.entity_id,
       m.source_type,
       m.title_norm,
       m.subtitle_norm,
       m.extra_norm,
       CASE
         WHEN m.title_norm = ? THEN 0.0
         WHEN m.title_norm LIKE ? ESCAPE '!' THEN 1.0
         WHEN m.title_norm LIKE ? ESCAPE '!' THEN 2.0
         WHEN m.subtitle_norm LIKE ? ESCAPE '!' THEN 3.0
         ELSE 4.0
       END AS rank_score
FROM search_docs_meta m
WHERE 1 = 1
''');
    args.addAll(<Object?>[
      fullNormalized,
      '$escapedFull%',
      '%$escapedFull%',
      '%$escapedFull%',
    ]);

    if (scope == SearchScope.personal) {
      sql.write(" AND m.source_type = 'local'");
    }
    if (entityType != null) {
      sql.write(' AND m.entity_type = ?');
      args.add(entityType.dbValue);
    }

    for (final term in terms) {
      final likeArg = '%${escapeLikePattern(term)}%';
      sql.write(
        " AND (m.title_norm LIKE ? ESCAPE '!' "
        "OR m.subtitle_norm LIKE ? ESCAPE '!' "
        "OR m.extra_norm LIKE ? ESCAPE '!')",
      );
      args.addAll(<Object?>[likeArg, likeArg, likeArg]);
    }

    sql.write(
      ' ORDER BY rank_score ASC, m.entity_type ASC, m.entity_id ASC '
      'LIMIT ? OFFSET ?;',
    );
    args.addAll(<Object?>[limit, offset]);

    final rows = await selectMaps(sql.toString(), args);
    return rows.map(SearchMatchRow.fromMap).toList(growable: false);
  }

  /// Upserts a non-empty recent search entry in [scopeBucket] (`'music'` or
  /// `'settings'`), guaranteeing strictly increasing `searched_at_ms` within
  /// the bucket and trimming to 20 (`music`) or 10 (`settings`) in the same
  /// transaction (§7 P13 A).
  Future<void> recordRecentSearch({
    required String scopeBucket,
    required String queryRaw,
    required String queryNorm,
    int? nowMs,
  }) async {
    final trimmedRaw = queryRaw.trim();
    final trimmedNorm = queryNorm.trim();
    if (trimmedRaw.isEmpty || trimmedNorm.isEmpty) return;

    final maxItems = scopeBucket == 'settings' ? 10 : 20;
    final candidateTs = nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    await runWriteTransaction<void>(
      (tx) async {
        final maxRow = await tx.select(
          'SELECT MAX(searched_at_ms) AS max_ts FROM recent_searches '
          'WHERE scope_bucket = ?;',
          <Object?>[scopeBucket],
        );
        final prevMax = maxRow.isEmpty ? null : maxRow.first['max_ts'] as int?;
        final effectiveTs =
            prevMax != null && candidateTs <= prevMax
                ? prevMax + 1
                : candidateTs;

        await tx.execute(
          '''
INSERT INTO recent_searches(scope_bucket, query_norm, query_raw, searched_at_ms)
VALUES (?, ?, ?, ?)
ON CONFLICT(scope_bucket, query_norm) DO UPDATE SET
  query_raw = excluded.query_raw,
  searched_at_ms = excluded.searched_at_ms;''',
          <Object?>[scopeBucket, trimmedNorm, trimmedRaw, effectiveTs],
        );

        await tx.update(
          '''
DELETE FROM recent_searches
WHERE scope_bucket = ?
  AND query_norm NOT IN (
    SELECT query_norm FROM recent_searches
    WHERE scope_bucket = ?
    ORDER BY searched_at_ms DESC, query_norm ASC
    LIMIT ?
  );''',
          <Object?>[scopeBucket, scopeBucket, maxItems],
        );
      },
      notifyTables: const <String>{'recent_searches'},
      fullSync: false,
    );
  }

  Future<List<RecentSearchRow>> getRecentSearches({
    String scopeBucket = 'music',
  }) async {
    final rows = await selectMaps(
      '''
SELECT scope_bucket, query_norm, query_raw, searched_at_ms
FROM recent_searches
WHERE scope_bucket = ?
ORDER BY searched_at_ms DESC, query_norm ASC;''',
      <Object?>[scopeBucket],
    );
    return rows.map(RecentSearchRow.fromMap).toList(growable: false);
  }

  Stream<List<RecentSearchRow>> watchRecentSearches({
    String scopeBucket = 'music',
  }) {
    return watchTables<List<RecentSearchRow>>(
      const <String>{'recent_searches'},
      () => getRecentSearches(scopeBucket: scopeBucket),
    );
  }

  // -------------------------------------------------------------------------
  // §7 P8 B / P9 A: App Settings Get/Set Helpers
  // -------------------------------------------------------------------------

  Future<String?> getSettingRawJson(String key) async {
    final row = await selectSingleOrNullMap(
      'SELECT value_json FROM app_settings WHERE key = ?;',
      <Object?>[key],
    );
    return row?['value_json'] as String?;
  }

  Future<void> setSettingRawJson(
    String key,
    String valueJson, {
    int? nowMs,
  }) async {
    final ts = nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    await runWriteTransaction<void>(
      (tx) async {
        await tx.execute(
          '''
INSERT INTO app_settings(key, value_json, updated_at_ms)
VALUES (?, ?, ?)
ON CONFLICT(key) DO UPDATE SET
  value_json = excluded.value_json,
  updated_at_ms = excluded.updated_at_ms;''',
          <Object?>[key, valueJson, ts],
        );
      },
      notifyTables: const <String>{'app_settings'},
      fullSync: true,
    );
  }

  Future<Object?> _getDecodedSetting(String key) async {
    final raw = await getSettingRawJson(key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<AppSettingsSnapshot> getSettingsSnapshot() async {
    final rows = await selectMaps('SELECT key, value_json FROM app_settings;');
    final map = <String, Object?>{};
    for (final row in rows) {
      final k = row['key'] as String?;
      final v = row['value_json'] as String?;
      if (k != null && v != null) {
        try {
          map[k] = jsonDecode(v);
        } catch (_) {}
      }
    }

    final homeTab = map[AppSettingKeys.defaultHomeTab];
    final libCols = map[AppSettingKeys.libraryColumns];
    final srcCols = map[AppSettingKeys.sourcesColumns];
    final welcome = map[AppSettingKeys.welcomeCompleted];
    final theme = map[AppSettingKeys.themeMode];
    final resume = map[AppSettingKeys.resumeToPosition];
    final retention = map[AppSettingKeys.recoveryRetentionDays];
    final cacheMb = map[AppSettingKeys.cacheLimitMb];
    final instanceId = map[AppSettingKeys.dbInstanceId];

    return AppSettingsSnapshot(
      defaultHomeTab:
          homeTab is String && kValidHomeTabs.contains(homeTab)
              ? homeTab
              : 'sources',
      libraryColumns:
          libCols is int && kValidGridColumns.contains(libCols) ? libCols : 2,
      sourcesColumns:
          srcCols is int && kValidGridColumns.contains(srcCols) ? srcCols : 2,
      welcomeCompleted: welcome is bool ? welcome : false,
      themeMode:
          theme is String && kValidThemeModes.contains(theme)
              ? theme
              : 'system',
      resumeToPosition: resume is bool ? resume : false,
      recoveryRetentionDays:
          retention is int && kValidRecoveryRetentionDays.contains(retention)
              ? retention
              : 30,
      cacheLimitMb:
          cacheMb is int &&
                  cacheMb >= kMinCacheLimitMb &&
                  cacheMb <= kMaxCacheLimitMb
              ? cacheMb
              : 1024,
      dbInstanceId: instanceId is String ? instanceId : null,
    );
  }

  Stream<AppSettingsSnapshot> watchSettingsSnapshot() {
    return watchTables<AppSettingsSnapshot>(
      const <String>{'app_settings'},
      getSettingsSnapshot,
    );
  }

  Future<String> getDefaultHomeTab() async {
    final v = await _getDecodedSetting(AppSettingKeys.defaultHomeTab);
    return v is String && kValidHomeTabs.contains(v) ? v : 'sources';
  }

  Future<void> setDefaultHomeTab(String tab) async {
    if (!kValidHomeTabs.contains(tab)) {
      throw ArgumentError.value(tab, 'tab', 'Unsupported default_home_tab');
    }
    await setSettingRawJson(AppSettingKeys.defaultHomeTab, jsonEncode(tab));
  }

  Future<int> getLibraryColumns() async {
    final v = await _getDecodedSetting(AppSettingKeys.libraryColumns);
    return v is int && kValidGridColumns.contains(v) ? v : 2;
  }

  Future<void> setLibraryColumns(int columns) async {
    if (!kValidGridColumns.contains(columns)) {
      throw ArgumentError.value(
        columns,
        'columns',
        'library_columns must be 2, 3, or 5',
      );
    }
    await setSettingRawJson(AppSettingKeys.libraryColumns, jsonEncode(columns));
  }

  Future<int> getSourcesColumns() async {
    final v = await _getDecodedSetting(AppSettingKeys.sourcesColumns);
    return v is int && kValidGridColumns.contains(v) ? v : 2;
  }

  Future<void> setSourcesColumns(int columns) async {
    if (!kValidGridColumns.contains(columns)) {
      throw ArgumentError.value(
        columns,
        'columns',
        'sources_columns must be 2, 3, or 5',
      );
    }
    await setSettingRawJson(AppSettingKeys.sourcesColumns, jsonEncode(columns));
  }

  Future<bool> getWelcomeCompleted() async {
    final v = await _getDecodedSetting(AppSettingKeys.welcomeCompleted);
    return v is bool ? v : false;
  }

  Future<void> setWelcomeCompleted(bool completed) async {
    await setSettingRawJson(
      AppSettingKeys.welcomeCompleted,
      jsonEncode(completed),
    );
  }

  Future<String> getThemeMode() async {
    final v = await _getDecodedSetting(AppSettingKeys.themeMode);
    return v is String && kValidThemeModes.contains(v) ? v : 'system';
  }

  Future<void> setThemeMode(String mode) async {
    if (!kValidThemeModes.contains(mode)) {
      throw ArgumentError.value(mode, 'mode', 'Unsupported theme_mode');
    }
    await setSettingRawJson(AppSettingKeys.themeMode, jsonEncode(mode));
  }

  Future<bool> getResumeToPosition() async {
    final v = await _getDecodedSetting(AppSettingKeys.resumeToPosition);
    return v is bool ? v : false;
  }

  Future<void> setResumeToPosition(bool enabled) async {
    await setSettingRawJson(
      AppSettingKeys.resumeToPosition,
      jsonEncode(enabled),
    );
  }

  Future<int> getRecoveryRetentionDays() async {
    final v = await _getDecodedSetting(AppSettingKeys.recoveryRetentionDays);
    return v is int && kValidRecoveryRetentionDays.contains(v) ? v : 30;
  }

  Future<void> setRecoveryRetentionDays(int days) async {
    if (!kValidRecoveryRetentionDays.contains(days)) {
      throw ArgumentError.value(
        days,
        'days',
        'recovery_retention_days must be 7, 30, 90, or 180',
      );
    }
    await setSettingRawJson(
      AppSettingKeys.recoveryRetentionDays,
      jsonEncode(days),
    );
  }

  Future<int> getCacheLimitMb() async {
    final v = await _getDecodedSetting(AppSettingKeys.cacheLimitMb);
    return v is int && v >= kMinCacheLimitMb && v <= kMaxCacheLimitMb
        ? v
        : 1024;
  }

  Future<void> setCacheLimitMb(int limitMb) async {
    if (limitMb < kMinCacheLimitMb || limitMb > kMaxCacheLimitMb) {
      throw ArgumentError.value(
        limitMb,
        'limitMb',
        'cache_limit_mb must be between $kMinCacheLimitMb and $kMaxCacheLimitMb',
      );
    }
    await setSettingRawJson(AppSettingKeys.cacheLimitMb, jsonEncode(limitMb));
  }

  Future<String?> getDbInstanceId() async {
    final v = await _getDecodedSetting(AppSettingKeys.dbInstanceId);
    return v is String ? v : null;
  }
}

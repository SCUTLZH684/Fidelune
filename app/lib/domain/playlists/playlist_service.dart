import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:uuid/uuid.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../categories/category_service.dart' show TargetDriftException;
import '../identity/path_and_identity.dart';

export '../categories/category_service.dart' show TargetDriftException;

const Uuid _uuid = Uuid();

/// Virtual playlist identifier for the built-in Play History entry (`播放历史`).
const String kVirtualPlayHistoryPlaylistId = 'virtual_play_history';

/// Fixed display name for the built-in Play History entry.
const String kVirtualPlayHistoryDisplayName = '播放历史';

/// Fixed display name for the built-in Favorites playlist.
const String kSystemFavoritesDisplayName = '收藏';

/// Grayed playlist row labels per `V1_PRODUCT_RULES.md` M2.2 (`P6 C`) and
/// `UX_INTERACTION_SPEC.md` §歌单批量调序.
abstract final class PlaylistUnavailableLabels {
  static const String removedFromLibrary = '已从曲库移除';
  static const String missingSourceFile = '原始文件缺失';
  static const String unreadableFile = '文件无法读取';
  static const String unavailable = '当前不可播放';
}

/// Thrown when attempting to rename, delete, or misuse a protected system
/// playlist (`sys_favorites` or virtual `播放历史`).
@immutable
class ProtectedPlaylistException implements Exception {
  const ProtectedPlaylistException(this.message);

  final String message;

  @override
  String toString() => 'ProtectedPlaylistException: $message';
}

/// Thrown when a playlist name is empty or uses a reserved system name
/// (`'收藏'`, `'播放历史'`).
@immutable
class PlaylistValidationException implements Exception {
  const PlaylistValidationException(this.message);

  final String message;

  @override
  String toString() => 'PlaylistValidationException: $message';
}

/// Thrown when creating or renaming a playlist collides with an existing
/// normalized playlist name (`playlists.name_norm`).
@immutable
class PlaylistNameConflictException implements Exception {
  const PlaylistNameConflictException({
    required this.name,
    required this.nameNorm,
    required this.existingPlaylistId,
  });

  final String name;
  final String nameNorm;
  final String existingPlaylistId;

  @override
  String toString() =>
      'PlaylistNameConflictException: Playlist "$name" (norm="$nameNorm") '
      'already exists (id=$existingPlaylistId).';
}

/// Playlist cover rendering mode per `V1_PRODUCT_RULES.md` M2.5 (`P12 A`).
enum PlaylistCoverKind {
  empty,
  single,
  quad,
}

/// Resolved playlist cover specification (`P12 A`):
/// - Follows saved `sort_order` (unaffected by temporary UI sorts).
/// - Skips missing/empty and duplicate `artwork_sha256` values.
/// - 4 distinct covers -> [PlaylistCoverKind.quad] (4 SHAs).
/// - 1–3 distinct covers -> [PlaylistCoverKind.single] (first SHA).
/// - 0 covers -> [PlaylistCoverKind.empty].
@immutable
class PlaylistCoverSpec {
  const PlaylistCoverSpec.empty()
      : kind = PlaylistCoverKind.empty,
        artworkSha256s = const <String>[];

  PlaylistCoverSpec.single(String sha256)
      : kind = PlaylistCoverKind.single,
        artworkSha256s = List<String>.unmodifiable(<String>[sha256]);

  PlaylistCoverSpec.quad(List<String> fourSha256s)
      : assert(fourSha256s.length == 4),
        kind = PlaylistCoverKind.quad,
        artworkSha256s = List<String>.unmodifiable(fourSha256s);

  factory PlaylistCoverSpec.fromOrderedArtworkShas(
    Iterable<String?> orderedArtworkShas,
  ) {
    final distinct = <String>[];
    final seen = <String>{};
    for (final raw in orderedArtworkShas) {
      if (raw == null || raw.isEmpty) continue;
      if (seen.add(raw)) {
        distinct.add(raw);
        if (distinct.length == 4) break;
      }
    }
    if (distinct.length == 4) {
      return PlaylistCoverSpec.quad(distinct);
    }
    if (distinct.isNotEmpty) {
      return PlaylistCoverSpec.single(distinct.first);
    }
    return const PlaylistCoverSpec.empty();
  }

  final PlaylistCoverKind kind;
  final List<String> artworkSha256s;

  String? get primaryArtworkSha256 =>
      artworkSha256s.isEmpty ? null : artworkSha256s.first;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaylistCoverSpec &&
            kind == other.kind &&
            const ListEquality<String>().equals(
              artworkSha256s,
              other.artworkSha256s,
            );
  }

  @override
  int get hashCode =>
      Object.hash(kind, const ListEquality<String>().hash(artworkSha256s));

  @override
  String toString() => 'PlaylistCoverSpec($kind, $artworkSha256s)';
}

/// Classification of entries returned by [PlaylistService.listPlaylists].
enum PlaylistEntryKind {
  systemFavorites,
  virtualPlayHistory,
  custom,
}

/// Summary card projection for system `sys_favorites`, virtual `播放历史`, and
/// user custom playlists.
@immutable
class PlaylistSummary {
  const PlaylistSummary({
    required this.playlistId,
    required this.name,
    required this.kind,
    required this.isSystem,
    required this.isVirtual,
    required this.itemCount,
    required this.playableItemCount,
    required this.totalDurationMs,
    required this.coverSpec,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.row,
  });

  final String playlistId;
  final String name;
  final PlaylistEntryKind kind;
  final bool isSystem;
  final bool isVirtual;
  final int itemCount;
  final int playableItemCount;
  final int totalDurationMs;
  final PlaylistCoverSpec coverSpec;
  final int createdAtMs;
  final int updatedAtMs;
  final PlaylistRow? row;

  bool get canRename => kind == PlaylistEntryKind.custom;
  bool get canDelete => kind == PlaylistEntryKind.custom;
  bool get canAcceptBatchAppend => kind == PlaylistEntryKind.custom;
  bool get canReorder =>
      kind == PlaylistEntryKind.custom ||
      kind == PlaylistEntryKind.systemFavorites;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaylistSummary &&
            playlistId == other.playlistId &&
            name == other.name &&
            kind == other.kind &&
            isSystem == other.isSystem &&
            isVirtual == other.isVirtual &&
            itemCount == other.itemCount &&
            playableItemCount == other.playableItemCount &&
            totalDurationMs == other.totalDurationMs &&
            coverSpec == other.coverSpec &&
            createdAtMs == other.createdAtMs &&
            updatedAtMs == other.updatedAtMs &&
            row == other.row;
  }

  @override
  int get hashCode => Object.hash(
        playlistId,
        name,
        kind,
        isSystem,
        isVirtual,
        itemCount,
        playableItemCount,
        totalDurationMs,
        coverSpec,
        createdAtMs,
        updatedAtMs,
        row,
      );
}

/// Sort options for viewing a playlist (`V1_PRODUCT_RULES.md` M2.5).
///
/// Only [customOrder] reflects the saved `sort_order`; all other options are
/// temporary view-only sorts that never mutate `sort_order` or `PlaylistCoverSpec`.
enum PlaylistSortOption {
  customOrder,
  trackTitle,
  artist,
  albumTitle,
  addedAt,
}

/// Playability and gray-row classification for an entry in a playlist (`P6 C`).
enum PlaylistItemAvailability {
  playable,
  removedFromLibrary,
  missingSourceFile,
  unreadableFile,
  otherUnavailable,
}

/// Hydrated playlist item view including gray-row classification & reason label.
@immutable
class PlaylistTrackItem {
  const PlaylistTrackItem({
    required this.item,
    required this.availability,
    this.unavailableReasonLabel,
    this.isFavorited = false,
  });

  final PlaylistItemView item;
  final PlaylistItemAvailability availability;
  final String? unavailableReasonLabel;
  final bool isFavorited;

  int get itemId => item.itemId;
  String get playlistId => item.playlistId;
  String get trackId => item.trackId;
  int get sortOrder => item.sortOrder;
  int get addedAtMs => item.addedAtMs;
  TrackRow get track => item.track;
  PhysicalFileRow get file => item.file;
  String? get nativeAlbumTitle => item.nativeAlbumTitle;
  String? get nativeAlbumStatus => item.nativeAlbumStatus;

  bool get isPlayable => availability == PlaylistItemAvailability.playable;
  bool get isGrayed => !isPlayable;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PlaylistTrackItem &&
            item == other.item &&
            availability == other.availability &&
            unavailableReasonLabel == other.unavailableReasonLabel &&
            isFavorited == other.isFavorited;
  }

  @override
  int get hashCode =>
      Object.hash(item, availability, unavailableReasonLabel, isFavorited);
}

/// Result of an audit-09 multi-target batch append to ordinary playlists.
@immutable
class BatchAddToPlaylistsResult {
  const BatchAddToPlaylistsResult({
    required this.targetTrackCount,
    required this.addedCountByPlaylistId,
    required this.skippedCountByPlaylistId,
    this.createdPlaylists = const <PlaylistRow>[],
  });

  final int targetTrackCount;
  final Map<String, int> addedCountByPlaylistId;
  final Map<String, int> skippedCountByPlaylistId;
  final List<PlaylistRow> createdPlaylists;

  int get totalAddedCount =>
      addedCountByPlaylistId.values.fold<int>(0, (sum, v) => sum + v);

  int get totalSkippedCount =>
      skippedCountByPlaylistId.values.fold<int>(0, (sum, v) => sum + v);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is BatchAddToPlaylistsResult &&
            targetTrackCount == other.targetTrackCount &&
            const MapEquality<String, int>().equals(
              addedCountByPlaylistId,
              other.addedCountByPlaylistId,
            ) &&
            const MapEquality<String, int>().equals(
              skippedCountByPlaylistId,
              other.skippedCountByPlaylistId,
            ) &&
            const ListEquality<PlaylistRow>().equals(
              createdPlaylists,
              other.createdPlaylists,
            );
  }

  @override
  int get hashCode => Object.hash(
        targetTrackCount,
        const MapEquality<String, int>().hash(addedCountByPlaylistId),
        const MapEquality<String, int>().hash(skippedCountByPlaylistId),
        const ListEquality<PlaylistRow>().hash(createdPlaylists),
      );
}

/// Token returned by [PlaylistService.reorderPlaylistBatch] enabling safe,
/// conflict-checked undo within the undo window (`V1_PRODUCT_RULES.md` M2.5).
@immutable
class ReorderUndoToken {
  const ReorderUndoToken({
    required this.playlistId,
    required this.previousOrder,
    required this.expectedNewOrder,
    required this.createdAtMs,
    this.undoWindowMs = PlaylistService.kDefaultUndoWindowMs,
  });

  final String playlistId;
  final List<String> previousOrder;
  final List<String> expectedNewOrder;
  final int createdAtMs;
  final int undoWindowMs;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ReorderUndoToken &&
            playlistId == other.playlistId &&
            const ListEquality<String>().equals(
              previousOrder,
              other.previousOrder,
            ) &&
            const ListEquality<String>().equals(
              expectedNewOrder,
              other.expectedNewOrder,
            ) &&
            createdAtMs == other.createdAtMs &&
            undoWindowMs == other.undoWindowMs;
  }

  @override
  int get hashCode => Object.hash(
        playlistId,
        const ListEquality<String>().hash(previousOrder),
        const ListEquality<String>().hash(expectedNewOrder),
        createdAtMs,
        undoWindowMs,
      );
}

enum UndoReorderStatus {
  undone,
  expired,
  conflict,
  playlistNotFound,
}

@immutable
class UndoReorderResult {
  const UndoReorderResult({
    required this.status,
    required this.playlistId,
    this.detail,
  });

  final UndoReorderStatus status;
  final String playlistId;
  final String? detail;

  bool get isSuccess => status == UndoReorderStatus.undone;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is UndoReorderResult &&
            status == other.status &&
            playlistId == other.playlistId &&
            detail == other.detail;
  }

  @override
  int get hashCode => Object.hash(status, playlistId, detail);
}

/// Domain service for system Favorites, virtual Play History, custom playlists,
/// `P12 A` covers, audit-09 multi-target batch append, and batch drag reorder +
/// conflict-safe undo (`DATA_AND_MODULE_DESIGN.md` §5, `V1_PRODUCT_RULES.md`
/// M2.5, `P12 A`, `P6 C`).
class PlaylistService {
  PlaylistService(this._db);

  final FideluneDatabase _db;

  /// Sparse `sort_order` step size per `DATA_AND_MODULE_DESIGN.md` §5.
  static const int kSparseSortStep = 1024;

  /// Default 5-second undo window per `V1_PRODUCT_RULES.md` M2.5.
  static const int kDefaultUndoWindowMs = 5000;

  static const Set<String> _playlistWatchTables = <String>{
    'playlists',
    'playlist_items',
    'play_history',
    'tracks',
    'physical_files',
    'albums',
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
  // Playlist Summaries & P12 A Covers
  // -------------------------------------------------------------------------

  /// Lists system `sys_favorites`, virtual `播放历史` summary, and custom
  /// playlists ordered by `created_at_ms DESC, playlist_id ASC`, each with a
  /// resolved `P12 A` [PlaylistCoverSpec] computed strictly along saved order.
  Future<List<PlaylistSummary>> listPlaylists() async {
    final dbPlaylists = await _db.selectMaps('''
SELECT * FROM playlists
ORDER BY is_system DESC, created_at_ms DESC, playlist_id ASC;''');

    final summaries = <PlaylistSummary>[];

    PlaylistRow? favoritesRow;
    final customRows = <PlaylistRow>[];
    for (final map in dbPlaylists) {
      final row = PlaylistRow.fromMap(map);
      if (row.playlistId == kSystemFavoritesPlaylistId) {
        favoritesRow = row;
      } else if (!row.isSystem) {
        customRows.add(row);
      }
    }

    if (favoritesRow != null) {
      summaries.add(
        await _buildDbPlaylistSummary(
          favoritesRow,
          kind: PlaylistEntryKind.systemFavorites,
        ),
      );
    }

    summaries.add(await _buildVirtualPlayHistorySummary());

    for (final custom in customRows) {
      summaries.add(
        await _buildDbPlaylistSummary(
          custom,
          kind: PlaylistEntryKind.custom,
        ),
      );
    }

    return List<PlaylistSummary>.unmodifiable(summaries);
  }

  /// Reactive stream of all playlists including `sys_favorites`, virtual
  /// `播放历史`, and custom playlists.
  Stream<List<PlaylistSummary>> watchPlaylists() {
    return _db.watchTables<List<PlaylistSummary>>(
      _playlistWatchTables,
      listPlaylists,
    );
  }

  /// Computes the `P12 A` [PlaylistCoverSpec] for [playlistId] strictly along
  /// its saved order (never affected by temporary sorts).
  Future<PlaylistCoverSpec> getPlaylistCoverSpec(String playlistId) async {
    if (playlistId == kVirtualPlayHistoryPlaylistId) {
      final rows = await _db.selectMaps('''
SELECT COALESCE(
         NULLIF(t.artwork_sha256, ''),
         NULLIF(pf.artwork_sha256, ''),
         NULLIF(na.cover_artwork_sha256, '')
       ) AS cover_sha
FROM play_history h
JOIN tracks t ON t.track_id = h.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
ORDER BY h.played_at_ms DESC, h.history_id DESC;''');
      return PlaylistCoverSpec.fromOrderedArtworkShas(
        rows.map((r) => r['cover_sha'] as String?),
      );
    }

    final rows = await _db.selectMaps(
      '''
SELECT COALESCE(
         NULLIF(t.artwork_sha256, ''),
         NULLIF(pf.artwork_sha256, ''),
         NULLIF(na.cover_artwork_sha256, '')
       ) AS cover_sha
FROM playlist_items pi
JOIN tracks t ON t.track_id = pi.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
WHERE pi.playlist_id = ?
ORDER BY pi.sort_order ASC, pi.item_id ASC;''',
      <Object?>[playlistId],
    );
    return PlaylistCoverSpec.fromOrderedArtworkShas(
      rows.map((r) => r['cover_sha'] as String?),
    );
  }

  // -------------------------------------------------------------------------
  // Playlist Tracks (Including Grayed Rows per P6 C)
  // -------------------------------------------------------------------------

  /// Returns all items in [playlistId] sorted by [sort], preserving grayed rows
  /// with exact `P6 C` labels (`已从曲库移除` / `原始文件缺失`).
  Future<List<PlaylistTrackItem>> getPlaylistTracks(
    String playlistId, {
    PlaylistSortOption sort = PlaylistSortOption.customOrder,
  }) async {
    final String orderByClause;
    switch (sort) {
      case PlaylistSortOption.customOrder:
        orderByClause = 'ORDER BY pi.sort_order ASC, pi.item_id ASC';
      case PlaylistSortOption.trackTitle:
        orderByClause =
            'ORDER BY t.title_raw COLLATE NOCASE ASC, pi.sort_order ASC, '
            'pi.item_id ASC';
      case PlaylistSortOption.artist:
        orderByClause =
            'ORDER BY t.artist_raw COLLATE NOCASE ASC, '
            't.title_raw COLLATE NOCASE ASC, pi.sort_order ASC, pi.item_id ASC';
      case PlaylistSortOption.albumTitle:
        orderByClause =
            'ORDER BY na.title_display COLLATE NOCASE ASC, '
            't.disc_number ASC, t.track_number ASC, pi.sort_order ASC, '
            'pi.item_id ASC';
      case PlaylistSortOption.addedAt:
        orderByClause =
            'ORDER BY pi.added_at_ms DESC, pi.sort_order ASC, pi.item_id ASC';
    }

    final rows = await _db.selectMaps(
      '''
SELECT pi.item_id,
       pi.playlist_id,
       pi.track_id,
       pi.sort_order,
       pi.added_at_ms,
       $_kTrackJoinColumnsSql,
       na.title_display AS native_album_title,
       na.status        AS native_album_status,
       EXISTS(
         SELECT 1 FROM playlist_items fav
         WHERE fav.playlist_id = '$kSystemFavoritesPlaylistId'
           AND fav.track_id = t.track_id
       ) AS is_favorited
FROM playlist_items pi
JOIN tracks t ON t.track_id = pi.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
WHERE pi.playlist_id = ?
$orderByClause;''',
      <Object?>[playlistId],
    );

    return List<PlaylistTrackItem>.unmodifiable(
      rows.map((row) {
        final item = PlaylistItemView(
          itemId: (row['item_id'] as int?) ?? 0,
          playlistId: (row['playlist_id'] as String?) ?? playlistId,
          trackId: (row['track_id'] as String?) ?? '',
          sortOrder: (row['sort_order'] as int?) ?? 0,
          addedAtMs: (row['added_at_ms'] as int?) ?? 0,
          track: TrackRow.fromMap(row, prefix: 't_'),
          file: PhysicalFileRow.fromMap(row, prefix: 'pf_'),
          nativeAlbumTitle: row['native_album_title'] as String?,
          nativeAlbumStatus: row['native_album_status'] as String?,
        );
        final classification = _classifyAvailability(item);
        return PlaylistTrackItem(
          item: item,
          availability: classification.availability,
          unavailableReasonLabel: classification.label,
          isFavorited: ((row['is_favorited'] as int?) ?? 0) != 0,
        );
      }),
    );
  }

  /// Reactive stream of playlist tracks for [playlistId] with [sort].
  Stream<List<PlaylistTrackItem>> watchPlaylistTracks(
    String playlistId, {
    PlaylistSortOption sort = PlaylistSortOption.customOrder,
  }) {
    return _db.watchTables<List<PlaylistTrackItem>>(
      const <String>{'playlist_items', 'tracks', 'physical_files', 'albums'},
      () => getPlaylistTracks(playlistId, sort: sort),
    );
  }

  // -------------------------------------------------------------------------
  // Playlist CRUD (Protected System Playlists + FTS Sync)
  // -------------------------------------------------------------------------

  /// Creates a custom playlist after validating non-empty, non-reserved
  /// (`'收藏'`, `'播放历史'`), and unique normalized name, syncing
  /// `search_docs_meta`.
  Future<PlaylistRow> createPlaylist(
    String name, {
    int? nowMs,
  }) async {
    final validated = _validateCustomPlaylistName(name);
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<PlaylistRow>(
      (tx) async {
        final row = await _createPlaylistInsideTx(
          tx,
          displayName: validated.displayName,
          nameNorm: validated.nameNorm,
          nowMs: effectiveNowMs,
        );
        tx.markTablesChanged(const <String>['playlists', 'search_docs_meta']);
        return row;
      },
      fullSync: true,
    );
  }

  /// Renames a custom playlist, strictly protecting `sys_favorites` and virtual
  /// `播放历史`, rejecting empty/reserved/duplicate names, and syncing
  /// `search_docs_meta`.
  Future<PlaylistRow> renamePlaylist(
    String playlistId,
    String name, {
    int? nowMs,
  }) async {
    _rejectProtectedPlaylist(playlistId, 'rename');
    final validated = _validateCustomPlaylistName(name);
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<PlaylistRow>(
      (tx) async {
        final existingRows = await tx.select(
          'SELECT * FROM playlists WHERE playlist_id = ?;',
          <Object?>[playlistId],
        );
        if (existingRows.isEmpty) {
          throw StateError('Playlist not found: $playlistId');
        }
        final existing = PlaylistRow.fromMap(existingRows.first);
        if (existing.isSystem) {
          throw ProtectedPlaylistException(
            'Cannot rename protected system playlist "$playlistId".',
          );
        }

        final duplicateRows = await tx.select(
          'SELECT playlist_id FROM playlists '
          'WHERE name_norm = ? AND playlist_id <> ?;',
          <Object?>[validated.nameNorm, playlistId],
        );
        if (duplicateRows.isNotEmpty) {
          throw PlaylistNameConflictException(
            name: validated.displayName,
            nameNorm: validated.nameNorm,
            existingPlaylistId: duplicateRows.first['playlist_id']! as String,
          );
        }

        await tx.update(
          'UPDATE playlists SET name = ?, name_norm = ?, updated_at_ms = ? '
          'WHERE playlist_id = ?;',
          <Object?>[
            validated.displayName,
            validated.nameNorm,
            effectiveNowMs,
            playlistId,
          ],
        );

        await _upsertPlaylistSearchDoc(
          tx,
          playlistId: playlistId,
          nameNorm: validated.nameNorm,
        );

        tx.markTablesChanged(const <String>['playlists', 'search_docs_meta']);

        return PlaylistRow(
          playlistId: existing.playlistId,
          name: validated.displayName,
          nameNorm: validated.nameNorm,
          isSystem: existing.isSystem,
          systemKind: existing.systemKind,
          createdAtMs: existing.createdAtMs,
          updatedAtMs: effectiveNowMs,
        );
      },
      fullSync: true,
    );
  }

  /// Deletes a custom playlist, strictly protecting `sys_favorites` and virtual
  /// `播放历史`, and removing it from `search_docs_meta`.
  Future<void> deletePlaylist(String playlistId) async {
    _rejectProtectedPlaylist(playlistId, 'delete');

    await _db.runWriteTransaction<void>(
      (tx) async {
        final existingRows = await tx.select(
          'SELECT is_system FROM playlists WHERE playlist_id = ?;',
          <Object?>[playlistId],
        );
        if (existingRows.isEmpty) {
          throw StateError('Playlist not found: $playlistId');
        }
        final isSystem = ((existingRows.first['is_system'] as int?) ?? 0) != 0;
        if (isSystem) {
          throw ProtectedPlaylistException(
            'Cannot delete protected system playlist "$playlistId".',
          );
        }

        await tx.update(
          'DELETE FROM playlists WHERE playlist_id = ?;',
          <Object?>[playlistId],
        );
        await tx.update(
          "DELETE FROM search_docs_meta WHERE entity_type = 'playlist' "
          'AND entity_id = ?;',
          <Object?>[playlistId],
        );

        tx.markTablesChanged(
          const <String>['playlists', 'playlist_items', 'search_docs_meta'],
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Audit 09: Multi-Target Batch Append & Single-Row Removal
  // -------------------------------------------------------------------------

  /// Appends [trackIds] to one or more ordinary playlists in a SINGLE atomic
  /// write transaction (audit 09):
  /// - Rejects `sys_favorites` and `virtual_play_history` as ordinary targets.
  /// - Rechecks every target track is still active and every target playlist
  ///   still exists & is non-system inside the transaction; rolls back entirely
  ///   on any conflict or drift ([TargetDriftException] /
  ///   [ProtectedPlaylistException] / [PlaylistNameConflictException]).
  /// - Deduplicates preserving existing items' `sort_order` and `added_at_ms`.
  /// - Appends missing tracks in input order at the end using sparse step 1024.
  /// - Optionally creates [createNewPlaylistNames] in the exact same atomic
  ///   transaction so newly created playlists and existing targets commit or
  ///   roll back together.
  Future<BatchAddToPlaylistsResult> addTracksToPlaylists({
    required List<String> trackIds,
    required List<String> playlistIds,
    List<String> createNewPlaylistNames = const <String>[],
    int? nowMs,
  }) async {
    final dedupTracks = _dedupePreservingOrder(trackIds);
    final dedupPlaylists = _dedupePreservingOrder(playlistIds);

    if (dedupTracks.isEmpty) {
      throw ArgumentError.value(
        trackIds,
        'trackIds',
        'trackIds must contain at least one track.',
      );
    }
    if (dedupPlaylists.isEmpty && createNewPlaylistNames.isEmpty) {
      throw ArgumentError(
        'At least one target playlistId or createNewPlaylistNames entry is '
        'required.',
      );
    }

    for (final pid in dedupPlaylists) {
      _rejectProtectedPlaylist(pid, 'batch-append to');
    }

    // Validate new playlist names up-front and check for internal duplicates.
    final validatedNewNames = <({String displayName, String nameNorm})>[];
    final seenNewNorms = <String>{};
    for (final rawName in createNewPlaylistNames) {
      final validated = _validateCustomPlaylistName(rawName);
      if (!seenNewNorms.add(validated.nameNorm)) {
        throw PlaylistNameConflictException(
          name: validated.displayName,
          nameNorm: validated.nameNorm,
          existingPlaylistId: '',
        );
      }
      validatedNewNames.add(validated);
    }

    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<BatchAddToPlaylistsResult>(
      (tx) async {
        // 1. Recheck all target tracks are active with active native albums.
        final activeTrackRows = await tx.select(
          '''
SELECT t.track_id
FROM tracks t
JOIN albums na ON na.album_id = t.native_album_id
WHERE t.track_id IN (${_placeholders(dedupTracks.length)})
  AND t.status = 'active'
  AND na.status = 'active';''',
          dedupTracks,
        );
        final activeTrackSet = <String>{
          for (final r in activeTrackRows) r['track_id']! as String,
        };
        if (activeTrackSet.length != dedupTracks.length) {
          final missing = dedupTracks
              .where((id) => !activeTrackSet.contains(id))
              .toList(growable: false);
          throw TargetDriftException(
            'Batch add to playlists aborted: ${missing.length} track(s) are '
            'no longer active.',
            missingOrInactiveTrackIds: missing,
          );
        }

        // 2. Recheck all existing target playlists exist and are non-system.
        if (dedupPlaylists.isNotEmpty) {
          final playlistRows = await tx.select(
            'SELECT playlist_id, is_system FROM playlists '
            'WHERE playlist_id IN (${_placeholders(dedupPlaylists.length)});',
            dedupPlaylists,
          );
          final foundMap = <String, bool>{
            for (final r in playlistRows)
              r['playlist_id']! as String: ((r['is_system'] as int?) ?? 0) != 0,
          };
          final missingPlaylists = dedupPlaylists
              .where((id) => !foundMap.containsKey(id))
              .toList(growable: false);
          if (missingPlaylists.isNotEmpty) {
            throw TargetDriftException(
              'Batch add to playlists aborted: ${missingPlaylists.length} '
              'target playlist(s) no longer exist.',
              driftedEntityIds: missingPlaylists,
            );
          }
          for (final entry in foundMap.entries) {
            if (entry.value) {
              throw ProtectedPlaylistException(
                'Cannot batch-append to protected system playlist '
                '"${entry.key}".',
              );
            }
          }
        }

        // 3. Create any requested new playlists atomically in the same tx.
        final createdPlaylists = <PlaylistRow>[];
        final allTargetPlaylistIds = <String>[...dedupPlaylists];
        for (final spec in validatedNewNames) {
          final created = await _createPlaylistInsideTx(
            tx,
            displayName: spec.displayName,
            nameNorm: spec.nameNorm,
            nowMs: effectiveNowMs,
          );
          createdPlaylists.add(created);
          allTargetPlaylistIds.add(created.playlistId);
        }

        // 4. Append missing tracks in order at end of each target playlist.
        final addedCountByPlaylist = <String, int>{};
        final skippedCountByPlaylist = <String, int>{};
        var anyItemInserted = false;

        for (final pid in allTargetPlaylistIds) {
          final existingItems = await tx.select(
            'SELECT track_id, sort_order FROM playlist_items '
            'WHERE playlist_id = ?;',
            <Object?>[pid],
          );
          final existingTrackIds = <String>{};
          var maxSortOrder = 0;
          var hasItems = false;
          for (final item in existingItems) {
            existingTrackIds.add(item['track_id']! as String);
            final sortOrder = (item['sort_order'] as int?) ?? 0;
            if (!hasItems || sortOrder > maxSortOrder) {
              maxSortOrder = sortOrder;
              hasItems = true;
            }
          }

          var nextSortOrder = (hasItems ? maxSortOrder : 0) + kSparseSortStep;
          var added = 0;
          var skipped = 0;

          for (final tid in dedupTracks) {
            if (existingTrackIds.contains(tid)) {
              skipped++;
              continue;
            }
            await tx.insert(
              '''
INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms)
VALUES (?, ?, ?, ?);''',
              <Object?>[pid, tid, nextSortOrder, effectiveNowMs],
            );
            existingTrackIds.add(tid);
            nextSortOrder += kSparseSortStep;
            added++;
            anyItemInserted = true;
          }

          if (added > 0) {
            await tx.update(
              'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
              <Object?>[effectiveNowMs, pid],
            );
          }

          addedCountByPlaylist[pid] = added;
          skippedCountByPlaylist[pid] = skipped;
        }

        if (anyItemInserted) {
          tx.markTablesChanged(const <String>['playlist_items', 'playlists']);
        }
        if (createdPlaylists.isNotEmpty) {
          tx.markTablesChanged(const <String>['playlists', 'search_docs_meta']);
        }

        return BatchAddToPlaylistsResult(
          targetTrackCount: dedupTracks.length,
          addedCountByPlaylistId:
              Map<String, int>.unmodifiable(addedCountByPlaylist),
          skippedCountByPlaylistId:
              Map<String, int>.unmodifiable(skippedCountByPlaylist),
          createdPlaylists: List<PlaylistRow>.unmodifiable(createdPlaylists),
        );
      },
      fullSync: true,
    );
  }

  /// Removes ONLY the `(playlist_id, track_id)` row from `playlist_items`.
  ///
  /// Never clears shared indices (tracks, physical_files, albums, categories,
  /// other playlists, or play history). If invoked on `sys_favorites`, also
  /// increments `tracks.favorite_rev` per §5.
  Future<bool> removeTrackFromPlaylist(
    String playlistId,
    String trackId, {
    int? nowMs,
  }) async {
    if (playlistId == kVirtualPlayHistoryPlaylistId) {
      throw const ProtectedPlaylistException(
        'Use deleteHistoryEntries to remove entries from Play History.',
      );
    }

    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<bool>(
      (tx) async {
        final deleted = await tx.update(
          'DELETE FROM playlist_items '
          'WHERE playlist_id = ? AND track_id = ?;',
          <Object?>[playlistId, trackId],
        );
        if (deleted == 0) {
          return false;
        }

        await tx.update(
          'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
          <Object?>[effectiveNowMs, playlistId],
        );

        if (playlistId == kSystemFavoritesPlaylistId) {
          await tx.update(
            'UPDATE tracks SET favorite_rev = favorite_rev + 1, '
            'updated_at_ms = ? WHERE track_id = ?;',
            <Object?>[effectiveNowMs, trackId],
          );
          tx.markTablesChanged(
            const <String>['playlist_items', 'playlists', 'tracks'],
          );
        } else {
          tx.markTablesChanged(const <String>['playlist_items', 'playlists']);
        }

        return true;
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Batch Drag Reorder & Conflict-Safe Undo (M2.5 / P12 A)
  // -------------------------------------------------------------------------

  /// Moves [selectedTrackIds] (preserving their relative order in [playlistId])
  /// as one contiguous block to [targetIndex] among the remaining unselected
  /// items (`0 <= targetIndex`, clamped to `unselected.length`).
  ///
  /// Works on both custom playlists and `sys_favorites`. Uses sparse
  /// `sort_order` (step 1024) and renumbers cleanly if the integer gap is
  /// exhausted, committing in a single write transaction and returning a
  /// [ReorderUndoToken].
  Future<ReorderUndoToken> reorderPlaylistBatch({
    required String playlistId,
    required List<String> selectedTrackIds,
    required int targetIndex,
    int? nowMs,
    int undoWindowMs = kDefaultUndoWindowMs,
  }) async {
    if (playlistId == kVirtualPlayHistoryPlaylistId) {
      throw const ProtectedPlaylistException(
        'Play History has fixed reverse-chronological order and cannot be '
        'reordered.',
      );
    }
    if (targetIndex < 0) {
      throw RangeError.value(
        targetIndex,
        'targetIndex',
        'targetIndex must be non-negative.',
      );
    }
    final selectedSet = _dedupePreservingOrder(selectedTrackIds).toSet();
    if (selectedSet.isEmpty) {
      throw ArgumentError.value(
        selectedTrackIds,
        'selectedTrackIds',
        'selectedTrackIds must not be empty.',
      );
    }

    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<ReorderUndoToken>(
      (tx) async {
        final playlistRows = await tx.select(
          'SELECT playlist_id FROM playlists WHERE playlist_id = ?;',
          <Object?>[playlistId],
        );
        if (playlistRows.isEmpty) {
          throw StateError('Playlist not found: $playlistId');
        }

        final itemRows = await tx.select(
          '''
SELECT item_id, track_id, sort_order
FROM playlist_items
WHERE playlist_id = ?
ORDER BY sort_order ASC, item_id ASC;''',
          <Object?>[playlistId],
        );

        final previousOrder = <String>[
          for (final r in itemRows) r['track_id']! as String,
        ];
        final presentSet = previousOrder.toSet();
        final missingSelected = selectedSet
            .where((id) => !presentSet.contains(id))
            .toList(growable: false);
        if (missingSelected.isNotEmpty) {
          throw TargetDriftException(
            'Playlist reorder aborted: ${missingSelected.length} selected '
            'track(s) are no longer in playlist "$playlistId".',
            missingOrInactiveTrackIds: missingSelected,
          );
        }

        // Preserve relative order of both selected and unselected items.
        final selectedItems = <({int itemId, String trackId, int sortOrder})>[];
        final unselectedItems =
            <({int itemId, String trackId, int sortOrder})>[];
        for (final r in itemRows) {
          final entry = (
            itemId: r['item_id']! as int,
            trackId: r['track_id']! as String,
            sortOrder: r['sort_order']! as int,
          );
          if (selectedSet.contains(entry.trackId)) {
            selectedItems.add(entry);
          } else {
            unselectedItems.add(entry);
          }
        }

        final insertAt = targetIndex > unselectedItems.length
            ? unselectedItems.length
            : targetIndex;

        final newItems = <({int itemId, String trackId, int sortOrder})>[
          ...unselectedItems.sublist(0, insertAt),
          ...selectedItems,
          ...unselectedItems.sublist(insertAt),
        ];
        final expectedNewOrder =
            newItems.map((e) => e.trackId).toList(growable: false);

        final unchanged = const ListEquality<String>()
            .equals(previousOrder, expectedNewOrder);
        if (!unchanged) {
          final count = selectedItems.length;
          final int? prevOrder =
              insertAt > 0 ? unselectedItems[insertAt - 1].sortOrder : null;
          final int? nextOrder = insertAt < unselectedItems.length
              ? unselectedItems[insertAt].sortOrder
              : null;

          final bool canUseSparseGap;
          final List<int> assignedSparseOrders;

          if (prevOrder != null && nextOrder != null) {
            final gap = nextOrder - prevOrder;
            if (gap - 1 >= count) {
              canUseSparseGap = true;
              assignedSparseOrders = _distributeInGap(
                lowerExclusive: prevOrder,
                upperExclusive: nextOrder,
                count: count,
              );
            } else {
              canUseSparseGap = false;
              assignedSparseOrders = const <int>[];
            }
          } else if (prevOrder != null && nextOrder == null) {
            // Moving to the end: append with step 1024.
            canUseSparseGap = true;
            assignedSparseOrders = List<int>.generate(
              count,
              (i) => prevOrder + (i + 1) * kSparseSortStep,
              growable: false,
            );
          } else if (prevOrder == null && nextOrder != null) {
            // Moving to the start: fit strictly in (0, nextOrder) if space
            // permits; otherwise cleanly renumber the entire playlist.
            if (nextOrder - 1 >= count) {
              canUseSparseGap = true;
              assignedSparseOrders = _distributeInGap(
                lowerExclusive: 0,
                upperExclusive: nextOrder,
                count: count,
              );
            } else {
              canUseSparseGap = false;
              assignedSparseOrders = const <int>[];
            }
          } else {
            // All items in the playlist were selected (no unselected neighbors).
            canUseSparseGap = false;
            assignedSparseOrders = const <int>[];
          }

          if (canUseSparseGap) {
            for (var i = 0; i < selectedItems.length; i++) {
              await tx.update(
                'UPDATE playlist_items SET sort_order = ? '
                'WHERE playlist_id = ? AND track_id = ?;',
                <Object?>[
                  assignedSparseOrders[i],
                  playlistId,
                  selectedItems[i].trackId,
                ],
              );
            }
          } else {
            // Gap exhausted: renumber entire playlist cleanly with step 1024.
            for (var i = 0; i < newItems.length; i++) {
              await tx.update(
                'UPDATE playlist_items SET sort_order = ? '
                'WHERE playlist_id = ? AND track_id = ?;',
                <Object?>[
                  (i + 1) * kSparseSortStep,
                  playlistId,
                  newItems[i].trackId,
                ],
              );
            }
          }

          await tx.update(
            'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
            <Object?>[effectiveNowMs, playlistId],
          );
          tx.markTablesChanged(const <String>['playlist_items', 'playlists']);
        }

        return ReorderUndoToken(
          playlistId: playlistId,
          previousOrder: List<String>.unmodifiable(previousOrder),
          expectedNewOrder: List<String>.unmodifiable(expectedNewOrder),
          createdAtMs: effectiveNowMs,
          undoWindowMs: undoWindowMs,
        );
      },
      fullSync: true,
    );
  }

  /// Atomically restores [ReorderUndoToken.previousOrder] if and only if:
  /// 1. Current time is within [ReorderUndoToken.undoWindowMs] of
  ///    [ReorderUndoToken.createdAtMs].
  /// 2. The playlist's current saved order still matches
  ///    [ReorderUndoToken.expectedNewOrder] (zero concurrent modification).
  Future<UndoReorderResult> undoReorder(
    ReorderUndoToken token, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final elapsed = effectiveNowMs - token.createdAtMs;
    if (elapsed < 0 || elapsed > token.undoWindowMs) {
      return UndoReorderResult(
        status: UndoReorderStatus.expired,
        playlistId: token.playlistId,
        detail: 'Reorder undo window (${token.undoWindowMs} ms) has expired.',
      );
    }

    return _db.runWriteTransaction<UndoReorderResult>(
      (tx) async {
        final playlistRows = await tx.select(
          'SELECT playlist_id FROM playlists WHERE playlist_id = ?;',
          <Object?>[token.playlistId],
        );
        if (playlistRows.isEmpty) {
          return UndoReorderResult(
            status: UndoReorderStatus.playlistNotFound,
            playlistId: token.playlistId,
            detail: 'Playlist no longer exists.',
          );
        }

        final currentRows = await tx.select(
          '''
SELECT track_id
FROM playlist_items
WHERE playlist_id = ?
ORDER BY sort_order ASC, item_id ASC;''',
          <Object?>[token.playlistId],
        );
        final currentOrder = <String>[
          for (final r in currentRows) r['track_id']! as String,
        ];

        if (!const ListEquality<String>()
            .equals(currentOrder, token.expectedNewOrder)) {
          return UndoReorderResult(
            status: UndoReorderStatus.conflict,
            playlistId: token.playlistId,
            detail:
                'Playlist order or membership changed concurrently; undo '
                'aborted to prevent overwriting newer edits.',
          );
        }

        if (!const SetEquality<String>()
            .equals(currentOrder.toSet(), token.previousOrder.toSet())) {
          return UndoReorderResult(
            status: UndoReorderStatus.conflict,
            playlistId: token.playlistId,
            detail: 'Token previousOrder does not match current membership.',
          );
        }

        for (var i = 0; i < token.previousOrder.length; i++) {
          await tx.update(
            'UPDATE playlist_items SET sort_order = ? '
            'WHERE playlist_id = ? AND track_id = ?;',
            <Object?>[
              (i + 1) * kSparseSortStep,
              token.playlistId,
              token.previousOrder[i],
            ],
          );
        }

        await tx.update(
          'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
          <Object?>[effectiveNowMs, token.playlistId],
        );

        tx.markTablesChanged(const <String>['playlist_items', 'playlists']);

        return UndoReorderResult(
          status: UndoReorderStatus.undone,
          playlistId: token.playlistId,
        );
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Play History (NEVER resets tracks.has_ever_played!)
  // -------------------------------------------------------------------------

  /// Returns recent playback history ordered by `played_at_ms DESC, history_id
  /// DESC` (max 500 items by default).
  Future<List<PlayHistoryItemView>> getPlayHistory({
    int limit = kMaxPlayHistoryRows,
  }) {
    return _db.getPlayHistory(limit: limit);
  }

  /// Reactive stream of recent playback history.
  Stream<List<PlayHistoryItemView>> watchPlayHistory({
    int limit = kMaxPlayHistoryRows,
  }) {
    return _db.watchPlayHistory(limit: limit);
  }

  /// Deletes the specified [historyIds] from `play_history`.
  ///
  /// Strictly NEVER resets `tracks.has_ever_played`, `has_completed_80pct`,
  /// `play_count`, or active playback context (`P4 A`).
  Future<int> deleteHistoryEntries(List<int> historyIds) async {
    final dedupIds = historyIds.toSet().toList(growable: false);
    if (dedupIds.isEmpty) {
      return 0;
    }

    return _db.runWriteTransaction<int>(
      (tx) async {
        final deleted = await tx.update(
          'DELETE FROM play_history '
          'WHERE history_id IN (${_placeholders(dedupIds.length)});',
          dedupIds,
        );
        if (deleted > 0) {
          tx.markTableChanged('play_history');
        }
        return deleted;
      },
      fullSync: true,
    );
  }

  /// Clears all entries from `play_history` after coordinating the host/receipt
  /// serial barrier via [markReceiptBoundary] (executed strictly OUTSIDE the DB
  /// write transaction).
  ///
  /// Also marks any remaining unrendered `playback_receipts` with
  /// `suppress_history = 1` atomically with the delete so late receipts from
  /// before the clear boundary cannot re-insert history rows.
  ///
  /// Strictly NEVER resets `tracks.has_ever_played` (`P4 A`)!
  Future<int> clearAllHistory(
    Future<void> Function() markReceiptBoundary,
  ) async {
    // Run receipt barrier callback strictly outside any DB write transaction.
    await markReceiptBoundary();

    return _db.runWriteTransaction<int>(
      (tx) async {
        final suppressed = await tx.update(
          'UPDATE playback_receipts SET suppress_history = 1 '
          'WHERE rendered = 0 AND suppress_history = 0;',
        );
        final deleted = await tx.update('DELETE FROM play_history;');

        if (suppressed > 0) {
          tx.markTableChanged('playback_receipts');
        }
        if (deleted > 0) {
          tx.markTableChanged('play_history');
        }
        return deleted;
      },
      fullSync: true,
    );
  }

  // -------------------------------------------------------------------------
  // Internal helpers
  // -------------------------------------------------------------------------

  Future<PlaylistSummary> _buildDbPlaylistSummary(
    PlaylistRow row, {
    required PlaylistEntryKind kind,
  }) async {
    final rows = await _db.selectMaps(
      '''
SELECT t.status            AS track_status,
       t.duration_ms       AS duration_ms,
       pf.status           AS file_status,
       pf.codec            AS file_codec,
       na.status           AS album_status,
       COALESCE(
         NULLIF(t.artwork_sha256, ''),
         NULLIF(pf.artwork_sha256, ''),
         NULLIF(na.cover_artwork_sha256, '')
       )                   AS cover_sha
FROM playlist_items pi
JOIN tracks t ON t.track_id = pi.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
WHERE pi.playlist_id = ?
ORDER BY pi.sort_order ASC, pi.item_id ASC;''',
      <Object?>[row.playlistId],
    );

    var playableCount = 0;
    var totalDurationMs = 0;
    final coverShas = <String?>[];
    for (final r in rows) {
      final trackStatus = (r['track_status'] as String?) ?? '';
      final fileStatus = (r['file_status'] as String?) ?? '';
      final fileCodec = (r['file_codec'] as String?) ?? '';
      final albumStatus = (r['album_status'] as String?) ?? '';
      final durationMs = (r['duration_ms'] as int?) ?? 0;

      totalDurationMs += durationMs;
      if (trackStatus == 'active' &&
          fileStatus == 'active' &&
          fileCodec != 'unreadable' &&
          albumStatus == 'active') {
        playableCount++;
      }
      coverShas.add(r['cover_sha'] as String?);
    }

    return PlaylistSummary(
      playlistId: row.playlistId,
      name: row.name,
      kind: kind,
      isSystem: row.isSystem,
      isVirtual: false,
      itemCount: rows.length,
      playableItemCount: playableCount,
      totalDurationMs: totalDurationMs,
      coverSpec: PlaylistCoverSpec.fromOrderedArtworkShas(coverShas),
      createdAtMs: row.createdAtMs,
      updatedAtMs: row.updatedAtMs,
      row: row,
    );
  }

  Future<PlaylistSummary> _buildVirtualPlayHistorySummary() async {
    final rows = await _db.selectMaps('''
SELECT h.played_at_ms      AS played_at_ms,
       t.status            AS track_status,
       t.duration_ms       AS duration_ms,
       pf.status           AS file_status,
       pf.codec            AS file_codec,
       na.status           AS album_status,
       COALESCE(
         NULLIF(t.artwork_sha256, ''),
         NULLIF(pf.artwork_sha256, ''),
         NULLIF(na.cover_artwork_sha256, '')
       )                   AS cover_sha
FROM play_history h
JOIN tracks t ON t.track_id = h.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
ORDER BY h.played_at_ms DESC, h.history_id DESC;''');

    var playableCount = 0;
    var totalDurationMs = 0;
    var latestPlayedAtMs = 0;
    final coverShas = <String?>[];
    for (final r in rows) {
      final playedAtMs = (r['played_at_ms'] as int?) ?? 0;
      if (playedAtMs > latestPlayedAtMs) {
        latestPlayedAtMs = playedAtMs;
      }
      final trackStatus = (r['track_status'] as String?) ?? '';
      final fileStatus = (r['file_status'] as String?) ?? '';
      final fileCodec = (r['file_codec'] as String?) ?? '';
      final albumStatus = (r['album_status'] as String?) ?? '';
      final durationMs = (r['duration_ms'] as int?) ?? 0;

      totalDurationMs += durationMs;
      if (trackStatus == 'active' &&
          fileStatus == 'active' &&
          fileCodec != 'unreadable' &&
          albumStatus == 'active') {
        playableCount++;
      }
      coverShas.add(r['cover_sha'] as String?);
    }

    return PlaylistSummary(
      playlistId: kVirtualPlayHistoryPlaylistId,
      name: kVirtualPlayHistoryDisplayName,
      kind: PlaylistEntryKind.virtualPlayHistory,
      isSystem: true,
      isVirtual: true,
      itemCount: rows.length,
      playableItemCount: playableCount,
      totalDurationMs: totalDurationMs,
      coverSpec: PlaylistCoverSpec.fromOrderedArtworkShas(coverShas),
      createdAtMs: 0,
      updatedAtMs: latestPlayedAtMs,
    );
  }

  static ({PlaylistItemAvailability availability, String? label})
      _classifyAvailability(PlaylistItemView item) {
    if (item.track.status == 'removed_from_library') {
      return (
        availability: PlaylistItemAvailability.removedFromLibrary,
        label: PlaylistUnavailableLabels.removedFromLibrary,
      );
    }
    if (item.file.status == 'missing_file' ||
        item.file.status == 'replaced_conflict') {
      return (
        availability: PlaylistItemAvailability.missingSourceFile,
        label: PlaylistUnavailableLabels.missingSourceFile,
      );
    }
    if (item.file.status == 'corrupt_unreadable' ||
        item.file.codec == 'unreadable') {
      return (
        availability: PlaylistItemAvailability.unreadableFile,
        label: PlaylistUnavailableLabels.unreadableFile,
      );
    }
    if (item.isPlayable) {
      return (
        availability: PlaylistItemAvailability.playable,
        label: null,
      );
    }
    if (item.nativeAlbumStatus == 'removed_from_library' ||
        item.nativeAlbumStatus == 'suppressed_duplicate') {
      return (
        availability: PlaylistItemAvailability.removedFromLibrary,
        label: PlaylistUnavailableLabels.removedFromLibrary,
      );
    }
    if (item.nativeAlbumStatus == 'missing_folder') {
      return (
        availability: PlaylistItemAvailability.missingSourceFile,
        label: PlaylistUnavailableLabels.missingSourceFile,
      );
    }
    return (
      availability: PlaylistItemAvailability.otherUnavailable,
      label: PlaylistUnavailableLabels.unavailable,
    );
  }

  static ({String displayName, String nameNorm}) _validateCustomPlaylistName(
    String rawName,
  ) {
    final displayName = rawName.trim();
    final nameNorm = normalizeName(displayName);
    if (nameNorm.isEmpty) {
      throw const PlaylistValidationException(
        'Playlist name must not be empty.',
      );
    }
    if (nameNorm == normalizeName(kSystemFavoritesDisplayName) ||
        nameNorm == normalizeName(kVirtualPlayHistoryDisplayName)) {
      throw PlaylistValidationException(
        'Playlist name "$displayName" is reserved.',
      );
    }
    return (displayName: displayName, nameNorm: nameNorm);
  }

  static void _rejectProtectedPlaylist(String playlistId, String action) {
    if (playlistId == kSystemFavoritesPlaylistId ||
        playlistId == kVirtualPlayHistoryPlaylistId) {
      throw ProtectedPlaylistException(
        'Cannot $action protected system playlist "$playlistId".',
      );
    }
  }

  static Future<PlaylistRow> _createPlaylistInsideTx(
    FideluneWriteTx tx, {
    required String displayName,
    required String nameNorm,
    required int nowMs,
  }) async {
    final existing = await tx.select(
      'SELECT playlist_id FROM playlists WHERE name_norm = ?;',
      <Object?>[nameNorm],
    );
    if (existing.isNotEmpty) {
      throw PlaylistNameConflictException(
        name: displayName,
        nameNorm: nameNorm,
        existingPlaylistId: existing.first['playlist_id']! as String,
      );
    }

    final playlistId = _uuid.v4();
    await tx.insert(
      '''
INSERT INTO playlists(
  playlist_id, name, name_norm, is_system, system_kind,
  created_at_ms, updated_at_ms
)
VALUES (?, ?, ?, 0, NULL, ?, ?);''',
      <Object?>[playlistId, displayName, nameNorm, nowMs, nowMs],
    );

    await _upsertPlaylistSearchDoc(
      tx,
      playlistId: playlistId,
      nameNorm: nameNorm,
    );

    return PlaylistRow(
      playlistId: playlistId,
      name: displayName,
      nameNorm: nameNorm,
      isSystem: false,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
    );
  }

  static Future<void> _upsertPlaylistSearchDoc(
    FideluneWriteTx tx, {
    required String playlistId,
    required String nameNorm,
  }) async {
    await tx.execute(
      '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
)
VALUES ('playlist', ?, 'local', ?, '', '')
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  source_type = excluded.source_type,
  title_norm = excluded.title_norm,
  subtitle_norm = excluded.subtitle_norm,
  extra_norm = excluded.extra_norm;''',
      <Object?>[playlistId, nameNorm],
    );
  }

  /// Evenly distributes [count] strictly increasing integers in the open
  /// interval `(lowerExclusive, upperExclusive)` without overflow.
  ///
  /// Precondition: `upperExclusive - lowerExclusive - 1 >= count` and
  /// `count > 0`.
  static List<int> _distributeInGap({
    required int lowerExclusive,
    required int upperExclusive,
    required int count,
  }) {
    final gap = upperExclusive - lowerExclusive;
    final slots = count + 1;
    final q = gap ~/ slots;
    final r = gap % slots;
    return List<int>.generate(
      count,
      (idx) {
        final j = idx + 1;
        return lowerExclusive + q * j + (r * j) ~/ slots;
      },
      growable: false,
    );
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
}

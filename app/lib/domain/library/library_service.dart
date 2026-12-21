import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../identity/path_and_identity.dart';

/// Entry route used to open an album detail page (`V1_PRODUCT_RULES.md` M3.4 &
/// `G2-M1`).
enum AlbumEntryMode {
  libraryHome,
  category,
  sources,
  discover,
  search,
  goToAlbum,
  moreWorks,
}

/// Visibility state of the currently playing track inside an album detail view
/// (`V1_PRODUCT_RULES.md` M3.4 & `DATA_AND_MODULE_DESIGN.md` §6).
enum LocateCurrentTrackState {
  /// The currently playing track is present in the displayed track list.
  visible,

  /// The currently playing track belongs to this album but is hidden solely
  /// because of Library Home's favorites fold — UI can offer one-tap expand.
  hiddenByFavoritesFold,

  /// The currently playing track belongs to this album but does not match the
  /// active category filter — UI MUST hide the locate button and keep the
  /// filter intact.
  hiddenByCategoryFilter,

  /// No active track is playing or the playing track does not belong to this
  /// album.
  notInAlbum,
}

@immutable
class ToggleAlbumFavoriteResult {
  const ToggleAlbumFavoriteResult({
    required this.albumId,
    required this.isFavorited,
    required this.favoriteRev,
    this.favoritedAtMs,
  });

  final String albumId;
  final bool isFavorited;
  final int favoriteRev;
  final int? favoritedAtMs;
}

@immutable
class ToggleTrackFavoriteResult {
  const ToggleTrackFavoriteResult({
    required this.trackId,
    required this.isFavorited,
    required this.favoriteRev,
    this.addedAtMs,
  });

  final String trackId;
  final bool isFavorited;
  final int favoriteRev;
  final int? addedAtMs;
}

/// Complete computed view model for Album Detail (`V1_PRODUCT_RULES.md` M3.4,
/// `P7 A`, `P11 A`, `G2-M1`).
@immutable
class AlbumDetailView {
  const AlbumDetailView({
    required this.album,
    required this.entryMode,
    required this.isAlbumFavorited,
    required this.displayedTracks,
    required this.allActiveTracks,
    required this.displayedTrackCount,
    required this.displayedTotalDurationMs,
    required this.displayedBadgeFlags,
    required this.totalAlbumTrackCount,
    required this.favoritedTrackCount,
    required this.isFavoritesFolded,
    required this.isCategoryFiltered,
    required this.forceFullView,
    required this.contextSourceKind,
    required this.locateCurrentTrackState,
    this.activeCategoryId,
    this.activeCategoryName,
  });

  final AlbumRow album;
  final AlbumEntryMode entryMode;
  final bool isAlbumFavorited;
  final List<TrackWithFile> displayedTracks;
  final List<TrackWithFile> allActiveTracks;
  final int displayedTrackCount;
  final int displayedTotalDurationMs;
  final int displayedBadgeFlags;
  final int totalAlbumTrackCount;
  final int favoritedTrackCount;
  final bool isFavoritesFolded;
  final bool isCategoryFiltered;
  final bool forceFullView;

  /// Canonical §6 `context_source_kind` to freeze when starting playback from
  /// the currently displayed track list.
  final String contextSourceKind;

  final LocateCurrentTrackState locateCurrentTrackState;
  final String? activeCategoryId;
  final String? activeCategoryName;

  bool get hasDisplayedCdBadge =>
      AudioBadgeClassifier.hasCd(displayedBadgeFlags);

  bool get hasDisplayedHiResBadge =>
      AudioBadgeClassifier.hasHiRes(displayedBadgeFlags);

  /// Starting playback is disabled when a preserved category filter yields
  /// zero matching tracks (§6).
  bool get canStartPlayback => displayedTracks.isNotEmpty;

  /// Whether the view is currently showing a narrowed subset and can expand in
  /// place to the full album.
  bool get canExpandToFull => isFavoritesFolded || isCategoryFiltered;

  /// Whether the user expanded from Library Home favorites fold and can
  /// collapse back to the favorites subset.
  bool get canCollapseToFavorites =>
      entryMode == AlbumEntryMode.libraryHome &&
      forceFullView &&
      favoritedTrackCount > 0;

  /// Whether the user expanded from a category entry and can collapse back to
  /// the preserved category condition.
  bool get canCollapseToCategory =>
      entryMode == AlbumEntryMode.category &&
      forceFullView &&
      activeCategoryId != null;

  /// Per `P11 A`: "前往所属专辑" always jumps to the native album and is hidden
  /// inside that native album itself.
  bool get showGoToNativeAlbumAction => !album.isNative;

  /// Ordered `track_id` list shared by display, batch selection, and playback
  /// start (§6).
  List<String> get displayedTrackIds =>
      displayedTracks.map((t) => t.track.trackId).toList(growable: false);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is AlbumDetailView &&
            album == other.album &&
            entryMode == other.entryMode &&
            isAlbumFavorited == other.isAlbumFavorited &&
            const ListEquality<TrackWithFile>().equals(
              displayedTracks,
              other.displayedTracks,
            ) &&
            const ListEquality<TrackWithFile>().equals(
              allActiveTracks,
              other.allActiveTracks,
            ) &&
            displayedTrackCount == other.displayedTrackCount &&
            displayedTotalDurationMs == other.displayedTotalDurationMs &&
            displayedBadgeFlags == other.displayedBadgeFlags &&
            totalAlbumTrackCount == other.totalAlbumTrackCount &&
            favoritedTrackCount == other.favoritedTrackCount &&
            isFavoritesFolded == other.isFavoritesFolded &&
            isCategoryFiltered == other.isCategoryFiltered &&
            forceFullView == other.forceFullView &&
            contextSourceKind == other.contextSourceKind &&
            locateCurrentTrackState == other.locateCurrentTrackState &&
            activeCategoryId == other.activeCategoryId &&
            activeCategoryName == other.activeCategoryName;
  }

  @override
  int get hashCode => Object.hash(
        album,
        entryMode,
        isAlbumFavorited,
        const ListEquality<TrackWithFile>().hash(displayedTracks),
        const ListEquality<TrackWithFile>().hash(allActiveTracks),
        displayedTrackCount,
        displayedTotalDurationMs,
        displayedBadgeFlags,
        totalAlbumTrackCount,
        favoritedTrackCount,
        isFavoritesFolded,
        isCategoryFiltered,
        forceFullView,
        contextSourceKind,
        locateCurrentTrackState,
        activeCategoryId,
        activeCategoryName,
      );
}

/// Entry inside a `Documents/Music/` directory browser listing (`Sources →
/// Local → Folders`), sorted strictly by filename.
@immutable
class MusicFolderEntry {
  const MusicFolderEntry({
    required this.name,
    required this.relativePath,
    required this.isDirectory,
    this.childFileCount = 0,
    this.customAlbumId,
    this.file,
    this.trackCount = 0,
    this.nativeAlbumId,
    this.nativeAlbumStatus,
  });

  final String name;
  final String relativePath;
  final bool isDirectory;
  final int childFileCount;
  final String? customAlbumId;
  final PhysicalFileRow? file;
  final int trackCount;
  final String? nativeAlbumId;
  final String? nativeAlbumStatus;

  bool get hasCustomAlbum => customAlbumId != null;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MusicFolderEntry &&
            name == other.name &&
            relativePath == other.relativePath &&
            isDirectory == other.isDirectory &&
            childFileCount == other.childFileCount &&
            customAlbumId == other.customAlbumId &&
            file == other.file &&
            trackCount == other.trackCount &&
            nativeAlbumId == other.nativeAlbumId &&
            nativeAlbumStatus == other.nativeAlbumStatus;
  }

  @override
  int get hashCode => Object.hash(
        name,
        relativePath,
        isDirectory,
        childFileCount,
        customAlbumId,
        file,
        trackCount,
        nativeAlbumId,
        nativeAlbumStatus,
      );
}

/// Core Library domain service implementing `V1_PRODUCT_RULES.md` M3.4, `P1 A`,
/// `P7 A`, `P10 A`, `P11 A`, and `G2-M1`.
class LibraryService {
  LibraryService(this._db);

  final FideluneDatabase _db;

  static const int _kSparseSortStep = 1024;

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

  /// Toggles whole-album favorite (`album_favorites`) completely independently
  /// from single-track favorites (`sys_favorites`), incrementing
  /// `albums.favorite_rev` in the same transaction (§5 `P1 A`).
  Future<ToggleAlbumFavoriteResult> toggleAlbumFavorite(
    String albumId, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<ToggleAlbumFavoriteResult>(
      (tx) async {
        final albumRows = await tx.select(
          'SELECT album_id, status, favorite_rev, title_display, '
          'artist_display, source_type '
          'FROM albums WHERE album_id = ?;',
          <Object?>[albumId],
        );
        if (albumRows.isEmpty) {
          throw StateError('Album not found: $albumId');
        }
        final album = albumRows.first;
        final status = album['status'] as String;
        final prevRev = (album['favorite_rev'] as int?) ?? 0;

        final existingFav = await tx.select(
          'SELECT favorited_at_ms FROM album_favorites WHERE album_id = ?;',
          <Object?>[albumId],
        );

        final nextRev = prevRev + 1;
        if (existingFav.isNotEmpty) {
          // Unfavoriting is always permitted for an existing favorite row.
          await tx.update(
            'DELETE FROM album_favorites WHERE album_id = ?;',
            <Object?>[albumId],
          );
          await tx.update(
            'UPDATE albums SET favorite_rev = ?, updated_at_ms = ? '
            'WHERE album_id = ?;',
            <Object?>[nextRev, effectiveNowMs, albumId],
          );
          tx.markTablesChanged(const <String>['album_favorites', 'albums']);
          return ToggleAlbumFavoriteResult(
            albumId: albumId,
            isFavorited: false,
            favoriteRev: nextRev,
          );
        }

        // §7/§8: never allow favoriting restore_anchor or non-active/removed albums.
        if (status != 'active' && status != 'missing_folder') {
          throw StateError(
            'Cannot favorite album "$albumId" with status "$status".',
          );
        }

        await tx.insert(
          'INSERT INTO album_favorites(album_id, favorited_at_ms) '
          'VALUES (?, ?);',
          <Object?>[albumId, effectiveNowMs],
        );
        await tx.update(
          'UPDATE albums SET favorite_rev = ?, updated_at_ms = ? '
          'WHERE album_id = ?;',
          <Object?>[nextRev, effectiveNowMs, albumId],
        );

        // Keep FTS projection synchronized for active/missing_folder albums.
        final titleDisplay = (album['title_display'] as String?) ?? '';
        final artistDisplay = (album['artist_display'] as String?) ?? '';
        final sourceType = (album['source_type'] as String?) ?? 'local';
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
            sourceType,
            normalizeName(titleDisplay),
            normalizeName(artistDisplay),
          ],
        );

        tx.markTablesChanged(
          const <String>['album_favorites', 'albums', 'search_docs_meta'],
        );
        return ToggleAlbumFavoriteResult(
          albumId: albumId,
          isFavorited: true,
          favoriteRev: nextRev,
          favoritedAtMs: effectiveNowMs,
        );
      },
      fullSync: true,
    );
  }

  /// Toggles single-track favorite (`sys_favorites`) completely independently
  /// from whole-album favorites (`album_favorites`), incrementing
  /// `tracks.favorite_rev` in the same transaction (§5 `P1 A`).
  Future<ToggleTrackFavoriteResult> toggleTrackFavorite(
    String trackId, {
    int? nowMs,
  }) async {
    final effectiveNowMs =
        nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;

    return _db.runWriteTransaction<ToggleTrackFavoriteResult>(
      (tx) async {
        final trackRows = await tx.select(
          '''
SELECT t.track_id, t.status, t.favorite_rev, t.title_raw, t.artist_raw,
       t.album_raw, a.status AS native_album_status, a.source_type
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.track_id = ?;''',
          <Object?>[trackId],
        );
        if (trackRows.isEmpty) {
          throw StateError('Track not found: $trackId');
        }
        final row = trackRows.first;
        final trackStatus = row['status'] as String;
        final albumStatus = row['native_album_status'] as String;
        final prevRev = (row['favorite_rev'] as int?) ?? 0;
        final nextRev = prevRev + 1;

        final existing = await tx.select(
          'SELECT item_id FROM playlist_items '
          'WHERE playlist_id = ? AND track_id = ?;',
          <Object?>[kSystemFavoritesPlaylistId, trackId],
        );

        if (existing.isNotEmpty) {
          await tx.update(
            'DELETE FROM playlist_items '
            'WHERE playlist_id = ? AND track_id = ?;',
            <Object?>[kSystemFavoritesPlaylistId, trackId],
          );
          await tx.update(
            'UPDATE tracks SET favorite_rev = ?, updated_at_ms = ? '
            'WHERE track_id = ?;',
            <Object?>[nextRev, effectiveNowMs, trackId],
          );
          await tx.update(
            'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
            <Object?>[effectiveNowMs, kSystemFavoritesPlaylistId],
          );
          tx.markTablesChanged(
            const <String>['playlist_items', 'playlists', 'tracks'],
          );
          return ToggleTrackFavoriteResult(
            trackId: trackId,
            isFavorited: false,
            favoriteRev: nextRev,
          );
        }

        if (trackStatus != 'active' ||
            (albumStatus != 'active' && albumStatus != 'missing_folder')) {
          throw StateError(
            'Cannot favorite track "$trackId" (track=$trackStatus, '
            'album=$albumStatus).',
          );
        }

        final maxOrderRows = await tx.select(
          'SELECT MAX(sort_order) AS max_sort FROM playlist_items '
          'WHERE playlist_id = ?;',
          const <Object?>[kSystemFavoritesPlaylistId],
        );
        final prevMax =
            maxOrderRows.isEmpty ? null : maxOrderRows.first['max_sort'] as int?;
        final nextSortOrder = (prevMax ?? 0) + _kSparseSortStep;

        await tx.insert(
          '''
INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms)
VALUES (?, ?, ?, ?);''',
          <Object?>[
            kSystemFavoritesPlaylistId,
            trackId,
            nextSortOrder,
            effectiveNowMs,
          ],
        );
        await tx.update(
          'UPDATE tracks SET favorite_rev = ?, updated_at_ms = ? '
          'WHERE track_id = ?;',
          <Object?>[nextRev, effectiveNowMs, trackId],
        );
        await tx.update(
          'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
          <Object?>[effectiveNowMs, kSystemFavoritesPlaylistId],
        );

        final sourceType = (row['source_type'] as String?) ?? 'local';
        final titleRaw = (row['title_raw'] as String?) ?? '';
        final artistRaw = (row['artist_raw'] as String?) ?? '';
        final albumRaw = (row['album_raw'] as String?) ?? '';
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
            trackId,
            sourceType,
            normalizeName(titleRaw),
            normalizeName(artistRaw),
            normalizeName(albumRaw),
          ],
        );

        tx.markTablesChanged(
          const <String>[
            'playlist_items',
            'playlists',
            'tracks',
            'search_docs_meta',
          ],
        );
        return ToggleTrackFavoriteResult(
          trackId: trackId,
          isFavorited: true,
          favoriteRev: nextRev,
          addedAtMs: effectiveNowMs,
        );
      },
      fullSync: true,
    );
  }

  /// Loads an album detail view obeying `V1_PRODUCT_RULES.md` M3.4, `P7 A`,
  /// `P11 A`, and `G2-M1` verbatim.
  Future<AlbumDetailView?> getAlbumDetail(
    String albumId, {
    required AlbumEntryMode entryMode,
    String? categoryId,
    bool forceFullView = false,
    String? currentPlayingTrackId,
  }) async {
    final albumMap = await _db.selectSingleOrNullMap(
      'SELECT * FROM albums WHERE album_id = ?;',
      <Object?>[albumId],
    );
    if (albumMap == null) {
      return null;
    }
    final album = AlbumRow.fromMap(albumMap);

    final favRow = await _db.selectSingleOrNullMap(
      'SELECT favorited_at_ms FROM album_favorites WHERE album_id = ?;',
      <Object?>[albumId],
    );
    final isAlbumFavorited = favRow != null;

    // Fetch all active tracks belonging to this album (native via tracks,
    // custom_folder via album_links through album_tracks view) in canonical
    // disc_number, track_number, track_id order (§6).
    final trackRows = await _db.selectMaps(
      '''
SELECT $_kTrackJoinColumnsSql,
       na.title_display AS native_album_title,
       na.status        AS native_album_status,
       EXISTS(
         SELECT 1 FROM playlist_items pi
         WHERE pi.playlist_id = '$kSystemFavoritesPlaylistId'
           AND pi.track_id = t.track_id
       ) AS is_favorited
FROM album_tracks m
JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums na ON na.album_id = t.native_album_id
WHERE m.album_id = ?
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;''',
      <Object?>[albumId],
    );

    final allActiveTracks = trackRows
        .map(
          (row) => TrackWithFile(
            track: TrackRow.fromMap(row, prefix: 't_'),
            file: PhysicalFileRow.fromMap(row, prefix: 'pf_'),
            nativeAlbumTitle: row['native_album_title'] as String?,
            nativeAlbumStatus: row['native_album_status'] as String?,
            isFavorited: ((row['is_favorited'] as int?) ?? 0) != 0,
          ),
        )
        .toList(growable: false);

    final favoritedTracks =
        allActiveTracks.where((t) => t.isFavorited).toList(growable: false);

    List<TrackWithFile> displayedTracks;
    var isFavoritesFolded = false;
    var isCategoryFiltered = false;
    String contextSourceKind = 'album_full';
    String? activeCategoryName;

    switch (entryMode) {
      case AlbumEntryMode.libraryHome:
        if (favoritedTracks.isNotEmpty && !forceFullView) {
          displayedTracks = favoritedTracks;
          isFavoritesFolded = true;
          contextSourceKind = 'album_favorites';
        } else {
          displayedTracks = allActiveTracks;
          contextSourceKind = 'album_full';
        }

      case AlbumEntryMode.category:
        if (categoryId != null && categoryId.isNotEmpty) {
          final catRow = await _db.selectSingleOrNullMap(
            'SELECT name_display, status FROM categories '
            'WHERE category_id = ?;',
            <Object?>[categoryId],
          );
          activeCategoryName = catRow?['name_display'] as String?;

          if (!forceFullView) {
            final matchingRows = await _db.selectMaps(
              '''
SELECT tc.track_id
FROM track_categories tc
JOIN categories c ON c.category_id = tc.category_id
WHERE tc.category_id = ?
  AND tc.is_excluded = 0
  AND c.status = 'active';''',
              <Object?>[categoryId],
            );
            final matchingIds = <String>{
              for (final r in matchingRows)
                if (r['track_id'] is String) r['track_id']! as String,
            };
            // B3-4: Category filter NEVER stacks favorite filtering, and
            // preserves the filter condition even on zero matches!
            displayedTracks = allActiveTracks
                .where((t) => matchingIds.contains(t.track.trackId))
                .toList(growable: false);
            isCategoryFiltered = true;
            contextSourceKind = 'category_album';
          } else {
            displayedTracks = allActiveTracks;
            contextSourceKind = 'album_full';
          }
        } else {
          displayedTracks = allActiveTracks;
          contextSourceKind = 'album_full';
        }

      case AlbumEntryMode.sources:
      case AlbumEntryMode.discover:
      case AlbumEntryMode.search:
      case AlbumEntryMode.goToAlbum:
      case AlbumEntryMode.moreWorks:
        displayedTracks = allActiveTracks;
        contextSourceKind = 'album_full';
    }

    var displayedDurationMs = 0;
    for (final item in displayedTracks) {
      displayedDurationMs += item.track.durationMs;
    }
    final displayedBadgeFlags = AudioBadgeClassifier.aggregateAlbumBadgeFlags(
      displayedTracks.map((t) => t.track.audioBadge),
    );

    final locateState = _computeLocateState(
      currentPlayingTrackId: currentPlayingTrackId,
      allActiveTracks: allActiveTracks,
      displayedTracks: displayedTracks,
      isFavoritesFolded: isFavoritesFolded,
      isCategoryFiltered: isCategoryFiltered,
    );

    return AlbumDetailView(
      album: album,
      entryMode: entryMode,
      isAlbumFavorited: isAlbumFavorited,
      displayedTracks: List<TrackWithFile>.unmodifiable(displayedTracks),
      allActiveTracks: List<TrackWithFile>.unmodifiable(allActiveTracks),
      displayedTrackCount: displayedTracks.length,
      displayedTotalDurationMs: displayedDurationMs,
      displayedBadgeFlags: displayedBadgeFlags,
      totalAlbumTrackCount: allActiveTracks.length,
      favoritedTrackCount: favoritedTracks.length,
      isFavoritesFolded: isFavoritesFolded,
      isCategoryFiltered: isCategoryFiltered,
      forceFullView: forceFullView,
      contextSourceKind: contextSourceKind,
      locateCurrentTrackState: locateState,
      activeCategoryId: entryMode == AlbumEntryMode.category ? categoryId : null,
      activeCategoryName:
          entryMode == AlbumEntryMode.category ? activeCategoryName : null,
    );
  }

  LocateCurrentTrackState _computeLocateState({
    required String? currentPlayingTrackId,
    required List<TrackWithFile> allActiveTracks,
    required List<TrackWithFile> displayedTracks,
    required bool isFavoritesFolded,
    required bool isCategoryFiltered,
  }) {
    if (currentPlayingTrackId == null || currentPlayingTrackId.isEmpty) {
      return LocateCurrentTrackState.notInAlbum;
    }
    final inAlbum =
        allActiveTracks.any((t) => t.track.trackId == currentPlayingTrackId);
    if (!inAlbum) {
      return LocateCurrentTrackState.notInAlbum;
    }
    final inDisplayed =
        displayedTracks.any((t) => t.track.trackId == currentPlayingTrackId);
    if (inDisplayed) {
      return LocateCurrentTrackState.visible;
    }
    if (isFavoritesFolded) {
      return LocateCurrentTrackState.hiddenByFavoritesFold;
    }
    if (isCategoryFiltered) {
      return LocateCurrentTrackState.hiddenByCategoryFilter;
    }
    return LocateCurrentTrackState.notInAlbum;
  }

  /// P1 A Library Home albums projection.
  Future<List<AlbumSummary>> getLibraryHomeAlbums() =>
      _db.getLibraryHomeAlbums();

  /// Reactive P1 A Library Home albums stream.
  Stream<List<AlbumSummary>> watchLibraryHomeAlbums() =>
      _db.watchLibraryHomeAlbums();

  /// P10 A Local Albums query (multi-dimension filter evaluated on the SAME
  /// track + deterministic sort).
  Future<List<AlbumSummary>> getLocalAlbums({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalAlbumSort sort = LocalAlbumSort.recentAdded,
  }) =>
      _db.getLocalAlbums(filter: filter, sort: sort);

  /// Reactive P10 A Local Albums stream.
  Stream<List<AlbumSummary>> watchLocalAlbums({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalAlbumSort sort = LocalAlbumSort.recentAdded,
  }) =>
      _db.watchLocalAlbums(filter: filter, sort: sort);

  /// P10 A Local Tracks query (multi-dimension filter + deterministic sort).
  Future<List<TrackWithFile>> getLocalTracks({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalTrackSort sort = LocalTrackSort.recentAdded,
  }) =>
      _db.getLocalTracks(filter: filter, sort: sort);

  /// Reactive P10 A Local Tracks stream.
  Stream<List<TrackWithFile>> watchLocalTracks({
    LocalMediaFilter filter = const LocalMediaFilter(),
    LocalTrackSort sort = LocalTrackSort.recentAdded,
  }) =>
      _db.watchLocalTracks(filter: filter, sort: sort);

  /// Lists immediate child folders and files under [dirRelPath] inside
  /// `Documents/Music/` (pass `''` for root), sorted strictly by filename
  /// (`V1_PRODUCT_RULES.md` M2.5).
  Future<List<MusicFolderEntry>> listMusicFolder(String dirRelPath) async {
    final normDir = SafePathNormalizer.normalize(dirRelPath, allowRoot: true);
    final prefix = normDir.isEmpty ? '' : '$normDir/';

    final List<Map<String, Object?>> fileRows;
    if (normDir.isEmpty) {
      fileRows = await _db.selectMaps('''
SELECT pf.*,
       (
         SELECT COUNT(*) FROM tracks t
         WHERE t.file_id = pf.file_id AND t.status <> 'deleted_physical'
       ) AS track_count,
       (
         SELECT t.native_album_id FROM tracks t
         WHERE t.file_id = pf.file_id AND t.status <> 'deleted_physical'
         ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC
         LIMIT 1
       ) AS native_album_id,
       (
         SELECT a.status FROM tracks t
         JOIN albums a ON a.album_id = t.native_album_id
         WHERE t.file_id = pf.file_id AND t.status <> 'deleted_physical'
         ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC
         LIMIT 1
       ) AS native_album_status
FROM physical_files pf
WHERE pf.source_type = 'local'
  AND pf.status IN ('active', 'corrupt_unreadable')
ORDER BY pf.source_uri ASC;''');
    } else {
      // §4 BINARY-range query (never LIKE).
      fileRows = await _db.selectMaps(
        '''
SELECT pf.*,
       (
         SELECT COUNT(*) FROM tracks t
         WHERE t.file_id = pf.file_id AND t.status <> 'deleted_physical'
       ) AS track_count,
       (
         SELECT t.native_album_id FROM tracks t
         WHERE t.file_id = pf.file_id AND t.status <> 'deleted_physical'
         ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC
         LIMIT 1
       ) AS native_album_id,
       (
         SELECT a.status FROM tracks t
         JOIN albums a ON a.album_id = t.native_album_id
         WHERE t.file_id = pf.file_id AND t.status <> 'deleted_physical'
         ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC
         LIMIT 1
       ) AS native_album_status
FROM physical_files pf
WHERE pf.source_type = 'local'
  AND pf.status IN ('active', 'corrupt_unreadable')
  AND pf.source_uri >= ? || '/'
  AND pf.source_uri < ? || '0'
ORDER BY pf.source_uri ASC;''',
        <Object?>[normDir, normDir],
      );
    }

    // Load active custom folder albums so immediate subfolders can indicate
    // custom-album ownership.
    final customAlbumRows = await _db.selectMaps(
      '''
SELECT album_id, folder_rel_path
FROM albums
WHERE album_kind = 'custom_folder'
  AND status IN ('active', 'missing_folder');''',
    );
    final customAlbumByPath = <String, String>{
      for (final row in customAlbumRows)
        if (row['folder_rel_path'] is String && row['album_id'] is String)
          row['folder_rel_path']! as String: row['album_id']! as String,
    };

    final subdirCounts = <String, int>{};
    final immediateFiles = <MusicFolderEntry>[];

    for (final row in fileRows) {
      final pf = PhysicalFileRow.fromMap(row);
      final uri = pf.sourceUri;
      if (prefix.isNotEmpty && !uri.startsWith(prefix)) {
        continue;
      }
      final remainder = prefix.isEmpty ? uri : uri.substring(prefix.length);
      if (remainder.isEmpty) {
        continue;
      }
      final slashIdx = remainder.indexOf('/');
      if (slashIdx >= 0) {
        final childFolderName = remainder.substring(0, slashIdx);
        final childFolderPath =
            prefix.isEmpty ? childFolderName : '$prefix$childFolderName';
        subdirCounts[childFolderPath] =
            (subdirCounts[childFolderPath] ?? 0) + 1;
      } else {
        immediateFiles.add(
          MusicFolderEntry(
            name: remainder,
            relativePath: uri,
            isDirectory: false,
            file: pf,
            trackCount: (row['track_count'] as int?) ?? 0,
            nativeAlbumId: row['native_album_id'] as String?,
            nativeAlbumStatus: row['native_album_status'] as String?,
          ),
        );
      }
    }

    // Also include immediate custom-album folders that may currently be empty.
    for (final entry in customAlbumByPath.entries) {
      final folderPath = entry.key;
      if (folderPath.isEmpty) continue;
      if (prefix.isEmpty) {
        final slashIdx = folderPath.indexOf('/');
        final topName =
            slashIdx >= 0 ? folderPath.substring(0, slashIdx) : folderPath;
        subdirCounts.putIfAbsent(topName, () => 0);
      } else if (folderPath.startsWith(prefix)) {
        final remainder = folderPath.substring(prefix.length);
        if (remainder.isEmpty) continue;
        final slashIdx = remainder.indexOf('/');
        final childName =
            slashIdx >= 0 ? remainder.substring(0, slashIdx) : remainder;
        final childPath = '$prefix$childName';
        subdirCounts.putIfAbsent(childPath, () => 0);
      }
    }

    final entries = <MusicFolderEntry>[
      for (final dirEntry in subdirCounts.entries)
        MusicFolderEntry(
          name: SafePathNormalizer.fileName(dirEntry.key),
          relativePath: dirEntry.key,
          isDirectory: true,
          childFileCount: dirEntry.value,
          customAlbumId: customAlbumByPath[dirEntry.key],
        ),
      ...immediateFiles,
    ];

    entries.sort((a, b) {
      final lowerCmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (lowerCmp != 0) return lowerCmp;
      final exactCmp = a.name.compareTo(b.name);
      if (exactCmp != 0) return exactCmp;
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }
      return a.relativePath.compareTo(b.relativePath);
    });

    return List<MusicFolderEntry>.unmodifiable(entries);
  }
}

import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/schema_v1_ddl.dart';

/// Genre card projection for the Discover page's "探索音乐风格" section.
@immutable
class DiscoverGenreItem {
  const DiscoverGenreItem({
    required this.category,
    required this.activeTrackCount,
    required this.activeAlbumCount,
    this.sampleCoverArtworkSha256,
  });

  final CategoryRow category;
  final int activeTrackCount;
  final int activeAlbumCount;
  final String? sampleCoverArtworkSha256;

  String get categoryId => category.categoryId;
  String get nameDisplay => category.nameDisplay;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DiscoverGenreItem &&
            category == other.category &&
            activeTrackCount == other.activeTrackCount &&
            activeAlbumCount == other.activeAlbumCount &&
            sampleCoverArtworkSha256 == other.sampleCoverArtworkSha256;
  }

  @override
  int get hashCode => Object.hash(
        category,
        activeTrackCount,
        activeAlbumCount,
        sampleCoverArtworkSha256,
      );
}

/// Snapshot of the four local Discover sections (`V1_PRODUCT_RULES.md` §本地发现与更多作品).
@immutable
class DiscoverSnapshot {
  const DiscoverSnapshot({
    required this.rediscover,
    required this.recentlyAdded,
    required this.unplayed,
    required this.genres,
    required this.isLibraryEmpty,
  });

  const DiscoverSnapshot.empty()
      : rediscover = const <AlbumSummary>[],
        recentlyAdded = const <AlbumSummary>[],
        unplayed = const <AlbumSummary>[],
        genres = const <DiscoverGenreItem>[],
        isLibraryEmpty = true;

  /// 重新发现: random local active albums (min 4, max 8; empty if < 4).
  final List<AlbumSummary> rediscover;

  /// 最近添加: local active albums ordered by `added_at_ms DESC, album_id ASC`
  /// (min 1, max 8).
  final List<AlbumSummary> recentlyAdded;

  /// 尚未聆听: non-empty local active albums where ZERO active tracks have
  /// `has_ever_played = 1` (min 1, max 8; hidden when post-truncation album_id
  /// set equals [recentlyAdded] ignoring order).
  final List<AlbumSummary> unplayed;

  /// 探索音乐风格: active `genre` categories with >= 1 active track (min 2, max 8).
  final List<DiscoverGenreItem> genres;

  /// True when the local library has zero eligible active non-empty albums.
  final bool isLibraryEmpty;

  bool get showRediscover => rediscover.length >= DiscoverService.kMinRediscover;
  bool get showRecentlyAdded =>
      recentlyAdded.length >= DiscoverService.kMinRecentlyAdded;
  bool get showUnplayed => unplayed.length >= DiscoverService.kMinUnplayed;
  bool get showGenres => genres.length >= DiscoverService.kMinGenres;

  static const _albumListEq = ListEquality<AlbumSummary>();
  static const _genreListEq = ListEquality<DiscoverGenreItem>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DiscoverSnapshot &&
            _albumListEq.equals(rediscover, other.rediscover) &&
            _albumListEq.equals(recentlyAdded, other.recentlyAdded) &&
            _albumListEq.equals(unplayed, other.unplayed) &&
            _genreListEq.equals(genres, other.genres) &&
            isLibraryEmpty == other.isLibraryEmpty;
  }

  @override
  int get hashCode => Object.hash(
        _albumListEq.hash(rediscover),
        _albumListEq.hash(recentlyAdded),
        _albumListEq.hash(unplayed),
        _genreListEq.hash(genres),
        isLibraryEmpty,
      );
}

/// Related album entry returned by [DiscoverService.getMoreWorksForAlbum].
@immutable
class MoreWorksAlbum {
  const MoreWorksAlbum({
    required this.album,
    required this.sharedPersonGroupCount,
    required this.sharedGenreCount,
  });

  final AlbumSummary album;
  final int sharedPersonGroupCount;
  final int sharedGenreCount;

  String get albumId => album.albumId;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MoreWorksAlbum &&
            album == other.album &&
            sharedPersonGroupCount == other.sharedPersonGroupCount &&
            sharedGenreCount == other.sharedGenreCount;
  }

  @override
  int get hashCode =>
      Object.hash(album, sharedPersonGroupCount, sharedGenreCount);
}

/// Pure local-DB Discover & More Works engine implementing
/// `V1_PRODUCT_RULES.md` §本地发现与更多作品 and `DATA_AND_MODULE_DESIGN.md` §7.
///
/// Strictly read-only against the local SQLite index: NEVER triggers file
/// scans, hashing, or metadata probing.
class DiscoverService {
  DiscoverService(this._db, {math.Random? random})
      : _random = random ?? math.Random();

  static const int kMaxSectionItems = 8;
  static const int kMinRediscover = 4;
  static const int kMinRecentlyAdded = 1;
  static const int kMinUnplayed = 1;
  static const int kMinGenres = 2;
  static const int kMaxMoreWorks = 6;

  final FideluneDatabase _db;
  final math.Random _random;

  /// Cold-start / reshuffled in-memory cache of album IDs for "重新发现".
  /// Kept across tab switches; refreshed only by [reshuffleRediscover],
  /// [pullToRefresh], or initial load.
  List<String>? _cachedRediscoverIds;

  /// Cached last snapshot so [reshuffleRediscover] updates ONLY the rediscover
  /// section without disturbing the other 3 sections.
  DiscoverSnapshot? _lastSnapshot;

  /// Returns the current Discover snapshot from local DB only.
  ///
  /// - Preserves the in-memory cold-start "重新发现" batch across normal tab
  ///   switches while immediately dropping any removed/inactive albums and
  ///   re-checking the minimum threshold (`>= 4`).
  /// - Always reads fresh local index rows for recently added, unplayed, and
  ///   genres (never triggers a file scan).
  Future<DiscoverSnapshot> loadSnapshot() async {
    final eligibleCount = await _countEligibleLocalAlbums();
    if (eligibleCount == 0) {
      _cachedRediscoverIds = null;
      const empty = DiscoverSnapshot.empty();
      _lastSnapshot = empty;
      return empty;
    }

    final rediscover = await _loadRediscoverSection(forceReshuffle: false);
    final recentlyAdded = await _queryRecentlyAdded();
    final unplayed = await _queryUnplayedFiltered(recentlyAdded);
    final genres = await _queryGenres();

    final snapshot = DiscoverSnapshot(
      rediscover: rediscover,
      recentlyAdded: recentlyAdded,
      unplayed: unplayed,
      genres: genres,
      isLibraryEmpty: false,
    );
    _lastSnapshot = snapshot;
    return snapshot;
  }

  /// "换一批": refreshes ONLY the "重新发现" section from local DB without
  /// modifying the other 3 sections (unless no snapshot has been loaded yet).
  Future<DiscoverSnapshot> reshuffleRediscover() async {
    final previous = _lastSnapshot;
    if (previous == null) {
      final eligibleCount = await _countEligibleLocalAlbums();
      if (eligibleCount == 0) {
        _cachedRediscoverIds = null;
        const empty = DiscoverSnapshot.empty();
        _lastSnapshot = empty;
        return empty;
      }
      final rediscover = await _loadRediscoverSection(forceReshuffle: true);
      final recentlyAdded = await _queryRecentlyAdded();
      final unplayed = await _queryUnplayedFiltered(recentlyAdded);
      final genres = await _queryGenres();
      final snapshot = DiscoverSnapshot(
        rediscover: rediscover,
        recentlyAdded: recentlyAdded,
        unplayed: unplayed,
        genres: genres,
        isLibraryEmpty: false,
      );
      _lastSnapshot = snapshot;
      return snapshot;
    }

    final rediscover = await _loadRediscoverSection(forceReshuffle: true);
    final updated = DiscoverSnapshot(
      rediscover: rediscover,
      recentlyAdded: previous.recentlyAdded,
      unplayed: previous.unplayed,
      genres: previous.genres,
      isLibraryEmpty: previous.isLibraryEmpty,
    );
    _lastSnapshot = updated;
    return updated;
  }

  /// Pull-to-refresh: refreshes ALL 4 sections from local DB ONLY (including
  /// drawing a fresh random "重新发现" batch). NEVER triggers a file scan.
  Future<DiscoverSnapshot> pullToRefresh() async {
    final eligibleCount = await _countEligibleLocalAlbums();
    if (eligibleCount == 0) {
      _cachedRediscoverIds = null;
      const empty = DiscoverSnapshot.empty();
      _lastSnapshot = empty;
      return empty;
    }

    final rediscover = await _loadRediscoverSection(forceReshuffle: true);
    final recentlyAdded = await _queryRecentlyAdded();
    final unplayed = await _queryUnplayedFiltered(recentlyAdded);
    final genres = await _queryGenres();

    final snapshot = DiscoverSnapshot(
      rediscover: rediscover,
      recentlyAdded: recentlyAdded,
      unplayed: unplayed,
      genres: genres,
      isLibraryEmpty: false,
    );
    _lastSnapshot = snapshot;
    return snapshot;
  }

  /// Immediately removes [removedAlbumIds] from the in-memory "重新发现" batch
  /// and re-checks the minimum-4 threshold (§7).
  void evictRemovedAlbumsFromCache(Iterable<String> removedAlbumIds) {
    final removedSet = removedAlbumIds.toSet();
    if (removedSet.isEmpty) {
      return;
    }
    final cached = _cachedRediscoverIds;
    if (cached != null) {
      final remaining =
          cached.where((id) => !removedSet.contains(id)).toList(growable: false);
      _cachedRediscoverIds =
          remaining.length >= kMinRediscover ? remaining : null;
    }
    final prev = _lastSnapshot;
    if (prev != null) {
      final nextRediscover = prev.rediscover
          .where((a) => !removedSet.contains(a.albumId))
          .toList(growable: false);
      _lastSnapshot = DiscoverSnapshot(
        rediscover: nextRediscover.length >= kMinRediscover
            ? nextRediscover
            : const <AlbumSummary>[],
        recentlyAdded: prev.recentlyAdded
            .where((a) => !removedSet.contains(a.albumId))
            .toList(growable: false),
        unplayed: prev.unplayed
            .where((a) => !removedSet.contains(a.albumId))
            .toList(growable: false),
        genres: prev.genres,
        isLibraryEmpty: prev.isLibraryEmpty,
      );
    }
  }

  /// Album detail bottom "更多作品" section (`V1_PRODUCT_RULES.md` §本地发现与更多作品):
  /// - Local active non-empty albums sharing at least 1 active `person_group`
  ///   category (cross-role deduplicated by `category_id`).
  /// - Ordered by `(sharedPersonGroupCount DESC, sharedGenreCount DESC,
  ///   addedAtMs DESC, albumId ASC)`.
  /// - Excludes [albumId], deduplicated by `album_id` (preserves distinct
  ///   editions/releases), max 6 items.
  Future<List<MoreWorksAlbum>> getMoreWorksForAlbum(String albumId) async {
    final rows = await _db.selectMaps(
      '''
WITH source_persons(category_id) AS (
  SELECT DISTINCT c.category_id
  FROM album_tracks m
  JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
  JOIN track_categories tc ON tc.track_id = t.track_id AND tc.is_excluded = 0
  JOIN categories c
    ON c.category_id = tc.category_id
   AND c.dimension = 'person_group'
   AND c.status = 'active'
  WHERE m.album_id = ?
),
source_genres(category_id) AS (
  SELECT DISTINCT c.category_id
  FROM album_tracks m
  JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
  JOIN track_categories tc ON tc.track_id = t.track_id AND tc.is_excluded = 0
  JOIN categories c
    ON c.category_id = tc.category_id
   AND c.dimension = 'genre'
   AND c.status = 'active'
  WHERE m.album_id = ?
),
candidate_persons(album_id, shared_person_count) AS (
  SELECT m.album_id, COUNT(DISTINCT tc.category_id) AS shared_person_count
  FROM album_tracks m
  JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
  JOIN track_categories tc ON tc.track_id = t.track_id AND tc.is_excluded = 0
  JOIN source_persons sp ON sp.category_id = tc.category_id
  WHERE m.album_id <> ?
  GROUP BY m.album_id
),
candidate_genres(album_id, shared_genre_count) AS (
  SELECT m.album_id, COUNT(DISTINCT tc.category_id) AS shared_genre_count
  FROM album_tracks m
  JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
  JOIN track_categories tc ON tc.track_id = t.track_id AND tc.is_excluded = 0
  JOIN source_genres sg ON sg.category_id = tc.category_id
  WHERE m.album_id <> ?
  GROUP BY m.album_id
)
SELECT a.*,
       cp.shared_person_count,
       COALESCE(cg.shared_genre_count, 0) AS shared_genre_count,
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
FROM candidate_persons cp
JOIN albums a
  ON a.album_id = cp.album_id
 AND a.source_type = 'local'
 AND a.status = 'active'
LEFT JOIN candidate_genres cg ON cg.album_id = a.album_id
WHERE cp.shared_person_count >= 1
ORDER BY cp.shared_person_count DESC,
         COALESCE(cg.shared_genre_count, 0) DESC,
         a.added_at_ms DESC,
         a.album_id ASC
LIMIT $kMaxMoreWorks;
''',
      <Object?>[albumId, albumId, albumId, albumId],
    );

    return List<MoreWorksAlbum>.unmodifiable(
      rows.map(
        (r) => MoreWorksAlbum(
          album: AlbumSummary.fromMap(r),
          sharedPersonGroupCount: (r['shared_person_count'] as int?) ?? 0,
          sharedGenreCount: (r['shared_genre_count'] as int?) ?? 0,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Private query helpers
  // ---------------------------------------------------------------------------

  static const String _kAlbumSummarySelectColumns = '''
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
''';

  static const String _kEligibleAlbumWhereSql = '''
a.source_type = 'local'
AND a.status = 'active'
AND EXISTS (
  SELECT 1
  FROM album_tracks m
  JOIN tracks t ON t.track_id = m.track_id AND t.status = 'active'
  WHERE m.album_id = a.album_id
)
''';

  Future<int> _countEligibleLocalAlbums() async {
    final row = await _db.selectSingleOrNullMap('''
SELECT COUNT(*) AS cnt
FROM albums a
WHERE $_kEligibleAlbumWhereSql;
''');
    return (row?['cnt'] as int?) ?? 0;
  }

  Future<List<AlbumSummary>> _loadRediscoverSection({
    required bool forceReshuffle,
  }) async {
    if (!forceReshuffle && _cachedRediscoverIds != null) {
      final hydrated = await _hydrateAlbumsInOrder(_cachedRediscoverIds!);
      // Immediately drop removed/inactive albums and re-check the >=4 threshold.
      final validIds =
          hydrated.map((a) => a.albumId).toList(growable: false);
      if (validIds.length >= kMinRediscover) {
        _cachedRediscoverIds = validIds;
        return hydrated;
      }
      // Cached batch dropped below 4: check if the library still has >=4 eligible
      // albums; if not, hide the section.
      final eligibleCount = await _countEligibleLocalAlbums();
      if (eligibleCount < kMinRediscover) {
        _cachedRediscoverIds = null;
        return const <AlbumSummary>[];
      }
      // Library has >= 4 albums, so draw a fresh valid batch.
    }

    final idRows = await _db.selectMaps('''
SELECT a.album_id
FROM albums a
WHERE $_kEligibleAlbumWhereSql
ORDER BY a.album_id ASC;
''');

    if (idRows.length < kMinRediscover) {
      _cachedRediscoverIds = null;
      return const <AlbumSummary>[];
    }

    final allIds = idRows.map((r) => r['album_id']! as String).toList();
    final previousIds = _cachedRediscoverIds;

    // Fisher-Yates shuffle.
    for (var i = allIds.length - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final tmp = allIds[i];
      allIds[i] = allIds[j];
      allIds[j] = tmp;
    }

    var picked = allIds.take(kMaxSectionItems).toList(growable: false);

    // When reshuffling with more than one possible subset, retry once if the
    // exact same ordered sequence came back by chance.
    if (forceReshuffle &&
        previousIds != null &&
        allIds.length > 1 &&
        const ListEquality<String>().equals(picked, previousIds)) {
      for (var i = allIds.length - 1; i > 0; i--) {
        final j = _random.nextInt(i + 1);
        final tmp = allIds[i];
        allIds[i] = allIds[j];
        allIds[j] = tmp;
      }
      picked = allIds.take(kMaxSectionItems).toList(growable: false);
    }

    _cachedRediscoverIds = picked;
    final hydrated = await _hydrateAlbumsInOrder(picked);
    if (hydrated.length < kMinRediscover) {
      _cachedRediscoverIds = null;
      return const <AlbumSummary>[];
    }
    return hydrated;
  }

  Future<List<AlbumSummary>> _hydrateAlbumsInOrder(
    List<String> albumIds,
  ) async {
    if (albumIds.isEmpty) {
      return const <AlbumSummary>[];
    }
    final placeholders = List<String>.filled(albumIds.length, '?').join(', ');
    final rows = await _db.selectMaps(
      '''
$_kAlbumSummarySelectColumns
FROM albums a
WHERE a.album_id IN ($placeholders)
  AND $_kEligibleAlbumWhereSql;
''',
      albumIds,
    );
    final byId = <String, AlbumSummary>{
      for (final row in rows)
        (row['album_id']! as String): AlbumSummary.fromMap(row),
    };
    final ordered = <AlbumSummary>[];
    for (final id in albumIds) {
      final item = byId[id];
      if (item != null) {
        ordered.add(item);
      }
    }
    return List<AlbumSummary>.unmodifiable(ordered);
  }

  Future<List<AlbumSummary>> _queryRecentlyAdded() async {
    final rows = await _db.selectMaps('''
$_kAlbumSummarySelectColumns
FROM albums a
WHERE $_kEligibleAlbumWhereSql
ORDER BY a.added_at_ms DESC, a.album_id ASC
LIMIT $kMaxSectionItems;
''');
    return List<AlbumSummary>.unmodifiable(rows.map(AlbumSummary.fromMap));
  }

  Future<List<AlbumSummary>> _queryUnplayedFiltered(
    List<AlbumSummary> recentlyAdded,
  ) async {
    final rows = await _db.selectMaps('''
$_kAlbumSummarySelectColumns
FROM albums a
WHERE $_kEligibleAlbumWhereSql
  AND NOT EXISTS (
    SELECT 1
    FROM album_tracks mp
    JOIN tracks tp ON tp.track_id = mp.track_id AND tp.status = 'active'
    WHERE mp.album_id = a.album_id
      AND tp.has_ever_played = 1
  )
ORDER BY a.added_at_ms DESC, a.album_id ASC
LIMIT $kMaxSectionItems;
''');

    final unplayed = rows.map(AlbumSummary.fromMap).toList(growable: false);
    if (unplayed.length < kMinUnplayed) {
      return const <AlbumSummary>[];
    }

    // Exact V1_PRODUCT_RULES.md rule: hide "尚未聆听" if post-truncation
    // album_id set equals "最近添加" ignoring order.
    final recentIds = recentlyAdded.map((a) => a.albumId).toSet();
    final unplayedIds = unplayed.map((a) => a.albumId).toSet();
    if (recentIds.length == unplayedIds.length &&
        recentIds.containsAll(unplayedIds)) {
      return const <AlbumSummary>[];
    }

    return List<AlbumSummary>.unmodifiable(unplayed);
  }

  Future<List<DiscoverGenreItem>> _queryGenres() async {
    final rows = await _db.selectMaps('''
SELECT c.category_id,
       c.dimension,
       c.name_display,
       c.name_norm,
       c.role_hint,
       c.source,
       c.status,
       c.created_at_ms,
       c.updated_at_ms,
       COUNT(DISTINCT t.track_id) AS active_track_count,
       COUNT(DISTINCT a.album_id) AS active_album_count,
       (
         SELECT COALESCE(t_cov.artwork_sha256, a_cov.cover_artwork_sha256)
         FROM track_categories tc_cov
         JOIN tracks t_cov
           ON t_cov.track_id = tc_cov.track_id
          AND t_cov.status = 'active'
         JOIN albums a_cov
           ON a_cov.album_id = t_cov.native_album_id
          AND a_cov.source_type = 'local'
          AND a_cov.status = 'active'
         WHERE tc_cov.category_id = c.category_id
           AND tc_cov.is_excluded = 0
           AND COALESCE(t_cov.artwork_sha256, a_cov.cover_artwork_sha256) IS NOT NULL
         ORDER BY a_cov.added_at_ms DESC, t_cov.track_id ASC
         LIMIT 1
       ) AS sample_cover_artwork_sha256
FROM categories c
JOIN track_categories tc
  ON tc.category_id = c.category_id
 AND tc.is_excluded = 0
JOIN tracks t
  ON t.track_id = tc.track_id
 AND t.status = 'active'
JOIN albums a
  ON a.album_id = t.native_album_id
 AND a.source_type = 'local'
 AND a.status = 'active'
WHERE c.dimension = 'genre'
  AND c.status = 'active'
GROUP BY c.category_id
HAVING COUNT(DISTINCT t.track_id) >= 1
ORDER BY active_track_count DESC,
         c.name_display COLLATE NOCASE ASC,
         c.category_id ASC
LIMIT $kMaxSectionItems;
''');

    if (rows.length < kMinGenres) {
      return const <DiscoverGenreItem>[];
    }

    return List<DiscoverGenreItem>.unmodifiable(
      rows.map(
        (r) => DiscoverGenreItem(
          category: CategoryRow.fromMap(r),
          activeTrackCount: (r['active_track_count'] as int?) ?? 0,
          activeAlbumCount: (r['active_album_count'] as int?) ?? 0,
          sampleCoverArtworkSha256: r['sample_cover_artwork_sha256'] as String?,
        ),
      ),
    );
  }
}

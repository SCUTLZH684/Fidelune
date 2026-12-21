import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../identity/path_and_identity.dart';

/// Music search scope per `V1_PRODUCT_RULES.md` §M2.5 / §M3.1.
enum MusicSearchScope {
  personal,
  nonPersonal,
  all,
}

/// Recent search history bucket names (`DATA_AND_MODULE_DESIGN.md` §7 P13 A).
abstract final class RecentSearchBuckets {
  static const String music = 'music';
  static const String settings = 'settings';
}

/// Hydrated hit returned by [SearchService.searchMusic] and
/// [SearchService.searchMusicGroupAll].
@immutable
class SearchHitItem {
  const SearchHitItem({
    required this.entityType,
    required this.entityId,
    required this.sourceType,
    required this.title,
    this.subtitle = '',
    this.artworkSha256,
    required this.rankScore,
    this.albumId,
    this.isSystemPlaylist = false,
    this.dimension,
    this.roleHint,
    this.durationMs,
    this.audioBadge,
  });

  final SearchEntityType entityType;
  final String entityId;
  final String sourceType;
  final String title;
  final String subtitle;
  final String? artworkSha256;
  final double rankScore;
  final String? albumId;
  final bool isSystemPlaylist;
  final String? dimension;
  final String? roleHint;
  final int? durationMs;
  final String? audioBadge;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SearchHitItem &&
            entityType == other.entityType &&
            entityId == other.entityId &&
            sourceType == other.sourceType &&
            title == other.title &&
            subtitle == other.subtitle &&
            artworkSha256 == other.artworkSha256 &&
            rankScore == other.rankScore &&
            albumId == other.albumId &&
            isSystemPlaylist == other.isSystemPlaylist &&
            dimension == other.dimension &&
            roleHint == other.roleHint &&
            durationMs == other.durationMs &&
            audioBadge == other.audioBadge;
  }

  @override
  int get hashCode => Object.hash(
        entityType,
        entityId,
        sourceType,
        title,
        subtitle,
        artworkSha256,
        rankScore,
        albumId,
        isSystemPlaylist,
        dimension,
        roleHint,
        durationMs,
        audioBadge,
      );

  @override
  String toString() =>
      'SearchHitItem(type=${entityType.dbValue}, id=$entityId, title="$title", rank=$rankScore)';
}

/// Grouped music search result carrying both preview items per group AND the
/// complete ordered [allMatchedTrackIds] so tapping any track launches
/// `search_tracks` playback across the entire result set (§6 & §7).
@immutable
class GroupedSearchResults {
  const GroupedSearchResults({
    required this.querySeq,
    required this.query,
    required this.scope,
    required this.albums,
    required this.tracks,
    required this.allMatchedTrackIds,
    required this.peopleAndGroups,
    required this.genres,
    required this.playlists,
    required this.totalCounts,
  });

  factory GroupedSearchResults.empty({
    required int querySeq,
    required String query,
    required MusicSearchScope scope,
  }) {
    return GroupedSearchResults(
      querySeq: querySeq,
      query: query,
      scope: scope,
      albums: const <SearchHitItem>[],
      tracks: const <SearchHitItem>[],
      allMatchedTrackIds: const <String>[],
      peopleAndGroups: const <SearchHitItem>[],
      genres: const <SearchHitItem>[],
      playlists: const <SearchHitItem>[],
      totalCounts: const <SearchEntityType, int>{
        SearchEntityType.album: 0,
        SearchEntityType.track: 0,
        SearchEntityType.categoryPerson: 0,
        SearchEntityType.categoryGenre: 0,
        SearchEntityType.playlist: 0,
      },
    );
  }

  final int querySeq;
  final String query;
  final MusicSearchScope scope;
  final List<SearchHitItem> albums;
  final List<SearchHitItem> tracks;
  final List<String> allMatchedTrackIds;
  final List<SearchHitItem> peopleAndGroups;
  final List<SearchHitItem> genres;
  final List<SearchHitItem> playlists;
  final Map<SearchEntityType, int> totalCounts;

  int get totalCount => totalCounts.values.fold<int>(0, (sum, v) => sum + v);

  bool get isEmpty => totalCount == 0;

  bool get isNotEmpty => !isEmpty;

  static const _hitListEq = ListEquality<SearchHitItem>();
  static const _strListEq = ListEquality<String>();
  static const _countMapEq = MapEquality<SearchEntityType, int>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is GroupedSearchResults &&
            querySeq == other.querySeq &&
            query == other.query &&
            scope == other.scope &&
            _hitListEq.equals(albums, other.albums) &&
            _hitListEq.equals(tracks, other.tracks) &&
            _strListEq.equals(allMatchedTrackIds, other.allMatchedTrackIds) &&
            _hitListEq.equals(peopleAndGroups, other.peopleAndGroups) &&
            _hitListEq.equals(genres, other.genres) &&
            _hitListEq.equals(playlists, other.playlists) &&
            _countMapEq.equals(totalCounts, other.totalCounts);
  }

  @override
  int get hashCode => Object.hash(
        querySeq,
        query,
        scope,
        _hitListEq.hash(albums),
        _hitListEq.hash(tracks),
        _strListEq.hash(allMatchedTrackIds),
        _hitListEq.hash(peopleAndGroups),
        _hitListEq.hash(genres),
        _hitListEq.hash(playlists),
        _countMapEq.hash(totalCounts),
      );
}

/// Settings group identifiers corresponding to the 7 V1.0 Settings groups
/// defined in `UX_INTERACTION_SPEC.md` §设置.
enum SettingsGroupId {
  general('general', '通用'),
  playbackAudio('playback_audio', '播放与音频'),
  library('library', '资料库'),
  filesStorage('files_storage', '文件与存储'),
  appearance('appearance', '外观与交互'),
  backupMigration('backup_migration', '备份与迁移'),
  about('about', '关于 Fidelune');

  const SettingsGroupId(this.id, this.displayTitle);

  final String id;
  final String displayTitle;
}

/// Static searchable Settings catalog entry for Settings-tab search.
@immutable
class SettingsSearchItem {
  const SettingsSearchItem({
    required this.id,
    required this.group,
    required this.title,
    required this.subtitle,
    required this.routeKey,
    this.keywords = const <String>[],
  });

  final String id;
  final SettingsGroupId group;
  final String title;
  final String subtitle;
  final String routeKey;
  final List<String> keywords;

  static const _strListEq = ListEquality<String>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SettingsSearchItem &&
            id == other.id &&
            group == other.group &&
            title == other.title &&
            subtitle == other.subtitle &&
            routeKey == other.routeKey &&
            _strListEq.equals(keywords, other.keywords);
  }

  @override
  int get hashCode => Object.hash(
        id,
        group,
        title,
        subtitle,
        routeKey,
        _strListEq.hash(keywords),
      );
}

/// Full catalog of all 7 V1.0 Settings groups and their sub-settings items.
const List<SettingsSearchItem> kSettingsSearchCatalog = <SettingsSearchItem>[
  // 1. 通用
  SettingsSearchItem(
    id: 'general.default_home_tab',
    group: SettingsGroupId.general,
    title: '默认首页与启动行为',
    subtitle: '选择冷启动后默认进入发现、音源、资料库或设置',
    routeKey: 'settings/general',
    keywords: <String>[
      '通用',
      '默认首页',
      '启动',
      '冷启动',
      '发现',
      '音源',
      '资料库',
      '设置',
      'home',
      'startup',
      'tab',
    ],
  ),

  // 2. 播放与音频
  SettingsSearchItem(
    id: 'playback_audio.resume_position',
    group: SettingsGroupId.playbackAudio,
    title: '重开时的播放位置',
    subtitle: '选择从该曲开头或从上次播放秒数继续（均保持暂停）',
    routeKey: 'settings/playback_audio',
    keywords: <String>[
      '播放与音频',
      '恢复播放',
      '播放位置',
      '记忆秒数',
      '从头播放',
      '暂停',
      'resume',
      'position',
      'playback',
    ],
  ),
  SettingsSearchItem(
    id: 'playback_audio.native_spec_policy',
    group: SettingsGroupId.playbackAudio,
    title: '原生规格优先说明',
    subtitle: '只读说明：不降质、不主动重采样、不做 PCM 软件音量衰减，USB 失配保护暂停',
    routeKey: 'settings/playback_audio',
    keywords: <String>[
      '播放与音频',
      '原生规格',
      '无损',
      '音质',
      '重采样',
      'usb',
      'dac',
      '蓝牙',
      '输出',
      'audio',
      'lossless',
      'bit-perfect',
    ],
  ),

  // 3. 资料库
  SettingsSearchItem(
    id: 'library.recovery_retention',
    group: SettingsGroupId.library,
    title: '恢复期限',
    subtitle: '设置索引纠错的限期恢复保留时长（7 / 30 / 90 / 180 天，默认 30 天）',
    routeKey: 'settings/library',
    keywords: <String>[
      '资料库',
      '恢复期限',
      '纠错',
      '恢复',
      '保留天数',
      '7天',
      '30天',
      '90天',
      '180天',
      'retention',
      'recovery',
    ],
  ),
  SettingsSearchItem(
    id: 'library.album_display_and_categories',
    group: SettingsGroupId.library,
    title: '专辑展示与分类管理',
    subtitle: '资料库与音源封面墙密度偏好、多维分类与纠错恢复说明',
    routeKey: 'settings/library',
    keywords: <String>[
      '资料库',
      '专辑展示',
      '列数',
      '密度',
      '分类',
      '人物与团体',
      '风格',
      '纠错与恢复',
      'library',
      'categories',
      'grid',
    ],
  ),

  // 4. 文件与存储
  SettingsSearchItem(
    id: 'files_storage.music_directory',
    group: SettingsGroupId.filesStorage,
    title: '音乐目录',
    subtitle: '查看 Documents/Music/ 本地媒体根目录与「文件」App 管理说明',
    routeKey: 'settings/files_storage',
    keywords: <String>[
      '文件与存储',
      '音乐目录',
      'documents',
      'music',
      '文件夹',
      '导入',
      '文件app',
      'storage',
      'directory',
    ],
  ),
  SettingsSearchItem(
    id: 'files_storage.manual_scan',
    group: SettingsGroupId.filesStorage,
    title: '手动扫描',
    subtitle: '立即触发 Documents/Music/ 增量扫描并查看新增、变更、缺失与异常摘要',
    routeKey: 'settings/files_storage',
    keywords: <String>[
      '文件与存储',
      '手动扫描',
      '重新扫描',
      '刷新曲库',
      '增量扫描',
      '索引',
      'scan',
      'rescan',
    ],
  ),
  SettingsSearchItem(
    id: 'files_storage.cache_limit_and_clear',
    group: SettingsGroupId.filesStorage,
    title: '可清理缓存容量与清理',
    subtitle: '调整封面缓存上限（256 MB～8 GB）或一键清理可重建图像缓存',
    routeKey: 'settings/files_storage',
    keywords: <String>[
      '文件与存储',
      '缓存',
      '缓存容量',
      '清理缓存',
      '一键清理',
      '封面缓存',
      '存储空间',
      'cache',
      'clear',
      '256',
      '8gb',
    ],
  ),

  // 5. 外观与交互
  SettingsSearchItem(
    id: 'appearance.theme_mode',
    group: SettingsGroupId.appearance,
    title: '显示模式',
    subtitle: '切换跟随系统、浅色或深色外观模式',
    routeKey: 'settings/appearance',
    keywords: <String>[
      '外观与交互',
      '显示模式',
      '深色模式',
      '浅色模式',
      '跟随系统',
      '夜间模式',
      'dark',
      'light',
      'system',
      'theme',
    ],
  ),
  SettingsSearchItem(
    id: 'appearance.visual_theme',
    group: SettingsGroupId.appearance,
    title: '界面主题',
    subtitle: '杉菜水姬艺术版 V3.2（首版专属视觉体系）',
    routeKey: 'settings/appearance',
    keywords: <String>[
      '外观与交互',
      '界面主题',
      '杉菜水姬',
      '艺术版',
      'v3.2',
      '视觉',
      'sugina',
      'theme',
    ],
  ),

  // 6. 备份与迁移
  SettingsSearchItem(
    id: 'backup_migration.export_favorites',
    group: SettingsGroupId.backupMigration,
    title: '导出收藏',
    subtitle: '将原生整张收藏与独立单曲收藏导出为 .fidelune-backup.json',
    routeKey: 'settings/backup_migration',
    keywords: <String>[
      '备份与迁移',
      '导出收藏',
      '备份',
      '迁移',
      'fidelune-backup',
      'json',
      'favorites',
      'export',
    ],
  ),
  SettingsSearchItem(
    id: 'backup_migration.export_playlists',
    group: SettingsGroupId.backupMigration,
    title: '导出歌单',
    subtitle: '导出单个或全部自定义歌单，原始音乐文件请通过 iOS「文件」单独导出',
    routeKey: 'settings/backup_migration',
    keywords: <String>[
      '备份与迁移',
      '导出歌单',
      '自定义歌单',
      '原始音乐',
      '迁移',
      'playlists',
      'export',
    ],
  ),
  SettingsSearchItem(
    id: 'backup_migration.restore_backup',
    group: SettingsGroupId.backupMigration,
    title: '恢复备份',
    subtitle: '只读预检 .fidelune-backup.json 并解决重名与歧义后事务恢复',
    routeKey: 'settings/backup_migration',
    keywords: <String>[
      '备份与迁移',
      '恢复备份',
      '导入备份',
      '还原',
      'restore',
      'import',
      'backup',
    ],
  ),

  // 7. 关于 Fidelune
  SettingsSearchItem(
    id: 'about.version_and_build',
    group: SettingsGroupId.about,
    title: '版本与构建号',
    subtitle: '查看并复制当前应用版本与构建号信息',
    routeKey: 'settings/about',
    keywords: <String>[
      '关于',
      'fidelune',
      '版本',
      '构建号',
      '复制',
      'version',
      'build',
      'about',
    ],
  ),
  SettingsSearchItem(
    id: 'about.licenses_and_privacy',
    group: SettingsGroupId.about,
    title: '开源许可与隐私说明',
    subtitle: '查看开源软件许可协议、纯本地数据存储与隐私边界说明',
    routeKey: 'settings/about',
    keywords: <String>[
      '关于',
      '开源许可',
      '许可证',
      '隐私',
      '数据说明',
      '项目介绍',
      'license',
      'privacy',
    ],
  ),
  SettingsSearchItem(
    id: 'about.support_developer',
    group: SettingsGroupId.about,
    title: '支持开发者',
    subtitle: '本地致谢、问题反馈指引与版本信息复制',
    routeKey: 'settings/about',
    keywords: <String>[
      '关于',
      '支持开发者',
      '致谢',
      '反馈',
      '问题反馈',
      'support',
      'feedback',
    ],
  ),
];

/// Domain search engine implementing `DATA_AND_MODULE_DESIGN.md` §7 and
/// `V1_PRODUCT_RULES.md` §M2.5 / §M3.1.
class SearchService {
  SearchService(this._db);

  final FideluneDatabase _db;

  /// Normalizes and splits a raw user search query into non-empty NFC-folded
  /// whitespace-delimited terms.
  static List<String> normalizeQueryTerms(String rawQuery) {
    final normalized = normalizeName(rawQuery, collapseWhitespace: true);
    if (normalized.isEmpty) {
      return const <String>[];
    }
    return normalized
        .split(' ')
        .where((term) => term.isNotEmpty)
        .toList(growable: false);
  }

  /// Grouped music search across albums, tracks, person/group categories,
  /// genre categories, and playlists.
  ///
  /// - V1 local-only: [MusicSearchScope.nonPersonal] cleanly returns empty.
  /// - Uses FTS5 trigram `MATCH` (weights 10 / 4 / 1) when EVERY token has
  ///   `>= 3` Unicode scalar values; falls back to parameterized
  ///   `LIKE ? ESCAPE '!'` across the exact same three fields when any token
  ///   has 1–2 scalars or mixed lengths.
  /// - Enforces live visibility joins so removed, suppressed, retired, deleted,
  ///   `restore_anchor`, and non-playable gray entities are never returned.
  /// - Returns BOTH preview items (up to [groupLimit] per group) AND the full
  ///   ordered [GroupedSearchResults.allMatchedTrackIds] for `search_tracks`
  ///   playback context creation.
  Future<GroupedSearchResults> searchMusic(
    String query, {
    required MusicSearchScope scope,
    required int querySeq,
    int groupLimit = 5,
  }) async {
    final effectiveLimit = groupLimit < 0 ? 0 : groupLimit;
    final terms = normalizeQueryTerms(query);
    if (terms.isEmpty || scope == MusicSearchScope.nonPersonal) {
      return GroupedSearchResults.empty(
        querySeq: querySeq,
        query: query,
        scope: scope,
      );
    }

    final results = await Future.wait<Object>(<Future<Object>>[
      _queryGroupWithTotal(
        terms: terms,
        scope: scope,
        entityType: SearchEntityType.album,
        limit: effectiveLimit,
        offset: 0,
      ),
      _queryTracksGroupAndAllIds(
        terms: terms,
        scope: scope,
        previewLimit: effectiveLimit,
      ),
      _queryGroupWithTotal(
        terms: terms,
        scope: scope,
        entityType: SearchEntityType.categoryPerson,
        limit: effectiveLimit,
        offset: 0,
      ),
      _queryGroupWithTotal(
        terms: terms,
        scope: scope,
        entityType: SearchEntityType.categoryGenre,
        limit: effectiveLimit,
        offset: 0,
      ),
      _queryGroupWithTotal(
        terms: terms,
        scope: scope,
        entityType: SearchEntityType.playlist,
        limit: effectiveLimit,
        offset: 0,
      ),
    ]);

    final albumsGroup = results[0] as _GroupQueryResult;
    final tracksGroup = results[1] as _TracksGroupQueryResult;
    final peopleGroup = results[2] as _GroupQueryResult;
    final genresGroup = results[3] as _GroupQueryResult;
    final playlistsGroup = results[4] as _GroupQueryResult;

    return GroupedSearchResults(
      querySeq: querySeq,
      query: query,
      scope: scope,
      albums: albumsGroup.items,
      tracks: tracksGroup.previewItems,
      allMatchedTrackIds: tracksGroup.allMatchedTrackIds,
      peopleAndGroups: peopleGroup.items,
      genres: genresGroup.items,
      playlists: playlistsGroup.items,
      totalCounts: Map<SearchEntityType, int>.unmodifiable(
        <SearchEntityType, int>{
          SearchEntityType.album: albumsGroup.totalCount,
          SearchEntityType.track: tracksGroup.allMatchedTrackIds.length,
          SearchEntityType.categoryPerson: peopleGroup.totalCount,
          SearchEntityType.categoryGenre: genresGroup.totalCount,
          SearchEntityType.playlist: playlistsGroup.totalCount,
        },
      ),
    );
  }

  /// Paginated full results for a single entity group, matching the exact same
  /// visibility, field coverage, and deterministic ranking as [searchMusic].
  Future<List<SearchHitItem>> searchMusicGroupAll(
    String query,
    MusicSearchScope scope,
    SearchEntityType entityType, {
    int limit = 50,
    int offset = 0,
  }) async {
    if (limit <= 0) {
      return const <SearchHitItem>[];
    }
    final safeOffset = offset < 0 ? 0 : offset;
    final terms = normalizeQueryTerms(query);
    if (terms.isEmpty || scope == MusicSearchScope.nonPersonal) {
      return const <SearchHitItem>[];
    }

    return _queryGroupItems(
      terms: terms,
      scope: scope,
      entityType: entityType,
      limit: limit,
      offset: safeOffset,
    );
  }

  /// Records a non-empty query into the shared 20-item `music` recent-search
  /// bucket (§7 P13 A).
  Future<void> recordMusicSearch(String query, {int? nowMs}) {
    final norm = normalizeName(query, collapseWhitespace: true);
    if (norm.isEmpty) {
      return Future<void>.value();
    }
    return _db.recordRecentSearch(
      scopeBucket: RecentSearchBuckets.music,
      queryRaw: query.trim(),
      queryNorm: norm,
      nowMs: nowMs,
    );
  }

  /// Records a non-empty query into the independent 10-item `settings`
  /// recent-search bucket (§7 P13 A).
  Future<void> recordSettingsSearch(String query, {int? nowMs}) {
    final norm = normalizeName(query, collapseWhitespace: true);
    if (norm.isEmpty) {
      return Future<void>.value();
    }
    return _db.recordRecentSearch(
      scopeBucket: RecentSearchBuckets.settings,
      queryRaw: query.trim(),
      queryNorm: norm,
      nowMs: nowMs,
    );
  }

  /// Returns recent searches for [bucket] (`'music'` or `'settings'`), ordered
  /// newest-first.
  Future<List<RecentSearchRow>> getRecentSearches(String bucket) {
    _validateBucket(bucket);
    return _db.getRecentSearches(scopeBucket: bucket);
  }

  /// Deletes a single recent search entry from [bucket] only.
  Future<void> deleteRecentSearch(String bucket, String queryNorm) async {
    _validateBucket(bucket);
    final normalized = normalizeName(queryNorm, collapseWhitespace: true);
    if (normalized.isEmpty) {
      return;
    }
    await _db.runWriteTransaction<void>(
      (tx) async {
        final deleted = await tx.update(
          'DELETE FROM recent_searches '
          'WHERE scope_bucket = ? AND query_norm = ?;',
          <Object?>[bucket, normalized],
        );
        if (deleted > 0) {
          tx.markTableChanged('recent_searches');
        }
      },
      fullSync: false,
    );
  }

  /// Clears all recent searches in [bucket] without affecting the other bucket.
  Future<void> clearRecentSearches(String bucket) async {
    _validateBucket(bucket);
    await _db.runWriteTransaction<void>(
      (tx) async {
        final deleted = await tx.update(
          'DELETE FROM recent_searches WHERE scope_bucket = ?;',
          <Object?>[bucket],
        );
        if (deleted > 0) {
          tx.markTableChanged('recent_searches');
        }
      },
      fullSync: false,
    );
  }

  /// Searches all 7 V1.0 Settings groups & sub-settings items by title,
  /// subtitle, group name, and keywords (Settings-tab search only; never
  /// touches music tables).
  List<SettingsSearchItem> searchSettings(String query) {
    final terms = normalizeQueryTerms(query);
    if (terms.isEmpty) {
      return const <SettingsSearchItem>[];
    }

    final fullNorm = terms.join(' ');
    final scored = <({SettingsSearchItem item, int score})>[];

    for (final item in kSettingsSearchCatalog) {
      final groupNorm = normalizeName(item.group.displayTitle);
      final titleNorm = normalizeName(item.title);
      final subtitleNorm = normalizeName(item.subtitle);
      final keywordsNorm = item.keywords.map(normalizeName).join(' ');
      final combined = '$groupNorm $titleNorm $subtitleNorm $keywordsNorm';

      var allMatched = true;
      for (final term in terms) {
        if (!combined.contains(term)) {
          allMatched = false;
          break;
        }
      }
      if (!allMatched) {
        continue;
      }

      final int score;
      if (titleNorm == fullNorm || groupNorm == fullNorm) {
        score = 0;
      } else if (titleNorm.startsWith(fullNorm) ||
          groupNorm.startsWith(fullNorm)) {
        score = 1;
      } else if (titleNorm.contains(fullNorm) ||
          terms.every(titleNorm.contains)) {
        score = 2;
      } else if (groupNorm.contains(fullNorm) ||
          subtitleNorm.contains(fullNorm)) {
        score = 3;
      } else {
        score = 4;
      }

      scored.add((item: item, score: score));
    }

    scored.sort((a, b) {
      final cmp = a.score.compareTo(b.score);
      if (cmp != 0) return cmp;
      return a.item.id.compareTo(b.item.id);
    });

    return List<SettingsSearchItem>.unmodifiable(
      scored.map((e) => e.item),
    );
  }

  /// Rebuilds `search_docs_meta` from all currently visible active business
  /// entities and refreshes the external-content FTS5 index with integrity
  /// verification (§7).
  Future<void> rebuildSearchIndexFromBusinessTables() async {
    await _db.runWriteTransaction<void>(
      (tx) async {
        await tx.execute('DELETE FROM search_docs_meta;');

        // 1. Active local albums (excluding removed, suppressed, cancelled,
        //    deleted, missing_folder, and restore_anchor).
        final albumRows = await tx.select('''
SELECT a.album_id,
       a.source_type,
       a.title_display,
       a.title_raw,
       a.artist_display,
       a.record_label_raw,
       a.year
FROM albums a
WHERE a.status = 'active';
''');
        for (final row in albumRows) {
          final id = row['album_id']! as String;
          final sourceType = (row['source_type'] as String?) ?? 'local';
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
          await tx.insert(
            '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
) VALUES ('album', ?, ?, ?, ?, ?);''',
            <Object?>[
              id,
              sourceType,
              normalizeName(titleDisp),
              normalizeName(artistDisp),
              normalizeName(extraParts.join(' ')),
            ],
          );
        }

        // 2. Active playable tracks belonging to active native albums.
        final trackRows = await tx.select('''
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
WHERE t.status = 'active';
''');
        for (final row in trackRows) {
          final id = row['track_id']! as String;
          final sourceType = (row['source_type'] as String?) ?? 'local';
          final titleRaw = (row['title_raw'] as String?) ?? '';
          final artistRaw = (row['artist_raw'] as String?) ?? '';
          final albumRaw = (row['album_raw'] as String?) ?? '';
          final albumArtist = (row['album_artist_raw'] as String?) ?? '';
          final composer = (row['composer_raw'] as String?) ?? '';
          final genre = (row['genre_raw'] as String?) ?? '';
          final nativeAlbumTitle =
              (row['native_album_title'] as String?) ?? '';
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
          await tx.insert(
            '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
) VALUES ('track', ?, ?, ?, ?, ?);''',
            <Object?>[
              id,
              sourceType,
              normalizeName(titleRaw),
              normalizeName(subtitleParts.join(' ')),
              normalizeName(extraParts.join(' ')),
            ],
          );
        }

        // 3. Active categories (person_group & genre).
        final catRows = await tx.select('''
SELECT category_id, dimension, name_display, role_hint
FROM categories
WHERE status = 'active';
''');
        for (final row in catRows) {
          final id = row['category_id']! as String;
          final dimension = row['dimension']! as String;
          final entityType =
              dimension == 'genre' ? 'category_genre' : 'category_person';
          final nameDisplay = (row['name_display'] as String?) ?? '';
          final roleHint = (row['role_hint'] as String?) ?? '';
          await tx.insert(
            '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
) VALUES (?, ?, 'local', ?, ?, '');''',
            <Object?>[
              entityType,
              id,
              normalizeName(nameDisplay),
              normalizeName(roleHint),
            ],
          );
        }

        // 4. Playlists.
        final playlistRows = await tx.select(
          'SELECT playlist_id, name FROM playlists;',
        );
        for (final row in playlistRows) {
          final id = row['playlist_id']! as String;
          final name = (row['name'] as String?) ?? '';
          await tx.insert(
            '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
) VALUES ('playlist', ?, 'local', ?, '', '');''',
            <Object?>[id, normalizeName(name)],
          );
        }

        await tx.execute(
          "INSERT INTO search_docs_fts(search_docs_fts) VALUES('rebuild');",
        );
        await tx.execute(
          "INSERT INTO search_docs_fts(search_docs_fts) VALUES('integrity-check');",
        );
      },
      notifyTables: const <String>{'search_docs_meta', 'search_docs_fts'},
      fullSync: true,
    );
  }

  static void _validateBucket(String bucket) {
    if (bucket != RecentSearchBuckets.music &&
        bucket != RecentSearchBuckets.settings) {
      throw ArgumentError.value(
        bucket,
        'bucket',
        'Recent search bucket must be "music" or "settings".',
      );
    }
  }

  Future<_GroupQueryResult> _queryGroupWithTotal({
    required List<String> terms,
    required MusicSearchScope scope,
    required SearchEntityType entityType,
    required int limit,
    required int offset,
  }) async {
    final total = await _countGroupMatches(
      terms: terms,
      scope: scope,
      entityType: entityType,
    );
    if (total == 0 || limit <= 0) {
      return _GroupQueryResult(
        items: const <SearchHitItem>[],
        totalCount: total,
      );
    }
    final items = await _queryGroupItems(
      terms: terms,
      scope: scope,
      entityType: entityType,
      limit: limit,
      offset: offset,
    );
    return _GroupQueryResult(items: items, totalCount: total);
  }

  Future<_TracksGroupQueryResult> _queryTracksGroupAndAllIds({
    required List<String> terms,
    required MusicSearchScope scope,
    required int previewLimit,
  }) async {
    final allTrackIds = await _queryAllMatchedTrackIds(
      terms: terms,
      scope: scope,
    );
    if (allTrackIds.isEmpty || previewLimit <= 0) {
      return _TracksGroupQueryResult(
        previewItems: const <SearchHitItem>[],
        allMatchedTrackIds: allTrackIds,
      );
    }
    final previewItems = await _queryGroupItems(
      terms: terms,
      scope: scope,
      entityType: SearchEntityType.track,
      limit: previewLimit,
      offset: 0,
    );
    return _TracksGroupQueryResult(
      previewItems: previewItems,
      allMatchedTrackIds: allTrackIds,
    );
  }

  Future<int> _countGroupMatches({
    required List<String> terms,
    required MusicSearchScope scope,
    required SearchEntityType entityType,
  }) async {
    final queryParts = _buildSearchQueryParts(
      terms: terms,
      scope: scope,
      entityType: entityType,
      includeRankExpr: false,
    );
    final sql = '''
SELECT COUNT(*) AS cnt
${queryParts.fromAndJoinSql}
WHERE ${queryParts.whereSql};
''';
    final row = await _db.selectSingleOrNullMap(sql, queryParts.whereArgs);
    return (row?['cnt'] as int?) ?? 0;
  }

  Future<List<String>> _queryAllMatchedTrackIds({
    required List<String> terms,
    required MusicSearchScope scope,
  }) async {
    final queryParts = _buildSearchQueryParts(
      terms: terms,
      scope: scope,
      entityType: SearchEntityType.track,
      includeRankExpr: true,
    );
    final sql = '''
SELECT m.entity_id,
       ${queryParts.rankExprSql} AS rank_score
${queryParts.fromAndJoinSql}
WHERE ${queryParts.whereSql}
ORDER BY rank_score ASC, m.entity_id ASC;
''';
    final rows = await _db.selectMaps(sql, <Object?>[
      ...queryParts.selectArgs,
      ...queryParts.whereArgs,
    ]);
    return List<String>.unmodifiable(
      rows.map((r) => r['entity_id']! as String),
    );
  }

  Future<List<SearchHitItem>> _queryGroupItems({
    required List<String> terms,
    required MusicSearchScope scope,
    required SearchEntityType entityType,
    required int limit,
    required int offset,
  }) async {
    final queryParts = _buildSearchQueryParts(
      terms: terms,
      scope: scope,
      entityType: entityType,
      includeRankExpr: true,
    );

    final String projectionSql;
    switch (entityType) {
      case SearchEntityType.album:
        projectionSql = '''
  m.entity_id,
  m.source_type,
  a.title_display         AS hit_title,
  a.artist_display        AS hit_subtitle,
  a.cover_artwork_sha256  AS hit_artwork,
  a.album_id              AS hit_album_id,
  NULL                    AS hit_is_system,
  NULL                    AS hit_dimension,
  NULL                    AS hit_role_hint,
  NULL                    AS hit_duration_ms,
  NULL                    AS hit_audio_badge''';
      case SearchEntityType.track:
        projectionSql = '''
  m.entity_id,
  m.source_type,
  t.title_raw             AS hit_title,
  CASE
    WHEN t.artist_raw <> '' AND na.title_display <> '' THEN t.artist_raw || ' · ' || na.title_display
    WHEN t.artist_raw <> '' THEN t.artist_raw
    ELSE na.title_display
  END                     AS hit_subtitle,
  COALESCE(t.artwork_sha256, na.cover_artwork_sha256) AS hit_artwork,
  t.native_album_id       AS hit_album_id,
  NULL                    AS hit_is_system,
  NULL                    AS hit_dimension,
  NULL                    AS hit_role_hint,
  t.duration_ms           AS hit_duration_ms,
  t.audio_badge           AS hit_audio_badge''';
      case SearchEntityType.categoryPerson:
      case SearchEntityType.categoryGenre:
        projectionSql = '''
  m.entity_id,
  m.source_type,
  c.name_display          AS hit_title,
  COALESCE(c.role_hint, '') AS hit_subtitle,
  NULL                    AS hit_artwork,
  NULL                    AS hit_album_id,
  NULL                    AS hit_is_system,
  c.dimension             AS hit_dimension,
  c.role_hint             AS hit_role_hint,
  NULL                    AS hit_duration_ms,
  NULL                    AS hit_audio_badge''';
      case SearchEntityType.playlist:
        projectionSql = '''
  m.entity_id,
  m.source_type,
  p.name                  AS hit_title,
  ''                      AS hit_subtitle,
  NULL                    AS hit_artwork,
  NULL                    AS hit_album_id,
  p.is_system             AS hit_is_system,
  NULL                    AS hit_dimension,
  NULL                    AS hit_role_hint,
  NULL                    AS hit_duration_ms,
  NULL                    AS hit_audio_badge''';
    }

    final sql = '''
SELECT $projectionSql,
       ${queryParts.rankExprSql} AS rank_score
${queryParts.fromAndJoinSql}
WHERE ${queryParts.whereSql}
ORDER BY rank_score ASC, m.entity_id ASC
LIMIT ? OFFSET ?;
''';
    final args = <Object?>[
      ...queryParts.selectArgs,
      ...queryParts.whereArgs,
      limit,
      offset,
    ];
    final rows = await _db.selectMaps(sql, args);
    return List<SearchHitItem>.unmodifiable(
      rows.map(
        (r) => SearchHitItem(
          entityType: entityType,
          entityId: r['entity_id']! as String,
          sourceType: (r['source_type'] as String?) ?? 'local',
          title: (r['hit_title'] as String?) ?? '',
          subtitle: (r['hit_subtitle'] as String?) ?? '',
          artworkSha256: r['hit_artwork'] as String?,
          rankScore: ((r['rank_score'] as num?) ?? 0.0).toDouble(),
          albumId: r['hit_album_id'] as String?,
          isSystemPlaylist: ((r['hit_is_system'] as int?) ?? 0) != 0,
          dimension: r['hit_dimension'] as String?,
          roleHint: r['hit_role_hint'] as String?,
          durationMs: r['hit_duration_ms'] as int?,
          audioBadge: r['hit_audio_badge'] as String?,
        ),
      ),
    );
  }

  _SearchSqlParts _buildSearchQueryParts({
    required List<String> terms,
    required MusicSearchScope scope,
    required SearchEntityType entityType,
    required bool includeRankExpr,
  }) {
    final useFtsTrigram = terms.every((t) => t.runes.length >= 3);
    final selectArgs = <Object?>[];
    final whereArgs = <Object?>[];
    final fromBuf = StringBuffer();
    final whereBuf = StringBuffer();
    late final String rankExprSql;

    if (useFtsTrigram) {
      fromBuf.write(
        'FROM search_docs_fts '
        'JOIN search_docs_meta m ON m.doc_rowid = search_docs_fts.rowid ',
      );
      rankExprSql = 'bm25(search_docs_fts, 10.0, 4.0, 1.0)';
      whereBuf.write('search_docs_fts MATCH ?');
      whereArgs.add(buildFtsTrigramQuery(terms));
    } else {
      fromBuf.write('FROM search_docs_meta m ');
      final fullNorm = terms.join(' ');
      final escapedFull = escapeLikePattern(fullNorm);
      if (includeRankExpr) {
        rankExprSql = '''
CASE
  WHEN m.title_norm = ? THEN 0.0
  WHEN m.title_norm LIKE ? ESCAPE '!' THEN 1.0
  WHEN m.title_norm LIKE ? ESCAPE '!' THEN 2.0
  WHEN m.subtitle_norm LIKE ? ESCAPE '!' THEN 3.0
  ELSE 4.0
END''';
        selectArgs.addAll(<Object?>[
          fullNorm,
          '$escapedFull%',
          '%$escapedFull%',
          '%$escapedFull%',
        ]);
      } else {
        rankExprSql = '0.0';
      }
      whereBuf.write('1 = 1');
      for (final term in terms) {
        final likePattern = '%${escapeLikePattern(term)}%';
        whereBuf.write(
          " AND (m.title_norm LIKE ? ESCAPE '!' "
          "OR m.subtitle_norm LIKE ? ESCAPE '!' "
          "OR m.extra_norm LIKE ? ESCAPE '!')",
        );
        whereArgs.addAll(<Object?>[likePattern, likePattern, likePattern]);
      }
    }

    // Live visibility join against authoritative business tables so removed,
    // suppressed, retired, deleted, restore_anchor, or non-playable gray items
    // can never leak into search results (§7).
    switch (entityType) {
      case SearchEntityType.album:
        fromBuf.write(
          "JOIN albums a ON a.album_id = m.entity_id AND a.status = 'active' ",
        );
      case SearchEntityType.track:
        fromBuf.write(
          "JOIN tracks t ON t.track_id = m.entity_id AND t.status = 'active' "
          'JOIN physical_files pf ON pf.file_id = t.file_id '
          "AND pf.status = 'active' AND pf.codec <> 'unreadable' "
          "JOIN albums na ON na.album_id = t.native_album_id AND na.status = 'active' ",
        );
      case SearchEntityType.categoryPerson:
        fromBuf.write(
          'JOIN categories c ON c.category_id = m.entity_id '
          "AND c.dimension = 'person_group' AND c.status = 'active' ",
        );
      case SearchEntityType.categoryGenre:
        fromBuf.write(
          'JOIN categories c ON c.category_id = m.entity_id '
          "AND c.dimension = 'genre' AND c.status = 'active' ",
        );
      case SearchEntityType.playlist:
        fromBuf.write('JOIN playlists p ON p.playlist_id = m.entity_id ');
    }

    whereBuf.write(' AND m.entity_type = ?');
    whereArgs.add(entityType.dbValue);

    switch (scope) {
      case MusicSearchScope.personal:
        whereBuf.write(" AND m.source_type IN ('local', 'remote_personal')");
      case MusicSearchScope.all:
        whereBuf.write(" AND m.source_type = 'local'");
      case MusicSearchScope.nonPersonal:
        whereBuf.write(' AND 1 = 0');
    }

    return _SearchSqlParts(
      fromAndJoinSql: fromBuf.toString(),
      whereSql: whereBuf.toString(),
      rankExprSql: rankExprSql,
      selectArgs: selectArgs,
      whereArgs: whereArgs,
    );
  }
}

class _SearchSqlParts {
  const _SearchSqlParts({
    required this.fromAndJoinSql,
    required this.whereSql,
    required this.rankExprSql,
    required this.selectArgs,
    required this.whereArgs,
  });

  final String fromAndJoinSql;
  final String whereSql;
  final String rankExprSql;
  final List<Object?> selectArgs;
  final List<Object?> whereArgs;
}

class _GroupQueryResult {
  const _GroupQueryResult({
    required this.items,
    required this.totalCount,
  });

  final List<SearchHitItem> items;
  final int totalCount;
}

class _TracksGroupQueryResult {
  const _TracksGroupQueryResult({
    required this.previewItems,
    required this.allMatchedTrackIds,
  });

  final List<SearchHitItem> previewItems;
  final List<String> allMatchedTrackIds;
}

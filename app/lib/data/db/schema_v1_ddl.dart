/// Verbatim Schema v1 DDL for Fidelune SQLite + Drift persistence layer.
///
/// Strictly matches `docs/architecture/DATA_AND_MODULE_DESIGN.md` §7
/// (lines 278-756, G2 APPROVED).
library;

/// Current schema version tracked via SQLite `PRAGMA user_version`.
const int kFideluneSchemaVersion = 1;

/// Fixed identifier for the built-in single-track Favorites playlist.
const String kSystemFavoritesPlaylistId = 'sys_favorites';

/// All physical table names created by Schema v1 (excluding `album_tracks`
/// view and internal FTS5 shadow tables).
const Set<String> kSchemaV1TableNames = <String>{
  'physical_files',
  'albums',
  'tracks',
  'album_links',
  'album_favorites',
  'playlists',
  'playlist_items',
  'categories',
  'track_categories',
  'folder_category_suggestions',
  'correction_rules',
  'recovery_records',
  'track_lyrics',
  'album_aux_files',
  'playback_state',
  'playback_context_items',
  'play_history',
  'playback_receipts',
  'search_docs_meta',
  'search_docs_fts',
  'recent_searches',
  'app_settings',
  'scan_runs',
  'scan_issues',
  'fs_operation_journal',
  'cache_entries',
  'pending_album_favorites',
  'backup_restore_history',
};

/// Ordered, verbatim Schema v1 DDL statements executed inside Drift's
/// `MigrationStrategy.onCreate` transaction.
const List<String> kSchemaV1Statements = <String>[
  // 1. 四维核心表：physical_files / albums / tracks / album_tracks
  '''
CREATE TABLE physical_files (
  file_id              TEXT NOT NULL PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  source_uri           TEXT NOT NULL,
  path_spelling        TEXT,
  file_size_bytes      INTEGER NOT NULL CHECK(file_size_bytes >= 0),
  mtime_ns             INTEGER NOT NULL,
  revision             INTEGER NOT NULL DEFAULT 1,
  volume_key           TEXT,
  identity_session     TEXT,
  fs_resource_id       TEXT,
  document_id          INTEGER,
  generation_id        TEXT,
  file_protection      TEXT,

  codec                TEXT NOT NULL,
  is_lossless          INTEGER NOT NULL DEFAULT 0 CHECK (is_lossless IN (0, 1)),
  is_dsd               INTEGER NOT NULL DEFAULT 0 CHECK (is_dsd IN (0, 1)),
  sample_rate          INTEGER NOT NULL DEFAULT 0,
  bit_depth            INTEGER,
  channels             INTEGER NOT NULL DEFAULT 0,
  bitrate_kbps         INTEGER,
  total_pcm_frames     INTEGER NOT NULL DEFAULT 0,
  duration_ms          INTEGER NOT NULL DEFAULT 0,
  quick_hash_algo      TEXT NOT NULL DEFAULT '4pt_192k_v1',
  quick_content_hash   TEXT,
  full_content_hash    TEXT,
  audio_digest_v1      TEXT,
  artwork_sha256       TEXT,

  is_cue_image         INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_image IN (0, 1)),
  cue_relative_path    TEXT,
  cue_sha256           TEXT,
  cue_size_bytes       INTEGER,
  cue_mtime_ns         INTEGER,

  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'missing_file', 'replaced_conflict', 'corrupt_unreadable', 'deleted_physical')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);''',
  '''
CREATE UNIQUE INDEX idx_files_active_uri
  ON physical_files(source_type, source_uri)
  WHERE status IN ('active', 'corrupt_unreadable');''',
  'CREATE INDEX idx_files_fs_res    ON physical_files(fs_resource_id) WHERE fs_resource_id IS NOT NULL;',
  'CREATE INDEX idx_files_doc_id    ON physical_files(document_id)    WHERE document_id IS NOT NULL;',
  'CREATE INDEX idx_files_size_qh   ON physical_files(file_size_bytes, quick_hash_algo, quick_content_hash);',
  'CREATE INDEX idx_files_fullhash  ON physical_files(full_content_hash) WHERE full_content_hash IS NOT NULL;',
  'CREATE INDEX idx_files_status    ON physical_files(status);',
  '''
CREATE TABLE albums (
  album_id             TEXT NOT NULL PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  album_kind           TEXT NOT NULL DEFAULT 'native'
                       CHECK (album_kind IN ('native', 'custom_folder')),
  origin_key           TEXT NOT NULL,
  folder_rel_path      TEXT NOT NULL,
  folder_fs_res_id     TEXT,
  folder_session       TEXT,
  folder_volume_key    TEXT,
  favorite_rev         INTEGER NOT NULL DEFAULT 0,
  title_raw            TEXT NOT NULL,
  title_display        TEXT NOT NULL,
  artist_display       TEXT NOT NULL DEFAULT '',
  year                 INTEGER,
  release_date_raw     TEXT,
  record_label_raw     TEXT,
  copyright_raw        TEXT,
  description_raw      TEXT,
  cover_artwork_sha256 TEXT,
  badge_flags          INTEGER NOT NULL DEFAULT 0,
  content_size_sig     TEXT,
  content_full_sig     TEXT,
  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'removed_from_library', 'suppressed_duplicate', 'missing_folder', 'deleted_physical', 'cancelled_custom', 'restore_anchor')),
  added_at_ms          INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL,
  CHECK (status <> 'restore_anchor' OR album_kind = 'native'),
  CHECK (status <> 'cancelled_custom' OR album_kind = 'custom_folder')
);''',
  '''
CREATE UNIQUE INDEX idx_albums_active_origin
  ON albums(source_type, origin_key)
  WHERE status = 'active';''',
  'CREATE INDEX idx_albums_kind_status  ON albums(album_kind, status, added_at_ms DESC);',
  'CREATE INDEX idx_albums_folder_path  ON albums(folder_rel_path);',
  "CREATE INDEX idx_albums_size_sig     ON albums(content_size_sig) WHERE album_kind = 'native' AND status = 'active';",
  "CREATE INDEX idx_albums_full_sig     ON albums(content_full_sig) WHERE album_kind = 'native' AND status = 'active';",
  '''
CREATE TABLE tracks (
  track_id             TEXT NOT NULL PRIMARY KEY,
  file_id              TEXT NOT NULL REFERENCES physical_files(file_id) ON DELETE RESTRICT,
  native_album_id      TEXT NOT NULL REFERENCES albums(album_id) ON DELETE RESTRICT,

  is_cue_track         INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_track IN (0, 1)),
  cue_track_no         INTEGER NOT NULL DEFAULT 0,
  start_frame          INTEGER NOT NULL DEFAULT 0 CHECK(start_frame >= 0),
  end_frame            INTEGER CHECK(end_frame IS NULL OR end_frame > start_frame),
  pregap_start_frame   INTEGER,

  title_raw            TEXT NOT NULL,
  artist_raw           TEXT NOT NULL DEFAULT '',
  album_raw            TEXT NOT NULL DEFAULT '',
  album_artist_raw     TEXT NOT NULL DEFAULT '',
  composer_raw         TEXT NOT NULL DEFAULT '',
  genre_raw            TEXT NOT NULL DEFAULT '',
  year                 INTEGER,
  disc_number          INTEGER NOT NULL DEFAULT 1,
  disc_total           INTEGER,
  track_number         INTEGER NOT NULL DEFAULT 0,
  track_total          INTEGER,
  duration_ms          INTEGER NOT NULL DEFAULT 0,
  audio_badge          TEXT NOT NULL DEFAULT 'none' CHECK (audio_badge IN ('none', 'cd', 'hi_res')),
  artwork_sha256       TEXT,
  has_embedded_lyrics  INTEGER NOT NULL DEFAULT 0 CHECK (has_embedded_lyrics IN (0, 1)),
  raw_tags_json        TEXT,

  favorite_rev         INTEGER NOT NULL DEFAULT 0,
  has_ever_played      INTEGER NOT NULL DEFAULT 0 CHECK (has_ever_played IN (0, 1)),
  has_completed_80pct  INTEGER NOT NULL DEFAULT 0 CHECK (has_completed_80pct IN (0, 1)),
  play_count           INTEGER NOT NULL DEFAULT 0,
  first_played_at_ms   INTEGER,
  last_played_at_ms    INTEGER,

  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'removed_from_library', 'retired', 'deleted_physical')),
  added_at_ms          INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);''',
  'CREATE INDEX idx_tracks_file        ON tracks(file_id);',
  'CREATE INDEX idx_tracks_native_alb  ON tracks(native_album_id, disc_number, track_number);',
  'CREATE INDEX idx_tracks_status      ON tracks(status);',
  'CREATE INDEX idx_tracks_unplayed    ON tracks(status, has_ever_played);',
  '''
CREATE TABLE album_links (
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  added_at_ms          INTEGER NOT NULL,
  PRIMARY KEY (album_id, track_id)
);''',
  '''
CREATE VIEW album_tracks AS
SELECT native_album_id AS album_id, track_id,
       disc_number, track_number, added_at_ms FROM tracks
UNION ALL
SELECT l.album_id, l.track_id, t.disc_number, t.track_number, l.added_at_ms
FROM album_links l JOIN tracks t ON t.track_id=l.track_id;''',
  'CREATE INDEX idx_album_tracks_track ON album_links(track_id);',

  // 2. 收藏与歌单表：整张收藏独立于单曲收藏（内置歌单 sys_favorites）
  '''
CREATE TABLE album_favorites (
  album_id             TEXT NOT NULL PRIMARY KEY REFERENCES albums(album_id) ON DELETE CASCADE,
  favorited_at_ms      INTEGER NOT NULL
);''',
  '''
CREATE TABLE playlists (
  playlist_id          TEXT NOT NULL PRIMARY KEY,
  name                 TEXT NOT NULL,
  name_norm            TEXT NOT NULL,
  is_system            INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
  system_kind          TEXT CHECK (system_kind IS NULL OR system_kind IN ('favorites')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL,
  CHECK ((playlist_id = 'sys_favorites' AND is_system = 1 AND system_kind IS 'favorites' AND name_norm = '收藏')
      OR (playlist_id <> 'sys_favorites' AND is_system = 0 AND system_kind IS NULL AND name_norm NOT IN ('收藏','播放历史','')))
);''',
  "INSERT INTO playlists VALUES ('sys_favorites','收藏','收藏',1,'favorites',0,0);",
  '''
CREATE TRIGGER keep_favorites BEFORE DELETE ON playlists WHEN OLD.is_system=1
BEGIN SELECT RAISE(ABORT,'protected playlist'); END;''',
  '''
CREATE TRIGGER lock_favorites BEFORE UPDATE OF playlist_id,name,name_norm,is_system,system_kind
ON playlists WHEN OLD.is_system=1 BEGIN SELECT RAISE(ABORT,'protected playlist'); END;''',
  'CREATE UNIQUE INDEX idx_playlists_unique_name ON playlists(name_norm);',
  '''
CREATE TABLE playlist_items (
  item_id              INTEGER PRIMARY KEY AUTOINCREMENT,
  playlist_id          TEXT NOT NULL REFERENCES playlists(playlist_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  sort_order           INTEGER NOT NULL,
  added_at_ms          INTEGER NOT NULL,
  UNIQUE (playlist_id, track_id)
);''',
  'CREATE INDEX idx_playlist_items_order ON playlist_items(playlist_id, sort_order, item_id);',
  'CREATE INDEX idx_playlist_items_track ON playlist_items(track_id, playlist_id, added_at_ms DESC);',

  // 3. 多维分类与文件夹建议表
  '''
CREATE TABLE categories (
  category_id          TEXT NOT NULL PRIMARY KEY,
  dimension            TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  name_display         TEXT NOT NULL,
  name_norm            TEXT NOT NULL,
  role_hint            TEXT,
  source               TEXT NOT NULL DEFAULT 'auto_tag'
                       CHECK (source IN ('auto_tag', 'folder_suggestion', 'manual')),
  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'suppressed')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);''',
  '''
CREATE UNIQUE INDEX idx_categories_active_unique
  ON categories(dimension, name_norm)
  WHERE status = 'active';''',
  '''
CREATE TABLE track_categories (
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  category_id          TEXT NOT NULL REFERENCES categories(category_id) ON DELETE CASCADE,
  source               TEXT NOT NULL DEFAULT 'auto_tag' CHECK (source IN ('auto_tag', 'manual')),
  is_excluded          INTEGER NOT NULL DEFAULT 0 CHECK (is_excluded IN (0, 1)),
  updated_at_ms        INTEGER NOT NULL,
  PRIMARY KEY (track_id, category_id)
);''',
  'CREATE INDEX idx_track_cat_active ON track_categories(category_id, track_id) WHERE is_excluded = 0;',
  '''
CREATE TABLE folder_category_suggestions (
  suggestion_id        TEXT NOT NULL PRIMARY KEY,
  folder_rel_path      TEXT NOT NULL,
  dimension            TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  suggested_name       TEXT NOT NULL,
  suggested_norm       TEXT NOT NULL,
  status               TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'dismissed')),
  created_at_ms        INTEGER NOT NULL,
  UNIQUE (folder_rel_path, dimension, suggested_norm)
);''',

  // 4. 双轨表：持久纠错标记 + 独立限期恢复记录
  '''
CREATE TABLE correction_rules (
  rule_id              TEXT NOT NULL PRIMARY KEY,
  rule_type            TEXT NOT NULL CHECK (rule_type IN (
                         'remove_album', 'dedup_suppress_album', 'remove_category', 'cancel_custom'
                       )),
  target_album_id      TEXT REFERENCES albums(album_id) ON DELETE RESTRICT,
  target_category_id   TEXT REFERENCES categories(category_id) ON DELETE RESTRICT,
  target_origin_key    TEXT,
  target_content_sig   TEXT,
  target_dimension     TEXT,
  target_name_norm     TEXT,
  is_active            INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
  created_at_ms        INTEGER NOT NULL,
  released_at_ms       INTEGER,
  CHECK ((rule_type='remove_category' AND target_category_id IS NOT NULL
          AND target_dimension IS NOT NULL AND target_name_norm IS NOT NULL AND target_album_id IS NULL)
      OR (rule_type<>'remove_category' AND target_album_id IS NOT NULL AND target_category_id IS NULL))
);''',
  'CREATE UNIQUE INDEX idx_one_album_rule ON correction_rules(target_album_id) WHERE is_active=1;',
  'CREATE UNIQUE INDEX idx_one_category_rule ON correction_rules(target_category_id) WHERE is_active=1;',
  'CREATE INDEX idx_corr_active_origin ON correction_rules(rule_type, target_origin_key) WHERE is_active = 1;',
  'CREATE INDEX idx_corr_active_cat    ON correction_rules(rule_type, target_dimension, target_name_norm) WHERE is_active = 1;',
  '''
CREATE TABLE recovery_records (
  record_id            TEXT NOT NULL PRIMARY KEY,
  record_type          TEXT NOT NULL CHECK (record_type IN ('album', 'category')),
  rule_id              TEXT NOT NULL UNIQUE REFERENCES correction_rules(rule_id) ON DELETE RESTRICT,
  display_name         TEXT NOT NULL,
  display_name_norm    TEXT NOT NULL,
  reason_code          TEXT NOT NULL,
  snapshot_json        TEXT NOT NULL,
  status               TEXT NOT NULL DEFAULT 'recoverable'
                       CHECK (status IN ('recoverable', 'missing_source', 'restored')),
  deleted_at_ms        INTEGER NOT NULL,
  restored_at_ms       INTEGER
);''',
  'CREATE INDEX idx_recovery_type_status ON recovery_records(record_type, status, deleted_at_ms DESC);',
  "CREATE INDEX idx_recovery_expiry      ON recovery_records(deleted_at_ms) WHERE status IN ('recoverable', 'missing_source');",

  // 5. 歌词与附属信息表（手动导入歌词落于 Application Support/imported_lyrics/）
  '''
CREATE TABLE track_lyrics (
  track_id                   TEXT NOT NULL PRIMARY KEY REFERENCES tracks(track_id) ON DELETE CASCADE,
  manual_imported_filename   TEXT,
  manual_imported_at_ms      INTEGER,
  auto_external_relpath      TEXT,
  auto_file_mtime_ns         INTEGER,
  detected_encoding          TEXT,
  last_parse_error           TEXT,
  updated_at_ms              INTEGER NOT NULL
);''',
  '''
CREATE TABLE album_aux_files (
  aux_id               TEXT NOT NULL PRIMARY KEY,
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  aux_kind             TEXT NOT NULL CHECK (aux_kind IN ('rip_log', 'folder_cover')),
  relative_path        TEXT NOT NULL,
  file_size_bytes      INTEGER NOT NULL,
  mtime_ns             INTEGER NOT NULL,
  UNIQUE (album_id, relative_path)
);''',

  // 6. 播放上下文、恢复与最近 500 条历史表
  '''
CREATE TABLE playback_state (
  singleton_id         INTEGER PRIMARY KEY CHECK (singleton_id = 1),
  current_track_id     TEXT REFERENCES tracks(track_id) ON DELETE SET NULL,
  current_position     INTEGER,
  play_mode            TEXT NOT NULL DEFAULT 'sequential'
                       CHECK (play_mode IN ('sequential', 'shuffle', 'repeat_all', 'repeat_one')),
  position_ms          INTEGER NOT NULL DEFAULT 0,
  context_source_kind  TEXT,
  context_source_id    TEXT,
  context_title        TEXT,
  context_subtitle     TEXT,
  updated_at_ms        INTEGER NOT NULL,
  CHECK (current_track_id IS NULL OR current_position IS NOT NULL)
);''',
  '''
CREATE TABLE playback_context_items (
  position             INTEGER PRIMARY KEY,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  shuffle_order        INTEGER NOT NULL DEFAULT 0
);''',
  'CREATE INDEX idx_pb_ctx_shuffle ON playback_context_items(shuffle_order);',
  '''
CREATE TABLE play_history (
  history_id           INTEGER PRIMARY KEY AUTOINCREMENT,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  playback_token       TEXT NOT NULL,
  played_at_ms         INTEGER NOT NULL,
  source_kind          TEXT NOT NULL DEFAULT 'unknown'
);''',
  'CREATE INDEX idx_play_history_recent ON play_history(played_at_ms DESC, history_id DESC);',
  '''
CREATE UNIQUE INDEX idx_play_history_token
  ON play_history(playback_token);''',
  '''
CREATE TABLE playback_receipts (
  token TEXT NOT NULL PRIMARY KEY,
  track_id TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  load_seq INTEGER NOT NULL,
  source_kind TEXT NOT NULL,
  rendered INTEGER NOT NULL DEFAULT 0 CHECK(rendered IN (0,1)),
  completed INTEGER NOT NULL DEFAULT 0 CHECK(completed IN (0,1)),
  suppress_history INTEGER NOT NULL DEFAULT 0 CHECK(suppress_history IN (0,1))
);''',

  // 7. 可重建全文检索、设置、扫描审计、FS 崩溃日志、缓存与备份防重表
  '''
CREATE TABLE search_docs_meta (
  doc_rowid            INTEGER PRIMARY KEY AUTOINCREMENT,
  entity_type          TEXT NOT NULL CHECK (entity_type IN ('album', 'track', 'category_person', 'category_genre', 'playlist')),
  entity_id            TEXT NOT NULL,
  source_type          TEXT NOT NULL DEFAULT 'local',
  title_norm           TEXT NOT NULL,
  subtitle_norm        TEXT NOT NULL DEFAULT '',
  extra_norm           TEXT NOT NULL DEFAULT '',
  UNIQUE (entity_type, entity_id)
);''',
  'CREATE INDEX idx_search_meta_scope ON search_docs_meta(source_type, entity_type);',
  '''
CREATE VIRTUAL TABLE search_docs_fts USING fts5(
  title_norm,
  subtitle_norm,
  extra_norm,
  content='search_docs_meta',
  content_rowid='doc_rowid',
  tokenize='trigram'
);''',
  '''
CREATE TRIGGER search_ai AFTER INSERT ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(rowid,title_norm,subtitle_norm,extra_norm)
  VALUES(new.doc_rowid,new.title_norm,new.subtitle_norm,new.extra_norm);
END;''',
  '''
CREATE TRIGGER search_ad AFTER DELETE ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(search_docs_fts,rowid,title_norm,subtitle_norm,extra_norm)
  VALUES('delete',old.doc_rowid,old.title_norm,old.subtitle_norm,old.extra_norm);
END;''',
  '''
CREATE TRIGGER search_au AFTER UPDATE ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(search_docs_fts,rowid,title_norm,subtitle_norm,extra_norm)
  VALUES('delete',old.doc_rowid,old.title_norm,old.subtitle_norm,old.extra_norm);
  INSERT INTO search_docs_fts(rowid,title_norm,subtitle_norm,extra_norm)
  VALUES(new.doc_rowid,new.title_norm,new.subtitle_norm,new.extra_norm);
END;''',
  '''
CREATE TABLE recent_searches (
  scope_bucket         TEXT NOT NULL DEFAULT 'music' CHECK (scope_bucket IN ('music', 'settings')),
  query_norm           TEXT NOT NULL,
  query_raw            TEXT NOT NULL,
  searched_at_ms       INTEGER NOT NULL,
  PRIMARY KEY (scope_bucket, query_norm)
);''',
  '''
CREATE TABLE app_settings (
  key                  TEXT NOT NULL PRIMARY KEY,
  value_json           TEXT NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);''',
  '''
CREATE TABLE scan_runs (
  scan_run_id          TEXT NOT NULL PRIMARY KEY,
  trigger_source       TEXT NOT NULL,
  started_at_ms        INTEGER NOT NULL,
  finished_at_ms       INTEGER NOT NULL,
  completed_full_enum  INTEGER NOT NULL,
  stat_inspected       INTEGER NOT NULL,
  file_opens           INTEGER NOT NULL,
  metadata_parses      INTEGER NOT NULL,
  artwork_decodes      INTEGER NOT NULL,
  files_added          INTEGER NOT NULL,
  files_rebound        INTEGER NOT NULL,
  files_modified       INTEGER NOT NULL,
  files_conflicts      INTEGER NOT NULL,
  files_missing        INTEGER NOT NULL,
  errors_count         INTEGER NOT NULL,
  stage_a_ms           INTEGER NOT NULL,
  stage_b_ms           INTEGER NOT NULL,
  db_commit_ms         INTEGER NOT NULL
);''',
  '''
CREATE TABLE scan_issues (
  issue_id             INTEGER PRIMARY KEY AUTOINCREMENT,
  scan_run_id          TEXT REFERENCES scan_runs(scan_run_id) ON DELETE SET NULL,
  group_key            TEXT,
  issue_code           TEXT NOT NULL,
  relative_path        TEXT NOT NULL,
  detail_message       TEXT NOT NULL,
  created_at_ms        INTEGER NOT NULL
);''',
  '''
CREATE TABLE fs_operation_journal (
  op_id                TEXT NOT NULL PRIMARY KEY,
  op_type              TEXT NOT NULL CHECK (op_type IN ('cue_split', 'cue_merge', 'move_file', 'move_folder', 'delete_file')),
  phase                TEXT NOT NULL CHECK (phase IN ('prepared', 'fs_applied', 'db_committed')),
  work_dir_rel         TEXT,
  payload_json         TEXT NOT NULL,
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);''',
  '''
CREATE TABLE cache_entries (
  cache_key            TEXT NOT NULL PRIMARY KEY,
  bucket               TEXT NOT NULL CHECK (bucket IN ('artwork_thumb_512', 'artwork_detail_1200')),
  rel_path             TEXT NOT NULL,
  size_bytes           INTEGER NOT NULL,
  last_accessed_at_ms  INTEGER NOT NULL
);''',
  'CREATE INDEX idx_cache_lru ON cache_entries(last_accessed_at_ms ASC);',
  '''
CREATE TABLE pending_album_favorites (
  pending_id TEXT NOT NULL PRIMARY KEY,
  restore_id TEXT NOT NULL REFERENCES backup_restore_history(restore_id)
             DEFERRABLE INITIALLY DEFERRED,
  anchor_json TEXT NOT NULL,
  favorited_at_ms INTEGER NOT NULL
);''',
  '''
CREATE TABLE backup_restore_history (
  restore_id           TEXT NOT NULL PRIMARY KEY,
  backup_id            TEXT NOT NULL,
  content_sha256       TEXT NOT NULL,
  export_scope         TEXT NOT NULL,
  restored_at_ms       INTEGER NOT NULL,
  summary_json         TEXT NOT NULL
);''',
  'CREATE UNIQUE INDEX idx_backup_dedup_id   ON backup_restore_history(backup_id);',
  'CREATE UNIQUE INDEX idx_backup_dedup_hash ON backup_restore_history(content_sha256);',
];

/// V1 初始库结构快照，逐字冻结自 docs/architecture/DATA_AND_MODULE_DESIGN.md §7「Schema v1」。
///
/// 已冻结的 v1 快照不得修改；后续结构变化由 D04 起追加新版本快照与迁移。
const int schemaVersionV1 = 1;

const String schemaV1Ddl = r'''
-- 1. 四维核心表：physical_files / albums / tracks / album_tracks

CREATE TABLE physical_files (
  file_id              TEXT NOT NULL PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  source_uri           TEXT NOT NULL,              -- local 时强制为相对 Documents/Music/ 的 NFC POSIX 路径
  path_spelling        TEXT,                       -- 必要时保留枚举原始拼写
  file_size_bytes      INTEGER NOT NULL CHECK(file_size_bytes >= 0),           -- 精确 Int64 字节数，严禁 MB 近似
  mtime_ns             INTEGER NOT NULL,
  revision             INTEGER NOT NULL DEFAULT 1,
  volume_key           TEXT,
  identity_session     TEXT,
  fs_resource_id       TEXT,                       -- 会话内比较键，失效后禁止复用
  document_id          INTEGER,                    -- iOS URLResourceKey.documentIdentifierKey
  generation_id        TEXT,                       -- iOS URLResourceKey.generationIdentifierKey
  file_protection      TEXT,

  -- 内聚 Content Identity（音频技术规格 + 分层指纹）
  codec                TEXT NOT NULL,              -- flac/alac/wav/wv/mp3/aac/opus/aiff/ape/dsf/dff/unreadable
  is_lossless          INTEGER NOT NULL DEFAULT 0 CHECK (is_lossless IN (0, 1)),
  is_dsd               INTEGER NOT NULL DEFAULT 0 CHECK (is_dsd IN (0, 1)),
  sample_rate          INTEGER NOT NULL DEFAULT 0, -- Hz
  bit_depth            INTEGER,                    -- 有效位深。有损或未知为 NULL
  channels             INTEGER NOT NULL DEFAULT 0,
  bitrate_kbps         INTEGER,
  total_pcm_frames     INTEGER NOT NULL DEFAULT 0,
  duration_ms          INTEGER NOT NULL DEFAULT 0,
  quick_hash_algo      TEXT NOT NULL DEFAULT '4pt_192k_v1',
  quick_content_hash   TEXT,                       -- 不可读时可空，仅预筛
  full_content_hash    TEXT,                       -- 按文件版本缓存，变化失效
  audio_digest_v1      TEXT,                       -- 可选，完整无损 PCM 证据
  artwork_sha256       TEXT,                       -- 内嵌封面原始字节 SHA-256

  -- CUE 整轨关联与变更感知
  is_cue_image         INTEGER NOT NULL DEFAULT 0 CHECK (is_cue_image IN (0, 1)),
  cue_relative_path    TEXT,
  cue_sha256           TEXT,
  cue_size_bytes       INTEGER,
  cue_mtime_ns         INTEGER,

  -- 仅表达物理文件存在状态（与曲库移除状态彻底解耦）
  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'missing_file', 'replaced_conflict', 'corrupt_unreadable', 'deleted_physical')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE UNIQUE INDEX idx_files_active_uri
  ON physical_files(source_type, source_uri)
  WHERE status IN ('active', 'corrupt_unreadable');
CREATE INDEX idx_files_fs_res    ON physical_files(fs_resource_id) WHERE fs_resource_id IS NOT NULL;
CREATE INDEX idx_files_doc_id    ON physical_files(document_id)    WHERE document_id IS NOT NULL;
CREATE INDEX idx_files_size_qh   ON physical_files(file_size_bytes, quick_hash_algo, quick_content_hash);
CREATE INDEX idx_files_fullhash  ON physical_files(full_content_hash) WHERE full_content_hash IS NOT NULL;
CREATE INDEX idx_files_status    ON physical_files(status);

CREATE TABLE albums (
  album_id             TEXT NOT NULL PRIMARY KEY,
  source_type          TEXT NOT NULL DEFAULT 'local'
                       CHECK (source_type IN ('local', 'remote_personal', 'third_party')),
  album_kind           TEXT NOT NULL DEFAULT 'native'
                       CHECK (album_kind IN ('native', 'custom_folder')),
  origin_key           TEXT NOT NULL,              -- 带类型的结构化来源键
  folder_rel_path      TEXT NOT NULL,              -- 原生专辑主目录或 custom_folder 根目录（供精确区间更新）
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
  badge_flags          INTEGER NOT NULL DEFAULT 0, -- 位掩码: 1=含CD, 2=含Hi-Res, 3=兼有
  content_size_sig     TEXT,                       -- Level 1 重复候选粗筛签名（曲目变更即置 NULL 重算）
  content_full_sig     TEXT,                       -- Level 3 全量 SHA-256 重复候选签名（变更即置 NULL）
  status               TEXT NOT NULL DEFAULT 'active'
                       CHECK (status IN ('active', 'removed_from_library', 'suppressed_duplicate', 'missing_folder', 'deleted_physical', 'cancelled_custom', 'restore_anchor')),
  added_at_ms          INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL,
  CHECK (status <> 'restore_anchor' OR album_kind = 'native'),
  CHECK (status <> 'cancelled_custom' OR album_kind = 'custom_folder')
);

CREATE UNIQUE INDEX idx_albums_active_origin
  ON albums(source_type, origin_key)
  WHERE status = 'active';
CREATE INDEX idx_albums_kind_status  ON albums(album_kind, status, added_at_ms DESC);
CREATE INDEX idx_albums_folder_path  ON albums(folder_rel_path);
CREATE INDEX idx_albums_size_sig     ON albums(content_size_sig) WHERE album_kind = 'native' AND status = 'active';
CREATE INDEX idx_albums_full_sig     ON albums(content_full_sig) WHERE album_kind = 'native' AND status = 'active';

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
);

CREATE INDEX idx_tracks_file        ON tracks(file_id);
CREATE INDEX idx_tracks_native_alb  ON tracks(native_album_id, disc_number, track_number);
CREATE INDEX idx_tracks_status      ON tracks(status);
CREATE INDEX idx_tracks_unplayed    ON tracks(status, has_ever_played);

-- 仅保存由实际目录递归同步的附加关系，碟曲号从 tracks 读取
CREATE TABLE album_links (
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  added_at_ms          INTEGER NOT NULL,
  PRIMARY KEY (album_id, track_id)
);

CREATE VIEW album_tracks AS
SELECT native_album_id AS album_id, track_id,
       disc_number, track_number, added_at_ms FROM tracks
UNION ALL
SELECT l.album_id, l.track_id, t.disc_number, t.track_number, l.added_at_ms
FROM album_links l JOIN tracks t ON t.track_id=l.track_id;

CREATE INDEX idx_album_tracks_track ON album_links(track_id);

-- 2. 收藏与歌单表：整张收藏独立于单曲收藏（内置歌单 sys_favorites）

CREATE TABLE album_favorites (
  album_id             TEXT NOT NULL PRIMARY KEY REFERENCES albums(album_id) ON DELETE CASCADE,
  favorited_at_ms      INTEGER NOT NULL
);

CREATE TABLE playlists (
  playlist_id          TEXT NOT NULL PRIMARY KEY,           -- 内置收藏固定 'sys_favorites'
  name                 TEXT NOT NULL,
  name_norm            TEXT NOT NULL,              -- 领域层同步拦截系统保留名 '收藏'/'播放历史'
  is_system            INTEGER NOT NULL DEFAULT 0 CHECK (is_system IN (0, 1)),
  system_kind          TEXT CHECK (system_kind IS NULL OR system_kind IN ('favorites')),
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL,
  CHECK ((playlist_id = 'sys_favorites' AND is_system = 1 AND system_kind IS 'favorites' AND name_norm = '收藏')
      OR (playlist_id <> 'sys_favorites' AND is_system = 0 AND system_kind IS NULL AND name_norm NOT IN ('收藏','播放历史','')))
);
INSERT INTO playlists VALUES ('sys_favorites','收藏','收藏',1,'favorites',0,0);
CREATE TRIGGER keep_favorites BEFORE DELETE ON playlists WHEN OLD.is_system=1
BEGIN SELECT RAISE(ABORT,'protected playlist'); END;
CREATE TRIGGER lock_favorites BEFORE UPDATE OF playlist_id,name,name_norm,is_system,system_kind
ON playlists WHEN OLD.is_system=1 BEGIN SELECT RAISE(ABORT,'protected playlist'); END;

CREATE UNIQUE INDEX idx_playlists_unique_name ON playlists(name_norm);

CREATE TABLE playlist_items (
  item_id              INTEGER PRIMARY KEY AUTOINCREMENT,
  playlist_id          TEXT NOT NULL REFERENCES playlists(playlist_id) ON DELETE CASCADE,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  sort_order           INTEGER NOT NULL,           -- 步长 1024 稀疏整型。不加硬 UNIQUE 避免批量调序中途行碰撞
  added_at_ms          INTEGER NOT NULL,
  UNIQUE (playlist_id, track_id)
);

CREATE INDEX idx_playlist_items_order ON playlist_items(playlist_id, sort_order, item_id);
CREATE INDEX idx_playlist_items_track ON playlist_items(track_id, playlist_id, added_at_ms DESC);

-- 3. 多维分类与文件夹建议表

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
);

CREATE UNIQUE INDEX idx_categories_active_unique
  ON categories(dimension, name_norm)
  WHERE status = 'active';

CREATE TABLE track_categories (
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  category_id          TEXT NOT NULL REFERENCES categories(category_id) ON DELETE CASCADE,
  source               TEXT NOT NULL DEFAULT 'auto_tag' CHECK (source IN ('auto_tag', 'manual')),
  is_excluded          INTEGER NOT NULL DEFAULT 0 CHECK (is_excluded IN (0, 1)),
  updated_at_ms        INTEGER NOT NULL,
  PRIMARY KEY (track_id, category_id)
);

CREATE INDEX idx_track_cat_active ON track_categories(category_id, track_id) WHERE is_excluded = 0;

CREATE TABLE folder_category_suggestions (
  suggestion_id        TEXT NOT NULL PRIMARY KEY,
  folder_rel_path      TEXT NOT NULL,
  dimension            TEXT NOT NULL CHECK (dimension IN ('person_group', 'genre')),
  suggested_name       TEXT NOT NULL,
  suggested_norm       TEXT NOT NULL,
  status               TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'dismissed')),
  created_at_ms        INTEGER NOT NULL,
  UNIQUE (folder_rel_path, dimension, suggested_norm)
);

-- 4. 双轨表：持久纠错标记 + 独立限期恢复记录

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
);
CREATE UNIQUE INDEX idx_one_album_rule ON correction_rules(target_album_id) WHERE is_active=1;
CREATE UNIQUE INDEX idx_one_category_rule ON correction_rules(target_category_id) WHERE is_active=1;

CREATE INDEX idx_corr_active_origin ON correction_rules(rule_type, target_origin_key) WHERE is_active = 1;
CREATE INDEX idx_corr_active_cat    ON correction_rules(rule_type, target_dimension, target_name_norm) WHERE is_active = 1;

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
);

CREATE INDEX idx_recovery_type_status ON recovery_records(record_type, status, deleted_at_ms DESC);
CREATE INDEX idx_recovery_expiry      ON recovery_records(deleted_at_ms) WHERE status IN ('recoverable', 'missing_source');

-- 5. 歌词与附属信息表（手动导入歌词落于 Application Support/imported_lyrics/）

CREATE TABLE track_lyrics (
  track_id                   TEXT NOT NULL PRIMARY KEY REFERENCES tracks(track_id) ON DELETE CASCADE,
  manual_imported_filename   TEXT,                 -- 位于 Application Support/Fidelune/imported_lyrics/
  manual_imported_at_ms      INTEGER,
  auto_external_relpath      TEXT,                 -- 位于 Documents/Music/ 同目录同名只读原位读取
  auto_file_mtime_ns         INTEGER,
  detected_encoding          TEXT,
  last_parse_error           TEXT,
  updated_at_ms              INTEGER NOT NULL
);

CREATE TABLE album_aux_files (
  aux_id               TEXT NOT NULL PRIMARY KEY,
  album_id             TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
  aux_kind             TEXT NOT NULL CHECK (aux_kind IN ('rip_log', 'folder_cover')),
  relative_path        TEXT NOT NULL,
  file_size_bytes      INTEGER NOT NULL,
  mtime_ns             INTEGER NOT NULL,
  UNIQUE (album_id, relative_path)
);

-- 6. 播放上下文、恢复与最近 500 条历史表

CREATE TABLE playback_state (
  singleton_id         INTEGER PRIMARY KEY CHECK (singleton_id = 1),
  current_track_id     TEXT REFERENCES tracks(track_id) ON DELETE SET NULL,
  current_position     INTEGER,  -- 当前位置或禁播跳过锚，均无时为 NULL
  play_mode            TEXT NOT NULL DEFAULT 'sequential'
                       CHECK (play_mode IN ('sequential', 'shuffle', 'repeat_all', 'repeat_one')),
  position_ms          INTEGER NOT NULL DEFAULT 0,
  context_source_kind  TEXT,
  context_source_id    TEXT,
  context_title        TEXT,
  context_subtitle     TEXT,
  updated_at_ms        INTEGER NOT NULL,
  CHECK (current_track_id IS NULL OR current_position IS NOT NULL)
);

CREATE TABLE playback_context_items (
  position             INTEGER PRIMARY KEY,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  shuffle_order        INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX idx_pb_ctx_shuffle ON playback_context_items(shuffle_order);

CREATE TABLE play_history (
  history_id           INTEGER PRIMARY KEY AUTOINCREMENT,
  track_id             TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  playback_token       TEXT NOT NULL,
  played_at_ms         INTEGER NOT NULL,
  source_kind          TEXT NOT NULL DEFAULT 'unknown'
);

CREATE INDEX idx_play_history_recent ON play_history(played_at_ms DESC, history_id DESC);
CREATE UNIQUE INDEX idx_play_history_token
  ON play_history(playback_token);

-- 有效令牌与事实回执，独立于可手删的历史
CREATE TABLE playback_receipts (
  token TEXT NOT NULL PRIMARY KEY,
  track_id TEXT NOT NULL REFERENCES tracks(track_id) ON DELETE CASCADE,
  load_seq INTEGER NOT NULL,
  source_kind TEXT NOT NULL,
  rendered INTEGER NOT NULL DEFAULT 0 CHECK(rendered IN (0,1)),
  completed INTEGER NOT NULL DEFAULT 0 CHECK(completed IN (0,1)),
  suppress_history INTEGER NOT NULL DEFAULT 0 CHECK(suppress_history IN (0,1))
);

-- 7. 可重建全文检索、设置、扫描审计、FS 崩溃日志、缓存与备份防重表

CREATE TABLE search_docs_meta (
  doc_rowid            INTEGER PRIMARY KEY AUTOINCREMENT,
  entity_type          TEXT NOT NULL CHECK (entity_type IN ('album', 'track', 'category_person', 'category_genre', 'playlist')),
  entity_id            TEXT NOT NULL,
  source_type          TEXT NOT NULL DEFAULT 'local',
  title_norm           TEXT NOT NULL,
  subtitle_norm        TEXT NOT NULL DEFAULT '',
  extra_norm           TEXT NOT NULL DEFAULT '',
  UNIQUE (entity_type, entity_id)
);

CREATE INDEX idx_search_meta_scope ON search_docs_meta(source_type, entity_type);

-- 外部内容 FTS5 虚拟表（仅索引可见活跃实体，完全可重建）
CREATE VIRTUAL TABLE search_docs_fts USING fts5(
  title_norm,
  subtitle_norm,
  extra_norm,
  content='search_docs_meta',
  content_rowid='doc_rowid',
  tokenize='trigram'
);

CREATE TRIGGER search_ai AFTER INSERT ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(rowid,title_norm,subtitle_norm,extra_norm)
  VALUES(new.doc_rowid,new.title_norm,new.subtitle_norm,new.extra_norm);
END;
CREATE TRIGGER search_ad AFTER DELETE ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(search_docs_fts,rowid,title_norm,subtitle_norm,extra_norm)
  VALUES('delete',old.doc_rowid,old.title_norm,old.subtitle_norm,old.extra_norm);
END;
CREATE TRIGGER search_au AFTER UPDATE ON search_docs_meta BEGIN
  INSERT INTO search_docs_fts(search_docs_fts,rowid,title_norm,subtitle_norm,extra_norm)
  VALUES('delete',old.doc_rowid,old.title_norm,old.subtitle_norm,old.extra_norm);
  INSERT INTO search_docs_fts(rowid,title_norm,subtitle_norm,extra_norm)
  VALUES(new.doc_rowid,new.title_norm,new.subtitle_norm,new.extra_norm);
END;

CREATE TABLE recent_searches (
  scope_bucket         TEXT NOT NULL DEFAULT 'music' CHECK (scope_bucket IN ('music', 'settings')),
  query_norm           TEXT NOT NULL,
  query_raw            TEXT NOT NULL,
  searched_at_ms       INTEGER NOT NULL,
  PRIMARY KEY (scope_bucket, query_norm)
);

CREATE TABLE app_settings (
  key                  TEXT NOT NULL PRIMARY KEY,
  value_json           TEXT NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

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
);

CREATE TABLE scan_issues (
  issue_id             INTEGER PRIMARY KEY AUTOINCREMENT,
  scan_run_id          TEXT REFERENCES scan_runs(scan_run_id) ON DELETE SET NULL,
  group_key            TEXT,
  issue_code           TEXT NOT NULL,
  relative_path        TEXT NOT NULL,
  detail_message       TEXT NOT NULL,
  created_at_ms        INTEGER NOT NULL
);

-- 统一承载 move_file / move_folder / delete_file / cue_split(1->N) / cue_merge(N->1) 完整映射与崩溃恢复清单
CREATE TABLE fs_operation_journal (
  op_id                TEXT NOT NULL PRIMARY KEY,
  op_type              TEXT NOT NULL CHECK (op_type IN ('cue_split', 'cue_merge', 'move_file', 'move_folder', 'delete_file')),
  phase                TEXT NOT NULL CHECK (phase IN ('prepared', 'fs_applied', 'db_committed')),
  work_dir_rel         TEXT,                       -- 持久作业目录，相对私有根
  payload_json         TEXT NOT NULL,              -- 完整 old_files[] / new_files[] / pcm_verification / track_rebind_map[] 及全量校验摘要
  created_at_ms        INTEGER NOT NULL,
  updated_at_ms        INTEGER NOT NULL
);

CREATE TABLE cache_entries (
  cache_key            TEXT NOT NULL PRIMARY KEY,
  bucket               TEXT NOT NULL CHECK (bucket IN ('artwork_thumb_512', 'artwork_detail_1200')),
  rel_path             TEXT NOT NULL,
  size_bytes           INTEGER NOT NULL,
  last_accessed_at_ms  INTEGER NOT NULL
);

CREATE INDEX idx_cache_lru ON cache_entries(last_accessed_at_ms ASC);

-- 只保存尚未完整核实的原生整张收藏，不能写到部分匹配的真实专辑
CREATE TABLE pending_album_favorites (
  pending_id TEXT NOT NULL PRIMARY KEY,
  restore_id TEXT NOT NULL REFERENCES backup_restore_history(restore_id)
             DEFERRABLE INITIALLY DEFERRED,
  anchor_json TEXT NOT NULL,
  favorited_at_ms INTEGER NOT NULL
);

CREATE TABLE backup_restore_history (
  restore_id           TEXT NOT NULL PRIMARY KEY,
  backup_id            TEXT NOT NULL,
  content_sha256       TEXT NOT NULL,
  export_scope         TEXT NOT NULL,
  restored_at_ms       INTEGER NOT NULL,
  summary_json         TEXT NOT NULL
);

CREATE UNIQUE INDEX idx_backup_dedup_id   ON backup_restore_history(backup_id);
CREATE UNIQUE INDEX idx_backup_dedup_hash ON backup_restore_history(content_sha256);
''';

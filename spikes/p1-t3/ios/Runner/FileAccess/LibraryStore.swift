import CryptoKit
import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum LibraryStoreError: Error, LocalizedError {
  case openFailed(String)
  case sqlError(String)
  case invalidRelativePath(String)
  case trackNotFound(String)
  case fileNotFound(String)
  case cueSplitRequired(String)
  case confirmationRequired(String)
  case invalidExportSchema(String)

  var errorDescription: String? {
    switch self {
    case .openFailed(let m): return "SQLite open failed: \(m)"
    case .sqlError(let m): return "SQLite error: \(m)"
    case .invalidRelativePath(let p): return "Invalid Music relative path: \(p)"
    case .trackNotFound(let id): return "Track not found: \(id)"
    case .fileNotFound(let id): return "Physical file not found: \(id)"
    case .cueSplitRequired(let m): return "CUE_SPLIT_REQUIRED: \(m)"
    case .confirmationRequired(let m): return "CONFIRMATION_REQUIRED: \(m)"
    case .invalidExportSchema(let m): return "Invalid export file: \(m)"
    }
  }
}

struct PhysicalFileRecord: Codable {
  var fileId: String
  var relativePath: String
  var fileSizeBytes: Int64
  var mtimeNs: Int64
  var fsResourceId: String?
  var documentId: Int64?
  var generationId: String?
  var fileProtection: String?
  var codec: String
  var sampleRate: Int
  var bitDepth: Int
  var channels: Int
  var totalPcmFrames: Int64
  var durationMs: Int64
  var partialContentHash: String
  var fullContentHash: String?
  var artworkSha256: String?
  var isCueImage: Bool
  var cueRelativePath: String?
  var status: String
}

struct AlbumRecord: Codable {
  var albumId: String
  var albumTitleRaw: String
  var albumTitleDisplay: String
  var albumOriginKey: String
  var releaseTag: String?
  var isCustom: Bool
}

struct TrackRecord: Codable {
  var trackId: String
  var fileId: String
  var albumId: String
  var cueTrackNo: Int
  var startFrame: Int64
  var endFrame: Int64
  var pregapStartFrame: Int64?
  var titleRaw: String
  var artistRaw: String
  var albumRaw: String
  var durationMs: Int64
  var status: String
  var removedReason: String?
}

struct AlbumCategoryGroup: Codable {
  var albumId: String
  var albumTitle: String
  var albumOriginKey: String
  var matchingTrackIds: [String]
  var matchingTrackTitles: [String]
}

struct ScanRunRecord: Codable {
  var scanRunId: String
  var trigger: String
  var startedAt: String
  var finishedAt: String
  var completedFullEnum: Bool
  var cancelled: Bool
  var statEntriesInspected: Int
  var fileContentOpens: Int
  var metadataParseCount: Int
  var artworkDecodeCount: Int
  var dbWriteRows: Int
  var stageAEnumMs: Int64
  var stageBParseMs: Int64
  var dbCommitMs: Int64
  var filesTotal: Int
  var filesAdded: Int
  var filesRebound: Int
  var filesModified: Int
  var filesConflicts: Int
  var filesMissing: Int
  var filesSkippedUnchanged: Int
  var errorsCount: Int

  var redundantParseRatePercent: Double {
    guard filesSkippedUnchanged > 0 else { return 0.0 }
    let changed = filesAdded + filesModified + filesConflicts
    let redundant = max(0, metadataParseCount - changed)
    return (Double(redundant) / Double(filesSkippedUnchanged)) * 100.0
  }
}

struct ExportTrackEntry: Codable {
  var relativePath: String
  var trackId: String
  var fileSizeBytes: Int64
  var cueTrackNo: Int
  var startFrame: Int64
  var endFrame: Int64
  var titleRaw: String
  var albumRaw: String
  var durationMs: Int64
}

struct ExportPlaylist: Codable {
  var playlistId: String
  var name: String
  var items: [ExportTrackEntry]
}

struct OrganizationExportPayload: Codable {
  var schemaVersion: Int
  var exportedAt: String
  var rootAnchor: String
  var favorites: [ExportTrackEntry]
  var playlists: [ExportPlaylist]
}

struct RestoreMismatch: Codable {
  var scope: String
  var relativePath: String
  var trackId: String
  var reason: String
}

struct RestoreResult: Codable {
  var favoritesMatched: Int
  var favoritesUnmatched: Int
  var playlistItemsMatched: Int
  var playlistItemsUnmatched: Int
  var playlistsRestored: Int
  var mismatches: [RestoreMismatch]
}

final class LibraryStore {
  private let layout: SandboxLayoutManager
  private let queue = DispatchQueue(label: "io.github.scutlzh684.fidelune.p1t3.sqlite")
  private var db: OpaquePointer?

  init(layout: SandboxLayoutManager) throws {
    self.layout = layout
    try openDatabase()
    try migrate()
    layout.enforceDatabaseProtection()
  }

  deinit {
    close()
  }

  func close() {
    queue.sync {
      if let handle = db {
        sqlite3_close_v2(handle)
        db = nil
      }
    }
  }

  private func openDatabase() throws {
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    let rc = sqlite3_open_v2(layout.databaseURL.path, &handle, flags, nil)
    guard rc == SQLITE_OK, let opened = handle else {
      let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
      if let h = handle { sqlite3_close(h) }
      throw LibraryStoreError.openFailed(msg)
    }
    db = opened
    try execUnlocked("PRAGMA journal_mode=WAL;")
    try execUnlocked("PRAGMA foreign_keys=ON;")
    try execUnlocked("PRAGMA synchronous=NORMAL;")
    try execUnlocked("PRAGMA busy_timeout=5000;")
  }

  private func execUnlocked(_ sql: String) throws {
    guard let handle = db else { throw LibraryStoreError.openFailed("closed") }
    var errPtr: UnsafeMutablePointer<CChar>?
    let rc = sqlite3_exec(handle, sql, nil, nil, &errPtr)
    if rc != SQLITE_OK {
      let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
      if let e = errPtr { sqlite3_free(e) }
      throw LibraryStoreError.sqlError("\(msg) [SQL: \(sql.prefix(120))]")
    }
  }

  private func prepareUnlocked(_ sql: String) throws -> OpaquePointer {
    guard let handle = db else { throw LibraryStoreError.openFailed("closed") }
    var stmt: OpaquePointer?
    let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
    guard rc == SQLITE_OK, let prepared = stmt else {
      let msg = String(cString: sqlite3_errmsg(handle))
      throw LibraryStoreError.sqlError("\(msg) [SQL: \(sql.prefix(120))]")
    }
    return prepared
  }

  private func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String?) {
    if let v = value {
      sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    } else {
      sqlite3_bind_null(stmt, idx)
    }
  }

  private func bindInt64(_ stmt: OpaquePointer, _ idx: Int32, _ value: Int64?) {
    if let v = value {
      sqlite3_bind_int64(stmt, idx, v)
    } else {
      sqlite3_bind_null(stmt, idx)
    }
  }

  private func colText(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
    guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
          let ptr = sqlite3_column_text(stmt, idx) else { return nil }
    return String(cString: ptr)
  }

  private func colInt64Opt(_ stmt: OpaquePointer, _ idx: Int32) -> Int64? {
    guard sqlite3_column_type(stmt, idx) != SQLITE_NULL else { return nil }
    return sqlite3_column_int64(stmt, idx)
  }

  private func nowISO() -> String {
    ISO8601DateFormatter().string(from: Date())
  }

  private func validateRelativePath(_ path: String) throws {
    if path.isEmpty || path.hasPrefix("/") || path.contains("/var/mobile/") || path.contains("/Containers/Data/") {
      throw LibraryStoreError.invalidRelativePath(path)
    }
  }

  private func migrate() throws {
    try queue.sync {
      try execUnlocked("""
        CREATE TABLE IF NOT EXISTS physical_files (
          file_id TEXT PRIMARY KEY,
          relative_path TEXT NOT NULL UNIQUE,
          file_size_bytes INTEGER NOT NULL,
          mtime_ns INTEGER NOT NULL,
          fs_resource_id TEXT,
          document_id INTEGER,
          generation_id TEXT,
          file_protection TEXT,
          codec TEXT NOT NULL,
          sample_rate INTEGER NOT NULL DEFAULT 0,
          bit_depth INTEGER NOT NULL DEFAULT 0,
          channels INTEGER NOT NULL DEFAULT 0,
          total_pcm_frames INTEGER NOT NULL DEFAULT 0,
          duration_ms INTEGER NOT NULL DEFAULT 0,
          partial_content_hash TEXT NOT NULL,
          full_content_hash TEXT,
          artwork_sha256 TEXT,
          is_cue_image INTEGER NOT NULL DEFAULT 0,
          cue_relative_path TEXT,
          status TEXT NOT NULL DEFAULT 'active',
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_physical_files_fs_res ON physical_files(fs_resource_id);
        CREATE INDEX IF NOT EXISTS idx_physical_files_size ON physical_files(file_size_bytes);
        CREATE INDEX IF NOT EXISTS idx_physical_files_status ON physical_files(status);

        CREATE TABLE IF NOT EXISTS albums (
          album_id TEXT PRIMARY KEY,
          album_title_raw TEXT NOT NULL,
          album_title_display TEXT NOT NULL,
          album_origin_key TEXT NOT NULL UNIQUE,
          release_tag TEXT,
          is_custom INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS tracks (
          track_id TEXT PRIMARY KEY,
          file_id TEXT NOT NULL REFERENCES physical_files(file_id),
          album_id TEXT NOT NULL REFERENCES albums(album_id),
          cue_track_no INTEGER NOT NULL DEFAULT 0,
          start_frame INTEGER NOT NULL DEFAULT 0,
          end_frame INTEGER NOT NULL DEFAULT 0,
          pregap_start_frame INTEGER,
          title_raw TEXT NOT NULL,
          artist_raw TEXT NOT NULL,
          album_raw TEXT NOT NULL,
          duration_ms INTEGER NOT NULL DEFAULT 0,
          status TEXT NOT NULL DEFAULT 'active',
          removed_reason TEXT,
          removed_at TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_tracks_file ON tracks(file_id);
        CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album_id);
        CREATE INDEX IF NOT EXISTS idx_tracks_status ON tracks(status);

        CREATE TABLE IF NOT EXISTS playlists (
          playlist_id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          is_system INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS playlist_items (
          playlist_id TEXT NOT NULL REFERENCES playlists(playlist_id) ON DELETE CASCADE,
          position INTEGER NOT NULL,
          track_id TEXT NOT NULL REFERENCES tracks(track_id),
          added_at TEXT NOT NULL,
          PRIMARY KEY (playlist_id, position)
        );

        CREATE TABLE IF NOT EXISTS favorites (
          track_id TEXT PRIMARY KEY REFERENCES tracks(track_id),
          added_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS track_categories (
          track_id TEXT NOT NULL REFERENCES tracks(track_id),
          category_name TEXT NOT NULL,
          source TEXT NOT NULL DEFAULT 'manual',
          PRIMARY KEY (track_id, category_name)
        );

        CREATE TABLE IF NOT EXISTS scan_runs (
          scan_run_id TEXT PRIMARY KEY,
          trigger TEXT NOT NULL,
          started_at TEXT NOT NULL,
          finished_at TEXT NOT NULL,
          completed_full_enum INTEGER NOT NULL,
          cancelled INTEGER NOT NULL,
          stat_entries_inspected INTEGER NOT NULL,
          file_content_opens INTEGER NOT NULL,
          metadata_parse_count INTEGER NOT NULL,
          artwork_decode_count INTEGER NOT NULL,
          db_write_rows INTEGER NOT NULL,
          stage_a_enum_ms INTEGER NOT NULL,
          stage_b_parse_ms INTEGER NOT NULL,
          db_commit_ms INTEGER NOT NULL,
          files_total INTEGER NOT NULL,
          files_added INTEGER NOT NULL,
          files_rebound INTEGER NOT NULL,
          files_modified INTEGER NOT NULL,
          files_conflicts INTEGER NOT NULL,
          files_missing INTEGER NOT NULL,
          files_skipped_unchanged INTEGER NOT NULL,
          errors_count INTEGER NOT NULL
        );
      """)
    }
  }

  func inTransaction<T>(_ body: () throws -> T) throws -> T {
    try queue.sync {
      try execUnlocked("BEGIN IMMEDIATE TRANSACTION;")
      do {
        let res = try body()
        try execUnlocked("COMMIT;")
        layout.enforceDatabaseProtection()
        return res
      } catch {
        try? execUnlocked("ROLLBACK;")
        throw error
      }
    }
  }

  // MARK: - Physical Files & Albums & Tracks CRUD

  func fetchAllPhysicalFiles() throws -> [PhysicalFileRecord] {
    try queue.sync {
      let sql = """
        SELECT file_id, relative_path, file_size_bytes, mtime_ns, fs_resource_id, document_id,
               generation_id, file_protection, codec, sample_rate, bit_depth, channels,
               total_pcm_frames, duration_ms, partial_content_hash, full_content_hash,
               artwork_sha256, is_cue_image, cue_relative_path, status
        FROM physical_files
        ORDER BY relative_path ASC
      """
      let stmt = try prepareUnlocked(sql)
      defer { sqlite3_finalize(stmt) }
      var rows: [PhysicalFileRecord] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        rows.append(parsePhysicalFileRow(stmt))
      }
      return rows
    }
  }

  private func parsePhysicalFileRow(_ stmt: OpaquePointer) -> PhysicalFileRecord {
    PhysicalFileRecord(
      fileId: colText(stmt, 0) ?? "",
      relativePath: colText(stmt, 1) ?? "",
      fileSizeBytes: sqlite3_column_int64(stmt, 2),
      mtimeNs: sqlite3_column_int64(stmt, 3),
      fsResourceId: colText(stmt, 4),
      documentId: colInt64Opt(stmt, 5),
      generationId: colText(stmt, 6),
      fileProtection: colText(stmt, 7),
      codec: colText(stmt, 8) ?? "",
      sampleRate: Int(sqlite3_column_int(stmt, 9)),
      bitDepth: Int(sqlite3_column_int(stmt, 10)),
      channels: Int(sqlite3_column_int(stmt, 11)),
      totalPcmFrames: sqlite3_column_int64(stmt, 12),
      durationMs: sqlite3_column_int64(stmt, 13),
      partialContentHash: colText(stmt, 14) ?? "",
      fullContentHash: colText(stmt, 15),
      artworkSha256: colText(stmt, 16),
      isCueImage: sqlite3_column_int(stmt, 17) != 0,
      cueRelativePath: colText(stmt, 18),
      status: colText(stmt, 19) ?? "active"
    )
  }

  func fetchPhysicalFile(fileId: String) throws -> PhysicalFileRecord? {
    try queue.sync {
      try fetchPhysicalFileUnlocked(fileId: fileId)
    }
  }

  private func fetchPhysicalFileUnlocked(fileId: String) throws -> PhysicalFileRecord? {
    let sql = """
      SELECT file_id, relative_path, file_size_bytes, mtime_ns, fs_resource_id, document_id,
             generation_id, file_protection, codec, sample_rate, bit_depth, channels,
             total_pcm_frames, duration_ms, partial_content_hash, full_content_hash,
             artwork_sha256, is_cue_image, cue_relative_path, status
      FROM physical_files WHERE file_id = ?
    """
    let stmt = try prepareUnlocked(sql)
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, fileId)
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    return parsePhysicalFileRow(stmt)
  }

  func upsertPhysicalFileUnlocked(_ rec: PhysicalFileRecord) throws {
    try validateRelativePath(rec.relativePath)
    let now = nowISO()
    let sql = """
      INSERT INTO physical_files (
        file_id, relative_path, file_size_bytes, mtime_ns, fs_resource_id, document_id,
        generation_id, file_protection, codec, sample_rate, bit_depth, channels,
        total_pcm_frames, duration_ms, partial_content_hash, full_content_hash,
        artwork_sha256, is_cue_image, cue_relative_path, status, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(file_id) DO UPDATE SET
        relative_path=excluded.relative_path,
        file_size_bytes=excluded.file_size_bytes,
        mtime_ns=excluded.mtime_ns,
        fs_resource_id=excluded.fs_resource_id,
        document_id=excluded.document_id,
        generation_id=excluded.generation_id,
        file_protection=excluded.file_protection,
        codec=excluded.codec,
        sample_rate=excluded.sample_rate,
        bit_depth=excluded.bit_depth,
        channels=excluded.channels,
        total_pcm_frames=excluded.total_pcm_frames,
        duration_ms=excluded.duration_ms,
        partial_content_hash=excluded.partial_content_hash,
        full_content_hash=excluded.full_content_hash,
        artwork_sha256=excluded.artwork_sha256,
        is_cue_image=excluded.is_cue_image,
        cue_relative_path=excluded.cue_relative_path,
        status=excluded.status,
        updated_at=excluded.updated_at
    """
    let stmt = try prepareUnlocked(sql)
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, rec.fileId)
    bindText(stmt, 2, rec.relativePath)
    sqlite3_bind_int64(stmt, 3, rec.fileSizeBytes)
    sqlite3_bind_int64(stmt, 4, rec.mtimeNs)
    bindText(stmt, 5, rec.fsResourceId)
    bindInt64(stmt, 6, rec.documentId)
    bindText(stmt, 7, rec.generationId)
    bindText(stmt, 8, rec.fileProtection)
    bindText(stmt, 9, rec.codec)
    sqlite3_bind_int(stmt, 10, Int32(rec.sampleRate))
    sqlite3_bind_int(stmt, 11, Int32(rec.bitDepth))
    sqlite3_bind_int(stmt, 12, Int32(rec.channels))
    sqlite3_bind_int64(stmt, 13, rec.totalPcmFrames)
    sqlite3_bind_int64(stmt, 14, rec.durationMs)
    bindText(stmt, 15, rec.partialContentHash)
    bindText(stmt, 16, rec.fullContentHash)
    bindText(stmt, 17, rec.artworkSha256)
    sqlite3_bind_int(stmt, 18, rec.isCueImage ? 1 : 0)
    bindText(stmt, 19, rec.cueRelativePath)
    bindText(stmt, 20, rec.status)
    bindText(stmt, 21, now)
    bindText(stmt, 22, now)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
    }
  }

  func ensureAlbumUnlocked(
    originKey: String,
    titleRaw: String,
    releaseTag: String? = nil,
    isCustom: Bool = false
  ) throws -> AlbumRecord {
    // Album identity is strictly keyed by album_origin_key (folder/release anchor),
    // NEVER auto-merged by album_title_raw alone.
    let selectStmt = try prepareUnlocked("""
      SELECT album_id, album_title_raw, album_title_display, album_origin_key, release_tag, is_custom
      FROM albums WHERE album_origin_key = ?
    """)
    defer { sqlite3_finalize(selectStmt) }
    bindText(selectStmt, 1, originKey)
    if sqlite3_step(selectStmt) == SQLITE_ROW {
      return AlbumRecord(
        albumId: colText(selectStmt, 0) ?? "",
        albumTitleRaw: colText(selectStmt, 1) ?? "",
        albumTitleDisplay: colText(selectStmt, 2) ?? "",
        albumOriginKey: colText(selectStmt, 3) ?? "",
        releaseTag: colText(selectStmt, 4),
        isCustom: sqlite3_column_int(selectStmt, 5) != 0
      )
    }

    let rec = AlbumRecord(
      albumId: UUID().uuidString.lowercased(),
      albumTitleRaw: titleRaw,
      albumTitleDisplay: titleRaw,
      albumOriginKey: originKey,
      releaseTag: releaseTag,
      isCustom: isCustom
    )
    let now = nowISO()
    let insStmt = try prepareUnlocked("""
      INSERT INTO albums (album_id, album_title_raw, album_title_display, album_origin_key, release_tag, is_custom, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    """)
    defer { sqlite3_finalize(insStmt) }
    bindText(insStmt, 1, rec.albumId)
    bindText(insStmt, 2, rec.albumTitleRaw)
    bindText(insStmt, 3, rec.albumTitleDisplay)
    bindText(insStmt, 4, rec.albumOriginKey)
    bindText(insStmt, 5, rec.releaseTag)
    sqlite3_bind_int(insStmt, 6, rec.isCustom ? 1 : 0)
    bindText(insStmt, 7, now)
    bindText(insStmt, 8, now)
    guard sqlite3_step(insStmt) == SQLITE_DONE else {
      throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
    }
    return rec
  }

  func upsertTrackUnlocked(_ rec: TrackRecord) throws {
    let now = nowISO()
    let sql = """
      INSERT INTO tracks (
        track_id, file_id, album_id, cue_track_no, start_frame, end_frame, pregap_start_frame,
        title_raw, artist_raw, album_raw, duration_ms, status, removed_reason, removed_at, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(track_id) DO UPDATE SET
        file_id=excluded.file_id,
        album_id=excluded.album_id,
        cue_track_no=excluded.cue_track_no,
        start_frame=excluded.start_frame,
        end_frame=excluded.end_frame,
        pregap_start_frame=excluded.pregap_start_frame,
        title_raw=excluded.title_raw,
        artist_raw=excluded.artist_raw,
        album_raw=excluded.album_raw,
        duration_ms=excluded.duration_ms,
        status=excluded.status,
        removed_reason=excluded.removed_reason,
        removed_at=excluded.removed_at,
        updated_at=excluded.updated_at
    """
    let stmt = try prepareUnlocked(sql)
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, rec.trackId)
    bindText(stmt, 2, rec.fileId)
    bindText(stmt, 3, rec.albumId)
    sqlite3_bind_int(stmt, 4, Int32(rec.cueTrackNo))
    sqlite3_bind_int64(stmt, 5, rec.startFrame)
    sqlite3_bind_int64(stmt, 6, rec.endFrame)
    bindInt64(stmt, 7, rec.pregapStartFrame)
    bindText(stmt, 8, rec.titleRaw)
    bindText(stmt, 9, rec.artistRaw)
    bindText(stmt, 10, rec.albumRaw)
    sqlite3_bind_int64(stmt, 11, rec.durationMs)
    bindText(stmt, 12, rec.status)
    bindText(stmt, 13, rec.removedReason)
    bindText(stmt, 14, rec.status == "removed_from_library" ? now : nil)
    bindText(stmt, 15, now)
    bindText(stmt, 16, now)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
    }
  }

  func updatePhysicalFilePathUnlocked(
    fileId: String,
    newRelativePath: String,
    mtimeNs: Int64,
    fsResourceId: String?,
    documentId: Int64?,
    generationId: String?,
    fileProtection: String?
  ) throws {
    try validateRelativePath(newRelativePath)
    let stmt = try prepareUnlocked("""
      UPDATE physical_files
      SET relative_path = ?, mtime_ns = ?, fs_resource_id = ?, document_id = ?,
          generation_id = ?, file_protection = ?, status = 'active', updated_at = ?
      WHERE file_id = ?
    """)
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, newRelativePath)
    sqlite3_bind_int64(stmt, 2, mtimeNs)
    bindText(stmt, 3, fsResourceId)
    bindInt64(stmt, 4, documentId)
    bindText(stmt, 5, generationId)
    bindText(stmt, 6, fileProtection)
    bindText(stmt, 7, nowISO())
    bindText(stmt, 8, fileId)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
    }
  }

  func markFileStatusUnlocked(fileId: String, status: String, propagateTrackStatus: String? = nil) throws {
    let now = nowISO()
    let stmt = try prepareUnlocked("UPDATE physical_files SET status = ?, updated_at = ? WHERE file_id = ?")
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, status)
    bindText(stmt, 2, now)
    bindText(stmt, 3, fileId)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
    }
    if let tStatus = propagateTrackStatus {
      // Never override an explicit 'removed_from_library' unless physically deleted/conflict
      let tSql: String
      if tStatus == "missing_file" {
        tSql = "UPDATE tracks SET status = ?, updated_at = ? WHERE file_id = ? AND status = 'active'"
      } else {
        tSql = "UPDATE tracks SET status = ?, updated_at = ? WHERE file_id = ?"
      }
      let tStmt = try prepareUnlocked(tSql)
      defer { sqlite3_finalize(tStmt) }
      bindText(tStmt, 1, tStatus)
      bindText(tStmt, 2, now)
      bindText(tStmt, 3, fileId)
      guard sqlite3_step(tStmt) == SQLITE_DONE else {
        throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
      }
    }
  }

  func retireReplacedFilePathUnlocked(fileId: String) throws {
    // Free up the UNIQUE relative_path slot when a same-path file is overwritten by a different song,
    // while keeping the old file_id & track_id preserved as 'replaced_conflict' for anti-misassociation.
    let now = nowISO()
    let conflictPath = "__replaced_conflict__/\(fileId)"
    let stmt = try prepareUnlocked("""
      UPDATE physical_files SET relative_path = ?, status = 'replaced_conflict', updated_at = ? WHERE file_id = ?
    """)
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, conflictPath)
    bindText(stmt, 2, now)
    bindText(stmt, 3, fileId)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
    }
    let tStmt = try prepareUnlocked("""
      UPDATE tracks SET status = 'replaced_conflict', updated_at = ? WHERE file_id = ?
    """)
    defer { sqlite3_finalize(tStmt) }
    bindText(tStmt, 1, now)
    bindText(tStmt, 2, fileId)
    guard sqlite3_step(tStmt) == SQLITE_DONE else {
      throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
    }
  }

  func fetchTracks(forFileId fileId: String) throws -> [TrackRecord] {
    try queue.sync {
      try fetchTracksForFileUnlocked(fileId: fileId)
    }
  }

  func fetchTracksForFileUnlocked(fileId: String) throws -> [TrackRecord] {
    let stmt = try prepareUnlocked("""
      SELECT track_id, file_id, album_id, cue_track_no, start_frame, end_frame, pregap_start_frame,
             title_raw, artist_raw, album_raw, duration_ms, status, removed_reason
      FROM tracks WHERE file_id = ? ORDER BY cue_track_no ASC, track_id ASC
    """)
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, fileId)
    var list: [TrackRecord] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      list.append(parseTrackRow(stmt))
    }
    return list
  }

  func fetchAllTracks(statusFilter: String? = nil) throws -> [TrackRecord] {
    try queue.sync {
      let sql: String
      if statusFilter != nil {
        sql = """
          SELECT track_id, file_id, album_id, cue_track_no, start_frame, end_frame, pregap_start_frame,
                 title_raw, artist_raw, album_raw, duration_ms, status, removed_reason
          FROM tracks WHERE status = ? ORDER BY album_id ASC, cue_track_no ASC, title_raw ASC
        """
      } else {
        sql = """
          SELECT track_id, file_id, album_id, cue_track_no, start_frame, end_frame, pregap_start_frame,
                 title_raw, artist_raw, album_raw, duration_ms, status, removed_reason
          FROM tracks ORDER BY album_id ASC, cue_track_no ASC, title_raw ASC
        """
      }
      let stmt = try prepareUnlocked(sql)
      defer { sqlite3_finalize(stmt) }
      if let f = statusFilter { bindText(stmt, 1, f) }
      var list: [TrackRecord] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        list.append(parseTrackRow(stmt))
      }
      return list
    }
  }

  func fetchTrack(trackId: String) throws -> TrackRecord? {
    try queue.sync {
      try fetchTrackUnlocked(trackId: trackId)
    }
  }

  private func fetchTrackUnlocked(trackId: String) throws -> TrackRecord? {
    let stmt = try prepareUnlocked("""
      SELECT track_id, file_id, album_id, cue_track_no, start_frame, end_frame, pregap_start_frame,
             title_raw, artist_raw, album_raw, duration_ms, status, removed_reason
      FROM tracks WHERE track_id = ?
    """)
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, 1, trackId)
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    return parseTrackRow(stmt)
  }

  private func parseTrackRow(_ stmt: OpaquePointer) -> TrackRecord {
    TrackRecord(
      trackId: colText(stmt, 0) ?? "",
      fileId: colText(stmt, 1) ?? "",
      albumId: colText(stmt, 2) ?? "",
      cueTrackNo: Int(sqlite3_column_int(stmt, 3)),
      startFrame: sqlite3_column_int64(stmt, 4),
      endFrame: sqlite3_column_int64(stmt, 5),
      pregapStartFrame: colInt64Opt(stmt, 6),
      titleRaw: colText(stmt, 7) ?? "",
      artistRaw: colText(stmt, 8) ?? "",
      albumRaw: colText(stmt, 9) ?? "",
      durationMs: sqlite3_column_int64(stmt, 10),
      status: colText(stmt, 11) ?? "active",
      removedReason: colText(stmt, 12)
    )
  }

  func fetchAllAlbums() throws -> [AlbumRecord] {
    try queue.sync {
      let stmt = try prepareUnlocked("""
        SELECT album_id, album_title_raw, album_title_display, album_origin_key, release_tag, is_custom
        FROM albums ORDER BY album_origin_key ASC
      """)
      defer { sqlite3_finalize(stmt) }
      var rows: [AlbumRecord] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        rows.append(AlbumRecord(
          albumId: colText(stmt, 0) ?? "",
          albumTitleRaw: colText(stmt, 1) ?? "",
          albumTitleDisplay: colText(stmt, 2) ?? "",
          albumOriginKey: colText(stmt, 3) ?? "",
          releaseTag: colText(stmt, 4),
          isCustom: sqlite3_column_int(stmt, 5) != 0
        ))
      }
      return rows
    }
  }

  func fetchAlbumsWithTitle(_ title: String) throws -> [AlbumRecord] {
    try fetchAllAlbums().filter { $0.albumTitleRaw == title || $0.albumTitleDisplay == title }
  }

  // MARK: - Multi-dimensional Categories (Album-Centric Presentation)

  func setTrackCategories(trackId: String, categories: [String], source: String = "manual") throws {
    try inTransaction {
      let del = try prepareUnlocked("DELETE FROM track_categories WHERE track_id = ?")
      defer { sqlite3_finalize(del) }
      bindText(del, 1, trackId)
      sqlite3_step(del)

      for cat in Set(categories) where !cat.trimmingCharacters(in: .whitespaces).isEmpty {
        let ins = try prepareUnlocked(
          "INSERT OR IGNORE INTO track_categories (track_id, category_name, source) VALUES (?, ?, ?)"
        )
        defer { sqlite3_finalize(ins) }
        bindText(ins, 1, trackId)
        bindText(ins, 2, cat)
        bindText(ins, 3, source)
        guard sqlite3_step(ins) == SQLITE_DONE else {
          throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
      }
    }
  }

  func queryCategoryGroupedByAlbum(categoryName: String) throws -> [AlbumCategoryGroup] {
    try queue.sync {
      let sql = """
        SELECT a.album_id, a.album_title_display, a.album_origin_key, t.track_id, t.title_raw
        FROM track_categories tc
        JOIN tracks t ON t.track_id = tc.track_id
        JOIN albums a ON a.album_id = t.album_id
        WHERE tc.category_name = ? AND t.status = 'active'
        ORDER BY a.album_origin_key ASC, t.cue_track_no ASC, t.title_raw ASC
      """
      let stmt = try prepareUnlocked(sql)
      defer { sqlite3_finalize(stmt) }
      bindText(stmt, 1, categoryName)
      var order: [String] = []
      var map: [String: AlbumCategoryGroup] = [:]
      while sqlite3_step(stmt) == SQLITE_ROW {
        let aid = colText(stmt, 0) ?? ""
        let atitle = colText(stmt, 1) ?? ""
        let aorigin = colText(stmt, 2) ?? ""
        let tid = colText(stmt, 3) ?? ""
        let ttitle = colText(stmt, 4) ?? ""
        if var group = map[aid] {
          group.matchingTrackIds.append(tid)
          group.matchingTrackTitles.append(ttitle)
          map[aid] = group
        } else {
          order.append(aid)
          map[aid] = AlbumCategoryGroup(
            albumId: aid,
            albumTitle: atitle,
            albumOriginKey: aorigin,
            matchingTrackIds: [tid],
            matchingTrackTitles: [ttitle]
          )
        }
      }
      return order.compactMap { map[$0] }
    }
  }

  // MARK: - Four Strict File Operations (FT-03)

  /// Operation 1: Move physical file inside Documents/Music/ without altering logical identity.
  func movePhysicalFile(trackId: String, newRelativePath: String) throws -> [String: Any] {
    try validateRelativePath(newRelativePath)
    guard let track = try fetchTrack(trackId: trackId) else {
      throw LibraryStoreError.trackNotFound(trackId)
    }
    guard let file = try fetchPhysicalFile(fileId: track.fileId) else {
      throw LibraryStoreError.fileNotFound(track.fileId)
    }
    if file.isCueImage {
      throw LibraryStoreError.cueSplitRequired(
        "Track '\(track.titleRaw)' belongs to an unsplit CUE image. Split the CUE image before single-track file operations."
      )
    }
    let srcURL = layout.musicFileURL(forRelativePath: file.relativePath)
    let dstURL = layout.musicFileURL(forRelativePath: newRelativePath)
    try layout.fileManager.createDirectory(
      at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try layout.fileManager.moveItem(at: srcURL, to: dstURL)

    let vals = try dstURL.resourceValues(forKeys: [
      .contentModificationDateKey, .fileResourceIdentifierKey,
      .documentIdentifierKey, .generationIdentifierKey, .fileProtectionKey,
    ])
    let mtimeNs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
    let fsRes = vals.fileResourceIdentifier.map { String(describing: $0) }
    let docId = vals.documentIdentifier.map { Int64($0) }
    let genId = vals.generationIdentifier.map { String(describing: $0) }
    let prot = vals.fileProtection?.rawValue

    try inTransaction {
      try updatePhysicalFilePathUnlocked(
        fileId: file.fileId,
        newRelativePath: newRelativePath,
        mtimeNs: mtimeNs,
        fsResourceId: fsRes,
        documentId: docId,
        generationId: genId,
        fileProtection: prot
      )
    }
    return [
      "operation": "move_physical_file",
      "file_id": file.fileId,
      "track_id": track.trackId,
      "album_id": track.albumId,
      "old_relative_path": file.relativePath,
      "new_relative_path": newRelativePath,
    ]
  }

  /// Operation 2: Move logical index (e.g., assign to another/custom album) with ZERO physical file changes.
  func moveLogicalIndex(trackId: String, targetAlbumTitle: String, targetOriginKey: String? = nil) throws -> [String: Any] {
    try inTransaction {
      guard var track = try fetchTrackUnlocked(trackId: trackId) else {
        throw LibraryStoreError.trackNotFound(trackId)
      }
      let origin = targetOriginKey ?? "custom://\(targetAlbumTitle)"
      let targetAlbum = try ensureAlbumUnlocked(
        originKey: origin, titleRaw: targetAlbumTitle, releaseTag: "custom", isCustom: true
      )
      let oldAlbumId = track.albumId
      track.albumId = targetAlbum.albumId
      try upsertTrackUnlocked(track)
      return [
        "operation": "move_logical_index",
        "track_id": track.trackId,
        "old_album_id": oldAlbumId,
        "new_album_id": targetAlbum.albumId,
        "physical_touched": false,
      ]
    }
  }

  /// Operation 3a: Remove track from library while keeping original file 100% untouched.
  func removeFromLibrary(trackId: String, reason: String = "user_removed") throws -> [String: Any] {
    try inTransaction {
      guard var track = try fetchTrackUnlocked(trackId: trackId) else {
        throw LibraryStoreError.trackNotFound(trackId)
      }
      guard let file = try fetchPhysicalFileUnlocked(fileId: track.fileId) else {
        throw LibraryStoreError.fileNotFound(track.fileId)
      }
      track.status = "removed_from_library"
      track.removedReason = reason
      try upsertTrackUnlocked(track)
      let physExists = layout.fileManager.fileExists(
        atPath: layout.musicFileURL(forRelativePath: file.relativePath).path
      )
      return [
        "operation": "remove_from_library",
        "track_id": track.trackId,
        "relative_path": file.relativePath,
        "physical_file_preserved": physExists,
      ]
    }
  }

  /// Operation 3b: Explicitly re-add a previously removed track back into active library.
  func readdRemovedTrack(trackId: String) throws -> [String: Any] {
    try inTransaction {
      guard var track = try fetchTrackUnlocked(trackId: trackId) else {
        throw LibraryStoreError.trackNotFound(trackId)
      }
      guard let file = try fetchPhysicalFileUnlocked(fileId: track.fileId) else {
        throw LibraryStoreError.fileNotFound(track.fileId)
      }
      let url = layout.musicFileURL(forRelativePath: file.relativePath)
      guard layout.fileManager.fileExists(atPath: url.path) else {
        throw LibraryStoreError.fileNotFound(file.relativePath)
      }
      track.status = "active"
      track.removedReason = nil
      try upsertTrackUnlocked(track)
      return [
        "operation": "readd_to_library",
        "track_id": track.trackId,
        "relative_path": file.relativePath,
        "status": "active",
      ]
    }
  }

  /// Operation 4: Physically delete original file (requires explicit confirmation & blocks unsplit CUE tracks).
  func deleteOriginalFile(trackId: String, confirmed: Bool) throws -> [String: Any] {
    guard confirmed else {
      throw LibraryStoreError.confirmationRequired(
        "Deleting original audio files is irreversible and requires explicit confirmation."
      )
    }
    guard let track = try fetchTrack(trackId: trackId) else {
      throw LibraryStoreError.trackNotFound(trackId)
    }
    guard let file = try fetchPhysicalFile(fileId: track.fileId) else {
      throw LibraryStoreError.fileNotFound(track.fileId)
    }
    if file.isCueImage {
      throw LibraryStoreError.cueSplitRequired(
        "Track '\(track.titleRaw)' belongs to an unsplit CUE image. Split the CUE image before deleting a single track."
      )
    }
    let url = layout.musicFileURL(forRelativePath: file.relativePath)
    if layout.fileManager.fileExists(atPath: url.path) {
      try layout.fileManager.removeItem(at: url)
    }
    try inTransaction {
      try markFileStatusUnlocked(
        fileId: file.fileId, status: "deleted_physical", propagateTrackStatus: "deleted_physical"
      )
    }
    return [
      "operation": "delete_original_file",
      "track_id": track.trackId,
      "file_id": file.fileId,
      "relative_path": file.relativePath,
      "physical_exists_after": layout.fileManager.fileExists(atPath: url.path),
    ]
  }

  // MARK: - Favorites & Playlists (Track Identity Direct Binding)

  func setFavorite(trackId: String, isFavorite: Bool) throws {
    try inTransaction {
      if isFavorite {
        let stmt = try prepareUnlocked(
          "INSERT OR REPLACE INTO favorites (track_id, added_at) VALUES (?, ?)"
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, trackId)
        bindText(stmt, 2, nowISO())
        guard sqlite3_step(stmt) == SQLITE_DONE else {
          throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
      } else {
        let stmt = try prepareUnlocked("DELETE FROM favorites WHERE track_id = ?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, trackId)
        sqlite3_step(stmt)
      }
    }
  }

  func fetchFavoriteTrackIds() throws -> [String] {
    try queue.sync {
      let stmt = try prepareUnlocked("SELECT track_id FROM favorites ORDER BY added_at ASC, track_id ASC")
      defer { sqlite3_finalize(stmt) }
      var ids: [String] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        if let id = colText(stmt, 0) { ids.append(id) }
      }
      return ids
    }
  }

  func createPlaylist(name: String, playlistId: String? = nil) throws -> String {
    let pid = playlistId ?? UUID().uuidString.lowercased()
    try inTransaction {
      let now = nowISO()
      let stmt = try prepareUnlocked("""
        INSERT OR REPLACE INTO playlists (playlist_id, name, is_system, created_at, updated_at)
        VALUES (?, ?, 0, ?, ?)
      """)
      defer { sqlite3_finalize(stmt) }
      bindText(stmt, 1, pid)
      bindText(stmt, 2, name)
      bindText(stmt, 3, now)
      bindText(stmt, 4, now)
      guard sqlite3_step(stmt) == SQLITE_DONE else {
        throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
      }
    }
    return pid
  }

  func setPlaylistTracks(playlistId: String, trackIds: [String]) throws {
    try inTransaction {
      let del = try prepareUnlocked("DELETE FROM playlist_items WHERE playlist_id = ?")
      defer { sqlite3_finalize(del) }
      bindText(del, 1, playlistId)
      sqlite3_step(del)

      let now = nowISO()
      for (idx, tid) in trackIds.enumerated() {
        let ins = try prepareUnlocked("""
          INSERT INTO playlist_items (playlist_id, position, track_id, added_at)
          VALUES (?, ?, ?, ?)
        """)
        defer { sqlite3_finalize(ins) }
        bindText(ins, 1, playlistId)
        sqlite3_bind_int(ins, 2, Int32(idx))
        bindText(ins, 3, tid)
        bindText(ins, 4, now)
        guard sqlite3_step(ins) == SQLITE_DONE else {
          throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
      }
    }
  }

  func fetchPlaylists() throws -> [(playlistId: String, name: String, trackIds: [String])] {
    try queue.sync {
      let pStmt = try prepareUnlocked("SELECT playlist_id, name FROM playlists ORDER BY created_at ASC, name ASC")
      defer { sqlite3_finalize(pStmt) }
      var results: [(String, String, [String])] = []
      while sqlite3_step(pStmt) == SQLITE_ROW {
        let pid = colText(pStmt, 0) ?? ""
        let name = colText(pStmt, 1) ?? ""
        let iStmt = try prepareUnlocked(
          "SELECT track_id FROM playlist_items WHERE playlist_id = ? ORDER BY position ASC"
        )
        defer { sqlite3_finalize(iStmt) }
        bindText(iStmt, 1, pid)
        var tids: [String] = []
        while sqlite3_step(iStmt) == SQLITE_ROW {
          if let t = colText(iStmt, 0) { tids.append(t) }
        }
        results.append((pid, name, tids))
      }
      return results
    }
  }

  func clearPlaylistsAndFavorites() throws {
    try inTransaction {
      try execUnlocked("DELETE FROM playlist_items;")
      try execUnlocked("DELETE FROM playlists;")
      try execUnlocked("DELETE FROM favorites;")
    }
  }

  func resetAllDataForFreshSession() throws {
    try inTransaction {
      try execUnlocked("DELETE FROM playlist_items;")
      try execUnlocked("DELETE FROM playlists;")
      try execUnlocked("DELETE FROM favorites;")
      try execUnlocked("DELETE FROM track_categories;")
      try execUnlocked("DELETE FROM tracks;")
      try execUnlocked("DELETE FROM albums;")
      try execUnlocked("DELETE FROM physical_files;")
      try execUnlocked("DELETE FROM scan_runs;")
    }
  }

  // MARK: - Playlist & Favorites Export / Restore (FT-04)

  func buildOrganizationExport() throws -> OrganizationExportPayload {
    try queue.sync {
      func entryForTrack(_ trackId: String) throws -> ExportTrackEntry? {
        let sql = """
          SELECT pf.relative_path, t.track_id, pf.file_size_bytes, t.cue_track_no,
                 t.start_frame, t.end_frame, t.title_raw, t.album_raw, t.duration_ms
          FROM tracks t
          JOIN physical_files pf ON pf.file_id = t.file_id
          WHERE t.track_id = ? AND pf.status = 'active'
        """
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, trackId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let rel = colText(stmt, 0) ?? ""
        try validateRelativePath(rel)
        return ExportTrackEntry(
          relativePath: rel,
          trackId: colText(stmt, 1) ?? "",
          fileSizeBytes: sqlite3_column_int64(stmt, 2),
          cueTrackNo: Int(sqlite3_column_int(stmt, 3)),
          startFrame: sqlite3_column_int64(stmt, 4),
          endFrame: sqlite3_column_int64(stmt, 5),
          titleRaw: colText(stmt, 6) ?? "",
          albumRaw: colText(stmt, 7) ?? "",
          durationMs: sqlite3_column_int64(stmt, 8)
        )
      }

      var favEntries: [ExportTrackEntry] = []
      let fStmt = try prepareUnlocked("SELECT track_id FROM favorites ORDER BY added_at ASC, track_id ASC")
      defer { sqlite3_finalize(fStmt) }
      while sqlite3_step(fStmt) == SQLITE_ROW {
        if let tid = colText(fStmt, 0), let entry = try entryForTrack(tid) {
          favEntries.append(entry)
        }
      }

      var playlistsOut: [ExportPlaylist] = []
      let pStmt = try prepareUnlocked("SELECT playlist_id, name FROM playlists ORDER BY created_at ASC, name ASC")
      defer { sqlite3_finalize(pStmt) }
      while sqlite3_step(pStmt) == SQLITE_ROW {
        let pid = colText(pStmt, 0) ?? ""
        let name = colText(pStmt, 1) ?? ""
        let iStmt = try prepareUnlocked(
          "SELECT track_id FROM playlist_items WHERE playlist_id = ? ORDER BY position ASC"
        )
        defer { sqlite3_finalize(iStmt) }
        bindText(iStmt, 1, pid)
        var items: [ExportTrackEntry] = []
        while sqlite3_step(iStmt) == SQLITE_ROW {
          if let tid = colText(iStmt, 0), let entry = try entryForTrack(tid) {
            items.append(entry)
          }
        }
        playlistsOut.append(ExportPlaylist(playlistId: pid, name: name, items: items))
      }

      return OrganizationExportPayload(
        schemaVersion: 1,
        exportedAt: nowISO(),
        rootAnchor: "Music/",
        favorites: favEntries,
        playlists: playlistsOut
      )
    }
  }

  func restoreOrganizationExport(_ payload: OrganizationExportPayload) throws -> RestoreResult {
    guard payload.schemaVersion == 1, payload.rootAnchor == "Music/" else {
      throw LibraryStoreError.invalidExportSchema(
        "Unsupported schemaVersion=\(payload.schemaVersion) or rootAnchor=\(payload.rootAnchor)"
      )
    }

    return try inTransaction {
      // Lookup strictly by Music/-relative path + exact file_size_bytes (+ CUE coordinates when applicable).
      // Never guess or mis-bind to an unrelated track when relative_path & identity fail.
      func resolveTrackUnlocked(_ entry: ExportTrackEntry) throws -> (String?, String?) {
        let sql = """
          SELECT t.track_id, pf.file_size_bytes, t.cue_track_no, t.start_frame, t.end_frame
          FROM tracks t
          JOIN physical_files pf ON pf.file_id = t.file_id
          WHERE pf.relative_path = ? AND pf.status = 'active' AND t.status = 'active'
            AND t.cue_track_no = ?
        """
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, entry.relativePath)
        sqlite3_bind_int(stmt, 2, Int32(entry.cueTrackNo))
        var candidates: [(String, Int64, Int64, Int64)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
          candidates.append((
            colText(stmt, 0) ?? "",
            sqlite3_column_int64(stmt, 1),
            sqlite3_column_int64(stmt, 3),
            sqlite3_column_int64(stmt, 4)
          ))
        }
        if candidates.isEmpty {
          return (nil, "path_not_found_in_music_root")
        }
        let exact = candidates.filter { c in
          c.1 == entry.fileSizeBytes &&
            (entry.cueTrackNo == 0 || (c.2 == entry.startFrame && c.3 == entry.endFrame))
        }
        if exact.count == 1 {
          return (exact[0].0, nil)
        }
        return (nil, exact.isEmpty ? "file_size_or_cue_frame_mismatch" : "ambiguous_candidates")
      }

      var favMatched = 0
      var favUnmatched = 0
      var plMatched = 0
      var plUnmatched = 0
      var mismatches: [RestoreMismatch] = []
      let now = nowISO()

      for fav in payload.favorites {
        let (matchedId, reason) = try resolveTrackUnlocked(fav)
        if let tid = matchedId {
          let ins = try prepareUnlocked("INSERT OR REPLACE INTO favorites (track_id, added_at) VALUES (?, ?)")
          defer { sqlite3_finalize(ins) }
          bindText(ins, 1, tid)
          bindText(ins, 2, now)
          sqlite3_step(ins)
          favMatched += 1
        } else {
          favUnmatched += 1
          mismatches.append(RestoreMismatch(
            scope: "favorites",
            relativePath: fav.relativePath,
            trackId: fav.trackId,
            reason: reason ?? "unmatched"
          ))
        }
      }

      var restoredPlaylists = 0
      for pl in payload.playlists {
        let pIns = try prepareUnlocked("""
          INSERT OR REPLACE INTO playlists (playlist_id, name, is_system, created_at, updated_at)
          VALUES (?, ?, 0, ?, ?)
        """)
        defer { sqlite3_finalize(pIns) }
        bindText(pIns, 1, pl.playlistId)
        bindText(pIns, 2, pl.name)
        bindText(pIns, 3, now)
        bindText(pIns, 4, now)
        sqlite3_step(pIns)

        let pDel = try prepareUnlocked("DELETE FROM playlist_items WHERE playlist_id = ?")
        defer { sqlite3_finalize(pDel) }
        bindText(pDel, 1, pl.playlistId)
        sqlite3_step(pDel)

        var pos: Int32 = 0
        for item in pl.items {
          let (matchedId, reason) = try resolveTrackUnlocked(item)
          if let tid = matchedId {
            let iIns = try prepareUnlocked("""
              INSERT INTO playlist_items (playlist_id, position, track_id, added_at)
              VALUES (?, ?, ?, ?)
            """)
            defer { sqlite3_finalize(iIns) }
            bindText(iIns, 1, pl.playlistId)
            sqlite3_bind_int(iIns, 2, pos)
            bindText(iIns, 3, tid)
            bindText(iIns, 4, now)
            sqlite3_step(iIns)
            pos += 1
            plMatched += 1
          } else {
            plUnmatched += 1
            mismatches.append(RestoreMismatch(
              scope: "playlist:\(pl.name)",
              relativePath: item.relativePath,
              trackId: item.trackId,
              reason: reason ?? "unmatched"
            ))
          }
        }
        restoredPlaylists += 1
      }

      return RestoreResult(
        favoritesMatched: favMatched,
        favoritesUnmatched: favUnmatched,
        playlistItemsMatched: plMatched,
        playlistItemsUnmatched: plUnmatched,
        playlistsRestored: restoredPlaylists,
        mismatches: mismatches
      )
    }
  }

  // MARK: - Scan Run Audit & Integrity Digest

  func recordScanRun(_ run: ScanRunRecord) throws {
    try inTransaction {
      let sql = """
        INSERT INTO scan_runs (
          scan_run_id, trigger, started_at, finished_at, completed_full_enum, cancelled,
          stat_entries_inspected, file_content_opens, metadata_parse_count, artwork_decode_count,
          db_write_rows, stage_a_enum_ms, stage_b_parse_ms, db_commit_ms,
          files_total, files_added, files_rebound, files_modified, files_conflicts,
          files_missing, files_skipped_unchanged, errors_count
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      """
      let stmt = try prepareUnlocked(sql)
      defer { sqlite3_finalize(stmt) }
      bindText(stmt, 1, run.scanRunId)
      bindText(stmt, 2, run.trigger)
      bindText(stmt, 3, run.startedAt)
      bindText(stmt, 4, run.finishedAt)
      sqlite3_bind_int(stmt, 5, run.completedFullEnum ? 1 : 0)
      sqlite3_bind_int(stmt, 6, run.cancelled ? 1 : 0)
      sqlite3_bind_int(stmt, 7, Int32(run.statEntriesInspected))
      sqlite3_bind_int(stmt, 8, Int32(run.fileContentOpens))
      sqlite3_bind_int(stmt, 9, Int32(run.metadataParseCount))
      sqlite3_bind_int(stmt, 10, Int32(run.artworkDecodeCount))
      sqlite3_bind_int(stmt, 11, Int32(run.dbWriteRows))
      sqlite3_bind_int64(stmt, 12, run.stageAEnumMs)
      sqlite3_bind_int64(stmt, 13, run.stageBParseMs)
      sqlite3_bind_int64(stmt, 14, run.dbCommitMs)
      sqlite3_bind_int(stmt, 15, Int32(run.filesTotal))
      sqlite3_bind_int(stmt, 16, Int32(run.filesAdded))
      sqlite3_bind_int(stmt, 17, Int32(run.filesRebound))
      sqlite3_bind_int(stmt, 18, Int32(run.filesModified))
      sqlite3_bind_int(stmt, 19, Int32(run.filesConflicts))
      sqlite3_bind_int(stmt, 20, Int32(run.filesMissing))
      sqlite3_bind_int(stmt, 21, Int32(run.filesSkippedUnchanged))
      sqlite3_bind_int(stmt, 22, Int32(run.errorsCount))
      guard sqlite3_step(stmt) == SQLITE_DONE else {
        throw LibraryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
      }
    }
  }

  func fetchRecentScanRuns(limit: Int = 20) throws -> [ScanRunRecord] {
    try queue.sync {
      let stmt = try prepareUnlocked("""
        SELECT scan_run_id, trigger, started_at, finished_at, completed_full_enum, cancelled,
               stat_entries_inspected, file_content_opens, metadata_parse_count, artwork_decode_count,
               db_write_rows, stage_a_enum_ms, stage_b_parse_ms, db_commit_ms,
               files_total, files_added, files_rebound, files_modified, files_conflicts,
               files_missing, files_skipped_unchanged, errors_count
        FROM scan_runs ORDER BY finished_at DESC LIMIT ?
      """)
      defer { sqlite3_finalize(stmt) }
      sqlite3_bind_int(stmt, 1, Int32(limit))
      var list: [ScanRunRecord] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        list.append(ScanRunRecord(
          scanRunId: colText(stmt, 0) ?? "",
          trigger: colText(stmt, 1) ?? "",
          startedAt: colText(stmt, 2) ?? "",
          finishedAt: colText(stmt, 3) ?? "",
          completedFullEnum: sqlite3_column_int(stmt, 4) != 0,
          cancelled: sqlite3_column_int(stmt, 5) != 0,
          statEntriesInspected: Int(sqlite3_column_int(stmt, 6)),
          fileContentOpens: Int(sqlite3_column_int(stmt, 7)),
          metadataParseCount: Int(sqlite3_column_int(stmt, 8)),
          artworkDecodeCount: Int(sqlite3_column_int(stmt, 9)),
          dbWriteRows: Int(sqlite3_column_int(stmt, 10)),
          stageAEnumMs: sqlite3_column_int64(stmt, 11),
          stageBParseMs: sqlite3_column_int64(stmt, 12),
          dbCommitMs: sqlite3_column_int64(stmt, 13),
          filesTotal: Int(sqlite3_column_int(stmt, 14)),
          filesAdded: Int(sqlite3_column_int(stmt, 15)),
          filesRebound: Int(sqlite3_column_int(stmt, 16)),
          filesModified: Int(sqlite3_column_int(stmt, 17)),
          filesConflicts: Int(sqlite3_column_int(stmt, 18)),
          filesMissing: Int(sqlite3_column_int(stmt, 19)),
          filesSkippedUnchanged: Int(sqlite3_column_int(stmt, 20)),
          errorsCount: Int(sqlite3_column_int(stmt, 21))
        ))
      }
      return list
    }
  }

  func quickReadHealthCheck() throws -> [String: Int] {
    try queue.sync {
      func count(_ sql: String) throws -> Int {
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
      }
      return [
        "physical_files_active": try count("SELECT COUNT(*) FROM physical_files WHERE status='active'"),
        "albums_total": try count("SELECT COUNT(*) FROM albums"),
        "tracks_active": try count("SELECT COUNT(*) FROM tracks WHERE status='active'"),
        "tracks_removed": try count("SELECT COUNT(*) FROM tracks WHERE status='removed_from_library'"),
        "tracks_missing": try count("SELECT COUNT(*) FROM tracks WHERE status='missing_file'"),
        "tracks_conflict": try count("SELECT COUNT(*) FROM tracks WHERE status='replaced_conflict'"),
        "favorites_count": try count("SELECT COUNT(*) FROM favorites"),
        "playlists_count": try count("SELECT COUNT(*) FROM playlists"),
        "scan_runs_count": try count("SELECT COUNT(*) FROM scan_runs"),
      ]
    }
  }

  func organizationDigest() throws -> String {
    let counts = try quickReadHealthCheck()
    let tracks = try fetchAllTracks()
    let favs = try fetchFavoriteTrackIds()
    let playlists = try fetchPlaylists()
    var hasher = SHA256()
    for k in counts.keys.sorted() {
      hasher.update(data: Data("\(k)=\(counts[k] ?? 0)\n".utf8))
    }
    for t in tracks {
      hasher.update(data: Data("\(t.trackId)|\(t.fileId)|\(t.albumId)|\(t.status)|\(t.cueTrackNo)|\(t.startFrame)-\(t.endFrame)\n".utf8))
    }
    for f in favs {
      hasher.update(data: Data("fav:\(f)\n".utf8))
    }
    for p in playlists {
      hasher.update(data: Data("pl:\(p.playlistId)|\(p.name)|\(p.trackIds.joined(separator: ","))\n".utf8))
    }
    return hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
  }
}

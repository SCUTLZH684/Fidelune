import CryptoKit
import Foundation

final class ScanCancellationToken {
  private let lock = NSLock()
  private var _isCancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return _isCancelled
  }

  func cancel() {
    lock.lock()
    _isCancelled = true
    lock.unlock()
  }
}

struct StageAEntry {
  let url: URL
  let relativePath: String
  let fileSizeBytes: Int64
  let mtimeNs: Int64
  let fsResourceId: String?
  let documentId: Int64?
  let generationId: String?
  let fileProtection: String?
}

struct RebindTelemetry: Codable {
  let oldPath: String
  let newPath: String
  let method: String // "fs_resource_id" | "document_id" | "partial_hash" | "full_hash"
  let fsResourceId: String?
  let documentId: Int64?
  let generationId: String?
}

struct ScanExecutionResult: Codable {
  let run: ScanRunRecord
  let rebinds: [RebindTelemetry]
  let conflictPaths: [String]
  let skippedErrorPaths: [String]
  let sampleResourceKeys: [[String: String]]
}

final class IncrementalScanner {
  private let layout: SandboxLayoutManager
  private let store: LibraryStore
  private let probe: AudioMetadataProbe
  private let artworkCache: ArtworkCacheProbe

  init(
    layout: SandboxLayoutManager,
    store: LibraryStore,
    probe: AudioMetadataProbe = AudioMetadataProbe(),
    artworkCache: ArtworkCacheProbe? = nil
  ) {
    self.layout = layout
    self.store = store
    self.probe = probe
    self.artworkCache = artworkCache ?? ArtworkCacheProbe(layout: layout)
  }

  /// Executes Two-Stage Incremental Scan (Stage A URLResourceValues diff -> Stage B on-demand read-only parse).
  func runScan(
    trigger: String = "manual",
    cancelToken: ScanCancellationToken? = nil,
    cancelAfterProcessed: Int? = nil,
    batchSize: Int = 50
  ) throws -> ScanExecutionResult {
    let scanId = UUID().uuidString.lowercased()
    let startedAt = ISO8601DateFormatter().string(from: Date())
    let stageAStart = DispatchTime.now().uptimeNanoseconds

    var statEntriesInspected = 0
    var fileContentOpens = 0
    var metadataParseCount = 0
    var artworkDecodeCount = 0
    var dbWriteRows = 0
    var filesAdded = 0
    var filesRebound = 0
    var filesModified = 0
    var filesConflicts = 0
    var filesMissing = 0
    var filesSkippedUnchanged = 0
    var errorsCount = 0

    var rebindEvents: [RebindTelemetry] = []
    var conflictPaths: [String] = []
    var skippedErrorPaths: [String] = []
    var sampleResourceKeys: [[String: String]] = []

    // ---- Stage A: Single Directory Enumeration (0 file content opens) ----
    let resourceKeys: Set<URLResourceKey> = [
      .isRegularFileKey,
      .fileSizeKey,
      .contentModificationDateKey,
      .fileResourceIdentifierKey,
      .documentIdentifierKey,
      .generationIdentifierKey,
      .fileProtectionKey,
    ]

    var diskAudioEntries: [String: StageAEntry] = [:]
    var cueFilesByDir: [String: [StageAEntry]] = [:]
    var enumCancelled = false

    if let enumerator = layout.fileManager.enumerator(
      at: layout.musicRootURL,
      includingPropertiesForKeys: Array(resourceKeys),
      options: [.skipsHiddenFiles],
      errorHandler: nil
    ) {
      for case let url as URL in enumerator {
        if cancelToken?.isCancelled == true {
          enumCancelled = true
          break
        }
        guard let vals = try? url.resourceValues(forKeys: resourceKeys),
              vals.isRegularFile == true else { continue }
        statEntriesInspected += 1

        guard let rel = layout.relativeMusicPath(for: url) else { continue }
        let ext = url.pathExtension.lowercased()
        let entry = StageAEntry(
          url: url,
          relativePath: rel,
          fileSizeBytes: Int64(vals.fileSize ?? 0),
          mtimeNs: Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1_000_000_000),
          fsResourceId: vals.fileResourceIdentifier.map { String(describing: $0) },
          documentId: vals.documentIdentifier.map { Int64($0) },
          generationId: vals.generationIdentifier.map { String(describing: $0) },
          fileProtection: vals.fileProtection?.rawValue
        )

        if ext == SandboxLayoutManager.cueExtension {
          let dirKey = (rel as NSString).deletingLastPathComponent
          cueFilesByDir[dirKey, default: []].append(entry)
        } else if SandboxLayoutManager.supportedAudioExtensions.contains(ext) {
          diskAudioEntries[rel] = entry
          if sampleResourceKeys.count < 8 {
            sampleResourceKeys.append([
              "relative_path": rel,
              "file_size_bytes": String(entry.fileSizeBytes),
              "mtime_ns": String(entry.mtimeNs),
              "fs_resource_id": entry.fsResourceId ?? "nil",
              "document_id": entry.documentId.map(String.init) ?? "nil",
              "generation_id": entry.generationId ?? "nil",
              "file_protection": entry.fileProtection ?? "nil",
            ])
          }
        }
      }
    }

    let stageAEnd = DispatchTime.now().uptimeNanoseconds
    let stageAEnumMs = Int64((stageAEnd - stageAStart) / 1_000_000)

    // Load existing physical_files snapshot from SQLite (include corrupt_unreadable tombstones
    // so unchanged corrupt/0-byte files are never re-opened or re-parsed on subsequent scans).
    let existingFiles = try store.fetchAllPhysicalFiles().filter {
      $0.status == "active" || $0.status == "corrupt_unreadable"
    }
    var dbByPath: [String: PhysicalFileRecord] = [:]
    for f in existingFiles {
      dbByPath[f.relativePath] = f
    }

    // Partition disk entries against DB snapshot
    var samePathChanged: [(StageAEntry, PhysicalFileRecord)] = []
    var appearedEntries: [StageAEntry] = []
    var seenDbFileIds: Set<String> = []

    for rel in diskAudioEntries.keys.sorted() {
      let disk = diskAudioEntries[rel]!
      if let existing = dbByPath[rel] {
        seenDbFileIds.insert(existing.fileId)
        if isFastPathUnchanged(disk: disk, existing: existing, cueFilesByDir: cueFilesByDir) {
          filesSkippedUnchanged += 1
        } else {
          samePathChanged.append((disk, existing))
        }
      } else {
        appearedEntries.append(disk)
      }
    }

    var disappearedFiles: [PhysicalFileRecord] = existingFiles.filter {
      $0.status == "active" && !seenDbFileIds.contains($0.fileId)
    }
    let disappearedCorruptFiles: [PhysicalFileRecord] = existingFiles.filter {
      $0.status == "corrupt_unreadable" && !seenDbFileIds.contains($0.fileId)
    }

    // ---- Stage A.5: Rebind Physical Moves / Renames ----
    let stageBStart = DispatchTime.now().uptimeNanoseconds
    var dbCommitNsTotal: UInt64 = 0

    var remainingAppeared: [StageAEntry] = []
    var consumedDisappearedIds: Set<String> = []

    // Tier 1: Zero-open rebind via fs_resource_id / document_id + exact fileSizeBytes + mtimeNs
    for entry in appearedEntries {
      let candidates = disappearedFiles.filter { old in
        guard !consumedDisappearedIds.contains(old.fileId) else { return false }
        guard old.fileSizeBytes == entry.fileSizeBytes, old.mtimeNs == entry.mtimeNs else { return false }
        if let eGen = entry.generationId, let oGen = old.generationId, eGen != oGen {
          return false
        }
        if let eRes = entry.fsResourceId, let oRes = old.fsResourceId, !eRes.isEmpty, eRes == oRes {
          return true
        }
        if let eDoc = entry.documentId, let oDoc = old.documentId, eDoc > 0, eDoc == oDoc {
          return true
        }
        return false
      }

      if candidates.count == 1 {
        let old = candidates[0]
        let method = (entry.fsResourceId != nil && entry.fsResourceId == old.fsResourceId)
          ? "fs_resource_id" : "document_id"
        let t0 = DispatchTime.now().uptimeNanoseconds
        try store.inTransaction {
          try store.updatePhysicalFilePathUnlocked(
            fileId: old.fileId,
            newRelativePath: entry.relativePath,
            mtimeNs: entry.mtimeNs,
            fsResourceId: entry.fsResourceId,
            documentId: entry.documentId,
            generationId: entry.generationId,
            fileProtection: entry.fileProtection
          )
        }
        dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
        dbWriteRows += 1
        filesRebound += 1
        consumedDisappearedIds.insert(old.fileId)
        rebindEvents.append(RebindTelemetry(
          oldPath: old.relativePath,
          newPath: entry.relativePath,
          method: method,
          fsResourceId: entry.fsResourceId,
          documentId: entry.documentId,
          generationId: entry.generationId
        ))
      } else {
        remainingAppeared.append(entry)
      }
    }

    // Tier 2: Disambiguation rebind via partial_content_hash (+ full_content_hash escalation if ambiguous)
    var trulyNewEntries: [StageAEntry] = []
    for entry in remainingAppeared {
      let sizeMatches = disappearedFiles.filter {
        !consumedDisappearedIds.contains($0.fileId) && $0.fileSizeBytes == entry.fileSizeBytes
      }
      if sizeMatches.isEmpty {
        trulyNewEntries.append(entry)
        continue
      }

      fileContentOpens += 1
      guard let pHash = try? probe.computePartialContentHash(at: entry.url, fileSize: entry.fileSizeBytes) else {
        trulyNewEntries.append(entry)
        continue
      }
      let partialMatches = sizeMatches.filter { $0.partialContentHash == pHash }
      if partialMatches.count == 1 {
        let old = partialMatches[0]
        let t0 = DispatchTime.now().uptimeNanoseconds
        try store.inTransaction {
          try store.updatePhysicalFilePathUnlocked(
            fileId: old.fileId,
            newRelativePath: entry.relativePath,
            mtimeNs: entry.mtimeNs,
            fsResourceId: entry.fsResourceId,
            documentId: entry.documentId,
            generationId: entry.generationId,
            fileProtection: entry.fileProtection
          )
        }
        dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
        dbWriteRows += 1
        filesRebound += 1
        consumedDisappearedIds.insert(old.fileId)
        rebindEvents.append(RebindTelemetry(
          oldPath: old.relativePath,
          newPath: entry.relativePath,
          method: "partial_hash",
          fsResourceId: entry.fsResourceId,
          documentId: entry.documentId,
          generationId: entry.generationId
        ))
      } else if partialMatches.count > 1 {
        // Ambiguity escalation: compute full SHA-256. If still ambiguous, NEVER auto-merge!
        fileContentOpens += 1
        if let fHash = try? probe.computeFullContentHash(at: entry.url) {
          let fullMatches = partialMatches.filter { $0.fullContentHash == fHash }
          if fullMatches.count == 1 {
            let old = fullMatches[0]
            let t0 = DispatchTime.now().uptimeNanoseconds
            try store.inTransaction {
              try store.updatePhysicalFilePathUnlocked(
                fileId: old.fileId,
                newRelativePath: entry.relativePath,
                mtimeNs: entry.mtimeNs,
                fsResourceId: entry.fsResourceId,
                documentId: entry.documentId,
                generationId: entry.generationId,
                fileProtection: entry.fileProtection
              )
            }
            dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
            dbWriteRows += 1
            filesRebound += 1
            consumedDisappearedIds.insert(old.fileId)
            rebindEvents.append(RebindTelemetry(
              oldPath: old.relativePath,
              newPath: entry.relativePath,
              method: "full_hash",
              fsResourceId: entry.fsResourceId,
              documentId: entry.documentId,
              generationId: entry.generationId
            ))
            continue
          }
        }
        // Still ambiguous: treat conservatively as a new file.
        trulyNewEntries.append(entry)
      } else {
        trulyNewEntries.append(entry)
      }
    }

    disappearedFiles.removeAll { consumedDisappearedIds.contains($0.fileId) }

    // ---- Stage B: Same-Path Changed Files (Tag Update vs Same-Byte Overwrite Conflict) ----
    var cancelledMidWork = enumCancelled
    var processedCount = 0

    for (disk, existing) in samePathChanged {
      if cancelToken?.isCancelled == true {
        cancelledMidWork = true
        break
      }
      if let limit = cancelAfterProcessed, processedCount >= limit {
        cancelledMidWork = true
        break
      }
      processedCount += 1

      fileContentOpens += 1
      guard let newPartial = try? probe.computePartialContentHash(at: disk.url, fileSize: disk.fileSizeBytes) else {
        errorsCount += 1
        skippedErrorPaths.append(disk.relativePath)
        continue
      }

      // Check if pure mtime touch with identical file content
      if disk.fileSizeBytes == existing.fileSizeBytes && newPartial == existing.partialContentHash {
        fileContentOpens += 1
        let newFull = try? probe.computeFullContentHash(at: disk.url)
        if let nf = newFull, (existing.fullContentHash == nil || existing.fullContentHash == nf) {
          let t0 = DispatchTime.now().uptimeNanoseconds
          try store.inTransaction {
            var updated = existing
            updated.mtimeNs = disk.mtimeNs
            updated.generationId = disk.generationId
            updated.fsResourceId = disk.fsResourceId
            updated.documentId = disk.documentId
            updated.fileProtection = disk.fileProtection
            updated.fullContentHash = nf
            try store.upsertPhysicalFileUnlocked(updated)
          }
          dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
          dbWriteRows += 1
          filesSkippedUnchanged += 1
          continue
        }
      }

      // Parse metadata & audio technical specs
      metadataParseCount += 1
      let meta: AudioProbeMetadata
      do {
        meta = try probe.probe(at: disk.url)
      } catch {
        errorsCount += 1
        skippedErrorPaths.append(disk.relativePath)
        let t0 = DispatchTime.now().uptimeNanoseconds
        try store.inTransaction {
          var updated = existing
          updated.fileSizeBytes = disk.fileSizeBytes
          updated.mtimeNs = disk.mtimeNs
          updated.fsResourceId = disk.fsResourceId
          updated.documentId = disk.documentId
          updated.generationId = disk.generationId
          updated.fileProtection = disk.fileProtection
          updated.partialContentHash = newPartial
          if existing.status == "corrupt_unreadable" {
            try store.upsertPhysicalFileUnlocked(updated)
          }
        }
        dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
        continue
      }

      // If a previously corrupt_unreadable file was replaced with valid audio, promote it cleanly.
      if existing.status == "corrupt_unreadable" {
        var artSha: String?
        if let rawArt = meta.artworkData, !rawArt.isEmpty {
          if let artRes = try? artworkCache.cacheThumbnailIfNeeded(rawArtworkData: rawArt) {
            artSha = artRes.sha256
            if artRes.decodedNow { artworkDecodeCount += 1 }
          }
        }
        let t0 = DispatchTime.now().uptimeNanoseconds
        try store.inTransaction {
          try store.retireReplacedFilePathUnlocked(fileId: existing.fileId)
          let rowsWritten = try insertNewAudioEntryUnlocked(
            disk: disk,
            meta: meta,
            partialHash: newPartial,
            fullHash: nil,
            artworkSha: artSha,
            cueFilesByDir: cueFilesByDir
          )
          dbWriteRows += rowsWritten
        }
        dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
        filesAdded += 1
        continue
      }

      var newFullHash: String?
      if disk.fileSizeBytes == existing.fileSizeBytes {
        fileContentOpens += 1
        newFullHash = try? probe.computeFullContentHash(at: disk.url)
      }

      // Determine whether this is a metadata re-tag of the SAME audio or an overwrite with a DIFFERENT song.
      let specsMatch =
        meta.codec == existing.codec &&
        meta.sampleRate == existing.sampleRate &&
        meta.bitDepth == existing.bitDepth &&
        meta.channels == existing.channels &&
        meta.totalPcmFrames == existing.totalPcmFrames

      let sameSizeDifferentContent =
        (disk.fileSizeBytes == existing.fileSizeBytes) &&
        (newPartial != existing.partialContentHash)

      let isSameSongRetag = specsMatch && !sameSizeDifferentContent

      var artSha: String? = existing.artworkSha256
      if let rawArt = meta.artworkData, !rawArt.isEmpty {
        if let artRes = try? artworkCache.cacheThumbnailIfNeeded(rawArtworkData: rawArt) {
          artSha = artRes.sha256
          if artRes.decodedNow { artworkDecodeCount += 1 }
        }
      }

      let t0 = DispatchTime.now().uptimeNanoseconds
      if isSameSongRetag {
        // Preserve file_id, track_id, album_id; refresh tags & file attributes.
        try store.inTransaction {
          var updated = existing
          updated.fileSizeBytes = disk.fileSizeBytes
          updated.mtimeNs = disk.mtimeNs
          updated.fsResourceId = disk.fsResourceId
          updated.documentId = disk.documentId
          updated.generationId = disk.generationId
          updated.fileProtection = disk.fileProtection
          updated.partialContentHash = newPartial
          updated.fullContentHash = newFullHash ?? existing.fullContentHash
          updated.artworkSha256 = artSha
          try store.upsertPhysicalFileUnlocked(updated)

          let existingTracks = try store.fetchTracksForFileUnlocked(fileId: existing.fileId)
          for var tr in existingTracks where !existing.isCueImage {
            tr.titleRaw = meta.title
            tr.artistRaw = meta.artist
            tr.albumRaw = meta.album
            tr.durationMs = meta.durationMs
            try store.upsertTrackUnlocked(tr)
            dbWriteRows += 1
          }
        }
        dbWriteRows += 1
        filesModified += 1
      } else {
        // Anti-misassociation protection: mark old track_id as replaced_conflict, create brand-new file_id & track_id!
        try store.inTransaction {
          try store.retireReplacedFilePathUnlocked(fileId: existing.fileId)
          let rowsWritten = try insertNewAudioEntryUnlocked(
            disk: disk,
            meta: meta,
            partialHash: newPartial,
            fullHash: newFullHash,
            artworkSha: artSha,
            cueFilesByDir: cueFilesByDir
          )
          dbWriteRows += rowsWritten + 2
        }
        filesConflicts += 1
        conflictPaths.append(disk.relativePath)
      }
      dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
    }

    // ---- Stage B: Newly Appeared Files (Batched WAL Commits) ----
    if !cancelledMidWork && !trulyNewEntries.isEmpty {
      struct PreparedNewItem {
        let disk: StageAEntry
        let meta: AudioProbeMetadata
        let partialHash: String
        let artworkSha: String?
      }

      var pendingBatch: [PreparedNewItem] = []

      func flushBatch() throws {
        guard !pendingBatch.isEmpty else { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        try store.inTransaction {
          for item in pendingBatch {
            let written = try insertNewAudioEntryUnlocked(
              disk: item.disk,
              meta: item.meta,
              partialHash: item.partialHash,
              fullHash: nil,
              artworkSha: item.artworkSha,
              cueFilesByDir: cueFilesByDir
            )
            dbWriteRows += written
            filesAdded += 1
          }
        }
        dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
        pendingBatch.removeAll(keepingCapacity: true)
      }

      for disk in trulyNewEntries {
        if cancelToken?.isCancelled == true {
          cancelledMidWork = true
          break
        }
        if let limit = cancelAfterProcessed, processedCount >= limit {
          cancelledMidWork = true
          break
        }
        processedCount += 1

        fileContentOpens += 1
        guard let partialHash = try? probe.computePartialContentHash(at: disk.url, fileSize: disk.fileSizeBytes) else {
          errorsCount += 1
          skippedErrorPaths.append(disk.relativePath)
          continue
        }

        metadataParseCount += 1
        let meta: AudioProbeMetadata
        do {
          meta = try probe.probe(at: disk.url)
        } catch {
          errorsCount += 1
          skippedErrorPaths.append(disk.relativePath)
          // Persist corrupt_unreadable tombstone (no tracks/albums) so future unchanged rescans do 0 opens & 0 re-parse.
          let t0 = DispatchTime.now().uptimeNanoseconds
          try store.inTransaction {
            let corruptRec = PhysicalFileRecord(
              fileId: UUID().uuidString.lowercased(),
              relativePath: disk.relativePath,
              fileSizeBytes: disk.fileSizeBytes,
              mtimeNs: disk.mtimeNs,
              fsResourceId: disk.fsResourceId,
              documentId: disk.documentId,
              generationId: disk.generationId,
              fileProtection: disk.fileProtection,
              codec: "unreadable",
              sampleRate: 0,
              bitDepth: 0,
              channels: 0,
              totalPcmFrames: 0,
              durationMs: 0,
              partialContentHash: partialHash,
              fullContentHash: nil,
              artworkSha256: nil,
              isCueImage: false,
              cueRelativePath: nil,
              status: "corrupt_unreadable"
            )
            try store.upsertPhysicalFileUnlocked(corruptRec)
            dbWriteRows += 1
          }
          dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
          continue
        }

        var artSha: String?
        if let rawArt = meta.artworkData, !rawArt.isEmpty {
          if let artRes = try? artworkCache.cacheThumbnailIfNeeded(rawArtworkData: rawArt) {
            artSha = artRes.sha256
            if artRes.decodedNow { artworkDecodeCount += 1 }
          }
        }

        pendingBatch.append(PreparedNewItem(
          disk: disk,
          meta: meta,
          partialHash: partialHash,
          artworkSha: artSha
        ))

        if pendingBatch.count >= batchSize {
          try flushBatch()
        }
      }
      // Flush any remaining items accumulated before normal end or cancellation.
      try flushBatch()
    }

    // ---- Missing File Marking (STRICTLY ONLY when full enumeration & processing completed uncancelled) ----
    let completedFullEnum = !enumCancelled && !cancelledMidWork
    if completedFullEnum && (!disappearedFiles.isEmpty || !disappearedCorruptFiles.isEmpty) {
      let t0 = DispatchTime.now().uptimeNanoseconds
      try store.inTransaction {
        for missing in disappearedFiles {
          let fullURL = layout.musicFileURL(forRelativePath: missing.relativePath)
          if !layout.fileManager.fileExists(atPath: fullURL.path) {
            try store.markFileStatusUnlocked(
              fileId: missing.fileId,
              status: "missing_file",
              propagateTrackStatus: "missing_file"
            )
            dbWriteRows += 2
            filesMissing += 1
          }
        }
        for missingCorrupt in disappearedCorruptFiles {
          let fullURL = layout.musicFileURL(forRelativePath: missingCorrupt.relativePath)
          if !layout.fileManager.fileExists(atPath: fullURL.path) {
            try store.markFileStatusUnlocked(
              fileId: missingCorrupt.fileId,
              status: "deleted_physical",
              propagateTrackStatus: nil
            )
          }
        }
      }
      dbCommitNsTotal += DispatchTime.now().uptimeNanoseconds - t0
    }

    let stageBEnd = DispatchTime.now().uptimeNanoseconds
    let stageBParseMs = Int64((stageBEnd - stageBStart) / 1_000_000)
    let dbCommitMs = Int64(dbCommitNsTotal / 1_000_000)

    let runRecord = ScanRunRecord(
      scanRunId: scanId,
      trigger: trigger,
      startedAt: startedAt,
      finishedAt: ISO8601DateFormatter().string(from: Date()),
      completedFullEnum: completedFullEnum,
      cancelled: !completedFullEnum,
      statEntriesInspected: statEntriesInspected,
      fileContentOpens: fileContentOpens,
      metadataParseCount: metadataParseCount,
      artworkDecodeCount: artworkDecodeCount,
      dbWriteRows: dbWriteRows,
      stageAEnumMs: stageAEnumMs,
      stageBParseMs: stageBParseMs,
      dbCommitMs: dbCommitMs,
      filesTotal: diskAudioEntries.count,
      filesAdded: filesAdded,
      filesRebound: filesRebound,
      filesModified: filesModified,
      filesConflicts: filesConflicts,
      filesMissing: filesMissing,
      filesSkippedUnchanged: filesSkippedUnchanged,
      errorsCount: errorsCount
    )
    try store.recordScanRun(runRecord)

    return ScanExecutionResult(
      run: runRecord,
      rebinds: rebindEvents,
      conflictPaths: conflictPaths,
      skippedErrorPaths: skippedErrorPaths,
      sampleResourceKeys: sampleResourceKeys
    )
  }

  private func isFastPathUnchanged(
    disk: StageAEntry,
    existing: PhysicalFileRecord,
    cueFilesByDir: [String: [StageAEntry]]
  ) -> Bool {
    guard disk.fileSizeBytes == existing.fileSizeBytes else { return false }
    guard disk.mtimeNs == existing.mtimeNs else { return false }
    if let dGen = disk.generationId, let eGen = existing.generationId, dGen != eGen {
      return false
    }
    if existing.status == "corrupt_unreadable" {
      return true
    }
    // Check if a matching companion .cue appeared or disappeared
    let matchingCue = findCompanionCue(for: disk, cueFilesByDir: cueFilesByDir)
    if existing.isCueImage {
      if matchingCue?.relativePath != existing.cueRelativePath {
        return false
      }
    } else if matchingCue != nil {
      return false
    }
    return true
  }

  private func findCompanionCue(
    for audioEntry: StageAEntry,
    cueFilesByDir: [String: [StageAEntry]]
  ) -> StageAEntry? {
    let dirKey = (audioEntry.relativePath as NSString).deletingLastPathComponent
    guard let cues = cueFilesByDir[dirKey], !cues.isEmpty else { return nil }
    let audioStem = ((audioEntry.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
    let audioName = (audioEntry.relativePath as NSString).lastPathComponent

    // Exact stem match (e.g. image_44100_16.wav + image_44100_16.cue)
    if let exact = cues.first(where: {
      ((($0.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension)
        .caseInsensitiveCompare(audioStem) == .orderedSame
    }) {
      return exact
    }

    // Fallback: inspect CUE FILE directive if a single CUE in directory references this filename
    for cue in cues {
      if let raw = try? Data(contentsOf: cue.url),
         let (text, _) = try? CueParser.decodeCueData(raw),
         text.localizedCaseInsensitiveContains(audioName) {
        return cue
      }
    }
    return nil
  }

  private func insertNewAudioEntryUnlocked(
    disk: StageAEntry,
    meta: AudioProbeMetadata,
    partialHash: String,
    fullHash: String?,
    artworkSha: String?,
    cueFilesByDir: [String: [StageAEntry]]
  ) throws -> Int {
    let fileId = UUID().uuidString.lowercased()
    let parentDir = (disk.relativePath as NSString).deletingLastPathComponent
    let companionCue = findCompanionCue(for: disk, cueFilesByDir: cueFilesByDir)

    var parsedCue: ParsedCueSheet?
    if let cueEntry = companionCue {
      parsedCue = try? CueParser.parse(
        cueURL: cueEntry.url,
        sampleRate: meta.sampleRate,
        totalPcmFrames: meta.totalPcmFrames
      )
    }

    let isCue = (parsedCue != nil)
    let fileRec = PhysicalFileRecord(
      fileId: fileId,
      relativePath: disk.relativePath,
      fileSizeBytes: disk.fileSizeBytes,
      mtimeNs: disk.mtimeNs,
      fsResourceId: disk.fsResourceId,
      documentId: disk.documentId,
      generationId: disk.generationId,
      fileProtection: disk.fileProtection,
      codec: meta.codec,
      sampleRate: meta.sampleRate,
      bitDepth: meta.bitDepth,
      channels: meta.channels,
      totalPcmFrames: meta.totalPcmFrames,
      durationMs: meta.durationMs,
      partialContentHash: partialHash,
      fullContentHash: fullHash,
      artworkSha256: artworkSha,
      isCueImage: isCue,
      cueRelativePath: isCue ? companionCue?.relativePath : nil,
      status: "active"
    )
    try store.upsertPhysicalFileUnlocked(fileRec)
    var rows = 1

    // Album Identity is strictly anchored to physical source folder/release key (NEVER merged by title alone!).
    let originKey = isCue
      ? "cue://\(companionCue!.relativePath)"
      : "dir://\(parentDir.isEmpty ? "_root_" : parentDir)"
    let albumTitle = (parsedCue?.albumTitle.isEmpty == false)
      ? parsedCue!.albumTitle
      : (meta.album.isEmpty ? (parentDir.isEmpty ? "Root" : (parentDir as NSString).lastPathComponent) : meta.album)
    let albumRec = try store.ensureAlbumUnlocked(
      originKey: originKey,
      titleRaw: albumTitle,
      releaseTag: parentDir
    )
    rows += 1

    if let cue = parsedCue {
      for spec in cue.tracks {
        let frames = max(0, spec.endSampleFrame - spec.startSampleFrame)
        let durMs = meta.sampleRate > 0 ? (frames * 1000) / Int64(meta.sampleRate) : 0
        let tr = TrackRecord(
          trackId: UUID().uuidString.lowercased(),
          fileId: fileId,
          albumId: albumRec.albumId,
          cueTrackNo: spec.trackNumber,
          startFrame: spec.startSampleFrame,
          endFrame: spec.endSampleFrame,
          pregapStartFrame: spec.pregapSampleFrame,
          titleRaw: spec.title,
          artistRaw: spec.performer.isEmpty ? meta.artist : spec.performer,
          albumRaw: albumTitle,
          durationMs: durMs,
          status: "active",
          removedReason: nil
        )
        try store.upsertTrackUnlocked(tr)
        rows += 1
      }
    } else {
      let tr = TrackRecord(
        trackId: UUID().uuidString.lowercased(),
        fileId: fileId,
        albumId: albumRec.albumId,
        cueTrackNo: 0,
        startFrame: 0,
        endFrame: meta.totalPcmFrames,
        pregapStartFrame: nil,
        titleRaw: meta.title,
        artistRaw: meta.artist,
        albumRaw: meta.album,
        durationMs: meta.durationMs,
        status: "active",
        removedReason: nil
      )
      try store.upsertTrackUnlocked(tr)
      rows += 1
    }

    return rows
  }
}

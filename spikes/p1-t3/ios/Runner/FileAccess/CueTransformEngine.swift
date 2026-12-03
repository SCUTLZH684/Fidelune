import AudioToolbox
import CryptoKit
import Foundation

enum CueTransformError: Error, LocalizedError {
  case notCueImage(String)
  case unsupportedCodec(String)
  case insufficientDiskSpace(required: Int64, available: Int64)
  case formatMismatch(String)
  case pcmVerificationFailed(String)
  case codecError(String)
  case noTracksToMerge

  var errorDescription: String? {
    switch self {
    case .notCueImage(let m): return "Not a CUE image: \(m)"
    case .unsupportedCodec(let c): return "Unsupported lossless codec for CUE transform: \(c)"
    case .insufficientDiskSpace(let req, let avail):
      return "Insufficient disk space: required \(req) B, available \(avail) B"
    case .formatMismatch(let m): return "Format mismatch (zero-resampling rule): \(m)"
    case .pcmVerificationFailed(let m): return "PCM bit-exact verification failed: \(m)"
    case .codecError(let m): return "Lossless codec error: \(m)"
    case .noTracksToMerge: return "Need at least 2 split tracks in the same album to merge"
    }
  }
}

struct PcmHashDigest: Codable {
  let codec: String
  let sampleRate: Int
  let bitDepth: Int
  let channels: Int
  let totalFrames: Int64
  let pcmSha256: String
}

struct CueSplitReport: Codable {
  let transactionId: String
  let codec: String
  let originalImageRelativePath: String
  let originalCueRelativePath: String?
  let splitRelativePaths: [String]
  let originalPcmSha256: String
  let concatenatedSplitPcmSha256: String
  let originalTotalFrames: Int64
  let splitTotalFramesSum: Int64
  let frameDelta: Int64
  let pcmExactMatch: Bool
  let oldImageDeleted: Bool
  let oldCueDeleted: Bool
  let tmpBytesAfter: Int64
  let preservedTrackIds: [String]
}

struct CueMergeReport: Codable {
  let transactionId: String
  let codec: String
  let mergedImageRelativePath: String
  let mergedCueRelativePath: String
  let deletedSplitRelativePaths: [String]
  let concatenatedSplitPcmSha256: String
  let mergedImagePcmSha256: String
  let splitTotalFramesSum: Int64
  let mergedTotalFrames: Int64
  let frameDelta: Int64
  let pcmExactMatch: Bool
  let oldSplitsDeleted: Bool
  let tmpBytesAfter: Int64
  let preservedTrackIds: [String]
}

final class CueTransformEngine {
  private let layout: SandboxLayoutManager
  private let store: LibraryStore
  private let probe: AudioMetadataProbe

  init(
    layout: SandboxLayoutManager,
    store: LibraryStore,
    probe: AudioMetadataProbe = AudioMetadataProbe()
  ) {
    self.layout = layout
    self.store = store
    self.probe = probe
  }

  // MARK: - Independent Bit-Exact PCM Stream Hasher (WAV / FLAC / ALAC)

  func computePcmDigest(for urls: [URL], codec: String) throws -> PcmHashDigest {
    var hasher = SHA256()
    var totalFrames: Int64 = 0
    var sr = 0
    var bd = 0
    var ch = 0

    for url in urls {
      let piece: (sampleRate: Int, bitDepth: Int, channels: Int, frames: Int64)
      switch codec.lowercased() {
      case "wav":
        piece = try streamWavPcm(at: url, into: &hasher)
      case "flac":
        piece = try streamFlacPcm(at: url, into: &hasher)
      case "alac", "m4a":
        piece = try streamAlacPcm(at: url, into: &hasher)
      default:
        throw CueTransformError.unsupportedCodec(codec)
      }
      if sr == 0 {
        sr = piece.sampleRate
        bd = piece.bitDepth
        ch = piece.channels
      } else if sr != piece.sampleRate || bd != piece.bitDepth || ch != piece.channels {
        throw CueTransformError.formatMismatch(
          "Track \(url.lastPathComponent) has \(piece.sampleRate)Hz/\(piece.bitDepth)bit/\(piece.channels)ch != \(sr)Hz/\(bd)bit/\(ch)ch"
        )
      }
      totalFrames += piece.frames
    }

    let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return PcmHashDigest(
      codec: codec.lowercased(),
      sampleRate: sr,
      bitDepth: bd,
      channels: ch,
      totalFrames: totalFrames,
      pcmSha256: hex
    )
  }

  // MARK: - Transactional CUE Split (Image + CUE -> N Tracks, Mutually Exclusive)

  func splitCueImage(
    fileId: String,
    simulateFailure: String? = nil,
    minFreeSpaceMarginBytes: Int64 = 100 * 1024 * 1024
  ) throws -> CueSplitReport {
    guard let imageFile = try store.fetchPhysicalFile(fileId: fileId), imageFile.isCueImage else {
      throw CueTransformError.notCueImage(fileId)
    }
    let tracks = try store.fetchTracks(forFileId: fileId)
      .filter { $0.status == "active" }
      .sorted { $0.cueTrackNo < $1.cueTrackNo }
    guard !tracks.isEmpty else {
      throw CueTransformError.notCueImage("No active CUE tracks for file \(fileId)")
    }

    let codec = imageFile.codec.lowercased()
    guard codec == "wav" || codec == "flac" || codec == "alac" || codec == "m4a" else {
      throw CueTransformError.unsupportedCodec(codec)
    }

    let imageURL = layout.musicFileURL(forRelativePath: imageFile.relativePath)
    let cueURL = imageFile.cueRelativePath.map { layout.musicFileURL(forRelativePath: $0) }
    let targetDir = imageURL.deletingLastPathComponent()

    // 1. Pre-flight disk space check (>= estimated output * 1.2 + margin)
    let requiredBytes = Int64(Double(imageFile.fileSizeBytes) * 1.2) + minFreeSpaceMarginBytes
    let availableBytes = simulateFailure == "insufficient_space" ? 0 : layout.availableDiskCapacityBytes()
    guard availableBytes >= requiredBytes else {
      throw CueTransformError.insufficientDiskSpace(required: requiredBytes, available: availableBytes)
    }

    // 2. Compute original image independent PCM digest BEFORE conversion
    let origDigest = try computePcmDigest(for: [imageURL], codec: codec)

    // 3. Stage all outputs into isolated tmp/fidelune-work/cue-<tx_id>/
    let txId = UUID().uuidString.lowercased()
    let workDir = layout.tmpWorkURL.appendingPathComponent("cue-\(txId)", isDirectory: true)
    try layout.fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)
    defer {
      try? layout.fileManager.removeItem(at: workDir)
    }

    let ext = (codec == "alac") ? "m4a" : codec
    var stagedURLs: [URL] = []
    var finalNames: [String] = []
    for tr in tracks {
      let safeTitle = sanitizeFilename(tr.titleRaw)
      let fname = String(format: "%02d - %@.%@", tr.cueTrackNo, safeTitle, ext)
      finalNames.append(fname)
      stagedURLs.append(workDir.appendingPathComponent(fname))
    }

    switch codec {
    case "wav":
      try splitWav(inputURL: imageURL, tracks: tracks, outputURLs: stagedURLs)
    case "flac":
      try splitFlac(inputURL: imageURL, tracks: tracks, outputURLs: stagedURLs)
    case "alac", "m4a":
      try splitAlac(inputURL: imageURL, tracks: tracks, outputURLs: stagedURLs)
    default:
      throw CueTransformError.unsupportedCodec(codec)
    }

    // 4. Independent PCM Verification Gate
    let splitDigest = try computePcmDigest(for: stagedURLs, codec: codec)
    let simulatedMismatch = (simulateFailure == "checksum_mismatch")
    let frameDelta = splitDigest.totalFrames - origDigest.totalFrames
    let exactMatch = !simulatedMismatch &&
      frameDelta == 0 &&
      splitDigest.pcmSha256 == origDigest.pcmSha256 &&
      splitDigest.sampleRate == origDigest.sampleRate &&
      splitDigest.bitDepth == origDigest.bitDepth &&
      splitDigest.channels == origDigest.channels

    guard exactMatch else {
      throw CueTransformError.pcmVerificationFailed(
        simulatedMismatch
          ? "Injected checksum verification failure (rollback verified)"
          : "orig=(\(origDigest.totalFrames), \(origDigest.pcmSha256.prefix(12))) != split=(\(splitDigest.totalFrames), \(splitDigest.pcmSha256.prefix(12)))"
      )
    }

    // 5. Move verified split files into Documents/Music/ target folder (atomic rollback if move fails)
    var finalURLs: [URL] = []
    do {
      for (idx, staged) in stagedURLs.enumerated() {
        let dest = targetDir.appendingPathComponent(finalNames[idx])
        if layout.fileManager.fileExists(atPath: dest.path) {
          try layout.fileManager.removeItem(at: dest)
        }
        try layout.fileManager.moveItem(at: staged, to: dest)
        finalURLs.append(dest)
      }
    } catch {
      for moved in finalURLs {
        try? layout.fileManager.removeItem(at: moved)
      }
      throw error
    }

    // 6. Atomic SQLite commit: create new physical_files and rebind EVERY track_id (0 loss of playlists/favorites!)
    var splitRelPaths: [String] = []
    do {
      try store.inTransaction {
        for (idx, url) in finalURLs.enumerated() {
          let tr = tracks[idx]
          guard let rel = layout.relativeMusicPath(for: url) else {
            throw LibraryStoreError.invalidRelativePath(url.path)
          }
          splitRelPaths.append(rel)

          let vals = try url.resourceValues(forKeys: [
            .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey,
            .documentIdentifierKey, .generationIdentifierKey, .fileProtectionKey,
          ])
          let sz = Int64(vals.fileSize ?? 0)
          let mtimeNs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
          let pHash = try probe.computePartialContentHash(at: url, fileSize: sz)
          let frames = max(0, tr.endFrame - tr.startFrame)
          let durMs = origDigest.sampleRate > 0 ? (frames * 1000) / Int64(origDigest.sampleRate) : tr.durationMs

          let newFileId = UUID().uuidString.lowercased()
          let pf = PhysicalFileRecord(
            fileId: newFileId,
            relativePath: rel,
            fileSizeBytes: sz,
            mtimeNs: mtimeNs,
            fsResourceId: vals.fileResourceIdentifier.map { String(describing: $0) },
            documentId: vals.documentIdentifier.map { Int64($0) },
            generationId: vals.generationIdentifier.map { String(describing: $0) },
            fileProtection: vals.fileProtection?.rawValue,
            codec: codec,
            sampleRate: origDigest.sampleRate,
            bitDepth: origDigest.bitDepth,
            channels: origDigest.channels,
            totalPcmFrames: frames,
            durationMs: durMs,
            partialContentHash: pHash,
            fullContentHash: nil,
            artworkSha256: imageFile.artworkSha256,
            isCueImage: false,
            cueRelativePath: nil,
            status: "active"
          )
          try store.upsertPhysicalFileUnlocked(pf)

          var updatedTrack = tr
          updatedTrack.fileId = newFileId
          updatedTrack.cueTrackNo = 0
          updatedTrack.startFrame = 0
          updatedTrack.endFrame = frames
          // Preserve pregap offset relative to track start if any, keep track_id & album_id identical!
          updatedTrack.durationMs = durMs
          try store.upsertTrackUnlocked(updatedTrack)
        }
        // Mark old image record retired after all tracks have been atomically rebound
        try store.markFileStatusUnlocked(fileId: imageFile.fileId, status: "deleted_physical", propagateTrackStatus: nil)
      }
    } catch {
      for moved in finalURLs {
        try? layout.fileManager.removeItem(at: moved)
      }
      throw error
    }

    // 7. ONLY AFTER DB transaction committed: delete old image + old .cue (mutually exclusive!)
    if layout.fileManager.fileExists(atPath: imageURL.path) {
      try layout.fileManager.removeItem(at: imageURL)
    }
    var cueDeleted = true
    if let cURL = cueURL, layout.fileManager.fileExists(atPath: cURL.path) {
      try layout.fileManager.removeItem(at: cURL)
      cueDeleted = !layout.fileManager.fileExists(atPath: cURL.path)
    }
    try? layout.fileManager.removeItem(at: workDir)

    let tmpAfter = layout.measureDirectory(layout.tmpWorkURL).logicalBytes
    return CueSplitReport(
      transactionId: txId,
      codec: codec,
      originalImageRelativePath: imageFile.relativePath,
      originalCueRelativePath: imageFile.cueRelativePath,
      splitRelativePaths: splitRelPaths,
      originalPcmSha256: origDigest.pcmSha256,
      concatenatedSplitPcmSha256: splitDigest.pcmSha256,
      originalTotalFrames: origDigest.totalFrames,
      splitTotalFramesSum: splitDigest.totalFrames,
      frameDelta: frameDelta,
      pcmExactMatch: exactMatch,
      oldImageDeleted: !layout.fileManager.fileExists(atPath: imageURL.path),
      oldCueDeleted: cueDeleted,
      tmpBytesAfter: tmpAfter,
      preservedTrackIds: tracks.map { $0.trackId }
    )
  }

  // MARK: - Transactional CUE Merge (N Split Tracks -> 1 Image + CUE, Mutually Exclusive)

  func mergeTracksToCueImage(
    trackIds: [String],
    outputBaseName: String = "merged_image",
    simulateFailure: String? = nil,
    minFreeSpaceMarginBytes: Int64 = 100 * 1024 * 1024
  ) throws -> CueMergeReport {
    guard trackIds.count >= 2 else { throw CueTransformError.noTracksToMerge }

    var tracks: [TrackRecord] = []
    var files: [PhysicalFileRecord] = []
    var urls: [URL] = []

    for tid in trackIds {
      guard let tr = try store.fetchTrack(trackId: tid), tr.status == "active" else {
        throw LibraryStoreError.trackNotFound(tid)
      }
      guard let pf = try store.fetchPhysicalFile(fileId: tr.fileId), !pf.isCueImage else {
        throw CueTransformError.notCueImage("Track \(tid) is already part of a CUE image or missing file")
      }
      tracks.append(tr)
      files.append(pf)
      urls.append(layout.musicFileURL(forRelativePath: pf.relativePath))
    }

    let codec = files[0].codec.lowercased()
    let sr = files[0].sampleRate
    let bd = files[0].bitDepth
    let ch = files[0].channels
    for pf in files {
      if pf.codec.lowercased() != codec || pf.sampleRate != sr || pf.bitDepth != bd || pf.channels != ch {
        throw CueTransformError.formatMismatch(
          "Cannot merge tracks with heterogeneous format: \(pf.codec) \(pf.sampleRate)Hz/\(pf.bitDepth)bit/\(pf.channels)ch vs \(codec) \(sr)Hz/\(bd)bit/\(ch)ch"
        )
      }
    }

    guard codec == "wav" || codec == "flac" || codec == "alac" || codec == "m4a" else {
      throw CueTransformError.unsupportedCodec(codec)
    }

    // 1. Pre-flight space check
    let sumInputBytes = files.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
    let requiredBytes = Int64(Double(sumInputBytes) * 1.2) + minFreeSpaceMarginBytes
    let availableBytes = simulateFailure == "insufficient_space" ? 0 : layout.availableDiskCapacityBytes()
    guard availableBytes >= requiredBytes else {
      throw CueTransformError.insufficientDiskSpace(required: requiredBytes, available: availableBytes)
    }

    // 2. Compute concatenated split PCM digest BEFORE merge
    let splitDigest = try computePcmDigest(for: urls, codec: codec)

    // 3. Stage merged image + .cue in tmp/fidelune-work/cue-<tx_id>/
    let txId = UUID().uuidString.lowercased()
    let workDir = layout.tmpWorkURL.appendingPathComponent("cue-\(txId)", isDirectory: true)
    try layout.fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)
    defer {
      try? layout.fileManager.removeItem(at: workDir)
    }

    let ext = (codec == "alac") ? "m4a" : codec
    let imageName = "\(outputBaseName).\(ext)"
    let cueName = "\(outputBaseName).cue"
    let stagedImageURL = workDir.appendingPathComponent(imageName)
    let stagedCueURL = workDir.appendingPathComponent(cueName)

    let albumTitle = tracks[0].albumRaw.isEmpty ? outputBaseName : tracks[0].albumRaw
    let albumArtist = tracks[0].artistRaw

    let trackFrameCounts: [Int64]
    switch codec {
    case "wav":
      trackFrameCounts = try mergeWav(inputURLs: urls, outputURL: stagedImageURL, sampleRate: sr, bitDepth: bd, channels: ch)
    case "flac":
      trackFrameCounts = try mergeFlac(
        inputURLs: urls, outputURL: stagedImageURL,
        sampleRate: sr, bitDepth: bd, channels: ch,
        albumTitle: albumTitle, albumArtist: albumArtist
      )
    case "alac", "m4a":
      trackFrameCounts = try mergeAlac(inputURLs: urls, outputURL: stagedImageURL, sampleRate: sr, bitDepth: bd, channels: ch)
    default:
      throw CueTransformError.unsupportedCodec(codec)
    }

    // Generate exact CUE sheet
    var cueRows: [(trackNumber: Int, title: String, performer: String, startFrame: Int64, pregapStartFrame: Int64?)] = []
    var cursor: Int64 = 0
    var trackRanges: [(start: Int64, end: Int64)] = []
    for (idx, tr) in tracks.enumerated() {
      let len = trackFrameCounts[idx]
      let start = cursor
      let end = cursor + len
      trackRanges.append((start, end))
      cueRows.append((
        trackNumber: idx + 1,
        title: tr.titleRaw,
        performer: tr.artistRaw,
        startFrame: start,
        pregapStartFrame: nil
      ))
      cursor = end
    }

    let fileType = (codec == "wav") ? "WAVE" : (codec == "flac" ? "FLAC" : "WAVE")
    let cueText = CueParser.generateCueText(
      audioFileName: imageName,
      fileType: fileType,
      albumTitle: albumTitle,
      albumPerformer: albumArtist,
      sampleRate: sr,
      tracks: cueRows
    )
    try cueText.data(using: .utf8)?.write(to: stagedCueURL, options: .atomic)

    // 4. Independent PCM Verification Gate
    let mergedDigest = try computePcmDigest(for: [stagedImageURL], codec: codec)
    let simulatedMismatch = (simulateFailure == "checksum_mismatch")
    let frameDelta = mergedDigest.totalFrames - splitDigest.totalFrames
    let exactMatch = !simulatedMismatch &&
      frameDelta == 0 &&
      mergedDigest.pcmSha256 == splitDigest.pcmSha256 &&
      mergedDigest.sampleRate == splitDigest.sampleRate &&
      mergedDigest.bitDepth == splitDigest.bitDepth &&
      mergedDigest.channels == splitDigest.channels

    guard exactMatch else {
      throw CueTransformError.pcmVerificationFailed(
        simulatedMismatch
          ? "Injected merge checksum verification failure (rollback verified)"
          : "split=(\(splitDigest.totalFrames), \(splitDigest.pcmSha256.prefix(12))) != merged=(\(mergedDigest.totalFrames), \(mergedDigest.pcmSha256.prefix(12)))"
      )
    }

    // 5. Move verified image + .cue into target directory
    let targetDir = urls[0].deletingLastPathComponent()
    let finalImageURL = targetDir.appendingPathComponent(imageName)
    let finalCueURL = targetDir.appendingPathComponent(cueName)
    if layout.fileManager.fileExists(atPath: finalImageURL.path) {
      try layout.fileManager.removeItem(at: finalImageURL)
    }
    if layout.fileManager.fileExists(atPath: finalCueURL.path) {
      try layout.fileManager.removeItem(at: finalCueURL)
    }
    try layout.fileManager.moveItem(at: stagedImageURL, to: finalImageURL)
    do {
      try layout.fileManager.moveItem(at: stagedCueURL, to: finalCueURL)
    } catch {
      try? layout.fileManager.removeItem(at: finalImageURL)
      throw error
    }

    guard let imageRel = layout.relativeMusicPath(for: finalImageURL),
          let cueRel = layout.relativeMusicPath(for: finalCueURL) else {
      throw LibraryStoreError.invalidRelativePath(finalImageURL.path)
    }

    // 6. Atomic SQLite commit: insert merged physical_file & rebind all track_ids back to (file_id, cue_track_no, start_frame, end_frame)
    do {
      try store.inTransaction {
        let vals = try finalImageURL.resourceValues(forKeys: [
          .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey,
          .documentIdentifierKey, .generationIdentifierKey, .fileProtectionKey,
        ])
        let sz = Int64(vals.fileSize ?? 0)
        let mtimeNs = Int64((vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
        let pHash = try probe.computePartialContentHash(at: finalImageURL, fileSize: sz)
        let totalDurMs = sr > 0 ? (mergedDigest.totalFrames * 1000) / Int64(sr) : 0
        let newImageFileId = UUID().uuidString.lowercased()

        let imgRecord = PhysicalFileRecord(
          fileId: newImageFileId,
          relativePath: imageRel,
          fileSizeBytes: sz,
          mtimeNs: mtimeNs,
          fsResourceId: vals.fileResourceIdentifier.map { String(describing: $0) },
          documentId: vals.documentIdentifier.map { Int64($0) },
          generationId: vals.generationIdentifier.map { String(describing: $0) },
          fileProtection: vals.fileProtection?.rawValue,
          codec: codec,
          sampleRate: sr,
          bitDepth: bd,
          channels: ch,
          totalPcmFrames: mergedDigest.totalFrames,
          durationMs: totalDurMs,
          partialContentHash: pHash,
          fullContentHash: nil,
          artworkSha256: files[0].artworkSha256,
          isCueImage: true,
          cueRelativePath: cueRel,
          status: "active"
        )
        try store.upsertPhysicalFileUnlocked(imgRecord)

        for (idx, tr) in tracks.enumerated() {
          var updated = tr
          updated.fileId = newImageFileId
          updated.cueTrackNo = idx + 1
          updated.startFrame = trackRanges[idx].start
          updated.endFrame = trackRanges[idx].end
          try store.upsertTrackUnlocked(updated)
        }

        for oldPf in files {
          try store.markFileStatusUnlocked(fileId: oldPf.fileId, status: "deleted_physical", propagateTrackStatus: nil)
        }
      }
    } catch {
      try? layout.fileManager.removeItem(at: finalImageURL)
      try? layout.fileManager.removeItem(at: finalCueURL)
      throw error
    }

    // 7. ONLY AFTER DB commit succeeds: delete old split track files (mutually exclusive!)
    var allOldDeleted = true
    for u in urls {
      if layout.fileManager.fileExists(atPath: u.path) {
        try layout.fileManager.removeItem(at: u)
      }
      if layout.fileManager.fileExists(atPath: u.path) {
        allOldDeleted = false
      }
    }
    try? layout.fileManager.removeItem(at: workDir)

    let tmpAfter = layout.measureDirectory(layout.tmpWorkURL).logicalBytes
    return CueMergeReport(
      transactionId: txId,
      codec: codec,
      mergedImageRelativePath: imageRel,
      mergedCueRelativePath: cueRel,
      deletedSplitRelativePaths: files.map { $0.relativePath },
      concatenatedSplitPcmSha256: splitDigest.pcmSha256,
      mergedImagePcmSha256: mergedDigest.pcmSha256,
      splitTotalFramesSum: splitDigest.totalFrames,
      mergedTotalFrames: mergedDigest.totalFrames,
      frameDelta: frameDelta,
      pcmExactMatch: exactMatch,
      oldSplitsDeleted: allOldDeleted,
      tmpBytesAfter: tmpAfter,
      preservedTrackIds: tracks.map { $0.trackId }
    )
  }

  // MARK: - Streaming WAV (Direct Integer PCM RIFF/WAVE)

  private struct WavLayout {
    let sampleRate: Int
    let bitDepth: Int
    let channels: Int
    let blockAlign: Int
    let dataOffset: UInt64
    let dataSize: Int64
    var totalFrames: Int64 { dataSize / Int64(blockAlign) }
  }

  private func inspectWavLayout(at url: URL) throws -> WavLayout {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let fileSize = try handle.seekToEnd()
    try handle.seek(toOffset: 0)
    guard let hdr = try handle.read(upToCount: 12), hdr.count == 12,
          String(data: hdr[0..<4], encoding: .ascii) == "RIFF",
          String(data: hdr[8..<12], encoding: .ascii) == "WAVE" else {
      throw CueTransformError.codecError("Invalid WAV header: \(url.lastPathComponent)")
    }
    var sr = 0, bd = 0, ch = 0, ba = 0
    var dataOff: UInt64 = 0
    var dataSz: Int64 = 0
    var foundFmt = false, foundData = false
    var off: UInt64 = 12
    while off + 8 <= fileSize {
      try handle.seek(toOffset: off)
      guard let chdr = try handle.read(upToCount: 8), chdr.count == 8 else { break }
      let id = String(data: chdr[0..<4], encoding: .ascii) ?? ""
      let sz = UInt64(readUInt32LE(chdr, 4))
      let pStart = off + 8
      if id == "fmt " && sz >= 16 {
        guard let fmt = try handle.read(upToCount: 16), fmt.count == 16 else { break }
        let formatTag = readUInt16LE(fmt, 0)
        guard formatTag == 1 else {
          throw CueTransformError.codecError("Only PCM WAV (format=1) supported, got \(formatTag)")
        }
        ch = Int(readUInt16LE(fmt, 2))
        sr = Int(readUInt32LE(fmt, 4))
        ba = Int(readUInt16LE(fmt, 12))
        bd = Int(readUInt16LE(fmt, 14))
        foundFmt = true
      } else if id == "data" {
        dataOff = pStart
        dataSz = Int64(sz)
        foundData = true
      }
      off = pStart + sz + (sz % 2)
    }
    guard foundFmt, foundData, sr > 0, ch > 0, ba > 0 else {
      throw CueTransformError.codecError("Incomplete WAV structure")
    }
    return WavLayout(sampleRate: sr, bitDepth: bd, channels: ch, blockAlign: ba, dataOffset: dataOff, dataSize: dataSz)
  }

  private func writeWavHeader(sampleRate: Int, bitDepth: Int, channels: Int, dataBytes: UInt32) -> Data {
    let blockAlign = UInt16(channels * (bitDepth / 8))
    let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
    var d = Data(capacity: 44)
    d.append(contentsOf: "RIFF".utf8)
    appendUInt32LE(&d, 36 &+ dataBytes)
    d.append(contentsOf: "WAVE".utf8)
    d.append(contentsOf: "fmt ".utf8)
    appendUInt32LE(&d, 16)
    appendUInt16LE(&d, 1) // PCM
    appendUInt16LE(&d, UInt16(channels))
    appendUInt32LE(&d, UInt32(sampleRate))
    appendUInt32LE(&d, byteRate)
    appendUInt16LE(&d, blockAlign)
    appendUInt16LE(&d, UInt16(bitDepth))
    d.append(contentsOf: "data".utf8)
    appendUInt32LE(&d, dataBytes)
    return d
  }

  private func streamWavPcm(at url: URL, into hasher: inout SHA256) throws -> (Int, Int, Int, Int64) {
    let wav = try inspectWavLayout(at: url)
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    try handle.seek(toOffset: wav.dataOffset)
    var remaining = wav.dataSize
    while remaining > 0 {
      let toRead = Int(min(remaining, 65_536))
      guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
        throw CueTransformError.codecError("Unexpected EOF reading WAV PCM")
      }
      hasher.update(data: chunk)
      remaining -= Int64(chunk.count)
    }
    return (wav.sampleRate, wav.bitDepth, wav.channels, wav.totalFrames)
  }

  private func splitWav(inputURL: URL, tracks: [TrackRecord], outputURLs: [URL]) throws {
    let wav = try inspectWavLayout(at: inputURL)
    let inHandle = try FileHandle(forReadingFrom: inputURL)
    defer { try? inHandle.close() }

    for (idx, tr) in tracks.enumerated() {
      let frameCount = max(0, tr.endFrame - tr.startFrame)
      let byteCount = frameCount * Int64(wav.blockAlign)
      let outURL = outputURLs[idx]
      layout.fileManager.createFile(atPath: outURL.path, contents: nil)
      let outHandle = try FileHandle(forWritingTo: outURL)
      defer { try? outHandle.close() }

      let header = writeWavHeader(
        sampleRate: wav.sampleRate, bitDepth: wav.bitDepth,
        channels: wav.channels, dataBytes: UInt32(byteCount)
      )
      try outHandle.write(contentsOf: header)

      try inHandle.seek(toOffset: wav.dataOffset + UInt64(tr.startFrame * Int64(wav.blockAlign)))
      var remaining = byteCount
      while remaining > 0 {
        let n = Int(min(remaining, 65_536))
        guard let buf = try inHandle.read(upToCount: n), !buf.isEmpty else {
          throw CueTransformError.codecError("Unexpected EOF during WAV split")
        }
        try outHandle.write(contentsOf: buf)
        remaining -= Int64(buf.count)
      }
    }
  }

  private func mergeWav(
    inputURLs: [URL],
    outputURL: URL,
    sampleRate: Int,
    bitDepth: Int,
    channels: Int
  ) throws -> [Int64] {
    var layouts: [WavLayout] = []
    var totalDataBytes: Int64 = 0
    for u in inputURLs {
      let w = try inspectWavLayout(at: u)
      if w.sampleRate != sampleRate || w.bitDepth != bitDepth || w.channels != channels {
        throw CueTransformError.formatMismatch("WAV merge spec mismatch in \(u.lastPathComponent)")
      }
      layouts.append(w)
      totalDataBytes += w.dataSize
    }

    layout.fileManager.createFile(atPath: outputURL.path, contents: nil)
    let outHandle = try FileHandle(forWritingTo: outputURL)
    defer { try? outHandle.close() }
    try outHandle.write(contentsOf: writeWavHeader(
      sampleRate: sampleRate, bitDepth: bitDepth, channels: channels, dataBytes: UInt32(totalDataBytes)
    ))

    for (idx, u) in inputURLs.enumerated() {
      let w = layouts[idx]
      let inHandle = try FileHandle(forReadingFrom: u)
      defer { try? inHandle.close() }
      try inHandle.seek(toOffset: w.dataOffset)
      var remaining = w.dataSize
      while remaining > 0 {
        let n = Int(min(remaining, 65_536))
        guard let buf = try inHandle.read(upToCount: n), !buf.isEmpty else {
          throw CueTransformError.codecError("Unexpected EOF during WAV merge")
        }
        try outHandle.write(contentsOf: buf)
        remaining -= Int64(buf.count)
      }
    }
    return layouts.map { $0.totalFrames }
  }

  // MARK: - Streaming FLAC (Pinned Xiph libFLAC 1.5.0 via C Bridge)

  private final class HasherBox {
    var hasher: SHA256
    init(_ h: SHA256) { self.hasher = h }
  }

  private func streamFlacPcm(at url: URL, into hasher: inout SHA256) throws -> (Int, Int, Int, Int64) {
    let box = HasherBox(hasher)
    let rawCtx = Unmanaged.passUnretained(box).toOpaque()
    var info = FideluneFlacInfo()
    var decodedFrames: UInt64 = 0
    var err = [CChar](repeating: 0, count: 256)

    let cb: FidelunePcmBytesCallback = { ptr, byteCount, _, ctx in
      guard let p = ptr, let c = ctx else { return false }
      let b = Unmanaged<HasherBox>.fromOpaque(c).takeUnretainedValue()
      b.hasher.update(bufferPointer: UnsafeRawBufferPointer(start: p, count: byteCount))
      return true
    }

    let rc = url.path.withCString { cPath in
      fidelune_flac_decode_pcm_stream(cPath, 0, 0, cb, rawCtx, &info, &decodedFrames, &err, err.count)
    }
    guard rc == 0 else {
      throw CueTransformError.codecError("libFLAC decode failed: \(String(cString: err))")
    }
    hasher = box.hasher
    return (Int(info.sample_rate), Int(info.bit_depth), Int(info.channels), Int64(decodedFrames))
  }

  private func splitFlac(inputURL: URL, tracks: [TrackRecord], outputURLs: [URL]) throws {
    // Keep C strings alive across the entire call via strdup/free.
    var allocPtrs: [UnsafeMutablePointer<CChar>] = []
    defer {
      for p in allocPtrs { free(p) }
    }
    func dupC(_ s: String) -> UnsafePointer<CChar> {
      let p = strdup(s)!
      allocPtrs.append(p)
      return UnsafePointer(p)
    }

    var specs: [FideluneFlacSplitSpec] = []
    for (idx, tr) in tracks.enumerated() {
      specs.append(FideluneFlacSplitSpec(
        output_path: dupC(outputURLs[idx].path),
        start_frame: UInt64(max(0, tr.startFrame)),
        end_frame: UInt64(max(0, tr.endFrame)),
        title: dupC(tr.titleRaw),
        album: dupC(tr.albumRaw),
        artist: dupC(tr.artistRaw),
        track_number: UInt32(max(0, tr.cueTrackNo))
      ))
    }

    var totalInFrames: UInt64 = 0
    var err = [CChar](repeating: 0, count: 256)
    let rc = inputURL.path.withCString { cIn in
      specs.withUnsafeBufferPointer { buf in
        fidelune_flac_split_tracks(cIn, buf.baseAddress, buf.count, &totalInFrames, &err, err.count)
      }
    }
    guard rc == 0 else {
      throw CueTransformError.codecError("libFLAC split failed: \(String(cString: err))")
    }
  }

  private func mergeFlac(
    inputURLs: [URL],
    outputURL: URL,
    sampleRate: Int,
    bitDepth: Int,
    channels: Int,
    albumTitle: String,
    albumArtist: String
  ) throws -> [Int64] {
    var allocPtrs: [UnsafeMutablePointer<CChar>] = []
    defer { for p in allocPtrs { free(p) } }
    let cPaths: [UnsafePointer<CChar>?] = inputURLs.map { url in
      let p = strdup(url.path)!
      allocPtrs.append(p)
      return UnsafePointer(p)
    }

    var trackFrames = [UInt64](repeating: 0, count: inputURLs.count)
    var totalFrames: UInt64 = 0
    var err = [CChar](repeating: 0, count: 256)

    let rc = outputURL.path.withCString { cOut in
      albumTitle.withCString { cAlb in
        albumArtist.withCString { cArt in
          cPaths.withUnsafeBufferPointer { pathsBuf in
            trackFrames.withUnsafeMutableBufferPointer { tfBuf in
              fidelune_flac_merge_tracks(
                pathsBuf.baseAddress,
                pathsBuf.count,
                cOut,
                UInt32(sampleRate),
                UInt32(bitDepth),
                UInt32(channels),
                cAlb,
                cArt,
                tfBuf.baseAddress,
                &totalFrames,
                &err,
                err.count
              )
            }
          }
        }
      }
    }
    guard rc == 0 else {
      throw CueTransformError.codecError("libFLAC merge failed: \(String(cString: err))")
    }
    return trackFrames.map { Int64($0) }
  }

  // MARK: - Streaming ALAC (Apple CoreAudio ExtAudioFile)

  private func makeLinearPcmAsbd(sampleRate: Int, bitDepth: Int, channels: Int) -> AudioStreamBasicDescription {
    let bytesPerSample = UInt32(bitDepth <= 16 ? 2 : (bitDepth <= 24 ? 3 : 4))
    let bytesPerFrame = bytesPerSample * UInt32(channels)
    return AudioStreamBasicDescription(
      mSampleRate: Double(sampleRate),
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: UInt32(channels),
      mBitsPerChannel: UInt32(bitDepth),
      mReserved: 0
    )
  }

  private func makeAlacFileAsbd(sampleRate: Int, bitDepth: Int, channels: Int) -> AudioStreamBasicDescription {
    let flags: UInt32 = (bitDepth <= 16) ? 1 : (bitDepth <= 20 ? 2 : (bitDepth <= 24 ? 3 : 4))
    return AudioStreamBasicDescription(
      mSampleRate: Double(sampleRate),
      mFormatID: kAudioFormatAppleLossless,
      mFormatFlags: flags,
      mBytesPerPacket: 0,
      mFramesPerPacket: 4096,
      mBytesPerFrame: 0,
      mChannelsPerFrame: UInt32(channels),
      mBitsPerChannel: 0,
      mReserved: 0
    )
  }

  private func streamAlacPcm(at url: URL, into hasher: inout SHA256) throws -> (Int, Int, Int, Int64) {
    var ref: ExtAudioFileRef?
    guard ExtAudioFileOpenURL(url as CFURL, &ref) == noErr, let extFile = ref else {
      throw CueTransformError.codecError("ExtAudioFileOpenURL failed on \(url.lastPathComponent)")
    }
    defer { ExtAudioFileDispose(extFile) }

    var fileAsbd = AudioStreamBasicDescription()
    var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileDataFormat, &sz, &fileAsbd) == noErr else {
      throw CueTransformError.codecError("ExtAudioFileGetProperty failed")
    }
    let sr = Int(fileAsbd.mSampleRate)
    let ch = Int(fileAsbd.mChannelsPerFrame)
    let bd: Int
    switch fileAsbd.mFormatFlags {
    case 1: bd = 16
    case 2: bd = 20
    case 3: bd = 24
    case 4: bd = 32
    default: bd = fileAsbd.mBitsPerChannel > 0 ? Int(fileAsbd.mBitsPerChannel) : 16
    }

    var clientAsbd = makeLinearPcmAsbd(sampleRate: sr, bitDepth: bd, channels: ch)
    guard ExtAudioFileSetProperty(
      extFile, kExtAudioFileProperty_ClientDataFormat,
      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientAsbd
    ) == noErr else {
      throw CueTransformError.codecError("ExtAudioFileSetProperty client PCM failed")
    }

    let chunkFrames: UInt32 = 4096
    let bufBytes = Int(chunkFrames * clientAsbd.mBytesPerFrame)
    var buffer = Data(count: bufBytes)
    var totalFrames: Int64 = 0

    while true {
      var ioFrames = chunkFrames
      let status: OSStatus = buffer.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: clientAsbd.mChannelsPerFrame,
            mDataByteSize: UInt32(bufBytes),
            mData: raw.baseAddress
          )
        )
        return ExtAudioFileRead(extFile, &ioFrames, &abl)
      }
      guard status == noErr else {
        throw CueTransformError.codecError("ExtAudioFileRead failed (\(status))")
      }
      if ioFrames == 0 { break }
      let validBytes = Int(ioFrames * clientAsbd.mBytesPerFrame)
      hasher.update(data: buffer.prefix(validBytes))
      totalFrames += Int64(ioFrames)
    }

    return (sr, bd, ch, totalFrames)
  }

  private func splitAlac(inputURL: URL, tracks: [TrackRecord], outputURLs: [URL]) throws {
    var inRef: ExtAudioFileRef?
    guard ExtAudioFileOpenURL(inputURL as CFURL, &inRef) == noErr, let extIn = inRef else {
      throw CueTransformError.codecError("ExtAudioFileOpenURL failed")
    }
    defer { ExtAudioFileDispose(extIn) }

    var fileAsbd = AudioStreamBasicDescription()
    var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard ExtAudioFileGetProperty(extIn, kExtAudioFileProperty_FileDataFormat, &sz, &fileAsbd) == noErr else {
      throw CueTransformError.codecError("ALAC FileDataFormat unreadable")
    }
    let sr = Int(fileAsbd.mSampleRate)
    let ch = Int(fileAsbd.mChannelsPerFrame)
    let bd = fileAsbd.mFormatFlags == 3 ? 24 : 16
    var clientAsbd = makeLinearPcmAsbd(sampleRate: sr, bitDepth: bd, channels: ch)
    var outFileAsbd = makeAlacFileAsbd(sampleRate: sr, bitDepth: bd, channels: ch)

    guard ExtAudioFileSetProperty(
      extIn, kExtAudioFileProperty_ClientDataFormat,
      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientAsbd
    ) == noErr else {
      throw CueTransformError.codecError("Failed setting ALAC reader client format")
    }

    let chunkFrames: UInt32 = 4096
    let bufBytes = Int(chunkFrames * clientAsbd.mBytesPerFrame)
    var buffer = Data(count: bufBytes)

    for (idx, tr) in tracks.enumerated() {
      guard ExtAudioFileSeek(extIn, tr.startFrame) == noErr else {
        throw CueTransformError.codecError("ALAC seek failed to frame \(tr.startFrame)")
      }
      var outRef: ExtAudioFileRef?
      let createStatus = ExtAudioFileCreateWithURL(
        outputURLs[idx] as CFURL,
        kAudioFileM4AType,
        &outFileAsbd,
        nil,
        AudioFileFlags.eraseFile.rawValue,
        &outRef
      )
      guard createStatus == noErr, let extOut = outRef else {
        throw CueTransformError.codecError("ALAC create failed (\(createStatus))")
      }
      defer { ExtAudioFileDispose(extOut) }
      guard ExtAudioFileSetProperty(
        extOut, kExtAudioFileProperty_ClientDataFormat,
        UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientAsbd
      ) == noErr else {
        throw CueTransformError.codecError("ALAC writer client format failed")
      }

      var remaining = max(0, tr.endFrame - tr.startFrame)
      while remaining > 0 {
        var ioFrames = UInt32(min(remaining, Int64(chunkFrames)))
        let rStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
          var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
              mNumberChannels: clientAsbd.mChannelsPerFrame,
              mDataByteSize: ioFrames * clientAsbd.mBytesPerFrame,
              mData: raw.baseAddress
            )
          )
          return ExtAudioFileRead(extIn, &ioFrames, &abl)
        }
        guard rStatus == noErr, ioFrames > 0 else {
          throw CueTransformError.codecError("ALAC split read failed (\(rStatus))")
        }
        let wStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
          var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
              mNumberChannels: clientAsbd.mChannelsPerFrame,
              mDataByteSize: ioFrames * clientAsbd.mBytesPerFrame,
              mData: raw.baseAddress
            )
          )
          return ExtAudioFileWrite(extOut, ioFrames, &abl)
        }
        guard wStatus == noErr else {
          throw CueTransformError.codecError("ALAC split write failed (\(wStatus))")
        }
        remaining -= Int64(ioFrames)
      }
    }
  }

  private func mergeAlac(
    inputURLs: [URL],
    outputURL: URL,
    sampleRate: Int,
    bitDepth: Int,
    channels: Int
  ) throws -> [Int64] {
    var clientAsbd = makeLinearPcmAsbd(sampleRate: sampleRate, bitDepth: bitDepth, channels: channels)
    var outFileAsbd = makeAlacFileAsbd(sampleRate: sampleRate, bitDepth: bitDepth, channels: channels)

    var outRef: ExtAudioFileRef?
    let createStatus = ExtAudioFileCreateWithURL(
      outputURL as CFURL,
      kAudioFileM4AType,
      &outFileAsbd,
      nil,
      AudioFileFlags.eraseFile.rawValue,
      &outRef
    )
    guard createStatus == noErr, let extOut = outRef else {
      throw CueTransformError.codecError("ALAC merge create failed (\(createStatus))")
    }
    defer { ExtAudioFileDispose(extOut) }
    guard ExtAudioFileSetProperty(
      extOut, kExtAudioFileProperty_ClientDataFormat,
      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientAsbd
    ) == noErr else {
      throw CueTransformError.codecError("ALAC merge client format failed")
    }

    let chunkFrames: UInt32 = 4096
    let bufBytes = Int(chunkFrames * clientAsbd.mBytesPerFrame)
    var buffer = Data(count: bufBytes)
    var perTrackFrames: [Int64] = []

    for u in inputURLs {
      var inRef: ExtAudioFileRef?
      guard ExtAudioFileOpenURL(u as CFURL, &inRef) == noErr, let extIn = inRef else {
        throw CueTransformError.codecError("ALAC merge open failed on \(u.lastPathComponent)")
      }
      defer { ExtAudioFileDispose(extIn) }
      guard ExtAudioFileSetProperty(
        extIn, kExtAudioFileProperty_ClientDataFormat,
        UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientAsbd
      ) == noErr else {
        throw CueTransformError.codecError("ALAC merge input client format failed")
      }
      var trackFrames: Int64 = 0
      while true {
        var ioFrames = chunkFrames
        let rStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
          var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
              mNumberChannels: clientAsbd.mChannelsPerFrame,
              mDataByteSize: UInt32(bufBytes),
              mData: raw.baseAddress
            )
          )
          return ExtAudioFileRead(extIn, &ioFrames, &abl)
        }
        guard rStatus == noErr else { throw CueTransformError.codecError("ALAC merge read failed (\(rStatus))") }
        if ioFrames == 0 { break }
        let wStatus: OSStatus = buffer.withUnsafeMutableBytes { raw in
          var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
              mNumberChannels: clientAsbd.mChannelsPerFrame,
              mDataByteSize: ioFrames * clientAsbd.mBytesPerFrame,
              mData: raw.baseAddress
            )
          )
          return ExtAudioFileWrite(extOut, ioFrames, &abl)
        }
        guard wStatus == noErr else { throw CueTransformError.codecError("ALAC merge write failed (\(wStatus))") }
        trackFrames += Int64(ioFrames)
      }
      perTrackFrames.append(trackFrames)
    }
    return perTrackFrames
  }

  private func sanitizeFilename(_ raw: String) -> String {
    let invalid = CharacterSet(charactersIn: "/:\\*?\"<>|\r\n")
    let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "Track" : cleaned
  }

  private func readUInt16LE(_ data: Data, _ offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
  }

  private func readUInt32LE(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(data[offset])
      | (UInt32(data[offset + 1]) << 8)
      | (UInt32(data[offset + 2]) << 16)
      | (UInt32(data[offset + 3]) << 24)
  }

  private func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
  }

  private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
  }
}

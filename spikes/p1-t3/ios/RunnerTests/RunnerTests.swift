import AudioToolbox
import Foundation
import XCTest

@testable import Runner

final class RunnerTests: XCTestCase {
  private var tempRoot: URL!
  private var layout: SandboxLayoutManager!
  private var store: LibraryStore!
  private var scanner: IncrementalScanner!
  private var cueEngine: CueTransformEngine!
  private var seeder: SyntheticFixtureSeeder!

  override func setUpWithError() throws {
    try super.setUpWithError()
    tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("fidelune-p1t3-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    layout = try SandboxLayoutManager(customRootURL: tempRoot)
    store = try LibraryStore(layout: layout)
    scanner = IncrementalScanner(layout: layout, store: store)
    cueEngine = CueTransformEngine(layout: layout, store: store)
    seeder = SyntheticFixtureSeeder(layout: layout)
  }

  override func tearDownWithError() throws {
    store?.close()
    store = nil
    scanner = nil
    cueEngine = nil
    seeder = nil
    layout = nil
    if let root = tempRoot {
      try? FileManager.default.removeItem(at: root)
    }
    try super.tearDownWithError()
  }

  // MARK: - FT-01: Single Music Root, iCloud Backup Exclusion, Zero Modification, Corrupt Skip

  func testFT01_SingleMusicRootBackupExclusionZeroModificationAndCorruptSkip() throws {
    XCTAssertTrue(layout.isMusicExcludedFromBackup(), "Documents/Music/ must be excluded from iCloud backup")
    XCTAssertTrue(
      layout.findLeakedInternalFilesInDocuments().isEmpty,
      "No internal sqlite/cache/log files may appear in Documents/"
    )

    _ = try seeder.seedCoreFixtures()
    let hashesBefore = try layout.sha256AllMusicAudioFiles()
    XCTAssertGreaterThanOrEqual(hashesBefore.count, 10)

    let scan = try scanner.runScan(trigger: "xctest_ft01_initial")
    XCTAssertTrue(scan.run.completedFullEnum)
    XCTAssertFalse(scan.run.cancelled)
    // Corrupt truncated FLAC and 0-byte FLAC must be safely skipped without crashing
    XCTAssertEqual(scan.run.errorsCount, 2, "Expected exactly 2 corrupt/empty edge-case files skipped")
    XCTAssertEqual(scan.skippedErrorPaths.count, 2)

    let hashesAfter = try layout.sha256AllMusicAudioFiles()
    XCTAssertEqual(hashesBefore, hashesAfter, "Scanning must never modify a single byte of original audio")

    let snap = layout.captureStorageSnapshot(label: "ft01_post_scan")
    XCTAssertEqual(snap.dupAudioBytes, 0, "Zero duplicate audio files allowed outside Documents/Music/")
    XCTAssertTrue(snap.documentsLeakedInternalFiles.isEmpty)
  }

  // MARK: - FT-02: 4-Way Identity, Zero Redundant Parse, Same-Title Albums, Same-Byte Overwrite Conflict

  func testFT02_FourWayIdentityZeroRedundantParseSameTitleAlbumsAndSameByteOverwrite() throws {
    _ = try seeder.seedCoreFixtures()
    let initial = try scanner.runScan(trigger: "xctest_ft02_init")
    XCTAssertGreaterThan(initial.run.filesAdded, 0)

    // 1. Same-title different albums MUST remain 2 independent album_ids
    let mahlerAlbums = try store.fetchAlbumsWithTitle("马勒第三交响曲")
    XCTAssertEqual(mahlerAlbums.count, 2, "Two distinct folders titled 马勒第三交响曲 must never auto-merge")
    XCTAssertNotEqual(mahlerAlbums[0].albumId, mahlerAlbums[1].albumId)

    // 2. Multi-dimensional category presents by album and filters tracks inside each album
    let activeTracks = try store.fetchAllTracks(statusFilter: "active")
    for alb in mahlerAlbums {
      let albTracks = activeTracks.filter { $0.albumId == alb.albumId }
      XCTAssertEqual(albTracks.count, 2)
      try store.setTrackCategories(trackId: albTracks[0].trackId, categories: ["交响乐", "精选乐章"])
    }
    let catGroups = try store.queryCategoryGroupedByAlbum(categoryName: "精选乐章")
    XCTAssertEqual(catGroups.count, 2, "Category view must group by album (2 independent Mahler albums)")
    for g in catGroups {
      XCTAssertEqual(g.matchingTrackIds.count, 1, "Album inside category view must show ONLY matching track(s)")
    }

    // 3. Exact byte size precision (Int64)
    let allFiles = try store.fetchAllPhysicalFiles().filter { $0.status == "active" }
    for f in allFiles {
      let url = layout.musicFileURL(forRelativePath: f.relativePath)
      let diskSz = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
      XCTAssertEqual(f.fileSizeBytes, diskSz, "Stored file_size_bytes must be exact to the byte")
    }

    // 4. Two consecutive unchanged rescans -> 0 opens, 0 metadata parse, 0 artwork decode, 0% redundant rate
    for round in 1...2 {
      let r = try scanner.runScan(trigger: "xctest_ft02_unchanged_\(round)")
      XCTAssertEqual(r.run.fileContentOpens, 0, "Unchanged rescan round \(round) must open 0 audio files")
      XCTAssertEqual(r.run.metadataParseCount, 0, "Unchanged rescan round \(round) must parse 0 metadata")
      XCTAssertEqual(r.run.artworkDecodeCount, 0, "Unchanged rescan round \(round) must decode 0 artwork")
      XCTAssertEqual(r.run.redundantParseRatePercent, 0.0, accuracy: 0.0001)
    }

    // 5. Same-path re-tag on Track C (same PCM, larger Vorbis metadata) -> 1 parse, track_id preserved!
    let trackCFileBefore = allFiles.first { $0.relativePath == "music_batch/formats/trackC.flac" }!
    let trackCBefore = try store.fetchTracks(forFileId: trackCFileBefore.fileId).first!
    _ = try seeder.applyTrackCRetagOverwrite()
    let retagScan = try scanner.runScan(trigger: "xctest_ft02_retag_c")
    XCTAssertEqual(retagScan.run.metadataParseCount, 1)
    XCTAssertEqual(retagScan.run.filesModified, 1)
    XCTAssertEqual(retagScan.run.filesConflicts, 0)
    let trackCAfter = try store.fetchTrack(trackId: trackCBefore.trackId)!
    XCTAssertEqual(trackCAfter.status, "active")
    XCTAssertTrue(trackCAfter.titleRaw.contains("Retagged"))

    // 6. Strict same-byte-size overwrite on Track D with a DIFFERENT song -> replaced_conflict!
    let trackDFileBefore = allFiles.first { $0.relativePath == "music_batch/formats/trackD.wav" }!
    let trackDBefore = try store.fetchTracks(forFileId: trackDFileBefore.fileId).first!
    try store.setFavorite(trackId: trackDBefore.trackId, isFavorite: true)

    let owInfo = try seeder.applyTrackDSameByteSizeOverwrite()
    XCTAssertEqual(owInfo["exact_same_size"] as? Bool, true, "Track D overwrite must be exact same byte size")

    let conflictScan = try scanner.runScan(trigger: "xctest_ft02_same_size_conflict_d")
    XCTAssertEqual(conflictScan.run.filesConflicts, 1, "Same-byte different-song overwrite must trigger replaced_conflict")
    XCTAssertTrue(conflictScan.conflictPaths.contains("music_batch/formats/trackD.wav"))

    let oldTrackD = try store.fetchTrack(trackId: trackDBefore.trackId)!
    XCTAssertEqual(oldTrackD.status, "replaced_conflict", "Old favorite track_id must NOT be silently hijacked")

    let newFileD = try store.fetchAllPhysicalFiles().first {
      $0.relativePath == "music_batch/formats/trackD.wav" && $0.status == "active"
    }!
    XCTAssertNotEqual(newFileD.fileId, trackDFileBefore.fileId)
    let newTrackD = try store.fetchTracks(forFileId: newFileD.fileId).first!
    XCTAssertNotEqual(newTrackD.trackId, trackDBefore.trackId)
  }

  // MARK: - FT-03: Strict Semantics of Four File Operations

  func testFT03_FourStrictFileOperations() throws {
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "xctest_ft03_init")

    let activeFiles = try store.fetchAllPhysicalFiles().filter { $0.status == "active" && !$0.isCueImage }
    let fileA = activeFiles.first { $0.relativePath.hasSuffix("shared_art_01.flac") }!
    let trackA = try store.fetchTracks(forFileId: fileA.fileId).first!
    try store.setFavorite(trackId: trackA.trackId, isFavorite: true)

    // Op 1: External physical move/rename in Documents/Music/ -> rebinds relative_path, 0 metadata re-parse, preserves track_id/album_id/favorite!
    let oldURLA = layout.musicFileURL(forRelativePath: fileA.relativePath)
    let newRelA = "UserOrganized/Sub1/renamed_trackA.flac"
    let newURLA = layout.musicFileURL(forRelativePath: newRelA)
    try FileManager.default.createDirectory(at: newURLA.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: oldURLA, to: newURLA)

    let moveScan = try scanner.runScan(trigger: "xctest_ft03_after_external_move")
    XCTAssertEqual(moveScan.run.filesRebound, 1)
    XCTAssertEqual(moveScan.run.metadataParseCount, 0, "Physical move must NOT re-parse metadata")
    XCTAssertEqual(moveScan.run.artworkDecodeCount, 0, "Physical move must NOT re-decode artwork")
    let updatedFileA = try store.fetchPhysicalFile(fileId: fileA.fileId)!
    XCTAssertEqual(updatedFileA.relativePath, newRelA)
    let updatedTrackA = try store.fetchTrack(trackId: trackA.trackId)!
    XCTAssertEqual(updatedTrackA.albumId, trackA.albumId)
    XCTAssertTrue(try store.fetchFavoriteTrackIds().contains(trackA.trackId))

    // Op 2: Move logical index -> 0 physical file movement or modification
    let fileB = activeFiles.first { $0.relativePath.hasSuffix("shared_art_02.flac") }!
    let trackB = try store.fetchTracks(forFileId: fileB.fileId).first!
    let urlB = layout.musicFileURL(forRelativePath: fileB.relativePath)
    let shaBeforeB = try layout.sha256OfFile(at: urlB)

    let logicalRes = try store.moveLogicalIndex(trackId: trackB.trackId, targetAlbumTitle: "我的自建专辑")
    XCTAssertEqual(logicalRes["physical_touched"] as? Bool, false)
    let trackBAfter = try store.fetchTrack(trackId: trackB.trackId)!
    XCTAssertNotEqual(trackBAfter.albumId, trackB.albumId)
    XCTAssertTrue(FileManager.default.fileExists(atPath: urlB.path))
    XCTAssertEqual(try layout.sha256OfFile(at: urlB), shaBeforeB)

    // Op 3: Remove from library -> preserves physical file, rescan does NOT auto-re-import, explicit re-add works!
    let fileE = activeFiles.first { $0.relativePath.hasSuffix("shared_art_03.flac") }!
    let trackE = try store.fetchTracks(forFileId: fileE.fileId).first!
    let urlE = layout.musicFileURL(forRelativePath: fileE.relativePath)

    _ = try store.removeFromLibrary(trackId: trackE.trackId)
    XCTAssertEqual(try store.fetchTrack(trackId: trackE.trackId)?.status, "removed_from_library")
    XCTAssertTrue(FileManager.default.fileExists(atPath: urlE.path), "Remove from library MUST preserve original file")

    _ = try scanner.runScan(trigger: "xctest_ft03_after_remove")
    XCTAssertEqual(
      try store.fetchTrack(trackId: trackE.trackId)?.status,
      "removed_from_library",
      "Rescan must respect removed_from_library and never auto-re-import"
    )

    _ = try store.readdRemovedTrack(trackId: trackE.trackId)
    XCTAssertEqual(try store.fetchTrack(trackId: trackE.trackId)?.status, "active")

    // Op 4: Delete original file -> blocked without confirmation, deletes cleanly with confirmation
    let fileF = activeFiles.first { $0.relativePath.hasSuffix("trackD.wav") }!
    let trackF = try store.fetchTracks(forFileId: fileF.fileId).first!
    let urlF = layout.musicFileURL(forRelativePath: fileF.relativePath)

    XCTAssertThrowsError(try store.deleteOriginalFile(trackId: trackF.trackId, confirmed: false))
    XCTAssertTrue(FileManager.default.fileExists(atPath: urlF.path), "Unconfirmed delete must preserve file")

    _ = try store.deleteOriginalFile(trackId: trackF.trackId, confirmed: true)
    XCTAssertFalse(FileManager.default.fileExists(atPath: urlF.path), "Confirmed delete must remove physical file")
    XCTAssertEqual(try store.fetchTrack(trackId: trackF.trackId)?.status, "deleted_physical")
  }

  // MARK: - FT-04: Playlist & Favorites Relative-Path Export, Restore, and Tamper Boundary

  func testFT04_PlaylistFavoritesExportRestoreAndTamperBoundary() throws {
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "xctest_ft04_init")

    let activeTracks = try store.fetchAllTracks(statusFilter: "active")
    let normalTracks = activeTracks.filter { $0.cueTrackNo == 0 }
    let cueTracks = activeTracks.filter { $0.cueTrackNo == 2 }
    XCTAssertGreaterThanOrEqual(normalTracks.count, 3)
    XCTAssertFalse(cueTracks.isEmpty)

    let favIds = [normalTracks[0].trackId, cueTracks[0].trackId]
    for tid in favIds { try store.setFavorite(trackId: tid, isFavorite: true) }

    let plTrackIds = [normalTracks[1].trackId, cueTracks[0].trackId, normalTracks[2].trackId]
    let pid = try store.createPlaylist(name: "经典收藏单")
    try store.setPlaylistTracks(playlistId: pid, trackIds: plTrackIds)

    let exportPayload = try store.buildOrganizationExport()
    XCTAssertEqual(exportPayload.rootAnchor, "Music/")
    XCTAssertEqual(exportPayload.favorites.count, 2)
    XCTAssertEqual(exportPayload.playlists.count, 1)
    XCTAssertEqual(exportPayload.playlists[0].items.count, 3)

    let jsonData = try JSONEncoder().encode(exportPayload)
    let jsonText = String(data: jsonData, encoding: .utf8)!
    XCTAssertFalse(jsonText.contains(tempRoot.path), "Export must NEVER leak absolute container path")

    // Exact round-trip restore
    try store.clearPlaylistsAndFavorites()
    XCTAssertTrue(try store.fetchFavoriteTrackIds().isEmpty)
    let restored = try store.restoreOrganizationExport(exportPayload)
    XCTAssertEqual(restored.favoritesMatched, 2)
    XCTAssertEqual(restored.favoritesUnmatched, 0)
    XCTAssertEqual(restored.playlistItemsMatched, 3)
    XCTAssertEqual(restored.playlistItemsUnmatched, 0)
    XCTAssertEqual(try store.fetchPlaylists()[0].trackIds, plTrackIds, "Playlist order must be preserved 100%")

    // External tamper boundary: move & rename normalTracks[1] so exported relative_path no longer exists
    let file1 = try store.fetchPhysicalFile(fileId: normalTracks[1].fileId)!
    let movedDst = layout.musicFileURL(forRelativePath: "TamperedOutside/completely_different_name.flac")
    try FileManager.default.createDirectory(at: movedDst.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(
      at: layout.musicFileURL(forRelativePath: file1.relativePath),
      to: movedDst
    )
    _ = try scanner.runScan(trigger: "xctest_ft04_after_tamper")

    try store.clearPlaylistsAndFavorites()
    let tamperRestore = try store.restoreOrganizationExport(exportPayload)
    XCTAssertEqual(tamperRestore.playlistItemsMatched, 2)
    XCTAssertEqual(tamperRestore.playlistItemsUnmatched, 1, "Broken path must be reported unmatched, never mis-associated")
    XCTAssertEqual(tamperRestore.mismatches.count, 1)
  }

  // MARK: - FT-05: CUE Multi-Encoding Parser, Single-Track Guard, Rollback, Bit-Exact Split & Merge (WAV + FLAC + ALAC)

  func testFT05_CueParserEncodingsAndPregapAndRounding() throws {
    // GBK/GB18030 CUE with INDEX 00 pregap
    let gbkText = """
      PERFORMER "维也纳爱乐"
      TITLE "马勒第三"
      FILE "disc.flac" FLAC
        TRACK 01 AUDIO
          TITLE "第一乐章"
          INDEX 01 00:00:00
        TRACK 02 AUDIO
          TITLE "第二乐章"
          INDEX 00 00:00:70
          INDEX 01 00:01:00
      """
    let gbEnc = String.Encoding(
      rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
      )
    )
    let gbkBytes = gbkText.data(using: gbEnc)!
    let (decoded, encName) = try CueParser.decodeCueData(gbkBytes)
    XCTAssertEqual(encName, "GB18030/GBK")
    let parsed = try CueParser.parseText(decoded, encodingName: encName, sampleRate: 44_100, totalPcmFrames: 88_200)
    XCTAssertEqual(parsed.albumTitle, "马勒第三")
    XCTAssertFalse(parsed.nonCddaRoundingApplied)
    XCTAssertEqual(parsed.tracks.count, 2)
    XCTAssertEqual(parsed.tracks[1].pregapSampleFrame, 70 * 588)
    XCTAssertEqual(parsed.tracks[1].startSampleFrame, 75 * 588)

    // Non-CDDA 96 kHz rounding detection (1/75s at 96kHz = 1280 exact, but 192kHz or 44.1 vs 48k check: 44100/75=588, 96000/75=1280, 88200/75=1176, 48000/75=640, 22050/75=294, 32000/75=426.666)
    let nonCdda = try CueParser.parseText(decoded, encodingName: "UTF-8", sampleRate: 32_000, totalPcmFrames: 64_000)
    XCTAssertTrue(nonCdda.nonCddaRoundingApplied, "Non-divisible sample rate must flag nonCddaRoundingApplied")
  }

  func testFT05_CueSplitMergeBitExactWavAndFlacAndAlacAndRollback() throws {
    _ = try seeder.seedCoreFixtures()
    // Also create a real ALAC (.m4a) 3-track CUE pair to verify Apple CoreAudio ExtAudioFile lossless split/merge!
    try seedAlacCuePair(in: layout.musicRootURL.appendingPathComponent("CueTest", isDirectory: true), baseName: "image_alac")

    _ = try scanner.runScan(trigger: "xctest_ft05_init")

    let cueFiles = try store.fetchAllPhysicalFiles().filter { $0.isCueImage && $0.status == "active" }
    XCTAssertEqual(cueFiles.count, 3, "Expected WAV, FLAC, and ALAC CUE images")

    for img in cueFiles {
      let tracksBefore = try store.fetchTracks(forFileId: img.fileId).sorted { $0.cueTrackNo < $1.cueTrackNo }
      XCTAssertEqual(tracksBefore.count, 3, "1 physical \(img.codec) image must map to 3 logical track_ids")

      // Add Track 2 to favorites & playlist
      let track2Id = tracksBefore[1].trackId
      try store.setFavorite(trackId: track2Id, isFavorite: true)
      let plId = try store.createPlaylist(name: "CUE-\(img.codec)")
      try store.setPlaylistTracks(playlistId: plId, trackIds: [track2Id])

      // Single-track physical operations MUST be blocked before split
      XCTAssertThrowsError(try store.deleteOriginalFile(trackId: track2Id, confirmed: true)) { err in
        XCTAssertTrue(err.localizedDescription.contains("CUE_SPLIT_REQUIRED"))
      }
      XCTAssertThrowsError(try store.movePhysicalFile(trackId: track2Id, newRelativePath: "Moved/t2.\(img.codec)")) { err in
        XCTAssertTrue(err.localizedDescription.contains("CUE_SPLIT_REQUIRED"))
      }

      // Failure injection 1: insufficient disk space -> rollback, original intact, tmp == 0 B
      let origURL = layout.musicFileURL(forRelativePath: img.relativePath)
      let origCueURL = layout.musicFileURL(forRelativePath: img.cueRelativePath!)
      XCTAssertThrowsError(try cueEngine.splitCueImage(fileId: img.fileId, simulateFailure: "insufficient_space"))
      XCTAssertTrue(FileManager.default.fileExists(atPath: origURL.path))
      XCTAssertTrue(FileManager.default.fileExists(atPath: origCueURL.path))
      XCTAssertEqual(layout.measureDirectory(layout.tmpWorkURL).logicalBytes, 0)

      // Failure injection 2: checksum mismatch -> rollback, original intact, tmp == 0 B
      XCTAssertThrowsError(try cueEngine.splitCueImage(fileId: img.fileId, simulateFailure: "checksum_mismatch"))
      XCTAssertTrue(FileManager.default.fileExists(atPath: origURL.path))
      XCTAssertTrue(FileManager.default.fileExists(atPath: origCueURL.path))
      XCTAssertEqual(layout.measureDirectory(layout.tmpWorkURL).logicalBytes, 0)

      // Real Split -> bit-exact PCM match, 0 frame delta, old image+cue deleted, tmp == 0 B, track_id preserved!
      let splitRep = try cueEngine.splitCueImage(fileId: img.fileId)
      XCTAssertTrue(splitRep.pcmExactMatch, "\(img.codec) split PCM must be 100% bit-exact")
      XCTAssertEqual(splitRep.frameDelta, 0, "\(img.codec) split frame delta must be 0")
      XCTAssertTrue(splitRep.oldImageDeleted, "\(img.codec) old image must be deleted (mutually exclusive)")
      XCTAssertTrue(splitRep.oldCueDeleted, "\(img.codec) old CUE must be deleted")
      XCTAssertEqual(splitRep.tmpBytesAfter, 0)
      XCTAssertEqual(splitRep.preservedTrackIds, tracksBefore.map { $0.trackId })
      XCTAssertTrue(try store.fetchFavoriteTrackIds().contains(track2Id))

      // Real Re-Merge -> bit-exact PCM match back to ORIGINAL image PCM SHA-256!
      let mergeRep = try cueEngine.mergeTracksToCueImage(
        trackIds: splitRep.preservedTrackIds,
        outputBaseName: "remerged_\(img.codec)"
      )
      XCTAssertTrue(mergeRep.pcmExactMatch, "\(img.codec) merge PCM must be 100% bit-exact")
      XCTAssertEqual(mergeRep.frameDelta, 0)
      XCTAssertEqual(
        mergeRep.mergedImagePcmSha256,
        splitRep.originalPcmSha256,
        "\(img.codec) round-trip split->merge PCM SHA-256 must equal original image bit-for-bit!"
      )
      XCTAssertTrue(mergeRep.oldSplitsDeleted, "\(img.codec) old split tracks must be deleted after merge")
      XCTAssertEqual(mergeRep.tmpBytesAfter, 0)
      XCTAssertEqual(mergeRep.preservedTrackIds, tracksBefore.map { $0.trackId })
      XCTAssertTrue(try store.fetchFavoriteTrackIds().contains(track2Id))

      // Verify post-merge CUE image re-scan is a zero-open fast-path!
      let postScan = try scanner.runScan(trigger: "xctest_ft05_post_\(img.codec)")
      XCTAssertEqual(postScan.run.metadataParseCount, 0)
    }
  }

  // MARK: - FT-07: 500 Miniature Files Batch Scan, 30% Interrupt Recovery, and Foreground Snapshot Diff

  func testFT07_Bulk500ScanInterruptRecoveryAndForegroundSnapshotDiff() throws {
    _ = try seeder.seedBulk500Fixtures()

    // 1. Interrupt scan at 30% (150 / 500)
    let part1 = try scanner.runScan(trigger: "xctest_ft07_interrupt_30pct", cancelAfterProcessed: 150)
    XCTAssertTrue(part1.run.cancelled)
    XCTAssertFalse(part1.run.completedFullEnum)
    XCTAssertEqual(part1.run.filesAdded, 150)
    let midCounts = try store.quickReadHealthCheck()
    XCTAssertEqual(midCounts["tracks_active"], 150)
    XCTAssertEqual(midCounts["tracks_missing"], 0, "Interrupted scan must NEVER falsely mark tracks missing")

    // 2. Resume scan -> adds remaining 350 with 0 re-parse of the already committed 150!
    let part2 = try scanner.runScan(trigger: "xctest_ft07_resume")
    XCTAssertTrue(part2.run.completedFullEnum)
    XCTAssertEqual(part2.run.filesAdded, 350)
    XCTAssertEqual(part2.run.filesSkippedUnchanged, 150)
    XCTAssertEqual(part2.run.metadataParseCount, 350, "Already-committed 150 files must NOT be re-parsed")
    let fullCounts = try store.quickReadHealthCheck()
    XCTAssertEqual(fullCounts["tracks_active"], 500)

    // 3. Unchanged rescan of all 500 files -> 0 opens, 0 parse, 0 art decode
    let part3 = try scanner.runScan(trigger: "xctest_ft07_unchanged_500")
    XCTAssertEqual(part3.run.filesSkippedUnchanged, 500)
    XCTAssertEqual(part3.run.fileContentOpens, 0)
    XCTAssertEqual(part3.run.metadataParseCount, 0)
    XCTAssertEqual(part3.run.artworkDecodeCount, 0)
    print("FT-07_METRIC bulk500_stage_a_enum_ms=\(part3.run.stageAEnumMs)")

    // 4. Foreground snapshot diff detects external add + delete + rename at 100% accuracy
    let addURL = layout.musicRootURL.appendingPathComponent("Bulk500/Album_01/newly_added.wav")
    try seeder.writeSyntheticWav(
      to: addURL, sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 1000,
      freqHz: 600.0, title: nil, album: nil, artist: nil
    )
    let delURL = layout.musicRootURL.appendingPathComponent("Bulk500/Album_01/track_01_01.wav")
    try FileManager.default.removeItem(at: delURL)
    let renSrc = layout.musicRootURL.appendingPathComponent("Bulk500/Album_01/track_01_02.wav")
    let renDst = layout.musicRootURL.appendingPathComponent("Bulk500/Album_02/track_01_02_renamed.wav")
    try FileManager.default.moveItem(at: renSrc, to: renDst)

    let diffScan = try scanner.runScan(trigger: "xctest_ft07_diff")
    XCTAssertEqual(diffScan.run.filesAdded, 1)
    XCTAssertEqual(diffScan.run.filesMissing, 1)
    XCTAssertEqual(diffScan.run.filesRebound, 1)
    XCTAssertEqual(diffScan.run.metadataParseCount, 1, "Only the 1 newly added file should be parsed")
  }

  // MARK: - FT-08: Artwork Deduplication, 5-Round Regression, and Isolated Cache Clear

  func testFT08_ArtworkDedupFiveRoundRegressionAndCacheClear() throws {
    let seedInfo = try seeder.seedCoreFixtures()
    let rawJpegBytes = seedInfo["shared_jpeg_bytes"] as? Int ?? 0
    XCTAssertGreaterThan(rawJpegBytes, 500_000, "Shared cover JPEG should be large high-res cover")

    let initial = try scanner.runScan(trigger: "xctest_ft08_init")
    // 3 tracks share exact same 2000x2000 cover -> MUST decode only ONCE!
    XCTAssertEqual(initial.run.artworkDecodeCount, 1, "3 identical embedded covers must decode only once")

    let snapAfterInit = layout.captureStorageSnapshot(label: "ft08_init")
    XCTAssertEqual(snapAfterInit.artworkCacheFileCount, 1, "Library/Caches/Fidelune/artwork/ must contain strictly 1 file")
    XCTAssertLessThanOrEqual(
      snapAfterInit.caches.logicalBytes,
      300 * 1024,
      "Deduplicated 512px thumbnail must be <= 300 KB"
    )
    print("FT-08_METRIC raw_cover_bytes=\(rawJpegBytes) cached_thumb_bytes=\(snapAfterInit.caches.logicalBytes)")

    // 5 consecutive unchanged rescans -> 0 opens/parse/art on all 5, extra space delta <= 64 KB, tmp == 0 B
    var extraHistory: [Int64] = []
    for i in 1...5 {
      let r = try scanner.runScan(trigger: "xctest_ft08_round_\(i)")
      XCTAssertEqual(r.run.fileContentOpens, 0)
      XCTAssertEqual(r.run.metadataParseCount, 0)
      XCTAssertEqual(r.run.artworkDecodeCount, 0)
      let s = layout.captureStorageSnapshot(label: "ft08_round_\(i)")
      XCTAssertEqual(s.tmpWork.logicalBytes, 0)
      XCTAssertEqual(s.dupAudioBytes, 0)
      extraHistory.append(s.extraBytes)
    }
    let deltaExtra = (extraHistory.last ?? 0) - (extraHistory.first ?? 0)
    XCTAssertLessThanOrEqual(deltaExtra, 65_536, "Extra overhead growth over 5 rescans must be <= 64 KB")

    // One-tap clear temporary caches -> Caches=0 B, Music & AppSupport 100% untouched, thumbnail cleanly rebuildable
    let digestBeforeClear = try store.organizationDigest()
    let hashesBeforeClear = try layout.sha256AllMusicAudioFiles()
    _ = try layout.clearTemporaryCaches()

    let afterClear = layout.captureStorageSnapshot(label: "ft08_after_clear")
    XCTAssertEqual(afterClear.caches.logicalBytes, 0)
    XCTAssertEqual(afterClear.tmpWork.logicalBytes, 0)
    XCTAssertEqual(try store.organizationDigest(), digestBeforeClear, "Clear cache must NOT touch SQLite organization")
    XCTAssertEqual(try layout.sha256AllMusicAudioFiles(), hashesBeforeClear, "Clear cache must NOT touch Documents/Music/")

    // Rebuild thumbnail on demand
    let artFile = layout.musicRootURL.appendingPathComponent("music_batch/shared_art/shared_art_01.flac")
    let rebuilt = try ArtworkCacheProbe(layout: layout).rebuildThumbnailForTrackFile(
      url: artFile, probe: AudioMetadataProbe()
    )
    XCTAssertNotNil(rebuilt)
    XCTAssertEqual(rebuilt?.decodedNow, true)
    XCTAssertGreaterThan(rebuilt?.cachedBytes ?? 0, 0)
  }

  // MARK: - Guided Coordinator End-to-End Orchestration & Report Persistence

  func testGuidedCoordinatorAutomatedSuiteDeleteConfirmFilesSyncAndReportExport() throws {
    let lockProbe = LockScreenAndMonitorProbe(layout: layout, store: store)
    let reporter = DiagnosticsReporter(layout: layout)
    let coord = GuidedVerificationCoordinator(
      layout: layout,
      store: store,
      scanner: scanner,
      cueEngine: cueEngine,
      lockProbe: lockProbe,
      reporter: reporter,
      seeder: seeder
    )

    var progressSteps = 0
    let afterAuto = coord.runAutomatedCoreSuite { _, _ in
      progressSteps += 1
    }
    XCTAssertGreaterThanOrEqual(progressSteps, 5)
    XCTAssertEqual(afterAuto["stage"] as? String, "confirm_delete")

    let checks = (afterAuto["checks"] as? [[String: Any]]) ?? []
    let autoIds = [
      "music_root_backup", "scan_integrity", "album_identity", "zero_rescan_conflict",
      "file_ops_auto", "playlist_backup", "cue_lossless", "bulk_500_interrupt", "artwork_cache",
    ]
    for cid in autoIds {
      let item = checks.first { ($0["id"] as? String) == cid }
      XCTAssertEqual(item?["status"] as? String, "pass", "Guided automated check '\(cid)' must PASS")
    }

    // Exercise real delete-confirm cancel -> confirm flow
    let afterCancel = coord.handleDeleteConfirmStep(confirmed: false)
    XCTAssertEqual(afterCancel["deleteCancelVerified"] as? Bool, true)
    XCTAssertEqual(afterCancel["stage"] as? String, "confirm_delete")

    let afterDelete = coord.handleDeleteConfirmStep(confirmed: true)
    XCTAssertEqual(afterDelete["stage"] as? String, "files_app")

    // Verify 3 plain-Chinese sample files were staged for the single Files App trip
    let renameSrc = layout.musicRootURL.appendingPathComponent("请把我改名.wav")
    let renameDst = layout.musicRootURL.appendingPathComponent("已改名测试.wav")
    let deleteSrc = layout.musicRootURL.appendingPathComponent("请把我删掉.wav")
    XCTAssertTrue(FileManager.default.fileExists(atPath: renameSrc.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: deleteSrc.path))

    try FileManager.default.moveItem(at: renameSrc, to: renameDst)
    try FileManager.default.removeItem(at: deleteSrc)

    let afterVerify = coord.verifyFilesAppChanges()
    XCTAssertEqual(afterVerify["filesAppVerified"] as? Bool, true)

    let afterObs = coord.submitFilesAppObservations(visibleChoice: "pass", exportChoice: "pass")
    XCTAssertEqual(afterObs["stage"] as? String, "lock_screen")

    // Verify report persistence across a freshly re-instantiated DiagnosticsReporter
    let freshReporter = DiagnosticsReporter(layout: layout)
    let exported = try freshReporter.exportReports(store: store, buildNumber: "1")
    let md = exported["md_preview"] ?? ""
    XCTAssertTrue(md.contains("FT-01"))
    XCTAssertTrue(md.contains("FT-05"))
    XCTAssertTrue(md.contains("Manual Observations"))
  }

  // MARK: - FT-09: Per-File SHA-256 Overwrite-Upgrade Integrity Verification

  private func makeCoordinator(buildNumber: String) -> (GuidedVerificationCoordinator, DiagnosticsReporter) {
    let lp = LockScreenAndMonitorProbe(layout: layout, store: store)
    let rp = DiagnosticsReporter(layout: layout)
    let coord = GuidedVerificationCoordinator(
      layout: layout,
      store: store,
      scanner: scanner,
      cueEngine: cueEngine,
      lockProbe: lp,
      reporter: rp,
      seeder: seeder,
      buildNumberProvider: { buildNumber }
    )
    return (coord, rp)
  }

  func testFT09_UpgradeIntegrityExactMatch() throws {
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "ft09_exact_init")

    let (coordB1, _) = makeCoordinator(buildNumber: "1")
    _ = coordB1.submitStorageAndPrepareUpgrade(storageChoice: "pass", offloadChoice: "delete_only")
    let baseline = try XCTUnwrap(coordB1.loadPersistedUpgradeBaseline())
    XCTAssertEqual(baseline.baselineVersion, 2)
    XCTAssertGreaterThanOrEqual(baseline.musicFileHashes.count, 10)
    // Confirm .cue files are included alongside supported audio files
    XCTAssertNotNil(baseline.musicFileHashes["CueTest/image_44100_16.cue"])
    XCTAssertNotNil(baseline.musicFileHashes["CueTest/image_flac.flac"])

    // Simulate Build 1 -> Build 2 overwrite install launch with zero mutations
    let (coordB2, rpB2) = makeCoordinator(buildNumber: "2")
    let eval = try XCTUnwrap(coordB2.lastUpgradeEvaluation)
    XCTAssertTrue(eval.passed)
    XCTAssertTrue(eval.musicFilesExactMatch)
    XCTAssertFalse(eval.databaseChanged)
    XCTAssertEqual(eval.fileCountBefore, eval.fileCountAfter)
    XCTAssertTrue(eval.failureCategories.isEmpty)
    XCTAssertEqual(coordB2.currentStatePayload()["upgradePassed"] as? Bool, true)

    let exported = try rpB2.exportReports(store: store, buildNumber: "2")
    XCTAssertTrue((exported["md_preview"] ?? "").contains("| `FT-09` | `PASS` |"))
  }

  func testFT09_UpgradeIntegritySameCountContentModified() throws {
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "ft09_content_mod_init")

    let (coordB1, _) = makeCoordinator(buildNumber: "1")
    _ = coordB1.submitStorageAndPrepareUpgrade(storageChoice: "pass", offloadChoice: "delete_only")

    // Mutate Track D content while keeping EXACT same file count and byte size (and DB untouched!)
    let ow = try seeder.applyTrackDSameByteSizeOverwrite()
    XCTAssertEqual(ow["exact_same_size"] as? Bool, true)

    let (coordB2, rpB2) = makeCoordinator(buildNumber: "2")
    let eval = try XCTUnwrap(coordB2.lastUpgradeEvaluation)
    XCTAssertFalse(eval.passed, "Modified file content with same count must FAIL FT-09")
    XCTAssertEqual(eval.fileCountBefore, eval.fileCountAfter)
    XCTAssertFalse(eval.databaseChanged)
    XCTAssertFalse(eval.musicFilesExactMatch)
    XCTAssertEqual(eval.failureCategories, ["content_changed"])
    XCTAssertEqual(eval.modifiedFiles.count, 1)
    XCTAssertEqual(eval.modifiedFiles[0].relativePath, "music_batch/formats/trackD.wav")
    XCTAssertNotEqual(eval.modifiedFiles[0].beforeSha256, eval.modifiedFiles[0].afterSha256)

    let exported = try rpB2.exportReports(store: store, buildNumber: "2")
    let jsonData = try Data(contentsOf: URL(fileURLWithPath: exported["json_path"]!))
    let jsonText = try XCTUnwrap(String(data: jsonData, encoding: .utf8))
    XCTAssertTrue(jsonText.contains("content_changed"))
    XCTAssertTrue(jsonText.contains("music_batch/formats/trackD.wav"))
    let reportObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
    let caseResults = try XCTUnwrap(reportObj["case_results"] as? [String: Any])
    let ft09 = try XCTUnwrap(caseResults["FT-09"] as? [String: Any])
    XCTAssertEqual(ft09["status"] as? String, "FAIL")
    let details = try XCTUnwrap(ft09["details"] as? [String: Any])
    XCTAssertEqual(details["failure_categories"] as? [String], ["content_changed"])
    let modList = try XCTUnwrap(details["modified_paths"] as? [[String: Any]])
    XCTAssertEqual(modList.first?["relative_path"] as? String, "music_batch/formats/trackD.wav")
  }

  func testFT09_UpgradeIntegrityAddedRemovedAndRenamed() throws {
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "ft09_add_rem_ren_init")

    let (coordB1, _) = makeCoordinator(buildNumber: "1")
    _ = coordB1.submitStorageAndPrepareUpgrade(storageChoice: "pass", offloadChoice: "delete_only")

    // 1. Add 1 new audio file
    let addedRel = "extra_added_after_baseline.wav"
    try seeder.writeSyntheticWav(
      to: layout.musicFileURL(forRelativePath: addedRel),
      sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 2000, freqHz: 700.0,
      title: nil, album: nil, artist: nil
    )
    // 2. Delete 1 existing audio file
    let removedRel = "music_batch/formats/trackD.wav"
    try FileManager.default.removeItem(at: layout.musicFileURL(forRelativePath: removedRel))
    // 3. Rename 1 existing audio file (same bytes, different relative path)
    let oldRenRel = "music_batch/shared_art/shared_art_01.flac"
    let newRenRel = "music_batch/shared_art/shared_art_01_moved.flac"
    try FileManager.default.moveItem(
      at: layout.musicFileURL(forRelativePath: oldRenRel),
      to: layout.musicFileURL(forRelativePath: newRenRel)
    )
    // 4. Modify 1 CUE file content
    let cueRel = "CueTest/image_44100_16.cue"
    let cueURL = layout.musicFileURL(forRelativePath: cueRel)
    let origCue = try String(contentsOf: cueURL, encoding: .utf8)
    try (origCue + "REM TAMPERED\r\n").write(to: cueURL, atomically: true, encoding: .utf8)

    let (coordB2, _) = makeCoordinator(buildNumber: "2")
    let eval = try XCTUnwrap(coordB2.lastUpgradeEvaluation)
    XCTAssertFalse(eval.passed)
    XCTAssertFalse(eval.databaseChanged)
    XCTAssertEqual(eval.addedPaths, [addedRel])
    XCTAssertEqual(eval.removedPaths, [removedRel])
    XCTAssertEqual(eval.renamedFiles.count, 1)
    XCTAssertEqual(eval.renamedFiles[0].oldPath, oldRenRel)
    XCTAssertEqual(eval.renamedFiles[0].newPath, newRenRel)
    XCTAssertEqual(eval.modifiedFiles.count, 1)
    XCTAssertEqual(eval.modifiedFiles[0].relativePath, cueRel)
    XCTAssertEqual(
      Set(eval.failureCategories),
      Set(["files_added", "files_removed", "path_changed", "content_changed"])
    )
  }

  func testFT09_UpgradeIntegrityFileCountChangedWhileDatabaseDigestUnchanged() throws {
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "ft09_count_vs_db_init")

    let (coordB1, _) = makeCoordinator(buildNumber: "1")
    _ = coordB1.submitStorageAndPrepareUpgrade(storageChoice: "pass", offloadChoice: "delete_only")

    // Add 1 audio file on disk WITHOUT rescanning -> SQLite digest & active track count remain 100% identical!
    let extraRel = "unscanned_extra.wav"
    try seeder.writeSyntheticWav(
      to: layout.musicFileURL(forRelativePath: extraRel),
      sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 1500, freqHz: 660.0,
      title: nil, album: nil, artist: nil
    )

    let (coordB2, _) = makeCoordinator(buildNumber: "2")
    let eval = try XCTUnwrap(coordB2.lastUpgradeEvaluation)
    XCTAssertTrue(eval.databaseDigestMatch, "DB digest must still match")
    XCTAssertTrue(eval.activeTracksMatch, "Active track count must still match")
    XCTAssertFalse(eval.databaseChanged, "Must NOT falsely flag database_changed")
    XCTAssertFalse(eval.musicFilesExactMatch)
    XCTAssertEqual(eval.fileCountAfter, eval.fileCountBefore + 1)
    XCTAssertFalse(eval.passed)
    XCTAssertEqual(eval.failureCategories, ["files_added"])
    XCTAssertEqual(eval.addedPaths, [extraRel])
  }

  func testFT09_UpgradeIntegrityEmptyLibraryAndCrossRestartBaselinePersistence() throws {
    // Part A: Empty library (0 audio/CUE files, only README) across simulated app close/reopen + upgrade
    let (emptyB1, _) = makeCoordinator(buildNumber: "1")
    _ = emptyB1.submitStorageAndPrepareUpgrade(storageChoice: "pass", offloadChoice: "delete_only")
    let savedEmpty = try XCTUnwrap(emptyB1.loadPersistedUpgradeBaseline())
    XCTAssertTrue(savedEmpty.musicFileHashes.isEmpty)

    // Close DB and reopen brand-new SandboxLayoutManager + LibraryStore simulating full process restart
    store.close()
    layout = try SandboxLayoutManager(customRootURL: tempRoot)
    store = try LibraryStore(layout: layout)
    scanner = IncrementalScanner(layout: layout, store: store)
    cueEngine = CueTransformEngine(layout: layout, store: store)
    seeder = SyntheticFixtureSeeder(layout: layout)

    // Reopen on same Build 1 -> baseline must still be persisted intact
    let (reopenedB1, _) = makeCoordinator(buildNumber: "1")
    XCTAssertNil(reopenedB1.lastUpgradeEvaluation)
    XCTAssertEqual(reopenedB1.loadPersistedUpgradeBaseline(), savedEmpty)

    // Reopen on Build 2 with still-empty library -> PASS
    let (emptyB2, _) = makeCoordinator(buildNumber: "2")
    let emptyEval = try XCTUnwrap(emptyB2.lastUpgradeEvaluation)
    XCTAssertTrue(emptyEval.passed)
    XCTAssertEqual(emptyEval.fileCountBefore, 0)
    XCTAssertEqual(emptyEval.fileCountAfter, 0)
    XCTAssertTrue(emptyEval.musicFilesExactMatch)

    // Part B: Populated library cross-restart persistence + database-only mutation detection
    _ = emptyB2.resetEntireSession()
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "ft09_cross_restart_populated")
    let (popB1, _) = makeCoordinator(buildNumber: "1")
    _ = popB1.submitStorageAndPrepareUpgrade(storageChoice: "pass", offloadChoice: "delete_only")
    let savedPop = try XCTUnwrap(popB1.loadPersistedUpgradeBaseline())
    XCTAssertGreaterThanOrEqual(savedPop.musicFileHashes.count, 10)

    // Full process restart (close DB, recreate all objects)
    store.close()
    layout = try SandboxLayoutManager(customRootURL: tempRoot)
    store = try LibraryStore(layout: layout)
    scanner = IncrementalScanner(layout: layout, store: store)
    cueEngine = CueTransformEngine(layout: layout, store: store)
    seeder = SyntheticFixtureSeeder(layout: layout)

    // Mutate ONLY SQLite (create a playlist) while keeping every audio file byte-for-byte identical
    _ = try store.createPlaylist(name: "Unexpected Post-Baseline Playlist")

    let (popB2, _) = makeCoordinator(buildNumber: "2")
    let dbOnlyEval = try XCTUnwrap(popB2.lastUpgradeEvaluation)
    XCTAssertFalse(dbOnlyEval.passed)
    XCTAssertTrue(dbOnlyEval.musicFilesExactMatch, "Music files must still verify 100% identical")
    XCTAssertTrue(dbOnlyEval.databaseChanged, "Database-only change must be flagged")
    XCTAssertEqual(dbOnlyEval.failureCategories, ["database_changed"])
  }

  func testFT09_UpgradeIntegrityRejectsLegacyBaselineWithoutFileHashes() throws {
    _ = try seeder.seedCoreFixtures()
    _ = try scanner.runScan(trigger: "ft09_legacy_init")
    let (coordB1, _) = makeCoordinator(buildNumber: "1")
    _ = coordB1.submitStorageAndPrepareUpgrade(storageChoice: "pass", offloadChoice: "delete_only")

    // Delete ft09-upgrade-baseline.json to simulate an old Build 1 session that only saved file count
    try FileManager.default.removeItem(at: coordB1.upgradeBaselineURL)

    let (coordB2, _) = makeCoordinator(buildNumber: "2")
    let eval = try XCTUnwrap(coordB2.lastUpgradeEvaluation)
    XCTAssertFalse(eval.passed, "Legacy count-only baseline must NEVER falsely pass")
    XCTAssertEqual(eval.failureCategories, ["legacy_baseline_missing_hashes"])
  }

  // MARK: - Supplemental Verification Flow (FT-06 External / FT-07 External Add / FT-10 Isolation & Delete-Restore)

  private func makeSupplementCoordinator(
    forLayout l: SandboxLayoutManager,
    store s: LibraryStore,
    scanner sc: IncrementalScanner,
    seeder sd: SyntheticFixtureSeeder
  ) -> (SupplementalVerificationCoordinator, DiagnosticsReporter) {
    let lp = LockScreenAndMonitorProbe(layout: l, store: s)
    let rp = DiagnosticsReporter(layout: l)
    let sup = SupplementalVerificationCoordinator(
      layout: l,
      store: s,
      scanner: sc,
      lockProbe: lp,
      reporter: rp,
      seeder: sd,
      buildNumberProvider: { "1" },
      bundleIdProvider: { "io.github.scutlzh684.fideluneP1t3Iso" }
    )
    return (sup, rp)
  }

  func testSupplementFlow_IsolationExternalAddBackupDeleteReinstallAndExactRestore() throws {
    let (sup1, rp1) = makeSupplementCoordinator(forLayout: layout, store: store, scanner: scanner, seeder: seeder)

    // 1. Fresh empty container isolation check (FT-10 part 1)
    let isoState = sup1.startFreshSupplementalFlow()
    XCTAssertEqual(isoState["isolationAutoEmptyPassed"] as? Bool, true)
    XCTAssertEqual(isoState["isolationAudioCount"] as? Int, 0)

    // Export 3 sample WAVs ONLY into tmp/ -> Documents/Music/ must remain 100% empty!
    let sampleURLs = try sup1.prepareExternalSampleAudioFiles()
    XCTAssertEqual(sampleURLs.count, 3)
    XCTAssertTrue(try layout.sha256AllMusicAudioFiles().isEmpty, "Sample export must NEVER write to Documents/Music/")

    // Save external copies outside the sandbox container (simulating iOS Files App external folder)
    let externalBackupFolder = FileManager.default.temporaryDirectory
      .appendingPathComponent("fidelune-external-folder-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: externalBackupFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: externalBackupFolder) }
    var externalSampleCopies: [URL] = []
    for u in sampleURLs {
      let dst = externalBackupFolder.appendingPathComponent(u.lastPathComponent)
      try FileManager.default.copyItem(at: u, to: dst)
      externalSampleCopies.append(dst)
    }
    sup1.cleanupExternalSampleTempFiles()
    XCTAssertEqual(layout.measureDirectory(layout.tmpWorkURL).logicalBytes, 0)

    let afterIso = sup1.submitIsolationObservations(coexistChoice: "pass", folderChoice: "pass")
    XCTAssertEqual(afterIso["stage"] as? String, "external_lock_screen")

    // 2. Simulate user copying 2 external WAVs (22s each) from external folder into Documents/Music/
    for src in externalSampleCopies.prefix(2) {
      let dst = layout.musicRootURL.appendingPathComponent(src.lastPathComponent)
      try FileManager.default.copyItem(at: src, to: dst)
    }
    let afterInitScan = sup1.scanInitialExternalFiles()
    XCTAssertEqual(afterInitScan["externalInitialScanned"] as? Bool, true)
    XCTAssertEqual(afterInitScan["externalInitialCount"] as? Int, 2)
    XCTAssertGreaterThanOrEqual((afterInitScan["externalTrack1DurationSec"] as? Double) ?? 0, 21.0)

    // Record simulated FT-06 PASS result in reporter (real lock-screen >15s runs on physical iPhone)
    rp1.recordCaseResult(
      caseId: "FT-06",
      status: "PASS",
      summary: "externalCopy=true, lockElapsed=18.5s, sqlOk=true, track2OpenOk=true, track2Done=true",
      details: ["external_origin_guaranteed": true]
    )

    // 3. Stage 3: External newly added file detection (FT-07)
    _ = sup1.advanceToExternalAddStep()
    let thirdExternal = externalSampleCopies[2]
    try FileManager.default.copyItem(
      at: thirdExternal,
      to: layout.musicRootURL.appendingPathComponent(thirdExternal.lastPathComponent)
    )
    let afterAdd = sup1.verifyExternalAddedFiles()
    XCTAssertEqual(afterAdd["externalAddPassed"] as? Bool, true)
    XCTAssertEqual(afterAdd["stage"] as? String, "backup_and_delete")
    // Verify scan_runs shows exactly 1 added, 2 unchanged skipped, 0 redundant parse
    let runs = try store.fetchRecentScanRuns(limit: 5)
    let addRun = try XCTUnwrap(runs.first { $0.trigger == "supplement_ft07_external_add" })
    XCTAssertEqual(addRun.filesAdded, 1)
    XCTAssertEqual(addRun.filesSkippedUnchanged, 2)
    XCTAssertEqual(addRun.fileContentOpens, 1)
    XCTAssertEqual(addRun.metadataParseCount, 1)
    XCTAssertEqual(addRun.redundantParseRatePercent, 0.0)

    // 4. Stage 4: Export pre-delete backup files (playlists_export.json + checkpoint.json) outside container
    let backupURLs = try sup1.preparePreDeleteBackupBundle()
    XCTAssertEqual(backupURLs.count, 2)
    let savedBackupData: [(filename: String, data: Data)] = try backupURLs.map { u in
      (filename: u.lastPathComponent, data: try Data(contentsOf: u))
    }
    sup1.cleanupPreDeleteBackupTempFiles()

    // 5. Simulate REAL Delete App: completely destroy sandbox container and create brand-new reinstalled container!
    store.close()
    try FileManager.default.removeItem(at: tempRoot)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

    layout = try SandboxLayoutManager(customRootURL: tempRoot)
    store = try LibraryStore(layout: layout)
    scanner = IncrementalScanner(layout: layout, store: store)
    seeder = SyntheticFixtureSeeder(layout: layout)

    let (sup2, rp2) = makeSupplementCoordinator(forLayout: layout, store: store, scanner: scanner, seeder: seeder)
    let reinstallState = sup2.enterReinstallRestoreMode()
    XCTAssertEqual(reinstallState["freshContainerEmpty"] as? Bool, true)
    XCTAssertEqual(reinstallState["stage"] as? String, "reinstall_restore")

    // Copy all 3 backed-up external WAVs back into the reinstalled container's Documents/Music/
    for src in externalSampleCopies {
      let dst = layout.musicRootURL.appendingPathComponent(src.lastPathComponent)
      try FileManager.default.copyItem(at: src, to: dst)
    }

    // Import both backup JSONs (playlist export + checkpoint)
    let afterImport = sup2.importBackupFiles(savedBackupData)
    XCTAssertEqual(afterImport["importedPlaylistReady"] as? Bool, true)
    XCTAssertEqual(afterImport["importedCheckpointReady"] as? Bool, true)

    // Verify full post-reinstall restore integrity
    let finalState = sup2.verifyPostReinstallRestore(deletedClearedChoice: "pass", backupIntactChoice: "pass")
    XCTAssertEqual(finalState["stage"] as? String, "complete")
    XCTAssertEqual(finalState["restorePassed"] as? Bool, true)
    XCTAssertEqual(finalState["overallAllPassed"] as? Bool, true)

    let eval = try XCTUnwrap(sup2.lastRestoreEvaluation)
    XCTAssertTrue(eval.passed)
    XCTAssertTrue(eval.audioExactMatch)
    XCTAssertTrue(eval.organizationRestoredExact)
    XCTAssertEqual(eval.audioFileCountBefore, 3)
    XCTAssertEqual(eval.audioFileCountAfter, 3)
    XCTAssertEqual(eval.favoritesMatched, 2)
    XCTAssertEqual(eval.playlistItemsMatched, 3)
    XCTAssertEqual(eval.favoritesUnmatched, 0)
    XCTAssertEqual(eval.playlistItemsUnmatched, 0)
    XCTAssertTrue(eval.failureCategories.isEmpty)

    // Verify unified supplemental report contains pre-delete FT-06/FT-07/FT-10-ISOLATION + post-reinstall FT-10!
    let exported = try rp2.exportSupplementalReports(store: store, buildNumber: "1")
    let md = exported["md_preview"] ?? ""
    XCTAssertTrue(md.contains("| `FT-06` | `PASS` |"))
    XCTAssertTrue(md.contains("| `FT-07` | `PASS` |"))
    XCTAssertTrue(md.contains("| `FT-10` | `PASS` |"))
    XCTAssertTrue(md.contains("| `FT-10-ISOLATION` | `PASS` |"))
  }

  func testSupplementFlow_PostReinstallRestoreDetectsTamperedOrMissingAudio() throws {
    let (sup1, _) = makeSupplementCoordinator(forLayout: layout, store: store, scanner: scanner, seeder: seeder)
    _ = sup1.startFreshSupplementalFlow()
    let sampleURLs = try sup1.prepareExternalSampleAudioFiles()
    _ = sup1.submitIsolationObservations(coexistChoice: "pass", folderChoice: "pass")

    // Copy 2 samples into Music/
    for src in sampleURLs.prefix(2) {
      try FileManager.default.copyItem(at: src, to: layout.musicRootURL.appendingPathComponent(src.lastPathComponent))
    }
    sup1.cleanupExternalSampleTempFiles()
    _ = sup1.scanInitialExternalFiles()
    let backupURLs = try sup1.preparePreDeleteBackupBundle()
    let savedBackupData: [(filename: String, data: Data)] = try backupURLs.map { (filename: $0.lastPathComponent, data: try Data(contentsOf: $0)) }
    sup1.cleanupPreDeleteBackupTempFiles()

    // Simulate Delete App & fresh reinstall
    store.close()
    try FileManager.default.removeItem(at: tempRoot)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    layout = try SandboxLayoutManager(customRootURL: tempRoot)
    store = try LibraryStore(layout: layout)
    scanner = IncrementalScanner(layout: layout, store: store)
    seeder = SyntheticFixtureSeeder(layout: layout)

    let (sup2, _) = makeSupplementCoordinator(forLayout: layout, store: store, scanner: scanner, seeder: seeder)
    _ = sup2.enterReinstallRestoreMode()
    // Put back only 1 file with MODIFIED content (missing the 2nd file!)
    try seeder.writeSyntheticWav(
      to: layout.musicRootURL.appendingPathComponent("外部测试音频1.wav"),
      sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 22, freqHz: 777.0,
      title: "Tampered", album: "Tampered", artist: "Tampered"
    )
    _ = sup2.importBackupFiles(savedBackupData)
    let res = sup2.verifyPostReinstallRestore(deletedClearedChoice: "pass", backupIntactChoice: "pass")
    XCTAssertEqual(res["restorePassed"] as? Bool, false)
    let eval = try XCTUnwrap(sup2.lastRestoreEvaluation)
    XCTAssertFalse(eval.passed)
    XCTAssertFalse(eval.audioExactMatch)
    XCTAssertTrue(eval.failureCategories.contains("audio_files_missing"))
    XCTAssertTrue(eval.failureCategories.contains("audio_content_changed"))
    XCTAssertTrue(eval.failureCategories.contains("organization_restore_mismatch"))
  }

  func testSupplementFlow_RejectsTooShortExternalAudioForLockScreen() throws {
    let (sup, _) = makeSupplementCoordinator(forLayout: layout, store: store, scanner: scanner, seeder: seeder)
    _ = sup.startFreshSupplementalFlow()
    _ = sup.submitIsolationObservations(coexistChoice: "pass", folderChoice: "pass")

    // Place 2 very short (1-second) WAV files -> must be rejected before starting FT-06 lock screen test
    for idx in 1...2 {
      try seeder.writeSyntheticWav(
        to: layout.musicRootURL.appendingPathComponent("short_\(idx).wav"),
        sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100, freqHz: 440.0,
        title: "Short \(idx)", album: "Short", artist: "Test"
      )
    }
    let state = sup.scanInitialExternalFiles()
    XCTAssertEqual(state["externalInitialScanned"] as? Bool, false)
    XCTAssertEqual(state["bannerIsError"] as? Bool, true)
  }

  // MARK: - Helper: Create ALAC (.m4a) CUE Image Pair via CoreAudio ExtAudioFile

  private func seedAlacCuePair(in dir: URL, baseName: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f1 = 44_100, f2 = 52_920, f3 = 35_280
    var fullPcm = Data()
    fullPcm.append(seeder.generateSinePcm16Stereo(sampleRate: 44_100, frames: f1, freqHz: 330.0))
    fullPcm.append(seeder.generateSinePcm16Stereo(sampleRate: 44_100, frames: f2, freqHz: 440.0))
    fullPcm.append(seeder.generateSinePcm16Stereo(sampleRate: 44_100, frames: f3, freqHz: 554.37))

    let audioName = "\(baseName).m4a"
    let audioURL = dir.appendingPathComponent(audioName)
    let cueURL = dir.appendingPathComponent("\(baseName).cue")

    var clientAsbd = AudioStreamBasicDescription(
      mSampleRate: 44_100,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 4,
      mFramesPerPacket: 1,
      mBytesPerFrame: 4,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 16,
      mReserved: 0
    )
    var alacAsbd = AudioStreamBasicDescription(
      mSampleRate: 44_100,
      mFormatID: kAudioFormatAppleLossless,
      mFormatFlags: 1,
      mBytesPerPacket: 0,
      mFramesPerPacket: 4096,
      mBytesPerFrame: 0,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 0,
      mReserved: 0
    )
    var extRef: ExtAudioFileRef?
    let st = ExtAudioFileCreateWithURL(
      audioURL as CFURL, kAudioFileM4AType, &alacAsbd, nil, AudioFileFlags.eraseFile.rawValue, &extRef
    )
    XCTAssertEqual(st, noErr)
    let extOut = extRef!
    defer { ExtAudioFileDispose(extOut) }
    XCTAssertEqual(
      ExtAudioFileSetProperty(
        extOut, kExtAudioFileProperty_ClientDataFormat,
        UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientAsbd
      ),
      noErr
    )

    let pcmByteCount = UInt32(fullPcm.count)
    let totalFrames = pcmByteCount / 4
    let wSt: OSStatus = fullPcm.withUnsafeMutableBytes { raw in
      var abl = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: pcmByteCount, mData: raw.baseAddress)
      )
      return ExtAudioFileWrite(extOut, totalFrames, &abl)
    }
    XCTAssertEqual(wSt, noErr)

    let cueText = CueParser.generateCueText(
      audioFileName: audioName,
      fileType: "WAVE",
      albumTitle: "CUE Suite (ALAC)",
      albumPerformer: "Fidelune Ensemble",
      sampleRate: 44_100,
      tracks: [
        (1, "Movement I", "Fidelune Ensemble", 0, nil),
        (2, "Movement II", "Fidelune Ensemble", Int64(f1), nil),
        (3, "Movement III", "Fidelune Ensemble", Int64(f1 + f2), nil),
      ]
    )
    try cueText.data(using: .utf8)?.write(to: cueURL, options: .atomic)
  }
}

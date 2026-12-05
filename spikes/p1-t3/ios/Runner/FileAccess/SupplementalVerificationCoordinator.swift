import Foundation

struct SupplementalCheckItem: Codable {
  let id: String
  let title: String
  var status: String // "pending" | "waiting" | "pass" | "fail"
  var summary: String
}

struct SupplementCheckpoint: Codable, Equatable {
  let checkpointVersion: Int
  let bundleId: String
  let buildNumber: String
  let capturedAt: String
  let musicFileHashes: [String: String]
  let organizationDigest: String
  let expectedActiveTracks: Int
  let expectedFavoritesCount: Int
  let expectedPlaylistsCount: Int
  let expectedPlaylistItemsCount: Int
  let isolationAutoEmptyPassed: Bool
  let isolationHumanPassed: Bool
  let ft06Status: String
  let ft07Status: String
  let preDeleteCaseResultsJson: String
  let preDeleteManualObservationsJson: String
  let preDeleteJsonlLines: [String]
}

struct SupplementRestoreEvaluation: Codable, Equatable {
  let passed: Bool
  let isolationPassed: Bool
  let freshContainerEmptyAfterDelete: Bool
  let deleteManualChecksPassed: Bool
  let audioFileCountBefore: Int
  let audioFileCountAfter: Int
  let audioExactMatch: Bool
  let addedPaths: [String]
  let removedPaths: [String]
  let renamedFiles: [UpgradeRenamedFile]
  let modifiedFiles: [UpgradeModifiedFile]
  let favoritesMatched: Int
  let favoritesExpected: Int
  let favoritesUnmatched: Int
  let playlistItemsMatched: Int
  let playlistItemsExpected: Int
  let playlistItemsUnmatched: Int
  let playlistsRestored: Int
  let playlistsExpected: Int
  let organizationRestoredExact: Bool
  let failureCategories: [String]
}

struct SupplementalSessionState: Codable {
  var stage: String
  // "welcome" | "isolation" | "external_lock_screen" | "external_add" | "backup_and_delete" | "reinstall_restore" | "complete"
  var currentStepIndex: Int
  var totalSteps: Int
  var checks: [SupplementalCheckItem]
  var bannerMessage: String
  var bannerIsError: Bool

  // Stage 1: Isolation (FT-10 part 1)
  var isolationAutoEmptyPassed: Bool?
  var isolationAudioCount: Int
  var isolationTrackCount: Int
  var isolationBackupExcluded: Bool
  var isolationNoLeakedFiles: Bool
  var samplesExported: Bool
  var obsCoexistSafe: String?
  var obsIsolatedFolderVisible: String?

  // Stage 2: External files + Lock Screen (FT-06)
  var externalInitialScanned: Bool
  var externalInitialCount: Int
  var externalTrack1Path: String?
  var externalTrack2Path: String?
  var externalTrack1DurationSec: Double?
  var lockTestStarted: Bool
  var lockTestFinished: Bool
  var lockTestPassed: Bool?
  var lockTestSummary: String?

  // Stage 3: External Added File Detection (FT-07)
  var baselineFileCountBeforeAdd: Int
  var externalAddVerified: Bool
  var externalAddPassed: Bool?
  var externalAddSummary: String?

  // Stage 4: Pre-delete Export
  var preDeleteBackupExported: Bool
  var preDeleteFileCount: Int

  // Stage 5: Post-reinstall Restore (FT-10 part 2)
  var freshContainerChecked: Bool
  var freshContainerEmpty: Bool?
  var freshContainerAudioCount: Int
  var freshContainerTrackCount: Int
  var importedPlaylistReady: Bool
  var importedCheckpointReady: Bool
  var obsDeletedCleared: String?
  var obsBackupIntact: String?
  var restoreVerified: Bool
  var restorePassed: Bool?
  var restoreSummary: String?
  var overallAllPassed: Bool?
}

final class SupplementalVerificationCoordinator {
  private let layout: SandboxLayoutManager
  private let store: LibraryStore
  private let scanner: IncrementalScanner
  private let lockProbe: LockScreenAndMonitorProbe
  private let reporter: DiagnosticsReporter
  private let seeder: SyntheticFixtureSeeder
  private let buildNumberProvider: () -> String
  private let bundleIdProvider: () -> String

  private let stateURL: URL
  private let importedPlaylistURL: URL
  private let importedCheckpointURL: URL
  private let lock = NSLock()
  private var state: SupplementalSessionState

  private(set) var lastRestoreEvaluation: SupplementRestoreEvaluation?

  init(
    layout: SandboxLayoutManager,
    store: LibraryStore,
    scanner: IncrementalScanner,
    lockProbe: LockScreenAndMonitorProbe,
    reporter: DiagnosticsReporter,
    seeder: SyntheticFixtureSeeder,
    buildNumberProvider: @escaping () -> String = {
      Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    },
    bundleIdProvider: @escaping () -> String = {
      Bundle.main.bundleIdentifier ?? "io.github.scutlzh684.fideluneP1t3Iso"
    }
  ) {
    self.layout = layout
    self.store = store
    self.scanner = scanner
    self.lockProbe = lockProbe
    self.reporter = reporter
    self.seeder = seeder
    self.buildNumberProvider = buildNumberProvider
    self.bundleIdProvider = bundleIdProvider
    self.stateURL = layout.diagnosticsURL.appendingPathComponent("supplement-session.json")
    self.importedPlaylistURL = layout.diagnosticsURL.appendingPathComponent("supplement-imported-playlists.json")
    self.importedCheckpointURL = layout.diagnosticsURL.appendingPathComponent("supplement-imported-checkpoint.json")
    self.state = Self.loadState(from: stateURL) ?? Self.initialState()
  }

  private static func initialState() -> SupplementalSessionState {
    SupplementalSessionState(
      stage: "welcome",
      currentStepIndex: 0,
      totalSteps: 5,
      checks: [
        SupplementalCheckItem(id: "isolation", title: "独立容器隔离检查", status: "pending", summary: "等待开始"),
        SupplementalCheckItem(id: "external_lock", title: "外部拷入音频锁屏读取", status: "pending", summary: "等待拷入外部音频"),
        SupplementalCheckItem(id: "external_add", title: "外部新增音频自动发现", status: "pending", summary: "等待新增外部音频"),
        SupplementalCheckItem(id: "delete_restore", title: "删除重装与外部备份恢复", status: "pending", summary: "等待备份与重装验证"),
      ],
      bannerMessage: "首次打开请点击「开始补充测试」；若已完成删除并重新安装，请点击下方恢复入口。",
      bannerIsError: false,
      isolationAutoEmptyPassed: nil,
      isolationAudioCount: 0,
      isolationTrackCount: 0,
      isolationBackupExcluded: false,
      isolationNoLeakedFiles: false,
      samplesExported: false,
      obsCoexistSafe: nil,
      obsIsolatedFolderVisible: nil,
      externalInitialScanned: false,
      externalInitialCount: 0,
      externalTrack1Path: nil,
      externalTrack2Path: nil,
      externalTrack1DurationSec: nil,
      lockTestStarted: false,
      lockTestFinished: false,
      lockTestPassed: nil,
      lockTestSummary: nil,
      baselineFileCountBeforeAdd: 0,
      externalAddVerified: false,
      externalAddPassed: nil,
      externalAddSummary: nil,
      preDeleteBackupExported: false,
      preDeleteFileCount: 0,
      freshContainerChecked: false,
      freshContainerEmpty: nil,
      freshContainerAudioCount: 0,
      freshContainerTrackCount: 0,
      importedPlaylistReady: false,
      importedCheckpointReady: false,
      obsDeletedCleared: nil,
      obsBackupIntact: nil,
      restoreVerified: false,
      restorePassed: nil,
      restoreSummary: nil,
      overallAllPassed: nil
    )
  }

  private static func loadState(from url: URL) -> SupplementalSessionState? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(SupplementalSessionState.self, from: data)
  }

  private func saveStateUnlocked() {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    if let data = try? enc.encode(state) {
      try? data.write(to: stateURL, options: .atomic)
      try? layout.fileManager.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: stateURL.path
      )
    }
  }

  private func updateCheckUnlocked(id: String, status: String, summary: String) {
    if let idx = state.checks.firstIndex(where: { $0.id == id }) {
      state.checks[idx].status = status
      state.checks[idx].summary = summary
    }
  }

  func currentStatePayload() -> [String: Any] {
    lock.lock()
    let snap = state
    lock.unlock()
    guard let data = try? JSONEncoder().encode(snap),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return [:]
    }
    return obj
  }

  // MARK: - Stage 1: Container Isolation Check (FT-10 Part 1)

  func startFreshSupplementalFlow() -> [String: Any] {
    do {
      let hashes = try layout.sha256AllMusicAudioFiles()
      let counts = try store.quickReadHealthCheck()
      let excluded = layout.isMusicExcludedFromBackup()
      let leaked = layout.findLeakedInternalFilesInDocuments()
      let tracks = counts["tracks_active"] ?? 0
      let albums = counts["albums_total"] ?? 0
      let playlists = counts["playlists_count"] ?? 0
      let emptyOk = hashes.isEmpty && tracks == 0 && albums == 0 && playlists == 0 && excluded && leaked.isEmpty

      reporter.appendStorageSnapshot(layout.captureStorageSnapshot(label: "supplement_isolation_initial"))
      reporter.logEvent(caseId: "FT-10", event: "isolation_empty_container_check", payload: [
        "bundle_id": bundleIdProvider(),
        "audio_file_count": hashes.count,
        "tracks_active": tracks,
        "albums_total": albums,
        "playlists_count": playlists,
        "music_excluded_from_backup": excluded,
        "leaked_internal_files": leaked,
        "empty_isolation_ok": emptyOk,
      ])

      lock.lock()
      state.stage = "isolation"
      state.currentStepIndex = 1
      state.isolationAutoEmptyPassed = emptyOk
      state.isolationAudioCount = hashes.count
      state.isolationTrackCount = tracks
      state.isolationBackupExcluded = excluded
      state.isolationNoLeakedFiles = leaked.isEmpty
      if emptyOk {
        state.bannerMessage = "自动检查通过：当前补测应用是全新空容器，没有读取到其他应用的数据。请确认下方两项观察。"
        state.bannerIsError = false
        updateCheckUnlocked(id: "isolation", status: "waiting", summary: "空容器自动核验通过，待人工确认并存状态")
      } else {
        state.bannerMessage = "检测到当前音乐文件夹或曲库不是空的（已有 \(hashes.count) 个音频），请先确认是否干净安装。"
        state.bannerIsError = true
        updateCheckUnlocked(id: "isolation", status: "fail", summary: "初始容器非空（音频 \(hashes.count) 个）")
      }
      saveStateUnlocked()
      lock.unlock()
    } catch {
      recordStageError(checkId: "isolation", caseId: "FT-10", humanMsg: "检查独立容器状态失败", error: error)
    }
    return currentStatePayload()
  }

  /// Generates 3 synthetic WAV files ONLY inside tmp/ (NEVER inside Documents/Music/)
  /// so the tester can export them via Share Sheet into an external Files App folder
  /// and genuinely copy them into Documents/Music/ through iOS Files App.
  func prepareExternalSampleAudioFiles() throws -> [URL] {
    let dir = layout.tmpWorkURL.appendingPathComponent("external_samples", isDirectory: true)
    if layout.fileManager.fileExists(atPath: dir.path) {
      try layout.fileManager.removeItem(at: dir)
    }
    try layout.fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

    let f1 = dir.appendingPathComponent("外部测试音频1.wav")
    let f2 = dir.appendingPathComponent("外部测试音频2.wav")
    let f3 = dir.appendingPathComponent("外部新增音频3.wav")

    // 22-second WAVs guarantee Track 2 opens strictly AFTER the 15-second lock-screen window.
    try seeder.writeSyntheticWav(
      to: f1, sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 22, freqHz: 392.0,
      title: "外部测试音频 1", album: "补测外部素材", artist: "Fidelune"
    )
    try seeder.writeSyntheticWav(
      to: f2, sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 22, freqHz: 493.88,
      title: "外部测试音频 2", album: "补测外部素材", artist: "Fidelune"
    )
    try seeder.writeSyntheticWav(
      to: f3, sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 44_100 * 5, freqHz: 587.33,
      title: "外部新增音频 3", album: "补测外部素材", artist: "Fidelune"
    )

    reporter.logEvent(caseId: "FT-06", event: "external_sample_files_exported_from_tmp", payload: [
      "files": [f1.lastPathComponent, f2.lastPathComponent, f3.lastPathComponent],
      "written_to_documents_music": false,
    ])

    lock.lock()
    state.samplesExported = true
    saveStateUnlocked()
    lock.unlock()

    return [f1, f2, f3]
  }

  func cleanupExternalSampleTempFiles() {
    let dir = layout.tmpWorkURL.appendingPathComponent("external_samples", isDirectory: true)
    if layout.fileManager.fileExists(atPath: dir.path) {
      try? layout.fileManager.removeItem(at: dir)
    }
  }

  func submitIsolationObservations(coexistChoice: String, folderChoice: String) -> [String: Any] {
    reporter.recordManualObservation(
      key: "ft10_coexist_with_build2_and_build20",
      label: "原测试版与正式播放器未被覆盖、数据完好并存",
      choice: coexistChoice
    )
    reporter.recordManualObservation(
      key: "ft10_isolated_files_app_folder",
      label: "在「文件」App 看到独立的补测文件夹且 Music 为空",
      choice: folderChoice
    )

    lock.lock()
    let autoEmpty = state.isolationAutoEmptyPassed == true
    let humanOk = (coexistChoice == "pass" && folderChoice == "pass")
    let passed = autoEmpty && humanOk
    state.obsCoexistSafe = coexistChoice
    state.obsIsolatedFolderVisible = folderChoice
    updateCheckUnlocked(
      id: "isolation",
      status: passed ? "pass" : "fail",
      summary: passed ? "独立空容器与并存隔离核验通过" : "容器隔离存在异常项，已记录"
    )
    state.stage = "external_lock_screen"
    state.currentStepIndex = 2
    state.bannerMessage = "请到苹果「文件」App 把 2 首外部音频复制到本应用的 Music 文件夹，然后回来点扫描。"
    state.bannerIsError = false
    saveStateUnlocked()
    lock.unlock()

    reporter.recordCaseResult(
      caseId: "FT-10-ISOLATION",
      status: passed ? "PASS" : "FAIL",
      summary: "autoEmpty=\(autoEmpty), coexist=\(coexistChoice), isolatedFolder=\(folderChoice)",
      details: [
        "bundle_id": bundleIdProvider(),
        "auto_empty_passed": autoEmpty,
        "coexist_choice": coexistChoice,
        "isolated_folder_choice": folderChoice,
      ]
    )

    return currentStatePayload()
  }

  // MARK: - Stage 2: External Files App Copy + Lock-Screen >15s Test (FT-06)

  func scanInitialExternalFiles() -> [String: Any] {
    do {
      let scanRes = try scanner.runScan(trigger: "supplement_ft06_initial_external")
      let files = try store.fetchAllPhysicalFiles().filter { $0.status == "active" }
      let tracks = try store.fetchAllTracks(statusFilter: "active")

      guard files.count >= 2, tracks.count >= 2 else {
        lock.lock()
        state.bannerMessage = "目前只找到 \(files.count) 首音频，请先通过「文件」App 复制至少 2 首音频到本应用的 Music 文件夹。"
        state.bannerIsError = true
        saveStateUnlocked()
        lock.unlock()
        return currentStatePayload()
      }

      // Inspect real OS-assigned FileProtectionType & APFS keys WITHOUT altering any file attribute!
      var fileInspect: [[String: Any]] = []
      for f in files {
        let u = layout.musicFileURL(forRelativePath: f.relativePath)
        let rawProt = layout.inspectFileProtection(at: u)
        fileInspect.append([
          "relative_path": f.relativePath,
          "file_size_bytes": f.fileSizeBytes,
          "duration_ms": f.durationMs,
          "file_protection_raw": rawProt,
          "fs_resource_id": f.fsResourceId ?? "nil",
          "document_id": f.documentId.map(String.init) ?? "nil",
          "generation_id": f.generationId ?? "nil",
          "mtime_ns": f.mtimeNs,
        ])
      }

      // Choose the longest track as Track 1 so Track 2 opens strictly after >15s of lock screen.
      let sortedByDuration = files.sorted {
        if $0.durationMs != $1.durationMs { return $0.durationMs > $1.durationMs }
        return $0.relativePath < $1.relativePath
      }
      let t1File = sortedByDuration[0]
      let t2File = sortedByDuration[1]
      let t1Sec = Double(t1File.durationMs) / 1000.0

      if t1File.durationMs < 18_000 {
        reporter.logEvent(caseId: "FT-06", event: "external_files_too_short_for_lock_window", payload: [
          "longest_duration_ms": t1File.durationMs,
          "file_count": files.count,
        ])
        lock.lock()
        state.bannerMessage = "检测到的外部音频时长不足 18 秒（最长约 \(Int(t1Sec)) 秒），无法撑过 15 秒锁屏测试。请放入刚才导出的 22 秒测试音频后重试。"
        state.bannerIsError = true
        saveStateUnlocked()
        lock.unlock()
        return currentStatePayload()
      }

      // Create genuine user organization data (favorites + playlist) for FT-10 restore verification
      try store.clearPlaylistsAndFavorites()
      let orderedTracks = tracks.sorted { $0.titleRaw < $1.titleRaw }
      for tr in orderedTracks.prefix(2) {
        try store.setFavorite(trackId: tr.trackId, isFavorite: true)
      }
      let pid = try store.createPlaylist(name: "补测恢复歌单")
      try store.setPlaylistTracks(playlistId: pid, trackIds: orderedTracks.map(\.trackId))

      reporter.logEvent(caseId: "FT-06", event: "external_initial_scan_completed", payload: [
        "external_origin_guaranteed": true,
        "app_modified_music_file_protection": false,
        "files_added": scanRes.run.filesAdded,
        "files_total": files.count,
        "track1_path": t1File.relativePath,
        "track1_duration_ms": t1File.durationMs,
        "track2_path": t2File.relativePath,
        "track2_duration_ms": t2File.durationMs,
        "external_files_metadata": fileInspect,
      ])

      lock.lock()
      state.externalInitialScanned = true
      state.externalInitialCount = files.count
      state.externalTrack1Path = t1File.relativePath
      state.externalTrack2Path = t2File.relativePath
      state.externalTrack1DurationSec = t1Sec
      state.bannerMessage = "已识别到 \(files.count) 首外部拷入音频！现在点击下方按钮，然后立即按电源键锁屏等待约 45 秒。"
      state.bannerIsError = false
      updateCheckUnlocked(id: "external_lock", status: "waiting", summary: "已发现 \(files.count) 首外部音频，等待锁屏测试")
      saveStateUnlocked()
      lock.unlock()
    } catch {
      recordStageError(checkId: "external_lock", caseId: "FT-06", humanMsg: "扫描外部音频失败", error: error)
    }
    return currentStatePayload()
  }

  func startExternalLockScreenTest() -> [String: Any] {
    lock.lock()
    let p1 = state.externalTrack1Path
    let p2 = state.externalTrack2Path
    lock.unlock()

    guard let rel1 = p1, let rel2 = p2 else {
      lock.lock()
      state.bannerMessage = "请先扫描外部拷入的 2 首音频后再开始锁屏测试。"
      state.bannerIsError = true
      saveStateUnlocked()
      lock.unlock()
      return currentStatePayload()
    }

    let u1 = layout.musicFileURL(forRelativePath: rel1)
    let u2 = layout.musicFileURL(forRelativePath: rel2)

    do {
      let preflight = lockProbe.inspectProtectionSnapshot()
      reporter.logEvent(caseId: "FT-06", event: "external_file_protection_preflight", payload: preflight)
      _ = try lockProbe.startLockScreenTwoTrackTest(track1URL: u1, track2URL: u2, volume: 0.05)

      lock.lock()
      state.lockTestStarted = true
      state.lockTestFinished = false
      state.lockTestPassed = nil
      state.lockTestSummary = "测试进行中：请立即按电源键锁屏，静等约 45 秒后再解锁回来。"
      state.bannerMessage = "已开始播放外部拷入的第 1 首音频，请立即锁屏等待约 45 秒！"
      state.bannerIsError = false
      saveStateUnlocked()
      lock.unlock()
    } catch {
      recordStageError(checkId: "external_lock", caseId: "FT-06", humanMsg: "无法启动锁屏读取测试", error: error)
    }
    return currentStatePayload()
  }

  func checkExternalLockScreenStatus() -> [String: Any] {
    lock.lock()
    let started = state.lockTestStarted
    lock.unlock()
    guard started else { return currentStatePayload() }

    let snap = lockProbe.currentLockScreenState()
    if snap.running {
      lock.lock()
      state.lockTestSummary = "锁屏连续播放仍在进行中，请稍等片刻再点刷新，或锁屏等待满 45 秒。"
      state.bannerMessage = "音频仍在播放中，请再稍等几秒后点刷新查看结果。"
      state.bannerIsError = false
      saveStateUnlocked()
      lock.unlock()
      return currentStatePayload()
    }

    let elapsed = snap.lockElapsedAtTrack2OpenSec ?? 0.0
    let sqlOk = snap.sqliteQueryDuringLockOk == true
    let openOk = snap.track2OpenedOk == true
    let track2Done = snap.track2Completed
    let noOpenErr = (snap.track2OpenError == nil || snap.track2OpenError?.isEmpty == true)
    let lockedLongEnough = elapsed >= 15.0
    let passed = lockedLongEnough && sqlOk && openOk && track2Done && noOpenErr

    let statusCode: String
    let humanMsg: String
    let checkSummary: String
    if passed {
      statusCode = "PASS"
      humanMsg = "太棒了！锁屏超过 15 秒后，查库和读取外部拷入的新音频全部正常通过。"
      checkSummary = "外部音频锁屏超过 15 秒连续读库切歌通过"
    } else if !lockedLongEnough {
      statusCode = "INCOMPLETE_LOCK_WINDOW"
      humanMsg = "刚才锁屏时长不足 15 秒（约 \(String(format: "%.1f", elapsed)) 秒），请再点一次「开始锁屏连续读取测试」并多等一会儿。"
      checkSummary = "锁屏时间不足 15 秒，请重试"
    } else {
      statusCode = "FAIL"
      humanMsg = "锁屏超过 15 秒后读取外部音频或查库出现失败，真实结果已完整记录到报告中。"
      checkSummary = "锁屏超过 15 秒读取失败（已如实记录）"
    }

    reporter.recordCaseResult(
      caseId: "FT-06",
      status: statusCode,
      summary: "externalCopy=true, lockElapsed=\(String(format: "%.1f", elapsed))s, sqlOk=\(sqlOk), track2OpenOk=\(openOk), track2Done=\(track2Done)",
      details: [
        "external_origin_guaranteed": true,
        "app_modified_music_file_protection": false,
        "lock_elapsed_sec": elapsed,
        "locked_at": snap.lockedAt ?? "",
        "unlocked_at": snap.unlockedAt ?? "",
        "protected_data_available_at_track2_open": snap.protectedDataAvailableAtTrack2Open.map { $0 as Any } ?? NSNull(),
        "sqlite_ok": sqlOk,
        "sqlite_error": snap.sqliteQueryDuringLockError ?? "",
        "track1_path": snap.track1Path ?? "",
        "track2_path": snap.track2Path ?? "",
        "track1_protection": snap.track1FileProtection ?? "",
        "track2_protection": snap.track2FileProtection ?? "",
        "db_protection": snap.databaseFileProtection ?? "",
        "track2_open_ok": openOk,
        "track2_completed": track2Done,
        "track2_open_error": snap.track2OpenError ?? "",
        "track2_error": snap.track2Error ?? "",
      ]
    )

    lock.lock()
    state.lockTestFinished = true
    state.lockTestPassed = passed
    state.lockTestSummary = humanMsg
    state.bannerMessage = humanMsg
    state.bannerIsError = !passed
    updateCheckUnlocked(
      id: "external_lock",
      status: passed ? "pass" : (lockedLongEnough ? "fail" : "waiting"),
      summary: checkSummary
    )
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  func stopExternalLockScreenTest() -> [String: Any] {
    lockProbe.stopPlayback()
    return checkExternalLockScreenStatus()
  }

  func advanceToExternalAddStep() -> [String: Any] {
    lockProbe.stopPlayback()
    let currentFiles = (try? store.fetchAllPhysicalFiles().filter { $0.status == "active" }) ?? []
    _ = lockProbe.startDirectoryMonitors()

    lock.lock()
    state.baselineFileCountBeforeAdd = currentFiles.count
    state.stage = "external_add"
    state.currentStepIndex = 3
    state.bannerMessage = "请再次打开「文件」App，往本应用的 Music 文件夹里多复制 1 首新音频，然后回来点核验。"
    state.bannerIsError = false
    updateCheckUnlocked(id: "external_add", status: "waiting", summary: "等待外部新增音频并校验零重复解析")
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  // MARK: - Stage 3: External Newly Added File Detection (FT-07)

  func verifyExternalAddedFiles() -> [String: Any] {
    do {
      let monitorEvents = lockProbe.currentMonitorEvents().events
      lockProbe.stopDirectoryMonitors()
      let fpCount = monitorEvents.filter { $0.source == "NSFilePresenter" }.count
      let dsCount = monitorEvents.filter { $0.source == "DispatchSource" }.count

      lock.lock()
      let baselineCount = state.baselineFileCountBeforeAdd
      lock.unlock()

      let scanRes = try scanner.runScan(trigger: "supplement_ft07_external_add")
      let run = scanRes.run

      if run.filesAdded == 0 {
        // Restart monitors so user can go back and copy the new file
        _ = lockProbe.startDirectoryMonitors()
        lock.lock()
        state.bannerMessage = "还没有检测到新复制进来的音频文件，请确认已经往本应用的 Music 文件夹新增了 1 首新音频再试。"
        state.bannerIsError = true
        saveStateUnlocked()
        lock.unlock()
        return currentStatePayload()
      }

      let activeFiles = try store.fetchAllPhysicalFiles().filter { $0.status == "active" }
      let activeTracks = try store.fetchAllTracks(statusFilter: "active").sorted { $0.titleRaw < $1.titleRaw }

      // Update the test playlist so ALL external audio files (initial + added) are covered in FT-10 restore!
      let existingPlaylists = try store.fetchPlaylists()
      let playlistId: String
      if let first = existingPlaylists.first {
        playlistId = first.playlistId
      } else {
        playlistId = try store.createPlaylist(name: "补测恢复歌单")
      }
      try store.setPlaylistTracks(playlistId: playlistId, trackIds: activeTracks.map(\.trackId))

      let skippedAllExisting = run.filesSkippedUnchanged >= baselineCount
      let zeroRedundantParse = (run.metadataParseCount == run.filesAdded) &&
        (run.fileContentOpens == run.filesAdded) &&
        (run.redundantParseRatePercent == 0.0)
      let passed = (run.filesAdded >= 1) && skippedAllExisting && zeroRedundantParse && (run.errorsCount == 0)

      var allProtections: [[String: Any]] = []
      for f in activeFiles {
        let u = layout.musicFileURL(forRelativePath: f.relativePath)
        allProtections.append([
          "relative_path": f.relativePath,
          "file_size_bytes": f.fileSizeBytes,
          "file_protection_raw": layout.inspectFileProtection(at: u),
          "fs_resource_id": f.fsResourceId ?? "nil",
          "document_id": f.documentId.map(String.init) ?? "nil",
        ])
      }

      reporter.logEvent(caseId: "FT-07", event: "external_added_file_verification", payload: [
        "baseline_count_before_add": baselineCount,
        "files_added": run.filesAdded,
        "files_skipped_unchanged": run.filesSkippedUnchanged,
        "file_content_opens": run.fileContentOpens,
        "metadata_parse_count": run.metadataParseCount,
        "artwork_decode_count": run.artworkDecodeCount,
        "redundant_parse_rate_percent": run.redundantParseRatePercent,
        "stage_a_enum_ms": run.stageAEnumMs,
        "file_presenter_events": fpCount,
        "dispatch_source_events": dsCount,
        "active_files_after": allProtections,
      ])

      reporter.recordCaseResult(
        caseId: "FT-07",
        status: passed ? "PASS" : "FAIL",
        summary: "externalAdd=\(run.filesAdded), skippedUnchanged=\(run.filesSkippedUnchanged)/\(baselineCount), opens=\(run.fileContentOpens), meta=\(run.metadataParseCount), redundant=\(String(format: "%.2f%%", run.redundantParseRatePercent)), monitor(FP=\(fpCount), DS=\(dsCount))",
        details: [
          "baseline_count_before_add": baselineCount,
          "files_added": run.filesAdded,
          "files_skipped_unchanged": run.filesSkippedUnchanged,
          "file_content_opens": run.fileContentOpens,
          "metadata_parse_count": run.metadataParseCount,
          "redundant_parse_rate_percent": run.redundantParseRatePercent,
          "skipped_all_existing": skippedAllExisting,
          "zero_redundant_parse": zeroRedundantParse,
          "file_presenter_events": fpCount,
          "dispatch_source_events": dsCount,
          "active_files_count_after": activeFiles.count,
        ]
      )

      let summaryMsg = passed
        ? "已准确发现新增的 \(run.filesAdded) 首外部音频，原有 \(baselineCount) 首零重复读取！"
        : "发现新增音频时检测到多余读取或异常，详情已记录到报告中。"

      lock.lock()
      state.externalAddVerified = true
      state.externalAddPassed = passed
      state.externalAddSummary = summaryMsg
      state.preDeleteFileCount = activeFiles.count
      updateCheckUnlocked(
        id: "external_add",
        status: passed ? "pass" : "fail",
        summary: passed ? "新增 \(run.filesAdded) 首识别成功，旧文件零重复扫描" : "新增识别存在异常"
      )
      state.stage = "backup_and_delete"
      state.currentStepIndex = 4
      state.bannerMessage = summaryMsg + " 接下来请先导出外部备份，再删除并重装本补测应用。"
      state.bannerIsError = !passed
      saveStateUnlocked()
      lock.unlock()
    } catch {
      recordStageError(checkId: "external_add", caseId: "FT-07", humanMsg: "外部新增文件核验失败", error: error)
    }
    return currentStatePayload()
  }

  // MARK: - Stage 4: Pre-Delete External Backup Export (FT-10 Part 2 Prep)

  func preparePreDeleteBackupBundle() throws -> [URL] {
    let dir = layout.tmpWorkURL.appendingPathComponent("supplement_backup", isDirectory: true)
    if layout.fileManager.fileExists(atPath: dir.path) {
      try layout.fileManager.removeItem(at: dir)
    }
    try layout.fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

    // 1. Standard Music/-relative playlist & favorites export
    let orgExport = try store.buildOrganizationExport()
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let playlistData = try enc.encode(orgExport)
    let playlistStr = String(data: playlistData, encoding: .utf8) ?? ""
    if playlistStr.contains("/var/mobile") || playlistStr.contains("/Containers/Data") {
      throw LibraryStoreError.invalidExportSchema("Export unexpectedly contained absolute container path")
    }
    let playlistURL = dir.appendingPathComponent("Fidelune-补测歌单备份.json")
    try playlistData.write(to: playlistURL, options: .atomic)

    // 2. Pre-delete checkpoint containing full per-file SHA-256 baseline + pre-delete FT-06/FT-07/FT-10 records
    let fileHashes = try layout.sha256AllMusicAudioFiles()
    let counts = try store.quickReadHealthCheck()
    let digest = try store.organizationDigest()
    let rawDiag = reporter.exportCheckpointRawState()
    let casesJsonData = try JSONSerialization.data(
      withJSONObject: rawDiag.caseResults,
      options: [.sortedKeys, .withoutEscapingSlashes]
    )
    let manualJsonData = try JSONSerialization.data(
      withJSONObject: rawDiag.manualObservations,
      options: [.sortedKeys, .withoutEscapingSlashes]
    )

    let totalPlaylistItems = orgExport.playlists.reduce(0) { $0 + $1.items.count }

    lock.lock()
    let isoAuto = state.isolationAutoEmptyPassed == true
    let isoHuman = (state.obsCoexistSafe == "pass" && state.obsIsolatedFolderVisible == "pass")
    let ft06St = (rawDiag.caseResults["FT-06"]?["status"] as? String) ?? "PENDING"
    let ft07St = (rawDiag.caseResults["FT-07"]?["status"] as? String) ?? "PENDING"
    lock.unlock()

    let checkpoint = SupplementCheckpoint(
      checkpointVersion: 1,
      bundleId: bundleIdProvider(),
      buildNumber: buildNumberProvider(),
      capturedAt: ISO8601DateFormatter().string(from: Date()),
      musicFileHashes: fileHashes,
      organizationDigest: digest,
      expectedActiveTracks: counts["tracks_active"] ?? 0,
      expectedFavoritesCount: orgExport.favorites.count,
      expectedPlaylistsCount: orgExport.playlists.count,
      expectedPlaylistItemsCount: totalPlaylistItems,
      isolationAutoEmptyPassed: isoAuto,
      isolationHumanPassed: isoHuman,
      ft06Status: ft06St,
      ft07Status: ft07St,
      preDeleteCaseResultsJson: String(data: casesJsonData, encoding: .utf8) ?? "{}",
      preDeleteManualObservationsJson: String(data: manualJsonData, encoding: .utf8) ?? "{}",
      preDeleteJsonlLines: rawDiag.jsonlLines
    )

    let checkpointData = try enc.encode(checkpoint)
    let checkpointURL = dir.appendingPathComponent("Fidelune-补测恢复检查点.json")
    try checkpointData.write(to: checkpointURL, options: .atomic)

    reporter.logEvent(caseId: "FT-10", event: "pre_delete_backup_exported", payload: [
      "file_count": fileHashes.count,
      "favorites_count": orgExport.favorites.count,
      "playlists_count": orgExport.playlists.count,
      "playlist_items_count": totalPlaylistItems,
      "organization_digest": digest,
    ])

    lock.lock()
    state.preDeleteBackupExported = true
    state.preDeleteFileCount = fileHashes.count
    state.bannerMessage = "恢复包已准备好！存到外部文件夹并把 Music 里的音频也复制一份到外面后，就可以删掉本补测应用并重装。"
    state.bannerIsError = false
    updateCheckUnlocked(id: "delete_restore", status: "waiting", summary: "备份已导出，等待删除并重装本补测应用")
    saveStateUnlocked()
    lock.unlock()

    return [playlistURL, checkpointURL]
  }

  func cleanupPreDeleteBackupTempFiles() {
    let dir = layout.tmpWorkURL.appendingPathComponent("supplement_backup", isDirectory: true)
    if layout.fileManager.fileExists(atPath: dir.path) {
      try? layout.fileManager.removeItem(at: dir)
    }
  }

  // MARK: - Stage 5: Post-Reinstall Clean Container Check & Full Restore Verification (FT-10 Part 2)

  func enterReinstallRestoreMode() -> [String: Any] {
    do {
      let hashes = try layout.sha256AllMusicAudioFiles()
      let counts = try store.quickReadHealthCheck()
      let tracks = counts["tracks_active"] ?? 0
      let playlists = counts["playlists_count"] ?? 0
      let isEmptyNow = hashes.isEmpty && tracks == 0 && playlists == 0

      lock.lock()
      let alreadyChecked = state.freshContainerChecked
      if !alreadyChecked {
        state.freshContainerChecked = true
        state.freshContainerEmpty = isEmptyNow
        state.freshContainerAudioCount = hashes.count
        state.freshContainerTrackCount = tracks
      }
      let recordedEmpty = state.freshContainerEmpty == true
      state.stage = "reinstall_restore"
      state.currentStepIndex = 5
      state.importedPlaylistReady = layout.fileManager.fileExists(atPath: importedPlaylistURL.path)
      state.importedCheckpointReady = layout.fileManager.fileExists(atPath: importedCheckpointURL.path)
      if recordedEmpty {
        state.bannerMessage = "已确认重装后的新容器是完全空的！现在请把外部备份的音频复制回 Music 文件夹，再选择刚才导出的两个恢复文件。"
        state.bannerIsError = false
        updateCheckUnlocked(id: "delete_restore", status: "waiting", summary: "重装后空容器核验通过，等待放回音频与导入备份")
      } else {
        state.bannerMessage = "检测到当前容器里已经有 \(state.freshContainerAudioCount) 首音频（或未彻底删掉重装），请核对后再继续。"
        state.bannerIsError = true
        updateCheckUnlocked(id: "delete_restore", status: "fail", summary: "重装后容器非空")
      }
      saveStateUnlocked()
      lock.unlock()

      if !alreadyChecked {
        reporter.logEvent(caseId: "FT-10", event: "post_reinstall_empty_container_check", payload: [
          "bundle_id": bundleIdProvider(),
          "fresh_audio_count": hashes.count,
          "fresh_tracks_active": tracks,
          "fresh_playlists_count": playlists,
          "fresh_container_empty": isEmptyNow,
        ])
      }
    } catch {
      recordStageError(checkId: "delete_restore", caseId: "FT-10", humanMsg: "检查重装容器状态失败", error: error)
    }
    return currentStatePayload()
  }

  func importBackupFiles(_ items: [(filename: String, data: Data)]) -> [String: Any] {
    var importedPlaylist = false
    var importedCheckpoint = false
    var unrecognized: [String] = []

    let dec = JSONDecoder()
    for item in items {
      if let _ = try? dec.decode(OrganizationExportPayload.self, from: item.data) {
        try? item.data.write(to: importedPlaylistURL, options: .atomic)
        importedPlaylist = true
      } else if let _ = try? dec.decode(SupplementCheckpoint.self, from: item.data) {
        try? item.data.write(to: importedCheckpointURL, options: .atomic)
        importedCheckpoint = true
      } else {
        unrecognized.append(item.filename)
      }
    }

    lock.lock()
    let hasPl = layout.fileManager.fileExists(atPath: importedPlaylistURL.path)
    let hasCp = layout.fileManager.fileExists(atPath: importedCheckpointURL.path)
    state.importedPlaylistReady = hasPl
    state.importedCheckpointReady = hasCp

    if hasPl && hasCp {
      state.bannerMessage = "两个恢复备份文件均已导入！确认音频也已复制回 Music 文件夹后，点击下方按钮完成最终核验。"
      state.bannerIsError = false
    } else if hasPl && !hasCp {
      state.bannerMessage = "已导入歌单备份文件，请再点击按钮选择「Fidelune-补测恢复检查点.json」。"
      state.bannerIsError = false
    } else if !hasPl && hasCp {
      state.bannerMessage = "已导入进度检查点文件，请再点击按钮选择「Fidelune-补测歌单备份.json」。"
      state.bannerIsError = false
    } else if !unrecognized.isEmpty {
      state.bannerMessage = "选中的文件格式不匹配，请选择刚才导出的歌单备份和恢复检查点文件。"
      state.bannerIsError = true
    }
    saveStateUnlocked()
    lock.unlock()

    reporter.logEvent(caseId: "FT-10", event: "backup_files_imported", payload: [
      "imported_playlist_now": importedPlaylist,
      "imported_checkpoint_now": importedCheckpoint,
      "playlist_ready": hasPl,
      "checkpoint_ready": hasCp,
      "unrecognized_count": unrecognized.count,
    ])

    return currentStatePayload()
  }

  func verifyPostReinstallRestore(
    deletedClearedChoice: String,
    backupIntactChoice: String
  ) -> [String: Any] {
    guard let plData = try? Data(contentsOf: importedPlaylistURL),
          let cpData = try? Data(contentsOf: importedCheckpointURL),
          let playlistPayload = try? JSONDecoder().decode(OrganizationExportPayload.self, from: plData),
          let checkpoint = try? JSONDecoder().decode(SupplementCheckpoint.self, from: cpData) else {
      lock.lock()
      state.bannerMessage = "请先选齐「歌单备份」和「恢复检查点」两个文件后再执行恢复核验。"
      state.bannerIsError = true
      saveStateUnlocked()
      lock.unlock()
      return currentStatePayload()
    }

    do {
      reporter.recordManualObservation(
        key: "ft10_delete_cleared_container",
        label: "删除补测 App 后「文件」App 内原容器目录已清空",
        choice: deletedClearedChoice
      )
      reporter.recordManualObservation(
        key: "ft10_external_backup_survived_delete",
        label: "删除补测 App 后容器外保存的音乐和备份文件完好无损",
        choice: backupIntactChoice
      )

      // 1. Scan restored Music directory
      _ = try scanner.runScan(trigger: "supplement_ft10_post_reinstall_scan")
      let restoredHashes = try layout.sha256AllMusicAudioFiles()

      // 2. Strict per-file SHA-256 diff against pre-delete checkpoint
      let beforeHashes = checkpoint.musicFileHashes
      var modified: [UpgradeModifiedFile] = []
      var rawRemoved: [String] = []
      var rawAdded: [String] = []

      for path in beforeHashes.keys.sorted() {
        let oldHash = beforeHashes[path]!
        if let newHash = restoredHashes[path] {
          if newHash != oldHash {
            modified.append(UpgradeModifiedFile(relativePath: path, beforeSha256: oldHash, afterSha256: newHash))
          }
        } else {
          rawRemoved.append(path)
        }
      }
      for path in restoredHashes.keys.sorted() where beforeHashes[path] == nil {
        rawAdded.append(path)
      }

      var addedByHash: [String: [String]] = [:]
      for p in rawAdded {
        if let h = restoredHashes[p] {
          addedByHash[h, default: []].append(p)
        }
      }
      var renamed: [UpgradeRenamedFile] = []
      var remainingRemoved: [String] = []
      var matchedAdded: Set<String> = []
      for oldPath in rawRemoved {
        if let h = beforeHashes[oldPath],
           var candidates = addedByHash[h],
           !candidates.isEmpty {
          let newPath = candidates.removeFirst()
          addedByHash[h] = candidates
          matchedAdded.insert(newPath)
          renamed.append(UpgradeRenamedFile(oldPath: oldPath, newPath: newPath, sha256: h))
        } else {
          remainingRemoved.append(oldPath)
        }
      }
      let remainingAdded = rawAdded.filter { !matchedAdded.contains($0) }
      let audioExactMatch = !beforeHashes.isEmpty && (restoredHashes == beforeHashes)

      // 3. Restore playlists & favorites strictly from playlists_export.json
      try store.clearPlaylistsAndFavorites()
      let restoreRes = try store.restoreOrganizationExport(playlistPayload)
      let orgRestoredExact =
        (restoreRes.favoritesMatched == checkpoint.expectedFavoritesCount) &&
        (restoreRes.favoritesUnmatched == 0) &&
        (restoreRes.playlistItemsMatched == checkpoint.expectedPlaylistItemsCount) &&
        (restoreRes.playlistItemsUnmatched == 0) &&
        (restoreRes.playlistsRestored == checkpoint.expectedPlaylistsCount)

      lock.lock()
      let freshEmptyOk = state.freshContainerEmpty == true
      lock.unlock()
      let isolationOk = checkpoint.isolationAutoEmptyPassed && checkpoint.isolationHumanPassed
      let deleteManualOk = (deletedClearedChoice == "pass" && backupIntactChoice == "pass")

      var categories: [String] = []
      if !isolationOk { categories.append("isolation_failed") }
      if !freshEmptyOk { categories.append("fresh_container_not_empty") }
      if !deleteManualOk { categories.append("delete_manual_observation_failed") }
      if !remainingAdded.isEmpty { categories.append("audio_files_added") }
      if !remainingRemoved.isEmpty { categories.append("audio_files_missing") }
      if !renamed.isEmpty { categories.append("audio_paths_changed") }
      if !modified.isEmpty { categories.append("audio_content_changed") }
      if !orgRestoredExact { categories.append("organization_restore_mismatch") }

      let ft10Passed = isolationOk && freshEmptyOk && deleteManualOk && audioExactMatch && orgRestoredExact

      let eval = SupplementRestoreEvaluation(
        passed: ft10Passed,
        isolationPassed: isolationOk,
        freshContainerEmptyAfterDelete: freshEmptyOk,
        deleteManualChecksPassed: deleteManualOk,
        audioFileCountBefore: beforeHashes.count,
        audioFileCountAfter: restoredHashes.count,
        audioExactMatch: audioExactMatch,
        addedPaths: remainingAdded,
        removedPaths: remainingRemoved,
        renamedFiles: renamed,
        modifiedFiles: modified,
        favoritesMatched: restoreRes.favoritesMatched,
        favoritesExpected: checkpoint.expectedFavoritesCount,
        favoritesUnmatched: restoreRes.favoritesUnmatched,
        playlistItemsMatched: restoreRes.playlistItemsMatched,
        playlistItemsExpected: checkpoint.expectedPlaylistItemsCount,
        playlistItemsUnmatched: restoreRes.playlistItemsUnmatched,
        playlistsRestored: restoreRes.playlistsRestored,
        playlistsExpected: checkpoint.expectedPlaylistsCount,
        organizationRestoredExact: orgRestoredExact,
        failureCategories: categories
      )

      // 4. Merge pre-delete checkpoint records (FT-06, FT-07, FT-10-ISOLATION, manual observations, JSONL)
      let preCases = (try? JSONSerialization.jsonObject(with: Data(checkpoint.preDeleteCaseResultsJson.utf8)) as? [String: [String: Any]]) ?? [:]
      let preManual = (try? JSONSerialization.jsonObject(with: Data(checkpoint.preDeleteManualObservationsJson.utf8)) as? [String: [String: Any]]) ?? [:]
      reporter.mergeImportedCheckpointState(
        caseResults: preCases,
        manualObservations: preManual,
        preDeleteJsonlLines: checkpoint.preDeleteJsonlLines
      )

      reporter.recordCaseResult(
        caseId: "FT-10",
        status: ft10Passed ? "PASS" : "FAIL",
        summary: "isolation=\(isolationOk), freshEmpty=\(freshEmptyOk), audioExact=\(audioExactMatch) (\(restoredHashes.count)/\(beforeHashes.count)), fav=\(restoreRes.favoritesMatched)/\(checkpoint.expectedFavoritesCount), plItems=\(restoreRes.playlistItemsMatched)/\(checkpoint.expectedPlaylistItemsCount), categories=\(categories.joined(separator: ","))",
        details: [
          "isolation_passed": isolationOk,
          "fresh_container_empty_after_delete": freshEmptyOk,
          "delete_manual_cleared": deletedClearedChoice,
          "delete_manual_backup_intact": backupIntactChoice,
          "audio_file_count_before": beforeHashes.count,
          "audio_file_count_after": restoredHashes.count,
          "audio_exact_match": audioExactMatch,
          "added_paths": remainingAdded,
          "removed_paths": remainingRemoved,
          "renamed_paths": renamed.map { ["old_path": $0.oldPath, "new_path": $0.newPath, "sha256": $0.sha256] },
          "modified_paths": modified.map { ["relative_path": $0.relativePath, "before_sha256": $0.beforeSha256, "after_sha256": $0.afterSha256] },
          "favorites_matched": restoreRes.favoritesMatched,
          "favorites_expected": checkpoint.expectedFavoritesCount,
          "favorites_unmatched": restoreRes.favoritesUnmatched,
          "playlist_items_matched": restoreRes.playlistItemsMatched,
          "playlist_items_expected": checkpoint.expectedPlaylistItemsCount,
          "playlist_items_unmatched": restoreRes.playlistItemsUnmatched,
          "playlists_restored": restoreRes.playlistsRestored,
          "playlists_expected": checkpoint.expectedPlaylistsCount,
          "organization_restored_exact": orgRestoredExact,
          "failure_categories": categories,
        ]
      )

      let summaryMsg: String
      if ft10Passed {
        summaryMsg = "恢复核验 100% 通过！放回的 \(restoredHashes.count) 首音乐与全部歌单收藏均和删除前完全一致。"
      } else {
        var reasons: [String] = []
        if !freshEmptyOk { reasons.append("重装前容器未彻底清空") }
        if !audioExactMatch { reasons.append("放回的音乐文件与删除前不一致") }
        if !orgRestoredExact { reasons.append("歌单或收藏恢复存在未匹配项") }
        if !isolationOk { reasons.append("独立容器隔离检查未通过") }
        if !deleteManualOk { reasons.append("删除观察项存在异常") }
        summaryMsg = "恢复核验发现异常：\(reasons.joined(separator: "、"))，详情已记录到报告中。"
      }

      let allOk = ft10Passed && (checkpoint.ft06Status == "PASS") && (checkpoint.ft07Status == "PASS")

      lock.lock()
      lastRestoreEvaluation = eval
      state.obsDeletedCleared = deletedClearedChoice
      state.obsBackupIntact = backupIntactChoice
      state.restoreVerified = true
      state.restorePassed = ft10Passed
      state.restoreSummary = summaryMsg
      state.overallAllPassed = allOk
      updateCheckUnlocked(
        id: "isolation",
        status: isolationOk ? "pass" : "fail",
        summary: isolationOk ? "独立容器隔离核验通过" : "独立容器隔离未通过"
      )
      updateCheckUnlocked(
        id: "external_lock",
        status: checkpoint.ft06Status == "PASS" ? "pass" : "fail",
        summary: checkpoint.ft06Status == "PASS" ? "外部音频锁屏超过 15 秒通过" : "外部音频锁屏读取未通过"
      )
      updateCheckUnlocked(
        id: "external_add",
        status: checkpoint.ft07Status == "PASS" ? "pass" : "fail",
        summary: checkpoint.ft07Status == "PASS" ? "外部新增音频零重复解析通过" : "外部新增音频检测未通过"
      )
      updateCheckUnlocked(
        id: "delete_restore",
        status: ft10Passed ? "pass" : "fail",
        summary: ft10Passed ? "删装清空与外部恢复 100% 一致" : "恢复核验未通过"
      )
      state.stage = "complete"
      state.currentStepIndex = 5
      state.bannerMessage = allOk
        ? "全部补充测试已顺利完成！请点击下方按钮一键导出完整验收报告。"
        : "补充测试流程已结束，但存在未通过项，请导出完整报告查看详情。"
      state.bannerIsError = !allOk
      saveStateUnlocked()
      lock.unlock()
    } catch {
      recordStageError(checkId: "delete_restore", caseId: "FT-10", humanMsg: "恢复完整性核验遇到异常", error: error)
    }

    return currentStatePayload()
  }

  func resetSupplementalSession() -> [String: Any] {
    lockProbe.stopPlayback()
    lockProbe.stopDirectoryMonitors()
    try? store.resetAllDataForFreshSession()
    try? layout.fileManager.removeItem(at: importedPlaylistURL)
    try? layout.fileManager.removeItem(at: importedCheckpointURL)
    cleanupExternalSampleTempFiles()
    cleanupPreDeleteBackupTempFiles()
    reporter.resetAll()
    lock.lock()
    lastRestoreEvaluation = nil
    state = Self.initialState()
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  private func recordStageError(checkId: String, caseId: String, humanMsg: String, error: Error) {
    reporter.recordCaseResult(
      caseId: caseId,
      status: "FAIL",
      summary: "\(humanMsg): \(error.localizedDescription)",
      details: ["error": error.localizedDescription]
    )
    lock.lock()
    state.bannerMessage = "\(humanMsg)，已记录到报告中。"
    state.bannerIsError = true
    updateCheckUnlocked(id: checkId, status: "fail", summary: humanMsg)
    saveStateUnlocked()
    lock.unlock()
  }
}

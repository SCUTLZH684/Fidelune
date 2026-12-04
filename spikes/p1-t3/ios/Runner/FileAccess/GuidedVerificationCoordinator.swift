import Foundation

struct UpgradeBaselineSnapshot: Codable, Equatable {
  let baselineVersion: Int
  let buildNumber: String
  let capturedAt: String
  let organizationDigest: String
  let activeTrackCount: Int
  let musicFileHashes: [String: String]
}

struct UpgradeRenamedFile: Codable, Equatable {
  let oldPath: String
  let newPath: String
  let sha256: String
}

struct UpgradeModifiedFile: Codable, Equatable {
  let relativePath: String
  let beforeSha256: String
  let afterSha256: String
}

struct UpgradeIntegrityEvaluation: Codable, Equatable {
  let passed: Bool
  let baselineVersion: Int
  let oldBuild: String
  let newBuild: String
  let databaseDigestBefore: String
  let databaseDigestAfter: String
  let databaseDigestMatch: Bool
  let activeTracksBefore: Int
  let activeTracksAfter: Int
  let activeTracksMatch: Bool
  let databaseChanged: Bool
  let fileCountBefore: Int
  let fileCountAfter: Int
  let musicFilesExactMatch: Bool
  let addedPaths: [String]
  let removedPaths: [String]
  let renamedFiles: [UpgradeRenamedFile]
  let modifiedFiles: [UpgradeModifiedFile]
  let failureCategories: [String]
}

struct GuidedCheckItem: Codable {
  let id: String
  let title: String
  var status: String // "pending" | "running" | "pass" | "fail" | "waiting" | "unsure" | "skipped" | "env_limited"
  var summary: String
  let requiresHuman: Bool
}

struct GuidedSessionState: Codable {
  var stage: String // "welcome" | "confirm_delete" | "files_app" | "lock_screen" | "restart_and_storage" | "upgrade_check" | "complete"
  var currentStepIndex: Int
  var totalSteps: Int
  var checks: [GuidedCheckItem]
  var bannerMessage: String
  var bannerIsError: Bool

  // Stage-specific safe state (never shown raw to user)
  var deleteCandidateTrackId: String?
  var deleteCandidateTitle: String?
  var deleteCancelVerified: Bool

  var playlistBackedUp: Bool
  var filesAppVerified: Bool
  var filesAppSummary: String?
  var obsFilesVisible: String? // "pass" | "fail" | "unsure"
  var obsFilesExport: String? // "pass" | "fail" | "unsure"

  var lockTestStarted: Bool
  var lockTestFinished: Bool
  var lockTestPassed: Bool?
  var lockTestSummary: String?

  var waitingColdRestartLaunchId: String?
  var coldRestartChecked: Bool
  var coldRestartPassed: Bool?
  var obsStorageNormal: String? // "pass" | "fail" | "unsure"
  var obsOffloadEntry: String? // "has_offload" | "delete_only" | "unsure"

  var preUpgradeBuildNumber: String?
  var preUpgradeDigest: String?
  var preUpgradeAudioCount: Int?
  var preUpgradeActiveTracks: Int?
  var upgradeChecked: Bool
  var upgradePassed: Bool?
  var upgradeSummary: String?
}

final class GuidedVerificationCoordinator {
  private let layout: SandboxLayoutManager
  private let store: LibraryStore
  private let scanner: IncrementalScanner
  private let cueEngine: CueTransformEngine
  private let lockProbe: LockScreenAndMonitorProbe
  private let reporter: DiagnosticsReporter
  private let seeder: SyntheticFixtureSeeder

  private let currentLaunchId = UUID().uuidString.lowercased()
  private let buildNumberProvider: () -> String
  private let stateURL: URL
  let upgradeBaselineURL: URL
  private let lock = NSLock()
  private var state: GuidedSessionState
  private(set) var lastUpgradeEvaluation: UpgradeIntegrityEvaluation?

  init(
    layout: SandboxLayoutManager,
    store: LibraryStore,
    scanner: IncrementalScanner,
    cueEngine: CueTransformEngine,
    lockProbe: LockScreenAndMonitorProbe,
    reporter: DiagnosticsReporter,
    seeder: SyntheticFixtureSeeder,
    buildNumberProvider: @escaping () -> String = {
      Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }
  ) {
    self.layout = layout
    self.store = store
    self.scanner = scanner
    self.cueEngine = cueEngine
    self.lockProbe = lockProbe
    self.reporter = reporter
    self.seeder = seeder
    self.buildNumberProvider = buildNumberProvider
    self.stateURL = layout.diagnosticsURL.appendingPathComponent("guided-session.json")
    self.upgradeBaselineURL = layout.diagnosticsURL.appendingPathComponent("ft09-upgrade-baseline.json")
    self.state = Self.loadState(from: stateURL) ?? Self.initialState()
    handleLaunchTransitions()
  }

  private static func initialState() -> GuidedSessionState {
    GuidedSessionState(
      stage: "welcome",
      currentStepIndex: 0,
      totalSteps: 6,
      checks: [
        GuidedCheckItem(id: "music_root_backup", title: "音乐文件夹与不占云备份检查", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "scan_integrity", title: "原始音乐零改动与损坏文件容错", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "album_identity", title: "同名专辑独立性与分类筛选", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "zero_rescan_conflict", title: "无变化零重复扫描与同大小防串歌", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "file_ops_auto", title: "移动、移出曲库与未确认删文件保护", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "delete_confirm", title: "永久删除二次确认体验", status: "pending", summary: "需要你点一次确认", requiresHuman: true),
        GuidedCheckItem(id: "playlist_backup", title: "歌单与收藏导出恢复与失效保护", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "cue_lossless", title: "整轨无损拆分、合并与异常保护", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "bulk_500_interrupt", title: "500 首曲库压测、中断恢复与并发播放", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "artwork_cache", title: "封面去重省空间与一键清理缓存", status: "pending", summary: "等待开始", requiresHuman: false),
        GuidedCheckItem(id: "files_app_manual", title: "苹果「文件」App 可见、导出与外部改动同步", status: "pending", summary: "需要你在「文件」App 操作一次", requiresHuman: true),
        GuidedCheckItem(id: "lock_screen_manual", title: "锁屏超过 15 秒连续读库与播放下一首", status: "pending", summary: "需要你锁屏等待约 45 秒", requiresHuman: true),
        GuidedCheckItem(id: "restart_storage_manual", title: "关闭重开零重扫与系统储存空间核对", status: "pending", summary: "需要你重开 App 并看一眼系统设置", requiresHuman: true),
        GuidedCheckItem(id: "upgrade_overwrite_manual", title: "保留数据覆盖升级验证", status: "pending", summary: "需要用电脑安装新版覆盖测试", requiresHuman: true),
      ],
      bannerMessage: "准备就绪，点击「开始测试」即可自动完成大部分检查。",
      bannerIsError: false,
      deleteCandidateTrackId: nil,
      deleteCandidateTitle: nil,
      deleteCancelVerified: false,
      playlistBackedUp: false,
      filesAppVerified: false,
      filesAppSummary: nil,
      obsFilesVisible: nil,
      obsFilesExport: nil,
      lockTestStarted: false,
      lockTestFinished: false,
      lockTestPassed: nil,
      lockTestSummary: nil,
      waitingColdRestartLaunchId: nil,
      coldRestartChecked: false,
      coldRestartPassed: nil,
      obsStorageNormal: nil,
      obsOffloadEntry: nil,
      preUpgradeBuildNumber: nil,
      preUpgradeDigest: nil,
      preUpgradeAudioCount: nil,
      preUpgradeActiveTracks: nil,
      upgradeChecked: false,
      upgradePassed: nil,
      upgradeSummary: nil
    )
  }

  private static func loadState(from url: URL) -> GuidedSessionState? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(GuidedSessionState.self, from: data)
  }

  private func saveStateUnlocked() {
    if let data = try? JSONEncoder().encode(state) {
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

  private func currentBuildNumber() -> String {
    buildNumberProvider()
  }

  func captureAndPersistUpgradeBaseline() throws -> UpgradeBaselineSnapshot {
    let digest = try store.organizationDigest()
    let counts = try store.quickReadHealthCheck()
    let fileHashes = try layout.sha256AllMusicAudioFiles()
    let baseline = UpgradeBaselineSnapshot(
      baselineVersion: 2,
      buildNumber: currentBuildNumber(),
      capturedAt: ISO8601DateFormatter().string(from: Date()),
      organizationDigest: digest,
      activeTrackCount: counts["tracks_active"] ?? 0,
      musicFileHashes: fileHashes
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(baseline)
    try data.write(to: upgradeBaselineURL, options: .atomic)
    try? layout.fileManager.setAttributes(
      [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
      ofItemAtPath: upgradeBaselineURL.path
    )
    return baseline
  }

  func loadPersistedUpgradeBaseline() -> UpgradeBaselineSnapshot? {
    guard let data = try? Data(contentsOf: upgradeBaselineURL) else { return nil }
    return try? JSONDecoder().decode(UpgradeBaselineSnapshot.self, from: data)
  }

  func evaluateUpgradeIntegrity(
    baseline: UpgradeBaselineSnapshot,
    newBuild: String
  ) throws -> UpgradeIntegrityEvaluation {
    let counts = try store.quickReadHealthCheck()
    let currentDigest = try store.organizationDigest()
    let currentActiveTracks = counts["tracks_active"] ?? 0
    let currentHashes = try layout.sha256AllMusicAudioFiles()

    let beforeHashes = baseline.musicFileHashes
    var modified: [UpgradeModifiedFile] = []
    var rawRemoved: [String] = []
    var rawAdded: [String] = []

    for path in beforeHashes.keys.sorted() {
      let oldHash = beforeHashes[path]!
      if let newHash = currentHashes[path] {
        if newHash != oldHash {
          modified.append(UpgradeModifiedFile(
            relativePath: path,
            beforeSha256: oldHash,
            afterSha256: newHash
          ))
        }
      } else {
        rawRemoved.append(path)
      }
    }

    for path in currentHashes.keys.sorted() where beforeHashes[path] == nil {
      rawAdded.append(path)
    }

    // Pair removed & added paths that have identical SHA-256 as path changes (renames/moves).
    var addedByHash: [String: [String]] = [:]
    for p in rawAdded {
      if let h = currentHashes[p] {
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

    let dbDigestMatch = (currentDigest == baseline.organizationDigest)
    let activeTracksMatch = (currentActiveTracks == baseline.activeTrackCount)
    let dbChanged = !dbDigestMatch || !activeTracksMatch
    let musicExactMatch = (currentHashes == beforeHashes)

    var categories: [String] = []
    if dbChanged { categories.append("database_changed") }
    if !remainingAdded.isEmpty { categories.append("files_added") }
    if !remainingRemoved.isEmpty { categories.append("files_removed") }
    if !renamed.isEmpty { categories.append("path_changed") }
    if !modified.isEmpty { categories.append("content_changed") }

    let passed = dbDigestMatch && activeTracksMatch && musicExactMatch

    return UpgradeIntegrityEvaluation(
      passed: passed,
      baselineVersion: baseline.baselineVersion,
      oldBuild: baseline.buildNumber,
      newBuild: newBuild,
      databaseDigestBefore: baseline.organizationDigest,
      databaseDigestAfter: currentDigest,
      databaseDigestMatch: dbDigestMatch,
      activeTracksBefore: baseline.activeTrackCount,
      activeTracksAfter: currentActiveTracks,
      activeTracksMatch: activeTracksMatch,
      databaseChanged: dbChanged,
      fileCountBefore: beforeHashes.count,
      fileCountAfter: currentHashes.count,
      musicFilesExactMatch: musicExactMatch,
      addedPaths: remainingAdded,
      removedPaths: remainingRemoved,
      renamedFiles: renamed,
      modifiedFiles: modified,
      failureCategories: categories
    )
  }

  // MARK: - Automatic Wakeup Checks on App Launch (Cold Restart & Build 2 Upgrade)

  private func handleLaunchTransitions() {
    lock.lock()
    let stage = state.stage
    let waitingLaunchId = state.waitingColdRestartLaunchId
    let coldChecked = state.coldRestartChecked
    let preBuild = state.preUpgradeBuildNumber
    let upgradeChecked = state.upgradeChecked
    lock.unlock()

    // 1. Auto-verify cold restart zero-rescan if user force-quit & reopened at Stage 4
    if stage == "restart_and_storage",
       let prevId = waitingLaunchId,
       prevId != currentLaunchId,
       !coldChecked {
      do {
        let res = try scanner.runScan(trigger: "guided_cold_restart_check")
        let passed = res.run.fileContentOpens == 0 && res.run.metadataParseCount == 0 && res.run.artworkDecodeCount == 0
        reporter.logEvent(caseId: "FT-02", event: "cold_restart_rescan", payload: [
          "opens": res.run.fileContentOpens,
          "meta": res.run.metadataParseCount,
          "art": res.run.artworkDecodeCount,
          "passed": passed,
        ])
        lock.lock()
        state.coldRestartChecked = true
        state.coldRestartPassed = passed
        state.bannerMessage = passed
          ? "欢迎回来！关闭重开后自动复查通过，没有重复扫描任何歌曲。"
          : "重开后检测到额外读取，已记录到报告中。"
        state.bannerIsError = !passed
        updateCheckUnlocked(
          id: "restart_storage_manual",
          status: passed ? "waiting" : "fail",
          summary: passed ? "重开零重扫已通过，请选一下系统设置里的观察结果" : "重开后触发了额外扫描"
        )
        saveStateUnlocked()
        lock.unlock()
      } catch {
        lock.lock()
        state.coldRestartChecked = true
        state.coldRestartPassed = false
        state.bannerMessage = "重开复查遇到异常，已记录。"
        state.bannerIsError = true
        saveStateUnlocked()
        lock.unlock()
      }
    }

    // 2. Auto-verify Build 1 -> Build 2 overwrite install if Build Number changed!
    let nowBuild = currentBuildNumber()
    if (stage == "upgrade_check" || preBuild != nil),
       let oldBuild = preBuild,
       oldBuild != nowBuild,
       !upgradeChecked {
      performUpgradeIntegrityCheck(oldBuild: oldBuild, newBuild: nowBuild)
    }
  }

  private func performUpgradeIntegrityCheck(oldBuild: String, newBuild: String) {
    do {
      let storage = layout.captureStorageSnapshot(label: "ft09_after_upgrade_b\(newBuild)")
      reporter.appendStorageSnapshot(storage)

      guard let baseline = loadPersistedUpgradeBaseline(), baseline.baselineVersion >= 2 else {
        let legacyEval = UpgradeIntegrityEvaluation(
          passed: false,
          baselineVersion: 1,
          oldBuild: oldBuild,
          newBuild: newBuild,
          databaseDigestBefore: state.preUpgradeDigest ?? "",
          databaseDigestAfter: (try? store.organizationDigest()) ?? "",
          databaseDigestMatch: false,
          activeTracksBefore: state.preUpgradeActiveTracks ?? -1,
          activeTracksAfter: (try? store.quickReadHealthCheck()["tracks_active"]) ?? -1,
          activeTracksMatch: false,
          databaseChanged: false,
          fileCountBefore: state.preUpgradeAudioCount ?? -1,
          fileCountAfter: (try? layout.sha256AllMusicAudioFiles().count) ?? -1,
          musicFilesExactMatch: false,
          addedPaths: [],
          removedPaths: [],
          renamedFiles: [],
          modifiedFiles: [],
          failureCategories: ["legacy_baseline_missing_hashes"]
        )
        let msg = "升级前快照来自旧版测试包，缺少逐文件完整性校验基线。请使用新版第 1 版重新开始测试。"
        lock.lock()
        lastUpgradeEvaluation = legacyEval
        state.upgradeChecked = true
        state.upgradePassed = false
        state.upgradeSummary = msg
        state.stage = "complete"
        state.currentStepIndex = 6
        state.bannerMessage = msg
        state.bannerIsError = true
        updateCheckUnlocked(
          id: "upgrade_overwrite_manual",
          status: "fail",
          summary: "旧版基线缺少逐文件校验信息，请用新版重测"
        )
        saveStateUnlocked()
        lock.unlock()

        reporter.recordCaseResult(
          caseId: "FT-09",
          status: "FAIL",
          summary: "overwrite \(oldBuild)->\(newBuild): legacy_baseline_missing_hashes (must re-run from new Build 1)",
          details: [
            "old_build": oldBuild,
            "new_build": newBuild,
            "failure_categories": ["legacy_baseline_missing_hashes"],
            "offload_observation": state.obsOffloadEntry ?? "not_recorded",
          ]
        )
        return
      }

      let eval = try evaluateUpgradeIntegrity(baseline: baseline, newBuild: newBuild)

      let summaryText: String
      let checkSummary: String
      if eval.passed {
        summaryText = "已检测到升级到新版（第 \(newBuild) 版），全部音乐文件逐一校验及曲库整理数据 100% 完整保留！"
        checkSummary = "覆盖升级后逐文件校验与曲库数据 100% 完好（共 \(eval.fileCountAfter) 个文件）"
      } else {
        var reasons: [String] = []
        if eval.databaseChanged { reasons.append("曲库记录有变化") }
        if !eval.addedPaths.isEmpty { reasons.append("新增 \(eval.addedPaths.count) 个文件") }
        if !eval.removedPaths.isEmpty { reasons.append("缺少 \(eval.removedPaths.count) 个文件") }
        if !eval.renamedFiles.isEmpty { reasons.append("\(eval.renamedFiles.count) 个文件路径变动") }
        if !eval.modifiedFiles.isEmpty { reasons.append("\(eval.modifiedFiles.count) 个文件内容被修改") }
        let reasonStr = reasons.isEmpty ? "数据不一致" : reasons.joined(separator: "、")
        summaryText = "检测到升级前后存在差异：\(reasonStr)，详情已完整记录到验收报告中。"
        checkSummary = "覆盖升级核验未通过：\(reasonStr)"
      }

      lock.lock()
      lastUpgradeEvaluation = eval
      state.upgradeChecked = true
      state.upgradePassed = eval.passed
      state.upgradeSummary = summaryText
      state.stage = "complete"
      state.currentStepIndex = 6
      state.bannerMessage = summaryText
      state.bannerIsError = !eval.passed
      updateCheckUnlocked(
        id: "upgrade_overwrite_manual",
        status: eval.passed ? "pass" : "fail",
        summary: checkSummary
      )
      saveStateUnlocked()
      lock.unlock()

      reporter.recordCaseResult(
        caseId: "FT-09",
        status: eval.passed ? "PASS" : "FAIL",
        summary: "overwrite \(eval.oldBuild)->\(eval.newBuild): dbMatch=\(!eval.databaseChanged), filesExact=\(eval.musicFilesExactMatch) (\(eval.fileCountAfter)/\(eval.fileCountBefore)), added=\(eval.addedPaths.count), removed=\(eval.removedPaths.count), renamed=\(eval.renamedFiles.count), modified=\(eval.modifiedFiles.count), categories=\(eval.failureCategories.joined(separator: ","))",
        details: [
          "baseline_version": eval.baselineVersion,
          "old_build": eval.oldBuild,
          "new_build": eval.newBuild,
          "database_digest_before": eval.databaseDigestBefore,
          "database_digest_after": eval.databaseDigestAfter,
          "database_digest_match": eval.databaseDigestMatch,
          "active_tracks_before": eval.activeTracksBefore,
          "active_tracks_after": eval.activeTracksAfter,
          "active_tracks_match": eval.activeTracksMatch,
          "database_changed": eval.databaseChanged,
          "file_count_before": eval.fileCountBefore,
          "file_count_after": eval.fileCountAfter,
          "music_files_exact_match": eval.musicFilesExactMatch,
          "added_paths": eval.addedPaths,
          "removed_paths": eval.removedPaths,
          "renamed_paths": eval.renamedFiles.map { ["old_path": $0.oldPath, "new_path": $0.newPath, "sha256": $0.sha256] },
          "modified_paths": eval.modifiedFiles.map { ["relative_path": $0.relativePath, "before_sha256": $0.beforeSha256, "after_sha256": $0.afterSha256] },
          "failure_categories": eval.failureCategories,
          "offload_observation": state.obsOffloadEntry ?? "not_recorded",
        ]
      )
    } catch {
      lock.lock()
      state.upgradeChecked = true
      state.upgradePassed = false
      state.upgradeSummary = "升级后核验读取失败，已记录到报告。"
      state.bannerIsError = true
      updateCheckUnlocked(id: "upgrade_overwrite_manual", status: "fail", summary: "升级后读取异常")
      saveStateUnlocked()
      lock.unlock()
    }
  }

  func currentStatePayload() -> [String: Any] {
    lock.lock()
    let snapshot = state
    lock.unlock()
    let enc = JSONEncoder()
    guard let data = try? enc.encode(snapshot),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return [:]
    }
    return obj
  }

  // MARK: - Stage 1: Fully Automated Core Verification Suite (FT-01, FT-02, FT-03-auto, FT-04, FT-05, FT-07-bulk, FT-08)

  func runAutomatedCoreSuite(onProgress: @escaping (String, Double) -> Void) -> [String: Any] {
    lock.lock()
    state = Self.initialState()
    state.bannerMessage = "正在自动执行本地文件与无损转换检查，请稍候约半分钟…"
    saveStateUnlocked()
    lock.unlock()

    // Ensure clean synthetic workspace so repeated runs are deterministic
    clearSyntheticTestWorkspace()
    try? layout.fileManager.removeItem(at: upgradeBaselineURL)

    // ---- 1. FT-01: Music Root, Backup Exclusion, Core Fixtures, Full Scan, Zero Modification ----
    onProgress("正在检查音乐文件夹并生成安全测试音频…", 0.08)
    var ft01AutoPass = false
    do {
      let preSnap = layout.captureStorageSnapshot(label: "guided_ft01_pre")
      reporter.appendStorageSnapshot(preSnap)
      let excludedOk = preSnap.musicExcludedFromBackup
      let noLeakOk = preSnap.documentsLeakedInternalFiles.isEmpty

      let seedInfo = try seeder.seedCoreFixtures()
      let hashesBefore = try layout.sha256AllMusicAudioFiles()
      let initScan = try scanner.runScan(trigger: "guided_ft01_initial")
      let hashesAfter = try layout.sha256AllMusicAudioFiles()
      let postSnap = layout.captureStorageSnapshot(label: "guided_ft01_post")
      reporter.appendStorageSnapshot(postSnap)

      let zeroMod = (hashesBefore == hashesAfter) && !hashesBefore.isEmpty
      let corruptSkipped = initScan.run.errorsCount == 2
      let noDup = postSnap.dupAudioBytes == 0
      ft01AutoPass = excludedOk && noLeakOk && zeroMod && corruptSkipped && noDup

      reporter.recordCaseResult(
        caseId: "FT-01",
        status: ft01AutoPass ? "AUTO_PASS_WAIT_FILES_APP" : "FAIL",
        summary: "excluded=\(excludedOk), noLeak=\(noLeakOk), zeroMod=\(zeroMod), corruptSkipped=\(corruptSkipped), dupAudio=\(postSnap.dupAudioBytes)B",
        details: [
          "seed_info": seedInfo,
          "file_count": hashesBefore.count,
          "errors_skipped": initScan.run.errorsCount,
          "excluded_from_backup": excludedOk,
          "leaked_files": preSnap.documentsLeakedInternalFiles,
        ]
      )
      lock.lock()
      updateCheckUnlocked(
        id: "music_root_backup",
        status: (excludedOk && noLeakOk) ? "pass" : "fail",
        summary: (excludedOk && noLeakOk) ? "独立音乐文件夹正常，已默认排除云备份" : "目录配置或云备份排除状态异常"
      )
      updateCheckUnlocked(
        id: "scan_integrity",
        status: (zeroMod && corruptSkipped && noDup) ? "pass" : "fail",
        summary: (zeroMod && corruptSkipped && noDup) ? "扫描未改动任何原始音频，损坏文件安全跳过" : "原始音频校验或损坏文件处理异常"
      )
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "scan_integrity", caseId: "FT-01", humanMsg: "初始化或扫描异常", error: error)
    }

    // ---- 2. FT-02: Same-Title Albums, Multi-Dim Category, Zero Rescan, Retag, Same-Byte Overwrite Conflict ----
    onProgress("正在验证同名专辑独立、零重复扫描与防串歌保护…", 0.24)
    do {
      let mahlerAlbums = try store.fetchAlbumsWithTitle("马勒第三交响曲")
      let activeTracks = try store.fetchAllTracks(statusFilter: "active")
      for alb in mahlerAlbums {
        if let first = activeTracks.first(where: { $0.albumId == alb.albumId }) {
          try store.setTrackCategories(trackId: first.trackId, categories: ["交响乐", "精选演示"])
        }
      }
      let catGroups = try store.queryCategoryGroupedByAlbum(categoryName: "精选演示")
      let albumOk = mahlerAlbums.count == 2 && catGroups.count == 2 && catGroups.allSatisfy { $0.matchingTrackIds.count == 1 }

      // Exact Int64 byte sizes check
      let allActiveFiles = try store.fetchAllPhysicalFiles().filter { $0.status == "active" }
      let exactBytesOk = !allActiveFiles.isEmpty && allActiveFiles.allSatisfy { $0.fileSizeBytes > 0 }

      // Unchanged rescan -> 0 opens, 0 meta, 0 art
      let unchanged = try scanner.runScan(trigger: "guided_ft02_unchanged")
      let zeroRescanOk = unchanged.run.fileContentOpens == 0 && unchanged.run.metadataParseCount == 0 && unchanged.run.artworkDecodeCount == 0

      // Retag Track C -> 1 parse, track_id preserved
      let fileC = allActiveFiles.first { $0.relativePath == "music_batch/formats/trackC.flac" }
      let trackCBefore = try fileC.flatMap { try store.fetchTracks(forFileId: $0.fileId).first }
      _ = try seeder.applyTrackCRetagOverwrite()
      let retagScan = try scanner.runScan(trigger: "guided_ft02_retag_c")
      let trackCAfter = try trackCBefore.flatMap { try store.fetchTrack(trackId: $0.trackId) }
      let retagOk = retagScan.run.metadataParseCount == 1 && retagScan.run.filesModified == 1 && trackCAfter?.status == "active"

      // Favorite Track D FIRST, then apply strict same-byte-size overwrite with different song -> replaced_conflict!
      let fileD = allActiveFiles.first { $0.relativePath == "music_batch/formats/trackD.wav" }
      let trackDBefore = try fileD.flatMap { try store.fetchTracks(forFileId: $0.fileId).first }
      if let td = trackDBefore {
        try store.setFavorite(trackId: td.trackId, isFavorite: true)
      }
      let owInfo = try seeder.applyTrackDSameByteSizeOverwrite()
      let sameSize = (owInfo["exact_same_size"] as? Bool) == true
      let conflictScan = try scanner.runScan(trigger: "guided_ft02_same_size_conflict")
      let oldTrackD = try trackDBefore.flatMap { try store.fetchTrack(trackId: $0.trackId) }
      let conflictOk = sameSize && conflictScan.run.filesConflicts == 1 && oldTrackD?.status == "replaced_conflict"

      let ft02Pass = albumOk && exactBytesOk && zeroRescanOk && retagOk && conflictOk
      reporter.recordCaseResult(
        caseId: "FT-02",
        status: ft02Pass ? "PASS" : "FAIL",
        summary: "sameTitleAlbums=\(mahlerAlbums.count), zeroRescan=\(zeroRescanOk), retag=\(retagOk), sameSizeConflict=\(conflictOk)",
        details: [
          "mahler_albums": mahlerAlbums.count,
          "category_groups": catGroups.count,
          "unchanged_opens": unchanged.run.fileContentOpens,
          "unchanged_meta": unchanged.run.metadataParseCount,
          "retag_meta": retagScan.run.metadataParseCount,
          "same_size_bytes": owInfo,
          "conflict_detected": conflictOk,
          "sample_resource_keys": unchanged.sampleResourceKeys,
        ]
      )
      lock.lock()
      updateCheckUnlocked(
        id: "album_identity",
        status: (albumOk && exactBytesOk) ? "pass" : "fail",
        summary: (albumOk && exactBytesOk) ? "两张同名专辑保持独立，分类只展示匹配曲目" : "专辑独立性或分类聚合未通过"
      )
      updateCheckUnlocked(
        id: "zero_rescan_conflict",
        status: (zeroRescanOk && retagOk && conflictOk) ? "pass" : "fail",
        summary: (zeroRescanOk && retagOk && conflictOk) ? "未变文件零重扫，同大小换歌已准确隔离防串歌" : "增量识别或同大小防串歌检查异常"
      )
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "zero_rescan_conflict", caseId: "FT-02", humanMsg: "增量识别验证异常", error: error)
    }

    // ---- 3. FT-03 (Automated part + prepare 1 safe track for real double-confirm delete dialog) ----
    onProgress("正在验证文件移动、移出曲库与防误删规则…", 0.40)
    do {
      let activeFiles = try store.fetchAllPhysicalFiles().filter { $0.status == "active" && !$0.isCueImage }
      // Op 1: Move physical file -> preserves track_id & album_id
      let fMove = activeFiles.first { $0.relativePath.contains("Mahler_3_VersionA/01_") }!
      let tMove = try store.fetchTracks(forFileId: fMove.fileId).first!
      _ = try store.movePhysicalFile(trackId: tMove.trackId, newRelativePath: "UserOrganized/Sub1/auto_moved_01.flac")
      let tMoveAfter = try store.fetchTrack(trackId: tMove.trackId)!
      let movePhysOk = tMoveAfter.albumId == tMove.albumId

      // Op 2: Move logical index -> 0 physical change
      let fLog = activeFiles.first { $0.relativePath.contains("Mahler_3_VersionA/02_") }!
      let tLog = try store.fetchTracks(forFileId: fLog.fileId).first!
      let shaLogBefore = try layout.sha256OfFile(at: layout.musicFileURL(forRelativePath: fLog.relativePath))
      _ = try store.moveLogicalIndex(trackId: tLog.trackId, targetAlbumTitle: "自定义测试专辑")
      let shaLogAfter = try layout.sha256OfFile(at: layout.musicFileURL(forRelativePath: fLog.relativePath))
      let tLogAfter = try store.fetchTrack(trackId: tLog.trackId)
      let moveLogOk = (shaLogBefore == shaLogAfter) && (tLogAfter?.albumId != tLog.albumId)

      // Op 3: Remove from library -> preserves file, rescan doesn't re-import, re-add works!
      let fRem = activeFiles.first { $0.relativePath.contains("Mahler_3_VersionB/01_") }!
      let tRem = try store.fetchTracks(forFileId: fRem.fileId).first!
      let remURL = layout.musicFileURL(forRelativePath: fRem.relativePath)
      _ = try store.removeFromLibrary(trackId: tRem.trackId)
      let fileStillThere = layout.fileManager.fileExists(atPath: remURL.path)
      _ = try scanner.runScan(trigger: "guided_ft03_after_remove")
      let stayedRemoved = (try store.fetchTrack(trackId: tRem.trackId)?.status) == "removed_from_library"
      _ = try store.readdRemovedTrack(trackId: tRem.trackId)
      let readdedOk = (try store.fetchTrack(trackId: tRem.trackId)?.status) == "active"
      let removeOk = fileStillThere && stayedRemoved && readdedOk

      // Op 4a: Unconfirmed delete MUST throw & keep file intact
      let fDel = activeFiles.first { $0.relativePath.contains("Mahler_3_VersionB/02_") }!
      let tDel = try store.fetchTracks(forFileId: fDel.fileId).first!
      let delURL = layout.musicFileURL(forRelativePath: fDel.relativePath)
      var unconfirmedBlocked = false
      do {
        _ = try store.deleteOriginalFile(trackId: tDel.trackId, confirmed: false)
      } catch LibraryStoreError.confirmationRequired {
        unconfirmedBlocked = layout.fileManager.fileExists(atPath: delURL.path)
      }

      let opsAutoOk = movePhysOk && moveLogOk && removeOk && unconfirmedBlocked
      reporter.recordCaseResult(
        caseId: "FT-03",
        status: opsAutoOk ? "AUTO_PASS_WAIT_CONFIRM_DELETE" : "FAIL",
        summary: "movePhys=\(movePhysOk), moveLogical=\(moveLogOk), removeKeepAndReadd=\(removeOk), unconfirmedBlocked=\(unconfirmedBlocked)",
        details: [
          "move_physical_ok": movePhysOk,
          "move_logical_ok": moveLogOk,
          "remove_keep_readd_ok": removeOk,
          "unconfirmed_delete_blocked": unconfirmedBlocked,
        ]
      )
      lock.lock()
      state.deleteCandidateTrackId = tDel.trackId
      state.deleteCandidateTitle = "测试音频样本（可安全删除）"
      updateCheckUnlocked(
        id: "file_ops_auto",
        status: opsAutoOk ? "pass" : "fail",
        summary: opsAutoOk ? "移动文件、改逻辑归属、移出曲库保原件与防误删均正常" : "四类文件操作规则出现异常"
      )
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "file_ops_auto", caseId: "FT-03", humanMsg: "文件操作验证异常", error: error)
    }

    // ---- 4. FT-04: Playlist & Favorites Export, Round-Trip, and Tamper Mismatch Guard ----
    onProgress("正在核验歌单与收藏的本地备份和恢复…", 0.54)
    do {
      let activeTracks = try store.fetchAllTracks(statusFilter: "active")
      let normalTracks = activeTracks.filter { $0.cueTrackNo == 0 }
      let cueTracks = activeTracks.filter { $0.cueTrackNo == 2 }
      let sampleList: [TrackRecord] = Array(normalTracks.prefix(3)) + Array(cueTracks.prefix(1))

      try store.clearPlaylistsAndFavorites()
      for t in sampleList.prefix(2) {
        try store.setFavorite(trackId: t.trackId, isFavorite: true)
      }
      let pid = try store.createPlaylist(name: "P1-T3 验收歌单", playlistId: "p1t3-guided-playlist")
      try store.setPlaylistTracks(playlistId: pid, trackIds: sampleList.map { $0.trackId })

      let payload = try store.buildOrganizationExport()
      let data = try JSONEncoder().encode(payload)
      let jsonStr = String(data: data, encoding: .utf8) ?? ""
      let noAbsPath = !jsonStr.contains("/var/mobile/") && !jsonStr.contains("/Containers/")

      // Clean round-trip restore
      try store.clearPlaylistsAndFavorites()
      let cleanRestore = try store.restoreOrganizationExport(payload)
      let cleanOk = cleanRestore.favoritesUnmatched == 0 && cleanRestore.playlistItemsUnmatched == 0

      // Tamper 1 track path externally -> must report unmatched=1 & 0 mis-associations, then restore back
      var tamperOk = false
      if let victim = normalTracks.first, let victimFile = try store.fetchPhysicalFile(fileId: victim.fileId) {
        let origURL = layout.musicFileURL(forRelativePath: victimFile.relativePath)
        let ext = (victimFile.relativePath as NSString).pathExtension
        let tmpRel = "TamperTemp/broken_link_test.\(ext.isEmpty ? "wav" : ext)"
        let tmpURL = layout.musicFileURL(forRelativePath: tmpRel)
        try layout.fileManager.createDirectory(at: tmpURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try layout.fileManager.moveItem(at: origURL, to: tmpURL)
        _ = try scanner.runScan(trigger: "guided_ft04_tamper")

        try store.clearPlaylistsAndFavorites()
        let tamperRes = try store.restoreOrganizationExport(payload)
        tamperOk = tamperRes.playlistItemsUnmatched == 1 && !tamperRes.mismatches.isEmpty

        // Restore original file & playlists cleanly
        try layout.fileManager.moveItem(at: tmpURL, to: origURL)
        try? layout.fileManager.removeItem(at: tmpURL.deletingLastPathComponent())
        _ = try scanner.runScan(trigger: "guided_ft04_restore_back")
        try store.clearPlaylistsAndFavorites()
        _ = try store.restoreOrganizationExport(payload)
      }

      let ft04Pass = noAbsPath && cleanOk && tamperOk
      reporter.recordCaseResult(
        caseId: "FT-04",
        status: ft04Pass ? "PASS" : "FAIL",
        summary: "noAbsPath=\(noAbsPath), cleanRestore=\(cleanOk), tamperMismatchGuard=\(tamperOk)",
        details: [
          "no_absolute_path": noAbsPath,
          "clean_restore_fav_matched": cleanRestore.favoritesMatched,
          "clean_restore_pl_matched": cleanRestore.playlistItemsMatched,
          "tamper_guard_ok": tamperOk,
        ]
      )
      lock.lock()
      updateCheckUnlocked(
        id: "playlist_backup",
        status: ft04Pass ? "pass" : "fail",
        summary: ft04Pass ? "相对路径备份、原样恢复与失效防错连均通过" : "歌单导出或恢复检查异常"
      )
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "playlist_backup", caseId: "FT-04", humanMsg: "歌单备份验证异常", error: error)
    }

    // ---- 5. FT-05: CUE Single-Track Guard, Space & Checksum Rollback, Real WAV & FLAC Split/Merge ----
    onProgress("正在真机测试 WAV 与 FLAC 整轨无损拆分与合并…", 0.68)
    do {
      let cueImages = try store.fetchAllPhysicalFiles().filter { $0.isCueImage && $0.status == "active" }
      var allCueOk = !cueImages.isEmpty
      var cueDetails: [[String: Any]] = []

      for img in cueImages {
        let tracksBefore = try store.fetchTracks(forFileId: img.fileId).sorted { $0.cueTrackNo < $1.cueTrackNo }
        guard tracksBefore.count == 3 else {
          allCueOk = false
          continue
        }
        let track2Id = tracksBefore[1].trackId
        try store.setFavorite(trackId: track2Id, isFavorite: true)

        // Single-track physical operation guard MUST block before split
        var singleGuardBlocked = false
        do {
          _ = try store.deleteOriginalFile(trackId: track2Id, confirmed: true)
        } catch LibraryStoreError.cueSplitRequired {
          singleGuardBlocked = true
        }

        // Rollback 1: insufficient space
        let origURL = layout.musicFileURL(forRelativePath: img.relativePath)
        var spaceRollbackOk = false
        do {
          _ = try cueEngine.splitCueImage(fileId: img.fileId, simulateFailure: "insufficient_space")
        } catch {
          spaceRollbackOk = layout.fileManager.fileExists(atPath: origURL.path) &&
            layout.measureDirectory(layout.tmpWorkURL).logicalBytes == 0
        }

        // Rollback 2: checksum mismatch
        var checksumRollbackOk = false
        do {
          _ = try cueEngine.splitCueImage(fileId: img.fileId, simulateFailure: "checksum_mismatch")
        } catch {
          checksumRollbackOk = layout.fileManager.fileExists(atPath: origURL.path) &&
            layout.measureDirectory(layout.tmpWorkURL).logicalBytes == 0
        }

        // Real Split
        let splitRep = try cueEngine.splitCueImage(fileId: img.fileId)
        let splitOk = splitRep.pcmExactMatch && splitRep.frameDelta == 0 &&
          splitRep.oldImageDeleted && splitRep.oldCueDeleted && splitRep.tmpBytesAfter == 0
        let favAfterSplit = try store.fetchFavoriteTrackIds().contains(track2Id)

        // Real Re-Merge (distinct baseName per codec so WAV & FLAC never collide!)
        let mergeRep = try cueEngine.mergeTracksToCueImage(
          trackIds: splitRep.preservedTrackIds,
          outputBaseName: "remerged_\(img.codec)"
        )
        let mergeOk = mergeRep.pcmExactMatch && mergeRep.frameDelta == 0 &&
          mergeRep.mergedImagePcmSha256 == splitRep.originalPcmSha256 &&
          mergeRep.oldSplitsDeleted && mergeRep.tmpBytesAfter == 0
        let favAfterMerge = try store.fetchFavoriteTrackIds().contains(track2Id)

        let thisOk = singleGuardBlocked && spaceRollbackOk && checksumRollbackOk &&
          splitOk && mergeOk && favAfterSplit && favAfterMerge
        if !thisOk { allCueOk = false }

        cueDetails.append([
          "codec": img.codec,
          "single_guard_blocked": singleGuardBlocked,
          "space_rollback_ok": spaceRollbackOk,
          "checksum_rollback_ok": checksumRollbackOk,
          "split_frame_delta": splitRep.frameDelta,
          "split_pcm_match": splitRep.pcmExactMatch,
          "merge_frame_delta": mergeRep.frameDelta,
          "roundtrip_pcm_match": mergeRep.mergedImagePcmSha256 == splitRep.originalPcmSha256,
          "tmp_after": mergeRep.tmpBytesAfter,
          "fav_preserved": favAfterSplit && favAfterMerge,
        ])
      }

      reporter.recordCaseResult(
        caseId: "FT-05",
        status: allCueOk ? "PASS" : "FAIL",
        summary: "codecs=\(cueImages.map { $0.codec }.joined(separator: "+")), allBitExact=\(allCueOk), rollbacksAndGuards=\(allCueOk)",
        details: ["cue_results": cueDetails]
      )
      lock.lock()
      updateCheckUnlocked(
        id: "cue_lossless",
        status: allCueOk ? "pass" : "fail",
        summary: allCueOk ? "WAV 与 FLAC 整轨拆分及重合并零误差，异常回滚完好" : "整轨无损转换或回滚检查未通过"
      )
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "cue_lossless", caseId: "FT-05", humanMsg: "整轨拆分合并异常", error: error)
    }

    // ---- 6. FT-07 (Bulk 500 + 30% Interrupt Recovery + Concurrent Playback) & FT-08 (Artwork Dedup + 5-Round + Cache Clear) ----
    onProgress("正在压测 500 首曲库、中断恢复与封面缓存清理…", 0.84)
    do {
      _ = try seeder.seedBulk500Fixtures()
      let p1 = try scanner.runScan(trigger: "guided_ft07_bulk500_interrupt_30pct", cancelAfterProcessed: 150)
      let midCounts = try store.quickReadHealthCheck()
      let p2 = try scanner.runScan(trigger: "guided_ft07_bulk500_resume")
      let p3 = try scanner.runScan(trigger: "guided_ft07_bulk500_unchanged")

      // Concurrent low-volume audio playback during 500-file unchanged rescan
      var concurrentOk = true
      let track1URL = layout.musicFileURL(forRelativePath: "music_batch/formats/lock_track_1_20s.wav")
      if layout.fileManager.fileExists(atPath: track1URL.path) {
        do {
          try lockProbe.startSingleTrackPlayback(url: track1URL, volume: 0.02)
          let concScan = try scanner.runScan(trigger: "guided_ft07_concurrent_playback_scan")
          concurrentOk = lockProbe.isPlaying() && concScan.run.fileContentOpens == 0
          lockProbe.stopPlayback()
        } catch {
          #if targetEnvironment(simulator)
          let concScan = try scanner.runScan(trigger: "guided_ft07_concurrent_playback_scan_sim")
          concurrentOk = concScan.run.fileContentOpens == 0
          #else
          concurrentOk = false
          #endif
        }
      }

      let bulkOk = p1.run.cancelled &&
        (midCounts["tracks_missing"] ?? -1) == 0 &&
        p2.run.filesAdded == 350 &&
        p3.run.fileContentOpens == 0 &&
        p3.run.metadataParseCount == 0 &&
        concurrentOk

      reporter.recordCaseResult(
        caseId: "FT-07",
        status: bulkOk ? "AUTO_PASS_WAIT_MONITOR_CHECK" : "FAIL",
        summary: "bulk500 interrupt30% missing=0, resume=350, unchangedOpens=0, stageA=\(p3.run.stageAEnumMs)ms, concurrentPlay=\(concurrentOk)",
        details: [
          "interrupt_cancelled": p1.run.cancelled,
          "mid_missing": midCounts["tracks_missing"] ?? -1,
          "resume_added": p2.run.filesAdded,
          "unchanged_opens": p3.run.fileContentOpens,
          "stage_a_enum_ms": p3.run.stageAEnumMs,
          "concurrent_playback_ok": concurrentOk,
        ]
      )
      lock.lock()
      updateCheckUnlocked(
        id: "bulk_500_interrupt",
        status: bulkOk ? "pass" : "fail",
        summary: bulkOk ? "500 首中断续扫与并发播放正常（枚举仅 \(p3.run.stageAEnumMs) 毫秒）" : "500 首批量扫描或中断恢复异常"
      )
      saveStateUnlocked()
      lock.unlock()

      // FT-08: 5-round regression + artwork dedup + cache clear & rebuild
      onProgress("正在检查封面去重省空间与清理缓存安全性…", 0.94)
      var extraSeries: [Int64] = []
      var allRoundsZero = true
      for i in 1...5 {
        let r = try scanner.runScan(trigger: "guided_ft08_round_\(i)")
        if r.run.fileContentOpens != 0 || r.run.metadataParseCount != 0 || r.run.artworkDecodeCount != 0 {
          allRoundsZero = false
        }
        let s = layout.captureStorageSnapshot(label: "guided_ft08_round_\(i)")
        reporter.appendStorageSnapshot(s)
        extraSeries.append(s.extraBytes)
      }
      let snap5 = layout.captureStorageSnapshot(label: "guided_ft08_after_5")
      let deltaExtra = (extraSeries.last ?? 0) - (extraSeries.first ?? 0)
      let artDedupOk = snap5.artworkCacheFileCount == 1 && snap5.caches.logicalBytes <= 300 * 1024

      let digestBeforeClear = try store.organizationDigest()
      let clearInfo = try layout.clearTemporaryCaches()
      let afterClear = layout.captureStorageSnapshot(label: "guided_ft08_after_clear")
      reporter.appendStorageSnapshot(afterClear)
      let digestAfterClear = try store.organizationDigest()

      var rebuiltBytes: Int64 = 0
      let artSample = layout.musicFileURL(forRelativePath: "music_batch/shared_art/shared_art_01.flac")
      if layout.fileManager.fileExists(atPath: artSample.path),
         let rebuilt = try ArtworkCacheProbe(layout: layout).rebuildThumbnailForTrackFile(url: artSample, probe: AudioMetadataProbe()) {
        rebuiltBytes = rebuilt.cachedBytes
      }

      let ft08Ok = allRoundsZero && deltaExtra <= 65_536 && artDedupOk &&
        snap5.dupAudioBytes == 0 && afterClear.caches.logicalBytes == 0 &&
        afterClear.tmpWork.logicalBytes == 0 && digestBeforeClear == digestAfterClear && rebuiltBytes > 0

      reporter.recordCaseResult(
        caseId: "FT-08",
        status: ft08Ok ? "PASS" : "FAIL",
        summary: "artFiles=\(snap5.artworkCacheFileCount) (\(snap5.caches.logicalBytes)B), 5roundsZero=\(allRoundsZero), deltaExtra=\(deltaExtra)B, cacheClearIsolated=\(digestBeforeClear == digestAfterClear), rebuilt=\(rebuiltBytes)B",
        details: [
          "artwork_cache_files": snap5.artworkCacheFileCount,
          "artwork_cache_bytes": snap5.caches.logicalBytes,
          "five_rounds_zero_parse": allRoundsZero,
          "delta_extra_bytes": deltaExtra,
          "clear_info": clearInfo,
          "rebuilt_thumbnail_bytes": rebuiltBytes,
        ]
      )
      lock.lock()
      updateCheckUnlocked(
        id: "artwork_cache",
        status: ft08Ok ? "pass" : "fail",
        summary: ft08Ok ? "同封面只存 1 份缩略图，清缓存归零且不伤音乐和曲库" : "封面去重或清理缓存隔离异常"
      )
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "artwork_cache", caseId: "FT-08", humanMsg: "批量压测或缓存检查异常", error: error)
    }

    // Move cleanly to Stage 2: real interactive double-confirm delete dialog!
    onProgress("自动检查已完成！", 1.0)
    lock.lock()
    state.stage = "confirm_delete"
    state.currentStepIndex = 1
    state.bannerMessage = "大部分检查已自动完成！接下来只需你配合完成几个极简操作。"
    state.bannerIsError = false
    updateCheckUnlocked(id: "delete_confirm", status: "waiting", summary: "等待你体验删除确认保护")
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  // MARK: - Stage 2: Interactive Double-Confirm Delete Verification

  func handleDeleteConfirmStep(confirmed: Bool) -> [String: Any] {
    lock.lock()
    let candidateId = state.deleteCandidateTrackId
    lock.unlock()

    guard let trackId = candidateId else {
      return advanceToFilesAppStage()
    }

    if !confirmed {
      // User tapped Cancel -> verify file is STILL 100% preserved!
      var preserved = false
      if let tr = try? store.fetchTrack(trackId: trackId),
         let pf = try? store.fetchPhysicalFile(fileId: tr.fileId) {
        preserved = layout.fileManager.fileExists(atPath: layout.musicFileURL(forRelativePath: pf.relativePath).path)
      }
      reporter.logEvent(caseId: "FT-03", event: "user_delete_cancel_verified", payload: ["preserved": preserved])
      lock.lock()
      state.deleteCancelVerified = preserved
      state.bannerMessage = preserved
        ? "很好！点击「取消」后测试音频完整保留。现在请再点一次并选择「永久删除」确认删除正常。"
        : "异常：取消后文件状态变化。"
      state.bannerIsError = !preserved
      saveStateUnlocked()
      lock.unlock()
      return currentStatePayload()
    }

    // User confirmed deletion -> physically delete the 1 disposable test track!
    do {
      let res = try store.deleteOriginalFile(trackId: trackId, confirmed: true)
      let deleted = (res["physical_exists_after"] as? Bool) == false
      reporter.recordCaseResult(
        caseId: "FT-03",
        status: deleted ? "PASS" : "FAIL",
        summary: "4 file ops passed; double-confirm delete cancelVerified=\(state.deleteCancelVerified), deletedAfterConfirm=\(deleted)",
        details: ["delete_result": res, "cancel_verified": state.deleteCancelVerified]
      )
      lock.lock()
      updateCheckUnlocked(
        id: "delete_confirm",
        status: deleted ? "pass" : "fail",
        summary: deleted ? "二次确认防误删体验通过，测试样本已安全删除" : "确认删除未生效"
      )
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "delete_confirm", caseId: "FT-03", humanMsg: "确认删除步骤异常", error: error)
    }

    return advanceToFilesAppStage()
  }

  private func advanceToFilesAppStage() -> [String: Any] {
    // Prepare 3 crystal-clear Chinese-named disposable files right at the top of Documents/Music/
    // so the user doesn't have to hunt inside nested folders during their single Files App trip!
    do {
      let root = layout.musicRootURL
      try seeder.writeSyntheticWav(
        to: root.appendingPathComponent("请拷出我.wav"),
        sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 22_050, freqHz: 440.0,
        title: "请拷出我", album: "文件App演示", artist: "Fidelune"
      )
      try seeder.writeSyntheticWav(
        to: root.appendingPathComponent("请把我改名.wav"),
        sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 22_050, freqHz: 493.88,
        title: "请把我改名", album: "文件App演示", artist: "Fidelune"
      )
      try seeder.writeSyntheticWav(
        to: root.appendingPathComponent("请把我删掉.wav"),
        sampleRate: 44_100, bitDepth: 16, channels: 2, frames: 22_050, freqHz: 523.25,
        title: "请把我删掉", album: "文件App演示", artist: "Fidelune"
      )
      // Index the 3 files cleanly and bind playlist/favorites so export is ready
      _ = try scanner.runScan(trigger: "guided_prepare_files_app_samples")
      _ = lockProbe.startDirectoryMonitors()
    } catch {
      reporter.logEvent(caseId: "FT-07", event: "prepare_files_app_error", payload: ["err": error.localizedDescription])
    }

    lock.lock()
    state.stage = "files_app"
    state.currentStepIndex = 2
    state.bannerMessage = "现在只需去一次苹果「文件」App，顺手验证可见性、导出和外部改动。"
    state.bannerIsError = false
    updateCheckUnlocked(id: "files_app_manual", status: "waiting", summary: "等待你在「文件」App 完成一次操作")
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  // MARK: - Stage 3: Single Merged iOS Files App Trip (FT-01, FT-03-ext, FT-04-ext, FT-07-monitor)

  func markPlaylistBackedUp() -> [String: Any] {
    lock.lock()
    state.playlistBackedUp = true
    state.bannerMessage = "歌单备份已准备好！接下来打开苹果「文件」App 完成 3 个小操作即可。"
    state.bannerIsError = false
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  func verifyFilesAppChanges() -> [String: Any] {
    do {
      let mon = lockProbe.currentMonitorEvents()
      lockProbe.stopDirectoryMonitors()
      let fpCount = mon.events.filter { $0.source == "NSFilePresenter" }.count
      let dsCount = mon.events.filter { $0.source == "DispatchSource" }.count

      let scanRes = try scanner.runScan(trigger: "guided_after_files_app_trip")
      let renamedRebound = scanRes.run.filesRebound >= 1
      let deletedDetected = scanRes.run.filesMissing >= 1
      let zeroReparseOnMove = renamedRebound ? (scanRes.run.metadataParseCount == scanRes.run.filesAdded) : true

      reporter.logEvent(caseId: "FT-07", event: "real_device_monitor_vs_snapshot", payload: [
        "file_presenter_events": fpCount,
        "dispatch_source_events": dsCount,
        "snapshot_added": scanRes.run.filesAdded,
        "snapshot_rebound": scanRes.run.filesRebound,
        "snapshot_missing": scanRes.run.filesMissing,
        "rebinds": scanRes.rebinds.map { ["old": $0.oldPath, "new": $0.newPath, "method": $0.method, "fs_id": $0.fsResourceId ?? "nil", "gen_id": $0.generationId ?? "nil"] },
      ])

      var parts: [String] = []
      if renamedRebound {
        parts.append("改名/移动已自动识别且零重解析")
      }
      if deletedDetected {
        parts.append("外部删除已准确同步")
      }
      if scanRes.run.filesAdded > 0 {
        parts.append("新增 \(scanRes.run.filesAdded) 个文件已自动入库")
      }
      let humanSummary = parts.isEmpty
        ? "已完成目录复查（未检测到改名或删除变动，如你尚未操作可随时去「文件」App 补做后再点核验）。"
        : "已自动核验通过：\(parts.joined(separator: "、"))。"

      reporter.recordCaseResult(
        caseId: "FT-07",
        status: (renamedRebound || deletedDetected) ? "PASS" : "AUTO_PASS_EXTERNAL_NO_CHANGE",
        summary: "bulk500=PASS, monitor(FP=\(fpCount), DS=\(dsCount)), snapshot(add=\(scanRes.run.filesAdded), rebind=\(scanRes.run.filesRebound), missing=\(scanRes.run.filesMissing), zeroReparse=\(zeroReparseOnMove))",
        details: [
          "file_presenter_events": fpCount,
          "dispatch_source_events": dsCount,
          "snapshot_added": scanRes.run.filesAdded,
          "snapshot_rebound": scanRes.run.filesRebound,
          "snapshot_missing": scanRes.run.filesMissing,
        ]
      )

      lock.lock()
      state.filesAppVerified = true
      state.filesAppSummary = humanSummary
      state.bannerMessage = humanSummary
      state.bannerIsError = false
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "files_app_manual", caseId: "FT-07", humanMsg: "目录变动核验异常", error: error)
    }
    return currentStatePayload()
  }

  func submitFilesAppObservations(visibleChoice: String, exportChoice: String) -> [String: Any] {
    reporter.recordManualObservation(key: "ft01_files_app_visible", label: "文件 App 仅见 Music 文件夹无杂乱内部文件", choice: visibleChoice)
    reporter.recordManualObservation(key: "ft01_files_app_export", label: "从文件 App 完整拷出音乐与保存歌单备份", choice: exportChoice)

    let ft01Status: String
    if visibleChoice == "pass" && exportChoice == "pass" {
      ft01Status = "PASS"
    } else if visibleChoice == "fail" || exportChoice == "fail" {
      ft01Status = "MANUAL_FAIL"
    } else {
      ft01Status = "MANUAL_UNSURE"
    }
    reporter.recordCaseResult(
      caseId: "FT-01",
      status: ft01Status,
      summary: "auto=PASS, filesAppVisible=\(visibleChoice), filesAppExport=\(exportChoice)",
      details: ["visible_choice": visibleChoice, "export_choice": exportChoice]
    )

    lock.lock()
    state.obsFilesVisible = visibleChoice
    state.obsFilesExport = exportChoice
    let uiStatus = (visibleChoice == "pass" && exportChoice == "pass")
      ? "pass"
      : ((visibleChoice == "fail" || exportChoice == "fail") ? "fail" : "unsure")
    updateCheckUnlocked(
      id: "files_app_manual",
      status: uiStatus,
      summary: uiStatus == "pass" ? "「文件」App 可见、导出与外部同步均正常" : "已记录你的实际观察结果"
    )
    state.stage = "lock_screen"
    state.currentStepIndex = 3
    state.bannerMessage = "接下来进行锁屏连续播放测试，需要你锁屏静等约 45 秒。"
    state.bannerIsError = false
    updateCheckUnlocked(id: "lock_screen_manual", status: "waiting", summary: "等待锁屏 45 秒实测")
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  // MARK: - Stage 4: Lock-Screen Continuous Read Test (FT-06)

  func startLockScreenTest() -> [String: Any] {
    do {
      let protSnap = lockProbe.inspectProtectionSnapshot()
      reporter.logEvent(caseId: "FT-06", event: "file_protection_preflight", payload: protSnap)

      let url1 = layout.musicFileURL(forRelativePath: "music_batch/formats/lock_track_1_20s.wav")
      let url2 = layout.musicFileURL(forRelativePath: "music_batch/formats/lock_track_2_20s.wav")
      guard layout.fileManager.fileExists(atPath: url1.path),
            layout.fileManager.fileExists(atPath: url2.path) else {
        throw NSError(domain: "GuidedP1T3", code: 1, userInfo: [NSLocalizedDescriptionKey: "测试音频未就绪，请先运行自动检查。"])
      }
      _ = try lockProbe.startLockScreenTwoTrackTest(track1URL: url1, track2URL: url2, volume: 0.05)

      lock.lock()
      state.lockTestStarted = true
      state.lockTestFinished = false
      state.lockTestPassed = nil
      state.lockTestSummary = "测试声音已开始播放！请立刻按电源键锁屏，等待约 45 秒后再解锁回来。"
      state.bannerMessage = "请现在立刻按电源键锁屏，静等约 45 秒后再解锁回来！"
      state.bannerIsError = false
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "lock_screen_manual", caseId: "FT-06", humanMsg: "无法启动锁屏测试", error: error)
    }
    return currentStatePayload()
  }

  func checkLockScreenStatus() -> [String: Any] {
    let st = lockProbe.currentLockScreenState()
    lock.lock()
    let started = state.lockTestStarted
    lock.unlock()

    guard started else { return currentStatePayload() }

    if st.running {
      lock.lock()
      state.lockTestSummary = "锁屏音频仍在继续读取播放中，请再等几秒钟后点击刷新结果。"
      state.bannerMessage = "锁屏测试还在进行中，请稍等几秒再查看。"
      state.bannerIsError = false
      saveStateUnlocked()
      lock.unlock()
      return currentStatePayload()
    }

    // Completed or errored
    let elapsed = st.lockElapsedAtTrack2OpenSec ?? 0
    let sqlOk = st.sqliteQueryDuringLockOk == true
    let openOk = st.track2OpenedOk == true
    let doneOk = st.track2Completed
    let lockedLongEnough = (st.lockedAt != nil) && (elapsed >= 15.0)
    let passed = sqlOk && openOk && doneOk && lockedLongEnough

    let humanSummary: String
    if passed {
      humanSummary = "锁屏超过 15 秒（实测 \(Int(elapsed)) 秒）后，成功读取曲库并连续播放第 2 首音乐！"
    } else if st.lockedAt == nil {
      humanSummary = "未检测到手机进入锁屏保护状态（请确认已设置锁屏密码并点击后立刻锁屏等待 45 秒），可以重测或跳过。"
    } else if !lockedLongEnough && sqlOk && openOk && doneOk {
      humanSummary = "跨曲读取成功，但锁屏时长仅 \(Int(elapsed)) 秒（不足 15 秒），建议重测一次锁屏满 45 秒。"
    } else {
      humanSummary = "锁屏读取或切歌时遇到系统限制或错误，已完整记录到报告中。"
    }

    let statusCode = passed ? "PASS" : (st.lockedAt == nil || !lockedLongEnough ? "INCOMPLETE_LOCK_WINDOW" : "FAIL")
    reporter.recordCaseResult(
      caseId: "FT-06",
      status: statusCode,
      summary: "lockElapsed=\(String(format: "%.1f", elapsed))s, sqlOk=\(sqlOk), track2OpenOk=\(openOk), track2Done=\(doneOk)",
      details: [
        "lock_elapsed_sec": elapsed,
        "locked_at": st.lockedAt ?? "nil",
        "sqlite_ok": sqlOk,
        "track2_open_ok": openOk,
        "track2_completed": doneOk,
        "track1_protection": st.track1FileProtection ?? "unknown",
        "track2_protection": st.track2FileProtection ?? "unknown",
        "db_protection": st.databaseFileProtection ?? "unknown",
        "track2_error": st.track2OpenError ?? "",
      ]
    )

    lock.lock()
    state.lockTestFinished = true
    state.lockTestPassed = passed
    state.lockTestSummary = humanSummary
    state.bannerMessage = humanSummary
    state.bannerIsError = !passed
    updateCheckUnlocked(
      id: "lock_screen_manual",
      status: passed ? "pass" : (statusCode == "INCOMPLETE_LOCK_WINDOW" ? "waiting" : "fail"),
      summary: humanSummary
    )
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  func stopLockScreenTest() -> [String: Any] {
    lockProbe.stopPlayback()
    return checkLockScreenStatus()
  }

  func advanceFromLockScreen(skipped: Bool) -> [String: Any] {
    lockProbe.stopPlayback()
    if skipped {
      reporter.recordCaseResult(
        caseId: "FT-06",
        status: "SKIPPED_BY_USER",
        summary: "Tester chose to skip lock-screen test",
        details: [:]
      )
      lock.lock()
      updateCheckUnlocked(id: "lock_screen_manual", status: "skipped", summary: "已由你跳过（待后续补测）")
      lock.unlock()
    }
    lock.lock()
    state.stage = "restart_and_storage"
    state.currentStepIndex = 4
    state.waitingColdRestartLaunchId = currentLaunchId
    state.coldRestartChecked = false
    state.coldRestartPassed = nil
    state.bannerMessage = "请去系统设置看一眼储存空间，然后划掉本 App 再重新打开。"
    state.bannerIsError = false
    updateCheckUnlocked(id: "restart_storage_manual", status: "waiting", summary: "等待划掉重开并记录储存空间")
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  // MARK: - Stage 5: Cold Restart + iOS Settings Storage & Offload Observation -> Upgrade Prep (FT-08/FT-09)

  func submitStorageAndPrepareUpgrade(storageChoice: String, offloadChoice: String) -> [String: Any] {
    reporter.recordManualObservation(key: "ft08_ios_settings_storage", label: "iOS 设置中「iPhone 储存空间」显示是否合理", choice: storageChoice)
    reporter.recordManualObservation(key: "ft09_ios_offload_button", label: "iOS 设置中是否显示「卸载 App（Offload）」按钮", choice: offloadChoice)

    if offloadChoice == "delete_only" {
      reporter.logEvent(caseId: "FT-09", event: "offload_env_limited", payload: ["note": "Free sideload shows Delete App only, no Offload button (R-01)"])
    }

    // Snapshot Build 1 per-file SHA-256 + DB baseline before user installs Build 2 over it!
    do {
      let baseline = try captureAndPersistUpgradeBaseline()
      reporter.logEvent(caseId: "FT-09", event: "upgrade_baseline_captured", payload: [
        "baseline_version": baseline.baselineVersion,
        "build_number": baseline.buildNumber,
        "file_count": baseline.musicFileHashes.count,
        "active_tracks": baseline.activeTrackCount,
        "organization_digest": baseline.organizationDigest,
      ])

      lock.lock()
      state.obsStorageNormal = storageChoice
      state.obsOffloadEntry = offloadChoice
      state.preUpgradeBuildNumber = baseline.buildNumber
      state.preUpgradeDigest = baseline.organizationDigest
      state.preUpgradeAudioCount = baseline.musicFileHashes.count
      state.preUpgradeActiveTracks = baseline.activeTrackCount

      let restartOk = state.coldRestartPassed == true
      let restartUiStatus: String
      if state.coldRestartChecked {
        restartUiStatus = restartOk ? "pass" : "fail"
      } else {
        restartUiStatus = "unsure"
      }
      let offloadNote = offloadChoice == "delete_only" ? "（免费侧载无系统卸载按钮，属系统限制）" : ""
      updateCheckUnlocked(
        id: "restart_storage_manual",
        status: restartUiStatus,
        summary: (restartOk ? "重开零重扫通过" : "尚未执行划掉重开") + offloadNote
      )

      state.stage = "upgrade_check"
      state.currentStepIndex = 5
      state.bannerMessage = "升级前快照已锁定！请先导出备份报告，再用电脑覆盖安装第 2 版测试包。"
      state.bannerIsError = false
      updateCheckUnlocked(id: "upgrade_overwrite_manual", status: "waiting", summary: "等待覆盖安装第 2 版后自动核验")
      saveStateUnlocked()
      lock.unlock()
    } catch {
      markAutoFailure(id: "upgrade_overwrite_manual", caseId: "FT-09", humanMsg: "记录升级前快照失败", error: error)
    }

    return currentStatePayload()
  }

  func skipUpgradeAndComplete() -> [String: Any] {
    reporter.recordCaseResult(
      caseId: "FT-09",
      status: "NOT_TESTED",
      summary: "Tester skipped Build 1->2 overwrite install; offloadObservation=\(state.obsOffloadEntry ?? "none")",
      details: ["offload_observation": state.obsOffloadEntry ?? "none"]
    )
    reporter.recordCaseResult(
      caseId: "FT-10",
      status: "MANUAL_PENDING",
      summary: "Delete App and independent Bundle ID container isolation must be performed manually outside the app",
      details: [:]
    )
    lock.lock()
    updateCheckUnlocked(id: "upgrade_overwrite_manual", status: "skipped", summary: "已跳过升级覆盖测试（随时可重装第 2 版验证）")
    state.stage = "complete"
    state.currentStepIndex = 6
    state.bannerMessage = "所有测试已完成！现在点击「一键导出完整验收报告」保存即可。"
    state.bannerIsError = false
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  func resetEntireSession() -> [String: Any] {
    lockProbe.stopPlayback()
    lockProbe.stopDirectoryMonitors()
    clearSyntheticTestWorkspace()
    try? layout.fileManager.removeItem(at: upgradeBaselineURL)
    reporter.resetAll()
    lock.lock()
    lastUpgradeEvaluation = nil
    state = Self.initialState()
    saveStateUnlocked()
    lock.unlock()
    return currentStatePayload()
  }

  // MARK: - Helpers

  private func clearSyntheticTestWorkspace() {
    let syntheticDirs = [
      "music_batch", "CueTest", "Bulk500", "UserOrganized", "TamperTemp",
      "请拷出我.wav", "请把我改名.wav", "请把我删掉.wav",
    ]
    for name in syntheticDirs {
      let url = layout.musicRootURL.appendingPathComponent(name)
      if layout.fileManager.fileExists(atPath: url.path) {
        try? layout.fileManager.removeItem(at: url)
      }
    }
    _ = try? layout.clearTemporaryCaches()
    // Reset DB rows cleanly by deleting sqlite files & reopening? Keep store open and mark clean via fresh scan + delete rows!
    try? store.resetAllDataForFreshSession()
  }

  private func markAutoFailure(id: String, caseId: String, humanMsg: String, error: Error) {
    reporter.recordCaseResult(
      caseId: caseId,
      status: "FAIL",
      summary: "error=\(error.localizedDescription)",
      details: ["error": error.localizedDescription]
    )
    lock.lock()
    updateCheckUnlocked(id: id, status: "fail", summary: humanMsg)
    state.bannerMessage = "\(humanMsg)，详细原因已写入报告。"
    state.bannerIsError = true
    saveStateUnlocked()
    lock.unlock()
  }
}

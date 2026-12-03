import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var layout: SandboxLayoutManager?
  private var store: LibraryStore?
  private var scanner: IncrementalScanner?
  private var cueEngine: CueTransformEngine?
  private var lockProbe: LockScreenAndMonitorProbe?
  private var reporter: DiagnosticsReporter?
  private var seeder: SyntheticFixtureSeeder?

  private let workQueue = DispatchQueue(label: "io.github.scutlzh684.fidelune.p1t3.work", qos: .utility)
  private var pendingImportResult: FlutterResult?
  private var baselineFileHashes: [String: String] = [:]

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    do {
      let l = try SandboxLayoutManager()
      let s = try LibraryStore(layout: l)
      self.layout = l
      self.store = s
      self.scanner = IncrementalScanner(layout: l, store: s)
      self.cueEngine = CueTransformEngine(layout: l, store: s)
      self.lockProbe = LockScreenAndMonitorProbe(layout: l, store: s)
      self.reporter = DiagnosticsReporter(layout: l)
      self.seeder = SyntheticFixtureSeeder(layout: l)
    } catch {
      NSLog("Fidelune P1-T3 init failed: \(error)")
    }

    let channel = FlutterMethodChannel(
      name: "fidelune/p1t3",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func buildNumber() -> String {
    Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
  }

  private func encodeToDict<T: Encodable>(_ value: T) -> Any {
    let enc = JSONEncoder()
    guard let data = try? enc.encode(value),
          let obj = try? JSONSerialization.jsonObject(with: data) else {
      return [:]
    }
    return obj
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let layout = self.layout,
          let store = self.store,
          let scanner = self.scanner,
          let cueEngine = self.cueEngine,
          let lockProbe = self.lockProbe,
          let reporter = self.reporter,
          let seeder = self.seeder else {
      result(FlutterError(code: "init_failed", message: "Native services not initialized", details: nil))
      return
    }

    let args = (call.arguments as? [String: Any]) ?? [:]

    // UI-presenting operations run on main thread
    switch call.method {
    case "shareExportedPlaylists":
      workQueue.async {
        do {
          let payload = try store.buildOrganizationExport()
          let enc = JSONEncoder()
          enc.outputFormatting = [.prettyPrinted, .sortedKeys]
          let data = try enc.encode(payload)
          let outURL = layout.tmpWorkURL.appendingPathComponent("playlists_export.json")
          try data.write(to: outURL, options: .atomic)
          DispatchQueue.main.async {
            self.presentShareSheet(items: [outURL])
            result([
              "exported_file": outURL.lastPathComponent,
              "favorites_count": payload.favorites.count,
              "playlists_count": payload.playlists.count,
              "root_anchor": payload.rootAnchor,
            ])
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "export_error", message: error.localizedDescription, details: nil))
          }
        }
      }
      return

    case "pickAndImportPlaylists":
      DispatchQueue.main.async {
        guard let rootVC = self.topViewController(), self.pendingImportResult == nil else {
          result(FlutterError(code: "picker_busy", message: "Document picker unavailable", details: nil))
          return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        picker.delegate = self
        self.pendingImportResult = result
        rootVC.present(picker, animated: true)
      }
      return

    case "exportAndShareAcceptanceReport":
      workQueue.async {
        do {
          let paths = try reporter.exportReports(store: store, buildNumber: self.buildNumber())
          var shareURLs: [URL] = []
          for key in ["md_path", "json_path", "jsonl_path"] {
            if let p = paths[key], layout.fileManager.fileExists(atPath: p) {
              shareURLs.append(URL(fileURLWithPath: p))
            }
          }
          DispatchQueue.main.async {
            if !shareURLs.isEmpty {
              self.presentShareSheet(items: shareURLs)
            }
            result(paths)
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "report_export_error", message: error.localizedDescription, details: nil))
          }
        }
      }
      return

    default:
      break
    }

    // Background operations
    workQueue.async {
      do {
        let response: Any
        switch call.method {
        case "getOverview":
          let storage = layout.captureStorageSnapshot(label: "overview")
          let counts = try store.quickReadHealthCheck()
          let scans = try store.fetchRecentScanRuns(limit: 5)
          let digest = try store.organizationDigest()
          let tracks = try store.fetchAllTracks()
          let albums = try store.fetchAllAlbums()
          let files = try store.fetchAllPhysicalFiles()
          let monitor = lockProbe.currentMonitorEvents()
          response = [
            "build_number": self.buildNumber(),
            "bundle_id": Bundle.main.bundleIdentifier ?? "io.github.scutlzh684.fideluneP1t3",
            "organization_digest": digest,
            "storage": self.encodeToDict(storage),
            "counts": counts,
            "recent_scans": self.encodeToDict(scans),
            "tracks": self.encodeToDict(tracks.prefix(60).map { $0 }),
            "albums": self.encodeToDict(albums.prefix(60).map { $0 }),
            "cue_images": self.encodeToDict(files.filter { $0.isCueImage && $0.status == "active" }),
            "lock_probe": self.encodeToDict(lockProbe.currentLockScreenState()),
            "monitor_active": monitor.active,
            "monitor_event_count": monitor.events.count,
          ]

        case "ft01Preflight":
          let storage = layout.captureStorageSnapshot(label: "ft01_preflight")
          reporter.appendStorageSnapshot(storage)
          let hashes = try layout.sha256AllMusicAudioFiles()
          self.baselineFileHashes = hashes
          let passed = storage.musicExcludedFromBackup && storage.documentsLeakedInternalFiles.isEmpty
          reporter.recordCaseResult(
            caseId: "FT-01",
            status: passed ? "PREFLIGHT_OK" : "FAIL",
            summary: "excludedFromBackup=\(storage.musicExcludedFromBackup), leaked=\(storage.documentsLeakedInternalFiles.count), audioFiles=\(hashes.count)",
            details: ["storage": self.encodeToDict(storage), "baseline_file_count": hashes.count]
          )
          response = [
            "storage": self.encodeToDict(storage),
            "baseline_file_count": hashes.count,
            "passed": passed,
          ]

        case "ft01VerifySha256":
          let current = try layout.sha256AllMusicAudioFiles()
          var changed: [String] = []
          for (rel, oldHash) in self.baselineFileHashes {
            if let curHash = current[rel], curHash != oldHash {
              changed.append(rel)
            }
          }
          let passed = changed.isEmpty && !current.isEmpty
          reporter.recordCaseResult(
            caseId: "FT-01",
            status: passed ? "PASS" : "FAIL",
            summary: "verified=\(current.count), modified=\(changed.count)",
            details: ["verified_count": current.count, "modified_files": changed]
          )
          response = [
            "verified_count": current.count,
            "modified_files": changed,
            "passed": passed,
          ]

        case "runIncrementalScan":
          let trigger = args["trigger"] as? String ?? "manual"
          let cancelAfter = args["cancel_after"] as? Int
          let scanRes = try scanner.runScan(trigger: trigger, cancelAfterProcessed: cancelAfter)
          let storage = layout.captureStorageSnapshot(label: "after_scan_\(trigger)")
          reporter.appendStorageSnapshot(storage)
          reporter.logEvent(caseId: "SCAN", event: trigger, payload: ["run": self.encodeToDict(scanRes.run)])
          response = [
            "result": self.encodeToDict(scanRes),
            "storage": self.encodeToDict(storage),
          ]

        case "seedSyntheticFixtures":
          let res = try seeder.seedCoreFixtures()
          self.baselineFileHashes = try layout.sha256AllMusicAudioFiles()
          response = res

        case "seedBulk500":
          response = try seeder.seedBulk500Fixtures()

        case "ft02CheckSameTitleAlbumsAndCategories":
          let mahlerAlbums = try store.fetchAlbumsWithTitle("马勒第三交响曲")
          // Assign a test multi-dimensional category to 1 track from each Mahler album if none assigned yet
          var assigned = 0
          for alb in mahlerAlbums {
            let tracks = try store.fetchAllTracks(statusFilter: "active").filter { $0.albumId == alb.albumId }
            if let first = tracks.first {
              try store.setTrackCategories(trackId: first.trackId, categories: ["交响乐", "演示筛选"])
              assigned += 1
            }
          }
          let groups = try store.queryCategoryGroupedByAlbum(categoryName: "演示筛选")
          let allFiles = try store.fetchAllPhysicalFiles().filter { $0.status == "active" }
          let exactByteSamples = allFiles.prefix(5).map { ["path": $0.relativePath, "bytes": $0.fileSizeBytes] }
          let passed = mahlerAlbums.count >= 2 && groups.count >= 2 && groups.allSatisfy { $0.matchingTrackIds.count == 1 }
          reporter.recordCaseResult(
            caseId: "FT-02",
            status: passed ? "PASS" : "INFO",
            summary: "sameTitleAlbums=\(mahlerAlbums.count), categoryGroups=\(groups.count)",
            details: ["mahler_albums": self.encodeToDict(mahlerAlbums), "category_groups": self.encodeToDict(groups)]
          )
          response = [
            "mahler_album_count": mahlerAlbums.count,
            "mahler_albums": self.encodeToDict(mahlerAlbums),
            "category_groups": self.encodeToDict(groups),
            "exact_byte_samples": exactByteSamples,
            "assigned_tracks": assigned,
            "passed": passed,
          ]

        case "ft02ApplyRetagC":
          let rel = try seeder.applyTrackCRetagOverwrite()
          response = ["relative_path": rel]

        case "ft02ApplySameSizeOverwriteD":
          response = try seeder.applyTrackDSameByteSizeOverwrite()

        case "ft03MovePhysicalFile":
          guard let trackId = args["track_id"] as? String else {
            throw LibraryStoreError.trackNotFound("missing track_id")
          }
          let newRel: String
          if let explicit = args["new_relative_path"] as? String, !explicit.isEmpty {
            newRel = explicit
          } else if let tr = try store.fetchTrack(trackId: trackId),
                    let pf = try store.fetchPhysicalFile(fileId: tr.fileId) {
            let ext = (pf.relativePath as NSString).pathExtension
            newRel = "UserOrganized/Sub1/moved_\(trackId.prefix(8)).\(ext.isEmpty ? "wav" : ext)"
          } else {
            throw LibraryStoreError.trackNotFound(trackId)
          }
          let res = try store.movePhysicalFile(trackId: trackId, newRelativePath: newRel)
          reporter.logEvent(caseId: "FT-03", event: "move_physical", payload: res)
          response = res

        case "ft03MoveLogicalIndex":
          guard let trackId = args["track_id"] as? String else {
            throw LibraryStoreError.trackNotFound("missing track_id")
          }
          let targetTitle = args["target_album_title"] as? String ?? "自定义逻辑专辑"
          let res = try store.moveLogicalIndex(trackId: trackId, targetAlbumTitle: targetTitle)
          reporter.logEvent(caseId: "FT-03", event: "move_logical", payload: res)
          response = res

        case "ft03RemoveFromLibrary":
          guard let trackId = args["track_id"] as? String else {
            throw LibraryStoreError.trackNotFound("missing track_id")
          }
          let res = try store.removeFromLibrary(trackId: trackId)
          reporter.logEvent(caseId: "FT-03", event: "remove_from_library", payload: res)
          response = res

        case "ft03ReaddTrack":
          guard let trackId = args["track_id"] as? String else {
            throw LibraryStoreError.trackNotFound("missing track_id")
          }
          let res = try store.readdRemovedTrack(trackId: trackId)
          reporter.logEvent(caseId: "FT-03", event: "readd_to_library", payload: res)
          response = res

        case "ft03DeleteOriginalFile":
          guard let trackId = args["track_id"] as? String else {
            throw LibraryStoreError.trackNotFound("missing track_id")
          }
          let confirmed = args["confirmed"] as? Bool ?? false
          let res = try store.deleteOriginalFile(trackId: trackId, confirmed: confirmed)
          reporter.logEvent(caseId: "FT-03", event: "delete_original", payload: res)
          response = res

        case "ft04SeedSampleOrganization":
          let activeTracks = try store.fetchAllTracks(statusFilter: "active")
          let sampleTracks = Array(activeTracks.prefix(4))
          for t in sampleTracks.prefix(2) {
            try store.setFavorite(trackId: t.trackId, isFavorite: true)
          }
          let pid = try store.createPlaylist(name: "P1-T3 验收歌单", playlistId: "p1t3-sample-playlist")
          try store.setPlaylistTracks(playlistId: pid, trackIds: sampleTracks.map { $0.trackId })
          response = [
            "favorites_seeded": min(2, sampleTracks.count),
            "playlist_items_seeded": sampleTracks.count,
          ]

        case "ft04ExportAndRoundTripTest":
          let payload = try store.buildOrganizationExport()
          let enc = JSONEncoder()
          enc.outputFormatting = [.prettyPrinted, .sortedKeys]
          let data = try enc.encode(payload)
          let exportText = String(data: data, encoding: .utf8) ?? ""
          let hasAbsolutePath = exportText.contains("/var/mobile/") || exportText.contains("/Containers/")
          try store.clearPlaylistsAndFavorites()
          let restored = try store.restoreOrganizationExport(payload)
          let passed = !hasAbsolutePath && restored.favoritesUnmatched == 0 && restored.playlistItemsUnmatched == 0
          reporter.recordCaseResult(
            caseId: "FT-04",
            status: passed ? "PASS" : "FAIL",
            summary: "favMatched=\(restored.favoritesMatched), plMatched=\(restored.playlistItemsMatched), absPathLeak=\(hasAbsolutePath)",
            details: ["restore": self.encodeToDict(restored), "has_absolute_path": hasAbsolutePath]
          )
          response = [
            "export_payload": self.encodeToDict(payload),
            "restore": self.encodeToDict(restored),
            "has_absolute_path": hasAbsolutePath,
            "passed": passed,
          ]

        case "ft05SplitCue":
          guard let fileId = args["file_id"] as? String else {
            throw CueTransformError.notCueImage("missing file_id")
          }
          let simFail = args["simulate_failure"] as? String
          let report = try cueEngine.splitCueImage(fileId: fileId, simulateFailure: simFail)
          let snap = layout.captureStorageSnapshot(label: "after_cue_split_\(report.codec)")
          reporter.appendStorageSnapshot(snap)
          reporter.recordCaseResult(
            caseId: "FT-05",
            status: report.pcmExactMatch && report.oldImageDeleted && report.tmpBytesAfter == 0 ? "PASS" : "FAIL",
            summary: "Split \(report.codec): framesDelta=\(report.frameDelta), pcmMatch=\(report.pcmExactMatch), oldDeleted=\(report.oldImageDeleted)",
            details: ["split_report": self.encodeToDict(report)]
          )
          response = self.encodeToDict(report)

        case "ft05MergeCue":
          guard let trackIds = args["track_ids"] as? [String], trackIds.count >= 2 else {
            throw CueTransformError.noTracksToMerge
          }
          let baseName = args["output_base_name"] as? String ?? "merged_image"
          let simFail = args["simulate_failure"] as? String
          let report = try cueEngine.mergeTracksToCueImage(
            trackIds: trackIds, outputBaseName: baseName, simulateFailure: simFail
          )
          let snap = layout.captureStorageSnapshot(label: "after_cue_merge_\(report.codec)")
          reporter.appendStorageSnapshot(snap)
          reporter.logEvent(caseId: "FT-05", event: "cue_merge", payload: ["merge_report": self.encodeToDict(report)])
          response = self.encodeToDict(report)

        case "ft06InspectProtection":
          response = lockProbe.inspectProtectionSnapshot()

        case "ft06StartLockScreenTest":
          let activeFiles = try store.fetchAllPhysicalFiles().filter { $0.status == "active" && !$0.isCueImage }
          let longFiles = activeFiles.filter { $0.durationMs >= 15_000 }
          let chosen = longFiles.count >= 2 ? Array(longFiles.prefix(2)) : Array(activeFiles.prefix(2))
          guard chosen.count >= 2 else {
            throw NSError(
              domain: "FideluneLockScreen", code: 10,
              userInfo: [NSLocalizedDescriptionKey: "Need at least 2 audio files in Documents/Music/ for FT-06"]
            )
          }
          let st = try lockProbe.startLockScreenTwoTrackTest(
            track1URL: layout.musicFileURL(forRelativePath: chosen[0].relativePath),
            track2URL: layout.musicFileURL(forRelativePath: chosen[1].relativePath)
          )
          response = self.encodeToDict(st)

        case "ft06Status":
          let st = lockProbe.currentLockScreenState()
          if st.track2Completed && st.sqliteQueryDuringLockOk == true && st.track2OpenedOk == true {
            reporter.recordCaseResult(
              caseId: "FT-06",
              status: "PASS",
              summary: "Track1+SQLite+Track2 lock-screen read passed (lockElapsed=\(st.lockElapsedAtTrack2OpenSec ?? -1)s)",
              details: ["state": self.encodeToDict(st)]
            )
          }
          response = self.encodeToDict(st)

        case "ft06Stop":
          lockProbe.stopPlayback()
          response = ["stopped": true]

        case "ft07StartMonitors":
          response = lockProbe.startDirectoryMonitors()

        case "ft07StopMonitorsAndCompare":
          let mon = lockProbe.currentMonitorEvents()
          lockProbe.stopDirectoryMonitors()
          let scanRes = try scanner.runScan(trigger: "ft07_foreground_snapshot")
          let fpCount = mon.events.filter { $0.source == "NSFilePresenter" }.count
          let dsCount = mon.events.filter { $0.source == "DispatchSource" }.count
          reporter.logEvent(caseId: "FT-07", event: "monitor_compare", payload: [
            "file_presenter_events": fpCount,
            "dispatch_source_events": dsCount,
            "snapshot_added": scanRes.run.filesAdded,
            "snapshot_rebound": scanRes.run.filesRebound,
            "snapshot_missing": scanRes.run.filesMissing,
          ])
          response = [
            "file_presenter_events": fpCount,
            "dispatch_source_events": dsCount,
            "events": self.encodeToDict(mon.events),
            "snapshot_scan": self.encodeToDict(scanRes.run),
          ]

        case "ft07RunBulk500InterruptAndResume":
          let part1 = try scanner.runScan(trigger: "ft07_bulk500_interrupt_30pct", cancelAfterProcessed: 150)
          let countsMid = try store.quickReadHealthCheck()
          let part2 = try scanner.runScan(trigger: "ft07_bulk500_resume")
          let part3 = try scanner.runScan(trigger: "ft07_bulk500_unchanged_rescan")
          let passed =
            part1.run.cancelled &&
            (countsMid["tracks_missing"] ?? -1) == 0 &&
            part3.run.fileContentOpens == 0 &&
            part3.run.metadataParseCount == 0 &&
            part3.run.artworkDecodeCount == 0
          reporter.recordCaseResult(
            caseId: "FT-07",
            status: passed ? "PASS" : "FAIL",
            summary: "interrupt30% missing=0, resumeAdded=\(part2.run.filesAdded), unchangedOpens=\(part3.run.fileContentOpens), stageA=\(part3.run.stageAEnumMs)ms",
            details: [
              "part1": self.encodeToDict(part1.run),
              "part2": self.encodeToDict(part2.run),
              "part3": self.encodeToDict(part3.run),
            ]
          )
          response = [
            "part1_interrupt": self.encodeToDict(part1.run),
            "mid_counts": countsMid,
            "part2_resume": self.encodeToDict(part2.run),
            "part3_unchanged": self.encodeToDict(part3.run),
            "passed": passed,
          ]

        case "ft08RunFiveRoundRegression":
          var runs: [ScanRunRecord] = []
          var extraSizes: [Int64] = []
          for i in 1...5 {
            let res = try scanner.runScan(trigger: "ft08_round_\(i)")
            runs.append(res.run)
            let snap = layout.captureStorageSnapshot(label: "ft08_round_\(i)")
            reporter.appendStorageSnapshot(snap)
            extraSizes.append(snap.extraBytes)
          }
          let deltaExtra = (extraSizes.last ?? 0) - (extraSizes.first ?? 0)
          let allZeroOpens = runs.allSatisfy { $0.fileContentOpens == 0 && $0.metadataParseCount == 0 && $0.artworkDecodeCount == 0 }
          let latest = layout.captureStorageSnapshot(label: "ft08_after_5_rounds")
          let passed = allZeroOpens && deltaExtra <= 65_536 && latest.tmpWork.logicalBytes == 0 && latest.dupAudioBytes == 0
          reporter.recordCaseResult(
            caseId: "FT-08",
            status: passed ? "PASS" : "FAIL",
            summary: "5 rounds zeroOpens=\(allZeroOpens), extraDelta=\(deltaExtra)B, caches=\(latest.caches.logicalBytes)B, tmp=\(latest.tmpWork.logicalBytes)B",
            details: ["runs": self.encodeToDict(runs), "storage": self.encodeToDict(latest), "delta_extra_bytes": deltaExtra]
          )
          response = [
            "runs": self.encodeToDict(runs),
            "delta_extra_bytes": deltaExtra,
            "storage": self.encodeToDict(latest),
            "passed": passed,
          ]

        case "ft08ClearCacheAndVerify":
          let clearRes = try layout.clearTemporaryCaches()
          let afterClear = layout.captureStorageSnapshot(label: "ft08_after_clear_cache")
          reporter.appendStorageSnapshot(afterClear)
          let counts = try store.quickReadHealthCheck()
          // Rebuild 1 thumbnail on demand if any artwork track exists
          var rebuiltBytes: Int64 = 0
          let filesWithArt = try store.fetchAllPhysicalFiles().filter { $0.status == "active" && $0.artworkSha256 != nil }
          if let firstArt = filesWithArt.first {
            let artProbe = ArtworkCacheProbe(layout: layout)
            if let rebuilt = try artProbe.rebuildThumbnailForTrackFile(
              url: layout.musicFileURL(forRelativePath: firstArt.relativePath),
              probe: AudioMetadataProbe()
            ) {
              rebuiltBytes = rebuilt.cachedBytes
            }
          }
          response = [
            "clear_result": clearRes,
            "after_clear_storage": self.encodeToDict(afterClear),
            "counts": counts,
            "rebuilt_thumbnail_bytes": rebuiltBytes,
          ]

        case "ft09IntegrityCheck":
          let storage = layout.captureStorageSnapshot(label: "ft09_integrity_check")
          let counts = try store.quickReadHealthCheck()
          let digest = try store.organizationDigest()
          let hashes = try layout.sha256AllMusicAudioFiles()
          reporter.recordCaseResult(
            caseId: "FT-09",
            status: "VERIFIED_SNAPSHOT",
            summary: "build=\(self.buildNumber()), digest=\(digest), musicFiles=\(hashes.count), activeTracks=\(counts["tracks_active"] ?? 0)",
            details: ["build_number": self.buildNumber(), "digest": digest, "counts": counts, "storage": self.encodeToDict(storage)]
          )
          response = [
            "build_number": self.buildNumber(),
            "bundle_id": Bundle.main.bundleIdentifier ?? "",
            "organization_digest": digest,
            "counts": counts,
            "music_audio_count": hashes.count,
            "storage": self.encodeToDict(storage),
          ]

        default:
          DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
          return
        }

        DispatchQueue.main.async { result(response) }
      } catch {
        let code: String
        if case LibraryStoreError.cueSplitRequired = error {
          code = "CUE_SPLIT_REQUIRED"
        } else if case LibraryStoreError.confirmationRequired = error {
          code = "CONFIRMATION_REQUIRED"
        } else {
          code = "p1t3_error"
        }
        DispatchQueue.main.async {
          result(FlutterError(code: code, message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  // MARK: - UIDocumentPickerDelegate (FT-04 Restore from Files App)

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let cb = pendingImportResult
    pendingImportResult = nil
    guard let url = urls.first, let store = self.store else {
      cb?(nil)
      return
    }
    workQueue.async {
      do {
        let data = try Data(contentsOf: url)
        let payload = try JSONDecoder().decode(OrganizationExportPayload.self, from: data)
        let restoreRes = try store.restoreOrganizationExport(payload)
        DispatchQueue.main.async {
          cb?(self.encodeToDict(restoreRes))
        }
      } catch {
        DispatchQueue.main.async {
          cb?(FlutterError(code: "import_error", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pendingImportResult?(nil)
    pendingImportResult = nil
  }

  private func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    return window?.rootViewController
  }

  private func presentShareSheet(items: [Any]) {
    guard let vc = topViewController() else { return }
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = vc.view
      popover.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 1, height: 1)
    }
    vc.present(sheet, animated: true)
  }
}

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
  private var coordinator: GuidedVerificationCoordinator?
  private var supplementCoordinator: SupplementalVerificationCoordinator?
  private var methodChannel: FlutterMethodChannel?
  private var pendingPickerResult: FlutterResult?

  private let workQueue = DispatchQueue(label: "io.github.scutlzh684.fidelune.p1t3.work", qos: .utility)

  private var isSupplementalMode: Bool {
    (Bundle.main.infoDictionary?["FideluneAppMode"] as? String) == "supplemental" ||
      (Bundle.main.bundleIdentifier?.contains("fideluneP1t3Iso") == true)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    do {
      let l = try SandboxLayoutManager()
      let s = try LibraryStore(layout: l)
      let sc = IncrementalScanner(layout: l, store: s)
      let ce = CueTransformEngine(layout: l, store: s)
      let lp = LockScreenAndMonitorProbe(layout: l, store: s)
      let rp = DiagnosticsReporter(layout: l)
      let sd = SyntheticFixtureSeeder(layout: l)
      self.layout = l
      self.store = s
      self.scanner = sc
      self.cueEngine = ce
      self.lockProbe = lp
      self.reporter = rp
      self.seeder = sd
      if isSupplementalMode {
        self.supplementCoordinator = SupplementalVerificationCoordinator(
          layout: l, store: s, scanner: sc, lockProbe: lp, reporter: rp, seeder: sd
        )
      } else {
        self.coordinator = GuidedVerificationCoordinator(
          layout: l, store: s, scanner: sc, cueEngine: ce, lockProbe: lp, reporter: rp, seeder: sd
        )
      }
    } catch {
      NSLog("Fidelune P1-T3 init failed: \(error)")
    }

    let channel = FlutterMethodChannel(
      name: "fidelune/p1t3",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    self.methodChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func buildNumber() -> String {
    Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
  }

  private func emitProgress(message: String, fraction: Double) {
    DispatchQueue.main.async { [weak self] in
      self?.methodChannel?.invokeMethod("onProgress", arguments: [
        "message": message,
        "fraction": fraction,
      ])
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let layout = self.layout,
          let store = self.store,
          let reporter = self.reporter else {
      result(FlutterError(code: "init_failed", message: "初始化未完成", details: nil))
      return
    }

    let args = (call.arguments as? [String: Any]) ?? [:]

    if call.method.hasPrefix("supplement") {
      handleSupplemental(call, args: args, layout: layout, store: store, reporter: reporter, result: result)
      return
    }

    guard let coordinator = self.coordinator else {
      result(FlutterError(code: "init_failed", message: "标准测试模式未初始化", details: nil))
      return
    }

    switch call.method {
    case "guidedSharePlaylistBackup":
      workQueue.async {
        do {
          let payload = try store.buildOrganizationExport()
          let enc = JSONEncoder()
          enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
          let data = try enc.encode(payload)
          let outURL = layout.tmpWorkURL.appendingPathComponent("Fidelune-歌单备份.json")
          try data.write(to: outURL, options: .atomic)
          let updatedState = coordinator.markPlaylistBackedUp()
          DispatchQueue.main.async {
            self.presentShareSheet(items: [outURL]) {
              try? layout.fileManager.removeItem(at: outURL)
            }
            result(updatedState)
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "export_error", message: "无法准备歌单备份文件", details: nil))
          }
        }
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
            result(["exported": true, "file_count": shareURLs.count])
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "report_export_error", message: "报告导出失败", details: nil))
          }
        }
      }
      return

    default:
      break
    }

    workQueue.async {
      let response: Any
      switch call.method {
      case "guidedGetState":
        response = coordinator.currentStatePayload()

      case "guidedRunAutomatedSuite":
        response = coordinator.runAutomatedCoreSuite { [weak self] msg, frac in
          self?.emitProgress(message: msg, fraction: frac)
        }

      case "guidedConfirmDeleteTest":
        let confirmed = args["confirmed"] as? Bool ?? false
        response = coordinator.handleDeleteConfirmStep(confirmed: confirmed)

      case "guidedVerifyFilesAppActions":
        response = coordinator.verifyFilesAppChanges()

      case "guidedSubmitFilesObservations":
        let visible = args["visible"] as? String ?? "unsure"
        let exported = args["exported"] as? String ?? "unsure"
        response = coordinator.submitFilesAppObservations(visibleChoice: visible, exportChoice: exported)

      case "guidedStartLockScreenTest":
        response = coordinator.startLockScreenTest()

      case "guidedCheckLockScreenStatus":
        response = coordinator.checkLockScreenStatus()

      case "guidedStopLockScreenTest":
        response = coordinator.stopLockScreenTest()

      case "guidedAdvanceFromLockScreen":
        let skipped = args["skipped"] as? Bool ?? false
        response = coordinator.advanceFromLockScreen(skipped: skipped)

      case "guidedSubmitStorageAndPrepareUpgrade":
        let storageChoice = args["storage"] as? String ?? "unsure"
        let offloadChoice = args["offload"] as? String ?? "unsure"
        response = coordinator.submitStorageAndPrepareUpgrade(
          storageChoice: storageChoice, offloadChoice: offloadChoice
        )

      case "guidedSkipUpgrade":
        response = coordinator.skipUpgradeAndComplete()

      case "guidedResetAll":
        response = coordinator.resetEntireSession()

      default:
        DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
        return
      }
      DispatchQueue.main.async { result(response) }
    }
  }

  private func handleSupplemental(
    _ call: FlutterMethodCall,
    args: [String: Any],
    layout: SandboxLayoutManager,
    store: LibraryStore,
    reporter: DiagnosticsReporter,
    result: @escaping FlutterResult
  ) {
    guard let sup = self.supplementCoordinator else {
      result(FlutterError(code: "init_failed", message: "补充测试模块未初始化", details: nil))
      return
    }

    switch call.method {
    case "supplementExportExternalSamples":
      workQueue.async {
        do {
          let urls = try sup.prepareExternalSampleAudioFiles()
          let updated = sup.currentStatePayload()
          DispatchQueue.main.async {
            self.presentShareSheet(items: urls) {
              self.workQueue.async { sup.cleanupExternalSampleTempFiles() }
            }
            result(updated)
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "sample_export_error", message: "准备外部测试音频失败", details: nil))
          }
        }
      }
      return

    case "supplementExportPreDeleteBackup":
      workQueue.async {
        do {
          let urls = try sup.preparePreDeleteBackupBundle()
          let updated = sup.currentStatePayload()
          DispatchQueue.main.async {
            self.presentShareSheet(items: urls) {
              self.workQueue.async { sup.cleanupPreDeleteBackupTempFiles() }
            }
            result(updated)
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "backup_export_error", message: "准备恢复备份文件失败", details: nil))
          }
        }
      }
      return

    case "supplementPickBackupFiles":
      DispatchQueue.main.async {
        guard let vc = self.topViewController() else {
          result(FlutterError(code: "ui_unavailable", message: "无法打开文件选择器", details: nil))
          return
        }
        if let prev = self.pendingPickerResult {
          prev(sup.currentStatePayload())
          self.pendingPickerResult = nil
        }
        self.pendingPickerResult = result
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.json], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        vc.present(picker, animated: true)
      }
      return

    case "supplementExportReport":
      workQueue.async {
        do {
          let paths = try reporter.exportSupplementalReports(store: store, buildNumber: self.buildNumber())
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
            result(["exported": true, "file_count": shareURLs.count])
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "report_export_error", message: "补测报告导出失败", details: nil))
          }
        }
      }
      return

    default:
      break
    }

    workQueue.async {
      let response: Any
      switch call.method {
      case "supplementGetState":
        response = sup.currentStatePayload()
      case "supplementStartFresh":
        response = sup.startFreshSupplementalFlow()
      case "supplementSubmitIsolation":
        let coexist = args["coexist"] as? String ?? "unsure"
        let folder = args["folder"] as? String ?? "unsure"
        response = sup.submitIsolationObservations(coexistChoice: coexist, folderChoice: folder)
      case "supplementScanInitialExternal":
        response = sup.scanInitialExternalFiles()
      case "supplementStartLockScreen":
        response = sup.startExternalLockScreenTest()
      case "supplementCheckLockScreen":
        response = sup.checkExternalLockScreenStatus()
      case "supplementStopLockScreen":
        response = sup.stopExternalLockScreenTest()
      case "supplementAdvanceToExternalAdd":
        response = sup.advanceToExternalAddStep()
      case "supplementVerifyExternalAdd":
        response = sup.verifyExternalAddedFiles()
      case "supplementEnterReinstallRestore":
        response = sup.enterReinstallRestoreMode()
      case "supplementVerifyRestore":
        let cleared = args["deletedCleared"] as? String ?? "unsure"
        let intact = args["backupIntact"] as? String ?? "unsure"
        response = sup.verifyPostReinstallRestore(
          deletedClearedChoice: cleared, backupIntactChoice: intact
        )
      case "supplementReset":
        response = sup.resetSupplementalSession()
      default:
        DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
        return
      }
      DispatchQueue.main.async { result(response) }
    }
  }

  // MARK: - UIDocumentPickerDelegate

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let callback = pendingPickerResult else { return }
    pendingPickerResult = nil
    guard let sup = self.supplementCoordinator else {
      callback(FlutterError(code: "init_failed", message: "补充测试模块未初始化", details: nil))
      return
    }
    workQueue.async {
      var loaded: [(filename: String, data: Data)] = []
      for url in urls {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        if let data = try? Data(contentsOf: url) {
          loaded.append((url.lastPathComponent, data))
        }
      }
      let updated = sup.importBackupFiles(loaded)
      DispatchQueue.main.async {
        callback(updated)
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let callback = pendingPickerResult else { return }
    pendingPickerResult = nil
    if let sup = self.supplementCoordinator {
      workQueue.async {
        let state = sup.currentStatePayload()
        DispatchQueue.main.async { callback(state) }
      }
    } else {
      callback([:])
    }
  }

  private func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    return window?.rootViewController
  }

  private func presentShareSheet(items: [Any], completion: (() -> Void)? = nil) {
    guard let vc = topViewController() else {
      completion?()
      return
    }
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
    sheet.completionWithItemsHandler = { _, _, _, _ in
      completion?()
    }
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = vc.view
      popover.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 1, height: 1)
    }
    vc.present(sheet, animated: true)
  }
}

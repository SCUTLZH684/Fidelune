import AVFoundation
import Foundation
import UIKit

struct MonitorEvent: Codable {
  let timestamp: String
  let source: String // "NSFilePresenter" | "DispatchSource"
  let event: String
  let detail: String
}

struct LockScreenProbeState: Codable {
  var running: Bool = false
  var startedAt: String?
  var lockedAt: String?
  var unlockedAt: String?
  var track1Path: String?
  var track2Path: String?
  var track1FileProtection: String?
  var track2FileProtection: String?
  var databaseFileProtection: String?
  var track1Completed: Bool = false
  var track1Error: String?
  var lockElapsedAtTrack2OpenSec: Double?
  var protectedDataAvailableAtTrack2Open: Bool?
  var sqliteQueryDuringLockOk: Bool?
  var sqliteQueryDuringLockError: String?
  var track2OpenedOk: Bool?
  var track2OpenError: String?
  var track2Completed: Bool = false
  var track2Error: String?
  var finishedAt: String?
}

final class MusicDirectoryPresenter: NSObject, NSFilePresenter {
  let presentedItemURL: URL?
  let presentedItemOperationQueue: OperationQueue
  private let onEvent: (String, String) -> Void

  init(directoryURL: URL, onEvent: @escaping (String, String) -> Void) {
    self.presentedItemURL = directoryURL
    self.presentedItemOperationQueue = OperationQueue()
    self.presentedItemOperationQueue.maxConcurrentOperationCount = 1
    self.onEvent = onEvent
    super.init()
  }

  func presentedSubitemDidChange(at url: URL) {
    onEvent("presentedSubitemDidChange", url.lastPathComponent)
  }

  func presentedSubitemDidAppear(at url: URL) {
    onEvent("presentedSubitemDidAppear", url.lastPathComponent)
  }

  func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) {
    onEvent("presentedSubitemDidMove", "\(oldURL.lastPathComponent) -> \(newURL.lastPathComponent)")
  }

  func presentedItemDidChange() {
    onEvent("presentedItemDidChange", "Music")
  }
}

final class LockScreenAndMonitorProbe: NSObject, AVAudioPlayerDelegate {
  private let layout: SandboxLayoutManager
  private let store: LibraryStore
  private let lock = NSLock()

  // FT-06 state
  private var player: AVAudioPlayer?
  private var currentTrackIndex = 0
  private var track2URL: URL?
  private var lockTimestamp: Date?
  private var state = LockScreenProbeState()

  // FT-07 monitor state
  private var filePresenter: MusicDirectoryPresenter?
  private var dispatchSource: DispatchSourceFileSystemObject?
  private var watchedFd: Int32 = -1
  private var monitorEvents: [MonitorEvent] = []
  private var monitoringActive = false

  init(layout: SandboxLayoutManager, store: LibraryStore) {
    self.layout = layout
    self.store = store
    super.init()

    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleProtectedDataWillBecomeUnavailable),
      name: UIApplication.protectedDataWillBecomeUnavailableNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleProtectedDataDidBecomeAvailable),
      name: UIApplication.protectedDataDidBecomeAvailableNotification,
      object: nil
    )
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    stopDirectoryMonitors()
    stopPlayback()
  }

  // MARK: - FT-06: FileProtection Inspection & Continuous Lock-Screen Playback

  func inspectProtectionSnapshot() -> [String: Any] {
    var samples: [[String: String]] = []
    if let enumerator = layout.fileManager.enumerator(
      at: layout.musicRootURL, includingPropertiesForKeys: [.isRegularFileKey, .fileProtectionKey]
    ) {
      for case let url as URL in enumerator {
        guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey]),
              vals.isRegularFile == true else { continue }
        let ext = url.pathExtension.lowercased()
        guard SandboxLayoutManager.supportedAudioExtensions.contains(ext) else { continue }
        samples.append([
          "relative_path": layout.relativeMusicPath(for: url) ?? url.lastPathComponent,
          "file_protection": layout.inspectFileProtection(at: url),
        ])
        if samples.count >= 10 { break }
      }
    }
    return [
      "music_dir_protection": layout.inspectFileProtection(at: layout.musicRootURL),
      "database_protection": layout.inspectFileProtection(at: layout.databaseURL),
      "database_wal_protection": layout.inspectFileProtection(
        at: URL(fileURLWithPath: layout.databaseURL.path + "-wal")
      ),
      "artwork_cache_protection": layout.inspectFileProtection(at: layout.artworkCacheURL),
      "is_protected_data_available_now": UIApplication.shared.isProtectedDataAvailable,
      "sample_audio_files": samples,
    ]
  }

  func startLockScreenTwoTrackTest(track1URL: URL, track2URL: URL, volume: Float = 0.05) throws -> LockScreenProbeState {
    stopPlayback()

    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playback, mode: .default, options: [])
    try session.setActive(true)

    let p = try AVAudioPlayer(contentsOf: track1URL)
    p.delegate = self
    p.volume = volume
    guard p.prepareToPlay(), p.play() else {
      throw NSError(
        domain: "FideluneLockScreen", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "AVAudioPlayer failed to start Track 1"]
      )
    }

    lock.lock()
    self.player = p
    self.currentTrackIndex = 1
    self.track2URL = track2URL
    self.lockTimestamp = nil
    self.state = LockScreenProbeState(
      running: true,
      startedAt: ISO8601DateFormatter().string(from: Date()),
      track1Path: layout.relativeMusicPath(for: track1URL) ?? track1URL.lastPathComponent,
      track2Path: layout.relativeMusicPath(for: track2URL) ?? track2URL.lastPathComponent,
      track1FileProtection: layout.inspectFileProtection(at: track1URL),
      track2FileProtection: layout.inspectFileProtection(at: track2URL),
      databaseFileProtection: layout.inspectFileProtection(at: layout.databaseURL)
    )
    let snap = self.state
    lock.unlock()
    return snap
  }

  func startSingleTrackPlayback(url: URL, volume: Float = 0.05) throws {
    stopPlayback()
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playback, mode: .default, options: [])
    try session.setActive(true)
    let p = try AVAudioPlayer(contentsOf: url)
    p.volume = volume
    p.numberOfLoops = 0
    guard p.prepareToPlay(), p.play() else {
      throw NSError(
        domain: "FidelunePlayback", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Failed to start playback for \(url.lastPathComponent)"]
      )
    }
    lock.lock()
    self.player = p
    self.currentTrackIndex = 0
    self.track2URL = nil
    lock.unlock()
  }

  func stopPlayback() {
    lock.lock()
    player?.stop()
    player = nil
    currentTrackIndex = 0
    track2URL = nil
    state.running = false
    lock.unlock()
  }

  func isPlaying() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return player?.isPlaying ?? false
  }

  func currentLockScreenState() -> LockScreenProbeState {
    lock.lock()
    defer { lock.unlock() }
    return state
  }

  @objc private func handleProtectedDataWillBecomeUnavailable() {
    lock.lock()
    lockTimestamp = Date()
    state.lockedAt = ISO8601DateFormatter().string(from: lockTimestamp!)
    lock.unlock()
  }

  @objc private func handleProtectedDataDidBecomeAvailable() {
    lock.lock()
    state.unlockedAt = ISO8601DateFormatter().string(from: Date())
    lock.unlock()
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    lock.lock()
    let idx = currentTrackIndex
    let nextURL = track2URL
    let lockStart = lockTimestamp
    if idx == 1 {
      state.track1Completed = flag
      if !flag { state.track1Error = "Track 1 finished unsuccessfully" }
    } else if idx == 2 {
      state.track2Completed = flag
      if !flag { state.track2Error = "Track 2 finished unsuccessfully" }
      state.running = false
      state.finishedAt = ISO8601DateFormatter().string(from: Date())
      lock.unlock()
      return
    } else {
      lock.unlock()
      return
    }
    lock.unlock()

    // Transition to Track 2 while screen is locked (FT-06 core test: fresh SQLite query + fresh file open!)
    guard idx == 1, let url2 = nextURL else { return }

    let elapsed = lockStart.map { Date().timeIntervalSince($0) }
    let protAvail = UIApplication.shared.isProtectedDataAvailable

    // 1. Test fresh SQLite read while locked
    var sqlOk = false
    var sqlErr: String?
    do {
      _ = try store.quickReadHealthCheck()
      sqlOk = true
    } catch {
      sqlOk = false
      sqlErr = error.localizedDescription
    }

    // 2. Test fresh open + read + playback of Track 2 while locked
    var openOk = false
    var openErr: String?
    do {
      let handle = try FileHandle(forReadingFrom: url2)
      let probeBytes = try handle.read(upToCount: 4096) ?? Data()
      try handle.close()
      if probeBytes.isEmpty {
        throw NSError(
          domain: "FideluneLockScreen", code: 3,
          userInfo: [NSLocalizedDescriptionKey: "Track 2 returned 0 bytes on lock-screen open"]
        )
      }
      let p2 = try AVAudioPlayer(contentsOf: url2)
      p2.delegate = self
      p2.volume = player.volume
      guard p2.prepareToPlay(), p2.play() else {
        throw NSError(
          domain: "FideluneLockScreen", code: 4,
          userInfo: [NSLocalizedDescriptionKey: "AVAudioPlayer failed to start Track 2 while locked"]
        )
      }
      lock.lock()
      self.player = p2
      self.currentTrackIndex = 2
      openOk = true
      lock.unlock()
    } catch {
      openOk = false
      openErr = error.localizedDescription
    }

    lock.lock()
    state.lockElapsedAtTrack2OpenSec = elapsed
    state.protectedDataAvailableAtTrack2Open = protAvail
    state.sqliteQueryDuringLockOk = sqlOk
    state.sqliteQueryDuringLockError = sqlErr
    state.track2OpenedOk = openOk
    state.track2OpenError = openErr
    if !openOk {
      state.running = false
      state.finishedAt = ISO8601DateFormatter().string(from: Date())
    }
    lock.unlock()
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    lock.lock()
    if currentTrackIndex == 1 {
      state.track1Error = error?.localizedDescription ?? "decode error"
    } else if currentTrackIndex == 2 {
      state.track2Error = error?.localizedDescription ?? "decode error"
    }
    state.running = false
    state.finishedAt = ISO8601DateFormatter().string(from: Date())
    lock.unlock()
  }

  // MARK: - FT-07: NSFilePresenter + DispatchSource Directory Monitor Experiment

  func startDirectoryMonitors() -> [String: Any] {
    stopDirectoryMonitors()
    lock.lock()
    monitorEvents.removeAll()
    monitoringActive = true
    lock.unlock()

    let presenter = MusicDirectoryPresenter(directoryURL: layout.musicRootURL) { [weak self] evt, detail in
      self?.recordMonitorEvent(source: "NSFilePresenter", event: evt, detail: detail)
    }
    NSFileCoordinator.addFilePresenter(presenter)

    let fd = open(layout.musicRootURL.path, O_EVTONLY)
    var dsStarted = false
    if fd >= 0 {
      let src = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd,
        eventMask: [.write, .delete, .rename, .extend, .attrib],
        queue: DispatchQueue(label: "io.github.scutlzh684.fidelune.p1t3.vnode")
      )
      src.setEventHandler { [weak self] in
        let flags = src.data
        var names: [String] = []
        if flags.contains(.write) { names.append("write") }
        if flags.contains(.delete) { names.append("delete") }
        if flags.contains(.rename) { names.append("rename") }
        if flags.contains(.extend) { names.append("extend") }
        if flags.contains(.attrib) { names.append("attrib") }
        self?.recordMonitorEvent(
          source: "DispatchSource",
          event: names.joined(separator: "|"),
          detail: "Documents/Music vnode"
        )
      }
      src.setCancelHandler {
        close(fd)
      }
      src.resume()
      lock.lock()
      self.watchedFd = fd
      self.dispatchSource = src
      lock.unlock()
      dsStarted = true
    }

    lock.lock()
    self.filePresenter = presenter
    lock.unlock()

    return [
      "monitoring_active": true,
      "file_presenter_registered": true,
      "dispatch_source_started": dsStarted,
    ]
  }

  func stopDirectoryMonitors() {
    lock.lock()
    let presenter = filePresenter
    let src = dispatchSource
    filePresenter = nil
    dispatchSource = nil
    watchedFd = -1
    monitoringActive = false
    lock.unlock()

    if let p = presenter {
      NSFileCoordinator.removeFilePresenter(p)
    }
    src?.cancel()
  }

  func currentMonitorEvents() -> (active: Bool, events: [MonitorEvent]) {
    lock.lock()
    defer { lock.unlock() }
    return (monitoringActive, monitorEvents)
  }

  private func recordMonitorEvent(source: String, event: String, detail: String) {
    let rec = MonitorEvent(
      timestamp: ISO8601DateFormatter().string(from: Date()),
      source: source,
      event: event,
      detail: detail
    )
    lock.lock()
    monitorEvents.append(rec)
    if monitorEvents.count > 500 {
      monitorEvents.removeFirst(monitorEvents.count - 500)
    }
    lock.unlock()
  }
}

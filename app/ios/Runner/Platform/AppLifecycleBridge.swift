import UIKit

/// 宿主生命周期事件出口；正式运行时转 Pigeon，测试可注入记录器。
protocol AppLifecycleEventSink: AnyObject {
  func onForegroundResumed()
  func onWillEnterBackground()
  func onBackgroundDrainExpiring(taskId: String)
  func onMusicDirDirtyHint()
  func onProtectedDataAvailabilityChanged(available: Bool)
}

/// 将宿主事件经 Pigeon 发回 Dart；Dart 未注册处理器时忽略回执。
final class PigeonLifecycleSink: AppLifecycleEventSink {
  private let api: AppLifecycleFlutterApi

  init(api: AppLifecycleFlutterApi) {
    self.api = api
  }

  func onForegroundResumed() {
    api.onForegroundResumed { _ in }
  }

  func onWillEnterBackground() {
    api.onWillEnterBackground { _ in }
  }

  func onBackgroundDrainExpiring(taskId: String) {
    api.onBackgroundDrainExpiring(taskId: taskId) { _ in }
  }

  func onMusicDirDirtyHint() {
    api.onMusicDirDirtyHint { _ in }
  }

  func onProtectedDataAvailabilityChanged(available: Bool) {
    api.onProtectedDataAvailabilityChanged(available: available) { _ in }
  }
}

/// `AppLifecycleHostApi` 实现（D02）：短后台排空任务、保护数据事件、前后台事件与 Music 根提示监听。
final class AppLifecycleBridge: NSObject, AppLifecycleHostApi {
  /// 过期回调通知 Dart 后的兜底收尾宽限期，避免过期处理器超时被系统终止。
  static let expirationGraceSeconds: TimeInterval = 2.0

  private let layout: SandboxLayoutManager
  private let sink: AppLifecycleEventSink
  private var observerTokens: [NSObjectProtocol] = []
  private var drainTasks: [String: UIBackgroundTaskIdentifier] = [:]
  private var watcher: MusicRootWatcher?
  private var watcherEnabled = false

  init(layout: SandboxLayoutManager, sink: AppLifecycleEventSink) {
    self.layout = layout
    self.sink = sink
    super.init()
    observeLifecycle()
  }

  deinit {
    for token in observerTokens {
      NotificationCenter.default.removeObserver(token)
    }
    watcher?.stop()
    for (_, identifier) in drainTasks where identifier != .invalid {
      UIApplication.shared.endBackgroundTask(identifier)
    }
  }

  private func observeLifecycle() {
    let center = NotificationCenter.default
    let main = OperationQueue.main
    observerTokens.append(
      center.addObserver(
        forName: UIApplication.willEnterForegroundNotification,
        object: nil,
        queue: main
      ) { [weak self] _ in
        self?.handleWillEnterForeground()
      }
    )
    observerTokens.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil,
        queue: main
      ) { [weak self] _ in
        self?.handleDidEnterBackground()
      }
    )
    observerTokens.append(
      center.addObserver(
        forName: UIApplication.protectedDataDidBecomeAvailableNotification,
        object: nil,
        queue: main
      ) { [weak self] _ in
        self?.sink.onProtectedDataAvailabilityChanged(available: true)
      }
    )
    observerTokens.append(
      center.addObserver(
        forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
        object: nil,
        queue: main
      ) { [weak self] _ in
        self?.sink.onProtectedDataAvailabilityChanged(available: false)
      }
    )
  }

  private func handleWillEnterForeground() {
    sink.onForegroundResumed()
    if watcherEnabled && UIApplication.shared.applicationState != .background {
      startWatcherIfNeeded()
    }
  }

  private func handleDidEnterBackground() {
    sink.onWillEnterBackground()
    // G1：监听仅作前台提示，退后台即停止。
    stopWatcher()
  }

  // MARK: - AppLifecycleHostApi

  func beginShortBackgroundDrain(requestId: String, name: String) throws -> BackgroundDrainTask {
    do {
      return try beginDrain(requestId: requestId, name: name)
    } catch let failure as BridgeFailure {
      throw failure.withRequestIdIfMissing(requestId).pigeonError
    }
  }

  func endShortBackgroundDrain(requestId: String, taskId: String) throws {
    do {
      try endDrain(requestId: requestId, taskId: taskId)
    } catch let failure as BridgeFailure {
      throw failure.withRequestIdIfMissing(requestId).pigeonError
    }
  }

  func setMusicRootWatcherEnabled(requestId: String, enabled: Bool) throws {
    do {
      try setWatcher(requestId: requestId, enabled: enabled)
    } catch let failure as BridgeFailure {
      throw failure.withRequestIdIfMissing(requestId).pigeonError
    }
  }

  // MARK: - 可直测核心

  func beginDrain(requestId: String, name: String) throws -> BackgroundDrainTask {
    try BridgeRequest.validate(requestId)
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 64, trimmed == name else {
      throw BridgeFailure(
        kind: .malformedInput,
        retryable: false,
        diagnostic: "后台任务名须为 1～64 字符且不含首尾空白",
        requestId: requestId
      )
    }
    let taskId = BridgeRequest.make()
    var identifier: UIBackgroundTaskIdentifier = .invalid
    identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
      self?.handleDrainExpiration(taskId: taskId)
    }
    guard identifier != .invalid else {
      throw BridgeFailure(
        kind: .unavailable,
        retryable: false,
        diagnostic: "系统拒绝或无法申请短后台任务",
        requestId: requestId
      )
    }
    drainTasks[taskId] = identifier
    return BackgroundDrainTask(taskId: taskId, name: name, startedAtMs: Self.nowMs())
  }

  /// 幂等：任务过期或已结束后再次结束不报错。
  func endDrain(requestId: String, taskId: String) throws {
    try BridgeRequest.validate(requestId)
    endDrainTask(taskId: taskId)
  }

  func setWatcher(requestId: String, enabled: Bool) throws {
    try BridgeRequest.validate(requestId)
    watcherEnabled = enabled
    if enabled && UIApplication.shared.applicationState != .background {
      startWatcherIfNeeded()
    } else {
      stopWatcher()
    }
  }

  /// 系统过期处理器入口：通知 Dart 取消可中断工作，宽限期后兜底结束任务。
  func handleDrainExpiration(taskId: String) {
    guard drainTasks[taskId] != nil else { return }
    sink.onBackgroundDrainExpiring(taskId: taskId)
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.expirationGraceSeconds) { [weak self] in
      self?.endDrainTask(taskId: taskId)
    }
  }

  func isDrainTaskActive(_ taskId: String) -> Bool {
    drainTasks[taskId] != nil
  }

  var isWatchingMusicRoot: Bool {
    watcher != nil
  }

  private func endDrainTask(taskId: String) {
    guard let identifier = drainTasks.removeValue(forKey: taskId) else { return }
    UIApplication.shared.endBackgroundTask(identifier)
  }

  private func startWatcherIfNeeded() {
    guard watcher == nil else { return }
    let watcher = MusicRootWatcher(rootURL: layout.musicRootURL) { [weak self] in
      self?.sink.onMusicDirDirtyHint()
    }
    watcher.start()
    self.watcher = watcher
  }

  private func stopWatcher() {
    watcher?.stop()
    watcher = nil
  }

  private static func nowMs() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded())
  }
}

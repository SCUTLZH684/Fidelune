import Foundation

/// Music 根监听提示（G1：前台仅作提示，不保证深层与后台）。
/// DispatchSource 与 NSFilePresenter 只负责尽早发现变更，真实增量由 D12 快照确认。
final class MusicRootWatcher {
  private static let throttleNanoseconds: UInt64 = 500_000_000

  private let rootURL: URL
  private let onHint: () -> Void
  private let sourceQueue = DispatchQueue(label: "io.github.scutlzh684.fidelune.music-watch")
  private var presenter: MusicRootPresenter?
  private var source: DispatchSourceFileSystemObject?
  private var lastEmitUptimeNs: UInt64 = 0

  init(rootURL: URL, onHint: @escaping () -> Void) {
    self.rootURL = rootURL
    self.onHint = onHint
  }

  deinit {
    stop()
  }

  func start() {
    stop()
    let presenter = MusicRootPresenter(directoryURL: rootURL) { [weak self] in self?.emit() }
    NSFileCoordinator.addFilePresenter(presenter)
    self.presenter = presenter

    let descriptor = open(rootURL.path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor,
      eventMask: [.write, .delete, .rename, .extend, .attrib],
      queue: sourceQueue
    )
    source.setEventHandler { [weak self] in self?.emit() }
    source.setCancelHandler { close(descriptor) }
    source.resume()
    self.source = source
  }

  func stop() {
    if let presenter = presenter {
      NSFileCoordinator.removeFilePresenter(presenter)
      self.presenter = nil
    }
    if let source = source {
      source.cancel()
      self.source = nil
    }
  }

  private func emit() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      let now = DispatchTime.now().uptimeNanoseconds
      if now &- self.lastEmitUptimeNs < Self.throttleNanoseconds { return }
      self.lastEmitUptimeNs = now
      self.onHint()
    }
  }
}

/// 补充根目录子项出现、变更与移动提示，与 DispatchSource 共用节流。
private final class MusicRootPresenter: NSObject, NSFilePresenter {
  let presentedItemURL: URL?
  let presentedItemOperationQueue: OperationQueue
  private let onChange: () -> Void

  init(directoryURL: URL, onChange: @escaping () -> Void) {
    presentedItemURL = directoryURL
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    presentedItemOperationQueue = queue
    self.onChange = onChange
  }

  func presentedItemDidChange() {
    onChange()
  }

  func presentedSubitemDidAppear(at url: URL) {
    onChange()
  }

  func presentedSubitemDidChange(at url: URL) {
    onChange()
  }

  func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) {
    onChange()
  }
}

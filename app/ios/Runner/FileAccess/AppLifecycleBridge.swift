import Foundation
import UIKit

private final class MusicRootFilePresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let onDirty: () -> Void

    init(directoryURL: URL, onDirty: @escaping () -> Void) {
        self.presentedItemURL = directoryURL
        self.presentedItemOperationQueue = OperationQueue()
        self.presentedItemOperationQueue.maxConcurrentOperationCount = 1
        self.onDirty = onDirty
        super.init()
    }

    func presentedSubitemDidChange(at url: URL) { onDirty() }
    func presentedSubitemDidAppear(at url: URL) { onDirty() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onDirty() }
    func presentedItemDidChange() { onDirty() }
}

/// Bridges iOS application lifecycle, protected data availability, background drain tasks,
/// and `Documents/Music/` directory dirty hints (`NSFilePresenter` + `DispatchSource`) to Dart.
final class AppLifecycleBridge: NSObject, AppLifecycleHostApi {
    private let layout: SandboxLayoutManager
    private let flutterApi: AppLifecycleFlutterApi
    private let onForegroundChanged: ((Bool) -> Void)?
    private let onWillEnterBackgroundHook: (() -> Void)?

    private let lock = NSLock()
    private var backgroundTasks: [String: UIBackgroundTaskIdentifier] = [:]
    private var filePresenter: MusicRootFilePresenter?
    private var vnodeSource: DispatchSourceFileSystemObject?
    private var watcherEnabled = false
    private var pendingDirtyHintWorkItem: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    init(
        layout: SandboxLayoutManager,
        flutterApi: AppLifecycleFlutterApi,
        onForegroundChanged: ((Bool) -> Void)? = nil,
        onWillEnterBackgroundHook: (() -> Void)? = nil
    ) {
        self.layout = layout
        self.flutterApi = flutterApi
        self.onForegroundChanged = onForegroundChanged
        self.onWillEnterBackgroundHook = onWillEnterBackgroundHook
        super.init()
        registerLifecycleNotifications()
    }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        stopMusicRootWatcher()
        endAllBackgroundTasks()
    }

    // MARK: - AppLifecycleHostApi

    func beginShortBackgroundDrain(
        name: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                completion(.success(""))
                return
            }
            let token = UUID().uuidString.lowercased()
            let taskId = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                guard let self else { return }
                self.flutterApi.onBackgroundDrainExpiring(taskId: token) { _ in }
                self.finishBackgroundTask(token: token)
            }
            if taskId == .invalid {
                completion(.success(""))
                return
            }
            self.lock.lock()
            self.backgroundTasks[token] = taskId
            self.lock.unlock()
            completion(.success(token))
        }
    }

    func endShortBackgroundDrain(
        taskId: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.finishBackgroundTask(token: taskId)
            completion(.success(()))
        }
    }

    func setMusicRootWatcherEnabled(
        enabled: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        if enabled {
            startMusicRootWatcher()
        } else {
            stopMusicRootWatcher()
        }
        DispatchQueue.main.async { completion(.success(())) }
    }

    // MARK: - System Lifecycle Notifications

    private func registerLifecycleNotifications() {
        let nc = NotificationCenter.default

        observers.append(
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.onForegroundChanged?(true)
                self.flutterApi.onForegroundResumed { _ in }
            }
        )

        observers.append(
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.onForegroundChanged?(true)
            }
        )

        observers.append(
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.onForegroundChanged?(false)
                self.onWillEnterBackgroundHook?()
                self.flutterApi.onWillEnterBackground { _ in }
            }
        )

        observers.append(
            nc.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
                self?.flutterApi.onProtectedDataAvailabilityChanged(isAvailable: true) { _ in }
            }
        )

        observers.append(
            nc.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
                self?.flutterApi.onProtectedDataAvailabilityChanged(isAvailable: false) { _ in }
            }
        )
    }

    // MARK: - NSFilePresenter + DispatchSource Watcher

    private func startMusicRootWatcher() {
        lock.lock()
        if watcherEnabled {
            lock.unlock()
            return
        }
        watcherEnabled = true
        lock.unlock()

        let presenter = MusicRootFilePresenter(directoryURL: layout.musicRootURL) { [weak self] in
            self?.scheduleDirtyHint()
        }
        NSFileCoordinator.addFilePresenter(presenter)

        let fd = open(layout.musicRootURL.path, O_EVTONLY)
        var source: DispatchSourceFileSystemObject?
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend, .attrib],
                queue: DispatchQueue(label: "io.github.scutlzh684.fidelune.musicwatcher", qos: .utility)
            )
            src.setEventHandler { [weak self] in
                self?.scheduleDirtyHint()
            }
            src.setCancelHandler {
                close(fd)
            }
            src.resume()
            source = src
        }

        lock.lock()
        filePresenter = presenter
        vnodeSource = source
        lock.unlock()
    }

    private func stopMusicRootWatcher() {
        lock.lock()
        let presenter = filePresenter
        let source = vnodeSource
        let pending = pendingDirtyHintWorkItem
        filePresenter = nil
        vnodeSource = nil
        pendingDirtyHintWorkItem = nil
        watcherEnabled = false
        lock.unlock()

        pending?.cancel()
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
        }
        source?.cancel()
    }

    private func scheduleDirtyHint() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.watcherEnabled else {
                self.lock.unlock()
                return
            }
            self.pendingDirtyHintWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.flutterApi.onMusicDirDirtyHint { _ in }
            }
            self.pendingDirtyHintWorkItem = item
            self.lock.unlock()
            // Coalesce bursty vnode/presenter hints over 300 ms before notifying Dart.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
        }
    }

    // MARK: - Background Task Helpers

    private func finishBackgroundTask(token: String) {
        guard !token.isEmpty else { return }
        lock.lock()
        let bgId = backgroundTasks.removeValue(forKey: token)
        lock.unlock()
        if let bgId, bgId != .invalid {
            UIApplication.shared.endBackgroundTask(bgId)
        }
    }

    private func endAllBackgroundTasks() {
        lock.lock()
        let all = Array(backgroundTasks.values)
        backgroundTasks.removeAll()
        lock.unlock()
        DispatchQueue.main.async {
            for bgId in all where bgId != .invalid {
                UIApplication.shared.endBackgroundTask(bgId)
            }
        }
    }
}

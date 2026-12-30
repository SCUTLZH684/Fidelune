import Foundation
import UIKit
import XCTest

@testable import Runner

private func makeTempContainer() throws -> URL {
  let url = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("fidelune-d02-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

private final class RecordingLifecycleSink: AppLifecycleEventSink {
  var foregroundCount = 0
  var backgroundCount = 0
  var expiringTaskIds: [String] = []
  var hintCount = 0
  var protectionEvents: [Bool] = []
  var onForeground: (() -> Void)?
  var onBackground: (() -> Void)?
  var onExpiring: (() -> Void)?
  var onHint: (() -> Void)?
  var onProtection: (() -> Void)?

  func onForegroundResumed() {
    foregroundCount += 1
    onForeground?()
  }

  func onWillEnterBackground() {
    backgroundCount += 1
    onBackground?()
  }

  func onBackgroundDrainExpiring(taskId: String) {
    expiringTaskIds.append(taskId)
    onExpiring?()
  }

  func onMusicDirDirtyHint() {
    hintCount += 1
    onHint?()
  }

  func onProtectedDataAvailabilityChanged(available: Bool) {
    protectionEvents.append(available)
    onProtection?()
  }
}

final class RunnerTests: XCTestCase {
  func testSandboxLayoutBuildsPartitionsBackupExclusionAndReadme() throws {
    let root = try makeTempContainer()
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let layout = SandboxLayoutManager(containerURL: root)
    try layout.prepare()

    let fm = FileManager.default
    let directories = [
      layout.documentsURL,
      layout.musicRootURL,
      layout.appSupportURL,
      layout.diagnosticsURL,
      layout.importedLyricsURL,
      layout.deleteStagingURL,
      layout.cueStagingURL,
      layout.migrationStagingURL,
      layout.cachesRootURL,
      layout.artworkCacheURL,
      layout.tmpWorkURL,
      layout.tmpJobsURL,
    ]
    for directory in directories {
      var isDirectory: ObjCBool = false
      XCTAssertTrue(fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), directory.path)
      XCTAssertTrue(isDirectory.boolValue, directory.path)
    }
    XCTAssertEqual(
      layout.musicRootURL.path,
      root.appendingPathComponent("Documents/Music").path
    )
    XCTAssertEqual(layout.databaseURL.lastPathComponent, "library.sqlite")
    XCTAssertTrue(layout.isExcludedFromBackup(layout.musicRootURL))
    XCTAssertTrue(layout.isExcludedFromBackup(layout.deleteStagingURL))
    XCTAssertTrue(layout.isExcludedFromBackup(layout.cueStagingURL))
    XCTAssertTrue(layout.isExcludedFromBackup(layout.migrationStagingURL))
    XCTAssertFalse(layout.isExcludedFromBackup(layout.appSupportURL))

    let readmeURL = layout.musicRootURL.appendingPathComponent(SandboxLayoutManager.musicReadmeName)
    XCTAssertTrue(fm.fileExists(atPath: readmeURL.path))

    let appSupportProtection = layout.appSupportProtection
    let artworkProtection = layout.artworkCacheProtection
    XCTAssertNotEqual(appSupportProtection, "missing")
    XCTAssertNotEqual(appSupportProtection, "unavailable")
    XCTAssertNotEqual(artworkProtection, "missing")
    XCTAssertNotEqual(artworkProtection, "unavailable")
    print("D02 evidence: appSupportProtection=\(appSupportProtection) artworkCacheProtection=\(artworkProtection)")

    // 幂等且不覆盖用户改写的说明文件
    try "custom note".write(to: readmeURL, atomically: true, encoding: .utf8)
    try layout.prepare()
    XCTAssertEqual(try String(contentsOf: readmeURL, encoding: .utf8), "custom note")
  }

  func testMusicPathGuardRejectsUnsafeLexicalForms() {
    let rejecting = [
      "/etc/passwd",
      "../outside.flac",
      "a/../../b.flac",
      "a/./b.flac",
      "a//b.flac",
      "a/",
      "",
      "a\0b.flac",
      "a\\b.flac",
      "C:/Music/a.flac",
      "C:a.flac",
      "//server/share/a.flac",
      ".",
      "..",
    ]
    for input in rejecting {
      XCTAssertThrowsError(try MusicPathGuard.lexicalSegments(of: input), input) { error in
        guard let failure = error as? BridgeFailure else {
          return XCTFail("expected BridgeFailure for \(input), got \(error)")
        }
        XCTAssertEqual(failure.kind, .invalidPath, input)
        XCTAssertFalse(failure.retryable, input)
        XCTAssertEqual(failure.relativePath, input)
        XCTAssertNotNil(failure.diagnostic)
      }
    }
    XCTAssertThrowsError(try MusicPathGuard.lexicalSegments(of: "")) { error in
      XCTAssertEqual((error as? BridgeFailure)?.kind, .invalidPath)
    }
    XCTAssertEqual(try MusicPathGuard.lexicalSegments(of: "", allowRoot: true), [])
    XCTAssertEqual(
      try MusicPathGuard.lexicalSegments(of: "专辑/CD1/01.flac"),
      ["专辑", "CD1", "01.flac"]
    )
    XCTAssertEqual(
      try MusicPathGuard.lexicalSegments(of: "01 - Live: Take 2.flac"),
      ["01 - Live: Take 2.flac"],
      "非前缀冒号不是卷前缀"
    )
  }

  func testMusicPathGuardRejectsNormalizationCollisionAndPreservesActualSpelling() throws {
    let nfc = "caf\u{00E9}.flac"
    let nfd = "cafe\u{0301}.flac"
    XCTAssertEqual(nfd.precomposedStringWithCanonicalMapping, nfc)

    XCTAssertEqual(
      try MusicPathGuard.matchExistingEntry(
        named: nfc,
        in: ["other.flac", nfd],
        reportedPath: "Album/\(nfc)"
      ),
      nfd
    )
    XCTAssertNil(
      try MusicPathGuard.matchExistingEntry(named: "none.flac", in: [nfd], reportedPath: "none.flac")
    )
    XCTAssertThrowsError(
      try MusicPathGuard.matchExistingEntry(
        named: nfc,
        in: [nfc, nfd],
        reportedPath: "Album/\(nfc)"
      )
    ) { error in
      let failure = error as? BridgeFailure
      XCTAssertEqual(failure?.kind, .conflict)
      XCTAssertFalse(failure?.retryable ?? true)
      XCTAssertEqual(failure?.relativePath, "Album/\(nfc)")
      XCTAssertNotNil(failure?.diagnostic)
    }

    let root = try makeTempContainer()
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let layout = SandboxLayoutManager(containerURL: root)
    try layout.prepare()
    let fm = FileManager.default
    let album = layout.musicRootURL.appendingPathComponent("Album", isDirectory: true)
    try fm.createDirectory(at: album, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: album.appendingPathComponent(nfd))

    let guardInstance = MusicPathGuard(layout: layout)
    let resolved = try guardInstance.resolve("Album/\(nfc)")
    XCTAssertTrue(resolved.exists)
    XCTAssertEqual(resolved.relativePath, "Album/\(nfd)")
    XCTAssertEqual(resolved.normalizedPath, "Album/\(nfc)")
    XCTAssertEqual(resolved.url.lastPathComponent, nfd)

    let missing = try guardInstance.resolve("Album/missing/new.flac")
    XCTAssertFalse(missing.exists)
    XCTAssertEqual(missing.relativePath, "Album/missing/new.flac")
    XCTAssertEqual(missing.normalizedPath, "Album/missing/new.flac")

    let rootLink = layout.musicRootURL.appendingPathComponent("escape")
    try fm.createSymbolicLink(at: rootLink, withDestinationURL: layout.documentsURL)
    try fm.createSymbolicLink(
      at: album.appendingPathComponent("inner"),
      withDestinationURL: album
    )
    for input in ["escape/outside.flac", "escape", "Album/inner/\(nfd)"] {
      XCTAssertThrowsError(try guardInstance.resolve(input), input) { error in
        let failure = error as? BridgeFailure
        XCTAssertEqual(failure?.kind, .invalidPath, input)
        XCTAssertEqual(failure?.relativePath, input)
      }
    }
    XCTAssertThrowsError(try guardInstance.resolve("Album/\(nfc)/tail")) { error in
      let failure = error as? BridgeFailure
      XCTAssertEqual(failure?.kind, .invalidPath)
      XCTAssertEqual(failure?.diagnostic, "中间段不是目录")
    }
  }

  func testSandboxLayoutRejectsSymlinkedMusicRoot() throws {
    let root = try makeTempContainer()
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    try fm.createDirectory(
      at: root.appendingPathComponent("Documents"),
      withIntermediateDirectories: true
    )
    let outside = root.appendingPathComponent("Outside", isDirectory: true)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
      at: root.appendingPathComponent("Documents/Music"),
      withDestinationURL: outside
    )

    let layout = SandboxLayoutManager(containerURL: root)
    XCTAssertThrowsError(try layout.prepare()) { error in
      XCTAssertEqual((error as? BridgeFailure)?.kind, .invalidPath)
    }
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path).count, 0)
    XCTAssertThrowsError(try MusicPathGuard(layout: layout).resolve("a.flac")) { error in
      XCTAssertEqual((error as? BridgeFailure)?.kind, .invalidPath)
    }
  }

  func testFileIdentityInspectorReportsNativeIdentity() throws {
    let root = try makeTempContainer()
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let layout = SandboxLayoutManager(containerURL: root)
    try layout.prepare()
    let fm = FileManager.default
    let sub = layout.musicRootURL.appendingPathComponent("Dir", isDirectory: true)
    try fm.createDirectory(at: sub, withIntermediateDirectories: true)
    let fileURL = sub.appendingPathComponent("track.flac")
    try Data(repeating: 7, count: 11).write(to: fileURL)

    let inspector = FileIdentityInspector(layout: layout)
    let requestId = BridgeRequest.make()
    let identity = try inspector.inspect("Dir/track.flac", requestId: requestId)
    XCTAssertTrue(identity.exists)
    XCTAssertFalse(identity.isDirectory)
    XCTAssertTrue(identity.isRegularFile)
    XCTAssertEqual(identity.sizeBytes, 11)
    XCTAssertEqual(identity.relativePath, "Dir/track.flac")
    XCTAssertEqual(identity.normalizedPath, "Dir/track.flac")
    let nowNs = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
    XCTAssertGreaterThan(identity.mtimeNs, nowNs - 60_000_000_000)
    XCTAssertLessThanOrEqual(identity.mtimeNs, nowNs + 1_000_000_000)

    let second = try inspector.inspect("Dir/track.flac", requestId: requestId)
    XCTAssertEqual(identity.fileResourceId, second.fileResourceId)
    XCTAssertEqual(identity.documentId, second.documentId)
    XCTAssertEqual(identity.generationId, second.generationId)
    print("D02 evidence: identity=\(identity)")

    let directory = try inspector.inspect("Dir", requestId: requestId)
    XCTAssertTrue(directory.exists)
    XCTAssertTrue(directory.isDirectory)
    XCTAssertFalse(directory.isRegularFile)
    XCTAssertEqual(directory.sizeBytes, 0)

    let missing = try inspector.inspect("Dir/missing.flac", requestId: requestId)
    XCTAssertFalse(missing.exists)
    XCTAssertEqual(missing.sizeBytes, 0)
    XCTAssertEqual(missing.mtimeNs, 0)
    XCTAssertNil(missing.documentId)

    XCTAssertThrowsError(try inspector.inspect("../escape", requestId: requestId)) { error in
      let failure = error as? BridgeFailure
      XCTAssertEqual(failure?.kind, .invalidPath)
      XCTAssertEqual(failure?.requestId, requestId)
    }
  }

  func testBridgeFailureWireFormatAndRequestValidation() {
    let requestId = BridgeRequest.make()
    XCTAssertTrue(BridgeRequest.isValid(requestId))
    XCTAssertFalse(BridgeRequest.isValid(requestId.uppercased()))
    XCTAssertFalse(BridgeRequest.isValid("550e8400-e29b-11d4-a716-446655440000"))
    XCTAssertFalse(BridgeRequest.isValid("550e8400-e29b-41d4-c716-446655440000"))
    XCTAssertFalse(BridgeRequest.isValid("not-a-uuid"))

    let failure = BridgeFailure(
      kind: .insufficientSpace,
      retryable: true,
      relativePath: "a/b.flac",
      diagnostic: "disk full",
      requestId: requestId
    )
    let pigeonError = failure.pigeonError
    XCTAssertEqual(pigeonError.code, "insufficientSpace")
    XCTAssertEqual(pigeonError.message, "disk full")
    let details = pigeonError.details as? [String: Any]
    XCTAssertEqual(details?["retryable"] as? Bool, true)
    XCTAssertEqual(details?["relativePath"] as? String, "a/b.flac")
    XCTAssertEqual(details?["diagnostic"] as? String, "disk full")
    XCTAssertEqual(details?["requestId"] as? String, requestId)

    let nulPath = BridgeFailure(
      kind: .invalidPath,
      retryable: false,
      relativePath: "a\0b.flac",
      diagnostic: "路径包含 NUL",
      requestId: requestId
    )
    let nulDetails = nulPath.pigeonError.details as? [String: Any]
    XCTAssertEqual(nulDetails?["relativePath"] as? String, "a\\0b.flac")
    XCTAssertEqual(nulPath.pigeonError.message, "路径包含 NUL")

    let space = BridgeFailure.fromFileError(
      NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
    )
    XCTAssertEqual(space.kind, .insufficientSpace)
    XCTAssertTrue(space.retryable)

    let permission = BridgeFailure.fromFileError(
      NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
    )
    XCTAssertEqual(permission.kind, .permissionDenied)
    XCTAssertFalse(permission.retryable)

    let generic = BridgeFailure.fromFileError(
      NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError)
    )
    XCTAssertEqual(generic.kind, .ioFailure)
    XCTAssertTrue(generic.retryable)
  }

  func testSandboxFileBridgeRoundTripAndErrors() throws {
    let root = try makeTempContainer()
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let bridge = SandboxFileBridge(containerURL: root)
    let requestId = BridgeRequest.make()
    let expectedProtectedDataAvailable = UIApplication.shared.isProtectedDataAvailable

    let layoutExpectation = expectation(description: "layout")
    bridge.initializeSandboxLayout(requestId: requestId) { result in
      switch result {
      case .success(let info):
        XCTAssertEqual(info.containerPath, root.standardizedFileURL.path)
        XCTAssertTrue(info.musicRootPath.hasSuffix("/Documents/Music"))
        XCTAssertTrue(info.musicExcludedFromBackup)
        XCTAssertFalse(info.appSupportProtection.isEmpty)
        XCTAssertEqual(info.protectedDataAvailable, expectedProtectedDataAvailable)
      case .failure(let error):
        XCTFail("unexpected failure: \(error)")
      }
      layoutExpectation.fulfill()
    }
    wait(for: [layoutExpectation], timeout: 5)

    let badIdExpectation = expectation(description: "bad request id")
    bridge.initializeSandboxLayout(requestId: "not-a-uuid") { result in
      if case .failure(let error) = result, let pigeonError = error as? PigeonError {
        XCTAssertEqual(pigeonError.code, "malformedInput")
        let details = pigeonError.details as? [String: Any]
        XCTAssertEqual(details?["retryable"] as? Bool, false)
      } else {
        XCTFail("expected malformedInput, got \(result)")
      }
      badIdExpectation.fulfill()
    }
    wait(for: [badIdExpectation], timeout: 5)

    let pathExpectation = expectation(description: "invalid path")
    bridge.inspectFileIdentity(requestId: requestId, relativePath: "../escape.flac") { result in
      if case .failure(let error) = result, let pigeonError = error as? PigeonError {
        XCTAssertEqual(pigeonError.code, "invalidPath")
        let details = pigeonError.details as? [String: Any]
        XCTAssertEqual(details?["retryable"] as? Bool, false)
        XCTAssertEqual(details?["relativePath"] as? String, "../escape.flac")
        XCTAssertEqual(details?["requestId"] as? String, requestId)
      } else {
        XCTFail("expected invalidPath, got \(result)")
      }
      pathExpectation.fulfill()
    }
    wait(for: [pathExpectation], timeout: 5)

    let fileURL = root.appendingPathComponent("Documents/Music/probe.flac")
    try Data([9]).write(to: fileURL)
    let identityExpectation = expectation(description: "identity")
    bridge.inspectFileIdentity(requestId: requestId, relativePath: "probe.flac") { result in
      switch result {
      case .success(let identity):
        XCTAssertTrue(identity.exists)
        XCTAssertEqual(identity.sizeBytes, 1)
        XCTAssertEqual(identity.relativePath, "probe.flac")
      case .failure(let error):
        XCTFail("unexpected failure: \(error)")
      }
      identityExpectation.fulfill()
    }
    wait(for: [identityExpectation], timeout: 5)
  }

  func testLifecycleEventsDrainTasksAndWatcher() throws {
    let root = try makeTempContainer()
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let layout = SandboxLayoutManager(containerURL: root)
    try layout.prepare()
    let sink = RecordingLifecycleSink()
    let bridge = AppLifecycleBridge(layout: layout, sink: sink)
    let requestId = BridgeRequest.make()

    let protectionUnavailable = expectation(description: "protected unavailable")
    var protectionUnavailableFired = false
    sink.onProtection = {
      if !protectionUnavailableFired, sink.protectionEvents == [false] {
        protectionUnavailableFired = true
        protectionUnavailable.fulfill()
      }
    }
    NotificationCenter.default.post(
      name: UIApplication.protectedDataWillBecomeUnavailableNotification,
      object: nil
    )
    wait(for: [protectionUnavailable], timeout: 2)

    let protectionAvailable = expectation(description: "protected available")
    var protectionAvailableFired = false
    sink.onProtection = {
      if !protectionAvailableFired, sink.protectionEvents == [false, true] {
        protectionAvailableFired = true
        protectionAvailable.fulfill()
      }
    }
    NotificationCenter.default.post(
      name: UIApplication.protectedDataDidBecomeAvailableNotification,
      object: nil
    )
    wait(for: [protectionAvailable], timeout: 2)
    XCTAssertEqual(sink.protectionEvents, [false, true])

    let background = expectation(description: "background")
    var backgroundFired = false
    sink.onBackground = {
      if !backgroundFired {
        backgroundFired = true
        background.fulfill()
      }
    }
    NotificationCenter.default.post(
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    wait(for: [background], timeout: 2)
    XCTAssertEqual(sink.backgroundCount, 1)

    let foreground = expectation(description: "foreground")
    var foregroundFired = false
    sink.onForeground = {
      if !foregroundFired {
        foregroundFired = true
        foreground.fulfill()
      }
    }
    NotificationCenter.default.post(
      name: UIApplication.willEnterForegroundNotification,
      object: nil
    )
    wait(for: [foreground], timeout: 2)
    XCTAssertEqual(sink.foregroundCount, 1)

    let task = try bridge.beginDrain(requestId: requestId, name: "d02-drain")
    XCTAssertTrue(BridgeRequest.isValid(task.taskId))
    XCTAssertEqual(task.name, "d02-drain")
    XCTAssertGreaterThan(task.startedAtMs, 0)
    XCTAssertTrue(bridge.isDrainTaskActive(task.taskId))
    try bridge.endDrain(requestId: requestId, taskId: task.taskId)
    XCTAssertFalse(bridge.isDrainTaskActive(task.taskId))
    XCTAssertNoThrow(try bridge.endDrain(requestId: requestId, taskId: task.taskId))

    XCTAssertThrowsError(try bridge.beginDrain(requestId: "bad", name: "drain")) { error in
      XCTAssertEqual((error as? BridgeFailure)?.kind, .malformedInput)
    }
    XCTAssertThrowsError(try bridge.beginDrain(requestId: requestId, name: "  ")) { error in
      XCTAssertEqual((error as? BridgeFailure)?.kind, .malformedInput)
    }

    let expiring = expectation(description: "expiring")
    var expiringFired = false
    sink.onExpiring = {
      if !expiringFired {
        expiringFired = true
        expiring.fulfill()
      }
    }
    let expiringTask = try bridge.beginDrain(requestId: requestId, name: "d02-expiring")
    bridge.handleDrainExpiration(taskId: expiringTask.taskId)
    wait(for: [expiring], timeout: 2)
    XCTAssertEqual(sink.expiringTaskIds, [expiringTask.taskId])
    XCTAssertTrue(bridge.isDrainTaskActive(expiringTask.taskId))
    let graceEnd = expectation(description: "grace end")
    DispatchQueue.main.asyncAfter(deadline: .now() + AppLifecycleBridge.expirationGraceSeconds + 0.5) {
      graceEnd.fulfill()
    }
    wait(for: [graceEnd], timeout: 6)
    XCTAssertFalse(bridge.isDrainTaskActive(expiringTask.taskId))

    let hint = expectation(description: "dirty hint")
    var hintFired = false
    sink.onHint = {
      if !hintFired {
        hintFired = true
        hint.fulfill()
      }
    }
    try bridge.setWatcher(requestId: requestId, enabled: true)
    XCTAssertTrue(bridge.isWatchingMusicRoot)
    try Data([1]).write(to: layout.musicRootURL.appendingPathComponent("watch-probe.flac"))
    wait(for: [hint], timeout: 5)
    XCTAssertGreaterThanOrEqual(sink.hintCount, 1)

    let backgroundAgain = expectation(description: "background again")
    var backgroundAgainFired = false
    sink.onBackground = {
      if !backgroundAgainFired {
        backgroundAgainFired = true
        backgroundAgain.fulfill()
      }
    }
    NotificationCenter.default.post(
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    wait(for: [backgroundAgain], timeout: 2)
    XCTAssertFalse(bridge.isWatchingMusicRoot, "退后台停止目录监听")

    let foregroundAgain = expectation(description: "foreground again")
    var foregroundAgainFired = false
    sink.onForeground = {
      if !foregroundAgainFired {
        foregroundAgainFired = true
        foregroundAgain.fulfill()
      }
    }
    NotificationCenter.default.post(
      name: UIApplication.willEnterForegroundNotification,
      object: nil
    )
    wait(for: [foregroundAgain], timeout: 2)
    XCTAssertTrue(bridge.isWatchingMusicRoot, "回前台且开关仍开启时恢复监听")

    try bridge.setWatcher(requestId: requestId, enabled: false)
    XCTAssertFalse(bridge.isWatchingMusicRoot)
  }

  func testInfoPlistPublishesDocumentsToFilesApp() {
    let info = Bundle.main.infoDictionary
    XCTAssertEqual(info?["UIFileSharingEnabled"] as? Bool, true)
    XCTAssertEqual(info?["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
  }
}

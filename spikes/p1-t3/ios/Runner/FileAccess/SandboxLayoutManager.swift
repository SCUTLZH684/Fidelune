import CryptoKit
import Foundation

struct DirectorySizeMetrics: Codable {
  let logicalBytes: Int64
  let allocatedBytes: Int64
  let fileCount: Int
}

struct StorageSnapshot: Codable {
  let timestamp: String
  let label: String
  let music: DirectorySizeMetrics
  let appSupport: DirectorySizeMetrics
  let caches: DirectorySizeMetrics
  let tmpWork: DirectorySizeMetrics
  let rawAudioBytes: Int64
  let dupAudioBytes: Int64
  let extraBytes: Int64
  let overheadPercent: Double
  let documentsLeakedInternalFiles: [String]
  let musicExcludedFromBackup: Bool
  let availableDiskBytes: Int64
  let artworkCacheFileCount: Int
}

final class SandboxLayoutManager {
  static let supportedAudioExtensions: Set<String> = [
    "flac", "wav", "m4a", "alac", "mp3", "aac", "aif", "aiff", "caf"
  ]
  static let cueExtension = "cue"
  static let musicReadmeName = "README-Fidelune-Music.txt"

  let fileManager: FileManager
  let documentsURL: URL
  let musicRootURL: URL
  let appSupportURL: URL
  let databaseURL: URL
  let cachesRootURL: URL
  let artworkCacheURL: URL
  let tmpWorkURL: URL
  let diagnosticsURL: URL
  private let containerRootPath: String

  init(customRootURL: URL? = nil, fileManager: FileManager = .default) throws {
    self.fileManager = fileManager
    if let customRoot = customRootURL {
      self.containerRootPath = customRoot.standardizedFileURL.path
      self.documentsURL = customRoot.appendingPathComponent("Documents", isDirectory: true)
      self.appSupportURL = customRoot
        .appendingPathComponent("Library/Application Support/Fidelune", isDirectory: true)
      self.cachesRootURL = customRoot
        .appendingPathComponent("Library/Caches/Fidelune", isDirectory: true)
      self.tmpWorkURL = customRoot
        .appendingPathComponent("tmp/fidelune-work", isDirectory: true)
    } else {
      let docs = try fileManager.url(
        for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      )
      let support = try fileManager.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appendingPathComponent("Fidelune", isDirectory: true)
      let caches = try fileManager.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appendingPathComponent("Fidelune", isDirectory: true)
      let tmp = fileManager.temporaryDirectory
        .appendingPathComponent("fidelune-work", isDirectory: true)

      self.documentsURL = docs
      self.appSupportURL = support
      self.cachesRootURL = caches
      self.tmpWorkURL = tmp
      self.containerRootPath = docs.deletingLastPathComponent().standardizedFileURL.path
    }

    self.musicRootURL = documentsURL.appendingPathComponent("Music", isDirectory: true)
    self.databaseURL = appSupportURL.appendingPathComponent("library.sqlite", isDirectory: false)
    self.artworkCacheURL = cachesRootURL.appendingPathComponent("artwork", isDirectory: true)
    self.diagnosticsURL = appSupportURL.appendingPathComponent("diagnostics", isDirectory: true)

    try prepareLayout()
  }

  func prepareLayout() throws {
    let dirs = [
      documentsURL,
      musicRootURL,
      appSupportURL,
      cachesRootURL,
      artworkCacheURL,
      tmpWorkURL,
      diagnosticsURL,
    ]
    for dir in dirs {
      try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // Ensure Documents/Music/ is excluded from iCloud device backups.
    var musicURL = musicRootURL
    var resourceValues = URLResourceValues()
    resourceValues.isExcludedFromBackup = true
    try musicURL.setResourceValues(resourceValues)

    // Place tiny README in Documents/Music/ so iOS Files app always surfaces the folder.
    let readmeURL = musicRootURL.appendingPathComponent(Self.musicReadmeName)
    if !fileManager.fileExists(atPath: readmeURL.path) {
      let content = """
        Fidelune P1-T3 Music Root (Documents/Music/)
        Place lossless/compressed music folders here via iOS Files app or USB File Sharing.
        Excluded from iCloud backup by default. Ignored by scanner.
        """
      try content.data(using: .utf8)?.write(to: readmeURL, options: .atomic)
    }

    // Enforce completeUntilFirstUserAuthentication on internal data & cache directories
    // so lock-screen continuous playback can read SQLite and artwork cleanly.
    let protectedDirs = [appSupportURL, cachesRootURL, artworkCacheURL, diagnosticsURL]
    for dir in protectedDirs {
      try? fileManager.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: dir.path
      )
    }

    // Clean any orphaned transient work artifacts left by an interrupted CUE transform.
    cleanupOrphanTempWork()
  }

  func enforceDatabaseProtection() {
    let paths = [
      databaseURL.path,
      databaseURL.path + "-wal",
      databaseURL.path + "-shm",
    ]
    for p in paths where fileManager.fileExists(atPath: p) {
      try? fileManager.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: p
      )
    }
  }

  func isMusicExcludedFromBackup() -> Bool {
    let values = try? musicRootURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
    return values?.isExcludedFromBackup ?? false
  }

  func cleanupOrphanTempWork() {
    guard let entries = try? fileManager.contentsOfDirectory(
      at: tmpWorkURL, includingPropertiesForKeys: nil
    ) else {
      return
    }
    for entry in entries {
      try? fileManager.removeItem(at: entry)
    }
  }

  func clearTemporaryCaches() throws -> [String: Any] {
    let beforeCaches = measureDirectory(artworkCacheURL)
    let beforeTmp = measureDirectory(tmpWorkURL)
    if let items = try? fileManager.contentsOfDirectory(at: cachesRootURL, includingPropertiesForKeys: nil) {
      for item in items {
        try fileManager.removeItem(at: item)
      }
    }
    try fileManager.createDirectory(at: artworkCacheURL, withIntermediateDirectories: true)
    try? fileManager.setAttributes(
      [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
      ofItemAtPath: artworkCacheURL.path
    )
    cleanupOrphanTempWork()
    let afterCaches = measureDirectory(cachesRootURL)
    let afterTmp = measureDirectory(tmpWorkURL)
    return [
      "before_caches_bytes": beforeCaches.logicalBytes,
      "before_tmp_bytes": beforeTmp.logicalBytes,
      "after_caches_bytes": afterCaches.logicalBytes,
      "after_tmp_bytes": afterTmp.logicalBytes,
    ]
  }

  func relativeMusicPath(for fileURL: URL) -> String? {
    let base = musicRootURL.standardizedFileURL.path
    let target = fileURL.standardizedFileURL.path
    let prefix = base.hasSuffix("/") ? base : base + "/"
    guard target.hasPrefix(prefix) else { return nil }
    let rel = String(target.dropFirst(prefix.count))
    return rel.isEmpty ? nil : rel
  }

  func musicFileURL(forRelativePath relativePath: String) -> URL {
    let cleaned = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
    return musicRootURL.appendingPathComponent(cleaned, isDirectory: false)
  }

  func sanitizedPath(_ url: URL) -> String {
    let p = url.standardizedFileURL.path
    if p.hasPrefix(containerRootPath) {
      return "<CONTAINER>" + String(p.dropFirst(containerRootPath.count))
    }
    return p
  }

  func inspectFileProtection(at url: URL) -> String {
    guard fileManager.fileExists(atPath: url.path) else { return "missing" }
    if let vals = try? url.resourceValues(forKeys: [.fileProtectionKey]),
       let prot = vals.fileProtection {
      return prot.rawValue
    }
    if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
       let prot = attrs[.protectionKey] as? FileProtectionType {
      return prot.rawValue
    }
    return "unknown"
  }

  func availableDiskCapacityBytes() -> Int64 {
    if let vals = try? musicRootURL.resourceValues(
      forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
    ) {
      if let imp = vals.volumeAvailableCapacityForImportantUsage, imp > 0 {
        return imp
      }
      if let cap = vals.volumeAvailableCapacity, cap > 0 {
        return Int64(cap)
      }
    }
    if let attrs = try? fileManager.attributesOfFileSystem(forPath: musicRootURL.path),
       let free = attrs[.systemFreeSize] as? NSNumber {
      return free.int64Value
    }
    return 0
  }

  func measureDirectory(_ dir: URL) -> DirectorySizeMetrics {
    guard fileManager.fileExists(atPath: dir.path) else {
      return DirectorySizeMetrics(logicalBytes: 0, allocatedBytes: 0, fileCount: 0)
    }
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey,
      .fileSizeKey,
      .totalFileAllocatedSizeKey,
      .fileAllocatedSizeKey,
    ]
    guard let enumerator = fileManager.enumerator(
      at: dir,
      includingPropertiesForKeys: Array(keys),
      options: [],
      errorHandler: nil
    ) else {
      return DirectorySizeMetrics(logicalBytes: 0, allocatedBytes: 0, fileCount: 0)
    }
    var logical: Int64 = 0
    var allocated: Int64 = 0
    var count = 0
    for case let url as URL in enumerator {
      guard let vals = try? url.resourceValues(forKeys: keys),
            vals.isRegularFile == true else { continue }
      let sz = Int64(vals.fileSize ?? 0)
      let alloc = Int64(vals.totalFileAllocatedSize ?? vals.fileAllocatedSize ?? Int(sz))
      logical += sz
      allocated += alloc
      count += 1
    }
    return DirectorySizeMetrics(logicalBytes: logical, allocatedBytes: allocated, fileCount: count)
  }

  private func measureRawAudioAndCueBytes(in dir: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
    guard let enumerator = fileManager.enumerator(
      at: dir, includingPropertiesForKeys: Array(keys), options: [], errorHandler: nil
    ) else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      guard let vals = try? url.resourceValues(forKeys: keys),
            vals.isRegularFile == true else { continue }
      let ext = url.pathExtension.lowercased()
      if Self.supportedAudioExtensions.contains(ext) || ext == Self.cueExtension {
        total += Int64(vals.fileSize ?? 0)
      }
    }
    return total
  }

  private func findAudioBytesOutsideMusic(in dirs: [URL]) -> Int64 {
    var total: Int64 = 0
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
    for dir in dirs where fileManager.fileExists(atPath: dir.path) {
      guard let enumerator = fileManager.enumerator(
        at: dir, includingPropertiesForKeys: Array(keys), options: [], errorHandler: nil
      ) else { continue }
      for case let url as URL in enumerator {
        guard let vals = try? url.resourceValues(forKeys: keys),
              vals.isRegularFile == true else { continue }
        let ext = url.pathExtension.lowercased()
        if Self.supportedAudioExtensions.contains(ext) {
          total += Int64(vals.fileSize ?? 0)
        }
      }
    }
    return total
  }

  func findLeakedInternalFilesInDocuments() -> [String] {
    var leaked: [String] = []
    guard let items = try? fileManager.contentsOfDirectory(
      at: documentsURL, includingPropertiesForKeys: [.isDirectoryKey]
    ) else { return leaked }
    for item in items {
      let name = item.lastPathComponent
      if name == "Music" { continue }
      // Ignore system Trash if present
      if name == ".Trash" { continue }
      leaked.append(name)
    }
    // Also check inside Music for any leaked .sqlite / .db / .jsonl files
    if let enumerator = fileManager.enumerator(at: musicRootURL, includingPropertiesForKeys: [.isRegularFileKey]) {
      for case let url as URL in enumerator {
        let ext = url.pathExtension.lowercased()
        if ext == "sqlite" || ext == "sqlite-wal" || ext == "sqlite-shm" || ext == "jsonl" {
          leaked.append("Music/" + (relativeMusicPath(for: url) ?? url.lastPathComponent))
        }
      }
    }
    return leaked
  }

  func captureStorageSnapshot(label: String) -> StorageSnapshot {
    let musicMetrics = measureDirectory(musicRootURL)
    let appSupportMetrics = measureDirectory(appSupportURL)
    let cachesMetrics = measureDirectory(cachesRootURL)
    let tmpMetrics = measureDirectory(tmpWorkURL)
    let artworkMetrics = measureDirectory(artworkCacheURL)
    let rawAudio = measureRawAudioAndCueBytes(in: musicRootURL)
    let dupAudio = findAudioBytesOutsideMusic(in: [cachesRootURL, tmpWorkURL])
    let extra = dupAudio + appSupportMetrics.logicalBytes + cachesMetrics.logicalBytes + tmpMetrics.logicalBytes
    let overhead = rawAudio > 0 ? (Double(extra) / Double(rawAudio)) * 100.0 : 0.0

    return StorageSnapshot(
      timestamp: ISO8601DateFormatter().string(from: Date()),
      label: label,
      music: musicMetrics,
      appSupport: appSupportMetrics,
      caches: cachesMetrics,
      tmpWork: tmpMetrics,
      rawAudioBytes: rawAudio,
      dupAudioBytes: dupAudio,
      extraBytes: extra,
      overheadPercent: overhead,
      documentsLeakedInternalFiles: findLeakedInternalFilesInDocuments(),
      musicExcludedFromBackup: isMusicExcludedFromBackup(),
      availableDiskBytes: availableDiskCapacityBytes(),
      artworkCacheFileCount: artworkMetrics.fileCount
    )
  }

  func sha256OfFile(at url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 65536) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  func sha256AllMusicAudioFiles() throws -> [String: String] {
    var result: [String: String] = [:]
    guard let enumerator = fileManager.enumerator(
      at: musicRootURL,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [],
      errorHandler: nil
    ) else { return result }
    for case let url as URL in enumerator {
      guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey]),
            vals.isRegularFile == true else { continue }
      let ext = url.pathExtension.lowercased()
      guard Self.supportedAudioExtensions.contains(ext) || ext == Self.cueExtension else { continue }
      if let rel = relativeMusicPath(for: url) {
        result[rel] = try sha256OfFile(at: url)
      }
    }
    return result
  }
}

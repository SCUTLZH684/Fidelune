import Foundation

/// 唯一媒体根与私有分区（A §1）。
/// `Documents/Music/` 供「文件」App 进出且排除整机 iCloud 备份；私有库与持久作业区采用首次解锁后可读保护；
/// 缓存仅放可重建图像；tmp 仅放可丢弃中间产物。
final class SandboxLayoutManager {
  static let musicReadmeName = "README-Fidelune-Music.txt"
  static let privateProtection: FileProtectionType = .completeUntilFirstUserAuthentication

  let fileManager: FileManager
  let containerURL: URL
  let documentsURL: URL
  let musicRootURL: URL
  let appSupportURL: URL
  let databaseURL: URL
  let diagnosticsURL: URL
  let importedLyricsURL: URL
  let deleteStagingURL: URL
  let cueStagingURL: URL
  let migrationStagingURL: URL
  let cachesRootURL: URL
  let artworkCacheURL: URL
  let tmpWorkURL: URL
  let tmpJobsURL: URL
  private(set) var appSupportProtection = "unknown"
  private(set) var artworkCacheProtection = "unknown"

  init(containerURL customContainerURL: URL? = nil, fileManager: FileManager = .default) {
    self.fileManager = fileManager
    if let custom = customContainerURL {
      let root = custom.standardizedFileURL
      containerURL = root
      documentsURL = root.appendingPathComponent("Documents", isDirectory: true)
      appSupportURL = root.appendingPathComponent("Library/Application Support/Fidelune", isDirectory: true)
      cachesRootURL = root.appendingPathComponent("Library/Caches/Fidelune", isDirectory: true)
      tmpWorkURL = root.appendingPathComponent("tmp/fidelune-work", isDirectory: true)
    } else {
      let docs = Self.userDirectory(.documentDirectory, fileManager: fileManager)
      containerURL = docs.deletingLastPathComponent()
      documentsURL = docs
      appSupportURL = Self.userDirectory(.applicationSupportDirectory, fileManager: fileManager)
        .appendingPathComponent("Fidelune", isDirectory: true)
      cachesRootURL = Self.userDirectory(.cachesDirectory, fileManager: fileManager)
        .appendingPathComponent("Fidelune", isDirectory: true)
      tmpWorkURL = fileManager.temporaryDirectory.appendingPathComponent("fidelune-work", isDirectory: true)
    }
    musicRootURL = documentsURL.appendingPathComponent("Music", isDirectory: true)
    databaseURL = appSupportURL.appendingPathComponent("library.sqlite", isDirectory: false)
    diagnosticsURL = appSupportURL.appendingPathComponent("diagnostics", isDirectory: true)
    importedLyricsURL = appSupportURL.appendingPathComponent("imported_lyrics", isDirectory: true)
    deleteStagingURL = appSupportURL.appendingPathComponent("delete_staging", isDirectory: true)
    cueStagingURL = appSupportURL.appendingPathComponent("cue_staging", isDirectory: true)
    migrationStagingURL = appSupportURL.appendingPathComponent("migration_staging", isDirectory: true)
    artworkCacheURL = cachesRootURL.appendingPathComponent("artwork", isDirectory: true)
    tmpJobsURL = tmpWorkURL.appendingPathComponent("jobs", isDirectory: true)
  }

  private static func userDirectory(
    _ directory: FileManager.SearchPathDirectory,
    fileManager: FileManager
  ) -> URL {
    // iOS 容器始终提供这些目录；末尾回退仅防御异常运行环境。
    if let url = fileManager.urls(for: directory, in: .userDomainMask).first {
      return url.standardizedFileURL
    }
    return fileManager.temporaryDirectory
      .appendingPathComponent("fidelune-fallback-\(directory.rawValue)", isDirectory: true)
  }

  /// 建立分区并核对关键系统属性；重复调用幂等，不覆盖已有说明文件。
  func prepare() throws {
    let directories = [
      documentsURL,
      musicRootURL,
      appSupportURL,
      diagnosticsURL,
      importedLyricsURL,
      deleteStagingURL,
      cueStagingURL,
      migrationStagingURL,
      cachesRootURL,
      artworkCacheURL,
      tmpWorkURL,
      tmpJobsURL,
    ]
    for directory in directories {
      if FileStat.lstat(directory)?.isSymbolicLink == true {
        throw BridgeFailure(
          kind: .invalidPath,
          retryable: false,
          diagnostic: "拒绝符号链接分区目录：\(directory.lastPathComponent)"
        )
      }
    }
    for directory in directories {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // Music 根与持久暂存排除整机 iCloud 备份；不修改 Music 内用户原件及目录的文件保护等级。
    try setExcludedFromBackup(musicRootURL, excluded: true)
    for directory in [deleteStagingURL, cueStagingURL, migrationStagingURL] {
      try setExcludedFromBackup(directory, excluded: true)
    }

    // 私有库区与作业区采用首次解锁保护；新建文件继承所在目录的保护等级。
    let protectedDirectories = [
      appSupportURL,
      diagnosticsURL,
      importedLyricsURL,
      deleteStagingURL,
      cueStagingURL,
      migrationStagingURL,
      cachesRootURL,
      artworkCacheURL,
    ]
    for directory in protectedDirectories {
      try? fileManager.setAttributes(
        [.protectionKey: Self.privateProtection],
        ofItemAtPath: directory.path
      )
    }

    // 目录项在 APFS 上不暴露保护等级，用真实新建文件实测继承结果。
    appSupportProtection = measureInheritedProtection(in: appSupportURL)
    artworkCacheProtection = measureInheritedProtection(in: artworkCacheURL)

    try writeMusicReadmeIfMissing()
  }

  private func measureInheritedProtection(in directory: URL) -> String {
    let probeURL = directory.appendingPathComponent(
      ".fidelune-protection-probe-\(UUID().uuidString)",
      isDirectory: false
    )
    defer { try? fileManager.removeItem(at: probeURL) }
    do {
      try Data().write(to: probeURL, options: .atomic)
    } catch {
      return "unavailable"
    }
    if let values = try? probeURL.resourceValues(forKeys: [.fileProtectionKey]),
      let protection = values.fileProtection
    {
      return protection.rawValue
    }
    if let attributes = try? fileManager.attributesOfItem(atPath: probeURL.path),
      let protection = attributes[.protectionKey] as? FileProtectionType
    {
      return protection.rawValue
    }
    return "unknown"
  }

  private func setExcludedFromBackup(_ url: URL, excluded: Bool) throws {
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = excluded
    try target.setResourceValues(values)
  }

  func isExcludedFromBackup(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
  }

  private func writeMusicReadmeIfMissing() throws {
    let readmeURL = musicRootURL.appendingPathComponent(Self.musicReadmeName, isDirectory: false)
    guard !fileManager.fileExists(atPath: readmeURL.path) else { return }
    let content = """
      Fidelune 音乐目录 / Fidelune Music

      把音频、CUE、歌词与 LOG 文件放在这里；可在系统「文件」App 中导入、整理和导出原件。
      此目录是 Fidelune 唯一的音乐目录，默认不参与整机 iCloud 备份；本说明文件不参与扫描。

      Place your music files here or manage them in the Files app.
      This folder is the only music root for Fidelune and is excluded from iCloud backup.
      """
    do {
      try Data(content.utf8).write(to: readmeURL, options: .atomic)
    } catch {
      throw BridgeFailure.fromFileError(error, relativePath: Self.musicReadmeName)
    }
  }

  func snapshot(protectedDataAvailable: Bool) -> SandboxLayoutInfo {
    SandboxLayoutInfo(
      containerPath: containerURL.path,
      documentsPath: documentsURL.path,
      musicRootPath: musicRootURL.path,
      appSupportPath: appSupportURL.path,
      databasePath: databaseURL.path,
      diagnosticsPath: diagnosticsURL.path,
      importedLyricsPath: importedLyricsURL.path,
      deleteStagingPath: deleteStagingURL.path,
      cueStagingPath: cueStagingURL.path,
      migrationStagingPath: migrationStagingURL.path,
      cachesPath: cachesRootURL.path,
      artworkCachePath: artworkCacheURL.path,
      tmpWorkPath: tmpWorkURL.path,
      tmpJobsPath: tmpJobsURL.path,
      musicExcludedFromBackup: isExcludedFromBackup(musicRootURL),
      appSupportProtection: appSupportProtection,
      artworkCacheProtection: artworkCacheProtection,
      protectedDataAvailable: protectedDataAvailable
    )
  }
}

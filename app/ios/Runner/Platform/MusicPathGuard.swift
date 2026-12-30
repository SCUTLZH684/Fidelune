import Foundation

/// 通过词法与磁盘核验的 Music 根内路径（A §2）。
struct ResolvedMusicPath: Equatable {
  /// 磁盘实际拼写；尚未存在的尾部保留输入拼写。
  let relativePath: String
  /// NFC 比较键（POSIX 相对路径）。
  let normalizedPath: String
  let url: URL
  /// 全部段均存在于磁盘。
  let exists: Bool
}

/// 相对路径守卫：拒绝绝对路径、空段、点段、NUL、反斜杠、卷前缀、越根、符号链接与规范化碰撞。
struct MusicPathGuard {
  let layout: SandboxLayoutManager

  static func invalidPath(_ reason: String, relativePath: String, requestId: String?) -> BridgeFailure {
    BridgeFailure(
      kind: .invalidPath,
      retryable: false,
      relativePath: relativePath,
      diagnostic: reason,
      requestId: requestId
    )
  }

  /// 词法分段校验。根（空路径）仅在 `allowRoot` 时作为目录锚返回空数组。
  static func lexicalSegments(of relativePath: String, allowRoot: Bool = false) throws -> [String] {
    if relativePath.contains("\0") {
      throw invalidPath("路径包含 NUL", relativePath: relativePath, requestId: nil)
    }
    if relativePath.contains("\\") {
      throw invalidPath("路径包含反斜杠", relativePath: relativePath, requestId: nil)
    }
    if relativePath.hasPrefix("/") {
      throw invalidPath("拒绝绝对路径", relativePath: relativePath, requestId: nil)
    }
    if relativePath.isEmpty {
      if allowRoot { return [] }
      throw invalidPath("空路径不能作为条目", relativePath: relativePath, requestId: nil)
    }
    if hasVolumePrefix(relativePath) {
      throw invalidPath("拒绝卷前缀", relativePath: relativePath, requestId: nil)
    }
    let rawSegments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    var segments: [String] = []
    segments.reserveCapacity(rawSegments.count)
    for segment in rawSegments {
      if segment.isEmpty {
        throw invalidPath("拒绝空段", relativePath: relativePath, requestId: nil)
      }
      if segment == "." || segment == ".." {
        throw invalidPath("拒绝点段", relativePath: relativePath, requestId: nil)
      }
      segments.append(segment)
    }
    return segments
  }

  private static func hasVolumePrefix(_ relativePath: String) -> Bool {
    let scalars = Array(relativePath.unicodeScalars)
    guard scalars.count >= 2 else { return false }
    let first = scalars[0].value
    let isAsciiLetter = (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A)
    return isAsciiLetter && scalars[1].value == 0x3A
  }

  /// 按 NFC 在同目录条目中匹配唯一项；多个 NFC 等价项视为规范化碰撞并拒绝。
  static func matchExistingEntry(named segment: String, in entries: [String], reportedPath: String) throws -> String? {
    let key = segment.precomposedStringWithCanonicalMapping
    let matches = entries.filter { $0.precomposedStringWithCanonicalMapping == key }
    if matches.count > 1 {
      throw BridgeFailure(
        kind: .conflict,
        retryable: false,
        relativePath: reportedPath,
        diagnostic: "拒绝规范化碰撞：同目录存在多个 NFC 等价条目"
      )
    }
    return matches.first
  }

  /// 解析相对路径：逐段枚举实际拼写、拒绝符号链接绕行，并返回 NFC 比较键。
  func resolve(_ relativePath: String, allowRoot: Bool = false, requestId: String? = nil) throws -> ResolvedMusicPath {
    let segments: [String]
    do {
      segments = try Self.lexicalSegments(of: relativePath, allowRoot: allowRoot)
    } catch let failure as BridgeFailure {
      throw failure.withRequestIdIfMissing(requestId)
    }
    let fm = layout.fileManager
    let rootURL = layout.musicRootURL
    guard let rootStat = FileStat.lstat(rootURL) else {
      throw BridgeFailure(
        kind: .unavailable,
        retryable: true,
        relativePath: relativePath,
        diagnostic: "Music 根目录尚未建立",
        requestId: requestId
      )
    }
    if rootStat.isSymbolicLink || !rootStat.isDirectory {
      throw Self.invalidPath("Music 根目录不是真实目录", relativePath: relativePath, requestId: requestId)
    }

    var currentURL = rootURL
    var actualSegments: [String] = []
    actualSegments.reserveCapacity(segments.count)
    var exists = true
    for segment in segments {
      if !exists {
        actualSegments.append(segment)
        continue
      }
      guard let currentStat = FileStat.lstat(currentURL), currentStat.isDirectory else {
        throw Self.invalidPath("中间段不是目录", relativePath: relativePath, requestId: requestId)
      }
      let entries: [String]
      do {
        entries = try fm.contentsOfDirectory(atPath: currentURL.path)
      } catch {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
          exists = false
          actualSegments.append(segment)
          continue
        }
        throw BridgeFailure.fromFileError(error, relativePath: relativePath, requestId: requestId)
      }
      guard
        let actualName = try Self.matchExistingEntry(
          named: segment,
          in: entries,
          reportedPath: relativePath
        )
      else {
        exists = false
        actualSegments.append(segment)
        continue
      }
      let nextURL = currentURL.appendingPathComponent(actualName, isDirectory: false)
      if FileStat.lstat(nextURL)?.isSymbolicLink == true {
        throw Self.invalidPath("拒绝符号链接", relativePath: relativePath, requestId: requestId)
      }
      actualSegments.append(actualName)
      currentURL = nextURL
    }

    let actualPath = actualSegments.joined(separator: "/")
    let normalizedPath = actualSegments.map { $0.precomposedStringWithCanonicalMapping }.joined(separator: "/")
    return ResolvedMusicPath(
      relativePath: actualPath,
      normalizedPath: normalizedPath,
      url: currentURL,
      exists: exists
    )
  }
}

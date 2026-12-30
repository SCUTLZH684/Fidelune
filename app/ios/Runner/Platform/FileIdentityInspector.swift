import Foundation

/// 原生文件身份读取（A §2）：经路径守卫后 `lstat` 取证并附会话内 APFS 标识。
/// 供 D13 增量快照与 D46/D47 变更前身份核验复用。
struct FileIdentityInspector {
  let layout: SandboxLayoutManager

  func inspect(_ relativePath: String, requestId: String) throws -> FileIdentity {
    let resolved = try MusicPathGuard(layout: layout).resolve(relativePath, requestId: requestId)
    guard resolved.exists else {
      return FileIdentity(
        relativePath: resolved.relativePath,
        normalizedPath: resolved.normalizedPath,
        exists: false,
        isDirectory: false,
        isRegularFile: false,
        sizeBytes: 0,
        mtimeNs: 0,
        fileResourceId: nil,
        documentId: nil,
        generationId: nil,
        fileProtection: nil
      )
    }
    guard let info = FileStat.lstat(resolved.url) else {
      throw BridgeFailure(
        kind: .ioFailure,
        retryable: true,
        relativePath: relativePath,
        diagnostic: "lstat 失败 errno=\(errno)",
        requestId: requestId
      )
    }
    let values = try? resolved.url.resourceValues(forKeys: [
      .fileResourceIdentifierKey,
      .documentIdentifierKey,
      .generationIdentifierKey,
      .fileProtectionKey,
    ])
    return FileIdentity(
      relativePath: resolved.relativePath,
      normalizedPath: resolved.normalizedPath,
      exists: true,
      isDirectory: info.isDirectory,
      isRegularFile: info.isRegularFile,
      sizeBytes: info.isRegularFile ? info.size : 0,
      mtimeNs: info.mtimeNs,
      fileResourceId: values?.fileResourceIdentifier.map { String(describing: $0) },
      documentId: values?.documentIdentifier.map { Int64($0) },
      generationId: values?.generationIdentifier.map { String(describing: $0) },
      fileProtection: values?.fileProtection?.rawValue
    )
  }
}

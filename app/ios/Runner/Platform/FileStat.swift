import Darwin
import Foundation

/// `lstat` 结果（不跟随符号链接），提供精确纳秒修改时间。
struct FileStat {
  let mode: mode_t
  let size: Int64
  let mtimeNs: Int64

  var isSymbolicLink: Bool { (mode & S_IFMT) == S_IFLNK }
  var isDirectory: Bool { (mode & S_IFMT) == S_IFDIR }
  var isRegularFile: Bool { (mode & S_IFMT) == S_IFREG }

  static func lstat(_ url: URL) -> FileStat? {
    var info = stat()
    let result: Int32 = url.withUnsafeFileSystemRepresentation { path in
      guard let path = path else { return -1 }
      return Darwin.lstat(path, &info)
    }
    guard result == 0 else { return nil }
    let nanoseconds = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
    return FileStat(mode: info.st_mode, size: Int64(info.st_size), mtimeNs: nanoseconds)
  }
}

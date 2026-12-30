import Foundation

extension BridgeErrorKind {
  /// 线上错误码，与 Dart `BridgeErrorKind.name` 一致。
  var wireCode: String {
    switch self {
    case .invalidPath: return "invalidPath"
    case .malformedInput: return "malformedInput"
    case .protectedDataUnavailable: return "protectedDataUnavailable"
    case .permissionDenied: return "permissionDenied"
    case .insufficientSpace: return "insufficientSpace"
    case .conflict: return "conflict"
    case .malformedFormat: return "malformedFormat"
    case .outputMismatch: return "outputMismatch"
    case .notFound: return "notFound"
    case .ioFailure: return "ioFailure"
    case .cancelled: return "cancelled"
    case .unavailable: return "unavailable"
    }
  }
}

/// 宿主失败（A §1）：类别、可重试性、相对路径与诊断，跨桥转为 PlatformException。
struct BridgeFailure: Error, Equatable {
  let kind: BridgeErrorKind
  let retryable: Bool
  let relativePath: String?
  let diagnostic: String?
  let requestId: String?

  init(
    kind: BridgeErrorKind,
    retryable: Bool,
    relativePath: String? = nil,
    diagnostic: String? = nil,
    requestId: String? = nil
  ) {
    self.kind = kind
    self.retryable = retryable
    self.relativePath = relativePath
    self.diagnostic = diagnostic
    self.requestId = requestId
  }

  var pigeonError: PigeonError {
    var details: [String: any Sendable] = ["retryable": retryable]
    if let relativePath { details["relativePath"] = Self.wireSafe(relativePath) }
    if let diagnostic { details["diagnostic"] = Self.wireSafe(diagnostic) }
    if let requestId { details["requestId"] = requestId }
    let message = diagnostic.map(Self.wireSafe) ?? kind.wireCode
    return PigeonError(code: kind.wireCode, message: message, details: details)
  }

  /// 平台消息编码无法在回传字符串中携带 NUL（会被截断）；错误回显改用可见转义，输入本身仍在宿主被拒绝。
  private static func wireSafe(_ value: String) -> String {
    value.replacingOccurrences(of: "\0", with: "\\0")
  }

  func withRequestIdIfMissing(_ requestId: String?) -> BridgeFailure {
    guard let requestId = requestId, self.requestId == nil else { return self }
    return BridgeFailure(
      kind: kind,
      retryable: retryable,
      relativePath: relativePath,
      diagnostic: diagnostic,
      requestId: requestId
    )
  }

  /// 映射系统文件错误，区分保护锁外的空间与权限，其余归为可重试 IO。
  static func fromFileError(
    _ error: Error,
    retryable: Bool = true,
    relativePath: String? = nil,
    requestId: String? = nil
  ) -> BridgeFailure {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain {
      switch ns.code {
      case NSFileWriteOutOfSpaceError:
        return BridgeFailure(
          kind: .insufficientSpace,
          retryable: true,
          relativePath: relativePath,
          diagnostic: ns.localizedDescription,
          requestId: requestId
        )
      case NSFileWriteNoPermissionError, NSFileReadNoPermissionError:
        return BridgeFailure(
          kind: .permissionDenied,
          retryable: false,
          relativePath: relativePath,
          diagnostic: ns.localizedDescription,
          requestId: requestId
        )
      default:
        break
      }
    }
    if ns.domain == NSPOSIXErrorDomain {
      switch ns.code {
      case Int(ENOSPC):
        return BridgeFailure(
          kind: .insufficientSpace,
          retryable: true,
          relativePath: relativePath,
          diagnostic: ns.localizedDescription,
          requestId: requestId
        )
      case Int(EACCES), Int(EPERM):
        return BridgeFailure(
          kind: .permissionDenied,
          retryable: false,
          relativePath: relativePath,
          diagnostic: ns.localizedDescription,
          requestId: requestId
        )
      default:
        break
      }
    }
    return BridgeFailure(
      kind: .ioFailure,
      retryable: retryable,
      relativePath: relativePath,
      diagnostic: ns.localizedDescription,
      requestId: requestId
    )
  }
}

/// 请求标识（A §2）：小写 UUIDv4。
enum BridgeRequest {
  static func isValid(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    guard bytes.count == 36 else { return false }
    for (index, byte) in bytes.enumerated() {
      switch index {
      case 8, 13, 18, 23:
        if byte != 0x2D { return false }
      case 14:
        if byte != 0x34 { return false }
      case 19:
        if !(byte == 0x38 || byte == 0x39 || byte == 0x61 || byte == 0x62) { return false }
      default:
        let isDigit = byte >= 0x30 && byte <= 0x39
        let isLowerHex = byte >= 0x61 && byte <= 0x66
        if !isDigit && !isLowerHex { return false }
      }
    }
    return true
  }

  static func make() -> String {
    UUID().uuidString.lowercased()
  }

  static func validate(_ requestId: String) throws {
    guard isValid(requestId) else {
      throw BridgeFailure(
        kind: .malformedInput,
        retryable: false,
        diagnostic: "requestId 必须为小写 UUIDv4"
      )
    }
  }
}

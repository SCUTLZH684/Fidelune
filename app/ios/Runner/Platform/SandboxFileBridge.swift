import UIKit

/// `SandboxFileHostApi` 实现（D02）：布局建立与原生文件身份检查，I/O 在 utility 队列执行。
final class SandboxFileBridge: SandboxFileHostApi {
  private let queue = DispatchQueue(label: "io.github.scutlzh684.fidelune.sandbox", qos: .utility)
  private let containerURL: URL?

  init(containerURL: URL? = nil) {
    self.containerURL = containerURL
  }

  func initializeSandboxLayout(
    requestId: String,
    completion: @escaping (Result<SandboxLayoutInfo, Error>) -> Void
  ) {
    let protectedDataAvailable = Self.currentProtectedDataAvailable()
    queue.async {
      do {
        try BridgeRequest.validate(requestId)
        let layout = SandboxLayoutManager(containerURL: self.containerURL)
        try layout.prepare()
        completion(.success(layout.snapshot(protectedDataAvailable: protectedDataAvailable)))
      } catch let failure as BridgeFailure {
        completion(.failure(failure.withRequestIdIfMissing(requestId).pigeonError))
      } catch {
        completion(
          .failure(
            BridgeFailure.fromFileError(error, requestId: requestId).pigeonError
          )
        )
      }
    }
  }

  func inspectFileIdentity(
    requestId: String,
    relativePath: String,
    completion: @escaping (Result<FileIdentity, Error>) -> Void
  ) {
    queue.async {
      do {
        try BridgeRequest.validate(requestId)
        let layout = SandboxLayoutManager(containerURL: self.containerURL)
        let identity = try FileIdentityInspector(layout: layout).inspect(relativePath, requestId: requestId)
        completion(.success(identity))
      } catch let failure as BridgeFailure {
        completion(.failure(failure.withRequestIdIfMissing(requestId).pigeonError))
      } catch {
        completion(
          .failure(
            BridgeFailure.fromFileError(error, relativePath: relativePath, requestId: requestId).pigeonError
          )
        )
      }
    }
  }

  private static func currentProtectedDataAvailable() -> Bool {
    if Thread.isMainThread { return UIApplication.shared.isProtectedDataAvailable }
    return DispatchQueue.main.sync { UIApplication.shared.isProtectedDataAvailable }
  }
}

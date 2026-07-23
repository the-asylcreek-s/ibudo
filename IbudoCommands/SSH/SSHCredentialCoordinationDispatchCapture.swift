import Foundation
import IbudoCore

public enum SSHCredentialCoordinationDispatchCapture {
  @TaskLocal private static var recordResult: (@Sendable (SSHCredentialCoordinationResult) -> Void)?

  @MainActor
  public static func capture<Value: Sendable>(
    _ operation: @MainActor @Sendable () async throws -> Value
  ) async rethrows -> (value: Value, coordinationResult: SSHCredentialCoordinationResult?) {
    let capture = SSHCredentialCoordinationResultCapture()
    let value = try await $recordResult.withValue(capture.record) {
      try await operation()
    }
    return (value, capture.result)
  }

  static func record(_ result: SSHCredentialCoordinationResult) {
    recordResult?(result)
  }
}

private final class SSHCredentialCoordinationResultCapture: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResult: SSHCredentialCoordinationResult?

  var result: SSHCredentialCoordinationResult? {
    lock.withLock { storedResult }
  }

  func record(_ result: SSHCredentialCoordinationResult) {
    lock.withLock {
      precondition(storedResult == nil)
      storedResult = result
    }
  }
}

import CryptoKit
import Foundation
import IbudoDiagnostics
import IbudoServices

enum ServerServiceTraceComposition {
  static func bind(to recorder: RuntimeTraceRecorder) {
    ServerServiceDiagnostics.shared.bind { failure in
      var attributes: [String: RuntimeTraceAttributeValue] = [
        "service.method": .string(failure.method),
        "service.request_id": .string(failure.requestID),
        "service.failure_code": .string(failure.code),
      ]
      if failure.suppressedCount > 0 {
        attributes["service.suppressed_count"] = .number(Double(failure.suppressedCount))
      }
      if let owner = failure.owner {
        attributes["service.owner"] = .string(correlation(owner.serverID))
        attributes["service.epoch"] = .string(correlation(owner.epoch))
      }
      let span = recorder.startSpan(
        name: "server.service.failed", category: .asyncService,
        attributes: attributes, startedAt: failure.startedAt)
      span.finish(status: failure.code == "cancelled" ? .cancelled : .failed)
    }
  }

  private static func correlation(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

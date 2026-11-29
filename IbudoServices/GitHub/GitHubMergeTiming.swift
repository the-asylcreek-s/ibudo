import Foundation
import IbudoDiagnostics

public struct GitHubMergeTiming: Sendable {
  @TaskLocal public static var clickAcceptedAt: Date?
  @TaskLocal public static var current: Self?

  public let operationID: String
  private let span: RuntimeTraceSpan

  public init(recorder: RuntimeTraceRecorder) {
    operationID = UUID().uuidString
    let acceptedAt = Self.clickAcceptedAt ?? Date()
    span = recorder.startSpan(
      name: "github.merge.click_to_begin", category: .action,
      attributes: ["operation.id": .string(operationID)], startedAt: acceptedAt)
    span.addEvent(name: "github.merge.click_accepted", occurredAt: acceptedAt)
  }

  public func finishWithoutBegin() {
    span.cancel()
  }

  static func read<Value>(
    _ stage: String, isolation: isolated (any Actor)? = #isolation,
    _ operation: () async throws -> Value
  ) async rethrows -> Value {
    let span = current?.span
    let attributes: [String: RuntimeTraceAttributeValue] = ["stage": .string(stage)]
    span?.addEvent(name: "github.merge.validation.started", attributes: attributes)
    defer { span?.addEvent(name: "github.merge.validation.ended", attributes: attributes) }
    return try await operation()
  }

  func beginSent(operationID: String, requestID: String) {
    span.addEvent(
      name: "github.merge.begin_sent",
      attributes: ["operation.id": .string(operationID), "request.id": .string(requestID)])
    span.finish()
  }
}

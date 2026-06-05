import Foundation

public struct AsyncServiceTraceRecorder: Sendable {
  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func startServiceSpan(
    name: String,
    taskID: String,
    parent: RuntimeTraceContext? = nil
  ) -> RuntimeTraceSpan {
    traceRecorder.startSpan(
      name: "async.\(name)",
      category: .asyncService,
      attributes: ["task.id": .string(taskID)],
      parent: parent
    )
  }

  public func recordStaleResultDiscarded(span: RuntimeTraceSpan, reason: String) {
    span.addEvent(
      name: "async_service.stale_result_discarded",
      attributes: ["reason": .string(reason)]
    )
  }
}

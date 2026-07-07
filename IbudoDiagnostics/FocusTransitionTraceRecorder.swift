import Foundation

public struct FocusTransitionTraceRecorder: Sendable {
  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func recordCapture(
    attributes: [String: RuntimeTraceAttributeValue],
    parent: RuntimeTraceContext? = nil
  ) {
    record("focus.transition.capture", attributes: attributes, parent: parent)
  }

  public func recordRestoreRequested(
    attributes: [String: RuntimeTraceAttributeValue],
    parent: RuntimeTraceContext? = nil
  ) {
    record("focus.transition.restore_requested", attributes: attributes, parent: parent)
  }

  public func recordRestoreApplied(
    attributes: [String: RuntimeTraceAttributeValue],
    status: RuntimeTraceStatus = .succeeded,
    parent: RuntimeTraceContext? = nil
  ) {
    record("focus.transition.restore_applied", attributes: attributes, status: status, parent: parent)
  }

  public func recordRestoreClaimBegan(
    attributes: [String: RuntimeTraceAttributeValue],
    parent: RuntimeTraceContext? = nil
  ) {
    record("focus.transition.restore_claim_began", attributes: attributes, parent: parent)
  }

  public func recordRestoreClaimFinished(
    attributes: [String: RuntimeTraceAttributeValue],
    status: RuntimeTraceStatus = .succeeded,
    parent: RuntimeTraceContext? = nil
  ) {
    record(
      "focus.transition.restore_claim_finished",
      attributes: attributes,
      status: status,
      parent: parent
    )
  }

  public func recordRestoreClaimCancelled(
    attributes: [String: RuntimeTraceAttributeValue],
    parent: RuntimeTraceContext? = nil
  ) {
    record("focus.transition.restore_claim_cancelled", attributes: attributes, parent: parent)
  }

  public func recordExplicitClaim(
    attributes: [String: RuntimeTraceAttributeValue],
    parent: RuntimeTraceContext? = nil
  ) {
    record("focus.transition.explicit_claim", attributes: attributes, parent: parent)
  }

  public func recordFirstResponderRequest(
    attributes: [String: RuntimeTraceAttributeValue],
    status: RuntimeTraceStatus = .succeeded,
    parent: RuntimeTraceContext? = nil
  ) {
    record(
      "focus.transition.first_responder_request",
      attributes: attributes,
      status: status,
      parent: parent
    )
  }

  public func recordRouteContext(
    attributes: [String: RuntimeTraceAttributeValue],
    parent: RuntimeTraceContext? = nil
  ) {
    record("focus.transition.route_context", attributes: attributes, parent: parent)
  }

  public func recordDivergenceDetected(
    diagnosticCode: String,
    attributes: [String: RuntimeTraceAttributeValue],
    parent: RuntimeTraceContext? = nil
  ) {
    record(
      "focus.transition.divergence_detected",
      attributes: attributes.merging(
        ["diagnostic.code": .string(diagnosticCode)],
        uniquingKeysWith: { _, new in new }
      ),
      parent: parent
    )
  }

  private func record(
    _ name: String,
    attributes: [String: RuntimeTraceAttributeValue],
    status: RuntimeTraceStatus = .succeeded,
    parent: RuntimeTraceContext? = nil
  ) {
    let span = traceRecorder.startSpan(
      name: name,
      category: .diagnostics,
      attributes: attributes,
      parent: parent
    )
    span.finish(status: status)
  }
}

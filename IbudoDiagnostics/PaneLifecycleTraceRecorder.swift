import Foundation
import IbudoCore

public struct PaneLifecycleTraceRecorder: Sendable {
  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func recordCreate(
    paneID: PaneContentID,
    paneKind: PaneKind,
    parent: RuntimeTraceContext? = nil
  ) {
    start(paneLifecycleSpan: "create", paneID: paneID, paneKind: paneKind, parent: parent)
  }

  public func recordMount(
    paneID: PaneContentID,
    paneKind: PaneKind,
    parent: RuntimeTraceContext? = nil
  ) {
    start(paneLifecycleSpan: "mount", paneID: paneID, paneKind: paneKind, parent: parent)
  }

  public func recordFocus(
    paneID: PaneContentID,
    paneKind: PaneKind,
    parent: RuntimeTraceContext? = nil
  ) {
    start(paneLifecycleSpan: "focus", paneID: paneID, paneKind: paneKind, parent: parent)
  }

  public func recordClose(
    paneID: PaneContentID,
    paneKind: PaneKind,
    parent: RuntimeTraceContext? = nil
  ) {
    start(paneLifecycleSpan: "close", paneID: paneID, paneKind: paneKind, parent: parent)
  }

  public func recordSurfaceFailed(
    paneID: PaneContentID,
    paneKind: PaneKind,
    diagnosticCode: String,
    message: String,
    parent: RuntimeTraceContext? = nil
  ) {
    let span = traceRecorder.startSpan(
      name: "pane.lifecycle.surface_failed",
      category: .paneLifecycle,
      attributes: paneAttributes(
        paneID: paneID,
        paneKind: paneKind,
        additional: [
          "diagnostic.code": .string(diagnosticCode),
          "failure.message": .string(message),
        ]
      ),
      parent: parent
    )
    span.finish(status: .failed)
  }

  private func start(
    paneLifecycleSpan: String,
    paneID: PaneContentID,
    paneKind: PaneKind,
    parent: RuntimeTraceContext?
  ) {
    let span = traceRecorder.startSpan(
      name: "pane.lifecycle.\(paneLifecycleSpan)",
      category: .paneLifecycle,
      attributes: paneAttributes(paneID: paneID, paneKind: paneKind),
      parent: parent
    )
    span.finish()
  }

  private func paneAttributes(
    paneID: PaneContentID,
    paneKind: PaneKind,
    additional: [String: RuntimeTraceAttributeValue] = [:]
  ) -> [String: RuntimeTraceAttributeValue] {
    [
      "pane.id": .string(paneID.rawValue),
      "pane.kind": .string(paneKind.rawValue),
    ]
    .merging(additional, uniquingKeysWith: { _, new in new })
  }
}

import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

typealias ActionDispatchActivityAppender = (
  _ result: ActionDispatchResult,
  _ request: ActionRequest,
  _ context: ActionContextSnapshot,
  _ traceContext: RuntimeTraceContext?
) -> Error?

struct ActionDispatchTraceContext {
  let runtimeTraceRecorder: RuntimeTraceRecorder?
  let recorder: AppLifecycleRecording
  let attributes: [String: RuntimeTraceAttributeValue]
  let appendActivity: ActionDispatchActivityAppender

  init(
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    appendActivity: @escaping ActionDispatchActivityAppender = { _, _, _, _ in nil }
  ) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.recorder = recorder
    self.attributes = attributes
    self.appendActivity = appendActivity
  }
}

@MainActor
func tracePaneOperation(
  runtimeTraceRecorder: RuntimeTraceRecorder?,
  spanName: String,
  failureSpanName: String = "pane.operation.failed",
  actionID: ActionID,
  context: ActionContextSnapshot,
  target: PaneActionTarget? = nil,
  store: WorkspaceTabStore? = nil,
  additionalAttributes: [String: RuntimeTraceAttributeValue] = [:],
  operation: () -> ActionDispatchResult
) -> ActionDispatchResult {
  let result = operation()
  guard let runtimeTraceRecorder else {
    return result
  }

  let attributes = operationTraceAttributes(
    actionID: actionID,
    context: context,
    target: target,
    store: store,
    additionalAttributes: additionalAttributes
  )

  switch result {
  case .succeeded:
    let span = runtimeTraceRecorder.startSpan(
      name: spanName,
      category: .action,
      attributes: attributes
    )
    span.finish(status: .succeeded)
  case .failed(let failure):
    let span = runtimeTraceRecorder.startSpan(
      name: failureSpanName,
      category: .action,
      attributes: attributes.merging(
        ["diagnostic.code": .string(failure.diagnostic.diagnosticCode)],
        uniquingKeysWith: { _, new in new }
      )
    )
    span.finish(status: .failed)
  case .unavailable(let unavailable):
    let span = runtimeTraceRecorder.startSpan(
      name: failureSpanName,
      category: .action,
      attributes: attributes.merging(
        ["diagnostic.code": .string(unavailable.diagnosticCode)],
        uniquingKeysWith: { _, new in new }
      )
    )
    span.finish(status: .failed)
  case .requiresConfirmation:
    let span = runtimeTraceRecorder.startSpan(
      name: failureSpanName,
      category: .action,
      attributes: attributes.merging(
        ["diagnostic.code": .string("requires_confirmation")],
        uniquingKeysWith: { _, new in new }
      )
    )
    span.finish(status: .failed)
  }

  return result
}

@MainActor
func traceWorkspaceTabOperation(
  runtimeTraceRecorder: RuntimeTraceRecorder?,
  spanName: String,
  failureSpanName: String = "workspace_tab.operation.failed",
  actionID: ActionID,
  context: ActionContextSnapshot,
  additionalAttributes: [String: RuntimeTraceAttributeValue] = [:],
  operation: () -> ActionDispatchResult
) -> ActionDispatchResult {
  let result = operation()
  guard let runtimeTraceRecorder else {
    return result
  }

  var attributes: [String: RuntimeTraceAttributeValue] = [
    "action.id": .string(actionID.rawValue)
  ]
  if let workspaceTabID = context.workspaceTab?.id {
    attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
  }
  attributes.merge(additionalAttributes, uniquingKeysWith: { _, new in new })

  switch result {
  case .succeeded:
    let span = runtimeTraceRecorder.startSpan(
      name: spanName,
      category: .action,
      attributes: attributes
    )
    span.finish(status: .succeeded)
  case .failed(let failure):
    let span = runtimeTraceRecorder.startSpan(
      name: failureSpanName,
      category: .action,
      attributes: attributes.merging(
        ["diagnostic.code": .string(failure.diagnostic.diagnosticCode)],
        uniquingKeysWith: { _, new in new }
      )
    )
    span.finish(status: .failed)
  case .unavailable(let unavailable):
    let span = runtimeTraceRecorder.startSpan(
      name: failureSpanName,
      category: .action,
      attributes: attributes.merging(
        ["diagnostic.code": .string(unavailable.diagnosticCode)],
        uniquingKeysWith: { _, new in new }
      )
    )
    span.finish(status: .failed)
  case .requiresConfirmation:
    let span = runtimeTraceRecorder.startSpan(
      name: failureSpanName,
      category: .action,
      attributes: attributes.merging(
        ["diagnostic.code": .string("requires_confirmation")],
        uniquingKeysWith: { _, new in new }
      )
    )
    span.finish(status: .failed)
  }

  return result
}

@MainActor
func traceUnavailableOperation(
  runtimeTraceRecorder: RuntimeTraceRecorder?,
  request: ActionRequest,
  context: ActionContextSnapshot,
  unavailable: ActionUnavailable,
  store: WorkspaceTabStore
) {
  guard let runtimeTraceRecorder else {
    return
  }

  if request.id.rawValue.hasPrefix("pane.") {
    let target = PaneActionTarget.resolve(request: request, context: context, store: store)
    let span = runtimeTraceRecorder.startSpan(
      name: "pane.operation.failed",
      category: .action,
      attributes: operationTraceAttributes(
        actionID: request.id,
        context: context,
        target: target,
        store: store,
        additionalAttributes: ["diagnostic.code": .string(unavailable.diagnosticCode)]
      )
    )
    span.finish(status: .failed)
    return
  }

  if request.id.rawValue.hasPrefix("workspace_tab.") {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(request.id.rawValue),
      "diagnostic.code": .string(unavailable.diagnosticCode),
    ]
    if let workspaceTabID = context.workspaceTab?.id {
      attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
    }
    let span = runtimeTraceRecorder.startSpan(
      name: "workspace_tab.operation.failed",
      category: .action,
      attributes: attributes
    )
    span.finish(status: .failed)
  }
}

@MainActor
private func operationTraceAttributes(
  actionID: ActionID,
  context: ActionContextSnapshot,
  target: PaneActionTarget?,
  store: WorkspaceTabStore?,
  additionalAttributes: [String: RuntimeTraceAttributeValue]
) -> [String: RuntimeTraceAttributeValue] {
  var attributes: [String: RuntimeTraceAttributeValue] = [
    "action.id": .string(actionID.rawValue)
  ]

  if let workspaceTabID = target?.tabID ?? context.workspaceTab?.id {
    attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
  }

  if let paneID = target?.paneID ?? context.commandDeliveryTargetPane?.id {
    attributes["pane.id"] = .string(paneID.rawValue)
    attributes["pane_content.id"] = .string(paneID.rawValue)
  }

  if let paneKind = paneKind(for: target, context: context, store: store) {
    attributes["pane.kind"] = .string(paneKind.rawValue)
  }

  attributes.merge(additionalAttributes, uniquingKeysWith: { _, new in new })
  return attributes
}

@MainActor
private func paneKind(
  for target: PaneActionTarget?,
  context: ActionContextSnapshot,
  store: WorkspaceTabStore?
) -> PaneKind? {
  if let target,
    let tabID = target.tabID,
    let paneID = target.paneID,
    let tab = store?.tabs.first(where: { $0.id == tabID }),
    let pane = tab.paneContents.first(where: { $0.id == paneID })
  {
    return pane.kind
  }
  if target?.paneIDWasRequested == true {
    return nil
  }
  return context.commandDeliveryTargetPane?.kind
}

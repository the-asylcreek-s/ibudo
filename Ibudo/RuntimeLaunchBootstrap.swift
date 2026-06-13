import AppKit
import Bonsplit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage

typealias ActionDispatchActivityAppender = (
  _ result: ActionDispatchResult,
  _ request: ActionRequest,
  _ context: ActionContextSnapshot,
  _ traceContext: RuntimeTraceContext?
) -> Error?

typealias ActionPostDispatchObserver = @MainActor (ActionRequest, ActionDispatchResult) -> Void

private final class WorkspaceTabTraceRecorder:
  WorkspaceTabLifecycleRecording, PaneLayoutLifecycleRecording, PaneContentLifecycleRecording
{
  private let runtimeTraceRecorder: RuntimeTraceRecorder

  init(runtimeTraceRecorder: RuntimeTraceRecorder) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func recordCreate(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "create")
  }

  func recordSelect(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "select")
  }

  func recordRename(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "rename")
  }

  func recordClose(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "close")
  }

  func recordSplitRight(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.split_right",
      tabID: tabID,
      selectedSlotID: nil,
      slotCount: nil,
      additional: splitAttributes(
        sourceSlotID: sourceSlotID,
        createdSlotID: createdSlotID,
        createdPaneContentID: createdPaneContentID,
        splitID: splitID
      )
    )
  }

  func recordSplitDown(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.split_down",
      tabID: tabID,
      selectedSlotID: nil,
      slotCount: nil,
      additional: splitAttributes(
        sourceSlotID: sourceSlotID,
        createdSlotID: createdSlotID,
        createdPaneContentID: createdPaneContentID,
        splitID: splitID
      )
    )
  }

  func recordReconcile(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.reconcile",
      tabID: tabID,
      selectedSlotID: selectedSlotID,
      slotCount: slotCount
    )
  }

  func recordValidationFailed(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int,
    reason: String
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.validation_failed",
      tabID: tabID,
      selectedSlotID: selectedSlotID,
      slotCount: slotCount,
      additional: ["pane_layout.validation_reason": .string(reason)],
      status: .failed
    )
  }

  func recordMount(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.mount",
      paneID: paneID,
      context: context,
      startedAt: date
    )
  }

  func recordFocus(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.focus",
      paneID: paneID,
      context: context,
      startedAt: date
    )
  }

  func recordClose(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.close",
      paneID: paneID,
      context: context,
      startedAt: date
    )
  }

  func recordFailure(paneID: PaneContentID?, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.surface_failed",
      paneID: paneID,
      context: context,
      startedAt: date,
      additional: failureAttributes(for: context.diagnosticCode),
      status: .failed
    )
  }

  private func startSpan(for tabID: WorkspaceTabID, lifecycle: String) {
    let span = runtimeTraceRecorder.startSpan(
      name: "workspace_tab.lifecycle.\(lifecycle)",
      category: .paneLifecycle,
      attributes: ["workspace_tab.id": .string(tabID.rawValue)]
    )
    span.finish(status: .succeeded)
  }

  private func splitAttributes(
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "pane_layout.created_slot_id": .string(createdSlotID.rawValue),
      "pane_layout.created_pane_content_id": .string(createdPaneContentID.rawValue),
    ]
    if let sourceSlotID {
      attributes["pane_layout.source_slot_id"] = .string(sourceSlotID.rawValue)
    }
    if let splitID {
      attributes["pane_layout.split_id"] = .string(splitID)
    }
    return attributes
  }

  private func startPaneLayoutSpan(
    name: String,
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int?,
    additional: [String: RuntimeTraceAttributeValue] = [:],
    status: RuntimeTraceStatus = .succeeded
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace_tab.id": .string(tabID.rawValue)
    ]
    if let selectedSlotID {
      attributes["pane_layout.selected_slot_id"] = .string(selectedSlotID.rawValue)
    }
    if let slotCount {
      attributes["pane_layout.slot_count"] = .number(Double(slotCount))
    }
    attributes.merge(additional, uniquingKeysWith: { _, new in new })

    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: attributes
    )
    span.finish(status: status)
  }

  private func startPaneLifecycleSpan(
    name: String,
    paneID: PaneContentID?,
    context: PaneContentLifecycleContext,
    startedAt: Date,
    additional: [String: RuntimeTraceAttributeValue] = [:],
    status: RuntimeTraceStatus = .succeeded
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace_tab.id": .string(context.workspaceTabID.rawValue)
    ]
    if let paneID {
      attributes["pane.id"] = .string(paneID.rawValue)
      attributes["pane_content.id"] = .string(paneID.rawValue)
    }
    if let paneKind = context.paneKind {
      attributes["pane.kind"] = .string(paneKind.rawValue)
    }
    if let previousFocusedPaneContentID = context.previousFocusedPaneContentID {
      attributes["pane.previous_focused_id"] = .string(previousFocusedPaneContentID.rawValue)
    }
    if let selectedSlotID = context.selectedSlotID {
      attributes["pane_layout.selected_slot_id"] = .string(selectedSlotID.rawValue)
    }
    if let diagnosticCode = context.diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    attributes.merge(additional, uniquingKeysWith: { _, new in new })

    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: attributes,
      startedAt: startedAt
    )
    span.finish(status: status)
  }

  private func failureAttributes(
    for diagnosticCode: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    guard let diagnosticCode else {
      return [:]
    }
    return [
      "failure.message": .string(diagnosticCode),
      "failure.reason": .string(diagnosticCode),
    ]
  }
}

struct ActionDispatchTraceContext {
  let runtimeTraceRecorder: RuntimeTraceRecorder?
  let recorder: AppLifecycleRecording
  let appendActivity: ActionDispatchActivityAppender

  init(
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    appendActivity: @escaping ActionDispatchActivityAppender = { _, _, _, _ in nil }
  ) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.recorder = recorder
    self.appendActivity = appendActivity
  }
}

@MainActor
private func tracePaneOperation(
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
private func traceWorkspaceTabOperation(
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
private func traceUnavailableOperation(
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

  if let paneID = target?.paneID ?? context.focusedPane?.id {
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
  return context.focusedPane?.kind
}

@MainActor
extension WorkspaceTabActionHandlers {
  static func storeBacked(_ store: WorkspaceTabStore) -> WorkspaceTabActionHandlers {
    WorkspaceTabActionHandlers(
      create: { _, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.create")
        }

        return MainActor.assumeIsolated {
          _ = store.createTab()
          return succeeded("workspace_tab.create")
        }
      },
      select: { request, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.select")
        }
        guard let id = payloadString("workspace_tab_id", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.select",
            message: "Missing workspace tab ID.",
            diagnosticCode: "missing_workspace_tab_id"
          )
        }

        return MainActor.assumeIsolated {
          switch store.selectTab(WorkspaceTabID(id)) {
          case .selected:
            return succeeded("workspace_tab.select")
          case .notFound:
            return workspaceTabNotFound()
          }
        }
      },
      rename: { request, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.rename")
        }
        guard let id = payloadString("workspace_tab_id", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.rename",
            message: "Missing workspace tab ID.",
            diagnosticCode: "missing_workspace_tab_id"
          )
        }
        guard let title = payloadString("title", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.rename",
            message: "Missing workspace tab title.",
            diagnosticCode: "missing_workspace_tab_title"
          )
        }

        return MainActor.assumeIsolated {
          switch store.renameTab(WorkspaceTabID(id), title: title) {
          case .renamed:
            return succeeded("workspace_tab.rename")
          case .invalidTitle:
            return .unavailable(
              ActionUnavailable(
                reason: "Workspace tab title cannot be empty.",
                diagnosticCode: "invalid_workspace_tab_title"
              ))
          case .notFound:
            return workspaceTabNotFound()
          }
        }
      },
      close: { request, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.close")
        }
        guard let id = payloadString("workspace_tab_id", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.close",
            message: "Missing workspace tab ID.",
            diagnosticCode: "missing_workspace_tab_id"
          )
        }

        return MainActor.assumeIsolated {
          switch store.closeTab(WorkspaceTabID(id)) {
          case .closed:
            return succeeded("workspace_tab.close")
          case .lastTabRejected:
            return .unavailable(
              ActionUnavailable(
                reason: "Cannot close the last workspace tab.",
                diagnosticCode: "last_workspace_tab"
              ))
          case .notFound:
            return workspaceTabNotFound()
          }
        }
      }
    )
  }

  private nonisolated static func payloadString(
    _ key: String,
    in request: ActionRequest
  ) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }

  private nonisolated static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private nonisolated static func workspaceTabNotFound() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "Workspace tab was not found.",
        diagnosticCode: "workspace_tab_not_found"
      ))
  }

  private nonisolated static func offMainThreadFailure(actionID: ActionID) -> ActionDispatchResult {
    missingPayloadFailure(
      actionID: actionID,
      message: "Workspace tab actions must run on the main thread.",
      diagnosticCode: "workspace_tab_runtime_off_main_thread"
    )
  }

  private nonisolated static func missingPayloadFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }
}

@MainActor
extension PaneActionHandlers {
  static func storeBacked(
    store: WorkspaceTabStore,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> PaneActionHandlers {
    return PaneActionHandlers(
      splitRightAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      splitRight: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.split_right",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("right")]
          ) {
            dispatchSplitRight(
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      splitDownAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      splitDown: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.split_down",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("down")]
          ) {
            dispatchSplitDown(
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      closeAvailability: { request, context in
        MainActor.assumeIsolated {
          closeAvailability(request: request, context: context, store: store)
        }
      },
      close: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.close",
            actionID: request.id,
            context: context,
            target: target,
            store: store
          ) {
            dispatchClose(
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      focusAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      focus: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.focus",
            actionID: request.id,
            context: context,
            target: target,
            store: store
          ) {
            dispatchFocus(
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      focusLeftAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .left,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      focusLeft: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.focus",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("left")]
          ) {
            dispatchFocusAdjacent(
              direction: .left,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      focusRightAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .right,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      focusRight: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.focus",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("right")]
          ) {
            dispatchFocusAdjacent(
              direction: .right,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      focusUpAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .up,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      focusUp: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.focus",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("up")]
          ) {
            dispatchFocusAdjacent(
              direction: .up,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      focusDownAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .down,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      focusDown: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.focus",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("down")]
          ) {
            dispatchFocusAdjacent(
              direction: .down,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      moveLeftAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .left,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      moveLeft: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.move",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("left")]
          ) {
            dispatchMoveAdjacent(
              direction: .left,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      moveRightAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .right,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      moveRight: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.move",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("right")]
          ) {
            dispatchMoveAdjacent(
              direction: .right,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      moveUpAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .up,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      moveUp: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.move",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("up")]
          ) {
            dispatchMoveAdjacent(
              direction: .up,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      moveDownAvailability: { request, context in
        MainActor.assumeIsolated {
          adjacentPaneAvailability(
            request: request,
            direction: .down,
            context: context,
            store: store,
            surfaceForTab: surfaceForTab
          )
        }
      },
      moveDown: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.move",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: ["pane.direction": .string("down")]
          ) {
            dispatchMoveAdjacent(
              direction: .down,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      reorderInSlotAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      reorderInSlot: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          let targetIndex = payloadInt("target_index", in: request)
          let traceAttributes: [String: RuntimeTraceAttributeValue] =
            targetIndex.map { ["pane.target_index": .number(Double($0))] } ?? [:]
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.reorder_in_slot",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: traceAttributes
          ) {
            dispatchReorderInSlot(
              request: request,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      moveToSlotAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      moveToSlot: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          let targetSlotID = payloadString("target_slot_id", in: request)
          let targetIndex = payloadInt("target_index", in: request)
          var traceAttributes: [String: RuntimeTraceAttributeValue] = [:]
          if let targetSlotID {
            traceAttributes["pane.target_slot_id"] = .string(targetSlotID)
          }
          if let targetIndex {
            traceAttributes["pane.target_index"] = .number(Double(targetIndex))
          }
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.move_to_slot",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: traceAttributes
          ) {
            dispatchMoveToSlot(
              request: request,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      splitWithPaneAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      splitWithPane: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          let targetSlotID = payloadString("target_slot_id", in: request)
          let edge = payloadString("edge", in: request)
          var traceAttributes: [String: RuntimeTraceAttributeValue] = [:]
          if let targetSlotID {
            traceAttributes["pane.target_slot_id"] = .string(targetSlotID)
          }
          if let edge {
            traceAttributes["pane.edge"] = .string(edge)
          }
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.split_with_pane",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: traceAttributes
          ) {
            dispatchSplitWithPane(
              request: request,
              target: target,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      renameAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      rename: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          let title = payloadString("title", in: request)
          let traceAttributes: [String: RuntimeTraceAttributeValue] =
            title.map { ["pane.title": .string($0)] } ?? [:]
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.rename",
            actionID: request.id,
            context: context,
            target: target,
            store: store,
            additionalAttributes: traceAttributes
          ) {
            dispatchRename(
              request: request,
              target: target,
              store: store,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      clearTitleAvailability: { request, context in
        MainActor.assumeIsolated {
          focusedPaneAvailability(request: request, context: context, store: store)
        }
      },
      clearTitle: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.clear_title",
            actionID: request.id,
            context: context,
            target: target,
            store: store
          ) {
            dispatchClearTitle(
              target: target,
              store: store,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      toggleMaximizeAvailability: { request, context in
        MainActor.assumeIsolated {
          maximizeAvailability(request: request, context: context, store: store)
        }
      },
      toggleMaximize: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          return tracePaneOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "pane.operation.toggle_maximize",
            actionID: request.id,
            context: context,
            target: target,
            store: store
          ) {
            dispatchToggleMaximize(
              target: target,
              store: store,
              surfaceForTab: surfaceForTab
            )
          }
        }
      },
      tabNextAvailability: { _, context in
        MainActor.assumeIsolated {
          workspaceTabNextAvailability(store: store, context: context, direction: 1)
        }
      },
      tabNext: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          traceWorkspaceTabOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "workspace_tab.operation.navigate",
            actionID: request.id,
            context: context,
            additionalAttributes: ["workspace_tab.navigation": .string("next")]
          ) {
            selectAdjacentTab(store: store, context: context, offset: 1)
          }
        }
      },
      tabPreviousAvailability: { _, context in
        MainActor.assumeIsolated {
          workspaceTabNextAvailability(store: store, context: context, direction: -1)
        }
      },
      tabPrevious: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          traceWorkspaceTabOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "workspace_tab.operation.navigate",
            actionID: request.id,
            context: context,
            additionalAttributes: ["workspace_tab.navigation": .string("previous")]
          ) {
            selectAdjacentTab(store: store, context: context, offset: -1)
          }
        }
      },
      tabFirstAvailability: { _, _ in
        MainActor.assumeIsolated {
          !store.tabs.isEmpty
            ? .available
            : .unavailable(
              ActionUnavailable(
                reason: "No workspace tab is available.",
                diagnosticCode: "missing_workspace_tab"
              ))
        }
      },
      tabFirst: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          guard let firstTabID = store.tabs.first?.id else {
            return paneUnavailable(
              reason: "No workspace tab is available.",
              diagnosticCode: "missing_workspace_tab"
            )
          }
          _ = store.selectTab(firstTabID)
          return traceWorkspaceTabOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "workspace_tab.operation.navigate",
            actionID: request.id,
            context: context,
            additionalAttributes: ["workspace_tab.navigation": .string("first")]
          ) {
            succeeded("workspace_tab.first")
          }
        }
      },
      tabLastAvailability: { _, _ in
        MainActor.assumeIsolated {
          !store.tabs.isEmpty
            ? .available
            : .unavailable(
              ActionUnavailable(
                reason: "No workspace tab is available.",
                diagnosticCode: "missing_workspace_tab"
              ))
        }
      },
      tabLast: { request, context in
        guard Thread.isMainThread else {
          return paneOffMainThreadFailure(actionID: request.id)
        }
        return MainActor.assumeIsolated {
          guard let lastTabID = store.tabs.last?.id else {
            return paneUnavailable(
              reason: "No workspace tab is available.",
              diagnosticCode: "missing_workspace_tab"
            )
          }
          _ = store.selectTab(lastTabID)
          return traceWorkspaceTabOperation(
            runtimeTraceRecorder: runtimeTraceRecorder,
            spanName: "workspace_tab.operation.navigate",
            actionID: request.id,
            context: context,
            additionalAttributes: ["workspace_tab.navigation": .string("last")]
          ) {
            succeeded("workspace_tab.last")
          }
        }
      }
    )
  }

  private static func dispatchSplitRight(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performSplitRight(targetPaneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.split_right")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Split pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      return paneUnavailable(reason: "Split pane is unavailable.", diagnosticCode: code)
    }
  }

  private static func dispatchSplitDown(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performSplitDown(targetPaneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.split_down")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Split pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      return paneUnavailable(reason: "Split pane is unavailable.", diagnosticCode: code)
    }
  }

  private static func dispatchClose(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performClose(paneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.close")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Close pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      switch code {
      case "last_pane_rejected":
        return .unavailable(
          ActionUnavailable(
            reason: "Cannot close the last pane.",
            diagnosticCode: code
          ))
      default:
        return paneUnavailable(reason: "Close pane is unavailable.", diagnosticCode: code)
      }
    }
  }

  private static func dispatchFocus(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performFocus(paneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.focus")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Focus pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      return paneUnavailable(reason: "Focus pane is unavailable.", diagnosticCode: code)
    }
  }

  private static func dispatchFocusAdjacent(
    direction: NavigationDirection,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performFocusAdjacent(direction: direction, from: paneID) {
    case .succeeded:
      return succeeded(adjacentActionID(for: "pane.focus", direction: direction))
    case .rejected(let code):
      return paneUnavailable(reason: "Focus adjacent pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "No adjacent pane is available.", diagnosticCode: code)
    }
  }

  private static func dispatchMoveAdjacent(
    direction: NavigationDirection,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performMove(direction: direction, paneContentID: paneID) {
    case .succeeded:
      return succeeded(adjacentActionID(for: "pane.move", direction: direction))
    case .rejected(let code):
      return paneUnavailable(reason: "Move adjacent pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "No adjacent pane is available.", diagnosticCode: code)
    }
  }

  private static func dispatchReorderInSlot(
    request: ActionRequest,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    guard let targetIndex = payloadInt("target_index", in: request) else {
      return paneUnavailable(
        reason: "Missing pane reorder target index.", diagnosticCode: "missing_pane_target_index")
    }

    switch surface.performReorderInSlot(paneContentID: paneID, targetIndex: targetIndex) {
    case .succeeded:
      return succeeded("pane.reorder_in_slot")
    case .rejected(let code):
      return paneUnavailable(reason: "Reorder pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Reorder pane is unavailable.", diagnosticCode: code)
    }
  }

  private static func dispatchMoveToSlot(
    request: ActionRequest,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    guard
      let targetSlotID = payloadString("target_slot_id", in: request).map(
        PaneSlotID.init(rawValue:))
    else {
      return paneUnavailable(
        reason: "Missing pane target slot.", diagnosticCode: "missing_pane_target_slot")
    }
    let targetIndex = payloadInt("target_index", in: request)

    switch surface.performMoveToSlot(
      paneContentID: paneID,
      targetSlotID: targetSlotID,
      targetIndex: targetIndex
    ) {
    case .succeeded:
      return succeeded("pane.move_to_slot")
    case .rejected(let code):
      return paneUnavailable(reason: "Move pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Move pane is unavailable.", diagnosticCode: code)
    }
  }

  private static func dispatchSplitWithPane(
    request: ActionRequest,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    guard
      let targetSlotID = payloadString("target_slot_id", in: request).map(
        PaneSlotID.init(rawValue:))
    else {
      return paneUnavailable(
        reason: "Missing pane target slot.", diagnosticCode: "missing_pane_target_slot")
    }
    guard let edge = payloadString("edge", in: request).flatMap(PaneSplitDropEdge.init(rawValue:))
    else {
      return paneUnavailable(
        reason: "Missing pane split edge.", diagnosticCode: "invalid_pane_split_edge")
    }

    switch surface.performSplitWithPane(
      paneContentID: paneID,
      targetSlotID: targetSlotID,
      edge: edge
    ) {
    case .succeeded:
      return succeeded("pane.split_with_pane")
    case .rejected(let code):
      return paneUnavailable(reason: "Split pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Split pane is unavailable.", diagnosticCode: code)
    }
  }

  private static func dispatchRename(
    request: ActionRequest,
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard
      let title = payloadString("title", in: request)?.trimmingCharacters(
        in: .whitespacesAndNewlines)
    else {
      return paneUnavailable(reason: "Missing pane title.", diagnosticCode: "missing_pane_title")
    }
    guard !title.isEmpty else {
      return paneUnavailable(
        reason: "Pane title cannot be empty.", diagnosticCode: "invalid_pane_title")
    }

    switch store.renamePaneContent(paneID, in: tabID, title: title) {
    case .renamed, .cleared:
      surfaceForTab(tabID)?.updatePaneContentTitle(paneContentID: paneID, titleOverride: title)
      return succeeded("pane.rename")
    case .invalidTitle:
      return paneUnavailable(
        reason: "Pane title cannot be empty.", diagnosticCode: "invalid_pane_title")
    case .tabNotFound:
      return paneUnavailable(
        reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found")
    case .paneNotFound:
      return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    }
  }

  private static func dispatchClearTitle(
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }

    switch store.clearPaneContentTitle(paneID, in: tabID) {
    case .cleared, .renamed:
      surfaceForTab(tabID)?.updatePaneContentTitle(paneContentID: paneID, titleOverride: nil)
      return succeeded("pane.clear_title")
    case .invalidTitle:
      return paneUnavailable(
        reason: "Pane title cannot be empty.", diagnosticCode: "invalid_pane_title")
    case .tabNotFound:
      return paneUnavailable(
        reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found")
    case .paneNotFound:
      return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    }
  }

  private static func dispatchToggleMaximize(
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performToggleMaximize(paneContentID: paneID) {
    case .succeeded:
      switch store.toggleMaximizedPane(paneID, in: tabID) {
      case .maximized, .restored:
        return succeeded("pane.toggle_maximize")
      case .unavailableSinglePane:
        _ = surface.performToggleMaximize(paneContentID: paneID)
        return paneUnavailable(
          reason: "Pane maximize is not available.", diagnosticCode: "pane_maximize_unavailable")
      case .tabNotFound:
        _ = surface.performToggleMaximize(paneContentID: paneID)
        return paneUnavailable(
          reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found")
      case .paneNotFound:
        _ = surface.performToggleMaximize(paneContentID: paneID)
        return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
      }
    case .rejected(let code):
      return paneUnavailable(reason: "Pane maximize was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Pane maximize is not available.", diagnosticCode: code)
    }
  }

  private static func selectAdjacentTab(
    store: WorkspaceTabStore,
    context: ActionContextSnapshot,
    offset: Int
  ) -> ActionDispatchResult {
    guard !store.tabs.isEmpty else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }

    let sourceTabID = context.workspaceTab?.id ?? store.selectedTabID
    guard let selectedIndex = store.tabs.firstIndex(where: { $0.id == sourceTabID }) else {
      return paneUnavailable(
        reason: "Workspace tab was not found.",
        diagnosticCode: "workspace_tab_not_found"
      )
    }

    guard store.tabs.count > 1 else {
      return paneUnavailable(
        reason: offset > 0 ? "No next workspace tab." : "No previous workspace tab.",
        diagnosticCode: offset > 0 ? "no_next_workspace_tab" : "no_previous_workspace_tab"
      )
    }

    let targetIndex = (selectedIndex + offset + store.tabs.count) % store.tabs.count
    _ = store.selectTab(store.tabs[targetIndex].id)
    return succeeded(offset > 0 ? "workspace_tab.next" : "workspace_tab.previous")
  }

  private static func closeAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> ActionAvailability {
    guard let selectedTab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request,
      context: context,
      store: store
    ) {
      return .unavailable(unavailable)
    }
    guard selectedTab.paneContents.count > 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    }

    guard
      targetPaneID(
        request: request,
        context: context,
        store: store,
        tab: selectedTab
      ) != nil
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    return .available
  }

  private static func focusedPaneAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> ActionAvailability {
    guard let selectedTab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    let requestedPaneID = payloadString("pane_id", in: request).map(PaneContentID.init(rawValue:))
    if let paneID = requestedPaneID {
      if !selectedTab.paneContents.contains(where: { $0.id == paneID }) {
        return .unavailable(
          ActionUnavailable(
            reason: "Pane was not found.",
            diagnosticCode: "pane_not_found"
          ))
      }
    } else if let paneID = context.focusedPane?.id,
      !selectedTab.paneContents.contains(where: { $0.id == paneID })
    {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane was not found.",
          diagnosticCode: "pane_not_found"
        ))
    }
    guard
      targetPaneID(
        request: request,
        context: context,
        store: store,
        tab: selectedTab
      ) != nil
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    return .available
  }

  private static func adjacentPaneAvailability(
    request: ActionRequest,
    direction: NavigationDirection,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionAvailability {
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request, context: context, store: store)
    {
      return .unavailable(unavailable)
    }
    guard let tab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    }
    let tabID = tab.id
    guard let paneID = targetPaneID(request: request, context: context, store: store, tab: tab)
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    guard let surface = surfaceForTab(tabID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
      )
    }
    guard surface.hasAdjacentPane(direction: direction, from: paneID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No adjacent pane is available.",
          diagnosticCode: "pane_adjacent_target_missing"
        ))
    }
    return .available
  }

  private static func maximizeAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> ActionAvailability {
    guard let selectedTab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request, context: context, store: store)
    {
      return .unavailable(unavailable)
    }
    guard
      let focusedPaneContentID = targetPaneID(
        request: request,
        context: context,
        store: store,
        tab: selectedTab
      )
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    guard selectedTab.layoutState.slotRecords.count > 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane maximize is not available.",
          diagnosticCode: "pane_maximize_unavailable"
        ))
    }
    guard selectedTab.paneContents.contains(where: { $0.id == focusedPaneContentID }) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane was not found.",
          diagnosticCode: "pane_not_found"
        ))
    }
    return .available
  }

  private static func targetTab(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> WorkspaceTabRecord? {
    let requestedTabID = payloadString("workspace_tab_id", in: request).map(
      WorkspaceTabID.init(rawValue:))
    if let requestedTabID {
      return store.tabs.first(where: { $0.id == requestedTabID })
    }

    if let contextTabID = context.workspaceTab?.id,
      let targetTab = store.tabs.first(where: { $0.id == contextTabID })
    {
      return targetTab
    }

    return store.selectedTab
  }

  private static func targetPaneID(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    tab: WorkspaceTabRecord
  ) -> PaneContentID? {
    let requestedPaneID = payloadString("pane_id", in: request).map(PaneContentID.init(rawValue:))
    if let paneID = requestedPaneID,
      tab.paneContents.contains(where: { $0.id == paneID })
    {
      return paneID
    }

    if requestedPaneID != nil {
      return nil
    }

    if let paneID = context.focusedPane?.id, tab.paneContents.contains(where: { $0.id == paneID }) {
      return paneID
    }

    guard let focusedPaneContentID = tab.focusState.focusedPaneContentID,
      tab.paneContents.contains(where: { $0.id == focusedPaneContentID })
    else {
      return nil
    }

    return focusedPaneContentID
  }

  private static func workspaceTabNextAvailability(
    store: WorkspaceTabStore,
    context: ActionContextSnapshot,
    direction: Int
  ) -> ActionAvailability {
    guard !store.tabs.isEmpty else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    let sourceTabID = context.workspaceTab?.id ?? store.selectedTabID
    guard store.tabs.contains(where: { $0.id == sourceTabID }) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab was not found.",
          diagnosticCode: "workspace_tab_not_found"
        ))
    }

    guard store.tabs.count > 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: direction > 0 ? "No next workspace tab." : "No previous workspace tab.",
          diagnosticCode: direction > 0 ? "no_next_workspace_tab" : "no_previous_workspace_tab"
        ))
    }
    return .available
  }

  private nonisolated static func paneUnavailable(reason: String, diagnosticCode: String)
    -> ActionDispatchResult
  {
    .unavailable(ActionUnavailable(reason: reason, diagnosticCode: diagnosticCode))
  }

  private nonisolated static func paneOffMainThreadFailure(actionID: ActionID)
    -> ActionDispatchResult
  {
    missingPayloadFailure(
      actionID: actionID,
      message: "Pane actions must run on the main thread.",
      diagnosticCode: "pane_runtime_off_main_thread"
    )
  }

  private nonisolated static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private nonisolated static func missingPayloadFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }

  private static func payloadString(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }

  private nonisolated static func payloadInt(_ key: String, in request: ActionRequest) -> Int? {
    guard case .number(let value)? = request.payload[key] else {
      return nil
    }
    return Int(value)
  }

  private nonisolated static func adjacentActionID(
    for prefix: String, direction: NavigationDirection
  ) -> ActionID {
    switch direction {
    case .left:
      return ActionID("\(prefix)_left")
    case .right:
      return ActionID("\(prefix)_right")
    case .up:
      return ActionID("\(prefix)_up")
    case .down:
      return ActionID("\(prefix)_down")
    }
  }
}

private struct PaneActionTarget {
  let tabID: WorkspaceTabID?
  let paneID: PaneContentID?
  let paneIDWasRequested: Bool

  @MainActor
  static func resolve(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> PaneActionTarget {
    let requestedTabID = payloadString("workspace_tab_id", in: request).map(
      WorkspaceTabID.init(rawValue:))
    let requestedPaneID = payloadString("pane_id", in: request).map(PaneContentID.init(rawValue:))
    return PaneActionTarget(
      tabID: requestedTabID ?? context.workspaceTab?.id ?? store.selectedTabID,
      paneID: requestedPaneID ?? context.focusedPane?.id
        ?? store.selectedTab?.focusState.focusedPaneContentID,
      paneIDWasRequested: requestedPaneID != nil
    )
  }

  private static func payloadString(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }
}

@MainActor
final class IbudoRuntime {
  let configuration: ConfigurationBootstrapResult?
  let database: AppDatabase
  let activityEventStore: ActivityEventStore
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let commandRoutingRuntime: CommandRoutingRuntime
  let workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording
  let workspaceTabStore: WorkspaceTabStore
  let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let actionDispatcher: ActionDispatcher
  let commandUsageStore: CommandUsageStore
  let commandPaletteController: CommandPaletteController
  let postDispatchObserver: ActionPostDispatchObserver?

  init(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: ActivityEventStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    commandRoutingRuntime: CommandRoutingRuntime,
    workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording,
    workspaceTabStore: WorkspaceTabStore,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    actionDispatcher: ActionDispatcher,
    commandUsageStore: CommandUsageStore,
    commandPaletteController: CommandPaletteController,
    postDispatchObserver: ActionPostDispatchObserver?
  ) {
    self.configuration = configuration
    self.database = database
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.commandRoutingRuntime = commandRoutingRuntime
    self.workspaceTabLifecycleRecorder = workspaceTabLifecycleRecorder
    self.workspaceTabStore = workspaceTabStore
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.actionDispatcher = actionDispatcher
    self.commandUsageStore = commandUsageStore
    self.commandPaletteController = commandPaletteController
    self.postDispatchObserver = postDispatchObserver
  }

  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    workspaceTabStore.actionContext(focusedWindowID: focusedWindowID)
  }
}

@MainActor
enum RuntimeLaunchBootstrap {
  static func runtime(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    copyToPasteboard: @escaping @Sendable (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    },
    shellActions: ShellActionHandlers? = nil,
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    usageScores: (@Sendable () throws -> [ActionID: Int])? = nil,
    workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid()
  ) throws -> IbudoRuntime {
    let runtimeTraceRecorder = runtimeTraceRecorder ?? defaultRuntimeTraceRecorder()
    let runtimeSpan = runtimeTraceRecorder.startSpan(name: "startup.runtime", category: .startup)

    do {
      let usageStore = CommandUsageStore(database: database)
      let activityEventStore = activityEventStore ?? ActivityEventStore(database: database)
      let usageScoreCache = usageScoreCache(
        usageStore: usageStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        usageScores: usageScores
      )
      let controllerBox = CommandPaletteControllerBox()
      let shellActions =
        shellActions
        ?? defaultShellActions(
          controllerBox: controllerBox,
          runtimeTraceRecorder: runtimeTraceRecorder,
          copyToPasteboard: copyToPasteboard
        )

      let workspaceTabLifecycleRecorder = WorkspaceTabTraceRecorder(
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      let workspaceTabStore = WorkspaceTabStore(
        idGenerator: workspaceTabIDGenerator,
        lifecycleRecorder: workspaceTabLifecycleRecorder,
        paneLifecycleRecorder: workspaceTabLifecycleRecorder
      )
      let bonsplitWorkspaceTabSurfaceRegistry = BonsplitWorkspaceTabSurfaceRegistry()
      let registry = try ActionRegistry.builtIns(
        shellActions: shellActions,
        workspaceTabActions: .storeBacked(workspaceTabStore),
        paneActions: .storeBacked(
          store: workspaceTabStore,
          runtimeTraceRecorder: runtimeTraceRecorder,
          surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
        )
      )
      let actionDispatcher = ActionDispatcher(
        registry: registry,
        availabilityRejectionObserver: { request, context, unavailable in
          guard Thread.isMainThread else {
            return
          }
          MainActor.assumeIsolated {
            traceUnavailableOperation(
              runtimeTraceRecorder: runtimeTraceRecorder,
              request: request,
              context: context,
              unavailable: unavailable,
              store: workspaceTabStore
            )
          }
        }
      )
      let commandRoutingRuntime = try runtimeTraceRecorder.withSpan(
        name: "startup.command_routing",
        category: .startup,
        parent: runtimeSpan.context
      ) {
        let runtime = CommandRoutingLaunchBootstrap.runtime(
          configuration: configuration,
          registry: registry,
          dispatcher: actionDispatcher
        )
        CommandRoutingLaunchBootstrap.recordShortcutDiagnostics(runtime, recorder: recorder)
        return runtime
      }
      let controller = commandPaletteController(
        registry: registry,
        workspaceTabStore: workspaceTabStore,
        controllerBox: controllerBox,
        usageScoreCache: usageScoreCache,
        recorder: recorder,
        traceDependencies: CommandPaletteTraceDependencies(
          commandRoutingRuntime: commandRoutingRuntime,
          activityEventStore: activityEventStore,
          runtimeTraceRecorder: runtimeTraceRecorder,
          postDispatchObserver: postDispatchObserver
        )
      )
      controllerBox.controller = controller
      usageScoreCache.onScoresChanged = { [weak controller] in
        controller?.refreshResultsIfOpen()
      }

      runtimeSpan.finish(status: .succeeded)
      return IbudoRuntime(
        configuration: configuration,
        database: database,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        commandRoutingRuntime: commandRoutingRuntime,
        workspaceTabLifecycleRecorder: workspaceTabLifecycleRecorder,
        workspaceTabStore: workspaceTabStore,
        bonsplitWorkspaceTabSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        actionDispatcher: actionDispatcher,
        commandUsageStore: usageStore,
        commandPaletteController: controller,
        postDispatchObserver: postDispatchObserver
      )
    } catch let cancellation as CancellationError {
      runtimeSpan.cancel()
      throw cancellation
    } catch {
      runtimeSpan.fail(error: error)
      throw error
    }
  }

  private static func defaultRuntimeTraceRecorder() -> RuntimeTraceRecorder {
    RuntimeTraceRecorder(
      writer: RuntimeTraceFileWriter(traceURL: DiagnosticsPathResolver().runtimeTraceURL))
  }

  private static func usageScoreCache(
    usageStore: CommandUsageStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    usageScores: (@Sendable () throws -> [ActionID: Int])?
  ) -> CommandUsageScoreCache {
    let loadUsageScores =
      usageScores ?? {
        try usageStore.frecencyScores()
      }
    return CommandUsageScoreCache(
      loadScores: loadUsageScores,
      recordUse: { actionID in
        try runtimeTraceRecorder.withSpan(
          name: "storage.command_usage.record_use",
          category: .storage,
          attributes: [
            "action.id": .string(actionID.rawValue)
          ]
        ) {
          try usageStore.recordUse(actionID: actionID)
        }
      }
    )
  }

  private static func defaultShellActions(
    controllerBox: CommandPaletteControllerBox,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    copyToPasteboard: @escaping @Sendable (String) -> Void
  ) -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { context in
        let span = runtimeTraceRecorder.startSpan(
          name: "palette.open",
          category: .action,
          attributes: contextAttributes(for: context)
        )
        runOnMainActor { controllerBox.controller?.open(context: context) }
        span.finish(status: .succeeded)
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { context in
        let text = ShellActionContextFormatter.format(context)
        runOnMainActor { copyToPasteboard(text) }
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      }
    )
  }

  private static func commandPaletteController(
    registry: ActionRegistry,
    workspaceTabStore: WorkspaceTabStore,
    controllerBox: CommandPaletteControllerBox,
    usageScoreCache: CommandUsageScoreCache,
    recorder: AppLifecycleRecording,
    traceDependencies: CommandPaletteTraceDependencies
  ) -> CommandPaletteController {
    let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
      request,
      context in
      traceDependencies.commandRoutingRuntime.dispatcher.availability(request, context: context)
    }

    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: shortcutLabels(from: traceDependencies.commandRoutingRuntime.shortcutMap),
      availability: availability
    )
    let paneSource = PaneRootSearchSource(
      availability: availability
    )
    let engine = RootSearchEngine()
    return CommandPaletteController(
      searchRows: { query in
        let span = traceDependencies.runtimeTraceRecorder.startSpan(
          name: "palette.search",
          category: .action,
          attributes: [
            "query.length": .number(Double(query.rawValue.count))
          ]
        )
        let capturedContext = controllerBox.controller?.openedContext ?? ActionContextSnapshot()
        let context = RootSearchContext(
          capturedActionContext: capturedContext,
          activeContexts: ActionContextDeriver.activeContexts(for: capturedContext),
          paletteOpen: controllerBox.controller?.isOpen == true,
          panes: workspaceTabStore.selectedTab?.paneContents.map { pane in
            PaneSearchContext(
              id: pane.id,
              index: pane.displayIndex,
              kind: pane.kind,
              title: pane.effectiveTitle,
              workspaceTabID: workspaceTabStore.selectedTabID
            )
          } ?? []
        )
        usageScoreCache.warmIfNeeded()
        let scores = usageScoreCache.scores
        let rows = source.rows(context: context) + paneSource.rows(context: context)
        let sections = engine.search(query, rows: rows, usage: scores, context: context, limit: 50)
          .sections
        let rowCount = sections.reduce(0) { count, section in
          count + section.rows.count
        }
        span.finish(
          status: .succeeded,
          attributes: [
            "palette.section_count": .number(Double(sections.count)),
            "palette.row_count": .number(Double(rowCount)),
          ]
        )
        return sections
      },
      dispatch: { request, context in
        let selectionSpan = traceDependencies.runtimeTraceRecorder.startSpan(
          name: "palette.dispatch_selected",
          category: .action,
          attributes: [
            "action.id": .string(request.id.rawValue)
          ]
        )
        let traceContext = ActionDispatchTraceContext(
          runtimeTraceRecorder: traceDependencies.runtimeTraceRecorder,
          recorder: recorder,
          appendActivity: { result, request, context, traceContext in
            ActivityLaunchRecorder.record(
              result,
              request: request,
              context: context,
              store: traceDependencies.activityEventStore,
              traceContext: traceContext,
              runtimeTraceRecorder: traceDependencies.runtimeTraceRecorder,
              recorder: recorder
            )
          }
        )

        let result = dispatchWithTrace(
          request,
          context: context,
          runtime: traceDependencies.commandRoutingRuntime,
          source: "command_palette",
          tracing: traceContext
        )
        traceDependencies.postDispatchObserver?(request, result)
        selectionSpan.finish(
          status: traceStatus(for: result),
          attributes: traceAttributes(for: result)
        )
        return result
      },
      recordUsage: { actionID in
        usageScoreCache.record(actionID)
      }
    )
  }

  @discardableResult
  static func dispatchWithTrace(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext()
  ) -> ActionDispatchResult {
    let span = tracing.runtimeTraceRecorder?.startSpan(
      name: "action.dispatch",
      category: .action,
      attributes: dispatchSpanAttributes(request: request, source: source, context: context)
    )
    let result = runtime.dispatcher.dispatch(request, context: context)
    let appendFailure = tracing.appendActivity(result, request, context, span?.context)
    if let appendFailure {
      span?.addEvent(
        name: "activity_event.append.failed",
        attributes: [
          "action.id": .string(request.id.rawValue),
          "diagnostic.code": .string("activity_event.append.failed"),
          "failure.message": .string(LaunchFailureDetail.format(appendFailure)),
        ]
      )
    }
    span?.finish(
      status: RuntimeLaunchBootstrap.traceStatus(for: result),
      attributes: traceAttributes(for: result)
    )

    return result
  }

  static func dispatchSpanAttributes(
    request: ActionRequest,
    source: String,
    context: ActionContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(request.id.rawValue),
      "action.source": .string(source),
    ]

    if let windowID = context.focusedWindowID {
      attributes["context.window_id"] = .string(windowID)
    }

    if let workspaceTabID = context.workspaceTab?.id {
      attributes["context.workspace_tab_id"] = .string(workspaceTabID.rawValue)
    }

    if let paneID = context.focusedPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(repoPath)
    }

    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }

    return attributes
  }

  private nonisolated static func contextAttributes(
    for context: ActionContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [:]

    if let windowID = context.focusedWindowID {
      attributes["context.window_id"] = .string(windowID)
    }

    if let workspaceTabID = context.workspaceTab?.id {
      attributes["context.workspace_tab_id"] = .string(workspaceTabID.rawValue)
    }

    if let paneID = context.focusedPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(repoPath)
    }

    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }

    return attributes
  }

  private struct CommandPaletteTraceDependencies {
    let commandRoutingRuntime: CommandRoutingRuntime
    let activityEventStore: ActivityEventStore
    let runtimeTraceRecorder: RuntimeTraceRecorder
    let postDispatchObserver: ActionPostDispatchObserver?
  }

  private static func shortcutLabels(from map: EffectiveShortcutMap) -> [ActionID: String] {
    Dictionary(
      map.allBindings().map { binding in
        (binding.actionID, binding.shortcut.normalized)
      },
      uniquingKeysWith: { existing, _ in existing }
    )
  }

  private nonisolated static func runOnMainActor(
    _ operation: @escaping @MainActor @Sendable () -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(operation)
    } else {
      Task { @MainActor in
        operation()
      }
    }
  }

  private static func traceStatus(for result: ActionDispatchResult) -> RuntimeTraceStatus {
    switch result {
    case .succeeded:
      return .succeeded
    case .failed, .unavailable, .requiresConfirmation:
      return .failed
    }
  }

  private static func traceAttributes(for result: ActionDispatchResult) -> [String:
    RuntimeTraceAttributeValue]
  {
    switch result {
    case .succeeded:
      return ["action.result": .string("succeeded")]
    case .failed(let failure):
      return [
        "action.result": .string("failed"),
        "diagnostic.code": .string(failure.diagnostic.diagnosticCode),
      ]
    case .unavailable(let unavailable):
      return [
        "action.result": .string("unavailable"),
        "diagnostic.code": .string(unavailable.diagnosticCode),
      ]
    case .requiresConfirmation:
      return [
        "action.result": .string("requires_confirmation"),
        "diagnostic.code": .string("requires_confirmation"),
      ]
    }
  }
}

@MainActor
private final class CommandUsageScoreCache: @unchecked Sendable {
  private let loadScores: @Sendable () throws -> [ActionID: Int]
  private let recordUse: @Sendable (ActionID) throws -> Void
  private var isLoading = false
  private var hasLoaded = false
  private var scoreGeneration = 0
  var onScoresChanged: (@MainActor () -> Void)?
  private(set) var scores: [ActionID: Int] = [:]

  init(
    loadScores: @escaping @Sendable () throws -> [ActionID: Int],
    recordUse: @escaping @Sendable (ActionID) throws -> Void
  ) {
    self.loadScores = loadScores
    self.recordUse = recordUse
  }

  func warmIfNeeded() {
    guard !isLoading && !hasLoaded else {
      return
    }

    isLoading = true
    let loadGeneration = scoreGeneration
    let loadScores = loadScores
    Task.detached(priority: .utility) {
      let loadedScores = (try? loadScores()) ?? [:]
      await MainActor.run {
        self.isLoading = false
        guard self.scoreGeneration == loadGeneration else {
          return
        }
        self.scores = loadedScores
        self.hasLoaded = true
        self.onScoresChanged?()
      }
    }
  }

  func record(_ actionID: ActionID) {
    scoreGeneration += 1
    scores[actionID, default: 0] += 1
    hasLoaded = true
    onScoresChanged?()
    let recordUse = recordUse
    Task.detached(priority: .utility) {
      try? recordUse(actionID)
    }
  }
}

@MainActor
private final class CommandPaletteControllerBox {
  weak var controller: CommandPaletteController?
}

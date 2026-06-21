import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

final class WorkspaceTabTraceRecorder:
  WorkspaceTabLifecycleRecording, WorkspaceLifecycleRecording, PaneLayoutLifecycleRecording,
  PaneContentLifecycleRecording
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

  func recordWorkspaceCreate(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    startWorkspaceSpan(
      name: "workspace.lifecycle.create",
      workspaceID: workspaceID,
      workspaceName: workspaceName,
      index: index,
      selectedTabID: selectedTabID
    )
  }

  func recordWorkspaceSelect(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    startWorkspaceSpan(
      name: "workspace.lifecycle.select",
      workspaceID: workspaceID,
      workspaceName: workspaceName,
      index: index,
      selectedTabID: selectedTabID
    )
  }

  func recordWorkspaceRename(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    startWorkspaceSpan(
      name: "workspace.lifecycle.rename",
      workspaceID: workspaceID,
      workspaceName: workspaceName,
      index: index,
      selectedTabID: selectedTabID
    )
  }

  func recordWorkspaceDeleteRequest(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    startWorkspaceSpan(
      name: "workspace.lifecycle.delete_requested",
      workspaceID: workspaceID,
      workspaceName: workspaceName,
      index: index,
      selectedTabID: selectedTabID
    )
  }

  func recordWorkspaceDeleteBlocked(
    workspaceID: WorkspaceID,
    workspaceName: String?,
    index: Int?,
    selectedTabID: WorkspaceTabID?,
    diagnosticCode: String
  ) {
    startWorkspaceSpan(
      name: "workspace.lifecycle.delete_blocked",
      workspaceID: workspaceID,
      workspaceName: workspaceName,
      index: index,
      selectedTabID: selectedTabID,
      additional: ["diagnostic.code": .string(diagnosticCode)],
      status: .failed
    )
  }

  func recordWorkspaceDelete(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    startWorkspaceSpan(
      name: "workspace.lifecycle.delete",
      workspaceID: workspaceID,
      workspaceName: workspaceName,
      index: index,
      selectedTabID: selectedTabID
    )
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

  private func startWorkspaceSpan(
    name: String,
    workspaceID: WorkspaceID,
    workspaceName: String?,
    index: Int?,
    selectedTabID: WorkspaceTabID?,
    additional: [String: RuntimeTraceAttributeValue] = [:],
    status: RuntimeTraceStatus = .succeeded
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(workspaceID.rawValue)
    ]
    if let workspaceName {
      attributes["workspace.name"] = .string(workspaceName)
    }
    if let index {
      attributes["workspace.index"] = .number(Double(index))
    }
    if let selectedTabID {
      attributes["workspace.selected_tab_id"] = .string(selectedTabID.rawValue)
    }
    attributes.merge(additional, uniquingKeysWith: { _, new in new })

    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: attributes
    )
    span.finish(status: status)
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

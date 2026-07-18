import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

enum NvimRecoveryTraceEvent: String, CaseIterable {
  case started = "terminal.context.nvim.rebind_started"
  case waitingForBinding = "terminal.context.nvim.rebind_waiting_for_binding"
  case rebound = "terminal.context.nvim.rebound"
  case rejected = "terminal.context.nvim.rebind_rejected"
  case failed = "terminal.context.nvim.rebind_failed"

  var succeeded: Bool {
    self != .rejected && self != .failed
  }
}

struct NvimRuntimeTraceRecorder {
  private let runtimeTraceRecorder: RuntimeTraceRecorder

  init(runtimeTraceRecorder: RuntimeTraceRecorder) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func recordRecovery(
    _ event: NvimRecoveryTraceEvent,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    instanceID: String,
    reason: LocalControlRecoveryReasonCode,
    attempt: Int,
    bindingEpoch: String?,
    tmuxPaneID: String?,
    providerStatus: TerminalContextProviderStatus,
    requestID: String? = nil
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "recovery.reason": .string(reason.rawValue),
      "recovery.attempt": .number(Double(max(0, min(attempt, 100)))),
      "provider.status": .string(providerStatus.rawValue),
    ]
    if let bindingEpoch {
      attributes["binding.epoch"] = .string(bound(bindingEpoch))
    }
    if let tmuxPaneID {
      attributes["tmux.pane_id"] = .string(bound(tmuxPaneID))
    }
    if let requestID {
      attributes["request.id"] = .string(bound(requestID))
    }
    record(
      event.rawValue,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      attributes: attributes,
      diagnosticCodes: [],
      succeeded: event.succeeded
    )
  }

  func recordRegistered(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    cwdSource: TerminalContextCWDSource,
    providerStatus: TerminalContextProviderStatus,
    diagnosticCode: String?,
    diagnosticCodes: [String] = []
  ) {
    record(
      "terminal.context.nvim.registered",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      attributes: [
        "request.id": .string(bound(requestID)),
        "cwd.source": .string(cwdSource.rawValue),
        "provider.status": .string(providerStatus.rawValue),
      ],
      diagnosticCodes: combinedDiagnostics(diagnosticCode, diagnosticCodes)
    )
  }

  func recordUpdated(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    cwdSource: TerminalContextCWDSource,
    providerStatus: TerminalContextProviderStatus,
    diagnosticCode: String?,
    diagnosticCodes: [String] = []
  ) {
    record(
      "terminal.context.nvim.updated",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      attributes: [
        "request.id": .string(bound(requestID)),
        "cwd.source": .string(cwdSource.rawValue),
        "provider.status": .string(providerStatus.rawValue),
      ],
      diagnosticCodes: combinedDiagnostics(diagnosticCode, diagnosticCodes)
    )
  }

  func recordHeartbeat(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    cwdSource: TerminalContextCWDSource,
    revivedProvider: Bool,
    providerStatus: TerminalContextProviderStatus
  ) {
    record(
      "terminal.context.nvim.heartbeat",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      attributes: [
        "request.id": .string(bound(requestID)),
        "cwd.source": .string(cwdSource.rawValue),
        "provider.status": .string(providerStatus.rawValue),
        "provider.revived": .bool(revivedProvider),
      ],
      diagnosticCodes: []
    )
  }

  func recordUnregistered(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    cwdSource: TerminalContextCWDSource,
    providerStatus: TerminalContextProviderStatus
  ) {
    record(
      "terminal.context.nvim.unregistered",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      attributes: [
        "request.id": .string(bound(requestID)),
        "cwd.source": .string(cwdSource.rawValue),
        "provider.status": .string(providerStatus.rawValue),
      ],
      diagnosticCodes: []
    )
  }

  func recordOpenRequested(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    openMode: NvimOpenFileMode,
    capabilityNames: [NvimTerminalContextCapability]
  ) {
    recordRouting(
      "terminal.context.nvim.open_requested",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      attributes: ["open.mode": .string(openMode.rawValue)],
      capabilityNames: capabilityNames
    )
  }

  func recordOpenSucceeded(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    openMode: NvimOpenFileMode
  ) {
    recordRouting(
      "terminal.context.nvim.open_succeeded",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      attributes: ["open.mode": .string(openMode.rawValue)]
    )
  }

  func recordOpenFailed(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    openMode: NvimOpenFileMode?,
    controlErrorCode: String?,
    diagnosticCode: String?
  ) {
    var attributes = [String: RuntimeTraceAttributeValue]()
    if let openMode {
      attributes["open.mode"] = .string(openMode.rawValue)
    }
    addControlErrorCode(controlErrorCode, to: &attributes)
    recordRouting(
      "terminal.context.nvim.open_failed",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      attributes: attributes,
      diagnosticCodes: combinedDiagnostics(diagnosticCode, [])
    )
  }

  func recordFilePreviewRequested(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    capabilityNames: [NvimTerminalContextCapability]
  ) {
    recordRouting(
      "terminal.context.nvim.file_preview_requested",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      attributes: [:],
      capabilityNames: capabilityNames
    )
  }

  func recordFilePreviewRejected(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    controlErrorCode: String?,
    diagnosticCode: String?
  ) {
    var attributes = [String: RuntimeTraceAttributeValue]()
    addControlErrorCode(controlErrorCode, to: &attributes)
    recordRouting(
      "terminal.context.nvim.file_preview_rejected",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      attributes: attributes,
      diagnosticCodes: combinedDiagnostics(diagnosticCode, [])
    )
  }

  func recordNavigationHandled(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    instanceID: String,
    requestID: String,
    direction: ToolPaneNavigationDirection
  ) {
    recordNavigation(
      ToolPaneNavigationDiagnosticCase.handledNvimSplit.rawValue,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      requestID: requestID,
      direction: direction,
      result: .handledMovement
    )
  }

  func recordNavigationEdge(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    instanceID: String,
    requestID: String,
    direction: ToolPaneNavigationDirection
  ) {
    recordNavigation(
      ToolPaneNavigationDiagnosticCase.unhandledSurfaceEdge.rawValue,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      requestID: requestID,
      direction: direction,
      result: .toolEdge
    )
  }

  func recordNavigationFailed(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    instanceID: String,
    requestID: String,
    direction: ToolPaneNavigationDirection
  ) {
    recordNavigation(
      ToolPaneNavigationDiagnosticCase.failedNvimRPC.rawValue,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      requestID: requestID,
      direction: direction,
      result: .failedToolAction,
      diagnosticCode: ToolPaneNavigationDiagnosticCase.failedNvimRPC.rawValue
    )
  }

  private func record(
    _ name: String,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    instanceID: String,
    attributes additionalAttributes: [String: RuntimeTraceAttributeValue],
    diagnosticCodes: [String],
    succeeded: Bool = true
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(bound(workspaceID.rawValue)),
      "workspace_tab.id": .string(bound(workspaceTabID.rawValue)),
      "pane.id": .string(bound(paneID.rawValue)),
      "provider.kind": .string(TerminalContextProviderKind.nvimPlugin.rawValue),
      "source.tool": .string("nvim"),
      "source.instance_id": .string(bound(instanceID)),
    ]
    attributes.merge(additionalAttributes) { _, new in new }
    for (index, diagnosticCode) in diagnosticCodes.prefix(4).enumerated() {
      attributes[index == 0 ? "diagnostic.code" : "diagnostic.code.\(index)"] = .string(
        bound(diagnosticCode)
      )
    }
    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .diagnostics,
      attributes: attributes
    )
    span.finish(status: succeeded ? .succeeded : .failed)
  }

  private func recordRouting(
    _ name: String,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    attributes additionalAttributes: [String: RuntimeTraceAttributeValue],
    capabilityNames: [NvimTerminalContextCapability] = [],
    diagnosticCodes: [String] = []
  ) {
    var attributes = additionalAttributes
    attributes["request.id"] = .string(bound(requestID))
    addCapabilities(capabilityNames, to: &attributes)
    record(
      name,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      attributes: attributes,
      diagnosticCodes: diagnosticCodes
    )
  }

  private func addCapabilities(
    _ capabilities: [NvimTerminalContextCapability],
    to attributes: inout [String: RuntimeTraceAttributeValue]
  ) {
    for (index, capability) in capabilities.prefix(4).enumerated() {
      attributes["provider.capability.\(index)"] = .string(capability.rawValue)
    }
  }

  private func addControlErrorCode(
    _ controlErrorCode: String?,
    to attributes: inout [String: RuntimeTraceAttributeValue]
  ) {
    if let controlErrorCode {
      attributes["control.error_code"] = .string(bound(controlErrorCode))
    }
  }

  private func recordNavigation(
    _ name: String,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    instanceID: String,
    requestID: String,
    direction: ToolPaneNavigationDirection,
    result: ToolPaneNavigationResult,
    diagnosticCode: String? = nil
  ) {
    recordRouting(
      name,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      attributes: [
        "navigation.direction": .string(direction.rawValue),
        "navigation.result": .string(result.rawValue),
      ],
      diagnosticCodes: combinedDiagnostics(diagnosticCode, [])
    )
  }

  private func bound(_ value: String) -> String {
    String(value.prefix(128))
  }

  private func combinedDiagnostics(_ diagnosticCode: String?, _ diagnosticCodes: [String])
    -> [String]
  {
    if let diagnosticCode {
      return [diagnosticCode] + diagnosticCodes
    }
    return diagnosticCodes
  }
}

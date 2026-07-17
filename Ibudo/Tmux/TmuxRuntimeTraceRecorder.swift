import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

enum TmuxRecoveryTraceEvent: String, CaseIterable {
  case started = "terminal.context.tmux.recovery_started"
  case suspended = "terminal.context.tmux.recovery_suspended"
  case rebound = "terminal.context.tmux.rebound"
  case failed = "terminal.context.tmux.recovery_failed"

  var succeeded: Bool { self != .failed }
}

struct TmuxRuntimeTraceRecorder {
  private let runtimeTraceRecorder: RuntimeTraceRecorder

  init(runtimeTraceRecorder: RuntimeTraceRecorder) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func recordRecovery(
    _ event: TmuxRecoveryTraceEvent,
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
      "workspace.id": .string(bound(workspaceID.rawValue)),
      "workspace_tab.id": .string(bound(workspaceTabID.rawValue)),
      "pane.id": .string(bound(paneID.rawValue)),
      "provider.kind": .string(TerminalContextProviderKind.tmux.rawValue),
      "provider.status": .string(providerStatus.rawValue),
      "source.tool": .string("tmux"),
      "source.instance_id": .string(bound(instanceID)),
      "recovery.reason": .string(reason.rawValue),
      "recovery.attempt": .number(Double(max(0, min(attempt, 100)))),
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
    record(event.rawValue, attributes: attributes, succeeded: event.succeeded)
  }

  func recordLifecycle(
    _ name: String,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    tmuxPaneID: String?,
    revivedIdentity: Bool? = nil
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(bound(workspaceID.rawValue)),
      "workspace_tab.id": .string(bound(workspaceTabID.rawValue)),
      "pane.id": .string(bound(paneID.rawValue)),
      "provider.kind": .string(TerminalContextProviderKind.tmux.rawValue),
      "source.tool": .string("tmux"),
      "source.instance_id": .string(bound(instanceID)),
      "request.id": .string(bound(requestID)),
    ]
    if let tmuxPaneID {
      attributes["tmux.pane_id"] = .string(bound(tmuxPaneID))
    }
    if let revivedIdentity {
      attributes["identity.revived"] = .bool(revivedIdentity)
    }
    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .diagnostics,
      attributes: attributes
    )
    span.finish(status: .succeeded)
  }

  func recordLifecycleRejected(
    _ name: String,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String?,
    tmuxPaneID: String?,
    diagnosticCode: String
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(bound(workspaceID.rawValue)),
      "workspace_tab.id": .string(bound(workspaceTabID.rawValue)),
      "pane.id": .string(bound(paneID.rawValue)),
      "provider.kind": .string(TerminalContextProviderKind.tmux.rawValue),
      "source.tool": .string("tmux"),
      "request.id": .string(bound(requestID)),
      "diagnostic.code": .string(bound(diagnosticCode)),
    ]
    if let instanceID {
      attributes["source.instance_id"] = .string(bound(instanceID))
    }
    if let tmuxPaneID {
      attributes["tmux.pane_id"] = .string(bound(tmuxPaneID))
    }
    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .diagnostics,
      attributes: attributes
    )
    span.finish(status: .failed)
  }

  func recordSelectRequested(
    actionID: ActionID,
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    targetID: String
  ) {
    recordSelect(
      "terminal.context.tmux.select_requested",
      actionID: actionID,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      targetID: targetID,
      diagnosticCode: nil,
      succeeded: true
    )
  }

  func recordQueryDetected(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    tmuxPaneID: String?
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(bound(workspaceID.rawValue)),
      "workspace_tab.id": .string(bound(workspaceTabID.rawValue)),
      "pane.id": .string(bound(paneID.rawValue)),
      "provider.kind": .string(TerminalContextProviderKind.tmux.rawValue),
    ]
    if let tmuxPaneID {
      attributes["tmux.pane_id"] = .string(bound(tmuxPaneID))
    }
    record("terminal.context.tmux.detected", attributes: attributes, succeeded: true)
  }

  func recordQuerySucceeded(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot
  ) {
    recordQuery(
      "terminal.context.tmux.query_succeeded",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      diagnosticCode: nil,
      succeeded: true
    )
  }

  func recordQueryFailed(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    diagnosticCode: String
  ) {
    recordQuery(
      "terminal.context.tmux.query_failed",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      diagnosticCode: diagnosticCode,
      succeeded: false
    )
  }

  func recordQueryStale(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    diagnosticCode: String
  ) {
    recordQuery(
      "terminal.context.tmux.stale",
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      diagnosticCode: diagnosticCode,
      succeeded: false
    )
  }

  private func recordQuery(
    _ name: String,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    diagnosticCode: String?,
    succeeded: Bool
  ) {
    var attributes = providerAttributes(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider
    )
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(bound(diagnosticCode))
    }
    record(name, attributes: attributes, succeeded: succeeded)
  }

  func recordSelectSucceeded(
    actionID: ActionID,
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    targetID: String,
    diagnosticCode: String? = nil
  ) {
    recordSelect(
      "terminal.context.tmux.select_succeeded",
      actionID: actionID,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      targetID: targetID,
      diagnosticCode: diagnosticCode,
      succeeded: true
    )
  }

  func recordSelectFailed(
    actionID: ActionID,
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    targetID: String?,
    diagnosticCode: String
  ) {
    recordSelect(
      "terminal.context.tmux.select_failed",
      actionID: actionID,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      targetID: targetID,
      diagnosticCode: diagnosticCode,
      succeeded: false
    )
  }

  func recordNavigationHandled(
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    direction: ToolPaneNavigationDirection
  ) {
    recordNavigation(
      ToolPaneNavigationDiagnosticCase.handledTmuxPane.rawValue,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      direction: direction,
      result: .handledMovement,
      diagnosticCode: nil,
      succeeded: true
    )
  }

  func recordNavigationEdge(
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    direction: ToolPaneNavigationDirection
  ) {
    recordNavigation(
      ToolPaneNavigationDiagnosticCase.unhandledSurfaceEdge.rawValue,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      direction: direction,
      result: .toolEdge,
      diagnosticCode: nil,
      succeeded: true
    )
  }

  func recordNavigationFailed(
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    direction: ToolPaneNavigationDirection,
    diagnosticCode: String
  ) {
    recordNavigation(
      ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider,
      direction: direction,
      result: .failedToolAction,
      diagnosticCode: diagnosticCode,
      succeeded: false
    )
  }

  private func recordNavigation(
    _ name: String,
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    direction: ToolPaneNavigationDirection,
    result: ToolPaneNavigationResult,
    diagnosticCode: String?,
    succeeded: Bool
  ) {
    var attributes = providerAttributes(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider
    )
    attributes["navigation.direction"] = .string(direction.rawValue)
    attributes["navigation.result"] = .string(result.rawValue)
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(bound(diagnosticCode))
    }
    record(name, attributes: attributes, succeeded: succeeded)
  }

  private func recordSelect(
    _ name: String,
    actionID: ActionID,
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    targetID: String?,
    diagnosticCode: String?,
    succeeded: Bool
  ) {
    var attributes = providerAttributes(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: provider
    )
    attributes["action.id"] = .string(bound(actionID.rawValue))
    if let targetID {
      attributes["tmux.target_id"] = .string(bound(targetID))
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(bound(diagnosticCode))
    }
    record(name, attributes: attributes, succeeded: succeeded)
  }

  private func providerAttributes(
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "pane.id": .string(bound(paneID.rawValue)),
      "provider.kind": .string(TerminalContextProviderKind.tmux.rawValue),
      "provider.status": .string(provider.status.rawValue),
      "cwd.local.resolved": .bool(provider.activePaneCWD != nil),
    ]
    if let workspaceID {
      attributes["workspace.id"] = .string(bound(workspaceID.rawValue))
    }
    if let workspaceTabID {
      attributes["workspace_tab.id"] = .string(bound(workspaceTabID.rawValue))
    }
    if let activeSessionID = provider.activeSessionID {
      attributes["tmux.session_id"] = .string(bound(activeSessionID))
    }
    if let activeWindowID = provider.activeWindowID {
      attributes["tmux.window_id"] = .string(bound(activeWindowID))
    }
    if let activePaneID = provider.activePaneID {
      attributes["tmux.pane_id"] = .string(bound(activePaneID))
    }
    if let activePaneCurrentCommand = provider.activePaneCurrentCommand {
      attributes["tmux.current_command"] = .string(bound(activePaneCurrentCommand))
    }
    if let activePanePID = provider.activePanePID {
      attributes["tmux.pane_pid"] = .number(Double(activePanePID))
    }
    return attributes
  }

  private func record(
    _ name: String,
    attributes: [String: RuntimeTraceAttributeValue],
    succeeded: Bool
  ) {
    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .diagnostics,
      attributes: attributes
    )
    span.finish(status: succeeded ? .succeeded : .failed)
  }

  private func bound(_ value: String) -> String {
    TerminalContextProviderDetailLimits.bounded(value) ?? ""
  }
}

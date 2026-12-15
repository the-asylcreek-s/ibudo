import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

private struct TmuxSelectionExecution {
  let actionID: ActionID
  let paneID: PaneContentID
  let targetID: String
  let context: ActionContextSnapshot
  let provider: TmuxTerminalContextProviderSnapshot

  func withProvider(
    _ provider: TmuxTerminalContextProviderSnapshot
  ) -> TmuxSelectionExecution {
    TmuxSelectionExecution(
      actionID: actionID,
      paneID: paneID,
      targetID: targetID,
      context: context,
      provider: provider
    )
  }
}

private enum TmuxSelectionCommandResolution {
  case noOp
  case command([String])
  case failed(TmuxTerminalContextDiagnosticCode)
}

extension IbudoRuntime {
  func selectTmuxSession(
    _ request: TmuxSelectSessionRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    terminalToolRuntimeCoordinator.selectTmuxSession(request, context: context)
  }

  func selectTmuxWindow(
    _ request: TmuxSelectWindowRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    terminalToolRuntimeCoordinator.selectTmuxWindow(request, context: context)
  }

  func selectTmuxPane(
    _ request: TmuxSelectPaneRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    terminalToolRuntimeCoordinator.selectTmuxPane(request, context: context)
  }
}

extension TerminalToolRuntimeCoordinator {
  func selectTmuxSession(
    _ request: TmuxSelectSessionRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    dispatchTmuxSelection(
      actionID: "tool.tmux.select_session",
      paneID: request.paneID,
      targetID: request.tmuxSessionID,
      context: context
    ) { provider in
      guard provider.activeSessionID != request.tmuxSessionID else {
        return .noOp
      }
      guard provider.selectableSessions.contains(where: { $0.id == request.tmuxSessionID }) else {
        return .failed(.targetMissing)
      }
      guard
        let clientTarget = provider.clientIdentity?.clientTarget,
        !clientTarget.isEmpty
      else {
        return .failed(.clientIdentityUnavailable)
      }
      return .command(["switch-client", "-c", clientTarget, "-t", request.tmuxSessionID])
    }
  }

  func selectTmuxWindow(
    _ request: TmuxSelectWindowRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    dispatchTmuxSelection(
      actionID: "tool.tmux.select_window",
      paneID: request.paneID,
      targetID: request.tmuxWindowID,
      context: context
    ) { provider in
      guard provider.activeWindowID != request.tmuxWindowID else {
        return .noOp
      }
      guard
        let activeSessionID = provider.activeSessionID,
        provider.selectableWindows.contains(where: {
          $0.sessionID == activeSessionID && $0.id == request.tmuxWindowID
        })
      else {
        return .failed(.targetMissing)
      }
      return .command(["select-window", "-t", request.tmuxWindowID])
    }
  }

  func selectTmuxPane(
    _ request: TmuxSelectPaneRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    dispatchTmuxSelection(
      actionID: "tool.tmux.select_pane",
      paneID: request.paneID,
      targetID: request.tmuxPaneID,
      context: context
    ) { provider in
      guard provider.activePaneID != request.tmuxPaneID else {
        return .noOp
      }
      guard
        let activeSessionID = provider.activeSessionID,
        let activeWindowID = provider.activeWindowID,
        provider.selectablePanes.contains(where: {
          $0.sessionID == activeSessionID && $0.windowID == activeWindowID
            && $0.id == request.tmuxPaneID
        })
      else {
        return .failed(.targetMissing)
      }
      return .command(["select-pane", "-t", request.tmuxPaneID])
    }
  }

  private func dispatchTmuxSelection(
    actionID: ActionID,
    paneID: PaneContentID,
    targetID: String,
    context: ActionContextSnapshot,
    command: (TmuxTerminalContextProviderSnapshot) -> TmuxSelectionCommandResolution
  ) -> ActionDispatchResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    let workspaceID = context.workspace?.id
    let workspaceTabID = context.workspaceTab?.id
    guard paneKind(for: paneID, in: context) == .terminal else {
      let provider = terminalContextProviders.snapshot().tmuxProvider(for: paneID)
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: TmuxTerminalContextDiagnosticCode.unsupportedPaneKind.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, .unsupportedPaneKind))
    }

    let provider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard provider.status == .available else {
      let code: TmuxTerminalContextDiagnosticCode =
        provider.status == .stale ? .staleContext : .invalidContext
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: code.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, code))
    }
    guard TmuxRuntimeServerSelector(provider: provider) != nil else {
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: TmuxTerminalContextDiagnosticCode.identityUnavailable.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, .identityUnavailable))
    }

    let execution = TmuxSelectionExecution(
      actionID: actionID,
      paneID: paneID,
      targetID: targetID,
      context: context,
      provider: provider
    )
    switch command(provider) {
    case .noOp:
      traceRecorder.recordSelectSucceeded(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: "tmux_target_already_active"
      )
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .failed(let code):
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: code.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, code))
    case .command(let argv):
      return dispatchTmuxSelectionCommand(
        argv,
        execution: execution,
        traceRecorder: traceRecorder
      )
    }
  }

  private func dispatchTmuxSelectionCommand(
    _ argv: [String],
    execution: TmuxSelectionExecution,
    traceRecorder: TmuxRuntimeTraceRecorder
  ) -> ActionDispatchResult {
    guard let executableURL = tmuxContextProvider.executableResolver(execution.provider.serverPID)
    else {
      traceRecorder.recordSelectFailed(
        actionID: execution.actionID,
        workspaceID: execution.context.workspace?.id,
        workspaceTabID: execution.context.workspaceTab?.id,
        paneID: execution.paneID,
        provider: execution.provider,
        targetID: execution.targetID,
        diagnosticCode: TmuxTerminalContextDiagnosticCode.missing.rawValue
      )
      return .failed(tmuxSelectionFailure(execution.actionID, .missing))
    }
    let currentProvider = currentTmuxProvider(for: execution.paneID, now: tmuxNow())
    guard
      currentPaneKind(for: execution.paneID) == .terminal,
      usableTmuxIdentityHintExists(for: execution.paneID),
      currentProvider.status == .available
    else {
      let code: TmuxTerminalContextDiagnosticCode =
        currentProvider.status == .stale ? .staleContext : .invalidContext
      traceRecorder.recordSelectFailed(
        actionID: execution.actionID,
        workspaceID: execution.context.workspace?.id,
        workspaceTabID: execution.context.workspaceTab?.id,
        paneID: execution.paneID,
        provider: currentProvider,
        targetID: execution.targetID,
        diagnosticCode: code.rawValue
      )
      return .failed(tmuxSelectionFailure(execution.actionID, code))
    }
    guard let selector = TmuxRuntimeServerSelector(provider: currentProvider) else {
      traceRecorder.recordSelectFailed(
        actionID: execution.actionID,
        workspaceID: execution.context.workspace?.id,
        workspaceTabID: execution.context.workspaceTab?.id,
        paneID: execution.paneID,
        provider: currentProvider,
        targetID: execution.targetID,
        diagnosticCode: TmuxTerminalContextDiagnosticCode.identityUnavailable.rawValue
      )
      return .failed(tmuxSelectionFailure(execution.actionID, .identityUnavailable))
    }
    traceRecorder.recordSelectRequested(
      actionID: execution.actionID,
      workspaceID: execution.context.workspace?.id,
      workspaceTabID: execution.context.workspaceTab?.id,
      paneID: execution.paneID,
      provider: currentProvider,
      targetID: execution.targetID
    )
    let runner = tmuxContextProvider.runner
    let request = TmuxCommandRequest(
      executableURL: executableURL,
      argv: selector.argv + argv,
      timeout: tmuxContextProvider.timeout
    )
    let currentExecution = execution.withProvider(currentProvider)
    pendingTmuxWork.scheduleSelection { [weak self] in
      let result = await runner.run(request)
      await self?.finishTmuxSelection(result, execution: currentExecution)
    }
    return .succeeded(ActionDispatchReceipt(actionID: execution.actionID))
  }

  func currentTmuxProvider(
    for paneID: PaneContentID,
    now: Date
  ) -> TmuxTerminalContextProviderSnapshot {
    var provider = terminalContextProviders.snapshot().tmuxProvider(for: paneID)
    guard provider.status == .available else {
      return provider
    }
    guard provider.lastSeenAt != nil, let staleAfter = provider.staleAfter else {
      provider.status = .unavailable
      provider.unavailableReasons = [.providerUnavailable]
      return provider
    }
    guard now.timeIntervalSince1970 <= staleAfter else {
      provider.status = .stale
      provider.unavailableReasons = [.staleContext]
      return provider
    }
    return provider
  }

  private func finishTmuxSelection(
    _ result: TmuxCommandResult,
    execution: TmuxSelectionExecution
  ) async {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    switch result {
    case .success:
      guard currentPaneKind(for: execution.paneID) == .terminal,
        usableTmuxIdentityHintExists(for: execution.paneID)
      else {
        return
      }
      traceRecorder.recordSelectSucceeded(
        actionID: execution.actionID,
        workspaceID: execution.context.workspace?.id,
        workspaceTabID: execution.context.workspaceTab?.id,
        paneID: execution.paneID,
        provider: execution.provider,
        targetID: execution.targetID
      )
      await refreshTmuxTerminalContext(
        for: execution.paneID,
        paneKind: .terminal,
        now: tmuxNow(),
        preferredClientTarget: execution.provider.clientIdentity?.clientTarget,
        normalizeActivePaneFromGeometry: true
      )
    case .failure(let error):
      let now = tmuxNow()
      traceRecorder.recordSelectFailed(
        actionID: execution.actionID,
        workspaceID: execution.context.workspace?.id,
        workspaceTabID: execution.context.workspaceTab?.id,
        paneID: execution.paneID,
        provider: execution.provider,
        targetID: execution.targetID,
        diagnosticCode: tmuxDiagnosticCode(from: error).rawValue
      )
      let currentContext = currentActionContext(
        focusedWindowID: execution.context.focusedWindowID
      )
      guard paneKind(for: execution.paneID, in: currentContext) == .terminal,
        isCurrentTmuxActionPane(execution.paneID, in: currentContext),
        usableTmuxIdentityHintExists(for: execution.paneID),
        currentTmuxProvider(for: execution.paneID, now: now).status == .available
      else {
        return
      }
      commandPaletteController.open(context: currentContext)
    }
  }

  private func isCurrentTmuxActionPane(
    _ paneID: PaneContentID,
    in context: ActionContextSnapshot
  ) -> Bool {
    context.commandDeliveryTargetPane?.id == paneID || context.lastTerminalLikePane?.id == paneID
  }

  private func tmuxSelectionFailure(
    _ actionID: ActionID,
    _ code: TmuxTerminalContextDiagnosticCode
  ) -> ActionDispatchFailure {
    let message = tmuxSelectionFailureMessage(for: code)
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: code.rawValue
      )
    )
  }

  private func tmuxSelectionFailureMessage(
    for code: TmuxTerminalContextDiagnosticCode
  ) -> String {
    switch code {
    case .missing:
      return "Tmux is not available."
    case .identityUnavailable:
      return "Tmux socket identity is unavailable."
    case .clientIdentityUnavailable:
      return "Tmux client identity is unavailable."
    case .targetMissing:
      return "Tmux target is unavailable."
    case .unsupportedPaneKind:
      return "Tmux actions require a local terminal pane."
    case .staleContext:
      return "Tmux action context is stale."
    case .invalidContext:
      return "Tmux action context is invalid."
    case .serverMissing:
      return "Tmux server is unavailable."
    case .timeout:
      return "Tmux command timed out."
    case .parseFailed, .commandFailed:
      return "Tmux command failed."
    }
  }

  private func tmuxDiagnosticCode(
    from error: TmuxCommandExecutionError
  ) -> TmuxTerminalContextDiagnosticCode {
    switch error {
    case .missingExecutable:
      return .missing
    case .serverMissing:
      return .serverMissing
    case .targetMissing:
      return .targetMissing
    case .timeout:
      return .timeout
    case .commandFailed:
      return .commandFailed
    }
  }

}

import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

private final class TmuxNavigationCommandResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storedValue: TmuxCommandResult?

  var value: TmuxCommandResult? {
    lock.lock()
    defer { lock.unlock() }
    return storedValue
  }

  func set(_ value: TmuxCommandResult) {
    lock.lock()
    storedValue = value
    lock.unlock()
  }
}

private final class TmuxNavigationRefreshResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storedValue: TmuxTerminalContextProviderSnapshot?

  var value: TmuxTerminalContextProviderSnapshot? {
    lock.lock()
    defer { lock.unlock() }
    return storedValue
  }

  func set(_ value: TmuxTerminalContextProviderSnapshot) {
    lock.lock()
    storedValue = value
    lock.unlock()
  }
}

private enum TmuxDirectionalNavigationOutcome: Equatable {
  case edge(String)
  case moved(String)

  init?(output: String) {
    for line in output.split(whereSeparator: \.isNewline).reversed() {
      let fields = line.split(separator: "|", maxSplits: 1).map(String.init)
      guard fields.count == 2, fields[1].hasPrefix("%") else {
        continue
      }
      switch fields[0] {
      case "edge":
        self = .edge(fields[1])
        return
      case "moved":
        self = .moved(fields[1])
        return
      default:
        continue
      }
    }
    return nil
  }
}

extension TerminalToolRuntimeCoordinator {
  func moveTmuxPaneForBroker(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    guard paneKind(for: paneID, in: context) == .terminal else {
      return .unavailableEndpoint
    }
    let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard usableTmuxIdentityHintExists(for: paneID) else {
      return .unavailableEndpoint
    }
    guard cachedProvider.status == .available || cachedProvider.status == .stale else {
      return .unavailableEndpoint
    }
    let provider: TmuxTerminalContextProviderSnapshot
    if cachedProvider.status == .available {
      provider = cachedProvider
    } else if let refreshedProvider = refreshTmuxProviderForNavigation(
      paneID: paneID,
      paneKind: .terminal,
      previousProvider: cachedProvider,
      preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
      now: tmuxNow()
    ) {
      provider = refreshedProvider
    } else {
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: cachedProvider, direction: direction,
        context: context)
      return .failedToolAction
    }
    guard provider.status == .available else {
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return provider.status == .stale ? .failedToolAction : .unavailableEndpoint
    }
    guard let activeWindowID = provider.activeWindowID else {
      return .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      recordTmuxNavigationEdge(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .toolEdge
    }
    guard
      let executableURL = tmuxContextProvider.executableResolver(),
      let selector = TmuxRuntimeServerSelector(provider: provider)
    else {
      return .unavailableHelper
    }

    let commandResult = runTmuxCommandForNavigation(
      executableURL: executableURL,
      argv: tmuxDirectionalNavigationArgv(
        selector: selector,
        sourceTarget: activeWindowID,
        direction: direction
      )
    )
    guard case .success(let output) = commandResult,
      let outcome = TmuxDirectionalNavigationOutcome(output: output)
    else {
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .failedToolAction
    }
    return completeTmuxDirectionalNavigation(
      paneID: paneID,
      direction: direction,
      context: context,
      provider: provider,
      outcome: outcome
    )
  }

  private func completeTmuxDirectionalNavigation(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot,
    provider: TmuxTerminalContextProviderSnapshot,
    outcome: TmuxDirectionalNavigationOutcome
  ) -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    if case .edge(let activePaneID) = outcome {
      if provider.activePaneID != activePaneID,
        currentPaneKind(for: paneID) == .terminal,
        usableTmuxIdentityHintExists(for: paneID)
      {
        let confirmedProvider = provider.confirmingNavigationActivePane(
          activePaneID,
          observedAt: tmuxNow()
        )
        recordTmuxTerminalContextProvider(confirmedProvider, for: paneID)
        scheduleTmuxNavigationReconciliation(paneID: paneID, provider: confirmedProvider)
      }
      recordTmuxNavigationEdge(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .toolEdge
    }
    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    guard case .moved(let activePaneID) = outcome else {
      return .failedToolAction
    }
    let confirmedProvider = provider.confirmingNavigationActivePane(
      activePaneID,
      observedAt: tmuxNow()
    )
    recordTmuxTerminalContextProvider(confirmedProvider, for: paneID)
    scheduleTmuxNavigationReconciliation(paneID: paneID, provider: confirmedProvider)
    recordTmuxNavigationHandled(
      traceRecorder, paneID: paneID, provider: confirmedProvider, direction: direction,
      context: context)
    return .handledMovement
  }

  private func tmuxDirectionalNavigationArgv(
    selector: TmuxRuntimeServerSelector,
    sourceTarget: String,
    direction: ToolPaneNavigationDirection
  ) -> [String] {
    let edgeResult = "display-message -p -t \(sourceTarget) 'edge|#{pane_id}'"
    let movedResult =
      "select-pane -t \(sourceTarget) \(direction.tmuxSelectPaneFlag) ; "
      + "display-message -p -t \(sourceTarget) 'moved|#{pane_id}'"
    return selector.argv + [
      "if-shell", "-F", "-t", sourceTarget, direction.tmuxPaneAtEdgeFormat,
      edgeResult, movedResult,
    ]
  }

  private func scheduleTmuxNavigationReconciliation(
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot
  ) {
    pendingTmuxWork.scheduleRefresh(for: paneID) { [weak self] in
      guard let self else {
        return
      }
      await self.refreshTmuxTerminalContext(
        for: paneID,
        paneKind: .terminal,
        now: self.tmuxNow(),
        preferredClientTarget: provider.clientIdentity?.clientTarget,
        normalizeActivePaneFromGeometry: true
      )
    }
  }

  func selectTmuxEdgePaneForBroker(
    paneID: PaneContentID,
    incomingEdge: ToolPaneNavigationDirection
  ) -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    let owner = paneOwner(for: paneID)
    let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    guard cachedProvider.status == .available || cachedProvider.status == .stale else {
      return .unavailableEndpoint
    }
    guard
      let provider = refreshTmuxProviderForNavigation(
        paneID: paneID,
        paneKind: .terminal,
        previousProvider: cachedProvider,
        preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
        now: tmuxNow()
      )
    else {
      return .failedToolAction
    }
    guard provider.status == .available else {
      return provider.status == .stale ? .failedToolAction : .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      traceRecorder.recordNavigationEdge(
        workspaceID: owner?.workspaceID,
        workspaceTabID: owner?.workspaceTabID,
        paneID: paneID,
        provider: provider,
        direction: incomingEdge
      )
      return .toolEdge
    }
    guard let targetPaneID = provider.edgePaneID(for: incomingEdge) else {
      return .unavailableHelper
    }
    guard
      let executableURL = tmuxContextProvider.executableResolver(),
      let selector = TmuxRuntimeServerSelector(provider: provider)
    else {
      return .unavailableHelper
    }
    let commandResult = runTmuxCommandForNavigation(
      executableURL: executableURL,
      argv: selector.argv + ["select-pane", "-t", targetPaneID]
    )
    guard case .success = commandResult else {
      return .failedToolAction
    }
    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    guard
      let refreshedProvider = refreshTmuxProviderForNavigation(
        paneID: paneID,
        paneKind: .terminal,
        previousProvider: provider,
        preferredClientTarget: provider.clientIdentity?.clientTarget,
        now: tmuxNow()
      )
    else {
      return .failedToolAction
    }
    guard refreshedProvider.status == .available else {
      return refreshedProvider.status == .stale ? .failedToolAction : .unavailableEndpoint
    }
    guard refreshedProvider.navigationEffectiveActivePaneID == targetPaneID else {
      traceRecorder.recordNavigationEdge(
        workspaceID: owner?.workspaceID,
        workspaceTabID: owner?.workspaceTabID,
        paneID: paneID,
        provider: refreshedProvider,
        direction: incomingEdge
      )
      return .toolEdge
    }
    return .handledMovement
  }

  func refreshTmuxProviderForNavigation(
    paneID: PaneContentID,
    paneKind: PaneKind,
    previousProvider: TmuxTerminalContextProviderSnapshot,
    preferredClientTarget: String?,
    now: Date
  ) -> TmuxTerminalContextProviderSnapshot? {
    guard let owner = paneOwner(for: paneID), let workspaceTabID = owner.workspaceTabID else {
      return nil
    }
    let request = TmuxContextRefreshRequest(
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      paneKind: paneKind,
      hint: terminalContextProviders.tmuxIdentityHint(for: paneID),
      preferredClientTarget: preferredClientTarget,
      previousProvider: previousProvider,
      now: now
    )
    let resultBox = TmuxNavigationRefreshResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    let provider = tmuxContextProvider
    Task.detached(priority: .userInitiated) {
      let refreshedProvider = await provider.refresh(request)
      resultBox.set(refreshedProvider)
      semaphore.signal()
    }
    let refreshTimeout = tmuxContextProvider.timeout
    guard tmuxNavigationWait(semaphore, refreshTimeout) else {
      return nil
    }
    guard let refreshedProvider = resultBox.value else {
      return nil
    }
    guard paneOwner(for: paneID)?.workspaceTabID == workspaceTabID else {
      return nil
    }
    let navigationProvider = refreshedProvider.normalizedNavigationProvider()
    recordTmuxTerminalContextProvider(navigationProvider, for: paneID)
    return navigationProvider
  }

  func runTmuxCommandForNavigation(
    executableURL: URL,
    argv: [String]
  ) -> TmuxCommandResult {
    let resultBox = TmuxNavigationCommandResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    let runner = tmuxContextProvider.runner
    let request = TmuxCommandRequest(
      executableURL: executableURL,
      argv: argv,
      timeout: tmuxContextProvider.timeout
    )
    Task.detached(priority: .userInitiated) {
      let result = await runner.run(request)
      resultBox.set(result)
      semaphore.signal()
    }
    guard tmuxNavigationWait(semaphore, tmuxContextProvider.timeout) else {
      return .failure(.timeout)
    }
    return resultBox.value ?? .failure(.commandFailed(1))
  }

  func moveTmuxPane(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    guard paneKind(for: paneID, in: context) == .terminal else {
      return .unavailableEndpoint
    }

    let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard usableTmuxIdentityHintExists(for: paneID) else {
      return .unavailableEndpoint
    }
    guard cachedProvider.status == .available || cachedProvider.status == .stale else {
      return .unavailableEndpoint
    }

    let provider: TmuxTerminalContextProviderSnapshot
    if cachedProvider.status == .available {
      provider = cachedProvider
    } else {
      await refreshTmuxTerminalContext(
        for: paneID,
        paneKind: .terminal,
        now: tmuxNow(),
        preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
        normalizeActivePaneFromGeometry: true
      )
      provider = currentTmuxProvider(for: paneID, now: tmuxNow())
    }
    guard provider.status == .available else {
      return provider.status == .stale ? .staleRequest : .unavailableEndpoint
    }
    guard let activeWindowID = provider.activeWindowID else {
      return .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      recordTmuxNavigationEdge(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .toolEdge
    }
    guard let executableURL = tmuxContextProvider.executableResolver() else {
      return .unavailableHelper
    }
    guard let selector = TmuxRuntimeServerSelector(provider: provider) else {
      return .unavailableEndpoint
    }

    let request = TmuxCommandRequest(
      executableURL: executableURL,
      argv: tmuxDirectionalNavigationArgv(
        selector: selector,
        sourceTarget: activeWindowID,
        direction: direction
      ),
      timeout: tmuxContextProvider.timeout
    )
    let result = await tmuxContextProvider.runner.run(request)
    guard case .success(let output) = result,
      let outcome = TmuxDirectionalNavigationOutcome(output: output)
    else {
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .failedToolAction
    }
    return completeTmuxDirectionalNavigation(
      paneID: paneID,
      direction: direction,
      context: context,
      provider: provider,
      outcome: outcome
    )
  }

  private func recordTmuxNavigationFailed(
    _ traceRecorder: TmuxRuntimeTraceRecorder,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) {
    traceRecorder.recordNavigationFailed(
      workspaceID: context.workspace?.id,
      workspaceTabID: context.workspaceTab?.id,
      paneID: paneID,
      provider: provider,
      direction: direction,
      diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
    )
  }

  private func recordTmuxNavigationEdge(
    _ traceRecorder: TmuxRuntimeTraceRecorder,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) {
    traceRecorder.recordNavigationEdge(
      workspaceID: context.workspace?.id,
      workspaceTabID: context.workspaceTab?.id,
      paneID: paneID,
      provider: provider,
      direction: direction
    )
  }

  private func recordTmuxNavigationHandled(
    _ traceRecorder: TmuxRuntimeTraceRecorder,
    paneID: PaneContentID,
    provider: TmuxTerminalContextProviderSnapshot,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) {
    traceRecorder.recordNavigationHandled(
      workspaceID: context.workspace?.id,
      workspaceTabID: context.workspaceTab?.id,
      paneID: paneID,
      provider: provider,
      direction: direction
    )
  }

}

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
    guard
      let provider = refreshTmuxProviderForNavigation(
        paneID: paneID,
        paneKind: .terminal,
        previousProvider: cachedProvider,
        preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
        now: tmuxNow()
      )
    else {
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
    guard let activePaneID = provider.navigationEffectiveActivePaneID else {
      return .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      recordTmuxNavigationEdge(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .toolEdge
    }
    guard let targetPaneID = provider.adjacentPaneID(to: activePaneID, direction: direction) else {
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
      argv: selector.argv + ["select-pane", "-t", targetPaneID]
    )
    guard case .success = commandResult else {
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .failedToolAction
    }
    return completeTmuxBrokerNavigation(
      paneID: paneID,
      direction: direction,
      context: context,
      provider: provider,
      targetPaneID: targetPaneID
    )
  }

  private func completeTmuxBrokerNavigation(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot,
    provider: TmuxTerminalContextProviderSnapshot,
    targetPaneID: String
  ) -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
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
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .failedToolAction
    }
    guard refreshedProvider.status == .available else {
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: refreshedProvider, direction: direction,
        context: context)
      return .failedToolAction
    }
    guard refreshedProvider.navigationEffectiveActivePaneID == targetPaneID else {
      recordTmuxNavigationEdge(
        traceRecorder, paneID: paneID, provider: refreshedProvider, direction: direction,
        context: context)
      return .toolEdge
    }
    recordTmuxNavigationHandled(
      traceRecorder, paneID: paneID, provider: refreshedProvider, direction: direction,
      context: context)
    return .handledMovement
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

    await refreshTmuxTerminalContext(
      for: paneID,
      paneKind: .terminal,
      now: tmuxNow(),
      preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
      normalizeActivePaneFromGeometry: true
    )
    let provider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard provider.status == .available else {
      return provider.status == .stale ? .staleRequest : .unavailableEndpoint
    }
    guard let activePaneID = provider.navigationEffectiveActivePaneID else {
      return .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      recordTmuxNavigationEdge(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .toolEdge
    }
    guard let targetPaneID = provider.adjacentPaneID(to: activePaneID, direction: direction) else {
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
      argv: selector.argv + ["select-pane", "-t", targetPaneID],
      timeout: tmuxContextProvider.timeout
    )
    let result = await tmuxContextProvider.runner.run(request)
    guard case .success = result else {
      recordTmuxNavigationFailed(
        traceRecorder, paneID: paneID, provider: provider, direction: direction, context: context)
      return .failedToolAction
    }

    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    await refreshTmuxTerminalContext(
      for: paneID,
      paneKind: .terminal,
      now: tmuxNow(),
      preferredClientTarget: provider.clientIdentity?.clientTarget,
      normalizeActivePaneFromGeometry: true
    )
    let refreshedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard refreshedProvider.status == .available else {
      return refreshedProvider.status == .stale ? .staleRequest : .unavailableEndpoint
    }
    guard refreshedProvider.navigationEffectiveActivePaneID == targetPaneID else {
      recordTmuxNavigationEdge(
        traceRecorder, paneID: paneID, provider: refreshedProvider, direction: direction,
        context: context)
      return .toolEdge
    }
    recordTmuxNavigationHandled(
      traceRecorder, paneID: paneID, provider: refreshedProvider, direction: direction,
      context: context)
    return .handledMovement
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

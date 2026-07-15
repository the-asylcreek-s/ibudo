import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

extension IbudoRuntime {
  func moveNvimSplit(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    await terminalToolRuntimeCoordinator.moveNvimSplit(
      paneID: paneID,
      direction: direction,
      context: context
    )
  }

  func focusNvimEdge(
    paneID: PaneContentID,
    incomingEdge: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    await terminalToolRuntimeCoordinator.focusNvimEdge(
      paneID: paneID,
      incomingEdge: incomingEdge,
      context: context
    )
  }
}

extension TerminalToolRuntimeCoordinator {
  func moveNvimSplit(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    navigateNvimSplit(kind: .tryMove, paneID: paneID, direction: direction, context: context)
  }

  func focusNvimEdge(
    paneID: PaneContentID,
    incomingEdge: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    navigateNvimSplit(kind: .focusEdge, paneID: paneID, direction: incomingEdge, context: context)
  }

  func navigateNvimSplit(
    kind: NvimRPCNavigationKind,
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) -> ToolPaneNavigationResult {
    guard paneKind(for: paneID, in: context) == .terminal else {
      return .unavailableEndpoint
    }
    let nvimProvider = terminalContextProviders.snapshot().nvimProvider(for: paneID)
    guard
      nvimNavigationMatchesVisibleTmuxPane(
        paneID: paneID,
        context: context,
        nvimProvider: nvimProvider
      )
    else {
      return .unavailableEndpoint
    }
    if let resolvedInstanceID = nvimResolvedInstanceID(
      for: paneID,
      context: context
    ) {
      if let instanceID = nvimProvider.instanceID, !instanceID.isEmpty,
        resolvedInstanceID != instanceID
      {
        return .sourceMismatch
      }
    }
    let target: NvimRuntimeTarget
    switch nvimTarget(
      paneID: paneID.rawValue,
      context: context
    ) {
    case .success(let resolvedTarget):
      target = resolvedTarget
    case .failure(let unavailable):
      return nvimNavigationUnavailableResult(unavailable.diagnosticCode)
    }
    guard target.provider.nvimCapabilities.contains(requiredNvimCapability(for: kind)) else {
      return .unavailableHelper
    }
    guard let rpcAddress = target.provider.rpcAddress, !rpcAddress.isEmpty else {
      return .unavailableEndpoint
    }
    guard let instanceID = target.provider.instanceID, !instanceID.isEmpty else {
      return .unavailableEndpoint
    }
    let request = NvimRPCNavigationRequest(
      kind: kind,
      rpcAddress: rpcAddress,
      paneID: target.paneID,
      instanceID: instanceID,
      direction: direction
    )
    let traceTarget = nvimTraceTarget(for: target)
    switch nvimRPCClient.navigate(request) {
    case .success(.handled):
      traceTarget?.recordNavigationHandled(kind: kind, direction: direction)
      return .handledMovement
    case .success(.edge):
      traceTarget?.recordNavigationEdge(kind: kind, direction: direction)
      return .toolEdge
    case .success(.unavailable):
      return .unavailableEndpoint
    case .failure(.unavailable):
      return .unavailableEndpoint
    case .failure(.timeout):
      traceTarget?.recordNavigationFailed(kind: kind, direction: direction)
      return .failedToolAction
    case .failure(.rejected(let detail)):
      traceTarget?.recordNavigationFailed(kind: kind, direction: direction)
      return detail.localizedCaseInsensitiveContains("mismatch")
        ? .sourceMismatch : .failedToolAction
    }
  }

  func nvimNavigationUnavailableResult(_ diagnosticCode: String?)
    -> ToolPaneNavigationResult
  {
    switch diagnosticCode {
    case NvimTerminalContextDiagnosticCode.instanceStale.rawValue:
      .staleRequest
    case ToolPaneNavigationDiagnosticCase.rejectedSourceMismatch.rawValue:
      .sourceMismatch
    case NvimTerminalContextDiagnosticCode.instanceMissing.rawValue:
      .unavailableEndpoint
    default:
      .unavailableEndpoint
    }
  }

  func nvimNavigationMatchesVisibleTmuxPane(
    paneID: PaneContentID,
    context: ActionContextSnapshot,
    nvimProvider: NvimTerminalContextProviderSnapshot
  ) -> Bool {
    let contextTmux = Self.resolvedTmuxContext(for: paneID, context: context)
    let hasTmuxIdentity = usableTmuxIdentityHintExists(for: paneID)
    let hasTmuxContext = contextTmux.map(Self.isRegisteredTmuxContext) ?? false
    guard hasTmuxContext || hasTmuxIdentity else {
      return true
    }
    if hasTmuxIdentity {
      let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
      if cachedProvider.status == .available,
        tmuxProviderCanDecideNvimVisibility(cachedProvider)
      {
        return nvimProviderMatchesVisibleTmux(nvimProvider, tmuxProvider: cachedProvider)
      }
      guard
        let refreshedProvider = refreshTmuxProviderForNavigation(
          paneID: paneID,
          paneKind: .terminal,
          previousProvider: cachedProvider,
          preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
          now: tmuxNow()
        )
      else {
        return false
      }
      return nvimProviderMatchesVisibleTmux(nvimProvider, tmuxProvider: refreshedProvider)
    }
    guard let contextTmux else {
      return true
    }
    return nvimProviderMatchesVisibleTmux(nvimProvider, tmuxProvider: contextTmux)
  }

  func tmuxProviderCanDecideNvimVisibility(
    _ tmuxProvider: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    tmuxProvider.navigationEffectiveActivePaneID != nil
      && tmuxProvider.activePaneCurrentCommand?.isEmpty == false
  }

  func nvimProviderMatchesVisibleTmux(
    _ nvimProvider: NvimTerminalContextProviderSnapshot,
    tmuxProvider: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    guard tmuxProvider.status == .available,
      let activeTmuxPaneID = tmuxProvider.navigationEffectiveActivePaneID,
      let nvimTmuxPaneID = nvimProvider.tmuxPaneID,
      !nvimTmuxPaneID.isEmpty,
      activeTmuxPaneID == nvimTmuxPaneID,
      let activeCommand = tmuxProvider.activePaneCurrentCommand,
      Self.isNvimCommand(activeCommand)
    else {
      return false
    }
    return true
  }

  private func requiredNvimCapability(
    for kind: NvimRPCNavigationKind
  ) -> NvimTerminalContextCapability {
    switch kind {
    case .tryMove:
      .tryMove
    case .focusEdge:
      .focusEdge
    }
  }

  private static func resolvedTmuxContext(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> TmuxTerminalContextProviderSnapshot? {
    if context.commandDeliveryTargetPane?.id == paneID {
      return context.commandDeliveryTargetPane?.resolvedTerminalContext?.tmux
    }
    if context.lastTerminalLikePane?.id == paneID {
      return context.lastTerminalLikePane?.resolvedTerminalContext?.tmux
    }
    return nil
  }

  private static func isRegisteredTmuxContext(
    _ provider: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    provider.status != .notRegistered && provider.status != .notApplicable
  }

  private static func isNvimCommand(_ command: String) -> Bool {
    let executable = URL(fileURLWithPath: command).lastPathComponent.lowercased()
    return executable == "nvim" || executable.hasPrefix("nvim-")
  }

}

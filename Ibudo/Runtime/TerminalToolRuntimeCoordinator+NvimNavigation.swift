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
    guard let nvimProvider = nvimNavigationProvider(paneID: paneID, context: context) else {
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
      context: context,
      activeProvider: nvimProvider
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

  func nvimNavigationProvider(
    paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> NvimTerminalContextProviderSnapshot? {
    let contextTmux = Self.resolvedTmuxContext(for: paneID, context: context)
    let hasTmuxIdentity = usableTmuxIdentityHintExists(for: paneID)
    let hasTmuxContext = contextTmux.map(Self.isRegisteredTmuxContext) ?? false
    guard hasTmuxContext || hasTmuxIdentity else {
      return nvimTargetProvider(for: paneID)
    }
    if hasTmuxIdentity {
      let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
      if cachedProvider.status == .available,
        tmuxProviderCanDecideNvimVisibility(cachedProvider)
      {
        return nvimNavigationProvider(for: paneID, tmuxProvider: cachedProvider)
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
        return nil
      }
      return nvimNavigationProvider(for: paneID, tmuxProvider: refreshedProvider)
    }
    guard let contextTmux else {
      return nil
    }
    return nvimNavigationProvider(for: paneID, tmuxProvider: contextTmux)
  }

  func tmuxProviderCanDecideNvimVisibility(
    _ tmuxProvider: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    tmuxProvider.navigationEffectiveActivePaneID != nil
      && tmuxProvider.activePaneCurrentCommand?.isEmpty == false
  }

  func nvimNavigationProvider(
    for paneID: PaneContentID,
    tmuxProvider: TmuxTerminalContextProviderSnapshot
  ) -> NvimTerminalContextProviderSnapshot? {
    guard tmuxProvider.status == .available,
      tmuxProvider.navigationEffectiveActivePaneID != nil,
      let activeCommand = tmuxProvider.activePaneCurrentCommand,
      Self.isNvimCommand(activeCommand)
    else {
      return nil
    }
    let provider = nvimActiveProvider(for: paneID, tmuxProvider: tmuxProvider)
    return provider.status == .available ? provider : nil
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

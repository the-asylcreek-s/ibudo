import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

struct NvimRuntimeTarget {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let paneID: PaneContentID
  let provider: NvimTerminalContextProviderSnapshot
}

enum NvimRuntimeTargetResolution {
  case success(NvimRuntimeTarget)
  case failure(ActionUnavailable)
}

struct NvimRuntimeTraceTarget {
  private let recorder: NvimRuntimeTraceRecorder
  private let workspaceID: WorkspaceID
  private let workspaceTabID: WorkspaceTabID
  private let paneID: PaneContentID
  private let instanceID: String

  init(
    recorder: NvimRuntimeTraceRecorder,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneID: PaneContentID,
    instanceID: String
  ) {
    self.recorder = recorder
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneID = paneID
    self.instanceID = instanceID
  }

  func recordOpenRequested(
    requestID: String,
    openMode: NvimOpenFileMode,
    capabilityNames: [NvimTerminalContextCapability]
  ) {
    recorder.recordOpenRequested(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      openMode: openMode,
      capabilityNames: capabilityNames
    )
  }

  func recordOpenSucceeded(requestID: String, openMode: NvimOpenFileMode) {
    recorder.recordOpenSucceeded(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      openMode: openMode
    )
  }

  func recordOpenFailed(
    requestID: String,
    openMode: NvimOpenFileMode?,
    controlErrorCode: String?,
    diagnosticCode: String?
  ) {
    recorder.recordOpenFailed(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      openMode: openMode,
      controlErrorCode: controlErrorCode,
      diagnosticCode: diagnosticCode
    )
  }

  func recordFilePreviewRequested(
    requestID: String,
    capabilityNames: [NvimTerminalContextCapability]
  ) {
    recorder.recordFilePreviewRequested(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      capabilityNames: capabilityNames
    )
  }

  func recordFilePreviewRejected(
    requestID: String,
    controlErrorCode: String?,
    diagnosticCode: String?
  ) {
    recorder.recordFilePreviewRejected(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      controlErrorCode: controlErrorCode,
      diagnosticCode: diagnosticCode
    )
  }

  func recordNavigationHandled(
    kind: NvimRPCNavigationKind,
    direction: ToolPaneNavigationDirection
  ) {
    recorder.recordNavigationHandled(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      requestID: kind.rawValue,
      direction: direction
    )
  }

  func recordNavigationEdge(
    kind: NvimRPCNavigationKind,
    direction: ToolPaneNavigationDirection
  ) {
    recorder.recordNavigationEdge(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      requestID: kind.rawValue,
      direction: direction
    )
  }

  func recordNavigationFailed(
    kind: NvimRPCNavigationKind,
    direction: ToolPaneNavigationDirection
  ) {
    recorder.recordNavigationFailed(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      requestID: kind.rawValue,
      direction: direction
    )
  }
}

private struct NvimRuntimeTargetLocation {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let paneID: PaneContentID
}

private enum NvimRuntimeTargetLocationResolution {
  case success(NvimRuntimeTargetLocation)
  case failure(ActionUnavailable)
}

extension TerminalToolRuntimeCoordinator {
  func nvimTarget(
    paneID requestedPaneID: String?,
    context: ActionContextSnapshot
  ) -> NvimRuntimeTargetResolution {
    let location: NvimRuntimeTargetLocation
    if let explicitPaneID = nvimExplicitTargetPaneID(requestedPaneID) {
      switch nvimExplicitTargetLocation(paneID: explicitPaneID) {
      case .success(let explicitLocation):
        location = explicitLocation
      case .failure(let unavailable):
        return .failure(unavailable)
      }
    } else {
      guard let paneID = nvimContextTargetPaneID(context: context) else {
        return .failure(
          nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue))
      }
      guard nvimPaneKind(for: paneID, context: context) == .terminal else {
        return .failure(
          nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue))
      }
      location = NvimRuntimeTargetLocation(
        workspaceID: context.workspace?.id ?? WorkspaceStore.defaultWorkspaceID,
        workspaceTabID: context.workspaceTab?.id ?? selectedWorkspaceTabStore.selectedTabID,
        paneID: paneID
      )
    }
    let paneID = location.paneID
    let provider = terminalContextProviders.snapshot().nvimProvider(for: paneID)
    guard provider.status == .available else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue))
    }
    guard let instanceID = provider.instanceID, !instanceID.isEmpty else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue))
    }
    if let resolvedInstanceID = nvimResolvedInstanceID(for: paneID, context: context),
      resolvedInstanceID != instanceID
    {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue))
    }
    guard provider.lastSeenAt != nil, let staleAfter = provider.staleAfter else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceStale.rawValue))
    }
    guard Date().timeIntervalSince1970 <= staleAfter else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceStale.rawValue))
    }
    return .success(
      NvimRuntimeTarget(
        workspaceID: location.workspaceID,
        workspaceTabID: location.workspaceTabID,
        paneID: paneID,
        provider: provider
      )
    )
  }

  func nvimTraceTarget(for target: NvimRuntimeTarget) -> NvimRuntimeTraceTarget? {
    guard let instanceID = target.provider.instanceID, !instanceID.isEmpty else {
      return nil
    }
    return NvimRuntimeTraceTarget(
      recorder: NvimRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder),
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: target.paneID,
      instanceID: instanceID
    )
  }

  func nvimResolvedInstanceID(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> String? {
    if context.commandDeliveryTargetPane?.id == paneID {
      return context.commandDeliveryTargetPane?.resolvedTerminalContext?.nvim.instanceID
    }
    if context.lastTerminalLikePane?.id == paneID {
      return context.lastTerminalLikePane?.resolvedTerminalContext?.nvim.instanceID
    }
    return nil
  }

  func nvimActionUnavailable(_ diagnosticCode: String) -> ActionUnavailable {
    ActionUnavailable(
      reason: nvimDiagnosticMessage(diagnosticCode),
      diagnosticCode: diagnosticCode
    )
  }

  func nvimDiagnosticMessage(_ diagnosticCode: String) -> String {
    switch diagnosticCode {
    case NvimTerminalContextDiagnosticCode.instanceStale.rawValue:
      return "Nvim instance is stale."
    case NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue:
      return "Nvim file path is outside the trusted context."
    case NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue:
      return "Nvim RPC is unavailable."
    case NvimTerminalContextDiagnosticCode.rpcRejected.rawValue:
      return "Nvim rejected the file open request."
    case "nvim_rpc_timeout":
      return "Nvim RPC timed out."
    case "invalid_nvim_open_mode":
      return "Nvim open mode is invalid."
    case "invalid_nvim_path":
      return "Nvim file path is invalid."
    default:
      return "Nvim instance is unavailable."
    }
  }

  private func nvimExplicitTargetLocation(
    paneID: PaneContentID
  ) -> NvimRuntimeTargetLocationResolution {
    guard
      let owner = paneOwner(for: paneID),
      let workspaceTabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == workspaceTabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID }),
      pane.kind == .terminal
    else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue))
    }
    return .success(
      NvimRuntimeTargetLocation(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID
      )
    )
  }

  private func nvimPaneKind(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> PaneKind? {
    if context.commandDeliveryTargetPane?.id == paneID {
      return context.commandDeliveryTargetPane?.kind
    }
    if context.lastTerminalLikePane?.id == paneID {
      return .terminal
    }
    return nil
  }

  private func nvimExplicitTargetPaneID(_ requestedPaneID: String?) -> PaneContentID? {
    if let requestedPaneID, !requestedPaneID.isEmpty {
      return PaneContentID(requestedPaneID)
    }
    return nil
  }

  private func nvimContextTargetPaneID(
    context: ActionContextSnapshot
  ) -> PaneContentID? {
    if let deliveryTargetPane = context.commandDeliveryTargetPane,
      deliveryTargetPane.kind.isTerminalLike
    {
      return deliveryTargetPane.id
    }
    return context.lastTerminalLikePane?.id
  }
}

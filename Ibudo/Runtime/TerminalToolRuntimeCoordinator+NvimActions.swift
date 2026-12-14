import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

extension IbudoRuntime {
  func nvimOpenFileAvailability(
    _ request: ActionRequest,
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    terminalToolRuntimeCoordinator.nvimOpenFileAvailability(request, context: context)
  }

  func nvimOpenFileInIbudoAvailability(
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    terminalToolRuntimeCoordinator.nvimOpenFileInIbudoAvailability(context: context)
  }

  func openFileInRegisteredNvim(
    _ request: NvimOpenFileRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    terminalToolRuntimeCoordinator.openFileInRegisteredNvim(request, context: context)
  }

  func openFileInRegisteredNvimAsync(
    _ request: NvimOpenFileRequest,
    context: ActionContextSnapshot
  ) async -> ActionDispatchResult {
    await terminalToolRuntimeCoordinator.openFileInRegisteredNvimAsync(request, context: context)
  }

  func openFilePreviewFromRegisteredNvim(
    _ request: NvimOpenInIbudoRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    terminalToolRuntimeCoordinator.openFilePreviewFromRegisteredNvim(request, context: context)
  }
}

extension TerminalToolRuntimeCoordinator {
  func nvimOpenFileAvailability(
    _ request: ActionRequest,
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    let paneID: String?
    if case .string(let value) = request.payload["pane_id"] {
      paneID = value
    } else {
      paneID = nil
    }
    return nvimTargetAvailability(paneID: paneID, context: context)
  }

  func nvimOpenFileInIbudoAvailability(
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    nvimTargetAvailability(paneID: nil, context: context)
  }

  func openFileInRegisteredNvim(
    _ request: NvimOpenFileRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    let location: LocalFileLocation
    do {
      location = try LocalFileLocation(path: request.path)
    } catch {
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "invalid_nvim_path")
      )
    }
    let target: NvimRuntimeTarget
    switch nvimTarget(
      paneID: request.paneID,
      context: context,
      refreshVisibleTmuxSurface: true
    ) {
    case .success(let resolvedTarget):
      target = resolvedTarget
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
    let traceTarget = nvimTraceTarget(for: target)
    guard nvimSupportedOpenModes(for: target.provider).contains(request.mode) else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "invalid_request",
        diagnosticCode: "invalid_nvim_open_mode"
      )
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "invalid_nvim_open_mode")
      )
    }
    guard let rpcAddress = target.provider.rpcAddress, !rpcAddress.isEmpty else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue)
      )
    }
    guard let instanceID = target.provider.instanceID, !instanceID.isEmpty else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
      )
    }
    traceTarget?.recordOpenRequested(
      requestID: "tool.nvim.open_file",
      openMode: request.mode,
      capabilityNames: target.provider.nvimCapabilities
    )
    let rpcRequest = NvimRPCOpenFileRequest(
      rpcAddress: rpcAddress,
      paneID: target.paneID,
      instanceID: instanceID,
      path: location.path,
      mode: request.mode
    )
    return nvimOpenFileResult(
      nvimRPCClient.openFile(rpcRequest),
      request: request,
      traceTarget: traceTarget
    )
  }

  /// Async dispatch path: refreshes tmux and runs the Neovim socket RPC off `@MainActor`.
  func openFileInRegisteredNvimAsync(
    _ request: NvimOpenFileRequest,
    context: ActionContextSnapshot
  ) async -> ActionDispatchResult {
    let location: LocalFileLocation
    do {
      location = try LocalFileLocation(path: request.path)
    } catch {
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "invalid_nvim_path")
      )
    }
    let target: NvimRuntimeTarget
    switch await nvimTargetAsync(
      paneID: request.paneID,
      context: context,
      refreshVisibleTmuxSurface: true
    ) {
    case .success(let resolvedTarget):
      target = resolvedTarget
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
    let traceTarget = nvimTraceTarget(for: target)
    guard nvimSupportedOpenModes(for: target.provider).contains(request.mode) else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "invalid_request",
        diagnosticCode: "invalid_nvim_open_mode"
      )
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "invalid_nvim_open_mode")
      )
    }
    guard let rpcAddress = target.provider.rpcAddress, !rpcAddress.isEmpty else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue)
      )
    }
    guard let instanceID = target.provider.instanceID, !instanceID.isEmpty else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
      )
    }
    traceTarget?.recordOpenRequested(
      requestID: "tool.nvim.open_file",
      openMode: request.mode,
      capabilityNames: target.provider.nvimCapabilities
    )
    let rpcRequest = NvimRPCOpenFileRequest(
      rpcAddress: rpcAddress,
      paneID: target.paneID,
      instanceID: instanceID,
      path: location.path,
      mode: request.mode
    )
    let rpcClient = nvimRPCClient
    let rpcResult = await Task.detached(priority: .userInitiated) {
      rpcClient.openFile(rpcRequest)
    }.value
    return nvimOpenFileResult(
      rpcResult,
      request: request,
      traceTarget: traceTarget
    )
  }

  private func nvimOpenFileResult(
    _ result: Result<Void, NvimRPCOpenFileFailure>,
    request: NvimOpenFileRequest,
    traceTarget: NvimRuntimeTraceTarget?
  ) -> ActionDispatchResult {
    switch result {
    case .success:
      traceTarget?.recordOpenSucceeded(
        requestID: "tool.nvim.open_file",
        openMode: request.mode
      )
      return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file"))
    case .failure(.timeout):
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "timeout",
        diagnosticCode: "nvim_rpc_timeout"
      )
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "nvim_rpc_timeout")
      )
    case .failure(.unavailable):
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue)
      )
    case .failure(.rejected(let detail)):
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "rejected",
        diagnosticCode: NvimTerminalContextDiagnosticCode.rpcRejected.rawValue
      )
      return .failed(
        nvimActionFailure(
          "tool.nvim.open_file",
          diagnosticCode: NvimTerminalContextDiagnosticCode.rpcRejected.rawValue,
          message: boundedNvimRejectionDetail(detail)
        )
      )
    }
  }

  func openFilePreviewFromRegisteredNvim(
    _ request: NvimOpenInIbudoRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    let location: LocalFileLocation
    do {
      location = try LocalFileLocation(path: request.path)
    } catch {
      return .failed(
        nvimActionFailure(
          "tool.nvim.open_file_in_ibudo",
          diagnosticCode: "invalid_nvim_path"
        )
      )
    }
    let target: NvimRuntimeTarget
    switch nvimTarget(
      paneID: nil,
      context: context,
      refreshVisibleTmuxSurface: true
    ) {
    case .success(let resolvedTarget):
      target = resolvedTarget
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
    let traceTarget = nvimTraceTarget(for: target)
    let policy = NvimTrustedFilePolicy(
      registeredCWD: target.provider.workingDirectory,
      acceptedWorkspaceRoots: context.repo.map { [$0.root] } ?? [],
      currentFilePath: target.provider.currentFilePath,
      bufferFilePaths: target.provider.bufferFilePaths
    )
    guard policy.accepts(location.path) else {
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "invalid_request",
        diagnosticCode: NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
      )
      return .failed(
        nvimActionFailure(
          "tool.nvim.open_file_in_ibudo",
          diagnosticCode: NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
        )
      )
    }
    traceTarget?.recordFilePreviewRequested(
      requestID: "tool.nvim.open_file_in_ibudo",
      capabilityNames: target.provider.nvimCapabilities
    )
    let previewRequest = ActionRequest(
      id: "file_preview.open",
      payload: ["path": .string(location.path)]
    )
    let result = ToolOpenRuntime.$sourcePaneID.withValue(target.paneID) {
      dispatchObservedAction(previewRequest, context: context)
    }
    switch result {
    case .succeeded:
      return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
    case .unavailable(let unavailable):
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "control_unavailable",
        diagnosticCode: unavailable.diagnosticCode
      )
      return result
    case .failed(let failure):
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "failed",
        diagnosticCode: failure.diagnostic.diagnosticCode
      )
      return result
    case .requiresConfirmation:
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "confirmation_required",
        diagnosticCode: nil
      )
      return result
    }
  }

  private func nvimTargetAvailability(
    paneID: String?,
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    switch nvimTarget(paneID: paneID, context: context) {
    case .success:
      return .available
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
  }

  private func nvimSupportedOpenModes(
    for provider: NvimTerminalContextProviderSnapshot
  ) -> [NvimOpenFileMode] {
    if !provider.supportedOpenModes.isEmpty {
      return provider.supportedOpenModes
    }
    return provider.nvimCapabilities.compactMap(nvimOpenFileMode(for:))
  }

  private func nvimOpenFileMode(
    for capability: NvimTerminalContextCapability
  ) -> NvimOpenFileMode? {
    switch capability {
    case .openFileInCurrentWindow:
      return .currentWindow
    case .openFileInVerticalSplit:
      return .verticalSplit
    case .openFileInHorizontalSplit:
      return .horizontalSplit
    }
  }

  private func nvimActionFailure(
    _ actionID: ActionID,
    diagnosticCode: String,
    message: String? = nil
  ) -> ActionDispatchFailure {
    let message = message ?? nvimDiagnosticMessage(diagnosticCode)
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }

  private func boundedNvimRejectionDetail(_ detail: String) -> String {
    guard let bounded = LocalControlErrorDetail.bound(detail), !bounded.isEmpty else {
      return nvimDiagnosticMessage(NvimTerminalContextDiagnosticCode.rpcRejected.rawValue)
    }
    return bounded
  }
}

import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
struct LocalControlNvimProviderLifecycle {
  var acceptsRegistration = true

  func exposes(_ intent: LocalControlEndpointIntent) -> Bool {
    switch intent {
    case .nvimRegister, .nvimUpdate, .nvimHeartbeat, .nvimUnregister:
      return acceptsRegistration
    default:
      return true
    }
  }

  var endpointCapabilities: [String] {
    LocalControlActionAllowlist.endpointCapabilityStrings.filter { capability in
      LocalControlEndpointIntent(rawValue: capability).map(exposes) ?? true
    }
  }

  var commentFailure: @MainActor (LocalControlRequest, LocalControlResponse) -> Void = { _, _ in }
  var tmuxIdentityValidator = LocalControlNvimTmuxIdentityValidator()
  var register: @MainActor (NvimTerminalContextProviderSnapshot, PaneContentID) -> Bool = { _, _ in
    false
  }
  var update: @MainActor (NvimTerminalContextProviderSnapshot, PaneContentID) -> Bool = { _, _ in
    false
  }
  var heartbeat:
    @MainActor (
      NvimTerminalSurfaceIdentity, String, Date, TimeInterval, Date, PaneContentID
    ) -> Bool = {
      _, _, _, _, _, _ in false
    }
  var unregister: @MainActor (NvimTerminalSurfaceIdentity, String, PaneContentID) -> Bool = {
    _, _, _ in false
  }
  var provider:
    @MainActor (NvimTerminalSurfaceIdentity, PaneContentID)
      -> NvimTerminalContextProviderSnapshot = { _, _ in
        NvimTerminalContextProviderSnapshot()
      }
  var activeProvider: @MainActor (PaneContentID) -> NvimTerminalContextProviderSnapshot = { _ in
    NvimTerminalContextProviderSnapshot()
  }
  var surfaceIdentities: @MainActor (PaneContentID) -> [NvimTerminalSurfaceIdentity] = { _ in
    []
  }
}

@MainActor
struct LocalControlTmuxIdentityLifecycle {
  var register: @MainActor (TmuxTerminalIdentityHint, String) -> TmuxIdentityRecordResult = {
    _, _ in .instanceMismatch
  }
  var update: @MainActor (TmuxTerminalIdentityHint, String) -> TmuxIdentityRecordResult = {
    _, _ in .instanceMismatch
  }
  var heartbeat: @MainActor (String, Date, PaneContentID) -> Bool = { _, _, _ in false }
  var unregister: @MainActor (String, PaneContentID) -> Bool = { _, _ in false }
  var identityHint: @MainActor (PaneContentID) -> TmuxTerminalIdentityHint? = { _ in nil }
  var contextPreflight: LocalControlContextReadPreflight?
}

private enum LocalControlNvimLifecycleTargetResolution {
  case success(LocalControlResolvedTarget, PaneContentID)
  case failure(LocalControlResponse, [String: String])
}

@MainActor
extension LocalControlEndpoint {
  private static let nvimFreshnessWindow: TimeInterval = 15

  func tmuxLifecycleResponse(
    request: LocalControlRequest,
    intent: LocalControlEndpointIntent
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    guard request.source.kind == "helper", request.source.tool == "tmux" else {
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .unsupportedSource,
            diagnosticCode: "unsupported_source_tool"
          )
        ),
        [:]
      )
    }
    guard let instanceID = request.source.instanceID, !instanceID.isEmpty else {
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .unauthorizedSource,
            diagnosticCode: "tmux_instance_missing"
          )
        ),
        [:]
      )
    }
    let freshness: LocalControlFreshnessRequirement =
      intent == .tmuxRegister || intent == .tmuxUpdate ? .paneTarget : .paneTargetCurrentAppBoot
    let target: LocalControlResolvedTarget
    switch bridge.resolver.resolve(address: request.address, freshness: freshness) {
    case .failure(let error):
      return (failure(requestID: request.requestID, error: error), [:])
    case .success(let resolved):
      target = resolved
    }
    guard target.actionContext.commandDeliveryTargetPane?.kind == .terminal else {
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .controlUnavailable,
            diagnosticCode: "tmux_terminal_unavailable",
            detail: "Tmux identity is available only for local terminal panes."
          )
        ),
        target.canonicalTargetHandles
      )
    }
    guard let paneID = target.paneID else {
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(code: .targetNotFound, diagnosticCode: "pane_not_found")
        ),
        target.canonicalTargetHandles
      )
    }

    switch (intent, request.tmuxEndpointPayload) {
    case (.tmuxRegister, .registration(let payload)):
      return recordTmuxIdentity(
        payload: payload,
        request: request,
        target: target,
        paneID: paneID,
        instanceID: instanceID,
        lifecycleName: "terminal.context.tmux.registered",
        record: tmuxLifecycle.register
      )
    case (.tmuxUpdate, .update(let payload)):
      return recordTmuxIdentity(
        payload: payload,
        request: request,
        target: target,
        paneID: paneID,
        instanceID: instanceID,
        lifecycleName: "terminal.context.tmux.updated",
        record: tmuxLifecycle.update
      )
    case (.tmuxHeartbeat, .heartbeat):
      guard let identityHint = tmuxLifecycle.identityHint(paneID),
        tmuxLifecycle.heartbeat(instanceID, identity.now(), paneID)
      else {
        return tmuxInstanceMismatch(
          request: request,
          target: target,
          paneID: paneID,
          instanceID: instanceID,
          tmuxPaneID: tmuxLifecycle.identityHint(paneID)?.tmuxPaneID,
          lifecycleName: "terminal.context.tmux.heartbeat"
        )
      }
      tmuxTraceRecorder?.recordLifecycle(
        "terminal.context.tmux.heartbeat",
        workspaceID: target.workspaceID,
        workspaceTabID: target.workspaceTabID,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: identityHint.tmuxPaneID,
        revivedIdentity: false
      )
      return nvimLifecycleSuccess(request: request, target: target)
    case (.tmuxUnregister, .unregister):
      let identityHint = tmuxLifecycle.identityHint(paneID)
      guard identityHint != nil else {
        return nvimLifecycleSuccess(request: request, target: target)
      }
      guard tmuxLifecycle.unregister(instanceID, paneID) else {
        return tmuxInstanceMismatch(
          request: request,
          target: target,
          paneID: paneID,
          instanceID: instanceID,
          tmuxPaneID: identityHint?.tmuxPaneID,
          lifecycleName: "terminal.context.tmux.unregistered"
        )
      }
      identity.recordContextMutation(from: workspaceStore)
      tmuxTraceRecorder?.recordLifecycle(
        "terminal.context.tmux.unregistered",
        workspaceID: target.workspaceID,
        workspaceTabID: target.workspaceTabID,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: identityHint?.tmuxPaneID
      )
      return nvimLifecycleSuccess(request: request, target: target)
    default:
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(code: .invalidRequest)
        ),
        target.canonicalTargetHandles
      )
    }
  }

  private func recordTmuxIdentity(
    payload: LocalControlTmuxIdentityPayload,
    request: LocalControlRequest,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    instanceID: String,
    lifecycleName: String,
    record: (TmuxTerminalIdentityHint, String) -> TmuxIdentityRecordResult
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    recordTmuxRecoveryStarted(
      payload.recovery,
      target: target,
      paneID: paneID,
      requestID: request.requestID,
      instanceID: instanceID,
      tmuxPaneID: payload.tmuxPane
    )
    guard let identityHint = tmuxIdentityHint(from: payload, target: target, paneID: paneID) else {
      recordTmuxRecoveryFinished(
        .failed,
        recovery: payload.recovery,
        target: target,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: payload.tmuxPane,
        providerStatus: .notRegistered
      )
      tmuxTraceRecorder?.recordLifecycleRejected(
        lifecycleName,
        workspaceID: target.workspaceID,
        workspaceTabID: target.workspaceTabID,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: payload.tmuxPane,
        diagnosticCode: "tmux_identity_malformed"
      )
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .invalidRequest,
            diagnosticCode: "tmux_identity_malformed"
          )
        ),
        target.canonicalTargetHandles
      )
    }
    let recordResult = record(identityHint, instanceID)
    guard recordResult.isAccepted else {
      recordTmuxRecoveryFinished(
        .failed,
        recovery: payload.recovery,
        target: target,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: payload.tmuxPane,
        providerStatus: .notRegistered
      )
      return tmuxInstanceMismatch(
        request: request,
        target: target,
        paneID: paneID,
        instanceID: instanceID,
        tmuxPaneID: payload.tmuxPane,
        lifecycleName: lifecycleName
      )
    }
    if recordResult.didMutate {
      identity.recordContextMutation(from: workspaceStore)
    }
    tmuxTraceRecorder?.recordLifecycle(
      lifecycleName,
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: paneID,
      requestID: request.requestID,
      instanceID: instanceID,
      tmuxPaneID: identityHint.tmuxPaneID
    )
    recordTmuxRecoveryFinished(
      .rebound,
      recovery: payload.recovery,
      target: target,
      paneID: paneID,
      requestID: request.requestID,
      instanceID: instanceID,
      tmuxPaneID: identityHint.tmuxPaneID,
      providerStatus: .available
    )
    return nvimLifecycleSuccess(request: request, target: target)
  }

  private func tmuxIdentityHint(
    from payload: LocalControlTmuxIdentityPayload,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID
  ) -> TmuxTerminalIdentityHint? {
    let socketPath: String
    let socketName: String?
    let serverPID: Int?
    if let tmuxValue = payload.tmux {
      guard let tmux = parseTmuxEnvironment(tmuxValue) else {
        return nil
      }
      socketPath = tmux.socketPath
      socketName = tmux.socketName
      serverPID = tmux.serverPID
    } else if let explicitSocketPath = payload.socketPath {
      socketPath = explicitSocketPath
      socketName = URL(fileURLWithPath: explicitSocketPath).lastPathComponent
      serverPID = payload.serverPID
    } else {
      return nil
    }
    return TmuxTerminalIdentityHint(
      workspaceTabID: target.workspaceTabID,
      paneContentID: paneID,
      socketPath: socketPath,
      socketName: socketName?.isEmpty == false ? socketName : nil,
      tmuxPaneID: payload.tmuxPane,
      serverPID: serverPID,
      focusedTerminalProofSource: payload.proofSource,
      focusedTerminalProofValue: payload.proofValue,
      observedAt: identity.now()
    )
  }

  private func parseTmuxEnvironment(_ value: String) -> (
    socketPath: String, socketName: String?, serverPID: Int?
  )? {
    let fields = value.split(separator: ",", omittingEmptySubsequences: false)
    guard (1...3).contains(fields.count), !fields[0].isEmpty else {
      return nil
    }
    let socketPath = String(fields[0])
    guard socketPath.hasPrefix("/") else {
      return nil
    }
    let socketName = URL(fileURLWithPath: socketPath).lastPathComponent
    let serverPID = fields.count > 1 ? Int(fields[1]) : nil
    if fields.count > 1, serverPID == nil {
      return nil
    }
    if fields.count > 2, fields[2].isEmpty || !fields[2].allSatisfy(\.isNumber) {
      return nil
    }
    return (socketPath, socketName.isEmpty ? nil : socketName, serverPID)
  }

  private func tmuxInstanceMismatch(
    request: LocalControlRequest,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    instanceID: String,
    tmuxPaneID: String?,
    lifecycleName: String
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    tmuxTraceRecorder?.recordLifecycleRejected(
      lifecycleName,
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: paneID,
      requestID: request.requestID,
      instanceID: instanceID,
      tmuxPaneID: tmuxPaneID,
      diagnosticCode: "tmux_instance_mismatch"
    )
    return (
      failure(
        requestID: request.requestID,
        error: LocalControlRequestError(
          code: .staleRequest,
          diagnosticCode: "tmux_instance_mismatch"
        )
      ),
      target.canonicalTargetHandles
    )
  }

  func nvimLifecycleResponse(
    request: LocalControlRequest,
    intent: LocalControlEndpointIntent
  ) async -> (response: LocalControlResponse, targetHandles: [String: String]) {
    guard request.source.kind == "helper", request.source.tool == "nvim" else {
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .unsupportedSource,
            diagnosticCode: "unsupported_source_tool"
          )
        ),
        [:]
      )
    }
    guard let instanceID = request.source.instanceID, !instanceID.isEmpty else {
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .unauthorizedSource,
            diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
          )
        ),
        [:]
      )
    }
    let freshness: LocalControlFreshnessRequirement =
      intent == .nvimRegister || intent == .nvimUpdate ? .paneTarget : .paneTargetCurrentAppBoot
    var target: LocalControlResolvedTarget
    var paneID: PaneContentID
    switch nvimLifecycleTarget(request: request, freshness: freshness) {
    case .failure(let response, let targetHandles):
      return (response, targetHandles)
    case .success(let resolvedTarget, let resolvedPaneID):
      target = resolvedTarget
      paneID = resolvedPaneID
    }

    let tmuxIdentity: LocalControlTmuxIdentityPayload?
    switch (intent, request.nvimEndpointPayload) {
    case (.nvimRegister, .registration(let payload)):
      tmuxIdentity = payload.tmuxIdentity
    case (.nvimUpdate, .update(let payload)):
      tmuxIdentity = payload.tmuxIdentity
    case (.nvimHeartbeat, .heartbeat(let payload)):
      tmuxIdentity = payload.tmuxIdentity
    case (.nvimUnregister, .unregister(let payload)):
      tmuxIdentity = payload
    default:
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(code: .invalidRequest)
        ),
        target.canonicalTargetHandles
      )
    }

    let surfaceIdentity: NvimTerminalSurfaceIdentity
    let recovery: LocalControlRecoveryTracePayload?
    if case (.nvimRegister, .registration(let payload)) = (intent, request.nvimEndpointPayload) {
      recovery = payload.recovery
    } else {
      recovery = nil
    }
    recordNvimRecoveryStarted(
      recovery,
      target: target,
      paneID: paneID,
      requestID: request.requestID,
      instanceID: instanceID,
      tmuxPaneID: tmuxIdentity?.tmuxPane
    )
    switch await nvimSurfaceIdentity(
      tmuxIdentity,
      paneID: paneID
    ) {
    case .failure(let error):
      recordNvimRecoveryFinished(
        .rejected,
        recovery: recovery,
        target: target,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: tmuxIdentity?.tmuxPane,
        providerStatus: .notRegistered
      )
      return nvimSurfaceFailure(error, request: request, target: target)
    case .success(let resolved):
      surfaceIdentity = resolved
    }
    switch nvimLifecycleTarget(
      request: request,
      freshness: freshness,
      expectedPaneID: paneID
    ) {
    case .failure(let response, let targetHandles):
      recordNvimRecoveryFinished(
        .failed,
        recovery: recovery,
        target: target,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: surfaceIdentity.tmuxPaneID,
        providerStatus: .notRegistered
      )
      return (response, targetHandles)
    case .success(let refreshedTarget, let refreshedPaneID):
      target = refreshedTarget
      paneID = refreshedPaneID
    }

    switch (intent, request.nvimEndpointPayload) {
    case (.nvimRegister, .registration(let payload)):
      let provider = nvimProvider(
        from: payload,
        instanceID: instanceID,
        surfaceIdentity: surfaceIdentity
      )
      guard nvimLifecycle.register(provider, paneID) else {
        recordNvimRecoveryFinished(
          .failed,
          recovery: recovery,
          target: target,
          paneID: paneID,
          requestID: request.requestID,
          instanceID: instanceID,
          tmuxPaneID: surfaceIdentity.tmuxPaneID,
          providerStatus: .notRegistered
        )
        return (
          failure(
            requestID: request.requestID,
            error: LocalControlRequestError(
              code: .controlUnavailable,
              diagnosticCode: "nvim_provider_unavailable"
            )
          ),
          target.canonicalTargetHandles
        )
      }
      identity.recordContextMutation(from: workspaceStore)
      recordNvimRegistered(
        provider: provider,
        payload: payload,
        target: target,
        requestID: request.requestID,
        instanceID: instanceID
      )
      recordNvimRecoveryFinished(
        .rebound,
        recovery: recovery,
        target: target,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        tmuxPaneID: surfaceIdentity.tmuxPaneID,
        providerStatus: .available
      )
      return nvimLifecycleSuccess(request: request, target: target)
    case (.nvimUpdate, .update(let payload)):
      let provider = nvimProvider(
        from: payload,
        instanceID: instanceID,
        surfaceIdentity: surfaceIdentity
      )
      var previous = nvimLifecycle.provider(surfaceIdentity, paneID)
      let wasExpired = previous.staleAfter.map { identity.now().timeIntervalSince1970 > $0 } ?? true
      guard nvimLifecycle.update(provider, paneID) || previous == provider else {
        return nvimInstanceMismatch(request: request, target: target)
      }
      // Prompt windows can restore the same buffer; renewed freshness is not a context change.
      previous.lastSeenAt = provider.lastSeenAt
      previous.staleAfter = provider.staleAfter
      if wasExpired || previous != provider {
        identity.recordContextMutation(from: workspaceStore)
      }
      recordNvimUpdated(
        provider: provider,
        payload: payload,
        target: target,
        requestID: request.requestID,
        instanceID: instanceID
      )
      return nvimLifecycleSuccess(request: request, target: target)
    case (.nvimHeartbeat, .heartbeat):
      let provider = nvimLifecycle.provider(surfaceIdentity, paneID)
      guard provider.instanceID == instanceID else {
        return nvimInstanceMismatch(request: request, target: target)
      }
      let receivedAt = identity.now()
      let lastSeenAt = receivedAt
      let staleAfter = nvimStaleDeadline(after: lastSeenAt)
      guard staleAfter > receivedAt.timeIntervalSince1970 else {
        return (
          failure(
            requestID: request.requestID,
            error: LocalControlRequestError(
              code: .staleRequest,
              diagnosticCode: "nvim_heartbeat_stale"
            )
          ),
          target.canonicalTargetHandles
        )
      }
      let didMutate = nvimLifecycle.heartbeat(
        surfaceIdentity, instanceID, lastSeenAt, staleAfter, receivedAt, paneID)
      if didMutate {
        identity.recordContextMutation(from: workspaceStore)
      }
      nvimTraceRecorder?.recordHeartbeat(
        workspaceID: target.workspaceID,
        workspaceTabID: target.workspaceTabID,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        cwdSource: provider.workingDirectory == nil ? .none : .nvimPlugin,
        revivedProvider: didMutate,
        providerStatus: .available
      )
      return nvimLifecycleSuccess(request: request, target: target)
    case (.nvimUnregister, .unregister):
      let provider = nvimLifecycle.provider(surfaceIdentity, paneID)
      guard nvimLifecycle.unregister(surfaceIdentity, instanceID, paneID) else {
        return nvimInstanceMismatch(request: request, target: target)
      }
      identity.recordContextMutation(from: workspaceStore)
      nvimTraceRecorder?.recordUnregistered(
        workspaceID: target.workspaceID,
        workspaceTabID: target.workspaceTabID,
        paneID: paneID,
        requestID: request.requestID,
        instanceID: instanceID,
        cwdSource: provider.workingDirectory == nil ? .none : .nvimPlugin,
        providerStatus: .notRegistered
      )
      return nvimLifecycleSuccess(request: request, target: target)
    default:
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(code: .invalidRequest)
        ),
        target.canonicalTargetHandles
      )
    }
  }

  private func nvimLifecycleTarget(
    request: LocalControlRequest,
    freshness: LocalControlFreshnessRequirement,
    expectedPaneID: PaneContentID? = nil
  ) -> LocalControlNvimLifecycleTargetResolution {
    let target: LocalControlResolvedTarget
    switch bridge.resolver.resolve(address: request.address, freshness: freshness) {
    case .failure(let error):
      return .failure(failure(requestID: request.requestID, error: error), [:])
    case .success(let resolved):
      target = resolved
    }
    guard target.actionContext.commandDeliveryTargetPane?.kind == .terminal else {
      return .failure(
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .controlUnavailable,
            diagnosticCode: "nvim_terminal_unavailable",
            detail: "Nvim registration is available only for local terminal panes."
          )
        ),
        target.canonicalTargetHandles
      )
    }
    guard let paneID = target.paneID, expectedPaneID == nil || expectedPaneID == paneID else {
      return .failure(
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(code: .targetNotFound, diagnosticCode: "pane_not_found")
        ),
        target.canonicalTargetHandles
      )
    }
    return .success(target, paneID)
  }

  private func nvimLifecycleSuccess(
    request: LocalControlRequest,
    target: LocalControlResolvedTarget
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    (
      .success(
        requestID: request.requestID,
        data: ["context_generation": .number(Double(identity.contextGeneration))],
        target: target.canonicalTargetHandles
      ),
      target.canonicalTargetHandles
    )
  }

  private func nvimInstanceMismatch(
    request: LocalControlRequest,
    target: LocalControlResolvedTarget
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    (
      failure(
        requestID: request.requestID,
        error: LocalControlRequestError(
          code: .staleRequest,
          diagnosticCode: "nvim_instance_mismatch"
        )
      ),
      target.canonicalTargetHandles
    )
  }

  private func nvimSurfaceIdentity(
    _ tmuxIdentity: LocalControlTmuxIdentityPayload?,
    paneID: PaneContentID
  ) async -> Result<NvimTerminalSurfaceIdentity, LocalControlNvimTmuxIdentityValidationFailure> {
    guard let tmuxIdentity else {
      return .success(.local)
    }
    return await nvimLifecycle.tmuxIdentityValidator.validate(tmuxIdentity, for: paneID)
  }

  private func nvimSurfaceFailure(
    _ validationFailure: LocalControlNvimTmuxIdentityValidationFailure,
    request: LocalControlRequest,
    target: LocalControlResolvedTarget
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    (
      failure(
        requestID: request.requestID,
        error: LocalControlRequestError(
          code: .staleRequest,
          diagnosticCode: validationFailure.rawValue
        )
      ),
      target.canonicalTargetHandles
    )
  }

  private func nvimProvider(
    from payload: LocalControlNvimRegistrationPayload,
    instanceID: String,
    surfaceIdentity: NvimTerminalSurfaceIdentity
  ) -> NvimTerminalContextProviderSnapshot {
    let cwd = NvimTrustedFilePolicy(registeredCWD: payload.cwd).registeredCWD
    let currentFile = NvimTrustedFilePolicy(
      registeredCWD: nil, currentFilePath: payload.currentFile
    )
    .currentFilePath
    let buffers = NvimTrustedFilePolicy(registeredCWD: nil, bufferFilePaths: payload.buffers)
      .bufferFilePaths
    let observedAt = identity.now()
    return NvimTerminalContextProviderSnapshot(
      status: .available,
      workingDirectory: cwd,
      instanceID: instanceID,
      currentFilePath: currentFile,
      bufferFilePaths: buffers,
      rpcAddress: payload.rpcAddress,
      tmuxPaneID: surfaceIdentity.tmuxPaneID,
      surfaceIdentity: surfaceIdentity,
      nvimCapabilities: payload.capabilities,
      lastSeenAt: observedAt,
      staleAfter: nvimStaleDeadline(after: observedAt),
      capabilities: terminalContextCapabilities(for: payload, cwd: cwd, currentFile: currentFile)
    )
  }

  private func nvimStaleDeadline(after lastSeenAt: Date) -> TimeInterval {
    lastSeenAt.timeIntervalSince1970 + Self.nvimFreshnessWindow
  }

  private func terminalContextCapabilities(
    for payload: LocalControlNvimRegistrationPayload,
    cwd: String?,
    currentFile: String?
  ) -> [TerminalContextCapability] {
    var capabilities: [TerminalContextCapability] = []
    if cwd != nil {
      capabilities.append(.reportLocalCWD)
    }
    if currentFile != nil {
      capabilities.append(.reportFocusedFile)
    }
    return capabilities
  }

  private func recordNvimRegistered(
    provider: NvimTerminalContextProviderSnapshot,
    payload: LocalControlNvimRegistrationPayload,
    target: LocalControlResolvedTarget,
    requestID: String,
    instanceID: String
  ) {
    guard let paneID = target.paneID else {
      return
    }
    nvimTraceRecorder?.recordRegistered(
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      cwdSource: provider.workingDirectory == nil ? .none : .nvimPlugin,
      providerStatus: provider.status,
      diagnosticCode: nil,
      diagnosticCodes: nvimLifecycleDiagnosticCodes(payload: payload, provider: provider)
    )
  }

  private func recordNvimUpdated(
    provider: NvimTerminalContextProviderSnapshot,
    payload: LocalControlNvimRegistrationPayload,
    target: LocalControlResolvedTarget,
    requestID: String,
    instanceID: String
  ) {
    guard let paneID = target.paneID else {
      return
    }
    nvimTraceRecorder?.recordUpdated(
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      cwdSource: provider.workingDirectory == nil ? .none : .nvimPlugin,
      providerStatus: provider.status,
      diagnosticCode: nil,
      diagnosticCodes: nvimLifecycleDiagnosticCodes(payload: payload, provider: provider)
    )
  }

  private func nvimLifecycleDiagnosticCodes(
    payload: LocalControlNvimRegistrationPayload,
    provider: NvimTerminalContextProviderSnapshot
  ) -> [String] {
    var diagnostics: [String] = []
    if provider.workingDirectory == nil {
      diagnostics.append("nvim_cwd_invalid")
    }
    if payload.currentFile != nil, provider.currentFilePath == nil {
      diagnostics.append("nvim_invalid_current_file_dropped")
    }
    let boundedBuffers = payload.buffers.prefix(TerminalContextProviderDetailLimits.maxListCount)
    if boundedBuffers.count != provider.bufferFilePaths.count {
      diagnostics.append("nvim_invalid_buffer_dropped")
    }
    return diagnostics
  }
}

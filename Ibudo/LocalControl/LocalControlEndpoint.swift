import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
struct LocalControlSourcePolicy {
  var unsupportedTools: Set<String> = []

  func validate(_ source: LocalControlSource) -> LocalControlRequestError? {
    guard source.kind == "helper" else {
      return LocalControlRequestError(
        code: .unsupportedSource,
        diagnosticCode: "unsupported_source_kind"
      )
    }
    guard Self.isTrustedToolName(source.tool) else {
      return LocalControlRequestError(
        code: .unauthorizedSource,
        diagnosticCode: "untrusted_source_tool"
      )
    }
    guard !unsupportedTools.contains(source.tool) else {
      return LocalControlRequestError(
        code: .unsupportedSource,
        diagnosticCode: "unsupported_source_tool"
      )
    }
    return nil
  }

  private static func isTrustedToolName(_ tool: String) -> Bool {
    tool.allSatisfy { character in
      character.isASCII && (character.isLetter || character.isNumber || ".-_".contains(character))
    }
  }
}

@MainActor
struct LocalControlNvimProviderLifecycle {
  var register: @MainActor (NvimTerminalContextProviderSnapshot, PaneContentID) -> Bool = { _, _ in
    false
  }
  var update: @MainActor (NvimTerminalContextProviderSnapshot, PaneContentID) -> Bool = { _, _ in
    false
  }
  var heartbeat: @MainActor (String, Date, TimeInterval, Date, PaneContentID) -> Bool = {
    _, _, _, _, _ in false
  }
  var unregister: @MainActor (String, PaneContentID) -> Bool = { _, _ in false }
  var provider: @MainActor (PaneContentID) -> NvimTerminalContextProviderSnapshot = { _ in
    NvimTerminalContextProviderSnapshot()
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

typealias LocalControlContextReadPreflight =
  @MainActor (ActionContextSnapshot) async -> ActionContextSnapshot

@MainActor
struct LocalControlEndpoint {
  private static let nvimFreshnessWindow: TimeInterval = 15

  let identity: LocalControlRuntimeIdentity
  let workspaceStore: WorkspaceStore
  let bundleID: String
  let pid: Int32
  let bridge: LocalControlDispatchBridge
  let traceRecorder: LocalControlTraceRecorder
  var nvimTraceRecorder: NvimRuntimeTraceRecorder?
  var tmuxTraceRecorder: TmuxRuntimeTraceRecorder?
  var nvimLifecycle = LocalControlNvimProviderLifecycle()
  var tmuxLifecycle = LocalControlTmuxIdentityLifecycle()
  var contextPreflight: LocalControlContextReadPreflight?
  var sourcePolicy = LocalControlSourcePolicy()

  func handle(_ data: Data) -> Data {
    let request: LocalControlRequest
    do {
      request = try LocalControlRequest.decode(from: data)
    } catch let error as LocalControlRequestError {
      let response = failure(requestID: LocalControlRequest.safeRequestID(from: data), error: error)
      traceRecorder.recordRequest(request: nil, response: response)
      return response.encoded()
    } catch {
      let response = LocalControlResponse.failure(
        requestID: LocalControlRequest.safeRequestID(from: data),
        code: .invalidRequest
      )
      traceRecorder.recordRequest(request: nil, response: response)
      return response.encoded()
    }

    let response: LocalControlResponse
    var targetHandles: [String: String] = [:]
    if let sourceError = sourcePolicy.validate(request.source) {
      response = failure(requestID: request.requestID, error: sourceError)
    } else {
      switch request.intent {
      case .endpoint(let intent):
        let result = endpointResponse(request: request, intent: intent)
        response = result.response
        targetHandles = result.targetHandles
      case .action(let kind, let actionRequest):
        let result = actionResponse(request: request, kind: kind, actionRequest: actionRequest)
        response = result.response
        targetHandles = result.targetHandles
      }
    }
    traceRecorder.recordRequest(request: request, response: response, targetHandles: targetHandles)
    return response.encoded()
  }

  func handleAsync(_ data: Data) async -> Data {
    let request: LocalControlRequest
    do {
      request = try LocalControlRequest.decode(from: data)
    } catch let error as LocalControlRequestError {
      let response = failure(requestID: LocalControlRequest.safeRequestID(from: data), error: error)
      traceRecorder.recordRequest(request: nil, response: response)
      return response.encoded()
    } catch {
      let response = LocalControlResponse.failure(
        requestID: LocalControlRequest.safeRequestID(from: data),
        code: .invalidRequest
      )
      traceRecorder.recordRequest(request: nil, response: response)
      return response.encoded()
    }

    let response: LocalControlResponse
    var targetHandles: [String: String] = [:]
    if let sourceError = sourcePolicy.validate(request.source) {
      response = failure(requestID: request.requestID, error: sourceError)
    } else if case .endpoint(.contextCurrent) = request.intent {
      let result = await contextCurrentResponse(request: request)
      response = result.response
      targetHandles = result.targetHandles
    } else {
      switch request.intent {
      case .endpoint(let intent):
        let result = endpointResponse(request: request, intent: intent)
        response = result.response
        targetHandles = result.targetHandles
      case .action(let kind, let actionRequest):
        let result = actionResponse(request: request, kind: kind, actionRequest: actionRequest)
        response = result.response
        targetHandles = result.targetHandles
      }
    }
    traceRecorder.recordRequest(request: request, response: response, targetHandles: targetHandles)
    return response.encoded()
  }

  private func endpointResponse(
    request: LocalControlRequest,
    intent: LocalControlEndpointIntent
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    guard LocalControlActionAllowlist.allowsEndpointIntent(intent) else {
      return (
        LocalControlResponse.failure(
          requestID: request.requestID,
          code: .controlUnavailable,
          diagnosticCode: "endpoint_intent_unavailable"
        ),
        [:]
      )
    }

    switch intent {
    case .appPing:
      let targetHandles: [String: String]
      switch endpointTargetHandles(for: request) {
      case .failure(let error):
        return (failure(requestID: request.requestID, error: error), [:])
      case .success(let handles):
        targetHandles = handles
      }
      return (
        .success(
          requestID: request.requestID,
          data: [
            "protocol": .string(LocalControlProtocol.name),
            "schema_version": .number(Double(LocalControlProtocol.schemaVersion)),
            "app_boot_id": .string(identity.appBootID),
            "instance_id": .string(identity.instanceID),
            "ready": .bool(true),
          ],
          target: targetHandles
        ),
        targetHandles
      )
    case .appIdentify:
      let targetHandles: [String: String]
      switch endpointTargetHandles(for: request) {
      case .failure(let error):
        return (failure(requestID: request.requestID, error: error), [:])
      case .success(let handles):
        targetHandles = handles
      }
      let context = selectedContextBody()
      var data: [String: LocalControlJSONValue] = [
        "app_boot_id": .string(identity.appBootID),
        "instance_id": .string(identity.instanceID),
        "pid": .number(Double(pid)),
        "bundle_id": .string(bundleID),
        "capabilities": .array(capabilityValues()),
      ]
      data.merge(context.data) { _, new in new }
      return (
        .success(requestID: request.requestID, data: data, target: context.target),
        targetHandles
      )
    case .appCapabilities:
      let targetHandles: [String: String]
      switch endpointTargetHandles(for: request) {
      case .failure(let error):
        return (failure(requestID: request.requestID, error: error), [:])
      case .success(let handles):
        targetHandles = handles
      }
      return (
        .success(
          requestID: request.requestID,
          data: [
            "schema_version": .number(Double(LocalControlProtocol.schemaVersion)),
            "capabilities": .array(capabilityValues()),
            "endpoint_intents": .array(
              LocalControlActionAllowlist.endpointCapabilityStrings.map { .string($0) }
            ),
            "action_ids": .array(
              LocalControlActionAllowlist.allowedActionIDs.map { .string($0.rawValue) }
            ),
          ],
          target: targetHandles
        ),
        targetHandles
      )
    case .contextCurrent:
      switch bridge.resolver.resolve(address: request.address, freshness: .none) {
      case .failure(let error):
        return (failure(requestID: request.requestID, error: error), [:])
      case .success(let target):
        return (
          .success(
            requestID: request.requestID,
            data: contextBody(context: target.actionContext),
            target: target.canonicalTargetHandles
          ),
          target.canonicalTargetHandles
        )
      }
    case .nvimRegister, .nvimUpdate, .nvimHeartbeat, .nvimUnregister:
      return nvimLifecycleResponse(request: request, intent: intent)
    case .tmuxRegister, .tmuxUpdate, .tmuxHeartbeat, .tmuxUnregister:
      return tmuxLifecycleResponse(request: request, intent: intent)
    }
  }

  private func contextCurrentResponse(
    request: LocalControlRequest
  ) async -> (response: LocalControlResponse, targetHandles: [String: String]) {
    guard LocalControlActionAllowlist.allowsEndpointIntent(.contextCurrent) else {
      return (
        LocalControlResponse.failure(
          requestID: request.requestID,
          code: .controlUnavailable,
          diagnosticCode: "endpoint_intent_unavailable"
        ),
        [:]
      )
    }
    switch bridge.resolver.resolve(address: request.address, freshness: .none) {
    case .failure(let error):
      return (failure(requestID: request.requestID, error: error), [:])
    case .success(let target):
      let context =
        if let contextPreflight {
          await contextPreflight(target.actionContext)
        } else {
          target.actionContext
        }
      return (
        .success(
          requestID: request.requestID,
          data: contextBody(context: context),
          target: target.canonicalTargetHandles
        ),
        target.canonicalTargetHandles
      )
    }
  }

  private func tmuxLifecycleResponse(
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
    guard let identityHint = tmuxIdentityHint(from: payload, target: target, paneID: paneID) else {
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

  private func nvimLifecycleResponse(
    request: LocalControlRequest,
    intent: LocalControlEndpointIntent
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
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
            diagnosticCode: "nvim_terminal_unavailable",
            detail: "Nvim registration is available only for local terminal panes."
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

    switch (intent, request.nvimEndpointPayload) {
    case (.nvimRegister, .registration(let payload)):
      let provider = nvimProvider(
        from: payload,
        instanceID: instanceID,
        tmuxPaneID: tmuxLifecycle.identityHint(paneID)?.tmuxPaneID
      )
      guard nvimLifecycle.register(provider, paneID) else {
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
      return nvimLifecycleSuccess(request: request, target: target)
    case (.nvimUpdate, .update(let payload)):
      let provider = nvimProvider(
        from: payload,
        instanceID: instanceID,
        tmuxPaneID: tmuxLifecycle.identityHint(paneID)?.tmuxPaneID
      )
      guard nvimLifecycle.update(provider, paneID) else {
        return nvimInstanceMismatch(request: request, target: target)
      }
      identity.recordContextMutation(from: workspaceStore)
      recordNvimUpdated(
        provider: provider,
        payload: payload,
        target: target,
        requestID: request.requestID,
        instanceID: instanceID
      )
      return nvimLifecycleSuccess(request: request, target: target)
    case (.nvimHeartbeat, .heartbeat):
      let provider = nvimLifecycle.provider(paneID)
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
        instanceID, lastSeenAt, staleAfter, receivedAt, paneID)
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
      let provider = nvimLifecycle.provider(paneID)
      guard nvimLifecycle.unregister(instanceID, paneID) else {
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

  private func nvimProvider(
    from payload: LocalControlNvimRegistrationPayload,
    instanceID: String,
    tmuxPaneID: String?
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
      tmuxPaneID: tmuxPaneID,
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

  private func endpointTargetHandles(
    for request: LocalControlRequest
  ) -> Result<[String: String], LocalControlRequestError> {
    guard request.address?.pane != nil else {
      return .success([:])
    }
    switch bridge.resolver.resolve(address: request.address, freshness: .paneTarget) {
    case .failure(let error):
      return .failure(error)
    case .success(let target):
      return .success(target.canonicalTargetHandles)
    }
  }

  private func actionResponse(
    request: LocalControlRequest,
    kind: LocalControlActionIntentKind,
    actionRequest: ActionRequest
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    switch bridge.normalizedAction(
      requestID: request.requestID,
      address: request.address,
      kind: kind,
      request: actionRequest
    ) {
    case .failure(let error):
      return (failure(requestID: request.requestID, error: error), [:])
    case .success(let action):
      if let error = nvimActionSourceError(request: request, action: action) {
        return (
          failure(requestID: request.requestID, error: error),
          action.target.canonicalTargetHandles
        )
      }
      return (
        bridge.dispatch(normalizedAction: action, kind: kind),
        action.target.canonicalTargetHandles
      )
    }
  }

  private func nvimActionSourceError(
    request: LocalControlRequest,
    action: LocalControlNormalizedAction
  ) -> LocalControlRequestError? {
    guard ["tool.nvim.open_file", "tool.nvim.open_file_in_ibudo"].contains(action.request.id)
    else {
      return nil
    }
    guard request.source.kind == "helper", request.source.tool == "nvim" else {
      return LocalControlRequestError(
        code: .unsupportedSource,
        diagnosticCode: "unsupported_source_tool"
      )
    }
    guard let sourceInstanceID = request.source.instanceID, !sourceInstanceID.isEmpty else {
      return LocalControlRequestError(
        code: .unauthorizedSource,
        diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
      )
    }
    guard let paneID = action.target.paneID else {
      return LocalControlRequestError(code: .targetNotFound, diagnosticCode: "pane_not_found")
    }
    let provider = nvimLifecycle.provider(paneID)
    guard provider.instanceID == sourceInstanceID else {
      return LocalControlRequestError(
        code: .staleRequest,
        diagnosticCode: "nvim_instance_mismatch"
      )
    }
    return nil
  }

  private func selectedContextBody() -> (
    data: [String: LocalControlJSONValue], target: [String: String]
  ) {
    switch bridge.resolver.resolve(address: nil, freshness: .none) {
    case .failure:
      return (["context_generation": .number(Double(identity.contextGeneration))], [:])
    case .success(let target):
      var handles = target.canonicalTargetHandles
      if let paneID = target.actionContext.commandDeliveryTargetPane?.id {
        handles["pane"] = "pane:\(paneID.rawValue)"
      }
      return (contextBody(context: target.actionContext), handles)
    }
  }

  private func contextBody(
    context: ActionContextSnapshot
  ) -> [String: LocalControlJSONValue] {
    let resolvedTerminalContext =
      context.keyboardOwnerPane?.resolvedTerminalContext
      ?? context.lastTerminalLikePane?.resolvedTerminalContext
    return [
      "context_generation": .number(Double(identity.contextGeneration)),
      "selected_workspace": context.workspace.map(workspaceBody) ?? .null,
      "selected_tab": context.workspaceTab.map(tabBody) ?? .null,
      "keyboard_owner_pane": context.keyboardOwnerPane.map(paneBody) ?? .null,
      "selected_pane": context.selectedOrCurrentPane.map(paneBody) ?? .null,
      "delivery_target_pane": context.commandDeliveryTargetPane.map(paneBody) ?? .null,
      "focused_pane": context.keyboardOwnerPane.map(paneBody) ?? .null,
      "resolved_terminal_context": resolvedTerminalContext.map(terminalContextBody) ?? .null,
    ]
  }

  private func workspaceBody(_ workspace: WorkspaceActionContext) -> LocalControlJSONValue {
    .object([
      "id": .string(workspace.id.rawValue),
      "handle": .string("workspace:\(workspace.id.rawValue)"),
      "index": .number(Double(workspace.index)),
      "name": .string(workspace.name),
    ])
  }

  private func tabBody(_ tab: WorkspaceTabContext) -> LocalControlJSONValue {
    .object([
      "id": .string(tab.id.rawValue),
      "handle": .string("tab:\(tab.id.rawValue)"),
      "index": .number(Double(tab.index)),
      "title": .string(tab.title),
    ])
  }

  private func paneBody(_ pane: PaneActionContext) -> LocalControlJSONValue {
    .object([
      "id": .string(pane.id.rawValue),
      "handle": .string("pane:\(pane.id.rawValue)"),
      "index": .number(Double(pane.index)),
      "kind": .string(pane.kind.rawValue),
      "title": .string(pane.title),
    ])
  }

  private func terminalContextBody(
    _ context: ResolvedTerminalContextSnapshot
  ) -> LocalControlJSONValue {
    .object([
      "pane_id": .string(context.paneContentID.rawValue),
      "pane_kind": .string(context.paneKind.rawValue),
      "cwd_source": .string(context.cwdSource.rawValue),
      "has_local_cwd": .bool(context.localCWD != nil),
      "has_remote_cwd": .bool(context.remoteCWD != nil),
      "unavailable_reasons": .array(
        context.unavailableReasons.map { .string($0.rawValue) }
      ),
      "provider_statuses": .array(context.providerStatuses.map(providerStatusBody)),
    ])
  }

  private func providerStatusBody(
    _ status: TerminalContextProviderStatusSnapshot
  ) -> LocalControlJSONValue {
    .object([
      "kind": .string(status.kind.rawValue),
      "status": .string(status.status.rawValue),
    ])
  }

  private func capabilityValues() -> [LocalControlJSONValue] {
    LocalControlActionAllowlist.endpointCapabilityStrings.map { .string($0) }
  }

  private func failure(requestID: String?, error: LocalControlRequestError) -> LocalControlResponse
  {
    LocalControlResponse.failure(
      requestID: requestID,
      code: error.code,
      diagnosticCode: error.diagnosticCode,
      detail: error.detail
    )
  }
}

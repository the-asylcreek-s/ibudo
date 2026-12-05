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

typealias LocalControlContextReadPreflight =
  @MainActor (ActionContextSnapshot) async -> ActionContextSnapshot

@MainActor
struct LocalControlEndpoint {
  let identity: LocalControlRuntimeIdentity
  var workspaceStore: WorkspaceStore
  let bundleID: String
  let pid: Int32
  var bridge: LocalControlDispatchBridge
  let traceRecorder: LocalControlTraceRecorder
  var nvimTraceRecorder: NvimRuntimeTraceRecorder?
  var tmuxTraceRecorder: TmuxRuntimeTraceRecorder?
  var nvimLifecycle = LocalControlNvimProviderLifecycle()
  var tmuxLifecycle = LocalControlTmuxIdentityLifecycle()
  var contextPreflight: LocalControlContextReadPreflight?
  var sourcePolicy = LocalControlSourcePolicy()
  var sshProfilesSnapshot: @MainActor () -> SSHProfilesRuntimeSnapshot = { .initialLoading }
  var reads = LocalControlReads()
  var remoteServers: @MainActor () -> RemoteServersRuntime? = { nil }
  var workspaceInventoryLocalStore: WorkspaceStore?

  private func scope(for request: LocalControlRequest) -> (Self, RemoteServersRuntime.ActionTarget?)
  {
    guard let servers = remoteServers() else { return (self, nil) }
    guard let graph = servers.localControlGraph(for: request.address, local: workspaceStore) else {
      return (self, .local)
    }
    var scoped = self
    scoped.workspaceInventoryLocalStore = workspaceStore
    scoped.workspaceStore = graph.workspaceStore
    scoped.bridge.resolver = LocalControlTargetResolver(
      workspaceStore: graph.workspaceStore, identity: identity,
      confirmationOwner: .forwarded(serverID: graph.serverID, graphID: graph.id))
    scoped.contextPreflight = nil
    return (scoped, .forwarded(graph))
  }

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

    let (endpoint, target) = scope(for: request)
    return RemoteServersRuntime.$actionTarget.withValue(target) {
      endpoint.handle(request)
    }
  }

  /// The server whose workspaces this request ran against: the forwarded owner, else this Mac.
  private var respondingServerID: String? {
    switch RemoteServersRuntime.actionTarget {
    case .forwarded(let graph)?: graph.serverID
    case .unavailable?: nil
    case .local?, nil: remoteServers()?.localServerID
    }
  }

  private func handle(_ request: LocalControlRequest) -> Data {
    let response: LocalControlResponse
    var targetHandles: [String: String] = [:]
    if let sourceError = sourcePolicy.validate(request.source) {
      response = failure(requestID: request.requestID, error: sourceError)
    } else if let refusal = forwardedEndpointRefusal(request) {
      response = refusal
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
    if case .action(.run, let action) = request.intent,
      action.id == "tool.nvim.add_comment", !response.ok
    {
      nvimLifecycle.commentFailure(request, response)
    }
    traceRecorder.recordRequest(request: request, response: response, targetHandles: targetHandles)
    return response.answered(by: respondingServerID).encoded()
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

    let (endpoint, target) = scope(for: request)
    return await RemoteServersRuntime.$actionTarget.withValue(target) {
      await endpoint.handleAsync(request)
    }
  }

  private func handleAsync(_ request: LocalControlRequest) async -> Data {
    let response: LocalControlResponse
    var targetHandles: [String: String] = [:]
    if let sourceError = sourcePolicy.validate(request.source) {
      response = failure(requestID: request.requestID, error: sourceError)
    } else if let refusal = forwardedEndpointRefusal(request) {
      response = refusal
    } else if case .endpoint(.contextCurrent) = request.intent {
      let result = await contextCurrentResponse(request: request)
      response = result.response
      targetHandles = result.targetHandles
    } else {
      switch request.intent {
      case .endpoint(let intent):
        let result = await endpointResponseAsync(request: request, intent: intent)
        response = result.response
        targetHandles = result.targetHandles
      case .action(let kind, let actionRequest):
        let result = await actionResponseAsync(
          request: request, kind: kind, actionRequest: actionRequest)
        response = result.response
        targetHandles = result.targetHandles
      }
    }
    if case .action(.run, let action) = request.intent,
      action.id == "tool.nvim.add_comment", !response.ok
    {
      nvimLifecycle.commentFailure(request, response)
    }
    traceRecorder.recordRequest(request: request, response: response, targetHandles: targetHandles)
    return response.answered(by: respondingServerID).encoded()
  }

  private func forwardedEndpointRefusal(_ request: LocalControlRequest) -> LocalControlResponse? {
    guard case .forwarded = RemoteServersRuntime.actionTarget,
      case .endpoint(let intent) = request.intent
    else { return nil }
    switch intent {
    case .appPing, .appIdentify, .appCapabilities, .actionsList, .operationStatus,
      .contextCurrent, .layoutGet, .settingsGet, .composerDraftGet, .searchQuery:
      return nil
    default:
      return .localControlDispatchResponse(
        requestID: request.requestID,
        result: .unavailable(ForwardedWorkspaceGraph.unsupportedAction))
    }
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
    case .operationStatus:
      guard let operationID = request.operationID else {
        return (.failure(requestID: request.requestID, code: .invalidRequest), [:])
      }
      return (bridge.operationStatus(requestID: request.requestID, operationID: operationID), [:])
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
              nvimLifecycle.endpointCapabilities.map { .string($0) }
            ),
            "action_ids": .array(
              LocalControlActionAllowlist.allowedActionIDs.map { .string($0.rawValue) }
            ),
          ],
          target: targetHandles
        ),
        targetHandles
      )
    case .layoutGet:
      return (layoutResponse(request), [:])
    case .sshProfilesList:
      return (sshProfilesResponse(requestID: request.requestID), [:])
    case .actionsList:
      return (
        LocalControlActionCatalog.response(
          requestID: request.requestID, registry: bridge.dispatcher.registry),
        [:]
      )
    case .composerDraftGet:
      return composerDraftResponse(request: request)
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
    case .gitStatus, .searchQuery, .sshImportPreview, .transferStatus, .settingsGet,
      .nvimRegister, .nvimUpdate, .nvimHeartbeat, .nvimUnregister:
      return (
        failure(
          requestID: request.requestID,
          error: LocalControlRequestError(
            code: .controlUnavailable,
            diagnosticCode: "endpoint_async_required"
          )
        ),
        [:]
      )
    case .tmuxRegister, .tmuxUpdate, .tmuxHeartbeat, .tmuxUnregister:
      return tmuxLifecycleResponse(request: request, intent: intent)
    }
  }

  private func composerDraftResponse(
    request: LocalControlRequest
  ) -> (response: LocalControlResponse, targetHandles: [String: String]) {
    switch bridge.resolver.resolve(address: request.address, freshness: .workspaceTab) {
    case .failure(let error):
      return (failure(requestID: request.requestID, error: error), [:])
    case .success(let target):
      guard let tab = target.tabStore.tabs.first(where: { $0.id == target.workspaceTabID }) else {
        return (.failure(requestID: request.requestID, code: .targetNotFound), [:])
      }
      return (
        .success(
          requestID: request.requestID,
          data: ["text": .string(tab.composerState.composerDraft.bodyText)],
          target: target.canonicalTargetHandles
        ),
        target.canonicalTargetHandles
      )
    }
  }

  private func endpointResponseAsync(
    request: LocalControlRequest,
    intent: LocalControlEndpointIntent
  ) async -> (response: LocalControlResponse, targetHandles: [String: String]) {
    switch intent {
    case .gitStatus, .searchQuery:
      return await readResponse(request: request, intent: intent)
    case .nvimRegister, .nvimUpdate, .nvimHeartbeat, .nvimUnregister:
      guard nvimLifecycle.exposes(intent) else {
        return (.failure(requestID: request.requestID, code: .controlUnavailable), [:])
      }
      return await nvimLifecycleResponse(request: request, intent: intent)
    case .sshImportPreview, .transferStatus, .settingsGet:
      return await dispatchEndpointRead(request: request, intent: intent)
    default:
      return endpointResponse(request: request, intent: intent)
    }
  }

  private func dispatchEndpointRead(
    request: LocalControlRequest,
    intent: LocalControlEndpointIntent
  ) async -> (response: LocalControlResponse, targetHandles: [String: String]) {
    guard LocalControlActionAllowlist.allowsEndpointIntent(intent) else {
      return (.failure(requestID: request.requestID, code: .controlUnavailable), [:])
    }
    if intent == .sshImportPreview, request.requestID.utf8.count > 128 {
      return (.failure(requestID: nil, code: .invalidRequest), [:])
    }
    switch bridge.resolver.resolve(address: request.address, freshness: .none) {
    case .failure(let error):
      return (failure(requestID: request.requestID, error: error), [:])
    case .success(let target):
      let action = ActionRequest(id: ActionID(intent.rawValue), payload: request.endpointPayload)
      guard case .valid = bridge.dispatcher.registry.validate(action) else {
        return (.failure(requestID: request.requestID, code: .invalidPayload), [:])
      }
      do {
        let result = try await bridge.dispatcher.dispatchAsync(
          action, context: target.actionContext)
        return (.localControlDispatchResponse(requestID: request.requestID, result: result), [:])
      } catch {
        return (.failure(requestID: request.requestID, code: .controlUnavailable), [:])
      }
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
      request: actionRequest,
      confirmationToken: request.confirmationToken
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
        bridge.dispatch(
          normalizedAction: action, kind: kind, runInBackground: request.runInBackground),
        action.target.canonicalTargetHandles
      )
    }
  }

  private func actionResponseAsync(
    request: LocalControlRequest,
    kind: LocalControlActionIntentKind,
    actionRequest: ActionRequest
  ) async -> (response: LocalControlResponse, targetHandles: [String: String]) {
    switch bridge.normalizedAction(
      requestID: request.requestID,
      address: request.address,
      kind: kind,
      request: actionRequest,
      confirmationToken: request.confirmationToken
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
        await bridge.dispatchAsync(
          normalizedAction: action, kind: kind, runInBackground: request.runInBackground,
          sourceTool: request.source.tool),
        action.target.canonicalTargetHandles
      )
    }
  }

  private func nvimActionSourceError(
    request: LocalControlRequest,
    action: LocalControlNormalizedAction
  ) -> LocalControlRequestError? {
    guard
      ["tool.nvim.open_file", "tool.nvim.open_file_in_ibudo", "tool.nvim.add_comment"].contains(
        action.request.id)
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
    let provider = nvimLifecycle.activeProvider(paneID)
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
    nvimLifecycle.endpointCapabilities.map { .string($0) }
  }

  func failure(requestID: String?, error: LocalControlRequestError) -> LocalControlResponse {
    LocalControlResponse.failure(
      requestID: requestID,
      code: error.code,
      diagnosticCode: error.diagnosticCode,
      detail: error.detail
    )
  }
}

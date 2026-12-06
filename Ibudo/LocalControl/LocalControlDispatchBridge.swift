import Foundation
import IbudoCommands
import IbudoCore

@MainActor
enum LocalControlNormalizedActionResult {
  case success(LocalControlNormalizedAction)
  case failure(LocalControlRequestError)
}

@MainActor
struct LocalControlNormalizedAction {
  let requestID: String?
  let request: ActionRequest
  let context: ActionContextSnapshot
  let target: LocalControlResolvedTarget
  let binding: LocalControlConfirmationBinding
  let approvedConfirmation: ActionDispatchConfirmation?
}

typealias LocalControlActionRunner =
  @MainActor (
    ActionRequest,
    ActionContextSnapshot,
    ActionDispatchConfirmation
  ) -> ActionDispatchResult

typealias LocalControlAsyncActionRunner =
  @MainActor (
    ActionRequest,
    ActionContextSnapshot,
    ActionDispatchConfirmation
  ) async throws -> ActionDispatchResult

@MainActor
struct LocalControlDispatchBridge {
  var resolver: LocalControlTargetResolver
  let dispatcher: ActionDispatcher
  private let runAction: LocalControlActionRunner
  private let runActionAsync: LocalControlAsyncActionRunner
  private let executions = LocalControlActionExecutions()

  init(
    resolver: LocalControlTargetResolver,
    dispatcher: ActionDispatcher,
    runAction: LocalControlActionRunner? = nil,
    runActionAsync: LocalControlAsyncActionRunner? = nil
  ) {
    self.resolver = resolver
    self.dispatcher = dispatcher
    self.runAction =
      runAction ?? { request, context, confirmation in
        dispatcher.dispatch(request, context: context, confirmation: confirmation)
      }
    self.runActionAsync =
      runActionAsync ?? { request, context, confirmation in
        try await dispatcher.dispatchAsync(request, context: context, confirmation: confirmation)
      }
  }

  func normalizedAction(
    requestID: String?,
    address: LocalControlAddress?,
    kind _: LocalControlActionIntentKind,
    request: ActionRequest,
    confirmationToken: UUID? = nil
  ) -> LocalControlNormalizedActionResult {
    let challenge: LocalControlConfirmations.Challenge?
    if let confirmationToken {
      if LocalControlActionAllowlist.requiresInAppApproval(
        actionID: dispatcher.registry.canonicalID(for: request.id))
      {
        return .failure(LocalControlRequestError(code: .approvalMismatch))
      }
      switch executions.confirmations.take(confirmationToken) {
      case .success(let candidate): challenge = candidate
      case .failure(let error): return .failure(error)
      }
    } else {
      challenge = nil
    }
    switch LocalControlActionAllowlist.decision(for: request.id, registry: dispatcher.registry) {
    case .allowed(let canonicalID):
      if canonicalID == "terminal.new_pane", address?.pane != nil {
        return .failure(
          LocalControlRequestError(
            code: .invalidSelector, diagnosticCode: "pane_not_terminal_creation_target"
          ))
      }
    case .rejected(let rejection):
      return .failure(LocalControlRequestError(rejection: rejection))
    }
    let freshness = freshnessRequirement(for: request.id)
    switch resolver.resolve(address: address, freshness: freshness) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let target):
      return normalize(
        requestID: requestID,
        request: request,
        target: target,
        challenge: challenge
      )
    }
  }

  func dispatch(
    requestID: String?,
    address: LocalControlAddress?,
    kind: LocalControlActionIntentKind,
    request: ActionRequest
  ) -> LocalControlResponse {
    switch normalizedAction(requestID: requestID, address: address, kind: kind, request: request) {
    case .failure(let failure):
      return LocalControlResponse.failure(
        requestID: requestID,
        code: failure.code,
        diagnosticCode: failure.diagnosticCode,
        detail: failure.detail
      )
    case .success(let action):
      return dispatch(normalizedAction: action, kind: kind)
    }
  }

  func dispatch(
    normalizedAction action: LocalControlNormalizedAction,
    kind: LocalControlActionIntentKind,
    runInBackground: Bool = false
  ) -> LocalControlResponse {
    switch kind {
    case .run:
      guard !runInBackground else {
        return .failure(
          requestID: action.requestID, code: .invalidRequest,
          diagnosticCode: "background_requires_async_dispatch")
      }
      return run(action)
    case .availability:
      return LocalControlActionAllowlist.availability(
        action.request,
        requestID: action.requestID,
        dispatcher: dispatcher,
        context: action.context
      )
    }
  }

  func dispatchAsync(
    normalizedAction action: LocalControlNormalizedAction,
    kind: LocalControlActionIntentKind,
    runInBackground: Bool = false,
    sourceTool: String? = nil
  ) async -> LocalControlResponse {
    if kind == .run,
      LocalControlActionAllowlist.requiresInAppApproval(actionID: action.request.id)
    {
      guard let sourceTool, dispatcher.requiresAsyncDispatch(action.request) else {
        return .failure(requestID: action.requestID, code: .controlUnavailable)
      }
      return executions.start(action) {
        await LocalControlTransferApproval.$sourceTool.withValue(sourceTool) {
          // The transfer handler runs the native approval before it starts any copy.
          await executeAsync(action, confirmation: LocalControlTransferApproval.dispatchConfirmation)
        }
      }
    }
    guard kind == .run, dispatcher.requiresAsyncDispatch(action.request) else {
      return dispatch(normalizedAction: action, kind: kind, runInBackground: runInBackground)
    }
    if let challenge = confirmationRequired(for: action) {
      return challenge
    }
    if runInBackground || action.request.id == "workspace.delete" {
      let identity = resolver.identity
      let bootID = identity.appBootID
      let generation = identity.contextGeneration
      return executions.start(action) {
        guard identity.appBootID == bootID, identity.contextGeneration == generation else {
          return .failure(requestID: action.requestID, code: .staleRequest)
        }
        return await executeAsync(action)
      }
    }
    return await executeAsync(action)
  }

  func operationStatus(requestID: String?, operationID: UUID) -> LocalControlResponse {
    executions.status(requestID: requestID, operationID: operationID)
  }

  private func executeAsync(
    _ action: LocalControlNormalizedAction, confirmation: ActionDispatchConfirmation? = nil
  ) async -> LocalControlResponse {
    do {
      let creation = LocalControlCreationSnapshot(action: action)
      let result = try await WorkspaceDeletionDispatch.$reportsInProgress.withValue(true) {
        try await runActionAsync(
          action.request, action.context, confirmation ?? action.approvedConfirmation ?? .none)
      }
      return executions.response(
        for: action, result: result,
        createdHandles: creation?.createdHandles(in: action.target, result: result) ?? [:])
    } catch let error as LocalControlRequestError {
      return .failure(
        requestID: action.requestID, code: error.code,
        diagnosticCode: error.diagnosticCode, detail: error.detail)
    } catch {
      return LocalControlResponse.failure(
        requestID: action.requestID,
        code: .controlUnavailable,
        diagnosticCode: error is CancellationError ? "action_cancelled" : "action_dispatch_failed"
      )
    }
  }

  private func run(_ action: LocalControlNormalizedAction) -> LocalControlResponse {
    if LocalControlActionAllowlist.requiresInAppApproval(actionID: action.request.id) {
      return .failure(requestID: action.requestID, code: .confirmationRequired)
    }
    if let challenge = confirmationRequired(for: action) {
      return challenge
    }
    let creation = LocalControlCreationSnapshot(action: action)
    let result = WorkspaceDeletionDispatch.$reportsInProgress.withValue(true) {
      runAction(action.request, action.context, action.approvedConfirmation ?? .none)
    }
    return executions.response(
      for: action, result: result,
      createdHandles: creation?.createdHandles(in: action.target, result: result) ?? [:]
    )
  }

  private func confirmationRequired(for action: LocalControlNormalizedAction)
    -> LocalControlResponse?
  {
    guard action.approvedConfirmation == nil,
      LocalControlActionAllowlist.requiresConfirmation(
        actionID: action.request.id, registry: dispatcher.registry),
      let descriptor = dispatcher.registry.descriptor(for: action.request.id)
    else { return nil }

    let availability = dispatcher.availability(action.request, context: action.context)
    guard case .available = availability else {
      return .localControlAvailabilityResponse(
        requestID: action.requestID, actionID: action.request.id, availability: availability)
    }

    if action.request.id == "workspace.delete" {
      // The terminal runtime may independently require confirmation for a running process.
      return executions.challenge(
        for: action,
        prompt: ActionConfirmationPrompt(
          title: descriptor.title, message: "Delete this workspace?", destructive: true),
        confirmation: ActionDispatchConfirmation.none
      )
    }
    return executions.response(
      for: action,
      result: dispatcher.dispatch(action.request, context: action.context)
    )
  }

  private func normalize(
    requestID: String?,
    request: ActionRequest,
    target: LocalControlResolvedTarget,
    challenge: LocalControlConfirmations.Challenge?
  ) -> LocalControlNormalizedActionResult {
    let canonicalID = dispatcher.registry.canonicalID(for: request.id)
    let binding = LocalControlConfirmationBinding(
      request: ActionRequest(id: canonicalID, payload: request.payload),
      target: target.canonicalTargetHandles,
      appBootID: resolver.identity.appBootID,
      generation: resolver.identity.contextGeneration,
      owner: resolver.confirmationOwner
    )
    if let challenge, !challenge.matches(binding) {
      return .failure(
        LocalControlRequestError(
          code: .invalidConfirmation, diagnosticCode: "confirmation_token_mismatch"))
    }
    guard let descriptor = dispatcher.registry.descriptor(for: canonicalID) else {
      return .failure(LocalControlRequestError(code: .unknownAction))
    }
    switch normalizedPayload(request.payload, descriptor: descriptor, target: target) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let payload):
      let normalizedRequest = ActionRequest(id: canonicalID, payload: payload)
      guard case .valid = dispatcher.registry.validate(normalizedRequest) else {
        return .failure(
          LocalControlRequestError(code: .invalidPayload, diagnosticCode: "invalid_payload"))
      }
      if PaneActionPayloadConstraints.slotTargetIndexActions.contains(normalizedRequest.id),
        normalizedRequest.payload["target_index"] != nil,
        PaneActionHandlers.payloadInt("target_index", in: normalizedRequest) == nil
      {
        return .failure(
          LocalControlRequestError(code: .invalidPayload, diagnosticCode: "invalid_payload"))
      }
      return .success(
        LocalControlNormalizedAction(
          requestID: requestID,
          request: normalizedRequest,
          context: target.actionContext,
          target: target,
          binding: binding,
          approvedConfirmation: challenge?.confirmation
        ))
    }
  }

  private func normalizedPayload(
    _ payload: [String: ActionPayload],
    descriptor: ActionDescriptor,
    target: LocalControlResolvedTarget
  ) -> Result<[String: ActionPayload], LocalControlRequestError> {
    var normalized = payload
    let targetValues: [String: String?] = [
      "workspace_id": target.workspaceID.rawValue,
      "workspace_tab_id": target.workspaceTabID.rawValue,
      "pane_id": target.paneID?.rawValue,
    ]
    for key in LocalControlAddress.payloadFieldNames {
      // A machine-qualified selection carries its destination separately from the origin address.
      if key == "workspace_id", payload["server"] != nil,
        RemoteServersRuntime.serverRoutedWorkspaceActionIDs.contains(descriptor.id)
      {
        continue
      }
      guard descriptor.payloadSchema.fields[key] != nil else {
        continue
      }
      guard let targetValue = targetValues[key] ?? nil else {
        continue
      }
      if let supplied = normalized[key] {
        guard supplied == .string(targetValue) else {
          return .failure(
            LocalControlRequestError(
              code: .invalidPayload,
              diagnosticCode: "target_payload_mismatch"
            ))
        }
      } else {
        normalized[key] = .string(targetValue)
      }
    }
    return .success(normalized)
  }

  func replayAddress(
    for actionID: ActionID, target: LocalControlResolvedTarget, appBootID: String,
    contextGeneration: Int
  ) -> [String: LocalControlJSONValue]? {
    let freshness = freshnessRequirement(for: actionID)
    var address = target.canonicalTargetHandles.mapValues(LocalControlJSONValue.string)
    if freshness.defaultsToFocusedPane {
      guard let paneID = target.paneID ?? target.focusedPaneIDAtResolution else { return nil }
      address["pane"] = .string("pane:\(paneID.rawValue)")
    }
    if freshness != .none {
      address["app_boot_id"] = .string(appBootID)
    }
    if freshness != .none && freshness != .paneTargetCurrentAppBoot {
      address["context_generation"] = .number(Double(contextGeneration))
    }
    return address
  }

  private func freshnessRequirement(for actionID: ActionID) -> LocalControlFreshnessRequirement {
    switch dispatcher.registry.canonicalID(for: actionID).rawValue {
    case "tool.nvim.add_comment":
      .paneTargetCurrentAppBoot
    case "workspace.delete", "workspace_tab.create", "workspace_tab.select", "workspace_tab.rename",
      "workspace_tab.clear_title", "workspace_tab.close", "workspace_tab.goto", "ssh.connect_profile",
      "diagnostics.copy_action_context", "composer.set_draft",
      "workspace.create", "workspace.next", "workspace.previous", "workspace.rename",
      "workspace.select", "workspace_tab.next", "workspace_tab.previous", "workspace_tab.reorder",
      "workspace_tab.toggle_snippets_sidebar", "workspace_tab.toggle_files_sidebar",
      "workspace_tab.toggle_git_sidebar", "workspace_tab.toggle_activity_sidebar",
      "workspace_tab.show_activity_sidebar", "workspace_tab.toggle_ssh_sidebar",
      "workspace_tab.toggle_ports_sidebar", "terminal.new_pane", "terminal.reload_config",
      "ssh.import_openssh_config.apply", "transfer.cancel", "settings.set", "settings.reset",
      "servers.turn_on", "servers.turn_off":
      .workspaceTab
    default:
      .paneTarget
    }
  }
}

extension LocalControlRequestError {
  init(rejection: LocalControlActionAllowlistRejection) {
    self.init(
      code: rejection.responseCode,
      diagnosticCode: rejection.diagnosticCode,
      detail: rejection.detail
    )
  }
}

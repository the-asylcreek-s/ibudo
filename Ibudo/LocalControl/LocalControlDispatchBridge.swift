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
  let resolver: LocalControlTargetResolver
  let dispatcher: ActionDispatcher
  private let runAction: LocalControlActionRunner
  private let runActionAsync: LocalControlAsyncActionRunner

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
    kind: LocalControlActionIntentKind,
    request: ActionRequest
  ) -> LocalControlNormalizedActionResult {
    switch LocalControlActionAllowlist.decision(for: request.id, registry: dispatcher.registry) {
    case .allowed:
      break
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
        kind: kind,
        request: request,
        target: target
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
    kind: LocalControlActionIntentKind
  ) -> LocalControlResponse {
    switch kind {
    case .run:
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
    kind: LocalControlActionIntentKind
  ) async -> LocalControlResponse {
    guard kind == .run, dispatcher.requiresAsyncDispatch(action.request) else {
      return dispatch(normalizedAction: action, kind: kind)
    }
    do {
      let result = try await runActionAsync(action.request, action.context, .none)
      return LocalControlResponse.localControlDispatchResponse(
        requestID: action.requestID,
        result: result,
        canonicalTargetHandles: action.target.canonicalTargetHandles
      )
    } catch {
      return LocalControlResponse.failure(
        requestID: action.requestID,
        code: .controlUnavailable,
        diagnosticCode: error is CancellationError ? "action_cancelled" : "action_dispatch_failed"
      )
    }
  }

  private func run(_ action: LocalControlNormalizedAction) -> LocalControlResponse {
    switch LocalControlActionAllowlist.decision(
      for: action.request.id, registry: dispatcher.registry)
    {
    case .allowed:
      return LocalControlResponse.localControlDispatchResponse(
        requestID: action.requestID,
        result: runAction(action.request, action.context, .none),
        canonicalTargetHandles: action.target.canonicalTargetHandles
      )
    case .rejected(let rejection):
      return LocalControlResponse.failure(
        requestID: action.requestID,
        code: rejection.responseCode,
        diagnosticCode: rejection.diagnosticCode,
        detail: rejection.detail
      )
    }
  }

  private func normalize(
    requestID: String?,
    kind _: LocalControlActionIntentKind,
    request: ActionRequest,
    target: LocalControlResolvedTarget
  ) -> LocalControlNormalizedActionResult {
    guard let descriptor = dispatcher.registry.descriptor(for: request.id) else {
      return .success(
        LocalControlNormalizedAction(
          requestID: requestID,
          request: request,
          context: target.actionContext,
          target: target
        ))
    }
    switch normalizedPayload(request.payload, descriptor: descriptor, target: target) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let payload):
      let normalizedRequest = ActionRequest(
        id: dispatcher.registry.canonicalID(for: request.id),
        payload: payload
      )
      switch dispatcher.registry.validate(normalizedRequest) {
      case .valid:
        return .success(
          LocalControlNormalizedAction(
            requestID: requestID,
            request: normalizedRequest,
            context: target.actionContext,
            target: target
          ))
      case .invalid:
        return .failure(
          LocalControlRequestError(code: .invalidPayload, diagnosticCode: "invalid_payload")
        )
      }
    }
  }

  private func normalizedPayload(
    _ payload: [String: ActionPayload],
    descriptor: ActionDescriptor,
    target: LocalControlResolvedTarget
  ) -> Result<[String: ActionPayload], LocalControlRequestError> {
    var normalized = payload
    let targetValues: [String: String?] = [
      "workspace_tab_id": target.workspaceTabID.rawValue,
      "pane_id": target.paneID?.rawValue,
    ]
    for key in ["workspace_tab_id", "pane_id"] {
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

  private func freshnessRequirement(for actionID: ActionID) -> LocalControlFreshnessRequirement {
    switch dispatcher.registry.canonicalID(for: actionID).rawValue {
    case "tool.nvim.add_comment":
      .paneTargetCurrentAppBoot
    case "workspace_tab.create", "workspace_tab.select", "workspace_tab.rename",
      "workspace_tab.close", "workspace_tab.goto", "ssh.connect_profile",
      "diagnostics.copy_action_context":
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

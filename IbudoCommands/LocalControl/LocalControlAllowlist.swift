import Foundation
import IbudoCore

public enum LocalControlActionAllowlistDecision: Equatable, Sendable {
  case allowed(canonicalID: ActionID)
  case rejected(LocalControlActionAllowlistRejection)
}

public enum LocalControlActionAllowlistRejection: Equatable, Sendable {
  case unknown(ActionID)
  case notAllowlisted(canonicalID: ActionID)

  public var responseCode: LocalControlErrorCode {
    switch self {
    case .unknown:
      .unknownAction
    case .notAllowlisted:
      .actionUnavailable
    }
  }

  public var diagnosticCode: String {
    switch self {
    case .unknown:
      "unknown_action"
    case .notAllowlisted:
      "action_not_allowlisted"
    }
  }

  public var detail: String {
    switch self {
    case .unknown(let actionID):
      "Unknown action: \(actionID.rawValue)"
    case .notAllowlisted(let canonicalID):
      "Action is not allowlisted for local control: \(canonicalID.rawValue)"
    }
  }
}

public enum LocalControlActionAllowlist {
  public static let allowedActionIDs: [ActionID] = [
    "pane.focus",
    "pane.split_right",
    "pane.split_down",
    "pane.rename",
    "pane.toggle_maximize",
    "pane.close",
    "workspace.delete",
    "workspace_tab.create",
    "workspace_tab.select",
    "workspace_tab.rename",
    "workspace_tab.close",
    "workspace_tab.goto",
    "ssh.connect_profile",
    "diagnostics.copy_action_context",
    "tool.nvim.open_file",
    "tool.nvim.open_file_in_ibudo",
    "tool.nvim.add_comment",
  ]

  public static let allowedEndpointIntents: [LocalControlEndpointIntent] = [
    .appPing,
    .appIdentify,
    .appCapabilities,
    .contextCurrent,
    .operationStatus,
    .layoutGet,
    .sshProfilesList,
    .nvimRegister,
    .nvimUpdate,
    .nvimHeartbeat,
    .nvimUnregister,
    .tmuxRegister,
    .tmuxUpdate,
    .tmuxHeartbeat,
    .tmuxUnregister,
  ]

  public static let endpointCapabilityStrings: [String] =
    allowedEndpointIntents.map(\.rawValue)
    + [
      LocalControlActionIntentKind.run.rawValue,
      LocalControlActionIntentKind.availability.rawValue,
    ]

  private static let allowedActionIDSet = Set(allowedActionIDs)
  private static let allowedEndpointIntentSet = Set(allowedEndpointIntents)

  public static func allowsEndpointIntent(_ intent: LocalControlEndpointIntent) -> Bool {
    allowedEndpointIntentSet.contains(intent)
  }

  public static func allows(actionID: ActionID, registry: ActionRegistry) -> Bool {
    guard case .allowed = decision(for: actionID, registry: registry) else {
      return false
    }
    return true
  }

  public static func decision(
    for actionID: ActionID,
    registry: ActionRegistry
  ) -> LocalControlActionAllowlistDecision {
    let canonicalID = registry.canonicalID(for: actionID)
    guard registry.descriptor(for: actionID) != nil else {
      return .rejected(.unknown(actionID))
    }
    guard allowedActionIDSet.contains(canonicalID) else {
      return .rejected(.notAllowlisted(canonicalID: canonicalID))
    }
    return .allowed(canonicalID: canonicalID)
  }

  public static func requiresConfirmation(actionID: ActionID, registry: ActionRegistry) -> Bool {
    registry.canonicalID(for: actionID) == "workspace.delete"
      || registry.descriptor(for: actionID)?.requiresConfirmation == true
  }

  public static func dispatch(
    _ request: ActionRequest,
    requestID: String?,
    dispatcher: ActionDispatcher,
    context: ActionContextSnapshot,
    canonicalTargetHandles: [String: String] = [:]
  ) -> LocalControlResponse {
    switch decision(for: request.id, registry: dispatcher.registry) {
    case .allowed:
      if dispatcher.registry.canonicalID(for: request.id) == "workspace.delete" {
        return .failure(requestID: requestID, code: .confirmationRequired)
      }
      return LocalControlResponse.localControlDispatchResponse(
        requestID: requestID,
        result: dispatcher.dispatch(request, context: context, confirmation: .none),
        canonicalTargetHandles: canonicalTargetHandles
      )
    case .rejected(let rejection):
      return LocalControlResponse.failure(
        requestID: requestID,
        code: rejection.responseCode,
        diagnosticCode: rejection.diagnosticCode,
        detail: rejection.detail
      )
    }
  }

  public static func availability(
    _ request: ActionRequest,
    requestID: String?,
    dispatcher: ActionDispatcher,
    context: ActionContextSnapshot
  ) -> LocalControlResponse {
    switch decision(for: request.id, registry: dispatcher.registry) {
    case .allowed(let canonicalID):
      return LocalControlResponse.localControlAvailabilityResponse(
        requestID: requestID,
        actionID: canonicalID,
        availability: dispatcher.availability(request, context: context)
      )
    case .rejected(let rejection):
      return LocalControlResponse.failure(
        requestID: requestID,
        code: rejection.responseCode,
        diagnosticCode: rejection.diagnosticCode,
        detail: rejection.detail
      )
    }
  }
}

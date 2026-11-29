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
    "workspace_tab.clear_title",
    "workspace_tab.close",
    "workspace_tab.goto",
    "ssh.connect_profile",
    "composer.set_draft",
    "ssh.import_openssh_config.apply",
    "transfer.start",
    "transfer.start_replace",
    "transfer.cancel",
    "settings.set",
    "settings.reset",
    "servers.turn_on",
    "servers.turn_off",
    "diagnostics.copy_action_context",
    "tool.nvim.open_file",
    "tool.nvim.open_file_in_ibudo",
    "tool.nvim.add_comment",
    "workspace.create",
    "workspace.next",
    "workspace.previous",
    "workspace.rename",
    "workspace.select",
    "workspace_tab.next",
    "workspace_tab.previous",
    "workspace_tab.reorder",
    "workspace_tab.toggle_snippets_sidebar",
    "workspace_tab.toggle_files_sidebar",
    "workspace_tab.toggle_git_sidebar",
    "workspace_tab.toggle_activity_sidebar",
    "workspace_tab.show_activity_sidebar",
    "workspace_tab.toggle_ssh_sidebar",
    "workspace_tab.toggle_ports_sidebar",
    "pane.clear_title",
    "pane.focus_left",
    "pane.focus_right",
    "pane.focus_up",
    "pane.focus_down",
    "pane.focus_in_slot",
    "pane.move_left",
    "pane.move_right",
    "pane.move_up",
    "pane.move_down",
    "pane.move_to_slot",
    "pane.reorder_in_slot",
    "pane.split_with_pane",
    "terminal.new_pane",
    "terminal.reload_config",
  ]

  public static let allowedEndpointIntents: [LocalControlEndpointIntent] = [
    .appPing,
    .appIdentify,
    .appCapabilities,
    .actionsList,
    .contextCurrent,
    .operationStatus,
    .layoutGet,
    .sshProfilesList,
    .gitStatus,
    .searchQuery,
    .composerDraftGet,
    .sshImportPreview,
    .transferStatus,
    .settingsGet,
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

  public static func requiresInAppApproval(actionID: ActionID) -> Bool {
    actionID == "transfer.start" || actionID == "transfer.start_replace"
  }

  public static func requiresConfirmation(actionID: ActionID, registry: ActionRegistry) -> Bool {
    requiresInAppApproval(actionID: registry.canonicalID(for: actionID))
      || registry.canonicalID(for: actionID) == "workspace.delete"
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
      let id = dispatcher.registry.canonicalID(for: request.id)
      if id == "workspace.delete" || requiresInAppApproval(actionID: id) {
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

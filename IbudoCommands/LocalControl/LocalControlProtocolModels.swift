import Foundation
import IbudoCore

public enum LocalControlProtocol {
  public static let name = "ibudo-control"
  public static let schemaVersion = 1
}

public struct LocalControlSource: Equatable, Sendable {
  public static let maxKindLength = 32
  public static let maxToolLength = 64
  public static let maxVersionLength = 32
  public static let maxInstanceIDLength = 128

  public let kind: String
  public let tool: String
  public let version: String?
  public let instanceID: String?
}

public struct LocalControlAddress: Equatable, Sendable {
  public static let payloadFieldNames = ["pane_id", "workspace_id", "workspace_tab_id"]

  public static let maxAddressValueLength = LocalControlHandle.maxRawLength
  public static let maxAppBootIDLength = 128

  public let window: String?
  public let workspace: String?
  public let workspaceTab: String?
  public let pane: String?
  public let originWorkspace: String?
  public let originWorkspaceTab: String?
  public let originPane: String?
  public let appBootID: String?
  public let contextGeneration: Int?

  enum CodingKeys: String, CodingKey {
    case window
    case workspace
    case workspaceTab = "workspace_tab"
    case pane
    case originWorkspace = "origin_workspace"
    case originWorkspaceTab = "origin_workspace_tab"
    case originPane = "origin_pane"
    case appBootID = "app_boot_id"
    case contextGeneration = "context_generation"
  }
}

public enum LocalControlActionIntentKind: String, Equatable, Sendable {
  case run = "action.run"
  case availability = "action.availability"
}

public enum LocalControlEndpointIntent: String, Equatable, Sendable {
  case appPing = "app.ping"
  case appIdentify = "app.identify"
  case appCapabilities = "app.capabilities"
  case actionsList = "actions.list"
  case contextCurrent = "context.current"
  case operationStatus = "operation.status"
  case layoutGet = "layout.get"
  case sshProfilesList = "ssh.profiles.list"
  case gitStatus = "git.status"
  case searchQuery = "search.query"
  case settingsGet = "settings.get"
  case transferStatus = "transfer.status"
  case sshImportPreview = "ssh.import_openssh_config.preview"
  case composerDraftGet = "composer.draft.get"
}

public enum LocalControlIntent: Equatable, Sendable {
  public static let maxIntentKindLength = 64
  public static let maxActionIDLength = 128
  public static let maxPayloadKeyLength = 96
  public static let maxPayloadStringLength = 4096

  case action(LocalControlActionIntentKind, ActionRequest)
  case endpoint(LocalControlEndpointIntent)
}

public struct LocalControlRequest: Equatable, Sendable {
  public let protocolName: String
  public let schemaVersion: Int
  public let requestID: String
  public let source: LocalControlSource
  public let address: LocalControlAddress?
  public let intent: LocalControlIntent
  public let confirmationToken: UUID?
  public let runInBackground: Bool
  public let operationID: UUID?
  public let endpointPayload: [String: ActionPayload]
  public let readPayload: LocalControlReadPayload?

  public func sourcePayloadValue(named _: String) -> ActionPayload? {
    nil
  }
}

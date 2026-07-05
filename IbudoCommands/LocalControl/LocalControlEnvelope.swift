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

extension LocalControlSource: Decodable {
  enum CodingKeys: String, CodingKey {
    case kind
    case tool
    case version
    case instanceID = "instance_id"
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    do {
      let kind = try LocalControlStringBounds.validate(
        container.decode(String.self, forKey: .kind),
        maxLength: Self.maxKindLength
      )
      guard kind == "helper" else {
        throw LocalControlRequestError(
          code: .unsupportedSource,
          diagnosticCode: "unsupported_source_kind"
        )
      }
      self.kind = kind
      self.tool = try LocalControlStringBounds.validate(
        container.decode(String.self, forKey: .tool),
        maxLength: Self.maxToolLength
      )
      self.version = try container.decodeIfPresent(String.self, forKey: .version).map {
        try LocalControlStringBounds.validate($0, maxLength: Self.maxVersionLength)
      }
      self.instanceID = try container.decodeIfPresent(String.self, forKey: .instanceID).map {
        try LocalControlStringBounds.validate($0, maxLength: Self.maxInstanceIDLength)
      }
    } catch let error as LocalControlRequestError where error.code == .unsupportedSource {
      throw error
    } catch {
      throw LocalControlRequestError(
        code: .unauthorizedSource,
        diagnosticCode: "malformed_source"
      )
    }
  }
}

public struct LocalControlAddress: Equatable, Sendable {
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

extension LocalControlAddress: Decodable {
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    window = try Self.addressValue(container.decodeIfPresent(String.self, forKey: .window))
    workspace = try Self.addressValue(container.decodeIfPresent(String.self, forKey: .workspace))
    workspaceTab = try Self.addressValue(
      container.decodeIfPresent(String.self, forKey: .workspaceTab))
    pane = try Self.addressValue(container.decodeIfPresent(String.self, forKey: .pane))
    originWorkspace = try Self.addressValue(
      container.decodeIfPresent(String.self, forKey: .originWorkspace))
    originWorkspaceTab = try Self.addressValue(
      container.decodeIfPresent(String.self, forKey: .originWorkspaceTab))
    originPane = try Self.addressValue(container.decodeIfPresent(String.self, forKey: .originPane))
    appBootID = try container.decodeIfPresent(String.self, forKey: .appBootID).map {
      try LocalControlStringBounds.validate($0, maxLength: Self.maxAppBootIDLength)
    }
    contextGeneration = try container.decodeIfPresent(Int.self, forKey: .contextGeneration)

    try window.map(validateWindowAddress)
    try workspace.map(validateWorkspaceAddress)
    try workspaceTab.map(validateTabAddress)
    try pane.map(validatePaneAddress)
    try originWorkspace.map(validateOriginWorkspaceAddress)
    try originWorkspaceTab.map(validateOriginTabAddress)
    try originPane.map(validateOriginPaneAddress)
  }

  private static func addressValue(_ value: String?) throws -> String? {
    guard let value else {
      return nil
    }
    guard !value.isEmpty, value.count <= maxAddressValueLength else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
    return value
  }

  private func validateWindowAddress(_ value: String) throws {
    if (try? LocalControlSelector.parse(value)) == .windowMain {
      return
    }
    guard case .window = try LocalControlHandle.parse(value) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private func validateWorkspaceAddress(_ value: String) throws {
    if case .workspaceActive = try? LocalControlSelector.parse(value) {
      return
    }
    if case .workspaceIndex = try? LocalControlSelector.parse(value) {
      return
    }
    guard case .workspace = try LocalControlHandle.parse(value) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private func validateTabAddress(_ value: String) throws {
    if case .tabActive = try? LocalControlSelector.parse(value) {
      return
    }
    if case .tabIndex = try? LocalControlSelector.parse(value) {
      return
    }
    guard case .tab = try LocalControlHandle.parse(value) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private func validatePaneAddress(_ value: String) throws {
    if case .paneFocused = try? LocalControlSelector.parse(value) {
      return
    }
    if case .paneLastTerminal = try? LocalControlSelector.parse(value) {
      return
    }
    if case .paneIndex = try? LocalControlSelector.parse(value) {
      return
    }
    switch try LocalControlHandle.parse(value) {
    case .pane, .slot:
      return
    default:
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private func validateOriginWorkspaceAddress(_ value: String) throws {
    guard case .workspace = try LocalControlHandle.parse(value) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private func validateOriginTabAddress(_ value: String) throws {
    guard case .tab = try LocalControlHandle.parse(value) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private func validateOriginPaneAddress(_ value: String) throws {
    guard case .pane = try LocalControlHandle.parse(value) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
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
  case contextCurrent = "context.current"
  case nvimRegister = "tool_context.nvim.register"
  case nvimUpdate = "tool_context.nvim.update"
  case nvimHeartbeat = "tool_context.nvim.heartbeat"
  case nvimUnregister = "tool_context.nvim.unregister"
  case tmuxRegister = "tool_context.tmux.register"
  case tmuxUpdate = "tool_context.tmux.update"
  case tmuxHeartbeat = "tool_context.tmux.heartbeat"
  case tmuxUnregister = "tool_context.tmux.unregister"
}

public struct LocalControlNvimRegistrationPayload: Equatable, Sendable {
  public let cwd: String?
  public let currentFile: String?
  public let buffers: [String]
  public let rpcAddress: String?
  public let capabilities: [NvimTerminalContextCapability]
  public let lastSeenAt: Date?
  public let staleAfter: TimeInterval?
}

public enum LocalControlNvimIntentPayload: Equatable, Sendable {
  case registration(LocalControlNvimRegistrationPayload)
  case update(LocalControlNvimRegistrationPayload)
  case heartbeat(LocalControlNvimFreshnessPayload)
  case unregister
}

public struct LocalControlNvimFreshnessPayload: Equatable, Sendable {
  public let lastSeenAt: Date?
  public let staleAfter: TimeInterval?
}

public struct LocalControlTmuxIdentityPayload: Equatable, Sendable {
  public let tmux: String?
  public let socketPath: String?
  public let serverPID: Int?
  public let tmuxPane: String
  public let tty: String?
  public let clientName: String?
  public let clientTTY: String?
  public let proofSource: String
  public let proofValue: String
}

public enum LocalControlTmuxIntentPayload: Equatable, Sendable {
  case registration(LocalControlTmuxIdentityPayload)
  case update(LocalControlTmuxIdentityPayload)
  case heartbeat
  case unregister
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
  public let nvimEndpointPayload: LocalControlNvimIntentPayload?
  public let tmuxEndpointPayload: LocalControlTmuxIntentPayload?

  public static func decode(from data: Data) throws -> LocalControlRequest {
    do {
      return try JSONDecoder.localControl.decode(LocalControlRequest.self, from: data)
    } catch let error as LocalControlRequestError {
      throw error
    } catch DecodingError.dataCorrupted {
      throw LocalControlRequestError(code: .invalidJSON)
    } catch DecodingError.typeMismatch {
      throw LocalControlRequestError(code: .invalidRequest)
    } catch DecodingError.valueNotFound {
      throw LocalControlRequestError(code: .invalidRequest)
    } catch DecodingError.keyNotFound {
      throw LocalControlRequestError(code: .invalidRequest)
    } catch {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }

  public static func safeRequestID(from data: Data, maxBytes: Int = 1_048_576) -> String? {
    guard data.count <= maxBytes,
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let requestID = object["request_id"] as? String
    else {
      return nil
    }
    return try? LocalControlStringBounds.validate(requestID, maxLength: 128)
  }

  public func sourcePayloadValue(named _: String) -> ActionPayload? {
    nil
  }
}

extension LocalControlRequest: Decodable {
  enum CodingKeys: String, CodingKey {
    case protocolName = "protocol"
    case schemaVersion = "schema_version"
    case requestID = "request_id"
    case source
    case address
    case intent
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    protocolName = try container.decode(String.self, forKey: .protocolName)
    schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    guard protocolName == LocalControlProtocol.name,
      schemaVersion == LocalControlProtocol.schemaVersion
    else {
      throw LocalControlRequestError(code: .unsupportedProtocol)
    }
    requestID = try LocalControlStringBounds.validate(
      container.decode(String.self, forKey: .requestID),
      maxLength: 128
    )
    do {
      source = try container.decode(LocalControlSource.self, forKey: .source)
    } catch let error as LocalControlRequestError {
      throw error
    } catch {
      throw LocalControlRequestError(
        code: .unauthorizedSource,
        diagnosticCode: "malformed_source"
      )
    }
    address = try container.decodeIfPresent(LocalControlAddress.self, forKey: .address)
    intent = try container.decode(LocalControlIntent.self, forKey: .intent)
    nvimEndpointPayload = try Self.decodeNvimEndpointPayload(
      from: container.superDecoder(forKey: .intent),
      intent: intent
    )
    tmuxEndpointPayload = try Self.decodeTmuxEndpointPayload(
      from: container.superDecoder(forKey: .intent),
      intent: intent
    )
    try Self.validateSource(source, for: intent)
  }

  private static func validateSource(
    _ source: LocalControlSource,
    for intent: LocalControlIntent
  ) throws {
    guard intent.requiresNvimSource else {
      if intent.requiresTmuxSource {
        guard source.tool == "tmux" else {
          throw LocalControlRequestError(
            code: .unsupportedSource,
            diagnosticCode: "unsupported_source_tool"
          )
        }
        guard let instanceID = source.instanceID, !instanceID.isEmpty else {
          throw LocalControlRequestError(
            code: .unauthorizedSource,
            diagnosticCode: "tmux_instance_missing"
          )
        }
      }
      return
    }
    guard source.tool == "nvim" else {
      throw LocalControlRequestError(
        code: .unsupportedSource,
        diagnosticCode: "unsupported_source_tool"
      )
    }
    guard let instanceID = source.instanceID, !instanceID.isEmpty else {
      throw LocalControlRequestError(
        code: .unauthorizedSource,
        diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
      )
    }
  }

  private static func decodeNvimEndpointPayload(
    from decoder: Decoder,
    intent: LocalControlIntent
  ) throws -> LocalControlNvimIntentPayload? {
    guard case .endpoint(let endpoint) = intent else {
      return nil
    }
    let container = try decoder.container(keyedBy: LocalControlIntent.CodingKeys.self)
    switch endpoint {
    case .nvimRegister:
      return .registration(try container.decodeNvimRegistrationPayload())
    case .nvimUpdate:
      return .update(try container.decodeNvimRegistrationPayload())
    case .nvimHeartbeat:
      return .heartbeat(try container.decodeNvimFreshnessPayload())
    case .nvimUnregister:
      try container.rejectNullPayloadIfPresent()
      _ = try container.decodeIfPresent(StrictEmptyLocalControlPayload.self, forKey: .payload)
      return .unregister
    case .appPing, .appIdentify, .appCapabilities, .contextCurrent,
      .tmuxRegister, .tmuxUpdate, .tmuxHeartbeat, .tmuxUnregister:
      return nil
    }
  }

  private static func decodeTmuxEndpointPayload(
    from decoder: Decoder,
    intent: LocalControlIntent
  ) throws -> LocalControlTmuxIntentPayload? {
    guard case .endpoint(let endpoint) = intent else {
      return nil
    }
    let container = try decoder.container(keyedBy: LocalControlIntent.CodingKeys.self)
    switch endpoint {
    case .tmuxRegister:
      return .registration(try container.decodeTmuxIdentityPayload())
    case .tmuxUpdate:
      return .update(try container.decodeTmuxIdentityPayload())
    case .tmuxHeartbeat:
      try container.rejectNullPayloadIfPresent()
      _ = try container.decodeIfPresent(StrictEmptyLocalControlPayload.self, forKey: .payload)
      return .heartbeat
    case .tmuxUnregister:
      try container.rejectNullPayloadIfPresent()
      _ = try container.decodeIfPresent(StrictEmptyLocalControlPayload.self, forKey: .payload)
      return .unregister
    case .appPing, .appIdentify, .appCapabilities, .contextCurrent,
      .nvimRegister, .nvimUpdate, .nvimHeartbeat, .nvimUnregister:
      return nil
    }
  }
}

extension LocalControlIntent: Decodable {
  enum CodingKeys: String, CodingKey {
    case kind
    case actionID = "action_id"
    case payload
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decodeIfPresent(String.self, forKey: .kind).map {
      try LocalControlStringBounds.validate($0, maxLength: Self.maxIntentKindLength)
    }
    let actionID = try container.decodeIfPresent(String.self, forKey: .actionID).map {
      try LocalControlStringBounds.validate($0, maxLength: Self.maxActionIDLength)
    }

    if let actionID {
      let actionKind: LocalControlActionIntentKind
      if let kind {
        guard let parsed = LocalControlActionIntentKind(rawValue: kind) else {
          throw LocalControlRequestError(code: .invalidRequest)
        }
        actionKind = parsed
      } else {
        actionKind = .run
      }

      let payload =
        try container.decodeIfPresent(
          [String: LocalControlActionPayloadValue].self,
          forKey: .payload
        ) ?? [:]
      self = .action(
        actionKind,
        ActionRequest(id: ActionID(actionID), payload: try payload.actionPayload())
      )
      return
    }

    guard let kind, let endpoint = LocalControlEndpointIntent(rawValue: kind) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    self = .endpoint(endpoint)
  }
}

extension LocalControlIntent {
  fileprivate var requiresNvimSource: Bool {
    switch self {
    case .endpoint(.nvimRegister),
      .endpoint(.nvimUpdate),
      .endpoint(.nvimHeartbeat),
      .endpoint(.nvimUnregister):
      return true
    case .action(_, let request):
      return request.id == "tool.nvim.open_file" || request.id == "tool.nvim.open_file_in_ibudo"
    case .endpoint:
      return false
    }
  }

  fileprivate var requiresTmuxSource: Bool {
    switch self {
    case .endpoint(.tmuxRegister),
      .endpoint(.tmuxUpdate),
      .endpoint(.tmuxHeartbeat),
      .endpoint(.tmuxUnregister):
      return true
    case .action, .endpoint:
      return false
    }
  }
}

private struct StrictEmptyLocalControlPayload: Decodable {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    guard container.allKeys.isEmpty else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }
}

private struct LocalControlNvimRegistrationPayloadDecoder: Decodable {
  let cwd: String?
  let currentFile: String?
  let buffers: [String]
  let rpcAddress: String?
  let capabilities: [NvimTerminalContextCapability]
  let lastSeenAt: Date?
  let staleAfter: TimeInterval?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case cwd
    case currentFile = "current_file"
    case buffers
    case rpcAddress = "rpc_address"
    case capabilities
    case lastSeenAt = "last_seen_at"
    case staleAfter = "stale_after"
  }

  init(from decoder: Decoder) throws {
    try Self.validateKeys(
      decoder,
      allowed: CodingKeys.allCases.map(\.stringValue)
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    cwd = Self.bound(try container.decodeIfPresent(String.self, forKey: .cwd))
    currentFile = Self.bound(try container.decodeIfPresent(String.self, forKey: .currentFile))
    buffers = TerminalContextProviderDetailLimits.bounded(
      try container.decodeIfPresent([String].self, forKey: .buffers) ?? []
    )
    rpcAddress = Self.bound(try container.decodeIfPresent(String.self, forKey: .rpcAddress))
    capabilities = TerminalContextProviderDetailLimits.bounded(
      try container.decodeIfPresent([NvimTerminalContextCapability].self, forKey: .capabilities)
        ?? []
    )
    lastSeenAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenAt)
    staleAfter = try container.decodeIfPresent(TimeInterval.self, forKey: .staleAfter)
  }

  private static func bound(_ value: String?) -> String? {
    TerminalContextProviderDetailLimits.bounded(value)
  }

  private static func validateKeys(_ decoder: Decoder, allowed: [String]) throws {
    let container = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    let allowed = Set(allowed)
    guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }
}

private struct LocalControlNvimFreshnessPayloadDecoder: Decodable {
  let lastSeenAt: Date?
  let staleAfter: TimeInterval?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case lastSeenAt = "last_seen_at"
    case staleAfter = "stale_after"
  }

  init(from decoder: Decoder) throws {
    try Self.validateKeys(
      decoder,
      allowed: CodingKeys.allCases.map(\.stringValue)
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    lastSeenAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenAt)
    staleAfter = try container.decodeIfPresent(TimeInterval.self, forKey: .staleAfter)
  }

  fileprivate init(lastSeenAt: Date?, staleAfter: TimeInterval?) {
    self.lastSeenAt = lastSeenAt
    self.staleAfter = staleAfter
  }

  private static func validateKeys(_ decoder: Decoder, allowed: [String]) throws {
    let container = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    let allowed = Set(allowed)
    guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }
}

private struct LocalControlTmuxIdentityPayloadDecoder: Decodable {
  let tmux: String?
  let socketPath: String?
  let serverPID: Int?
  let tmuxPane: String
  let tty: String?
  let clientName: String?
  let clientTTY: String?
  let proofSource: String
  let proofValue: String

  enum CodingKeys: String, CodingKey, CaseIterable {
    case tmux
    case socketPath = "socket_path"
    case serverPID = "server_pid"
    case tmuxPane = "tmux_pane"
    case tty
    case clientName = "client_name"
    case clientTTY = "client_tty"
    case paneTTY = "pane_tty"
  }

  init(from decoder: Decoder) throws {
    try Self.validateKeys(decoder, allowed: CodingKeys.allCases.map(\.stringValue))
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let hasLegacyFields = container.contains(.tmux) || container.contains(.tty)
    let hasExplicitFields =
      container.contains(.socketPath) || container.contains(.serverPID)
      || container.contains(.clientName) || container.contains(.clientTTY)
      || container.contains(.paneTTY)
    guard hasLegacyFields != hasExplicitFields else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    tmuxPane = try Self.tmuxPaneValue(container.decode(String.self, forKey: .tmuxPane))
    if hasLegacyFields {
      let tmuxValue = try Self.tmuxEnvironmentValue(container.decode(String.self, forKey: .tmux))
      let ttyValue = try Self.identityValue(container.decode(String.self, forKey: .tty))
      tmux = tmuxValue
      tty = ttyValue
      socketPath = nil
      serverPID = nil
      clientName = nil
      clientTTY = nil
      proofSource = "tty"
      proofValue = ttyValue
    } else {
      tmux = nil
      tty = nil
      socketPath = try Self.socketPathValue(container.decode(String.self, forKey: .socketPath))
      serverPID = try Self.serverPIDValue(container.decode(Int.self, forKey: .serverPID))
      clientName = try Self.identityValue(container.decode(String.self, forKey: .clientName))
      clientTTY = try Self.identityValue(container.decode(String.self, forKey: .clientTTY))
      proofSource = "pane_tty"
      proofValue = try Self.identityValue(container.decode(String.self, forKey: .paneTTY))
    }
  }

  private static func identityValue(_ value: String) throws -> String {
    let value = try LocalControlStringBounds.validate(
      value,
      maxLength: LocalControlIntent.maxPayloadStringLength
    )
    guard !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return value
  }

  private static func tmuxEnvironmentValue(_ value: String) throws -> String {
    let value = try identityValue(value)
    let socketPath = value.split(separator: ",", omittingEmptySubsequences: false).first
    guard socketPath?.hasPrefix("/") == true else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return value
  }

  private static func socketPathValue(_ value: String) throws -> String {
    let value = try identityValue(value)
    guard value.hasPrefix("/") else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return value
  }

  private static func serverPIDValue(_ value: Int) throws -> Int {
    guard value > 0 else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return value
  }

  private static func tmuxPaneValue(_ value: String) throws -> String {
    let value = try identityValue(value)
    let suffix = value.dropFirst()
    guard value.first == "%",
      !suffix.isEmpty,
      suffix.allSatisfy({ $0.isASCII && $0.isNumber })
    else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return value
  }

  private static func validateKeys(_ decoder: Decoder, allowed: [String]) throws {
    let container = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    let allowed = Set(allowed)
    guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }
}

extension KeyedDecodingContainer where Key == LocalControlIntent.CodingKeys {
  fileprivate func decodeNvimRegistrationPayload() throws -> LocalControlNvimRegistrationPayload {
    try rejectNullPayloadIfPresent()
    let decoded =
      try decodeIfPresent(LocalControlNvimRegistrationPayloadDecoder.self, forKey: .payload)
      ?? LocalControlNvimRegistrationPayloadDecoder.empty
    return LocalControlNvimRegistrationPayload(
      cwd: decoded.cwd,
      currentFile: decoded.currentFile,
      buffers: decoded.buffers,
      rpcAddress: decoded.rpcAddress,
      capabilities: decoded.capabilities,
      lastSeenAt: decoded.lastSeenAt,
      staleAfter: decoded.staleAfter
    )
  }

  fileprivate func decodeNvimFreshnessPayload() throws -> LocalControlNvimFreshnessPayload {
    try rejectNullPayloadIfPresent()
    let decoded =
      try decodeIfPresent(LocalControlNvimFreshnessPayloadDecoder.self, forKey: .payload)
      ?? LocalControlNvimFreshnessPayloadDecoder(lastSeenAt: nil, staleAfter: nil)
    return LocalControlNvimFreshnessPayload(
      lastSeenAt: decoded.lastSeenAt,
      staleAfter: decoded.staleAfter
    )
  }

  fileprivate func decodeTmuxIdentityPayload() throws -> LocalControlTmuxIdentityPayload {
    try rejectNullPayloadIfPresent()
    let decoded = try decode(LocalControlTmuxIdentityPayloadDecoder.self, forKey: .payload)
    return LocalControlTmuxIdentityPayload(
      tmux: decoded.tmux,
      socketPath: decoded.socketPath,
      serverPID: decoded.serverPID,
      tmuxPane: decoded.tmuxPane,
      tty: decoded.tty,
      clientName: decoded.clientName,
      clientTTY: decoded.clientTTY,
      proofSource: decoded.proofSource,
      proofValue: decoded.proofValue
    )
  }

  fileprivate func rejectNullPayloadIfPresent() throws {
    guard contains(.payload), try decodeNil(forKey: .payload) else {
      return
    }
    throw LocalControlRequestError(code: .invalidRequest)
  }
}

extension LocalControlNvimRegistrationPayloadDecoder {
  fileprivate static let empty = LocalControlNvimRegistrationPayloadDecoder(
    cwd: nil,
    currentFile: nil,
    buffers: [],
    rpcAddress: nil,
    capabilities: [],
    lastSeenAt: nil,
    staleAfter: nil
  )

  private init(
    cwd: String?,
    currentFile: String?,
    buffers: [String],
    rpcAddress: String?,
    capabilities: [NvimTerminalContextCapability],
    lastSeenAt: Date?,
    staleAfter: TimeInterval?
  ) {
    self.cwd = cwd
    self.currentFile = currentFile
    self.buffers = buffers
    self.rpcAddress = rpcAddress
    self.capabilities = capabilities
    self.lastSeenAt = lastSeenAt
    self.staleAfter = staleAfter
  }
}

private struct LocalControlAnyCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int?

  init?(stringValue: String) {
    self.stringValue = stringValue
    intValue = nil
  }

  init?(intValue: Int) {
    stringValue = "\(intValue)"
    self.intValue = intValue
  }
}

private enum LocalControlActionPayloadValue: Decodable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(
        try LocalControlStringBounds.validate(
          value,
          maxLength: LocalControlIntent.maxPayloadStringLength,
          allowEmpty: true
        )
      )
    } else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }

  func actionPayloadValue() -> ActionPayload {
    switch self {
    case .string(let value):
      return .string(value)
    case .number(let value):
      return .number(value)
    case .bool(let value):
      return .bool(value)
    case .null:
      return .null
    }
  }
}

extension Dictionary where Key == String, Value == LocalControlActionPayloadValue {
  fileprivate func actionPayload() throws -> [String: ActionPayload] {
    try reduce(into: [:]) { payload, element in
      let key = try LocalControlStringBounds.validate(
        element.key,
        maxLength: LocalControlIntent.maxPayloadKeyLength
      )
      payload[key] = element.value.actionPayloadValue()
    }
  }
}

public struct LocalControlResponse: Codable, Equatable, Sendable {
  public let ok: Bool
  public let schemaVersion: Int
  public let requestID: String?
  public let data: [String: LocalControlJSONValue]?
  public let target: [String: String]?
  public let error: LocalControlErrorDetail?

  public var body: [String: LocalControlJSONValue]? {
    data
  }

  enum CodingKeys: String, CodingKey {
    case ok
    case schemaVersion = "schema_version"
    case requestID = "request_id"
    case data
    case target
    case error
  }

  public static func success(
    requestID: String?,
    data: [String: LocalControlJSONValue] = [:],
    target: [String: String] = [:]
  ) -> LocalControlResponse {
    LocalControlResponse(
      ok: true,
      schemaVersion: LocalControlProtocol.schemaVersion,
      requestID: requestID,
      data: data,
      target: target.isEmpty ? nil : target,
      error: nil
    )
  }

  public static func success(
    requestID: String?,
    body: [String: LocalControlJSONValue]
  ) -> LocalControlResponse {
    success(requestID: requestID, data: body)
  }

  public static func failure(
    requestID: String?,
    code: LocalControlErrorCode,
    diagnosticCode: String? = nil,
    detail: String? = nil
  ) -> LocalControlResponse {
    LocalControlResponse(
      ok: false,
      schemaVersion: LocalControlProtocol.schemaVersion,
      requestID: requestID,
      data: nil,
      target: nil,
      error: LocalControlErrorDetail(
        code: code,
        diagnosticCode: diagnosticCode,
        detail: detail
      )
    )
  }

  public func encoded() -> Data {
    (try? JSONEncoder.localControl.encode(self))
      ?? Self.encodingFailureFallback(requestID: requestID)
  }

  private static func encodingFailureFallback(requestID: String?) -> Data {
    let fallback = LocalControlResponse.failure(requestID: requestID, code: .internalError)
    if let data = try? JSONEncoder.localControl.encode(fallback) {
      return data
    }

    let requestIDField =
      requestID.map { #","request_id":"\#($0.replacingOccurrences(of: "\"", with: "\\\""))""# }
      ?? ""
    return Data(
      #"{"error":{"code":"internal_error","message":"The local control endpoint failed unexpectedly."},"ok":false\#(requestIDField),"schema_version":1}"#
        .utf8
    )
  }
}

extension JSONEncoder {
  public static var localControl: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }
}

extension JSONDecoder {
  public static var localControl: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}

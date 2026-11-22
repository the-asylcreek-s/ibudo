import Foundation
import IbudoCore

extension LocalControlRequest {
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
    let options = try container.nestedContainer(
      keyedBy: LocalControlIntent.CodingKeys.self, forKey: .intent)
    switch intent {
    case .action(.run, _):
      if options.contains(.confirmationToken) {
        guard let rawToken = try? options.decode(String.self, forKey: .confirmationToken),
          let token = UUID(uuidString: rawToken)
        else {
          throw LocalControlRequestError(
            code: .invalidConfirmation, diagnosticCode: "confirmation_token_malformed")
        }
        confirmationToken = token
      } else {
        confirmationToken = nil
      }
      runInBackground = try options.decodeIfPresent(Bool.self, forKey: .background) ?? false
      operationID = nil
    case .endpoint(.operationStatus):
      confirmationToken = nil
      runInBackground = false
      guard let id = UUID(uuidString: try options.decode(String.self, forKey: .operationID)) else {
        throw LocalControlRequestError(
          code: .invalidRequest, diagnosticCode: "operation_id_malformed")
      }
      operationID = id
    default:
      confirmationToken = nil
      runInBackground = false
      operationID = nil
    }
    if case .endpoint(let read) = intent, [.sshImportPreview, .transferStatus, .settingsGet].contains(read) {
      let fields = options
      try fields.rejectNullPayloadIfPresent()
      let values = try fields.decodeIfPresent(
        [String: LocalControlActionPayloadValue].self, forKey: .payload) ?? [:]
      endpointPayload = try values.actionPayload(actionID: read.rawValue)
    } else {
      endpointPayload = [:]
    }
    nvimEndpointPayload = try Self.decodeNvimEndpointPayload(
      from: container.superDecoder(forKey: .intent),
      intent: intent
    )
    tmuxEndpointPayload = try Self.decodeTmuxEndpointPayload(
      from: container.superDecoder(forKey: .intent),
      intent: intent
    )
    readPayload = try LocalControlReadPayload.decode(
      from: container.superDecoder(forKey: .intent), intent: intent, address: address)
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
      let decoded =
        try container.decodeIfPresent(LocalControlNvimSurfacePayloadDecoder.self, forKey: .payload)
        ?? .empty
      return .unregister(decoded.tmuxIdentity?.payload)
    case .appPing, .appIdentify, .appCapabilities, .actionsList,
      .contextCurrent, .composerDraftGet, .layoutGet, .sshProfilesList,
      .operationStatus, .gitStatus, .searchQuery, .sshImportPreview, .transferStatus, .settingsGet,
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
    case .appPing, .appIdentify, .appCapabilities, .actionsList,
      .contextCurrent, .composerDraftGet, .layoutGet, .sshProfilesList,
      .operationStatus, .gitStatus, .searchQuery, .sshImportPreview, .transferStatus, .settingsGet,
      .nvimRegister, .nvimUpdate, .nvimHeartbeat, .nvimUnregister:
      return nil
    }
  }
}

extension LocalControlIntent: Decodable {
  enum CodingKeys: String, CodingKey {
    case kind
    case actionID = "action_id"
    case confirmationToken = "confirmation_token"
    case background
    case operationID = "operation_id"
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
        ActionRequest(id: ActionID(actionID), payload: try payload.actionPayload(actionID: actionID))
      )
      return
    }

    guard let kind, let endpoint = LocalControlEndpointIntent(rawValue: kind) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    if endpoint == .layoutGet || endpoint == .sshProfilesList {
      try container.rejectNullPayloadIfPresent()
      _ = try container.decodeIfPresent(StrictEmptyLocalControlPayload.self, forKey: .payload)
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
        || request.id == "tool.nvim.add_comment"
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
  let tmuxIdentity: LocalControlTmuxIdentityPayloadDecoder?
  let recovery: LocalControlRecoveryTracePayload?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case cwd
    case currentFile = "current_file"
    case buffers
    case rpcAddress = "rpc_address"
    case capabilities
    case lastSeenAt = "last_seen_at"
    case staleAfter = "stale_after"
    case tmuxIdentity = "tmux_identity"
    case recovery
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
    tmuxIdentity = try container.decodeNvimTmuxIdentityIfPresent(forKey: .tmuxIdentity)
    recovery = try container.decodeIfPresent(
      LocalControlRecoveryTracePayload.self, forKey: .recovery)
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
  let tmuxIdentity: LocalControlTmuxIdentityPayloadDecoder?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case lastSeenAt = "last_seen_at"
    case staleAfter = "stale_after"
    case tmuxIdentity = "tmux_identity"
  }

  init(from decoder: Decoder) throws {
    try Self.validateKeys(
      decoder,
      allowed: CodingKeys.allCases.map(\.stringValue)
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    lastSeenAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenAt)
    staleAfter = try container.decodeIfPresent(TimeInterval.self, forKey: .staleAfter)
    tmuxIdentity = try container.decodeNvimTmuxIdentityIfPresent(forKey: .tmuxIdentity)
  }

  fileprivate init(
    lastSeenAt: Date?,
    staleAfter: TimeInterval?,
    tmuxIdentity: LocalControlTmuxIdentityPayloadDecoder?
  ) {
    self.lastSeenAt = lastSeenAt
    self.staleAfter = staleAfter
    self.tmuxIdentity = tmuxIdentity
  }

  private static func validateKeys(_ decoder: Decoder, allowed: [String]) throws {
    let container = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    let allowed = Set(allowed)
    guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }
}

private struct LocalControlNvimSurfacePayloadDecoder: Decodable {
  let tmuxIdentity: LocalControlTmuxIdentityPayloadDecoder?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case tmuxIdentity = "tmux_identity"
  }

  init(from decoder: Decoder) throws {
    let anyContainer = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    let allowed = Set(CodingKeys.allCases.map(\.stringValue))
    guard anyContainer.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    tmuxIdentity = try container.decodeNvimTmuxIdentityIfPresent(forKey: .tmuxIdentity)
  }

  fileprivate static let empty = LocalControlNvimSurfacePayloadDecoder(tmuxIdentity: nil)

  private init(tmuxIdentity: LocalControlTmuxIdentityPayloadDecoder?) {
    self.tmuxIdentity = tmuxIdentity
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
  let recovery: LocalControlRecoveryTracePayload?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case tmux
    case socketPath = "socket_path"
    case serverPID = "server_pid"
    case tmuxPane = "tmux_pane"
    case tty
    case clientName = "client_name"
    case clientTTY = "client_tty"
    case paneTTY = "pane_tty"
    case recovery
  }

  init(from decoder: Decoder) throws {
    try Self.validateKeys(decoder, allowed: CodingKeys.allCases.map(\.stringValue))
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let hasLegacyFields = container.contains(.tmux) || container.contains(.tty)
    let hasExplicitFields =
      container.contains(.socketPath) || container.contains(.serverPID)
      || container.contains(.clientName) || container.contains(.clientTTY)
      || container.contains(.paneTTY)
    recovery = try container.decodeIfPresent(
      LocalControlRecoveryTracePayload.self, forKey: .recovery)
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
    let fields = value.split(separator: ",", omittingEmptySubsequences: false)
    guard fields.first?.hasPrefix("/") == true,
      fields.count > 1,
      let serverPID = Int(fields[1]),
      serverPID > 0
    else {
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

extension LocalControlRecoveryTracePayload: Decodable {
  enum CodingKeys: String, CodingKey, CaseIterable {
    case reason
    case attempt
    case bindingEpoch = "binding_epoch"
    case wasSuspended = "was_suspended"
  }

  public init(from decoder: Decoder) throws {
    let anyContainer = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    let allowed = Set(CodingKeys.allCases.map(\.stringValue))
    guard anyContainer.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let reasonValue = try container.decode(String.self, forKey: .reason)
    guard let reason = LocalControlRecoveryReasonCode(rawValue: reasonValue) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    let attempt = try container.decode(Int.self, forKey: .attempt)
    guard (1...100).contains(attempt) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    let bindingEpoch = try container.decodeIfPresent(String.self, forKey: .bindingEpoch)
    if let bindingEpoch {
      guard bindingEpoch.count == 64,
        bindingEpoch.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains(String($0))) })
      else {
        throw LocalControlRequestError(code: .invalidRequest)
      }
    }
    self.reason = reason
    self.attempt = attempt
    self.bindingEpoch = bindingEpoch
    wasSuspended = try container.decodeIfPresent(Bool.self, forKey: .wasSuspended) ?? false
  }
}

extension LocalControlTmuxIdentityPayloadDecoder {
  fileprivate var payload: LocalControlTmuxIdentityPayload {
    LocalControlTmuxIdentityPayload(
      tmux: tmux,
      socketPath: socketPath,
      serverPID: serverPID,
      tmuxPane: tmuxPane,
      tty: tty,
      clientName: clientName,
      clientTTY: clientTTY,
      proofSource: proofSource,
      proofValue: proofValue,
      recovery: recovery
    )
  }
}

extension KeyedDecodingContainer {
  fileprivate func decodeNvimTmuxIdentityIfPresent(
    forKey key: Key
  ) throws -> LocalControlTmuxIdentityPayloadDecoder? {
    guard contains(key) else {
      return nil
    }
    guard try !decodeNil(forKey: key) else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    let identity = try decode(LocalControlTmuxIdentityPayloadDecoder.self, forKey: key)
    guard identity.recovery == nil else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return identity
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
      staleAfter: decoded.staleAfter,
      tmuxIdentity: decoded.tmuxIdentity?.payload,
      recovery: decoded.recovery
    )
  }

  fileprivate func decodeNvimFreshnessPayload() throws -> LocalControlNvimFreshnessPayload {
    try rejectNullPayloadIfPresent()
    let decoded =
      try decodeIfPresent(LocalControlNvimFreshnessPayloadDecoder.self, forKey: .payload)
      ?? LocalControlNvimFreshnessPayloadDecoder(
        lastSeenAt: nil,
        staleAfter: nil,
        tmuxIdentity: nil
      )
    return LocalControlNvimFreshnessPayload(
      lastSeenAt: decoded.lastSeenAt,
      staleAfter: decoded.staleAfter,
      tmuxIdentity: decoded.tmuxIdentity?.payload
    )
  }

  fileprivate func decodeTmuxIdentityPayload() throws -> LocalControlTmuxIdentityPayload {
    try rejectNullPayloadIfPresent()
    let decoded = try decode(LocalControlTmuxIdentityPayloadDecoder.self, forKey: .payload)
    return decoded.payload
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
    staleAfter: nil,
    tmuxIdentity: nil,
    recovery: nil
  )

  private init(
    cwd: String?,
    currentFile: String?,
    buffers: [String],
    rpcAddress: String?,
    capabilities: [NvimTerminalContextCapability],
    lastSeenAt: Date?,
    staleAfter: TimeInterval?,
    tmuxIdentity: LocalControlTmuxIdentityPayloadDecoder?,
    recovery: LocalControlRecoveryTracePayload?
  ) {
    self.cwd = cwd
    self.currentFile = currentFile
    self.buffers = buffers
    self.rpcAddress = rpcAddress
    self.capabilities = capabilities
    self.lastSeenAt = lastSeenAt
    self.staleAfter = staleAfter
    self.tmuxIdentity = tmuxIdentity
    self.recovery = recovery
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
  case strings([String])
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
          maxLength: NvimAddCommentRequest.selectedTextUTF8ByteLimit,
          allowEmpty: true
        )
      )
    } else if let paths = try? container.decode([String].self) {
      self = .strings(paths)
    } else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }

  func actionPayloadValue(actionID: String, key: String) throws -> ActionPayload {
    switch self {
    case .string(let value):
      return .string(value)
    case .strings(let paths):
      guard ["transfer.start", "transfer.start_replace"].contains(actionID), key == "source_paths",
        (1...64).contains(paths.count)
      else { throw LocalControlRequestError(code: .invalidRequest) }
      for path in paths {
        _ = try LocalControlStringBounds.validate(
          path, maxLength: LocalControlIntent.maxPayloadStringLength)
      }
      // Action requests and keymap bindings carry scalar payload values.
      return .string(String(decoding: try JSONEncoder().encode(paths), as: UTF8.self))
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
  fileprivate func actionPayload(actionID: String) throws -> [String: ActionPayload] {
    try reduce(into: [:]) { payload, element in
      let key = try LocalControlStringBounds.validate(
        element.key,
        maxLength: LocalControlIntent.maxPayloadKeyLength
      )
      if case .string(let value) = element.value {
        let limit: Int
        if actionID == "tool.nvim.add_comment", key == "selected_text" {
          limit = NvimAddCommentRequest.selectedTextUTF8ByteLimit
        } else if actionID == "tool.nvim.add_comment", key == "comment_text" {
          limit = NvimAddCommentRequest.commentTextUTF8ByteLimit
        } else {
          limit = LocalControlIntent.maxPayloadStringLength
        }
        _ = try LocalControlStringBounds.validate(value, maxLength: limit, allowEmpty: true)
      }
      payload[key] = try element.value.actionPayloadValue(actionID: actionID, key: key)
    }
  }
}

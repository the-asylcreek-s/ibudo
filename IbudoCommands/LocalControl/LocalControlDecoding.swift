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
    readPayload = try LocalControlReadPayload.decode(
      from: container.superDecoder(forKey: .intent), intent: intent, address: address)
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

private struct StrictEmptyLocalControlPayload: Decodable {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: LocalControlAnyCodingKey.self)
    guard container.allKeys.isEmpty else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
  }
}

extension KeyedDecodingContainer where Key == LocalControlIntent.CodingKeys {
  fileprivate func rejectNullPayloadIfPresent() throws {
    guard contains(.payload), try decodeNil(forKey: .payload) else {
      return
    }
    throw LocalControlRequestError(code: .invalidRequest)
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
          maxLength: LocalControlIntent.maxPayloadStringLength,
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
        _ = try LocalControlStringBounds.validate(
          value, maxLength: LocalControlIntent.maxPayloadStringLength, allowEmpty: true)
      }
      payload[key] = try element.value.actionPayloadValue(actionID: actionID, key: key)
    }
  }
}

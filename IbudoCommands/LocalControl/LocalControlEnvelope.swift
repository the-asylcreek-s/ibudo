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

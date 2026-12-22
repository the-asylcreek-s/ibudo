import Foundation
import IbudoCore

public enum LocalControlErrorCode: String, Codable, Equatable, Sendable {
  case invalidJSON = "invalid_json"
  case invalidRequest = "invalid_request"
  case invalidSelector = "invalid_selector"
  case unsupportedProtocol = "unsupported_protocol"
  case unauthorizedSource = "unauthorized_source"
  case unsupportedSource = "unsupported_source"
  case appUnavailable = "app_unavailable"
  case controlUnavailable = "control_unavailable"
  case staleRequest = "stale_request"
  case targetNotFound = "target_not_found"
  case ambiguousTarget = "ambiguous_target"
  case staleTarget = "stale_target"
  case unknownAction = "unknown_action"
  case invalidPayload = "invalid_payload"
  case actionUnavailable = "action_unavailable"
  case confirmationRequired = "confirmation_required"
  case invalidConfirmation = "invalid_confirmation"
  case approvalDenied = "approval_denied"
  case approvalExpired = "approval_expired"
  case approvalMismatch = "approval_mismatch"
  case operationNotFound = "operation_not_found"
  case responseTooLarge = "response_too_large"
  case timeout
  case internalError = "internal_error"

  public var message: String {
    switch self {
    case .invalidJSON:
      return "The request body is not valid JSON."
    case .invalidRequest:
      return "The request envelope is malformed."
    case .invalidSelector:
      return "The request contains an invalid handle or selector."
    case .unsupportedProtocol:
      return "The control protocol or schema version is unsupported."
    case .unauthorizedSource:
      return "The request source is not authorized."
    case .unsupportedSource:
      return "The request source is unsupported."
    case .appUnavailable:
      return "No compatible ibùdó app endpoint is available."
    case .controlUnavailable:
      return "The ibùdó local control endpoint is unavailable."
    case .staleRequest:
      return "The request context is stale."
    case .targetNotFound:
      return "The requested target was not found."
    case .ambiguousTarget:
      return "The requested selector is ambiguous."
    case .staleTarget:
      return "The requested target is stale."
    case .unknownAction:
      return "The requested action is unknown."
    case .invalidPayload:
      return "The action payload is invalid."
    case .actionUnavailable:
      return "The requested action is unavailable."
    case .confirmationRequired:
      return "The requested action requires confirmation."
    case .invalidConfirmation:
      return "The confirmation token is invalid."
    case .approvalDenied:
      return "The transfer approval was denied."
    case .approvalExpired:
      return "The transfer approval expired."
    case .approvalMismatch:
      return "The transfer no longer matches the approval request."
    case .operationNotFound:
      return "The operation is unknown or has been evicted."
    case .responseTooLarge:
      return "The control response exceeds the socket size limit."
    case .timeout:
      return "The control request timed out."
    case .internalError:
      return "The local control endpoint failed unexpectedly."
    }
  }
}

public struct LocalControlRequestError: Error, Equatable, Sendable {
  public let code: LocalControlErrorCode
  public let diagnosticCode: String?
  public let detail: String?

  public init(
    code: LocalControlErrorCode,
    diagnosticCode: String? = nil,
    detail: String? = nil
  ) {
    self.code = code
    self.diagnosticCode = diagnosticCode
    self.detail = LocalControlErrorDetail.bound(detail)
  }
}

public struct LocalControlErrorDetail: Codable, Equatable, Sendable {
  public static let maxDetailLength = 256

  public let code: LocalControlErrorCode
  public let message: String
  public let diagnosticCode: String?
  public let detail: String?

  public init(
    code: LocalControlErrorCode,
    message: String? = nil,
    diagnosticCode: String? = nil,
    detail: String? = nil
  ) {
    self.code = code
    self.message = message ?? code.message
    self.diagnosticCode = LocalControlStringBounds.bound(diagnosticCode, maxLength: 96)
    self.detail = Self.bound(detail)
  }

  public static func bound(_ detail: String?) -> String? {
    LocalControlStringBounds.bound(detail, maxLength: maxDetailLength)
  }

  enum CodingKeys: String, CodingKey {
    case code
    case message
    case diagnosticCode = "diagnostic_code"
    case detail
  }
}

extension LocalControlResponse {
  public static func localControlDispatchResponse(
    requestID: String?,
    result: ActionDispatchResult,
    canonicalTargetHandles: [String: String] = [:],
    createdHandles: [String: String] = [:]
  ) -> LocalControlResponse {
    switch result {
    case .succeeded(let receipt):
      var data = actionSuccessBody(receipt: receipt)
      if !createdHandles.isEmpty {
        data["created_handles"] = .object(createdHandles.mapValues(LocalControlJSONValue.string))
      }
      return .success(
        requestID: requestID,
        data: data,
        target: canonicalTargetHandles
      )
    case .unavailable(let unavailable):
      return .failure(
        requestID: requestID,
        code: .actionUnavailable,
        diagnosticCode: unavailable.diagnosticCode,
        detail: unavailable.reason
      )
    case .requiresConfirmation:
      return .failure(
        requestID: requestID,
        code: .confirmationRequired,
        diagnosticCode: "confirmation_required"
      )
    case .failed(let failure):
      return .failure(
        requestID: requestID,
        code: controlCode(for: failure),
        diagnosticCode: failure.diagnostic.diagnosticCode,
        detail: failure.message
      )
    }
  }

  public static func localControlAvailabilityResponse(
    requestID: String?,
    actionID: ActionID,
    availability: ActionAvailability
  ) -> LocalControlResponse {
    switch availability {
    case .available:
      return .success(
        requestID: requestID,
        data: [
          "action_id": .string(actionID.rawValue),
          "available": .bool(true),
        ]
      )
    case .unavailable(let unavailable), .hidden(let unavailable):
      return .failure(
        requestID: requestID,
        code: .actionUnavailable,
        diagnosticCode: unavailable.diagnosticCode,
        detail: unavailable.reason
      )
    }
  }

  private static func actionSuccessBody(
    receipt: ActionDispatchReceipt
  ) -> [String: LocalControlJSONValue] {
    receipt.details.merging(
      ["receipt": .object(["action_id": .string(receipt.actionID.rawValue)])]
    ) { _, canonical in canonical }
  }

  private static func controlCode(for failure: ActionDispatchFailure) -> LocalControlErrorCode {
    switch failure.diagnostic.diagnosticCode {
    case "unknown_action":
      .unknownAction
    case "invalid_payload", "invalid_nvim_open_mode", "invalid_nvim_path",
      "invalid_nvim_pane_id",
      NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue:
      .invalidPayload
    case NvimTerminalContextDiagnosticCode.instanceMissing.rawValue,
      NvimTerminalContextDiagnosticCode.instanceStale.rawValue,
      NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue,
      NvimTerminalContextDiagnosticCode.rpcRejected.rawValue:
      .actionUnavailable
    case "nvim_rpc_timeout":
      .timeout
    default:
      .internalError
    }
  }
}

public enum LocalControlJSONValue: Codable, Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
  case object([String: LocalControlJSONValue])
  case array([LocalControlJSONValue])

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([String: LocalControlJSONValue].self) {
      self = .object(value)
    } else if let value = try? container.decode([LocalControlJSONValue].self) {
      self = .array(value)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "Unsupported JSON value"
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .string(let value):
      try container.encode(value)
    case .number(let value):
      try container.encode(value)
    case .bool(let value):
      try container.encode(value)
    case .null:
      try container.encodeNil()
    case .object(let value):
      try container.encode(value)
    case .array(let value):
      try container.encode(value)
    }
  }
}

public enum LocalControlStringBounds {
  public static func bound(_ value: String?, maxLength: Int) -> String? {
    guard let value else {
      return nil
    }
    return value.count > maxLength ? String(value.prefix(maxLength)) : value
  }

  public static func validate(
    _ value: String,
    maxLength: Int,
    allowEmpty: Bool = false
  ) throws -> String {
    guard allowEmpty || !value.isEmpty else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    guard value.count <= maxLength else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return value
  }
}

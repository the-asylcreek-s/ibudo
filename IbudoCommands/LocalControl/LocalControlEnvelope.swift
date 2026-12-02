import Foundation

public struct LocalControlResponse: Codable, Equatable, Sendable {
  public let ok: Bool
  public let schemaVersion: Int
  public let requestID: String?
  public let data: [String: LocalControlJSONValue]?
  public let target: [String: String]?
  public let error: LocalControlErrorDetail?
  /// Installation ID of the server whose workspaces answered. It scopes pane handles,
  /// which are only unique within one server.
  public private(set) var serverID: String? = nil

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
    case serverID = "server_id"
  }

  public func answered(by serverID: String?) -> LocalControlResponse {
    var response = self
    response.serverID = serverID
    return response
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

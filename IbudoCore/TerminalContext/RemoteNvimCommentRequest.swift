import Foundation

public struct RemoteNvimCommentRequest: Codable, Sendable {
  public let method: String
  public let address: RemoteToolContextAddress
  public let registrationID: String
  public let registrationGeneration: UInt64
  public let capabilityID: String
  public let sequence: UInt64
  public let comment: Source

  public struct Source: Codable, Sendable {
    public let commentID: String
    public let path: String
    public let startLine: Int
    public let endLine: Int
    public let selectedText: String
    public let commentText: String

    private enum CodingKeys: String, CodingKey {
      case path
      case commentID = "comment_id"
      case startLine = "start_line"
      case endLine = "end_line"
      case selectedText = "selected_text"
      case commentText = "comment_text"
    }

    public var actionPayload: [String: ActionPayload] {
      [
        "comment_id": .string(commentID), "path": .string(path),
        "start_line": .number(Double(startLine)), "end_line": .number(Double(endLine)),
        "selected_text": .string(selectedText), "comment_text": .string(commentText),
      ]
    }
  }

  public static func decode(_ data: Data) throws -> Self {
    guard data.count <= 512 * 1024,
      try !RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(data),
      let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      Set(object.keys).subtracting(["cwd"]) == [
        "method", "address", "registrationID", "registrationGeneration",
        "capabilityID", "sequence", "comment",
      ],
      object["cwd"] == nil || object["cwd"] is String,
      let source = object["comment"] as? [String: Any],
      Set(source.keys) == [
        "comment_id", "path", "start_line", "end_line", "selected_text", "comment_text",
      ]
    else { throw RemoteToolBridgeError.rejected }
    let result = try JSONDecoder().decode(Self.self, from: data)
    guard result.method == "tool.nvim.comment", result.address.toolKind == .nvim,
      result.sequence > 0
    else { throw RemoteToolBridgeError.rejected }
    return result
  }

  public func matches(_ registration: RemoteToolRegistration) -> Bool {
    registration.address == address && registration.registrationID == registrationID
      && registration.registrationGeneration == registrationGeneration
      && registration.capabilityID == capabilityID
  }
}

public enum RemoteNvimCommentResult: Sendable, Equatable {
  case accepted
  case rejected(String)
}

public typealias RemoteNvimCommentHandler =
  @Sendable (RemoteNvimCommentRequest) async -> RemoteNvimCommentResult

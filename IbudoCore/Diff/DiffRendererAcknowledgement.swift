public struct DiffRendererAcknowledgement: Sendable, Codable, Equatable {
  public let protocolVersion: DiffRequestProtocolVersion
  public let requestID: String
  public let paneID: String
  public let documentID: String
  public let generation: Int
  public let sequence: Int

  public init(
    protocolVersion: DiffRequestProtocolVersion,
    requestID: String,
    paneID: String,
    documentID: String,
    generation: Int,
    sequence: Int
  ) {
    self.protocolVersion = protocolVersion
    self.requestID = requestID
    self.paneID = paneID
    self.documentID = documentID
    self.generation = generation
    self.sequence = sequence
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case protocolVersion
    case requestID
    case paneID
    case documentID
    case generation
    case sequence
  }

  public init(from decoder: Decoder) throws {
    try DiffBridgeStrictCoding.rejectUnknownKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue))
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    protocolVersion = try container.decode(
      DiffRequestProtocolVersion.self, forKey: .protocolVersion)
    requestID = try container.decode(String.self, forKey: .requestID)
    paneID = try container.decode(String.self, forKey: .paneID)
    documentID = try container.decode(String.self, forKey: .documentID)
    generation = try container.decode(Int.self, forKey: .generation)
    sequence = try container.decode(Int.self, forKey: .sequence)
  }
}

enum DiffBridgePayloadCodingError: Error {
  case unknownField
  case invalidPayload
}

private struct DiffBridgeDynamicCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int? = nil

  init?(stringValue: String) {
    self.stringValue = stringValue
  }

  init?(intValue: Int) {
    return nil
  }
}

enum DiffBridgeStrictCoding {
  static func rejectUnknownKeys(from decoder: Decoder, allowed: Set<String>) throws {
    let container = try decoder.container(keyedBy: DiffBridgeDynamicCodingKey.self)
    guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw DiffBridgePayloadCodingError.unknownField
    }
  }
}

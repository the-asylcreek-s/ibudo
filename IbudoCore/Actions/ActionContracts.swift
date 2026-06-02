public struct ActionID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    rawValue = value
  }
}

public struct ActionRequest: Equatable, Sendable {
  public let id: ActionID
  public let payload: [String: String]

  public init(id: ActionID, payload: [String: String] = [:]) {
    self.id = id
    self.payload = payload
  }
}

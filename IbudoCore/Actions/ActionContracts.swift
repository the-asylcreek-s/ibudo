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

public enum ActionPayload: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
}

public struct ActionRequest: Equatable, Sendable {
  public let id: ActionID
  public let payload: [String: ActionPayload]

  public init(id: ActionID, payload: [String: ActionPayload] = [:]) {
    self.id = id
    self.payload = payload
  }
}

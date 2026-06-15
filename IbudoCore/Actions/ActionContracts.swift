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

public typealias ActionConfirmationID = String

public struct ActionConfirmationPrompt: Equatable, Sendable {
  public let id: ActionConfirmationID
  public let title: String
  public let message: String
  public let destructive: Bool

  public init(
    id: ActionConfirmationID = "",
    title: String,
    message: String,
    destructive: Bool
  ) {
    self.id = id
    self.title = title
    self.message = message
    self.destructive = destructive
  }
}

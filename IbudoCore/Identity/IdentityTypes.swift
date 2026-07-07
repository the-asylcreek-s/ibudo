import Foundation

public struct WorkspaceID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral, Codable
{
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

public struct WorkspaceTabID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral,
  Codable
{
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

public struct PaneSlotID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral, Codable
{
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

public struct PaneContentID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral,
  Codable
{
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

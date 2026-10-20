/// A foreground color range in the UTF-16 coordinates of an immutable source snapshot.
public struct NativeSyntaxToken: Sendable, Equatable, Codable {
  public let offset: Int
  public let length: Int
  public let color: String

  public init(offset: Int, length: Int, color: String) {
    self.offset = offset
    self.length = length
    self.color = color
  }
}

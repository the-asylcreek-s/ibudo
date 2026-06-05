import Foundation

public struct RuntimeTraceIDGenerator: Sendable {
  public init() {}

  public func makeTraceID() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  public func makeSpanID() -> String {
    String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
  }
}

import Foundation

public struct SensitiveDataRedaction: Sendable {
  public let replacement: String

  public init(replacement: String = "[redacted]") {
    self.replacement = replacement
  }

  public func isSensitiveKey(_ key: String) -> Bool {
    let normalized = Self.normalize(key)
    return Self.secretKeyFragments.contains { normalized.contains($0) }
  }

  public func sanitizeAuthorizationSubstrings(_ string: String) -> String {
    var sanitized = sanitizeAuthorizationHeader(string)
    sanitized = sanitizeAuthorizationToken(sanitized)
    return sanitized
  }

  public func sanitize(_ string: String, maxLength: Int? = nil) -> String {
    let redacted = sanitizeAuthorizationSubstrings(string)
    guard let maxLength else { return redacted }
    return truncate(redacted, to: maxLength)
  }

  public static func normalize(_ key: String) -> String {
    return key.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" && $0 != "." }
  }

  private func sanitizeAuthorizationHeader(_ string: String) -> String {
    guard let regex = Self.authorizationHeaderRegex else { return string }
    let range = NSRange(string.startIndex..., in: string)
    return regex.stringByReplacingMatches(
      in: string,
      options: [],
      range: range,
      withTemplate: "$1\(replacement)"
    )
  }

  private func sanitizeAuthorizationToken(_ string: String) -> String {
    let range = NSRange(string.startIndex..., in: string)
    if let fullValueRedactionRegex = Self.fullAuthorizationValueRegex,
      fullValueRedactionRegex.firstMatch(in: string, options: [], range: range) != nil
    {
      return replacement
    }

    guard let regex = Self.authorizationTokenRegex else { return string }
    return regex.stringByReplacingMatches(
      in: string,
      options: [],
      range: range,
      withTemplate: replacement
    )
  }

  private static let authorizationHeaderRegex: NSRegularExpression? = {
    let pattern = #"(?i)(authorization:\s*)(bearer|basic)\s+[A-Za-z0-9._~+\/=-]+"#
    return try? NSRegularExpression(pattern: pattern, options: [])
  }()

  private static let fullAuthorizationValueRegex: NSRegularExpression? = {
    let pattern = #"(?i)^\s*(bearer|basic)\s+[A-Za-z0-9._~+\/=-]+(?:\s+.*)?$"#
    return try? NSRegularExpression(pattern: pattern, options: [])
  }()

  private static let authorizationTokenRegex: NSRegularExpression? = {
    let pattern = #"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+\/=-]+"#
    return try? NSRegularExpression(pattern: pattern, options: [])
  }()

  private static let secretKeyFragments: Set<String> = {
    [
      "token",
      "secret",
      "password",
      "authorization",
      "api_key",
      "private_key",
      "credential",
    ].map(normalize).toSet
  }()

  private func truncate(_ string: String, to limit: Int) -> String {
    let clampedLimit = max(limit, 0)
    guard string.count > clampedLimit else { return string }
    return String(string.prefix(clampedLimit))
  }
}

extension Sequence where Element == String {
  fileprivate var toSet: Set<String> {
    .init(self)
  }
}

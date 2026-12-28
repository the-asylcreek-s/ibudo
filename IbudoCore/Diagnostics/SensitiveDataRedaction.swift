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

  public func sanitizeNotificationText(_ string: String, maxLength: Int? = nil) -> String {
    var redacted = sanitizeAuthorizationSubstrings(sanitizeURLCredentialsAndGitHubTokens(string))
    redacted = sanitizeSensitiveKeyValuePairs(redacted)
    guard let maxLength else { return redacted }
    return truncate(redacted, to: maxLength)
  }

  /// Bounded human target labels for Activity history, not a diagnostic export policy.
  public func sanitizeActivityContext(_ value: String, maxLength: Int = 512) -> String {
    guard !value.contains("-----BEGIN ") else { return replacement }
    var text = sanitizeURLCredentialsAndGitHubTokens(value)
    // Not for notifications: names such as "sk-learn" match too.
    text = text.replacingOccurrences(
      of: #"\bsk-[A-Za-z0-9_-]+\b"#, with: replacement, options: .regularExpression)
    text = text.unicodeScalars.map {
      CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
        ? " " : String($0)
    }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    return sanitizeNotificationText(text, maxLength: maxLength)
  }

  public static func normalize(_ key: String) -> String {
    return key.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" && $0 != "." }
  }

  private func sanitizeURLCredentialsAndGitHubTokens(_ string: String) -> String {
    string.replacingOccurrences(
      of: #"://[^/\s@]+@"#, with: "://\(replacement)@", options: .regularExpression
    ).replacingOccurrences(
      of: #"\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+)\b"#, with: replacement,
      options: .regularExpression)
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

  private func sanitizeSensitiveKeyValuePairs(_ string: String) -> String {
    guard let regex = Self.sensitiveKeyValueRegex else { return string }
    let range = NSRange(string.startIndex..., in: string)
    return regex.stringByReplacingMatches(
      in: string,
      options: [],
      range: range,
      withTemplate: "$1$2\(replacement)"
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

  private static let sensitiveKeyValueRegex: NSRegularExpression? = {
    let pattern =
      #"(?i)\b([A-Za-z0-9_.-]*(?:password|passwd|token|secret|api[\s_-]?key|apikey)[A-Za-z0-9_.-]*)(\s*[:=]\s*)[^\s,;&]+"#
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

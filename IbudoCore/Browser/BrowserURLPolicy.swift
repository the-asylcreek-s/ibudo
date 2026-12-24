import Foundation

public enum BrowserURLClassification: String, Codable, Equatable, Sendable {
  case remoteWeb = "remote_web"
  case loopback
  case emptyNewPane = "empty_new_pane"
  case externalHandoff = "external_handoff"
  case denied
}

public enum BrowserURLDenialReason: String, Codable, Equatable, Sendable {
  case empty
  case unsafeScheme = "unsafe_scheme"
  case internalScheme = "internal_scheme"
  case localFile = "local_file"
  case relativePath = "relative_path"
  case malformed
  case searchTerm = "search_term"
  case searchQueryTooLong = "search_query_too_long"
  case searchUnavailable = "search_unavailable"
  case unsupportedScheme = "unsupported_scheme"
  case aboutBlankRequiresEmptyPane = "about_blank_requires_empty_pane"
}

public enum BrowserURLPolicyResult: Equatable, Sendable {
  case embeddedLoad(URL, BrowserURLClassification)
  case emptyNewPane
  case externalHandoff(URL, BrowserURLClassification)
  case denied(BrowserURLDenialReason)

  public var isExternalHandoff: Bool {
    if case .externalHandoff = self {
      return true
    }

    return false
  }
}

public struct BrowserURLDiagnosticAttributes: Codable, Equatable, Sendable {
  public var scheme: String?
  public var host: String?
  public var classification: BrowserURLClassification

  public init(
    scheme: String?,
    host: String?,
    classification: BrowserURLClassification
  ) {
    self.scheme = scheme
    self.host = host
    self.classification = classification
  }

  public var redactedDescription: String {
    [
      "scheme=\(scheme ?? "none")",
      "host=\(host ?? "none")",
      "class=\(classification.rawValue)",
    ].joined(separator: " ")
  }
}

public enum BrowserURLPolicy {
  public static func resolve(
    _ rawInput: String,
    isEmptyNewPane: Bool = false
  ) -> BrowserURLPolicyResult {
    let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !input.isEmpty else {
      return .denied(.empty)
    }

    guard !containsWhitespace(input) else {
      return .denied(.malformed)
    }

    if hasEmptyPortSyntax(input) {
      return .denied(.malformed)
    }

    if input == "about:blank" {
      return isEmptyNewPane ? .emptyNewPane : .denied(.aboutBlankRequiresEmptyPane)
    }

    if isLocalOrRelativePath(input) {
      return .denied(input.hasPrefix("file://") ? .localFile : .relativePath)
    }

    if isLoopbackHostInput(input), let url = URL(string: "http://\(input)") {
      return validHTTPURL(url) ? .embeddedLoad(url, .loopback) : .denied(.malformed)
    }

    if let hostPortResult = resolveBareRemoteHostPortInput(input) {
      return hostPortResult
    }

    if let scheme = scheme(in: input) {
      return resolveSchemeQualifiedInput(input, scheme: scheme.lowercased())
    }

    if isHostLikeInput(input), let url = URL(string: "https://\(input)") {
      return validHTTPURL(url) ? .embeddedLoad(url, .remoteWeb) : .denied(.malformed)
    }

    return .denied(.searchTerm)
  }

  /// Whether an http(s) URL names a port on the machine that opens it, in any spelling.
  public static func isLoopbackWebURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = url.host(percentEncoded: false)?.lowercased()
    else { return false }
    return isLoopbackHost(host) || host == "localhost." || host.hasSuffix(".localhost")
  }

  public static func diagnosticAttributes(
    for url: URL,
    classification: BrowserURLClassification
  ) -> BrowserURLDiagnosticAttributes {
    BrowserURLDiagnosticAttributes(
      scheme: url.scheme?.lowercased(),
      host: url.host(percentEncoded: false)?.lowercased(),
      classification: classification
    )
  }

  private static func resolveSchemeQualifiedInput(
    _ input: String,
    scheme: String
  ) -> BrowserURLPolicyResult {
    if ["javascript", "data", "blob"].contains(scheme) {
      return .denied(.unsafeScheme)
    }

    if scheme == "file" {
      return .denied(.localFile)
    }

    if scheme.hasPrefix("ibudo") {
      return .denied(.internalScheme)
    }

    if scheme == "about" {
      return .denied(.unsupportedScheme)
    }

    guard let url = URL(string: input) else {
      return .denied(.malformed)
    }

    switch scheme {
    case "http", "https":
      guard validHTTPURL(url) else {
        return .denied(.malformed)
      }

      let classification: BrowserURLClassification =
        isLoopbackHost(url.host(percentEncoded: false) ?? "") ? .loopback : .remoteWeb
      return .embeddedLoad(url, classification)
    case "mailto", "tel", "sms":
      return .externalHandoff(url, .externalHandoff)
    default:
      // `nas:5000` is a host and port, not an app link.
      if let hostURL = singleLabelHostURL(input) { return .embeddedLoad(hostURL, .remoteWeb) }
      return validExternalURL(url)
        ? .externalHandoff(url, .externalHandoff)
        : .denied(.unsupportedScheme)
    }
  }

  /// Plain http, as such names are on the local network.
  private static func singleLabelHostURL(_ input: String) -> URL? {
    let parts = authorityCandidate(from: input).split(
      separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
      !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber),
      let url = URL(string: "http://\(input)"), validHTTPURL(url)
    else { return nil }
    return url
  }

  private static func validHTTPURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = url.host(percentEncoded: false), !host.isEmpty
    else {
      return false
    }

    if let port = url.port, !(1...65_535).contains(port) {
      return false
    }

    return true
  }

  private static func validExternalURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme, !scheme.isEmpty else {
      return false
    }

    return url.absoluteString.count > scheme.count + 1
  }

  private static func containsWhitespace(_ input: String) -> Bool {
    input.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) }
  }

  private static func isLocalOrRelativePath(_ input: String) -> Bool {
    input.hasPrefix("/") || input.hasPrefix("./") || input.hasPrefix("../") || input == "."
      || input == ".." || input.lowercased().hasPrefix("file://")
  }

  private static func scheme(in input: String) -> String? {
    guard let colonIndex = input.firstIndex(of: ":") else {
      return nil
    }

    let candidate = input[..<colonIndex]

    guard !candidate.isEmpty,
      candidate.first?.isLetter == true,
      candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." })
    else {
      return nil
    }

    return String(candidate)
  }

  private static func isLoopbackHostInput(_ input: String) -> Bool {
    let host = hostCandidate(from: authorityCandidate(from: input))

    return isLoopbackHost(host)
  }

  private static func isLoopbackHost(_ host: String) -> Bool {
    let lowercasedHost = host.lowercased()

    // Dev servers print the wildcards 0.0.0.0 and [::] as their own address.
    return ["localhost", "::1", "[::1]", "0.0.0.0", "::", "[::]"].contains(lowercasedHost)
      || isNumericIPv4LoopbackHost(lowercasedHost)
  }

  private static func resolveBareRemoteHostPortInput(_ input: String) -> BrowserURLPolicyResult? {
    let authority = authorityCandidate(from: input)
    let host = hostCandidate(from: authority)

    guard isHostLikeHost(host), let colonIndex = authority.firstIndex(of: ":") else {
      return nil
    }

    let port = authority[authority.index(after: colonIndex)...]

    guard !port.isEmpty, port.allSatisfy({ $0.isNumber }) else {
      return .denied(.malformed)
    }

    guard let url = URL(string: "https://\(input)"), validHTTPURL(url) else {
      return .denied(.malformed)
    }

    return .embeddedLoad(url, .remoteWeb)
  }

  private static func isHostLikeInput(_ input: String) -> Bool {
    let host = hostCandidate(from: authorityCandidate(from: input))

    guard !host.hasPrefix(".") && !host.hasSuffix(".") && !host.contains("..") else {
      return false
    }

    guard host.contains(".") else {
      return false
    }

    return isHostLikeHost(host)
  }

  private static func hasEmptyPortSyntax(_ input: String) -> Bool {
    if let schemeDelimiterRange = input.range(of: "://") {
      let authority = authorityCandidate(from: String(input[schemeDelimiterRange.upperBound...]))

      return authority.hasSuffix(":")
    }

    let inputAuthority = authorityCandidate(from: input)

    guard inputAuthority.hasSuffix(":") else {
      return false
    }

    let authority = String(inputAuthority.dropLast())

    return authority == "localhost" || authority == "[::1]" || isHostLikeHost(authority)
  }

  private static func isHostLikeHost(_ host: String) -> Bool {
    guard host.contains(".") else {
      return false
    }

    return host.split(separator: ".").allSatisfy { label in
      !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
  }

  private static func isNumericIPv4LoopbackHost(_ host: String) -> Bool {
    let octets = host.split(separator: ".", omittingEmptySubsequences: false)

    guard octets.count == 4, octets.first == "127" else {
      return false
    }

    return octets.allSatisfy { octet in
      guard !octet.isEmpty, octet.allSatisfy({ $0.isNumber }), let value = Int(octet) else {
        return false
      }

      return (0...255).contains(value)
    }
  }

  private static func authorityCandidate(from input: String) -> String {
    let delimiters: Set<Character> = ["/", "?", "#"]

    guard let delimiterIndex = input.firstIndex(where: { delimiters.contains($0) }) else {
      return input
    }

    return String(input[..<delimiterIndex])
  }

  private static func hostCandidate(from authority: String) -> String {
    if authority.hasPrefix("["),
      let closingBracketIndex = authority.firstIndex(of: "]")
    {
      return String(authority[authority.startIndex...closingBracketIndex])
    }

    return authority.split(separator: ":", maxSplits: 1).first.map(String.init) ?? authority
  }
}

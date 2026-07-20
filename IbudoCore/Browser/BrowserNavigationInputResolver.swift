import Foundation

public enum BrowserSearchEngine: String, CaseIterable, Equatable, Sendable {
  case duckDuckGo = "duckduckgo"
  case google

  public static let `default`: Self = .duckDuckGo
}

public enum BrowserNavigationInputResolver {
  public static let maximumURLLength = 2_048

  public static func resolve(
    _ rawInput: String,
    searchEngine: BrowserSearchEngine = .default,
    isEmptyNewPane: Bool = false
  ) -> BrowserURLPolicyResult {
    let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    let policyResult = BrowserURLPolicy.resolve(input, isEmptyNewPane: isEmptyNewPane)

    switch policyResult {
    case .denied(.searchTerm):
      return search(input, with: searchEngine)
    case .denied(.malformed)
    where containsWhitespace(input) && !hasExplicitScheme(input) && !isLocalPath(input):
      return search(input, with: searchEngine)
    default:
      return policyResult
    }
  }

  private static func search(
    _ query: String,
    with searchEngine: BrowserSearchEngine
  ) -> BrowserURLPolicyResult {
    var components = URLComponents()
    components.scheme = "https"
    components.host = searchEngine == .duckDuckGo ? "duckduckgo.com" : "www.google.com"
    components.path = searchEngine == .duckDuckGo ? "/" : "/search"
    components.queryItems = [URLQueryItem(name: "q", value: query)]

    guard let url = components.url else {
      return .denied(.searchUnavailable)
    }
    guard url.absoluteString.count <= maximumURLLength else {
      return .denied(.searchQueryTooLong)
    }

    return .embeddedLoad(url, .remoteWeb)
  }

  private static func containsWhitespace(_ input: String) -> Bool {
    input.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
  }

  private static func hasExplicitScheme(_ input: String) -> Bool {
    guard let separator = input.firstIndex(of: ":") else {
      return false
    }

    let candidate = input[..<separator]
    guard let first = candidate.first, first.isLetter else {
      return false
    }

    return candidate.allSatisfy { character in
      character.isLetter || character.isNumber || character == "+"
        || character == "-" || character == "."
    }
  }

  private static func isLocalPath(_ input: String) -> Bool {
    input == "." || input == ".." || input.hasPrefix("/")
      || input.hasPrefix("./") || input.hasPrefix("../")
  }
}

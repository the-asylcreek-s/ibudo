import Foundation

/// What a clicked terminal link points at.
public enum TerminalLinkTarget: Equatable, Sendable {
  /// A file path as written, without any `:line[:column]` suffix.
  case file(path: String, line: Int?, column: Int?)
  /// A URL: http, https, mailto and the other schemes Ghostty links, or a `file:` URL
  /// without an absolute path.
  case external(String)

  /// Colon-only schemes from Ghostty's link pattern (`src/config/url.zig`). Other
  /// schemes need `://`. `file:` is handled as a file, and a generic `name:` rule would
  /// swallow `foo:42`.
  private static let colonSchemes = ["mailto:", "ssh:", "tel:", "magnet:", "news:"]

  /// Returns nil for empty text and text with control characters.
  public init?(_ text: String) {
    guard !text.isEmpty,
      !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { return nil }
    let lowercased = text.lowercased()
    if lowercased.hasPrefix("file:") {
      // The host names the machine that printed the link, which is the pane's own host.
      guard let path = URLComponents(string: text)?.path, path.hasPrefix("/"),
        !path.contains("\u{0}")
      else {
        self = .external(text)
        return
      }
      let (name, line, column) = Self.splitLineAndColumn(Substring(path))
      self = .file(path: String(name), line: line, column: column)
      return
    }
    if Self.hasURLScheme(text, lowercased: lowercased) {
      self = .external(text)
      return
    }
    let (path, line, column) = Self.splitLineAndColumn(Substring(text))
    guard !path.isEmpty else { return nil }
    self = .file(path: String(path), line: line, column: column)
  }

  private static func splitLineAndColumn(_ text: Substring) -> (Substring, Int?, Int?) {
    var path = text
    var numbers: [Int] = []
    while numbers.count < 2, let colon = path.lastIndex(of: ":") {
      let digits = path[path.index(after: colon)...]
      guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }),
        let number = Int(digits), number >= 1
      else { break }
      numbers.insert(number, at: 0)
      path = path[..<colon]
    }
    return (path, numbers.first, numbers.count > 1 ? numbers[1] : nil)
  }

  private static func hasURLScheme(_ text: String, lowercased: String) -> Bool {
    if colonSchemes.contains(where: { lowercased.hasPrefix($0) }) { return true }
    guard let range = text.range(of: "://"), range.lowerBound > text.startIndex else { return false }
    let scheme = text[..<range.lowerBound]
    return scheme.first?.isLetter == true
      && scheme.allSatisfy { $0.isLetter || $0.isNumber || "+-.".contains($0) }
  }
}

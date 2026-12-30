import Foundation

/// The code a Mac shows under Link a Device, as typed on the Mac that links it.
public enum PairingCode {
  /// Upper case in groups of four, whatever spaces and dashes were typed.
  public static func grouped(_ text: String) -> String {
    let characters = significant(text)
    return stride(from: 0, to: characters.count, by: 4)
      .map { String(characters[$0..<min($0 + 4, characters.count)]) }
      .joined(separator: "-")
  }

  /// `grouped`, with the caret still after the same character. Both carets count characters.
  public static func regrouped(_ text: String, caret: Int) -> (text: String, caret: Int) {
    let before = significant(String(text.prefix(caret))).count
    return (grouped(text), before + max(before - 1, 0) / 4)
  }

  public static func isComplete(_ text: String) -> Bool { significant(text).count == 12 }

  private static func significant(_ text: String) -> [Character] {
    text.uppercased().filter { $0 != "-" && !$0.isWhitespace }
  }
}

/// The link Copy Link puts on the pasteboard: `ibudo://pair?address=…&code=…`.
public struct PairingLink: Equatable, Sendable {
  public let address: String
  public let code: String

  public init?(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    // A link inside a sentence is ordinary text.
    guard !text.contains(where: \.isWhitespace), let link = URLComponents(string: text),
      link.scheme == "ibudo", link.host == "pair"
    else { return nil }
    func value(_ name: String) -> String? {
      link.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }
    guard let address = value("address"), let code = value("code") else { return nil }
    self.address = address
    self.code = code
  }
}

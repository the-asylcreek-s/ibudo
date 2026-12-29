import CoreGraphics
import Foundation

/// A terminal's visible screen as its server holds it.
public struct TerminalScreen: Sendable, Equatable {
  public let text: String
  public let isAlternate: Bool
  /// The shell is waiting for a command. Never true for a shell that does not mark its prompt.
  public let isAtPrompt: Bool

  public init(text: String, isAlternate: Bool, isAtPrompt: Bool) {
    self.text = text
    self.isAlternate = isAlternate
    self.isAtPrompt = isAtPrompt
  }
}

/// What the minimised popup's one row says, and where it goes. Frames are in AppKit coordinates.
public struct PanePopupRow: Equatable, Sendable {
  public static let size = CGSize(width: 280, height: 29)

  public let name: String
  public let line: String
  public let needsYou: Bool

  /// `outage` is why the rest is out of date, so it beats both.
  public init(
    title: String, outage: String?, report: PaneAttentionItem?, screen: TerminalScreen?,
    folder: String?
  ) {
    name = report?.app.flatMap { $0.isEmpty ? nil : $0 } ?? title
    needsYou = outage == nil && report?.level == .needsYou
    if let outage {
      line = outage
    } else if let message = report?.message, !message.isEmpty {
      line = message
    } else if let screen, screen.isAlternate || screen.isAtPrompt {
      // The last line is a full-screen program's key hints or the prompt itself.
      line = folder == name ? "" : folder ?? ""
    } else {
      line =
        screen?.text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .last { !$0.isEmpty } ?? ""
    }
  }

  /// The row keeps the popup's corner that is nearest to the screen's.
  public static func frame(from popup: CGRect, in screen: CGRect) -> CGRect {
    resized(popup, to: size, in: screen)
  }

  /// The popup opens from the row by the same rule.
  public static func openFrame(fromRow row: CGRect, size: CGSize, in screen: CGRect) -> CGRect {
    resized(row, to: size, in: screen)
  }

  private static func resized(_ frame: CGRect, to size: CGSize, in screen: CGRect) -> CGRect {
    let x = frame.midX < screen.midX ? frame.minX : frame.maxX - size.width
    let y = frame.midY < screen.midY ? frame.minY : frame.maxY - size.height
    return CGRect(
      x: max(screen.minX, min(x, screen.maxX - size.width)),
      y: min(max(y, screen.minY), screen.maxY - size.height),
      width: size.width, height: size.height)
  }
}

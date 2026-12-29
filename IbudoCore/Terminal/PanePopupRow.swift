import CoreGraphics
import Foundation

/// A terminal's visible screen as its server holds it.
public struct TerminalScreen: Sendable, Equatable {
  public let text: String
  public let isAlternate: Bool

  public init(text: String, isAlternate: Bool) {
    self.text = text
    self.isAlternate = isAlternate
  }
}

/// What the minimised popup's one row says, and where it goes. Frames are in AppKit coordinates.
public struct PanePopupRow: Equatable, Sendable {
  public static let height: CGFloat = 29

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
    } else if screen?.isAlternate == true {
      // A full-screen program's last line is usually its key hints.
      line = folder ?? ""
    } else {
      line =
        screen?.text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .last { !$0.isEmpty } ?? ""
    }
  }

  /// The row keeps the popup's edge that is nearer to the screen's.
  public static func frame(from popup: CGRect, in screen: CGRect) -> CGRect {
    CGRect(
      x: popup.minX, y: popup.midY < screen.midY ? popup.minY : popup.maxY - height,
      width: popup.width, height: height)
  }

  /// The popup opens from the row by the same rule and stays on the row's screen.
  public static func openFrame(fromRow row: CGRect, size: CGSize, in screen: CGRect) -> CGRect {
    let y = row.midY < screen.midY ? row.minY : row.maxY - size.height
    return CGRect(
      x: max(screen.minX, min(row.minX, screen.maxX - size.width)),
      y: max(screen.minY, min(y, screen.maxY - size.height)),
      width: size.width, height: size.height)
  }
}

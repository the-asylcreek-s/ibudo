import SwiftUI

/// What the leader key UI shows for one window.
public struct LeaderKeyPresentation: Equatable {
  public struct Hint: Equatable {
    public let key: String
    public let title: String
    /// SF Symbol name.
    public let icon: String?
    public let isGroup: Bool

    public init(key: String, title: String, icon: String?, isGroup: Bool) {
      self.key = key
      self.title = title
      self.icon = icon
      self.isGroup = isGroup
    }
  }

  /// The leader itself followed by the keys typed so far, e.g. `["⌃.", "m"]`.
  public let keys: [String]
  /// Empty until the user pauses long enough to need help.
  public let hints: [Hint]
  /// The last key matched nothing; shown briefly before the keys clear.
  public let isRejected: Bool
  /// Backspace removes the last key, unless the keymap binds it here or nothing was typed.
  public let canGoUp: Bool

  public init(keys: [String], hints: [Hint] = [], isRejected: Bool = false, canGoUp: Bool = false) {
    self.keys = keys
    self.hints = hints
    self.isRejected = isRejected
    self.canGoUp = canGoUp
  }
}

/// The typed keys stay pinned at the bottom centre of the content; when hints appear the
/// panel grows upward behind them, so the keys sit on its bottom edge like a which-key title.
struct LeaderKeyOverlay: View {
  let presentation: LeaderKeyPresentation
  /// Fits the longest action name.
  private var columnWidth: CGFloat { IbudoTheme.scaled(360) }
  private var rowHeight: CGFloat { IbudoTheme.scaled(20) }
  private let maxColumns = 4
  private let titleHeight: CGFloat = 22

  private var hints: [LeaderKeyPresentation.Hint] { presentation.hints }
  private var tint: Color { presentation.isRejected ? IbudoTheme.error : IbudoTheme.accent }

  var body: some View {
    GeometryReader { proxy in
      let width = max(0, proxy.size.width - 48)
      let fitting = max(1, min(maxColumns, Int(width / columnWidth)))
      let rowCount = max(1, (hints.count + fitting - 1) / fitting)
      let columnCount = (hints.count + rowCount - 1) / rowCount
      ZStack(alignment: .bottom) {
        if !hints.isEmpty {
          panel(
            columnCount: columnCount, rowCount: rowCount, columnWidth: min(columnWidth, width))
            .padding(.bottom, titleHeight / 2)
            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
        }
        title
      }
      .chromeAnimation(value: hints.isEmpty)
      .padding(.horizontal, 12)
      .padding(.bottom, 8)
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
    }
    .allowsHitTesting(false)
  }

  private var title: some View {
    Text(presentation.keys.joined(separator: " "))
      .font(AppChromeStyle.labelFont(size: 12))
      .foregroundStyle(tint)
      .padding(.horizontal, 10)
      .frame(height: titleHeight)
      .background(
        Capsule().fill(IbudoTheme.backgroundSurface)
          .shadow(color: .black.opacity(hints.isEmpty ? 0.35 : 0), radius: 8, y: 2))
      .background(.regularMaterial, in: Capsule())
      .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
      .chromeAnimation(value: presentation.isRejected)
      .accessibilityLabel("Leader keys: \(presentation.keys.joined(separator: " "))")
      .accessibilityIdentifier("leader-key-sequence")
  }

  private func panel(columnCount: Int, rowCount: Int, columnWidth: CGFloat) -> some View {
    VStack(spacing: 10) {
      HStack(alignment: .top, spacing: 0) {
        ForEach(0..<columnCount, id: \.self) { column in
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(hints.dropFirst(column * rowCount).prefix(rowCount)), id: \.key) {
              row($0)
            }
          }
          .frame(width: columnWidth, alignment: .leading)
        }
      }
      HStack(spacing: 6) {
        Text("esc").foregroundStyle(IbudoTheme.accent)
        Text("close").foregroundStyle(AppChromeStyle.tertiaryText)
        if presentation.canGoUp {
          Text("⌫").foregroundStyle(IbudoTheme.accent).padding(.leading, 8)
          Text("go up a level").foregroundStyle(AppChromeStyle.tertiaryText)
        }
      }
    }
    .font(AppChromeStyle.labelFont(size: 12))
    .padding(.top, 12)
    .padding(.bottom, titleHeight / 2 + 10)
    .frame(maxWidth: .infinity)
    .background(
      RoundedRectangle(cornerRadius: 8).fill(IbudoTheme.backgroundSurface)
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4))
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(IbudoTheme.accent.opacity(0.35)))
    .accessibilityIdentifier("leader-hint-panel")
  }

  private func row(_ hint: LeaderKeyPresentation.Hint) -> some View {
    HStack(spacing: 8) {
      Text(hint.key)
        .foregroundStyle(AppChromeStyle.selectedText)
        .frame(minWidth: 14, alignment: .trailing)
      Text("→").foregroundStyle(AppChromeStyle.tertiaryText)
      Image(systemName: hint.icon ?? "circle")
        .font(IbudoTheme.iconFont(size: 11))
        .foregroundStyle(hint.isGroup ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .frame(width: 16)
      Text(hint.title)
        .foregroundStyle(hint.isGroup ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(.trailing, 12)
    .frame(height: rowHeight)
  }
}

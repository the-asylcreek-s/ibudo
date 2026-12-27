import AppKit
import SwiftUI

/// Replaces a local-server pane whose terminal content is stale or unavailable, or, as a strip,
/// marks content that is kept on screen.
public struct LocalServerPaneStatusView: View {
  private let message: String
  private let actionTitle: String?
  private let action: (() -> Void)?
  private let isStrip: Bool

  public init(
    message: String, actionTitle: String? = nil, action: (() -> Void)? = nil, isStrip: Bool = false
  ) {
    self.message = message
    self.actionTitle = actionTitle
    self.action = action
    self.isStrip = isStrip
  }

  public static func hostingView(
    message: String, actionTitle: String?, action: (() -> Void)?
  ) -> NSView {
    NSHostingView(rootView: Self(message: message, actionTitle: actionTitle, action: action))
  }

  public static func stripHostingView(
    message: String, actionTitle: String?, action: (() -> Void)?
  ) -> NSView {
    NSHostingView(
      rootView: Self(message: message, actionTitle: actionTitle, action: action, isStrip: true))
  }

  public var body: some View {
    let layout =
      isStrip ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 14))
    layout {
      Text(message)
        .foregroundStyle(IbudoTheme.foreground.opacity(0.8))
        .multilineTextAlignment(.center)
        .frame(maxWidth: isStrip ? nil : 440)
        .textSelection(.enabled)
      if let actionTitle, let action {
        Button(action: action) {
          Text(actionTitle).font(IbudoTheme.swiftUIFont(size: 13))
        }
        .buttonStyle(.borderedProminent)
        .controlSize(isStrip ? .small : .regular)
        .accessibilityIdentifier("ibudo-local-server-status-action")
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .tint(IbudoTheme.accent)
    .padding(isStrip ? 6 : 24)
    .frame(maxWidth: .infinity, maxHeight: isStrip ? nil : .infinity)
    .background(isStrip ? IbudoTheme.foreground.opacity(0.06) : .clear)
    .background(isStrip ? IbudoTheme.background : .clear)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ibudo-local-server-status")
  }
}

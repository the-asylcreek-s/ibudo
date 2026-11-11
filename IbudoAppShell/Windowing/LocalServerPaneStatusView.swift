import AppKit
import SwiftUI

/// Covers a local-server pane whose terminal content is stale or unavailable.
public struct LocalServerPaneStatusView: View {
  private let message: String
  private let actionTitle: String?
  private let action: (() -> Void)?

  public init(message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
    self.message = message
    self.actionTitle = actionTitle
    self.action = action
  }

  public static func hostingView(
    message: String, actionTitle: String?, action: (() -> Void)?
  ) -> NSView {
    NSHostingView(rootView: Self(message: message, actionTitle: actionTitle, action: action))
  }

  public var body: some View {
    VStack(spacing: 14) {
      Text(message)
        .foregroundStyle(IbudoTheme.foreground.opacity(0.8))
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
        .textSelection(.enabled)
      if let actionTitle, let action {
        Button(actionTitle, action: action)
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("ibudo-local-server-status-action")
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .tint(IbudoTheme.accent)
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Opaque enough to hide the stale terminal screen beneath, while keeping the theme tint.
    .background(IbudoTheme.background.opacity(0.92))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ibudo-local-server-status")
  }
}

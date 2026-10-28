import AppKit
import SwiftUI

/// Startup content uses the same native theme and glass renderer as the workspace.
public struct LocalServerStartupScreen: View {
  private let failure: String?
  private let retry: () -> Void

  public init(failure: String?, retry: @escaping () -> Void) {
    self.failure = failure
    self.retry = retry
  }

  public var body: some View {
    ZStack {
      WindowGlassBackground().ignoresSafeArea()
      VStack(spacing: 16) {
        Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
          .resizable()
          .frame(width: 64, height: 64)
          .accessibilityHidden(true)
        Text("Ibudo Server Lab")
          .font(IbudoTheme.swiftUIFont(size: 22, weight: .semibold))
        if let failure {
          Text("Couldn't start the local server.")
          Text(failure)
            .font(IbudoTheme.swiftUIFont(size: 12))
            .foregroundStyle(IbudoTheme.foreground.opacity(0.7))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .textSelection(.enabled)
          Button("Retry", action: retry)
            .keyboardShortcut(.defaultAction)
        } else {
          ProgressView().controlSize(.small)
          Text("Starting local server…")
            .foregroundStyle(IbudoTheme.foreground.opacity(0.7))
        }
      }
      .font(IbudoTheme.swiftUIFont(size: 14))
      .foregroundStyle(IbudoTheme.foreground)
      .tint(IbudoTheme.accent)
      .padding(32)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("ibudo-local-server-startup")
    .toolbar(removing: .title)
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .containerBackground(.clear, for: .window)
    .background {
      WindowAccessor { window in
        // The workspace owns titlebar geometry. A negative safe-area inset here
        // survives the content swap and places terminal headers under its tabs.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
      }
    }
  }
}

import AppKit
import SwiftUI

public enum LocalServerStartupPhase: Equatable, Sendable {
  case starting
  case failed(String)
  /// The running server is older than the bundled one, but still usable.
  case outdated
  /// The running server cannot be used until it is restarted.
  case incompatible
  case sessionRestartRequired
  case ownedByAnotherCopy
}

/// Startup content uses the same native theme and glass renderer as the workspace.
public struct LocalServerStartupScreen: View {
  private let phase: LocalServerStartupPhase
  private let retry: () -> Void
  private let restart: () -> Void
  private let keepRunning: () -> Void

  public init(
    phase: LocalServerStartupPhase, retry: @escaping () -> Void, restart: @escaping () -> Void,
    keepRunning: @escaping () -> Void
  ) {
    self.phase = phase
    self.retry = retry
    self.restart = restart
    self.keepRunning = keepRunning
  }

  private let restartConsequence =
    "Restarting it ends the shells and programs running in your terminals. Each terminal reopens in its directory."

  private func detail(_ text: String) -> some View {
    Text(text)
      .font(IbudoTheme.swiftUIFont(size: 12))
      .foregroundStyle(IbudoTheme.foreground.opacity(0.7))
      .multilineTextAlignment(.center)
      .frame(maxWidth: 440)
  }

  public var body: some View {
    ZStack {
      WindowGlassBackground().ignoresSafeArea()
      VStack(spacing: 16) {
        Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
          .resizable()
          .frame(width: 64, height: 64)
          .accessibilityHidden(true)
        Text("Ibudo")
          .font(IbudoTheme.swiftUIFont(size: 22, weight: .semibold))
        switch phase {
        case .starting:
          ProgressView().controlSize(.small)
          Text("Starting local server…")
            .foregroundStyle(IbudoTheme.foreground.opacity(0.7))
        case .failed(let failure):
          Text("Couldn't start the local server.")
          detail(failure)
            .textSelection(.enabled)
          Button(action: retry) { Text("Retry").font(IbudoTheme.swiftUIFont(size: 13)) }
            .keyboardShortcut(.defaultAction)
        case .outdated:
          Text("Ibudo was updated since the local server started.")
          detail(restartConsequence)
          HStack(spacing: 12) {
            // Return keeps the running shells; ending them takes a deliberate click.
            Button(action: keepRunning) { Text("Not Now").font(IbudoTheme.swiftUIFont(size: 13)) }
              .keyboardShortcut(.defaultAction)
            Button(action: restart) { Text("Restart Server").font(IbudoTheme.swiftUIFont(size: 13)) }
          }
        case .sessionRestartRequired:
          Text("This version of Ibudo needs a server restart.")
          detail(restartConsequence)
          Button(action: restart) { Text("Restart Server").font(IbudoTheme.swiftUIFont(size: 13)) }
        case .incompatible:
          Text("The local server is from another version of Ibudo and can't be used.")
          detail(restartConsequence)
          Button(action: restart) { Text("Restart Server").font(IbudoTheme.swiftUIFont(size: 13)) }
        case .ownedByAnotherCopy:
          Text("This copy of Ibudo can't use the running local server.")
          detail("It was probably started by another copy of Ibudo.")
          detail(restartConsequence)
          Button(action: restart) { Text("Restart Server").font(IbudoTheme.swiftUIFont(size: 13)) }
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

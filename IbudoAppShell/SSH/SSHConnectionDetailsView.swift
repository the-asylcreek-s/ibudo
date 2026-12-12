import Foundation
import IbudoCore
import SwiftUI

/// What an SSH pane's connection went through and what to do about it. Shown in the pane badge's
/// hover card and on the pane when the connection or its remote helper is down.
struct SSHConnectionDetailsView: View {
  let progress: SSHStartupProgress?
  let profileLabel: String
  let reconnect: @MainActor () async -> Bool
  /// Restarts the remote helper in place, keeping the shell. Nil while a restart can't help.
  let retryHelper: (@MainActor () -> Bool)?
  @State private var openingConnection = false
  @State private var reconnectFailed = false
  @State private var retryFailed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        ZStack {
          if openingConnection || progress?.isRunning == true {
            ProgressView().controlSize(.mini).transition(.opacity)
          } else {
            Image(systemName: progress?.phase == .ready ? "checkmark.circle" : "info.circle")
              .foregroundStyle(IbudoTheme.secondaryText)
              .contentTransition(.symbolEffect(.replace))
              .transition(.opacity)
          }
        }
        .frame(width: 12, height: 12)
        Text(title).lineLimit(1).help(title).contentTransition(.opacity)
        Spacer(minLength: 4)
        if let progress, !progress.isManaged, !openingConnection {
          if progress.settledAt == nil {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
              elapsed(progress, at: timeline.date)
            }
          } else {
            elapsed(progress, at: progress.settledAt ?? progress.startedAt)
          }
        }
        if connectionIsOver { reconnectButton }
      }
      VStack(alignment: .leading, spacing: 6) {
        ForEach(progress?.completedStages ?? [], id: \.rawValue) { stage in
          Label(stage.completedTitle, systemImage: "checkmark").foregroundStyle(
            IbudoTheme.secondaryText
          )
          .transition(.opacity)
        }
        if let status = progress?.toolIntegrationStatus {
          Label(status.title, systemImage: status.symbol).foregroundStyle(IbudoTheme.secondaryText)
        }
        Text(guidance).fixedSize(horizontal: false, vertical: true)
        if let error = progress?.serverError {
          Text(error).foregroundStyle(IbudoTheme.secondaryText)
        }
        if progress?.attention == .helperDown {
          if let retryHelper {
            action(
              retryHelperButton(retryHelper),
              note: "Restarts the remote helper. The shell keeps running.")
          }
        } else if let progress, !progress.isManaged, !connectionIsOver {
          action(reconnectButton, note: "Replaces this terminal with a fresh connection.")
        }
      }
      if reconnectFailed {
        Text(
          "A new connection couldn’t be opened. Check that this saved profile still exists and is valid."
        )
        .fixedSize(horizontal: false, vertical: true)
      }
      if retryFailed {
        Text("The remote helper couldn’t be restarted for this pane.")
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .chromeAnimation(value: progress)
    .chromeAnimation(value: openingConnection)
    .onChange(of: progress?.processGeneration) { _, _ in resetFailures() }
    .onChange(of: progress?.capabilityGeneration) { _, _ in resetFailures() }
  }

  private var connectionIsOver: Bool { progress?.connectionIsOver ?? false }

  private func action(_ button: some View, note: String) -> some View {
    HStack(spacing: 8) {
      button
      Text(note)
        .foregroundStyle(IbudoTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var reconnectButton: some View {
    Button {
      openingConnection = true
      reconnectFailed = false
      Task { @MainActor in
        reconnectFailed = !(await reconnect())
        openingConnection = false
      }
    } label: {
      Text(openingConnection ? "Opening…" : "Reconnect")
        .font(AppChromeStyle.bodyFont(size: 11))
    }
    .disabled(openingConnection)
    .help("Reconnect this SSH pane to its saved profile.")
  }

  private func retryHelperButton(_ retryHelper: @escaping @MainActor () -> Bool) -> some View {
    Button {
      retryFailed = !retryHelper()
    } label: {
      Text("Retry helper").font(AppChromeStyle.bodyFont(size: 11))
    }
    .help("Restart the remote helper for this SSH pane.")
  }

  private var title: String {
    if openingConnection && progress?.isManaged != true { return "Connecting to \(profileLabel)…" }
    guard let progress else { return "Connection not started" }
    switch progress.phase {
    case .running(.connecting): return "Connecting to \(profileLabel)…"
    case .running(let stage): return stage.title
    case .ready: return progress.isManaged ? "Connected" : "Ready"
    case .directoryTrackingInactive:
      return progress.hasReportedDirectory
        ? "Directory tracking is unavailable" : "Directory tracking hasn’t started"
    case .stopped(let reason): return reason.title
    }
  }

  private var guidance: String {
    switch progress?.phase {
    case .ready: "Directory tracking is active."
    case .directoryTrackingInactive:
      "No current directory report is available. Check the terminal for prompts that may need attention."
    case .stopped(.connectionFailed):
      "SSH could not start. Review the connection settings and terminal output."
    case .stopped(.connectionLost):
      "The Ibudo server restarted and this SSH session ended."
    case .stopped(.connectionEnded), .stopped(.connectionCancelled):
      "This SSH connection has ended."
    case .stopped:
      "Remote services are unavailable. Check the terminal for prompts or connection errors."
    default: "Authentication and other prompts remain available in the terminal above."
    }
  }

  private func elapsed(_ progress: SSHStartupProgress, at date: Date) -> some View {
    Text("\(Int(progress.elapsed(at: date)))s")
      .monospacedDigit().foregroundStyle(IbudoTheme.secondaryText)
      .accessibilityLabel("Connection startup time")
      .accessibilityValue("\(Int(progress.elapsed(at: date))) seconds")
  }

  private func resetFailures() {
    reconnectFailed = false
    retryFailed = false
  }
}

extension SSHStartupStage {
  fileprivate var title: String {
    switch self {
    case .connecting: "Connecting…"
    case .startingSSH: "Starting SSH…"
    case .authenticating: "Authenticating SSH…"
    case .connected: "SSH connected"
    case .checkingEnvironment: "Checking remote environment…"
    case .installingIntegration: "Installing/updating Ibudo integration…"
    case .startingServices: "Starting remote services…"
    case .helperReady: "Remote helper ready"
    case .enablingDirectoryTracking: "Enabling directory tracking…"
    }
  }

  fileprivate var completedTitle: String {
    switch self {
    case .connecting: "Remote connection established"
    case .startingSSH: "SSH started"
    case .authenticating: "SSH authenticated"
    case .connected: "SSH connected"
    case .checkingEnvironment: "Remote environment checked"
    case .installingIntegration: "Shell integration ready"
    case .startingServices: "Remote services started"
    case .helperReady: "Remote helper ready"
    case .enablingDirectoryTracking: "Directory tracking enabled"
    }
  }
}

extension SSHStartupFailure {
  fileprivate var title: String {
    switch self {
    case .connectionFailed: "Connection failed"
    case .connectionLost: "Connection lost"
    case .connectionEnded: "Connection ended"
    case .connectionCancelled: "Connection cancelled"
    case .remoteServicesUnavailable(.deadline), .remoteServicesDegraded(.deadline):
      "Remote services timed out"
    case .remoteServicesUnavailable: "Remote services unavailable"
    case .remoteServicesDegraded: "Remote services interrupted"
    case .remoteServicesEnded: "Remote services ended"
    }
  }
}

extension SSHToolIntegrationStatus {
  fileprivate var title: String {
    switch self {
    case .installing: "Installing Neovim and tmux plugins…"
    case .installed: "Neovim and tmux plugins installed/updated"
    case .reused: "Neovim and tmux plugins up to date"
    case .failed: "Neovim and tmux plugin installation failed. Reconnect to retry."
    }
  }

  fileprivate var symbol: String {
    switch self {
    case .installing: "arrow.triangle.2.circlepath"
    case .installed, .reused: "checkmark"
    case .failed: "exclamationmark.triangle"
    }
  }
}

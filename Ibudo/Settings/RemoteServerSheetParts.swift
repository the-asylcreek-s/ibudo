import IbudoAppShell
import IbudoCore
import SwiftUI

/// The SSH profiles a sheet offers, read when it opens.
@MainActor @Observable
final class SSHProfileList {
  private(set) var profiles: [SSHProfile]?
  private(set) var failed = false

  func load(_ runtime: RemoteServersRuntime) async {
    failed = false
    do {
      let loaded = try await runtime.profiles()
      try Task.checkCancellation()
      profiles = loaded
    } catch {
      guard !Task.isCancelled else { return }
      failed = true
    }
  }

  func profile(_ id: UUID?) -> SSHProfile? { profiles?.first { $0.id == id } }
}

/// The SSH profile pop-up, or why there is nothing to choose from.
struct SSHProfileChoice: View {
  let list: SSHProfileList
  let selection: UUID?
  let identifier: String
  let select: (UUID?) -> Void

  var body: some View {
    if let profiles = list.profiles {
      if profiles.isEmpty {
        Text("Create an SSH profile for the other Mac first.")
          .foregroundStyle(IbudoTheme.secondaryText)
      } else {
        LabeledContent("SSH profile") {
          SettingsPopUp(
            selection: list.profile(selection)?.id,
            options: [.option(nil as UUID?, title: "Choose a profile")]
              + profiles.map { .option(Optional($0.id), title: $0.displayName) },
            label: "SSH profile", identifier: identifier, select: select)
        }
      }
    } else if list.failed {
      Text("Could not load SSH profiles.").foregroundStyle(IbudoTheme.secondaryText)
    } else {
      ProgressView("Loading SSH profiles…")
    }
  }
}

struct SSHProfileTarget: View {
  let profile: SSHProfile

  var body: some View {
    let user = profile.username.map { "\($0)@" } ?? ""
    let port = profile.port.map { ":\($0)" } ?? ""
    LabeledContent("Target", value: "\(user)\(profile.address)\(port)")
  }
}

/// The steps of an attempt, with the one that failed marked.
struct RemoteServerSteps: View {
  let phases: [RemoteServerPhase]
  let failed: RemoteServerPhase?
  /// Set while the attempt runs.
  let progress: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let progress { ProgressView(progress).controlSize(.small) }
      ForEach(Array(phases.enumerated()), id: \.element) { index, phase in
        let failedIndex = failed.flatMap(phases.firstIndex(of:))
        if failedIndex == index {
          Label(phase.title, systemImage: "exclamationmark.circle.fill")
            .foregroundStyle(IbudoTheme.error)
            .accessibilityValue("Failed")
        } else if let failedIndex, index < failedIndex {
          Label(phase.title, systemImage: "checkmark.circle.fill")
            .accessibilityValue("Complete")
        } else {
          Label(phase.title, systemImage: "circle").foregroundStyle(IbudoTheme.secondaryText)
        }
      }
    }
  }
}

struct RemoteServerExplanationView: View {
  let explanation: RemoteServerExplanation

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(explanation.message)
      Text(explanation.fix).foregroundStyle(IbudoTheme.secondaryText)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// Cancel, and the button for what the sheet is for. With `reload` set, that button reads the SSH
/// profiles again.
struct RemoteServerSheetButtons: View {
  let title: String
  let isEnabled: Bool
  let reload: (() -> Void)?
  let cancel: () -> Void
  let submit: () -> Void

  var body: some View {
    HStack {
      Spacer()
      Button(role: .cancel, action: cancel) {
        Text("Cancel").font(IbudoTheme.swiftUIFont(size: 13))
      }
      if let reload {
        primary("Retry", action: reload)
      } else {
        primary(title, action: submit).disabled(!isEnabled)
      }
    }
  }

  private func primary(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).font(IbudoTheme.swiftUIFont(size: 13))
    }
    .keyboardShortcut(.defaultAction)
    .buttonStyle(SettingsButtonStyle(tint: IbudoTheme.accent))
    .accessibilityIdentifier("servers.sheet.submit")
  }
}

extension RemoteServerPhase {
  fileprivate var title: String {
    switch self {
    case .connect: "Connect"
    case .pair: "Pair"
    case .findServer: "Find server"
    case .checkVersion: "Check version"
    }
  }
}

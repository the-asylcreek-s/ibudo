import IbudoAppShell
import IbudoCore
import SwiftUI

struct AddRemoteServerSheet: View {
  let runtime: RemoteServersRuntime
  @Environment(\.dismiss) private var dismiss
  @State private var profiles: [SSHProfile]?
  @State private var profilesFailed = false
  @State private var selection: UUID?
  @State private var name = ""
  @State private var attempt: UUID?
  @State private var failure: RemoteServerExplanation?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Add Server…").font(IbudoTheme.swiftUIFont(size: 14, weight: .semibold))
      if let profiles {
        if profiles.isEmpty {
          Text("Create an SSH profile for the other Mac first.").foregroundStyle(IbudoTheme.secondaryText)
        } else {
          LabeledContent("SSH profile") {
            SettingsPopUp(
              selection: selection,
              options: [.option(nil as UUID?, title: "Choose a profile")]
                + profiles.map { .option(Optional($0.id), title: $0.displayName) },
              label: "SSH profile", identifier: "servers.add.profile"
            ) { value in
              selection = value
              failure = nil
            }
          }
          .disabled(attempt != nil)
          TextField("Name", text: $name, prompt: Text("Hostname of the other Mac"))
            .settingsField()
            .disabled(attempt != nil)
        }
      } else if profilesFailed {
        Text("Could not load SSH profiles.").foregroundStyle(IbudoTheme.secondaryText)
      } else {
        ProgressView("Loading SSH profiles…")
      }

      if attempt != nil || failure != nil {
        steps
      }
      if let failure {
        if let profile = profiles?.first(where: { $0.id == selection }) {
          let user = profile.username.map { "\($0)@" } ?? ""
          let port = profile.port.map { ":\($0)" } ?? ""
          LabeledContent("Target", value: "\(user)\(profile.address)\(port)")
        }
        RemoteServerExplanationView(explanation: failure)
      }

      HStack {
        Spacer()
        Button(role: .cancel) {
          attempt = nil
          dismiss()
        } label: {
          Text("Cancel").font(IbudoTheme.swiftUIFont(size: 13))
        }
        if profilesFailed {
          Button {
            Task { await loadProfiles() }
          } label: {
            Text("Retry").font(IbudoTheme.swiftUIFont(size: 13))
          }
          .keyboardShortcut(.defaultAction)
          .buttonStyle(SettingsButtonStyle(tint: IbudoTheme.accent))
        } else {
          Button {
            failure = nil
            attempt = UUID()
          } label: {
            Text(failure == nil ? "Add" : "Retry").font(IbudoTheme.swiftUIFont(size: 13))
          }
          .keyboardShortcut(.defaultAction)
          .buttonStyle(SettingsButtonStyle(tint: IbudoTheme.accent))
          .disabled(selection == nil || attempt != nil)
        }
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .padding(20)
    .frame(width: 440)
    .settingsSheet()
    .task { await loadProfiles() }
    .task(id: attempt) {
      guard attempt != nil, let selection else { return }
      let profile = profiles?.first { $0.id == selection }
      let targetName = profile.map { $0.displayName.isEmpty ? $0.address : $0.displayName }
      let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
      do {
        try await runtime.add(
          profileID: selection, displayName: displayName.isEmpty ? nil : displayName,
          targetName: targetName)
        try Task.checkCancellation()
        dismiss()
      } catch {
        guard !Task.isCancelled else { return }
        failure =
          error as? RemoteServerExplanation ?? RemoteServerExplanation(error: error, remoteName: targetName)
        attempt = nil
      }
    }
  }

  private var steps: some View {
    VStack(alignment: .leading, spacing: 8) {
      if attempt != nil { ProgressView("Adding server…").controlSize(.small) }
      ForEach(Array(RemoteServerPhase.allCases.enumerated()), id: \.element) { index, phase in
        let failedIndex = failure?.phase.flatMap { RemoteServerPhase.allCases.firstIndex(of: $0) }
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

  private func loadProfiles() async {
    profilesFailed = false
    do {
      let loaded = try await runtime.profiles()
      try Task.checkCancellation()
      profiles = loaded
    } catch {
      guard !Task.isCancelled else { return }
      profilesFailed = true
    }
  }
}

struct RenameRemoteServerSheet: View {
  let currentName: String
  let save: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var name: String

  init(currentName: String, save: @escaping (String) -> Void) {
    self.currentName = currentName
    self.save = save
    _name = State(initialValue: currentName)
  }

  var body: some View {
    let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: 16) {
      Text("Rename Server").font(IbudoTheme.swiftUIFont(size: 14, weight: .semibold))
      TextField("Name", text: $name).settingsField()
      HStack {
        Spacer()
        Button(role: .cancel) {
          dismiss()
        } label: {
          Text("Cancel").font(IbudoTheme.swiftUIFont(size: 13))
        }
        Button {
          // Read the field now: the default-action button can keep a closure from an earlier render.
          dismiss()
          save(name.trimmingCharacters(in: .whitespacesAndNewlines))
        } label: {
          Text("Save").font(IbudoTheme.swiftUIFont(size: 13))
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(SettingsButtonStyle(tint: IbudoTheme.accent))
        .disabled(displayName.isEmpty || displayName == currentName)
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .padding(20)
    .frame(width: 340)
    .settingsSheet()
  }
}

struct RemoteServerDetailsSheet: View {
  let runtime: RemoteServersRuntime
  let initialRow: RemoteServerRow
  @Environment(\.dismiss) private var dismiss
  @State private var retrying = false
  @State private var failure: RemoteServerExplanation?

  var body: some View {
    let row = runtime.snapshot?.servers.first(where: { $0.id == initialRow.id })
    VStack(alignment: .leading, spacing: 16) {
      Text("Connection details").font(IbudoTheme.swiftUIFont(size: 14, weight: .semibold))
      LabeledContent("Server", value: row?.displayName ?? initialRow.displayName)
      LabeledContent("Target", value: row?.target ?? initialRow.target ?? "Unavailable")
      if let row {
        let explanation = runtime.explanation(for: row)
        LabeledContent(
          "Status", value: row.status == .connected && explanation != nil ? "Unavailable" : row.status.title)
        if let explanation {
          RemoteServerExplanationView(explanation: explanation)
        }
      } else {
        Text(runtime.loadFailed ? "Could not load servers. Reconnecting…" : "Server unavailable.")
          .foregroundStyle(IbudoTheme.secondaryText)
      }
      if let failure { RemoteServerExplanationView(explanation: failure) }
      HStack {
        Spacer()
        Button(role: .cancel) {
          dismiss()
        } label: {
          Text("Close").font(IbudoTheme.swiftUIFont(size: 13))
        }
        Button {
          retrying = true
          failure = nil
          Task {
            defer { retrying = false }
            do { try await runtime.retry(serverID: initialRow.installationID) } catch {
              failure = RemoteServerExplanation(
                error: error, remoteName: row?.displayName ?? initialRow.displayName)
            }
          }
        } label: {
          Text("Retry").font(IbudoTheme.swiftUIFont(size: 13))
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(SettingsButtonStyle(tint: IbudoTheme.accent))
        .disabled(retrying || row == nil || row?.status == .connecting || row?.status == .off)
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .padding(20)
    .frame(width: 440)
    .settingsSheet()
  }
}

private struct RemoteServerExplanationView: View {
  let explanation: RemoteServerExplanation

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(explanation.message)
      Text(explanation.fix).foregroundStyle(IbudoTheme.secondaryText)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

extension RemoteServerPhase {
  fileprivate var title: String {
    switch self {
    case .connect: "Connect"
    case .findServer: "Find server"
    case .checkVersion: "Check version"
    }
  }
}

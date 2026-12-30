import IbudoAppShell
import IbudoCore
import SwiftUI

struct RemoteServerSSHRouteSheet: View {
  let runtime: RemoteServersRuntime
  let row: RemoteServerRow
  @Environment(\.dismiss) private var dismiss
  @State private var list = SSHProfileList()
  @State private var selection: UUID?
  @State private var attempt: UUID?
  @State private var failure: RemoteServerExplanation?

  /// `chosenProfile` is for tests, which cannot open the profile menu.
  init(runtime: RemoteServersRuntime, row: RemoteServerRow, chosenProfile: UUID? = nil) {
    self.runtime = runtime
    self.row = row
    _selection = State(initialValue: chosenProfile ?? row.profileID)
  }

  var body: some View {
    let isChange = row.profileID != nil
    VStack(alignment: .leading, spacing: 16) {
      Text(
        isChange
          ? "Change SSH Profile for \(row.displayName)" : "Add SSH Route to \(row.displayName)"
      )
      .font(IbudoTheme.swiftUIFont(size: 14, weight: .semibold))
      Text("Used when the network routes don't work. The profile must lead to the same Mac.")
        .foregroundStyle(IbudoTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
      SSHProfileChoice(list: list, selection: selection, identifier: "servers.route.profile") {
        selection = $0
        failure = nil
      }
      .disabled(attempt != nil)

      if attempt != nil || failure != nil {
        RemoteServerSteps(
          phases: [.connect, .findServer, .checkVersion], failed: failure?.phase,
          progress: attempt == nil ? nil : "Checking the profile…")
      }
      if let failure {
        if let profile = list.profile(selection) { SSHProfileTarget(profile: profile) }
        RemoteServerExplanationView(explanation: failure)
      }

      RemoteServerSheetButtons(
        title: failure != nil ? "Retry" : isChange ? "Save" : "Add",
        isEnabled: list.profile(selection) != nil && selection != row.profileID && attempt == nil,
        reload: list.failed ? { Task { await list.load(runtime) } } : nil,
        cancel: {
          attempt = nil
          dismiss()
        },
        submit: {
          failure = nil
          attempt = UUID()
        })
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .padding(20)
    .frame(width: 440)
    .settingsSheet()
    .task { await list.load(runtime) }
    .task(id: attempt) {
      if attempt != nil { await save() }
    }
  }

  private func save() async {
    guard let selection else { return }
    do {
      try await runtime.setProfile(selection, for: row.id)
      try Task.checkCancellation()
      dismiss()
    } catch {
      guard !Task.isCancelled else { return }
      failure = RemoteServerExplanation(
        error: error, viewerName: runtime.snapshot?.local.hostname, remoteName: row.displayName,
        context: .sshRoute)
      attempt = nil
    }
  }
}

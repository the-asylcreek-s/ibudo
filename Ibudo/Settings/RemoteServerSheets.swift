import IbudoAppShell
import IbudoCore
import SwiftUI

struct AddRemoteServerSheet: View {
  private enum Way { case code, profile }

  let runtime: RemoteServersRuntime
  @Environment(\.dismiss) private var dismiss
  @State private var chosenWay = Way.code
  @State private var address = ""
  @State private var code = ""
  @State private var list = SSHProfileList()
  @State private var selection: UUID?
  @State private var name = ""
  @State private var attempt: UUID?
  @State private var failure: RemoteServerExplanation?

  /// `chosenProfile` is for tests, which cannot open the profile menu.
  init(runtime: RemoteServersRuntime, chosenProfile: UUID? = nil) {
    self.runtime = runtime
    _selection = State(initialValue: chosenProfile)
  }

  private var hasNetwork: Bool { !runtime.networkAccess.isUnsupported }
  private var way: Way { hasNetwork ? chosenWay : .profile }
  private var typedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var isComplete: Bool {
    switch way {
    case .code: !typedAddress.isEmpty && PairingCode.isComplete(code)
    case .profile: selection != nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Link a Server").font(IbudoTheme.swiftUIFont(size: 14, weight: .semibold))
      if hasNetwork {
        SettingsSegments(
          selection: way, segments: [(Way.code, "Code"), (Way.profile, "SSH profile")],
          label: "Link using", identifier: "servers.add.way"
        ) { chosen in
          chosenWay = chosen
          failure = nil
        }
        .disabled(attempt != nil)
      }
      switch way {
      case .code:
        Text(
          "On the other Mac, open Settings → Servers, allow connections over the network "
            + "and choose Link a Device."
        )
        .foregroundStyle(IbudoTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        RemoteServerCodeFields(address: $address, code: $code, name: $name)
          .disabled(attempt != nil)
      case .profile:
        SSHProfileChoice(list: list, selection: selection) {
          selection = $0
          failure = nil
        }
        .disabled(attempt != nil)
        if list.profiles?.isEmpty == false {
          TextField(
            "Name", text: $name,
            prompt: Text("Hostname of the other Mac").foregroundStyle(IbudoTheme.tertiaryText)
          )
          .settingsField()
          .disabled(attempt != nil)
        }
      }

      if attempt != nil || failure != nil {
        RemoteServerSteps(
          phases: way == .code
            ? [.connect, .pair, .checkVersion] : [.connect, .findServer, .checkVersion],
          failed: failure?.phase, isRunning: attempt != nil)
      }
      if let failure {
        if way == .profile, let profile = list.profile(selection) {
          SSHProfileTarget(profile: profile)
        }
        RemoteServerExplanationView(explanation: failure)
      }

      RemoteServerSheetButtons(
        title: failure == nil ? "Link" : "Retry", isEnabled: isComplete && attempt == nil,
        reload: way == .profile && list.failed ? { Task { await list.load(runtime) } } : nil,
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
    .onChange(of: [address, code, name]) { failure = nil }
    .task { await list.load(runtime) }
    .task(id: attempt) {
      if attempt != nil { await add() }
    }
  }

  private func add() async {
    let typedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let displayName = typedName.isEmpty ? nil : typedName
    let profile = list.profile(selection)
    let targetName =
      switch way {
      case .code: typedName.isEmpty ? typedAddress : typedName
      case .profile: profile.map { $0.displayName.isEmpty ? $0.address : $0.displayName }
      }
    do {
      switch way {
      case .code:
        try await runtime.add(address: typedAddress, code: code, displayName: displayName)
      case .profile:
        guard let selection else { return }
        try await runtime.add(
          profileID: selection, displayName: displayName, targetName: targetName)
      }
      try Task.checkCancellation()
      dismiss()
    } catch {
      guard !Task.isCancelled else { return }
      failure =
        error as? RemoteServerExplanation
        ?? RemoteServerExplanation(
          error: error, viewerName: runtime.snapshot?.local.hostname, remoteName: targetName,
          context: way == .code ? .addByCode : .general)
      attempt = nil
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
    // Retry on a healthy link would drop it, and Return presses this button.
    let isHealthy = row.map { $0.status == .connected && runtime.explanation(for: $0) == nil }
    VStack(alignment: .leading, spacing: 16) {
      Text("Connection details").font(IbudoTheme.swiftUIFont(size: 14, weight: .semibold))
      LabeledContent("Server", value: row?.displayName ?? initialRow.displayName)
      // A Mac added with a code has neither.
      if let profile = row?.profileLabel ?? initialRow.profileLabel {
        LabeledContent("SSH profile", value: profile)
      }
      if let target = row?.target ?? initialRow.target {
        LabeledContent("Target", value: target)
      }
      if let row {
        let explanation = runtime.explanation(for: row)
        LabeledContent(
          "Status",
          value: row.status == .connected && explanation != nil ? "Unavailable" : row.status.title)
        if let version = row.serverVersion {
          LabeledContent("Server version", value: version)
        }
        if let version = row.protocolVersion {
          LabeledContent("Protocol", value: "\(version)")
        }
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
        .disabled(
          retrying || isHealthy != false || row?.status == .connecting || row?.status == .off)
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .padding(20)
    .frame(width: 440)
    .settingsSheet()
  }
}

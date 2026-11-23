import AppKit
import IbudoCore
import SwiftUI

struct ServersSettingsView: View {
  let runtime: RemoteServersRuntime
  @Binding var showsAddServer: Bool
  @State private var details: RemoteServerRow?
  @State private var removal: RemoteServerRow?
  @State private var pending: Set<UUID> = []
  @State private var failure: RemoteServerExplanation?
  @State private var loginStartup: ServerLoginStartup?

  var body: some View {
    Section("This Mac") {
      if let local = runtime.snapshot?.local {
        LabeledContent("Hostname", value: local.hostname)
        LabeledContent("Protocol version", value: String(local.protocolVersion))
      } else if runtime.loadFailed {
        Text("Could not load servers. Reconnecting…").foregroundStyle(.secondary)
      } else {
        ProgressView("Loading servers…")
      }
      if let loginStartup {
        loginControl(loginStartup)
      }
    }
    .onAppear {
      if loginStartup == nil {
        loginStartup = .forCurrentApp()
      } else {
        loginStartup?.refresh()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      loginStartup?.refresh()
    }

    Section("Remote servers") {
      ForEach(runtime.snapshot?.servers ?? []) { row in
        serverRow(row)
      }
      Button("Add Server…") { showsAddServer = true }
    }
    .sheet(item: $details) { row in
      RemoteServerDetailsSheet(runtime: runtime, initialRow: row)
    }
    .alert(
      "Remove server?", isPresented: presented($removal), presenting: removal
    ) { row in
      Button("Remove", role: .destructive) { change(row) { try await runtime.remove(row.id) } }
      Button("Cancel", role: .cancel) {}
    } message: { row in
      Text("\(row.displayName) will be forgotten on this Mac only.")
    }
    .alert(
      failure?.message ?? "", isPresented: presented($failure), presenting: failure
    ) { _ in
      Button("OK", role: .cancel) {}
    } message: { failure in
      Text(failure.fix)
    }
  }

  @ViewBuilder
  private func loginControl(_ startup: ServerLoginStartup) -> some View {
    let enabled = switch startup.status {
    case .enabled, .requiresApproval: true
    case .notRegistered, .unavailable: false
    }
    let unavailableReason: String? = if case .unavailable(let reason) = startup.status {
      reason
    } else {
      nil
    }
    Toggle(
      isOn: Binding(get: { enabled }, set: { loginStartup?.setEnabled($0) })
    ) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Start Ibudo server at login")
        Text("Other Macs can connect after you log in, even when Ibudo is closed.")
          .foregroundStyle(.secondary)
      }
    }
    .disabled(unavailableReason != nil)
    if let unavailableReason {
      Text(unavailableReason).foregroundStyle(.secondary)
    }
    if case .requiresApproval = startup.status {
      LabeledContent("Approval required") {
        Button("Open Login Items") { startup.service.openLoginItems() }
      }
    }
    if let errorMessage = startup.errorMessage {
      Text(errorMessage).foregroundStyle(.red)
    }
  }

  private func serverRow(_ row: RemoteServerRow) -> some View {
    LabeledContent {
      HStack {
        if row.status == .offline || runtime.explanation(for: row) != nil {
          Button(row.status == .connected ? "Unavailable" : row.status.title) { details = row }
            .accessibilityHint("Show connection details")
        } else {
          Text(row.status.title).foregroundStyle(.secondary)
        }
        Button("Retry") { change(row) { try await runtime.retry(serverID: row.installationID) } }
          .disabled(row.status == .connecting || pending.contains(row.id))
        Button("Remove", role: .destructive) { removal = row }
          .disabled(pending.contains(row.id))
      }
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(row.displayName)
        Text(row.profileLabel.map { "SSH profile: \($0)" } ?? "SSH profile unavailable")
          .foregroundStyle(.secondary)
        Text(row.protocolVersion.map { "Protocol version \($0)" } ?? "Protocol version unavailable")
          .foregroundStyle(.secondary)
      }
    }
  }

  private func change(
    _ row: RemoteServerRow, operation: @escaping @MainActor () async throws -> Void
  ) {
    guard pending.insert(row.id).inserted else { return }
    Task {
      defer { pending.remove(row.id) }
      do { try await operation() } catch {
        failure = RemoteServerExplanation(error: error, remoteName: row.displayName)
      }
    }
  }

  private func presented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(
      get: { value.wrappedValue != nil },
      set: { if !$0 { value.wrappedValue = nil } })
  }
}

extension RemoteServerStatus {
  var title: String {
    switch self {
    case .connecting: "Connecting"
    case .connected: "Connected"
    case .offline: "Offline"
    }
  }
}

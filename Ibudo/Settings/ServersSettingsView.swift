import IbudoCore
import SwiftUI

struct ServersSettingsView: View {
  let runtime: RemoteServersRuntime
  @Binding var showsAddServer: Bool
  @State private var details: RemoteServerRow?
  @State private var removal: RemoteServerRow?
  @State private var pending: Set<UUID> = []
  @State private var failure: RemoteServerExplanation?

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
      do { try await operation() } catch { failure = RemoteServerExplanation(error: error) }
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

import IbudoAppShell
import IbudoCore
import SwiftUI

/// The switch that lets other devices connect to this Mac, and where they can reach it.
struct NetworkAccessRows: View {
  let runtime: NetworkAccessRuntime

  var body: some View {
    if let state = runtime.state {
      Toggle(isOn: Binding(get: { runtime.isEnabled }, set: { runtime.setEnabled($0) })) {
        VStack(alignment: .leading, spacing: 3) {
          Text("Allow connections over the network")
          SettingsHelpText("Linked devices can use this Mac's terminals as you.")
        }
      }
      .disabled(runtime.isSaving)
      .accessibilityIdentifier("servers.network.allow")
      if let failure = runtime.switchFailure {
        Text(failure).foregroundStyle(IbudoTheme.error)
      }
      if state.enabled {
        ForEach(state.addresses, id: \.address) { address in
          LabeledContent(address.kind.title) {
            Text(address.address).textSelection(.enabled)
              .accessibilityIdentifier("servers.network.address")
          }
        }
      }
    }
  }
}

struct PairedDevicesSection: View {
  let runtime: NetworkAccessRuntime
  @State private var removal: PairedDevice?

  var body: some View {
    // A device can be removed without letting it back in first.
    if let state = runtime.state, state.enabled || !state.devices.isEmpty {
      Section {
        ForEach(state.devices) { device in
          row(device)
        }
        if state.enabled { pairButton }
      } header: {
        header(isEnabled: state.enabled)
      }
    }
  }

  // The sheet and alerts hang on the header: on the section, every row would present them.
  private func header(isEnabled: Bool) -> some View {
    SettingsSectionHeader(
      "Linked devices",
      help: isEnabled
        ? "They can open this Mac." : "They can open this Mac when you allow connections."
    )
    .sheet(
      isPresented: Binding(
        get: { runtime.pairing != nil }, set: { if !$0 { runtime.closePairing() } })
    ) {
      PairDeviceSheet(runtime: runtime)
    }
    .alert(
      "Remove \(removal?.name ?? "")?",
      isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
      presenting: removal
    ) { device in
      Button("Remove", role: .destructive) { runtime.remove(device) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(
        "It can no longer open this Mac over the network, and needs a new code to come back. "
          + "If it can log in over SSH, it still can.")
    }
    .alert(
      runtime.removalFailure ?? "",
      isPresented: Binding(
        get: { runtime.removalFailure != nil },
        set: { if !$0 { runtime.removalFailure = nil } })
    ) {
      Button("OK", role: .cancel) {}
    }
  }

  private func row(_ device: PairedDevice) -> some View {
    HStack(spacing: 10) {
      serverDeviceTile(reportedKind: device.deviceKind)
        .accessibilityHidden(true)
      serverSummary(
        name: device.name, metadata: runtime.summary(of: device),
        statusColor: device.connected ? IbudoTheme.success : nil)
      Button {
        removal = device
      } label: {
        Text("Remove…").font(IbudoTheme.swiftUIFont(size: 13))
      }
      .accessibilityLabel("Remove \(device.name)")
      .accessibilityIdentifier("servers.devices.remove")
    }
    .padding(.vertical, 6)
  }

  private var pairButton: some View {
    Button {
      runtime.openPairing()
    } label: {
      Label("Link a Device…", systemImage: "plus")
        .foregroundStyle(IbudoTheme.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("servers.devices.pair")
  }
}

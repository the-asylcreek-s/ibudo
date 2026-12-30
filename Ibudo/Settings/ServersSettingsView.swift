import AppKit
import IbudoAppShell
import IbudoCore
import SwiftUI

struct ServersSettingsView: View {
  let runtime: RemoteServersRuntime
  @Binding var showsAddServer: Bool
  @State private var details: RemoteServerRow?
  @State private var renaming: RemoteServerRow?
  @State private var removal: RemoteServerRow?
  @State private var sshRoute: RemoteServerRow?
  @State private var openRoutes: Set<UUID> = []
  @State private var pending: Set<UUID> = []
  @State private var failure: RemoteServerExplanation?
  @State private var loginStartup: ServerLoginStartup?

  var body: some View {
    Section {
      if let local = runtime.snapshot?.local {
        HStack(spacing: 10) {
          serverDeviceTile(reportedKind: local.deviceKind)
            .accessibilityHidden(true)
          serverSummary(
            name: local.hostname,
            metadata: [
              local.serverVersion.map { "Server \($0)" }, "Protocol \(local.protocolVersion)",
            ].compactMap { $0 }.joined(separator: " · "))
        }
        .padding(.vertical, 6)
      } else if runtime.loadFailed {
        Text("Could not load servers. Reconnecting…").foregroundStyle(IbudoTheme.secondaryText)
      } else {
        ProgressView("Loading servers…")
      }
      if let loginStartup {
        loginControl(loginStartup)
      }
      NetworkAccessRows(runtime: runtime.networkAccess)
    } header: {
      SettingsSectionHeader("This Mac")
        .task(id: runtime.identity) { await runtime.networkAccess.observe() }
    }
    .onAppear {
      if loginStartup == nil {
        loginStartup = .forCurrentApp()
      } else {
        loginStartup?.refresh()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      loginStartup?.refresh()
    }

    PairedDevicesSection(runtime: runtime.networkAccess)

    Section {
      let servers = runtime.snapshot?.servers ?? []
      let palette = runtime.snapshot?.colorPalette?.compactMap(RemoteServerColor.init(hex:)) ?? []
      if servers.isEmpty {
        Text("No remote servers yet.").foregroundStyle(IbudoTheme.secondaryText)
      }
      ForEach(servers) { row in
        let isOpen = openRoutes.contains(row.id)
        RemoteServerSettingsRow(
          row: row,
          palette: palette,
          isUnavailable: row.isEnabled && row.status == .connected
            && runtime.explanation(for: row) != nil,
          isPending: pending.contains(row.id),
          isOpen: isOpen,
          toggleRoutes: { openRoutes.formSymmetricDifference([row.id]) },
          rename: { renaming = row },
          saveColor: { color in change(row) { try await runtime.setColor(color, for: row.id) } },
          setEnabled: { enabled in
            change(row) { try await runtime.setEnabled(enabled, id: row.id) }
          },
          retry: { change(row) { try await runtime.retry(serverID: row.installationID) } },
          showDetails: { details = row },
          remove: { removal = row }
        )
        if isOpen {
          RemoteServerRouteRows(
            row: row, isPending: pending.contains(row.id),
            chooseProfile: { sshRoute = row },
            removeRoute: { change(row) { try await runtime.removeProfile(for: row.id) } })
        }
      }
      addServerRow
    } header: {
      SettingsSectionHeader("Remote servers")
    }
  }

  // The sheets and alerts hang on this one row: on the section, every row would present them.
  private var addServerRow: some View {
    Button {
      showsAddServer = true
    } label: {
      Label("Add Server…", systemImage: "plus")
        .foregroundStyle(IbudoTheme.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .sheet(item: $details) { row in
      RemoteServerDetailsSheet(runtime: runtime, initialRow: row)
    }
    .sheet(item: $renaming) { row in
      RenameRemoteServerSheet(currentName: row.displayName) { displayName in
        change(row) { try await runtime.rename(displayName, id: row.id) }
      }
    }
    .sheet(item: $sshRoute) { row in
      RemoteServerSSHRouteSheet(runtime: runtime, row: row)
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
    let enabled =
      switch startup.status {
      case .enabled, .requiresApproval: true
      case .notRegistered, .unavailable: false
      }
    let unavailableReason: String? =
      if case .unavailable(let reason) = startup.status {
        reason
      } else {
        nil
      }
    Toggle(
      isOn: Binding(get: { enabled }, set: { loginStartup?.setEnabled($0) })
    ) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Start ibùdó server at login")
        SettingsHelpText("Other Macs can connect after you log in, even when ibùdó is closed.")
      }
    }
    .disabled(unavailableReason != nil)
    if let unavailableReason {
      SettingsHelpText(unavailableReason)
    }
    if case .requiresApproval = startup.status {
      LabeledContent {
        Button {
          startup.service.openLoginItems()
        } label: {
          Text("Open Login Items").font(IbudoTheme.swiftUIFont(size: 13))
        }
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          Text("Waiting for approval").foregroundStyle(IbudoTheme.warning)
          SettingsHelpText(
            "macOS needs your approval before ibùdó can run in the background. "
              + "Turn on ibùdó in System Settings → General → Login Items & Extensions.")
        }
      }
    }
    if let errorMessage = startup.errorMessage {
      Text(errorMessage).foregroundStyle(IbudoTheme.error)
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

private struct RemoteServerSettingsRow: View {
  let row: RemoteServerRow
  let palette: [RemoteServerColor]
  let isUnavailable: Bool
  let isPending: Bool
  let isOpen: Bool
  let toggleRoutes: () -> Void
  let rename: () -> Void
  let saveColor: (RemoteServerColor) -> Void
  let setEnabled: (Bool) -> Void
  let retry: () -> Void
  let showDetails: () -> Void
  let remove: () -> Void
  @State private var showsColorPicker = false
  @State private var draft = Color.clear

  private var color: RemoteServerColor? { row.color.flatMap(RemoteServerColor.init(hex:)) }

  private var statusColor: Color {
    switch row.status {
    case .connecting: IbudoTheme.warning
    case .connected: isUnavailable ? IbudoTheme.error : IbudoTheme.success
    case .offline: IbudoTheme.error
    case .off: IbudoTheme.tertiaryText
    }
  }

  var body: some View {
    HStack(spacing: 10) {
      if !row.routes.isEmpty {
        RemoteServerRoutesArrow(name: row.displayName, isOpen: isOpen, toggle: toggleRoutes)
      }
      if palette.isEmpty {
        deviceTile.accessibilityHidden(true)
      } else {
        Button(action: showColorPicker) { deviceTile }
          .buttonStyle(.plain)
          .accessibilityLabel("Change colour for \(row.displayName)")
          .popover(isPresented: $showsColorPicker) { colorPicker }
          .disabled(isPending)
      }
      serverSummary(
        name: row.displayName, metadata: row.statusLine(isUnavailable: isUnavailable),
        statusColor: statusColor)
      if row.isEnabled && (row.status == .offline || isUnavailable) {
        Button(action: retry) {
          Text("Retry").font(IbudoTheme.swiftUIFont(size: 13))
        }
        .disabled(isPending)
      }
      Toggle(
        "Enable \(row.displayName)",
        isOn: Binding(get: { row.isEnabled }, set: setEnabled)
      )
      .labelsHidden()
      .disabled(isPending)
      IbudoMenuButton(items: {
        var items: [IbudoMenuItem] = [
          .action(title: "Rename…", isEnabled: !isPending, action: rename),
          .action(
            title: "Change Colour…",
            isEnabled: !palette.isEmpty && !isPending,
            action: showColorPicker
          ),
        ]
        items.append(.action(title: "Show Details…", action: showDetails))
        items.append(.separator)
        items.append(
          .action(title: "Remove…", isEnabled: !isPending, action: remove))
        return items
      }) {
        Label("Actions for \(row.displayName)", systemImage: "ellipsis")
          .labelStyle(.iconOnly)
          .frame(width: 22, height: 22)
      }
      .fixedSize()
    }
    .padding(.vertical, 6)
  }

  private var deviceTile: some View {
    serverDeviceTile(
      reportedKind: row.deviceKind, color: color?.swiftUIColor,
      glyph: color.map { $0.usesDarkText ? .black : .white })
  }

  private func showColorPicker() {
    draft = color?.swiftUIColor ?? palette.first?.swiftUIColor ?? .gray
    showsColorPicker = true
  }

  private var colorPicker: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        ForEach(palette, id: \.hex) { preset in
          Button {
            draft = preset.swiftUIColor
          } label: {
            Circle()
              .fill(preset.swiftUIColor)
              .overlay {
                if preset == draftColor {
                  Circle().strokeBorder(IbudoTheme.primaryText, lineWidth: 2)
                }
              }
              .frame(width: 20, height: 20)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Preset \(preset.hex)")
          .accessibilityAddTraits(preset == draftColor ? .isSelected : [])
        }
      }
      ColorPicker("Custom colour", selection: $draft, supportsOpacity: false)
      Button {
        guard let draftColor else { return }
        saveColor(draftColor)
        showsColorPicker = false
      } label: {
        Text("Save").font(IbudoTheme.swiftUIFont(size: 12))
      }
      .disabled(draftColor == nil || draftColor == color)
    }
    .font(IbudoTheme.swiftUIFont(size: 12))
    .padding(12)
  }

  private var draftColor: RemoteServerColor? {
    guard let rgb = NSColor(draft).usingColorSpace(.extendedSRGB) else { return nil }
    return RemoteServerColor(
      red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
  }
}

@MainActor func serverDeviceTile(
  reportedKind: String?, color: Color? = nil, glyph: Color? = nil
) -> some View {
  Image(systemName: ServerDeviceKind(reported: reportedKind).symbolName)
    .font(IbudoTheme.iconFont(size: 16, weight: .medium))
    .foregroundStyle(glyph ?? IbudoTheme.primaryText)
    .frame(width: 32, height: 32)
    .background(color ?? SettingsStyle.controlFill, in: RoundedRectangle(cornerRadius: 7))
}

@MainActor func serverSummary(name: String, metadata: String, statusColor: Color? = nil) -> some View {
  VStack(alignment: .leading, spacing: 3) {
    Text(name).font(IbudoTheme.swiftUIFont(size: 13, weight: .semibold)).lineLimit(1).help(name)
    HStack(spacing: 5) {
      if let statusColor {
        Circle().fill(statusColor).frame(width: 6, height: 6)
          .accessibilityHidden(true)
      }
      Text(metadata)
        .font(IbudoTheme.swiftUIFont(size: 12))
        .foregroundStyle(IbudoTheme.secondaryText)
        .lineLimit(1)
    }
    .help(metadata)
  }
  .frame(maxWidth: .infinity, alignment: .leading)
}

extension RemoteServerStatus {
  var title: String {
    switch self {
    case .connecting: "Connecting"
    case .connected: "Connected"
    case .offline: "Offline"
    case .off: "Off"
    }
  }
}

extension RemoteServerRow {
  /// Whether the other Mac refuses this one. Only then does the server stop retrying, as long as
  /// there is no SSH profile to try.
  var needsNewCode: Bool { reason?.code == "not_paired" && profileID == nil }

  /// The second line of the server's row. `isUnavailable`: connected, but its workspace is not.
  func statusLine(isUnavailable: Bool) -> String {
    switch status {
    case .connected:
      if isUnavailable { return "Unavailable" }
      return [status.title, route?.title].compactMap { $0 }.joined(separator: " · ")
    case .offline:
      return "\(status.title) · \(needsNewCode ? "Not paired" : "Retrying")"
    case .connecting, .off:
      return status.title
    }
  }
}

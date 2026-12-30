import IbudoAppShell
import IbudoCore
import SwiftUI

struct PairDeviceSheet: View {
  let runtime: NetworkAccessRuntime

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Pair a Device").font(IbudoTheme.swiftUIFont(size: 14, weight: .semibold))
      Text("On the other device, choose Add Server and enter this address and code.")
        .fixedSize(horizontal: false, vertical: true)
      // Each tick reads the clock again, for the countdown and for expiry.
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        VStack(alignment: .leading, spacing: 16) { content }
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .padding(20)
    .frame(width: 440)
    .settingsSheet()
    .onDisappear { runtime.closePairing() }
  }

  @ViewBuilder private var content: some View {
    switch runtime.pairing?.step {
    case .code(let code):
      if let seconds = runtime.secondsLeft(for: code) {
        codeBlock(code)
        buttons {
          timeLeft(seconds)
          button("Copy Link", identifier: "servers.pair.copy") { runtime.copyLink() }
        }
      } else {
        expired
      }
    case .expired:
      expired
    case .used:
      ended("This code no longer works.")
    case .failed(let reason):
      ended(reason, color: IbudoTheme.error)
    case .starting, nil:
      ProgressView().controlSize(.small).frame(maxWidth: .infinity)
      buttons {}
    }
  }

  private var expired: some View { ended("This code has expired.") }

  @ViewBuilder private func ended(_ reason: String, color: Color? = nil) -> some View {
    Text(reason).foregroundStyle(color ?? IbudoTheme.primaryText)
    buttons {
      button("New Code", identifier: "servers.pair.new") { runtime.requestCode() }
    }
  }

  @ViewBuilder private func codeBlock(_ code: NetworkPairingCode) -> some View {
    let groups = stride(from: 0, to: code.code.count, by: 4).map {
      String(code.code.dropFirst($0).prefix(4))
    }
    Text(groups.joined(separator: "-"))
      .font(IbudoTheme.swiftUICodeFont(offset: 14, weight: .semibold))
      .foregroundStyle(IbudoTheme.accent)
      .lineLimit(1)
      .minimumScaleFactor(0.5)
      .accessibilityLabel(
        "Code: "
          + groups.map { $0.map(String.init).joined(separator: " ") }.joined(separator: ", ")
      )
      .accessibilityIdentifier("servers.pair.code")
      .padding(.vertical, 16)
      .padding(.horizontal, 6)
      .frame(maxWidth: .infinity)
      .background(SettingsStyle.sampleFill, in: .rect(cornerRadius: SettingsStyle.cardRadius))
    LabeledContent("Address") {
      let addresses = runtime.state?.addresses ?? []
      let shown = runtime.address(for: code)
      if addresses.count > 1, let kind = addresses.first(where: { $0.address == shown })?.kind {
        addressMenu(addresses, shown: shown, kind: kind)
      } else {
        Text(shown).textSelection(.enabled)
          .accessibilityIdentifier("servers.pair.address")
      }
    }
  }

  private func addressMenu(
    _ addresses: [NetworkAddress], shown: String, kind: RemoteServerRoute
  ) -> some View {
    IbudoMenuButton(
      opensAtSelection: true,
      items: {
        addresses.map { address in
          .action(
            title: address.address, isSelected: address.address == shown,
            trailingDetail: address.kind.title
          ) { runtime.pickAddress(address.address) }
        }
      }
    ) {
      HStack(spacing: IbudoTheme.scaled(7)) {
        Text(shown)
        Text(kind.title).foregroundStyle(IbudoTheme.secondaryText)
        Image(systemName: "chevron.down")
          .font(IbudoTheme.iconFont(size: 8, weight: .semibold))
          .foregroundStyle(IbudoTheme.secondaryText)
      }
      .padding(.horizontal, IbudoTheme.scaled(9))
      .frame(minHeight: IbudoTheme.scaled(27))
      .background(SettingsStyle.controlFill, in: .rect(cornerRadius: 7))
    }
    .accessibilityLabel("Address")
    .accessibilityValue("\(shown), \(kind.title)")
    .accessibilityIdentifier("servers.pair.address")
  }

  private func timeLeft(_ seconds: Int) -> some View {
    Text("Works once · \(String(format: "%d:%02d", seconds / 60, seconds % 60)) left")
      .foregroundStyle(IbudoTheme.secondaryText)
      .accessibilityLabel("Works once, \(Self.spokenTimeLeft(seconds))")
      .accessibilityIdentifier("servers.pair.timeLeft")
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Changes once a minute, so VoiceOver does not repeat it every second.
  static func spokenTimeLeft(_ seconds: Int) -> String {
    if seconds < 60 { return "less than a minute left" }
    let minutes = (seconds + 59) / 60
    return minutes == 1 ? "1 minute left" : "\(minutes) minutes left"
  }

  private func buttons(@ViewBuilder leading: () -> some View) -> some View {
    HStack {
      Spacer(minLength: 0)
      leading()
      button("Done", identifier: "servers.pair.done") { runtime.closePairing() }
        .keyboardShortcut(.cancelAction)
        .buttonStyle(SettingsButtonStyle(tint: IbudoTheme.accent))
    }
  }

  private func button(
    _ title: String, identifier: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title).font(IbudoTheme.swiftUIFont(size: 13))
    }
    .accessibilityIdentifier(identifier)
  }
}

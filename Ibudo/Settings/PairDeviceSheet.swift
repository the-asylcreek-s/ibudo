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
        codeBlock(code, seconds: seconds)
        buttons {
          button("Copy Link", identifier: "servers.pair.copy") { runtime.copyLink() }
        }
      } else {
        ended("This code has expired.")
      }
    case .used:
      ended("This code no longer works.")
    case .failed(let reason):
      ended(reason, color: IbudoTheme.error)
    case .starting, nil:
      ProgressView().controlSize(.small).frame(maxWidth: .infinity)
      buttons {}
    }
  }

  @ViewBuilder private func ended(_ reason: String, color: Color? = nil) -> some View {
    Text(reason).foregroundStyle(color ?? IbudoTheme.primaryText)
    buttons {
      button("New Code", identifier: "servers.pair.new") { runtime.requestCode() }
    }
  }

  private func codeBlock(_ code: NetworkPairingCode, seconds: Int) -> some View {
    let groups = stride(from: 0, to: code.code.count, by: 4).map {
      String(code.code.dropFirst($0).prefix(4))
    }
    let time = String(format: "%d:%02d", seconds / 60, seconds % 60)
    return VStack(spacing: 8) {
      Text(groups.joined(separator: "-"))
        .font(IbudoTheme.swiftUICodeFont(offset: 14, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .accessibilityLabel(
          "Code: "
            + groups.map { $0.map(String.init).joined(separator: " ") }.joined(separator: ", ")
        )
        .accessibilityIdentifier("servers.pair.code")
      Text(code.address)
        .accessibilityIdentifier("servers.pair.address")
      Text("Works once · \(time) left")
        .foregroundStyle(IbudoTheme.secondaryText)
        .accessibilityLabel("Works once, \(Self.spokenTimeLeft(seconds))")
        .accessibilityIdentifier("servers.pair.timeLeft")
    }
    .frame(maxWidth: .infinity)
  }

  /// Changes once a minute, so VoiceOver does not repeat it every second.
  static func spokenTimeLeft(_ seconds: Int) -> String {
    if seconds < 60 { return "less than a minute left" }
    let minutes = (seconds + 59) / 60
    return minutes == 1 ? "1 minute left" : "\(minutes) minutes left"
  }

  private func buttons(@ViewBuilder action: () -> some View) -> some View {
    HStack {
      Spacer()
      action()
      button("Done", identifier: "servers.pair.done") { runtime.closePairing() }
        .keyboardShortcut(.cancelAction)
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

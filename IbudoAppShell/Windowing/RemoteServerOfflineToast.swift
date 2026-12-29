import SwiftUI

/// The Mac whose workspace is on screen but cut off.
public struct RemoteServerOfflineNotice: Equatable, Sendable {
  public let name: String
  /// Why a Mac that answers can't show its workspace. Trying again alone does not fix that.
  public let problem: String?
  /// A reconnect the user asked for, or a load of the workspace, is under way.
  public let isReconnecting: Bool

  public init(name: String, problem: String? = nil, isReconnecting: Bool) {
    self.name = name
    self.problem = problem
    self.isReconnecting = isReconnecting
  }
}

struct RemoteServerOfflineToastCard: View {
  let notice: RemoteServerOfflineNotice
  let reconnect: () -> Void
  /// A refused attempt ends at once; this keeps the press visible.
  @State private var wasPressed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("\(notice.name) is \(notice.problem == nil ? "offline" : "unavailable")")
        .font(IbudoTheme.swiftUIFont(size: 12.5, weight: .semibold))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(1)
        .truncationMode(.middle)
      Text(
        "\(notice.problem ?? "ibùdó keeps trying to reconnect.") Your panes stay as they were."
      )
      .font(IbudoTheme.swiftUIFont(size: 11.5))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, 4)
      .padding(.bottom, 10)
      HStack(spacing: 7) {
        Spacer(minLength: 0)
        if notice.isReconnecting || wasPressed {
          ProgressView().controlSize(.mini)
          Text("Reconnecting…")
            .font(IbudoTheme.swiftUIFont(size: 11.5))
            .foregroundStyle(AppChromeStyle.secondaryText)
        } else {
          ToastPrimaryButton(title: "Reconnect Now") {
            wasPressed = true
            reconnect()
          }
          .accessibilityIdentifier("ibudo-remote-server-offline-reconnect")
        }
      }
      .frame(height: IbudoTheme.scaled(24))
    }
    .frame(maxWidth: IbudoTheme.scaled(336))
    .toastCard(borderColor: IbudoTheme.foreground.opacity(0.16))
    .task(id: wasPressed) {
      guard wasPressed else { return }
      try? await Task.sleep(for: .milliseconds(800))
      wasPressed = false
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ibudo-remote-server-offline-toast")
  }
}

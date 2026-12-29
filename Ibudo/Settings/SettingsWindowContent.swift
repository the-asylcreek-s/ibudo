import Bonsplit
import IbudoAppShell
import SwiftUI

/// The Settings window: the categories down the whole left side, and the open page under its title.
struct SettingsWindowContent: View {
  let configuration: AppConfigurationOwner
  let navigation: SettingsNavigationModel
  let remoteServers: RemoteServersRuntime?
  let routing: CommandRoutingRuntime?
  let sidebar: SettingsSidebarController

  static var sidebarWidth: CGFloat { IbudoTheme.scaled(232) }

  var body: some View {
    HStack(spacing: 0) {
      SettingsSidebar(controller: sidebar).frame(width: Self.sidebarWidth)
        .background(SettingsStyle.sidebarFill)
      SettingsStyle.line.frame(width: 1).accessibilityHidden(true)
      VStack(spacing: 0) {
        Text(navigation.title).font(IbudoTheme.swiftUIFont(size: 16, weight: .bold)).lineLimit(1)
          .foregroundStyle(IbudoTheme.foreground)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, SettingsStyle.margin + 2)
          .frame(height: SettingsStyle.titleHeight)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("settings.title")
        SettingsRootView(
          configuration: configuration, navigation: navigation, remoteServers: remoteServers,
          routing: routing)
      }
    }
    .overlay(alignment: .top) { titleBar }
    .background(SettingsStyle.pageFill)
    .background { SettingsWindowBackground() }
  }

  /// The content reaches under the title bar and takes its clicks, so it moves and zooms the window.
  private var titleBar: some View {
    Color.clear.frame(height: SettingsStyle.titleHeight).contentShape(Rectangle())
      .gesture(WindowDragGesture()).allowsWindowActivationEvents(true)
      .simultaneousGesture(
        TapGesture(count: 2).onEnded { navigation.window?.performTitlebarDoubleClickAction() }
      )
      .accessibilityHidden(true)
  }
}

private struct SettingsSidebar: NSViewControllerRepresentable {
  let controller: SettingsSidebarController

  func makeNSViewController(context: Context) -> SettingsSidebarController { controller }
  func updateNSViewController(_: SettingsSidebarController, context: Context) {}
}

import IbudoAppShell
import SwiftUI

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController = WindowAppearanceController()
  private let commandRoutingRuntime: CommandRoutingRuntime?

  init() {
    let configuration = ConfigurationLaunchBootstrap.bootstrap()
    StorageLaunchBootstrap.bootstrap()
    commandRoutingRuntime = CommandRoutingLaunchBootstrap.runtime(
      load: { try CommandRoutingLaunchBootstrap.runtime(configuration: configuration) }
    )
  }

  var body: some Scene {
    WindowGroup {
      MainWindowView { window in
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
        CommandRoutingLaunchBootstrap.install(runtime: commandRoutingRuntime, mainWindow: window)
      }
    }
    .windowStyle(HiddenTitleBarWindowStyle())
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(replacing: .newItem) {}
      InspectorCommands()
    }
  }
}

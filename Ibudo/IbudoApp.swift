import IbudoAppShell
import SwiftUI

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController = WindowAppearanceController()

  init() {
    ConfigurationLaunchBootstrap.bootstrap()
    StorageLaunchBootstrap.bootstrap()
  }

  var body: some Scene {
    WindowGroup {
      MainWindowView { window in
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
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

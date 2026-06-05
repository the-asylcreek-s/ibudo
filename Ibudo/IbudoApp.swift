import IbudoAppShell
import IbudoCore
import IbudoStorage
import SwiftUI

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController = WindowAppearanceController()
  @MainActor private let runtime: IbudoRuntime?

  init() {
    let configuration = ConfigurationLaunchBootstrap.bootstrap()
    let storage = StorageLaunchBootstrap.bootstrap()
    do {
      let activityStore = ActivityEventStore(database: storage.database)
      ActivityLaunchRecorder.recordStartup(
        configuration: configuration,
        storage: storage,
        store: activityStore
      )
      runtime = try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: storage.database,
        activityEventStore: activityStore
      )
    } catch {
      AppLifecycleLogger.shared.record(
        .warning(
          "runtime.bootstrap.failed \(LaunchFailureDetail.format(error))"
        ))
      runtime = nil
    }
  }

  var body: some Scene {
    WindowGroup {
      MainWindowView(commandPaletteController: runtime?.commandPaletteController) { window in
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
        let commandPaletteController = runtime?.commandPaletteController
        AppShellRouteContextProvider.isCommandPaletteOpen = {
          commandPaletteController?.isOpen == true
        }
        CommandRoutingLaunchBootstrap.install(
          runtime: runtime?.commandRoutingRuntime,
          mainWindow: window,
          recordActivity: { draft in
            guard let runtime else {
              return
            }
            ActivityLaunchRecorder.append(draft, store: runtime.activityEventStore)
          }
        )
      }
    }
    .windowStyle(HiddenTitleBarWindowStyle())
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(replacing: .printItem) {}
      CommandGroup(replacing: .newItem) {}
      CommandGroup(after: .toolbar) {
        Button("Command Palette") {
          guard let runtime else {
            return
          }

          let context = AppShellRouteContextProvider.currentActionContext()
          let request = ActionRequest(id: "command_palette.open")
          let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
            request,
            context: context
          )
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: runtime.activityEventStore
          )
        }
        .keyboardShortcut("p", modifiers: [.command])
      }
      InspectorCommands()
    }
  }
}

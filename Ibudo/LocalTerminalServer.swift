import Foundation
import IbudoAppShell
import IbudoCore
import IbudoTerminalRuntime

/// Local terminal panes run on the bundled server, which keeps its state beside the app's database.
@MainActor
enum LocalTerminalServer {
  static var socketPath: String {
    URL.applicationSupportDirectory
      .appendingPathComponent(
        AppStorageNamespace.resolve(from: Bundle.main.infoDictionary), isDirectory: true)
      .appendingPathComponent("server/server.sock")
      .path
  }

  /// Tests run on the headless adapter, so they never start or attach to a server.
  static var isRunningUnderXCTest: Bool {
    AppDiagnosticsBootstrap.isRunningUnderXCTest(environment: ProcessInfo.processInfo.environment)
  }

  static func makeTerminalRuntimeAdapter() -> TerminalRuntimeAdapter {
    if isRunningUnderXCTest {
      return HeadlessTerminalRuntimeAdapter()
    }
    return GhosttyTerminalRuntimeAdapter(
      localServer: (socketPath, LocalServerPaneStatusView.hostingView))
  }
}

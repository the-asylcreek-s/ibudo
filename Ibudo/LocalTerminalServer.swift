import Foundation
import IbudoAppShell
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime

/// Local terminal panes run on the bundled server, which keeps its state beside the app's database.
@MainActor
enum LocalTerminalServer {
  static var socketPath: String {
    // Unhosted tests resolve the installed app's namespace. A test without a fake
    // service must find no server there, never the one holding real data.
    let namespace =
      isRunningUnderXCTest
      ? "IbudoXCTest" : AppStorageNamespace.resolve(from: Bundle.main.infoDictionary)
    return URL.applicationSupportDirectory
      .appendingPathComponent(namespace, isDirectory: true)
      .appendingPathComponent("server/server.sock")
      .path
  }

  /// Run before runtime construction, which may start fresh local panes.
  static func cleanUpResetSessions(in store: SessionStore) throws {
    guard !isRunningUnderXCTest else { return }
    let ids = try store.pendingResetTerminalIntents().map(\.storedKey)
    if !ids.isEmpty {
      try LocalServerService.closeResetTerminals(ids, socketPath: socketPath)
    }
    try store.acknowledgeResetTerminalCleanup(ids)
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

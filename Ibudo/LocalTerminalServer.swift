import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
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

  /// Run before constructing terminal runtimes, which can start new panes.
  static func readSession(afterCleaningUp service: ServerSessionService) async throws
    -> ServerSessionService.ReadResult
  {
    let loaded = try await service.read().value
    let keys = loaded.resetTerminals
    guard !keys.isEmpty else { return loaded }
    let pending = try SessionResetTerminalIntent.pending(
      in: loaded.snapshot.storageRows.paneTabs, keys: keys)
    if !pending.isEmpty {
      let path = socketPath
      let ids = pending.map(\.storedKey)
      try await Task.detached {
        try LocalServerService.closeResetTerminals(ids, socketPath: path)
      }.value
    }
    // Once every close has succeeded, the original list contains only closed or obsolete keys.
    try await service.acknowledgeReset(keys)
    return try await service.read().value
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

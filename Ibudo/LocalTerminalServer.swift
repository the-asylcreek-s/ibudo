import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

/// Local terminal panes run on the bundled server, which keeps its state beside the app's database.
@MainActor
enum LocalTerminalServer {
  static func makeLocalService() -> LocalServerService {
    // Unhosted tests resolve the installed app's namespace. A test without a fake
    // service must find no server there, never the one holding real data.
    let namespace =
      isRunningUnderXCTest
      ? "IbudoXCTest" : AppStorageNamespace.resolve(from: Bundle.main.infoDictionary)
    let root = !isRunningUnderXCTest
      ? (try? AppDiagnosticsBootstrap.databasePathResolver().databaseURL().deletingLastPathComponent())
      : nil
    let socketPath = (root ?? URL.applicationSupportDirectory
      .appendingPathComponent(namespace, isDirectory: true))
      .appendingPathComponent("server/server.sock")
      .path
    return LocalServerService(socketPath: socketPath, namespace: namespace)
  }

  /// Run before constructing terminal runtimes, which can start new panes.
  static func readSession(
    afterCleaningUp service: ServerSessionService, on localServer: LocalServerService
  ) async throws
    -> ServerServiceResult<ServerSessionService.ReadResult>
  {
    let loaded = try await service.read()
    let keys = loaded.value.resetTerminals
    guard !keys.isEmpty else { return loaded }
    let pending = try SessionResetTerminalIntent.pending(
      in: loaded.value.snapshot.storageRows.paneTabs, keys: keys)
    if !pending.isEmpty {
      let ids = pending.map(\.storedKey)
      try await Task.detached {
        try localServer.closeResetTerminals(ids)
      }.value
    }
    // Once every close has succeeded, the original list contains only closed or obsolete keys.
    try await service.acknowledgeReset(keys)
    return try await service.read()
  }

  /// Tests run on the headless adapter, so they never start or attach to a server.
  static var isRunningUnderXCTest: Bool {
    AppDiagnosticsBootstrap.isRunningUnderXCTest(environment: ProcessInfo.processInfo.environment)
  }

  static func makeTerminalRuntimeAdapter(connection: ServerConnection) -> TerminalRuntimeAdapter {
    if isRunningUnderXCTest {
      return HeadlessTerminalRuntimeAdapter()
    }
    return GhosttyTerminalRuntimeAdapter(
      serverConnection: connection, makeServerStatusView: LocalServerPaneStatusView.hostingView)
  }
}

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
  nonisolated static func readSession(
    afterCleaningUp service: ServerSessionService, on localServer: LocalServerService,
    startingFresh: Bool = false, onReset: @MainActor @Sendable () -> Void = {},
    close: (@Sendable ([String]) async throws -> Void)? = nil
  ) async throws -> (layout: ServerServiceResult<ServerSessionService.ReadResult>, didReset: Bool) {
    let close = close ?? { ids in
      try await Task.detached { try localServer.closeResetTerminals(ids) }.value
    }
    var loaded = try await finishResetCleanup(try await service.read(), service: service, close: close)
    var didReset = false
    if startingFresh, !loaded.value.snapshot.isEmpty {
      do {
        _ = try await resetSession(service, current: loaded.value)
      } catch ServerServiceError.remote("session_conflict", _) {
        loaded = try await finishResetCleanup(try await service.read(), service: service, close: close)
        if !loaded.value.snapshot.isEmpty {
          _ = try await resetSession(service, current: loaded.value)
        }
      }
      didReset = !loaded.value.snapshot.isEmpty
      if didReset {
        await onReset()
        loaded = try await finishResetCleanup(try await service.read(), service: service, close: close)
      }
    }
    if loaded.value.snapshot.isEmpty {
      loaded = try await service.bootstrapIfEmpty()
    }
    return (loaded, didReset)
  }

  nonisolated static func resetSession(
    _ service: ServerSessionService, current: ServerSessionService.ReadResult
  ) async throws -> ServerSessionService.MutationResult {
    let keys = try SessionResetTerminalIntent.keys(for: current.snapshot.storageRows.paneTabs)
    return try await service.reset(expectedRevision: current.sessionRevision, resetTerminals: keys)
  }

  private nonisolated static func finishResetCleanup(
    _ loaded: ServerServiceResult<ServerSessionService.ReadResult>, service: ServerSessionService,
    close: @Sendable ([String]) async throws -> Void
  ) async throws -> ServerServiceResult<ServerSessionService.ReadResult> {
    let keys = loaded.value.resetTerminals
    guard !keys.isEmpty else { return loaded }
    let pending = try SessionResetTerminalIntent.pending(
      in: loaded.value.snapshot.storageRows.paneTabs, keys: keys)
    if !pending.isEmpty {
      try await close(pending.map(\.storedKey))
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
      serverConnection: connection, makeServerStatusView: LocalServerPaneStatusView.hostingView,
      makeServerStatusStripView: LocalServerPaneStatusView.stripHostingView)
  }
}

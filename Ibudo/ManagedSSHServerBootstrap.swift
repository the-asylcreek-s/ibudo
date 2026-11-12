import Foundation
import GhosttyTerminal
import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

/// Native bootstrap remains the only database creator/migrator. The persistent
/// helper receives a verified binding after startup, without blocking AppKit.
@MainActor
enum ManagedSSHServerBootstrap {
  private(set) static var localOwnerIdentity: ServerIdentity?
  private static var binding: Task<ServerSSHService, Error>?

  private static var configuration:
    (path: String, generation: String, schema: Int, recorder: AppLifecycleRecording)?

  static func start(storage: DatabaseBootstrapResult, recorder: AppLifecycleRecording) {
    guard
      !AppDiagnosticsBootstrap.isRunningUnderXCTest(
        environment: ProcessInfo.processInfo.environment)
    else { return }
    configuration = (
      storage.databaseURL.path, storage.databaseGeneration, storage.schemaVersion, recorder
    )
    beginBindingIfNeeded()
  }

  private static func beginBindingIfNeeded() {
    guard binding == nil, let configuration else { return }
    let (path, generation, schema, recorder) = configuration
    binding = Task {
      do {
        try await LocalServerService.shared.ensureRunning(
          socketPath: LocalTerminalServer.socketPath)
        let service = ServerSSHService(
          client: ServerServiceClient(
            transport: UnixServerServiceTransport(socketPath: LocalTerminalServer.socketPath)))
        let identity = try await service.identity()
        let readiness = DatabaseServerReadiness(
          databasePath: path, installationID: identity.serverID,
          schemaVersion: schema, databaseGeneration: generation)
        let published = try await Task.detached { try readiness.publish() }.value
        let _: ServerServiceResult<BindingReply> = try await service.client.execute(
          method: "storage.bind", payload: published, identity: identity)
        localOwnerIdentity = identity
        return service
      } catch {
        // Retrying this bootstrap is safe; profile and connection mutations
        // retain their separate receipts and are never replayed here.
        binding = nil
        recorder.record(.warning("ssh.server_storage_binding.failed"))
        throw error
      }
    }
  }

  static func readyService() async throws -> ServerSSHService {
    beginBindingIfNeeded()
    guard let binding else {
      throw ServerServiceError.remote(
        code: "storage_bootstrap_required", message: "Native SSH storage has not been initialized.")
    }
    return try await binding.value
  }

  private struct BindingReply: Decodable, Sendable {}
}

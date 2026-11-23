import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

/// Native bootstrap remains the only database creator/migrator. The persistent
/// helper receives a verified binding before startup opens the workspace.
@MainActor
enum ManagedSSHServerBootstrap {
  private(set) static var localOwnerIdentity: ServerIdentity?
  private static var configuration:
    (path: String, generation: String, schema: Int, recorder: AppLifecycleRecording)?

  static func configure(storage: DatabaseBootstrapResult, recorder: AppLifecycleRecording) {
    guard
      !AppDiagnosticsBootstrap.isRunningUnderXCTest(
        environment: ProcessInfo.processInfo.environment)
    else { return }
    configuration = (
      storage.databaseURL.path, storage.databaseGeneration, storage.schemaVersion, recorder
    )
  }

  struct SessionMethodsMissing: Error {}

  static func checkCapabilities() async throws {
    _ = try await sessionHandshake(using: client())
  }

  private static func client() -> ServerServiceClient {
    ServerServiceClient(
      transport: UnixServerServiceTransport(socketPath: LocalTerminalServer.socketPath))
  }

  private static func sessionHandshake(using client: ServerServiceClient) async throws
    -> ServerIdentity
  {
    let handshake = try await client.handshake()
    guard ServerSessionService.methods.isSubset(of: handshake.info.methods) else {
      throw SessionMethodsMissing()
    }
    return handshake.cursor.identity
  }

  static func bindStorage() async throws -> ServerSessionService {
    guard let configuration else {
      throw ServerServiceError.remote(
        code: "storage_bootstrap_required", message: "Native storage has not been initialized.")
    }
    let (path, generation, schema, recorder) = configuration
    localOwnerIdentity = nil
    do {
      let client = client()
      let identity = try await sessionHandshake(using: client)
      let readiness = DatabaseServerReadiness(
        databasePath: path, installationID: identity.serverID,
        schemaVersion: schema, databaseGeneration: generation)
      let published = try await Task.detached { try readiness.publish() }.value
      let _: ServerServiceResult<BindingReply> = try await client.execute(
        method: "storage.bind", payload: published, identity: identity)
      localOwnerIdentity = identity
      return ServerSessionService(client: client, identity: identity)
    } catch {
      recorder.record(.warning("server.storage_binding.failed"))
      throw error
    }
  }

  private struct BindingReply: Decodable, Sendable {}
}

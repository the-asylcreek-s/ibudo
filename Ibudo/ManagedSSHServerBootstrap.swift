import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

/// Native bootstrap remains the only database creator/migrator. The persistent
/// helper receives a verified binding before startup opens the workspace.
@MainActor
final class ManagedSSHServerBootstrap {
  let localServer: LocalServerService
  private let storage: DatabaseBootstrapResult
  private let recorder: AppLifecycleRecording
  private(set) var localOwnerIdentity: ServerIdentity?

  init(localServer: LocalServerService, storage: DatabaseBootstrapResult, recorder: AppLifecycleRecording) {
    self.localServer = localServer
    self.storage = storage
    self.recorder = recorder
  }

  struct SessionMethodsMissing: Error {}

  func checkCapabilities() async throws {
    _ = try await sessionHandshake()
  }

  private func sessionHandshake() async throws -> ServerIdentity {
    let handshake = try await localServer.client.handshake()
    guard ServerSessionService.methods.isSubset(of: handshake.info.methods) else {
      throw SessionMethodsMissing()
    }
    return handshake.cursor.identity
  }

  func bindStorage() async throws -> ServerSessionService {
    localOwnerIdentity = nil
    do {
      let client = localServer.client
      let identity = try await sessionHandshake()
      let readiness = DatabaseServerReadiness(
        databasePath: storage.databaseURL.path, installationID: identity.serverID,
        schemaVersion: storage.schemaVersion, databaseGeneration: storage.databaseGeneration)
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

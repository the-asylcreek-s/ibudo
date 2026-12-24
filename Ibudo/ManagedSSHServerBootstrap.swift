import IbudoCore
import IbudoServices
import IbudoTerminalRuntime

@MainActor
final class ManagedSSHServerBootstrap {
  let localServer: LocalServerService
  private var ownerClient: ServerServiceClient?
  var localOwnerIdentity: ServerIdentity? { ownerClient?.pinnedLocalOwnerIdentity }

  var composerService: ServerComposerService? {
    guard let ownerClient, let identity = ownerClient.pinnedLocalOwnerIdentity else { return nil }
    return ServerComposerService(client: ownerClient, identity: identity)
  }

  func sharedComposerComments() -> SharedComposerComments? {
    composerService.map(SharedComposerComments.init(service:))
  }

  init(localServer: LocalServerService) {
    self.localServer = localServer
  }

  struct SessionMethodsMissing: Error {}

  func checkCapabilities() async throws {
    _ = try await Self.verifiedHandshake(client: localServer.client)
  }

  nonisolated static func verifiedHandshake(
    client: ServerServiceClient
  ) async throws -> ServerHandshake {
    let handshake = try await client.handshake()
    let methods = ServerSessionService.methods.union(ServerActivityWriter.methods)
      .union([ServerStorageStatus.method]).union(ServerSSHCredentialService.methods)
    guard handshake.info.serverOwnedStorage == true, handshake.info.directOwnerGUI == true,
      handshake.info.sessionLayoutCleanup == true,
      ServerSessionStream.isAvailable(in: handshake.info),
      methods.isSubset(of: handshake.info.methods)
    else {
      throw SessionMethodsMissing()
    }
    return handshake
  }

  nonisolated static func verifiedSessionService(
    client: ServerServiceClient
  ) async throws -> ServerSessionService {
    let handshake = try await verifiedHandshake(client: client)
    let pinned = try client.pinLocalOwner(handshake)
    return ServerSessionService(client: pinned, identity: handshake.cursor.identity)
  }

  func adoptOwnerClient(_ client: ServerServiceClient) {
    ownerClient = client
  }

  func sessionService() async throws -> ServerSessionService {
    let service = try await Self.verifiedSessionService(client: localServer.client)
    ownerClient = service.client
    return service
  }
}

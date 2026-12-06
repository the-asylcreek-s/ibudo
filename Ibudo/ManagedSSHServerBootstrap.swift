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
    _ = try await sessionHandshake()
  }

  private func sessionHandshake() async throws -> ServerHandshake {
    let handshake = try await localServer.client.handshake()
    let methods = ServerSessionService.methods.union(ServerActivityWriter.methods)
      .union([ServerStorageStatus.method]).union(ServerSSHCredentialService.methods)
    guard handshake.info.serverOwnedStorage == true, handshake.info.directOwnerGUI == true,
      methods.isSubset(of: handshake.info.methods)
    else {
      throw SessionMethodsMissing()
    }
    return handshake
  }

  func sessionService() async throws -> ServerSessionService {
    let handshake = try await sessionHandshake()
    let client = try localServer.client.pinLocalOwner(handshake)
    let identity = handshake.cursor.identity
    ownerClient = client
    return ServerSessionService(
      client: client, identity: identity,
      supportsLiveLayout: handshake.info.sessionLayoutCleanup == true,
      supportsSessionStream: ServerSessionStream.isAvailable(in: handshake.info))
  }
}

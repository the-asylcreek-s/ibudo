import Foundation
import IbudoCore
import IbudoTerminalRuntime

@MainActor
struct SSHSecretInsertionPreparedDelivery {
  let deliver: @MainActor (Data) -> SSHSecretDeliveryResult
  let cancel: @MainActor () -> Void

  static func managed(
    registry: TerminalRuntimeRegistry, paneID: PaneContentID,
    generation: SSHProcessGeneration
  ) async -> Self? {
    guard
      let resource = registry.managedSSHSecretResource(
        to: paneID, expectedGeneration: generation),
      resource.owner == ManagedSSHServerBootstrap.localOwnerIdentity,
      let payload = try? JSONEncoder().encode(resource)
    else { return nil }
    let socketPath = LocalTerminalServer.socketPath + ".protected"
    let helperBundle = Bundle.main.bundleURL.appendingPathComponent(
      "Contents/Helpers/IbudoTerminalServer.app", isDirectory: true)
    let connection = await Task.detached {
      try? SSHProtectedOwnerConnection(
        socketPath: socketPath, resource: payload, expectedServerBundle: helperBundle)
    }.value
    guard let connection else { return nil }
    guard !Task.isCancelled,
      registry.managedSSHSecretResource(to: paneID, expectedGeneration: generation) == resource
    else {
      connection.cancel()
      return nil
    }
    return Self(
      deliver: { bytes in
        guard
          registry.managedSSHSecretResource(
            to: paneID, expectedGeneration: generation) == resource
        else { return .unavailable }
        return connection.deliver(bytes)
      },
      cancel: { connection.cancel() })
  }
}

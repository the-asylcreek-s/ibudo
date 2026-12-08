import Foundation
import IbudoCore
import IbudoTerminalRuntime

@MainActor
struct SSHSecretInsertionPreparedDelivery {
  let deliver: @MainActor (Data) -> SSHSecretDeliveryResult
  let cancel: @MainActor () -> Void

  static func managed(
    binding: ManagedSSHServerBootstrap,
    registry: TerminalRuntimeRegistry, paneID: PaneContentID,
    generation: SSHProcessGeneration, purpose: SSHCredentialPurpose
  ) async -> Self? {
    guard
      let resource = registry.managedSSHSecretResource(
        to: paneID, expectedGeneration: generation, purpose: purpose),
      resource.owner == binding.localOwnerIdentity,
      let resourceData = try? JSONEncoder().encode(resource),
      var header = try? JSONSerialization.jsonObject(with: resourceData) as? [String: Any]
    else { return nil }
    header["purpose"] = purpose.rawValue
    guard let payload = try? JSONSerialization.data(withJSONObject: header)
    else { return nil }
    let socketPath = binding.localServer.protectedSocketPath
    let helperBundle = LocalServerService.helperBundle
    let connection = await Task.detached {
      try? SSHProtectedOwnerConnection(
        socketPath: socketPath, resource: payload, expectedServerBundle: helperBundle)
    }.value
    guard let connection else { return nil }
    guard !Task.isCancelled,
      resource.owner == binding.localOwnerIdentity,
      registry.managedSSHSecretResource(
        to: paneID, expectedGeneration: generation, purpose: purpose) == resource
    else {
      connection.cancel()
      return nil
    }
    return Self(
      deliver: { bytes in
        guard
          resource.owner == binding.localOwnerIdentity,
          registry.managedSSHSecretResource(
            to: paneID, expectedGeneration: generation, purpose: purpose) == resource
        else { return .unavailable }
        return connection.deliver(bytes)
      },
      cancel: { connection.cancel() })
  }
}

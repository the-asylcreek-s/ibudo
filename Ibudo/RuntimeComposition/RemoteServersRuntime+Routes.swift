import Foundation
import IbudoCore
import IbudoServices

extension RemoteServersRuntime {
  func add(address: String, code: String, displayName: String?, targetName: String) async throws {
    let listing = try await service.list()
    do {
      _ = try await service.add(
        address: address, code: code, displayName: displayName, identity: listing.cursor.identity)
    } catch {
      // The version texts name both Macs, which only this call knows.
      throw RemoteServerExplanation(
        error: error, viewerName: listing.value.local.hostname, remoteName: targetName,
        context: .addByCode)
    }
  }
}

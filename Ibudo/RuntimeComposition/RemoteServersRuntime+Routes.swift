import Foundation
import IbudoCore
import IbudoServices

extension RemoteServersRuntime {
  func add(address: String, code: String, displayName: String?) async throws {
    let listing = try await service.list()
    _ = try await service.add(
      address: address, code: code, displayName: displayName, identity: listing.cursor.identity)
  }

  func setProfile(_ profileID: UUID, for id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.setProfile(profileID, id: id, identity: identity)
  }

  func removeProfile(for id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.removeProfile(id: id, identity: identity)
  }
}

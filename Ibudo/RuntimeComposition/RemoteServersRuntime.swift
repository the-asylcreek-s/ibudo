import Foundation
import IbudoCore
import IbudoServices
import Observation

@MainActor @Observable
final class RemoteServersRuntime {
  private let service: RemoteServersService
  private let profilesService: ServerSSHService
  private(set) var snapshot: RemoteServersSnapshot?
  private(set) var loadFailed = false
  private var identity: ServerIdentity?

  init(client: ServerServiceClient) {
    service = RemoteServersService(client: client)
    profilesService = ServerSSHService(client: client)
  }

  func observe() async {
    while !Task.isCancelled {
      do {
        let listing = try await service.list()
        try Task.checkCancellation()
        snapshot = listing.value
        identity = listing.cursor.identity
        loadFailed = false
        while try await service.waitForChanges(after: listing.cursor) == listing.cursor {
          try Task.checkCancellation()
        }
      } catch {
        guard !Task.isCancelled else { return }
        identity = nil
        snapshot = nil
        loadFailed = true
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }

  func profiles() async throws -> [SSHProfile] {
    let records = try await profilesService.profiles().value
    return records.compactMap {
      guard case .valid(let profile) = $0 else { return nil }
      return profile
    }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
  }

  func add(profileID: UUID) async throws {
    let listing = try await service.list()
    guard !listing.value.servers.contains(where: { $0.profileID == profileID }) else { return }
    do {
      _ = try await service.add(profileID: profileID, identity: listing.cursor.identity)
    } catch {
      try Task.checkCancellation()
      switch error {
      case ServerServiceError.remote, ServerServiceError.remoteWithPhase: throw error
      default: break
      }
      // The save may have committed before the Add reply was lost.
      if let refreshed = try? await service.list(),
        refreshed.value.servers.contains(where: { $0.profileID == profileID })
      {
        return
      }
      throw error
    }
  }

  func retry(_ id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.retry(id: id, identity: identity)
  }

  func remove(_ id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.remove(id: id, identity: identity)
  }
}

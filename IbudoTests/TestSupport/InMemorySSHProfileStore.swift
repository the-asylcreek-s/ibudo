import Foundation
import IbudoCore

/// Holds SSH profiles in memory for tests that drive the profile actions. Mutations bump the
/// revision and report `.stale` when the caller's revision is old, as the server does.
final class InMemorySSHProfileStore: @unchecked Sendable {
  private enum Lookup {
    case found(SSHProfile)
    case missing
    case stale
  }

  private let lock = NSLock()
  private var profiles: [SSHProfile] = []

  func insert(profile: SSHProfile) {
    lock.withLock { profiles.append(profile) }
  }

  func listProfiles() -> [SSHProfileReadResult] {
    lock.withLock { profiles.map(SSHProfileReadResult.valid) }
  }

  func profile(id: UUID) -> SSHProfileReadResult? {
    lock.withLock { profiles.first { $0.id == id }.map(SSHProfileReadResult.valid) }
  }

  func createProfile(draft: SSHProfileEditableDraft) throws -> SSHProfileMutationOutcome<SSHProfile> {
    let now = Date()
    let profile = try draft.makeProfile(createdAt: now, updatedAt: now)
    insert(profile: profile)
    return .succeeded(profile)
  }

  func updateProfile(
    id: UUID, expectedRevision: SSHProfileRevision, draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    try replace(id, expectedRevision) { current in
      try draft.makeProfile(
        id: current.id, profileRevision: current.profileRevision + 1,
        credentialLinks: current.credentialLinks, sourceProvenance: current.sourceProvenance,
        createdAt: current.createdAt, updatedAt: Date())
    }
  }

  func setFavorite(
    id: UUID, expectedRevision: SSHProfileRevision, isFavorite: Bool
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    try replace(id, expectedRevision) {
      try Self.copy(of: $0, id: $0.id, revision: $0.profileRevision + 1, isFavorite: isFavorite)
    }
  }

  func duplicateProfile(
    sourceID: UUID, expectedRevision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    switch lock.withLock({ lookup(sourceID, expectedRevision) }) {
    case .found(let source):
      let duplicate = try Self.copy(of: source, id: UUID(), revision: 1, isFavorite: source.isFavorite)
      insert(profile: duplicate)
      return .succeeded(duplicate)
    case .missing: return .missing
    case .stale: return .stale
    }
  }

  func deleteProfile(
    id: UUID, expectedRevision: SSHProfileRevision
  ) -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock {
      switch lookup(id, expectedRevision) {
      case .found:
        profiles.removeAll { $0.id == id }
        return .succeeded(SSHProfileMutationAcknowledgement())
      case .missing: return .missing
      case .stale: return .stale
      }
    }
  }

  private func replace(
    _ id: UUID, _ expectedRevision: SSHProfileRevision,
    _ transform: (SSHProfile) throws -> SSHProfile
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    try lock.withLock {
      switch lookup(id, expectedRevision) {
      case .found(let current):
        let changed = try transform(current)
        profiles = profiles.map { $0.id == id ? changed : $0 }
        return .succeeded(changed)
      case .missing: return .missing
      case .stale: return .stale
      }
    }
  }

  private func lookup(_ id: UUID, _ expectedRevision: SSHProfileRevision) -> Lookup {
    guard let current = profiles.first(where: { $0.id == id }) else { return .missing }
    return current.profileRevision == expectedRevision.rawValue ? .found(current) : .stale
  }

  private static func copy(
    of profile: SSHProfile, id: UUID, revision: UInt64, isFavorite: Bool
  ) throws -> SSHProfile {
    let isDuplicate = id != profile.id
    return try SSHProfile(
      id: id, profileRevision: revision, displayName: profile.displayName,
      address: profile.address, username: profile.username, port: profile.port,
      authenticationMode: profile.authenticationMode,
      identityFileReferences: profile.identityFileReferences,
      supportedOptions: profile.supportedOptions,
      credentialLinks: isDuplicate ? [] : profile.credentialLinks, tags: profile.tags,
      isFavorite: isFavorite, sourceProvenance: isDuplicate ? nil : profile.sourceProvenance,
      createdAt: profile.createdAt, updatedAt: max(profile.createdAt, Date()))
  }
}

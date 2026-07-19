import Foundation
import GRDB
import IbudoCore

enum SSHProfileRecoveryReadObservation: Sendable, Equatable {
  case fingerprintChunk(byteCount: Int)
  case recoveryScalar(column: String, byteCount: Int)
  case recoveryChildMetadata(table: String, rowCount: Int, limit: Int)
  case recoveryChild(table: String, byteCount: Int)
  case listChildMetadata(table: String, maximumRetainedRowCount: Int, limit: Int)
}

public struct SSHProfileStore: Sendable {
  let database: AppDatabase
  let commitTimestamp: @Sendable (Database) -> Date
  let profileID: @Sendable (Database) -> UUID
  let recoveryObservation: @Sendable (SSHProfileRecoveryReadObservation) -> Void
  private let afterCandidateInsert: @Sendable (Int) -> Void

  public init(database: AppDatabase) {
    self.database = database
    self.commitTimestamp = { _ in Date() }
    self.profileID = { _ in UUID() }
    self.recoveryObservation = { _ in }
    self.afterCandidateInsert = { _ in }
  }

  init(
    database: AppDatabase,
    commitTimestamp: @escaping @Sendable (Database) -> Date,
    profileID: @escaping @Sendable (Database) -> UUID,
    afterCandidateInsert: @escaping @Sendable (Int) -> Void = { _ in },
    recoveryObservation: @escaping @Sendable (SSHProfileRecoveryReadObservation) -> Void = { _ in }
  ) {
    self.database = database
    self.commitTimestamp = commitTimestamp
    self.profileID = profileID
    self.afterCandidateInsert = afterCandidateInsert
    self.recoveryObservation = recoveryObservation
  }

  init(
    database: AppDatabase,
    recoveryObservation: @escaping @Sendable (SSHProfileRecoveryReadObservation) -> Void
  ) {
    self.database = database
    self.commitTimestamp = { _ in Date() }
    self.profileID = { _ in UUID() }
    self.afterCandidateInsert = { _ in }
    self.recoveryObservation = recoveryObservation
  }

  public func profile(id: UUID) throws -> SSHProfileReadResult? {
    try database.queue.read { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: id, in: db) else { return nil }
      return try SSHProfileRowCodec.readResult(stored)
    }
  }

  public func listProfiles() throws -> [SSHProfileReadResult] {
    try database.queue.read { db in
      try SSHProfileRowCodec.fetchAll(in: db, observe: recoveryObservation)
        .map(SSHProfileRowCodec.readResult)
    }
  }

  public func insert(profile: SSHProfile) throws {
    guard profile.credentialLinks.isEmpty else {
      throw SSHProfileValidationError.invalidCredentialLink
    }
    _ = try SSHProfileRowCodec.validatedCopy(of: profile)
    try database.queue.write { db in
      try SSHProfileRowCodec.insert(profile, in: db)
    }
  }

  public func insertImportedCandidates(_ selectedCandidates: [SSHProfile]) throws -> [SSHProfile] {
    guard !selectedCandidates.isEmpty else { return [] }
    guard selectedCandidates.allSatisfy({ $0.credentialLinks.isEmpty }) else {
      throw SSHProfileValidationError.invalidCredentialLink
    }
    return try database.queue.write { db in
      try Task.checkCancellation()
      let committedAt = commitTimestamp(db)
      let profiles = try selectedCandidates.map {
        try Task.checkCancellation()
        return try SSHProfile(
          id: profileID(db),
          displayName: $0.displayName,
          address: $0.address,
          username: $0.username,
          port: $0.port,
          authenticationMode: $0.authenticationMode,
          identityFileReferences: $0.identityFileReferences,
          supportedOptions: $0.supportedOptions,
          credentialLinks: $0.credentialLinks,
          tags: $0.tags,
          isFavorite: $0.isFavorite,
          sourceProvenance: $0.sourceProvenance,
          createdAt: committedAt,
          updatedAt: committedAt)
      }
      for (index, profile) in profiles.enumerated() {
        try Task.checkCancellation()
        try SSHProfileRowCodec.insert(profile, in: db)
        afterCandidateInsert(index)
      }
      try Task.checkCancellation()
      return profiles
    }
  }
}

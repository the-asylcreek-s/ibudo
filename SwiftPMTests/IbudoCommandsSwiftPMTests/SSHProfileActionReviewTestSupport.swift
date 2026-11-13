import Foundation
import IbudoCore

@testable import IbudoCommands

final class ReviewRecorder: @unchecked Sendable {
  private let lock = NSLock()
  var readResult: SSHProfileReadResult?
  var recoveryOutcome: SSHProfileRecoveryReadOutcome = .unavailable
  var invalidTokenOutcome: SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent> = .unavailable
  var presentationEffect: SSHProfileActionEffectResult = .succeeded
  var refreshEffect: SSHProfileActionEffectResult = .succeeded
  var createOutcome: SSHProfileMutationOutcome<SSHProfile>
  var updateOutcome: SSHProfileMutationOutcome<SSHProfile>
  var recoverOutcome: SSHProfileMutationOutcome<SSHProfile>
  var duplicateOutcome: SSHProfileMutationOutcome<SSHProfile>
  var deleteOutcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> = .succeeded(
    .init())
  var deleteInvalidOutcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> =
    .succeeded(.init())
  var favoriteOutcome: SSHProfileMutationOutcome<SSHProfile>
  var presentations: [SSHProfileActionPresentationRequest] = []
  private(set) var createdDrafts: [SSHProfileEditableDraft] = []
  private(set) var updatedRevisions: [SSHProfileRevision] = []
  private(set) var recoveredTokens: [SSHProfileRecoveryToken] = []
  private(set) var duplicatedRevisions: [SSHProfileRevision] = []
  private(set) var deletedValidRevisions: [SSHProfileRevision] = []
  private(set) var deletedInvalidTokens: [SSHInvalidProfileDeletionToken] = []
  private(set) var favoriteRevisions: [SSHProfileRevision] = []
  private(set) var refreshCount = 0

  init() throws {
    let fallback = try SSHProfile(
      displayName: "Fallback",
      address: "fallback.example.com",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    createOutcome = .succeeded(fallback)
    updateOutcome = .succeeded(fallback)
    recoverOutcome = .succeeded(fallback)
    duplicateOutcome = .succeeded(fallback)
    favoriteOutcome = .succeeded(fallback)
  }

  var totalMutations: Int {
    createdDrafts.count + updatedRevisions.count + recoveredTokens.count
      + duplicatedRevisions.count + deletedValidRevisions.count
      + deletedInvalidTokens.count + favoriteRevisions.count
  }

  func readProfile(_ id: UUID) throws -> SSHProfileReadResult? { lock.withLock { readResult } }
  func readRecoveryIntent(_ id: UUID) throws -> SSHProfileRecoveryReadOutcome {
    lock.withLock { recoveryOutcome }
  }
  func readInvalidDeletionToken(
    _ id: UUID
  ) throws -> SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent> {
    lock.withLock { invalidTokenOutcome }
  }
  func createProfile(_ draft: SSHProfileEditableDraft) throws -> SSHProfileMutationOutcome<
    SSHProfile
  > {
    lock.withLock {
      createdDrafts.append(draft)
      return createOutcome
    }
  }
  func updateProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision,
    _ draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      updatedRevisions.append(revision)
      return updateOutcome
    }
  }
  func recoverProfile(
    _ id: UUID,
    _ token: SSHProfileRecoveryToken,
    _ draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      recoveredTokens.append(token)
      return recoverOutcome
    }
  }
  func duplicateProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      duplicatedRevisions.append(revision)
      return duplicateOutcome
    }
  }
  func deleteProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock {
      deletedValidRevisions.append(revision)
      return deleteOutcome
    }
  }
  func deleteInvalidProfile(
    _ id: UUID,
    _ token: SSHInvalidProfileDeletionToken
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock {
      deletedInvalidTokens.append(token)
      return deleteInvalidOutcome
    }
  }
  func setFavorite(
    _ id: UUID,
    _ revision: SSHProfileRevision,
    _ isFavorite: Bool
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      favoriteRevisions.append(revision)
      return favoriteOutcome
    }
  }
  func refresh() -> SSHProfileActionEffectResult {
    lock.withLock {
      refreshCount += 1
      return refreshEffect
    }
  }
  func present(_ request: SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult {
    lock.withLock {
      presentations.append(request)
      return presentationEffect
    }
  }
}

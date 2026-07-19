import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage

extension SSHCredentialRuntimeComposition {
  static func live(
    database: AppDatabase,
    refreshProfiles: @escaping @Sendable () -> Void,
    diagnostics: @escaping SSHCredentialDiagnostics.Sink = { _ in }
  ) -> Self {
    live(
      database: database,
      keychainStore: SSHCredentialKeychainStore(),
      refreshProfiles: refreshProfiles,
      diagnostics: diagnostics)
  }

  static func live(
    database: AppDatabase,
    keychainStore: SSHCredentialKeychainStore,
    refreshProfiles: @escaping @Sendable () -> Void,
    diagnostics: @escaping SSHCredentialDiagnostics.Sink = { _ in },
    scheduleRepair: @escaping ScheduleRepair = { operation in
      Task { await operation() }
    }
  ) -> Self {
    let profileStore = SSHProfileStore(database: database)
    let credentialStore = SSHCredentialStore(database: database)
    let coordinator = SSHCredentialCoordinator(
      storage: storageAdapter(
        profileStore: profileStore,
        credentialStore: credentialStore),
      keychain: keychainAdapter(keychainStore),
      diagnostics: diagnostics)
    return Self(
      coordinator: coordinator,
      scheduleRepair: scheduleRepair,
      deleteInvalidProfile: { profileID, token in
        do {
          switch try credentialStore.deleteInvalidProfile(id: profileID, token: token) {
          case .succeeded(let deletion) where deletion.mutationCommitted:
            return await coordinator.cleanupCommittedDeletion(deletion.cleanupWork)
          case .stale:
            return boundedResult(.staleProfile)
          case .succeeded, .missing, .unavailable, .failed:
            return boundedResult(.failed)
          }
        } catch {
          return boundedResult(.failed)
        }
      },
      loadConfigured: { profileID in
        Dictionary(
          uniqueKeysWithValues: try credentialStore.references(profileID: profileID).map {
            ($0.purpose, $0.reference.presentation)
          })
      },
      refreshProfiles: refreshProfiles)
  }

  private static func storageAdapter(
    profileStore: SSHProfileStore,
    credentialStore: SSHCredentialStore
  ) -> SSHCredentialCoordinatorStorage {
    SSHCredentialCoordinatorStorage(
      preflight: { profileID, expectedRevision in
        guard let stored = try profileStore.profile(id: profileID) else { return .missing }
        guard case .valid(let profile) = stored else { return .unavailable }
        guard profile.profileRevision == expectedRevision.rawValue else { return .stale }
        return .available(
          revision: expectedRevision,
          references: try credentialStore.references(profileID: profileID).map {
            SSHCredentialLinkedState(purpose: $0.purpose, reference: $0.reference)
          })
      },
      recordPendingDeletion: credentialStore.recordPendingDeletion,
      commit: { operation, links in
        let writes = links.map {
          SSHCredentialLinkWrite(purpose: $0.purpose, credentialID: $0.credentialID)
        }
        switch operation {
        case .create(let draft):
          return mapMutation(try credentialStore.createProfile(draft: draft, links: writes))
        case .update(let profileID, let revision, let draft):
          return mapMutation(
            try credentialStore.updateProfile(
              id: profileID,
              expectedRevision: revision,
              draft: draft,
              links: writes))
        }
      },
      advanceUpdatedAt: { id in
        guard try credentialStore.advanceUpdatedAtAfterSecretMutation(credentialID: id) != nil
        else { throw SSHCredentialRuntimeCompositionError.missingCredentialMetadata }
      },
      pendingDeletionDrainUpperBound: {
        try credentialStore.pendingDeletionDrainUpperBound().map {
          SSHCredentialPendingDeletionCursor(
            createdAt: $0.createdAt, credentialID: $0.credentialID)
        }
      },
      pendingDeletionWork: { cursor, upperBound in
        let page = try credentialStore.pendingDeletionWork(
          after: cursor.map { ($0.createdAt, $0.credentialID) },
          through: (upperBound.createdAt, upperBound.credentialID))
        return SSHCredentialPendingDeletionPage(
          work: page.work,
          nextCursor: page.next.map {
            SSHCredentialPendingDeletionCursor(
              createdAt: $0.createdAt, credentialID: $0.credentialID)
          })
      },
      prepareCleanup: { id in
        switch try credentialStore.preparePendingDeletion(credentialID: id) {
        case .deleteItem: .deleteItem
        case .preserveReferencedItem: .preserveReferencedItem
        case .missing: .missing
        }
      },
      completeCleanup: credentialStore.completePendingDeletion,
      discardPendingDeletion: credentialStore.discardPendingDeletion,
      unlink: { profileID, revision, purpose in
        mapMutation(
          try credentialStore.unlink(
            profileID: profileID,
            expectedRevision: revision,
            purpose: purpose))
      },
      deleteProfile: { profileID, revision in
        mapDeletion(
          try credentialStore.deleteProfile(
            id: profileID,
            expectedRevision: revision))
      })
  }

  private static func keychainAdapter(
    _ store: SSHCredentialKeychainStore
  ) -> SSHCredentialCoordinatorKeychain {
    SSHCredentialCoordinatorKeychain(
      add: { id, secret in keychainResult { try store.add(id: id, secret: secret) } },
      replace: { id, secret in keychainResult { try store.replace(id: id, secret: secret) } },
      delete: { id in keychainResult { try store.delete(id: id) } })
  }

  private static func keychainResult(
    _ operation: () throws -> Void
  ) -> Result<Void, SSHCredentialKeychainError> {
    do {
      try operation()
      return .success(())
    } catch let error as SSHCredentialKeychainError {
      return .failure(error)
    } catch {
      return .failure(.failed)
    }
  }

  private static func mapMutation(
    _ outcome: SSHProfileMutationOutcome<SSHCredentialProfileMutationResult>
  ) -> SSHCredentialStorageMutationOutcome {
    switch outcome {
    case .succeeded(let result):
      .committed(profile: result.profile, cleanupWork: result.cleanupWork)
    case .stale: .stale
    case .missing: .missing
    case .unavailable: .unavailable
    case .failed: .failed
    }
  }

  private static func mapDeletion(
    _ outcome: SSHProfileMutationOutcome<SSHCredentialProfileDeletionResult>
  ) -> SSHCredentialStorageMutationOutcome {
    switch outcome {
    case .succeeded(let result) where result.mutationCommitted:
      .committed(profile: nil, cleanupWork: result.cleanupWork)
    case .succeeded: .failed
    case .stale: .stale
    case .missing: .missing
    case .unavailable: .unavailable
    case .failed: .failed
    }
  }

  private static func boundedResult(
    _ outcome: SSHCredentialOutcome
  ) -> SSHCredentialCoordinationResult {
    do {
      return try SSHCredentialCoordinationResult(
        outcome: outcome,
        profileLinksCommitted: false,
        touchedPurposes: [],
        purposeOutcomes: [])
    } catch {
      preconditionFailure("Invalid bounded runtime result")
    }
  }
}

private enum SSHCredentialRuntimeCompositionError: Error {
  case missingCredentialMetadata
}

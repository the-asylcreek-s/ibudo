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
    activityEventStore: (any ActivityEventSink)? = nil,
    refreshProfiles: @escaping @Sendable () -> Void,
    diagnostics: @escaping SSHCredentialDiagnostics.Sink = { _ in },
    scheduleRepair: @escaping ScheduleRepair = { operation in
      Task { await operation() }
    }
  ) -> Self {
    let profileStore = SSHProfileStore(database: database)
    let credentialStore = SSHCredentialStore(database: database)
    let activityStore = activityEventStore ?? ActivityEventStore(database: database)
    let coordinator = SSHCredentialCoordinator(
      storage: storageAdapter(
        profileStore: profileStore,
        credentialStore: credentialStore),
      keychain: keychainAdapter(keychainStore),
      diagnostics: diagnostics)
    return Self(
      saveWithAuthoritativeProfile: { request in
        let result = await coordinator.saveWithAuthoritativeProfile(request)
        let name: String
        switch request.operation {
        case .create(let draft): name = draft.displayName
        case .update(_, _, let draft): name = draft.displayName
        }
        var profileID = result.authoritativeProfile?.id
        if profileID == nil, case .update(let id, _, _) = request.operation { profileID = id }
        recordCredentialActivity(activityStore, operation: request.operation.kind.rawValue,
          summary: request.operation.kind == .create ? "Create SSH profile" : "Update SSH profile",
          profileID: profileID, displayName: name, result: result.coordinationResult)
        return result
      },
      deletePurpose: { id, revision, purpose in
        let name = credentialProfileName(profileStore, id: id)
        let result = await coordinator.deletePurpose(profileID: id, expectedRevision: revision, purpose: purpose)
        recordCredentialActivity(activityStore, operation: "credential_delete", summary: "Delete SSH profile credential",
          profileID: id, displayName: name, result: result)
        return result
      },
      deleteProfile: { id, revision in
        let name = credentialProfileName(profileStore, id: id)
        let result = await coordinator.deleteProfile(profileID: id, expectedRevision: revision)
        recordCredentialActivity(activityStore, operation: "delete", summary: "Delete SSH profile",
          profileID: id, displayName: name, result: result)
        return result
      },
      cleanupCommittedDeletion: { work in
        let result = await coordinator.cleanupCommittedDeletion(work)
        if !work.credentialIDs.isEmpty {
          recordCredentialActivity(activityStore, operation: "credential_cleanup", summary: "Clean up SSH credentials",
            result: result, cleanupOnly: true)
        }
        return result
      },
      repairPendingDeletions: {
        let hadPendingWork = (try? credentialStore.pendingDeletionDrainUpperBound()) != nil
        let result = await coordinator.repairPendingDeletions()
        if hadPendingWork || result.outcome != .saved {
          recordCredentialActivity(activityStore, operation: "credential_repair", summary: "Repair SSH credential cleanup",
            result: result, cleanupOnly: true)
        }
        return result
      },
      scheduleRepair: scheduleRepair,
      deleteInvalidProfile: { profileID, token in
        let result: SSHCredentialCoordinationResult
        do {
          switch try credentialStore.deleteInvalidProfile(id: profileID, token: token) {
          case .succeeded(let deletion) where deletion.mutationCommitted:
            result = await coordinator.cleanupCommittedDeletion(deletion.cleanupWork)
          case .stale:
            result = boundedResult(.staleProfile)
          case .succeeded, .missing, .unavailable, .failed:
            result = boundedResult(.failed)
          }
        } catch {
          result = boundedResult(.failed)
        }
        recordCredentialActivity(activityStore, operation: "deleteInvalid", summary: "Delete invalid SSH profile",
          profileID: profileID, result: result)
        return result
      },
      loadConfigured: { profileID in
        Dictionary(
          uniqueKeysWithValues: try credentialStore.references(profileID: profileID).map {
            ($0.purpose, $0.reference.presentation)
          })
      },
      refreshProfiles: refreshProfiles)
  }

  private static func credentialProfileName(_ store: SSHProfileStore, id: UUID) -> String? {
    guard let stored = try? store.profile(id: id), case .valid(let profile) = stored else { return nil }
    return profile.displayName
  }

  private static func recordCredentialActivity(
    _ store: any ActivityEventSink, operation: String, summary: String,
    profileID: UUID? = nil, displayName: String? = nil,
    result: SSHCredentialCoordinationResult, cleanupOnly: Bool = false
  ) {
    let succeeded = cleanupOnly ? result.outcome == .saved : result.profileLinksCommitted
    let cleanupFailed = result.cleanupOutcome == .keychainCleanupFailed
    let partialFailure = succeeded && ![.saved, .preserved].contains(result.outcome)
    let needsAttention = !succeeded || cleanupFailed || partialFailure
    let blocked = [.cancelled, .authenticationDenied, .keychainLocked, .staleProfile].contains(result.outcome)
    let detail = succeeded ? "completed" : blocked ? "not applied" : "failed"
    try? store.submit(ActivityEventDraft(
      category: .ssh, eventType: "ssh.profile.\(operation)",
      severity: succeeded ? (needsAttention ? .warning : .info) : blocked ? .warning : .error,
      status: succeeded ? .succeeded : blocked ? .blocked : .failed,
      summary: "\(summary): \(detail)." + (succeeded && cleanupFailed ? " Credential cleanup needs attention."
        : partialFailure ? " Some credential changes were not applied." : ""),
      message: cleanupFailed && !cleanupOnly
        ? "The profile change was saved, but credential cleanup failed. Cleanup will be retried."
        : partialFailure ? "The profile change was saved, but some credential changes were not applied." : nil,
      diagnosticCode: needsAttention ? "ssh_profile_\(operation)_\(result.outcome.rawValue)" : nil,
      recovery: needsAttention ? .needsUserAction : nil,
      attentionState: needsAttention ? .unread : .none,
      context: ActivityEventContext(hostAlias: displayName, scopeType: .host,
        scopeID: profileID?.uuidString),
      metadata: ["display_name": displayName == nil
          ? profileID.map { .string("\(operation == "deleteInvalid" ? "Invalid profile" : "Profile") \($0.uuidString.prefix(8))") } ?? .null : .null,
        "outcome": .string(result.outcome.rawValue),
        "profile_committed": .bool(result.profileLinksCommitted),
        "cleanup_outcome": result.cleanupOutcome.map { .string($0.rawValue) } ?? .null]))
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

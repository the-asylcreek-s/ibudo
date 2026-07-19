import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SSH credential store")
struct SSHCredentialStoreSwiftPMTests {
  @Test
  func pendingDeletionRemainsUntilNewMetadataAndLinkCommitTogether() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(
      database: database,
      commitTimestamp: { _ in Date(timeIntervalSince1970: 20) })

    try store.recordPendingDeletion(credentialID: credentialID)
    #expect(try store.pendingDeletionWork().credentialIDs == [credentialID])

    let outcome = try store.replaceProfileCredentialLinks(
      profileID: profile.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID)
      ])

    let updated = try #require(outcome.success?.profile)
    #expect(updated.profileRevision == 2)
    #expect(
      updated.credentialLinks == [
        SSHProfileCredentialLink(purpose: .loginPassword, credentialID: credentialID)
      ])
    #expect(try store.pendingDeletionWork().credentialIDs.isEmpty)
    #expect(try store.references(profileID: profile.id).map(\.purpose) == [.loginPassword])
  }

  @Test
  func pendingDeletionWorkIsBoundedAndDrainable() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let credentialIDs = (0..<4).map { _ in SSHCredentialID(UUID()) }
    try database.queue.write { db in
      for (index, credentialID) in credentialIDs.enumerated() {
        try db.execute(
          sql: "INSERT INTO ssh_credential_pending_deletions VALUES (?, ?)",
          arguments: [credentialID.rawValue.uuidString, index])
      }
    }
    let store = SSHCredentialStore(database: database)

    let firstBatch = try store.pendingDeletionWork()

    #expect(firstBatch.credentialIDs == Array(credentialIDs.prefix(3)))
    for credentialID in firstBatch.credentialIDs {
      try store.completePendingDeletion(credentialID: credentialID)
    }
    #expect(try store.pendingDeletionWork().credentialIDs == [credentialIDs[3]])
  }

  @Test
  func pendingDeletionDrainCursorAdvancesPastRetainedFailureWithinInitialSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let credentialIDs = (1...5).map {
      SSHCredentialID(UUID(uuidString: "10000000-0000-0000-0000-00000000000\($0)")!)
    }
    try database.queue.write { db in
      for (index, credentialID) in credentialIDs.prefix(4).enumerated() {
        try db.execute(
          sql: "INSERT INTO ssh_credential_pending_deletions VALUES (?, ?)",
          arguments: [credentialID.rawValue.uuidString, index])
      }
    }
    let store = SSHCredentialStore(database: database)
    let pendingUpperBound = try store.pendingDeletionDrainUpperBound()
    let upperBound = try #require(pendingUpperBound)

    let firstPage = try store.pendingDeletionWork(after: nil, through: upperBound)
    #expect(firstPage.work.credentialIDs == Array(credentialIDs.prefix(3)))
    try store.completePendingDeletion(credentialID: credentialIDs[1])
    try store.completePendingDeletion(credentialID: credentialIDs[2])
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO ssh_credential_pending_deletions VALUES (?, ?)",
        arguments: [credentialIDs[4].rawValue.uuidString, 10])
    }

    let firstPageNext = try #require(firstPage.next)
    let secondPage = try store.pendingDeletionWork(
      after: firstPageNext, through: upperBound)
    #expect(secondPage.work.credentialIDs == [credentialIDs[3]])
    try store.completePendingDeletion(credentialID: credentialIDs[3])

    #expect(
      try store.pendingDeletionWork().credentialIDs == [credentialIDs[0], credentialIDs[4]])
  }

  @Test
  func discardingUncreatedItemClaimPreservesExistingCredentialMetadata() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try seedCredentialMetadata(credentialID, in: database)
    try store.recordPendingDeletion(credentialID: credentialID)

    try store.discardPendingDeletion(credentialID: credentialID)

    #expect(try store.pendingDeletionWork().credentialIDs.isEmpty)
    #expect(try credentialRows(in: database).map(\.first) == [credentialID.rawValue.uuidString])
  }

  @Test
  func unlinkPreservesSharedCredentialAndCleansUniqueCredentialExactlyOnce() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let first = try makeProfile(id: UUID())
    let second = try makeProfile(id: UUID())
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: first)
    try profileStore.insert(profile: second)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: credentialID)
    _ = try store.replaceProfileCredentialLinks(
      profileID: first.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID)
      ])
    try seedRawLink(
      profileID: second.id,
      purpose: .administratorPassword,
      credentialID: credentialID,
      in: database)

    let shared = try store.unlink(
      profileID: first.id,
      expectedRevision: SSHProfileRevision(2),
      purpose: .loginPassword)
    #expect(shared.success?.cleanupWork.credentialIDs.isEmpty == true)
    #expect(try store.referenceCount(credentialID: credentialID) == 1)

    let unique = try store.unlink(
      profileID: second.id,
      expectedRevision: SSHProfileRevision(2),
      purpose: .administratorPassword)
    #expect(unique.success?.cleanupWork.credentialIDs == [credentialID])
    #expect(try store.pendingDeletionWork().credentialIDs == [credentialID])
    #expect(try store.referenceCount(credentialID: credentialID) == 0)
  }

  @Test
  func successfulSecretMutationAdvancesOnlyTheExactCredentialTimestamp() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(
      database: database,
      commitTimestamp: { _ in Date(timeIntervalSince1970: 20) })
    try store.recordPendingDeletion(credentialID: credentialID)
    _ = try store.replaceProfileCredentialLinks(
      profileID: profile.id,
      expectedRevision: SSHProfileRevision(1),
      links: [SSHCredentialLinkWrite(purpose: .loginPassword, credentialID: credentialID)])

    let updated = try #require(
      try SSHCredentialStore(
        database: database,
        commitTimestamp: { _ in Date(timeIntervalSince1970: 30) }
      ).advanceUpdatedAtAfterSecretMutation(credentialID: credentialID))

    #expect(updated.createdAt == Date(timeIntervalSince1970: 20))
    #expect(updated.updatedAt == Date(timeIntervalSince1970: 30))
    #expect(try store.references(profileID: profile.id).first?.reference == updated)
    #expect(
      try store.advanceUpdatedAtAfterSecretMutation(credentialID: SSHCredentialID(UUID())) == nil)
  }

  @Test
  func secretMutationTimestampMustAdvanceStrictly() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let credentialID = SSHCredentialID(UUID())
    try seedCredentialMetadata(credentialID, in: database)

    #expect(throws: SSHProfileValidationError.invalidTimestampOrder) {
      _ = try SSHCredentialStore(
        database: database,
        commitTimestamp: { _ in Date(timeIntervalSince1970: 1) }
      ).advanceUpdatedAtAfterSecretMutation(credentialID: credentialID)
    }
    #expect(try credentialRows(in: database).first?.last == "1.0")
  }

  @Test
  func referencesFailClosedForMalformedMetadata() throws {
    let corruptions: [(String, DatabaseValueConvertible)] = [
      ("created_at", Data("wrong-type".utf8)),
      ("updated_at", Double.infinity),
      ("created_at", 21.0),
    ]
    for (column, value) in corruptions {
      let database = try StorageTestFixture.migratedDatabase()
      let profile = try makeProfile()
      try SSHProfileStore(database: database).insert(profile: profile)
      let credentialID = SSHCredentialID(UUID())
      let store = SSHCredentialStore(
        database: database,
        commitTimestamp: { _ in Date(timeIntervalSince1970: 20) })
      try store.recordPendingDeletion(credentialID: credentialID)
      _ = try store.replaceProfileCredentialLinks(
        profileID: profile.id,
        expectedRevision: SSHProfileRevision(1),
        links: [
          SSHCredentialLinkWrite(
            purpose: .loginPassword,
            credentialID: credentialID)
        ])
      try database.queue.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(
          sql: "UPDATE ssh_credentials SET \(column) = ? WHERE id = ?",
          arguments: [value, credentialID.rawValue.uuidString])
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
      }

      #expect(throws: SSHProfileValidationError.invalidCredentialLink) {
        _ = try store.references(profileID: profile.id)
      }
    }
  }

  @Test
  func referencesFailClosedForAbsentMetadata() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let credentialID = SSHCredentialID(UUID())
    try database.queue.writeWithoutTransaction { db in
      try db.execute(sql: "PRAGMA foreign_keys = OFF")
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'login_password', ?)",
        arguments: [profile.id.uuidString, credentialID.rawValue.uuidString])
      try db.execute(sql: "PRAGMA foreign_keys = ON")
    }

    #expect(throws: SSHProfileValidationError.invalidCredentialLink) {
      _ = try SSHCredentialStore(database: database).references(profileID: profile.id)
    }
  }

  @Test
  func staleCombinedUpdateRollsBackNewMetadataLinkAndPendingClear() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: credentialID)

    let outcome = try store.updateProfile(
      id: profile.id,
      expectedRevision: SSHProfileRevision(2),
      draft: SSHProfileEditableDraft(displayName: "Changed", address: "changed.example"),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID)
      ])

    #expect(outcome == .stale)
    #expect(try store.pendingDeletionWork().credentialIDs == [credentialID])
    #expect(try store.references(profileID: profile.id).isEmpty)
    #expect(try SSHProfileStore(database: database).profile(id: profile.id) == .valid(profile))
  }

  @Test
  func createLateCredentialFailurePreservesPendingClaimAndCreatesNothing() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let claimedID = SSHCredentialID(UUID())
    let missingID = SSHCredentialID(UUID())
    let profileID = UUID()
    let store = SSHCredentialStore(
      database: database,
      commitTimestamp: { _ in Date(timeIntervalSince1970: 20) },
      profileID: { _ in profileID })
    try store.recordPendingDeletion(credentialID: claimedID)

    let outcome = try store.createProfile(
      draft: SSHProfileEditableDraft(displayName: "Profile", address: "host.example"),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: claimedID),
        SSHCredentialLinkWrite(purpose: .administratorPassword, credentialID: missingID),
      ])

    #expect(outcome == .unavailable)
    #expect(try SSHProfileStore(database: database).profile(id: profileID) == nil)
    #expect(try store.references(profileID: profileID).isEmpty)
    #expect(try store.pendingDeletionWork().credentialIDs == [claimedID])
    #expect(try credentialRows(in: database) == [])
  }

  @Test
  func updateLateCredentialFailurePreservesProfileRevisionMetadataAndPendingClaim() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let claimedID = SSHCredentialID(UUID())
    let missingID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(
      database: database,
      commitTimestamp: { _ in Date(timeIntervalSince1970: 20) })
    try store.recordPendingDeletion(credentialID: claimedID)

    let outcome = try store.updateProfile(
      id: profile.id,
      expectedRevision: SSHProfileRevision(1),
      draft: SSHProfileEditableDraft(displayName: "Changed", address: "changed.example"),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: claimedID),
        SSHCredentialLinkWrite(purpose: .administratorPassword, credentialID: missingID),
      ])

    #expect(outcome == .unavailable)
    #expect(try SSHProfileStore(database: database).profile(id: profile.id) == .valid(profile))
    #expect(try store.references(profileID: profile.id).isEmpty)
    #expect(try store.pendingDeletionWork().credentialIDs == [claimedID])
    #expect(try credentialRows(in: database) == [])
  }

  @Test
  func linkReplacementLateCredentialFailurePreservesExistingStateAndPendingClaim() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let existingID = SSHCredentialID(UUID())
    let claimedID = SSHCredentialID(UUID())
    let missingID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: existingID)
    _ = try store.replaceProfileCredentialLinks(
      profileID: profile.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .privateKeyPassphrase,
          credentialID: existingID)
      ])
    try store.recordPendingDeletion(credentialID: claimedID)
    let before = try #require(try SSHProfileStore(database: database).profile(id: profile.id))
    let metadataBefore = try credentialRows(in: database)

    let outcome = try store.replaceProfileCredentialLinks(
      profileID: profile.id,
      expectedRevision: SSHProfileRevision(2),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: claimedID),
        SSHCredentialLinkWrite(purpose: .administratorPassword, credentialID: missingID),
      ])

    #expect(outcome == .unavailable)
    #expect(try SSHProfileStore(database: database).profile(id: profile.id) == before)
    #expect(try store.references(profileID: profile.id).map(\.purpose) == [.privateKeyPassphrase])
    #expect(try store.pendingDeletionWork().credentialIDs == [claimedID])
    #expect(try credentialRows(in: database) == metadataBefore)
  }

  @Test
  func referencedDeletionClaimIsRemovedWhenCredentialIsReferenced() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: credentialID)
    _ = try store.replaceProfileCredentialLinks(
      profileID: profile.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID)
      ])
    try store.recordPendingDeletion(credentialID: credentialID)

    #expect(
      try store.preparePendingDeletion(credentialID: credentialID)
        == .preserveReferencedItem)
    #expect(try store.pendingDeletionWork().credentialIDs.isEmpty)
    #expect(try store.referenceCount(credentialID: credentialID) == 1)
  }

  @Test
  func duplicateOfCredentialProfileCreatesNoMetadataOrLinks() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: profile)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: credentialID)
    _ = try store.replaceProfileCredentialLinks(
      profileID: profile.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID)
      ])

    let duplicate = try #require(
      try profileStore.duplicateProfile(
        sourceID: profile.id,
        expectedRevision: SSHProfileRevision(2)
      ).success)

    #expect(duplicate.credentialLinks.isEmpty)
    #expect(try store.references(profileID: duplicate.id).isEmpty)
    #expect(try store.referenceCount(credentialID: credentialID) == 1)
  }

  @Test
  func credentialAwareCreateUpdateAndDeleteSupportsSameProfileSharing() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(
      database: database,
      commitTimestamp: { _ in Date(timeIntervalSince1970: 20) },
      profileID: { _ in profileID })
    try store.recordPendingDeletion(credentialID: credentialID)

    let created = try #require(
      try store.createProfile(
        draft: SSHProfileEditableDraft(displayName: "Profile", address: "host.example"),
        links: [
          SSHCredentialLinkWrite(
            purpose: .loginPassword,
            credentialID: credentialID),
          SSHCredentialLinkWrite(
            purpose: .administratorPassword,
            credentialID: credentialID),
        ]
      ).success?.profile)
    #expect(created.profileRevision == 1)
    #expect(try store.referenceCount(credentialID: credentialID) == 2)
    #expect(try store.pendingDeletionWork().credentialIDs.isEmpty)

    let updated = try #require(
      try store.updateProfile(
        id: profileID,
        expectedRevision: SSHProfileRevision(1),
        draft: SSHProfileEditableDraft(displayName: "Changed", address: "changed.example"),
        links: [
          SSHCredentialLinkWrite(purpose: .loginPassword, credentialID: credentialID),
          SSHCredentialLinkWrite(purpose: .administratorPassword, credentialID: credentialID),
        ]
      ).success?.profile)
    #expect(updated.profileRevision == 2)
    #expect(updated.displayName == "Changed")
    #expect(
      try store.references(profileID: profileID).map(\.purpose) == [
        .loginPassword, .administratorPassword,
      ])

    let deleted = try #require(
      try store.deleteProfile(id: profileID, expectedRevision: SSHProfileRevision(2)).success)
    #expect(deleted.mutationCommitted)
    #expect(deleted.cleanupWork.credentialIDs == [credentialID])
    #expect(try SSHProfileStore(database: database).profile(id: profileID) == nil)
    #expect(try store.pendingDeletionWork().credentialIDs == [credentialID])
  }

  @Test
  func publicMutationAPIsRejectEveryForbiddenSameProfileSharingShape() throws {
    let forbiddenPurposes: [[SSHCredentialPurpose]] = [
      [.loginPassword, .privateKeyPassphrase],
      [.privateKeyPassphrase, .administratorPassword],
      [.loginPassword, .privateKeyPassphrase, .administratorPassword],
    ]
    for purposes in forbiddenPurposes {
      for operation in ["create", "update", "replace"] {
        let database = try StorageTestFixture.migratedDatabase()
        let profile = try makeProfile()
        let store = SSHCredentialStore(database: database)
        let credentialID = SSHCredentialID(UUID())
        try store.recordPendingDeletion(credentialID: credentialID)
        let links = purposes.enumerated().map { _, purpose in
          SSHCredentialLinkWrite(
            purpose: purpose,
            credentialID: credentialID)
        }
        let outcome: Bool
        if operation == "create" {
          outcome =
            try store.createProfile(
              draft: SSHProfileEditableDraft(displayName: "New", address: "new.example"),
              links: links) == .unavailable
        } else {
          try SSHProfileStore(database: database).insert(profile: profile)
          if operation == "update" {
            outcome =
              try store.updateProfile(
                id: profile.id,
                expectedRevision: SSHProfileRevision(1),
                draft: SSHProfileEditableDraft(displayName: "Changed", address: "changed.example"),
                links: links) == .unavailable
          } else {
            outcome =
              try store.replaceProfileCredentialLinks(
                profileID: profile.id,
                expectedRevision: SSHProfileRevision(1),
                links: links) == .unavailable
          }
        }
        #expect(outcome, Comment(rawValue: "\(operation): \(purposes)"))
        #expect(try store.pendingDeletionWork().credentialIDs == [credentialID])
      }
    }
  }

  @Test
  func publicMutationAPIsRejectCrossProfileSharing() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let first = try makeProfile()
    let second = try makeProfile()
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: first)
    try profileStore.insert(profile: second)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: credentialID)
    _ = try store.replaceProfileCredentialLinks(
      profileID: first.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID)
      ])
    let shared = [
      SSHCredentialLinkWrite(
        purpose: .loginPassword,
        credentialID: credentialID)
    ]

    #expect(
      try store.createProfile(
        draft: SSHProfileEditableDraft(displayName: "New", address: "new.example"),
        links: shared) == .unavailable)
    #expect(
      try store.updateProfile(
        id: second.id,
        expectedRevision: SSHProfileRevision(1),
        draft: SSHProfileEditableDraft(displayName: "Changed", address: "changed.example"),
        links: shared) == .unavailable)
    #expect(
      try store.replaceProfileCredentialLinks(
        profileID: second.id,
        expectedRevision: SSHProfileRevision(1),
        links: shared) == .unavailable)
    #expect(try store.referenceCount(credentialID: credentialID) == 1)
  }

  @Test
  func existingUnexpectedCrossProfileSharingSurvivesEditAndPartialUnlink() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let target = try makeProfile()
    let external = try makeProfile()
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: target)
    try profileStore.insert(profile: external)
    let credentialID = SSHCredentialID(UUID())
    try seedCredentialMetadata(credentialID, in: database)
    try seedRawLink(
      profileID: target.id,
      purpose: .loginPassword,
      credentialID: credentialID,
      in: database)
    try seedRawLink(
      profileID: target.id,
      purpose: .administratorPassword,
      credentialID: credentialID,
      in: database)
    try seedRawLink(
      profileID: external.id,
      purpose: .loginPassword,
      credentialID: credentialID,
      in: database)
    let store = SSHCredentialStore(
      database: database,
      commitTimestamp: { _ in Date(timeIntervalSince1970: 20) })

    let edited = try #require(
      try store.updateProfile(
        id: target.id,
        expectedRevision: SSHProfileRevision(3),
        draft: SSHProfileEditableDraft(displayName: "Changed", address: "changed.example"),
        links: [
          SSHCredentialLinkWrite(purpose: .loginPassword, credentialID: credentialID),
          SSHCredentialLinkWrite(purpose: .administratorPassword, credentialID: credentialID),
        ]
      ).success)
    #expect(edited.profile.profileRevision == 4)
    #expect(edited.cleanupWork.credentialIDs.isEmpty)
    #expect(try store.referenceCount(credentialID: credentialID) == 3)

    let unlinked = try #require(
      try store.unlink(
        profileID: target.id,
        expectedRevision: SSHProfileRevision(4),
        purpose: .loginPassword
      ).success)
    #expect(unlinked.profile.profileRevision == 5)
    #expect(
      unlinked.profile.credentialLinks == [
        SSHProfileCredentialLink(purpose: .administratorPassword, credentialID: credentialID)
      ])
    #expect(unlinked.cleanupWork.credentialIDs.isEmpty)
    #expect(try store.referenceCount(credentialID: credentialID) == 2)
    #expect(try credentialRows(in: database).count == 1)
    #expect(try store.pendingDeletionWork().credentialIDs.isEmpty)
  }

  @Test
  func existingUnexpectedCrossProfileSharingCannotChangeToAnotherExternalCredential() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let target = try makeProfile()
    let external = try makeProfile()
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: target)
    try profileStore.insert(profile: external)
    let currentID = SSHCredentialID(UUID())
    let differentID = SSHCredentialID(UUID())
    try seedCredentialMetadata(currentID, in: database)
    try seedCredentialMetadata(differentID, in: database)
    try seedRawLink(
      profileID: target.id,
      purpose: .loginPassword,
      credentialID: currentID,
      in: database)
    try seedRawLink(
      profileID: external.id,
      purpose: .loginPassword,
      credentialID: currentID,
      in: database)
    try seedRawLink(
      profileID: external.id,
      purpose: .administratorPassword,
      credentialID: differentID,
      in: database)
    let store = SSHCredentialStore(database: database)

    #expect(
      try store.replaceProfileCredentialLinks(
        profileID: target.id,
        expectedRevision: SSHProfileRevision(2),
        links: [
          SSHCredentialLinkWrite(
            purpose: .loginPassword,
            credentialID: differentID)
        ]) == .unavailable)
    #expect(try store.referenceCount(credentialID: currentID) == 2)
    #expect(try store.referenceCount(credentialID: differentID) == 1)
  }

  @Test
  func duplicatePurposeRejectsBeforeClearingPendingMetadataClaim() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    try SSHProfileStore(database: database).insert(profile: profile)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: credentialID)

    let outcome = try store.replaceProfileCredentialLinks(
      profileID: profile.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID),
        SSHCredentialLinkWrite(purpose: .loginPassword, credentialID: credentialID),
      ])

    #expect(outcome == .unavailable)
    #expect(try store.pendingDeletionWork().credentialIDs == [credentialID])
    #expect(try credentialRows(in: database) == [])
    #expect(try SSHProfileStore(database: database).profile(id: profile.id) == .valid(profile))
  }

  @Test
  func exactInvalidDeletionRejectsStaleTokenAndPreservesCrossProfileReference() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let first = try makeProfile()
    let second = try makeProfile()
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: first)
    try profileStore.insert(profile: second)
    let credentialID = SSHCredentialID(UUID())
    let store = SSHCredentialStore(database: database)
    try store.recordPendingDeletion(credentialID: credentialID)
    _ = try store.replaceProfileCredentialLinks(
      profileID: first.id,
      expectedRevision: SSHProfileRevision(1),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID),
        SSHCredentialLinkWrite(purpose: .administratorPassword, credentialID: credentialID),
      ])
    try seedRawLink(
      profileID: second.id,
      purpose: .loginPassword,
      credentialID: credentialID,
      in: database)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [first.id.uuidString])
    }
    let staleToken = try #require(try profileStore.invalidDeletionToken(id: first.id).success)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET address = 'changed.example' WHERE id = ?",
        arguments: [first.id.uuidString])
    }

    #expect(try store.deleteInvalidProfile(id: first.id, token: staleToken) == .stale)
    #expect(try store.referenceCount(credentialID: credentialID) == 3)
    let currentToken = try #require(try profileStore.invalidDeletionToken(id: first.id).success)
    let deleted = try #require(
      try store.deleteInvalidProfile(id: first.id, token: currentToken).success)
    #expect(deleted.mutationCommitted)
    #expect(deleted.cleanupWork.credentialIDs.isEmpty)
    #expect(try store.referenceCount(credentialID: credentialID) == 1)
    #expect(try store.pendingDeletionWork().credentialIDs.isEmpty)
    #expect(try credentialRows(in: database).count == 1)

    try seedRawLink(
      profileID: second.id,
      purpose: .administratorPassword,
      credentialID: credentialID,
      in: database)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [second.id.uuidString])
    }
    let unreferencedToken = try #require(
      try profileStore.invalidDeletionToken(id: second.id).success)
    let unreferenced = try #require(
      try store.deleteInvalidProfile(id: second.id, token: unreferencedToken).success)
    #expect(unreferenced.cleanupWork.credentialIDs == [credentialID])
    #expect(try store.pendingDeletionWork().credentialIDs == [credentialID])
  }

  @Test
  func malformedAndUnknownInvalidLinksAuthorizeNoCredentialCleanup() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: profile)
    let credentialID = UUID().uuidString
    try database.queue.writeWithoutTransaction { db in
      try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
      try db.execute(sql: "PRAGMA foreign_keys = OFF")
      try db.execute(
        sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
        arguments: [credentialID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'unknown', ?)",
        arguments: [profile.id.uuidString, credentialID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'login_password', 'malformed')",
        arguments: [profile.id.uuidString])
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [profile.id.uuidString])
      try db.execute(sql: "PRAGMA foreign_keys = ON")
      try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    let token = try #require(try profileStore.invalidDeletionToken(id: profile.id).success)

    let deleted = try #require(
      try SSHCredentialStore(database: database)
        .deleteInvalidProfile(id: profile.id, token: token).success)

    #expect(deleted.cleanupWork.credentialIDs.isEmpty)
    #expect(try profileStore.profile(id: profile.id) == nil)
    #expect(try SSHCredentialStore(database: database).pendingDeletionWork().credentialIDs.isEmpty)
  }

  @Test
  func tokenBoundLegacyInvalidDeletionGuessesNoCredentialCleanup() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try makeProfile()
    let profileStore = SSHProfileStore(database: database)
    try profileStore.insert(profile: profile)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [profile.id.uuidString])
      try db.execute(
        sql: """
          INSERT INTO ssh_profile_credential_links_legacy_invalid
          VALUES (?, 9, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')
          """,
        arguments: [profile.id.uuidString])
    }
    let token = try #require(try profileStore.invalidDeletionToken(id: profile.id).success)

    let result = try SSHCredentialStore(database: database).deleteInvalidProfile(
      id: profile.id,
      token: token)

    #expect(result.success?.mutationCommitted == true)
    #expect(result.success?.cleanupWork.credentialIDs.isEmpty == true)
    #expect(try profileStore.profile(id: profile.id) == nil)
  }

  private func makeProfile(id: UUID = UUID()) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      displayName: "Profile",
      address: "host.example",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1))
  }

  private func credentialRows(in database: AppDatabase) throws -> [[String]] {
    try database.queue.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT id, created_at, updated_at
          FROM ssh_credentials ORDER BY id
          """
      )
      .map {
        [
          $0["id"] as String,
          String($0["created_at"] as Double),
          String($0["updated_at"] as Double),
        ]
      }
    }
  }

  private func seedRawLink(
    profileID: UUID,
    purpose: SSHCredentialPurpose,
    credentialID: SSHCredentialID,
    in database: AppDatabase
  ) throws {
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, ?, ?)",
        arguments: [profileID.uuidString, purpose.rawValue, credentialID.rawValue.uuidString])
      try db.execute(
        sql: "UPDATE ssh_profiles SET profile_revision = profile_revision + 1 WHERE id = ?",
        arguments: [profileID.uuidString])
    }
  }

  private func seedCredentialMetadata(
    _ credentialID: SSHCredentialID,
    in database: AppDatabase
  ) throws {
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
        arguments: [credentialID.rawValue.uuidString])
    }
  }
}

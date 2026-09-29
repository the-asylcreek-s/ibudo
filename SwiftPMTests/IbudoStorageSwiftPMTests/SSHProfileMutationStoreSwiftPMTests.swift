import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SSHProfileStore mutations")
struct SSHProfileMutationStoreSwiftPMTests {
  @Test func unsetPortRemainsUnsetAfterCreateAndRead() throws {
    let store = SSHProfileStore(database: try StorageTestFixture.migratedDatabase())
    let draft = try SSHProfileEditableDraft(displayName: "Alias", address: "ibudo-test-alias")
    let created = try succeeded(try store.createProfile(draft: draft))
    #expect(created.port == nil)
    guard case .valid(let saved) = try store.profile(id: created.id) else {
      Issue.record("Created profile was not readable")
      return
    }
    #expect(saved.port == nil)
    #expect(try SSHProfileLaunchSnapshot(profile: saved).port == nil)
  }

  @Test
  func coderTransportOptionsSurviveCreateUpdateAndDuplicate() throws {
    let store = SSHProfileStore(database: try StorageTestFixture.migratedDatabase())
    let command = "/opt/homebrew/bin/coder --global-config \"/Users/me/Library/Application Support/coderv2\" ssh --stdio %h"
    let originalDraft = try SSHProfileEditableDraft(
      displayName: "Coder", address: "workspace.coder", proxyCommand: command,
      connectTimeout: 0, strictHostKeyChecking: .no,
      userKnownHostsFile: "/dev/null", logLevel: .error)
    let created = try succeeded(try store.createProfile(draft: originalDraft))
    guard case .valid(let savedCreate) = try store.profile(id: created.id) else {
      Issue.record("Created Coder profile was not readable")
      return
    }
    #expect(savedCreate.supportedOptions == created.supportedOptions)
    #expect(created.supportedOptions.proxyCommand == command)
    let changedDraft = try SSHProfileEditableDraft(
      displayName: "Coder renamed", address: "workspace.coder", proxyCommand: command,
      connectTimeout: 0, strictHostKeyChecking: .no,
      userKnownHostsFile: "/dev/null", logLevel: .quiet)
    let changed = try succeeded(try store.updateProfile(
      id: created.id, expectedRevision: SSHProfileRevision(created.profileRevision), draft: changedDraft))
    #expect(changed.supportedOptions.logLevel == .quiet)
    guard case .valid(let savedUpdate) = try store.profile(id: changed.id) else {
      Issue.record("Updated Coder profile was not readable")
      return
    }
    #expect(savedUpdate.supportedOptions == changed.supportedOptions)
    let duplicate = try succeeded(try store.duplicateProfile(
      sourceID: changed.id, expectedRevision: SSHProfileRevision(changed.profileRevision)))
    #expect(duplicate.supportedOptions == changed.supportedOptions)
  }

  @Test
  func createPersistsCompleteDraftWithFreshIdentityAndNoPreservedMetadata() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    let committedAt = Date(timeIntervalSince1970: 2_000)
    let transactionProbe = MutationTransactionProbe()
    let store = SSHProfileStore(
      database: database,
      commitTimestamp: {
        transactionProbe.record($0.isInsideTransaction)
        return committedAt
      },
      profileID: {
        transactionProbe.record($0.isInsideTransaction)
        return id
      })
    let draft = try completeDraft(name: "create-sensitive-name")

    let profile = try succeeded(try store.createProfile(draft: draft))

    #expect(profile.id == id)
    #expect(profile.profileRevision == 1)
    #expect(profile.createdAt == committedAt)
    #expect(profile.updatedAt == committedAt)
    #expect(profile.credentialLinks.isEmpty)
    #expect(profile.sourceProvenance == nil)
    #expect(profile.lastSuccessfulConnectionAt == nil)
    #expect(profile.lastLaunchAttemptAt == nil)
    #expect(try store.profile(id: id) == .valid(profile))
    #expect(profile.identityFileReferences.map(\.path) == draft.identityFilePaths)
    #expect(profile.tags == draft.tags)
    #expect(profile.supportedOptions.setEnv == draft.setEnv)
    #expect(transactionProbe.values == [true, true])
  }

  @Test
  func createChildFailureRollsBackParentAndReturnsTypedFailure() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let id = UUID(uuidString: "12121212-1212-1212-1212-121212121212")!
    try rejectTag("ROLLBACK_CREATE_CHILD_SENTINEL", in: database)
    let store = fixedStore(database: database, id: id, timestamp: Date(timeIntervalSince1970: 2_100))
    let draft = try completeDraft(tags: ["kept-before-failure", "ROLLBACK_CREATE_CHILD_SENTINEL"])

    #expect(try store.createProfile(draft: draft) == .failed(.transactionFailed))
    #expect(try store.profile(id: id) == nil)
    #expect(try childRowCount(in: database) == 0)
  }

  @Test
  func everyEditableChildInsertAndReplacementStageRollsBackAtomically() throws {
    for table in ["ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_set_env"] {
      let createDatabase = try StorageTestFixture.migratedDatabase()
      let createID = UUID()
      try rejectChildOperation("INSERT", table: table, in: createDatabase)
      let createStore = fixedStore(
        database: createDatabase,
        id: createID,
        timestamp: Date(timeIntervalSince1970: 2_200))
      #expect(
        try createStore.createProfile(draft: completeDraft()) == .failed(.transactionFailed),
        Comment(rawValue: "create \(table)"))
      #expect(try createStore.profile(id: createID) == nil, Comment(rawValue: "create \(table)"))
      #expect(try allChildRowCount(in: createDatabase) == 0, Comment(rawValue: "create \(table)"))

      for operation in ["DELETE", "INSERT"] {
        let updateDatabase = try StorageTestFixture.migratedDatabase()
        let original = try preservedProfile(id: UUID(), revision: 2)
        let baseStore = SSHProfileStore(database: updateDatabase)
        try baseStore.insert(profile: original)
        let before = try rawProfileSnapshot(id: original.id, in: updateDatabase)
        try rejectChildOperation(operation, table: table, in: updateDatabase)
        let updateStore = fixedStore(
          database: updateDatabase,
          id: UUID(),
          timestamp: Date(timeIntervalSince1970: 2_300))

        #expect(
          try updateStore.updateProfile(
            id: original.id,
            expectedRevision: SSHProfileRevision(2),
            draft: completeDraft(name: "replacement")) == .failed(.transactionFailed),
          Comment(rawValue: "update \(operation) \(table)"))
        #expect(
          try rawProfileSnapshot(id: original.id, in: updateDatabase) == before,
          Comment(rawValue: "update \(operation) \(table)"))
      }

      let duplicateDatabase = try StorageTestFixture.migratedDatabase()
      let original = try preservedProfile(id: UUID(), revision: 2)
      let duplicateStore = SSHProfileStore(database: duplicateDatabase)
      try duplicateStore.insert(profile: original)
      let before = try rawProfileSnapshot(id: original.id, in: duplicateDatabase)
      try rejectChildOperation("INSERT", table: table, in: duplicateDatabase)
      let fixedDuplicateStore = fixedStore(
        database: duplicateDatabase,
        id: UUID(),
        timestamp: Date(timeIntervalSince1970: 2_400))

      #expect(
        try fixedDuplicateStore.duplicateProfile(
          sourceID: original.id,
          expectedRevision: SSHProfileRevision(2)) == .failed(.transactionFailed),
        Comment(rawValue: "duplicate \(table)"))
      #expect(
        try rawProfileSnapshot(id: original.id, in: duplicateDatabase) == before,
        Comment(rawValue: "duplicate \(table)"))
      #expect(try duplicateStore.listProfiles() == [.valid(original)])
    }
  }

  @Test
  func updatePreservesOwnedMetadataAndRecencyWhileRewritingEditableChildren() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let original = try preservedProfile(revision: 4)
    try SSHProfileStore(database: database).insert(profile: original)
    let committedAt = Date(timeIntervalSince1970: 8_000)
    let store = fixedStore(database: database, id: UUID(), timestamp: committedAt)
    let draft = try completeDraft(name: "updated-sensitive-name", tags: ["updated-two", "updated-one"])

    let updated = try succeeded(
      try store.updateProfile(
        id: original.id,
        expectedRevision: SSHProfileRevision(4),
        draft: draft))

    #expect(updated.id == original.id)
    #expect(updated.profileRevision == 5)
    #expect(updated.createdAt == original.createdAt)
    #expect(updated.updatedAt == committedAt)
    #expect(updated.sourceProvenance == original.sourceProvenance)
    #expect(updated.credentialLinks == original.credentialLinks)
    #expect(updated.lastSuccessfulConnectionAt == original.lastSuccessfulConnectionAt)
    #expect(updated.lastLaunchAttemptAt == original.lastLaunchAttemptAt)
    #expect(updated.displayName == draft.displayName)
    #expect(updated.identityFileReferences.map(\.path) == draft.identityFilePaths)
    #expect(updated.tags == draft.tags)
    #expect(updated.supportedOptions.setEnv == draft.setEnv)
    #expect(
      try store.updateProfile(
        id: original.id,
        expectedRevision: SSHProfileRevision(4),
        draft: draft) == .stale)
    #expect(
      try store.updateProfile(
        id: UUID(),
        expectedRevision: SSHProfileRevision(1),
        draft: draft) == .missing)
  }

  @Test
  func updateClearsUsernameToNull() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let original = try preservedProfile(revision: 2)
    let baseStore = SSHProfileStore(database: database)
    try baseStore.insert(profile: original)
    let store = fixedStore(
      database: database,
      id: UUID(),
      timestamp: Date(timeIntervalSince1970: 8_000))
    let draft = try SSHProfileEditableDraft(
      displayName: original.displayName,
      address: original.address,
      port: original.port)

    let updated = try succeeded(
      try store.updateProfile(
        id: original.id,
        expectedRevision: SSHProfileRevision(2),
        draft: draft))

    #expect(updated.username == nil)
    #expect(try store.profile(id: original.id) == .valid(updated))
    #expect(
      try database.queue.read { db in
        try Int.fetchOne(
          db,
          sql: "SELECT username IS NULL FROM ssh_profiles WHERE id = ?",
          arguments: [original.id.uuidString])
      } == 1)
  }

  @Test
  func scalarAndChildFailuresRollBackEntireUpdate() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let original = try preservedProfile(revision: 2)
    let baseStore = SSHProfileStore(database: database)
    try baseStore.insert(profile: original)
    let store = fixedStore(database: database, id: UUID(), timestamp: Date(timeIntervalSince1970: 9_000))
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_profile_scalar BEFORE UPDATE ON ssh_profiles
          WHEN NEW.display_name = 'ROLLBACK_SCALAR_SENTINEL'
          BEGIN SELECT RAISE(ABORT, 'injected scalar failure'); END
          """)
    }

    #expect(
      try store.updateProfile(
        id: original.id,
        expectedRevision: SSHProfileRevision(2),
        draft: completeDraft(name: "ROLLBACK_SCALAR_SENTINEL")) == .failed(.transactionFailed))
    #expect(try baseStore.profile(id: original.id) == .valid(original))

    try rejectTag("ROLLBACK_UPDATE_CHILD_SENTINEL", in: database)
    #expect(
      try store.updateProfile(
        id: original.id,
        expectedRevision: SSHProfileRevision(2),
        draft: completeDraft(tags: ["replacement", "ROLLBACK_UPDATE_CHILD_SENTINEL"]))
        == .failed(.transactionFailed))
    #expect(try baseStore.profile(id: original.id) == .valid(original))
  }

  @Test
  func favoriteDuplicateAndDeleteFailuresLeaveTheOriginalSnapshotIntact() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let original = try preservedProfile(revision: 2)
    let baseStore = SSHProfileStore(database: database)
    try baseStore.insert(profile: original)
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_favorite BEFORE UPDATE ON ssh_profiles
          WHEN NEW.id = '\(original.id.uuidString)' AND NEW.is_favorite != OLD.is_favorite
          BEGIN SELECT RAISE(ABORT, 'injected favorite failure'); END
          """)
      try db.execute(
        sql: """
          CREATE TRIGGER reject_duplicate_tag BEFORE INSERT ON ssh_profile_tags
          WHEN NEW.tag = 'original-tag'
          BEGIN SELECT RAISE(ABORT, 'injected duplicate child failure'); END
          """)
      try db.execute(
        sql: """
          CREATE TRIGGER reject_cascade_child BEFORE DELETE ON ssh_profile_tags
          WHEN OLD.profile_id = '\(original.id.uuidString)'
          BEGIN SELECT RAISE(ABORT, 'injected cascade failure'); END
          """)
    }
    let store = fixedStore(
      database: database,
      id: UUID(uuidString: "45454545-4545-4545-4545-454545454545")!,
      timestamp: Date(timeIntervalSince1970: 9_500))

    #expect(
      try store.setFavorite(
        id: original.id,
        expectedRevision: SSHProfileRevision(2),
        isFavorite: true) == .failed(.transactionFailed))
    #expect(
      try store.duplicateProfile(
        sourceID: original.id,
        expectedRevision: SSHProfileRevision(2)) == .failed(.transactionFailed))
    #expect(
      try store.deleteProfile(
        id: original.id,
        expectedRevision: SSHProfileRevision(2)) == .failed(.transactionFailed))
    #expect(try baseStore.profile(id: original.id) == .valid(original))
    #expect(try baseStore.listProfiles() == [.valid(original)])
  }

  @Test
  func favoriteChangesOnlyFavoriteRevisionAndUpdatedTimestamp() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let original = try preservedProfile(revision: 6)
    try SSHProfileStore(database: database).insert(profile: original)
    let store = fixedStore(database: database, id: UUID(), timestamp: Date(timeIntervalSince1970: 10_000))

    let favorite = try succeeded(
      try store.setFavorite(
        id: original.id,
        expectedRevision: SSHProfileRevision(6),
        isFavorite: !original.isFavorite))

    #expect(favorite.profileRevision == 7)
    #expect(favorite.updatedAt == Date(timeIntervalSince1970: 10_000))
    #expect(favorite.isFavorite == !original.isFavorite)
    #expect(try replacingMutationFields(in: favorite, from: original) == original)
    #expect(
      try store.setFavorite(
        id: original.id,
        expectedRevision: SSHProfileRevision(6),
        isFavorite: original.isFavorite) == .stale)
    #expect(
      try store.setFavorite(
        id: UUID(),
        expectedRevision: SSHProfileRevision(1),
        isFavorite: true) == .missing)
  }

  @Test
  func favoriteRejectsAnInvalidCommitTimestampWithoutChangingAnyStoredValue() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let original = try preservedProfile(revision: 6)
    let baseStore = SSHProfileStore(database: database)
    try baseStore.insert(profile: original)
    let store = fixedStore(
      database: database,
      id: UUID(),
      timestamp: Date(timeIntervalSince1970: 500))
    let before = try rawProfileSnapshot(id: original.id, in: database)

    #expect(
      try store.setFavorite(
        id: original.id,
        expectedRevision: SSHProfileRevision(6),
        isFavorite: true) == .unavailable)

    #expect(try rawProfileSnapshot(id: original.id, in: database) == before)
    #expect(try baseStore.profile(id: original.id) == .valid(original))
  }

  @Test
  func duplicateUsesFreshIdentityAndClearsNonEditableMetadata() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let original = try preservedProfile(revision: 3)
    try SSHProfileStore(database: database).insert(profile: original)
    let duplicateID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    let store = fixedStore(
      database: database,
      id: duplicateID,
      timestamp: Date(timeIntervalSince1970: 11_000))
    let duplicate = try succeeded(
      try store.duplicateProfile(
        sourceID: original.id,
        expectedRevision: SSHProfileRevision(3)))

    #expect(duplicate.id == duplicateID)
    #expect(duplicate.profileRevision == 1)
    #expect(duplicate.createdAt == Date(timeIntervalSince1970: 11_000))
    #expect(duplicate.updatedAt == duplicate.createdAt)
    #expect(duplicate.displayName == original.displayName)
    #expect(duplicate.address == original.address)
    #expect(duplicate.identityFileReferences == original.identityFileReferences)
    #expect(duplicate.supportedOptions == original.supportedOptions)
    #expect(duplicate.tags == original.tags)
    #expect(duplicate.isFavorite == original.isFavorite)
    #expect(duplicate.sourceProvenance == nil)
    #expect(duplicate.credentialLinks.isEmpty)
    #expect(duplicate.lastSuccessfulConnectionAt == nil)
    #expect(duplicate.lastLaunchAttemptAt == nil)
    #expect(
      try store.duplicateProfile(
        sourceID: original.id,
        expectedRevision: SSHProfileRevision(2)) == .stale)
    #expect(
      try store.duplicateProfile(
        sourceID: UUID(),
        expectedRevision: SSHProfileRevision(1)) == .missing)
  }

  @Test
  func validDeleteChecksRevisionAndCascadesOnlyTheTarget() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let target = try preservedProfile(revision: 2)
    let survivor = try preservedProfile(id: UUID(), revision: 1, name: "survivor")
    let store = SSHProfileStore(database: database)
    try store.insert(profile: target)
    try store.insert(profile: survivor)

    #expect(
      try store.deleteProfile(id: target.id, expectedRevision: SSHProfileRevision(1)) == .stale)
    #expect(try store.profile(id: target.id) == .valid(target))
    #expect(
      try store.deleteProfile(id: target.id, expectedRevision: SSHProfileRevision(2))
        == .succeeded(SSHProfileMutationAcknowledgement()))
    #expect(try store.profile(id: target.id) == nil)
    #expect(try store.profile(id: survivor.id) == .valid(survivor))
    #expect(
      try store.deleteProfile(id: target.id, expectedRevision: SSHProfileRevision(2)) == .missing)
  }

  @Test
  func launchAttemptRecencyIsMonotonicAndSurvivesReopen() async throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try preservedProfile(revision: 9)
    let store = SSHProfileStore(database: database)
    try store.insert(profile: profile)
    let attempts = [12_000.0, 11_000.0, 13_000.0, 12_500.0]

    await withTaskGroup(of: Void.self) { group in
      for attempt in attempts {
        group.addTask {
          _ = try? store.recordLaunchAttempt(
            id: profile.id,
            at: Date(timeIntervalSince1970: attempt))
        }
      }
    }

    let updated = try validProfile(try store.profile(id: profile.id))
    #expect(updated.lastLaunchAttemptAt == Date(timeIntervalSince1970: 13_000))
    #expect(updated.profileRevision == profile.profileRevision)
    #expect(updated.updatedAt == profile.updatedAt)
    #expect(updated.lastSuccessfulConnectionAt == profile.lastSuccessfulConnectionAt)
    #expect(
      try store.recordLaunchAttempt(id: UUID(), at: Date(timeIntervalSince1970: 14_000))
        == .missing)
    try database.close()
    let reopened = SSHProfileStore(database: try AppDatabase.open(at: databaseURL))
    #expect(
      try validProfile(try reopened.profile(id: profile.id)).lastLaunchAttemptAt
        == Date(timeIntervalSince1970: 13_000))
  }

  @Test
  func mutationSentinelsAreNotWrittenToActivityEvents() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = fixedStore(database: database, id: UUID(), timestamp: Date(timeIntervalSince1970: 15_000))
    _ = try store.createProfile(
      draft: completeDraft(
        name: "ACTIVITY_DISPLAY_SENTINEL",
        tags: ["ACTIVITY_TAG_SENTINEL"]))

    let activityRows = try database.queue.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM activity_events")
    }
    #expect(activityRows.isEmpty)
  }

  @Test
  func everyMutationKindWritesNoSensitiveActivityDiagnostics() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    let duplicateID = UUID()
    let store = fixedStore(
      database: database,
      id: profileID,
      timestamp: Date(timeIntervalSince1970: 15_000))
    _ = try succeeded(
      try store.createProfile(
        draft: completeDraft(
          name: "ALL_MUTATIONS_CREATE_SENTINEL",
          tags: ["ALL_MUTATIONS_TAG_SENTINEL"])))
    _ = try succeeded(
      try store.updateProfile(
        id: profileID,
        expectedRevision: SSHProfileRevision(1),
        draft: completeDraft(name: "ALL_MUTATIONS_UPDATE_SENTINEL")))
    _ = try succeeded(
      try store.setFavorite(
        id: profileID,
        expectedRevision: SSHProfileRevision(2),
        isFavorite: false))
    _ = try store.recordLaunchAttempt(id: profileID, at: Date(timeIntervalSince1970: 15_100))

    let duplicateStore = fixedStore(
      database: database,
      id: duplicateID,
      timestamp: Date(timeIntervalSince1970: 15_200))
    _ = try succeeded(
      try duplicateStore.duplicateProfile(
        sourceID: profileID,
        expectedRevision: SSHProfileRevision(3)))
    _ = try duplicateStore.deleteProfile(
      id: duplicateID,
      expectedRevision: SSHProfileRevision(1))

    let recoverySource = try preservedProfile(id: UUID(), revision: 4)
    try store.insert(profile: recoverySource)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [recoverySource.id.uuidString])
    }
    guard case .available(let intent) = try store.recoveryIntent(id: recoverySource.id) else {
      throw MutationTestError.notSucceeded
    }
    _ = try succeeded(
      try store.recoverProfile(
        id: recoverySource.id,
        token: intent.token,
        draft: completeDraft(name: "ALL_MUTATIONS_RECOVERY_SENTINEL")))
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [recoverySource.id.uuidString])
    }
    guard case .succeeded(let deletionToken) = try store.invalidDeletionToken(id: recoverySource.id)
    else { throw MutationTestError.notSucceeded }
    _ = try store.deleteInvalidProfile(id: recoverySource.id, token: deletionToken)
    _ = try store.deleteProfile(id: profileID, expectedRevision: SSHProfileRevision(3))

    let activityRows = try database.queue.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM activity_events")
    }
    #expect(activityRows.isEmpty)
  }

  private func fixedStore(database: AppDatabase, id: UUID, timestamp: Date) -> SSHProfileStore {
    SSHProfileStore(database: database, commitTimestamp: { _ in timestamp }, profileID: { _ in id })
  }

  private func completeDraft(
    name: String = "complete-sensitive-name",
    tags: [String] = ["second-sensitive-tag", "first-sensitive-tag"]
  ) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: name,
      address: "sensitive-host.example",
      username: "sensitive-user",
      port: 2222,
      identityFilePaths: ["/sensitive/second-key", "/sensitive/first-key"],
      tags: tags,
      isFavorite: true,
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [
        SSHEnvironmentAssignment(name: "SECOND_SECRET", value: "second-value"),
        SSHEnvironmentAssignment(name: "FIRST_SECRET", value: "first-value"),
      ],
      permitLocalCommand: .yes,
      localCommand: "echo sensitive-command")
  }

  private func preservedProfile(
    id: UUID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
    revision: UInt64,
    name: String = "original-sensitive-name"
  ) throws -> SSHProfile {
    let sourceID = "/sensitive/source/config"
    return try SSHProfile(
      id: id,
      profileRevision: revision,
      displayName: name,
      address: "original-sensitive.example",
      username: "original-user",
      port: 2200,
      authenticationMode: .identityFile,
      identityFileReferences: [SSHIdentityFileReference(path: "/original/key")],
      supportedOptions: SSHProfileOptions(
        identitiesOnly: .yes,
        addKeysToAgent: .ask,
        setEnv: [SSHEnvironmentAssignment(name: "ORIGINAL_SECRET", value: "original-value")],
        permitLocalCommand: .yes,
        localCommand: "echo original-command"),
      credentialLinks: [],
      tags: ["original-tag"],
      isFavorite: false,
      sourceProvenance: SSHProfileSourceProvenance(
        sourceID: sourceID,
        hostSelector: "original-alias",
        declaration: SSHSourceSpan(sourceID: sourceID, startLine: 4, endLine: 7),
        contributingSpans: [SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 2)],
        importerVersion: 2),
      createdAt: Date(timeIntervalSince1970: 1_000),
      updatedAt: Date(timeIntervalSince1970: 1_100),
      lastSuccessfulConnectionAt: Date(timeIntervalSince1970: 1_200),
      lastLaunchAttemptAt: Date(timeIntervalSince1970: 1_300))
  }

  private func replacingMutationFields(in mutated: SSHProfile, from original: SSHProfile) throws
    -> SSHProfile
  {
    try SSHProfile(
      id: mutated.id,
      profileRevision: original.profileRevision,
      displayName: mutated.displayName,
      address: mutated.address,
      username: mutated.username,
      port: mutated.port,
      authenticationMode: mutated.authenticationMode,
      identityFileReferences: mutated.identityFileReferences,
      supportedOptions: mutated.supportedOptions,
      credentialLinks: mutated.credentialLinks,
      tags: mutated.tags,
      isFavorite: original.isFavorite,
      sourceProvenance: mutated.sourceProvenance,
      createdAt: mutated.createdAt,
      updatedAt: original.updatedAt,
      lastSuccessfulConnectionAt: mutated.lastSuccessfulConnectionAt,
      lastLaunchAttemptAt: mutated.lastLaunchAttemptAt)
  }

  private func rejectTag(_ tag: String, in database: AppDatabase) throws {
    let escapedTag = tag.replacingOccurrences(of: "'", with: "''")
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_profile_tag BEFORE INSERT ON ssh_profile_tags
          WHEN NEW.tag = '\(escapedTag)'
          BEGIN SELECT RAISE(ABORT, 'injected child failure'); END
          """)
    }
  }

  private func childRowCount(in database: AppDatabase) throws -> Int {
    try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ssh_profile_tags") ?? -1
    }
  }

  private func allChildRowCount(in database: AppDatabase) throws -> Int {
    try database.queue.read { db in
      try ["ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_set_env"].reduce(0) {
        $0 + (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($1)") ?? 0)
      }
    }
  }

  private func rejectChildOperation(
    _ operation: String,
    table: String,
    in database: AppDatabase
  ) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_\(operation.lowercased())_\(table)
          BEFORE \(operation) ON \(table)
          BEGIN SELECT RAISE(ABORT, 'injected editable child failure'); END
          """)
    }
  }

  private func rawProfileSnapshot(id: UUID, in database: AppDatabase) throws -> [Row] {
    try database.queue.read { db in
      var rows = [try #require(
        try Row.fetchOne(db, sql: "SELECT * FROM ssh_profiles WHERE id = ?", arguments: [id.uuidString]))]
      for (table, ordering) in [
        ("ssh_profile_identity_files", "position"),
        ("ssh_profile_tags", "position"),
        ("ssh_profile_credential_links", "purpose"),
        ("ssh_profile_credential_links_legacy_invalid", "position"),
        ("ssh_profile_set_env", "position"),
        ("ssh_profile_provenance_spans", "position"),
      ] {
        rows.append(
          contentsOf: try Row.fetchAll(
            db,
            sql: "SELECT * FROM \(table) WHERE profile_id = ? ORDER BY \(ordering)",
            arguments: [id.uuidString]))
      }
      return rows
    }
  }

  private func succeeded<T: Sendable & Equatable>(
    _ outcome: SSHProfileMutationOutcome<T>
  ) throws -> T {
    guard case .succeeded(let value) = outcome else { throw MutationTestError.notSucceeded }
    return value
  }

  private func validProfile(_ result: SSHProfileReadResult?) throws -> SSHProfile {
    guard case .valid(let profile) = result else { throw MutationTestError.notValid }
    return profile
  }
}

private enum MutationTestError: Error {
  case notSucceeded
  case notValid
}

private final class MutationTransactionProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var recordedValues: [Bool] = []

  var values: [Bool] {
    lock.withLock { recordedValues }
  }

  func record(_ value: Bool) {
    lock.withLock { recordedValues.append(value) }
  }
}

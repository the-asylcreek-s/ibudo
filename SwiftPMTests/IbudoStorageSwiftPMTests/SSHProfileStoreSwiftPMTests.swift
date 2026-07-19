import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SSHProfileStore")
struct SSHProfileStoreSwiftPMTests {
  @Test
  func cancellationAfterFirstCandidateRollsBackEntireImportedBatch() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let gate = BlockingCandidateInsertGate()
    let store = SSHProfileStore(
      database: database,
      commitTimestamp: { _ in Date(timeIntervalSince1970: 1_800_000_000) },
      profileID: { _ in UUID() },
      afterCandidateInsert: { index in
        guard index == 0 else { return }
        gate.block()
      })
    let sentinel = try completeProfile(id: UUID(), displayName: "sentinel")
    try store.insert(profile: sentinel)
    let before = try store.listProfiles()
    let confirmation = Task.detached {
      try store.insertImportedCandidates([
        try completeProfile(id: UUID(), displayName: "first"),
        try completeProfile(id: UUID(), displayName: "second"),
      ])
    }

    await Task.detached { gate.waitUntilBlocked() }.value
    confirmation.cancel()
    gate.release()
    var wasCancelled = false
    do {
      _ = try await confirmation.value
    } catch is CancellationError {
      wasCancelled = true
    }

    #expect(wasCancelled)
    #expect(try store.listProfiles() == before)
  }

  @Test
  func importedBatchGeneratesTimestampAndIDsInsideTransactionInPreviewOrder() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let firstID = UUID(uuidString: "66666666-6666-6666-6666-666666666666")!
    let secondID = UUID(uuidString: "77777777-7777-7777-7777-777777777777")!
    let generatedIDs = LockedValues([firstID, secondID])
    let transactionStates = LockedValues<[Bool]>([])
    let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
    let store = SSHProfileStore(
      database: database,
      commitTimestamp: { db in
        transactionStates.append(db.isInsideTransaction)
        return timestamp
      },
      profileID: { db in
        transactionStates.append(db.isInsideTransaction)
        return generatedIDs.removeFirst()
      }
    )

    let inserted = try store.insertImportedCandidates([
      try completeProfile(id: UUID(), displayName: "first"),
      try completeProfile(id: UUID(), displayName: "second"),
    ])

    #expect(inserted.map(\.id) == [firstID, secondID])
    #expect(inserted.map(\.displayName) == ["first", "second"])
    #expect(inserted.allSatisfy { $0.createdAt == timestamp })
    #expect(transactionStates.values == [true, true, true])
  }

  @Test
  func genericInsertRejectsCredentialBearingProfilesWithoutCreatingCrossProfileLinks() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let owner = try completeProfile(id: UUID(), displayName: "owner")
    let candidate = try completeProfile(
      id: UUID(), displayName: "candidate", includeCredentialLinks: true)
    try store.insert(profile: owner)
    try seedCredentialMetadata(for: candidate, in: database)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, ?, ?)",
        arguments: [
          owner.id.uuidString,
          SSHCredentialPurpose.loginPassword.rawValue,
          candidate.credentialLinks[0].credentialID.rawValue.uuidString,
        ])
    }

    #expect(throws: SSHProfileValidationError.invalidCredentialLink) {
      try store.insert(profile: candidate)
    }
    #expect(try store.profile(id: candidate.id) == nil)
    #expect(
      try SSHCredentialStore(database: database).referenceCount(
        credentialID: candidate.credentialLinks[0].credentialID) == 1)
  }

  @Test
  func importedCandidatesRejectCredentialBearingProfiles() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let candidate = try completeProfile(id: UUID(), includeCredentialLinks: true)

    #expect(throws: SSHProfileValidationError.invalidCredentialLink) {
      _ = try store.insertImportedCandidates([candidate])
    }
    #expect(try store.listProfiles().isEmpty)
  }

  @Test
  func listProfilesUsesConstantQueryCountAsProfileCountGrows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let statements = LockedValues<[String]>([])
    database.queue.writeWithoutTransaction { db in
      db.trace(options: .statement) { event in
        if case .statement(let statement) = event,
          statement.sql.uppercased().hasPrefix("SELECT")
        {
          statements.append(statement.sql)
        }
      }
    }
    try store.insert(profile: completeProfile(id: UUID(), displayName: "one"))
    statements.removeAll()
    _ = try store.listProfiles()
    let oneProfileQueryCount = statements.values.count
    for index in 2...6 {
      try store.insert(profile: completeProfile(id: UUID(), displayName: "profile-\(index)"))
    }
    statements.removeAll()

    let results = try store.listProfiles()

    #expect(results.count == 6)
    #expect(statements.values.count == oneProfileQueryCount)
    #expect(oneProfileQueryCount == 7)
  }

  @Test
  func listProfilesStreamsEveryParentAndBoundsExcessChildrenPerProfile() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let observations = LockedValues<[SSHProfileRecoveryReadObservation]>([])
    let store = SSHProfileStore(
      database: database,
      recoveryObservation: observations.append
    )
    let excessProfile = try completeProfile(id: UUID(), displayName: "excess")
    try store.insert(profile: excessProfile)
    let expectedOtherIDs = (0..<320).map { _ in UUID() }
    try database.queue.write { db in
      for (index, id) in expectedOtherIDs.enumerated() {
        try db.execute(
          sql: """
            INSERT INTO ssh_profiles
            (id, profile_revision, display_name, address, authentication_mode, is_favorite,
             created_at, updated_at)
            VALUES (?, 1, ?, 'bounded.example', 'agent_or_default', 0, 10, 10)
            """,
          arguments: [id.uuidString, "other-\(index)"]
        )
      }
      let lastPosition = 4_095
      try db.execute(
        sql: """
          WITH RECURSIVE positions(position) AS (
            VALUES(2) UNION ALL SELECT position + 1 FROM positions WHERE position < ?
          )
          INSERT INTO ssh_profile_identity_files(profile_id, position, path)
          SELECT ?, position, '/keys/excess-' || position FROM positions
          """,
        arguments: [lastPosition, excessProfile.id.uuidString]
      )
      try db.execute(
        sql: """
          WITH RECURSIVE positions(position) AS (
            VALUES(2) UNION ALL SELECT position + 1 FROM positions WHERE position < ?
          )
          INSERT INTO ssh_profile_tags(profile_id, position, tag)
          SELECT ?, position, 'tag-' || position FROM positions
          """,
        arguments: [lastPosition, excessProfile.id.uuidString]
      )
      try db.execute(
        sql: """
          WITH RECURSIVE positions(position) AS (
            VALUES(2) UNION ALL SELECT position + 1 FROM positions WHERE position < ?
          )
          INSERT INTO ssh_profile_credential_links_legacy_invalid(profile_id, position, credential_id)
          SELECT ?, position, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' FROM positions
          """,
        arguments: [lastPosition, excessProfile.id.uuidString]
      )
      try db.execute(
        sql: """
          WITH RECURSIVE positions(position) AS (
            VALUES(2) UNION ALL SELECT position + 1 FROM positions WHERE position < ?
          )
          INSERT INTO ssh_profile_set_env(profile_id, position, name, value)
          SELECT ?, position, 'KEY', 'value-' || position FROM positions
          """,
        arguments: [lastPosition, excessProfile.id.uuidString]
      )
      try db.execute(
        sql: """
          WITH RECURSIVE positions(position) AS (
            VALUES(2) UNION ALL SELECT position + 1 FROM positions WHERE position < ?
          )
          INSERT INTO ssh_profile_provenance_spans(
            profile_id, position, source_id, start_line, end_line
          )
          SELECT ?, position, '~/.ssh/config', position + 20, position + 20 FROM positions
          """,
        arguments: [lastPosition, excessProfile.id.uuidString]
      )
    }
    let statements = LockedValues<[String]>([])
    database.queue.writeWithoutTransaction { db in
      db.trace(options: .statement) { event in
        if case .statement(let statement) = event,
          statement.sql.uppercased().hasPrefix("SELECT")
        {
          statements.append(statement.sql)
        }
      }
    }

    let results = try store.listProfiles()

    #expect(results.count == expectedOtherIDs.count + 1)
    #expect(statements.values.count == 7)
    #expect(
      results.first
        == .invalid(
          try SSHProfileInvalidResult(
            profileID: excessProfile.id,
            reasonCodes: [.tooManyValues]
          )))
    let validIDs = Set(results.compactMap { result -> UUID? in
      guard case .valid(let profile) = result else { return nil }
      return profile.id
    })
    #expect(validIDs == Set(expectedOtherIDs))
    let metadata: [(String, Int, Int)] = observations.values.compactMap { observation in
      guard
        case .listChildMetadata(
          let table,
          let maximumRetainedRowCount,
          let limit
        ) = observation
      else { return nil }
      return (table, maximumRetainedRowCount, limit)
    }
    #expect(metadata.count == 6)
    #expect(Set(metadata.map { $0.0 }).count == 6)
    #expect(metadata.filter { $0.1 > 0 }.allSatisfy { $0.1 == 257 && $0.2 == 257 })
  }

  @Test
  func profileLookupScopesEveryChildQueryToRequestedProfile() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let target = try completeProfile(id: UUID(), displayName: "target")
    try store.insert(profile: target)
    for index in 1...12 {
      try store.insert(profile: completeProfile(id: UUID(), displayName: "other-\(index)"))
    }
    let statements = LockedValues<[String]>([])
    database.queue.writeWithoutTransaction { db in
      db.trace(options: .statement) { event in
        if case .statement(let statement) = event,
          statement.sql.uppercased().hasPrefix("SELECT")
        {
          statements.append(statement.sql)
        }
      }
    }

    #expect(try store.profile(id: target.id) == .valid(target))
    let childStatements = statements.values.filter { $0.contains("ssh_profile_") }
    #expect(statements.values.count == 7)
    #expect(childStatements.count == 6)
    #expect(childStatements.allSatisfy { $0.contains("WHERE profile_id = ?") })
  }

  @Test
  func insertAndReopenRoundTripsEveryFieldAndOrderedChildren() throws {
    let url = StorageTestFixture.temporaryDatabaseURL()
    let database = try AppDatabase.open(at: url)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try completeProfile(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
      includeCredentialLinks: true)
    try seedCredentialMetadata(for: profile, in: database)

    try insertRawProfile(profile, in: database)
    try database.close()
    let reopened = try AppDatabase.open(at: url)

    #expect(try SSHProfileStore(database: reopened).profile(id: profile.id) == .valid(profile))
    #expect(try SSHProfileStore(database: reopened).listProfiles() == [.valid(profile)])
  }

  @Test
  func validAndMalformedRowsCoexistAsTypedReadResultsWithoutRawValues() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let valid = try completeProfile(id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!)
    try SSHProfileStore(database: database).insert(profile: valid)
    let invalidID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    let invalidPortID = UUID(uuidString: "33333333-3333-3333-3333-333333333334")!
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, authentication_mode, is_favorite, created_at, updated_at)
          VALUES (?, 1, '', 'raw-secret-address', 'agent_or_default', 0, 10, 10)
          """, arguments: [invalidID.uuidString])
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, port, authentication_mode, is_favorite, created_at, updated_at)
          VALUES (?, 1, 'invalid port', 'host.example', 70000, 'agent_or_default', 0, 10, 10)
          """, arguments: [invalidPortID.uuidString])
    }

    let results = try SSHProfileStore(database: database).listProfiles()

    #expect(results.first == .valid(valid))
    #expect(
      results[1]
        == .invalid(
          try SSHProfileInvalidResult(
            profileID: invalidID, reasonCodes: [.emptyDisplayName])))
    #expect(
      results[2]
        == .invalid(
          try SSHProfileInvalidResult(
            profileID: invalidPortID, reasonCodes: [.invalidPort])))
  }

  @Test
  func oversizedParentAndChildTextStayBoundedAcrossProfileAndListReads() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let parentID = UUID()
    let childID = UUID()
    try store.insert(profile: completeProfile(id: parentID, displayName: "parent"))
    try store.insert(profile: completeProfile(id: childID, displayName: "child"))
    let oversizedParent = String(
      repeating: "p",
      count: 4 * SSHProfileLimits.maxDisplayNameLength + 1
    )
    let oversizedChild = String(
      repeating: "t",
      count: 4 * SSHProfileLimits.maxTagLength + 1
    )
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = ? WHERE id = ?",
        arguments: [oversizedParent, parentID.uuidString]
      )
      try db.execute(
        sql: "UPDATE ssh_profile_tags SET tag = ? WHERE profile_id = ? AND position = 0",
        arguments: [oversizedChild, childID.uuidString]
      )
    }

    let parentResult = try store.profile(id: parentID)
    let childResult = try store.profile(id: childID)
    let listed = try store.listProfiles()

    #expect(
      parentResult == .invalid(
        try SSHProfileInvalidResult(profileID: parentID, reasonCodes: [.valueTooLong])
      ))
    #expect(
      childResult == .invalid(
        try SSHProfileInvalidResult(profileID: childID, reasonCodes: [.valueTooLong])
      ))
    #expect(listed == [parentResult, childResult].compactMap { $0 })
    #expect(!String(describing: listed).contains(oversizedParent))
    #expect(!String(describing: listed).contains(oversizedChild))
  }

  @Test
  func malformedCredentialMetadataInvalidatesProfileWithoutMaterializingRawValues() throws {
    let corruptions: [(String, DatabaseValueConvertible)] = [
      ("created_at", Data("wrong-type".utf8)),
      ("updated_at", Double.infinity),
      ("created_at", 2.0),
    ]
    for (column, value) in corruptions {
      let database = try StorageTestFixture.migratedDatabase()
      let profile = try completeProfile(
        id: UUID(), displayName: "profile", includeCredentialLinks: true)
      let store = SSHProfileStore(database: database)
      try seedCredentialMetadata(for: profile, in: database)
      try insertRawProfile(profile, in: database)
      try database.queue.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(
          sql: "UPDATE ssh_credentials SET \(column) = ? WHERE id = ?",
          arguments: [value, profile.credentialLinks[0].credentialID.rawValue.uuidString])
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
      }

      let result = try store.profile(id: profile.id)
      #expect(
        result == .invalid(
          try SSHProfileInvalidResult(
            profileID: profile.id, reasonCodes: [.invalidCredentialLink])),
        Comment(rawValue: column))
      #expect(!String(describing: result).contains(String(describing: value)))
    }
  }

  @Test
  func malformedStoredIdentityDoesNotAbortValidProfileSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let valid = try completeProfile(id: UUID(), displayName: "valid")
    try store.insert(profile: valid)
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, authentication_mode, is_favorite,
           created_at, updated_at)
          VALUES ('not-a-uuid', 1, 'malformed identity', 'invalid.example',
                  'agent_or_default', 0, 10, 10)
          """
      )
    }

    let results = try store.listProfiles()

    #expect(results.first == .valid(valid))
    #expect(
      results.last == .invalid(
        try SSHProfileInvalidResult(profileID: nil, reasonCodes: [.invalidSourceIdentity])
      ))
  }

  @Test
  func malformedRowsReturnAccurateBoundedReasonsWhileOperationalFailuresThrow() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let cases: [(UUID, String, SSHProfileFieldReasonCode)] = [
      (UUID(), "bad-auth", .invalidAuthenticationMode),
      (UUID(), "bad-credential", .invalidCredentialLink),
      (UUID(), "bad-span", .invalidSourceSpan),
      (UUID(), "partial-provenance", .invalidSourceProvenance),
      (UUID(), "inverse-partial-provenance", .invalidSourceProvenance),
      (UUID(), "orphan-span", .invalidSourceProvenance),
    ]
    try database.queue.write { db in
      for (id, kind, _) in cases {
        try db.execute(
          sql: """
            INSERT INTO ssh_profiles
            (id, profile_revision, display_name, address, authentication_mode, is_favorite,
             source_id, source_host_selector, source_declaration_start_line,
             source_declaration_end_line, source_kind, source_importer_version,
             created_at, updated_at)
            VALUES (?, 1, ?, 'host', ?, 0, ?, ?, ?, ?, ?, ?, 1, 1)
            """,
          arguments: [
            id.uuidString, kind, kind == "bad-auth" ? "unknown" : "agent_or_default",
            kind == "bad-span" || kind == "partial-provenance" ? "source" : nil,
            kind == "bad-span" || kind == "inverse-partial-provenance" ? "host" : nil,
            kind == "bad-span" ? 1 : nil,
            kind == "bad-span" ? 1 : nil,
            kind == "bad-span" ? "openssh_config" : nil,
            kind == "bad-span" ? 1 : nil,
          ])
        if kind == "bad-credential" {
          try db.execute(
            sql:
              """
              INSERT INTO ssh_profile_credential_links_legacy_invalid
              VALUES (?, 0, 'raw-secret-invalid-uuid')
              """,
            arguments: [id.uuidString])
        }
        if kind == "bad-span" {
          try db.execute(
            sql: "INSERT INTO ssh_profile_provenance_spans VALUES (?, 0, 'source', -1, 2)",
            arguments: [id.uuidString])
        }
        if kind == "orphan-span" {
          try db.execute(
            sql: "INSERT INTO ssh_profile_provenance_spans VALUES (?, 0, 'source', 1, 2)",
            arguments: [id.uuidString])
        }
      }
    }

    let results = try SSHProfileStore(database: database).listProfiles()
    for ((id, _, reason), result) in zip(cases, results) {
      #expect(result == .invalid(try SSHProfileInvalidResult(profileID: id, reasonCodes: [reason])))
    }
    let orphanSpan = cases.first { $0.1 == "orphan-span" }!
    #expect(
      try SSHProfileStore(database: database).profile(id: orphanSpan.0)
        == .invalid(
          try SSHProfileInvalidResult(
            profileID: orphanSpan.0, reasonCodes: [.invalidSourceProvenance])))

    try database.queue.write { db in
      try db.execute(sql: "DROP TABLE ssh_profile_tags")
    }
    #expect(throws: DatabaseError.self) {
      _ = try SSHProfileStore(database: database).listProfiles()
    }
  }

  @Test
  func importedBatchUsesFreshIDsSharedTimestampAndPreservesOrderAndExistingRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let sentinel = try completeProfile(
      id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!)
    try store.insert(profile: sentinel)
    let first = try completeProfile(id: UUID(), displayName: "duplicate", address: "same.example")
    let second = try completeProfile(id: UUID(), displayName: "duplicate", address: "same.example")

    let inserted = try store.insertImportedCandidates([first, second])

    #expect(inserted.map(\.displayName) == ["duplicate", "duplicate"])
    #expect(Set(inserted.map(\.id)).count == 2)
    #expect(!inserted.map(\.id).contains(first.id) && !inserted.map(\.id).contains(second.id))
    #expect(Set(inserted.map(\.createdAt)).count == 1)
    #expect(inserted.allSatisfy { $0.createdAt == $0.updatedAt })
    #expect(inserted.allSatisfy { $0.lastSuccessfulConnectionAt == nil })
    #expect(inserted.allSatisfy { $0.lastLaunchAttemptAt == nil })
    #expect(try store.profile(id: sentinel.id) == .valid(sentinel))
    #expect(try store.listProfiles().count == 3)
  }

  @Test
  func emptyBatchIsANoOpAndMidBatchFailureRollsBackEverythingWithoutDiagnostics() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let sentinel = try completeProfile(
      id: UUID(uuidString: "55555555-5555-5555-5555-555555555555")!)
    try store.insert(profile: sentinel)
    let before = try store.listProfiles()
    #expect(try store.insertImportedCandidates([]).isEmpty)
    #expect(try store.listProfiles() == before)
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_second_profile BEFORE INSERT ON ssh_profiles
          WHEN NEW.display_name = 'reject-me'
          BEGIN SELECT RAISE(ABORT, 'injected failure'); END
          """)
    }

    #expect(throws: (any Error).self) {
      _ = try store.insertImportedCandidates([
        try completeProfile(id: UUID(), displayName: "would-write", address: "same.example"),
        try completeProfile(id: UUID(), displayName: "reject-me", address: "same.example"),
      ])
    }
    #expect(try store.listProfiles() == before)
    let activityCount = try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM activity_events") ?? -1
    }
    #expect(activityCount == 0)
  }

  private func completeProfile(
    id: UUID,
    displayName: String = "Production",
    address: String = "prod.example",
    includeCredentialLinks: Bool = false
  ) throws -> SSHProfile {
    let sourceID = "~/.ssh/config"
    let provenance = try SSHProfileSourceProvenance(
      sourceID: sourceID,
      hostSelector: "prod",
      declaration: SSHSourceSpan(sourceID: sourceID, startLine: 3, endLine: 8),
      contributingSpans: [
        try SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 2),
        try SSHSourceSpan(sourceID: sourceID, startLine: 9, endLine: 11),
      ],
      importerVersion: 1
    )
    return try SSHProfile(
      id: id,
      displayName: displayName,
      address: address,
      username: "deploy",
      port: 2222,
      authenticationMode: .interactive,
      identityFileReferences: [
        try SSHIdentityFileReference(path: "/keys/second"),
        try SSHIdentityFileReference(path: "/keys/first"),
      ],
      supportedOptions: try SSHProfileOptions(
        identitiesOnly: .yes,
        addKeysToAgent: .confirm,
        setEnv: [
          try SSHEnvironmentAssignment(name: "SECOND", value: "2"),
          try SSHEnvironmentAssignment(name: "FIRST", value: "1"),
        ],
        permitLocalCommand: .yes,
        localCommand: "echo ready"
      ),
      credentialLinks: includeCredentialLinks ? [
        SSHProfileCredentialLink(
          purpose: .loginPassword,
          credentialID: SSHCredentialID(UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!)),
        SSHProfileCredentialLink(
          purpose: .administratorPassword,
          credentialID: SSHCredentialID(UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")!)),
      ] : [],
      tags: ["second", "first"],
      isFavorite: true,
      sourceProvenance: provenance,
      createdAt: Date(timeIntervalSince1970: 1_700_000_000.125),
      updatedAt: Date(timeIntervalSince1970: 1_700_000_001.5),
      lastSuccessfulConnectionAt: Date(timeIntervalSince1970: 1_700_000_002.75),
      lastLaunchAttemptAt: Date(timeIntervalSince1970: 1_700_000_003.875)
    )
  }

  private func seedCredentialMetadata(for profile: SSHProfile, in database: AppDatabase) throws {
    try database.queue.write { db in
      for link in profile.credentialLinks {
        try db.execute(
          sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
          arguments: [link.credentialID.rawValue.uuidString])
      }
    }
  }

  private func insertRawProfile(_ profile: SSHProfile, in database: AppDatabase) throws {
    try database.queue.write { db in
      try SSHProfileRowCodec.insert(profile, in: db)
    }
  }
}

private final class BlockingCandidateInsertGate: @unchecked Sendable {
  private let entered = DispatchSemaphore(value: 0)
  private let released = DispatchSemaphore(value: 0)

  func block() {
    entered.signal()
    released.wait()
  }

  func waitUntilBlocked() { entered.wait() }
  func release() { released.signal() }
}

private final class LockedValues<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value

  init(_ value: Value) {
    self.storage = value
  }

  var values: Value {
    lock.withLock { storage }
  }
}

extension LockedValues where Value == [Bool] {
  func append(_ value: Bool) {
    lock.withLock { storage.append(value) }
  }
}

extension LockedValues where Value == [UUID] {
  func removeFirst() -> UUID {
    lock.withLock { storage.removeFirst() }
  }
}

extension LockedValues where Value == [String] {
  func append(_ value: String) {
    lock.withLock { storage.append(value) }
  }

  func removeAll() {
    lock.withLock { storage.removeAll() }
  }
}

extension LockedValues where Value == [SSHProfileRecoveryReadObservation] {
  func append(_ value: SSHProfileRecoveryReadObservation) {
    lock.withLock { storage.append(value) }
  }
}

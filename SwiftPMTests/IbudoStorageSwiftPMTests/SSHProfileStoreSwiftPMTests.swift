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
    #expect(oneProfileQueryCount == 6)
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
    #expect(statements.values.count == 6)
    #expect(childStatements.count == 5)
    #expect(childStatements.allSatisfy { $0.contains("WHERE profile_id = ?") })
  }

  @Test
  func insertAndReopenRoundTripsEveryFieldAndOrderedChildren() throws {
    let url = StorageTestFixture.temporaryDatabaseURL()
    let database = try AppDatabase.open(at: url)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try completeProfile(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!)

    try SSHProfileStore(database: database).insert(profile: profile)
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
              "INSERT INTO ssh_profile_credential_links VALUES (?, 0, 'raw-secret-invalid-uuid')",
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
    id: UUID, displayName: String = "Production", address: String = "prod.example"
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
      credentialLinks: [
        SSHProfileCredentialLink(
          credentialID: SSHCredentialID(UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!)),
        SSHProfileCredentialLink(
          credentialID: SSHCredentialID(UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")!)),
      ],
      tags: ["second", "first"],
      isFavorite: true,
      sourceProvenance: provenance,
      createdAt: Date(timeIntervalSince1970: 1_700_000_000.125),
      updatedAt: Date(timeIntervalSince1970: 1_700_000_001.5),
      lastSuccessfulConnectionAt: Date(timeIntervalSince1970: 1_700_000_002.75)
    )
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

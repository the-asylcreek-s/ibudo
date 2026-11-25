import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

/// Explicit fixture export lets Go verify the actual native schema and codecs.
@Suite("Database server interoperability")
struct DatabaseServerInteropSwiftPMTests {
  @Test
  func nativeWriteWaitsForShortOwnerTransaction() throws {
    let url = StorageTestFixture.temporaryDatabaseURL()
    let database = try AppDatabase.open(at: url)
    let owner = try AppDatabase.open(at: url)
    defer {
      try? owner.close()
      try? database.close()
    }
    try database.queue.write { db in
      try db.execute(sql: "CREATE TABLE close_intents (id INTEGER PRIMARY KEY)")
    }
    let locked = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      defer { finished.signal() }
      do {
        try owner.queue.write { db in
          try db.execute(sql: "INSERT INTO close_intents VALUES (1)")
          locked.signal()
          _ = release.wait(timeout: .now() + 2)
        }
      } catch { Issue.record(error) }
    }
    defer {
      release.signal()
      finished.wait()
    }
    #expect(locked.wait(timeout: .now() + 2) == .success)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { release.signal() }
    try database.queue.write { db in
      try db.execute(sql: "INSERT INTO close_intents VALUES (2)")
    }
    let count = try database.queue.read {
      try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM close_intents")
    }
    #expect(count == 2)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_STORAGE_INTEROP_FIXTURE"] != nil))
  func exportNativeFixture() throws {
    let path = try #require(ProcessInfo.processInfo.environment["IBUDO_STORAGE_INTEROP_FIXTURE"])
    let result = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: URL(fileURLWithPath: path))
    )
    .bootstrap()
    defer { try? result.database.close() }
    let store = SSHProfileStore(database: result.database)
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    try SessionServerInteropSwiftPMTests.seed(result.database, at: date)
    let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let profile = try SSHProfile(
      id: id, profileRevision: 7, displayName: "Interop owner", address: "example.invalid",
      identityFileReferences: [
        try SSHIdentityFileReference(path: "~/.ssh/second"),
        try SSHIdentityFileReference(path: "~/.ssh/first"),
      ],
      tags: ["second", "first"], createdAt: date, updatedAt: date)
    try store.insert(profile: profile)
    struct LaunchFixture: Encodable {
      let profile: SSHProfile
      let arguments: [String]
    }
    let launchProfiles = [
      profile,
      try SSHProfile(
        displayName: "Complete options", address: "example.invalid", username: "owner", port: 2222,
        authenticationMode: .identityFile,
        identityFileReferences: [try SSHIdentityFileReference(path: "~/.ssh/first")],
        supportedOptions: SSHProfileOptions(
          identitiesOnly: .yes, addKeysToAgent: .confirm,
          setEnv: [
            try SSHEnvironmentAssignment(name: "LANG", value: "en_US.UTF-8"),
            try SSHEnvironmentAssignment(name: "QUOTED", value: "a \"b\" \\ c"),
            try SSHEnvironmentAssignment(
              name: SSHRemoteCWDChannel.environmentName, value: "excluded"),
          ],
          permitLocalCommand: .yes, localCommand: "echo connected", proxyCommand: "proxy %h %p",
          connectTimeout: 30, strictHostKeyChecking: .acceptNew,
          userKnownHostsFile: "~/.ssh/known hosts", logLevel: .debug2),
        createdAt: date, updatedAt: date),
    ]
    let launches = try launchProfiles.map {
      try LaunchFixture(
        profile: $0,
        arguments: SSHArgvBuilder().buildInvocation(for: SSHPaneLaunchIdentity(profile: $0))
          .arguments)
    }
    try JSONEncoder().encode(launches).write(to: URL(fileURLWithPath: path + ".launches.json"))
    let invalidID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    try result.database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, authentication_mode, is_favorite, created_at, updated_at)
          VALUES (?, 0, '', 'invalid.example', 'invalid_mode', 0, 1800000000, 1800000000)
          """, arguments: [invalidID])
    }
    try result.database.queue.write { db in
      let rows = [
        ("33333333-2222-3333-4444-555555555555", "port=0, identities_only='invalid'"),
        (
          "44444444-2222-3333-4444-555555555555",
          "source_id='', source_host_selector='host', source_declaration_start_line=1, source_declaration_end_line=2, source_kind='openssh_config', source_importer_version=1"
        ),
        ("--111111-2222-3333-4444-555555555555", "display_name='Malformed ID'"),
        ("55555555-2222-3333-4444-555555555555", "display_name='Lowercase credential'"),
      ]
      for (rowID, assignment) in rows {
        try db.execute(
          sql: """
            INSERT INTO ssh_profiles (id,profile_revision,display_name,address,authentication_mode,is_favorite,created_at,updated_at)
            VALUES (?,1,'Parity fixture','example.invalid','agent_or_default',0,1800000000,1800000000)
            """, arguments: [rowID])
        try db.execute(sql: "UPDATE ssh_profiles SET \(assignment) WHERE id=?", arguments: [rowID])
      }
      let credential = "abcdefab-cdef-abcd-efab-cdefabcdefab"
      try db.execute(
        sql:
          "INSERT INTO ssh_credentials(id,created_at,updated_at) VALUES (?,1800000000,1800000000)",
        arguments: [credential])
      try db.execute(
        sql:
          "INSERT INTO ssh_profile_credential_links(profile_id,purpose,credential_id) VALUES ('55555555-2222-3333-4444-555555555555','login_password',?)",
        arguments: [credential])
    }
    try result.database.queue.write { db in
      try db.execute(sql: """
        INSERT INTO activity_events
          (id, occurred_at, category, event_type, severity, status, summary, attention_state, metadata)
        VALUES ('interop-adoption', '2026-01-01T00:00:00Z', 'system', 'interop.adoption',
          'info', 'succeeded', 'Adopt activity', 'none', '{}')
        """)
    }
    let digests = try result.database.queue.read { db in
      try [id, UUID(uuidString: invalidID)!].reduce(into: [String: String]()) { values, id in
        values[id.uuidString] = try SSHProfileExactFingerprint.digest(
          id: id, in: db, observe: { _ in })
      }
    }
    try JSONEncoder().encode(digests).write(to: URL(fileURLWithPath: path + ".fingerprints.json"))
    let malformedCount = try SSHProfileInteropFixture.insertMalformedMatrix(in: result.database)
    let reads = try store.listProfiles()
    try JSONEncoder().encode(reads).write(to: URL(fileURLWithPath: path + ".profiles.json"))
    var individualReads: [String: SSHProfileReadResult] = [:]
    for read in reads {
      let profileID: UUID?
      switch read {
      case .valid(let profile): profileID = profile.id
      case .invalid(let invalid): profileID = invalid.profileID
      }
      if let profileID { individualReads[profileID.uuidString] = try store.profile(id: profileID) }
    }
    struct RecoveryFixture: Encodable {
      let outcome: String
      var values: ServerSSHRecoveryValues?
      var sourceProvenance: SSHProfileSourceProvenance?
    }
    let recoveries = try result.database.queue.read { db in
      try individualReads.keys.reduce(into: [String: RecoveryFixture]()) { fixtures, rawID in
        let profileID = UUID(uuidString: rawID)!
        switch try SSHProfileRecoveryReader.candidate(id: profileID, in: db, observe: { _ in }) {
        case .valid: fixtures[rawID] = RecoveryFixture(outcome: "valid")
        case .recoverable(let values, let preserved):
          fixtures[rawID] = RecoveryFixture(
            outcome: "available", values: ServerSSHRecoveryValues(values),
            sourceProvenance: preserved.provenance)
        case .unavailableInvalid: fixtures[rawID] = RecoveryFixture(outcome: "unavailable")
        case nil: fixtures[rawID] = RecoveryFixture(outcome: "missing")
        }
      }
    }
    try JSONEncoder().encode(recoveries).write(to: URL(fileURLWithPath: path + ".recoveries.json"))
    try JSONEncoder().encode(individualReads).write(
      to: URL(fileURLWithPath: path + ".individual-profiles.json"))
    #expect(reads.count == 6 + malformedCount)
  }
  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_STORAGE_INTEROP_VERIFY"] != nil))
  func verifyServerMutation() throws {
    let path = try #require(ProcessInfo.processInfo.environment["IBUDO_STORAGE_INTEROP_VERIFY"])
    let database = try AppDatabase.open(at: URL(fileURLWithPath: path))
    defer { try? database.close() }
    let store = SSHProfileStore(database: database)
    let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    guard case .valid(let profile) = try store.profile(id: id) else {
      Issue.record("Server mutation made the native profile unreadable")
      return
    }
    #expect(profile.profileRevision == 8)
    #expect(profile.isFavorite)
    #expect(profile.identityFileReferences.map(\.path) == ["~/.ssh/second", "~/.ssh/first"])
    #expect(profile.tags == ["second", "first"])
    let invalidID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    guard case .invalid(let invalid) = try store.profile(id: invalidID) else {
      Issue.record("Invalid profile was lost or changed")
      return
    }
    #expect(invalid.profileID == invalidID)
  }

}

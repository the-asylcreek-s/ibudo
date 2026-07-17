import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SSHProfile UTF-8 storage")
struct SSHProfileUTF8StorageSwiftPMTests {
  private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

  @Test
  func boundaryCombiningValuesRoundTripThroughSingleAndListReads() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let displayName = combiningValue(byteCount: SSHProfileLimits.maxDisplayNameUTF8ByteCount)
    let tag = combiningValue(byteCount: SSHProfileLimits.maxTagUTF8ByteCount)
    let sourceID = combiningValue(
      byteCount: SSHSourceProvenanceLimits.maxSourceIDUTF8ByteCount)
    let profile = try SSHProfile(
      displayName: displayName,
      address: "host.example",
      tags: [tag],
      sourceProvenance: SSHProfileSourceProvenance(
        sourceID: sourceID,
        hostSelector: "host",
        declaration: SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 1),
        contributingSpans: [SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 1)],
        importerVersion: 1),
      createdAt: timestamp,
      updatedAt: timestamp)

    try store.insert(profile: profile)

    #expect(try store.profile(id: profile.id) == .valid(profile))
    #expect(try store.listProfiles() == [.valid(profile)])
  }

  @Test
  func oversizedDatabaseTextRemainsBoundedAndInvalid() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let profile = try SSHProfile(
      displayName: "host", address: "host.example", createdAt: timestamp, updatedAt: timestamp)
    try store.insert(profile: profile)
    let oversized = combiningValue(
      byteCount: SSHProfileLimits.maxDisplayNameUTF8ByteCount) + "\u{0301}"

    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = ? WHERE id = ?",
        arguments: [oversized, profile.id.uuidString])
    }

    #expect(
      try store.profile(id: profile.id)
        == .invalid(SSHProfileInvalidResult(profileID: profile.id, reasonCodes: [.valueTooLong])))
    #expect(
      try store.listProfiles()
        == [.invalid(SSHProfileInvalidResult(profileID: profile.id, reasonCodes: [.valueTooLong]))])
  }

  @Test
  func oversizedDatabaseChildRemainsBoundedAndInvalid() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let profile = try SSHProfile(
      displayName: "host",
      address: "host.example",
      tags: ["valid"],
      createdAt: timestamp,
      updatedAt: timestamp)
    try store.insert(profile: profile)
    let oversized = combiningValue(byteCount: SSHProfileLimits.maxTagUTF8ByteCount) + "\u{0301}"

    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profile_tags SET tag = ? WHERE profile_id = ?",
        arguments: [oversized, profile.id.uuidString])
    }

    #expect(
      try store.profile(id: profile.id)
        == .invalid(SSHProfileInvalidResult(profileID: profile.id, reasonCodes: [.valueTooLong])))
    #expect(
      try store.listProfiles()
        == [.invalid(SSHProfileInvalidResult(profileID: profile.id, reasonCodes: [.valueTooLong]))])
  }

  @Test
  func recoveryRetainsAcceptedCombiningEnvironmentValue() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let environmentValue = combiningValue(
      byteCount: SSHProfileLimits.maxEnvironmentValueUTF8ByteCount)
    let assignment = try SSHEnvironmentAssignment(name: "VALUE", value: environmentValue)
    let profile = try SSHProfile(
      displayName: "host",
      address: "host.example",
      supportedOptions: SSHProfileOptions(setEnv: [assignment]),
      createdAt: timestamp,
      updatedAt: timestamp)
    try store.insert(profile: profile)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET address = '' WHERE id = ?",
        arguments: [profile.id.uuidString])
    }

    guard case .available(let intent) = try store.recoveryIntent(id: profile.id) else {
      Issue.record("Expected bounded recovery intent")
      return
    }

    #expect(intent.values.setEnv == [
      try SSHProfileRecoveryEnvironmentValue(name: "VALUE", value: environmentValue)
    ])
  }

  private func combiningValue(byteCount: Int) -> String {
    precondition(byteCount >= 3 && byteCount.isMultiple(of: 2))
    return "a" + "e" + String(repeating: "\u{0301}", count: (byteCount - 2) / 2)
  }
}

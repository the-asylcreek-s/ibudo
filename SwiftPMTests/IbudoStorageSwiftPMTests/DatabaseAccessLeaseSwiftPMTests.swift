import Foundation
import Testing

@testable import IbudoStorage

@Suite("Database server readiness")
struct DatabaseAccessLeaseSwiftPMTests {
  @Test
  func readinessPreservesGenerationAcrossNormalBootstrap() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let first = try bootstrapper.bootstrap()
    let readiness = try first.publishServerReadiness(installationID: "owner")
    try first.database.close()
    let second = try bootstrapper.bootstrap()
    defer { try? second.database.close() }
    #expect(second.databaseGeneration == first.databaseGeneration)
    #expect(readiness.schemaVersion == 12)
    #expect(readiness.databasePath == second.databaseURL.path)
    let encoded = try Data(
      contentsOf: URL(fileURLWithPath: second.databaseURL.path + ".readiness.json"))
    #expect(try JSONDecoder().decode(DatabaseServerReadiness.self, from: encoded) == readiness)
  }

  @Test
  func recoveryInvalidatesOldReadinessAndCannotBePublishedByStaleBootstrap() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let first = try bootstrapper.bootstrap()
    _ = try first.publishServerReadiness(installationID: "owner")
    try first.database.close()
    try Data("not a SQLite database".utf8).write(to: first.databaseURL)
    let second = try bootstrapper.bootstrap()
    defer { try? second.database.close() }
    #expect(second.databaseGeneration != first.databaseGeneration)
    #expect(throws: (any Error).self) {
      try first.publishServerReadiness(installationID: "owner")
    }
    let readiness = try second.publishServerReadiness(installationID: "owner")
    #expect(readiness.databaseGeneration == second.databaseGeneration)
  }
}

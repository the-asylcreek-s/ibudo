import Foundation
import IbudoCore
import IbudoStorage
import XCTest

@MainActor
final class ViewerStorageCompositionTests: XCTestCase {
  func testRuntimeUsesClientDatabaseForViewerStorage() async throws {
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let host = try StorageTestFixture.migratedDatabase()
    let hostURL = directory.appendingPathComponent("server.sqlite")
    let action = ActionID("viewer.fixture")
    let clientDatabase = try ClientDatabase.open(beside: hostURL)
    let usage = CommandUsageStore(database: clientDatabase)
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let mutation = try GitHubDurableUnresolvedMutation(
      operationID: "pending-close", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 4)),
      intendedConsequence: .close)
    try usage.recordUse(actionID: action)
    try GitHubCacheStore(database: clientDatabase, installationID: nil, ttl: 60).saveUnresolved(mutation)

    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil, database: host,
      clientDatabase: clientDatabase, defaultTerminalCWD: directory.path,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      localControlEndpointFactory: { _, _, _, _, _, _, _ in nil })
    try await runtime.gitHubRestoration.value
    let disposition = await runtime.gitHubOperationCoordinator.syncDisposition(for: repository)
    XCTAssertEqual(disposition, .reconcile(mutation))
    XCTAssertEqual(try runtime.commandUsageStore.usageEntry(actionID: action)?.useCount, 1)
    try runtime.commandUsageStore.recordUse(actionID: action)
    XCTAssertEqual(try usage.usageEntry(actionID: action)?.useCount, 2)
    XCTAssertNil(try CommandUsageStore(database: host).usageEntry(actionID: action))
  }
}

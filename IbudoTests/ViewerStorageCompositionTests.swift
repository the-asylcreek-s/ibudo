import Foundation
import IbudoCore
import IbudoStorage
import XCTest

@MainActor
final class ViewerStorageCompositionTests: XCTestCase {
  func testRuntimeUsesClientDatabaseForImportedUsageAndGitHubMutation() async throws {
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let resolver = DatabasePathResolver.testing(
      databaseURL: directory.appendingPathComponent("server.sqlite"))
    let host = try DatabaseBootstrapper(pathResolver: resolver).bootstrap()
    let action = ActionID("viewer.fixture")
    let usage = CommandUsageStore(database: host.database)
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let mutation = try GitHubDurableUnresolvedMutation(
      operationID: "pending-close", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 4)),
      intendedConsequence: .close)
    try usage.recordUse(actionID: action)
    let hostCache = GitHubCacheStore(database: host.database, installationID: nil, ttl: 60)
    try hostCache.saveUnresolved(mutation)
    let clientDatabase = try ClientDatabase.open(beside: host.databaseURL)
    try hostCache.deleteUnresolved(repositoryID: repository)

    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil, database: host.database,
      clientDatabase: clientDatabase, defaultTerminalCWD: directory.path,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil })
    try await runtime.gitHubRestoration.value
    let disposition = await runtime.gitHubOperationCoordinator.syncDisposition(for: repository)
    XCTAssertEqual(disposition, .reconcile(mutation))
    XCTAssertEqual(try runtime.commandUsageStore.usageEntry(actionID: action)?.useCount, 1)
    try runtime.commandUsageStore.recordUse(actionID: action)
    XCTAssertEqual(try usage.usageEntry(actionID: action)?.useCount, 1)
    XCTAssertEqual(
      try CommandUsageStore(database: clientDatabase).usageEntry(actionID: action)?.useCount, 2)

    let searchDirectory = directory.appendingPathComponent("files")
    try FileManager.default.createDirectory(at: searchDirectory, withIntermediateDirectories: true)
    let file = searchDirectory.appendingPathComponent("ViewerFixture.swift")
    try Data().write(to: file)
    let context = runtime.currentActionContext()
    let workspaceID = try XCTUnwrap(context.workspace?.id)
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let paneID = try XCTUnwrap(context.lastTerminalLikePane?.id)
    let rootContext = try FileTreeRootContext(
      workspaceID: workspaceID, workspaceTabID: tabID, rootPath: searchDirectory.path,
      sourcePaneContentID: paneID)
    let fileSearch = runtime.fileSearchRuntimeStore
    await fileSearch.reconcileSelectedTab(
      context: context, fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: [tabID])
    for _ in 0..<100 {
      if fileSearch.currentRootSnapshot(for: tabID)?.records.isEmpty == false { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    let root = try XCTUnwrap(fileSearch.currentRootSnapshot(for: tabID)?.root)
    XCTAssertEqual(
      try FileSearchIndexStore(database: clientDatabase).recordsForRoot(root: root, limit: 2)
        .records.map(\.absolutePath),
      [file.path])
    XCTAssertTrue(
      try FileSearchIndexStore(database: host.database).recordsForRoot(root: root, limit: 2).records
        .isEmpty)
  }
}

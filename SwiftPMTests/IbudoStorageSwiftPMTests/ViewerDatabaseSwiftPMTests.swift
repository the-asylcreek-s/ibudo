import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

struct ViewerDatabaseSwiftPMTests {
  private let action = ActionID("viewer.fixture")
  private let query = GitHubCacheQueryKey.binding(localRepositoryRoot: "/repo")

  @Test
  func corruptDatabaseIsPreservedAndReplacedBeforeLaunchComposition() throws {
    let (resolver, _) = try makeHost()
    let viewerURL = try ViewerDatabase.url(beside: resolver.databaseURL())
    let garbage = Data("not a SQLite database".utf8)
    try garbage.write(to: viewerURL)

    var backup: URL?
    let viewer = try ViewerDatabase.open(beside: resolver.databaseURL()) { backup = $0 }
    #expect(try DatabaseSummaryStore(viewerDatabase: viewer).launchSummary().tableCount == 4)
    let usage = CommandUsageStore(database: viewer)
    try usage.recordUse(actionID: action)
    #expect(try usage.usageEntry(actionID: action)?.useCount == 1)

    let siblings = try FileManager.default.contentsOfDirectory(
      at: viewerURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    let moved = try #require(siblings.first { $0.lastPathComponent.hasPrefix(ViewerDatabase.fileName + ".recovered-") })
    #expect(try Data(contentsOf: moved) == garbage)
    #expect(backup?.resolvingSymlinksInPath() == moved.resolvingSymlinksInPath())
  }

  @Test
  func newerSchemaIsRefusedAndPreserved() throws {
    let (resolver, _) = try makeHost()
    let viewerURL = try ViewerDatabase.url(beside: resolver.databaseURL())
    let viewer = try openEmptyViewer(resolver)
    let newerVersion = try #require(ViewerDatabase.migrations.last?.version) + 1
    try viewer.queue.write { db in
      try db.execute(
        sql: "UPDATE schema_migrations SET version = ?", arguments: [newerVersion])
    }
    try viewer.close()
    let original = try Data(contentsOf: viewerURL)

    #expect(throws: NewerDatabaseSchemaError.self) { try openViewer(resolver) }
    #expect(try Data(contentsOf: viewerURL) == original)
  }

  @Test
  func importsLegacyUsageAndGitHubStateOnlyOnce() throws {
    let (resolver, host) = try makeHost()
    let usage = CommandUsageStore(database: host)
    let github = GitHubCacheStore(database: host, installationID: "owner", ttl: 60)
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let unresolved = try GitHubDurableUnresolvedMutation(
      operationID: "pending-close", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 4)),
      intendedConsequence: .close)
    try usage.recordUse(actionID: action)
    try github.saveQuery(repository, for: query)
    try github.saveUnresolved(unresolved)
    let viewer = try openViewer(resolver)
    let viewerUsage = CommandUsageStore(database: viewer)
    let viewerGitHub = GitHubCacheStore(database: viewer, installationID: "owner", ttl: 60)
    #expect(try viewerUsage.usageEntry(actionID: action) == usage.usageEntry(actionID: action))
    #expect(try viewerGitHub.loadQuery(GitHubRepositoryID.self, for: query)?.value == repository)
    #expect(try viewerGitHub.loadUnresolved() == [unresolved])
    try viewerUsage.recordUse(actionID: action)
    try viewer.close()

    let reopened = try openViewer(resolver)
    #expect(try CommandUsageStore(database: reopened).usageEntry(actionID: action)?.useCount == 2)
    #expect(try GitHubCacheStore(database: reopened, installationID: "owner", ttl: 60).loadUnresolved() == [unresolved])
    #expect(try usage.usageEntry(actionID: action)?.useCount == 1)
  }

  @Test
  func failedImportRollsBackAndRetries() throws {
    let (resolver, host) = try makeHost()
    try CommandUsageStore(database: host).recordUse(actionID: action)
    try GitHubCacheStore(database: host, installationID: "owner", ttl: 60).saveQuery("cached", for: query)
    let viewer = try openEmptyViewer(resolver)
    try viewer.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_import BEFORE INSERT ON github_cache
          BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END
          """)
    }
    #expect(throws: DatabaseError.self) { try openViewer(resolver) }
    #expect(try CommandUsageStore(database: viewer).usageHistory(limit: 1).isEmpty)
    try viewer.queue.write { db in try db.execute(sql: "DROP TRIGGER reject_import") }

    let retry = try openViewer(resolver)
    #expect(try CommandUsageStore(database: retry).usageEntry(actionID: action)?.useCount == 1)
    #expect(
      try GitHubCacheStore(database: retry, installationID: "owner", ttl: 60).loadQuery(String.self, for: query)?.value
        == "cached")
  }

  @Test
  func storageNamespacesUseDifferentViewerDatabases() throws {
    let root = StorageTestFixture.temporaryDirectoryURL()
    let (first, host) = try makeHost(in: root.appendingPathComponent("Ibudo"))
    let (second, _) = try makeHost(in: root.appendingPathComponent("IbudoDebug"))
    try CommandUsageStore(database: host).recordUse(actionID: action)

    let production = CommandUsageStore(database: try openViewer(first))
    let debug = CommandUsageStore(database: try openViewer(second))
    #expect(try production.usageEntry(actionID: action)?.useCount == 1)
    #expect(try debug.usageHistory(limit: 1).isEmpty)
  }

  @Test
  func cleanupWorksWithoutSessionTables() throws {
    let (resolver, _) = try makeHost()
    let viewer = try openViewer(resolver)
    #expect(try !viewer.tableExists("session_workspace_tabs"))
    let roots = try [
      ("open", "live-pane"),
      ("open", "closed-pane"),
      ("closed", "other-pane"),
    ].map { tab, pane in
      try FileSearchRootIdentity(
        workspaceID: "workspace", workspaceTabID: WorkspaceTabID(tab), rootPath: "/repo",
        sourcePaneContentID: PaneContentID(pane), rootGeneration: FileTreeContextGeneration(1),
        indexGeneration: FileSearchIndexGeneration(1))
    }
    let index = FileSearchIndexStore(database: viewer)
    for root in roots {
      let record = try FileSearchRecord(
        rootPath: root.rootPath, absolutePath: "/repo/file", kind: .file,
        generation: root.indexGeneration)
      try index.upsertRootStatus(
        root: root, status: .queued,
        generation: root.indexGeneration, contentRevision: root.contentRevision)
      try index.replaceRecords(root: root, generation: root.indexGeneration, records: [record])
      try index.upsertRootStatus(
        root: root, status: .ready(FileSearchIndexSummary(indexedCount: 1)),
        generation: root.indexGeneration, contentRevision: root.contentRevision)
    }
    let cleanup = FileSearchSnapshotCleanup(database: viewer, startedBefore: .distantFuture)
    _ = try cleanup.pruneBatch(in: .snapshots)
    _ = try cleanup.pruneBatch(in: .records)
    for root in roots {
      #expect(try index.recordsForRoot(root: root, limit: 1).records.count == 1)
    }

    let now = Date()
    viewer.updateFileSearchMembership(
      from: SessionRowSnapshot(
        windows: [],
        workspaceTabs: [
          .init(
            id: "open", windowID: "window", workspaceID: "workspace",
            position: 0, payload: "{}", updatedAt: now)
        ],
        paneTabs: [
          .init(
            id: "live-pane", workspaceTabID: "open", position: 0,
            kind: "terminal", payload: "{}", updatedAt: now)
        ],
        layoutSnapshots: [], updatedAt: now))
    _ = try cleanup.pruneBatch(in: .snapshots)
    _ = try cleanup.pruneBatch(in: .records)
    #expect(try index.recordsForRoot(root: roots[0], limit: 1).records.count == 1)
    for root in roots.dropFirst() {
      #expect(try index.recordsForRoot(root: root, limit: 1).records.isEmpty)
    }
    #expect(
      try viewer.queue.read { db in
        try String.fetchAll(db, sql: "SELECT source_pane_content_id FROM search_records") == [
          "live-pane"
        ]
      })
  }

  private func makeHost(
    in root: URL = StorageTestFixture.temporaryDirectoryURL()
  ) throws -> (DatabasePathResolver, AppDatabase) {
    let resolver = DatabasePathResolver.testing(
      databaseURL: root.appendingPathComponent("server.sqlite"))
    let host = try DatabaseBootstrapper(pathResolver: resolver).bootstrap().database
    return (resolver, host)
  }

  private func openViewer(_ resolver: DatabasePathResolver) throws -> AppDatabase {
    try ViewerDatabase.open(beside: resolver.databaseURL())
  }

  private func openEmptyViewer(_ resolver: DatabasePathResolver) throws -> AppDatabase {
    let database = try AppDatabase.open(at: ViewerDatabase.url(beside: resolver.databaseURL()))
    _ = try MigrationRunner(migrations: ViewerDatabase.migrations).migrate(database)
    return database
  }
}

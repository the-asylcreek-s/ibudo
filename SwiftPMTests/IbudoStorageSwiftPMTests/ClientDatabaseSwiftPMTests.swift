import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

struct ClientDatabaseSwiftPMTests {
  private let action = ActionID("viewer.fixture")

  @Test
  func corruptDatabaseIsPreservedAndReplacedBeforeLaunchComposition() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientURL = ClientDatabase.url(beside: hostURL)
    try FileManager.default.createDirectory(
      at: clientURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let garbage = Data("not a SQLite database".utf8)
    try garbage.write(to: clientURL)

    var backup: URL?
    let clientDatabase = try ClientDatabase.open(beside: hostURL) { backup = $0 }
    #expect(try DatabaseSummaryStore(clientDatabase: clientDatabase).launchSummary().tableCount == 4)
    let usage = CommandUsageStore(database: clientDatabase)
    try usage.recordUse(actionID: action)
    #expect(try usage.usageEntry(actionID: action)?.useCount == 1)

    let siblings = try FileManager.default.contentsOfDirectory(
      at: clientURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    let moved = try #require(siblings.first { $0.lastPathComponent.hasPrefix(ClientDatabase.fileName + ".recovered-") })
    #expect(try Data(contentsOf: moved) == garbage)
    #expect(backup?.resolvingSymlinksInPath() == moved.resolvingSymlinksInPath())
  }

  @Test
  func newerSchemaIsRefusedAndPreserved() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientURL = ClientDatabase.url(beside: hostURL)
    let clientDatabase = try ClientDatabase.open(beside: hostURL)
    let newerVersion = try #require(ClientDatabase.migrations.last?.version) + 1
    try clientDatabase.queue.write { db in
      try db.execute(
        sql: "UPDATE schema_migrations SET version = ? WHERE version = (SELECT MAX(version) FROM schema_migrations)",
        arguments: [newerVersion])
    }
    try clientDatabase.close()

    #expect(throws: NewerDatabaseSchemaError.self) { try ClientDatabase.open(beside: hostURL) }
    // Opening a WAL database writes a scratch table, so compare the content, not the bytes.
    let preserved = try AppDatabase.open(at: clientURL)
    defer { try? preserved.close() }
    #expect(
      try preserved.queue.read { try Int.fetchOne($0, sql: "SELECT MAX(version) FROM schema_migrations") }
        == newerVersion)
    let siblings = try FileManager.default.contentsOfDirectory(
      at: clientURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    #expect(!siblings.contains { $0.lastPathComponent.contains(".recovered-") })
  }

  @Test
  func storageNamespacesUseDifferentClientDatabases() throws {
    let root = StorageTestFixture.temporaryDirectoryURL()
    let productionURL = root.appendingPathComponent("Ibudo/server.sqlite")
    let debugURL = root.appendingPathComponent("IbudoDebug/server.sqlite")
    let production = CommandUsageStore(database: try ClientDatabase.open(beside: productionURL))
    let debug = CommandUsageStore(database: try ClientDatabase.open(beside: debugURL))
    try production.recordUse(actionID: action)

    #expect(try production.usageEntry(actionID: action)?.useCount == 1)
    #expect(try debug.usageHistory(limit: 1).isEmpty)
  }

  @Test
  func cleanupWorksWithoutSessionTables() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientDatabase = try ClientDatabase.open(beside: hostURL)
    #expect(try !clientDatabase.tableExists("session_workspace_tabs"))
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
    let index = FileSearchIndexStore(database: clientDatabase)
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
    let cleanup = FileSearchSnapshotCleanup(database: clientDatabase, startedBefore: .distantFuture)
    _ = try cleanup.pruneBatch(in: .snapshots)
    _ = try cleanup.pruneBatch(in: .records)
    for root in roots {
      #expect(try index.recordsForRoot(root: root, limit: 1).records.count == 1)
    }

    let now = Date()
    clientDatabase.updateFileSearchMembership(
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
      try clientDatabase.queue.read { db in
        try String.fetchAll(db, sql: "SELECT source_pane_content_id FROM search_records") == [
          "live-pane"
        ]
      })
  }
}

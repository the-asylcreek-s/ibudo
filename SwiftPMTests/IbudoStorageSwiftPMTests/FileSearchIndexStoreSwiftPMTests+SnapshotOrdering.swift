import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

extension FileSearchIndexStoreSwiftPMTests {
  @Test(arguments: [false, true])
  func latestSnapshotDoesNotSelectOlderCompletion(acrossRootGenerations: Bool) throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let older = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(acrossRootGenerations ? 3 : 1))
    let newer = try root(
      path: "/repo", rootGeneration: FileTreeContextGeneration(acrossRootGenerations ? 8 : 7),
      indexGeneration: FileSearchIndexGeneration(2))
    try seedIdentity(older, relativePath: "Older.swift", store: store)
    try seedIdentity(newer, relativePath: "Newer.swift", store: store)
    if !acrossRootGenerations { try seedIdentity(older, relativePath: "Older.swift", store: store) }
    let snapshot = try store.latestSnapshotForRootScope(
      rootContext: rootContext(path: "/repo"), limit: 10)
    #expect(snapshot?.root == (acrossRootGenerations ? older : newer))
    let summary = FileSearchIndexSummary(indexedCount: 1)
    #expect(snapshot?.status == (acrossRootGenerations ? .stale(summary) : .ready(summary)))
    #expect(snapshot?.records.map(\.relativePath) == ["Newer.swift"])
  }

  @Test(arguments: [false, true])
  func latestSnapshotOrdersCompletedGenerationsBehindQueuedRoot(otherCompletedLast: Bool) throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let same = try root(path: "/repo")
    let other = try root(path: "/repo", rootGeneration: FileTreeContextGeneration(8))
    let queued = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(2))
    try seedIdentity(same, relativePath: "Same.swift", store: store)
    try seedIdentity(other, relativePath: "Other.swift", store: store)
    try store.upsertRootStatus(
      root: queued, status: .queued, generation: queued.indexGeneration,
      contentRevision: queued.contentRevision)
    let older = "2026-11-24T00:00:00.000Z"
    let newer = "2026-11-24T00:00:01.000Z"
    try database.queue.write { db in
      try db.execute(
        sql: """
          UPDATE file_tree_index SET updated_at = CASE
            WHEN index_generation = 2 THEN '2026-11-24T00:00:02.000Z'
            WHEN root_generation = 8 THEN ?
            ELSE ?
          END
          """,
        arguments: [otherCompletedLast ? newer : older, otherCompletedLast ? older : newer])
    }

    let snapshot = try store.latestSnapshotForRootScope(rootContext: rootContext(path: "/repo"), limit: 10)

    #expect(snapshot?.root == queued)
    #expect(snapshot?.status == .stale(.init(indexedCount: 1)))
    #expect(snapshot?.records.map(\.relativePath) == [otherCompletedLast ? "Other.swift" : "Same.swift"])
  }
}

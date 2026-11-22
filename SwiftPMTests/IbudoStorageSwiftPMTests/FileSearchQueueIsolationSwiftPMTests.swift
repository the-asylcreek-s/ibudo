import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("File search queue isolation")
struct FileSearchQueueIsolationSwiftPMTests {
  @Test(arguments: ["records", "latest", "search"])
  func materializedSnapshotAllowsConcurrentSessionWrite(operation: String) throws {
    let database = try StorageTestFixture.migratedDatabase()
    let context = try FileTreeRootContext(
      workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/repo",
      sourcePaneContentID: "pane", contextGeneration: FileTreeContextGeneration(1))
    let root = try FileSearchRootIdentity(
      workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
      rootPath: context.rootPath, sourcePaneContentID: context.sourcePaneContentID,
      rootGeneration: context.contextGeneration, indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1))
    let record = try FileSearchRecord(
      rootPath: root.rootPath, absolutePath: "/repo/file.swift", kind: .file,
      byteSize: 100, modificationDate: Date(timeIntervalSince1970: 100),
      generation: root.indexGeneration)
    let seedStore = FileSearchIndexStore(database: database)
    try seedStore.upsertRootStatus(
      root: root, status: .ready(.init(indexedCount: 1)),
      generation: root.indexGeneration, contentRevision: root.contentRevision)
    try seedStore.replaceRecords(root: root, generation: root.indexGeneration, records: [record])

    let writes = DispatchGroup()
    let store = FileSearchIndexStore(database: database) { _ in
      let written = DispatchSemaphore(value: 0)
      writes.enter()
      DispatchQueue.global().async {
        defer { written.signal(); writes.leave() }
        do {
          try database.queue.write { db in
            try db.execute(
              sql: """
                INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at)
                VALUES ('window', 'workspace', '{}', '2026-01-01T00:00:00Z')
                """)
          }
        } catch { Issue.record(error) }
      }
      // The read is still returning its result, but must have released the database queue.
      #expect(written.wait(timeout: .now() + 2) == .success)
    }

    switch operation {
    case "records":
      #expect(try store.recordsForRoot(root: root, limit: 10).records == [record])
    case "latest":
      #expect(try store.latestSnapshotForRootScope(rootContext: context, limit: 10)?.records == [record])
    default:
      #expect(try store.search(root: root, query: FileSearchQuery(rawText: "file"), limit: 10)
        .results.map(\.record) == [record])
    }
    #expect(writes.wait(timeout: .now() + 2) == .success)
  }
}

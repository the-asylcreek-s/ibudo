import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("FileSearchIndexStore unchanged records")
struct FileSearchUnchangedRecordsSwiftPMTests {
  @Test
  func unchangedRescanKeepsRowsAndChangedOrDeletedRowsAreRewritten() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let root = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1",
      rootGeneration: FileTreeContextGeneration(7),
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(5)
    )
    func records(_ paths: [String]) throws -> [FileSearchRecord] {
      try paths.map {
        try FileSearchRecord(
          rootPath: "/repo", absolutePath: "/repo/" + $0, kind: .file, byteSize: 100,
          modificationDate: Date(timeIntervalSince1970: 100), generation: root.indexGeneration)
      }
    }
    func rowIDs() throws -> [Int64] {
      try database.queue.read { db in
        try Int64.fetchAll(db, sql: "SELECT rowid FROM search_records ORDER BY rowid")
      }
    }
    let original = try records(["README.md", "Sources/App.swift"])
    try store.replaceRecords(root: root, generation: root.indexGeneration, records: original)
    let written = try rowIDs()

    try store.replaceRecords(root: root, generation: root.indexGeneration, records: original)
    #expect(try rowIDs() == written)

    try database.queue.write { db in try db.execute(sql: "DELETE FROM search_records") }
    try store.replaceRecords(root: root, generation: root.indexGeneration, records: original)
    #expect(try rowIDs().count == 2)

    let changed = try records(["README.md", "Sources/Other.swift"])
    try store.replaceRecords(root: root, generation: root.indexGeneration, records: changed)
    let paths = try database.queue.read { db in
      try String.fetchAll(db, sql: "SELECT relative_path FROM search_records ORDER BY relative_path")
    }
    #expect(paths == ["README.md", "Sources/Other.swift"])
  }
}

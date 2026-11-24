import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("FileSearchIndexStore")
struct FileSearchIndexStoreSwiftPMTests {
  @Test
  func replaceRecordsRollsBackRowsAndStatusWhenInsertionFails() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let root = try root(path: "/repo")
    let generation = root.indexGeneration
    let previous = [
      try record(rootPath: "/repo", relativePath: "Sources/App.swift", generation: generation),
      try record(rootPath: "/repo", relativePath: "README.md", generation: generation),
    ]
    let duplicate = try record(rootPath: "/repo", relativePath: "Broken.swift", generation: generation)

    try store.upsertRootStatus(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: previous.count)),
      generation: generation,
      contentRevision: root.contentRevision
    )
    try store.replaceRecords(root: root, generation: generation, records: previous)

    #expect(throws: Error.self) {
      try store.replaceRecords(
        root: root,
        generation: generation,
        records: [duplicate, duplicate]
      )
    }

    let snapshot = try store.recordsForRoot(root: root, limit: 10)
    #expect(snapshot.records.map(\.relativePath) == ["README.md", "Sources/App.swift"])
    #expect(snapshot.status == .ready(FileSearchIndexSummary(indexedCount: previous.count)))
  }

  @Test
  func searchIsScopedDeterministicCappedAndFiltersHiddenAndStaticNoise() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let rootA = try root(path: "/repo")
    let rootB = try root(path: "/other")
    let generation = rootA.indexGeneration
    try store.upsertRootStatus(root: rootA, status: .ready(.init(indexedCount: 5)), generation: generation, contentRevision: rootA.contentRevision)
    try store.upsertRootStatus(root: rootB, status: .ready(.init(indexedCount: 1)), generation: generation, contentRevision: rootB.contentRevision)
    try store.replaceRecords(root: rootA, generation: generation, records: [
      try record(rootPath: "/repo", relativePath: "Sources/SearchPanel.swift", generation: generation),
      try record(rootPath: "/repo", relativePath: "Sources/SearchStore.swift", generation: generation),
      try record(rootPath: "/repo", relativePath: "Docs/search-plan.md", generation: generation),
      try record(rootPath: "/repo", relativePath: ".search-secret", generation: generation),
      try record(rootPath: "/repo", relativePath: ".config/search-settings.json", generation: generation),
      try record(rootPath: "/repo", relativePath: "node_modules", kind: .directory, generation: generation),
    ])
    try store.replaceRecords(root: rootB, generation: generation, records: [
      try record(rootPath: "/other", relativePath: "SearchPanel.swift", generation: generation)
    ])

    let defaultResult = try store.search(
      root: rootA,
      query: FileSearchQuery(rawText: "search", limit: 2),
      limit: 2
    )
    let inclusiveResult = try store.search(
      root: rootA,
      query: FileSearchQuery(rawText: "search", includeHidden: true, includeStaticNoise: true, limit: 10),
      limit: 10
    )
    let defaultNoiseResult = try store.search(
      root: rootA,
      query: FileSearchQuery(rawText: "node", limit: 10),
      limit: 10
    )
    let inclusiveNoiseResult = try store.search(
      root: rootA,
      query: FileSearchQuery(rawText: "node", includeStaticNoise: true, limit: 10),
      limit: 10
    )
    let queryLimitedResult = try store.search(
      root: rootA,
      query: FileSearchQuery(rawText: "search", limit: 1),
      limit: 10
    )

    #expect(defaultResult.results.map(\.record.relativePath) == [
      "Docs/search-plan.md",
      "Sources/SearchPanel.swift",
    ])
    #expect(defaultResult.results.count == 2)
    #expect(defaultResult.results.allSatisfy { $0.record.rootPath == "/repo" })
    #expect(!defaultResult.results.map(\.record.relativePath).contains(".search-secret"))
    #expect(!defaultResult.results.map(\.record.relativePath).contains(".config/search-settings.json"))
    #expect(inclusiveResult.results.map(\.record.relativePath).contains(".search-secret"))
    #expect(inclusiveResult.results.map(\.record.relativePath).contains(".config/search-settings.json"))
    #expect(defaultNoiseResult.results.isEmpty)
    #expect(inclusiveNoiseResult.results.map(\.record.relativePath) == ["node_modules"])
    #expect(queryLimitedResult.results.map(\.record.relativePath) == ["Docs/search-plan.md"])
  }

  @Test
  func clearRootRemovesOnlyThatRoot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let rootA = try root(path: "/repo")
    let rootB = try root(path: "/other")
    let generation = rootA.indexGeneration
    try store.upsertRootStatus(root: rootA, status: .ready(.init(indexedCount: 1)), generation: generation, contentRevision: rootA.contentRevision)
    try store.upsertRootStatus(root: rootB, status: .ready(.init(indexedCount: 1)), generation: generation, contentRevision: rootB.contentRevision)
    try store.replaceRecords(root: rootA, generation: generation, records: [
      try record(rootPath: "/repo", relativePath: "A.swift", generation: generation)
    ])
    try store.replaceRecords(root: rootB, generation: generation, records: [
      try record(rootPath: "/other", relativePath: "B.swift", generation: generation)
    ])

    try store.clearRoot(root: rootA)

    #expect(try store.recordsForRoot(root: rootA, limit: 10).records.isEmpty)
    #expect(try store.recordsForRoot(root: rootB, limit: 10).records.map(\.relativePath) == ["B.swift"])
    #expect(try store.recordsForRoot(root: rootB, limit: 10).status == .ready(.init(indexedCount: 1)))
  }

  @Test
  func clearRootScopeRemovesGenerationsForOnlyThatStableRootScope() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let oldCurrentRoot = try root(
      path: "/repo", rootGeneration: FileTreeContextGeneration(8),
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    let newCurrentRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(2),
      contentRevision: FileSearchContentRevision(2)
    )
    let otherPane = try root(
      path: "/repo",
      sourcePaneContentID: "pane-2",
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    let otherRootPath = try root(
      path: "/other",
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    try seedIdentity(oldCurrentRoot, relativePath: "Old.swift", store: store)
    try seedIdentity(newCurrentRoot, relativePath: "New.swift", store: store)
    try seedIdentity(otherPane, relativePath: "OtherPane.swift", store: store)
    try seedIdentity(otherRootPath, relativePath: "OtherRoot.swift", store: store)

    try store.clearRootScope(root: newCurrentRoot)

    #expect(
      try store.latestSnapshotForRootScope(rootContext: try rootContext(path: "/repo"), limit: 10)
        == nil
    )
    #expect(
      try store.recordsForRoot(root: otherPane, limit: 10).records.map(\.relativePath)
        == ["OtherPane.swift"]
    )
    #expect(
      try store.recordsForRoot(root: otherRootPath, limit: 10).records.map(\.relativePath)
        == ["OtherRoot.swift"]
    )
  }

  @Test
  func mismatchedGenerationOrContentRevisionThrowsWithoutWritingUnreachableStatus() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let root = try root(path: "/repo")

    #expect(throws: Error.self) {
      try store.upsertRootStatus(
        root: root,
        status: .ready(.init(indexedCount: 1)),
        generation: root.indexGeneration.next(),
        contentRevision: root.contentRevision
      )
    }
    #expect(throws: Error.self) {
      try store.upsertRootStatus(
        root: root,
        status: .ready(.init(indexedCount: 1)),
        generation: root.indexGeneration,
        contentRevision: root.contentRevision.next()
      )
    }

    let snapshot = try store.recordsForRoot(root: root, limit: 10)
    #expect(snapshot.status == .idle)
    #expect(snapshot.records.isEmpty)
  }

  @Test
  func replaceRecordsRejectsMismatchedRecordsBeforeDeletingPreviousRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let root = try root(path: "/repo")
    let previous = [
      try record(
        rootPath: root.rootPath,
        relativePath: "Previous.swift",
        generation: root.indexGeneration
      )
    ]
    try store.upsertRootStatus(
      root: root,
      status: .ready(.init(indexedCount: 1)),
      generation: root.indexGeneration,
      contentRevision: root.contentRevision
    )
    try store.replaceRecords(root: root, generation: root.indexGeneration, records: previous)

    #expect(throws: Error.self) {
      try store.replaceRecords(
        root: root,
        generation: root.indexGeneration,
        records: [
          try record(
            rootPath: "/other",
            relativePath: "WrongRoot.swift",
            generation: root.indexGeneration
          )
        ]
      )
    }
    #expect(throws: Error.self) {
      try store.replaceRecords(
        root: root,
        generation: root.indexGeneration,
        records: [
          try record(
            rootPath: root.rootPath,
            relativePath: "WrongGeneration.swift",
            generation: root.indexGeneration.next()
          )
        ]
      )
    }

    let snapshot = try store.recordsForRoot(root: root, limit: 10)
    #expect(snapshot.records.map(\.relativePath) == ["Previous.swift"])
    #expect(snapshot.status == .ready(.init(indexedCount: 1)))
  }

  @Test
  func newRootGenerationSupersedesOnlyItsOwnStableRoot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let base = try root(path: "/repo")
    let otherTab = try root(path: "/repo", workspaceTabID: "tab-2")
    let otherPane = try root(path: "/repo", sourcePaneContentID: "pane-2")
    let otherRootGeneration = try root(path: "/repo", rootGeneration: FileTreeContextGeneration(8))

    try seedIdentity(base, relativePath: "Base.swift", store: store)
    try seedIdentity(otherTab, relativePath: "OtherTab.swift", store: store)
    try seedIdentity(otherPane, relativePath: "OtherPane.swift", store: store)
    try seedIdentity(otherRootGeneration, relativePath: "OtherGeneration.swift", store: store)
    try pruneCompletedRoot(otherRootGeneration, database: database)

    #expect(try store.recordsForRoot(root: base, limit: 10).records.isEmpty)
    #expect(try store.recordsForRoot(root: otherTab, limit: 10).records.map(\.relativePath) == ["OtherTab.swift"])
    #expect(try store.recordsForRoot(root: otherPane, limit: 10).records.map(\.relativePath) == ["OtherPane.swift"])
    #expect(try store.recordsForRoot(root: otherRootGeneration, limit: 10).records.map(\.relativePath) == ["OtherGeneration.swift"])

    try store.markStale(root: otherPane, reason: "watch_event")
    try store.clearRoot(root: otherTab)

    #expect(try store.recordsForRoot(root: base, limit: 10).status == .idle)
    #expect(try store.recordsForRoot(root: otherPane, limit: 10).status == .stale(.init(indexedCount: 1)))
    #expect(try store.recordsForRoot(root: otherTab, limit: 10).records.isEmpty)
  }

  @Test
  func clearAllFileSearchRecordsRemovesOnlyDerivedFileSearchRows() async throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let result = try bootstrapper.bootstrap()
    let database = result.database
    let store = FileSearchIndexStore(database: database)
    let root = try root(path: "/repo")
    let generation = FileSearchIndexGeneration(1)
    try seedUnrelatedRows(database)
    try store.upsertRootStatus(root: root, status: .ready(.init(indexedCount: 1)), generation: generation, contentRevision: root.contentRevision)
    try store.replaceRecords(root: root, generation: generation, records: [
      try record(rootPath: "/repo", relativePath: "A.swift", generation: generation)
    ])
    let diagnostics = DatabaseSummaryStore(database: database)
    let before = try await diagnostics.diagnostics(recoveryState: .opened)

    try store.clearAllFileSearchRecords()
    let after = try await diagnostics.diagnostics(recoveryState: .opened)

    #expect(after.rowCounts["file_tree_index"] == 0)
    #expect(after.rowCounts["search_records"] == 0)
    for tableName in DatabaseSummaryStore.defaultKnownTables
    where tableName != "file_tree_index" && tableName != "search_records" {
      #expect(after.rowCounts[tableName] == before.rowCounts[tableName])
    }
  }

  @Test
  func markStaleAndSummaryReturnTypedRootState() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let root = try root(path: "/repo")
    let generation = root.indexGeneration
    try store.upsertRootStatus(
      root: root,
      status: .ready(.init(indexedCount: 3, skippedCount: 1, maxDepthVisited: 4)),
      generation: generation,
      contentRevision: root.contentRevision
    )

    try store.markStale(root: root, reason: "watch_event")

    let snapshot = try store.recordsForRoot(root: root, limit: 10)
    #expect(snapshot.status == .stale(.init(indexedCount: 3, skippedCount: 1, maxDepthVisited: 4)))
    #expect(try store.summary(root: root) == .init(indexedCount: 3, skippedCount: 1, maxDepthVisited: 4))
    #expect(try store.summary(root: nil) == .init(indexedCount: 3, skippedCount: 1, maxDepthVisited: 4))
  }

  @Test
  func failedStatusRoundTripsNilSummary() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let failedRoot = try root(path: "/repo")
    let summarizedRoot = try root(path: "/other")

    try store.upsertRootStatus(
      root: failedRoot,
      status: .failed(.failedIndexing, nil),
      generation: failedRoot.indexGeneration,
      contentRevision: failedRoot.contentRevision
    )
    try store.upsertRootStatus(
      root: summarizedRoot,
      status: .failed(.failedIndexing, .init(indexedCount: 2, skippedCount: 1)),
      generation: summarizedRoot.indexGeneration,
      contentRevision: summarizedRoot.contentRevision
    )

    #expect(try store.recordsForRoot(root: failedRoot, limit: 10).status == .failed(.failedIndexing, nil))
    #expect(
      try store.recordsForRoot(root: summarizedRoot, limit: 10).status
        == .failed(.failedIndexing, .init(indexedCount: 2, skippedCount: 1))
    )
  }

  @Test
  func latestSnapshotForRootScopeReturnsHighestGenerationAndRevision() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let oldRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    let latestRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(2),
      contentRevision: FileSearchContentRevision(2)
    )
    try seedIdentity(oldRoot, relativePath: "Old.swift", store: store)
    try seedIdentity(latestRoot, relativePath: "Latest.swift", store: store)

    let snapshot = try store.latestSnapshotForRootScope(
      rootContext: try rootContext(path: "/repo"),
      limit: 10
    )

    #expect(snapshot?.root == latestRoot)
    #expect(snapshot?.records.map(\.relativePath) == ["Latest.swift"])
    #expect(snapshot?.status == .ready(.init(indexedCount: 1)))
  }

  @Test
  func storedModificationDatesPreserveTimestampDecoding() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let storedRoot = try root(path: "/repo")
    try seedIdentity(storedRoot, relativePath: "File.swift", store: store)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let timestamps: [String?] = [
      nil,
      "2026-07-10T12:00:00.000Z",
      "2026-07-10T12:00:00.123Z",
      "2026-07-10T12:00:00.999Z",
      "1969-12-31T23:59:59.999Z",
      "2000-01-01T00:00:00.123Z",
      "2026-07-10T13:30:00.123+01:30",
      "2026-07-10T12:00:00.123456Z",
      "2026-02-30T12:00:00.000Z",
      "2026-07-10T12:00:00.000Ztrailing",
      "2026-07-10T12:00:00Z",
      "not-a-date",
    ]
    for timestamp in timestamps {
      try database.queue.write { db in
        try db.execute(
          sql: "UPDATE search_records SET modification_date = ?",
          arguments: [timestamp])
      }
      let expected = timestamp.flatMap(formatter.date(from:))
      if timestamp == nil || expected != nil {
        let snapshot = try store.recordsForRoot(root: storedRoot, limit: 1)
        #expect(snapshot.records.first?.modificationDate == expected)
      } else {
        #expect(throws: DatabaseError.self) {
          try store.recordsForRoot(root: storedRoot, limit: 1)
        }
      }
    }
  }

  @Test
  func latestSnapshotMaterializesLargeStoredRoot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let storedRoot = try root(path: "/repo")
    let recordCount = 12_000
    try store.upsertRootStatus(
      root: storedRoot,
      status: .ready(.init(indexedCount: recordCount)),
      generation: storedRoot.indexGeneration,
      contentRevision: storedRoot.contentRevision
    )
    try database.queue.write { db in
      for index in 0..<recordCount {
        let relativePath = "Sources/File\(index).swift"
        try db.execute(
          sql: """
            INSERT INTO search_records (
              id, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
              root_generation, index_generation, content_revision, absolute_path,
              relative_path, basename, kind, byte_size, modification_date, is_hidden,
              is_static_noise, normalized_name, normalized_relative_path, updated_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
          arguments: [
            relativePath,
            storedRoot.rootPath,
            storedRoot.workspaceID.rawValue,
            storedRoot.workspaceTabID.rawValue,
            storedRoot.sourcePaneContentID.rawValue,
            storedRoot.rootGeneration.rawValue,
            storedRoot.indexGeneration.rawValue,
            storedRoot.contentRevision.rawValue,
            "/repo/\(relativePath)",
            relativePath,
            "File\(index).swift",
            FileTreeEntryKind.file.rawValue,
            index,
            String(format: "2026-07-10T12:00:%02d.%03dZ", index / 1_000, index % 1_000),
            0,
            0,
            "file\(index).swift",
            relativePath.lowercased(),
            "2026-07-10T12:00:00.000Z",
          ]
        )
      }
    }

    let snapshot = try store.latestSnapshotForRootScope(
      rootContext: try rootContext(path: "/repo"),
      limit: recordCount
    )
    #expect(snapshot?.records.count == recordCount)
  }

  @Test
  func storedRecordReadReportsQueryAndMaterializationMeasurements() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let measurements = FileSearchStoredRecordReadMeasurementSink()
    let store = FileSearchIndexStore(
      database: database,
      recordReadMeasurement: measurements.record
    )
    let storedRoot = try root(path: "/repo")
    try seedIdentity(storedRoot, relativePath: "Sources/App.swift", store: store)

    _ = try store.recordsForRoot(root: storedRoot, limit: 10)

    let measurement = try #require(measurements.values.first)
    #expect(measurements.values.count == 1)
    #expect(measurement.root == storedRoot)
    #expect(measurement.rowCount == 1)
    #expect(measurement.queryDurationMilliseconds >= 0)
    #expect(measurement.materializationDurationMilliseconds >= 0)
  }

  @Test
  func recordsForRootRejectsPersistedPathTraversal() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let storedRoot = try root(path: "/repo")
    try seedIdentity(storedRoot, relativePath: "Sources/App.swift", store: store)
    let traversalPath = "../outside.swift"
    try database.queue.write { db in
      try db.execute(
        sql: """
          UPDATE search_records
          SET id = ?, absolute_path = ?, relative_path = ?, basename = ?,
            is_hidden = ?, normalized_name = ?, normalized_relative_path = ?
          """,
        arguments: [
          FileSearchPolicy.normalizedRecordIdentityPath(traversalPath),
          "/repo/../outside.swift",
          traversalPath,
          "outside.swift",
          FileSearchPolicy.isHiddenRelativePath(traversalPath) ? 1 : 0,
          FileSearchPolicy.normalizedPathText("outside.swift"),
          FileSearchPolicy.normalizedPathText(traversalPath),
        ]
      )
    }

    #expect(throws: Error.self) {
      try store.recordsForRoot(root: storedRoot, limit: 10)
    }
  }

  @Test
  func recordsForRootSupportsFilesystemRoot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let storedRoot = try root(path: "/")
    try seedIdentity(storedRoot, relativePath: "tmp.swift", store: store)

    let snapshot = try store.recordsForRoot(root: storedRoot, limit: 10)

    #expect(snapshot.records.map(\.absolutePath) == ["/tmp.swift"])
  }

  @Test(arguments: [FileSearchIndexStatus.queued, .indexing(.init(indexedCount: 1))], [false, true])
  func latestSnapshotRetainsCompletedRecordsWhileCurrentGenerationIsPending(
    status: FileSearchIndexStatus, replacementRecordsWritten: Bool
  ) throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let usableRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    let queuedRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(2),
      contentRevision: FileSearchContentRevision(2)
    )
    try seedIdentity(usableRoot, relativePath: "Usable.swift", store: store)
    try store.markStale(root: usableRoot, reason: "watch_event")
    try store.upsertRootStatus(
      root: queuedRoot,
      status: status,
      generation: queuedRoot.indexGeneration,
      contentRevision: queuedRoot.contentRevision
    )
    if replacementRecordsWritten {
      let replacement = try record(
        rootPath: "/repo", relativePath: "Replacement.swift", generation: queuedRoot.indexGeneration)
      try store.replaceRecords(root: queuedRoot, generation: queuedRoot.indexGeneration, records: [replacement])
    }

    let snapshot = try store.latestSnapshotForRootScope(
      rootContext: try rootContext(path: "/repo"),
      limit: 10
    )

    #expect(snapshot?.root == queuedRoot)
    #expect(snapshot?.records.map(\.relativePath) == ["Usable.swift"])
    #expect(snapshot?.status == .stale(.init(indexedCount: 1)))
  }

  @Test
  func latestSnapshotRetainsCompletedRecordsWhileCurrentGenerationHasFailed() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let usableRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    let failedRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(2),
      contentRevision: FileSearchContentRevision(2)
    )
    try seedIdentity(usableRoot, relativePath: "Usable.swift", store: store)
    try store.markStale(root: usableRoot, reason: "watch_event")
    try store.upsertRootStatus(
      root: failedRoot,
      status: .failed(.failedIndexing, nil),
      generation: failedRoot.indexGeneration,
      contentRevision: failedRoot.contentRevision
    )

    let snapshot = try store.latestSnapshotForRootScope(
      rootContext: try rootContext(path: "/repo"),
      limit: 10
    )

    #expect(snapshot?.root == failedRoot)
    #expect(snapshot?.records.map(\.relativePath) == ["Usable.swift"])
    #expect(snapshot?.status == .stale(.init(indexedCount: 1)))
  }

  @Test
  func searchUsesRetainedRecordsBeforeQueuedStatusRowIsPersisted() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let staleRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    let queuedButNotPersistedRoot = try root(
      path: "/repo",
      indexGeneration: FileSearchIndexGeneration(2),
      contentRevision: FileSearchContentRevision(2)
    )
    try seedIdentity(staleRoot, relativePath: "Sources/Usable.swift", store: store)
    try store.markStale(root: staleRoot, reason: "watch_event")

    let result = try store.search(
      root: queuedButNotPersistedRoot,
      query: FileSearchQuery(rawText: "usable"),
      limit: 10
    )

    #expect(result.results.map(\.record.relativePath) == ["Sources/Usable.swift"])
    #expect(result.status == .stale(FileSearchIndexSummary(indexedCount: 1)))
  }

  @Test(arguments: [false, true])
  func acceptedCompletionPrunesOlderGenerationsOnlyAfterStatusCommit(limited: Bool) throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let otherScope = try root(path: "/repo", sourcePaneContentID: "other-pane")
    try seedIdentity(otherScope, relativePath: "Other.swift", store: store)

    for generation in 1...4 {
      let current = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(generation))
      try store.upsertRootStatus(
        root: current, status: .queued,
        generation: current.indexGeneration, contentRevision: current.contentRevision
      )
      if generation > 1 {
        #expect(
          try store.recordsForRoot(root: current, limit: 10).records.map(\.relativePath)
            == ["File\(generation - 1).swift"])
      }
      try store.replaceRecords(
        root: current, generation: current.indexGeneration,
        records: [
          try record(
            rootPath: "/repo", relativePath: "File\(generation).swift",
            generation: current.indexGeneration)
        ])
      let beforeAcceptance = try database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records")
      }
      #expect(beforeAcceptance == (generation == 1 ? 2 : 3))

      let summary = FileSearchIndexSummary(indexedCount: 1)
      try store.upsertRootStatus(
        root: current, status: limited ? .limited(summary) : .ready(summary),
        generation: current.indexGeneration, contentRevision: current.contentRevision
      )
      try pruneCompletedRoot(current, database: database)
      try database.queue.read { db throws -> Void in
        #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records") == 2)
        #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_tree_index") == 2)
      }
      #expect(
        try store.recordsForRoot(root: otherScope, limit: 10).records.map(\.relativePath) == [
          "Other.swift"
        ])
    }
  }

  @Test
  func repeatedRootGenerationsReuseDatabasePages() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    var pageCounts: [Int] = []
    for generation in 1...12 {
      let current = try root(path: "/repo", rootGeneration: FileTreeContextGeneration(generation))
      let records = try (1...150).map { index in
        try record(
          rootPath: current.rootPath,
          relativePath: "Sources/File\(index).swift",
          generation: current.indexGeneration
        )
      }
      try store.replaceRecords(root: current, generation: current.indexGeneration, records: records)
      try store.upsertRootStatus(
        root: current, status: .ready(.init(indexedCount: records.count)),
        generation: current.indexGeneration, contentRevision: current.contentRevision
      )
      try pruneCompletedRoot(current, database: database)
      try database.queue.read { db throws -> Void in
        #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records") == records.count)
        #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_tree_index") == 1)
        pageCounts.append(try #require(try Int.fetchOne(db, sql: "PRAGMA page_count")))
      }
    }
    #expect(Set(pageCounts.suffix(6)).count == 1)
  }

  @Test
  func acceptedEmptySnapshotSupersedesOldRecordsDuringLaterRebuilds() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let old = try root(path: "/repo")
    let empty = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(2))
    let rebuilding = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(3))
    try seedIdentity(old, relativePath: "Deleted.swift", store: store)
    try store.replaceRecords(root: empty, generation: empty.indexGeneration, records: [])
    try store.upsertRootStatus(
      root: empty, status: .ready(.init(indexedCount: 0)),
      generation: empty.indexGeneration, contentRevision: empty.contentRevision
    )
    try store.markStale(root: empty, reason: "watch_event")

    for status: FileSearchIndexStatus in [.queued, .failed(.failedIndexing, nil)] {
      try store.upsertRootStatus(
        root: rebuilding, status: status,
        generation: rebuilding.indexGeneration, contentRevision: rebuilding.contentRevision
      )
      let snapshot = try store.latestSnapshotForRootScope(
        rootContext: rootContext(path: "/repo"), limit: 10)
      #expect(snapshot?.status == status)
      #expect(snapshot?.records.isEmpty == true)
      #expect(
        try store.search(root: rebuilding, query: FileSearchQuery(rawText: "deleted"), limit: 10)
          .results.isEmpty)
    }
  }

  @Test
  func invalidatingIncompleteGenerationKeepsLastAcceptedRecordsAvailable() throws {
    let incompleteStatuses: [FileSearchIndexStatus] = [
      .queued, .indexing(.init(indexedCount: 2)), .failed(.failedIndexing, nil),
    ]
    for status in incompleteStatuses {
      let database = try StorageTestFixture.migratedDatabase()
      let store = FileSearchIndexStore(database: database)
      let accepted = try root(path: "/repo")
      let interrupted = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(2))
      let rebuilding = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(3))
      try seedIdentity(accepted, relativePath: "Accepted.swift", store: store)
      try store.upsertRootStatus(
        root: interrupted, status: status,
        generation: interrupted.indexGeneration, contentRevision: interrupted.contentRevision
      )
      try store.markStale(root: interrupted, reason: "watch_event")
      try store.upsertRootStatus(
        root: rebuilding, status: .queued,
        generation: rebuilding.indexGeneration, contentRevision: rebuilding.contentRevision
      )

      #expect(
        try store.recordsForRoot(root: interrupted, limit: 10).records.map(\.relativePath)
          == ["Accepted.swift"])
      let snapshot = try store.latestSnapshotForRootScope(
        rootContext: rootContext(path: "/repo"), limit: 10)
      #expect(snapshot?.status == .stale(.init(indexedCount: 1)))
      #expect(snapshot?.records.map(\.relativePath) == ["Accepted.swift"])
    }
  }

  @Test
  func retainedEmptySnapshotStopsFallbackThroughLegacyGenerations() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let older = try root(path: "/repo")
    let empty = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(2))
    let rebuilding = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(3))
    try store.upsertRootStatus(
      root: empty, status: .ready(.init(indexedCount: 0)),
      generation: empty.indexGeneration, contentRevision: empty.contentRevision
    )
    try seedIdentity(older, relativePath: "Obsolete.swift", store: store)
    try store.markStale(root: empty, reason: "watch_event")

    #expect(try store.recordsForRoot(root: empty, limit: 10).records.isEmpty)
    #expect(try store.recordsForRoot(root: rebuilding, limit: 10).records.isEmpty)
  }

  @Test
  func acceptedContentRevisionReplacesEarlierRevisionWithinRootScope() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let previous = try root(path: "/repo")
    let current = try root(path: "/repo", contentRevision: FileSearchContentRevision(6))
    try seedIdentity(previous, relativePath: "Previous.swift", store: store)
    try seedIdentity(current, relativePath: "Current.swift", store: store)

    #expect(
      try store.recordsForRoot(root: current, limit: 10).records.map(\.relativePath) == [
        "Current.swift"
      ])
    try pruneCompletedRoot(current, database: database)
    let counts = try database.queue.read { db in
      try [
        Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records"),
        Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_tree_index"),
      ]
    }
    #expect(counts == [1, 1])
  }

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

  @Test
  func pruningFailurePreservesAcceptedStatusAndPreviousSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = FileSearchIndexStore(database: database)
    let previous = try root(path: "/repo")
    let current = try root(path: "/repo", indexGeneration: FileSearchIndexGeneration(2))
    try seedIdentity(previous, relativePath: "Previous.swift", store: store)
    try store.upsertRootStatus(
      root: current, status: .queued,
      generation: current.indexGeneration, contentRevision: current.contentRevision
    )
    try store.replaceRecords(
      root: current, generation: current.indexGeneration,
      records: [
        try record(
          rootPath: "/repo", relativePath: "Current.swift", generation: current.indexGeneration)
      ])
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_index_pruning BEFORE DELETE ON file_tree_index
          BEGIN SELECT RAISE(ABORT, 'test pruning failure'); END
          """)
    }

    let ready = FileSearchIndexStatus.ready(.init(indexedCount: 1))
    try store.upsertRootStatus(
      root: current, status: ready,
      generation: current.indexGeneration, contentRevision: current.contentRevision
    )
    #expect(throws: Error.self) { try pruneCompletedRoot(current, database: database) }
    #expect(try store.recordsForRoot(root: current, limit: 10).status == ready)
    #expect(
      try store.recordsForRoot(root: previous, limit: 10).records.map(\.relativePath) == [
        "Previous.swift"
      ])
    try database.queue.read { db throws -> Void in
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records") == 2)
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_tree_index") == 2)
    }
  }

  private func pruneCompletedRoot(_ root: FileSearchRootIdentity, database: AppDatabase) throws {
    let cleanup = FileSearchSnapshotCleanup(database: database, startedBefore: .distantFuture)
    for table in FileSearchSnapshotCleanup.Table.allCases {
      var cursor: [DatabaseValue]?
      while let next = try cleanup.pruneBatch(in: table, after: cursor, scope: .root(root)) {
        cursor = next
      }
    }
  }

  private func root(
    path: String,
    workspaceTabID: WorkspaceTabID = "tab-1",
    sourcePaneContentID: PaneContentID = "pane-1",
    rootGeneration: FileTreeContextGeneration = FileTreeContextGeneration(7),
    indexGeneration: FileSearchIndexGeneration = FileSearchIndexGeneration(1),
    contentRevision: FileSearchContentRevision = FileSearchContentRevision(5)
  ) throws -> FileSearchRootIdentity {
    try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: workspaceTabID,
      rootPath: path,
      sourcePaneContentID: sourcePaneContentID,
      rootGeneration: rootGeneration,
      indexGeneration: indexGeneration,
      contentRevision: contentRevision
    )
  }

  private func rootContext(
    path: String,
    workspaceTabID: WorkspaceTabID = "tab-1",
    sourcePaneContentID: PaneContentID = "pane-1",
    rootGeneration: FileTreeContextGeneration = FileTreeContextGeneration(7)
  ) throws -> FileTreeRootContext {
    try FileTreeRootContext(
      workspaceID: "workspace-1",
      workspaceTabID: workspaceTabID,
      rootPath: path,
      sourcePaneContentID: sourcePaneContentID,
      contextGeneration: rootGeneration
    )
  }

  private func seedIdentity(
    _ root: FileSearchRootIdentity,
    relativePath: String,
    store: FileSearchIndexStore
  ) throws {
    try store.upsertRootStatus(
      root: root,
      status: .ready(.init(indexedCount: 1)),
      generation: root.indexGeneration,
      contentRevision: root.contentRevision
    )
    try store.replaceRecords(
      root: root,
      generation: root.indexGeneration,
      records: [
        try record(rootPath: root.rootPath, relativePath: relativePath, generation: root.indexGeneration)
      ]
    )
  }

  private func record(
    rootPath: String,
    relativePath: String,
    kind: FileTreeEntryKind = .file,
    generation: FileSearchIndexGeneration
  ) throws -> FileSearchRecord {
    try FileSearchRecord(
      rootPath: rootPath,
      absolutePath: rootPath + "/" + relativePath,
      kind: kind,
      byteSize: 100,
      modificationDate: Date(timeIntervalSince1970: 100),
      generation: generation
    )
  }

  private func seedUnrelatedRows(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["window-1", "workspace-1", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES (?, ?, ?)",
        arguments: ["diagnostics.copy_action_context", 1, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO snippets (id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["snippet-1", "Snippet", "Body", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
    }
  }
}

private final class FileSearchStoredRecordReadMeasurementSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedValues: [FileSearchStoredRecordReadMeasurement] = []

  var values: [FileSearchStoredRecordReadMeasurement] {
    lock.withLock { storedValues }
  }

  func record(_ measurement: FileSearchStoredRecordReadMeasurement) {
    lock.withLock {
      storedValues.append(measurement)
    }
  }
}

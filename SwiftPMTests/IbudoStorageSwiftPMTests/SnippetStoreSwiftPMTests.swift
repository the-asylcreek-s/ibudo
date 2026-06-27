import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SnippetStore")
struct SnippetStoreSwiftPMTests {
  @Test
  func createStoresNormalizedSnippetAndFractionalISOTimestamps() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)
    let timestamp = Date(timeIntervalSince1970: 1_800_000_000)

    let snippet = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "  Deploy checklist  ", body: "  ship it\n"),
      at: timestamp
    )

    #expect(snippet.id == "snippet-a")
    #expect(snippet.title == "Deploy checklist")
    #expect(snippet.body == "  ship it\n")
    #expect(snippet.createdAt == timestamp)
    #expect(snippet.updatedAt == timestamp)

    let row = try #require(
      database.queue.read { db in
        try Row.fetchOne(
          db,
          sql: """
            SELECT title, body, created_at, updated_at,
              typeof(created_at) AS created_at_type,
              typeof(updated_at) AS updated_at_type
            FROM snippets
            WHERE id = ?
            """,
          arguments: ["snippet-a"]
        )
      })

    #expect(row["title"] as String == "Deploy checklist")
    #expect(row["body"] as String == "  ship it\n")
    #expect(row["created_at"] as String == "2027-01-15T08:00:00.000Z")
    #expect(row["updated_at"] as String == "2027-01-15T08:00:00.000Z")
    #expect(row["created_at_type"] as String == "text")
    #expect(row["updated_at_type"] as String == "text")
  }

  @Test
  func createAndUpdateReturnTheSameRoundedTimestampsAsStoredRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)
    let createdAt = Date(timeIntervalSince1970: 1_800_000_000.123_456)
    let updatedAt = Date(timeIntervalSince1970: 1_800_000_001.987_654)

    let created = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Precise", body: "body"),
      at: createdAt
    )

    #expect(try store.snippet(id: "snippet-a") == created)

    let updated = try #require(
      try store.update(
        id: "snippet-a",
        draft: SnippetDraft(title: "Precise updated", body: "updated body"),
        at: updatedAt
      ))

    #expect(try store.snippet(id: "snippet-a") == updated)
    #expect(updated.createdAt == created.createdAt)
  }

  @Test
  func duplicateTitlesAreAllowedOnCreateAndUpdate() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)
    let firstCreatedAt = Date(timeIntervalSince1970: 100)
    let secondCreatedAt = Date(timeIntervalSince1970: 200)
    let updateTime = Date(timeIntervalSince1970: 300)

    _ = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Shared", body: "first"),
      at: firstCreatedAt
    )
    _ = try store.create(
      id: "snippet-b",
      draft: SnippetDraft(title: "  Shared  ", body: "second"),
      at: secondCreatedAt
    )

    #expect(try store.snippet(id: "snippet-a")?.title == "Shared")
    #expect(try store.snippet(id: "snippet-b")?.title == "Shared")

    let updated = try #require(
      try store.update(
        id: "snippet-a",
        draft: SnippetDraft(title: "  Shared  ", body: "updated first"),
        at: updateTime
      ))

    #expect(updated.title == "Shared")
    #expect(updated.body == "updated first")
    #expect(updated.createdAt == firstCreatedAt)
    #expect(updated.updatedAt == updateTime)
    #expect(try rowCount(database) == 2)
    #expect(try store.snippet(id: "snippet-b")?.body == "second")
  }

  @Test
  func duplicateIDCreateThrowsAndPreservesOriginalRow() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)
    let createdAt = Date(timeIntervalSince1970: 100)

    let original = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Original", body: "original body"),
      at: createdAt
    )

    #expect(throws: Error.self) {
      _ = try store.create(
        id: "snippet-a",
        draft: SnippetDraft(title: "Replacement", body: "replacement body"),
        at: Date(timeIntervalSince1970: 200)
      )
    }

    #expect(try store.snippet(id: "snippet-a") == original)
    #expect(try rowCount(database) == 1)
  }

  @Test
  func snippetReturnsCreatedRowOrNilForMissingID() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)
    let created = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Find me", body: "body"),
      at: Date(timeIntervalSince1970: 100)
    )

    #expect(try store.snippet(id: "snippet-a") == created)
    #expect(try store.snippet(id: "missing") == nil)
  }

  @Test
  func createdSnippetIsReadableAfterReopeningSameDatabaseFile() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let created: Snippet = try {
      let firstDatabase = try DatabaseBootstrapper(
        pathResolver: .testing(databaseURL: databaseURL)
      ).bootstrap().database
      return try SnippetStore(database: firstDatabase).create(
        id: "snippet-a",
        draft: SnippetDraft(title: "Reopen", body: "body"),
        at: Date(timeIntervalSince1970: 1_800_000_000.123)
      )
    }()

    let secondDatabase = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL)
    ).bootstrap().database
    let reopened = try #require(try SnippetStore(database: secondDatabase).snippet(id: "snippet-a"))

    #expect(reopened.id == created.id)
    #expect(reopened.title == created.title)
    #expect(reopened.body == created.body)
    #expect(reopened.createdAt == created.createdAt)
    #expect(reopened.updatedAt == created.updatedAt)
  }

  @Test
  func resetSessionRestoreClearsSessionRowsAndPreservesSnippets() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let database = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL)
    ).bootstrap().database
    let snippetStore = SnippetStore(database: database)
    let sessionStore = SessionStore(database: database)
    let created = try snippetStore.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Preserved", body: "body"),
      at: Date(timeIntervalSince1970: 1_800_000_000)
    )

    try sessionStore.replaceCurrentSession(.fixture(), updatedAt: Date(timeIntervalSince1970: 1))
    let sessionBeforeReset = try sessionStore.currentSessionRows()
    #expect(!sessionBeforeReset.windows.isEmpty)
    #expect(!sessionBeforeReset.workspaces.isEmpty)
    #expect(!sessionBeforeReset.workspaceTabs.isEmpty)
    #expect(!sessionBeforeReset.paneTabs.isEmpty)
    #expect(!sessionBeforeReset.layoutSnapshots.isEmpty)

    try sessionStore.resetSessionRestore()
    let sessionAfterReset = try sessionStore.currentSessionRows()

    #expect(sessionAfterReset.windows.isEmpty)
    #expect(sessionAfterReset.workspaces.isEmpty)
    #expect(sessionAfterReset.workspaceTabs.isEmpty)
    #expect(sessionAfterReset.paneTabs.isEmpty)
    #expect(sessionAfterReset.layoutSnapshots.isEmpty)
    #expect(try snippetStore.snippet(id: "snippet-a") == created)
    #expect(try rowCount(database) == 1)
  }

  @Test
  func listSnippetsOrdersByUpdatedTimeTitleCaseInsensitiveThenID() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)

    _ = try store.create(
      id: "snippet-d",
      draft: SnippetDraft(title: "Zulu", body: "body"),
      at: Date(timeIntervalSince1970: 100)
    )
    _ = try store.create(
      id: "snippet-b",
      draft: SnippetDraft(title: "alpha", body: "body"),
      at: Date(timeIntervalSince1970: 300)
    )
    _ = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Alpha", body: "body"),
      at: Date(timeIntervalSince1970: 300)
    )
    _ = try store.create(
      id: "snippet-c",
      draft: SnippetDraft(title: "Beta", body: "body"),
      at: Date(timeIntervalSince1970: 300)
    )

    #expect(try store.listSnippets().map(\.id) == [
      "snippet-a", "snippet-b", "snippet-c", "snippet-d",
    ])
  }

  @Test
  func listSnippetsOrdersMixedTimestampFormatsByRealUpdatedTime() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)

    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO snippets (id, title, body, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?), (?, ?, ?, ?, ?)
          """,
        arguments: [
          "snippet-nonfractional",
          "A",
          "body",
          "2027-01-15T08:00:00Z",
          "2027-01-15T08:00:00Z",
          "snippet-fractional",
          "B",
          "body",
          "2027-01-15T08:00:00.999Z",
          "2027-01-15T08:00:00.999Z",
        ]
      )
    }

    #expect(try store.listSnippets().map(\.id) == [
      "snippet-fractional", "snippet-nonfractional",
    ])
  }

  @Test
  func invalidCreateAndUpdateValidateBeforeChangingRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)
    let original = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Original", body: "body"),
      at: Date(timeIntervalSince1970: 100)
    )

    try expectSnippetValidationError(.emptyTitle) {
      _ = try store.create(
        id: "snippet-b",
        draft: SnippetDraft(title: " \n ", body: "body"),
        at: Date(timeIntervalSince1970: 200)
      )
    }
    try expectSnippetValidationError(.emptyBody) {
      _ = try store.update(
        id: "snippet-a",
        draft: SnippetDraft(title: "Changed", body: " \n "),
        at: Date(timeIntervalSince1970: 300)
      )
    }

    #expect(try rowCount(database) == 1)
    #expect(try store.snippet(id: "snippet-a") == original)
    #expect(try store.snippet(id: "snippet-b") == nil)
  }

  @Test
  func updateChangesContentAndUpdatedAtWhilePreservingCreatedAt() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)
    let createdAt = Date(timeIntervalSince1970: 100)
    let updatedAt = Date(timeIntervalSince1970: 200)

    _ = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "Original", body: "original"),
      at: createdAt
    )
    let updated = try #require(
      try store.update(
        id: "snippet-a",
        draft: SnippetDraft(title: "  Changed  ", body: "changed"),
        at: updatedAt
      ))

    #expect(updated.id == "snippet-a")
    #expect(updated.title == "Changed")
    #expect(updated.body == "changed")
    #expect(updated.createdAt == createdAt)
    #expect(updated.updatedAt == updatedAt)
    #expect(try store.snippet(id: "snippet-a") == updated)
  }

  @Test
  func missingUpdateReturnsNilAndDoesNotCreateRow() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)

    let updated = try store.update(
      id: "missing",
      draft: SnippetDraft(title: "Missing", body: "body"),
      at: Date(timeIntervalSince1970: 100)
    )

    #expect(updated == nil)
    #expect(try rowCount(database) == 0)
  }

  @Test
  func deleteOnlyRemovesRequestedRowAndReportsWhetherRowWasDeleted() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)

    _ = try store.create(
      id: "snippet-a",
      draft: SnippetDraft(title: "First", body: "body"),
      at: Date(timeIntervalSince1970: 100)
    )
    let survivor = try store.create(
      id: "snippet-b",
      draft: SnippetDraft(title: "Second", body: "body"),
      at: Date(timeIntervalSince1970: 200)
    )

    #expect(try store.delete(id: "snippet-a"))
    #expect(try !store.delete(id: "snippet-a"))
    #expect(try store.snippet(id: "snippet-a") == nil)
    #expect(try store.snippet(id: "snippet-b") == survivor)
    #expect(try rowCount(database) == 1)
  }

  @Test
  func readsNonFractionalISOTimestampsInsertedThroughSQL() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)

    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO snippets (id, title, body, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?)
          """,
        arguments: [
          "snippet-a",
          "SQL",
          "body",
          "2027-01-15T08:00:00Z",
          "2027-01-15T08:00:01Z",
        ]
      )
    }

    let snippet = try #require(try store.snippet(id: "snippet-a"))
    #expect(snippet.createdAt == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(snippet.updatedAt == Date(timeIntervalSince1970: 1_800_000_001))
  }

  @Test
  func invalidPersistedTimestampsThrowOnRead() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SnippetStore(database: database)

    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO snippets (id, title, body, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?)
          """,
        arguments: ["snippet-a", "Broken", "body", "not-a-date", "2027-01-15T08:00:01Z"]
      )
    }

    #expect(throws: Error.self) {
      try store.snippet(id: "snippet-a")
    }
  }
}

private func rowCount(_ database: AppDatabase) throws -> Int {
  try database.queue.read { db in
    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM snippets") ?? 0
  }
}

private func expectSnippetValidationError(
  _ expectedError: SnippetValidationError,
  operation: () throws -> Void
) throws {
  do {
    try operation()
    Issue.record("Expected \(expectedError)")
  } catch let error as SnippetValidationError {
    #expect(error == expectedError)
  }
}

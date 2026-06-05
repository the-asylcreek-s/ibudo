import Foundation
import GRDB
import IbudoCore
import XCTest

@testable import IbudoStorage

final class ActivityEventStoreTests: XCTestCase {
  func testAppendPersistsActivityEvent() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let draft = ActivityEventDraft(
      id: "append-persists-1",
      occurredAt: Date(timeIntervalSince1970: 1_800_000_000),
      category: .system,
      eventType: "system.startup",
      severity: .info,
      status: .succeeded,
      summary: "Startup complete",
      message: "App started",
      actionID: "diagnostics.copy_action_context",
      diagnosticCode: "startup",
      recovery: nil,
      durationMS: 42,
      attentionState: .unread,
      context: ActivityEventContext(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        paneIndexAtCreation: 7,
        paneKind: .terminal,
        paneTitle: "Terminal",
        cwd: "/tmp/workspace",
        repoPath: "/tmp/workspace",
        hostAlias: "dev-host",
        remoteContext: "ssh://host",
        scopeType: .pane,
        scopeID: "pane-1"
      ),
      metadata: [
        "count": .number(12.5),
        "ok": .bool(true),
        "source": .string("system"),
        "maybe": .null,
      ],
      traceID: "trace-1",
      spanID: "span-1"
    )

    let record = try store.append(draft)

    XCTAssertEqual(record.draft, draft)
    let fetched = try XCTUnwrap(try store.recent(limit: 1).first)
    XCTAssertEqual(fetched, record)
  }

  func testBatchAppendIsTransactional() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let duplicate = ActivityEventDraft(
      id: "transactional-1",
      category: .system,
      eventType: "system.test",
      severity: .info,
      status: .succeeded,
      summary: "First"
    )
    let drafts = [
      duplicate,
      ActivityEventDraft(
        id: "transactional-1",
        category: .system,
        eventType: "system.test",
        severity: .warning,
        status: .failed,
        summary: "Duplicate"
      ),
    ]

    XCTAssertThrowsError(try store.append(drafts))
    XCTAssertEqual(try store.count(), 0)
  }

  func testBatchAppendReturnsOnlyNonPrunedRecords() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let now = Date()
    let oldDraft = ActivityEventDraft(
      id: "append-batch-old",
      occurredAt: now.addingTimeInterval(-86400 * 31),
      category: .system,
      eventType: "system.test",
      severity: .info,
      status: .started,
      summary: "Old event"
    )
    let freshDraft = ActivityEventDraft(
      id: "append-batch-fresh",
      occurredAt: now.addingTimeInterval(-86400),
      category: .system,
      eventType: "system.test",
      severity: .info,
      status: .succeeded,
      summary: "Fresh event"
    )

    let records = try store.append([oldDraft, freshDraft])

    XCTAssertEqual(records.map(\.draft.id), ["append-batch-fresh"])

    let recent = try store.recent(limit: 10)
    XCTAssertEqual(recent.map(\.draft.id), ["append-batch-fresh"])
  }

  func testSingleAppendOfOldDraftThrows() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let now = Date()

    XCTAssertThrowsError(
      try store.append(
        ActivityEventDraft(
          id: "append-old-single",
          occurredAt: now.addingTimeInterval(-86400 * 31),
          category: .system,
          eventType: "system.test",
          severity: .info,
          status: .started,
          summary: "Very old event"
        )
      )
    )
    XCTAssertEqual(try store.count(), 0)
  }

  func testRecentQueryReturnsNewestFirstAndFilters() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let now = Date()
    _ = try store.append(
      [
        ActivityEventDraft(
          id: "recent-3",
          occurredAt: now.addingTimeInterval(-40),
          category: .system,
          eventType: "system.test",
          severity: .info,
          status: .started,
          summary: "System event",
          actionID: "action.system"
        ),
        ActivityEventDraft(
          id: "recent-1",
          occurredAt: now.addingTimeInterval(-100),
          category: .terminal,
          eventType: "terminal.test",
          severity: .error,
          status: .failed,
          summary: "Terminal failed",
          actionID: "action.terminal",
          context: ActivityEventContext(repoPath: "/tmp/old", hostAlias: "local")
        ),
        ActivityEventDraft(
          id: "recent-2",
          occurredAt: now.addingTimeInterval(-20),
          category: .system,
          eventType: "system.test",
          severity: .warning,
          status: .succeeded,
          summary: "Another system event",
          actionID: "action.system",
          context: ActivityEventContext(repoPath: "/tmp/new", hostAlias: "local")
        ),
      ]
    )

    let filteredSystem = try store.recent(
      limit: 10,
      filter: ActivityEventFilter(category: .system, actionID: "action.system")
    )
    XCTAssertEqual(filteredSystem.map { $0.draft.id }, ["recent-2", "recent-3"])

    let repoScoped = try store.recent(
      limit: 10,
      filter: ActivityEventFilter(
        repoPath: "/tmp/new",
        hostAlias: "local",
        since: now.addingTimeInterval(-30),
        until: now.addingTimeInterval(-15)
      )
    )
    XCTAssertEqual(repoScoped.map { $0.draft.id }, ["recent-2"])
  }

  func testRecentWithNonPositiveLimitReturnsEmpty() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    _ = try store.append(
      ActivityEventDraft(
        id: "recent-limit",
        category: .system,
        eventType: "system.test",
        severity: .info,
        status: .succeeded,
        summary: "One event"
      )
    )

    XCTAssertTrue(try store.recent(limit: 0).isEmpty)
    XCTAssertTrue(try store.recent(limit: -1).isEmpty)
  }

  func testPruneRemovesOldAndExcessEvents() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    _ = try store.append(
      [
        ActivityEventDraft(
          id: "oldest",
          occurredAt: now.addingTimeInterval(-86400 * 40),
          category: .system,
          eventType: "system.test",
          severity: .info,
          status: .succeeded,
          summary: "oldest"
        ),
        ActivityEventDraft(
          id: "older",
          occurredAt: now.addingTimeInterval(-86400 * 35),
          category: .system,
          eventType: "system.test",
          severity: .info,
          status: .succeeded,
          summary: "older"
        ),
        ActivityEventDraft(
          id: "new-1",
          occurredAt: now.addingTimeInterval(-86400 * 3),
          category: .system,
          eventType: "system.test",
          severity: .info,
          status: .succeeded,
          summary: "new1"
        ),
        ActivityEventDraft(
          id: "new-2",
          occurredAt: now.addingTimeInterval(-86400 * 2),
          category: .system,
          eventType: "system.test",
          severity: .info,
          status: .succeeded,
          summary: "new2"
        ),
        ActivityEventDraft(
          id: "new-3",
          occurredAt: now.addingTimeInterval(-86400 * 1),
          category: .system,
          eventType: "system.test",
          severity: .info,
          status: .succeeded,
          summary: "new3"
        ),
      ]
    )

    let result = try store.prune(
      now: now, policy: ActivityRetentionPolicy(maxEvents: 2, maxAgeDays: 30))
    XCTAssertEqual(result, ActivityRetentionResult(prunedByAge: 2, prunedByCount: 1))
    XCTAssertEqual(try store.recent(limit: 10).map(\.draft.id), ["new-3", "new-2"])
  }

  func testMetadataSerializationIsDeterministic() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let draft = ActivityEventDraft(
      id: "metadata-order",
      category: .system,
      eventType: "system.test",
      severity: .info,
      status: .succeeded,
      summary: "Metadata order",
      metadata: [
        "b": .string("two"),
        "a": .string("one"),
      ]
    )

    _ = try store.append(draft)

    let rawMetadata = try XCTUnwrap(
      try database.queue.read { db in
        try String.fetchOne(
          db,
          sql: "SELECT metadata FROM activity_events WHERE id = ?",
          arguments: ["metadata-order"]
        )
      }
    )

    XCTAssertEqual(rawMetadata, "{\"a\":\"one\",\"b\":\"two\"}")
  }

  func testMetadataJSONByteCapStoresEmptyObject() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(
      database: database,
      redactor: ActivityEventRedactor(
        limits: ActivityEventRedactionLimits(
          summaryCharacters: 50,
          messageCharacters: 50,
          metadataStringCharacters: 50,
          metadataJSONBytes: 10
        )
      )
    )
    _ = try store.append(
      ActivityEventDraft(
        id: "metadata-truncated",
        category: .system,
        eventType: "system.test",
        severity: .info,
        status: .succeeded,
        summary: "Truncated metadata",
        metadata: ["payload": .string("abcdefghijklmnopqrstuvwxyz")]
      )
    )

    let rawMetadata = try XCTUnwrap(
      try database.queue.read { db in
        try String.fetchOne(
          db,
          sql: "SELECT metadata FROM activity_events WHERE id = ?",
          arguments: ["metadata-truncated"]
        )
      }
    )

    XCTAssertEqual(rawMetadata, "{}")
  }

  func testMetadataPreservesNumberBoolAndNullOnRead() throws {
    let database = try Self.migratedDatabase()
    let store = ActivityEventStore(database: database)
    _ = try store.append(
      ActivityEventDraft(
        id: "metadata-types",
        category: .system,
        eventType: "system.test",
        severity: .info,
        status: .succeeded,
        summary: "Types",
        metadata: [
          "name": .string("typed"),
          "count": .number(42),
          "enabled": .bool(true),
          "missing": .null,
        ]
      )
    )

    let record = try XCTUnwrap(try store.recent(limit: 1).first)
    XCTAssertEqual(record.draft.metadata["name"], .string("typed"))
    XCTAssertEqual(record.draft.metadata["count"], .number(42))
    XCTAssertEqual(record.draft.metadata["enabled"], .bool(true))
    XCTAssertEqual(record.draft.metadata["missing"], .null)
  }

  private static func migratedDatabase() throws -> AppDatabase {
    try StorageTestFixture.migratedDatabase()
  }
}

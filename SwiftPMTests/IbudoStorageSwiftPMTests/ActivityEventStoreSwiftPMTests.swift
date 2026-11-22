import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("ActivityEventStore")
struct ActivityEventStoreSwiftPMTests {
  @Test
  func reclassifyUpdatesTheExistingGitHubOperationWithoutAppending() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    _ = try store.append(
      ActivityEventDraft(
        id: "github-operation-1", category: .github,
        eventType: "github.create_pull_request.started", severity: .info, status: .started,
        summary: "Creating pull request.", actionID: "github.create_pull_request",
        metadata: ["operation_id": .string("operation-1"), "result": .string("started")]))

    let updated = try store.reclassify(
      GitHubActivityEventReclassification(
        eventID: "github-operation-1", eventType: "github.create_pull_request.applied",
        severity: .success, status: .succeeded, summary: "Pull request created.",
        diagnosticCode: "github_create_applied",
        metadata: ["operation_id": .string("operation-1"), "result": .string("applied")]))

    #expect(updated.draft.id == "github-operation-1")
    #expect(updated.draft.status == .succeeded)
    #expect(updated.draft.metadata["result"] == .string("applied"))
    #expect(try store.count(filter: ActivityEventFilter(category: .github)) == 1)
  }

  @Test
  func reclassifyRejectsNonGitHubEvents() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    _ = try store.append(
      ActivityEventDraft(
        id: "git-operation-1", category: .git, eventType: "git.started", severity: .info,
        status: .started, summary: "Git started."))

    #expect(throws: ActivityEventStoreReclassificationError.notGitHubEvent) {
      try store.reclassify(
        GitHubActivityEventReclassification(
          eventID: "git-operation-1", eventType: "github.merge_pull_request.applied",
          severity: .success, status: .succeeded, summary: "Merged."))
    }
    #expect(try store.count() == 1)
  }

  @Test
  func reclassifyUpdatesGitOperationInPlaceWhenExpectedCategoryMatches() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    _ = try store.append(
      ActivityEventDraft(
        id: "git-remote-operation-1", category: .git,
        eventType: "git.remote.started", severity: .info, status: .started,
        summary: "Git operation started."))

    let updated = try store.reclassify(
      ActivityEventReclassification(
        eventID: "git-remote-operation-1", expectedCategory: .git,
        eventType: "git.remote.succeeded", severity: .success, status: .succeeded,
        summary: "Git operation completed.", diagnosticCode: "git_remote_succeeded"))

    #expect(updated.draft.category == .git)
    #expect(updated.draft.status == .succeeded)
    #expect(try store.count(filter: ActivityEventFilter(category: .git)) == 1)
  }

  @Test
  func reclassifyRejectsMismatchedExpectedCategoryWithoutChangingRow() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    _ = try store.append(
      ActivityEventDraft(
        id: "git-remote-operation-2", category: .git,
        eventType: "git.remote.started", severity: .info, status: .started,
        summary: "Git operation started."))

    #expect(throws: ActivityEventStoreReclassificationError.categoryMismatch) {
      try store.reclassify(
        ActivityEventReclassification(
          eventID: "git-remote-operation-2", expectedCategory: .github,
          eventType: "git.remote.failed", severity: .error, status: .failed,
          summary: "Git operation failed."))
    }
    let row = try #require(store.recent(limit: 1).first)
    #expect(row.draft.status == .started)
    #expect(try store.count() == 1)
  }

  @Test
  func appendPersistsActivityEvent() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    #expect(record.draft.id == draft.id)
    #expect(record.draft.context == draft.context)
    #expect(record.draft.metadata["producer_kind"] == .string("client"))
    let fetched = try #require(try store.recent(limit: 1).first)
    #expect(fetched == record)
  }

  @Test
  func batchAppendIsTransactional() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    do {
      _ = try store.append(drafts)
      Issue.record("Expected duplicate batch append to throw")
    } catch {}
    #expect(try store.count() == 0)
  }

  @Test
  func batchAppendReturnsOnlyNonPrunedRecords() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    #expect(records.map(\.draft.id) == ["append-batch-fresh"])
    #expect(try store.recent(limit: 10).map(\.draft.id) == ["append-batch-fresh"])
  }

  @Test
  func singleAppendOfOldDraftThrows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let now = Date()

    do {
      _ = try store.append(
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
      Issue.record("Expected old single append to throw")
    } catch {}
    #expect(try store.count() == 0)
  }

  @Test
  func recentQueryReturnsNewestFirstAndFilters() throws {
    let database = try StorageTestFixture.migratedDatabase()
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
    #expect(filteredSystem.map { $0.draft.id } == ["recent-2", "recent-3"])

    let repoScoped = try store.recent(
      limit: 10,
      filter: ActivityEventFilter(
        repoPath: "/tmp/new",
        hostAlias: "local",
        since: now.addingTimeInterval(-30),
        until: now.addingTimeInterval(-15)
      )
    )
    #expect(repoScoped.map { $0.draft.id } == ["recent-2"])
  }

  @Test
  func recentWithNonPositiveLimitReturnsEmpty() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    #expect(try store.recent(limit: 0).isEmpty)
    #expect(try store.recent(limit: -1).isEmpty)
  }

  @Test
  func pruneRemovesOldAndExcessEvents() throws {
    let database = try StorageTestFixture.migratedDatabase()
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
    #expect(result == ActivityRetentionResult(prunedByAge: 2, prunedByCount: 1))
    #expect(try store.recent(limit: 10).map(\.draft.id) == ["new-3", "new-2"])
  }

  @Test
  func metadataSerializationIsDeterministic() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    let rawMetadata = try #require(
      try database.queue.read { db in
        try String.fetchOne(
          db,
          sql: "SELECT metadata FROM activity_events WHERE id = ?",
          arguments: ["metadata-order"]
        )
      }
    )

    let metadata =
      try JSONSerialization.jsonObject(with: Data(rawMetadata.utf8)) as? [String: String]
    #expect(metadata?["a"] == "one")
    #expect(metadata?["b"] == "two")
    #expect(metadata?["producer_kind"] == "client")
    #expect(rawMetadata.hasPrefix("{\"a\":\"one\",\"b\":\"two\","))
  }

  @Test
  func metadataJSONByteCapPreservesProducer() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    let rawMetadata = try #require(
      try database.queue.read { db in
        try String.fetchOne(
          db,
          sql: "SELECT metadata FROM activity_events WHERE id = ?",
          arguments: ["metadata-truncated"]
        )
      }
    )

    let metadata =
      try JSONSerialization.jsonObject(with: Data(rawMetadata.utf8)) as? [String: String]
    #expect(metadata?["producer_kind"] == "client")
    #expect(metadata?["producer_instance"]?.isEmpty == false)
    #expect(metadata?["payload"] == nil)
  }

  @Test
  func metadataPreservesNumberBoolAndNullOnRead() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    let record = try #require(try store.recent(limit: 1).first)
    #expect(record.draft.metadata["name"] == .string("typed"))
    #expect(record.draft.metadata["count"] == .number(42))
    #expect(record.draft.metadata["enabled"] == .bool(true))
    #expect(record.draft.metadata["missing"] == .null)
  }
}

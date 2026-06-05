# Ibudo Activity Diagnostics 01 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Ibudo's SQLite-backed Activity Event Store with typed event contracts, migration, append/query APIs, redaction, retention, and narrow app wiring for existing config, storage, and command-dispatch diagnostics.

**Architecture:** Keep the durable store in `IbudoStorage`, shared activity vocabulary in `IbudoCore`, and dependency-sensitive conversion/wiring in `Ibudo`. `IbudoStorage` must not import `IbudoCommands`; command dispatch results are converted to generic activity drafts at app assembly boundaries. No Activity Log UI, diagnostics export, OSLog/file trace policy, notification behavior, or runtime trace files are part of this task.

**Tech Stack:** Swift 6, XCTest, GRDB, SQLite, existing `IbudoCore`, `IbudoStorage`, `IbudoCommands`, `IbudoAppShell`, and Xcode macOS project.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Use TDD for each behavior change: write the focused failing test, run it, implement the minimum, rerun.
- Keep `IbudoCore` free of SwiftUI, AppKit, GRDB, SQLite, WebKit, libghostty, and external process APIs.
- Keep `IbudoStorage` free of SwiftUI, AppKit, `IbudoCommands`, WebKit, libghostty, and external process APIs.
- Keep `IbudoAppShell` free of SQLite writes.
- Do not create an `IbudoDiagnostics` target in this task.
- Run `git diff --check` before reporting completion.

## Files

Create:

- `IbudoCore/Diagnostics/ActivityEventContracts.swift`
- `IbudoStorage/Activity/ActivityEventRedactor.swift`
- `IbudoStorage/Activity/ActivityEventStore.swift`
- `Ibudo/ActivityLaunchRecorder.swift`
- `IbudoTests/Core/ActivityEventContractTests.swift`
- `IbudoTests/Storage/ActivityEventMigrationTests.swift`
- `IbudoTests/Storage/ActivityEventStoreTests.swift`
- `IbudoTests/Storage/ActivityEventRedactorTests.swift`
- `IbudoTests/ActivityLaunchRecorderTests.swift`
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-completion.md` after verification

Modify:

- `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- `IbudoStorage/InitialSchemaMigration.swift`
- `IbudoStorage/DatabaseBootstrapper.swift`
- `IbudoStorage/DatabaseSummaryStore.swift`
- `IbudoTests/TestSupport/TestFixtures.swift`
- `Ibudo/StorageLaunchBootstrap.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/CommandRoutingLaunchBootstrap.swift`
- `Ibudo/IbudoApp.swift`
- `Ibudo.xcodeproj/project.pbxproj`
- `docs/specs/2026-06-02-ibudo-task-completion.md` after verification

## File Responsibilities

| File | Responsibility |
| --- | --- |
| `ActivityEventContracts.swift` | Core-only activity enums, context snapshot, metadata value, draft, filter, retention policy, retention result, and persisted record types. |
| `ActivityEventRedactor.swift` | Redact secret-like metadata and truncate summary, message, metadata strings, and serialized JSON before SQLite persistence. |
| `ActivityEventStore.swift` | GRDB-backed append, batch append, recent query, count, and prune behavior for `activity_events`. |
| `ActivityLaunchRecorder.swift` | App-level conversion from existing configuration/storage/command-routing diagnostics into generic `ActivityEventDraft` values. |
| `InitialSchemaMigration.swift` | Add migration `003_activity_events_schema` and keep migration list version ordered. |
| `DatabaseBootstrapper.swift` | Include migration 003 in the default migration runner. |
| `CommandRoutingLaunchBootstrap.swift` | Record user-triggered dispatch failed/unavailable/confirmation-blocked results through an injected activity recorder. |
| `RuntimeLaunchBootstrap.swift` | Retain an `ActivityEventStore` and pass command activity recording into command palette dispatch. |
| `IbudoApp.swift` | Create the activity store after storage bootstrap and record startup config/storage activity events. |

---

### Task 1: Add Core Activity Contracts

**Files:**

- Create: `IbudoCore/Diagnostics/ActivityEventContracts.swift`
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Core/ActivityEventContractTests.swift`

- [ ] **Step 1: Write failing core contract tests**

Create `IbudoTests/Core/ActivityEventContractTests.swift`:

```swift
import IbudoCore
import XCTest

final class ActivityEventContractTests: XCTestCase {
  func testActivityCategoriesMatchDiagnosticsVocabulary() {
    XCTAssertEqual(ActivityEventCategory.config.rawValue, "config")
    XCTAssertEqual(ActivityEventCategory.keymap.rawValue, "keymap")
    XCTAssertEqual(ActivityEventCategory.storage.rawValue, "storage")
    XCTAssertEqual(ActivityEventCategory.remoteHelper.rawValue, "remote_helper")
    XCTAssertEqual(ActivityEventCategory.fileTree.rawValue, "file_tree")
    XCTAssertEqual(ActivityEventCategory.system.rawValue, "system")
  }

  func testActivityContextStoresStableAndHistoricalPaneContext() {
    let context = ActivityEventContext(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      paneIndexAtCreation: 2,
      paneKind: .terminal,
      paneTitle: "Build",
      cwd: "/Users/asyl/Documents/ibudo",
      repoPath: "/Users/asyl/Documents/ibudo",
      hostAlias: nil,
      remoteContext: nil,
      scopeType: .pane,
      scopeID: "pane-1"
    )

    XCTAssertEqual(context.workspaceID?.rawValue, "workspace-1")
    XCTAssertEqual(context.paneID?.rawValue, "pane-1")
    XCTAssertEqual(context.paneIndexAtCreation, 2)
    XCTAssertEqual(context.paneKind, .terminal)
    XCTAssertEqual(context.scopeType, .pane)
  }

  func testActivityDraftHasSafeDefaults() {
    let occurredAt = Date(timeIntervalSince1970: 1_800_000_000)
    let draft = ActivityEventDraft(
      id: "event-1",
      occurredAt: occurredAt,
      category: .system,
      eventType: "command.dispatch.failed",
      severity: .error,
      status: .failed,
      summary: "Command failed",
      message: "No focused terminal pane is available.",
      actionID: "terminal.clear",
      diagnosticCode: "no_focused_terminal",
      recovery: .needsUserAction
    )

    XCTAssertEqual(draft.id, "event-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.attentionState, .none)
    XCTAssertEqual(draft.metadata, [:])
    XCTAssertEqual(draft.actionID?.rawValue, "terminal.clear")
    XCTAssertEqual(draft.recovery, .needsUserAction)
  }

  func testRetentionPolicyDefaultsMatchSpec() {
    XCTAssertEqual(ActivityRetentionPolicy.default.maxEvents, 10_000)
    XCTAssertEqual(ActivityRetentionPolicy.default.maxAgeDays, 30)
  }
}
```

- [ ] **Step 2: Run the red test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-core-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventContractTests
```

Expected: FAIL because the activity contract types do not exist.

- [ ] **Step 3: Implement core activity contracts**

Create `IbudoCore/Diagnostics/ActivityEventContracts.swift`:

```swift
import Foundation

public enum ActivityEventCategory: String, CaseIterable, Sendable {
  case config
  case keymap
  case storage
  case ssh
  case remoteHelper = "remote_helper"
  case git
  case github
  case terminal
  case fileTree = "file_tree"
  case browser
  case system
}

public enum ActivityEventSeverity: String, CaseIterable, Sendable {
  case debug
  case info
  case success
  case warning
  case error
  case fatal
}

public enum ActivityEventStatus: String, CaseIterable, Sendable {
  case started
  case succeeded
  case failed
  case blocked
  case recovered
}

public enum ActivityAttentionState: String, CaseIterable, Sendable {
  case none
  case unread
  case stale
  case cleared
}

public enum ActivityEventScopeType: String, CaseIterable, Sendable {
  case app
  case workspace
  case tab
  case pane
  case panel
  case repo
  case host
  case action
}

public enum ActivityMetadataValue: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
}

public struct ActivityEventContext: Equatable, Sendable {
  public let workspaceID: WorkspaceID?
  public let workspaceTabID: WorkspaceTabID?
  public let paneID: PaneContentID?
  public let paneIndexAtCreation: Int?
  public let paneKind: PaneKind?
  public let paneTitle: String?
  public let cwd: String?
  public let repoPath: String?
  public let hostAlias: String?
  public let remoteContext: String?
  public let scopeType: ActivityEventScopeType?
  public let scopeID: String?

  public init(
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneID: PaneContentID? = nil,
    paneIndexAtCreation: Int? = nil,
    paneKind: PaneKind? = nil,
    paneTitle: String? = nil,
    cwd: String? = nil,
    repoPath: String? = nil,
    hostAlias: String? = nil,
    remoteContext: String? = nil,
    scopeType: ActivityEventScopeType? = nil,
    scopeID: String? = nil
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneID = paneID
    self.paneIndexAtCreation = paneIndexAtCreation
    self.paneKind = paneKind
    self.paneTitle = paneTitle
    self.cwd = cwd
    self.repoPath = repoPath
    self.hostAlias = hostAlias
    self.remoteContext = remoteContext
    self.scopeType = scopeType
    self.scopeID = scopeID
  }
}

public struct ActivityEventDraft: Equatable, Sendable {
  public let id: String
  public let occurredAt: Date
  public let category: ActivityEventCategory
  public let eventType: String
  public let severity: ActivityEventSeverity
  public let status: ActivityEventStatus
  public let summary: String
  public let message: String?
  public let actionID: ActionID?
  public let diagnosticCode: String?
  public let recovery: RecoveryKind?
  public let durationMS: Int?
  public let attentionState: ActivityAttentionState
  public let context: ActivityEventContext
  public let metadata: [String: ActivityMetadataValue]
  public let traceID: String?
  public let spanID: String?

  public init(
    id: String = UUID().uuidString,
    occurredAt: Date = Date(),
    category: ActivityEventCategory,
    eventType: String,
    severity: ActivityEventSeverity,
    status: ActivityEventStatus,
    summary: String,
    message: String? = nil,
    actionID: ActionID? = nil,
    diagnosticCode: String? = nil,
    recovery: RecoveryKind? = nil,
    durationMS: Int? = nil,
    attentionState: ActivityAttentionState = .none,
    context: ActivityEventContext = ActivityEventContext(),
    metadata: [String: ActivityMetadataValue] = [:],
    traceID: String? = nil,
    spanID: String? = nil
  ) {
    self.id = id
    self.occurredAt = occurredAt
    self.category = category
    self.eventType = eventType
    self.severity = severity
    self.status = status
    self.summary = summary
    self.message = message
    self.actionID = actionID
    self.diagnosticCode = diagnosticCode
    self.recovery = recovery
    self.durationMS = durationMS
    self.attentionState = attentionState
    self.context = context
    self.metadata = metadata
    self.traceID = traceID
    self.spanID = spanID
  }
}

public struct ActivityEventRecord: Equatable, Sendable {
  public let draft: ActivityEventDraft

  public init(draft: ActivityEventDraft) {
    self.draft = draft
  }
}

public struct ActivityEventFilter: Equatable, Sendable {
  public let category: ActivityEventCategory?
  public let severity: ActivityEventSeverity?
  public let status: ActivityEventStatus?
  public let actionID: ActionID?
  public let paneID: PaneContentID?
  public let repoPath: String?
  public let hostAlias: String?
  public let since: Date?
  public let until: Date?

  public init(
    category: ActivityEventCategory? = nil,
    severity: ActivityEventSeverity? = nil,
    status: ActivityEventStatus? = nil,
    actionID: ActionID? = nil,
    paneID: PaneContentID? = nil,
    repoPath: String? = nil,
    hostAlias: String? = nil,
    since: Date? = nil,
    until: Date? = nil
  ) {
    self.category = category
    self.severity = severity
    self.status = status
    self.actionID = actionID
    self.paneID = paneID
    self.repoPath = repoPath
    self.hostAlias = hostAlias
    self.since = since
    self.until = until
  }
}

public struct ActivityRetentionPolicy: Equatable, Sendable {
  public let maxEvents: Int
  public let maxAgeDays: Int

  public static let `default` = ActivityRetentionPolicy(maxEvents: 10_000, maxAgeDays: 30)

  public init(maxEvents: Int, maxAgeDays: Int) {
    self.maxEvents = maxEvents
    self.maxAgeDays = maxAgeDays
  }
}

public struct ActivityRetentionResult: Equatable, Sendable {
  public let prunedByAge: Int
  public let prunedByCount: Int

  public init(prunedByAge: Int, prunedByCount: Int) {
    self.prunedByAge = prunedByAge
    self.prunedByCount = prunedByCount
  }
}
```

- [ ] **Step 4: Wire files into the project**

Add these files to the existing targets in `Ibudo.xcodeproj/project.pbxproj`:

```text
IbudoCore/Diagnostics/ActivityEventContracts.swift -> IbudoCore
IbudoTests/Core/ActivityEventContractTests.swift -> IbudoTests
```

- [ ] **Step 5: Run the core contract test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-core-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventContractTests
```

Expected: PASS.

---

### Task 2: Add Activity Schema Migration

**Files:**

- Modify: `IbudoStorage/InitialSchemaMigration.swift`
- Modify: `IbudoStorage/DatabaseBootstrapper.swift`
- Modify: `IbudoTests/TestSupport/TestFixtures.swift`
- Test: `IbudoTests/Storage/ActivityEventMigrationTests.swift`

- [ ] **Step 1: Write failing migration tests**

Create `IbudoTests/Storage/ActivityEventMigrationTests.swift`:

```swift
import GRDB
import XCTest

@testable import IbudoStorage

final class ActivityEventMigrationTests: XCTestCase {
  func testMigrationCreatesActivityEventColumnsAndIndexes() throws {
    let database = try Self.migratedDatabase()

    let columns = try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(activity_events)")
        .compactMap { row in row["name"] as String? }
    }

    XCTAssertTrue(columns.contains("occurred_at"))
    XCTAssertTrue(columns.contains("category"))
    XCTAssertTrue(columns.contains("event_type"))
    XCTAssertTrue(columns.contains("status"))
    XCTAssertTrue(columns.contains("attention_state"))
    XCTAssertTrue(columns.contains("repo_path"))
    XCTAssertTrue(columns.contains("trace_id"))

    let indexes = try database.queue.read { db in
      try String.fetchAll(
        db,
        sql: """
        SELECT name FROM sqlite_master
        WHERE type = 'index' AND tbl_name = 'activity_events'
        ORDER BY name
        """
      )
    }

    XCTAssertTrue(indexes.contains("idx_activity_events_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_category_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_action_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_pane_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_repo_occurred_at"))
  }

  func testMigrationPreservesLegacyRows() throws {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [.initialSchema, .commandUsageSchema]).migrate(database)

    try database.queue.write { db in
      try db.execute(
        sql: """
        INSERT INTO activity_events (id, domain, severity, message, payload, created_at)
        VALUES ('legacy-1', 'config', 'warning', 'Invalid config', '{"source":"config.toml"}', '2027-01-15T08:00:00.000Z')
        """
      )
    }

    _ = try MigrationRunner(migrations: [.initialSchema, .commandUsageSchema, .activityEventsSchema])
      .migrate(database)

    let row = try database.queue.read { db in
      try Row.fetchOne(db, sql: "SELECT * FROM activity_events WHERE id = 'legacy-1'")
    }

    XCTAssertEqual(row?["occurred_at"] as String?, "2027-01-15T08:00:00.000Z")
    XCTAssertEqual(row?["category"] as String?, "config")
    XCTAssertEqual(row?["severity"] as String?, "warning")
    XCTAssertEqual(row?["status"] as String?, "failed")
    XCTAssertEqual(row?["event_type"] as String?, "legacy.activity_event")
    XCTAssertEqual(row?["summary"] as String?, "Invalid config")
    XCTAssertEqual(row?["metadata"] as String?, "{\"source\":\"config.toml\"}")
  }

  private static func migratedDatabase() throws -> AppDatabase {
    try StorageTestFixture.migratedDatabase()
  }
}
```

- [ ] **Step 2: Run the red migration tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-migration-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventMigrationTests
```

Expected: FAIL because migration 003 does not exist and the activity table still has the placeholder schema.

- [ ] **Step 3: Add migration 003**

Modify `IbudoStorage/InitialSchemaMigration.swift` by adding `activityEventsSchema` to `DatabaseMigration`:

```swift
static let activityEventsSchema = DatabaseMigration(
  version: 3,
  identifier: "003_activity_events_schema",
  statements: [
    """
    ALTER TABLE activity_events RENAME TO activity_events_legacy
    """,
    """
    CREATE TABLE activity_events (
      id TEXT PRIMARY KEY,
      occurred_at TEXT NOT NULL,
      category TEXT NOT NULL,
      event_type TEXT NOT NULL,
      severity TEXT NOT NULL,
      status TEXT NOT NULL,
      summary TEXT NOT NULL,
      message TEXT,
      action_id TEXT,
      diagnostic_code TEXT,
      recovery TEXT,
      duration_ms INTEGER,
      attention_state TEXT NOT NULL,
      workspace_id TEXT,
      workspace_tab_id TEXT,
      pane_id TEXT,
      pane_index_at_creation INTEGER,
      pane_kind TEXT,
      pane_title TEXT,
      cwd TEXT,
      repo_path TEXT,
      host_alias TEXT,
      remote_context TEXT,
      scope_type TEXT,
      scope_id TEXT,
      metadata TEXT NOT NULL,
      trace_id TEXT,
      span_id TEXT
    )
    """,
    """
    INSERT INTO activity_events (
      id,
      occurred_at,
      category,
      event_type,
      severity,
      status,
      summary,
      message,
      action_id,
      diagnostic_code,
      recovery,
      duration_ms,
      attention_state,
      metadata
    )
    SELECT
      id,
      created_at,
      domain,
      'legacy.activity_event',
      severity,
      CASE
        WHEN severity IN ('warning', 'error', 'fatal') THEN 'failed'
        ELSE 'succeeded'
      END,
      message,
      NULL,
      NULL,
      NULL,
      NULL,
      NULL,
      'none',
      payload
    FROM activity_events_legacy
    """,
    "DROP TABLE activity_events_legacy",
    "CREATE INDEX idx_activity_events_occurred_at ON activity_events (occurred_at)",
    "CREATE INDEX idx_activity_events_category_occurred_at ON activity_events (category, occurred_at)",
    "CREATE INDEX idx_activity_events_action_occurred_at ON activity_events (action_id, occurred_at)",
    "CREATE INDEX idx_activity_events_pane_occurred_at ON activity_events (pane_id, occurred_at)",
    "CREATE INDEX idx_activity_events_repo_occurred_at ON activity_events (repo_path, occurred_at)"
  ]
)
```

- [ ] **Step 4: Include migration 003 in default bootstrapping**

Modify `IbudoStorage/DatabaseBootstrapper.swift` default initializer:

```swift
migrationRunner: MigrationRunner = MigrationRunner(
  migrations: [.initialSchema, .commandUsageSchema, .activityEventsSchema]
)
```

- [ ] **Step 5: Update the test fixture migration list**

Modify `IbudoTests/TestSupport/TestFixtures.swift`:

```swift
_ = try MigrationRunner(
  migrations: [.initialSchema, .commandUsageSchema, .activityEventsSchema]
).migrate(database)
```

- [ ] **Step 6: Run migration tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-migration-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventMigrationTests
```

Expected: PASS.

---

### Task 3: Add Redaction And Truncation

**Files:**

- Create: `IbudoStorage/Activity/ActivityEventRedactor.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Storage/ActivityEventRedactorTests.swift`

- [ ] **Step 1: Write failing redaction tests**

Create `IbudoTests/Storage/ActivityEventRedactorTests.swift`:

```swift
import IbudoCore
import XCTest

@testable import IbudoStorage

final class ActivityEventRedactorTests: XCTestCase {
  func testRedactsSecretLikeMetadataKeys() throws {
    let redactor = ActivityEventRedactor()
    let draft = ActivityEventDraft(
      category: .system,
      eventType: "test.event",
      severity: .error,
      status: .failed,
      summary: "Failed",
      metadata: [
        "token": .string("secret-token"),
        "api_key": .string("secret-key"),
        "path": .string("/Users/asyl/Documents/ibudo")
      ]
    )

    let sanitized = try redactor.sanitize(draft)

    XCTAssertEqual(sanitized.metadata["token"], .string("[redacted]"))
    XCTAssertEqual(sanitized.metadata["api_key"], .string("[redacted]"))
    XCTAssertEqual(sanitized.metadata["path"], .string("/Users/asyl/Documents/ibudo"))
  }

  func testRedactsAuthorizationSubstringsInMetadataStrings() throws {
    let redactor = ActivityEventRedactor()
    let draft = ActivityEventDraft(
      category: .github,
      eventType: "gh.command.failed",
      severity: .error,
      status: .failed,
      summary: "GitHub command failed",
      metadata: ["stderr": .string("Authorization: Bearer abc123 failed")]
    )

    let sanitized = try redactor.sanitize(draft)

    XCTAssertEqual(sanitized.metadata["stderr"], .string("Authorization: [redacted] failed"))
  }

  func testTruncatesSummaryMessageAndMetadataStrings() throws {
    let redactor = ActivityEventRedactor(
      limits: ActivityEventRedactionLimits(
        summaryCharacters: 10,
        messageCharacters: 12,
        metadataStringCharacters: 8,
        metadataJSONBytes: 1024
      )
    )
    let draft = ActivityEventDraft(
      category: .terminal,
      eventType: "terminal.surface.failed",
      severity: .error,
      status: .failed,
      summary: "123456789012345",
      message: "abcdefghijklmnop",
      metadata: ["detail": .string("abcdefghijklmnop")]
    )

    let sanitized = try redactor.sanitize(draft)

    XCTAssertEqual(sanitized.summary, "1234567890")
    XCTAssertEqual(sanitized.message, "abcdefghijkl")
    XCTAssertEqual(sanitized.metadata["detail"], .string("abcdefgh"))
  }
}
```

- [ ] **Step 2: Run the red redaction tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-redactor-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventRedactorTests
```

Expected: FAIL because `ActivityEventRedactor` does not exist.

- [ ] **Step 3: Implement redaction**

Create `IbudoStorage/Activity/ActivityEventRedactor.swift`:

```swift
import Foundation
import IbudoCore

public struct ActivityEventRedactionLimits: Equatable, Sendable {
  public let summaryCharacters: Int
  public let messageCharacters: Int
  public let metadataStringCharacters: Int
  public let metadataJSONBytes: Int

  public static let `default` = ActivityEventRedactionLimits(
    summaryCharacters: 200,
    messageCharacters: 2_000,
    metadataStringCharacters: 2_000,
    metadataJSONBytes: 16 * 1024
  )

  public init(
    summaryCharacters: Int,
    messageCharacters: Int,
    metadataStringCharacters: Int,
    metadataJSONBytes: Int
  ) {
    self.summaryCharacters = summaryCharacters
    self.messageCharacters = messageCharacters
    self.metadataStringCharacters = metadataStringCharacters
    self.metadataJSONBytes = metadataJSONBytes
  }
}

public struct ActivityEventRedactor: Sendable {
  private let limits: ActivityEventRedactionLimits

  public init(limits: ActivityEventRedactionLimits = .default) {
    self.limits = limits
  }

  public func sanitize(_ draft: ActivityEventDraft) throws -> ActivityEventDraft {
    ActivityEventDraft(
      id: draft.id,
      occurredAt: draft.occurredAt,
      category: draft.category,
      eventType: draft.eventType,
      severity: draft.severity,
      status: draft.status,
      summary: truncate(draft.summary, to: limits.summaryCharacters),
      message: draft.message.map { truncate($0, to: limits.messageCharacters) },
      actionID: draft.actionID,
      diagnosticCode: draft.diagnosticCode,
      recovery: draft.recovery,
      durationMS: draft.durationMS,
      attentionState: draft.attentionState,
      context: draft.context,
      metadata: sanitizedMetadata(draft.metadata),
      traceID: draft.traceID,
      spanID: draft.spanID
    )
  }

  private func sanitizedMetadata(
    _ metadata: [String: ActivityMetadataValue]
  ) -> [String: ActivityMetadataValue] {
    Dictionary(uniqueKeysWithValues: metadata.map { key, value in
      if isSecretLikeKey(key) {
        return (key, .string("[redacted]"))
      }

      switch value {
      case .string(let string):
        return (key, .string(truncate(redactAuthorization(in: string), to: limits.metadataStringCharacters)))
      case .number, .bool, .null:
        return (key, value)
      }
    })
  }

  private func isSecretLikeKey(_ key: String) -> Bool {
    let normalized = key.lowercased()
    return normalized.contains("token")
      || normalized.contains("secret")
      || normalized.contains("password")
      || normalized.contains("authorization")
      || normalized.contains("api_key")
      || normalized.contains("private_key")
      || normalized.contains("credential")
  }

  private func redactAuthorization(in value: String) -> String {
    value.replacingOccurrences(
      of: #"(?i)(Authorization:\s*)(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+"#,
      with: "$1[redacted]",
      options: .regularExpression
    )
  }

  private func truncate(_ value: String, to limit: Int) -> String {
    guard value.count > limit else {
      return value
    }

    return String(value.prefix(limit))
  }
}
```

- [ ] **Step 4: Wire files into the project**

Add:

```text
IbudoStorage/Activity/ActivityEventRedactor.swift -> IbudoStorage
IbudoTests/Storage/ActivityEventRedactorTests.swift -> IbudoTests
```

- [ ] **Step 5: Run redaction tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-redactor-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventRedactorTests
```

Expected: PASS.

---

### Task 4: Add Activity Event Store

**Files:**

- Create: `IbudoStorage/Activity/ActivityEventStore.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Storage/ActivityEventStoreTests.swift`

- [ ] **Step 1: Write failing store tests**

Create `IbudoTests/Storage/ActivityEventStoreTests.swift`:

```swift
import IbudoCore
import XCTest

@testable import IbudoStorage

final class ActivityEventStoreTests: XCTestCase {
  func testAppendPersistsActivityEvent() throws {
    let store = try Self.store()
    let draft = ActivityEventDraft(
      id: "event-1",
      occurredAt: Date(timeIntervalSince1970: 1_800_000_000),
      category: .config,
      eventType: "config.load.failed",
      severity: .error,
      status: .failed,
      summary: "Config failed",
      message: "Invalid TOML",
      diagnosticCode: "invalid_toml",
      recovery: .needsUserAction,
      metadata: ["source_path": .string("/Users/asyl/.config/ibudo/config.toml")]
    )

    let record = try store.append(draft)

    XCTAssertEqual(record.draft.id, "event-1")
    XCTAssertEqual(try store.count(filter: ActivityEventFilter()), 1)
    XCTAssertEqual(try store.recent(limit: 5).first?.draft.summary, "Config failed")
  }

  func testBatchAppendIsTransactional() throws {
    let store = try Self.store()

    _ = try store.append([
      ActivityEventDraft(id: "event-1", category: .git, eventType: "git.fetch.failed", severity: .error, status: .failed, summary: "Fetch failed"),
      ActivityEventDraft(id: "event-2", category: .ssh, eventType: "ssh.connect.failed", severity: .error, status: .failed, summary: "SSH failed")
    ])

    XCTAssertEqual(try store.count(filter: ActivityEventFilter()), 2)
  }

  func testRecentQueryReturnsNewestFirstAndFilters() throws {
    let store = try Self.store()

    _ = try store.append(ActivityEventDraft(
      id: "old",
      occurredAt: Date(timeIntervalSince1970: 10),
      category: .git,
      eventType: "git.fetch.failed",
      severity: .error,
      status: .failed,
      summary: "Old",
      actionID: "git.fetch",
      context: ActivityEventContext(repoPath: "/repo")
    ))
    _ = try store.append(ActivityEventDraft(
      id: "new",
      occurredAt: Date(timeIntervalSince1970: 20),
      category: .git,
      eventType: "git.push.succeeded",
      severity: .success,
      status: .succeeded,
      summary: "New",
      actionID: "git.push",
      context: ActivityEventContext(repoPath: "/repo")
    ))
    _ = try store.append(ActivityEventDraft(
      id: "other",
      occurredAt: Date(timeIntervalSince1970: 30),
      category: .ssh,
      eventType: "ssh.connect.failed",
      severity: .error,
      status: .failed,
      summary: "Other"
    ))

    XCTAssertEqual(try store.recent(limit: 2).map(\.draft.id), ["other", "new"])
    XCTAssertEqual(try store.recent(limit: 10, filter: ActivityEventFilter(category: .git)).map(\.draft.id), ["new", "old"])
    XCTAssertEqual(try store.recent(limit: 10, filter: ActivityEventFilter(status: .failed)).map(\.draft.id), ["other", "old"])
    XCTAssertEqual(try store.recent(limit: 10, filter: ActivityEventFilter(actionID: "git.push")).map(\.draft.id), ["new"])
    XCTAssertEqual(try store.recent(limit: 10, filter: ActivityEventFilter(repoPath: "/repo")).map(\.draft.id), ["new", "old"])
  }

  func testPruneRemovesOldAndExcessEvents() throws {
    let store = try Self.store()

    _ = try store.append(ActivityEventDraft(
      id: "too-old",
      occurredAt: Date(timeIntervalSince1970: 0),
      category: .system,
      eventType: "old",
      severity: .info,
      status: .succeeded,
      summary: "Too old"
    ))
    _ = try store.append(ActivityEventDraft(
      id: "keep-1",
      occurredAt: Date(timeIntervalSince1970: 100),
      category: .system,
      eventType: "keep",
      severity: .info,
      status: .succeeded,
      summary: "Keep 1"
    ))
    _ = try store.append(ActivityEventDraft(
      id: "keep-2",
      occurredAt: Date(timeIntervalSince1970: 200),
      category: .system,
      eventType: "keep",
      severity: .info,
      status: .succeeded,
      summary: "Keep 2"
    ))

    let result = try store.prune(
      now: Date(timeIntervalSince1970: 200),
      policy: ActivityRetentionPolicy(maxEvents: 1, maxAgeDays: 1)
    )

    XCTAssertEqual(result.prunedByAge, 1)
    XCTAssertEqual(result.prunedByCount, 1)
    XCTAssertEqual(try store.recent(limit: 10).map(\.draft.id), ["keep-2"])
  }

  private static func store() throws -> ActivityEventStore {
    ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
  }
}
```

- [ ] **Step 2: Run the red store tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-store-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventStoreTests
```

Expected: FAIL because `ActivityEventStore` does not exist.

- [ ] **Step 3: Implement store append/query/prune**

Create `IbudoStorage/Activity/ActivityEventStore.swift` with this public API:

```swift
import Foundation
import GRDB
import IbudoCore

public struct ActivityEventStore: Sendable {
  private let database: AppDatabase
  private let redactor: ActivityEventRedactor
  private let timestampFormatter: ISO8601DateFormatter

  public init(database: AppDatabase, redactor: ActivityEventRedactor = ActivityEventRedactor()) {
    self.database = database
    self.redactor = redactor
    timestampFormatter = ISO8601DateFormatter()
    timestampFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  }

  public func append(_ draft: ActivityEventDraft) throws -> ActivityEventRecord {
    let records = try append([draft])
    return records[0]
  }

  public func append(_ drafts: [ActivityEventDraft]) throws -> [ActivityEventRecord] {
    let sanitizedDrafts = try drafts.map { try redactor.sanitize($0) }
    try database.queue.write { db in
      for draft in sanitizedDrafts {
        try insert(draft, db: db)
      }
    }
    _ = try prune(now: Date(), policy: .default)
    return sanitizedDrafts.map(ActivityEventRecord.init(draft:))
  }

  public func recent(
    limit: Int,
    filter: ActivityEventFilter = ActivityEventFilter()
  ) throws -> [ActivityEventRecord] {
    guard limit > 0 else {
      return []
    }

    return try database.queue.read { db in
      let query = ActivityEventQuery(filter: filter, limit: limit)
      return try Row.fetchAll(db, sql: query.sql, arguments: query.arguments)
        .map(record(from:))
    }
  }

  public func count(filter: ActivityEventFilter = ActivityEventFilter()) throws -> Int {
    try database.queue.read { db in
      let query = ActivityEventQuery(filter: filter, limit: nil)
      return try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM activity_events" + query.whereSQL,
        arguments: query.arguments
      ) ?? 0
    }
  }

  public func prune(
    now: Date,
    policy: ActivityRetentionPolicy = .default
  ) throws -> ActivityRetentionResult {
    try database.queue.write { db in
      let cutoff = Calendar(identifier: .gregorian).date(
        byAdding: .day,
        value: -policy.maxAgeDays,
        to: now
      ) ?? now
      let cutoffText = timestampFormatter.string(from: cutoff)

      let prunedByAge = try db.changesCount {
        try db.execute(
          sql: "DELETE FROM activity_events WHERE occurred_at < ?",
          arguments: [cutoffText]
        )
      }

      let prunedByCount = try db.changesCount {
        try db.execute(
          sql: """
          DELETE FROM activity_events
          WHERE id IN (
            SELECT id FROM activity_events
            ORDER BY occurred_at DESC, id DESC
            LIMIT -1 OFFSET ?
          )
          """,
          arguments: [max(policy.maxEvents, 0)]
        )
      }

      return ActivityRetentionResult(prunedByAge: prunedByAge, prunedByCount: prunedByCount)
    }
  }
}
```

Implement private helpers in the same file:

```swift
private struct ActivityEventQuery {
  let whereSQL: String
  let sql: String
  let arguments: StatementArguments

  init(filter: ActivityEventFilter, limit: Int?) {
    var clauses: [String] = []
    var values: [DatabaseValueConvertible?] = []

    func add(_ clause: String, _ value: DatabaseValueConvertible?) {
      clauses.append(clause)
      values.append(value)
    }

    if let category = filter.category { add("category = ?", category.rawValue) }
    if let severity = filter.severity { add("severity = ?", severity.rawValue) }
    if let status = filter.status { add("status = ?", status.rawValue) }
    if let actionID = filter.actionID { add("action_id = ?", actionID.rawValue) }
    if let paneID = filter.paneID { add("pane_id = ?", paneID.rawValue) }
    if let repoPath = filter.repoPath { add("repo_path = ?", repoPath) }
    if let hostAlias = filter.hostAlias { add("host_alias = ?", hostAlias) }

    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let since = filter.since { add("occurred_at >= ?", formatter.string(from: since)) }
    if let until = filter.until { add("occurred_at <= ?", formatter.string(from: until)) }

    whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
    var query = "SELECT * FROM activity_events" + whereSQL + " ORDER BY occurred_at DESC, id DESC"
    if let limit {
      query += " LIMIT \(max(limit, 0))"
    }
    sql = query
    arguments = StatementArguments(values)
  }
}
```

The insert and row mapping helpers must cover every schema column listed in the spec. Use raw-value strings for enums and ID wrappers. Serialize metadata as deterministic JSON by sorting keys before encoding.

- [ ] **Step 4: Wire files into the project**

Add:

```text
IbudoStorage/Activity/ActivityEventStore.swift -> IbudoStorage
IbudoTests/Storage/ActivityEventStoreTests.swift -> IbudoTests
```

- [ ] **Step 5: Run store tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-store-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventStoreTests
```

Expected: PASS.

---

### Task 5: Add App-Level Activity Launch Recorder

**Files:**

- Create: `Ibudo/ActivityLaunchRecorder.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/ActivityLaunchRecorderTests.swift`

- [ ] **Step 1: Write failing recorder tests**

Create `IbudoTests/ActivityLaunchRecorderTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

@testable import Ibudo

final class ActivityLaunchRecorderTests: XCTestCase {
  func testConfigurationDiagnosticDraftUsesConfigCategory() {
    let diagnostic = ConfigurationDiagnostic(
      domain: .config,
      severity: .error,
      recovery: .needsUserAction,
      sourcePath: "/Users/asyl/.config/ibudo/config.toml",
      location: "line 1",
      summary: "Invalid TOML"
    )

    let draft = ActivityLaunchRecorder.draft(for: diagnostic, id: "event-1")

    XCTAssertEqual(draft.id, "event-1")
    XCTAssertEqual(draft.category, .config)
    XCTAssertEqual(draft.eventType, "config.diagnostic")
    XCTAssertEqual(draft.severity, .error)
    XCTAssertEqual(draft.status, .failed)
    XCTAssertEqual(draft.recovery, .needsUserAction)
    XCTAssertEqual(draft.metadata["source_path"], .string("/Users/asyl/.config/ibudo/config.toml"))
  }

  func testDispatchFailureDraftPreservesActionDiagnostic() {
    let failure = ActionDispatchFailure(
      message: "Unknown action: missing.action",
      diagnostic: ActionDispatchDiagnostic(
        actionID: "missing.action",
        domain: .system,
        severity: .error,
        recovery: .needsUserAction,
        message: "Unknown action: missing.action",
        diagnosticCode: "unknown_action"
      )
    )

    let draft = ActivityLaunchRecorder.draft(
      for: failure,
      context: ActionContextSnapshot(),
      id: "event-2"
    )

    XCTAssertEqual(draft.category, .system)
    XCTAssertEqual(draft.eventType, "command.dispatch.failed")
    XCTAssertEqual(draft.actionID?.rawValue, "missing.action")
    XCTAssertEqual(draft.diagnosticCode, "unknown_action")
    XCTAssertEqual(draft.status, .failed)
  }

  func testUnavailableDispatchDraftIsBlocked() {
    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "No focused terminal pane is available.",
      diagnosticCode: "no_focused_terminal",
      context: ActionContextSnapshot(),
      id: "event-3"
    )

    XCTAssertEqual(draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(draft.status, .blocked)
    XCTAssertEqual(draft.actionID?.rawValue, "terminal.clear")
  }
}
```

- [ ] **Step 2: Run the red recorder tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-recorder-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityLaunchRecorderTests
```

Expected: FAIL because `ActivityLaunchRecorder` does not exist.

- [ ] **Step 3: Implement recorder conversions**

Create `Ibudo/ActivityLaunchRecorder.swift`:

```swift
import Foundation
import IbudoCommands
import IbudoCore
import IbudoStorage

enum ActivityLaunchRecorder {
  static func draft(
    for diagnostic: ConfigurationDiagnostic,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: category(for: diagnostic.domain),
      eventType: "\(diagnostic.domain.rawValue).diagnostic",
      severity: severity(for: diagnostic.severity),
      status: status(for: diagnostic.severity),
      summary: diagnostic.summary,
      message: diagnostic.location,
      diagnosticCode: diagnostic.domain.rawValue,
      recovery: diagnostic.recovery,
      metadata: [
        "source_path": .string(diagnostic.sourcePath)
      ]
    )
  }

  static func draft(
    for failure: ActionDispatchFailure,
    context: ActionContextSnapshot,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: category(for: failure.diagnostic.domain),
      eventType: "command.dispatch.failed",
      severity: severity(for: failure.diagnostic.severity),
      status: .failed,
      summary: failure.message,
      message: failure.diagnostic.message,
      actionID: failure.diagnostic.actionID,
      diagnosticCode: failure.diagnostic.diagnosticCode,
      recovery: failure.diagnostic.recovery,
      context: activityContext(from: context)
    )
  }

  static func draft(
    forUnavailableActionID actionID: ActionID,
    reason: String,
    diagnosticCode: String,
    context: ActionContextSnapshot,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: .system,
      eventType: "command.dispatch.unavailable",
      severity: .warning,
      status: .blocked,
      summary: reason,
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      recovery: .needsUserAction,
      context: activityContext(from: context)
    )
  }

  static func draft(
    forConfirmationRequiredActionID actionID: ActionID,
    prompt: ActionConfirmationPrompt,
    context: ActionContextSnapshot,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: .system,
      eventType: "command.dispatch.requires_confirmation",
      severity: .warning,
      status: .blocked,
      summary: prompt.title,
      message: prompt.message,
      actionID: actionID,
      diagnosticCode: "requires_confirmation",
      recovery: .needsUserAction,
      context: activityContext(from: context)
    )
  }

  private static func activityContext(from context: ActionContextSnapshot) -> ActivityEventContext {
    ActivityEventContext(
      workspaceID: nil,
      workspaceTabID: context.workspaceTab?.id,
      paneID: context.focusedPane?.id,
      paneIndexAtCreation: context.focusedPane?.index,
      paneKind: context.focusedPane?.kind,
      paneTitle: context.focusedPane?.title,
      cwd: context.focusedPane?.localCWD ?? context.lastTerminalLikePane?.localCWD,
      repoPath: context.repo?.root,
      scopeType: context.focusedPane == nil ? .app : .pane,
      scopeID: context.focusedPane?.id.rawValue
    )
  }
}
```

- [ ] **Step 4: Wire files into the project**

Add:

```text
Ibudo/ActivityLaunchRecorder.swift -> Ibudo
IbudoTests/ActivityLaunchRecorderTests.swift -> IbudoTests
```

- [ ] **Step 5: Run recorder tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-recorder-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityLaunchRecorderTests
```

Expected: PASS.

---

### Task 6: Wire Existing Producers

**Files:**

- Modify: `Ibudo/StorageLaunchBootstrap.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
- Test: `IbudoTests/ConfigurationLaunchBootstrapTests.swift`

- [ ] **Step 1: Add activity recorder injection tests**

Extend `IbudoTests/CommandRoutingLaunchBootstrapTests.swift` with:

```swift
func testDispatchFailureRecordsActivityEvent() throws {
  let runtime = CommandRoutingLaunchBootstrap.runtime(
    configuration: nil,
    registry: try ActionRegistry.builtIns(shellActions: .unavailable)
  )
  var recordedDrafts: [ActivityEventDraft] = []

  CommandRoutingLaunchBootstrap.recordDispatchResult(
    .failed(ActionDispatchFailure(
      message: "Unknown action",
      diagnostic: ActionDispatchDiagnostic(
        actionID: "missing.action",
        domain: .system,
        severity: .error,
        recovery: .needsUserAction,
        message: "Unknown action",
        diagnosticCode: "unknown_action"
      )
    )),
    request: ActionRequest(id: "missing.action"),
    context: ActionContextSnapshot(),
    recorder: AppLifecycleRecorderSpy(),
    recordActivity: { recordedDrafts.append($0) }
  )

  XCTAssertEqual(recordedDrafts.count, 1)
  XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.failed")
  XCTAssertEqual(recordedDrafts[0].actionID?.rawValue, "missing.action")
}
```

Use the existing lifecycle recorder spy pattern in the test file. If no spy exists, add a private `AppLifecycleRecorderSpy` in the test file that conforms to `AppLifecycleRecording` and stores events.

- [ ] **Step 2: Run the red wiring test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-wiring-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: FAIL because dispatch result recording does not accept an activity recorder.

- [ ] **Step 3: Inject activity recording into command routing**

Modify `Ibudo/CommandRoutingLaunchBootstrap.swift`:

```swift
typealias CommandRoutingActivityRecorder = @Sendable (ActivityEventDraft) -> Void
```

Change `install(...)` to accept:

```swift
recordActivity: @escaping CommandRoutingActivityRecorder = { _ in }
```

When dispatching, pass context and recorder:

```swift
recordDispatchResult(
  result,
  request: request,
  context: context,
  recorder: recorder,
  recordActivity: recordActivity
)
```

Make `recordDispatchResult` internal so tests can call it, and shape it as:

```swift
static func recordDispatchResult(
  _ result: ActionDispatchResult,
  request: ActionRequest,
  context: ActionContextSnapshot,
  recorder: AppLifecycleRecording,
  recordActivity: CommandRoutingActivityRecorder
)
```

Inside each non-success branch, keep the existing lifecycle log and call `recordActivity(...)` with the matching `ActivityLaunchRecorder.draft(...)`.

- [ ] **Step 4: Retain the activity store in runtime**

Modify `Ibudo/RuntimeLaunchBootstrap.swift`:

```swift
final class IbudoRuntime {
  let activityEventStore: ActivityEventStore
}
```

Add an initializer parameter:

```swift
activityEventStore: ActivityEventStore
```

In `RuntimeLaunchBootstrap.runtime(...)`, add:

```swift
activityEventStore: ActivityEventStore
```

When command palette dispatches actions, record non-success results:

```swift
let result = commandRoutingRuntime.dispatcher.dispatch(request, context: context)
ActivityLaunchRecorder.record(result, request: request, context: context, store: activityEventStore)
return result
```

Add `ActivityLaunchRecorder.record(...)` overload that catches append errors and records an `AppLifecycleLogger.shared.warning` with sanitized error detail.

- [ ] **Step 5: Create the activity store at app launch**

Modify `Ibudo/IbudoApp.swift` after storage bootstrap:

```swift
let activityStore = ActivityEventStore(database: storage.database)
ActivityLaunchRecorder.recordStartup(
  configuration: configuration,
  storage: storage,
  store: activityStore,
  recorder: AppLifecycleLogger.shared
)
runtime = try RuntimeLaunchBootstrap.runtime(
  configuration: configuration,
  database: storage.database,
  activityEventStore: activityStore
)
```

- [ ] **Step 6: Add startup recording helper**

In `ActivityLaunchRecorder.swift`, add:

```swift
static func recordStartup(
  configuration: ConfigurationBootstrapResult?,
  storage: DatabaseBootstrapResult,
  store: ActivityEventStore,
  recorder: AppLifecycleRecording
) {
  for diagnostic in configuration?.diagnostics ?? [] {
    append(draft(for: diagnostic), store: store, recorder: recorder)
  }

  if case .recovered(let recoveryRecord) = storage.recoveryState {
    append(draft(for: recoveryRecord), store: store, recorder: recorder)
  }
}
```

Add:

```swift
static func draft(
  for recoveryRecord: DatabaseRecoveryRecord,
  id: String = UUID().uuidString,
  occurredAt: Date = Date()
) -> ActivityEventDraft
```

The recovery draft should use:

```text
category: storage
eventType: storage.database.recovered
severity: warning
status: recovered
summary: Database recovered
recovery: auto_recovered
metadata: original_path, moved_path, metadata_path, reason
```

- [ ] **Step 7: Run wiring tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-wiring-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/ActivityLaunchRecorderTests
```

Expected: PASS.

---

### Task 7: Boundary, Summary, And Verification

**Files:**

- Modify: `IbudoStorage/DatabaseSummaryStore.swift`
- Modify: `IbudoTests/Storage/DatabaseSummaryStoreTests.swift`
- Modify: `IbudoTests/Commands/CommandBoundaryTests.swift`
- Create after verification: `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-completion.md`
- Modify after verification: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Add summary and boundary assertions**

Extend `IbudoTests/Storage/DatabaseSummaryStoreTests.swift`:

```swift
func testSummaryReportsActivityEventsAfterMigration() throws {
  let database = try StorageTestFixture.migratedDatabase()
  let store = ActivityEventStore(database: database)
  _ = try store.append(ActivityEventDraft(
    id: "event-1",
    category: .system,
    eventType: "system.test",
    severity: .info,
    status: .succeeded,
    summary: "Test"
  ))

  let summary = try DatabaseSummaryStore(database: database).summary(
    databaseURL: URL(fileURLWithPath: "/tmp/ibudo.sqlite"),
    recoveryState: .opened
  )

  XCTAssertEqual(summary.rowCounts["activity_events"], 1)
  XCTAssertEqual(summary.schemaVersion, 3)
}
```

Extend `IbudoTests/Commands/CommandBoundaryTests.swift` or add a storage boundary test:

```swift
func testIbudoStorageDoesNotImportIbudoCommands() throws {
  let files = try Self.swiftFiles(in: "IbudoStorage")
  XCTAssertFalse(files.contains { $0.contains("import IbudoCommands") })
}
```

- [ ] **Step 2: Run focused storage/core/command tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventContractTests -only-testing:IbudoTests/ActivityEventMigrationTests -only-testing:IbudoTests/ActivityEventRedactorTests -only-testing:IbudoTests/ActivityEventStoreTests -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/DatabaseSummaryStoreTests -only-testing:IbudoTests/CommandBoundaryTests
```

Expected: PASS.

- [ ] **Step 3: Run the full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

If sandboxed XCTest is killed before connecting to the test bundle, rerun the same command with normal Xcode runtime/cache access using the approved `xcodebuild test` escalation path and record both outcomes in completion evidence.

- [ ] **Step 4: Run build verification**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 5: Run diff hygiene**

Run:

```bash
git diff --check
```

Expected: no output.

- [ ] **Step 6: Write completion evidence**

Create `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-completion.md`:

````markdown
# activity-diagnostics.01 Completion Evidence

Date: 2026-06-05

Implemented `activity-diagnostics.01: Activity Event Store`.

## Scope Completed

- Added typed activity event contracts in `IbudoCore`.
- Added migration `003_activity_events_schema`.
- Preserved legacy placeholder `activity_events` rows during migration.
- Added `ActivityEventStore` append, batch append, recent query, count, and prune APIs.
- Added redaction and truncation before persistence.
- Added activity recording for existing config/keymap diagnostics, storage recovery, and command dispatch failed/unavailable/confirmation-blocked results.
- Kept Activity Log UI, diagnostics export, runtime trace files, notifications, Git runtime, SSH runtime, and terminal runtime out of scope.

## Verification

Focused tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventContractTests -only-testing:IbudoTests/ActivityEventMigrationTests -only-testing:IbudoTests/ActivityEventRedactorTests -only-testing:IbudoTests/ActivityEventStoreTests -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/DatabaseSummaryStoreTests -only-testing:IbudoTests/CommandBoundaryTests
```

Full test suite passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Build passed:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Diff hygiene passed:

```sh
git diff --check
```
````

If a verification command needs an elevated rerun because sandboxed XCTest is killed before connecting to the test bundle, record the sandboxed failure and the elevated pass in the same section.

- [ ] **Step 7: Update task completion index**

Modify `docs/specs/2026-06-02-ibudo-task-completion.md` by adding an `activity-diagnostics.01` entry with:

```text
Task: activity-diagnostics.01
Status: complete
Evidence: docs/specs/2026-06-05-ibudo-activity-diagnostics-01-completion.md
```

Use the existing file format exactly.

---

## Final Verification Checklist

- [ ] `ActivityEventContracts.swift` compiles in `IbudoCore`.
- [ ] `IbudoStorage` does not import `IbudoCommands`.
- [ ] Migration 003 is part of the default `DatabaseBootstrapper`.
- [ ] Legacy activity rows migrate without loss.
- [ ] `ActivityEventStore.recent(...)` can list recent events and filter by category, status, action ID, pane ID, repo path, host alias, and time range.
- [ ] Redaction tests cover secret-like keys and bearer/basic authorization strings.
- [ ] Retention tests cover age and count pruning.
- [ ] App launch can record configuration diagnostics and storage recovery events.
- [ ] Command routing can record failed, unavailable, and confirmation-blocked dispatch results.
- [ ] No Activity Log UI, diagnostics export, runtime trace files, notifications, Git runtime, SSH runtime, or terminal runtime code was added.
- [ ] Focused tests pass.
- [ ] Full scheme tests pass.
- [ ] App build passes.
- [ ] `git diff --check` passes.

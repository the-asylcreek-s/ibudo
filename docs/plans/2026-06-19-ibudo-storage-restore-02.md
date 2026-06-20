# Ibudo Storage Restore 02 Implementation Plan

> **For implementers:** Execute this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Keep each task passing before moving to the next one.

**Goal:** Persist Ibudo's structural session state, prove it is inspectable and plannable, and keep app restart restore deferred to `.03`.

**Architecture:** `IbudoStorage` owns raw GRDB access and row transport for the existing `session_*` tables. The app target owns versioned payloads, projection, and restore planning because it already imports both `IbudoStorage` and `IbudoPaneRuntime`. Runtime assembly keeps the normal fresh-start behavior in `.02`; restored app-entrypoint application and fresh terminal/SSH restore remain `storage-restore.03`.

**Scope split:** `storage-restore.02` owns structural persistence plus restore planning evidence: saved tabs, panes, layout, focus, sidebar/window metadata, SQLite inspection, compacted restored indexes, and reset. `storage-restore.03` owns app-entrypoint restart restore and launching restored terminal/SSH panes as fresh processes from saved context. Do not move process launch, restored runtime rendering, app restart restore, shell replay, scrollback, or SSH reconnect into `.02`.

**Catalog boundary note:** The catalog evidence for `.02` is structural persistence, SQLite inspection, compacted restored indexes, and reset. The catalog's `panes-layout.04` unblocker note is stale relative to the completion tracker; this plan routes through completed `panes-layout.04` work instead of unblocking it.

**Downstream note:** Treat the catalog's `storage-restore.04` unblocker as the future composer crash-recovery path. This task should preserve structural state needed by that work, but it must not restore normal composer drafts after app restart.

**Tech Stack:** Swift 6, GRDB, Swift Testing, XCTest, XcodeGen, IbudoStorage, IbudoPaneRuntime, IbudoDiagnostics, AppKit/SwiftUI runtime bootstrap.

**Important:** Do not commit unless explicitly requested. Run every direct `swift`, `xcodebuild`, `xcodegen`, and `just` command that wraps them with elevated permissions per `AGENTS.md`.

---

## File Structure

- Create `IbudoStorage/Session/SessionRecords.swift`
  - Storage-facing row models that depend only on `Foundation`.
- Create `IbudoStorage/Session/SessionStore.swift`
  - GRDB reads/writes for `session_windows`, `session_workspace_tabs`, `session_pane_tabs`, `session_layout_snapshots`, and reset.
- Create `Ibudo/SessionPayloads.swift`
  - App-facing versioned payload mirrors for session rows. Store enum-like values as raw strings and convert to `PaneKind`, `PanelModeID`, and runtime records at the app boundary.
- Create `Ibudo/SessionRestorePlan.swift`
  - App-facing restore plan, warnings, and restored structural records using `IbudoPaneRuntime` types.
- Create `Ibudo/SessionRestorePlanner.swift`
  - Decode `SessionStore` rows, validate/prune layout and pane records, compact display indexes, and build fallback defaults.
- Create `Ibudo/SessionSnapshotProjection.swift`
  - Project `WorkspaceTabStore` and best-effort window metadata into storage rows.
- Create `Ibudo/SessionPersistenceCoordinator.swift`
  - Coalesce/debounce writes, persist successful durable actions and terminal-exit structural mutations, skip writes during restore, record traces/activity for meaningful failures, and expose `flush()`.
- Create `Ibudo/AppSessionRestoreBootstrap.swift`
  - Read stored rows, apply `session.restore_on_startup`, and return the startup restore plan before runtime assembly.
- Modify `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  - Add a restored-tabs initializer that preserves stable IDs and resets index allocators above restored IDs.
- Modify `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  - Add a narrow `WorkspaceTabIDGenerator` advancement API for deterministic restored-ID tests.
- Modify `Ibudo/CommandRoutingLaunchBootstrap.swift`
  - Keep a narrow descriptor lookup on `CommandRoutingRuntime` so persistence can observe successful action results without exposing dispatch internals.
- Modify `IbudoCommands/BuiltInActions.swift`
  - Add a registry-supplied handler family for the confirmation-gated `diagnostics.reset_session_restore` action without redefining existing `.mutatesSession` semantics.
- Modify `Ibudo/RuntimeLaunchBootstrap.swift`
  - Expose the persistence coordinator on `IbudoRuntime` and keep startup restore application disabled in `.02`.
- Modify `Ibudo/TerminalExitRouter.swift`
  - Emit durable store-mutation notifications for terminal-exit policies that close tabs, close panes, or replace exited terminals.
- Modify `Ibudo/TerminalMetadataCoordinator.swift`
  - Add a callback for accepted cwd/title/shell-integration metadata that should trigger debounced session persistence.
- Modify `IbudoTests/TerminalMetadataCoordinatorTests.swift`
  - Assert accepted terminal metadata paths invoke the session metadata callback.
- Modify `Ibudo/IbudoApp.swift`
  - Build the restore plan after storage bootstrap and before runtime assembly; wire the persistence coordinator after projection exists.
- Modify `IbudoAppShell/Lifecycle/AppDelegate.swift`
  - Add an app-termination callback so `IbudoApp` can flush pending session writes before quit.
- Modify `Ibudo/IbudoAppDispatchSupport.swift`
  - Add session persistence observers for successful durable-session action results and direct workspace-tab store mutations.
- Create `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
  - Component tests that exercise app dispatch-support wrappers through the composed observer.
- Create `SwiftPMTests/IbudoStorageSwiftPMTests/SessionStoreSwiftPMTests.swift`
  - Pure storage tests for write/read/reset and row inspection.
- Create `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Restore.swift`
  - Pure pane-runtime tests for restored store construction.
- Create `IbudoTests/SessionRestorePlannerTests.swift`
  - Component tests for decode, prune, compact indexes, fallback, and terminal context restore semantics.
- Create `IbudoTests/SessionSnapshotProjectionTests.swift`
  - Component tests for payload projection, layout-derived pane order, window metadata, and sanitized terminal environment persistence.
- Create `IbudoTests/SessionPersistenceCoordinatorTests.swift`
  - Component tests for write suppression, successful action writes, direct store-mutation writes, non-success skips, metadata debounce, and reset.
- Modify `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
  - Assert terminal-exit close/replace policies publish durable structural mutations without persisting process-exit diagnostics.
- Create `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
  - Component tests proving startup write suppression preserves saved rows while runtime still uses the fresh default store in `.02`.
- Create `IbudoTests/IbudoAppSessionRestoreTests.swift`
  - Component tests for app startup restore planning, runtime assembly, and restore diagnostics.
- Create `IbudoTests/TestSupport/SessionRestoreFixture.swift`
  - Component-test fixtures for valid and corrupted session row snapshots.
- Modify `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
  - Assert reset action descriptor requirements and that existing command side-effect semantics are not redefined.
- Modify `project.yml`
  - Add new component/integration tests and support fixtures to the correct Xcode test targets, and exclude component-only files from `IbudoUnitTests`.
- Create after verification `docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md`
  - Completion evidence for commands, SQLite/API inspection, debug app build, and exclusions.
- Modify after verification `docs/specs/2026-06-02-ibudo-task-completion.md`
  - Mark `storage-restore.02` complete only after verification evidence exists.

`Package.swift` does not need target edits because existing SwiftPM targets include whole source directories. `project.yml` does need edits: `IbudoComponentTests` and `IbudoIntegrationTests` enumerate test files explicitly, while `IbudoUnitTests` includes most of `IbudoTests` unless excluded. Every new `IbudoTests/...` component-test file in this plan must be added to `IbudoComponentTests` or `IbudoIntegrationTests` as appropriate, and component-only files must be excluded from `IbudoUnitTests`, before running focused Xcode tests. `SessionRestoreFixture.swift` is component-only in this plan; if a later integration test uses it, add it to `IbudoIntegrationTests` in that same task. Run `just generate` after each `project.yml` update.

---

## Project Target Membership Rule

For each new component-test file created under `IbudoTests`, update `project.yml` in the same task:

- Add the file to `targets.IbudoComponentTests.sources`.
- Add the file to `targets.IbudoUnitTests.sources[0].excludes` when it imports app-only component code or `IBUDO_COMPONENT_TESTS` support.
- Add `IbudoTests/TestSupport/SessionRestoreFixture.swift` to `IbudoComponentTests`; exclude it from `IbudoUnitTests`; do not add it to `IbudoIntegrationTests` unless an integration test starts importing it.
- Run `just generate` before the first focused Xcode test that depends on the new file.

For each new integration-test file created under `IbudoTests`, add it to `targets.IbudoIntegrationTests.sources` and to `targets.IbudoUnitTests.sources[0].excludes` in the same task, then run `just generate` before the focused integration test. This plan does not add a new `IbudoDebug` child-app acceptance test in `.02`.

Each task that creates or moves Xcode test files must include its `project.yml` update before the first `just focused-test` command in that task. Treat a focused test that cannot find the new test class as a target-membership failure, not as evidence that the code is correct.

Do not rely on `just focused-test` to discover files that are missing from the generated project.

Component tests compile `Ibudo/` sources directly through `IbudoComponentTests`; they do not import an `Ibudo` app module. New component tests must not use `@testable import Ibudo`. Import the library targets they need, such as `IbudoCore`, `IbudoStorage`, `IbudoPaneRuntime`, `IbudoTerminalRuntime`, `IbudoDiagnostics`, and `IbudoAppShell`.

Shared restore support compiled into both `IbudoComponentTests` and `IbudoIntegrationTests` must not unconditionally import the app module. Component tests see `Ibudo/` sources directly under `IBUDO_COMPONENT_TESTS`; integration tests depend on `IbudoDebug`. Use conditional imports such as `#if !IBUDO_COMPONENT_TESTS` / `@testable import IbudoDebug` / `#endif` only where app-internal types are needed by the integration target.

---

### Task 1: Add SessionStore Row Models And Storage Tests

**Files:**

- Create: `IbudoStorage/Session/SessionRecords.swift`
- Create: `IbudoStorage/Session/SessionStore.swift`
- Create: `SwiftPMTests/IbudoStorageSwiftPMTests/SessionStoreSwiftPMTests.swift`

- [ ] **Step 1: Write failing storage tests**

Create `SwiftPMTests/IbudoStorageSwiftPMTests/SessionStoreSwiftPMTests.swift` with these tests:

```swift
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SessionStore")
struct SessionStoreSwiftPMTests {
  @Test
  func replaceCurrentSessionWritesInspectableRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let snapshot = SessionRowSnapshot.fixture()
    let transactionTime = Date(timeIntervalSince1970: 42)

    try store.replaceCurrentSession(snapshot, updatedAt: transactionTime)
    let stored = try store.currentSessionRows()

    #expect(stored.windows.count == 1)
    #expect(stored.workspaceTabs.map(\.id) == ["tab-a", "tab-b"])
    #expect(stored.paneTabs.map(\.id) == ["pane-a", "pane-b"])
    #expect(stored.layoutSnapshots.map(\.workspaceTabID) == ["tab-a", "tab-b"])
    #expect(stored.layoutSnapshots.first?.layoutVersion == 1)
    #expect(stored.updatedAt == transactionTime)
    #expect(stored.windows.allSatisfy { $0.updatedAt == transactionTime })
    #expect(stored.workspaceTabs.allSatisfy { $0.updatedAt == transactionTime })
    #expect(stored.paneTabs.allSatisfy { $0.updatedAt == transactionTime })
    #expect(stored.layoutSnapshots.allSatisfy { $0.updatedAt == transactionTime })
  }

  @Test
  func replaceCurrentSessionReplacesRowsInOneSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    try store.replaceCurrentSession(.fixture(), updatedAt: Date(timeIntervalSince1970: 1))

    var replacement = SessionRowSnapshot.fixture(updatedAt: Date(timeIntervalSince1970: 2))
    replacement.workspaceTabs.removeLast()
    replacement.paneTabs.removeLast()
    replacement.layoutSnapshots.removeLast()

    try store.replaceCurrentSession(replacement, updatedAt: replacement.updatedAt)
    let stored = try store.currentSessionRows()

    #expect(stored.workspaceTabs.map(\.id) == ["tab-a"])
    #expect(stored.paneTabs.map(\.id) == ["pane-a"])
    #expect(stored.layoutSnapshots.map(\.workspaceTabID) == ["tab-a"])
  }

  @Test
  func databaseSummaryReportsSessionRowCounts() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let result = try bootstrapper.bootstrap()
    let store = SessionStore(database: result.database)
    let snapshot = SessionRowSnapshot.fixture()

    try store.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
    let summary = try DatabaseSummaryStore(database: result.database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    #expect(summary.rowCounts["session_windows"] == 1)
    #expect(summary.rowCounts["session_workspace_tabs"] == 2)
    #expect(summary.rowCounts["session_pane_tabs"] == 2)
    #expect(summary.rowCounts["session_layout_snapshots"] == 2)
  }

  @Test
  func replaceCurrentSessionRollsBackWhenReplacementViolatesConstraints() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let original = SessionRowSnapshot.fixture(updatedAt: Date(timeIntervalSince1970: 1))
    try store.replaceCurrentSession(original, updatedAt: original.updatedAt)

    var invalid = SessionRowSnapshot.fixture(updatedAt: Date(timeIntervalSince1970: 2))
    invalid.workspaceTabs = [
      invalid.workspaceTabs[0],
      invalid.workspaceTabs[0],
    ]

    #expect(throws: Error.self) {
      try store.replaceCurrentSession(invalid, updatedAt: invalid.updatedAt)
    }

    #expect(try store.currentSessionRows().workspaceTabs.map(\.id) == ["tab-a", "tab-b"])
  }

  @Test
  func resetSessionRestoreClearsOnlySessionTables() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let bootstrapResult = try bootstrapper.bootstrap()
    let database = bootstrapResult.database
    let store = SessionStore(database: database)
    try seedAllKnownNonSessionTables(database)
    try store.replaceCurrentSession(.fixture(), updatedAt: Date(timeIntervalSince1970: 1))
    let summaryBeforeReset = try DatabaseSummaryStore(database: database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    try store.resetSessionRestore()
    let stored = try store.currentSessionRows()
    let summaryAfterReset = try DatabaseSummaryStore(database: database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    #expect(stored.windows.isEmpty)
    #expect(stored.workspaceTabs.isEmpty)
    #expect(stored.paneTabs.isEmpty)
    #expect(stored.layoutSnapshots.isEmpty)
    for tableName in DatabaseSummaryStore.defaultKnownTables
      where !tableName.hasPrefix("session_")
    {
      #expect(summaryAfterReset.rowCounts[tableName] == summaryBeforeReset.rowCounts[tableName])
    }
  }

  @Test
  func currentSessionRowsToleratesMalformedTimestampsForRestoreRecovery() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let snapshot = SessionRowSnapshot.fixture()
    try store.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE session_workspace_tabs SET updated_at = ? WHERE id = ?",
        arguments: ["not-a-date", "tab-a"]
      )
    }

    let stored = try store.currentSessionRows()

    #expect(stored.workspaceTabs.first { $0.id == "tab-a" }?.updatedAt == Date(timeIntervalSince1970: 0))
  }

  private func seedAllKnownNonSessionTables(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO storage_recovery_events (
            id, original_path, moved_path, reason, metadata_path, created_at
          ) VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: ["recovery-1", "/old.sqlite", "/new.sqlite", "test", "/meta.json", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO snippets (id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["snippet-1", "Snippet", "Body", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO activity_events (
            id, occurred_at, category, event_type, severity, status, summary,
            metadata, attention_state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "event-1", "2026-01-01T00:00:00Z", "system", "system.test", "info",
          "succeeded", "Preserved", "{}", "none",
        ]
      )
      try db.execute(
        sql: "INSERT INTO notification_records (id, kind, payload, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["notification-1", "test", "{}", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES (?, ?, ?)",
        arguments: ["diagnostics.copy_action_context", 1, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO recent_locations (id, kind, path, payload, last_used_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["recent-1", "directory", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO git_repo_cache (repo_root, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO github_cache (cache_key, payload, expires_at, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["gh-1", "{}", "2026-01-02T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO file_tree_index (id, root_path, payload, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["tree-1", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO search_records (id, scope, payload, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["search-1", "repo", "{}", "2026-01-01T00:00:00Z"]
      )
    }
  }
}

extension SessionRowSnapshot {
  static func fixture(updatedAt: Date = Date(timeIntervalSince1970: 1)) -> SessionRowSnapshot {
    SessionRowSnapshot(
      windows: [
        SessionWindowRow(
          id: "main-window",
          payload: #"{"version":1,"selectedWorkspaceTabID":"tab-a"}"#,
          updatedAt: updatedAt
        )
      ],
      workspaceTabs: [
        SessionWorkspaceTabRow(
          id: "tab-a",
          windowID: "main-window",
          position: 0,
          payload: #"{"version":1,"workspaceTabID":"tab-a"}"#,
          updatedAt: updatedAt
        ),
        SessionWorkspaceTabRow(
          id: "tab-b",
          windowID: "main-window",
          position: 1,
          payload: #"{"version":1,"workspaceTabID":"tab-b"}"#,
          updatedAt: updatedAt
        ),
      ],
      paneTabs: [
        SessionPaneTabRow(
          id: "pane-a",
          workspaceTabID: "tab-a",
          position: 0,
          kind: "terminal",
          payload: #"{"version":1,"paneContentID":"pane-a"}"#,
          updatedAt: updatedAt
        ),
        SessionPaneTabRow(
          id: "pane-b",
          workspaceTabID: "tab-b",
          position: 0,
          kind: "terminal",
          payload: #"{"version":1,"paneContentID":"pane-b"}"#,
          updatedAt: updatedAt
        ),
      ],
      layoutSnapshots: [
        SessionLayoutSnapshotRow(
          workspaceTabID: "tab-a",
          layoutVersion: 1,
          payload: #"{"version":1,"workspaceTabID":"tab-a","layoutState":{"version":1}}"#,
          updatedAt: updatedAt
        ),
        SessionLayoutSnapshotRow(
          workspaceTabID: "tab-b",
          layoutVersion: 1,
          payload: #"{"version":1,"workspaceTabID":"tab-b","layoutState":{"version":1}}"#,
          updatedAt: updatedAt
        ),
      ],
      updatedAt: updatedAt
    )
  }
}
```

These storage fixtures intentionally treat payload JSON as opaque row data. Do not decode `WorkspaceTabLayoutState` in `IbudoStorageSwiftPMTests`; that evidence belongs in the app/component projection and planner tests because `IbudoStorage` must not depend on `IbudoPaneRuntime`.

- [ ] **Step 2: Run the failing storage tests**

Run:

```bash
# Run with elevated permissions per AGENTS.md.
swift test --filter IbudoStorageSwiftPMTests.SessionStoreSwiftPMTests
```

Expected: fails to compile because `SessionStore`, `SessionRowSnapshot`, and row types do not exist.

- [ ] **Step 3: Add storage row models**

Create `IbudoStorage/Session/SessionRecords.swift`:

```swift
import Foundation

public struct SessionWindowRow: Equatable, Sendable {
  public var id: String
  public var payload: String
  public var updatedAt: Date

  public init(id: String, payload: String, updatedAt: Date) {
    self.id = id
    self.payload = payload
    self.updatedAt = updatedAt
  }
}

public struct SessionWorkspaceTabRow: Equatable, Sendable {
  public var id: String
  public var windowID: String
  public var position: Int
  public var payload: String
  public var updatedAt: Date

  public init(id: String, windowID: String, position: Int, payload: String, updatedAt: Date) {
    self.id = id
    self.windowID = windowID
    self.position = position
    self.payload = payload
    self.updatedAt = updatedAt
  }
}

public struct SessionPaneTabRow: Equatable, Sendable {
  public var id: String
  public var workspaceTabID: String
  public var position: Int
  public var kind: String
  public var payload: String
  public var updatedAt: Date

  public init(
    id: String,
    workspaceTabID: String,
    position: Int,
    kind: String,
    payload: String,
    updatedAt: Date
  ) {
    self.id = id
    self.workspaceTabID = workspaceTabID
    self.position = position
    self.kind = kind
    self.payload = payload
    self.updatedAt = updatedAt
  }
}

public struct SessionLayoutSnapshotRow: Equatable, Sendable {
  public var workspaceTabID: String
  public var layoutVersion: Int
  public var payload: String
  public var updatedAt: Date

  public init(workspaceTabID: String, layoutVersion: Int, payload: String, updatedAt: Date) {
    self.workspaceTabID = workspaceTabID
    self.layoutVersion = layoutVersion
    self.payload = payload
    self.updatedAt = updatedAt
  }
}

public struct SessionRowSnapshot: Equatable, Sendable {
  public var windows: [SessionWindowRow]
  public var workspaceTabs: [SessionWorkspaceTabRow]
  public var paneTabs: [SessionPaneTabRow]
  public var layoutSnapshots: [SessionLayoutSnapshotRow]
  public var updatedAt: Date

  public init(
    windows: [SessionWindowRow],
    workspaceTabs: [SessionWorkspaceTabRow],
    paneTabs: [SessionPaneTabRow],
    layoutSnapshots: [SessionLayoutSnapshotRow],
    updatedAt: Date
  ) {
    self.windows = windows
    self.workspaceTabs = workspaceTabs
    self.paneTabs = paneTabs
    self.layoutSnapshots = layoutSnapshots
    self.updatedAt = updatedAt
  }

  public func withUpdatedAt(_ updatedAt: Date) -> SessionRowSnapshot {
    SessionRowSnapshot(
      windows: windows.map { SessionWindowRow(id: $0.id, payload: $0.payload, updatedAt: updatedAt) },
      workspaceTabs: workspaceTabs.map {
        SessionWorkspaceTabRow(
          id: $0.id,
          windowID: $0.windowID,
          position: $0.position,
          payload: $0.payload,
          updatedAt: updatedAt
        )
      },
      paneTabs: paneTabs.map {
        SessionPaneTabRow(
          id: $0.id,
          workspaceTabID: $0.workspaceTabID,
          position: $0.position,
          kind: $0.kind,
          payload: $0.payload,
          updatedAt: updatedAt
        )
      },
      layoutSnapshots: layoutSnapshots.map {
        SessionLayoutSnapshotRow(
          workspaceTabID: $0.workspaceTabID,
          layoutVersion: $0.layoutVersion,
          payload: $0.payload,
          updatedAt: updatedAt
        )
      },
      updatedAt: updatedAt
    )
  }
}
```

- [ ] **Step 4: Add SessionStore**

Create `IbudoStorage/Session/SessionStore.swift`:

```swift
import Foundation
import GRDB

public struct SessionStore: Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func replaceCurrentSession(
    _ snapshot: SessionRowSnapshot,
    updatedAt: Date = Date()
  ) throws {
    try database.queue.write { db in
      try clearSessionTables(in: db)
      let normalizedSnapshot = snapshot.withUpdatedAt(updatedAt)
      for window in normalizedSnapshot.windows {
        try insert(window, into: db)
      }
      for tab in normalizedSnapshot.workspaceTabs {
        try insert(tab, into: db)
      }
      for pane in normalizedSnapshot.paneTabs {
        try insert(pane, into: db)
      }
      for layout in normalizedSnapshot.layoutSnapshots {
        try insert(layout, into: db)
      }
    }
  }

  public func currentSessionRows() throws -> SessionRowSnapshot {
    try database.queue.read { db in
      let windows = try Row.fetchAll(
        db,
        sql: "SELECT id, payload, updated_at FROM session_windows ORDER BY id ASC"
      ).map(Self.windowRow)
      let tabs = try Row.fetchAll(
        db,
        sql: """
          SELECT id, window_id, position, payload, updated_at
          FROM session_workspace_tabs
          ORDER BY window_id ASC, position ASC, id ASC
          """
      ).map(Self.workspaceTabRow)
      let panes = try Row.fetchAll(
        db,
        sql: """
          SELECT id, workspace_tab_id, position, kind, payload, updated_at
          FROM session_pane_tabs
          ORDER BY workspace_tab_id ASC, position ASC, id ASC
          """
      ).map(Self.paneTabRow)
      let layouts = try Row.fetchAll(
        db,
        sql: """
          SELECT workspace_tab_id, layout_version, payload, updated_at
          FROM session_layout_snapshots
          ORDER BY workspace_tab_id ASC
          """
      ).map(Self.layoutSnapshotRow)
      return SessionRowSnapshot(
        windows: windows,
        workspaceTabs: tabs,
        paneTabs: panes,
        layoutSnapshots: layouts,
        updatedAt: Self.snapshotUpdatedAt(
          windows: windows,
          tabs: tabs,
          panes: panes,
          layouts: layouts
        )
      )
    }
  }

  private static func snapshotUpdatedAt(
    windows: [SessionWindowRow],
    tabs: [SessionWorkspaceTabRow],
    panes: [SessionPaneTabRow],
    layouts: [SessionLayoutSnapshotRow]
  ) -> Date {
    (
      windows.map(\.updatedAt)
        + tabs.map(\.updatedAt)
        + panes.map(\.updatedAt)
        + layouts.map(\.updatedAt)
    ).max() ?? Date(timeIntervalSince1970: 0)
  }

  public func resetSessionRestore() throws {
    try database.queue.write { db in
      try clearSessionTables(in: db)
    }
  }

  private func clearSessionTables(in db: Database) throws {
    try db.execute(sql: "DELETE FROM session_layout_snapshots")
    try db.execute(sql: "DELETE FROM session_pane_tabs")
    try db.execute(sql: "DELETE FROM session_workspace_tabs")
    try db.execute(sql: "DELETE FROM session_windows")
  }

  private func insert(_ row: SessionWindowRow, into db: Database) throws {
    try db.execute(
      sql: "INSERT INTO session_windows (id, payload, updated_at) VALUES (?, ?, ?)",
      arguments: [row.id, row.payload, Self.string(from: row.updatedAt)]
    )
  }

  private func insert(_ row: SessionWorkspaceTabRow, into db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO session_workspace_tabs (id, window_id, position, payload, updated_at)
        VALUES (?, ?, ?, ?, ?)
        """,
      arguments: [row.id, row.windowID, row.position, row.payload, Self.string(from: row.updatedAt)]
    )
  }

  private func insert(_ row: SessionPaneTabRow, into db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
        """,
      arguments: [
        row.id, row.workspaceTabID, row.position, row.kind, row.payload,
        Self.string(from: row.updatedAt),
      ]
    )
  }

  private func insert(_ row: SessionLayoutSnapshotRow, into db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO session_layout_snapshots (
          workspace_tab_id,
          layout_version,
          payload,
          updated_at
        )
        VALUES (?, ?, ?, ?)
        """,
      arguments: [row.workspaceTabID, row.layoutVersion, row.payload, Self.string(from: row.updatedAt)]
    )
  }

  private static func windowRow(_ row: Row) throws -> SessionWindowRow {
    try SessionWindowRow(
      id: row["id"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func workspaceTabRow(_ row: Row) throws -> SessionWorkspaceTabRow {
    try SessionWorkspaceTabRow(
      id: row["id"],
      windowID: row["window_id"],
      position: row["position"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func paneTabRow(_ row: Row) throws -> SessionPaneTabRow {
    try SessionPaneTabRow(
      id: row["id"],
      workspaceTabID: row["workspace_tab_id"],
      position: row["position"],
      kind: row["kind"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func layoutSnapshotRow(_ row: Row) throws -> SessionLayoutSnapshotRow {
    try SessionLayoutSnapshotRow(
      workspaceTabID: row["workspace_tab_id"],
      layoutVersion: row["layout_version"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func string(from date: Date) -> String {
    timestampFormatter().string(from: date)
  }

  private static func date(from raw: String) throws -> Date {
    timestampFormatter().date(from: raw) ?? Date(timeIntervalSince1970: 0)
  }

  private static func timestampFormatter() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }
}
```

- [ ] **Step 5: Run storage tests**

Run:

```bash
# Run with elevated permissions per AGENTS.md.
swift test --filter IbudoStorageSwiftPMTests.SessionStoreSwiftPMTests
```

Expected: pass.

---

### Task 2: Add App-Level Restore Plan Payloads And Planner Tests

**Files:**

- Create: `Ibudo/SessionPayloads.swift`
- Create: `Ibudo/SessionRestorePlan.swift`
- Create: `Ibudo/SessionRestorePlanner.swift`
- Create: `IbudoTests/SessionRestorePlannerTests.swift`
- Create: `IbudoTests/TestSupport/SessionRestoreFixture.swift`
- Modify: `project.yml`

- [ ] **Step 1: Write failing restore planner tests**

Create `IbudoTests/SessionRestorePlannerTests.swift`:

```swift
import CoreGraphics
import XCTest
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

@MainActor
final class SessionRestorePlannerTests: XCTestCase {
  func testPlannerRestoresValidSessionAndCompactsDisplayIndexes() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.validTwoTabRows(
      tabPositions: [10, 20],
      panePositions: [7, 9],
      reportedCWD: "/repo/app"
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertEqual(plan.tabs.map(\.displayIndex), [1, 2])
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.displayIndex), [1, 2])
    XCTAssertEqual(plan.tabs[0].paneContents[0].terminalContext?.requestedCWD, "/repo/app")
    XCTAssertNil(plan.tabs[0].paneContents[0].terminalContext?.reportedCWD)
  }

  func testPlannerDropsInvalidPaneAndRecoversLayout() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.rowsWithMissingPaneRecord()

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.tabs.count, 1)
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["pane-a"])
    XCTAssertFalse(plan.warnings.isEmpty)
    XCTAssertEqual(
      plan.tabs[0].layoutState.validationResult(contentIDs: Set(plan.tabs[0].paneContents.map(\.id))),
      .valid
    )
  }

  func testPlannerReturnsDefaultWhenRestoreDisabledWithoutDeletingRows() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.validTwoTabRows()

    let plan = try planner.plan(from: rows, restoreOnStartup: .empty)

    XCTAssertEqual(plan.mode, .disabled)
    XCTAssertFalse(plan.containsRestorableStructure)
    XCTAssertNil(plan.selectedTabID)
    XCTAssertTrue(plan.tabs.isEmpty)
  }
}
```

Create `IbudoTests/TestSupport/SessionRestoreFixture.swift` with throwing shared helpers that encode `WorkspaceTabLayoutState` using `JSONEncoder`. Keep these helpers usable by planner, runtime, coordinator, and app-startup restore tests.

Extend `SessionRestorePlannerTests` with explicit corruption and round-trip tests:

- Unsupported payload version records are rejected with warnings.
- Row-key and mirrored payload-field mismatches are pruned with warnings:
  `workspaceTabs.id == payload.workspaceTabID`,
  `paneTabs.id == payload.paneContentID`,
  `paneTabs.workspace_tab_id == payload.workspaceTabID`,
  `paneTabs.kind == payload.kind`,
  `layoutSnapshots.workspace_tab_id == payload.workspaceTabID`,
  and `layoutSnapshots.layout_version == payload.layoutState.version`.
- Duplicate tab, pane, and layout IDs are pruned deterministically.
- Pane rows referencing missing tabs are pruned.
- Known unsupported kinds (`sshTerminal`, `browser`, `filePreview`, `changes`, `capturedPanel`) are pruned in `.02` with warnings.
- Unknown pane kind raw values are pruned with warnings.
- Invalid JSON payloads are pruned with warnings.
- Terminal pane payloads with missing, null, or undecodable required `terminalContext` are pruned with warnings and are not included in `restoredTerminalPaneIDs`.
- Invalid layout snapshots recover valid panes into a default layout.
- A tab whose persisted pane rows are all pruned receives one recovered default local terminal pane at the configured default cwd.
- If all rows are invalid and the planner returns `.recoveredDefault`, restore warnings are preserved for runtime traces and Activity Events.
- An invalid saved focused pane falls back to the last valid terminal-like pane, then the first valid pane.
- Restored focus history is filtered to valid pane IDs, deduplicated in restored recency order, and bounded to the existing focus-history limit.
- Valid restored layout snapshots preserve stable pane slot IDs; invalid-layout recovery replaces invalid slot IDs with deterministic recovery slot IDs and records a warning.
- Recovered/default panes are not included in `restoredTerminalPaneIDs`; only terminal panes decoded from valid persisted terminal rows are marked restored.
- In `.02`, arbitrary, inherited, secret-like, and synthesized runtime environment overrides stay absent from SQLite and from restored `TerminalPaneContext.environmentOverrides`. Include `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, `IBUDO_PANE_INDEX`, and `IBUDO_SOCKET_PATH` in the denied-key fixture.
- If a future app-owned non-secret environment key is added to the sanitizer allowlist, that named key must round-trip through projection and planner tests.
- Sidebar state, focus state, reset-safe display title metadata, and compacted display indexes round-trip through planning. If sidebar mode is not user-mutable through an action or store-observed callback yet, `.02` only round-trips sidebar state in payloads and restore plans.
- Generated fallback titles are recomputed when restored indexes are compacted. For example, saved generated titles such as `Tab 10` or `Terminal 9` must become the compacted generated titles, while non-generated program fallback titles are preserved as display fallback metadata. User-authored title overrides must not be persisted only in resettable `session_*` rows.
- Layout payload JSON from a real `SessionSnapshotProjection` decodes into `WorkspaceTabLayoutState`.
- `.disabled` and `.emptyDefault` plans report `containsRestorableStructure == false`; `.restored` and `.recoveredDefault` plans report `containsRestorableStructure == true`.

- [ ] **Step 2: Add Xcode target membership**

Update `project.yml` before running the focused Xcode test:

- Add `IbudoTests/SessionRestorePlannerTests.swift` and `IbudoTests/TestSupport/SessionRestoreFixture.swift` to `targets.IbudoComponentTests.sources`.
- Add both files to `targets.IbudoUnitTests.sources[0].excludes`.

Run:

```bash
just generate
```

Expected: XcodeGen completes and the generated project includes the new test/support files in the intended targets.

- [ ] **Step 3: Run the failing restore planner tests**

Run:

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'
```

Expected: fails to compile because `SessionRestorePlanner` and restore plan types do not exist.

- [ ] **Step 4: Add restore plan types**

Create `Ibudo/SessionRestorePlan.swift`:

```swift
import Foundation
import IbudoCore
import IbudoPaneRuntime

enum SessionRestoreMode: Equatable {
  case restored
  case emptyDefault
  case disabled
  case recoveredDefault
}

struct SessionRestoreWarning: Equatable {
  var code: String
  var message: String
  var recordID: String?
}

struct RestoredSessionWindow: Equatable {
  var id: String
  var selectedWorkspaceTabID: WorkspaceTabID
  var frame: SessionWindowFramePayloadV1?
  var isMiniaturized: Bool?
  var isFullscreen: Bool?
}

struct SessionRestorePlan: Equatable {
  var mode: SessionRestoreMode
  var window: RestoredSessionWindow?
  var selectedTabID: WorkspaceTabID?
  var tabs: [WorkspaceTabRecord]
  var restoredTerminalPaneIDs: Set<PaneContentID>
  var warnings: [SessionRestoreWarning]

  var containsRestorableStructure: Bool {
    mode == .restored || mode == .recoveredDefault
  }

  @MainActor
  static func defaultPlan(
    defaultTerminalCWD: String,
    mode: SessionRestoreMode,
    warnings: [SessionRestoreWarning] = []
  ) -> SessionRestorePlan {
    return SessionRestorePlan(
      mode: mode,
      window: nil,
      selectedTabID: nil,
      tabs: [],
      restoredTerminalPaneIDs: [],
      warnings: warnings
    )
  }

  @MainActor
  static func recoveredDefaultPlan(
    defaultTerminalCWD: String,
    warnings: [SessionRestoreWarning] = []
  ) -> SessionRestorePlan {
    let store = WorkspaceTabStore(defaultTerminalCWD: defaultTerminalCWD)
    return SessionRestorePlan(
      mode: .recoveredDefault,
      window: nil,
      selectedTabID: store.selectedTabID,
      tabs: store.tabs,
      restoredTerminalPaneIDs: [],
      warnings: warnings
    )
  }
}
```

Track pane origin while building a plan so `.03` runtime launch gating can distinguish terminal panes that came from valid persisted terminal rows:

```swift
private enum RestoredPaneSource: Equatable {
  case persistedSessionRow
  case recoveredDefault
}

private struct PlannedPane: Equatable {
  var record: PaneContentRecord
  var source: RestoredPaneSource
}
```

Do not classify default or recovery panes as restored, even when their kind is `.terminal`.

- [ ] **Step 5: Add versioned payload structs**

Create `Ibudo/SessionPayloads.swift` with app-only payload models:

```swift
import Foundation
import IbudoCore
import IbudoPaneRuntime

struct SessionWindowPayloadV1: Codable, Equatable {
  var version: Int
  var workspaceID: String
  var selectedWorkspaceTabID: String?
  var windowFrame: SessionWindowFramePayloadV1?
  var isMiniaturized: Bool?
  var isFullscreen: Bool?
  var updatedAt: Date?
}

struct SessionWindowFramePayloadV1: Codable, Equatable {
  var x: Double
  var y: Double
  var width: Double
  var height: Double
}

struct SessionWorkspaceTabPayloadV1: Codable, Equatable {
  var version: Int
  var workspaceID: String
  var workspaceTabID: String
  var generatedTitle: String?
  var lastProgramTitle: String?
  var focusedPaneContentID: String?
  var lastFocusedTerminalLikePaneContentID: String?
  var focusHistory: [String]?
  var sidebarState: SessionRightSidebarPayloadV1?
  var createdAt: Date?
  var updatedAt: Date?
}

struct SessionPanePayloadV1: Codable, Equatable {
  var version: Int
  var workspaceTabID: String
  var paneContentID: String
  var kind: String
  var generatedTitle: String?
  var lastProgramTitle: String?
  var terminalContext: TerminalPaneContext?
  var sanitizedEnvironmentOverrides: [String: String]?
  var browserContext: EmptySessionPaneContextPayloadV1?
  var filePreviewContext: EmptySessionPaneContextPayloadV1?
  var changesContext: EmptySessionPaneContextPayloadV1?
  var capturedPanelContext: EmptySessionPaneContextPayloadV1?
  var createdAt: Date?
  var updatedAt: Date?
}

struct EmptySessionPaneContextPayloadV1: Codable, Equatable {}

struct SessionLayoutPayloadV1: Codable, Equatable {
  var version: Int
  var workspaceTabID: String
  var layoutState: WorkspaceTabLayoutState
}

struct SessionRightSidebarPayloadV1: Codable, Equatable {
  var activeMode: String
  var isVisible: Bool
  var modeWidths: [String: Double]

  init(state: RightSidebarTabState) {
    self.activeMode = state.activeMode.rawValue
    self.isVisible = state.isVisible
    self.modeWidths = Dictionary(
      uniqueKeysWithValues: state.modeWidths.map { ($0.key.rawValue, $0.value) }
    )
  }

  func runtimeState() -> RightSidebarTabState {
    RightSidebarTabState(
      activeMode: PanelModeID(rawValue: activeMode) ?? .files,
      isVisible: isVisible,
      modeWidths: Dictionary(
        uniqueKeysWithValues: modeWidths.compactMap { rawMode, width in
          PanelModeID(rawValue: rawMode).map { ($0, width) }
        }
      )
    )
  }
}
```

Add projection initializers for these payloads in Task 5, not in `IbudoPaneRuntime`. Do not add `Codable` conformance to `PaneKind`, `PanelModeID`, `RightSidebarTabState`, or `WorkspaceTabFocusState` unless the implementation needs it for another local reason.

Do not add `titleOverride` or other user-authored title fields to these session payloads in `.02` unless this task first introduces non-resettable title storage and reset-preservation tests. `generatedTitle` is Ibudo-generated fallback metadata, and `lastProgramTitle` is terminal/program display fallback metadata; neither is a durable user rename.

- [ ] **Step 6: Add planner skeleton**

Create `Ibudo/SessionRestorePlanner.swift`:

```swift
import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

@MainActor
struct SessionRestorePlanner {
  private let defaultTerminalCWD: String
  private let decoder: JSONDecoder

  init(defaultTerminalCWD: String, decoder: JSONDecoder = SessionRestorePlanner.makeDecoder()) {
    self.defaultTerminalCWD = defaultTerminalCWD
    self.decoder = decoder
  }

  func plan(
    from rows: SessionRowSnapshot,
    restoreOnStartup: IbudoConfig.RestoreOnStartup
  ) throws -> SessionRestorePlan {
    guard restoreOnStartup == .lastSession else {
      return .defaultPlan(defaultTerminalCWD: defaultTerminalCWD, mode: .disabled)
    }
    guard !rows.workspaceTabs.isEmpty else {
      return .defaultPlan(defaultTerminalCWD: defaultTerminalCWD, mode: .emptyDefault)
    }

    let decoded = decode(rows)
    let plannedTabs = buildTabs(from: decoded)
    guard !plannedTabs.tabs.isEmpty else {
      return .recoveredDefaultPlan(
        defaultTerminalCWD: defaultTerminalCWD,
        warnings: decoded.warnings + plannedTabs.warnings
      )
    }

    return SessionRestorePlan(
      mode: .restored,
      window: plannedTabs.window,
      selectedTabID: plannedTabs.selectedTabID,
      tabs: plannedTabs.tabs,
      restoredTerminalPaneIDs: plannedTabs.restoredTerminalPaneIDs,
      warnings: decoded.warnings + plannedTabs.warnings
    )
  }

  private static func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
```

- [ ] **Step 7: Implement decode and build helpers**

In `SessionRestorePlanner.swift`, use the shared payloads from `SessionPayloads.swift`; do not add duplicate private payload structs with the same names.

Planner behavior:

- Reject payloads whose `version != 1`.
- Reject row/payload identity mismatches with warnings before building runtime records. The durable row key and mirrored payload fields must agree for workspace-tab ID, pane ID, pane workspace-tab ID, pane kind, layout workspace-tab ID, and layout version.
- Decode pane kind with `PaneKind(rawValue:)`; warn and drop the pane when the raw kind is unknown.
- In `.02`, decode only `.terminal` panes into structural plan records. Prune known future/runtime kinds (`.sshTerminal`, `.browser`, `.filePreview`, `.changes`, `.capturedPanel`) with explicit warnings until their downstream restore tasks define durable context handling.
- Decode sidebar state with `SessionRightSidebarPayloadV1.runtimeState()`.
- Decode best-effort window metadata into `RestoredSessionWindow` when the selected tab is valid.
- Sort tabs by `SessionWorkspaceTabRow.position`.
- Sort panes per tab by `SessionPaneTabRow.position`.
- Convert restored terminal contexts by setting `requestedCWD` to `reportedCWD ?? requestedCWD`, `reportedCWD` to nil, and `shellIntegrationStatus` to `.requested`. Persisted shell-integration status is historical evidence only; it must not be treated as live post-restart state.
- Merge only named allowlisted `sanitizedEnvironmentOverrides` back into the restored `TerminalPaneContext.environmentOverrides` after the regular terminal context has been sanitized. The `.02` allowlist starts empty, so restored terminal contexts normally have `environmentOverrides = [:]`.
- Recompute tab and pane display indexes from sorted order.
- Validate layout with restored pane content IDs.
- When layout validation succeeds, preserve the valid layout's stable pane slot IDs.
- When layout validation fails, create a deterministic default single-column/split layout preserving one slot per valid pane in restored order, using the first pane as selected content, replacing invalid slot IDs with deterministic recovery slot IDs, and record a warning.
- Add a multi-pane valid-layout test asserting stable slot IDs survive restore.
- Add a multi-pane invalid-layout recovery test asserting recovered slot count, pane order, replacement slot IDs, and the warning code.
- When all panes for a valid tab are pruned, create one recovered default local terminal pane at `defaultTerminalCWD` and mark it as `recoveredDefault`.
- Prune focus history to valid pane IDs, deduplicate it in restored recency order, and bound it to the existing focus-history limit. Add a planner test with duplicate and over-limit focus-history entries.
- Choose selected tab from `session_windows.selectedWorkspaceTabID` when valid; otherwise first restored tab.
- Populate `restoredTerminalPaneIDs` only from `PlannedPane(source: .persistedSessionRow)` records whose kind is `.terminal`.
- Keep restored window frame/fullscreen/miniaturized metadata in the plan for `.03`. Do not apply it to a live `NSWindow` in `.02`.

- [ ] **Step 8: Run restore planner tests**

Run:

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'
```

Expected: pass.

---

### Task 3: Add Restored WorkspaceTabStore Construction

**Files:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Create: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Restore.swift`

- [ ] **Step 1: Write failing pane-runtime restore tests**

Create `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Restore.swift`:

```swift
import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

extension WorkspaceTabStoreSwiftPMTests {
  @Test
  @MainActor
  func testRestoredInitializerPreservesStableIDsAndSelection() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-a",
      paneID: "pane-a",
      slotID: "slot-a",
      displayIndex: 1,
      now: now
    )

    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-a",
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    expectEqual(store.selectedTabID, "tab-a")
    expectEqual(store.tabs.map(\.id), ["tab-a"])
    expectEqual(store.tabs[0].paneContents.map(\.id), ["pane-a"])
  }

  @Test
  @MainActor
  func testRestoredInitializerAllocatesFreshIDsAboveRestoredIDs() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-a",
      paneID: "pane-9",
      slotID: "slot-7",
      displayIndex: 1,
      now: now
    )

    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-a",
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    let reservation = store.reservePlaceholderPaneIdentity(for: "tab-a")

    expectEqual(reservation.paneContent.id, "pane-10")
    expectEqual(reservation.slotID, "slot-8")
  }

  @Test
  @MainActor
  func testRestoredInitializerAllocatesFreshTabIDsAboveRestoredIDs() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-9",
      paneID: "pane-1",
      slotID: "slot-1",
      displayIndex: 1,
      now: now
    )
    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-9",
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    let result = store.createTab(now: now)

    expectEqual(result, .created("tab-10"))
    expectEqual(store.tabs.map(\.id), ["tab-9", "tab-10"])
  }

  @Test
  @MainActor
  func testRestoredInitializerFallsBackWhenCustomGeneratorCollides() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-a",
      paneID: "pane-1",
      slotID: "slot-1",
      displayIndex: 1,
      now: now
    )
    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-a",
      idGenerator: WorkspaceTabIDGenerator(makeID: { _ in "tab-a" }),
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    let result = store.createTab(now: now)

    guard case .created(let createdID) = result else {
      Issue.record("Expected a created tab")
      return
    }
    #expect(createdID != "tab-a")
    expectEqual(Set(store.tabs.map(\.id)).count, store.tabs.count)
  }
}

private extension WorkspaceTabStore {
  @MainActor
  static func makeRestoredTestTab(
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    slotID: PaneSlotID,
    displayIndex: Int,
    now: Date
  ) -> WorkspaceTabRecord {
    WorkspaceTabRecord(
      id: tabID,
      displayIndex: displayIndex,
      fallbackTitle: "Tab \(displayIndex)",
      layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/repo"),
          fallbackTitle: "Terminal 1"
        )
      ],
      focusState: WorkspaceTabFocusState(
        focusedPaneContentID: paneID,
        lastFocusedTerminalLikePaneContentID: paneID,
        focusHistory: [paneID]
      ),
      createdAt: now,
      updatedAt: now
    )
  }
}
```

- [ ] **Step 2: Run failing pane-runtime restore tests**

Run:

```bash
# Run with elevated permissions per AGENTS.md.
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
```

Expected: fails to compile because the restored initializer does not exist.

- [ ] **Step 3: Add restored tab ID generator advancement**

Modify `WorkspaceTabModels.swift`:

```swift
public mutating func advance(toNextIndex minimumNextIndex: Int) {
  nextIndex = max(nextIndex, minimumNextIndex)
}
```

This intentionally supports deterministic and numeric-prefix tests. `WorkspaceTabStore` must still guard against collisions when the generator is custom or restored IDs are not numeric.

- [ ] **Step 4: Add restored initializer**

Modify `WorkspaceTabStore.swift`:

```swift
public init(
  restoredTabs: [WorkspaceTabRecord],
  selectedTabID: WorkspaceTabID,
  idGenerator: WorkspaceTabIDGenerator = .uuid(),
  defaultTerminalCWD: String = NSHomeDirectory(),
  now _: Date = Date(),
  lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil,
  paneLifecycleRecorder: PaneContentLifecycleRecording? = nil
) {
  precondition(!restoredTabs.isEmpty, "restoredTabs must not be empty")
  var generator = idGenerator
  generator.advance(
    toNextIndex: Self.nextNumericSuffix(
      after: restoredTabs.map(\.id.rawValue),
      prefix: "tab-"
    )
  )
  let validSelectedTabID =
    restoredTabs.contains { $0.id == selectedTabID } ? selectedTabID : restoredTabs[0].id
  self.idGenerator = generator
  self.nextPaneSlotIndex = Self.nextNumericSuffix(
    after: restoredTabs.flatMap { $0.layoutState.slotRecords.map(\.id.rawValue) },
    prefix: "slot-"
  )
  self.nextPaneContentIndex = Self.nextNumericSuffix(
    after: restoredTabs.flatMap { $0.paneContents.map(\.id.rawValue) },
    prefix: "pane-"
  )
  self.defaultTerminalCWD = defaultTerminalCWD
  self.lifecycleRecorder = lifecycleRecorder
  self.paneLifecycleRecorder = paneLifecycleRecorder
  self.tabs = restoredTabs
  self.selectedTabID = validSelectedTabID
}

private static func nextNumericSuffix(after ids: [String], prefix: String) -> Int {
  let maxSuffix = ids.compactMap { id -> Int? in
    guard id.hasPrefix(prefix) else { return nil }
    return Int(id.dropFirst(prefix.count))
  }.max() ?? 0
  return maxSuffix + 1
}
```

Change `createTab` to allocate through a collision-safe helper:

```swift
private func nextFreshWorkspaceTabID() -> WorkspaceTabID {
  let usedIDs = Set(tabs.map(\.id))
  for _ in 0..<128 {
    let candidate = idGenerator.nextID()
    if !usedIDs.contains(candidate) {
      return candidate
    }
  }
  var fallback = WorkspaceTabID(UUID().uuidString)
  while usedIDs.contains(fallback) {
    fallback = WorkspaceTabID(UUID().uuidString)
  }
  return fallback
}
```

Use `nextFreshWorkspaceTabID()` instead of `idGenerator.nextID()` when creating tabs.

- [ ] **Step 5: Run pane-runtime restore tests**

Run:

```bash
# Run with elevated permissions per AGENTS.md.
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
```

Expected: pass.

---

### Task 4: Keep Restore Planning Out Of Runtime Application In `.02`

**Files:**

- Create: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `project.yml`

- [ ] **Step 1: Write runtime boundary tests**

Create component tests proving that passing a `SessionRestorePlan` in `.02` does not seed `WorkspaceTabStore`, does not create terminal runtime entries for restored pane IDs, does not call terminal prepare for restored pane IDs, and does not rewrite preexisting `session_*` rows before the first durable action. The runtime must continue using the fresh default store.

Add focused startup-preservation coverage for preexisting `session_*` rows:

- Build a database with valid saved rows, run restore planning, then assemble the `.02` runtime fresh default store with startup preservation active.
- Simulate startup-time metadata, window, layout, and focus callbacks, flush pending writes, and assert the original saved rows are unchanged.
- Dispatch the first successful durable user action and assert startup preservation ends and exactly one new snapshot replaces the saved rows.
- Verify app-termination flush before the first durable action does not write the fresh default snapshot over saved rows.
- Verify `session.restore_on_startup = "empty"` also preserves preexisting rows until the first durable user action or reset.

- [ ] **Step 2: Update target membership**

Add `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift` to `IbudoComponentTests`, exclude it from `IbudoUnitTests`, then run `just generate`.

- [ ] **Step 3: Implement the runtime boundary**

`RuntimeLaunchBootstrap.runtime(...)` may accept a restore plan for diagnostics and row-preservation context, but `.02` must not add a structural-apply flag, terminal runtime states for restored pane IDs, terminal registry entries for restored pane IDs, saved-window application, or app-entrypoint restore behavior. Those are `.03`.

Define startup preservation as an explicit `SessionPersistenceCoordinator` state:

- Enter startup preservation only when startup planning saw preexisting `session_*` rows that must remain inspectable while `.02` builds a fresh default runtime.
- While startup preservation is active, `scheduleWrite`, `scheduleDebouncedWrite`, `writeNow`, `flush`, and `flushForAppTermination` skip writes with diagnostic code `startup_preserving_saved_rows`.
- The first successful durable user action exits startup preservation before writing its replacement snapshot.
- A confirmed `diagnostics.reset_session_restore` uses the reset bypass path. If reset succeeds, startup preservation ends after rows are cleared; if reset fails, saved rows remain and startup preservation remains active.
- Failed, unavailable, or confirmation-required actions do not exit startup preservation.

- [ ] **Step 4: Run runtime boundary tests**

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
```

Expected: pass.

---

### Task 5: Add Session Snapshot Projection

**Files:**

- Create: `Ibudo/SessionSnapshotProjection.swift`
- Create: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Modify: `project.yml`

- [ ] **Step 1: Write failing projection tests**

Create `IbudoTests/SessionSnapshotProjectionTests.swift`:

```swift
import XCTest
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

@MainActor
final class SessionSnapshotProjectionTests: XCTestCase {
  func testProjectionWritesOnlyLayoutReferencedPanes() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo")
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertEqual(snapshot.windows.map(\.id), ["main-window"])
    XCTAssertEqual(snapshot.workspaceTabs.map(\.id), ["tab-1"])
    XCTAssertEqual(snapshot.paneTabs.map(\.id), ["pane-1"])
    XCTAssertEqual(snapshot.layoutSnapshots.map(\.workspaceTabID), ["tab-1"])
    XCTAssertEqual(snapshot.layoutSnapshots.first?.layoutVersion, 1)
  }

  func testProjectionDoesNotPersistComposerDraftOrMaximizedPane() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo")
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("draft"))
    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("maximizedPaneContentID"))
  }

  func testProjectionPersistsBestEffortWindowMetadata() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo")
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      windowMetadata: SessionWindowMetadata(
        frame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600),
        isMiniaturized: false,
        isFullscreen: true
      ),
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertTrue(snapshot.windows[0].payload.contains(#""windowFrame""#))
    XCTAssertTrue(snapshot.windows[0].payload.contains(#""isFullscreen":true"#))
  }

  func testProjectionPersistsPanePositionsFromLayoutTreeOrder() throws {
    let store = WorkspaceTabStore.restoredFixtureWithPaneContentsOrderDifferentFromLayoutOrder()

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertEqual(snapshot.paneTabs.map(\.id), ["pane-layout-first", "pane-layout-second"])
    XCTAssertEqual(snapshot.paneTabs.map(\.position), [0, 1])
  }
}
```

Add `WorkspaceTabStore.restoredFixtureWithPaneContentsOrderDifferentFromLayoutOrder()` in the test file or shared fixture support. It should construct a restored tab whose `paneContents` array order differs from `layoutState.root.leafSlotIDs` plus each slot's `contentIDs`, proving projection positions follow visible layout tree order.
Also scramble `layoutState.slotRecords` order relative to `layoutState.root.leafSlotIDs`, proving projection positions follow the layout tree's leaf-slot order rather than the storage array order.

- [ ] **Step 2: Add Xcode target membership**

Update `project.yml` before running the focused component test:

- Add `IbudoTests/SessionSnapshotProjectionTests.swift` to `targets.IbudoComponentTests.sources`.
- Add it to `targets.IbudoUnitTests.sources[0].excludes`.

Run:

```bash
just generate
```

Expected: XcodeGen completes and the generated project includes `SessionSnapshotProjectionTests` in `IbudoComponentTests`.

- [ ] **Step 3: Run failing projection tests**

Run:

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'
```

Expected: fails to compile because `SessionSnapshotProjection` does not exist.

- [ ] **Step 4: Add projection implementation**

Create `Ibudo/SessionSnapshotProjection.swift`:

```swift
import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

struct SessionSnapshotProjection {
  private let encoder: JSONEncoder

  init(encoder: JSONEncoder = SessionSnapshotProjection.makeEncoder()) {
    self.encoder = encoder
  }

  func snapshot(
    from store: WorkspaceTabStore,
    selectedWindowID: String,
    windowMetadata: SessionWindowMetadata? = nil,
    now: Date
  ) throws -> SessionRowSnapshot {
    let selectedTabID = store.selectedTabID.rawValue
    let windowPayload = try encode(SessionWindowPayloadV1(
      version: 1,
      workspaceID: "default",
      selectedWorkspaceTabID: selectedTabID,
      windowFrame: windowMetadata?.frame,
      isMiniaturized: windowMetadata?.isMiniaturized,
      isFullscreen: windowMetadata?.isFullscreen,
      updatedAt: now
    ))
    let tabs = try store.tabs.enumerated().map { position, tab in
      SessionWorkspaceTabRow(
        id: tab.id.rawValue,
        windowID: selectedWindowID,
        position: position,
        payload: try encode(SessionWorkspaceTabPayloadV1(tab: tab)),
        updatedAt: now
      )
    }
    let panes = try store.tabs.flatMap { tab in
      let paneByID = Dictionary(uniqueKeysWithValues: tab.paneContents.map { ($0.id, $0) })
      let slotByID = Dictionary(uniqueKeysWithValues: tab.layoutState.slotRecords.map { ($0.id, $0) })
      let orderedPaneIDs = tab.layoutState.root.leafSlotIDs.flatMap { slotID in
        slotByID[slotID]?.contentIDs ?? []
      }
      return try orderedPaneIDs.enumerated().compactMap { position, paneID in
        guard let pane = paneByID[paneID] else { return nil }
        return SessionPaneTabRow(
          id: pane.id.rawValue,
          workspaceTabID: tab.id.rawValue,
          position: position,
          kind: pane.kind.rawValue,
          payload: try encode(SessionPanePayloadV1(tabID: tab.id, pane: pane)),
          updatedAt: now
        )
      }
    }
    let layouts = try store.tabs.map { tab in
      SessionLayoutSnapshotRow(
        workspaceTabID: tab.id.rawValue,
        layoutVersion: tab.layoutState.version,
        payload: try encode(SessionLayoutPayloadV1(
          version: 1,
          workspaceTabID: tab.id.rawValue,
          layoutState: tab.layoutState
        )),
        updatedAt: now
      )
    }
    return SessionRowSnapshot(
      windows: [
        SessionWindowRow(id: selectedWindowID, payload: windowPayload, updatedAt: now)
      ],
      workspaceTabs: tabs,
      paneTabs: panes,
      layoutSnapshots: layouts,
      updatedAt: now
    )
  }

  private func encode<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try encoder.encode(value), as: UTF8.self)
  }

  private static func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }
}
```

Add `SessionWindowMetadata`, `init(tab:)`, `init(tabID:pane:)`, and `init(state:)` helpers on the shared payload structs in `SessionPayloads.swift`. Exclude composer drafts and `maximizedPaneContentID` from all session payload structs.

Add a terminal environment sanitizer used before encoding pane payloads:

```swift
struct SessionTerminalEnvironmentSanitizer {
  private let allowedKeys: Set<String> = []

  func sanitizedOverrides(from context: TerminalPaneContext) -> [String: String] {
    let overrides = context.environmentOverrides
    return overrides.reduce(into: [:]) { result, entry in
      let key = entry.key
      guard allowedKeys.contains(key),
        !Self.isRuntimeInjectedKey(key),
        !Self.isSecretLikeKey(key)
      else {
        return
      }
      result[key] = entry.value
    }
  }

  private static func isRuntimeInjectedKey(_ key: String) -> Bool {
    key == "IBUDO_WORKSPACE_ID"
      || key == "IBUDO_WORKSPACE_TAB_ID"
      || key == "IBUDO_PANE_ID"
      || key == "IBUDO_PANE_INDEX"
      || key == "IBUDO_SOCKET_PATH"
  }

  private static func isSecretLikeKey(_ key: String) -> Bool {
    let uppercased = key.uppercased()
    return uppercased.contains("TOKEN")
      || uppercased.contains("SECRET")
      || uppercased.contains("PASSWORD")
      || uppercased.contains("KEY")
      || uppercased.contains("CREDENTIAL")
  }
}
```

Before encoding `terminalContext`, set `terminalContext.environmentOverrides = [:]` and write only the sanitizer output to `sanitizedEnvironmentOverrides`. The `.02` sanitizer allowlist starts empty: persist no raw environment overrides unless this implementation introduces a named app-owned non-secret key and adds explicit projection and restore tests for that key. Drop all unclassified overrides, inherited shell values, synthesized runtime keys (`IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, `IBUDO_PANE_INDEX`, `IBUDO_SOCKET_PATH`), common shell keys (`PATH`, `HOME`, `SHELL`), and keys whose names contain secret-like tokens such as `TOKEN`, `SECRET`, `PASSWORD`, `KEY`, or `CREDENTIAL`. Persisted `shellIntegrationStatus` is historical metadata; planner restore must reset live terminal context status to `.requested`. Prefer profile IDs or future secret references over raw values. Add projection tests proving the denied keys above are omitted from SQLite payloads and restored terminal contexts do not keep stale `.injected` or `.unavailable` shell-integration state. If a future allowlisted non-secret key is added, add a named test proving only that key round-trips through the planner into `TerminalPaneContext.environmentOverrides`.

- [ ] **Step 5: Run projection tests**

Run:

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'
```

Expected: pass.

---

### Task 6: Add SessionPersistenceCoordinator, Dispatch Hooks, And Store-Mutation Hooks

**Files:**

- Create: `Ibudo/SessionPersistenceCoordinator.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/TerminalExitRouter.swift`
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Create: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Create: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
- Modify: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Modify: `project.yml`

- [ ] **Step 1: Write failing coordinator tests**

Create `IbudoTests/SessionPersistenceCoordinatorTests.swift`:

```swift
import XCTest
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage

@MainActor
final class SessionPersistenceCoordinatorTests: XCTestCase {
  func testSuccessfulSessionMutationWritesSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: workspaceStore,
      projection: SessionSnapshotProjection()
    )

    coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.create"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    )

    let rows = try sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.count, 1)
    XCTAssertEqual(rows.paneTabs.count, 1)
  }

  func testFailedSessionMutationDoesNotWriteSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: workspaceStore,
      projection: SessionSnapshotProjection()
    )

    coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.create"),
      result: .failed(ActionDispatchFailure(
        message: "No write",
        diagnostic: ActionDispatchDiagnostic(
          actionID: "workspace_tab.create",
          domain: .system,
          severity: .error,
          recovery: .retryable,
          message: "No write",
          diagnosticCode: "test_failed"
        )
      ))
    )

    XCTAssertTrue(try sessionStore.currentSessionRows().workspaceTabs.isEmpty)
  }

  func testUnavailableSessionMutationDoesNotWriteSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: workspaceStore,
      projection: SessionSnapshotProjection()
    )

    coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.create"),
      result: .unavailable(ActionUnavailable(
        reason: "Unavailable",
        diagnosticCode: "test_unavailable"
      ))
    )

    XCTAssertTrue(try sessionStore.currentSessionRows().workspaceTabs.isEmpty)
  }

  func testConfirmationRequiredSessionMutationDoesNotWriteSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: workspaceStore,
      projection: SessionSnapshotProjection()
    )

    coordinator.recordDispatch(
      request: ActionRequest(id: "pane.close"),
      result: .requiresConfirmation(ActionConfirmationPrompt(
        title: "Close Pane",
        message: "Close this pane?",
        destructive: false
      ))
    )

    XCTAssertTrue(try sessionStore.currentSessionRows().workspaceTabs.isEmpty)
  }

  func testRuntimeDispatchWritesSnapshotWithoutManualFlush() throws {
    let database = try StorageTestFixture.migratedDatabase()
    var runtime: IbudoRuntime?
    let observer = makeSessionPersistenceDispatchObserver {
      runtime
    }
    runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      postDispatchObserver: observer,
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let request = ActionRequest(id: "workspace_tab.create")
    let result = try XCTUnwrap(runtime).actionDispatcher.dispatch(
      request,
      context: try XCTUnwrap(runtime).currentActionContext()
    )
    observer(request, result)

    let rows = try SessionStore(database: database).currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.count, 2)
    XCTAssertEqual(rows.layoutSnapshots.count, 2)
  }

  func testCoordinatorSkipsWritesWhileRestoreIsApplying() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let traceLines = TraceLineSink()
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: workspaceStore,
      projection: SessionSnapshotProjection(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )

    coordinator.beginApplyingRestore()
    coordinator.scheduleWrite(reason: "restore_apply")
    coordinator.scheduleDebouncedWrite(reason: "pane.layout.geometry")
    coordinator.writeNow(reason: "pane.focus")
    try coordinator.flush()
    coordinator.finishApplyingRestore()

    XCTAssertTrue(try sessionStore.currentSessionRows().workspaceTabs.isEmpty)
    XCTAssertGreaterThanOrEqual(
      traceLines.count(named: "storage.session.write_skipped", diagnosticCode: "restore_applying"),
      3
    )
  }

  func testQueuedDebouncedWriteDoesNotFlushWhileRestoreIsApplying() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: workspaceStore,
      projection: SessionSnapshotProjection(),
      scheduler: scheduler,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )

    coordinator.scheduleDebouncedWrite(reason: "pane.layout.geometry")
    coordinator.beginApplyingRestore()
    try scheduler.runScheduled()

    XCTAssertTrue(try sessionStore.currentSessionRows().workspaceTabs.isEmpty)
    XCTAssertEqual(
      traceLines.count(named: "storage.session.write_skipped", diagnosticCode: "restore_applying"),
      1
    )
  }

  func testDebouncedWritesCoalesceToLatestScheduledReason() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: workspaceStore,
      projection: SessionSnapshotProjection(),
      scheduler: scheduler,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )

    coordinator.scheduleDebouncedWrite(reason: "pane.layout.geometry")
    coordinator.scheduleDebouncedWrite(reason: "terminal.metadata.title_changed")
    try scheduler.runScheduled()

    XCTAssertEqual(try sessionStore.currentSessionRows().workspaceTabs.count, 1)
    XCTAssertEqual(traceLines.count(named: "storage.session.write"), 1)
    XCTAssertEqual(traceLines.value(named: "storage.session.write", key: "window_row_count"), "1")
    XCTAssertEqual(traceLines.value(named: "storage.session.write", key: "workspace_tab_count"), "1")
    XCTAssertEqual(traceLines.value(named: "storage.session.write", key: "pane_count"), "1")
    XCTAssertEqual(traceLines.value(named: "storage.session.write", key: "layout_count"), "1")
    XCTAssertEqual(traceLines.value(named: "storage.session.write", key: "warning_count"), "0")
    XCTAssertEqual(
      traceLines.count(
        named: "storage.session.write_skipped",
        diagnosticCode: "debounced_write_superseded"
      ),
      1
    )
  }
}
```

Add this private scheduler test double in `SessionPersistenceCoordinatorTests.swift` because Task 6 already verifies restore-time debounce suppression:

```swift
@MainActor
private final class TestSessionPersistenceScheduler: SessionPersistenceScheduling {
  private var operations: [@MainActor () -> Void] = []

  func schedule(_ operation: @escaping @MainActor () -> Void) {
    operations.append(operation)
  }

  func runScheduled() throws {
    let scheduled = operations
    operations.removeAll()
    scheduled.forEach { $0() }
  }
}

private final class TraceLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  func enqueue(_ line: String) {
    lock.lock()
    lines.append(line)
    lock.unlock()
  }

  func count(named name: String, diagnosticCode: String? = nil) -> Int {
    lock.lock()
    defer { lock.unlock() }
    return lines.filter { line in
      let diagnosticMatches =
        diagnosticCode.map { line.contains("\"diagnostic.code\":\"\($0)\"") } ?? true
      return line.contains("\"name\":\"\(name)\"") && diagnosticMatches
    }.count
  }

  func value(named name: String, key: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard
      let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }),
      let data = line.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let attributes = object["attributes"] as? [String: Any],
      let value = attributes[key]
    else {
      return nil
    }
    return String(describing: value)
  }
}
```

Add a deterministic SQLite inspection harness test in the same file:

```swift
func testSQLiteInspectionHarnessWritesRowsAtConfiguredDatabaseURL() throws {
  let rawPath = try XCTUnwrap(
    ProcessInfo.processInfo.environment["IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL"]
  )
  let databaseURL = URL(fileURLWithPath: rawPath)
  try? FileManager.default.removeItem(at: databaseURL)
  let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
  let bootstrapResult = try bootstrapper.bootstrap()
  let database = bootstrapResult.database

  try runDeterministicStructuralSessionDispatches(database: database)

  let summary = try DatabaseSummaryStore(database: database).summary(
    databaseURL: databaseURL,
    recoveryState: .opened
  )
  XCTAssertGreaterThan(summary.rowCounts["session_windows"] ?? 0, 0)
  XCTAssertGreaterThan(summary.rowCounts["session_workspace_tabs"] ?? 0, 0)
  XCTAssertGreaterThan(summary.rowCounts["session_pane_tabs"] ?? 0, 0)
  XCTAssertGreaterThan(summary.rowCounts["session_layout_snapshots"] ?? 0, 0)
}
```

`runDeterministicStructuralSessionDispatches(database:)` must reuse the same production dispatch/observer path as `testRuntimeDispatchWritesSnapshotWithoutManualFlush`: build a runtime with deterministic IDs, dispatch enough real structural actions to create at least two workspace tabs and a split layout, flush pending writes, and leave the configured SQLite file in place for the final inspection command.

Create `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift` with app-support wrapper coverage. At minimum, exercise one production wrapper that calls `RuntimeLaunchBootstrap.dispatchWithTrace(...)` internally, such as `installNativeTabCreateDispatch(...)` or `installNativeTabSelectionDispatch(...)`, pass the composed observer, trigger the wrapper, and assert `SessionStore.currentSessionRows()` is written without manually calling the observer. This prevents the implementation from only updating direct call sites while leaving app callbacks on the old observer.

Add coordinator/app-support coverage for direct workspace-tab store mutations because terminal-exit policies mutate the store outside the normal post-dispatch observer path:

- In `SessionPersistenceCoordinatorTests`, add a focused test that calls the new store-mutation entry point with a succeeded `WorkspaceTabStoreMutationNotification`, verifies one immediate `storage.session.write`, and verifies a failed/unavailable notification does not write.
- In `IbudoAppDispatchSupportSessionPersistenceTests`, add a focused test for the composed workspace-tab mutation observer. It must refresh the existing `WorkspaceTabActionContextProjection` and persist through `SessionPersistenceCoordinator` from the same notification.
- In `TerminalRuntimeClosePolicyTests`, add focused cases for terminal-exit structural policies:
  - close workspace tab through `.closeWorkspaceTab` when another tab remains;
  - close exited pane through the close-pane policy path;
  - replace exited pane through `.newTerminal`.

Each terminal-exit case must assert exactly one durable session write for the structural mutation and no persistence of the process report/status itself. The test should use trace/SQLite evidence rather than only proving the observer closure was called.

- [ ] **Step 2: Add Xcode target membership**

Update `project.yml` before running focused component tests:

- Add `IbudoTests/SessionPersistenceCoordinatorTests.swift` and `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift` to `targets.IbudoComponentTests.sources`.
- Add both files to `targets.IbudoUnitTests.sources[0].excludes`.

Run:

```bash
just generate
```

Expected: XcodeGen completes and the generated project includes both new component tests in `IbudoComponentTests`.

- [ ] **Step 3: Run failing coordinator tests**

Run:

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
```

Expected: fails to compile because `SessionPersistenceCoordinator` and app-support session persistence wiring do not exist.

- [ ] **Step 4: Add coordinator**

Create `Ibudo/SessionPersistenceCoordinator.swift`:

```swift
import Foundation
import IbudoCommands
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage

@MainActor
protocol SessionPersistenceScheduling {
  func schedule(_ operation: @escaping @MainActor () -> Void)
}

@MainActor
struct SessionPersistenceDispatchScheduler: SessionPersistenceScheduling {
  func schedule(_ operation: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
      Task { @MainActor in operation() }
    }
  }
}

@MainActor
final class SessionPersistenceCoordinator {
  private let sessionStore: SessionStore
  private let workspaceTabStore: WorkspaceTabStore
  private let projection: SessionSnapshotProjection
  private let windowMetadataProvider: () -> SessionWindowMetadata?
  private let scheduler: SessionPersistenceScheduling
  private let activityEventStore: ActivityEventStore?
  private let runtimeTraceRecorder: RuntimeTraceRecorder?
  private var isApplyingRestore = false
  private var isPreservingStartupRows = false
  private var pendingWriteReason: String?
  private var lastError: Error?
  private var suppressedSessionMutationActionIDs: Set<ActionID> = []
  private var activeObservedMutationSuppressionReasons: Set<String> = []
  private var debounceGeneration = 0

  init(
    sessionStore: SessionStore,
    workspaceTabStore: WorkspaceTabStore,
    projection: SessionSnapshotProjection = SessionSnapshotProjection(),
    windowMetadataProvider: @escaping () -> SessionWindowMetadata? = { nil },
    scheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
    activityEventStore: ActivityEventStore? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil
  ) {
    self.sessionStore = sessionStore
    self.workspaceTabStore = workspaceTabStore
    self.projection = projection
    self.windowMetadataProvider = windowMetadataProvider
    self.scheduler = scheduler
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func beginApplyingRestore() {
    isApplyingRestore = true
  }

  func finishApplyingRestore() {
    isApplyingRestore = false
  }

  func beginStartupPreservingSavedSessionRows() {
    isPreservingStartupRows = true
  }

  func finishStartupPreservation() {
    isPreservingStartupRows = false
  }

  func recordDispatch(
    request: ActionRequest,
    result: ActionDispatchResult
  ) {
    guard Self.isDurableSessionAction(request.id) else { return }
    if suppressedSessionMutationActionIDs.remove(request.id) != nil {
      traceWriteSkipped(reason: request.id.rawValue, diagnosticCode: "suppressed_action")
      return
    }
    guard case .succeeded = result else { return }
    finishStartupPreservation()
    writeNow(reason: request.id.rawValue)
  }

  static func isDurableSessionAction(_ actionID: ActionID) -> Bool {
    durableSessionActionIDs.contains(actionID)
  }

  private static let durableSessionActionIDs: Set<ActionID> = [
    "workspace_tab.create",
    "workspace_tab.select",
    "workspace_tab.next",
    "workspace_tab.previous",
    "workspace_tab.goto",
    "workspace_tab.close",
    "pane.split_right",
    "pane.split_down",
    "pane.close",
    "pane.focus",
    "pane.focus_left",
    "pane.focus_right",
    "pane.focus_up",
    "pane.focus_down",
    "pane.move_left",
    "pane.move_right",
    "pane.move_up",
    "pane.move_down",
    "pane.reorder_in_slot",
    "pane.move_to_slot",
    "pane.split_with_pane",
  ]

  func withActionMediatedObservationSuppression<T>(
    for actionID: ActionID,
    perform operation: () throws -> T
  ) rethrows -> T {
    let previousReasons = activeObservedMutationSuppressionReasons
    activeObservedMutationSuppressionReasons.formUnion(
      Self.observedMutationReasonsSuppressed(by: actionID)
    )
    defer {
      activeObservedMutationSuppressionReasons = previousReasons
    }
    return try operation()
  }

  func recordObservedLayoutMutation(reason: String) {
    guard activeObservedMutationSuppressionReasons.contains(reason) == false else {
      traceWriteSkipped(reason: reason, diagnosticCode: "action_mediated_observation")
      return
    }
    scheduleDebouncedWrite(reason: reason)
  }

  func recordObservedFocusMutation(reason: String = "pane.focus") {
    guard activeObservedMutationSuppressionReasons.contains(reason) == false else {
      traceWriteSkipped(reason: reason, diagnosticCode: "action_mediated_observation")
      return
    }
    writeNow(reason: reason)
  }

  func scheduleWrite(reason: String) {
    guard !isApplyingRestore else {
      traceWriteSkipped(reason: reason, diagnosticCode: "restore_applying")
      return
    }
    guard !isPreservingStartupRows else {
      traceWriteSkipped(reason: reason, diagnosticCode: "startup_preserving_saved_rows")
      return
    }
    debounceGeneration &+= 1
    pendingWriteReason = reason
  }

  func scheduleDebouncedWrite(reason: String) {
    guard !isApplyingRestore else {
      traceWriteSkipped(reason: reason, diagnosticCode: "restore_applying")
      return
    }
    guard !isPreservingStartupRows else {
      traceWriteSkipped(reason: reason, diagnosticCode: "startup_preserving_saved_rows")
      return
    }
    pendingWriteReason = reason
    debounceGeneration &+= 1
    let generation = debounceGeneration
    scheduler.schedule { [weak self] in
      self?.flushScheduledWrite(reason: reason, generation: generation)
    }
  }

  func flushScheduledWrite(reason: String, generation: Int) {
    guard generation == debounceGeneration else {
      traceWriteSkipped(reason: reason, diagnosticCode: "debounced_write_superseded")
      return
    }
    do {
      try flush()
    } catch {
      traceWriteFailure(reason: reason, error: error)
    }
  }

  func flushForAppTermination() {
    do {
      try flush()
    } catch {
      traceWriteFailure(reason: "application.terminate", error: error)
    }
  }

  func writeNow(reason: String) {
    guard !isApplyingRestore else {
      traceWriteSkipped(reason: reason, diagnosticCode: "restore_applying")
      return
    }
    guard !isPreservingStartupRows else {
      traceWriteSkipped(reason: reason, diagnosticCode: "startup_preserving_saved_rows")
      return
    }
    pendingWriteReason = nil
    debounceGeneration &+= 1
    do {
      try writeSnapshot(reason: reason)
      lastError = nil
    } catch {
      lastError = error
      traceWriteFailure(reason: reason, error: error)
    }
  }

  func flush() throws {
    guard !isApplyingRestore else {
      let reason = pendingWriteReason ?? "flush"
      pendingWriteReason = nil
      traceWriteSkipped(reason: reason, diagnosticCode: "restore_applying")
      return
    }
    guard !isPreservingStartupRows else {
      let reason = pendingWriteReason ?? "flush"
      pendingWriteReason = nil
      traceWriteSkipped(reason: reason, diagnosticCode: "startup_preserving_saved_rows")
      return
    }
    guard pendingWriteReason != nil else { return }
    let reason = pendingWriteReason ?? "flush"
    pendingWriteReason = nil
    try writeSnapshot(reason: reason)
  }

  private func writeSnapshot(reason: String) throws {
    do {
      let snapshot = try projection.snapshot(
        from: workspaceTabStore,
        selectedWindowID: "main-window",
        windowMetadata: windowMetadataProvider(),
        now: Date()
      )
      try sessionStore.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
      traceWriteSuccess(reason: reason, snapshot: snapshot)
    } catch {
      throw error
    }
  }

  private func traceWriteSuccess(reason: String, snapshot: SessionRowSnapshot) {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.write",
      category: .storage,
      attributes: [
        "reason": .string(reason),
        "status": .string("succeeded"),
        "window_row_count": .number(Double(snapshot.windows.count)),
        "workspace_tab_count": .number(Double(snapshot.workspaceTabs.count)),
        "pane_count": .number(Double(snapshot.paneTabs.count)),
        "layout_count": .number(Double(snapshot.layoutSnapshots.count)),
        "warning_count": .number(0),
      ]
    )
    span?.finish(status: .succeeded)
  }

  private func traceWriteFailure(reason: String, error: Error) {
    lastError = error
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.write_failed",
      category: .storage,
      attributes: [
        "reason": .string(reason),
        "diagnostic.code": .string("storage.session.write_failed"),
      ]
    )
    span?.fail(error: error)
  }

  private func traceWriteSkipped(reason: String, diagnosticCode: String) {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.write_skipped",
      category: .storage,
      attributes: [
        "reason": .string(reason),
        "diagnostic.code": .string(diagnosticCode),
      ]
    )
    span?.finish(status: .cancelled)
  }

  func suppressNextSessionMutationWrite(actionID: ActionID) {
    suppressedSessionMutationActionIDs.insert(actionID)
  }

  private static func observedMutationReasonsSuppressed(by actionID: ActionID) -> [String] {
    switch actionID.rawValue {
    case "pane.split_right", "pane.split_down", "pane.close",
      "pane.move_left", "pane.move_right", "pane.move_up", "pane.move_down",
      "pane.reorder_in_slot", "pane.move_to_slot", "pane.split_with_pane":
      return ["pane.layout.geometry", "pane.focus"]
    case "pane.focus", "pane.focus_left", "pane.focus_right", "pane.focus_up", "pane.focus_down":
      return ["pane.focus"]
    default:
      return []
    }
  }

  func resetSessionRestore() throws {
    pendingWriteReason = nil
    try sessionStore.resetSessionRestore()
    finishStartupPreservation()
    traceResetSuccess()
  }

  private func traceResetSuccess() {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.reset",
      category: .storage
    )
    span?.finish(status: .succeeded)
  }
}
```

Immediate dispatch writes must be synchronous from the coordinator's perspective. `pendingWriteReason` and `debounceGeneration` are for debounced metadata/layout writes and are owned by this initial coordinator implementation. The action-mediated observation suppression scope must be entered before dispatch starts and exited after dispatch returns because Bonsplit layout/focus callbacks fire inside `surface.performSplitRight(...)`, `surface.performSplitDown(...)`, `surface.performClose(...)`, and `surface.performFocus(...)`. Trace immediate write success as `storage.session.write`; also trace skip while restore is applying from `scheduleWrite`, `scheduleDebouncedWrite`, `writeNow`, and `flush`, startup row-preservation skips, suppressed reset actions, suppressed action-mediated observations, superseded debounced writes, and write failure.

Add a separate `recordWorkspaceTabStoreMutation(_:)` entry point for store mutations that already happened outside `ActionDispatcher`. This path exists for terminal-exit policies that close a workspace tab, close an exited pane, or replace an exited terminal with a fresh terminal. It must write only for successful structural mutations, reuse the same snapshot projection and trace shape as dispatch writes, and keep process-exit reports/status diagnostics out of the persisted session payload.

- [ ] **Step 5: Add durable-session action policy**

Do not redefine existing command descriptor side effects. `panes-layout.04` uses `.mutatesSession` for running-session mutation, including maximize, so `.02` must add a separate durable-session persistence policy instead.

Add focused policy and behavior tests proving:

- `pane.toggle_maximize` keeps its existing descriptor side effects, but `SessionPersistenceCoordinator.isDurableSessionAction("pane.toggle_maximize") == false` and a successful dispatch does not write session rows.
- `workspace_tab.select`, tab navigation, pane split/close/focus/move/reorder/move-to-slot/split-with-pane actions are in the durable-session action set and write through real dispatch paths.
- `workspace_tab.rename`, `pane.rename`, and `pane.clear_title` are excluded from the `.02` durable-session policy unless this task first adds non-resettable title storage and reset-preservation tests.
- `diagnostics.reset_session_restore` is handled by the reset bypass path in Task 9, not by generic snapshot persistence.

- [ ] **Step 6: Wire dispatch and store-mutation observers**

Modify `IbudoAppDispatchSupport.swift`:

```swift
@MainActor
func makeSessionPersistenceDispatchObserver(
  runtimeProvider: @escaping () -> IbudoRuntime?
) -> ActionPostDispatchObserver {
  { request, result in
    guard let runtime = runtimeProvider() else { return }
    runtime.sessionPersistenceCoordinator?.recordDispatch(
      request: request,
      result: result
    )
  }
}
```

Add the matching workspace-tab store-mutation observer:

```swift
@MainActor
func makeSessionPersistenceWorkspaceTabMutationObserver(
  runtimeProvider: @escaping () -> IbudoRuntime?
) -> WorkspaceTabStoreMutationObserver {
  { notification in
    guard let runtime = runtimeProvider() else { return }
    runtime.sessionPersistenceCoordinator?.recordWorkspaceTabStoreMutation(notification)
  }
}
```

Add a composer for workspace-tab store-mutation observers, parallel to the action post-dispatch observer composer added in Step 8:

```swift
@MainActor
func composeWorkspaceTabStoreMutationObservers(
  _ observers: WorkspaceTabStoreMutationObserver?...
) -> WorkspaceTabStoreMutationObserver {
  { notification in
    for observer in observers {
      observer?(notification)
    }
  }
}
```

Modify `CommandRoutingRuntime` in `CommandRoutingLaunchBootstrap.swift` to keep the registry privately, expose descriptor lookup, and carry the central action-observation suppressor used by every production dispatch path:

```swift
typealias ActionObservationSuppressor =
  @MainActor (ActionID, () -> ActionDispatchResult) -> ActionDispatchResult

struct CommandRoutingRuntime {
  private let registry: ActionRegistry
  private let sessionObservationSuppressor: ActionObservationSuppressor?
  let shortcutMap: EffectiveShortcutMap
  let router: ShortcutRouter
  let dispatcher: ActionDispatcher
  let keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator
  let diagnostics: [ShortcutResolutionDiagnostic]
  let conflictDiagnostics: [ShortcutConflictDiagnostic]

  init(
    registry: ActionRegistry,
    sessionObservationSuppressor: ActionObservationSuppressor? = nil,
    shortcutMap: EffectiveShortcutMap,
    router: ShortcutRouter,
    dispatcher: ActionDispatcher,
    keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator,
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic]
  ) {
    self.registry = registry
    self.sessionObservationSuppressor = sessionObservationSuppressor
    self.shortcutMap = shortcutMap
    self.router = router
    self.dispatcher = dispatcher
    self.keyboardDispatchDeduplicator = keyboardDispatchDeduplicator
    self.diagnostics = diagnostics
    self.conflictDiagnostics = conflictDiagnostics
  }

  func descriptor(for actionID: ActionID) -> ActionDescriptor? {
    registry.descriptor(for: actionID)
  }

  func dispatchSuppressingActionMediatedObservations(
    _ request: ActionRequest,
    perform dispatch: () -> ActionDispatchResult
  ) -> ActionDispatchResult {
    guard let sessionObservationSuppressor else {
      return dispatch()
    }
    return sessionObservationSuppressor(request.id, dispatch)
  }
}
```

Update the existing construction site to pass `registry: registry` and, after the `SessionPersistenceCoordinator` exists, pass:

```swift
sessionObservationSuppressor: { actionID, dispatch in
  sessionPersistenceCoordinator.withActionMediatedObservationSuppression(
    for: actionID,
    perform: dispatch
  )
}
```

Also update manual test constructors that instantiate `CommandRoutingRuntime` directly, including `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`, so they pass an `ActionRegistry` instead of silently losing descriptor lookup coverage. Tests that do not exercise session persistence may pass `sessionObservationSuppressor: nil`.

- [ ] **Step 7: Expose coordinator on IbudoRuntime**

Modify `IbudoRuntime` in `RuntimeLaunchBootstrap.swift`:

```swift
let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
```

Add it to the initializer, and create it after `workspaceTabStore` exists but before `ActionRegistry.builtIns(...)` is called. The reset action handler added in Task 9 depends on this ordering.

```swift
let sessionPersistenceCoordinator = SessionPersistenceCoordinator(
  sessionStore: SessionStore(database: database),
  workspaceTabStore: workspaceTabStore,
  windowMetadataProvider: windowMetadataProvider,
  scheduler: sessionPersistenceScheduler,
  activityEventStore: activityEventStore,
  runtimeTraceRecorder: runtimeTraceRecorder
)
```

Add `windowMetadataProvider`, `sessionPersistenceScheduler`, `activityEventStore`, and `runtimeTraceRecorder` to `RuntimeLaunchBootstrap.runtime(...)` as needed, with production-safe defaults for optional values. Do not replace this initializer shape in later tasks when adding metadata/layout hooks.

- [ ] **Step 8: Compose the production dispatch and store-mutation observers**

In `IbudoApp.swift`, compose the existing workspace-tab projection observers with the session persistence observers before passing them to `RuntimeLaunchBootstrap.runtime(...)`:

```swift
var initializedRuntime: IbudoRuntime?
let observeSessionPersistence = makeSessionPersistenceDispatchObserver {
  initializedRuntime
}
let observeDispatch = composeActionPostDispatchObservers(
  observeWorkspaceTabDispatch,
  observeSessionPersistence
)
let observeWorkspaceTabProjectionMutation = makeWorkspaceTabStoreMutationObserver(
  projectionProvider: { workspaceTabActionContextProjection }
)
let observeWorkspaceTabMutationPersistence =
  makeSessionPersistenceWorkspaceTabMutationObserver {
    initializedRuntime
  }
let observeWorkspaceTabMutation = composeWorkspaceTabStoreMutationObservers(
  observeWorkspaceTabProjectionMutation,
  observeWorkspaceTabMutationPersistence
)
initializedRuntime = try RuntimeLaunchBootstrap.runtime(
  ...,
  postDispatchObserver: observeDispatch,
  workspaceTabMutationObserver: observeWorkspaceTabMutation,
  ...
)
```

Add `composeActionPostDispatchObservers` in `IbudoAppDispatchSupport.swift`:

```swift
@MainActor
func composeActionPostDispatchObservers(
  _ observers: ActionPostDispatchObserver?...
) -> ActionPostDispatchObserver {
  { request, result in
    for observer in observers {
      observer?(request, result)
    }
  }
}
```

Route every production dispatch through `CommandRoutingRuntime.dispatchSuppressingActionMediatedObservations(...)` before it enters the Bonsplit surface. Update `CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(...)`:

```swift
let result = runtime.dispatchSuppressingActionMediatedObservations(request) {
  RuntimeLaunchBootstrap.dispatchWithTrace(
    request,
    context: context,
    runtime: runtime,
    source: source,
    tracing: tracing
  )
}
postDispatchObserver?(request, result)
```

Wrap the confirmed retry in the same function; this is the dispatch that performs confirmation-gated mutations such as confirmed `pane.close`:

```swift
let confirmedResult = runtime.dispatchSuppressingActionMediatedObservations(request) {
  RuntimeLaunchBootstrap.dispatchWithTrace(
    request,
    context: context,
    runtime: runtime,
    source: source,
    confirmation: .confirmed(prompt.id),
    tracing: tracing
  )
}
postDispatchObserver?(request, confirmedResult)
return confirmedResult
```

Update the command-palette dispatch closure in `RuntimeLaunchBootstrap.runtime(...)` the same way:

```swift
let result = traceDependencies.commandRoutingRuntime
  .dispatchSuppressingActionMediatedObservations(request) {
    dispatchWithTrace(
      request,
      context: context,
      runtime: traceDependencies.commandRoutingRuntime,
      source: "command_palette",
      confirmation: confirmation,
      tracing: traceContext
    )
  }
traceDependencies.postDispatchObserver?(request, result)
```

Update direct `IbudoApp.swift` call sites, such as workspace-tab strip dispatch, to use the same central method:

```swift
let result = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
  RuntimeLaunchBootstrap.dispatchWithTrace(
    request,
    context: context,
    runtime: runtime.commandRoutingRuntime,
    source: "workspace_tab_strip",
    tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
  )
}
observeDispatch(request, result)
```

The runtime-level tests from Step 1 must verify rows are written after a real dispatch without calling `flush()`, and that `pane.split_right` and `pane.focus` each produce exactly one `storage.session.write` through:

- direct app dispatch,
- command-palette dispatch,
- shortcut dispatch through `CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(...)`.
- confirmed `pane.close` through `CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(...)` after accepting the prompt.
- representative layout-mutating pane actions from each family: one `pane.move_*`, `pane.reorder_in_slot`, `pane.move_to_slot`, and `pane.split_with_pane`.
- at least one workspace-tab navigation action from `workspace_tab.next`, `workspace_tab.previous`, or `workspace_tab.goto`.
- terminal-exit structural mutations through `workspaceTabMutationObserver`, covering close workspace tab, close pane, and replace pane, each with exactly one `storage.session.write` and no post-dispatch observer call.

If the Bonsplit surface emits a layout/focus callback during those command dispatches, the extra observed callback must be traced as `storage.session.write_skipped` with diagnostic code `action_mediated_observation`, not persisted as a second write.

In `IbudoApp.swift`, replace every direct post-dispatch call to `observeWorkspaceTabDispatch` with the composed observer. This includes the terminal focus dispatch callback, pane-surface dispatch callback, workspace-tab strip callback, and any other closure that invokes `RuntimeLaunchBootstrap.dispatchWithTrace(...)` directly. `RuntimeLaunchBootstrap.dispatchWithTrace(...)` does not own post-dispatch observation, so every caller must invoke `observeDispatch(request, result)` after dispatch.

Update `installNativeTabSelectionDispatch(...)` and `installNativeTabCreateDispatch(...)` in `IbudoAppDispatchSupport.swift` so their production dispatches also enter `commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(...)` before calling the composed post-dispatch observer. Extend `IbudoAppDispatchSupportSessionPersistenceTests` to prove a native-tab wrapper-originated action writes once and any wrapper-triggered store observation is traced/skipped as `action_mediated_observation` instead of causing a second snapshot write.

Audit `NativeWorkspaceTabWindowFactory.swift`. If `createNativeWorkspaceTabWindow(...)` remains a supported native-tab child-window path, route both its projection-backed and fallback `request.runtime.actionDispatcher.dispatch(...)` closures through `request.runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(...)` before calling `request.runtime.postDispatchObserver?(...)`, and add a focused component/app-host assertion for a native child-window tab-strip action. If current code proves the factory is dead or unreachable, document that evidence in this task's implementation notes instead of leaving the dispatch path ambiguous.

Update `TerminalExitRouter.swift` so every successful terminal-exit policy that changes workspace structure publishes a `WorkspaceTabStoreMutationNotification` to the composed `workspaceTabMutationObserver`:

- close workspace tab after `store.closeTab(...)` succeeds;
- close exited pane after either `surface.performClose(...)` or fallback `store.closePaneContent(...)` succeeds;
- replace exited terminal after `store.replaceExitedTerminalWithFreshTerminal(...)` succeeds.

Do not publish a durable store-mutation notification for SSH exits ignored by policy, rejected last-tab closes, surface-sync diagnostics without a structural store change, process-exit Activity Events, or process report/status metadata by itself. Those remain diagnostics, not durable session payload.

- [ ] **Step 9: Run coordinator tests**

Run:

```bash
# Run the Swift command with elevated permissions per AGENTS.md.
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
```

Expected: pass.

---

### Task 7: Add Metadata And Layout Debounced Persistence Hooks

**Files:**

- Modify: `Ibudo/TerminalMetadataCoordinator.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/AppDiagnosticsBootstrap.swift`
- Modify: `IbudoAppShell/Lifecycle/AppDelegate.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `IbudoTests/TerminalMetadataCoordinatorTests.swift`

- [ ] **Step 1: Add failing metadata debounce test**

Extend `SessionPersistenceCoordinatorTests`:

```swift
func testTerminalMetadataChangeSchedulesDebouncedWrite() throws {
  let database = try StorageTestFixture.migratedDatabase()
  let sessionStore = SessionStore(database: database)
  let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
  let scheduler = TestSessionPersistenceScheduler()
  let coordinator = SessionPersistenceCoordinator(
    sessionStore: sessionStore,
    workspaceTabStore: workspaceStore,
    projection: SessionSnapshotProjection(),
    scheduler: scheduler
  )

  coordinator.scheduleDebouncedWrite(reason: "terminal.metadata.cwd_changed")
  XCTAssertTrue(try sessionStore.currentSessionRows().workspaceTabs.isEmpty)

  try scheduler.runScheduled()

  XCTAssertEqual(try sessionStore.currentSessionRows().workspaceTabs.count, 1)
}
```

Reuse the `TestSessionPersistenceScheduler` test double introduced in Task 6.
Also extend `TerminalMetadataCoordinatorTests` with callback-spy coverage for all accepted metadata paths:

- Accepted reported cwd invokes `onSessionMetadataChanged` only when `WorkspaceTabStore.recordTerminalReportedCWD(...)` returns `true`.
- Accepted title flush invokes `onSessionMetadataChanged` only when `WorkspaceTabStore.recordTerminalProgramTitle(...)` returns `true`.
- Accepted shell-integration status changes invoke `onSessionMetadataChanged` only when `WorkspaceTabStore.recordTerminalShellIntegrationStatus(...)` returns `true`.
- Rejected metadata, stale pane IDs, missing panes, and non-terminal panes do not invoke the callback and do not schedule a session write.

- [ ] **Step 2: Use the existing coordinator debounce API**

`SessionPersistenceScheduling`, `SessionPersistenceDispatchScheduler`, `scheduleDebouncedWrite(reason:)`, `flushScheduledWrite(reason:generation:)`, and `flushForAppTermination()` are introduced with the coordinator in Task 6. In this task, do not redefine the scheduler or replace the coordinator initializer. Only wire the callbacks that call those existing APIs.

- [ ] **Step 3: Wire terminal metadata callback**

Modify `TerminalMetadataCoordinator` initializer:

```swift
private let onSessionMetadataChanged: () -> Void

init(
  ...,
  onSessionMetadataChanged: @escaping () -> Void = {},
  ...
) {
  ...
  self.onSessionMetadataChanged = onSessionMetadataChanged
}
```

Call `onSessionMetadataChanged()` after accepted cwd changes, accepted title flushes, and accepted shell-integration status changes only when the store reports an actual terminal-context mutation:

```swift
if workspaceTabStore.recordTerminalReportedCWD(acceptedCWD, for: paneContentID) {
  terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
    snapshot.reportedCWD = acceptedCWD
  }
  onSessionMetadataChanged()
  recordTrace("terminal.metadata.cwd_changed", paneContentID: paneContentID)
} else {
  recordTrace(
    "terminal.metadata.cwd_ignored",
    paneContentID: paneContentID,
    metadataAttributes: ["terminal_metadata_ignore_reason": "pane_not_found"]
  )
}
```

Apply the same mutation gate to title flushes and shell-integration status changes:

```swift
guard workspaceTabStore.recordTerminalProgramTitle(
  pending.title,
  for: paneContentID,
  acceptedAt: acceptedAt
) else {
  return
}
onSessionMetadataChanged()
```

```swift
guard workspaceTabStore.recordTerminalShellIntegrationStatus(status, for: paneContentID) else {
  return
}
onSessionMetadataChanged()
```

- [ ] **Step 4: Wire layout geometry and focus callbacks**

Modify `WorkspaceTabActionContextProjection` surface construction to accept a new optional closure:

```swift
onSessionLayoutChanged: (() -> Void)?
onSessionFocusChanged: (() -> Void)?
```

Call it after `workspaceTabStore.applyBonsplitLayoutSnapshot(...)` returns `.applied` for geometry/layout callbacks. Use debounced persistence because divider movement is high-frequency, but route through `recordObservedLayoutMutation(reason:)` so command-mediated split/close actions can suppress the callback write while still writing once through the post-dispatch observer.

Call `onSessionFocusChanged()` after Bonsplit or surface callbacks update `WorkspaceTabStore` focus directly without command dispatch. Focus changes are durable session state, so use `recordObservedFocusMutation(reason: "pane.focus")` rather than a geometry debounce. Add component tests for both paths: focusing a pane through a direct Bonsplit surface callback without dispatch writes session rows, while dispatching `pane.focus` through the app dispatch wrapper writes exactly once.

- [ ] **Step 5: Wire callbacks in RuntimeLaunchBootstrap**

When constructing `TerminalMetadataCoordinator`, pass:

```swift
onSessionMetadataChanged: {
  sessionPersistenceCoordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
}
```

When constructing `WorkspaceTabActionContextProjection` in `IbudoApp.swift`, pass:

```swift
onSessionLayoutChanged: {
  initializedRuntime?.sessionPersistenceCoordinator?.recordObservedLayoutMutation(
    reason: "pane.layout.geometry"
  )
},
onSessionFocusChanged: {
  initializedRuntime?.sessionPersistenceCoordinator?.recordObservedFocusMutation(
    reason: "pane.focus"
  )
}
```

- [ ] **Step 6: Wire window metadata capture**

In `IbudoApp.swift`, provide a `windowMetadataProvider` closure to `RuntimeLaunchBootstrap.runtime(...)`:

```swift
windowMetadataProvider: {
  SessionWindowMetadata(nsWindow: NSApp.mainWindow ?? NSApp.keyWindow)
}
```

Observe `NSWindow.didMoveNotification`, `NSWindow.didResizeNotification`, `NSWindow.didMiniaturizeNotification`, `NSWindow.didDeminiaturizeNotification`, and fullscreen transition notifications for the main Ibudo window. Schedule debounced persistence with reason `window.metadata` after accepted changes. Add a component test that injects a non-nil `windowMetadataProvider`, calls `writeNow(reason: "window.metadata")`, and verifies `session_windows.payload` contains frame/fullscreen/miniaturized values.

- [ ] **Step 7: Wire app quit flush**

Add a termination callback to `AppDelegate`:

```swift
public var onApplicationWillTerminate: (() -> Void)?

public func applicationWillTerminate(_ notification: Notification) {
  recorder.record(.appWillTerminate)
  onApplicationWillTerminate?()
}
```

In `IbudoApp.swift`, set the callback after runtime initialization:

```swift
appDelegate.onApplicationWillTerminate = {
  initializedRuntime?.sessionPersistenceCoordinator?.flushForAppTermination()
}
```

Route flush errors through `storage.session.write_failed`; do not silently drop them. Add a focused test that schedules a debounced write, invokes the termination callback, and verifies rows are written.

- [ ] **Step 8: Run coordinator tests**

Run:

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalMetadataCoordinatorTests'
```

Expected: pass.

---

### Task 8: Wire App Startup Planning Without Applying Restore

**Files:**

- Create: `Ibudo/AppSessionRestoreBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/IbudoAppSessionRestoreTests.swift`
- Modify: `project.yml`

- [ ] **Step 1: Add startup planning tests**

Create component tests proving `AppSessionRestoreBootstrap.plan(...)` reads `session_*` rows, validates and compacts the structural plan, records restore diagnostics with row/tab/pane/layout/warning counts, and preserves saved rows when `session.restore_on_startup = "empty"`. These tests must not launch a child app, write restore inspection JSON, apply saved window metadata during app launch, or assert terminal runtime entries for restored pane IDs.

- [ ] **Step 2: Implement startup planning helper**

Create `AppSessionRestoreBootstrap.plan(...)` to read `SessionStore.currentSessionRows()`, run `SessionRestorePlanner`, trace `storage.session.restore_plan`/`storage.session.restore_pruned`/`storage.session.restore_recovered_default`, and append Activity Events for warnings that affect future restored state. Do not add runtime seeding or app-entrypoint restore application in `.02`.

- [ ] **Step 3: Wire planning into `IbudoApp` without applying it**

After storage and configuration bootstrap, call `AppSessionRestoreBootstrap.plan(...)` for diagnostics and `.03` handoff. `RuntimeLaunchBootstrap` must still create the fresh default `WorkspaceTabStore` in `.02`. Do not add restore-application environment overrides, child-process relaunch tests, terminal runtime entries for restored pane IDs, or saved-window application during app launch. Production-path evidence for this task is the tested `AppSessionRestoreBootstrap.plan(...)` helper plus normal/debug app target builds that compile the `IbudoApp.swift` call site; do not claim child-app relaunch behavior in `.02`.

If planning observes preexisting `session_*` rows, enter `SessionPersistenceCoordinator.beginStartupPreservingSavedSessionRows()` before wiring metadata, layout, focus, or window callbacks. The coordinator remains in this state until the first successful durable user action writes a replacement snapshot, or until a confirmed reset succeeds. Startup preservation must also be active when `session.restore_on_startup = "empty"` leaves rows inspectable.

- [ ] **Step 4: Update target membership**

Add `IbudoTests/IbudoAppSessionRestoreTests.swift` to `IbudoComponentTests`, exclude it from `IbudoUnitTests`, then run `just generate`.

- [ ] **Step 5: Run startup planning tests**

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppSessionRestoreTests'
```

Expected: pass.

---

### Task 9: Add Reset API Coverage And Diagnostics Events

**Files:**

- Modify: `Ibudo/AppSessionRestoreBootstrap.swift`
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/IbudoAppSessionRestoreTests.swift`
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`

- [ ] **Step 1: Add reset coordinator test**

Extend `SessionPersistenceCoordinatorTests`:

Keep reset invariants split:

- Raw `SessionStore.resetSessionRestore()` is covered in SwiftPM storage tests and must only clear `session_*` rows while preserving non-session table row counts, including `activity_events`.
- `SessionPersistenceCoordinator.resetSessionRestore()` models the user-triggered diagnostics reset path. Its tests may call the coordinator directly as a harness, but they are proving reset action behavior: reset rows are cleared, generic autosave is suppressed, and success/failure Activity Events are recorded.

```swift
func testUserTriggeredResetClearsOnlySessionRowsThroughCoordinator() throws {
  let database = try StorageTestFixture.migratedDatabase()
  let sessionStore = SessionStore(database: database)
  let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
  let coordinator = SessionPersistenceCoordinator(
    sessionStore: sessionStore,
    workspaceTabStore: workspaceStore
  )
  coordinator.scheduleWrite(reason: "test")
  try coordinator.flush()

  try coordinator.resetSessionRestore()

  let rows = try sessionStore.currentSessionRows()
  XCTAssertTrue(rows.windows.isEmpty)
  XCTAssertTrue(rows.workspaceTabs.isEmpty)
  XCTAssertTrue(rows.paneTabs.isEmpty)
  XCTAssertTrue(rows.layoutSnapshots.isEmpty)
}

func testResetActionDispatchDoesNotRepopulateSessionRows() throws {
  let database = try StorageTestFixture.migratedDatabase()
  let sessionStore = SessionStore(database: database)
  try sessionStore.replaceCurrentSession(
    try SessionRestoreFixture.validTwoTabRows(),
    updatedAt: Date(timeIntervalSince1970: 1)
  )
  var runtime: IbudoRuntime?
  let observer = makeSessionPersistenceDispatchObserver {
    runtime
  }
  runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    postDispatchObserver: observer,
    workspaceTabIDGenerator: .deterministic(prefix: "tab")
  )
  let currentRuntime = try XCTUnwrap(runtime)

  let request = ActionRequest(id: "diagnostics.reset_session_restore")
  let promptResult = currentRuntime.actionDispatcher.dispatch(
    request,
    context: currentRuntime.currentActionContext()
  )
  XCTAssertEqual(
    promptResult,
    .requiresConfirmation(ActionConfirmationPrompt(
      id: "reset-session-restore",
      title: "Reset Session Restore",
      message: "Clear saved session restore state?",
      destructive: true
    ))
  )

  let result = currentRuntime.actionDispatcher.dispatch(
    request,
    context: currentRuntime.currentActionContext(),
    confirmation: .confirmed("reset-session-restore")
  )
  XCTAssertEqual(
    result,
    .succeeded(ActionDispatchReceipt(actionID: "diagnostics.reset_session_restore"))
  )
  currentRuntime.postDispatchObserver?(request, result)

  let rows = try sessionStore.currentSessionRows()
  XCTAssertTrue(rows.windows.isEmpty)
  XCTAssertTrue(rows.workspaceTabs.isEmpty)
  XCTAssertTrue(rows.paneTabs.isEmpty)
  XCTAssertTrue(rows.layoutSnapshots.isEmpty)
}

func testUserTriggeredResetFailureRecordsActivityEvent() throws {
  let database = try StorageTestFixture.migratedDatabase()
  let failingStore = ThrowingSessionPersistenceStore(
    resetError: SessionPersistenceTestError.resetFailed
  )
  let activityStore = ActivityEventStore(database: database)
  let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
  let coordinator = SessionPersistenceCoordinator(
    sessionStore: failingStore,
    workspaceTabStore: workspaceStore,
    activityEventStore: activityStore
  )

  XCTAssertThrowsError(try coordinator.resetSessionRestore())
  let failures = try activityStore.recent(
    limit: 10,
    filter: ActivityEventFilter(category: .storage, status: .failed)
  )
  XCTAssertEqual(failures.filter { $0.draft.eventType == "storage.session.reset" }.count, 1)
}

func testUserTriggeredResetSuccessRecordsActivityEvent() throws {
  let database = try StorageTestFixture.migratedDatabase()
  let sessionStore = SessionStore(database: database)
  let activityStore = ActivityEventStore(database: database)
  let workspaceStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
  let coordinator = SessionPersistenceCoordinator(
    sessionStore: sessionStore,
    workspaceTabStore: workspaceStore,
    activityEventStore: activityStore
  )

  try coordinator.resetSessionRestore()
  let successes = try activityStore.recent(
    limit: 10,
    filter: ActivityEventFilter(category: .storage, status: .succeeded)
  )
  XCTAssertEqual(successes.filter { $0.draft.eventType == "storage.session.reset" }.count, 1)
}
```

If `SessionPersistenceCoordinator` still depends on concrete `SessionStore`, introduce an internal `SessionPersistenceStore` protocol for the coordinator dependency before adding the failure test:

```swift
@MainActor
protocol SessionPersistenceStore {
  func replaceCurrentSession(_ snapshot: SessionRowSnapshot, updatedAt: Date) throws
  func resetSessionRestore() throws
}

extension SessionStore: SessionPersistenceStore {}
```

Keep tests that inspect rows backed by a real `SessionStore`; use `ThrowingSessionPersistenceStore` only for the reset failure branch.

Add the private test double in `SessionPersistenceCoordinatorTests.swift`:

```swift
enum SessionPersistenceTestError: Error {
  case resetFailed
}

@MainActor
private final class ThrowingSessionPersistenceStore: SessionPersistenceStore {
  private let resetError: Error

  init(resetError: Error) {
    self.resetError = resetError
  }

  func replaceCurrentSession(_ snapshot: SessionRowSnapshot, updatedAt: Date) throws {
  }

  func resetSessionRestore() throws {
    throw resetError
  }
}
```

- [ ] **Step 2: Wire activity/tracing hooks for reset, writes, and restore warnings**

Use the `SessionPersistenceCoordinator` initializer parameters introduced in Task 6:

```swift
activityEventStore: ActivityEventStore? = nil,
runtimeTraceRecorder: RuntimeTraceRecorder? = nil
```

On reset success, append an Activity Event:

```swift
ActivityEventDraft(
  category: .storage,
  eventType: "storage.session.reset",
  severity: .info,
  status: .succeeded,
  summary: "Session restore reset"
)
```

On reset failure, append an Activity Event before rethrowing or returning the action failure:

```swift
ActivityEventDraft(
  category: .storage,
  eventType: "storage.session.reset",
  severity: .error,
  status: .failed,
  summary: "Session restore reset failed"
)
```

Implement reset event recording inside `SessionPersistenceCoordinator.resetSessionRestore()` so direct coordinator tests and the action handler share the same success/failure behavior:

```swift
func resetSessionRestore() throws {
  pendingWriteReason = nil
  do {
    try sessionStore.resetSessionRestore()
    finishStartupPreservation()
    traceResetSuccess()
    appendResetActivity(status: .succeeded, severity: .info)
  } catch {
    traceResetFailure(error)
    appendResetActivity(status: .failed, severity: .error)
    throw error
  }
}
```

On write failure, trace `storage.session.write_failed` and keep the error for tests.

Reset must bypass generic autosave through the real command path:

- Add a `SessionRestoreDiagnosticActionHandlers` family in `IbudoCommands/BuiltInActions.swift` with `resetSessionRestore: ActionHandler` and `.unavailable`.
- Add a `sessionRestoreDiagnosticActions:` parameter to `ActionRegistry.builtIns(...)` and `BuiltInActions.descriptors(...)`; keep existing call sites source-compatible by defaulting to `.unavailable`.
- Add a `diagnostics.reset_session_restore` descriptor in `IbudoCommands/BuiltInActions.swift`.
- Give it `.mutatesSession`, a destructive confirmation requirement, and the existing diagnostics category.
- Use `ActionConfirmationPrompt(id: "reset-session-restore", title: "Reset Session Restore", message: "Clear saved session restore state?", destructive: true)` so dispatch and catalog tests assert the same prompt contract.
- Add `BuiltInActionCatalogSwiftPMTests` coverage that verifies the descriptor exists, carries `.mutatesSession`, and is confirmation-gated/destructive.
- Keep the descriptor dispatchable by ID, but not command-palette discoverable in `.02`. Do not use `ActionAvailability.hidden` for this because `ActionDispatcher` treats hidden actions as unavailable. Instead, add a local root-search exclusion for `diagnostics.reset_session_restore` in `ActionRootSearchSource` or an equivalent descriptor discoverability flag, and add a root-search test proving the row is absent while dispatcher tests still prove ID-based dispatch works.
- In `RuntimeLaunchBootstrap.runtime(...)`, create `SessionPersistenceCoordinator` before building the `ActionRegistry`, then pass a runtime-backed reset handler into `ActionRegistry.builtIns(...)`. The handler must require `.confirmed("reset-session-restore")`, then call `coordinator.suppressNextSessionMutationWrite(actionID: "diagnostics.reset_session_restore")` before `coordinator.resetSessionRestore()`, then return `.succeeded(ActionDispatchReceipt(actionID: "diagnostics.reset_session_restore"))`.

```swift
let sessionRestoreDiagnosticActions = SessionRestoreDiagnosticActionHandlers(
  resetSessionRestore: { request, _, confirmation in
    guard confirmation == .confirmed("reset-session-restore") else {
      return .requiresConfirmation(ActionConfirmationPrompt(
        id: "reset-session-restore",
        title: "Reset Session Restore",
        message: "Clear saved session restore state?",
        destructive: true
      ))
    }
    sessionPersistenceCoordinator.suppressNextSessionMutationWrite(actionID: request.id)
    do {
      try sessionPersistenceCoordinator.resetSessionRestore()
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    } catch {
      return .failed(ActionDispatchFailure(
        message: "Reset session restore failed.",
        diagnostic: ActionDispatchDiagnostic(
          actionID: request.id,
          domain: .system,
          severity: .error,
          recovery: .retryable,
          message: "Reset session restore failed.",
          diagnosticCode: "session_restore_reset_failed"
        )
      ))
    }
  }
)
```

Add `sessionRestoreDiagnosticActions: sessionRestoreDiagnosticActions` to the existing `ActionRegistry.builtIns(...)` call that already passes `shellActions`, store-backed workspace-tab actions, store-backed pane actions, and `terminalConfigActions`.

- Add a component test that dispatches `diagnostics.reset_session_restore` through `runtime.actionDispatcher` with the production `postDispatchObserver`, not by calling `recordDispatch(...)` directly. After the dispatch observer runs, `session_windows`, `session_workspace_tabs`, `session_pane_tabs`, and `session_layout_snapshots` must remain empty.
- Add a component test that dispatches `diagnostics.reset_session_restore` with `.confirmed("wrong-id")` and verifies `session_*` rows remain intact and no successful `storage.session.reset` Activity Event is recorded.
- Add a component test that dispatches `diagnostics.reset_session_restore` through a throwing reset handler and verifies a failed `storage.session.reset` Activity Event is recorded before the failed action result is returned.
- Add a reset contract test proving user-authored title overrides are not stored only in resettable `session_*` rows. If this task introduces durable title override restore, it must first add non-resettable title storage and prove reset preserves it; otherwise title-override restore remains deferred.
- Add a component or command-palette/root-search test that builds rows from the real registry and verifies no `action:diagnostics.reset_session_restore` row appears.
- Add command/keymap tests proving `diagnostics.reset_session_restore` has no default keymap binding and is absent from generated keymap templates.
- Add app/menu tests or static command-registration checks proving no native menu, titlebar, or app-shell command route exposes `diagnostics.reset_session_restore` in `.02`.
- Add a static reset-boundary contract check over `SessionStore`, `SessionPersistenceCoordinator`, and the reset action handler proving the reset path does not import or reference configuration stores, keymap stores, Keychain APIs, runtime trace file pruning, or runtime-log file ownership.
- Keep `storage.session.reset` as the trace/event type, not the action ID.

In `AppSessionRestoreBootstrap`, emit restore diagnostics from `SessionRestorePlan.warnings`:

- Trace `storage.session.restore_plan` for every startup restore plan with row counts, tab count, pane count, layout count, mode, and warning count.
- Trace `storage.session.restore_pruned` when panes/tabs/layout records are dropped or rewritten.
- Trace `storage.session.restore_recovered_default` when planning falls back to a default tab or default layout.
- Append `ActivityEventDraft(category: .storage, ...)` for visible restore warnings such as unsupported payload versions, pruned panes, invalid layout recovery, and default-session fallback.

Extend `IbudoAppSessionRestoreTests` with invalid-row fixtures that assert both trace lines and Activity Events are recorded.

- [ ] **Step 3: Run reset and coordinator tests**

Run:

```bash
# Run the Swift command with elevated permissions per AGENTS.md.
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ActionRootSearchSourceSwiftPMTests
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppSessionRestoreTests'
```

Expected: pass.

---

### Task 10: Final Verification

**Files:**

- Verify all files changed by Tasks 1-9.
- Verify `project.yml` and the generated Xcode project include every new component and integration test file.

Run Swift/Xcode commands according to the project policy in `AGENTS.md`: every direct `swift`, `xcodebuild`, `xcodegen`, and `just` recipe that wraps them must run with elevated permissions. Use the repo `justfile` recipes where available so shared DerivedData, serial XCTest flags, and `-enableCodeCoverage NO` are preserved. Focused raw `swift test --filter ...` commands are iteration checks; final broad SwiftPM coverage must use `just swiftpm-test`.

- [ ] **Step 1: Generate the Xcode project**

Run:

```bash
just generate
```

Expected: XcodeGen completes without errors.

- [ ] **Step 2: Run focused SwiftPM suites**

Run:

```bash
# Run each command with elevated permissions per AGENTS.md.
swift test --filter IbudoStorageSwiftPMTests.SessionStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ActionRootSearchSourceSwiftPMTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeRegistryTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeConfigReloadTests
```

Expected: all pass.

- [ ] **Step 3: Run broad SwiftPM coverage**

Run:

```bash
just swiftpm-test
```

Expected: pass.

- [ ] **Step 4: Run focused component and app-host suites**

Run:

```bash
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppSessionRestoreTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalMetadataCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
```

Expected: all pass.

- [ ] **Step 5: Verify generated project includes new component tests**

Run:

```bash
rg 'SessionRestorePlannerTests|SessionSnapshotProjectionTests|SessionPersistenceCoordinatorTests|IbudoAppDispatchSupportSessionPersistenceTests|RuntimeLaunchBootstrapSessionRestoreTests|IbudoAppSessionRestoreTests|SessionRestoreFixture' Ibudo.xcodeproj/project.pbxproj
```

Expected: all new component tests and support files are present in the generated project. Confirm `SessionRestoreFixture.swift` appears in component target membership. Confirm `project.yml` excludes component-only files from `IbudoUnitTests`.

- [ ] **Step 6: Run broader component suite**

Run:

```bash
just component-test
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 7: Run broader unhosted unit suite**

Run:

```bash
just unit-test
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 8: Run focused workspace-tab command-side-effect coverage**

Run:

```bash
just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/WorkspaceTabActionTests'
```

Expected: pass without changing command descriptor side-effect expectations solely for durable persistence. Workspace-tab durable persistence is covered by the coordinator/app-dispatch tests and the explicit durable-session policy; pane command side-effect expectations are covered by the SwiftPM command catalog tests in Step 2 and the coordinator/app-dispatch component tests in Step 4.

- [ ] **Step 9: Run broader integration suite**

Run:

```bash
just integration-test
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 10: Build the production and debug apps**

Run:

```bash
just build
just build-debug-app
```

Expected: both builds report `** BUILD SUCCEEDED **`. This catches app-target wiring that `IbudoComponentTests` intentionally excludes, including `IbudoApp.swift` startup planning wiring in both the normal `Ibudo` target and the debug app target.

- [ ] **Step 11: Inspect SQLite session rows after deterministic structural dispatches**

Use the deterministic harness test from Task 6 to create at least two workspace tabs and a split layout, flush any pending writes, and preserve the same database file for direct inspection. Do not rely on manual UI interaction. Run:

```bash
inspection_db="$HOME/Library/Developer/Xcode/DerivedData/ibudo-dev/session-restore-02-inspection.sqlite"
rm -f "$inspection_db"
IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL="$inspection_db" \
  just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests/testSQLiteInspectionHarnessWritesRowsAtConfiguredDatabaseURL'
sqlite3 "$inspection_db" \
  'select count(*) from session_windows;
   select count(*) from session_workspace_tabs;
   select count(*) from session_pane_tabs;
   select count(*) from session_layout_snapshots;
   select workspace_tab_id, layout_version, substr(payload, 1, 200)
     from session_layout_snapshots
    order by workspace_tab_id;'
```

Expected: non-zero row counts for all four session tables after structural actions, plus inspectable layout snapshot rows with workspace tab IDs, layout versions, and bounded payload previews.

Also verify the existing storage summary API reports matching non-zero `session_*` row counts through `DatabaseSummaryStore.summary(...)` in `testSQLiteInspectionHarnessWritesRowsAtConfiguredDatabaseURL`; direct SQLite inspection alone is not enough for this task's inspectability evidence. Remove `$inspection_db` after recording completion evidence unless the test failed and the file is needed for debugging.

- [ ] **Step 12: Verify implementation-gated review checks**

Before writing completion evidence, verify the review-gated behavior that could only be confirmed after implementation:

- Runtime startup still creates the fresh default store and does not seed restored tabs, apply saved window metadata, create terminal runtime entries for restored pane IDs, or launch terminal/SSH processes.
- Real structural mutation dispatch paths write exactly once across direct app dispatch, command palette dispatch, shortcut dispatch, confirmed retry dispatch, native-tab wrappers, and terminal-exit store mutations.
- Terminal-exit close workspace tab, close pane, and replace pane policies each write exactly one session snapshot through the workspace-tab mutation observer path.
- The terminal-exit persistence evidence does not include process report/status diagnostics as session payload; those remain trace/activity diagnostics only.
- SQLite inspection and `DatabaseSummaryStore.summary(...)` both report non-zero `session_*` rows after deterministic structural actions; raw SQLite inspection alone is not enough.
- Sidebar state persistence matches real runtime behavior. If implementation finds a user-facing path that mutates sidebar visibility, mode, or width, that path must schedule/write durable session state and have focused test coverage. If no such user-facing mutation path exists in `.02`, record that code-path evidence in the completion note.
- `diagnostics.reset_session_restore` remains dispatchable by action ID but absent from command-palette/root-search rows, default keymaps, and menu/native routes, clears only session tables, does not repopulate rows through autosave, and records reset success/failure Activity Events.

### Task 11: Record Completion Evidence

**Files:**

- Create: `docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Write completion evidence**

Create `docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md` after Task 10 passes. Include:

- The exact focused and broad verification commands that ran, with pass/fail results.
- SQLite row-count inspection for `session_windows`, `session_workspace_tabs`, `session_pane_tabs`, and `session_layout_snapshots`, plus layout snapshot payload evidence using `workspace_tab_id`, `layout_version`, and a bounded payload preview.
- `DatabaseSummaryStore.summary(...)` row-count evidence for the same `session_*` tables.
- `storage.session.write` trace evidence asserting `window_row_count`, `workspace_tab_count`, `pane_count`, `layout_count`, `warning_count`, status, and diagnostic-code behavior where applicable.
- Component restore-planning evidence showing valid persisted rows produce a compacted `SessionRestorePlan`, invalid rows are pruned or recovered with diagnostics, startup planning does not rewrite saved rows, and runtime bootstrap still uses the fresh default store in `.02`.
- Focused component/app-host evidence showing exactly one write for action-mediated `pane.split_right`, `pane.focus`, confirmed `pane.close`, representative `pane.move_*`, `pane.reorder_in_slot`, `pane.move_to_slot`, and `pane.split_with_pane` mutations across palette/shortcut/direct dispatch where applicable.
- Focused terminal-exit evidence showing exactly one durable write for close workspace tab, close pane, and replace pane policies through the workspace-tab mutation observer path, with process report/status diagnostics excluded from persisted session payload.
- Sidebar-state evidence from implementation: either focused persistence coverage for any user-facing sidebar visibility/mode/width mutation path found during implementation, or code-path evidence that no such user-facing mutation path exists in `.02`.
- Reset evidence showing raw `SessionStore.resetSessionRestore()` only clears `session_*` rows, `DatabaseSummaryStore.summary(...)` row counts for every non-session table in `DatabaseSummaryStore.defaultKnownTables` are unchanged before/after reset, config/keymap/keychain/runtime-log paths are untouched by the reset API and static reset-boundary check, `diagnostics.reset_session_restore` did not repopulate session rows through generic autosave, reset success records a succeeded `storage.session.reset` Activity Event, and reset failure records a failed `storage.session.reset` Activity Event.
- Reset discoverability evidence showing `diagnostics.reset_session_restore` is dispatchable by action ID and remains absent from command-palette/root-search rows, default keymaps, and menu/native routes.
- Any intentionally deferred `.03` behavior, especially fresh terminal/SSH launch from saved context.

- [ ] **Step 2: Update task completion tracker**

In `docs/specs/2026-06-02-ibudo-task-completion.md`, update only the `storage-restore.02` row after completion evidence exists:

```markdown
| `storage-restore.02` | Structural Session Persistence | Storage and Restore | Complete | `docs/specs/2026-06-19-ibudo-storage-restore-02-design.md`; `docs/plans/2026-06-19-ibudo-storage-restore-02.md`; `docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md` |
```

- [ ] **Step 3: Verify completion docs**

Run with elevated permissions where the command invokes project tooling:

```bash
rg -n 'storage-restore.02|2026-06-19-ibudo-storage-restore-02-completion' docs/specs/2026-06-02-ibudo-task-completion.md docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md
git diff --check -- docs/specs/2026-06-02-ibudo-task-completion.md docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md
```

Expected: the completion row links the design, plan, and completion evidence; no whitespace errors.

---

## Completion Criteria

- Structural session rows are written after successful durable-session actions selected by the explicit persistence policy.
- Workspace-tab selection and pane focus changes write durable session state without manual `flush()`, while maximize-only state remains excluded without changing existing command side-effect semantics.
- All app-local, command-palette, shortcut, and confirmed retry dispatch callbacks route through the composed persistence observer and central action-observation suppressor.
- Terminal-exit close workspace tab, close pane, and replace pane policies route successful structural store mutations through the composed workspace-tab mutation observer and write exactly one durable session snapshot.
- Terminal process report/status diagnostics remain trace/activity diagnostics and are not stored as durable session payload.
- Pending debounced writes are flushed on app quit and skipped while restore planning or startup preservation is active.
- Startup planning and `session.restore_on_startup = "empty"` do not rewrite existing `session_*` rows.
- Action-mediated Bonsplit split/focus/confirmed-close/move/reorder/move-to-slot/split-with-pane callbacks do not double-write beyond the durable-session post-dispatch write for direct app, command-palette, shortcut, or confirmed retry dispatch.
- Runtime bootstrap boundary tests prove `.02` does not seed `WorkspaceTabStore`, create terminal runtime entries for restored pane IDs, apply saved window metadata, or launch restored terminal/SSH processes from persisted rows.
- Restored workspace-tab ID allocation cannot collide with preserved stable IDs.
- Custom workspace-tab ID generators cannot cause an infinite collision loop after planning restored IDs.
- Valid restored layout snapshots preserve stable pane slot IDs; invalid-layout recovery replaces invalid slot IDs with deterministic recovery slot IDs and diagnostics.
- Saved layout and pane rows are inspectable in SQLite.
- Existing database summary APIs report the same `session_*` row counts used for SQLite inspection evidence.
- `storage.session.write` traces expose window, workspace-tab, pane, layout, and warning counts under the trace `attributes` object.
- Pane persistence positions follow layout tree leaf-slot order and per-slot content order.
- Best-effort window metadata is captured in `session_windows` but not applied at app startup until `.03`.
- Sidebar visibility/mode/width persistence is either covered for any real user-facing mutation path found during implementation, or the completion evidence records that no such user-facing mutation path exists in `.02`.
- Terminal metadata persistence is scheduled only when cwd/title/shell-integration store mutation succeeds; stale pane IDs and non-terminal panes do not schedule writes.
- Terminal environment overrides stored in SQLite are absent by default; any future named app-owned allowlist key must have projection and restore round-trip tests.
- Synthesized runtime environment keys such as `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, `IBUDO_PANE_INDEX`, and `IBUDO_SOCKET_PATH` are never persisted.
- Restored terminal contexts reset live shell-integration state to `.requested` in the structural plan for `.03`.
- Component planner tests build a validated structural restore plan without applying it through the app entrypoint.
- Restored focus history is pruned, deduplicated, and bounded to the existing focus-history limit.
- Restored display indexes compact while stable IDs remain meaningful.
- Generated fallback titles recompute to match compacted restored indexes; user-authored title overrides are not stored only in resettable `session_*` rows, and rename/clear-title actions remain outside durable session persistence unless non-resettable title storage is added first.
- Invalid records are pruned or recovered into a usable default layout with diagnostics.
- Reset clears only `session_*` rows and preserves all non-session SQLite row counts reported by `DatabaseSummaryStore.defaultKnownTables`.
- Reset code paths do not touch config, keymap, keychain, or runtime-log ownership boundaries.
- The real `diagnostics.reset_session_restore` action descriptor/handler cannot repopulate session rows through generic autosave immediately after reset.
- User-triggered reset success and failure both record `storage.session.reset` Activity Events.
- The real `diagnostics.reset_session_restore` action remains absent from command-palette/root-search rows, default keymaps, and menu/native routes in `.02`.
- Debounced metadata/window/layout writes coalesce repeated callbacks and trace superseded pending writes instead of writing once per callback.
- New component tests are present in the generated Xcode project and excluded from the wrong test target.
- Focused tests, broad SwiftPM coverage, broad component coverage, unhosted unit coverage, integration coverage, and both production/debug app builds from Task 10 pass.
- Completion evidence is written and `docs/specs/2026-06-02-ibudo-task-completion.md` marks `storage-restore.02` complete.

# Ibudo Storage Restore 01 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Ibudo's app-owned SQLite store, GRDB-backed migration runner, recovery path, database summary API, and narrow app-launch bootstrap.

**Architecture:** Create `IbudoStorage` as the first concrete storage target. Keep storage below views: the executable app may bootstrap storage at launch, but `IbudoAppShell` and SwiftUI views must not write SQLite directly. Use conservative initial tables and typed storage-facing models so later session, diagnostics, snippets, and cache tasks can add behavior without changing the bootstrap boundary.

**Tech Stack:** Swift 6, Xcode macOS project, XCTest, GRDB.swift v7.10.0, SQLite.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Use TDD for behavior changes: write the failing test, run it, implement, rerun.
- Keep `IbudoStorage` free of SwiftUI and AppKit.
- Use injected temp database paths in tests.
- Use the real Application Support path only for runtime verification.

## Files

- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Modify: `Ibudo/IbudoApp.swift`
- Create: `Ibudo/StorageLaunchBootstrap.swift`
- Modify: `IbudoAppShell/Lifecycle/AppLifecycleLogger.swift`
- Create: `IbudoStorage/AppDatabase.swift`
- Create: `IbudoStorage/DatabasePathResolver.swift`
- Create: `IbudoStorage/DatabaseBootstrapper.swift`
- Create: `IbudoStorage/DatabaseBootstrapResult.swift`
- Create: `IbudoStorage/DatabaseMigration.swift`
- Create: `IbudoStorage/MigrationRunner.swift`
- Create: `IbudoStorage/InitialSchemaMigration.swift`
- Create: `IbudoStorage/DatabaseRecovery.swift`
- Create: `IbudoStorage/DatabaseSummaryStore.swift`
- Create: `IbudoTests/Storage/DatabasePathResolverTests.swift`
- Create: `IbudoTests/Storage/DatabaseBootstrapperTests.swift`
- Create: `IbudoTests/Storage/MigrationRunnerTests.swift`
- Create: `IbudoTests/Storage/DatabaseRecoveryTests.swift`
- Create: `IbudoTests/Storage/DatabaseSummaryStoreTests.swift`
- Create after verification: `docs/specs/2026-06-02-ibudo-storage-restore-01-completion.md`
- Modify after verification: `docs/specs/2026-06-02-ibudo-task-completion.md`

## Task 1: Add GRDB And `IbudoStorage` Target

**Files:**

- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Create: `IbudoTests/Storage/DatabasePathResolverTests.swift`

- [ ] **Step 1: Add the failing storage import test**

```swift
import XCTest

@testable import IbudoStorage

final class DatabasePathResolverTests: XCTestCase {
  func testStorageModuleImports() {
    XCTAssertEqual("IbudoStorage", "IbudoStorage")
  }
}
```

- [ ] **Step 2: Wire the test file into `IbudoTests`**

Add `IbudoTests/Storage/DatabasePathResolverTests.swift` to the `IbudoTests` target in `Ibudo.xcodeproj/project.pbxproj`.

- [ ] **Step 3: Run the red test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-red-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: FAIL because `IbudoStorage` does not exist.

- [ ] **Step 4: Add GRDB package dependency**

Add Swift Package Manager dependency:

```text
url: https://github.com/groue/GRDB.swift.git
requirement: upToNextMajorVersion from 7.10.0
product: GRDB
```

Wire the `GRDB` product to `IbudoStorage`, not to `IbudoCore` or `IbudoAppShell`.

- [ ] **Step 5: Add the `IbudoStorage` target**

Create a macOS Swift framework target named `IbudoStorage`.

Target dependencies:

```text
IbudoCore
GRDB
Foundation
```

The target must not link:

```text
IbudoAppShell
SwiftUI
AppKit
WebKit
```

- [ ] **Step 6: Run the test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-target-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS for the import test.

## Task 2: Add Database Path Resolution

**Files:**

- Modify: `IbudoTests/Storage/DatabasePathResolverTests.swift`
- Create: `IbudoStorage/DatabasePathResolver.swift`

- [ ] **Step 1: Replace the import test with path resolver tests**

```swift
import XCTest

@testable import IbudoStorage

final class DatabasePathResolverTests: XCTestCase {
  func testProductionPathUsesApplicationSupportIbudoFolder() throws {
    let resolver = DatabasePathResolver.production()
    let url = try resolver.databaseURL()

    XCTAssertEqual(url.lastPathComponent, "ibudo.sqlite")
    XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Ibudo")
    XCTAssertTrue(url.path.contains("/Library/Application Support/"))
  }

  func testInjectedPathIsReturnedForTests() throws {
    let expectedURL = URL(fileURLWithPath: "/tmp/ibudo-storage-test.sqlite")
    let resolver = DatabasePathResolver.testing(databaseURL: expectedURL)

    XCTAssertEqual(try resolver.databaseURL(), expectedURL)
  }
}
```

- [ ] **Step 2: Run the red test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-path-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DatabasePathResolverTests
```

Expected: FAIL because `DatabasePathResolver` does not exist.

- [ ] **Step 3: Implement `DatabasePathResolver`**

```swift
import Foundation

public struct DatabasePathResolver {
  private let explicitDatabaseURL: URL?
  private let fileManager: FileManager

  public static func production(fileManager: FileManager = .default) -> DatabasePathResolver {
    DatabasePathResolver(explicitDatabaseURL: nil, fileManager: fileManager)
  }

  public static func testing(
    databaseURL: URL,
    fileManager: FileManager = .default
  ) -> DatabasePathResolver {
    DatabasePathResolver(explicitDatabaseURL: databaseURL, fileManager: fileManager)
  }

  private init(explicitDatabaseURL: URL?, fileManager: FileManager) {
    self.explicitDatabaseURL = explicitDatabaseURL
    self.fileManager = fileManager
  }

  public func databaseURL() throws -> URL {
    if let explicitDatabaseURL {
      return explicitDatabaseURL
    }

    let applicationSupportURL = try fileManager.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    )

    return applicationSupportURL
      .appendingPathComponent("Ibudo", isDirectory: true)
      .appendingPathComponent("ibudo.sqlite", isDirectory: false)
  }

  public func createDatabaseDirectoryIfNeeded() throws {
    let directoryURL = try databaseURL().deletingLastPathComponent()
    try fileManager.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: true
    )
  }
}
```

- [ ] **Step 4: Run the path tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-path-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DatabasePathResolverTests
```

Expected: PASS.

## Task 3: Add Migration Runner And Initial Schema

**Files:**

- Create: `IbudoTests/Storage/MigrationRunnerTests.swift`
- Create: `IbudoStorage/AppDatabase.swift`
- Create: `IbudoStorage/DatabaseMigration.swift`
- Create: `IbudoStorage/MigrationRunner.swift`
- Create: `IbudoStorage/InitialSchemaMigration.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add migration tests**

```swift
import XCTest

@testable import IbudoStorage

final class MigrationRunnerTests: XCTestCase {
  func testInitialMigrationCreatesExpectedTables() throws {
    let databaseURL = temporaryDatabaseURL()
    let appDatabase = try AppDatabase.open(at: databaseURL)
    let runner = MigrationRunner(migrations: [.initialSchema])

    let result = try runner.migrate(appDatabase)

    XCTAssertEqual(result.schemaVersion, 1)
    XCTAssertEqual(result.appliedMigrations.map(\.version), [1])
    XCTAssertTrue(try appDatabase.tableExists("schema_migrations"))
    XCTAssertTrue(try appDatabase.tableExists("session_windows"))
    XCTAssertTrue(try appDatabase.tableExists("snippets"))
    XCTAssertTrue(try appDatabase.tableExists("activity_events"))
    XCTAssertTrue(try appDatabase.tableExists("github_cache"))
  }

  func testMigrationRunsOnlyOnce() throws {
    let databaseURL = temporaryDatabaseURL()
    let appDatabase = try AppDatabase.open(at: databaseURL)
    let runner = MigrationRunner(migrations: [.initialSchema])

    _ = try runner.migrate(appDatabase)
    let secondResult = try runner.migrate(appDatabase)

    XCTAssertEqual(secondResult.schemaVersion, 1)
    XCTAssertEqual(secondResult.appliedMigrations, [])
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
```

- [ ] **Step 2: Wire the migration test into `IbudoTests`**

Add `IbudoTests/Storage/MigrationRunnerTests.swift` to the test target.

- [ ] **Step 3: Run the red migration tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-migration-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/MigrationRunnerTests
```

Expected: FAIL because migration types do not exist.

- [ ] **Step 4: Add `AppDatabase`**

```swift
import Foundation
import GRDB

public final class AppDatabase {
  let queue: DatabaseQueue

  private init(queue: DatabaseQueue) {
    self.queue = queue
  }

  public static func open(at databaseURL: URL) throws -> AppDatabase {
    try AppDatabase(queue: DatabaseQueue(path: databaseURL.path))
  }

  public func tableExists(_ tableName: String) throws -> Bool {
    try queue.read { db in
      try db.tableExists(tableName)
    }
  }
}
```

- [ ] **Step 5: Add migration models and runner**

```swift
import Foundation

public struct DatabaseMigration: Equatable {
  public let version: Int
  public let identifier: String
  public let statements: [String]

  public init(version: Int, identifier: String, statements: [String]) {
    self.version = version
    self.identifier = identifier
    self.statements = statements
  }
}

public struct MigrationResult: Equatable {
  public let schemaVersion: Int
  public let appliedMigrations: [DatabaseMigration]
  public let pendingMigrations: [DatabaseMigration]
}
```

```swift
import Foundation
import GRDB

public struct MigrationRunner {
  private let migrations: [DatabaseMigration]

  public init(migrations: [DatabaseMigration]) {
    self.migrations = migrations.sorted { $0.version < $1.version }
  }

  public func migrate(_ database: AppDatabase) throws -> MigrationResult {
    try database.queue.write { db in
      try db.execute(sql: Self.schemaMigrationsSQL)

      let appliedVersions = try Int.fetchSet(
        db,
        sql: "SELECT version FROM schema_migrations"
      )

      let pending = migrations.filter { !appliedVersions.contains($0.version) }

      for migration in pending {
        for statement in migration.statements {
          try db.execute(sql: statement)
        }

        try db.execute(
          sql: """
          INSERT INTO schema_migrations (version, identifier, applied_at)
          VALUES (?, ?, ?)
          """,
          arguments: [migration.version, migration.identifier, ISO8601DateFormatter().string(from: Date())]
        )
      }

      let schemaVersion = try Int.fetchOne(
        db,
        sql: "SELECT COALESCE(MAX(version), 0) FROM schema_migrations"
      ) ?? 0

      return MigrationResult(
        schemaVersion: schemaVersion,
        appliedMigrations: pending,
        pendingMigrations: []
      )
    }
  }

  private static let schemaMigrationsSQL = """
  CREATE TABLE IF NOT EXISTS schema_migrations (
    version INTEGER PRIMARY KEY,
    identifier TEXT NOT NULL,
    applied_at TEXT NOT NULL
  )
  """
}
```

- [ ] **Step 6: Add the initial schema migration**

```swift
import Foundation

public extension DatabaseMigration {
  static let initialSchema = DatabaseMigration(
    version: 1,
    identifier: "001_initial_schema",
    statements: [
      """
      CREATE TABLE IF NOT EXISTS storage_recovery_events (
        id TEXT PRIMARY KEY,
        original_path TEXT NOT NULL,
        moved_path TEXT NOT NULL,
        reason TEXT NOT NULL,
        metadata_path TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_windows (
        id TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_workspace_tabs (
        id TEXT PRIMARY KEY,
        window_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_pane_tabs (
        id TEXT PRIMARY KEY,
        workspace_tab_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_layout_snapshots (
        workspace_tab_id TEXT PRIMARY KEY,
        layout_version INTEGER NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS snippets (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        body TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS activity_events (
        id TEXT PRIMARY KEY,
        domain TEXT NOT NULL,
        severity TEXT NOT NULL,
        message TEXT NOT NULL,
        payload TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS notification_records (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS command_usage (
        action_id TEXT PRIMARY KEY,
        use_count INTEGER NOT NULL,
        last_used_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS recent_locations (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        path TEXT NOT NULL,
        payload TEXT NOT NULL,
        last_used_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS git_repo_cache (
        repo_root TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS github_cache (
        cache_key TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS file_tree_index (
        id TEXT PRIMARY KEY,
        root_path TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS search_records (
        id TEXT PRIMARY KEY,
        scope TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      "CREATE INDEX IF NOT EXISTS idx_session_workspace_tabs_window_position ON session_workspace_tabs (window_id, position)",
      "CREATE INDEX IF NOT EXISTS idx_session_pane_tabs_workspace_position ON session_pane_tabs (workspace_tab_id, position)",
      "CREATE INDEX IF NOT EXISTS idx_recent_locations_kind_used ON recent_locations (kind, last_used_at)",
      "CREATE INDEX IF NOT EXISTS idx_activity_events_created ON activity_events (created_at)"
    ]
  )
}
```

- [ ] **Step 7: Run migration tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-migration-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/MigrationRunnerTests
```

Expected: PASS.

## Task 4: Add Bootstrapper And Summary Store

**Files:**

- Create: `IbudoTests/Storage/DatabaseBootstrapperTests.swift`
- Create: `IbudoTests/Storage/DatabaseSummaryStoreTests.swift`
- Create: `IbudoStorage/DatabaseBootstrapper.swift`
- Create: `IbudoStorage/DatabaseBootstrapResult.swift`
- Create: `IbudoStorage/DatabaseSummaryStore.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add bootstrapper tests**

```swift
import XCTest

@testable import IbudoStorage

final class DatabaseBootstrapperTests: XCTestCase {
  func testBootstrapCreatesDatabaseAndRunsMigrations() throws {
    let databaseURL = temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema])
    )

    let result = try bootstrapper.bootstrap()

    XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
    XCTAssertEqual(result.databaseURL, databaseURL)
    XCTAssertEqual(result.schemaVersion, 1)
    XCTAssertEqual(result.recoveryState, .opened)
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
```

- [ ] **Step 2: Add summary tests**

```swift
import XCTest

@testable import IbudoStorage

final class DatabaseSummaryStoreTests: XCTestCase {
  func testSummaryReportsSchemaVersionMigrationsAndRowCounts() throws {
    let databaseURL = temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema])
    )
    let result = try bootstrapper.bootstrap()

    let summary = try DatabaseSummaryStore(database: result.database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened,
      knownTables: DatabaseSummaryStore.defaultKnownTables
    )

    XCTAssertEqual(summary.databaseURL, databaseURL)
    XCTAssertEqual(summary.schemaVersion, 1)
    XCTAssertEqual(summary.appliedMigrationVersions, [1])
    XCTAssertEqual(summary.pendingMigrationVersions, [])
    XCTAssertEqual(summary.rowCounts["schema_migrations"], 1)
    XCTAssertEqual(summary.rowCounts["session_windows"], 0)
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
```

- [ ] **Step 3: Wire the tests into `IbudoTests`**

Add both test files to the test target.

- [ ] **Step 4: Run the red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-bootstrap-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DatabaseBootstrapperTests -only-testing:IbudoTests/DatabaseSummaryStoreTests
```

Expected: FAIL because bootstrap and summary types do not exist.

- [ ] **Step 5: Add bootstrap and summary types**

```swift
import Foundation

public enum DatabaseRecoveryState: Equatable {
  case opened
  case recovered(DatabaseRecoveryRecord)
}

public struct DatabaseBootstrapResult {
  public let database: AppDatabase
  public let databaseURL: URL
  public let schemaVersion: Int
  public let appliedMigrations: [DatabaseMigration]
  public let pendingMigrations: [DatabaseMigration]
  public let recoveryState: DatabaseRecoveryState
}
```

```swift
import Foundation

public struct DatabaseBootstrapper {
  private let pathResolver: DatabasePathResolver
  private let migrationRunner: MigrationRunner
  private let recovery: DatabaseRecovery

  public init(
    pathResolver: DatabasePathResolver = .production(),
    migrationRunner: MigrationRunner = MigrationRunner(migrations: [.initialSchema]),
    recovery: DatabaseRecovery = DatabaseRecovery()
  ) {
    self.pathResolver = pathResolver
    self.migrationRunner = migrationRunner
    self.recovery = recovery
  }

  public func bootstrap() throws -> DatabaseBootstrapResult {
    try pathResolver.createDatabaseDirectoryIfNeeded()
    let databaseURL = try pathResolver.databaseURL()

    do {
      return try openAndMigrate(databaseURL: databaseURL, recoveryState: .opened)
    } catch {
      guard recovery.canRecover(error) else {
        throw error
      }

      let record = try recovery.moveAside(databaseURL: databaseURL, reason: String(describing: error))
      return try openAndMigrate(databaseURL: databaseURL, recoveryState: .recovered(record))
    }
  }

  private func openAndMigrate(
    databaseURL: URL,
    recoveryState: DatabaseRecoveryState
  ) throws -> DatabaseBootstrapResult {
    let database = try AppDatabase.open(at: databaseURL)
    let migrationResult = try migrationRunner.migrate(database)

    return DatabaseBootstrapResult(
      database: database,
      databaseURL: databaseURL,
      schemaVersion: migrationResult.schemaVersion,
      appliedMigrations: migrationResult.appliedMigrations,
      pendingMigrations: migrationResult.pendingMigrations,
      recoveryState: recoveryState
    )
  }
}
```

```swift
import Foundation

public struct DatabaseSummary: Equatable {
  public let databaseURL: URL
  public let schemaVersion: Int
  public let appliedMigrationVersions: [Int]
  public let pendingMigrationVersions: [Int]
  public let rowCounts: [String: Int]
  public let recoveryState: DatabaseRecoveryState
}

public struct DatabaseSummaryStore {
  public static let defaultKnownTables = [
    "schema_migrations",
    "storage_recovery_events",
    "session_windows",
    "session_workspace_tabs",
    "session_pane_tabs",
    "session_layout_snapshots",
    "snippets",
    "activity_events",
    "notification_records",
    "command_usage",
    "recent_locations",
    "git_repo_cache",
    "github_cache",
    "file_tree_index",
    "search_records"
  ]

  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func summary(
    databaseURL: URL,
    recoveryState: DatabaseRecoveryState,
    knownTables: [String] = Self.defaultKnownTables
  ) throws -> DatabaseSummary {
    try database.queue.read { db in
      let appliedVersions = try Int.fetchAll(
        db,
        sql: "SELECT version FROM schema_migrations ORDER BY version"
      )
      let schemaVersion = appliedVersions.max() ?? 0
      var rowCounts: [String: Int] = [:]

      for tableName in knownTables where try db.tableExists(tableName) {
        rowCounts[tableName] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(tableName)") ?? 0
      }

      return DatabaseSummary(
        databaseURL: databaseURL,
        schemaVersion: schemaVersion,
        appliedMigrationVersions: appliedVersions,
        pendingMigrationVersions: [],
        rowCounts: rowCounts,
        recoveryState: recoveryState
      )
    }
  }
}
```

- [ ] **Step 6: Run bootstrap and summary tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-bootstrap-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DatabaseBootstrapperTests -only-testing:IbudoTests/DatabaseSummaryStoreTests
```

Expected: PASS.

## Task 5: Add Corrupt Database Recovery

**Files:**

- Create: `IbudoTests/Storage/DatabaseRecoveryTests.swift`
- Create: `IbudoStorage/DatabaseRecovery.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add recovery tests**

```swift
import XCTest

@testable import IbudoStorage

final class DatabaseRecoveryTests: XCTestCase {
  func testCorruptDatabaseIsMovedAsideAndFreshDatabaseIsMigrated() throws {
    let databaseURL = temporaryDatabaseURL()
    try "not a sqlite database".write(to: databaseURL, atomically: true, encoding: .utf8)

    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema])
    )

    let result = try bootstrapper.bootstrap()

    guard case .recovered(let record) = result.recoveryState else {
      return XCTFail("Expected recovered state")
    }

    XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: record.movedDatabaseURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: record.metadataURL.path))
    XCTAssertEqual(result.schemaVersion, 1)
    XCTAssertTrue(try result.database.tableExists("schema_migrations"))
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
```

- [ ] **Step 2: Wire the recovery test into `IbudoTests`**

Add `IbudoTests/Storage/DatabaseRecoveryTests.swift` to the test target.

- [ ] **Step 3: Run the red recovery test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-recovery-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DatabaseRecoveryTests
```

Expected: FAIL because `DatabaseRecovery` is not implemented.

- [ ] **Step 4: Implement recovery**

```swift
import Foundation

public struct DatabaseRecoveryRecord: Equatable {
  public let originalDatabaseURL: URL
  public let movedDatabaseURL: URL
  public let metadataURL: URL
  public let reason: String
  public let createdAt: Date
}

public struct DatabaseRecovery {
  private let fileManager: FileManager
  private let clock: () -> Date

  public init(fileManager: FileManager = .default, clock: @escaping () -> Date = Date.init) {
    self.fileManager = fileManager
    self.clock = clock
  }

  public func canRecover(_: Error) -> Bool {
    true
  }

  public func moveAside(databaseURL: URL, reason: String) throws -> DatabaseRecoveryRecord {
    let createdAt = clock()
    let timestamp = Self.timestampFormatter.string(from: createdAt)
    let movedURL = databaseURL
      .deletingLastPathComponent()
      .appendingPathComponent("ibudo.sqlite.recovered-\(timestamp)-\(UUID().uuidString)")
    let metadataURL = movedURL.appendingPathExtension("json")

    try fileManager.moveItem(at: databaseURL, to: movedURL)

    let metadata = """
    {"original_path":"\(databaseURL.path)","moved_path":"\(movedURL.path)","reason":"\(reason)","created_at":"\(ISO8601DateFormatter().string(from: createdAt))"}
    """

    try metadata.write(to: metadataURL, atomically: true, encoding: .utf8)

    return DatabaseRecoveryRecord(
      originalDatabaseURL: databaseURL,
      movedDatabaseURL: movedURL,
      metadataURL: metadataURL,
      reason: reason,
      createdAt: createdAt
    )
  }

  private static let timestampFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter
  }()
}
```

For this task, bootstrap calls recovery only after an open or migration failure, so `canRecover(_:)` accepts the failure and preserves the bad database before retrying fresh creation.

- [ ] **Step 5: Run recovery tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-recovery-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DatabaseRecoveryTests
```

Expected: PASS.

## Task 6: Wire Narrow App Launch Bootstrap

**Files:**

- Create: `Ibudo/StorageLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoAppShell/Lifecycle/AppLifecycleLogger.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add lifecycle events for storage bootstrap**

Update `LifecycleEvent`:

```swift
public enum LifecycleEvent: Equatable, Sendable {
  case appDidFinishLaunching
  case mainWindowDidClose
  case appWillTerminate
  case storageBootstrapOpened(String)
  case storageBootstrapRecovered(String)
  case storageBootstrapFailed(String)
  case warning(String)

  public var message: String {
    switch self {
    case .appDidFinishLaunching:
      "app.did_finish_launching"
    case .mainWindowDidClose:
      "window.main.did_close"
    case .appWillTerminate:
      "app.will_terminate"
    case .storageBootstrapOpened(let path):
      "storage.bootstrap.opened.\(path)"
    case .storageBootstrapRecovered(let path):
      "storage.bootstrap.recovered.\(path)"
    case .storageBootstrapFailed(let detail):
      "storage.bootstrap.failed.\(detail)"
    case .warning(let message):
      "warning.\(message)"
    }
  }
}
```

- [ ] **Step 2: Add executable-target bootstrap bridge**

```swift
import Foundation
import IbudoAppShell
import IbudoStorage

enum StorageLaunchBootstrap {
  static func bootstrap(recorder: AppLifecycleRecording = AppLifecycleLogger.shared) {
    do {
      let result = try DatabaseBootstrapper().bootstrap()

      switch result.recoveryState {
      case .opened:
        recorder.record(.storageBootstrapOpened(result.databaseURL.path))
      case .recovered:
        recorder.record(.storageBootstrapRecovered(result.databaseURL.path))
      }
    } catch {
      recorder.record(.storageBootstrapFailed(String(describing: error)))
      fatalError("storage.bootstrap.failed: \(error)")
    }
  }
}
```

- [ ] **Step 3: Call storage bootstrap from app initialization**

Update `IbudoApp`:

```swift
import IbudoAppShell
import SwiftUI

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController = WindowAppearanceController()

  init() {
    StorageLaunchBootstrap.bootstrap()
  }

  var body: some Scene {
    WindowGroup {
      MainWindowView { window in
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
      }
    }
    .windowStyle(HiddenTitleBarWindowStyle())
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(replacing: .newItem) {}
      InspectorCommands()
    }
  }
}
```

- [ ] **Step 4: Run app build**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-app-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

## Task 7: Verification And Completion Evidence

**Files:**

- Create: `docs/specs/2026-06-02-ibudo-storage-restore-01-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Run full tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-final-test CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 2: Run final build**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-final-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 3: Launch the built app**

Run:

```bash
open -n /tmp/ibudo-storage-restore-01-final-build/Build/Products/Debug/Ibudo.app
```

Expected: one native Ibudo window opens.

- [ ] **Step 4: Verify production database exists**

Run:

```bash
test -f "$HOME/Library/Application Support/Ibudo/ibudo.sqlite"
```

Expected: command exits with status `0`.

- [ ] **Step 5: Inspect schema version and table count**

Run:

```bash
sqlite3 "$HOME/Library/Application Support/Ibudo/ibudo.sqlite" "SELECT MAX(version) FROM schema_migrations; SELECT COUNT(*) FROM sqlite_master WHERE type = 'table';"
```

Expected output:

```text
1
15
```

- [ ] **Step 6: Write completion evidence**

Create `docs/specs/2026-06-02-ibudo-storage-restore-01-completion.md`:

````markdown
# Ibudo Storage Restore 01 Completion Evidence

Date: 2026-06-02

## Evidence

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-final-test CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-final-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

Runtime launch:
/tmp/ibudo-storage-restore-01-final-build/Build/Products/Debug/Ibudo.app opened one native window.

Production database:
~/Library/Application Support/Ibudo/ibudo.sqlite exists.

Schema inspection:
schema_migrations max version = 1
sqlite table count = 15
```

## Scope Confirmation

`storage-restore.01` added `IbudoStorage`, GRDB-backed database bootstrap, numbered migration tracking, database summary reporting, corrupt database move-aside recovery, and narrow app-launch storage bootstrap.

No structural session restore, restore planning, snippets behavior, Activity Log feature behavior, diagnostics panel, config loading, keymap loading, cache rebuilders, or Keychain integration was added.
````

- [ ] **Step 7: Update task completion tracker**

Update the `storage-restore.01` row in `docs/specs/2026-06-02-ibudo-task-completion.md`:

```markdown
| `storage-restore.01` | SQLite Store And Migration Runner | Storage and Restore | Complete | `docs/specs/2026-06-02-ibudo-storage-restore-01-design.md`; `docs/plans/2026-06-02-ibudo-storage-restore-01.md`; `docs/specs/2026-06-02-ibudo-storage-restore-01-completion.md` |
```

- [ ] **Step 8: Final status check**

Run:

```bash
git status --short
```

Expected: only files touched by this plan are changed or untracked.

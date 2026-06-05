# Ibudo Command System 03 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build Ibudo's first visible Root Search command palette with action search, captured context dispatch, shell-backed actions, and SQLite command-usage frecency.

**Architecture:** Keep palette behavior split across focused boundaries: pure Root Search/search/ranking models in `IbudoCommands`, SQLite usage persistence in `IbudoStorage`, SwiftUI overlay and focus handling in `IbudoAppShell`, and launch assembly in `Ibudo`. The day-one source is action-registry-backed only, but the result model carries stable result kinds and primary/secondary action metadata for future snippet, file, pane, and Git sources.

**Tech Stack:** Swift 6, SwiftUI, AppKit pasteboard/focus helpers, GRDB, XCTest, existing `IbudoCore`, `IbudoCommands`, `IbudoStorage`, `IbudoAppShell`, and Xcode macOS project.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Use TDD for each task: write failing tests, run them, implement the minimum, rerun.
- Keep `IbudoCommands` free of SwiftUI, AppKit, SQLite, WebKit, libghostty, and external process APIs.
- Keep `IbudoStorage` free of SwiftUI/AppKit and command palette UI.
- Views may render rows and own focus, but they must not define action metadata.
- Run `git diff --check` before reporting completion.

## Files

Create:

- `IbudoStorage/CommandUsage/CommandUsageStore.swift`
- `IbudoCommands/RootSearch/RootSearchModels.swift`
- `IbudoCommands/RootSearch/RootSearchFuzzyMatcher.swift`
- `IbudoCommands/RootSearch/RootSearchEngine.swift`
- `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- `IbudoCommands/BuiltInShellActions.swift`
- `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift`
- `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `IbudoTests/Storage/CommandUsageStoreTests.swift`
- `IbudoTests/Commands/RootSearchEngineTests.swift`
- `IbudoTests/Commands/ActionRootSearchSourceTests.swift`
- `IbudoTests/Commands/BuiltInShellActionsTests.swift`
- `IbudoTests/CommandPaletteControllerTests.swift`
- `IbudoTests/CommandPaletteOverlayTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapTests.swift`

Modify:

- `IbudoStorage/AppDatabase.swift`
- `IbudoCommands/BuiltInActions.swift`
- `Ibudo/StorageLaunchBootstrap.swift`
- `Ibudo/CommandRoutingLaunchBootstrap.swift`
- `Ibudo/IbudoApp.swift`
- `IbudoAppShell/AppChrome/AppShellView.swift`
- `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- `IbudoTests/Commands/CommandBoundaryTests.swift`
- `Ibudo.xcodeproj/project.pbxproj`
- `docs/specs/2026-06-04-ibudo-command-system-03-design.md` only if implementation evidence forces a narrow correction

## File Responsibilities

| File | Responsibility |
| --- | --- |
| `CommandUsageStore.swift` | Typed GRDB access for `command_usage`: record use, read entries, produce frecency scores. |
| `RootSearchModels.swift` | Result kinds, result rows, primary/secondary action metadata, sections, query, usage inputs, and dispatch selection values. |
| `RootSearchFuzzyMatcher.swift` | Pure exact/prefix/word-prefix/substring/subsequence scoring and match ranges. |
| `RootSearchEngine.swift` | Sectioning, result limiting, context boost, frecency boost, stable ordering. |
| `ActionRootSearchSource.swift` | Convert action descriptors into Root Search rows using registry, availability, active keymap shortcuts, and captured context. |
| `BuiltInShellActions.swift` | Build runtime descriptors for `command_palette.open` and `diagnostics.copy_action_context` with injected shell closures. |
| `CommandPaletteController.swift` | Main-actor observable state, open/close lifecycle, captured context, search, selection, primary dispatch, `cmd+k` unavailable state. |
| `CommandPaletteOverlay.swift` | Dense SwiftUI overlay with input, rows, type labels, selected highlight, and bottom bar. |
| `CommandPaletteSearchField.swift` | AppKit-backed search field that reliably takes focus and captures navigation keys. |
| `RuntimeLaunchBootstrap.swift` | Retained app runtime container for configuration, database, command routing, usage store, and palette controller. |

---

### Task 1: Add Command Usage Store

**Files:**

- Create: `IbudoStorage/CommandUsage/CommandUsageStore.swift`
- Modify: `IbudoStorage/AppDatabase.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Storage/CommandUsageStoreTests.swift`

- [ ] **Step 1: Write failing storage tests**

Create `IbudoTests/Storage/CommandUsageStoreTests.swift`:

```swift
import IbudoCore
import IbudoStorage
import XCTest

final class CommandUsageStoreTests: XCTestCase {
  func testRecordUseInsertsNewActionUsage() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)
    let usedAt = Date(timeIntervalSince1970: 1_800_000_000)

    try store.recordUse(actionID: "diagnostics.copy_action_context", at: usedAt)

    let entry = try XCTUnwrap(store.usageEntry(actionID: "diagnostics.copy_action_context"))
    XCTAssertEqual(entry.actionID, "diagnostics.copy_action_context")
    XCTAssertEqual(entry.useCount, 1)
    XCTAssertEqual(entry.lastUsedAt, usedAt)
  }

  func testRecordUseIncrementsExistingActionUsage() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)

    try store.recordUse(actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 10))
    try store.recordUse(actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 20))

    let entry = try XCTUnwrap(store.usageEntry(actionID: "diagnostics.copy_action_context"))
    XCTAssertEqual(entry.useCount, 2)
    XCTAssertEqual(entry.lastUsedAt, Date(timeIntervalSince1970: 20))
  }

  func testUsageHistoryIsDeterministic() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)

    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 10))
    try store.recordUse(actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 20))
    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 30))

    XCTAssertEqual(
      try store.usageHistory(limit: 10).map(\.actionID.rawValue),
      ["settings.open", "diagnostics.copy_action_context"]
    )
  }

  func testFrecencyScoresCombineUseCountAndRecency() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)
    let now = Date(timeIntervalSince1970: 1_000)

    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 100))
    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 200))
    try store.recordUse(actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 990))

    let scores = try store.frecencyScores(now: now)

    XCTAssertGreaterThan(scores["diagnostics.copy_action_context", default: 0], 0)
    XCTAssertGreaterThan(scores["settings.open", default: 0], 0)
    XCTAssertLessThanOrEqual(scores["settings.open", default: 0], 200)
  }

  private static func migratedDatabase() throws -> AppDatabase {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let databaseURL = directory.appendingPathComponent("ibudo.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [.initialSchema]).migrate(database)
    return database
  }
}
```

- [ ] **Step 2: Run the failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-usage-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandUsageStoreTests
```

Expected: fail because `CommandUsageStore` does not exist.

- [ ] **Step 3: Expose database queue for storage stores**

Modify `IbudoStorage/AppDatabase.swift`:

```swift
import Foundation
import GRDB

public final class AppDatabase {
  public let queue: DatabaseQueue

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

- [ ] **Step 4: Implement the usage store**

Create `IbudoStorage/CommandUsage/CommandUsageStore.swift`:

```swift
import Foundation
import GRDB
import IbudoCore

public struct CommandUsageEntry: Equatable, Sendable {
  public let actionID: ActionID
  public let useCount: Int
  public let lastUsedAt: Date

  public init(actionID: ActionID, useCount: Int, lastUsedAt: Date) {
    self.actionID = actionID
    self.useCount = useCount
    self.lastUsedAt = lastUsedAt
  }
}

public struct CommandUsageStore {
  private let database: AppDatabase
  private let timestampFormatter: ISO8601DateFormatter

  public init(database: AppDatabase) {
    self.database = database
    timestampFormatter = ISO8601DateFormatter()
  }

  public func recordUse(actionID: ActionID, at date: Date = Date()) throws {
    let timestamp = timestampFormatter.string(from: date)
    try database.queue.write { db in
      try db.execute(
        sql: """
        INSERT INTO command_usage (action_id, use_count, last_used_at)
        VALUES (?, 1, ?)
        ON CONFLICT(action_id) DO UPDATE SET
          use_count = command_usage.use_count + 1,
          last_used_at = excluded.last_used_at
        """,
        arguments: [actionID.rawValue, timestamp]
      )
    }
  }

  public func usageEntry(actionID: ActionID) throws -> CommandUsageEntry? {
    try database.queue.read { db in
      guard let row = try Row.fetchOne(
        db,
        sql: "SELECT action_id, use_count, last_used_at FROM command_usage WHERE action_id = ?",
        arguments: [actionID.rawValue]
      ) else {
        return nil
      }
      return try entry(from: row)
    }
  }

  public func usageHistory(limit: Int) throws -> [CommandUsageEntry] {
    guard limit > 0 else { return [] }
    return try database.queue.read { db in
      try Row.fetchAll(
        db,
        sql: """
        SELECT action_id, use_count, last_used_at
        FROM command_usage
        ORDER BY use_count DESC, last_used_at DESC, action_id ASC
        LIMIT ?
        """,
        arguments: [limit]
      ).map(entry(from:))
    }
  }

  public func frecencyScores(now: Date = Date()) throws -> [ActionID: Int] {
    let entries = try usageHistory(limit: 500)
    return Dictionary(uniqueKeysWithValues: entries.map { entry in
      let ageHours = max(0, now.timeIntervalSince(entry.lastUsedAt) / 3_600)
      let recency = max(0, 100 - Int(ageHours))
      let frequency = min(entry.useCount, 10) * 10
      return (entry.actionID, frequency + recency)
    })
  }

  private func entry(from row: Row) throws -> CommandUsageEntry {
    let rawActionID: String = row["action_id"]
    let rawTimestamp: String = row["last_used_at"]
    guard let date = timestampFormatter.date(from: rawTimestamp) else {
      throw CommandUsageStoreError.invalidTimestamp(rawTimestamp)
    }
    return CommandUsageEntry(
      actionID: ActionID(rawActionID),
      useCount: row["use_count"],
      lastUsedAt: date
    )
  }
}

public enum CommandUsageStoreError: Error, Equatable {
  case invalidTimestamp(String)
}
```

- [ ] **Step 5: Add files to the Xcode project**

Add `CommandUsageStore.swift` to the `IbudoStorage` target and `CommandUsageStoreTests.swift` to the `IbudoTests` target in `Ibudo.xcodeproj/project.pbxproj`. Use existing storage file/test entries as the pattern.

- [ ] **Step 6: Run the storage tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-usage-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandUsageStoreTests
```

Expected: pass.

- [ ] **Step 7: Check working tree**

Run:

```bash
git status --short
```

Expected: new usage store/test files plus project and `AppDatabase.swift` changes.

---

### Task 2: Add Pure Root Search Models And Search Engine

**Files:**

- Create: `IbudoCommands/RootSearch/RootSearchModels.swift`
- Create: `IbudoCommands/RootSearch/RootSearchFuzzyMatcher.swift`
- Create: `IbudoCommands/RootSearch/RootSearchEngine.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Commands/RootSearchEngineTests.swift`

- [ ] **Step 1: Write failing Root Search tests**

Create `IbudoTests/Commands/RootSearchEngineTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import XCTest

final class RootSearchEngineTests: XCTestCase {
  func testExactPrefixBeatsWeakFrecencyMatch() {
    let rows = [
      row(id: "action:settings.open", title: "Open Settings", actionID: "settings.open"),
      row(id: "action:diagnostics.copy_action_context", title: "Copy Action Context", actionID: "diagnostics.copy_action_context")
    ]
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery("open"),
      rows: rows,
      usage: ["diagnostics.copy_action_context": 200],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(result.sections.flatMap(\.rows).first?.id, "action:settings.open")
  }

  func testSubsequenceSearchFindsAction() {
    let engine = RootSearchEngine()
    let result = engine.search(
      RootSearchQuery("cac"),
      rows: [row(id: "action:diagnostics.copy_action_context", title: "Copy Action Context", actionID: "diagnostics.copy_action_context")],
      usage: [:],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(result.sections.flatMap(\.rows).map(\.id), ["action:diagnostics.copy_action_context"])
  }

  func testEmptyQueryGroupsRecentAndSystemSections() {
    let rows = [
      row(id: "action:settings.open", title: "Open Settings", category: "Navigation", actionID: "settings.open"),
      row(id: "action:diagnostics.copy_action_context", title: "Copy Action Context", category: "System", actionID: "diagnostics.copy_action_context")
    ]
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery(""),
      rows: rows,
      usage: ["diagnostics.copy_action_context": 50],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(result.sections.map(\.title), ["Recent", "Navigation", "System"])
    XCTAssertEqual(result.sections.first?.rows.first?.id, "action:diagnostics.copy_action_context")
  }

  func testResultLimitAppliesToActiveQuery() {
    let rows = (0..<5).map { index in
      row(id: "action:test.\(index)", title: "Test \(index)", actionID: ActionID("test.\(index)"))
    }

    let result = RootSearchEngine().search(
      RootSearchQuery("test"),
      rows: rows,
      usage: [:],
      context: .empty,
      limit: 3
    )

    XCTAssertEqual(result.sections.flatMap(\.rows).count, 3)
  }

  func testRowsCarryPrimaryAndSecondaryActionMetadata() {
    let value = Self.row(
      id: "action:diagnostics.copy_action_context",
      title: "Copy Action Context",
      actionID: "diagnostics.copy_action_context"
    )

    XCTAssertEqual(value.kind, .action)
    XCTAssertEqual(value.typeLabel, "Command")
    XCTAssertEqual(value.primaryAction.title, "Open Command")
    XCTAssertEqual(value.secondaryActions.first?.title, "Actions")
  }

  private static func row(
    id: String,
    title: String,
    category: String = "System",
    actionID: ActionID
  ) -> RootSearchRow {
    RootSearchRow(
      id: id,
      kind: .action,
      title: title,
      subtitle: category,
      category: category,
      typeLabel: "Command",
      actionID: actionID,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Open Command", actionID: actionID, enabled: true),
      secondaryActions: [RootSearchAction(title: "Actions", actionID: nil, enabled: false)]
    )
  }
}
```

- [ ] **Step 2: Run the failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-root-search-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RootSearchEngineTests
```

Expected: fail because Root Search types do not exist.

- [ ] **Step 3: Add Root Search models**

Create `IbudoCommands/RootSearch/RootSearchModels.swift`:

```swift
import Foundation
import IbudoCore

public enum RootSearchResultKind: String, CaseIterable, Sendable {
  case action
  case snippet
  case file
  case pane
  case gitBranch
  case recentLocation
  case diagnostic

  public var typeLabel: String {
    switch self {
    case .action:
      "Command"
    case .snippet:
      "Snippet"
    case .file:
      "File"
    case .pane:
      "Pane"
    case .gitBranch:
      "Branch"
    case .recentLocation:
      "Recent"
    case .diagnostic:
      "Diagnostic"
    }
  }
}

public struct RootSearchAction: Equatable, Sendable {
  public let title: String
  public let actionID: ActionID?
  public let enabled: Bool

  public init(title: String, actionID: ActionID?, enabled: Bool) {
    self.title = title
    self.actionID = actionID
    self.enabled = enabled
  }
}

public struct RootSearchRow: Equatable, Identifiable, Sendable {
  public let id: String
  public let kind: RootSearchResultKind
  public let title: String
  public let subtitle: String?
  public let category: String
  public let typeLabel: String
  public let actionID: ActionID?
  public let shortcutLabel: String?
  public let primaryAction: RootSearchAction
  public let secondaryActions: [RootSearchAction]
  public var matchedRanges: [Range<String.Index>]

  public init(
    id: String,
    kind: RootSearchResultKind,
    title: String,
    subtitle: String?,
    category: String,
    typeLabel: String,
    actionID: ActionID?,
    shortcutLabel: String?,
    primaryAction: RootSearchAction,
    secondaryActions: [RootSearchAction],
    matchedRanges: [Range<String.Index>] = []
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.subtitle = subtitle
    self.category = category
    self.typeLabel = typeLabel
    self.actionID = actionID
    self.shortcutLabel = shortcutLabel
    self.primaryAction = primaryAction
    self.secondaryActions = secondaryActions
    self.matchedRanges = matchedRanges
  }
}

public struct RootSearchSection: Equatable, Sendable {
  public let title: String
  public let rows: [RootSearchRow]

  public init(title: String, rows: [RootSearchRow]) {
    self.title = title
    self.rows = rows
  }
}

public struct RootSearchResult: Equatable, Sendable {
  public let sections: [RootSearchSection]

  public init(sections: [RootSearchSection]) {
    self.sections = sections
  }
}

public struct RootSearchQuery: Equatable, Sendable {
  public let rawValue: String
  public var trimmed: String {
    rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  public var isEmpty: Bool {
    trimmed.isEmpty
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }
}

public struct RootSearchContext: Equatable, Sendable {
  public let capturedActionContext: ActionContextSnapshot
  public let activeContexts: [KeymapContext]
  public let paletteOpen: Bool

  public init(
    capturedActionContext: ActionContextSnapshot,
    activeContexts: [KeymapContext],
    paletteOpen: Bool
  ) {
    self.capturedActionContext = capturedActionContext
    self.activeContexts = activeContexts
    self.paletteOpen = paletteOpen
  }

  public static let empty = RootSearchContext(
    capturedActionContext: ActionContextSnapshot(),
    activeContexts: [.workspace],
    paletteOpen: false
  )
}
```

- [ ] **Step 4: Add fuzzy matcher**

Create `IbudoCommands/RootSearch/RootSearchFuzzyMatcher.swift`:

```swift
import Foundation

public struct RootSearchMatch: Equatable, Sendable {
  public let score: Int
  public let ranges: [Range<String.Index>]
}

public enum RootSearchFuzzyMatcher {
  public static func match(query: String, candidate: String) -> RootSearchMatch? {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let normalizedCandidate = candidate.lowercased()
    guard !normalizedQuery.isEmpty else {
      return RootSearchMatch(score: 0, ranges: [])
    }

    if normalizedCandidate.hasPrefix(normalizedQuery) {
      return RootSearchMatch(score: 1_000, ranges: candidateRanges(query: normalizedQuery, in: candidate))
    }

    if wordPrefixMatch(query: normalizedQuery, candidate: normalizedCandidate) {
      return RootSearchMatch(score: 850, ranges: candidateRanges(query: normalizedQuery, in: candidate))
    }

    if normalizedCandidate.contains(normalizedQuery) {
      return RootSearchMatch(score: 700, ranges: candidateRanges(query: normalizedQuery, in: candidate))
    }

    guard subsequenceMatches(query: normalizedQuery, candidate: normalizedCandidate) else {
      return nil
    }
    return RootSearchMatch(score: 450, ranges: [])
  }

  private static func wordPrefixMatch(query: String, candidate: String) -> Bool {
    candidate
      .split { [" ", "-", "_", ".", ":"].contains($0) }
      .contains { $0.hasPrefix(query) }
  }

  private static func subsequenceMatches(query: String, candidate: String) -> Bool {
    var index = query.startIndex
    for character in candidate where character == query[index] {
      index = query.index(after: index)
      if index == query.endIndex {
        return true
      }
    }
    return false
  }

  private static func candidateRanges(query: String, in candidate: String) -> [Range<String.Index>] {
    guard let range = candidate.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
      return []
    }
    return [range]
  }
}
```

- [ ] **Step 5: Add search engine**

Create `IbudoCommands/RootSearch/RootSearchEngine.swift`:

```swift
import Foundation
import IbudoCore

public struct RootSearchEngine: Sendable {
  public init() {}

  public func search(
    _ query: RootSearchQuery,
    rows: [RootSearchRow],
    usage: [ActionID: Int],
    context: RootSearchContext,
    limit: Int
  ) -> RootSearchResult {
    if query.isEmpty {
      return emptyResult(rows: rows, usage: usage, context: context, limit: limit)
    }

    let matched = rows.compactMap { row -> ScoredRootSearchRow? in
      let titleMatch = RootSearchFuzzyMatcher.match(query: query.trimmed, candidate: row.title)
      let idMatch = row.actionID.flatMap {
        RootSearchFuzzyMatcher.match(query: query.trimmed, candidate: $0.rawValue)
      }
      guard let match = stronger(titleMatch, idMatch) else {
        return nil
      }

      return ScoredRootSearchRow(
        row: row.withMatchedRanges(match.ranges),
        score: match.score + contextBoost(row, context: context) + frecencyBoost(row, usage: usage, matchScore: match.score)
      )
    }
    .sorted(by: rankedBefore)
    .prefix(max(0, limit))
    .map(\.row)

    return RootSearchResult(sections: matched.isEmpty ? [] : [RootSearchSection(title: "Results", rows: Array(matched))])
  }

  private func emptyResult(
    rows: [RootSearchRow],
    usage: [ActionID: Int],
    context: RootSearchContext,
    limit: Int
  ) -> RootSearchResult {
    let recent = rows
      .filter { row in row.actionID.map { usage[$0] != nil } ?? false }
      .map { ScoredRootSearchRow(row: $0, score: frecencyBoost($0, usage: usage, matchScore: 1_000)) }
      .sorted(by: rankedBefore)
      .prefix(5)
      .map(\.row)

    let currentSurface: [RootSearchRow] = []

    var sections: [RootSearchSection] = []
    if !recent.isEmpty {
      sections.append(RootSearchSection(title: "Recent", rows: Array(recent)))
    }

    if !currentSurface.isEmpty {
      sections.append(RootSearchSection(title: "Current Surface", rows: Array(currentSurface)))
    }

    let grouped = Dictionary(grouping: rows.filter { row in
      !recent.contains(where: { $0.id == row.id }) && !currentSurface.contains(where: { $0.id == row.id })
    }, by: \.category)

    for title in ["Navigation", "System"] {
      let sectionRows = Array(grouped[title, default: []].prefix(limit))
      if !sectionRows.isEmpty {
        sections.append(RootSearchSection(title: title, rows: sectionRows))
      }
    }

    return RootSearchResult(sections: sections)
  }

  private func stronger(_ lhs: RootSearchMatch?, _ rhs: RootSearchMatch?) -> RootSearchMatch? {
    switch (lhs, rhs) {
    case (nil, nil):
      return nil
    case (let lhs?, nil):
      return lhs
    case (nil, let rhs?):
      return rhs
    case (let lhs?, let rhs?):
      return lhs.score >= rhs.score ? lhs : rhs
    }
  }

  private func contextBoost(_ row: RootSearchRow, context: RootSearchContext) -> Int {
    guard row.kind == .action else { return 0 }
    return context.activeContexts.contains(.workspace) ? 25 : 0
  }

  private func frecencyBoost(_ row: RootSearchRow, usage: [ActionID: Int], matchScore: Int) -> Int {
    guard let actionID = row.actionID else { return 0 }
    let capped = min(usage[actionID, default: 0], 200)
    return matchScore >= 850 ? capped : min(capped, 50)
  }

  private func rankedBefore(_ lhs: ScoredRootSearchRow, _ rhs: ScoredRootSearchRow) -> Bool {
    if lhs.score != rhs.score { return lhs.score > rhs.score }
    if lhs.row.category != rhs.row.category { return lhs.row.category < rhs.row.category }
    if lhs.row.title != rhs.row.title { return lhs.row.title < rhs.row.title }
    return lhs.row.id < rhs.row.id
  }
}

private struct ScoredRootSearchRow {
  let row: RootSearchRow
  let score: Int
}

private extension RootSearchRow {
  func withMatchedRanges(_ ranges: [Range<String.Index>]) -> RootSearchRow {
    var copy = self
    copy.matchedRanges = ranges
    return copy
  }
}
```

- [ ] **Step 6: Add files to the Xcode project**

Add the three Root Search source files and `RootSearchEngineTests.swift` to their targets in `Ibudo.xcodeproj/project.pbxproj`.

- [ ] **Step 7: Run Root Search tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-root-search-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RootSearchEngineTests
```

Expected: pass.

- [ ] **Step 8: Check working tree**

Run:

```bash
git status --short
```

Expected: Root Search model/search files and tests are present.

---

### Task 3: Add Action Root Search Source

**Files:**

- Create: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Commands/ActionRootSearchSourceTests.swift`

- [ ] **Step 1: Write failing source tests**

Create `IbudoTests/Commands/ActionRootSearchSourceTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import XCTest

final class ActionRootSearchSourceTests: XCTestCase {
  func testAvailableActionsBecomeCommandRows() throws {
    let registry = try ActionRegistry(descriptors: [
      descriptor(id: "diagnostics.copy_action_context", title: "Copy Action Context", availability: { _ in .available })
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: ["diagnostics.copy_action_context": "cmd-shift-c"])

    let rows = source.rows(context: .empty)

    XCTAssertEqual(rows.map(\.id), ["action:diagnostics.copy_action_context"])
    XCTAssertEqual(rows.first?.kind, .action)
    XCTAssertEqual(rows.first?.typeLabel, "Command")
    XCTAssertEqual(rows.first?.shortcutLabel, "cmd-shift-c")
    XCTAssertEqual(rows.first?.primaryAction.actionID, "diagnostics.copy_action_context")
  }

  func testUnavailableAndHiddenActionsAreExcluded() throws {
    let registry = try ActionRegistry(descriptors: [
      descriptor(
        id: "pane.close",
        title: "Close Pane",
        availability: { _ in .unavailable(ActionUnavailable(reason: "No pane.", diagnosticCode: "missing_pane")) }
      ),
      descriptor(
        id: "internal.hidden",
        title: "Hidden",
        availability: { _ in .hidden(ActionUnavailable(reason: "Hidden.", diagnosticCode: "hidden")) }
      )
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    XCTAssertTrue(source.rows(context: .empty).isEmpty)
  }

  func testOpenPaletteActionIsExcludedWhenPaletteIsOpen() throws {
    let registry = try ActionRegistry(descriptors: [
      descriptor(id: "command_palette.open", title: "Open Command Palette", availability: { _ in .available })
    ])
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    XCTAssertTrue(source.rows(context: RootSearchContext(capturedActionContext: ActionContextSnapshot(), activeContexts: [.commandPalette], paletteOpen: true)).isEmpty)
  }

  private func descriptor(
    id: ActionID,
    title: String,
    availability: @escaping ActionAvailabilityEvaluator
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      category: .diagnostics,
      context: .workspace,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: availability,
      handler: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}
```

- [ ] **Step 2: Run the failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-action-source-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRootSearchSourceTests
```

Expected: fail because `ActionRootSearchSource` does not exist.

- [ ] **Step 3: Implement the action source**

Create `IbudoCommands/RootSearch/ActionRootSearchSource.swift`:

```swift
import Foundation
import IbudoCore

public struct ActionRootSearchSource: Sendable {
  private let registry: ActionRegistry
  private let shortcutLabels: [ActionID: String]

  public init(registry: ActionRegistry, shortcutLabels: [ActionID: String]) {
    self.registry = registry
    self.shortcutLabels = shortcutLabels
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    registry.allDescriptors()
      .sorted { $0.title < $1.title }
      .compactMap { descriptor in
        row(for: descriptor, context: context)
      }
  }

  private func row(for descriptor: ActionDescriptor, context: RootSearchContext) -> RootSearchRow? {
    if context.paletteOpen && descriptor.id == "command_palette.open" {
      return nil
    }

    guard case .available = descriptor.availability(context.capturedActionContext) else {
      return nil
    }

    return RootSearchRow(
      id: "action:\(descriptor.id.rawValue)",
      kind: .action,
      title: descriptor.title,
      subtitle: descriptor.category.rawValue,
      category: categoryTitle(for: descriptor),
      typeLabel: RootSearchResultKind.action.typeLabel,
      actionID: descriptor.id,
      shortcutLabel: shortcutLabels[descriptor.id],
      primaryAction: RootSearchAction(title: "Open Command", actionID: descriptor.id, enabled: true),
      secondaryActions: [
        RootSearchAction(title: "Actions", actionID: nil, enabled: false)
      ]
    )
  }

  private func categoryTitle(for descriptor: ActionDescriptor) -> String {
    switch descriptor.category {
    case .commandPalette, .settings, .pane, .terminal, .git:
      "Navigation"
    case .diagnostics, .system:
      "System"
    }
  }
}
```

- [ ] **Step 4: Add files to the Xcode project**

Add `ActionRootSearchSource.swift` and `ActionRootSearchSourceTests.swift` to their targets.

- [ ] **Step 5: Run source tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-action-source-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRootSearchSourceTests
```

Expected: pass.

---

### Task 4: Add Shell-Backed Built-In Actions

**Files:**

- Create: `IbudoCommands/BuiltInShellActions.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Commands/BuiltInShellActionsTests.swift`
- Test: `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- Test: `IbudoTests/Commands/CommandBoundaryTests.swift`

- [ ] **Step 1: Write failing shell action tests**

Create `IbudoTests/Commands/BuiltInShellActionsTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import XCTest

final class BuiltInShellActionsTests: XCTestCase {
  func testOpenCommandPaletteRunsInjectedShellHandler() throws {
    var opened = false
    let registry = try ActionRegistry.builtIns(shellActions: ShellActionHandlers(
      openCommandPalette: { _ in
        opened = true
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context")) }
    ))
    let result = ActionDispatcher(registry: registry).dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    XCTAssertTrue(opened)
  }

  func testCopyActionContextRunsInjectedShellHandler() throws {
    var copiedContext: ActionContextSnapshot?
    let registry = try ActionRegistry.builtIns(shellActions: ShellActionHandlers(
      openCommandPalette: { _ in .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")) },
      copyActionContext: { context in
        copiedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      }
    ))

    let context = ActionContextSnapshot(focusedWindowID: "window-1")
    let result = ActionDispatcher(registry: registry).dispatch(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: context
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context")))
    XCTAssertEqual(copiedContext?.focusedWindowID, "window-1")
  }

  func testActionContextFormattingIsBounded() {
    let text = ShellActionContextFormatter.format(ActionContextSnapshot(focusedWindowID: "window-1"))

    XCTAssertTrue(text.contains("window: window-1"))
    XCTAssertLessThan(text.count, 4_000)
  }
}
```

- [ ] **Step 2: Run the failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-shell-actions-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/BuiltInShellActionsTests
```

Expected: fail because shell action APIs do not exist.

- [ ] **Step 3: Implement shell action handlers**

Create `IbudoCommands/BuiltInShellActions.swift`:

```swift
import Foundation
import IbudoCore

public struct ShellActionHandlers: Sendable {
  public let openCommandPalette: @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  public let copyActionContext: @Sendable (ActionContextSnapshot) -> ActionDispatchResult

  public init(
    openCommandPalette: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult,
    copyActionContext: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  ) {
    self.openCommandPalette = openCommandPalette
    self.copyActionContext = copyActionContext
  }

  public static let unavailable = ShellActionHandlers(
    openCommandPalette: { _ in
      .unavailable(ActionUnavailable(
        reason: "Command palette UI is not available.",
        diagnosticCode: "missing_command_palette_ui"
      ))
    },
    copyActionContext: { _ in
      .unavailable(ActionUnavailable(
        reason: "Action context copying is not available.",
        diagnosticCode: "missing_action_context_copy"
      ))
    }
  )
}

public enum ShellActionContextFormatter {
  public static func format(_ context: ActionContextSnapshot) -> String {
    [
      "Ibudo Action Context",
      "window: \(context.focusedWindowID ?? "none")",
      "modal: \(context.modalState ?? "none")",
      "config: \(context.configState ?? "unknown")",
      "keymap: \(context.keymapState ?? "unknown")",
      "workspace_tab: \(context.workspaceTab?.id.rawValue ?? "none")",
      "focused_pane: \(context.focusedPane?.id.rawValue ?? "none")",
      "last_terminal_like_pane: \(context.lastTerminalLikePane?.id.rawValue ?? "none")",
      "panel: \(context.activePanelMode?.rawValue ?? "none")",
      "repo: \(context.repo?.root ?? "none")"
    ]
    .joined(separator: "\n")
    .prefix(4_000)
    .description
  }
}
```

- [ ] **Step 4: Modify built-in action registration**

Modify `IbudoCommands/BuiltInActions.swift` so `builtIns()` delegates to `builtIns(shellActions:)`, and `command_palette.open` plus `diagnostics.copy_action_context` are available shell-backed descriptors. Convert the current static descriptor array into `public static func descriptors(shellActions:) -> [ActionDescriptor]`, then append the current future-runtime descriptors after the two shell-backed descriptors.

```swift
extension ActionRegistry {
  public static func builtIns() throws -> ActionRegistry {
    try builtIns(shellActions: .unavailable)
  }

  public static func builtIns(shellActions: ShellActionHandlers) throws -> ActionRegistry {
    try ActionRegistry(descriptors: BuiltInActions.descriptors(shellActions: shellActions))
  }
}

public enum BuiltInActions {
  public static func descriptors(shellActions: ShellActionHandlers = .unavailable) -> [ActionDescriptor] {
    let shellBackedDescriptors = [
      descriptor(
        id: "command_palette.open",
        title: "Open Command Palette",
        category: .commandPalette,
        context: .workspace,
        availability: { _ in .available },
        handler: { _, context in shellActions.openCommandPalette(context) }
      ),
      descriptor(
        id: "diagnostics.copy_action_context",
        title: "Copy Action Context",
        category: .diagnostics,
        context: .workspace,
        availability: { _ in .available },
        handler: { _, context in shellActions.copyActionContext(context) }
      )
    ]

    let futureRuntimeDescriptors = [
      descriptor(
        id: "settings.open",
        title: "Open Settings",
        category: .settings,
        context: .workspace,
        availability: unavailable(
          reason: "Settings UI is not available yet.",
          diagnosticCode: "missing_settings_ui"
        )
      ),
      descriptor(
        id: "pane.split_right",
        title: "Split Right",
        category: .pane,
        context: .terminalPane,
        sideEffects: [.mutatesSession],
        availability: unavailable(
          reason: "Pane runtime is not available yet.",
          diagnosticCode: "missing_pane_runtime"
        )
      ),
      descriptor(
        id: "pane.split_down",
        title: "Split Down",
        category: .pane,
        context: .terminalPane,
        sideEffects: [.mutatesSession],
        availability: unavailable(
          reason: "Pane runtime is not available yet.",
          diagnosticCode: "missing_pane_runtime"
        )
      ),
      descriptor(
        id: "terminal.clear",
        title: "Clear Terminal",
        category: .terminal,
        context: .terminalPane,
        availability: { context in
          guard context.focusedPane?.kind.isTerminalLike == true else {
            return .unavailable(ActionUnavailable(
              reason: "No focused terminal pane is available.",
              diagnosticCode: "missing_terminal_pane"
            ))
          }
          return .unavailable(ActionUnavailable(
            reason: "Terminal runtime is not available yet.",
            diagnosticCode: "missing_terminal_runtime"
          ))
        }
      ),
      descriptor(
        id: "pane.close",
        title: "Close Pane",
        category: .pane,
        context: .terminalPane,
        sideEffects: [.mutatesSession],
        availability: unavailable(
          reason: "Pane runtime is not available yet.",
          diagnosticCode: "missing_pane_runtime"
        )
      ),
      descriptor(
        id: "git.commit",
        title: "Commit",
        category: .git,
        context: .gitPanel,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: { context in
          guard let repo = context.repo else {
            return .unavailable(ActionUnavailable(
              reason: "No Git repository is available for the focused context.",
              diagnosticCode: "missing_repo_context"
            ))
          }
          guard repo.hasStagedChanges else {
            return .unavailable(ActionUnavailable(
              reason: "No staged changes are available to commit.",
              diagnosticCode: "missing_staged_changes"
            ))
          }
          return .unavailable(ActionUnavailable(
            reason: "Git runtime is not available yet.",
            diagnosticCode: "missing_git_runtime"
          ))
        }
      ),
      descriptor(
        id: "git.discard_selected",
        title: "Discard Selected Changes",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)]),
        sideEffects: [.mutatesExternalState],
        requiresConfirmation: true,
        confirmationPrompt: ActionConfirmationPrompt(
          title: "Discard Changes",
          message: "Discard selected changes?",
          destructive: true
        ),
        recordsActivity: true,
        availability: { context in
          guard let repo = context.repo else {
            return .unavailable(ActionUnavailable(
              reason: "No Git repository is available for the focused context.",
              diagnosticCode: "missing_repo_context"
            ))
          }
          guard repo.selectedTarget != nil else {
            return .unavailable(ActionUnavailable(
              reason: "No Git change is selected.",
              diagnosticCode: "missing_git_selection"
            ))
          }
          return .unavailable(ActionUnavailable(
            reason: "Git runtime is not available yet.",
            diagnosticCode: "missing_git_runtime"
          ))
        }
      )
    ]

    return shellBackedDescriptors + futureRuntimeDescriptors
  }
}
```

Adapt the existing private descriptor helper to accept an optional `handler` argument:

```swift
handler: @escaping ActionHandler = { request, _ in
  .unavailable(ActionUnavailable(
    reason: "No handler is available for \(request.id.rawValue).",
    diagnosticCode: "missing_handler"
  ))
}
```

Keep the existing future descriptors and their availability behavior intact.

- [ ] **Step 5: Add files to the Xcode project**

Add `BuiltInShellActions.swift` and `BuiltInShellActionsTests.swift` to their targets.

- [ ] **Step 6: Update built-in catalog tests**

Update `IbudoTests/Commands/BuiltInActionCatalogTests.swift` to include `diagnostics.copy_action_context` in the expected built-in action IDs and to assert `command_palette.open` is available with shell handlers.

- [ ] **Step 7: Run command action tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-shell-actions-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/BuiltInShellActionsTests -only-testing:IbudoTests/BuiltInActionCatalogTests -only-testing:IbudoTests/CommandBoundaryTests
```

Expected: pass.

---

### Task 5: Add Command Palette Controller

**Files:**

- Create: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/CommandPaletteControllerTests.swift`

- [ ] **Step 1: Write failing controller tests**

Create `IbudoTests/CommandPaletteControllerTests.swift`:

```swift
import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class CommandPaletteControllerTests: XCTestCase {
  func testOpenCapturesContextAndResetsQuery() {
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      recordUsage: { _ in }
    )

    controller.query = "old"
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.query, "")
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
  }

  func testSearchUpdatesResultsAndSelection() {
    let row = RootSearchRow(
      id: "action:diagnostics.copy_action_context",
      kind: .action,
      title: "Copy Action Context",
      subtitle: "Diagnostics",
      category: "System",
      typeLabel: "Command",
      actionID: "diagnostics.copy_action_context",
      shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Open Command", actionID: "diagnostics.copy_action_context", enabled: true),
      secondaryActions: [RootSearchAction(title: "Actions", actionID: nil, enabled: false)]
    )
    let controller = CommandPaletteController(
      searchRows: { query in
        query.rawValue == "copy" ? [RootSearchSection(title: "Results", rows: [row])] : []
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("copy")

    XCTAssertEqual(controller.results.sections.first?.rows.first?.id, row.id)
    XCTAssertEqual(controller.selectedIndex, 0)
  }

  func testRunSelectedDispatchesWithCapturedContextAndRecordsSuccess() {
    var dispatchedContext: ActionContextSnapshot?
    var recorded: [ActionID] = []
    let row = Self.row()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, context in
        dispatchedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(dispatchedContext?.focusedWindowID, "window-1")
    XCTAssertEqual(recorded, ["diagnostics.copy_action_context"])
  }

  func testCommandKDoesNotDispatchSelectedRow() {
    var dispatchCount = 0
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        dispatchCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.showActionPanelUnavailable()

    XCTAssertEqual(dispatchCount, 0)
    XCTAssertEqual(controller.feedback, "Actions are not available yet.")
  }

  private static func row() -> RootSearchRow {
    RootSearchRow(
      id: "action:diagnostics.copy_action_context",
      kind: .action,
      title: "Copy Action Context",
      subtitle: "Diagnostics",
      category: "System",
      typeLabel: "Command",
      actionID: "diagnostics.copy_action_context",
      shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Open Command", actionID: "diagnostics.copy_action_context", enabled: true),
      secondaryActions: [RootSearchAction(title: "Actions", actionID: nil, enabled: false)]
    )
  }
}
```

- [ ] **Step 2: Run the failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-controller-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandPaletteControllerTests
```

Expected: fail because `CommandPaletteController` does not exist.

- [ ] **Step 3: Implement controller**

Create `IbudoAppShell/CommandPalette/CommandPaletteController.swift`:

```swift
import Foundation
import IbudoCommands
import IbudoCore
import Observation

@MainActor
@Observable
public final class CommandPaletteController {
  public private(set) var isOpen = false
  public var query = ""
  public private(set) var selectedIndex = 0
  public private(set) var openedContext: ActionContextSnapshot?
  public private(set) var results = RootSearchResult(sections: [])
  public private(set) var feedback: String?

  @ObservationIgnored private let searchRows: (RootSearchQuery) -> [RootSearchSection]
  @ObservationIgnored private let dispatch: (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  @ObservationIgnored private let recordUsage: (ActionID) -> Void

  public init(
    searchRows: @escaping (RootSearchQuery) -> [RootSearchSection],
    dispatch: @escaping (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult,
    recordUsage: @escaping (ActionID) -> Void
  ) {
    self.searchRows = searchRows
    self.dispatch = dispatch
    self.recordUsage = recordUsage
  }

  public func open(context: ActionContextSnapshot) {
    openedContext = context
    isOpen = true
    query = ""
    selectedIndex = 0
    feedback = nil
    refresh()
  }

  public func close() {
    isOpen = false
    query = ""
    selectedIndex = 0
    openedContext = nil
    results = RootSearchResult(sections: [])
    feedback = nil
  }

  public func updateQuery(_ value: String) {
    query = value
    selectedIndex = 0
    feedback = nil
    refresh()
  }

  public func moveSelection(_ delta: Int) {
    let rows = flatRows
    guard !rows.isEmpty else {
      selectedIndex = 0
      return
    }
    selectedIndex = max(0, min(rows.count - 1, selectedIndex + delta))
  }

  public func runSelected() {
    guard let context = openedContext else { return }
    guard let row = selectedRow, let actionID = row.primaryAction.actionID else { return }

    let result = dispatch(ActionRequest(id: actionID), context)
    switch result {
    case .succeeded(let receipt):
      recordUsage(receipt.actionID)
      close()
    case .unavailable(let unavailable):
      feedback = unavailable.reason
    case .requiresConfirmation:
      feedback = "Confirmation is not available yet."
      close()
    case .failed(let failure):
      feedback = failure.message
    }
  }

  public func showActionPanelUnavailable() {
    feedback = "Actions are not available yet."
  }

  public var flatRows: [RootSearchRow] {
    results.sections.flatMap(\.rows)
  }

  public var selectedRow: RootSearchRow? {
    let rows = flatRows
    guard rows.indices.contains(selectedIndex) else { return nil }
    return rows[selectedIndex]
  }

  private func refresh() {
    results = RootSearchResult(sections: searchRows(RootSearchQuery(query)))
  }
}
```

- [ ] **Step 4: Add files to the Xcode project**

Add `CommandPaletteController.swift` and `CommandPaletteControllerTests.swift` to their targets. Add `IbudoCommands` as a dependency of `IbudoAppShell` if not already present.

- [ ] **Step 5: Run controller tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-controller-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandPaletteControllerTests
```

Expected: pass.

---

### Task 6: Add SwiftUI Palette Overlay

**Files:**

- Create: `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift`
- Create: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/CommandPaletteOverlayTests.swift`

- [ ] **Step 1: Write failing overlay model tests**

Create `IbudoTests/CommandPaletteOverlayTests.swift`:

```swift
import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class CommandPaletteOverlayTests: XCTestCase {
  func testBottomBarShowsPrimaryActionAndActionsAffordance() {
    let row = RootSearchRow(
      id: "action:diagnostics.copy_action_context",
      kind: .action,
      title: "Copy Action Context",
      subtitle: "Diagnostics",
      category: "System",
      typeLabel: "Command",
      actionID: "diagnostics.copy_action_context",
      shortcutLabel: "cmd-shift-c",
      primaryAction: RootSearchAction(title: "Open Command", actionID: "diagnostics.copy_action_context", enabled: true),
      secondaryActions: [RootSearchAction(title: "Actions", actionID: nil, enabled: false)]
    )

    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "System", rows: [row])],
      selectedIndex: 0,
      feedback: nil
    )

    XCTAssertEqual(model.bottomPrimaryActionTitle, "Open Command")
    XCTAssertEqual(model.bottomShortcutLabel, "cmd-shift-c")
    XCTAssertEqual(model.actionsAffordanceLabel, "Actions")
  }

  func testSelectedRowTypeLabelIsAvailableForRendering() {
    let row = RootSearchRow(
      id: "action:diagnostics.copy_action_context",
      kind: .action,
      title: "Copy Action Context",
      subtitle: "Diagnostics",
      category: "System",
      typeLabel: "Command",
      actionID: "diagnostics.copy_action_context",
      shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Open Command", actionID: "diagnostics.copy_action_context", enabled: true),
      secondaryActions: []
    )

    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "System", rows: [row])],
      selectedIndex: 0,
      feedback: nil
    )

    XCTAssertEqual(model.flatRows.first?.typeLabel, "Command")
  }
}
```

- [ ] **Step 2: Run the failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-overlay-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandPaletteOverlayTests
```

Expected: fail because overlay render model does not exist.

- [ ] **Step 3: Add render model and overlay**

Create `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift`:

```swift
import IbudoCommands
import SwiftUI

public struct CommandPaletteRenderModel: Equatable {
  public let sections: [RootSearchSection]
  public let selectedIndex: Int
  public let feedback: String?

  public init(sections: [RootSearchSection], selectedIndex: Int, feedback: String?) {
    self.sections = sections
    self.selectedIndex = selectedIndex
    self.feedback = feedback
  }

  public var flatRows: [RootSearchRow] {
    sections.flatMap(\.rows)
  }

  public var selectedRow: RootSearchRow? {
    flatRows.indices.contains(selectedIndex) ? flatRows[selectedIndex] : nil
  }

  public var bottomPrimaryActionTitle: String {
    selectedRow?.primaryAction.title ?? "Open"
  }

  public var bottomShortcutLabel: String? {
    selectedRow?.shortcutLabel
  }

  public var actionsAffordanceLabel: String {
    "Actions"
  }
}

public struct CommandPaletteOverlay: View {
  @Bindable private var controller: CommandPaletteController

  public init(controller: CommandPaletteController) {
    self.controller = controller
  }

  public var body: some View {
    if controller.isOpen {
      ZStack(alignment: .top) {
        Color.black.opacity(0.001)
          .ignoresSafeArea()
          .onTapGesture { controller.close() }

        CommandPalettePanel(controller: controller)
          .frame(width: 720)
          .padding(.top, 34)
      }
    }
  }
}

private struct CommandPalettePanel: View {
  @Bindable var controller: CommandPaletteController

  var body: some View {
    let renderModel = CommandPaletteRenderModel(
      sections: controller.results.sections,
      selectedIndex: controller.selectedIndex,
      feedback: controller.feedback
    )

    VStack(spacing: 0) {
      CommandPaletteSearchField(
        text: $controller.query,
        onTextChange: controller.updateQuery,
        onSubmit: controller.runSelected,
        onEscape: controller.close,
        onMoveSelection: controller.moveSelection,
        onActions: controller.showActionPanelUnavailable
      )
      .frame(height: 58)

      Divider()

      CommandPaletteRows(model: renderModel) { row in
        if let index = controller.flatRows.firstIndex(where: { $0.id == row.id }) {
          controller.moveSelection(index - controller.selectedIndex)
        }
        controller.runSelected()
      }

      Divider()

      CommandPaletteBottomBar(model: renderModel)
        .frame(height: 42)
    }
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
    )
    .shadow(radius: 24, y: 12)
  }
}

private struct CommandPaletteRows: View {
  let model: CommandPaletteRenderModel
  let onRun: (RootSearchRow) -> Void

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(model.sections, id: \.title) { section in
          Text(section.title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

          ForEach(section.rows) { row in
            let index = model.flatRows.firstIndex(where: { $0.id == row.id }) ?? 0
            Button {
              onRun(row)
            } label: {
              CommandPaletteRow(row: row, isSelected: index == model.selectedIndex)
            }
            .buttonStyle(.plain)
          }
        }
      }
      .padding(.vertical, 6)
    }
    .frame(maxHeight: 420)
  }
}

private struct CommandPaletteRow: View {
  let row: RootSearchRow
  let isSelected: Bool

  var body: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title)
          .font(.system(size: 14, weight: .semibold))
        if let subtitle = row.subtitle {
          Text(subtitle)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
      }

      Spacer()

      Text(row.typeLabel)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 16)
    .frame(height: 42)
    .background(isSelected ? Color.primary.opacity(0.10) : Color.clear)
  }
}

private struct CommandPaletteBottomBar: View {
  let model: CommandPaletteRenderModel

  var body: some View {
    HStack(spacing: 12) {
      if let feedback = model.feedback {
        Text(feedback)
          .foregroundStyle(.secondary)
      }

      Spacer()

      Text(model.bottomPrimaryActionTitle)
        .font(.system(size: 13, weight: .semibold))

      if let shortcut = model.bottomShortcutLabel {
        Text(shortcut)
          .font(.system(size: 12, design: .monospaced))
          .foregroundStyle(.secondary)
      }

      Divider()
        .frame(height: 18)

      Text(model.actionsAffordanceLabel)
        .font(.system(size: 13, weight: .semibold))
      Text("cmd k")
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 16)
  }
}
```

- [ ] **Step 4: Add AppKit-backed search field**

Create `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`:

```swift
import AppKit
import SwiftUI

public struct CommandPaletteSearchField: NSViewRepresentable {
  @Binding var text: String
  let onTextChange: (String) -> Void
  let onSubmit: () -> Void
  let onEscape: () -> Void
  let onMoveSelection: (Int) -> Void
  let onActions: () -> Void

  public func makeNSView(context: Context) -> NSTextField {
    let field = CommandPaletteNSTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 24, weight: .semibold)
    field.placeholderString = "Search for apps and commands..."
    field.onSubmit = onSubmit
    field.onEscape = onEscape
    field.onMoveSelection = onMoveSelection
    field.onActions = onActions

    DispatchQueue.main.async {
      field.window?.makeFirstResponder(field)
    }

    return field
  }

  public func updateNSView(_ nsView: NSTextField, context: Context) {
    context.coordinator.parent = self
    if nsView.stringValue != text {
      nsView.stringValue = text
    }
    if let field = nsView as? CommandPaletteNSTextField {
      field.onSubmit = onSubmit
      field.onEscape = onEscape
      field.onMoveSelection = onMoveSelection
      field.onActions = onActions
    }
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  public final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: CommandPaletteSearchField

    init(parent: CommandPaletteSearchField) {
      self.parent = parent
    }

    public func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
      parent.onTextChange(field.stringValue)
    }
  }
}

final class CommandPaletteNSTextField: NSTextField {
  var onSubmit: () -> Void = {}
  var onEscape: () -> Void = {}
  var onMoveSelection: (Int) -> Void = { _ in }
  var onActions: () -> Void = {}

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
       event.charactersIgnoringModifiers?.lowercased() == "k" {
      onActions()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    switch event.specialKey {
    case .upArrow:
      onMoveSelection(-1)
    case .downArrow:
      onMoveSelection(1)
    case .carriageReturn:
      onSubmit()
    case .escape:
      onEscape()
    default:
      super.keyDown(with: event)
    }
  }
}
```

- [ ] **Step 5: Mount overlay in app shell**

Modify `IbudoAppShell/AppChrome/AppShellView.swift` to accept an optional controller and overlay it above chrome:

```swift
struct AppShellView: View {
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let activeSidebarMode = RightSidebarModeDescriptor.defaultMode
  private let composerState = ComposerEmptyState.noTerminalTarget
  @State private var inspectorPresented = true
  let commandPaletteController: CommandPaletteController?

  init(commandPaletteController: CommandPaletteController? = nil) {
    self.commandPaletteController = commandPaletteController
  }

  var body: some View {
    ZStack(alignment: .top) {
      shell

      if let commandPaletteController {
        CommandPaletteOverlay(controller: commandPaletteController)
      }
    }
  }

  private var shell: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        TitlebarSidebarRegion()
          .frame(width: AppChromeStyle.workspaceSidebarWidth)

        ResizeHandle(axis: .vertical)
          .frame(width: AppChromeStyle.resizeHandleWidth)

        ContextHeaderView()
      }
      .frame(height: AppChromeStyle.contextHeaderHeight)

      HStack(spacing: 0) {
        WorkspaceSidebarView()
          .frame(width: AppChromeStyle.workspaceSidebarWidth)

        ResizeHandle(axis: .vertical)
          .frame(width: AppChromeStyle.resizeHandleWidth)

        CenterShellView(
          composerState: composerState
        )
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      StatusBarView(modes: sidebarModes, activeMode: activeSidebarMode)
        .frame(height: AppChromeStyle.statusBarHeight)
    }
    .foregroundStyle(IbudoTheme.foreground)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .ignoresSafeArea(.container, edges: .top)
    .inspector(isPresented: $inspectorPresented) {
      RightSidebarView(modes: sidebarModes, activeMode: activeSidebarMode)
        .inspectorColumnWidth(
          min: activeModeMinimumWidth,
          ideal: activeModeDefaultWidth,
          max: activeModeMaximumWidth
        )
    }
  }
}
```

Keep the existing `activeModeMinimumWidth`, `activeModeDefaultWidth`, and `activeModeMaximumWidth` computed properties unchanged.

- [ ] **Step 6: Add files to the Xcode project**

Add overlay/search-field source files and overlay tests to their targets.

- [ ] **Step 7: Run overlay tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-overlay-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandPaletteOverlayTests
```

Expected: pass.

---

### Task 7: Wire Runtime Bootstrap And Routing

**Files:**

- Create: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/StorageLaunchBootstrap.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`

- [ ] **Step 1: Write failing runtime tests**

Create `IbudoTests/RuntimeLaunchBootstrapTests.swift`:

```swift
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

@MainActor
final class RuntimeLaunchBootstrapTests: XCTestCase {
  func testRuntimeCreatesPaletteControllerAndUsageStore() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in }
    )

    XCTAssertNotNil(runtime.commandPaletteController)
    XCTAssertNotNil(runtime.commandUsageStore)
  }

  func testOpenCommandPaletteActionOpensController() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in }
    )

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-1")
  }

  private static func migratedDatabase() throws -> AppDatabase {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let databaseURL = directory.appendingPathComponent("ibudo.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [.initialSchema]).migrate(database)
    return database
  }
}
```

- [ ] **Step 2: Run the failing runtime tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-runtime-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeLaunchBootstrapTests
```

Expected: fail because `RuntimeLaunchBootstrap` does not exist and storage bootstrap does not return the database.

- [ ] **Step 3: Return storage bootstrap result**

Modify `Ibudo/StorageLaunchBootstrap.swift`:

```swift
enum StorageLaunchBootstrap {
  static func bootstrap(
    bootstrapper: DatabaseBootstrapper = DatabaseBootstrapper(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) -> DatabaseBootstrapResult {
    do {
      let result = try bootstrapper.bootstrap()
      let summary = try DatabaseSummaryStore(database: result.database).summary(
        databaseURL: result.databaseURL,
        recoveryState: result.recoveryState
      )
      let detail = summaryDetail(summary)

      switch result.recoveryState {
      case .opened:
        recorder.record(.storageBootstrapOpened(detail))
      case .recovered:
        recorder.record(.storageBootstrapRecovered(detail))
      }
      return result
    } catch {
      let detail = failureDetail(error)
      recorder.record(.storageBootstrapFailed(detail))
      fatalError("Storage bootstrap failed: \(detail)")
    }
  }
}
```

- [ ] **Step 4: Add runtime bootstrap**

Create `Ibudo/RuntimeLaunchBootstrap.swift`:

```swift
import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage

@MainActor
final class IbudoRuntime {
  let configuration: ConfigurationBootstrapResult?
  let database: AppDatabase
  let commandRoutingRuntime: CommandRoutingRuntime
  let commandUsageStore: CommandUsageStore
  let commandPaletteController: CommandPaletteController

  init(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    commandRoutingRuntime: CommandRoutingRuntime,
    commandUsageStore: CommandUsageStore,
    commandPaletteController: CommandPaletteController
  ) {
    self.configuration = configuration
    self.database = database
    self.commandRoutingRuntime = commandRoutingRuntime
    self.commandUsageStore = commandUsageStore
    self.commandPaletteController = commandPaletteController
  }
}

@MainActor
enum RuntimeLaunchBootstrap {
  static func runtime(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    copyToPasteboard: @escaping (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
  ) throws -> IbudoRuntime {
    let usageStore = CommandUsageStore(database: database)
    let controllerBox = CommandPaletteControllerBox()

    let shellActions = ShellActionHandlers(
      openCommandPalette: { context in
        MainActor.assumeIsolated {
          controllerBox.controller?.open(context: context)
        }
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { context in
        let text = ShellActionContextFormatter.format(context)
        MainActor.assumeIsolated {
          copyToPasteboard(text)
        }
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      }
    )

    let registry = try ActionRegistry.builtIns(shellActions: shellActions)
    let shortcutResult = EffectiveShortcutMap.build(
      keymap: configuration?.keymap ?? .defaults,
      registry: registry
    )
    let dispatcher = ActionDispatcher(registry: registry)
    let router = ShortcutRouter(map: shortcutResult.map)

    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: shortcutLabels(from: shortcutResult.map)
    )
    let engine = RootSearchEngine()
    let controller = CommandPaletteController(
      searchRows: { query in
        let context = RootSearchContext(
          capturedActionContext: controllerBox.controller?.openedContext ?? ActionContextSnapshot(),
          activeContexts: [.workspace],
          paletteOpen: controllerBox.controller?.isOpen == true
        )
        let rows = source.rows(context: context)
        let usage = (try? usageStore.frecencyScores()) ?? [:]
        return engine.search(query, rows: rows, usage: usage, context: context, limit: 50).sections
      },
      dispatch: { request, context in
        dispatcher.dispatch(request, context: context)
      },
      recordUsage: { actionID in
        try? usageStore.recordUse(actionID: actionID)
      }
    )
    controllerBox.controller = controller

    return IbudoRuntime(
      configuration: configuration,
      database: database,
      commandRoutingRuntime: CommandRoutingRuntime(
        router: router,
        dispatcher: dispatcher,
        diagnostics: shortcutResult.diagnostics,
        conflictDiagnostics: shortcutResult.conflictDiagnostics
      ),
      commandUsageStore: usageStore,
      commandPaletteController: controller
    )
  }

  private static func shortcutLabels(from map: EffectiveShortcutMap) -> [ActionID: String] {
    Dictionary(uniqueKeysWithValues: map.allBindings().map { binding in
      (binding.actionID, binding.shortcut.normalized)
    })
  }
}

@MainActor
private final class CommandPaletteControllerBox {
  weak var controller: CommandPaletteController?
}
```

- [ ] **Step 5: Use retained runtime in app launch**

Modify `Ibudo/IbudoApp.swift` so `init()` creates one retained runtime:

```swift
@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController = WindowAppearanceController()
  @MainActor private let runtime: IbudoRuntime?

  init() {
    let configuration = ConfigurationLaunchBootstrap.bootstrap()
    let storage = StorageLaunchBootstrap.bootstrap()
    do {
      runtime = try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: storage.database
      )
    } catch {
      AppLifecycleLogger.shared.record(.warning(
        "runtime.bootstrap.failed \(LaunchFailureDetail.format(error))"
      ))
      runtime = nil
    }
  }

  var body: some Scene {
    WindowGroup {
      MainWindowView(commandPaletteController: runtime?.commandPaletteController) { window in
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
        CommandRoutingLaunchBootstrap.install(
          runtime: runtime?.commandRoutingRuntime,
          mainWindow: window
        )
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

- [ ] **Step 6: Thread controller through main window**

Modify `IbudoAppShell/Windowing/MainWindowView.swift` to pass the controller to `AppShellView`:

```swift
struct MainWindowView: View {
  let commandPaletteController: CommandPaletteController?
  let onWindowResolved: (NSWindow) -> Void

  init(
    commandPaletteController: CommandPaletteController? = nil,
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.onWindowResolved = onWindowResolved
  }

  var body: some View {
    AppShellView(commandPaletteController: commandPaletteController)
      .background(WindowAccessor(onWindowResolved: onWindowResolved))
  }
}
```

Keep existing window accessor behavior intact.

- [ ] **Step 7: Make route context observe palette state**

Modify `IbudoAppShell/Commands/AppShellRouteContextProvider.swift` to expose an injectable palette-open flag if the existing provider is static-only. The default should still return `false` when no controller is installed.

- [ ] **Step 8: Add files to the Xcode project**

Add `RuntimeLaunchBootstrap.swift` and runtime tests to their targets.

- [ ] **Step 9: Run runtime and routing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-runtime-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Expected: pass.

---

### Task 8: Final Verification

**Files:**

- Verify all files changed in Tasks 1-7

- [ ] **Step 1: Run focused command-system tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-focused-commands CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RootSearchEngineTests -only-testing:IbudoTests/ActionRootSearchSourceTests -only-testing:IbudoTests/BuiltInShellActionsTests -only-testing:IbudoTests/BuiltInActionCatalogTests -only-testing:IbudoTests/CommandBoundaryTests
```

Expected: pass.

- [ ] **Step 2: Run focused storage and palette tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-focused-ui-storage CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandUsageStoreTests -only-testing:IbudoTests/CommandPaletteControllerTests -only-testing:IbudoTests/CommandPaletteOverlayTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests
```

Expected: pass.

- [ ] **Step 3: Run full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: pass.

- [ ] **Step 4: Run format and lint**

Run:

```bash
just format
just lint
git diff --check
```

Expected: format completes, lint exits 0, whitespace check exits 0.

- [ ] **Step 5: Record completion evidence**

Create `docs/specs/2026-06-04-ibudo-command-system-03-completion.md` with:

```markdown
# command-system.03 Completion Evidence

Date: 2026-06-04

Implemented `command-system.03: Command Palette Foundation`.

## Scope Completed

- Added Root Search result models, action source, fuzzy matching, sectioning, and frecency ranking.
- Added SQLite-backed command usage recording over `command_usage`.
- Added shell-backed `command_palette.open` and `diagnostics.copy_action_context`.
- Added visible SwiftUI command palette overlay with search, selection, type labels, bottom bar, Return primary action, and `cmd+k` unavailable action-panel feedback.
- Wired app runtime retention for database, command routing, usage store, and palette controller.

## Verification

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-focused-commands CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RootSearchEngineTests -only-testing:IbudoTests/ActionRootSearchSourceTests -only-testing:IbudoTests/BuiltInShellActionsTests -only-testing:IbudoTests/BuiltInActionCatalogTests -only-testing:IbudoTests/CommandBoundaryTests
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-focused-ui-storage CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandUsageStoreTests -only-testing:IbudoTests/CommandPaletteControllerTests -only-testing:IbudoTests/CommandPaletteOverlayTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
just format
just lint
git diff --check
```

## Explicit Exclusions

- Snippet, file, pane, branch, stash, port, SSH host, theme, activity-log, and browser palette sources.
- Full selected-row action panel.
- Text-input and picker child flows.
- Confirmation modal UI.
- Activity Log persistence.
- Global hotkeys.
```

- [ ] **Step 6: Check final working tree**

Run:

```bash
git status --short
```

Expected: implementation files, tests, project updates, design/spec docs, and completion evidence are present. No commit.

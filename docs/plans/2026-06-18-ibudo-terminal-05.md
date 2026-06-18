# Ibudo Terminal 05 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement `terminal.05: Terminal Metadata Signals` for Ghostty terminal cwd, title, process-exit, progress, notification, and shell-integration metadata.
These signals reach Ibudo state and diagnostics through existing runtime ownership. Only eligible notification, shell-integration unavailable, and process-exit outcomes reach Activity Events. Focus remains routed through existing `pane.focus` state, not terminal metadata.

**Architecture:** Add small metadata value contracts in `IbudoCore`, pure metadata policy and typed signal contracts in `IbudoTerminalRuntime`, and an app-side `TerminalMetadataCoordinator` in `Ibudo`. Keep terminal lifecycle in `TerminalRuntimeRegistry`, process-exit policy in `TerminalExitRouter`, and pane/tab state in `WorkspaceTabStore`.

**Tech Stack:** Swift 6, Swift Testing, XCTest, AppKit, `libghostty-spm` (`GhosttyTerminal`), XcodeGen `project.yml`, Ibudo runtime traces, Ibudo Activity Events.

---

## Ground Rules

- Do not commit unless the user explicitly asks.
- Do not implement Files, Git, Ports, Restore, SSH, command history, command-block UI, process polling, macOS Notification Center, settings UI, diagnostics panel UI, config watchers, or terminal key/clipboard/search behavior.
- Run every `swift`, `xcodebuild`, `xcodegen`, and `just` command with this repo's required elevated execution mode. This includes `just generate`, `just swiftpm-test`, and every `just focused-test` invocation.
- Keep process exit routed through `TerminalExitRouter`.
- Keep focus routed through `pane.focus` and `WorkspaceTabStore.focusPaneContent`.
- Treat OSC titles as weak program-title signals, not process identity.
- Store only bounded metadata. Do not persist terminal byte streams, command text, terminal output, raw environment dumps, or auth material.
- Use SwiftPM for pure contracts and policy tests.
- Use Xcode component tests only for app bootstrap, coordinator, Activity Event, and runtime wiring coverage.
- Add files to `project.yml` only for Xcode test target membership changes, then run `just generate`.

## File Map

Create:

- `IbudoCore/Terminal/TerminalMetadataContracts.swift`
- `IbudoTerminalRuntime/TerminalMetadataPolicy.swift`
- `IbudoTerminalRuntime/TerminalConfig/TerminalShellIntegrationConfigScanner.swift`
- `Ibudo/TerminalMetadataCoordinator.swift`
- `IbudoTests/TerminalMetadataTestScheduler.swift`
- `SwiftPMTests/IbudoCoreSwiftPMTests/TerminalMetadataContractSwiftPMTests.swift`
- `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests.swift`
- `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalMetadataPolicySwiftPMTests.swift`
- `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalShellIntegrationConfigScannerSwiftPMTests.swift`
- `IbudoTests/TerminalMetadataCoordinatorTests.swift`
- `IbudoTests/TerminalRuntime/TerminalMetadataAppHostTests.swift`

Modify:

- `IbudoCore/Terminal/TerminalPaneContracts.swift`
- `IbudoCore/Diagnostics/SensitiveDataRedaction.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- `Ibudo/WorkspaceTabActionContextProjection.swift`
- `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- `IbudoTerminalRuntime/TerminalRuntimeDebugSnapshot.swift`
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- `Ibudo/TerminalRuntimeBootstrap.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/IbudoApp.swift`
- `Ibudo/PaneActionRuntimeHandlers.swift`
- `Ibudo/PaneActionRuntimeDispatch.swift`
- `Ibudo/TerminalExitRouter.swift`
- `IbudoTests/TerminalConfigReloadCoordinatorTests.swift`
- `project.yml`

Gated docs, update only after automated verification passes and the user confirms Task 8 runtime verification:

- `docs/specs/2026-06-02-ibudo-task-completion.md`
- `docs/specs/2026-06-18-ibudo-terminal-05-design.md`

## Test Gate Map

- SwiftPM: `TerminalPaneContext` metadata defaults, pane title precedence, cwd/title/progress/notification policy, registry stale-signal behavior.
- `IbudoComponentTests`: `TerminalMetadataCoordinator`, runtime bootstrap binding, action-context projection, Activity Events, process-exit diagnostics, config reload preservation.
- `IbudoIntegrationTests`: deterministic app-host wiring coverage using a headless adapter. Real Ghostty/runtime verification is user-owned and is not run by the implementing agent.

Run narrow checks while iterating:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalMetadataAppHostTests
```

Run all test commands through this repo's `just` recipes. Use `just swiftpm-test` for SwiftPM checks and `just focused-test ...` for focused Xcode checks; run every `just` invocation with this repo's required elevated execution mode.

## Task 1: Add Core Metadata And Pane Title Contracts

**Files:**

- Create: `IbudoCore/Terminal/TerminalMetadataContracts.swift`
- Modify: `IbudoCore/Terminal/TerminalPaneContracts.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/TerminalMetadataContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests.swift`

- [ ] **Step 1: Add failing core metadata tests**

Add `SwiftPMTests/IbudoCoreSwiftPMTests/TerminalMetadataContractSwiftPMTests.swift`:

```swift
import Foundation
import IbudoCore
import Testing

@Suite("Terminal metadata contracts")
struct TerminalMetadataContractSwiftPMTests {
  @Test func terminalPaneContextDefaultsMetadata() {
    let context = TerminalPaneContext(requestedCWD: "/repo")

    #expect(context.requestedCWD == "/repo")
    #expect(context.reportedCWD == nil)
    #expect(context.effectiveCWD == "/repo")
    #expect(context.titleMetadata.programTitle == nil)
    #expect(context.metadataSnapshot.titleSource == .fallback)
    #expect(context.shellIntegrationStatus == .requested)
  }

  @Test func terminalPaneContextDecodesOldShapeWithMetadataDefaults() throws {
    let data = #"{"requestedCWD":"/repo","reportedCWD":"/repo/app"}"#.data(using: .utf8)!

    let context = try JSONDecoder().decode(TerminalPaneContext.self, from: data)

    #expect(context.requestedCWD == "/repo")
    #expect(context.reportedCWD == "/repo/app")
    #expect(context.titleMetadata == TerminalTitleMetadata())
    #expect(context.shellIntegrationStatus == .requested)
    #expect(context.environmentOverrides.isEmpty)
    #expect(context.terminalProfileID == nil)
    #expect(context.startupIntent == .localShell)
  }

  @Test func terminalTitleMetadataCapsProgramTitle() {
    let title = String(repeating: "a", count: 200)
    let metadata = TerminalTitleMetadata(
      programTitle: title,
      lastReportedTitle: title,
      lastAcceptedAt: Date(timeIntervalSince1970: 10)
    )

    #expect(metadata.programTitle?.count == 160)
    #expect(metadata.lastReportedTitle?.count == 160)
  }

  @Test func terminalMetadataSnapshotReportsEffectiveCWD() {
    let snapshot = TerminalMetadataSnapshot(
      requestedCWD: "/repo",
      reportedCWD: "/repo/app",
      titleMetadata: TerminalTitleMetadata(programTitle: "zsh"),
      titleSource: .program
    )

    #expect(snapshot.effectiveCWD == "/repo/app")
    #expect(snapshot.titleMetadata.programTitle == "zsh")
    #expect(snapshot.titleSource == .program)
  }
}
```

- [ ] **Step 2: Run core metadata tests and confirm they fail**

Run:

```sh
just swiftpm-test
```

Expected: fail because `TerminalTitleMetadata`, `TerminalShellIntegrationStatus`, and `TerminalMetadataSnapshot` do not exist.

- [ ] **Step 3: Add core metadata contracts**

Create `IbudoCore/Terminal/TerminalMetadataContracts.swift`:

```swift
import Foundation

public enum TerminalTitleSource: String, Sendable, Codable, Equatable {
  case userOverride = "user_override"
  case program
  case fallback
}

public struct TerminalTitleMetadata: Sendable, Codable, Equatable {
  public static let maxTitleCharacters = 160

  public var programTitle: String?
  public var lastReportedTitle: String?
  public var lastAcceptedAt: Date?

  public init(
    programTitle: String? = nil,
    lastReportedTitle: String? = nil,
    lastAcceptedAt: Date? = nil
  ) {
    self.programTitle = programTitle.map(Self.capped)
    self.lastReportedTitle = lastReportedTitle.map(Self.capped)
    self.lastAcceptedAt = lastAcceptedAt
  }

  private static func capped(_ value: String) -> String {
    String(value.prefix(maxTitleCharacters))
  }
}

public enum TerminalShellIntegrationStatus: String, Sendable, Codable, Equatable {
  case requested
  case injected
  case unavailable
  case disabled
}

public enum TerminalMetadataProgressState: String, Sendable, Codable, Equatable {
  case none
  case set
  case indeterminate
  case paused
  case error
}

public struct TerminalProgressMetadata: Sendable, Codable, Equatable {
  public var state: TerminalMetadataProgressState
  public var percent: Int?
  public var updatedAt: Date?

  public init(
    state: TerminalMetadataProgressState = .none,
    percent: Int? = nil,
    updatedAt: Date? = nil
  ) {
    self.state = state
    self.percent = percent.map { min(max($0, 0), 100) }
    self.updatedAt = updatedAt
  }
}

public struct TerminalNotificationMetadata: Sendable, Codable, Equatable {
  public static let maxSummaryCharacters = 200

  public var lastTitle: String?
  public var lastBodySummary: String?
  public var unreadCount: Int
  public var updatedAt: Date?

  public init(
    lastTitle: String? = nil,
    lastBodySummary: String? = nil,
    unreadCount: Int = 0,
    updatedAt: Date? = nil
  ) {
    self.lastTitle = lastTitle.map(Self.capped)
    self.lastBodySummary = lastBodySummary.map(Self.capped)
    self.unreadCount = max(0, unreadCount)
    self.updatedAt = updatedAt
  }

  private static func capped(_ value: String) -> String {
    String(value.prefix(maxSummaryCharacters))
  }
}

public struct TerminalMetadataSnapshot: Sendable, Codable, Equatable {
  public var requestedCWD: String?
  public var reportedCWD: String?
  public var titleMetadata: TerminalTitleMetadata
  public var titleSource: TerminalTitleSource
  public var shellIntegrationStatus: TerminalShellIntegrationStatus
  public var progressMetadata: TerminalProgressMetadata
  public var notificationMetadata: TerminalNotificationMetadata

  public init(
    requestedCWD: String? = nil,
    reportedCWD: String? = nil,
    titleMetadata: TerminalTitleMetadata = TerminalTitleMetadata(),
    titleSource: TerminalTitleSource = .fallback,
    shellIntegrationStatus: TerminalShellIntegrationStatus = .requested,
    progressMetadata: TerminalProgressMetadata = TerminalProgressMetadata(),
    notificationMetadata: TerminalNotificationMetadata = TerminalNotificationMetadata()
  ) {
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.titleMetadata = titleMetadata
    self.titleSource = titleSource
    self.shellIntegrationStatus = shellIntegrationStatus
    self.progressMetadata = progressMetadata
    self.notificationMetadata = notificationMetadata
  }

  public var effectiveCWD: String? {
    reportedCWD ?? requestedCWD
  }
}
```

- [ ] **Step 4: Extend `TerminalPaneContext`**

Modify `IbudoCore/Terminal/TerminalPaneContracts.swift`:

```swift
public struct TerminalPaneContext: Sendable, Codable, Equatable {
  public var requestedCWD: String
  public var reportedCWD: String?
  public var titleMetadata: TerminalTitleMetadata
  public var shellIntegrationStatus: TerminalShellIntegrationStatus
  public var environmentOverrides: [String: String]
  public var terminalProfileID: String?
  public var startupIntent: TerminalStartupIntent

  public init(
    requestedCWD: String,
    reportedCWD: String? = nil,
    titleMetadata: TerminalTitleMetadata = TerminalTitleMetadata(),
    shellIntegrationStatus: TerminalShellIntegrationStatus = .requested,
    environmentOverrides: [String: String] = [:],
    terminalProfileID: String? = nil,
    startupIntent: TerminalStartupIntent = .localShell
  ) {
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.titleMetadata = titleMetadata
    self.shellIntegrationStatus = shellIntegrationStatus
    self.environmentOverrides = environmentOverrides
    self.terminalProfileID = terminalProfileID
    self.startupIntent = startupIntent
  }

  private enum CodingKeys: String, CodingKey {
    case requestedCWD
    case reportedCWD
    case titleMetadata
    case shellIntegrationStatus
    case environmentOverrides
    case terminalProfileID
    case startupIntent
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    requestedCWD = try container.decode(String.self, forKey: .requestedCWD)
    reportedCWD = try container.decodeIfPresent(String.self, forKey: .reportedCWD)
    titleMetadata =
      try container.decodeIfPresent(TerminalTitleMetadata.self, forKey: .titleMetadata)
      ?? TerminalTitleMetadata()
    shellIntegrationStatus =
      try container.decodeIfPresent(TerminalShellIntegrationStatus.self, forKey: .shellIntegrationStatus)
      ?? .requested
    environmentOverrides =
      try container.decodeIfPresent([String: String].self, forKey: .environmentOverrides)
      ?? [:]
    terminalProfileID = try container.decodeIfPresent(String.self, forKey: .terminalProfileID)
    startupIntent =
      try container.decodeIfPresent(TerminalStartupIntent.self, forKey: .startupIntent)
      ?? .localShell
  }

  public var effectiveCWD: String {
    reportedCWD ?? requestedCWD
  }

  public var metadataSnapshot: TerminalMetadataSnapshot {
    TerminalMetadataSnapshot(
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      titleMetadata: titleMetadata,
      titleSource: titleMetadata.programTitle == nil ? .fallback : .program,
      shellIntegrationStatus: shellIntegrationStatus
    )
  }
}
```

`TerminalPaneContext.metadataSnapshot` intentionally contains only persistent pane metadata. It may derive `.program` from `titleMetadata.programTitle`, but it cannot report user-title override or focus state because those are pane/store properties. Progress and notification fields are transient runtime metadata and are updated directly on `TerminalRuntimeRegistry` snapshots in Task 4.

- [ ] **Step 5: Add failing pane metadata tests**

Add `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests.swift`:

```swift
import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

@MainActor
@Suite("Workspace tab terminal metadata")
struct WorkspaceTabTerminalMetadataSwiftPMTests {
  @Test func paneEffectiveTitleUsesUserOverrideProgramTitleThenFallback() {
    let programPane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/repo",
        titleMetadata: TerminalTitleMetadata(programTitle: "vite dev")
      ),
      fallbackTitle: "Terminal 1"
    )
    let userPane = PaneContentRecord(
      id: "pane-2",
      displayIndex: 2,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/repo",
        titleMetadata: TerminalTitleMetadata(programTitle: "ignored")
      ),
      titleOverride: "server",
      fallbackTitle: "Terminal 2"
    )
    let fallbackPane = PaneContentRecord(
      id: "pane-3",
      displayIndex: 3,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/repo"),
      fallbackTitle: "Terminal 3"
    )

    #expect(programPane.effectiveTitle == "vite dev")
    #expect(userPane.effectiveTitle == "server")
    #expect(fallbackPane.effectiveTitle == "Terminal 3")
  }

  @Test func storeRecordsProgramTitleWithoutOverwritingUserOverride() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    #expect(store.recordTerminalProgramTitle("zsh", for: "pane-1", acceptedAt: Date(timeIntervalSince1970: 10)))
    _ = store.renamePaneContent("pane-1", in: "tab-1", title: "shell")

    let pane = store.selectedTab?.paneContents.first

    #expect(pane?.terminalContext?.titleMetadata.programTitle == "zsh")
    #expect(pane?.effectiveTitle == "shell")
    #expect(store.terminalMetadataSnapshot(for: "pane-1")?.titleSource == .program)
    #expect(store.terminalPaneLocation(for: "pane-1")?.titleSource == .userOverride)
    #expect(store.terminalPaneLocation(for: "pane-1")?.hasUserTitleOverride == true)
    #expect(store.terminalPaneLocation(for: "pane-1")?.isFocused == true)
  }

  @Test func terminalMetadataSnapshotIncludesCurrentCWDAndTitle() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    #expect(store.recordTerminalReportedCWD("/repo", for: "pane-1"))
    #expect(store.recordTerminalProgramTitle("zsh", for: "pane-1", acceptedAt: Date(timeIntervalSince1970: 10)))

    let snapshot = store.terminalMetadataSnapshot(for: "pane-1")

    #expect(snapshot?.requestedCWD == "/Users/example")
    #expect(snapshot?.reportedCWD == "/repo")
    #expect(snapshot?.effectiveCWD == "/repo")
    #expect(snapshot?.titleMetadata.programTitle == "zsh")
    #expect(snapshot?.titleSource == .program)
  }

  @Test func terminalPaneLocationFocusRequiresSelectedWorkspaceTab() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    #expect(store.terminalPaneLocation(for: "pane-1")?.isFocused == true)
    #expect(store.createTab() == .created("tab-2"))
    #expect(store.terminalPaneLocation(for: "pane-1")?.isFocused == false)
    #expect(store.terminalPaneLocation(for: "pane-2")?.isFocused == true)
  }

  @Test func newPaneAndTabInheritAcceptedEffectiveCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    #expect(store.recordTerminalReportedCWD("/repo/app", for: "pane-1"))

    let reserved = store.reservePlaceholderPaneIdentity(
      for: "tab-1",
      inheritingFrom: "pane-1"
    )
    #expect(reserved.paneContent.terminalContext?.requestedCWD == "/repo/app")

    #expect(store.createTab() == .created("tab-2"))
    let createdTab = store.tabs.first { $0.id == "tab-2" }
    #expect(createdTab?.paneContents.first?.terminalContext?.requestedCWD == "/repo/app")
  }
}
```

- [ ] **Step 6: Run pane metadata tests and confirm they fail**

Run:

```sh
just swiftpm-test
```

Expected: fail because pane effective title ignores program title and store metadata methods do not exist.

- [ ] **Step 7: Update pane models and store methods**

Modify `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`:

```swift
public var effectiveTitle: String {
  titleOverride ?? terminalContext?.titleMetadata.programTitle ?? fallbackTitle
}
```

Add these public methods to `WorkspaceTabStore`:

```swift
@discardableResult
public func recordTerminalProgramTitle(
  _ title: String,
  for paneContentID: PaneContentID,
  acceptedAt: Date = Date()
) -> Bool {
  updateTerminalContext(for: paneContentID) { context in
    context.titleMetadata = TerminalTitleMetadata(
      programTitle: title,
      lastReportedTitle: title,
      lastAcceptedAt: acceptedAt
    )
  }
}

@discardableResult
public func recordTerminalShellIntegrationStatus(
  _ status: TerminalShellIntegrationStatus,
  for paneContentID: PaneContentID
) -> Bool {
  updateTerminalContext(for: paneContentID) { context in
    context.shellIntegrationStatus = status
  }
}

public func terminalMetadataSnapshot(
  for paneContentID: PaneContentID
) -> TerminalMetadataSnapshot? {
  for tab in tabs {
    guard let pane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
      continue
    }
    guard pane.kind == .terminal, let context = pane.terminalContext else {
      return nil
    }
    return context.metadataSnapshot
  }
  return nil
}

public func terminalPaneLocation(
  for paneContentID: PaneContentID
) -> TerminalPaneLocation? {
  for tab in tabs {
    guard let pane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
      continue
    }
    guard pane.kind == .terminal, let context = pane.terminalContext else {
      return nil
    }
    let isAppFocused = tab.id == selectedTabID && tab.focusState.focusedPaneContentID == paneContentID
    return TerminalPaneLocation(
      workspaceTabID: tab.id,
      paneContentID: paneContentID,
      paneIndex: pane.displayIndex,
      paneTitle: pane.effectiveTitle,
      titleSource:
        pane.titleOverride != nil
        ? .userOverride
        : context.titleMetadata.programTitle == nil ? .fallback : .program,
      hasUserTitleOverride: pane.titleOverride != nil,
      requestedCWD: context.requestedCWD,
      reportedCWD: context.reportedCWD,
      effectiveCWD: context.effectiveCWD,
      isFocused: isAppFocused
    )
  }
  return nil
}

@discardableResult
private func updateTerminalContext(
  for paneContentID: PaneContentID,
  mutate: (inout TerminalPaneContext) -> Void
) -> Bool {
  guard
    let tabIndex = tabs.firstIndex(where: { tab in
      tab.paneContents.contains { $0.id == paneContentID }
    }),
    let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneContentID }),
    tabs[tabIndex].paneContents[paneIndex].kind == .terminal,
    var context = tabs[tabIndex].paneContents[paneIndex].terminalContext
  else {
    return false
  }

  mutate(&context)
  tabs[tabIndex].paneContents[paneIndex].terminalContext = context
  tabs[tabIndex].updatedAt = Date()
  return true
}
```

Add `TerminalPaneLocation` near the other workspace tab result types:

```swift
public struct TerminalPaneLocation: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var paneIndex: Int
  public var paneTitle: String
  public var titleSource: TerminalTitleSource
  public var hasUserTitleOverride: Bool
  public var requestedCWD: String
  public var reportedCWD: String?
  public var effectiveCWD: String
  public var isFocused: Bool

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    paneTitle: String,
    titleSource: TerminalTitleSource,
    hasUserTitleOverride: Bool,
    requestedCWD: String,
    reportedCWD: String?,
    effectiveCWD: String,
    isFocused: Bool
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.paneTitle = paneTitle
    self.titleSource = titleSource
    self.hasUserTitleOverride = hasUserTitleOverride
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.effectiveCWD = effectiveCWD
    self.isFocused = isFocused
  }
}
```

Update `recordTerminalReportedCWD` to call `updateTerminalContext`:

```swift
@discardableResult
public func recordTerminalReportedCWD(
  _ cwd: String,
  for paneContentID: PaneContentID
) -> Bool {
  updateTerminalContext(for: paneContentID) { context in
    context.reportedCWD = cwd
  }
}
```

- [ ] **Step 8: Update workspace tab display projection**

In `WorkspaceTabActionContextProjection.swift`, add one title projection helper:

```swift
private func projectedWorkspaceTabTitle(_ tab: WorkspaceTabRecord) -> String {
  tab.userTitleOverride
    ?? tab.paneContents.first { $0.id == tab.focusState.focusedPaneContentID }?.effectiveTitle
    ?? tab.fallbackTitle
}
```

Use it in `workspaceTabContext(for:)` and `selectedWorkspaceTabContext()`:

```swift
return WorkspaceTabContext(
  id: tab.id,
  index: tab.displayIndex,
  title: projectedWorkspaceTabTitle(tab)
)
```

Use it in `workspaceTabStripModel()`:

```swift
func workspaceTabStripModel() -> WorkspaceTabStripModel {
  WorkspaceTabStripModel(
    tabs: tabs.map { tab in
      return WorkspaceTabStripItem(
        id: tab.id,
        index: tab.displayIndex,
        title: projectedWorkspaceTabTitle(tab),
        isSelected: tab.id == selectedTabID
      )
    },
    selectedTabID: selectedTabID
  )
}
```

Leave `WorkspaceTabRecord.effectiveTitle` unchanged unless tests prove it is the only display projection path that must change. Prefer the explicit projection above so stable tab record semantics stay narrow.

`WorkspaceTabActionContextProjection.model` is cached. After terminal metadata changes a visible pane title, the implementation must invalidate the projection by calling `WorkspaceTabActionContextProjection.refresh()` through the app's existing projection refresh path. Add or update a component test that:

1. Builds a `WorkspaceTabActionContextProjection` from a runtime fixture.
2. Applies a debounced terminal title update through `TerminalMetadataCoordinator`.
3. Calls the same refresh/invalidation path the app will use.
4. Asserts `projection.model.tabs.first?.title == "vite dev"` when the focused pane has no user title override.

Update existing tests that intentionally expected `"Tab 1"` after focused terminal title metadata; do not leave stale assertions that conflict with focused-pane title projection.

- [ ] **Step 9: Run core and pane metadata tests**

Run:

```sh
just swiftpm-test
```

Expected: pass.

## Task 2: Add Pure Terminal Metadata Policy

**Files:**

- Create: `IbudoTerminalRuntime/TerminalMetadataPolicy.swift`
- Modify: `IbudoCore/Diagnostics/SensitiveDataRedaction.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalMetadataPolicySwiftPMTests.swift`

- [ ] **Step 1: Add failing policy tests**

Add `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalMetadataPolicySwiftPMTests.swift`:

```swift
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("Terminal metadata policy")
struct TerminalMetadataPolicySwiftPMTests {
  @Test func cwdPolicyAcceptsExistingAbsoluteLocalDirectory() throws {
    let directory = try makeDirectory()
    let policy = TerminalMetadataPolicy(fileManager: .default, homeDirectory: "/Users/example")

    let decision = policy.acceptWorkingDirectory(directory.path)

    #expect(decision == .accepted(directory.path))
  }

  @Test func cwdPolicyRejectsEmptyRelativeRemoteAndMissingPaths() {
    let policy = TerminalMetadataPolicy(fileManager: .default, homeDirectory: "/Users/example")

    #expect(policy.acceptWorkingDirectory(" ") == .ignored(reason: "empty"))
    #expect(policy.acceptWorkingDirectory("src") == .ignored(reason: "relative"))
    #expect(policy.acceptWorkingDirectory("ssh://host/repo") == .ignored(reason: "remote"))
    #expect(policy.acceptWorkingDirectory("/path/that/does/not/exist") == .ignored(reason: "missing"))
  }

  @Test func titlePolicyRejectsEmptyPathLikeAndUnchangedTitles() {
    let policy = TerminalMetadataPolicy(fileManager: .default, homeDirectory: "/Users/example")
    let context = TerminalTitlePolicyContext(
      requestedCWD: "/Users/example/repo",
      reportedCWD: "/Users/example/repo/app",
      currentProgramTitle: "zsh"
    )

    #expect(policy.acceptTitle(" ", context: context) == .ignored(reason: "empty"))
    #expect(policy.acceptTitle("/Users/example/repo/app", context: context) == .ignored(reason: "path"))
    #expect(policy.acceptTitle("~/repo/app", context: context) == .ignored(reason: "path"))
    #expect(policy.acceptTitle("zsh", context: context) == .ignored(reason: "unchanged"))
  }

  @Test func titlePolicyCapsAcceptedTitle() {
    let policy = TerminalMetadataPolicy(fileManager: .default, homeDirectory: "/Users/example")
    let rawTitle = String(repeating: "x", count: 200)

    let decision = policy.acceptTitle(
      rawTitle,
      context: TerminalTitlePolicyContext(
        requestedCWD: "/repo",
        reportedCWD: nil,
        currentProgramTitle: nil
      )
    )

    #expect(decision == .accepted(String(repeating: "x", count: 160)))
  }

  @Test func titlePolicyIgnoresRepeatedOverlongTitleAfterCapping() {
    let policy = TerminalMetadataPolicy(fileManager: .default, homeDirectory: "/Users/example")
    let rawTitle = String(repeating: "x", count: 200)
    let cappedTitle = String(repeating: "x", count: 160)

    let decision = policy.acceptTitle(
      rawTitle,
      context: TerminalTitlePolicyContext(
        requestedCWD: "/repo",
        reportedCWD: nil,
        currentProgramTitle: cappedTitle
      )
    )

    #expect(decision == .ignored(reason: "unchanged"))
  }

  @Test func progressPolicyNormalizesPercent() {
    let policy = TerminalMetadataPolicy(fileManager: .default, homeDirectory: "/Users/example")

    #expect(policy.normalizeProgress(state: .set, percent: 140).percent == 100)
    #expect(policy.normalizeProgress(state: .set, percent: -5).percent == 0)
    #expect(policy.normalizeProgress(state: .indeterminate, percent: 50).percent == nil)
  }

  @Test func notificationPolicyRedactsAndBoundsText() {
    let policy = TerminalMetadataPolicy(fileManager: .default, homeDirectory: "/Users/example")
    let raw = "token=abc123 " + String(repeating: "x", count: 240)

    let sanitized = policy.sanitizeNotificationText(raw)

    #expect(!sanitized.contains("abc123"))
    #expect(sanitized.contains("[redacted]"))
    #expect(sanitized.count <= TerminalNotificationMetadata.maxSummaryCharacters)
  }

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-metadata-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}
```

- [ ] **Step 2: Run policy tests and confirm they fail**

Run:

```sh
just swiftpm-test
```

Expected: fail because `TerminalMetadataPolicy` and decision types do not exist.

- [ ] **Step 3: Implement the policy**

Create `IbudoTerminalRuntime/TerminalMetadataPolicy.swift`:

```swift
import Foundation
import IbudoCore

public enum TerminalMetadataCWDDecision: Equatable, Sendable {
  case accepted(String)
  case ignored(reason: String)
}

public struct TerminalTitlePolicyContext: Equatable, Sendable {
  public var requestedCWD: String?
  public var reportedCWD: String?
  public var currentProgramTitle: String?

  public init(
    requestedCWD: String?,
    reportedCWD: String?,
    currentProgramTitle: String?
  ) {
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.currentProgramTitle = currentProgramTitle
  }
}

public enum TerminalMetadataTitleDecision: Equatable, Sendable {
  case accepted(String)
  case ignored(reason: String)
}

public struct TerminalMetadataPolicy {
  private let fileManager: FileManager
  private let homeDirectory: String
  private let redaction: SensitiveDataRedaction

  public init(
    fileManager: FileManager = .default,
    homeDirectory: String = NSHomeDirectory(),
    redaction: SensitiveDataRedaction = SensitiveDataRedaction()
  ) {
    self.fileManager = fileManager
    self.homeDirectory = homeDirectory
    self.redaction = redaction
  }

  public func acceptWorkingDirectory(_ rawValue: String) -> TerminalMetadataCWDDecision {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .ignored(reason: "empty")
    }
    guard !isRemotePath(trimmed) else {
      return .ignored(reason: "remote")
    }
    guard trimmed.hasPrefix("/") else {
      return .ignored(reason: "relative")
    }

    var isDirectory = ObjCBool(false)
    guard fileManager.fileExists(atPath: trimmed, isDirectory: &isDirectory) else {
      return .ignored(reason: "missing")
    }
    guard isDirectory.boolValue else {
      return .ignored(reason: "not_directory")
    }

    return .accepted(trimmed)
  }

  public func acceptTitle(
    _ rawValue: String,
    context: TerminalTitlePolicyContext
  ) -> TerminalMetadataTitleDecision {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .ignored(reason: "empty")
    }
    guard !pathLikeTitles(context: context).contains(trimmed) else {
      return .ignored(reason: "path")
    }
    let candidate = String(trimmed.prefix(TerminalTitleMetadata.maxTitleCharacters))
    guard candidate != context.currentProgramTitle else {
      return .ignored(reason: "unchanged")
    }

    return .accepted(candidate)
  }

  public func normalizeProgress(
    state: TerminalMetadataProgressState,
    percent: Int?,
    updatedAt: Date = Date()
  ) -> TerminalProgressMetadata {
    switch state {
    case .none, .indeterminate, .paused, .error:
      return TerminalProgressMetadata(state: state, percent: nil, updatedAt: updatedAt)
    case .set:
      return TerminalProgressMetadata(state: .set, percent: percent, updatedAt: updatedAt)
    }
  }

  public func sanitizeNotificationText(_ value: String) -> String {
    redaction.sanitizeNotificationText(
      value.trimmingCharacters(in: .whitespacesAndNewlines),
      maxLength: TerminalNotificationMetadata.maxSummaryCharacters
    )
  }

  private func isRemotePath(_ value: String) -> Bool {
    value.contains("://") || value.hasPrefix("ssh:")
  }

  private func pathLikeTitles(context: TerminalTitlePolicyContext) -> Set<String> {
    let paths = [context.requestedCWD, context.reportedCWD].compactMap { $0 }
    return Set(paths.flatMap { path in
      [path, homeRelative(path)]
    })
  }

  private func homeRelative(_ path: String) -> String {
    guard path == homeDirectory || path.hasPrefix(homeDirectory + "/") else {
      return path
    }
    if path == homeDirectory {
      return "~"
    }
    return "~" + path.dropFirst(homeDirectory.count)
  }
}
```

Extend `IbudoCore/Diagnostics/SensitiveDataRedaction.swift` with `sanitizeNotificationText(_:maxLength:)`, reusing the existing authorization-token sanitizers and adding key-value redaction for sensitive keys such as `password`, `passwd`, `token`, `secret`, and API key variants. Keep notification redaction in the shared helper so Activity Events, runtime traces, and terminal snapshots use the same policy:

```swift
public func sanitizeNotificationText(_ string: String, maxLength: Int? = nil) -> String {
  var sanitized = sanitizeAuthorizationSubstrings(string)
  sanitized = sanitizeSensitiveKeyValuePairs(sanitized)
  guard let maxLength else { return sanitized }
  return truncate(sanitized, to: maxLength)
}

private func sanitizeSensitiveKeyValuePairs(_ string: String) -> String {
  guard let regex = Self.sensitiveKeyValueRegex else { return string }
  let range = NSRange(string.startIndex..., in: string)
  return regex.stringByReplacingMatches(
    in: string,
    options: [],
    range: range,
    withTemplate: "$1=\(replacement)"
  )
}

private static let sensitiveKeyValueRegex: NSRegularExpression? = {
  let pattern = #"(?i)\b(password|passwd|token|secret|api[_-]?key)\s*=\s*\S+"#
  return try? NSRegularExpression(pattern: pattern, options: [])
}()
```

- [ ] **Step 4: Run policy tests**

Run:

```sh
just swiftpm-test
```

Expected: pass.

## Task 3: Add Runtime Metadata Signals And Registry Guards

**Files:**

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeDebugSnapshot.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`

- [ ] **Step 1: Add failing registry metadata tests**

Append to `TerminalRuntimeRegistryTests`:

```swift
@Test func testLiveMetadataSignalsReachBoundHandler() {
  let adapter = RecordingTerminalRuntimeAdapter()
  var signals: [(PaneContentID, TerminalMetadataSignal)] = []
  let registry = TerminalRuntimeRegistry(adapter: adapter)
  let request = launchRequest()
  registry.bindMetadataHandler { paneContentID, signal in
    signals.append((paneContentID, signal))
  }

  _ = registry.prepareLocalTerminal(request)
  adapter.emitMetadata(request.paneContentID, .title("zsh"))

  #expect(signals.count == 1)
  #expect(signals.first?.0 == request.paneContentID)
  #expect(signals.first?.1 == .title("zsh"))
}

@Test func testStaleMetadataSignalsAreIgnoredAndTraced() throws {
  let adapter = RecordingTerminalRuntimeAdapter()
  var events: [TerminalRuntimeTraceEvent] = []
  var signals: [(PaneContentID, TerminalMetadataSignal)] = []
  let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
    events.append(event)
  }
  registry.bindMetadataHandler { paneContentID, signal in
    signals.append((paneContentID, signal))
  }
  let request = launchRequest()

  _ = registry.prepareLocalTerminal(request)
  registry.destroy(request.paneContentID)
  events.removeAll()
  adapter.emitMetadata(request.paneContentID, .title("zsh"))

  #expect(signals.isEmpty)
  #expect(events.count == 1)
  let event = try #require(events.first)
  #expect(event.name == "terminal.metadata.stale")
  #expect(event.workspaceTabID == request.workspaceTabID)
  #expect(event.paneContentID == request.paneContentID)
  #expect(event.requestedCWD == request.requestedCWD)
  #expect(event.effectiveCWD == request.requestedCWD)
  #expect(event.state == .destroyed)
  #expect(event.attributes["terminal_metadata_signal"] == "title")
}

@Test func testDebugSnapshotIncludesMetadataSnapshot() {
  let adapter = RecordingTerminalRuntimeAdapter()
  let registry = TerminalRuntimeRegistry(adapter: adapter)
  let request = launchRequest()

  _ = registry.prepareLocalTerminal(request)
  registry.updateMetadataSnapshot(for: request.paneContentID) { snapshot in
    snapshot.requestedCWD = "/repo"
    snapshot.reportedCWD = "/repo/app"
    snapshot.titleMetadata = TerminalTitleMetadata(programTitle: "zsh")
    snapshot.titleSource = .program
  }

  let debugSnapshot = registry.debugSnapshot(for: request.paneContentID)

  #expect(debugSnapshot?.requestedCWD == "/repo")
  #expect(debugSnapshot?.reportedCWD == "/repo/app")
  #expect(debugSnapshot?.effectiveCWD == "/repo/app")
  #expect(debugSnapshot?.titleMetadata.programTitle == "zsh")
  #expect(debugSnapshot?.titleSource == .program)
  #expect(debugSnapshot?.hasUserTitleOverride == false)
  #expect(debugSnapshot?.isFocused == false)
}

@Test func testDebugSnapshotDerivesFocusFromRegistryFocusState() {
  let adapter = RecordingTerminalRuntimeAdapter()
  let registry = TerminalRuntimeRegistry(adapter: adapter)
  let request = launchRequest()

  _ = registry.prepareLocalTerminal(request)
  #expect(registry.debugSnapshot(for: request.paneContentID)?.isFocused == false)

  registry.focus(request.paneContentID)
  #expect(registry.debugSnapshot(for: request.paneContentID)?.isFocused == true)

  registry.blur(request.paneContentID)
  #expect(registry.debugSnapshot(for: request.paneContentID)?.isFocused == false)
}

@Test func testMetadataEmittedDuringPrepareSurvivesFinalEntryReplacement() {
  let adapter = RecordingTerminalRuntimeAdapter()
  adapter.metadataSignalsDuringPrepare = [.shellIntegrationStatus(.injected)]
  let registry = TerminalRuntimeRegistry(adapter: adapter)
  let request = launchRequest()

  _ = registry.prepareLocalTerminal(request)

  let snapshot = registry.debugSnapshot(for: request.paneContentID)
  #expect(snapshot?.shellIntegrationStatus == .injected)
}

@Test func testDefaultAdapterProcessExitBindingPreservesReportSource() {
  let adapter = RecordingTerminalRuntimeAdapter()
  let registry = TerminalRuntimeRegistry(adapter: adapter)
  let request = launchRequest()

  _ = registry.prepareLocalTerminal(request)
  adapter.emitProcessExit(
    request.paneContentID,
    report: .ghosttyChildExited(code: 7, runtimeMilliseconds: 250)
  )

  let snapshot = registry.debugSnapshot(for: request.paneContentID)
  #expect(snapshot?.lastProcessExitSource == .ghosttyChildExited)
  #expect(snapshot?.lastProcessExitStatus == .exited(code: 7))
  #expect(snapshot?.lastProcessExitRuntimeDurationNanos == 250_000_000)
}

@Test func testPersistentMetadataUpdatePreservesTransientProgressAndNotifications() {
  let adapter = RecordingTerminalRuntimeAdapter()
  let registry = TerminalRuntimeRegistry(adapter: adapter)
  let request = launchRequest()

  _ = registry.prepareLocalTerminal(request)
  registry.updateMetadataSnapshot(for: request.paneContentID) { snapshot in
    snapshot.progressMetadata = TerminalProgressMetadata(state: .set, percent: 42)
    snapshot.notificationMetadata = TerminalNotificationMetadata(
      lastTitle: "Done",
      unreadCount: 1
    )
  }
  registry.updateMetadataSnapshot(for: request.paneContentID) { snapshot in
    snapshot.reportedCWD = "/repo/app"
    snapshot.titleMetadata = TerminalTitleMetadata(programTitle: "zsh")
  }

  let snapshot = registry.debugSnapshot(for: request.paneContentID)

  #expect(snapshot?.reportedCWD == "/repo/app")
  #expect(snapshot?.titleMetadata.programTitle == "zsh")
  #expect(snapshot?.progressMetadata.state == .set)
  #expect(snapshot?.progressMetadata.percent == 42)
  #expect(snapshot?.notificationMetadata.unreadCount == 1)
}
```

Extend `RecordingTerminalRuntimeAdapter` in the same file:

```swift
extension RecordingTerminalRuntimeAdapter: TerminalMetadataReportingAdapter {
  var metadataHandler: TerminalMetadataHandler? {
    get { storedMetadataHandler }
    set { storedMetadataHandler = newValue }
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    storedMetadataHandler?(paneContentID, signal)
  }
}

extension RecordingTerminalRuntimeAdapter: TerminalProcessExitReportingAdapter {
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)? {
    get { storedProcessExitHandler }
    set { storedProcessExitHandler = newValue }
  }

  func emitProcessExit(_ paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    storedProcessExitHandler?(paneContentID, report)
  }
}
```

Add this stored property to `RecordingTerminalRuntimeAdapter`:

```swift
var storedMetadataHandler: TerminalMetadataHandler?
var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []
var storedProcessExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
```

Update `RecordingTerminalRuntimeAdapter.prepare(_:)` so prepare-time metadata can exercise registry replacement behavior:

```swift
func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
  prepareCallCount += 1
  for signal in metadataSignalsDuringPrepare {
    storedMetadataHandler?(request.paneContentID, signal)
  }
  return prepareResults[request.paneContentID] ?? .running(request.paneContentID)
}
```

- [ ] **Step 2: Run registry tests and confirm they fail**

Run:

```sh
just swiftpm-test
```

Expected: fail because metadata signal contracts and registry methods do not exist.

- [ ] **Step 3: Add signal contracts**

Modify `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`:

```swift
public struct TerminalCommandFinishedReport: Equatable, Sendable {
  public var exitCode: Int?
  public var durationNanos: UInt64

  public init(exitCode: Int?, durationNanos: UInt64) {
    self.exitCode = exitCode
    self.durationNanos = durationNanos
  }
}

public struct TerminalDesktopNotificationReport: Equatable, Sendable {
  public var title: String
  public var body: String

  public init(title: String, body: String) {
    self.title = title
    self.body = body
  }
}

public enum TerminalMetadataSignal: Equatable, Sendable {
  case workingDirectory(String)
  case title(String)
  case progress(TerminalProgressMetadata)
  case desktopNotification(TerminalDesktopNotificationReport)
  case commandFinished(TerminalCommandFinishedReport)
  case shellIntegrationStatus(TerminalShellIntegrationStatus)

  public var traceName: String {
    switch self {
    case .workingDirectory:
      "working_directory"
    case .title:
      "title"
    case .progress:
      "progress"
    case .desktopNotification:
      "desktop_notification"
    case .commandFinished:
      "command_finished"
    case .shellIntegrationStatus:
      "shell_integration_status"
    }
  }
}

public typealias TerminalMetadataHandler =
  @MainActor (PaneContentID, TerminalMetadataSignal) -> Void

@MainActor
public protocol TerminalMetadataReportingAdapter: AnyObject {
  var metadataHandler: TerminalMetadataHandler? { get set }
}
```

Extend `TerminalRuntimeTraceEvent` with bounded metadata attributes:

```swift
public var reportedCWD: String?
public var effectiveCWD: String?
public var metadataAttributes: [String: String]
```

Add matching initializer parameters with defaults and merge them in `attributes`:

```swift
if let reportedCWD {
  attributes["reported_cwd"] = reportedCWD
}
if let effectiveCWD {
  attributes["effective_cwd"] = effectiveCWD
}
for (key, value) in metadataAttributes {
  attributes[key] = value
}
```

- [ ] **Step 4: Extend debug snapshots**

Modify `IbudoTerminalRuntime/TerminalRuntimeDebugSnapshot.swift`:

```swift
public var reportedCWD: String?
public var effectiveCWD: String?
public var titleMetadata: TerminalTitleMetadata
public var titleSource: TerminalTitleSource
public var hasUserTitleOverride: Bool
public var isFocused: Bool
public var shellIntegrationStatus: TerminalShellIntegrationStatus
public var progressMetadata: TerminalProgressMetadata
public var notificationMetadata: TerminalNotificationMetadata
public var lastProcessExitSource: TerminalProcessExitReportSource?
public var lastProcessExitStatus: TerminalProcessExitStatus?
public var lastProcessExitRuntimeDurationNanos: UInt64?
```

Add matching initializer parameters with defaults. Keep existing call sites compiling by giving each new field a default value.

- [ ] **Step 5: Bind and guard metadata in the registry**

Modify `TerminalRuntimeRegistry`:

```swift
private var metadataHandler: TerminalMetadataHandler?
```

In `init`, call:

```swift
bindAdapterMetadataHandler()
```

Add public binding and snapshot update methods:

```swift
public func bindMetadataHandler(_ handler: TerminalMetadataHandler?) {
  metadataHandler = handler
}

public func metadataSnapshot(for paneContentID: PaneContentID) -> TerminalMetadataSnapshot? {
  entries[paneContentID]?.metadataSnapshot
}

public func updateMetadataSnapshot(
  for paneContentID: PaneContentID,
  _ update: (inout TerminalMetadataSnapshot) -> Void
) {
  guard var entry = entries[paneContentID] else {
    return
  }
  update(&entry.metadataSnapshot)
  entries[paneContentID] = entry
}

public func updatePanePresentation(
  for paneContentID: PaneContentID,
  titleSource: TerminalTitleSource,
  hasUserTitleOverride: Bool
) {
  guard var entry = entries[paneContentID] else {
    return
  }
  entry.titleSourceOverride = titleSource
  entry.hasUserTitleOverride = hasUserTitleOverride
  entries[paneContentID] = entry
}
```

In `prepareLocalTerminal`, preserve any provisional metadata before replacing the recorded entry with the final entry:

```swift
let metadataSnapshotFromPrepare = entries[request.paneContentID]?.metadataSnapshot

var entry = Entry(
  paneContentID: request.paneContentID,
  state: prepareResult.state,
  workspaceTabID: request.workspaceTabID,
  requestedCWD: request.requestedCWD,
  failureCode: prepareResult.failureCode,
  prepareResult: prepareResult
)
if let metadataSnapshotFromPrepare {
  entry.metadataSnapshot = metadataSnapshotFromPrepare
}
if entry.metadataSnapshot.requestedCWD == nil {
  entry.metadataSnapshot.requestedCWD = request.requestedCWD
}
entries[request.paneContentID] = entry
```

This replaces the direct final `entries[request.paneContentID] = Entry(...)` assignment. Without this, metadata emitted synchronously from `adapter.prepare(_:)`, including shell integration status, is written to the provisional entry and then lost.

Add adapter binding:

```swift
private func bindAdapterMetadataHandler() {
  guard let adapter = adapter as? TerminalMetadataReportingAdapter else {
    return
  }

  adapter.metadataHandler = { [weak self] paneContentID, signal in
    self?.adapterMetadataChanged(paneContentID, signal: signal)
  }
}
```

Add live/stale handling:

```swift
private func adapterMetadataChanged(
  _ paneContentID: PaneContentID,
  signal: TerminalMetadataSignal
) {
  guard var entry = entries[paneContentID] else {
    record(
      "terminal.metadata.stale",
      paneContentID: paneContentID,
      state: .destroyed,
      metadataAttributes: ["terminal_metadata_signal": signal.traceName]
    )
    return
  }

  let canDeliverMetadata =
    entry.state == .recorded
    ? signal.isPrepareScoped
    : entry.isLive
  guard canDeliverMetadata else {
    record(
      "terminal.metadata.stale",
      entry: entry,
      metadataAttributes: ["terminal_metadata_signal": signal.traceName]
    )
    return
  }

  if applyRegistryOwnedMetadata(signal, to: &entry.metadataSnapshot) {
    entries[paneContentID] = entry
  }
  metadataHandler?(paneContentID, signal)
}

private func applyRegistryOwnedMetadata(
  _ signal: TerminalMetadataSignal,
  to snapshot: inout TerminalMetadataSnapshot
) -> Bool {
  switch signal {
  case .shellIntegrationStatus(let status):
    snapshot.shellIntegrationStatus = status
    return true
  case .workingDirectory, .title, .progress, .desktopNotification, .commandFinished:
    return false
  }
}
```

Treat `.recorded` as a special prepare-only state here even if `Entry.isLive` currently includes it. Only `TerminalMetadataSignal.isPrepareScoped` may pass before the final prepared/running entry replacement.

Add the prepare-scoped helper on `TerminalMetadataSignal`:

```swift
public var isPrepareScoped: Bool {
  switch self {
  case .shellIntegrationStatus:
    true
  case .workingDirectory, .title, .progress, .desktopNotification, .commandFinished:
    false
  }
}
```

Overload `record` so metadata attributes can be passed through:

```swift
private func record(
  _ name: String,
  entry: Entry,
  metadataAttributes: [String: String] = [:]
) {
  traceRecorder?(
    TerminalRuntimeTraceEvent(
      name: name,
      workspaceTabID: entry.workspaceTabID,
      paneContentID: entry.paneContentID,
      requestedCWD: entry.requestedCWD,
      reportedCWD: entry.metadataSnapshot.reportedCWD,
      effectiveCWD: entry.metadataSnapshot.effectiveCWD,
      state: entry.state,
      failureCode: entry.failureCode,
      metadataAttributes: metadataAttributes
    )
  )
}
```

Also add the matching missing-entry overload used by stale metadata callbacks:

```swift
private func record(
  _ name: String,
  paneContentID: PaneContentID,
  state: TerminalRuntimeState,
  metadataAttributes: [String: String] = [:]
) {
  traceRecorder?(
    TerminalRuntimeTraceEvent(
      name: name,
      paneContentID: paneContentID,
      state: state,
      metadataAttributes: metadataAttributes
    )
  )
}
```

Update existing `record` overloads to call this function. Audit existing exact `TerminalRuntimeTraceEvent` equality assertions in `TerminalRuntimeRegistrySwiftPMTests`; any assertion that now observes `reportedCWD`, `effectiveCWD`, or `metadataAttributes` should assert the relevant fields directly instead of comparing whole trace structs.

- [ ] **Step 6: Persist last process-exit metadata in registry snapshots**

Add a private process-exit implementation that accepts the full report:

```swift
private func applyProcessExitReport(
  _ paneContentID: PaneContentID,
  report: TerminalProcessExitReport
) {
  guard var entry = entries[paneContentID] else {
    record(
      "terminal.lifecycle.process_exit_stale", paneContentID: paneContentID, state: .destroyed)
    return
  }

  guard entry.state != .destroyed else {
    record(
      "terminal.lifecycle.process_exit_stale", paneContentID: paneContentID, state: entry.state)
    return
  }

  entry.lastProcessExitStatus = report.status
  entry.lastProcessExitSource = report.source
  entry.lastProcessExitRuntimeDurationNanos = report.runtimeDurationNanos

  blur(paneContentID)
  adapter.destroy(paneContentID)
  hostViews[paneContentID] = makeRetiredHostView(for: paneContentID)
  entry.state = .destroyed
  entry.prepareResult = TerminalPrepareResult(
    handleID: paneContentID,
    paneContentID: paneContentID,
    state: .destroyed,
    failureCode: entry.failureCode
  )
  entries[paneContentID] = entry
  record("terminal.lifecycle.process_exit", paneContentID: paneContentID)
}
```

Change the registry process-exit API to preserve full reports:

```swift
public func processExited(
  _ paneContentID: PaneContentID,
  report: TerminalProcessExitReport
) {
  applyProcessExitReport(paneContentID, report: report)
}
```

Keep the current `processExited(_:status:)` as a compatibility wrapper:

```swift
public func processExited(
  _ paneContentID: PaneContentID,
  status: TerminalProcessExitStatus
) {
  processExited(paneContentID, report: .statusOnly(status))
}
```

Update the registry's default adapter process-exit binding in `init` only as a fallback for registry snapshots. App launch must still install the `TerminalExitRouter` handler through `RuntimeLaunchBootstrap`; this fallback must not become the app-level process-exit policy owner. Preserve adapter-originated full reports so they are not degraded to status-only before the router-installed handler sees them:

```swift
bindProcessExitHandler { [weak self] paneContentID, report in
  self?.processExited(paneContentID, report: report)
}
```

Update `TerminalExitRouter` call sites in a later task to use the report overload too.

- [ ] **Step 7: Extend `Entry`**

Add:

```swift
var metadataSnapshot = TerminalMetadataSnapshot()
var titleSourceOverride: TerminalTitleSource?
var hasUserTitleOverride = false
var lastProcessExitSource: TerminalProcessExitReportSource?
var lastProcessExitStatus: TerminalProcessExitStatus?
var lastProcessExitRuntimeDurationNanos: UInt64?
```

When preparing a request, initialize metadata with the requested cwd:

```swift
metadataSnapshot: TerminalMetadataSnapshot(requestedCWD: request.requestedCWD)
```

Use the entry metadata in `debugSnapshot(for:)`:

```swift
let metadataSnapshot = entry.metadataSnapshot

return TerminalRuntimeDebugSnapshot(
  paneContentID: paneContentID,
  state: entry.state,
  adapterState: adapterSnapshot?.state,
  failureCode: entry.failureCode,
  requestedCWD: metadataSnapshot.requestedCWD ?? adapterSnapshot?.requestedCWD,
  reportedCWD: metadataSnapshot.reportedCWD,
  effectiveCWD: metadataSnapshot.effectiveCWD ?? adapterSnapshot?.requestedCWD,
  environmentKeys: adapterSnapshot?.environmentKeys ?? [],
  configFingerprint: adapterSnapshot?.configFingerprint,
  configLayerNames: adapterSnapshot?.configLayerNames ?? [],
  configDiagnostics: adapterSnapshot?.configDiagnostics ?? [],
  titleMetadata: metadataSnapshot.titleMetadata,
  titleSource: entry.titleSourceOverride ?? metadataSnapshot.titleSource,
  hasUserTitleOverride: entry.hasUserTitleOverride,
  isFocused: focusedPaneContentID == paneContentID,
  shellIntegrationStatus: metadataSnapshot.shellIntegrationStatus,
  progressMetadata: metadataSnapshot.progressMetadata,
  notificationMetadata: metadataSnapshot.notificationMetadata,
  lastProcessExitSource: entry.lastProcessExitSource,
  lastProcessExitStatus: entry.lastProcessExitStatus,
  lastProcessExitRuntimeDurationNanos: entry.lastProcessExitRuntimeDurationNanos
)
```

- [ ] **Step 8: Run registry tests**

Run:

```sh
just swiftpm-test
```

Expected: pass.

## Task 4: Add App Metadata Coordinator

**Files:**

- Create: `Ibudo/TerminalMetadataCoordinator.swift`
- Create: `IbudoTests/TerminalMetadataTestScheduler.swift`
- Test: `IbudoTests/TerminalMetadataCoordinatorTests.swift`
- Modify: `project.yml`

- [ ] **Step 1: Add failing coordinator tests**

Add `IbudoTests/TerminalMetadataCoordinatorTests.swift`:

```swift
import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class TerminalMetadataCoordinatorTests: XCTestCase {
  func testAcceptedCWDUpdatesStoreRegistryAndTrace() throws {
    let directory = try makeDirectory()
    let fixture = try makeFixture()

    fixture.coordinator.handle(.workingDirectory(directory.path), for: "pane-1")

    XCTAssertEqual(
      fixture.store.selectedTab?.paneContents.first?.terminalContext?.reportedCWD,
      directory.path
    )
    XCTAssertEqual(
      fixture.registry.debugSnapshot(for: "pane-1")?.effectiveCWD,
      directory.path
    )
    XCTAssertTrue(fixture.lines.lines.contains { $0.contains("\"name\":\"terminal.metadata.cwd_changed\"") })
  }

  func testInvalidCWDDoesNotClearPreviousReportedCWD() throws {
    let directory = try makeDirectory()
    let fixture = try makeFixture()

    fixture.coordinator.handle(.workingDirectory(directory.path), for: "pane-1")
    fixture.coordinator.handle(.workingDirectory("/path/that/does/not/exist"), for: "pane-1")

    XCTAssertEqual(
      fixture.store.selectedTab?.paneContents.first?.terminalContext?.reportedCWD,
      directory.path
    )
    XCTAssertTrue(fixture.lines.lines.contains { $0.contains("\"name\":\"terminal.metadata.cwd_ignored\"") })
  }

  func testTitleDebounceAppliesLatestAcceptedTitle() throws {
    let fixture = try makeFixture(scheduler: .manual)

    fixture.coordinator.handle(.title("node"), for: "pane-1")
    fixture.coordinator.handle(.title("vite dev"), for: "pane-1")
    XCTAssertEqual(fixture.store.selectedTab?.paneContents.first?.effectiveTitle, "Terminal 1")

    fixture.scheduler.runAll()

    XCTAssertEqual(fixture.store.selectedTab?.paneContents.first?.effectiveTitle, "vite dev")
    XCTAssertEqual(
      fixture.registry.debugSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "vite dev"
    )
    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.titleSource, .program)
    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.isFocused, true)
  }

  func testTitlePolicyPreservesUserTitleOverride() throws {
    let fixture = try makeFixture(scheduler: .manual)
    _ = fixture.store.renamePaneContent("pane-1", in: "tab-1", title: "server")

    fixture.coordinator.handle(.title("zsh"), for: "pane-1")
    fixture.scheduler.runAll()

    XCTAssertEqual(fixture.store.selectedTab?.paneContents.first?.effectiveTitle, "server")
    XCTAssertEqual(
      fixture.store.selectedTab?.paneContents.first?.terminalContext?.titleMetadata.programTitle,
      "zsh"
    )
    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.titleSource, .userOverride)
    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.hasUserTitleOverride, true)
  }

  func testTitleChangeInvalidatesWorkspaceTabProjection() throws {
    var invalidationCount = 0
    let fixture = try makeFixture(
      scheduler: .manual,
      onProjectionInvalidated: { invalidationCount += 1 }
    )

    fixture.coordinator.handle(.title("vite dev"), for: "pane-1")
    XCTAssertEqual(invalidationCount, 0)

    fixture.scheduler.runAll()

    XCTAssertEqual(invalidationCount, 1)
  }

  func testNotificationRecordsUnreadOnlyWhenOriginPaneIsUnfocused() throws {
    let fixture = try makeFixture()
    let second = fixture.store.reservePlaceholderPaneIdentity(for: "tab-1")
    _ = fixture.store.applyBonsplitLayoutSnapshot(
      RuntimeLaunchBootstrapTests.twoPaneSnapshot(secondPaneID: second.paneContent.id),
      to: "tab-1",
      appendingPaneContent: second.paneContent
    )
    _ = fixture.store.focusPaneContent(second.paneContent.id, in: "tab-1")

    fixture.coordinator.handle(
      .desktopNotification(TerminalDesktopNotificationReport(title: "Done", body: "Build passed")),
      for: "pane-1"
    )

    let events = try fixture.activityEventStore.recent(
      limit: 10,
      filter: ActivityEventFilter(category: .terminal)
    )
    XCTAssertEqual(events.map(\.draft.eventType), ["terminal.notification"])
    XCTAssertEqual(events.first?.draft.attentionState, .unread)
    XCTAssertEqual(events.first?.draft.summary, "Done")
  }

  func testProgressMetadataSurvivesPersistentSnapshotSync() throws {
    let directory = try makeDirectory()
    let fixture = try makeFixture()

    fixture.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 42)),
      for: "pane-1"
    )
    fixture.coordinator.handle(.workingDirectory(directory.path), for: "pane-1")

    let snapshot = fixture.registry.debugSnapshot(for: "pane-1")
    XCTAssertEqual(snapshot?.reportedCWD, directory.path)
    XCTAssertEqual(snapshot?.progressMetadata.state, .set)
    XCTAssertEqual(snapshot?.progressMetadata.percent, 42)
  }

  func testProgressMetadataUsesPolicyNormalization() throws {
    let fixture = try makeFixture()

    fixture.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .indeterminate, percent: 80)),
      for: "pane-1"
    )
    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.progressMetadata.percent, nil)

    fixture.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 140)),
      for: "pane-1"
    )
    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.progressMetadata.percent, 100)
  }

  func testProgressTraceOnlyEmitsOnStateBoundary() throws {
    let fixture = try makeFixture()

    fixture.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 10)),
      for: "pane-1"
    )
    fixture.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 20)),
      for: "pane-1"
    )
    fixture.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .indeterminate, percent: 30)),
      for: "pane-1"
    )

    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.progressMetadata.state, .indeterminate)
    XCTAssertEqual(fixture.registry.debugSnapshot(for: "pane-1")?.progressMetadata.percent, nil)
    XCTAssertEqual(
      fixture.lines.lines.filter { $0.contains("\"name\":\"terminal.metadata.progress\"") }.count,
      2
    )
  }

  func testNotificationUnreadCountAccumulatesAcrossNotifications() throws {
    let fixture = try makeFixture()
    let second = fixture.store.reservePlaceholderPaneIdentity(for: "tab-1")
    _ = fixture.store.applyBonsplitLayoutSnapshot(
      RuntimeLaunchBootstrapTests.twoPaneSnapshot(secondPaneID: second.paneContent.id),
      to: "tab-1",
      appendingPaneContent: second.paneContent
    )
    _ = fixture.store.focusPaneContent(second.paneContent.id, in: "tab-1")

    fixture.coordinator.handle(
      .desktopNotification(TerminalDesktopNotificationReport(title: "One", body: "")),
      for: "pane-1"
    )
    fixture.coordinator.handle(
      .desktopNotification(TerminalDesktopNotificationReport(title: "Two", body: "")),
      for: "pane-1"
    )

    XCTAssertEqual(
      fixture.registry.debugSnapshot(for: "pane-1")?.notificationMetadata.unreadCount,
      2
    )
    XCTAssertTrue(
      fixture.lines.lines.contains {
        $0.contains("terminal_notification_unread_count") && $0.contains("2")
      }
    )
  }

  func testNotificationMetadataIsRedactedBeforeSnapshotAndActivityEvent() throws {
    let fixture = try makeFixture()

    fixture.coordinator.handle(
      .desktopNotification(TerminalDesktopNotificationReport(title: "token=abc123", body: "Bearer secret")),
      for: "pane-1"
    )

    let snapshot = fixture.registry.debugSnapshot(for: "pane-1")
    XCTAssertFalse(snapshot?.notificationMetadata.lastTitle?.contains("abc123") ?? true)
    XCTAssertFalse(snapshot?.notificationMetadata.lastBodySummary?.contains("secret") ?? true)
    let events = try fixture.activityEventStore.recent(
      limit: 10,
      filter: ActivityEventFilter(category: .terminal)
    )
    XCTAssertFalse(events.first?.draft.summary.contains("abc123") ?? true)
  }

  func testUnavailableShellIntegrationRecordsActivityEvent() throws {
    let fixture = try makeFixture()

    fixture.coordinator.handle(.shellIntegrationStatus(.unavailable), for: "pane-1")
    fixture.coordinator.handle(.shellIntegrationStatus(.unavailable), for: "pane-1")

    let events = try fixture.activityEventStore.recent(
      limit: 10,
      filter: ActivityEventFilter(category: .terminal)
    )
    XCTAssertEqual(events.map(\.draft.eventType), ["terminal.shell_integration.unavailable"])
    XCTAssertEqual(events.first?.draft.diagnosticCode, "terminal_shell_integration_unavailable")
    XCTAssertEqual(events.first?.draft.context.paneID, "pane-1")
  }

  func testUnavailableShellIntegrationRecordsAgainAfterStatusTransition() throws {
    let fixture = try makeFixture()

    fixture.coordinator.handle(.shellIntegrationStatus(.unavailable), for: "pane-1")
    fixture.coordinator.handle(.shellIntegrationStatus(.injected), for: "pane-1")
    fixture.coordinator.handle(.shellIntegrationStatus(.unavailable), for: "pane-1")

    let events = try fixture.activityEventStore.recent(
      limit: 10,
      filter: ActivityEventFilter(category: .terminal)
    )
    XCTAssertEqual(events.map(\.draft.eventType), [
      "terminal.shell_integration.unavailable",
      "terminal.shell_integration.unavailable",
    ])
  }

  private func makeFixture(
    scheduler: TerminalMetadataTestScheduler = .immediate,
    onProjectionInvalidated: @escaping @MainActor () -> Void = {}
  ) throws -> TerminalMetadataCoordinatorFixture {
    try TerminalMetadataCoordinatorFixture(
      scheduler: scheduler,
      onProjectionInvalidated: onProjectionInvalidated
    )
  }

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-metadata-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}
```

Add fixture types at the bottom of the test file:

```swift
@MainActor
private struct TerminalMetadataCoordinatorFixture {
  let database: AppDatabase
  let activityEventStore: ActivityEventStore
  let lines: RuntimeLaunchBootstrapTests.InMemoryTraceLineSink
  let store: WorkspaceTabStore
  let adapter: HeadlessTerminalRuntimeAdapter
  let registry: TerminalRuntimeRegistry
  let scheduler: TerminalMetadataTestScheduler
  let coordinator: TerminalMetadataCoordinator

  init(
    scheduler: TerminalMetadataTestScheduler,
    onProjectionInvalidated: @escaping @MainActor () -> Void
  ) throws {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/Users/example")
    let adapter = HeadlessTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: "pane-1",
        paneIndex: 1,
        requestedCWD: "/Users/example"
      )
    )
    registry.focus("pane-1")
    let coordinator = TerminalMetadataCoordinator(
      store: store,
      registry: registry,
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityEventStore,
      policy: TerminalMetadataPolicy(homeDirectory: "/Users/example"),
      scheduler: scheduler,
      onProjectionInvalidated: onProjectionInvalidated
    )

    self.database = database
    self.activityEventStore = activityEventStore
    self.lines = lines
    self.store = store
    self.adapter = adapter
    self.registry = registry
    self.scheduler = scheduler
    self.coordinator = coordinator
  }
}
```

- [ ] **Step 2: Add test target membership and confirm tests fail**

Add `IbudoTests/TerminalMetadataCoordinatorTests.swift` and `IbudoTests/TerminalMetadataTestScheduler.swift` to the `IbudoComponentTests` sources list in `project.yml`. Also add `IbudoTests/TerminalMetadataTestScheduler.swift` to the `IbudoIntegrationTests` sources list because `TerminalMetadataAppHostTests` uses it.

Also add `TerminalMetadataCoordinatorTests.swift` and `TerminalMetadataTestScheduler.swift` to the `IbudoUnitTests` exclude list. `IbudoUnitTests` includes `IbudoTests` by path, while `IbudoComponentTests` compiles `Ibudo` app sources directly into the test target; the new coordinator test/support files must not be compiled into both schemes.

Then run:

```sh
just generate
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
```

Expected: fail because `TerminalMetadataCoordinator` and test scheduler types do not exist.

- [ ] **Step 3: Add scheduler contracts**

Create `Ibudo/TerminalMetadataCoordinator.swift` with scheduler support:

```swift
import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
protocol TerminalMetadataScheduledTask: AnyObject {
  func cancel()
}

@MainActor
protocol TerminalMetadataScheduling: AnyObject {
  func schedule(
    after interval: TimeInterval,
    _ action: @escaping @MainActor () -> Void
  ) -> TerminalMetadataScheduledTask
}

@MainActor
final class TerminalMetadataDispatchScheduler: TerminalMetadataScheduling {
  func schedule(
    after interval: TimeInterval,
    _ action: @escaping @MainActor () -> Void
  ) -> TerminalMetadataScheduledTask {
    let workItem = DispatchWorkItem {
      MainActor.assumeIsolated {
        action()
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: workItem)
    return TerminalMetadataDispatchScheduledTask(workItem: workItem)
  }
}

@MainActor
private final class TerminalMetadataDispatchScheduledTask: TerminalMetadataScheduledTask {
  private let workItem: DispatchWorkItem

  init(workItem: DispatchWorkItem) {
    self.workItem = workItem
  }

  func cancel() {
    workItem.cancel()
  }
}
```

Add the deterministic test scheduler to `IbudoTests/TerminalMetadataTestScheduler.swift`, and include that support file only in the component/integration test targets that use it. Do not put this scheduler in `Ibudo/TerminalMetadataCoordinator.swift` behind production-source conditional compilation; component tests are compiled with explicit test target flags.

```swift
import Foundation

#if canImport(IbudoDebug)
@testable import IbudoDebug
#endif

@MainActor
final class TerminalMetadataTestScheduler: TerminalMetadataScheduling {
  static var immediate: TerminalMetadataTestScheduler {
    TerminalMetadataTestScheduler(runImmediately: true)
  }

  static var manual: TerminalMetadataTestScheduler {
    TerminalMetadataTestScheduler(runImmediately: false)
  }

  private let runImmediately: Bool
  private var scheduled: [TerminalMetadataTestScheduledTask] = []

  init(runImmediately: Bool) {
    self.runImmediately = runImmediately
  }

  func schedule(
    after interval: TimeInterval,
    _ action: @escaping @MainActor () -> Void
  ) -> TerminalMetadataScheduledTask {
    let task = TerminalMetadataTestScheduledTask(action: action)
    if runImmediately {
      task.run()
    } else {
      scheduled.append(task)
    }
    return task
  }

  func runAll() {
    let tasks = scheduled
    scheduled.removeAll()
    for task in tasks {
      task.run()
    }
  }
}

@MainActor
private final class TerminalMetadataTestScheduledTask: TerminalMetadataScheduledTask {
  private var action: (@MainActor () -> Void)?

  init(action: @escaping @MainActor () -> Void) {
    self.action = action
  }

  func cancel() {
    action = nil
  }

  func run() {
    guard let action else {
      return
    }
    self.action = nil
    action()
  }
}
```

- [ ] **Step 4: Implement coordinator cwd/title/progress handling**

Add `TerminalMetadataCoordinator`:

```swift
@MainActor
final class TerminalMetadataCoordinator {
  private let store: WorkspaceTabStore
  private let registry: TerminalRuntimeRegistry
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let activityEventStore: ActivityEventStore?
  private let policy: TerminalMetadataPolicy
  private let scheduler: TerminalMetadataScheduling
  private let onProjectionInvalidated: @MainActor () -> Void
  private let syncVisiblePaneContent: @MainActor (WorkspaceTabID, PaneContentRecord) -> Void
  private var shellIntegrationUnavailableActivityPanes: Set<PaneContentID> = []
  private var pendingTitleTasks: [PaneContentID: TerminalMetadataScheduledTask] = [:]
  private var pendingTitles: [PaneContentID: String] = [:]

  init(
    store: WorkspaceTabStore,
    registry: TerminalRuntimeRegistry,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore?,
    policy: TerminalMetadataPolicy = TerminalMetadataPolicy(),
    scheduler: TerminalMetadataScheduling = TerminalMetadataDispatchScheduler(),
    onProjectionInvalidated: @escaping @MainActor () -> Void = {},
    syncVisiblePaneContent: @escaping @MainActor (WorkspaceTabID, PaneContentRecord) -> Void = { _, _ in }
  ) {
    self.store = store
    self.registry = registry
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.policy = policy
    self.scheduler = scheduler
    self.onProjectionInvalidated = onProjectionInvalidated
    self.syncVisiblePaneContent = syncVisiblePaneContent
  }

  func handle(_ signal: TerminalMetadataSignal, for paneContentID: PaneContentID) {
    switch signal {
    case .workingDirectory(let cwd):
      handleWorkingDirectory(cwd, for: paneContentID)
    case .title(let title):
      handleTitle(title, for: paneContentID)
    case .progress(let progress):
      handleProgress(progress, for: paneContentID)
    case .desktopNotification(let notification):
      handleNotification(notification, for: paneContentID)
    case .commandFinished(let report):
      traceCommandFinished(report, for: paneContentID)
    case .shellIntegrationStatus(let status):
      handleShellIntegrationStatus(status, for: paneContentID)
    }
  }
}
```

Add cwd handling:

```swift
private extension TerminalMetadataCoordinator {
  func handleWorkingDirectory(_ cwd: String, for paneContentID: PaneContentID) {
    switch policy.acceptWorkingDirectory(cwd) {
    case .accepted(let acceptedCWD):
      guard store.recordTerminalReportedCWD(acceptedCWD, for: paneContentID) else {
        trace("terminal.metadata.cwd_ignored", paneContentID: paneContentID, metadata: ["diagnostic.code": "pane_not_found"])
        return
      }
      syncSnapshot(for: paneContentID)
      trace("terminal.metadata.cwd_changed", paneContentID: paneContentID)
    case .ignored(let reason):
      trace(
        "terminal.metadata.cwd_ignored",
        paneContentID: paneContentID,
        metadata: ["diagnostic.code": reason]
      )
    }
  }
}
```

Add title handling:

```swift
private extension TerminalMetadataCoordinator {
  func handleTitle(_ title: String, for paneContentID: PaneContentID) {
    let snapshot = store.terminalMetadataSnapshot(for: paneContentID)
    let context = TerminalTitlePolicyContext(
      requestedCWD: snapshot?.requestedCWD,
      reportedCWD: snapshot?.reportedCWD,
      currentProgramTitle: snapshot?.titleMetadata.programTitle
    )
    switch policy.acceptTitle(title, context: context) {
    case .accepted(let acceptedTitle):
      pendingTitleTasks[paneContentID]?.cancel()
      pendingTitles[paneContentID] = acceptedTitle
      pendingTitleTasks[paneContentID] = scheduler.schedule(after: 0.030) { [weak self] in
        self?.flushTitle(for: paneContentID)
      }
    case .ignored(let reason):
      trace(
        "terminal.metadata.title_ignored",
        paneContentID: paneContentID,
        metadata: ["diagnostic.code": reason]
      )
    }
  }

  func flushTitle(for paneContentID: PaneContentID) {
    guard let title = pendingTitles.removeValue(forKey: paneContentID) else {
      return
    }
    pendingTitleTasks[paneContentID] = nil
    guard store.recordTerminalProgramTitle(title, for: paneContentID) else {
      trace("terminal.metadata.title_ignored", paneContentID: paneContentID, metadata: ["diagnostic.code": "pane_not_found"])
      return
    }
    syncSnapshot(for: paneContentID)
    if let updatedPane = terminalPaneContent(for: paneContentID) {
      syncVisiblePaneContent(updatedPane.workspaceTabID, updatedPane.paneContent)
    }
    onProjectionInvalidated()
    trace("terminal.metadata.title_changed", paneContentID: paneContentID)
  }

  private func terminalPaneContent(
    for paneContentID: PaneContentID
  ) -> (workspaceTabID: WorkspaceTabID, paneContent: PaneContentRecord)? {
    for tab in store.tabs {
      guard let pane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
        continue
      }
      return (tab.id, pane)
    }
    return nil
  }
}
```

Add progress and shell status handling. Progress trace spans are state-boundary diagnostics only; percent-only updates refresh the registry snapshot without emitting a new runtime trace span:

```swift
private extension TerminalMetadataCoordinator {
  func handleProgress(_ progress: TerminalProgressMetadata, for paneContentID: PaneContentID) {
    let normalized = policy.normalizeProgress(
      state: progress.state,
      percent: progress.percent,
      updatedAt: progress.updatedAt ?? Date()
    )
    let previousState = registry.debugSnapshot(for: paneContentID)?.progressMetadata.state
    registry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.progressMetadata = normalized
    }
    guard previousState != normalized.state else {
      return
    }
    trace(
      "terminal.metadata.progress",
      paneContentID: paneContentID,
      metadata: [
        "terminal_progress_state": normalized.state.rawValue,
        "terminal_progress_percent": normalized.percent.map(String.init) ?? "none",
      ]
    )
  }
  func handleShellIntegrationStatus(
    _ status: TerminalShellIntegrationStatus,
    for paneContentID: PaneContentID
  ) {
    guard store.recordTerminalShellIntegrationStatus(status, for: paneContentID) else {
      trace("terminal.metadata.shell_integration", paneContentID: paneContentID, metadata: ["diagnostic.code": "pane_not_found"])
      return
    }
    syncSnapshot(for: paneContentID)
    trace(
      "terminal.metadata.shell_integration",
      paneContentID: paneContentID,
      metadata: ["terminal_shell_integration_status": status.rawValue]
    )
    if status == .unavailable {
      guard shellIntegrationUnavailableActivityPanes.insert(paneContentID).inserted else {
        return
      }
      recordShellIntegrationUnavailable(for: paneContentID)
    } else {
      shellIntegrationUnavailableActivityPanes.remove(paneContentID)
    }
  }

  func recordShellIntegrationUnavailable(for paneContentID: PaneContentID) {
    guard let activityEventStore else {
      return
    }
    let location = store.terminalPaneLocation(for: paneContentID)
    let draft = ActivityEventDraft(
      category: .terminal,
      eventType: "terminal.shell_integration.unavailable",
      severity: .warning,
      status: .blocked,
      summary: "Terminal shell integration unavailable",
      diagnosticCode: "terminal_shell_integration_unavailable",
      recovery: .needsUserAction,
      context: ActivityEventContext(
        workspaceTabID: location?.workspaceTabID,
        paneID: paneContentID,
        paneIndexAtCreation: location?.paneIndex,
        paneKind: .terminal,
        paneTitle: location?.paneTitle,
        cwd: location?.effectiveCWD,
        scopeType: .pane,
        scopeID: paneContentID.rawValue
      )
    )
    _ = ActivityLaunchRecorder.append(
      draft,
      store: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }
}
```

- [ ] **Step 5: Implement notification and command-finished handling**

Add notification handling:

```swift
private extension TerminalMetadataCoordinator {
  func handleNotification(
    _ notification: TerminalDesktopNotificationReport,
    for paneContentID: PaneContentID
  ) {
    let title = policy.sanitizeNotificationText(notification.title)
    let body = policy.sanitizeNotificationText(notification.body)
    let location = store.terminalPaneLocation(for: paneContentID)
    let attentionState: ActivityAttentionState = location?.isFocused == true ? .none : .unread
    var notificationUnreadCount = 0

    registry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      notificationUnreadCount = attentionState == .unread
        ? snapshot.notificationMetadata.unreadCount + 1
        : snapshot.notificationMetadata.unreadCount
      snapshot.notificationMetadata = TerminalNotificationMetadata(
        lastTitle: title,
        lastBodySummary: body,
        unreadCount: notificationUnreadCount,
        updatedAt: Date()
      )
    }
    trace(
      "terminal.metadata.notification",
      paneContentID: paneContentID,
      metadata: [
        "terminal_notification_attention": attentionState.rawValue,
        "terminal_notification_unread_count": String(notificationUnreadCount),
      ]
    )

    guard let activityEventStore else {
      return
    }
    let draft = ActivityEventDraft(
      category: .terminal,
      eventType: "terminal.notification",
      severity: .info,
      status: .succeeded,
      summary: title.isEmpty ? "Terminal notification" : title,
      message: body.isEmpty ? nil : body,
      diagnosticCode: "terminal_notification",
      attentionState: attentionState,
      context: ActivityEventContext(
        workspaceTabID: location?.workspaceTabID,
        paneID: paneContentID,
        paneIndexAtCreation: location?.paneIndex,
        paneKind: .terminal,
        paneTitle: location?.paneTitle,
        cwd: location?.effectiveCWD,
        scopeType: .pane,
        scopeID: paneContentID.rawValue
      )
    )
    _ = ActivityLaunchRecorder.append(
      draft,
      store: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  func traceCommandFinished(
    _ report: TerminalCommandFinishedReport,
    for paneContentID: PaneContentID
  ) {
    var metadata = [
      "terminal_command_duration_ns": String(report.durationNanos)
    ]
    if let exitCode = report.exitCode {
      metadata["terminal_command_exit_code"] = String(exitCode)
    }
    trace("terminal.metadata.command_finished", paneContentID: paneContentID, metadata: metadata)
  }
}
```

Add snapshot sync and trace helper:

```swift
private extension TerminalMetadataCoordinator {
  func syncSnapshot(for paneContentID: PaneContentID) {
    guard let snapshot = store.terminalMetadataSnapshot(for: paneContentID) else {
      return
    }
    let location = store.terminalPaneLocation(for: paneContentID)
    registry.updateMetadataSnapshot(for: paneContentID) { current in
      current.requestedCWD = snapshot.requestedCWD
      current.reportedCWD = snapshot.reportedCWD
      current.titleMetadata = snapshot.titleMetadata
      current.titleSource = snapshot.titleSource
      current.shellIntegrationStatus = snapshot.shellIntegrationStatus
    }
    registry.updatePanePresentation(
      for: paneContentID,
      titleSource: location?.titleSource ?? snapshot.titleSource,
      hasUserTitleOverride: location?.hasUserTitleOverride ?? false
    )
  }

  func trace(
    _ name: String,
    paneContentID: PaneContentID,
    metadata: [String: String] = [:]
  ) {
    let location = store.terminalPaneLocation(for: paneContentID)
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "pane_content_id": .string(paneContentID.rawValue)
    ]
    if let location {
      attributes["workspace_tab_id"] = .string(location.workspaceTabID.rawValue)
      attributes["requested_cwd"] = .string(location.requestedCWD)
      attributes["effective_cwd"] = .string(location.effectiveCWD)
      attributes["title_source"] = .string(location.titleSource.rawValue)
      attributes["has_user_title_override"] = .string(String(location.hasUserTitleOverride))
      attributes["terminal_focused"] = .string(String(location.isFocused))
      if let reportedCWD = location.reportedCWD {
        attributes["reported_cwd"] = .string(reportedCWD)
      }
    }
    for (key, value) in metadata {
      attributes[key] = .string(value)
    }
    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: attributes
    )
    span.finish(status: .succeeded)
  }
}
```

- [ ] **Step 6: Run coordinator tests**

Run:

```sh
just generate
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
```

Expected: pass.

## Task 5: Route Ghostty And Headless Adapter Metadata

**Files:**

- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- Add: `IbudoTerminalRuntime/TerminalConfig/TerminalShellIntegrationConfigScanner.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/GhosttyTerminalRuntimeSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalShellIntegrationConfigScannerSwiftPMTests.swift`

- [ ] **Step 1: Add failing adapter signal tests**

Append focused tests to `GhosttyTerminalRuntimeSwiftPMTests` using existing adapter test patterns:

```swift
@MainActor
@Test func testGhosttyAdapterReportsShellIntegrationStatusDuringPrepare() {
  let adapter = GhosttyTerminalRuntimeAdapter(
    shellIntegrationResourcesURL: URL(fileURLWithPath: "/Resources"),
    shellIntegrationProcessEnvironment: ["SHELL": "/bin/zsh"],
    shellIntegrationFileExists: { path in path.hasSuffix("shell-integration/zsh/.zshenv") }
  )
  var signals: [TerminalMetadataSignal] = []
  adapter.metadataHandler = { _, signal in
    signals.append(signal)
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: "pane-shell-injected",
      paneIndex: 1,
      requestedCWD: "/tmp",
      environment: ["SHELL": "/bin/zsh"]
    )
  )

  #expect(signals.contains(.shellIntegrationStatus(.injected)))
}

@MainActor
@Test func testGhosttyAdapterReportsShellIntegrationUnavailableWhenBootstrapIsMissing() {
  let adapter = GhosttyTerminalRuntimeAdapter(
    shellIntegrationResourcesURL: URL(fileURLWithPath: "/Resources"),
    shellIntegrationProcessEnvironment: ["SHELL": "/bin/zsh"],
    shellIntegrationFileExists: { _ in false }
  )
  var signals: [TerminalMetadataSignal] = []
  adapter.metadataHandler = { _, signal in
    signals.append(signal)
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: "pane-shell-unavailable",
      paneIndex: 1,
      requestedCWD: "/tmp",
      environment: ["SHELL": "/bin/zsh"]
    )
  )

  #expect(signals.contains(.shellIntegrationStatus(.unavailable)))
}

@MainActor
@Test func testGhosttyAdapterReportsShellIntegrationDisabledWhenConfigDisablesIt() {
  let adapter = GhosttyTerminalRuntimeAdapter(
    shellIntegrationResourcesURL: URL(fileURLWithPath: "/Resources"),
    shellIntegrationProcessEnvironment: ["SHELL": "/bin/zsh"],
    shellIntegrationFileExists: { path in path.hasSuffix("shell-integration/zsh/.zshenv") }
  )
  var signals: [TerminalMetadataSignal] = []
  adapter.metadataHandler = { _, signal in
    signals.append(signal)
  }
  let configuration = EffectiveTerminalConfiguration(
    contents: "# ibudo_toml\nshell-integration= none # disabled for this profile\n",
    fingerprint: "disabled-shell-integration",
    layerNames: ["ibudo_toml"],
    preRecursiveContents: "# ibudo_defaults\ncursor-style = block\n",
    postRecursiveContents: "# ibudo_toml\nshell-integration= none # disabled for this profile\n"
  )

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: "pane-shell-disabled",
      paneIndex: 1,
      requestedCWD: "/tmp",
      environment: ["SHELL": "/bin/zsh"],
      effectiveConfiguration: configuration
    )
  )

  #expect(signals.contains(.shellIntegrationStatus(.disabled)))
  let environmentKeys = adapter.debugSnapshot(for: "pane-shell-disabled")?.environmentKeys ?? []
  #expect(!environmentKeys.contains("GHOSTTY_RESOURCES_DIR"))
  #expect(!environmentKeys.contains("ZDOTDIR"))
}

@MainActor
@Test func testGhosttyAdapterDoesNotFollowImportedConfigForShellIntegrationStatus() {
  let importedPath = "/Users/example/.config/ghostty/config"
  let adapter = GhosttyTerminalRuntimeAdapter(
    shellIntegrationResourcesURL: URL(fileURLWithPath: "/Resources"),
    shellIntegrationProcessEnvironment: ["SHELL": "/bin/zsh"],
    shellIntegrationFileExists: { path in path.hasSuffix("shell-integration/zsh/.zshenv") }
  )
  var signals: [TerminalMetadataSignal] = []
  adapter.metadataHandler = { _, signal in
    signals.append(signal)
  }
  let configuration = EffectiveTerminalConfiguration(
    contents: #"""
    # imported_ghostty
    config-file = "\#(importedPath)"
    # runtime_overrides
    background-opacity = 0
    """#,
    fingerprint: "imported-disabled-shell-integration",
    layerNames: ["ibudo_defaults", "imported_ghostty", "runtime_overrides"],
    preRecursiveContents: #"""
    # ibudo_defaults
    cursor-style = block
    # imported_ghostty
    config-file = "\#(importedPath)"
    """#,
    postRecursiveContents: "# runtime_overrides\nbackground-opacity = 0\n"
  )

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: "pane-shell-import-disabled",
      paneIndex: 1,
      requestedCWD: "/tmp",
      environment: ["SHELL": "/bin/zsh"],
      effectiveConfiguration: configuration
    )
  )

  #expect(signals.contains(.shellIntegrationStatus(.injected)))
  let environmentKeys = adapter.debugSnapshot(for: "pane-shell-import-disabled")?.environmentKeys ?? []
  #expect(environmentKeys.contains("GHOSTTY_RESOURCES_DIR"))
  #expect(environmentKeys.contains("ZDOTDIR"))
}
```

Add adapter callback-route tests in the same file. These tests must import `GhosttyTerminal` and obtain the real delegate from the prepared host view so they prove Ghostty/libghostty callbacks reach `metadataHandler`, not only the registry test adapter:

```swift
@MainActor
@Test func testGhosttyAdapterRoutesTitleCallbackThroughMetadataHandler() throws {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-title")
  var signals: [TerminalMetadataSignal] = []
  adapter.metadataHandler = { _, signal in
    signals.append(signal)
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp"
    )
  )

  let terminalView = try #require(adapter.hostView(for: paneID) as? TerminalView)
  let delegate = try #require(terminalView.delegate as? any TerminalSurfaceTitleDelegate)
  delegate.terminalDidChangeTitle("vim")

  #expect(signals.contains(.title("vim")))
}

@MainActor
@Test func testGhosttyAdapterRoutesDesktopNotificationCallbackThroughMetadataHandler() throws {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-notification")
  var notifications: [TerminalDesktopNotificationReport] = []
  adapter.metadataHandler = { _, signal in
    if case let .desktopNotification(notification) = signal {
      notifications.append(notification)
    }
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp"
    )
  )

  let terminalView = try #require(adapter.hostView(for: paneID) as? TerminalView)
  let delegate = try #require(
    terminalView.delegate as? any TerminalSurfaceDesktopNotificationDelegate
  )
  delegate.terminalDidRequestDesktopNotification(title: "Build", body: "Done")

  #expect(notifications == [
    TerminalDesktopNotificationReport(title: "Build", body: "Done")
  ])
}

@MainActor
@Test func testGhosttyAdapterRoutesCommandFinishedCallbackThroughMetadataHandler() throws {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-command")
  var reports: [TerminalCommandFinishedReport] = []
  adapter.metadataHandler = { _, signal in
    if case let .commandFinished(report) = signal {
      reports.append(report)
    }
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp"
    )
  )

  let terminalView = try #require(adapter.hostView(for: paneID) as? TerminalView)
  let delegate = try #require(terminalView.delegate as? any TerminalSurfaceCommandFinishedDelegate)
  delegate.terminalDidFinishCommand(exitCode: 17, durationNanos: 123_000_000)

  #expect(reports == [
    TerminalCommandFinishedReport(exitCode: 17, durationNanos: 123_000_000)
  ])
}

@MainActor
@Test func testGhosttyAdapterRoutesProgressCallbackThroughMetadataHandler() throws {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-progress")
  var progressReports: [TerminalProgressMetadata] = []
  adapter.metadataHandler = { _, signal in
    if case let .progress(progress) = signal {
      progressReports.append(progress)
    }
  }

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp"
    )
  )

  let terminalView = try #require(adapter.hostView(for: paneID) as? TerminalView)
  let delegate = try #require(
    terminalView.delegate as? any TerminalSurfaceProgressReportDelegate
  )
  delegate.terminalDidReportProgress(state: .set, percent: 42)
  delegate.terminalDidReportProgress(state: .pause, percent: nil)
  delegate.terminalDidReportProgress(state: .remove, percent: nil)

  #expect(progressReports.map(\.state) == [.set, .paused, .none])
  #expect(progressReports.map(\.percent) == [42, nil, nil])
}
```

Add registry-level tests for title/progress/notification/command-finished using `RecordingTerminalRuntimeAdapter.emitMetadata` from Task 3.

- [ ] **Step 2: Run adapter tests and confirm they fail**

Run:

```sh
just swiftpm-test
```

Expected: fail because adapters do not conform to `TerminalMetadataReportingAdapter`, the Ghostty delegate does not yet conform to `TerminalSurfaceProgressReportDelegate`, and title/progress/notification/command-finished delegate callbacks do not yet route into `metadataHandler`.

- [ ] **Step 3: Conform Ghostty adapter to metadata reporting**

Modify the class declaration:

```swift
public final class GhosttyTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalProcessExitReportingAdapter,
  TerminalLifecycleReportingAdapter,
  TerminalCloseCancellationAdapter,
  TerminalObservedFocusReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalMetadataReportingAdapter,
  TerminalRuntimeConfigurationReloadingAdapter
```

Add:

```swift
public var metadataHandler: TerminalMetadataHandler?
```

Keep `workingDirectoryHandler` temporarily for compatibility, but route cwd through both:

```swift
func terminalDidChangeWorkingDirectory(_ paneContentID: PaneContentID, path: String) {
  workingDirectoryHandler?(paneContentID, path)
  metadataHandler?(paneContentID, .workingDirectory(path))
}
```

Add adapter methods:

```swift
func terminalDidChangeTitle(_ paneContentID: PaneContentID, title: String) {
  metadataHandler?(paneContentID, .title(title))
}

func terminalDidReportProgress(
  _ paneContentID: PaneContentID,
  state: TerminalMetadataProgressState,
  percent: Int?
) {
  metadataHandler?(
    paneContentID,
    .progress(TerminalProgressMetadata(state: state, percent: percent, updatedAt: Date()))
  )
}

func terminalDidRequestDesktopNotification(
  _ paneContentID: PaneContentID,
  title: String,
  body: String
) {
  metadataHandler?(
    paneContentID,
    .desktopNotification(TerminalDesktopNotificationReport(title: title, body: body))
  )
}

func terminalDidFinishCommand(
  _ paneContentID: PaneContentID,
  exitCode: Int?,
  durationNanos: UInt64
) {
  metadataHandler?(
    paneContentID,
    .commandFinished(TerminalCommandFinishedReport(exitCode: exitCode, durationNanos: durationNanos))
  )
}
```

- [ ] **Step 4: Emit shell integration status during prepare**

Add a small status resolver near environment helpers. It may inspect only the already-rendered `EffectiveTerminalConfiguration` pre/post recursive slices owned by `terminal.03`; it must not read `config-file` imports or reimplement Ghostty recursive config semantics:

```swift
static func shellIntegrationStatus(
  base: [String: String],
  effectiveConfiguration: EffectiveTerminalConfiguration?,
  resourcesURL: URL?,
  processEnvironment: [String: String],
  fileExists: (String) -> Bool
) -> TerminalShellIntegrationStatus {
  if let effectiveConfiguration,
    TerminalShellIntegrationConfigScanner().decision(for: effectiveConfiguration) == .disabled
  {
    return .disabled
  }
  guard let resourcesURL else {
    return .unavailable
  }
  let zshDirectory =
    resourcesURL
    .appendingPathComponent("shell-integration", isDirectory: true)
    .appendingPathComponent("zsh", isDirectory: true)
  let bootstrapPath = zshDirectory.appendingPathComponent(".zshenv").path
  guard fileExists(bootstrapPath) else {
    return .unavailable
  }
  let shellPath = base["SHELL"] ?? processEnvironment["SHELL"] ?? "/bin/zsh"
  guard URL(fileURLWithPath: shellPath).lastPathComponent == "zsh" else {
    return .unavailable
  }
  return .injected
}
```

Add `IbudoTerminalRuntime/TerminalConfig/TerminalShellIntegrationConfigScanner.swift`:

```swift
import Foundation

enum TerminalShellIntegrationConfigDecision: Equatable {
  case unspecified
  case enabled
  case disabled
}

struct TerminalShellIntegrationConfigScanner {
  func decision(for configuration: EffectiveTerminalConfiguration) -> TerminalShellIntegrationConfigDecision {
    var decision = scan(configuration.preRecursiveContents)
    let postDecision = scan(configuration.postRecursiveContents)
    if postDecision != .unspecified {
      decision = postDecision
    }
    return decision
  }

  private func scan(_ contents: String) -> TerminalShellIntegrationConfigDecision {
    var decision = TerminalShellIntegrationConfigDecision.unspecified
    for rawLine in contents.split(whereSeparator: \.isNewline) {
      guard let pair = keyValuePair(from: String(rawLine)) else {
        continue
      }
      switch pair {
      case ("shell-integration", "none"):
        decision = .disabled
      case ("shell-integration", _):
        decision = .enabled
      default:
        continue
      }
    }
    return decision
  }

  private func keyValuePair(from line: String) -> (String, String)? {
    let uncommented = line
      .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
      .first
      .map(String.init) ?? ""
    let parts = uncommented.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let key = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
    let value = String(parts[1])
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    return (key, value)
  }
}
```

Create `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalShellIntegrationConfigScannerSwiftPMTests.swift` with `@Suite("Terminal shell integration config scanner")` coverage for:

- `shell-integration=none`
- `shell-integration = none # comment`
- `config-file = ...` is ignored and leaves the decision `.unspecified`
- pre-recursive `shell-integration = detect` followed by post-recursive `shell-integration = none`
- pre-recursive `shell-integration = none` followed by post-recursive `shell-integration = detect`
- post-recursive `shell-integration = detect` overriding a pre-recursive disabled value

Keep this scanner narrow to the shell-integration status decision. It must ignore arbitrary Ghostty setting semantics and `config-file` recursion. `terminal.03` owns recursive import semantics; `terminal.05` may only inspect the already-rendered pre/post recursive slices and apply their explicit sandwich precedence, where post-recursive Ibudo/pane/runtime slices win when they specify `shell-integration`.

In `prepare`, compute status before building the launch environment, and only inject shell integration environment when the status is `.injected`:

```swift
let baseEnvironment = GhosttyLaunchEnvironment.sanitized(request.environment)
let shellIntegrationStatus = Self.shellIntegrationStatus(
  base: request.environment,
  effectiveConfiguration: request.effectiveConfiguration,
  resourcesURL: shellIntegrationResourcesURL,
  processEnvironment: shellIntegrationProcessEnvironment,
  fileExists: shellIntegrationFileExists
)
let rawLaunchEnvironment =
  shellIntegrationStatus == .injected
  ? Self.environmentWithGhosttyShellIntegration(
    base: request.environment,
    resourcesURL: shellIntegrationResourcesURL,
    processEnvironment: shellIntegrationProcessEnvironment,
    fileExists: shellIntegrationFileExists
  )
  : request.environment
let launchEnvironment = GhosttyLaunchEnvironment.sanitized(rawLaunchEnvironment)
```

Keep passing `baseEnvironment` and `launchEnvironment` into `launchConfiguration(...)`. After `handles[request.paneContentID] = handle`, emit the already-computed status:

```swift
metadataHandler?(request.paneContentID, .shellIntegrationStatus(shellIntegrationStatus))
```

- [ ] **Step 5: Route delegate callbacks**

Add `TerminalSurfaceProgressReportDelegate` to `GhosttyTerminalDelegate` conformance.

Update delegate methods:

```swift
func terminalDidChangeTitle(_ title: String) {
  guard let handle, isCurrent else { return }
  viewState?.terminalDidChangeTitle(title)
  adapter?.terminalDidChangeTitle(handle.paneContentID, title: title)
}

func terminalDidReportProgress(state: TerminalProgressState, percent: Int?) {
  guard let handle, isCurrent else { return }
  let mappedState: TerminalMetadataProgressState
  switch state {
  case .remove:
    mappedState = .none
  case .set:
    mappedState = .set
  case .error:
    mappedState = .error
  case .indeterminate:
    mappedState = .indeterminate
  case .pause:
    mappedState = .paused
  }
  adapter?.terminalDidReportProgress(handle.paneContentID, state: mappedState, percent: percent)
}

func terminalDidFinishCommand(exitCode: Int?, durationNanos: UInt64) {
  guard let handle, isCurrent else { return }
  viewState?.terminalDidFinishCommand(exitCode: exitCode, durationNanos: durationNanos)
  adapter?.terminalDidFinishCommand(
    handle.paneContentID,
    exitCode: exitCode,
    durationNanos: durationNanos
  )
}

func terminalDidRequestDesktopNotification(title: String, body: String) {
  guard let handle, isCurrent else { return }
  viewState?.terminalDidRequestDesktopNotification(title: title, body: body)
  adapter?.terminalDidRequestDesktopNotification(handle.paneContentID, title: title, body: body)
}
```

Progress is metadata-only in `terminal.05`: do not add or call a `TerminalViewState` progress method unless GhosttyKit already provides one. The required route is delegate callback -> adapter metadata signal -> coordinator snapshot/trace update.

- [ ] **Step 6: Conform headless adapter for deterministic tests**

Add `TerminalMetadataReportingAdapter` conformance and these properties to `HeadlessTerminalRuntimeAdapter`:

```swift
public var metadataHandler: TerminalMetadataHandler?
public var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []
```

Update the existing `prepare(_:)` body to emit deterministic prepare-time metadata after registering the handle:

```swift
public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
  handles[request.paneContentID] = .pendingSurface
  for signal in metadataSignalsDuringPrepare {
    metadataHandler?(request.paneContentID, signal)
  }
  return .prepared(request.paneContentID, state: .pendingSurface)
}
```

Keep the explicit post-prepare test helper:

```swift
  public func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }
```

- [ ] **Step 7: Run adapter and registry checks**

Run:

```sh
just swiftpm-test
```

Expected: pass.

## Task 6: Wire Runtime Bootstrap And Action Contexts

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+RuntimeSetup.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneActions.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
- Test: `IbudoTests/TerminalConfigReloadCoordinatorTests.swift`
- Test: `IbudoTests/TerminalMetadataCoordinatorTests.swift`

- [ ] **Step 1: Add failing runtime wiring tests**

Append to `RuntimeLaunchBootstrapTests+RuntimeSetup.swift`:

```swift
func testRuntimeWiresTerminalMetadataSignalsIntoWorkspaceTabStore() throws {
  let database = try Self.migratedDatabase()
  let adapter = HeadlessTerminalRuntimeAdapter()
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    runtimeTraceRecorder: Self.testTraceRecorder(),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab"),
    terminalRuntimeAdapterFactory: { _, _, _ in adapter }
  )
  let directory = try makeDirectory()

  adapter.emitMetadata("pane-1", .workingDirectory(directory.path))

  XCTAssertEqual(
    runtime.workspaceTabStore.selectedTab?.paneContents.first?.terminalContext?.reportedCWD,
    directory.path
  )
}

func testRuntimeRoutesPrepareTimeShellIntegrationMetadataIntoStoreRegistryAndActivityEvents() throws {
  let database = try Self.migratedDatabase()
  let activityEventStore = ActivityEventStore(database: database)
  let adapter = HeadlessTerminalRuntimeAdapter()
  adapter.metadataSignalsDuringPrepare = [.shellIntegrationStatus(.unavailable)]
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    runtimeTraceRecorder: Self.testTraceRecorder(),
    activityEventStore: activityEventStore,
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab"),
    terminalMetadataScheduler: TerminalMetadataTestScheduler.immediate,
    terminalRuntimeAdapterFactory: { _, _, _ in adapter }
  )
  let paneContent = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)

  XCTAssertEqual(paneContent.terminalContext?.shellIntegrationStatus, .unavailable)
  XCTAssertEqual(
    runtime.terminalRuntimeRegistry.debugSnapshot(for: paneContent.id)?.shellIntegrationStatus,
    .unavailable
  )

  let events = try activityEventStore.recent(
    limit: 10,
    filter: ActivityEventFilter(category: .terminal)
  )
  XCTAssertTrue(events.contains { event in
    event.draft.eventType == "terminal.shell_integration.unavailable"
  })
}

func testActionContextReflectsReportedTerminalCWD() throws {
  let database = try Self.migratedDatabase()
  let adapter = HeadlessTerminalRuntimeAdapter()
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    runtimeTraceRecorder: Self.testTraceRecorder(),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab"),
    terminalRuntimeAdapterFactory: { _, _, _ in adapter }
  )
  let directory = try makeDirectory()

  adapter.emitMetadata("pane-1", .workingDirectory(directory.path))
  let context = runtime.currentActionContext()

  XCTAssertEqual(context.focusedPane?.localCWD, directory.path)
  XCTAssertEqual(context.lastTerminalLikePane?.localCWD, directory.path)
}

func testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata() throws {
  let database = try Self.migratedDatabase()
  let adapter = HeadlessTerminalRuntimeAdapter()
  let scheduler = TerminalMetadataTestScheduler.manual
  var projection: WorkspaceTabActionContextProjection?
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    runtimeTraceRecorder: Self.testTraceRecorder(),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab"),
    terminalMetadataScheduler: scheduler,
    terminalMetadataProjectionInvalidationObserver: {
      projection?.refresh()
    },
    terminalMetadataVisiblePaneSync: { workspaceTabID, paneContent in
      projection?.bonsplitSurface(for: workspaceTabID)?.updatePaneContent(paneContent)
    },
    terminalRuntimeAdapterFactory: { _, _, _ in adapter }
  )
  projection = WorkspaceTabActionContextProjection(workspaceTabStore: runtime.workspaceTabStore)
  let surface = try XCTUnwrap(projection?.selectedBonsplitSurface())
  let visibleTabID = try XCTUnwrap(surface.controller.allTabIds.first)

  adapter.emitMetadata("pane-1", .title("vite dev"))
  scheduler.runAll()

  XCTAssertEqual(projection?.model.tabs.first?.title, "vite dev")
  XCTAssertEqual(surface.placeholderItem(for: visibleTabID)?.title, "vite dev")
  XCTAssertEqual(surface.controller.tab(visibleTabID)?.title, "vite dev")
}

private func makeDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("ibudo-terminal-metadata-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}
```

Append to `RuntimeLaunchBootstrapTests+PaneActions.swift`:

```swift
func testPaneRenameAndClearAfterProgramTitleUpdateVisibleTabAndRegistryPresentation() throws {
  let (runtime, surface) = try Self.runtimeWithSplitSurface()
  let visibleTabID = try XCTUnwrap(
    surface.controller.allTabIds.first {
      surface.placeholderItem(for: $0)?.id == "pane-1"
    }
  )

  XCTAssertTrue(
    runtime.workspaceTabStore.recordTerminalProgramTitle(
      "vite dev",
      for: "pane-1",
      acceptedAt: Date(timeIntervalSince1970: 10)
    )
  )
  let pane = try XCTUnwrap(
    runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == "pane-1" }
  )
  surface.updatePaneContent(pane)
  runtime.terminalRuntimeRegistry.updateMetadataSnapshot(for: "pane-1") { snapshot in
    snapshot.titleMetadata = pane.terminalContext?.titleMetadata ?? TerminalTitleMetadata()
    snapshot.titleSource = .program
  }
  runtime.terminalRuntimeRegistry.updatePanePresentation(
    for: "pane-1",
    titleSource: .program,
    hasUserTitleOverride: false
  )
  XCTAssertEqual(surface.controller.tab(visibleTabID)?.title, "vite dev")

  let renameResult = runtime.actionDispatcher.dispatch(
    ActionRequest(
      id: "pane.rename",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-1"),
        "title": .string("server"),
      ]
    ),
    context: runtime.currentActionContext(focusedWindowID: "window-1")
  )

  XCTAssertEqual(renameResult, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))
  XCTAssertEqual(surface.placeholderItem(for: visibleTabID)?.title, "server")
  XCTAssertEqual(surface.controller.tab(visibleTabID)?.title, "server")
  XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.titleSource, .userOverride)
  XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.hasUserTitleOverride, true)

  let clearResult = runtime.actionDispatcher.dispatch(
    ActionRequest(
      id: "pane.clear_title",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-1"),
      ]
    ),
    context: runtime.currentActionContext(focusedWindowID: "window-1")
  )

  XCTAssertEqual(clearResult, .succeeded(ActionDispatchReceipt(actionID: "pane.clear_title")))
  XCTAssertEqual(surface.placeholderItem(for: visibleTabID)?.title, "vite dev")
  XCTAssertEqual(surface.controller.tab(visibleTabID)?.title, "vite dev")
  XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.titleSource, .program)
  XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.hasUserTitleOverride, false)
}
```

- [ ] **Step 2: Run runtime wiring tests and confirm they fail**

Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRuntimeWiresTerminalMetadataSignalsIntoWorkspaceTabStore
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRuntimeRoutesPrepareTimeShellIntegrationMetadataIntoStoreRegistryAndActivityEvents
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testActionContextReflectsReportedTerminalCWD
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testPaneRenameAndClearAfterProgramTitleUpdateVisibleTabAndRegistryPresentation
```

Expected: fail because runtime bootstrap still binds only the working-directory handler and does not bind typed metadata, including metadata emitted during adapter `prepare(_:)`.

- [ ] **Step 3: Replace direct cwd binding with coordinator binding**

Add a scheduler parameter to `RuntimeLaunchBootstrap.runtime` so tests can drive title debounce deterministically:

```swift
terminalMetadataScheduler: TerminalMetadataScheduling = TerminalMetadataDispatchScheduler(),
terminalMetadataProjectionInvalidationObserver: (@MainActor () -> Void)? = nil,
terminalMetadataVisiblePaneSync: (@MainActor (WorkspaceTabID, PaneContentRecord) -> Void)? = nil,
```

Add `BonsplitWorkspaceTabSurface.updatePaneContent(_:)` so program-title metadata updates both the surface's copied `contentByID` record and the mapped Bonsplit controller tab. Updating only `contentByID` is insufficient because the visible tab strip title is owned by `BonsplitController`:

```swift
public func updatePaneContent(_ paneContent: PaneContentRecord) {
  guard contentByID[paneContent.id] != nil else {
    return
  }
  contentByID[paneContent.id] = paneContent
  guard let tabID = tabIDMap.first(where: { $0.value == paneContent.id })?.key else {
    return
  }
  controller.updateTab(
    tabID,
    title: paneContent.effectiveTitle,
    hasCustomTitle: paneContent.titleOverride != nil
  )
}
```

Also update the existing `BonsplitWorkspaceTabSurface.updatePaneContentTitle(paneContentID:titleOverride:)` path used by `pane.rename` and `pane.clear_title`. It must update the mapped controller tab too, otherwise a user rename or clear after a program-title metadata update can leave the visible Bonsplit tab title stale:

```swift
public func updatePaneContentTitle(
  paneContentID: PaneContentID,
  titleOverride: String?
) {
  guard var paneContent = contentByID[paneContentID] else {
    return
  }
  paneContent.titleOverride = titleOverride
  contentByID[paneContentID] = paneContent
  guard let tabID = tabIDMap.first(where: { $0.value == paneContentID })?.key else {
    return
  }
  controller.updateTab(
    tabID,
    title: paneContent.effectiveTitle,
    hasCustomTitle: paneContent.titleOverride != nil
  )
}
```

In `PaneActionRuntimeHandlers`, pass `runtime.terminalRuntimeRegistry` into `dispatchRename` and `dispatchClearTitle`. In `PaneActionRuntimeDispatch`, after successful `store.renamePaneContent` or `store.clearPaneContentTitle`, refresh registry presentation from the store-derived terminal pane location:

```swift
private static func syncTerminalPanePresentation(
  paneContentID: PaneContentID,
  store: WorkspaceTabStore,
  registry: TerminalRuntimeRegistry?
) {
  guard let location = store.terminalPaneLocation(for: paneContentID) else {
    return
  }
  registry?.updatePanePresentation(
    for: paneContentID,
    titleSource: location.titleSource,
    hasUserTitleOverride: location.hasUserTitleOverride
  )
}
```

Call this helper in both title actions after the store mutation and surface title update. Do not route pane rename/clear through `TerminalMetadataSignal`; user title override state remains store-derived presentation, not terminal metadata.

Use it when creating the coordinator:

```swift
let terminalMetadataCoordinator = TerminalMetadataCoordinator(
  store: workspaceTabStore,
  registry: terminalRuntimeRegistry,
  runtimeTraceRecorder: runtimeTraceRecorder,
  activityEventStore: activityEventStore,
  scheduler: terminalMetadataScheduler,
  onProjectionInvalidated: {
    terminalMetadataProjectionInvalidationObserver?()
  },
  syncVisiblePaneContent: { workspaceTabID, paneContent in
    terminalMetadataVisiblePaneSync?(workspaceTabID, paneContent)
  }
)
terminalRuntimeRegistry.bindMetadataHandler { [weak terminalMetadataCoordinator] paneContentID, signal in
  terminalMetadataCoordinator?.handle(signal, for: paneContentID)
}
```

Use a weak capture here. `TerminalMetadataCoordinator` stores the registry, and the registry stores the metadata handler; a strong capture would create `registry -> handler -> coordinator -> registry`.

In `Ibudo/IbudoApp.swift`, pass the real projection refresh closure into `RuntimeLaunchBootstrap.runtime(...)`. The production runtime call must not omit this observer, otherwise tests can pass while app tab titles stay stale:

```swift
let initializedRuntime = try RuntimeLaunchBootstrap.runtime(
  configuration: configuration,
  database: storage.database,
  runtimeTraceRecorder: runtimeTraceRecorder,
  activityEventStore: activityStore,
  postDispatchObserver: observeWorkspaceTabDispatch,
  workspaceTabMutationObserver: observeWorkspaceTabMutation,
  terminalMetadataProjectionInvalidationObserver: {
    workspaceTabActionContextProjection?.refresh()
  },
  terminalMetadataVisiblePaneSync: { workspaceTabID, paneContent in
    workspaceTabActionContextProjection?.bonsplitSurface(for: workspaceTabID)?
      .updatePaneContent(paneContent)
  },
  recorder: lifecycleRecorder,
  defaultTerminalCWD: terminalDefaultCWDResolver.defaultLocalCWD()
)
```

Add an explicit production-wiring check because component tests instantiate `RuntimeLaunchBootstrap.runtime(...)` directly and do not compile this `IbudoApp.swift` call path:

```sh
grep -n "terminalMetadataProjectionInvalidationObserver" Ibudo/IbudoApp.swift
grep -n "terminalMetadataVisiblePaneSync" Ibudo/IbudoApp.swift
just build-debug-app
```

Expected: both grep commands match the production `RuntimeLaunchBootstrap.runtime(...)` call, and the debug app build compiles the `IbudoApp.swift` call path.

Remove the old direct binding:

```swift
terminalRuntimeRegistry.bindWorkingDirectoryHandler { paneContentID, cwd in
  workspaceTabStore.recordTerminalReportedCWD(cwd, for: paneContentID)
}
```

Keep `bindWorkingDirectoryHandler` in the registry for compatibility until no adapter uses it, but app launch should route through the typed coordinator.

- [ ] **Step 4: Retain coordinator in runtime**

Add to `IbudoRuntime`:

```swift
let terminalMetadataCoordinator: TerminalMetadataCoordinator
```

Update initializer parameters and assignment:

```swift
terminalMetadataCoordinator: TerminalMetadataCoordinator,
```

Update `return IbudoRuntime(...)`:

```swift
terminalMetadataCoordinator: terminalMetadataCoordinator,
```

- [ ] **Step 5: Ensure observed focus still routes through pane focus**

Leave `TerminalRuntimeBootstrap.paneContentRenderer(onObservedFocus:)` as the focus bridge. Add a regression test that emits observed focus from a recording adapter and verifies:

```swift
XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID, "pane-2")
XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-2")
```

Use an existing split-surface fixture and the adapter's observed focus handler. Do not route focus through `TerminalMetadataCoordinator`.

- [ ] **Step 6: Add reload preservation coverage**

Add this test to `TerminalConfigReloadCoordinatorTests`:

```swift
func testReloadPreservesTerminalMetadataAndHandle() throws {
  let harness = try TerminalConfigReloadHarness.make()
  let registry = harness.registry
  let paneID = PaneContentID("pane-1")
  registry.updateMetadataSnapshot(for: paneID) { snapshot in
    snapshot.reportedCWD = "/repo/app"
    snapshot.titleMetadata = TerminalTitleMetadata(programTitle: "vite dev")
    snapshot.progressMetadata = TerminalProgressMetadata(state: .set, percent: 42)
  }

  let before = try XCTUnwrap(registry.debugSnapshot(for: paneID))
  let result = harness.coordinator.reload(configuration: harness.configuration)
  let after = try XCTUnwrap(registry.debugSnapshot(for: paneID))

  XCTAssertEqual(result.appliedCount, 1)
  XCTAssertEqual(harness.adapter.prepareCallCount, 1)
  XCTAssertEqual(harness.adapter.reloadCallCount, 1)
  XCTAssertEqual(after.reportedCWD, before.reportedCWD)
  XCTAssertEqual(after.titleMetadata, before.titleMetadata)
  XCTAssertEqual(after.progressMetadata, before.progressMetadata)
}
```

If the existing harness keeps `registry` private, expose it from `TerminalConfigReloadHarness` as:

```swift
let registry: TerminalRuntimeRegistry
```

Extend `RecordingReloadingTerminalRuntimeAdapter` with `private(set) var prepareCallCount = 0` and increment it in `prepare(_:)` so the test proves reload did not recreate the handle.

- [ ] **Step 7: Run component wiring checks**

Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRuntimeWiresTerminalMetadataSignalsIntoWorkspaceTabStore
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRuntimeRoutesPrepareTimeShellIntegrationMetadataIntoStoreRegistryAndActivityEvents
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testActionContextReflectsReportedTerminalCWD
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testPaneRenameAndClearAfterProgramTitleUpdateVisibleTabAndRegistryPresentation
just focused-test IbudoComponentTests IbudoComponentTests/TerminalConfigReloadCoordinatorTests/testReloadPreservesTerminalMetadataAndHandle
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
grep -n "terminalMetadataProjectionInvalidationObserver" Ibudo/IbudoApp.swift
grep -n "terminalMetadataVisiblePaneSync" Ibudo/IbudoApp.swift
just build-debug-app
```

Expected: tests pass; grep shows the production `IbudoApp.swift` runtime call passes both projection invalidation and visible pane sync observers; the debug app build compiles that production call path.

## Task 7: Preserve Process Exit Policy And Expand Diagnostics

**Files:**

- Modify: `Ibudo/TerminalExitRouter.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Test: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Test: `IbudoTests/TerminalMetadataCoordinatorTests.swift`

- [ ] **Step 1: Add failing process-exit diagnostic test**

Append to `TerminalRuntimeClosePolicyTests`:

```swift
func testProcessExitActivityIncludesEffectiveCWDAndExitSource() throws {
  let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
  let runtime = try Self.runtime(adapter: adapter)
  let reportedCWD = FileManager.default.temporaryDirectory
    .appendingPathComponent("ibudo-close-policy-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: reportedCWD, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: reportedCWD) }
  XCTAssertTrue(runtime.workspaceTabStore.recordTerminalReportedCWD(reportedCWD.path, for: "pane-1"))

  runtime.terminalProcessDidExit(
    "pane-1",
    report: .ghosttyChildExited(code: 7, runtimeMilliseconds: 250)
  )

  XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, reportedCWD.path)
  let event = try Self.terminalEvent(
    "terminal.process_exit.replaced_pane",
    in: runtime.activityEventStore
  )

  XCTAssertEqual(event.context.cwd, reportedCWD.path)
  XCTAssertEqual(event.metadata["requested_cwd"], .string("/tmp/ibudo-close-policy"))
  XCTAssertEqual(event.metadata["reported_cwd"], .string(reportedCWD.path))
  XCTAssertEqual(event.metadata["effective_cwd"], .string(reportedCWD.path))
  XCTAssertEqual(event.metadata["exit_status_source"], .string("ghostty.child_exited"))
  XCTAssertEqual(event.metadata["exit_code"], .number(7))
  XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(250))
}

func testProcessExitCWDAndReportMetadataIsRecordedForEveryOutcome() throws {
  try assertProcessExitMetadataForOutcome(
    eventType: "terminal.process_exit.closed_pane",
    makeRuntime: { adapter in
      let runtime = try Self.runtime(adapter: adapter)
      let surface = try Self.selectedSurface(runtime)
      XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
      return (runtime, "pane-1")
    }
  )
  try assertProcessExitMetadataForOutcome(
    eventType: "terminal.process_exit.closed_workspace_tab",
    makeRuntime: { adapter in
      let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: .closeWorkspaceTab)
      _ = runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace_tab.create"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
      return (runtime, "pane-2")
    }
  )
  try assertProcessExitMetadataForOutcome(
    eventType: "terminal.process_exit.preserved_last_workspace_tab",
    makeRuntime: { adapter in
      let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: .closeWorkspaceTab)
      return (runtime, "pane-1")
    }
  )
  try assertProcessExitMetadataForOutcome(
    eventType: "terminal.surface_sync.failed",
    makeRuntime: { adapter in
      let runtime = try Self.runtime(adapter: adapter)
      return (runtime, "pane-1")
    },
    removeSurfaceBeforeExit: true
  )
}

private static func assertProcessExitMetadataForOutcome(
  eventType: String,
  makeRuntime: (RecordingClosePolicyTerminalRuntimeAdapter) throws -> (IbudoRuntime, PaneContentID),
  removeSurfaceBeforeExit: Bool = false,
  file: StaticString = #filePath,
  line: UInt = #line
) throws {
  let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
  let (runtime, paneID) = try makeRuntime(adapter)
  let reportedCWD = FileManager.default.temporaryDirectory
    .appendingPathComponent("ibudo-process-exit-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: reportedCWD, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: reportedCWD) }
  XCTAssertTrue(runtime.workspaceTabStore.recordTerminalReportedCWD(reportedCWD.path, for: paneID), file: file, line: line)
  if removeSurfaceBeforeExit {
    runtime.bonsplitWorkspaceTabSurfaceRegistry.unregisterMissing(activeTabIDs: [])
  }

  runtime.terminalProcessDidExit(
    paneID,
    report: .ghosttyChildExited(code: 9, runtimeMilliseconds: 125)
  )

  let event = try Self.terminalEvent(eventType, in: runtime.activityEventStore)
  XCTAssertEqual(event.context.cwd, reportedCWD.path, file: file, line: line)
  XCTAssertEqual(event.metadata["requested_cwd"], .string("/tmp/ibudo-close-policy"), file: file, line: line)
  XCTAssertEqual(event.metadata["reported_cwd"], .string(reportedCWD.path), file: file, line: line)
  XCTAssertEqual(event.metadata["effective_cwd"], .string(reportedCWD.path), file: file, line: line)
  XCTAssertEqual(event.metadata["exit_status_source"], .string("ghostty.child_exited"), file: file, line: line)
  XCTAssertEqual(event.metadata["exit_code"], .number(9), file: file, line: line)
  XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(125), file: file, line: line)
}
```

Use the existing `Self.runtime(...)`, `RecordingClosePolicyTerminalRuntimeAdapter`, and `Self.terminalEvent(...)` fixture style in the same test file.
If helper type names differ during implementation, keep the same assertion intent: every process-exit Activity Event outcome must prove `context.cwd == effective_cwd` and metadata contains `requested_cwd`, optional `reported_cwd`, `effective_cwd`, `exit_status_source`, exit code/signal, and runtime duration when present.

- [ ] **Step 2: Run close policy test and confirm it fails**

Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
```

Expected: fail if any process-exit branch cannot observe effective cwd, if any Activity Event path misses requested/reported/effective cwd metadata, or if registry receives only status instead of the full report.

- [ ] **Step 3: Rename exit context cwd fields internally**

In `TerminalExitRouter.ExitContext`, replace the single `requestedCWD` field with:

```swift
requestedCWD: String
reportedCWD: String?
effectiveCWD: String
```

In `context(for:)`, populate:

```swift
let requestedCWD = pane.terminalContext?.requestedCWD ?? NSHomeDirectory()
let reportedCWD = pane.terminalContext?.reportedCWD
let effectiveCWD = pane.terminalContext?.effectiveCWD ?? requestedCWD
```

Use `effectiveCWD` for replacement launch and Activity Event context cwd. Do not keep passing `requestedCWD` into recorder APIs and then reuse it as `ActivityEventContext.cwd`; that mislabels the cwd once `reportedCWD` exists. Change `TerminalActivityEventRecorder` process-exit helpers to accept all three cwd fields:

```swift
requestedCWD: String,
reportedCWD: String?,
effectiveCWD: String
```

Call them from `TerminalExitRouter` with:

```swift
requestedCWD: exitContext.requestedCWD,
reportedCWD: exitContext.reportedCWD,
effectiveCWD: exitContext.effectiveCWD
```

Update `traceSurfaceSyncFailed` and `TerminalActivityEventRecorder.recordSurfaceSyncFailed` with the same cwd and `processReport` inputs. A surface sync failure happens during process-exit handling, so it must carry the same `requested_cwd`, optional `reported_cwd`, `effective_cwd`, `exit_status_source`, and exit status metadata as the normal process-exit Activity Events. Change calls such as `traceSurfaceSyncFailed(exitContext, diagnosticCode: code)` to pass the current report as well:

```swift
traceSurfaceSyncFailed(exitContext, report: report, diagnosticCode: code)
```

In `replaceExitedPane`, split the Bonsplit surface update into explicit missing-surface and failed-replace branches after the replacement pane is created. Do not use optional chaining for this path because `surface(for:)?.replacePaneContent(...) == false` skips the trace when the surface is `nil`.

```swift
if let surface = bonsplitSurfaceRegistry.surface(for: tab.id) {
  if surface.replacePaneContent(exitContext.paneContentID, with: pane) == false {
    traceSurfaceSyncFailed(
      exitContext,
      report: report,
      diagnosticCode: "pane_surface_replace_failed"
    )
  }
} else {
  traceSurfaceSyncFailed(
    exitContext,
    report: report,
    diagnosticCode: "missing_pane_surface"
  )
}
```

Inside `recordProcessExit(...)`, set the Activity Event context and metadata separately:

```swift
context: ActivityEventContext(
  workspaceTabID: workspaceTabID,
  paneID: paneContentID,
  paneKind: .terminal,
  cwd: effectiveCWD,
  scopeType: scopeType,
  scopeID: scopeID
)

var cwdMetadata: [String: ActivityMetadataValue] = [
  "requested_cwd": .string(requestedCWD),
  "effective_cwd": .string(effectiveCWD),
]
if let reportedCWD {
  cwdMetadata["reported_cwd"] = .string(reportedCWD)
}
let eventMetadata = processExitMetadata(processReport)
  .merging(cwdMetadata) { _, new in new }
  .merging(metadata) { _, new in new }
```

Update `TerminalActivityEventRecorder.traceAttributes(...)` so it no longer labels `ActivityEventContext.cwd` as `requested_cwd` after the context starts carrying `effectiveCWD`. Use `effective_cwd` for `context.cwd`; the `requested_cwd` and optional `reported_cwd` values come from `eventMetadata`:

```swift
if let cwd = context.cwd {
  attributes["effective_cwd"] = .string(cwd)
}
if case .string(let requestedCWD)? = metadata["requested_cwd"] {
  attributes["requested_cwd"] = .string(requestedCWD)
}
if case .string(let reportedCWD)? = metadata["reported_cwd"] {
  attributes["reported_cwd"] = .string(reportedCWD)
}
```

Pass `eventMetadata` into `record(...)` and into the trace attribute helper so Activity Events and traces use the same cwd labels.

- [ ] **Step 4: Pass full process-exit reports to the registry**

Replace router calls like:

```swift
registry.processExited(exitContext.paneContentID, status: report.status)
```

with:

```swift
registry.processExited(exitContext.paneContentID, report: report)
```

Keep status-only wrappers for older tests and direct callers.

- [ ] **Step 5: Run process-exit regression checks**

Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just swiftpm-test
```

Expected: pass. Existing close/replace policy behavior remains unchanged.

## Task 8: Add Deterministic App-Host Metadata Coverage

**Files:**

- Create: `IbudoTests/TerminalRuntime/TerminalMetadataAppHostTests.swift`
- Modify: `project.yml`

- [ ] **Step 1: Add deterministic app-host metadata tests**

Create `IbudoTests/TerminalRuntime/TerminalMetadataAppHostTests.swift`:

```swift
import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoDebug

@MainActor
final class TerminalMetadataAppHostTests: XCTestCase {
  func testHeadlessRuntimeMetadataSignalsReachDiagnosticsAndActionContext() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let adapter = HeadlessTerminalRuntimeAdapter()
    let scheduler = TerminalMetadataTestScheduler.manual
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalMetadataScheduler: scheduler,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let directory = try makeDirectory()

    adapter.emitMetadata("pane-1", .workingDirectory(directory.path))
    adapter.emitMetadata("pane-1", .title("zsh"))
    scheduler.runAll()

    let snapshot = runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")
    XCTAssertEqual(snapshot?.requestedCWD, "/Users/example")
    XCTAssertEqual(snapshot?.reportedCWD, directory.path)
    XCTAssertEqual(snapshot?.effectiveCWD, directory.path)
    XCTAssertEqual(snapshot?.titleMetadata.programTitle, "zsh")
    XCTAssertEqual(runtime.currentActionContext().focusedPane?.localCWD, directory.path)
    XCTAssertTrue(lines.lines.contains { $0.contains("\"name\":\"terminal.metadata.cwd_changed\"") })
  }

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-metadata-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
```

- [ ] **Step 2: Add integration target membership and run test**

Add `IbudoTests/TerminalRuntime/TerminalMetadataAppHostTests.swift` to the `IbudoIntegrationTests` sources list in `project.yml`.

Also add `TerminalRuntime/TerminalMetadataAppHostTests.swift` to the `IbudoUnitTests` exclude list. The file imports `IbudoDebug` and belongs only in the integration scheme.

Then run:

```sh
just generate
just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalMetadataAppHostTests
```

Expected: pass.

- [x] **Step 3: Record user-owned runtime verification boundary**

Do not add visual/runtime Ghostty launch verification to this implementation plan. The user owns runtime verification.

Before updating completion docs in Task 9, require explicit user confirmation that runtime verification covered:

- real Ghostty cwd reporting after OSC 7
- real Ghostty title updates after debounce
- terminal surface focus updating app focus and last terminal-like context
- shell exit following the configured last-pane policy
- notification callbacks visible in traces or Activity Events without raw terminal output, and progress callbacks visible in traces without raw terminal output

If that user confirmation is not available, stop after automated verification and report that completion docs were intentionally left unchanged pending user runtime verification.

## Task 9: Update Task Evidence Docs

**Files:**

- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
- Modify: `docs/specs/2026-06-18-ibudo-terminal-05-design.md`

- [x] **Step 1: Confirm design contract stays aligned**

Before adding completion evidence, confirm `docs/specs/2026-06-18-ibudo-terminal-05-design.md` still matches this plan:

- `TerminalMetadataSignal` does not include focus; observed focus remains on `pane.focus`.
- The real Ghostty/runtime checklist is explicitly user-confirmed evidence, not agent-owned verification.
- Automated verification names match `TerminalMetadataCoordinatorTests` and `TerminalMetadataAppHostTests`.

If the design doc drifts from these points during implementation, fix the design doc before updating completion evidence.

- [x] **Step 2: Update task completion row**

In `docs/specs/2026-06-02-ibudo-task-completion.md`, mark `terminal.05` complete only after automated verification passes and the user confirms runtime verification from Task 8 Step 3. Include:

```markdown
| `terminal.05` | Terminal Metadata Signals | Terminal | Complete | `docs/specs/2026-06-18-ibudo-terminal-05-design.md`; `docs/plans/2026-06-18-ibudo-terminal-05.md`; implemented typed terminal metadata signals for cwd/title/progress/notification/command-finished/shell-integration, preserved focus and process-exit routing, and exposed requested/reported/effective cwd in diagnostics. Automated evidence: `just swiftpm-test`; `just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests`; `just focused-test IbudoComponentTests IbudoComponentTests/TerminalConfigReloadCoordinatorTests/testReloadPreservesTerminalMetadataAndHandle`; `just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests`; `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests`; `just build-debug-app`; `just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalMetadataAppHostTests`; `grep -n "terminalMetadataProjectionInvalidationObserver" Ibudo/IbudoApp.swift`; `grep -n "terminalMetadataVisiblePaneSync" Ibudo/IbudoApp.swift`. Runtime evidence: user-confirmed real Ghostty cwd/title/focus/exit/notification/progress verification. |
```

If user runtime verification has not been confirmed, do not change the `terminal.05` completion row.

- [x] **Step 3: Add completion note to terminal.05 design**

Append a completion evidence section to `docs/specs/2026-06-18-ibudo-terminal-05-design.md`:

~~~markdown
## Completion Evidence

- Implemented typed runtime metadata signals and registry stale-callback guards.
- Accepted local cwd reports update `reportedCWD` and `effectiveCWD`; invalid reports are traced and do not clear prior cwd.
- Debounced title reports update program title metadata while preserving user title overrides.
- Focus remains routed through existing pane focus dispatch.
- Process exit remains routed through `TerminalExitRouter` and records source/status/duration metadata.
- Progress and command-finished callbacks are diagnostics-only.
- Desktop notification callbacks record bounded Activity Events with pane context and focus-derived attention state.

Verification:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalConfigReloadCoordinatorTests/testReloadPreservesTerminalMetadataAndHandle
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just build-debug-app
just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalMetadataAppHostTests
grep -n "terminalMetadataProjectionInvalidationObserver" Ibudo/IbudoApp.swift
grep -n "terminalMetadataVisiblePaneSync" Ibudo/IbudoApp.swift
```

User-owned runtime verification:

- Real Ghostty cwd reporting after OSC 7 was confirmed.
- Real Ghostty title updates after debounce were confirmed.
- Terminal surface focus updating app focus and last terminal-like context was confirmed.
- Shell exit following configured last-pane policy was confirmed.
- Notification callbacks visible in traces or Activity Events without raw terminal output were confirmed, and progress callbacks visible in traces without raw terminal output were confirmed.
~~~

- [x] **Step 4: Run docs sanity checks**

Run:

```sh
rg -n "TB[D]|TO[D]O|FIXM[E]|open[ ]question|should[ ]probably|fill[ ]in[ ]details|implement[ ]later" docs/specs/2026-06-18-ibudo-terminal-05-design.md docs/specs/2026-06-02-ibudo-task-completion.md
git diff --check -- docs/specs/2026-06-18-ibudo-terminal-05-design.md docs/specs/2026-06-02-ibudo-task-completion.md
```

Expected: no matches from `rg`; no output from `git diff --check`.

## Final Verification

Run these commands in this order, using this repo's required elevated execution mode for each `just` invocation:

```sh
just generate
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalConfigReloadCoordinatorTests/testReloadPreservesTerminalMetadataAndHandle
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just build-debug-app
just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalMetadataAppHostTests
grep -n "terminalMetadataProjectionInvalidationObserver" Ibudo/IbudoApp.swift
grep -n "terminalMetadataVisiblePaneSync" Ibudo/IbudoApp.swift
git diff --check
```

Expected:

- SwiftPM metadata contract, policy, pane runtime, and registry tests pass.
- Component tests prove coordinator wiring, Activity Events, action-context cwd, config reload preservation, and process-exit policy preservation.
- Debug app build proves the production `IbudoApp.swift` runtime call path still compiles.
- Integration test proves app-host metadata diagnostics without visual assertions.
- Grep proves the production `IbudoApp.swift` runtime call passes both the projection invalidation observer and `terminalMetadataVisiblePaneSync`.
- `git diff --check` has no output.

User-owned runtime gate:

- The implementing agent must not claim real Ghostty/runtime verification.
- The implementing agent must not mark `terminal.05` complete until the user confirms the runtime checklist in Task 8 Step 3.
- If automated verification passes but user runtime verification is pending, report the automated evidence and leave completion docs unchanged.

## Exit Criteria Mapping

| Catalog criterion | Implemented by |
| --- | --- |
| `requested_cwd`, `reported_cwd`, and `effective_cwd` are visible in diagnostics. | Tasks 1, 3, 4, and 8 extend snapshots and traces. |
| Title updates are debounced and empty/noisy updates are ignored. | Tasks 2 and 4 implement policy and coordinator debounce. |
| Focus updates focused pane and last focused terminal-like pane correctly. | Task 6 preserves the existing observed-focus route and adds regression coverage. |
| Process exit closes pane according to policy. | Task 7 leaves `TerminalExitRouter` as owner and adds diagnostics-only changes. |

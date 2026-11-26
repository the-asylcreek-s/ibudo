import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoTerminalRuntime
import XCTest

@testable import IbudoStorage

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

final class ActivityLaunchRecorderTests: XCTestCase {
  func testConfigurationDiagnosticDraftUsesConfigCategory() {
    let occurredAt = Date(timeIntervalSince1970: 1_760_000_000)
    let draft = ActivityLaunchRecorder.draft(
      for: ConfigurationDiagnostic(
        domain: .config,
        severity: .error,
        recovery: .needsUserAction,
        sourcePath: "/tmp/config.toml",
        location: "appearance.background_opacity",
        summary: "Invalid value"
      ),
      id: "diag-1",
      occurredAt: occurredAt
    )

    XCTAssertEqual(draft.id, "diag-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.category, .config)
    XCTAssertEqual(draft.eventType, "config.diagnostic")
    XCTAssertEqual(draft.severity, .error)
    XCTAssertEqual(draft.status, .failed)
    XCTAssertEqual(draft.summary, "Invalid value")
    XCTAssertEqual(draft.message, "appearance.background_opacity")
    XCTAssertEqual(draft.diagnosticCode, "config")
    XCTAssertEqual(draft.recovery, .needsUserAction)
    XCTAssertEqual(draft.metadata, ["source_path": .string("/tmp/config.toml"),
      "display_name": .string("/tmp/config.toml")])
  }

  func testDispatchFailureDraftPreservesActionDiagnostic() {
    let occurredAt = Date(timeIntervalSince1970: 1_760_000_001)
    let diagnostic = ActionDispatchDiagnostic(
      actionID: "terminal.clear",
      domain: .terminal,
      severity: .warning,
      recovery: .needsUserAction,
      message: "No terminal pane is focused",
      diagnosticCode: "missing_focused_terminal"
    )
    let failure = ActionDispatchFailure(
      message: "Command dispatch failed",
      diagnostic: diagnostic
    )

    let draft = ActivityLaunchRecorder.draft(
      for: failure,
      context: ActionContextSnapshot(),
      id: "dispatch-failure-1",
      occurredAt: occurredAt
    )

    XCTAssertEqual(draft.id, "dispatch-failure-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.category, .terminal)
    XCTAssertEqual(draft.eventType, "command.dispatch.failed")
    XCTAssertEqual(draft.severity, .warning)
    XCTAssertEqual(draft.status, .failed)
    XCTAssertEqual(draft.summary, failure.message)
    XCTAssertEqual(draft.message, diagnostic.message)
    XCTAssertEqual(draft.actionID, "terminal.clear")
    XCTAssertEqual(draft.diagnosticCode, "missing_focused_terminal")
    XCTAssertEqual(draft.recovery, .needsUserAction)
    XCTAssertEqual(draft.context.scopeType, .app)
  }

  func testDispatchFailureDraftCarriesTraceContext() {
    let traceContext = RuntimeTraceContext(traceID: "trace-1", spanID: "span-1")
    let failure = ActionDispatchFailure(
      message: "No terminal",
      diagnostic: ActionDispatchDiagnostic(
        actionID: "terminal.clear",
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: "No focused terminal pane is available.",
        diagnosticCode: "missing_terminal_pane"
      )
    )

    let draft = ActivityLaunchRecorder.draft(
      for: failure,
      context: ActionContextSnapshot(),
      traceContext: traceContext
    )

    XCTAssertEqual(draft.traceID, "trace-1")
    XCTAssertEqual(draft.spanID, "span-1")
  }

  func testConfigurationDiagnosticDraftCarriesTraceContext() {
    let traceContext = RuntimeTraceContext(traceID: "startup-trace", spanID: "config-span")
    let draft = ActivityLaunchRecorder.draft(
      for: ConfigurationDiagnostic(
        domain: .config,
        severity: .warning,
        recovery: .needsUserAction,
        sourcePath: "/tmp/config.toml",
        location: "appearance.background",
        summary: "Invalid color"
      ),
      traceContext: traceContext
    )

    XCTAssertEqual(draft.traceID, "startup-trace")
    XCTAssertEqual(draft.spanID, "config-span")
  }

  func testUnavailableDispatchDraftIsBlocked() {
    let occurredAt = Date(timeIntervalSince1970: 1_760_000_002)
    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "git.commit",
      reason: "No repository context",
      diagnosticCode: "missing_repo_context",
      context: ActionContextSnapshot(),
      id: "unavailable-1",
      occurredAt: occurredAt
    )

    XCTAssertEqual(draft.id, "unavailable-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.category, .system)
    XCTAssertEqual(draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(draft.severity, .warning)
    XCTAssertEqual(draft.status, .blocked)
    XCTAssertEqual(draft.summary, "No repository context")
    XCTAssertEqual(draft.actionID, "git.commit")
    XCTAssertEqual(draft.diagnosticCode, "missing_repo_context")
    XCTAssertEqual(draft.recovery, .needsUserAction)
    XCTAssertEqual(draft.context.scopeType, .app)
  }

  func testConfirmationRequiredDraftIsBlocked() {
    let occurredAt = Date(timeIntervalSince1970: 1_760_000_003)
    let prompt = ActionConfirmationPrompt(
      title: "Discard changes?",
      message: "Unsaved changes will be lost.",
      destructive: true
    )
    let draft = ActivityLaunchRecorder.draft(
      forConfirmationRequiredActionID: "git.discard_selected",
      prompt: prompt,
      context: ActionContextSnapshot(),
      id: "confirm-1",
      occurredAt: occurredAt
    )

    XCTAssertEqual(draft.id, "confirm-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.category, .system)
    XCTAssertEqual(draft.eventType, "command.dispatch.requires_confirmation")
    XCTAssertEqual(draft.severity, .warning)
    XCTAssertEqual(draft.status, .blocked)
    XCTAssertEqual(draft.summary, "Discard changes?")
    XCTAssertEqual(draft.message, "Unsaved changes will be lost.")
    XCTAssertEqual(draft.actionID, "git.discard_selected")
    XCTAssertEqual(draft.diagnosticCode, "requires_confirmation")
    XCTAssertEqual(draft.recovery, .needsUserAction)
    XCTAssertEqual(draft.context.scopeType, .app)
  }

  func testRecoveryDraftRecordsMovedDatabaseMetadata() {
    let occurredAt = Date(timeIntervalSince1970: 1_760_000_004)
    let record = DatabaseRecoveryRecord(
      originalDatabaseURL: URL(fileURLWithPath: "/tmp/server.sqlite"),
      movedDatabaseURL: URL(fileURLWithPath: "/tmp/recovered/server.sqlite"),
      metadataURL: URL(fileURLWithPath: "/tmp/recovered/ibudo.meta.json"),
      reason: "schema mismatch",
      createdAt: Date(timeIntervalSince1970: 1_759_999_900)
    )
    let draft = ActivityLaunchRecorder.draft(
      for: record,
      traceContext: RuntimeTraceContext(traceID: "startup-trace", spanID: "storage-span"),
      id: "recovery-1",
      occurredAt: occurredAt
    )

    XCTAssertEqual(draft.id, "recovery-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.category, .storage)
    XCTAssertEqual(draft.eventType, "storage.database.recovered")
    XCTAssertEqual(draft.severity, .warning)
    XCTAssertEqual(draft.status, .recovered)
    XCTAssertEqual(draft.summary, "Database recovered")
    XCTAssertEqual(draft.recovery, .autoRecovered)
    XCTAssertEqual(draft.traceID, "startup-trace")
    XCTAssertEqual(draft.spanID, "storage-span")
    let expectedMetadata: [String: ActivityMetadataValue] = [
      "original_path": .string("/tmp/server.sqlite"),
      "source_name": .string("/tmp/server.sqlite"),
      "destination_name": .string(record.movedDatabaseURL.path),
      "moved_path": .string("/tmp/recovered/server.sqlite"),
      "metadata_path": .string("/tmp/recovered/ibudo.meta.json"),
      "reason": .string("schema mismatch"),
    ]
    XCTAssertEqual(
      draft.metadata,
      expectedMetadata
    )
  }

  func testActionContextSnapshotMapsDeliveryTargetPaneAndRepo() {
    let occurredAt = Date(timeIntervalSince1970: 1_760_000_005)
    let focusedPane = PaneActionContext(
      id: "focused-pane",
      index: 3,
      kind: .terminal,
      title: "Terminal",
      localCWD: "/tmp/focused/pane"
    )
    let terminalLikePane = TerminalLikeActionContext(
      id: "fallback-pane",
      localCWD: "/tmp/fallback/pane"
    )

    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(
        id: "workspace-tab",
        index: 1,
        title: "Workspace Tab"
      ),
      selectedPane: focusedPane,
      deliveryTargetPane: focusedPane,
      lastTerminalLikePane: terminalLikePane,
      repo: RepoActionContext(
        root: "/Users/example/project",
        branch: "main",
        hasStagedChanges: true,
        hasUnstagedChanges: true,
        selectedTarget: "main.swift"
      )
    )

    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "Pane action blocked",
      diagnosticCode: "focus_required",
      context: context,
      id: "context-1",
      occurredAt: occurredAt
    )

    XCTAssertEqual(draft.id, "context-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.context.workspaceID, nil)
    XCTAssertEqual(draft.context.workspaceTabID, "workspace-tab")
    XCTAssertEqual(draft.context.paneID, "focused-pane")
    XCTAssertEqual(draft.context.paneIndexAtCreation, 3)
    XCTAssertEqual(draft.context.paneKind, .terminal)
    XCTAssertEqual(draft.context.paneTitle, "Terminal")
    XCTAssertEqual(draft.context.cwd, "/tmp/focused/pane")
    XCTAssertNil(draft.context.remoteContext)
    XCTAssertEqual(draft.context.repoPath, "/Users/example/project")
    XCTAssertEqual(draft.context.scopeType, .pane)
    XCTAssertEqual(draft.context.scopeID, "focused-pane")
  }

  func testActionContextSnapshotPrefersDeliveryTargetPaneRemoteContext() {
    let focusedPane = PaneActionContext(
      id: "focused-pane",
      index: 3,
      kind: .terminal,
      title: "Terminal",
      localCWD: "/tmp/focused/pane",
      remoteCWD: "ssh://focused-host"
    )
    let fallbackPane = TerminalLikeActionContext(
      id: "fallback-pane",
      localCWD: "/tmp/fallback/pane",
      remoteCWD: "ssh://fallback-host"
    )

    let context = ActionContextSnapshot(
      selectedPane: focusedPane,
      deliveryTargetPane: focusedPane,
      lastTerminalLikePane: fallbackPane
    )

    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "Pane action blocked",
      diagnosticCode: "focus_required",
      context: context
    )

    XCTAssertEqual(draft.context.remoteContext, "ssh://focused-host")
    XCTAssertEqual(draft.context.cwd, "/tmp/focused/pane")
  }

  func testSSHActivityFallbackSanitizesOnlyFieldsSourcedFromSSH() {
    let sshResolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      paneContentID: "ssh-fallback",
      paneKind: .sshTerminal,
      resolvedAt: Date()
    )
    let sshFallback = TerminalLikeActionContext(
      id: "ssh-fallback",
      sourcePaneTitle: "private-ssh-title",
      localCWD: "/private/ssh/local",
      remoteCWD: "/private/ssh/remote",
      resolvedTerminalContext: sshResolved
    )
    let localTarget = PaneActionContext(
      id: "browser",
      index: 1,
      kind: .browser,
      title: "Browser",
      localCWD: "/safe/browser/local"
    )
    let localDraft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "browser.reload",
      reason: "blocked",
      diagnosticCode: "blocked",
      context: ActionContextSnapshot(
        selectedPane: localTarget,
        deliveryTargetPane: localTarget,
        lastTerminalLikePane: sshFallback
      )
    )

    XCTAssertEqual(localDraft.context.paneKind, .browser)
    XCTAssertEqual(localDraft.context.paneTitle, "Browser")
    XCTAssertEqual(localDraft.context.cwd, "/safe/browser/local")
    XCTAssertNil(localDraft.context.remoteContext)

    let remoteTarget = PaneActionContext(
      id: "browser",
      index: 1,
      kind: .browser,
      title: "Browser",
      remoteCWD: "/safe/browser/remote"
    )
    let remoteDraft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "browser.reload",
      reason: "blocked",
      diagnosticCode: "blocked",
      context: ActionContextSnapshot(
        selectedPane: remoteTarget,
        deliveryTargetPane: remoteTarget,
        lastTerminalLikePane: sshFallback
      )
    )

    XCTAssertNil(remoteDraft.context.cwd)
    XCTAssertEqual(remoteDraft.context.remoteContext, "/safe/browser/remote")

    let sshTarget = PaneActionContext(
      id: "ssh",
      index: 2,
      kind: .sshTerminal,
      title: "private-ssh-title",
      localCWD: "/private/ssh/local",
      remoteCWD: "/private/ssh/remote",
      resolvedTerminalContext: sshResolved
    )
    let sshDraft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "blocked",
      diagnosticCode: "blocked",
      context: ActionContextSnapshot(
        selectedPane: sshTarget,
        deliveryTargetPane: sshTarget,
        lastTerminalLikePane: sshFallback,
        repo: RepoActionContext(root: "/private/repo", branch: "private")
      )
    )

    XCTAssertEqual(sshDraft.context.paneKind, .sshTerminal)
    XCTAssertNil(sshDraft.context.paneTitle)
    XCTAssertNil(sshDraft.context.cwd)
    XCTAssertNil(sshDraft.context.repoPath)
    XCTAssertNil(sshDraft.context.hostAlias)
    XCTAssertNil(sshDraft.context.remoteContext)
  }

  func testActionContextSnapshotFallsBackToLastTerminalLikeRemoteContext() {
    let fallbackPane = TerminalLikeActionContext(
      id: "fallback-pane",
      localCWD: "/tmp/fallback/pane",
      remoteCWD: "ssh://fallback-host"
    )

    let context = ActionContextSnapshot(
      lastTerminalLikePane: fallbackPane
    )

    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "Pane action blocked",
      diagnosticCode: "focus_required",
      context: context
    )

    XCTAssertEqual(draft.context.remoteContext, "ssh://fallback-host")
    XCTAssertEqual(draft.context.cwd, "/tmp/fallback/pane")
  }

  func testActionContextSnapshotBoundsRepoAndRemoteContextPaths() {
    let repoPath = "/Users/example/" + String(repeating: "private-repo-segment/", count: 20)
    let remotePath = "ssh://prod/" + String(repeating: "private-remote-segment/", count: 20)
    let context = ActionContextSnapshot(
      lastTerminalLikePane: TerminalLikeActionContext(
        id: "fallback-pane",
        localCWD: "/tmp/fallback/pane",
        remoteCWD: remotePath
      ),
      repo: RepoActionContext(root: repoPath)
    )

    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "git.commit",
      reason: "No staged changes",
      diagnosticCode: "missing_staged_changes",
      context: context
    )

    XCTAssertNotEqual(draft.context.repoPath, repoPath)
    XCTAssertNotEqual(draft.context.remoteContext, remotePath)
    XCTAssertLessThanOrEqual(draft.context.repoPath?.count ?? 0, 160)
    XCTAssertLessThanOrEqual(draft.context.remoteContext?.count ?? 0, 160)
  }

  func testActionContextWithoutFocusedPaneUsesWorkspaceTabScope() {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "workspace-tab", index: 1, title: "Workspace")
    )

    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "Workspace tab action blocked",
      diagnosticCode: "focus_required",
      context: context
    )

    XCTAssertEqual(draft.context.workspaceTabID, "workspace-tab")
    XCTAssertNil(draft.context.paneID)
    XCTAssertEqual(draft.context.scopeType, .tab)
    XCTAssertEqual(draft.context.scopeID, "workspace-tab")
  }

  func testWorkspaceTabActionUsesWorkspaceTabScopeWhenPaneIsTargeted() {
    let pane = PaneActionContext(
      id: "focused-pane",
      index: 3,
      kind: .terminal,
      title: "Terminal"
    )
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "workspace-tab", index: 1, title: "Workspace"),
      selectedPane: pane,
      deliveryTargetPane: pane
    )

    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "workspace_tab.close",
      reason: "Workspace tab action blocked",
      diagnosticCode: "last_workspace_tab",
      context: context
    )

    XCTAssertEqual(draft.context.workspaceTabID, "workspace-tab")
    XCTAssertEqual(draft.context.paneID, "focused-pane")
    XCTAssertEqual(draft.context.scopeType, .tab)
    XCTAssertEqual(draft.context.scopeID, "workspace-tab")
  }

  func testRecordStartupAppendsConfigurationDiagnostics() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let configuration = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .defaulted,
      diagnostics: [
        ConfigurationDiagnostic(
          domain: .config,
          severity: .warning,
          recovery: .needsUserAction,
          sourcePath: "/tmp/config.toml",
          location: "appearance.background",
          summary: "Invalid color"
        )
      ]
    )

    let storage = DatabaseBootstrapResult(
      database: database,
      databaseURL: URL(fileURLWithPath: "/tmp/server.sqlite"),
      schemaVersion: 3,
      appliedMigrations: [],
      pendingMigrations: [],
      recoveryState: .opened
    )

    ActivityLaunchRecorder.recordStartup(
      configuration: configuration,
      storage: storage,
      store: store,
      configurationTraceContext: RuntimeTraceContext(
        traceID: "startup-trace", spanID: "config-span")
    )

    let records = try store.recent(limit: 10)
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(records[0].draft.eventType, "config.diagnostic")
    XCTAssertEqual(records[0].draft.diagnosticCode, "config")
    XCTAssertEqual(records[0].draft.traceID, "startup-trace")
    XCTAssertEqual(records[0].draft.spanID, "config-span")
  }

  func testRecordStartupAppendsRecoveredDatabaseDraft() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let storage = DatabaseBootstrapResult(
      database: database,
      databaseURL: URL(fileURLWithPath: "/tmp/server.sqlite"),
      schemaVersion: 3,
      appliedMigrations: [],
      pendingMigrations: [],
      recoveryState: .recovered(
        DatabaseRecoveryRecord(
          originalDatabaseURL: URL(fileURLWithPath: "/tmp/original.sqlite"),
          movedDatabaseURL: URL(fileURLWithPath: "/tmp/recovered.sqlite"),
          metadataURL: URL(fileURLWithPath: "/tmp/recovered.json"),
          reason: "schema mismatch",
          createdAt: Date(timeIntervalSince1970: 1_760_000_006)
        )
      )
    )

    ActivityLaunchRecorder.recordStartup(
      configuration: nil,
      storage: storage,
      store: store,
      storageTraceContext: RuntimeTraceContext(traceID: "startup-trace", spanID: "storage-span")
    )

    let records = try store.recent(limit: 10)
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(records[0].draft.eventType, "storage.database.recovered")
    XCTAssertEqual(records[0].draft.metadata["reason"], .string("schema mismatch"))
    XCTAssertEqual(records[0].draft.traceID, "startup-trace")
    XCTAssertEqual(records[0].draft.spanID, "storage-span")
  }

  func testRecordReturnsNilForUnavailableDispatch() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)

    let error = ActivityLaunchRecorder.record(
      .unavailable(
        ActionUnavailable(reason: "Missing pane", diagnosticCode: "missing_pane")
      ),
      request: ActionRequest(id: "terminal.clear"),
      context: ActionContextSnapshot(),
      store: store
    )

    let records = try store.recent(limit: 10)
    XCTAssertNil(error)
    XCTAssertEqual(records.count, 1)
  }

  func testRecordReturnsNilForSuccessResult() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)

    let error = ActivityLaunchRecorder.record(
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")),
      request: ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(),
      store: store
    )

    let records = try store.recent(limit: 10)
    XCTAssertNil(error)
    XCTAssertEqual(records.count, 0)
  }

  func testAppendReturnsNilForSuccessfulAppend() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "No pane",
      diagnosticCode: "missing_pane",
      context: ActionContextSnapshot()
    )

    let appendError = ActivityLaunchRecorder.append(draft, store: store)

    XCTAssertNil(appendError)
  }

}


extension ActivityLaunchRecorderTests {
  @MainActor
  func testRemoteCommentTraceAppendsOnlyFailuresWithoutPayloadOrFreeformDiagnostics() throws {
    let store = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let trace = RuntimeTraceRecorder(lineSink: lines.enqueue)
    for result in ["accepted", "accepted", "rejected", "unavailable"] {
      TerminalRuntimeBootstrap.recordTraceEvent(
        TerminalRuntimeTraceEvent(
          name: "terminal.ssh.remote_tool_operation", workspaceTabID: "tab", paneContentID: "pane",
          state: .recorded, metadataAttributes: [
            "remote_tool_operation": "nvim_comment", "remote_tool_result": result,
            "diagnostic.code": result == "unavailable" ? "acknowledgement_failed" : "private error",
            "request.id": "request", "path": "/private/source", "comment_text": "private comment",
            "selected_text": "private code",
          ]), runtimeTraceRecorder: trace, activityEventStore: store)
    }
    let events = try store.recent(limit: 10)
    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(events.first?.draft.context.paneID, "pane")
    XCTAssertEqual(events.first?.draft.context.workspaceTabID, "tab")
    XCTAssertTrue(events.contains { $0.draft.message?.contains(":IbudoCommentRetry") == true })
    XCTAssertTrue(events.contains { $0.draft.summary == "Neovim comment acknowledgement failed" })
    let recorded = lines.lines.joined() + String(describing: events)
    for secret in ["/private/source", "private comment", "private code", "private error"] {
      XCTAssertFalse(recorded.contains(secret))
    }
  }
}

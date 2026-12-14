import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapTraceTests: XCTestCase {
  func testAppDispatchTraceContextRecordsLifecycleWarningAndActivityEvent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      shellActions: Self.unavailableCopyActionShellActions(),
      recorder: recorder
    )

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(),
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: recorder)
    )

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Action context copying is not available yet.",
          diagnosticCode: "missing_action_context_copy"
        ))
    )
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
  }

  func testDispatchWithTraceCountsUsageBySourceAndOutcomeAndSkipsSecretInsertion() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let store = ActionUsageStore(
      database: try ClientDatabase.open(beside: directory.appendingPathComponent("server.sqlite")))
    let recorder = ActionUsageRecorder(store: store, now: { Date(timeIntervalSince1970: 0) })
    RuntimeLaunchBootstrap.usageRecorder = recorder
    addTeardownBlock {
      RuntimeLaunchBootstrap.usageRecorder = nil
      try? FileManager.default.removeItem(at: directory)
    }

    for source in ["menu", "menu", "command_palette"] {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        ActionRequest(id: "diagnostics.copy_action_context"),
        context: ActionContextSnapshot(), runtime: commandRouting, source: source)
    }
    RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: SSHSecretInsertionActionID.loginPassword),
      context: ActionContextSnapshot(), runtime: commandRouting, source: "menu")
    recorder.flush()

    let counts = Dictionary(
      uniqueKeysWithValues: try store.allRows().map {
        ("\($0.actionID.rawValue) \($0.source) \($0.outcome.rawValue)", $0.count)
      })
    XCTAssertEqual(
      counts,
      [
        "diagnostics.copy_action_context menu unavailable": 2,
        "diagnostics.copy_action_context command_palette unavailable": 1,
      ])
  }

  func testDispatchTraceBoundsRepoPathAttribute() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let lines = TraceTestLineSink()
    let repoPath = "/Users/example/" + String(repeating: "private-repo-segment/", count: 20)

    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: ""),
        repo: RepoActionContext(root: repoPath)
      ),
      runtime: commandRouting,
      source: "menu",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder()
      )
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    let recordedRepoPath = try XCTUnwrap(attributes["context.repo_path"] as? String)
    XCTAssertNotEqual(recordedRepoPath, repoPath)
    XCTAssertLessThanOrEqual(recordedRepoPath.count, 160)
    XCTAssertFalse(lines.joined.contains(repoPath))
  }

  func testLocalCommentDispatchTracesOmitRepositoryAndPayloadPaths() async throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let repoPath = "/private/comment-observability-repository"
    let request = ActionRequest(id: "tool.nvim.add_comment", payload: [
      "path": .string(repoPath + "/source.swift"),
      "selected_text": .string("private selected code"),
      "comment_text": .string("private comment body"),
    ])
    let context = ActionContextSnapshot(
      focusedWindowID: "origin-window",
      workspaceTab: WorkspaceTabContext(id: "origin-tab", index: 0, title: ""),
      deliveryTargetPane: PaneActionContext(id: "origin-pane", index: 0, kind: .terminal, title: ""),
      repo: RepoActionContext(root: repoPath))
    for asynchronous in [false, true] {
      let lines = TraceTestLineSink()
      let tracing = ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder())
      if asynchronous {
        _ = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request, context: context, runtime: commandRouting, source: "local_control", tracing: tracing)
      } else {
        _ = RuntimeLaunchBootstrap.dispatchWithTrace(
          request, context: context, runtime: commandRouting, source: "local_control", tracing: tracing)
      }
      for privateValue in [repoPath, "source.swift", "private selected code", "private comment body"] {
        XCTAssertFalse(lines.joined.contains(privateValue))
      }
    }
  }

  func testPrivateGitActionDispatchSpansOmitAbsoluteRepositoryPath() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let lines = TraceTestLineSink()
    let repoPath = "/Users/example/private-history-stash-repository"
    let actionIDs: [ActionID] = [
      "git.open_commit_diff",
      "git.open_stash_diff",
      "git.create_stash",
      "git.apply_stash",
      "git.pop_stash",
      "git.drop_stash",
      "git.create_branch",
      "git.open_rename_current_branch_modal",
      "git.rename_current_branch",
      "git.open_checkout_remote_branch_modal",
      "git.checkout_remote_branch",
      "git.switch_branch",
      "git.delete_branch",
    ]
    let context = ActionContextSnapshot(repo: RepoActionContext(root: repoPath))
    let tracing = ActionDispatchTraceContext(
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      recorder: InMemoryLifecycleRecorder()
    )

    for source in ["git_panel", "command_palette"] {
      for actionID in actionIDs {
        _ = RuntimeLaunchBootstrap.dispatchWithTrace(
          ActionRequest(id: actionID),
          context: context,
          runtime: commandRouting,
          source: source,
          tracing: tracing,
          perform: {
            .unavailable(
              ActionUnavailable(reason: "Unavailable", diagnosticCode: "test_unavailable"))
          }
        )
      }
    }

    let records = try lines.lines.compactMap { line -> [String: Any]? in
      let object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
      return object["name"] as? String == "action.dispatch" ? object : nil
    }
    XCTAssertEqual(records.count, actionIDs.count * 2)
    for record in records {
      let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
      XCTAssertNil(attributes["context.repo_path"])
    }
    XCTAssertFalse(lines.joined.contains(repoPath))
  }

  func testPaletteProducerSpansAreRecorded() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }
    )

    await runtime.waitForPendingCommandUsageLoad()
    let openResult = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.updateQuery("copy")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.waitForPendingCommandUsageWrites()

    XCTAssertEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    for line in lines.lines where line.contains("\"palette.search") {
      XCTAssertFalse(line.contains("\"copy\""))
      XCTAssertFalse(line.contains("diagnostics.copy_action_context"))
      XCTAssertFalse(line.contains("Copy Action Context"))
    }
  }

  func testTerminalContextTraceRecordsSelectedAndSkippedProvidersWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/private/secret-project",
        instanceID: "nvim-1",
        tmuxPaneID: "%99",
        surfaceIdentity: .tmux(
          NvimTmuxTerminalSurfaceIdentity(
            socketPath: "/private/tmp/tmux-501/default",
            serverPID: 12345,
            tmuxPaneID: "%99"
          )),
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970,
        capabilities: [.reportLocalCWD, .reportFocusedFile]
      ),
      for: paneID
    )
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux-501/default",
        serverPID: 12345,
        activeSessionID: "$1",
        activeWindowID: "@2",
        activePaneID: "%99",
        activePaneCWD: "/private/other-secret",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970,
        capabilities: [.reportLocalCWD, .reportActivePane]
      ),
      for: paneID
    )

    _ = runtime.currentActionContext()

    XCTAssertFalse(lines.joined.contains("/private/secret-project"))
    XCTAssertFalse(lines.joined.contains("/private/other-secret"))
    XCTAssertFalse(lines.joined.contains("%99"))
  }

  func testTerminalContextTraceRecordsStaleAndInvalidProvidersWithoutRawDetails() throws {
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        focusedFilePath: "/Users/asyl/secret-token.txt",
        workingDirectory: "relative/path-with-token",
        toolContext: TerminalToolContextSnapshot(
          providerKind: .nvimPlugin,
          displayName: "Bearer raw-helper-token",
          displayDetails: ["command output with secret"]
        ),
        capabilities: [.reportFocusedFile, .reportLocalCWD]
      ),
      for: paneID
    )
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .stale,
        activePaneID: "raw-pane-id",
        activePaneCWD: "/Users/asyl/stale-secret",
        capabilities: [.reportActivePane],
        unavailableReasons: [.staleContext]
      ),
      for: paneID
    )

    _ = runtime.currentActionContext()

    XCTAssertFalse(lines.joined.contains("relative/path-with-token"))
    XCTAssertFalse(lines.joined.contains("/Users/asyl/secret-token.txt"))
    XCTAssertFalse(lines.joined.contains("Bearer raw-helper-token"))
    XCTAssertFalse(lines.joined.contains("command output with secret"))
    XCTAssertFalse(lines.joined.contains("raw-pane-id"))
    XCTAssertFalse(lines.joined.contains("/Users/asyl/stale-secret"))
  }

  func testTerminalContextTraceRecordsExactNvimStaleEventName() throws {
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/Users/asyl/raw-nvim-cwd",
        instanceID: "nvim-raw-instance",
        lastSeenAt: Date(timeIntervalSince1970: 1),
        staleAfter: 1,
        capabilities: [.reportLocalCWD]
      ),
      for: paneID
    )

    _ = runtime.currentActionContext()

    XCTAssertFalse(lines.joined.contains("/Users/asyl/raw-nvim-cwd"))
    XCTAssertFalse(lines.joined.contains("nvim-raw-instance"))
  }

  private static func commandRoutingWithUnavailableCopyAction() throws -> CommandRoutingRuntime {
    try CommandRoutingLaunchBootstrap.runtime(
      configuration: nil,
      shellActions: unavailableCopyActionShellActions()
    )
  }

  private static func unavailableCopyActionShellActions() -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { _ in
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      }
    )
  }

  static func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeLaunchTraceParseError.missingTraceLine(name: name)
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }
}

private enum RuntimeLaunchTraceParseError: Error {
  case missingTraceLine(name: String)
}

final class TraceTestLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func enqueue(_ line: String) {
    lock.lock()
    storage.append(line)
    lock.unlock()
  }

  var joined: String {
    lines.joined(separator: "\n")
  }
}

final class TraceRecordingNvimRPCClient: NvimRPCClient, @unchecked Sendable {
  private(set) var requests: [NvimRPCOpenFileRequest] = []

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    requests.append(request)
    return .success(())
  }

}

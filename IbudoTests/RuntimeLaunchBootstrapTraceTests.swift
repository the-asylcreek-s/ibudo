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
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable "
            + "action_id=diagnostics.copy_action_context "
            + "diagnostic_code=missing_action_context_copy"
        )
      ]
    )
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
  }

  func testPaletteDispatchRecordsLifecycleWarningAndActivityEvent() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      shellActions: Self.unavailableCopyActionShellActions(),
      recorder: recorder
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable "
            + "action_id=diagnostics.copy_action_context "
            + "diagnostic_code=missing_action_context_copy"
        )
      ]
    )
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
  }

  func testDispatchWithTraceMenuSourceCapturesTraceContextOnFailure() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let database = try StorageTestFixture.migratedDatabase()
    let lines = TraceTestLineSink()
    let activityEventStore = ActivityEventStore(database: database)

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(
        focusedWindowID: "menu-window",
        workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "")
      ),
      runtime: commandRouting,
      source: "menu",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder(),
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: activityEventStore,
            traceContext: traceContext
          )
        }
      )
    )

    let events = try activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })?
        .draft
    else {
      return XCTFail("Expected unavailable command dispatch activity event to be recorded")
    }

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected diagnostics.copy_action_context to be unavailable")
    }
    XCTAssertEqual(
      unavailable,
      ActionUnavailable(
        reason: "Action context copying is not available yet.",
        diagnosticCode: "missing_action_context_copy"
      )
    )
    XCTAssertEqual(attributes["action.id"] as? String, "diagnostics.copy_action_context")
    XCTAssertEqual(attributes["action.source"] as? String, "menu")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_action_context_copy")

    let traceID = try XCTUnwrap(dispatchRecord["traceId"] as? String)
    let spanID = try XCTUnwrap(dispatchRecord["spanId"] as? String)
    XCTAssertEqual(event.traceID, traceID)
    XCTAssertEqual(event.spanID, spanID)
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
      let record = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
      let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
      XCTAssertEqual(attributes["action.id"] as? String, "tool.nvim.add_comment")
      XCTAssertEqual(attributes["action.source"] as? String, "local_control")
      XCTAssertEqual(attributes["context.workspace_tab_id"] as? String, "origin-tab")
      XCTAssertEqual(attributes["context.pane_id"] as? String, "origin-pane")
      XCTAssertNil(attributes["context.repo_path"])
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

  func testDispatchWithTraceAppendFailureRecordsActivityEventAppendFailed() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let lines = TraceTestLineSink()

    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(),
      runtime: commandRouting,
      source: "command_palette",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder(),
        appendActivity: { _, _, _, _ in TraceStubFailure.generic }
      )
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let events = try XCTUnwrap(dispatchRecord["events"] as? [[String: Any]])
    let appendFailedEvent = try XCTUnwrap(
      events.first { ($0["name"] as? String) == "activity_event.append.failed" }
    )
    XCTAssertEqual(appendFailedEvent["name"] as? String, "activity_event.append.failed")
  }

  func testPaletteProducerSpansAreRecorded() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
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
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.open")
    let initialSearch = try Self.parseTraceObject(
      from: lines.lines,
      named: "palette.search.initial"
    )
    let initialAttributes = try XCTUnwrap(initialSearch["attributes"] as? [String: Any])
    XCTAssertTrue(
      ["open", "source_refresh"].contains(initialAttributes["search.trigger"] as? String ?? ""))
    XCTAssertTrue(
      ["completed", "cancelled", "discarded"].contains(initialAttributes["search.result"] as? String ?? ""))
    XCTAssertNotNil(initialAttributes["search.snapshot_ms"] as? Double)
    XCTAssertNotNil(initialAttributes["search.rank_ms"] as? Double)
    let search = try Self.parseTraceObject(from: lines.lines, named: "palette.search")
    let searchAttributes = try XCTUnwrap(search["attributes"] as? [String: Any])
    XCTAssertEqual(
      Set(searchAttributes.keys),
      [
        "query.length",
        "search.trigger",
        "search.result",
        "search.snapshot_ms",
        "search.file_ms",
        "search.rank_ms",
        "search.file_record_count",
        "search.result_count",
        "search.branch_cache_hit",
        "search.branch_candidate_count",
        "search.branch_prepare_ms",
        "search.branch_materialized_count",
        "search.branch_materialize_ms",
      ]
    )
    XCTAssertEqual(searchAttributes["query.length"] as? Double, 4)
    XCTAssertEqual(searchAttributes["search.trigger"] as? String, "input")
    XCTAssertNotNil(searchAttributes["search.file_ms"] as? Double)
    let searchData = try JSONSerialization.data(withJSONObject: search, options: [.sortedKeys])
    let serializedSearch = try XCTUnwrap(String(data: searchData, encoding: .utf8))
    XCTAssertFalse(serializedSearch.contains("\"copy\""))
    XCTAssertFalse(serializedSearch.contains("diagnostics.copy_action_context"))
    XCTAssertFalse(serializedSearch.contains("Copy Action Context"))
    let objects = try lines.lines.map { line in
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
    let publications = objects.enumerated().filter {
      $0.element["name"] as? String == "palette.search.publication"
    }
    let ready = try XCTUnwrap(publications.first {
      let attributes = $0.element["attributes"] as? [String: Any]
      return attributes?["search.phase"] as? String == "ready"
        && attributes?["search.trigger"] as? String == "open"
    })
    let readyAttributes = try XCTUnwrap(ready.element["attributes"] as? [String: Any])
    XCTAssertEqual(Set(readyAttributes.keys), [
      "search.trigger", "search.phase", "search.result", "search.result_count", "search.elapsed_ms",
    ])
    XCTAssertEqual(readyAttributes["search.result"] as? String, "published")
    XCTAssertGreaterThan(try XCTUnwrap(readyAttributes["search.result_count"] as? Double), 0)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(readyAttributes["search.elapsed_ms"] as? Double), 0)
    let openIndex = try XCTUnwrap(objects.firstIndex { $0["name"] as? String == "palette.open" })
    XCTAssertLessThan(ready.offset, openIndex)
    let inputIndex = try XCTUnwrap(publications.first {
      let attributes = $0.element["attributes"] as? [String: Any]
      return attributes?["search.phase"] as? String == "ready"
        && attributes?["search.trigger"] as? String == "input"
    }?.offset)
    let enriched = publications.filter {
      let attributes = $0.element["attributes"] as? [String: Any]
      return ["git", "files"].contains(attributes?["search.phase"] as? String ?? "")
        && attributes?["search.result"] as? String == "published"
        && $0.offset > openIndex && $0.offset < inputIndex
    }
    XCTAssertEqual(Set(enriched.compactMap {
      ($0.element["attributes"] as? [String: Any])?["search.phase"] as? String
    }), ["git", "files"])
    for publication in enriched { XCTAssertGreaterThan(publication.offset, openIndex) }
    for publication in publications {
      let data = try JSONSerialization.data(withJSONObject: publication.element)
      let serialized = String(decoding: data, as: UTF8.self)
      XCTAssertFalse(serialized.contains("\"copy\""))
      XCTAssertFalse(serialized.contains("diagnostics.copy_action_context"))
      XCTAssertFalse(serialized.contains("Copy Action Context"))
    }
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.dispatch_selected")
    _ = try Self.parseTraceObject(from: lines.lines, named: "storage.command_usage.record_use")
  }

  func testActivityEventAppendRecordsStorageTraceSpan() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let lines = TraceTestLineSink()
    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "No pane",
      diagnosticCode: "missing_pane",
      context: ActionContextSnapshot()
    )

    let appendError = ActivityLaunchRecorder.append(
      draft,
      store: store,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    XCTAssertNil(appendError)
    _ = try Self.parseTraceObject(from: lines.lines, named: "storage.activity_event.append")
  }

  func testTerminalContextTraceRecordsSelectedAndSkippedProvidersWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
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

    let record = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.resolve")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    let events = try Self.traceEvents(in: record)
    let resolved = try XCTUnwrap(events.first(named: "terminal.context.resolved"))
    let selected = try XCTUnwrap(events.first(named: "terminal.context.provider_selected"))
    let skipped = try XCTUnwrap(
      events.first(named: "terminal.context.provider_skipped", providerKind: "tmux"))

    XCTAssertEqual(record["category"] as? String, "diagnostics")
    XCTAssertEqual(
      attributes["workspace.id"] as? String, WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.id"] as? String, paneID.rawValue)
    XCTAssertEqual(attributes["pane.kind"] as? String, PaneKind.terminal.rawValue)
    XCTAssertEqual(resolved.attributes["cwd.source"] as? String, "nvim_plugin")
    XCTAssertEqual(resolved.attributes["cwd.local.resolved"] as? Bool, true)
    XCTAssertEqual(resolved.attributes["cwd.remote.resolved"] as? Bool, false)
    XCTAssertEqual(selected.attributes["provider.kind"] as? String, "nvim")
    XCTAssertEqual(selected.attributes["provider.status"] as? String, "available")
    XCTAssertEqual(selected.attributes["provider.capability.0"] as? String, "report_local_cwd")
    XCTAssertEqual(skipped.attributes["provider.status"] as? String, "available")
    XCTAssertEqual(skipped.attributes["diagnostic.code"] as? String, "provider_not_selected")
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

    let record = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.resolve")
    let events = try Self.traceEvents(in: record)
    let stale = try XCTUnwrap(
      events.first(named: "terminal.context.provider_stale", providerKind: "tmux"))

    XCTAssertEqual(stale.attributes["diagnostic.code"] as? String, "stale_context")
    XCTAssertEqual(stale.attributes["provider.capability.0"] as? String, "report_active_pane")
    XCTAssertNil(events.first(named: "terminal.context.provider_invalid", providerKind: "nvim"))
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

    let record = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.resolve")
    let events = try Self.traceEvents(in: record)
    let stale = try XCTUnwrap(events.first(named: "terminal.context.nvim.stale"))

    XCTAssertEqual(stale.attributes["provider.kind"] as? String, "nvim")
    XCTAssertEqual(stale.attributes["provider.status"] as? String, "stale")
    XCTAssertEqual(stale.attributes["diagnostic.code"] as? String, "stale_context")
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

  private static func traceEvents(in record: [String: Any]) throws -> [TraceEventObject] {
    let events = try XCTUnwrap(record["events"] as? [[String: Any]])
    return events.map { event in
      TraceEventObject(
        name: event["name"] as? String,
        attributes: event["attributes"] as? [String: Any] ?? [:]
      )
    }
  }
}

private enum RuntimeLaunchTraceParseError: Error {
  case missingTraceLine(name: String)
}

private enum TraceStubFailure: Error {
  case generic
}

private struct TraceEventObject {
  let name: String?
  let attributes: [String: Any]
}

extension Array where Element == TraceEventObject {
  fileprivate func first(named name: String, providerKind: String? = nil) -> TraceEventObject? {
    first {
      $0.name == name
        && (providerKind == nil || $0.attributes["provider.kind"] as? String == providerKind)
    }
  }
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

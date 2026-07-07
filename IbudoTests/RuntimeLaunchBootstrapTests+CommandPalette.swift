import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testOpenCommandPaletteActionOpensController() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
    )
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-1")
  }

  func testOpenCommandPaletteActionDoesNotCloseAlreadyOpenPalette() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )

    runtime.commandPaletteController.open(
      context: ActionContextSnapshot(focusedWindowID: "window-1"))
    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-2")
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
    )
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-2")
  }

  func testOpenCommandPaletteActionCanDispatchOffMainActor() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )
    let dispatcher = runtime.commandRoutingRuntime.dispatcher

    let result = await Task.detached {
      dispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: ActionContextSnapshot(focusedWindowID: "window-1")
      )
    }.value

    for _ in 0..<5 {
      await Task.yield()
    }

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
    )
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-1")
  }

  func testClosingCommandPaletteRestoresFocusedTerminalPane() throws {
    let database = try Self.migratedDatabase()
    let adapter = RecordingPaletteFocusTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: context
    )
    runtime.commandPaletteController.close()

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
  }

  func testCommandPaletteFocusDiagnosticsUseRuntimeTraceRecorder() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let adapter = RecordingPaletteFocusTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)

    _ = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: context
    )
    runtime.commandPaletteController.close()

    let capture = try Self.parseTraceObject(from: lines.lines, named: "focus.transition.capture")
    let captureAttributes = try XCTUnwrap(capture["attributes"] as? [String: Any])
    XCTAssertEqual(captureAttributes["focus.reason"] as? String, "command_palette_opened")
    XCTAssertEqual(captureAttributes["focus.owner.captured"] as? String, "terminal")

    let restore = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_requested"
    )
    let restoreAttributes = try XCTUnwrap(restore["attributes"] as? [String: Any])
    XCTAssertEqual(restoreAttributes["focus.reason"] as? String, "command_palette_closed")
    XCTAssertEqual(restoreAttributes["focus.owner.current"] as? String, "command_palette")

    let applied = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_applied"
    )
    let appliedAttributes = try XCTUnwrap(applied["attributes"] as? [String: Any])
    XCTAssertEqual(appliedAttributes["focus.reason"] as? String, "command_palette_closed")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertFalse(lines.lines.contains { $0.contains("focus_palette_restore_direct_terminal") })
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
  }

  func testReloadTerminalConfigActionIsAvailableFromRuntimePalette() throws {
    let runtime = try Self.runtime()

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("reload terminal config")

    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.primaryAction.actionID,
      "terminal.reload_config"
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "terminal.reload_config"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config")))
  }

  func testCommandPaletteIncludesOpenLocalFilePreview() throws {
    let runtime = try Self.runtime()

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("open local file preview")

    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.primaryAction.actionID,
      "file_preview.choose_local_file"
    )
  }

  func testPaletteRootSearchUsesComposerSurfaceWithoutDroppingTerminalTarget() throws {
    let terminalPane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .terminal,
      title: "Terminal 1"
    )
    let capturedContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab 1"),
      selectedPane: terminalPane,
      deliveryTargetPane: terminalPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: terminalPane.id)
    )

    let activeContexts = CommandPaletteSurfaceContextDeriver.activeContexts(
      capturedOwner: FocusTransitionOwner.composer,
      context: capturedContext
    )

    XCTAssertEqual(capturedContext.commandDeliveryTargetPane?.id, terminalPane.id)
    XCTAssertEqual(capturedContext.lastTerminalLikePane?.id, terminalPane.id)
    XCTAssertTrue(activeContexts.contains(ActionContext.composer))
    XCTAssertFalse(activeContexts.contains(ActionContext.terminalPane))

    let source = try ActionRootSearchSource(
      registry: ActionRegistry(descriptors: [
        Self.paletteRootSearchDescriptor(
          id: "composer.expand",
          title: "Expand Composer",
          category: .composer,
          context: .composer
        ),
        Self.paletteRootSearchDescriptor(
          id: "pane.close",
          title: "Close Pane",
          category: .pane,
          context: .terminalPane
        ),
      ]),
      shortcutLabels: [:]
    )
    let rootSearchContext = RootSearchContext(
      capturedActionContext: capturedContext,
      activeContexts: activeContexts,
      paletteOpen: true
    )
    let result = RootSearchEngine().search(
      "",
      rows: source.rows(context: rootSearchContext),
      usage: [:],
      context: rootSearchContext,
      limit: 10
    )

    let currentSurfaceRows =
      result.sections.first { $0.title == "Current Surface" }?.rows ?? []
    XCTAssertEqual(currentSurfaceRows.map { $0.actionID?.rawValue }, ["composer.expand"])
    XCTAssertFalse(
      result.sections.flatMap { $0.rows }.contains { $0.actionID?.rawValue == "pane.close" }
    )
  }

  func testPaletteDispatchUnavailableActionRecordsActivityEvent() throws {
    let database = try Self.migratedDatabase()
    let shellActions = ShellActionHandlers(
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
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      shellActions: shellActions
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.primaryAction.actionID,
      "diagnostics.copy_action_context"
    )
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
    XCTAssertEqual(events[0].draft.diagnosticCode, "missing_action_context_copy")
  }

  func testPaletteSearchDoesNotBlockOnUsageScoreLoad() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        Thread.sleep(forTimeInterval: 0.4)
        return [:]
      }
    )

    let start = Date()

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy")

    XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
  }

  func testCommandPaletteRowsUseLeaderOnlySymbolicShortcutLabel() throws {
    let database = try Self.migratedDatabase()
    let configuration = Self.configuration(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["c"]),
            value: .action("diagnostics.copy_action_context", payload: [:])
          ))
      ])
    )
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy action context")

    XCTAssertEqual(runtime.commandPaletteController.flatRows.first?.shortcutLabel, "<leader> c")
  }

  func testPaletteRefreshesWhenPersistedUsageScoresLoad() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        Thread.sleep(forTimeInterval: 0.05)
        return ["diagnostics.copy_action_context": 80]
      }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())

    XCTAssertNotEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")

    for _ in 0..<20 where runtime.commandPaletteController.results.sections.first?.title != "Recent"
    {
      try await Task.sleep(nanoseconds: 20_000_000)
    }

    XCTAssertEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")
    XCTAssertEqual(
      runtime.commandPaletteController.results.sections.first?.rows.first?.actionID,
      "diagnostics.copy_action_context"
    )
  }

  func testInitialUsageScoreLoadCannotOverwriteRecordedUse() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let firstLoadCanFinish = DispatchSemaphore(value: 0)
    let loadCounter = UsageScoreLoadCounter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        if loadCounter.next() == 1 {
          _ = firstLoadCanFinish.wait(timeout: .now() + 2)
          return [:]
        }

        return ["diagnostics.copy_action_context": 80]
      }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy")
    runtime.commandPaletteController.runSelected()

    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(loadCounter.current, 1)
    firstLoadCanFinish.signal()
    try await Task.sleep(nanoseconds: 50_000_000)

    runtime.commandPaletteController.open(context: ActionContextSnapshot())

    XCTAssertEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")
    XCTAssertEqual(
      runtime.commandPaletteController.results.sections.first?.rows.first?.actionID,
      "diagnostics.copy_action_context"
    )
  }

  func testPaletteDispatchUnavailableActionCarriesTraceContextToActivityEvent() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let activityEventStore = ActivityEventStore(database: database)
    let shellActions = ShellActionHandlers(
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
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      shellActions: shellActions
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })?
        .draft
    else {
      return XCTFail("Expected unavailable command dispatch activity event to be recorded")
    }

    XCTAssertEqual(event.actionID, "diagnostics.copy_action_context")
    let eventTraceID = try XCTUnwrap(event.traceID)
    let eventSpanID = try XCTUnwrap(event.spanID)

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let traceID = try XCTUnwrap(dispatchRecord["traceId"] as? String)
    let spanID = try XCTUnwrap(dispatchRecord["spanId"] as? String)

    XCTAssertEqual(eventTraceID, traceID)
    XCTAssertEqual(eventSpanID, spanID)

    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["action.id"] as? String, "diagnostics.copy_action_context")
    XCTAssertEqual(attributes["action.source"] as? String, "command_palette")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_action_context_copy")
  }

  private static func paletteRootSearchDescriptor(
    id: ActionID,
    title: String,
    category: ActionCategory,
    context: ActionContext
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      category: category,
      context: context,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
  }

  private static func configuration(keymap: IbudoKeymap) -> ConfigurationBootstrapResult {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    return ConfigurationBootstrapResult(
      config: .defaults,
      keymap: keymap,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .defaulted,
      diagnostics: []
    )
  }
}

@MainActor
private final class RecordingPaletteFocusTerminalAdapter: TerminalRuntimeAdapter {
  private(set) var focusedPaneContentIDs: [PaneContentID] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }
}

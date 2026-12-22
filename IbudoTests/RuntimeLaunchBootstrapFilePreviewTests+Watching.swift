import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapFilePreviewTests {
  func testPreviewWatcherStartsAfterVisiblePreviewRefreshAndStopsWhenAnotherContentIsSelectedInItsSlot()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("watch-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let order = PreviewRuntimeFileWatchOrderRecorder()
    let loader = OrderedFilePreviewLoader(order: order)
    let watcher = PreviewRuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localFilePreviewLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      )
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    let opened1 = try await runtime.dispatchPreviewOpen(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(opened1, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string(previewPane.id.rawValue),
          ]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )

    await runtime.reconcileFileWatchSubscriptions()

    let started = await watcher.waitForStartedCount(1)
    let context = try XCTUnwrap(previewPane.filePreviewContext)
    XCTAssertEqual(
      started.last,
      try LocalFileWatchScope.previewPane(
        workspaceID: WorkspaceStore.defaultWorkspaceID,
        workspaceTabID: "tab-1",
        paneID: previewPane.id,
        context: context,
        recoveryRootPath: directory.path
      ))
    let orderedEvents = await order.events()
    XCTAssertEqual(
      Array(orderedEvents.suffix(2)),
      ["preview:\(previewPane.id.rawValue)", "watch:preview:\(previewPane.id.rawValue)"]
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
    await runtime.reconcileFileWatchSubscriptions()

    let stopped = await watcher.waitForStoppedCount(1)
    XCTAssertEqual(stopped.count, 1)
  }

  func testVisiblePreviewKeepsItsWatcherWhenFocusMovesAndLosesItWhenMaximizeHidesIt() async throws {
    let fixture = try await PreviewBesideTerminalFixture.make()
    defer { fixture.cleanUp() }
    let runtime = fixture.runtime
    let watcher = fixture.watcher
    let started = await watcher.startedScopes()
    XCTAssertEqual(started.count, 1)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(fixture.terminalPaneID.rawValue)]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
    await runtime.reconcileFileWatchSubscriptions()
    let stoppedAfterFocus = await watcher.stoppedScopes()
    let startedAfterFocus = await watcher.startedScopes()
    XCTAssertEqual(stoppedAfterFocus, [], "A preview beside the focused terminal stays watched.")
    XCTAssertEqual(startedAfterFocus, started)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.toggle_maximize",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(fixture.terminalPaneID.rawValue)]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    // A direct dispatch does not run the app's post-dispatch reconcile hook (see below).
    runtime.scheduleFilePreviewRuntimeReconcile()
    let stoppedByMaximize = await watcher.waitForStoppedCount(1)
    XCTAssertEqual(stoppedByMaximize, started)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.toggle_maximize",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(fixture.terminalPaneID.rawValue)]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    // The app's post-dispatch hook schedules this for every action in RuntimePersistenceReconciliationPolicy;
    // a direct dispatch does not run the hook.
    XCTAssertTrue(RuntimePersistenceReconciliationPolicy.contains("pane.toggle_maximize"))
    runtime.scheduleFilePreviewRuntimeReconcile()
    let restarted = await watcher.waitForStartedCount(2)
    XCTAssertEqual(restarted.count, 2, "Un-maximizing shows the preview again, so it is watched again.")
  }

  func testClosingTheVisiblePreviewWhileAnotherPaneHasFocusStopsItsWatcher() async throws {
    let fixture = try await PreviewBesideTerminalFixture.make()
    defer { fixture.cleanUp() }
    let runtime = fixture.runtime
    let started = await fixture.watcher.startedScopes()
    XCTAssertEqual(started.count, 1)

    // The session stream applies a close like this and then schedules the reconcile (`didChangePanes`).
    runtime.workspaceTabStore.closePaneContent(fixture.previewPane.id, in: "tab-1")
    runtime.scheduleFilePreviewRuntimeReconcile()

    let stopped = await fixture.watcher.waitForStoppedCount(1)
    XCTAssertEqual(stopped, started)
  }

  func testPreviewOnlyReconcileDrainsQueuedFocusChangeBeforeStartingWatcher() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("watch-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let loader = HoldingFilePreviewLoader()
    let order = PreviewRuntimeFileWatchOrderRecorder()
    let watcher = PreviewRuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localFilePreviewLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      )
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    let opened2 = try await runtime.dispatchPreviewOpen(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(opened2, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    var startedScopes = await watcher.waitForStartedCount(1)
    if startedScopes.isEmpty {
      await runtime.reconcileFilePreviewRuntimes()
      await runtime.reconcileFileWatchSubscriptions()
      startedScopes = await watcher.waitForStartedCount(1)
    }
    XCTAssertEqual(startedScopes.count, 1)
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let previewPaneID = previewPane.id
    guard
      case .succeeded = runtime.focusPaneKeyboardOwner(
        "pane-1",
        tabID: "tab-1",
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        reason: .paneFocusAction
      )
    else {
      return XCTFail("Expected terminal pane focus to succeed")
    }
    await runtime.reconcileFileWatchSubscriptions()
    let stoppedScopes = await watcher.waitForStoppedCount(1)
    XCTAssertEqual(stoppedScopes.count, 1)
    let startedBeforeHeldRefresh = (await watcher.startedScopes()).count

    guard
      case .succeeded = runtime.focusPaneKeyboardOwner(
        previewPaneID,
        tabID: "tab-1",
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        reason: .paneFocusAction
      )
    else {
      return XCTFail("Expected preview pane focus to succeed")
    }
    runtime.focusTransitionCoordinator.realizePendingPaneFocus(
      previewPaneID,
      windowID: "window-1"
    )
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      previewPaneID
    )

    await loader.holdNextLoad()
    let reconcileTask = Task { @MainActor in
      await runtime.reconcilePreviewFileWatchSubscription()
    }
    let didStartHeldRefresh = await loader.waitForPendingRequest()
    XCTAssertTrue(didStartHeldRefresh)
    guard didStartHeldRefresh else {
      await reconcileTask.value
      return
    }
    startedScopes = await watcher.startedScopes()
    XCTAssertEqual(startedScopes.count, startedBeforeHeldRefresh)

    guard
      case .succeeded = runtime.focusPaneKeyboardOwner(
        "pane-1",
        tabID: "tab-1",
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        reason: .paneFocusAction
      )
    else {
      return XCTFail("Expected terminal pane focus to succeed")
    }
    await runtime.reconcileFileWatchSubscriptions()
    await loader.releaseHeldRequest()
    await reconcileTask.value
    await runtime.drainFileWatchRefreshCoordinator()

    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-1"
    )
    startedScopes = await watcher.startedScopes()
    XCTAssertEqual(startedScopes.count, startedBeforeHeldRefresh)
  }

  func testSelectingAnotherContentInThePreviewSlotStopsWatcherWithoutManualReconcile() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("watch-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let order = PreviewRuntimeFileWatchOrderRecorder()
    let loader = OrderedFilePreviewLoader(order: order)
    let watcher = PreviewRuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localFilePreviewLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      )
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    let opened3 = try await runtime.dispatchPreviewOpen(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(opened3, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    _ = await watcher.waitForStartedCount(1)

    guard
      case .succeeded = runtime.focusPaneKeyboardOwner(
        "pane-1",
        tabID: "tab-1",
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        reason: .paneFocusAction
      )
    else {
      return XCTFail("Expected terminal pane focus to succeed")
    }

    let stopped = await watcher.waitForStoppedCount(1)
    XCTAssertEqual(stopped.count, 1)
  }

  func testSelectingThePreviewInItsSlotStartsWatcherWithoutManualReconcile() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("watch-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let order = PreviewRuntimeFileWatchOrderRecorder()
    let loader = OrderedFilePreviewLoader(order: order)
    let watcher = PreviewRuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localFilePreviewLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      )
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    let opened4 = try await runtime.dispatchPreviewOpen(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(opened4, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    let previewPane = try await waitForPreviewPane(in: runtime)
    _ = await watcher.waitForStartedCount(1)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
    _ = await watcher.waitForStoppedCount(1)

    guard
      case .succeeded = runtime.focusPaneKeyboardOwner(
        previewPane.id,
        tabID: "tab-1",
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        reason: .paneFocusAction
      )
    else {
      return XCTFail("Expected preview pane focus to succeed")
    }

    let restarted = await watcher.waitForStartedCount(2)
    guard case .previewPane(let restartedScope)? = restarted.last else {
      return XCTFail("Expected preview watcher to start")
    }
    XCTAssertEqual(restartedScope.paneID, previewPane.id)
  }

  func testFocusInSlotDispatchStartsPreviewWatcherThroughDispatchReconcile() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("watch-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let order = PreviewRuntimeFileWatchOrderRecorder()
    let loader = OrderedFilePreviewLoader(order: order)
    let watcher = PreviewRuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localFilePreviewLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      )
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    let opened5 = try await runtime.dispatchPreviewOpen(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(opened5, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus_in_slot",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string("pane-1"),
            "index": .number(2),
          ]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus_in_slot"))
    )

    let started = await watcher.waitForStartedCount(1)
    guard case .previewPane(let startedScope)? = started.last else {
      return XCTFail("Expected preview watcher to start")
    }
    XCTAssertEqual(startedScope.paneID, previewPane.id)

    XCTAssertNotNil(surface.controller.focusedPaneId)
  }

  func testOpenExistingPreviewStartsWatcherThroughDispatchReconcile() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("watch-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let order = PreviewRuntimeFileWatchOrderRecorder()
    let loader = OrderedFilePreviewLoader(order: order)
    let watcher = PreviewRuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localFilePreviewLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      )
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    let opened6 = try await runtime.dispatchPreviewOpen(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(opened6, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    await runtime.reconcileFileWatchSubscriptions()
    _ = await watcher.waitForStartedCount(1)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
    await runtime.reconcileFileWatchSubscriptions()
    _ = await watcher.waitForStoppedCount(1)
    let startedBeforeReopen = await watcher.waitForStartedCount(0).count

    let opened7 = try await runtime.dispatchPreviewOpen(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(opened7, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))

    let restarted = await watcher.waitForStartedCount(startedBeforeReopen + 1)
    guard case .previewPane(let restartedScope)? = restarted.last else {
      return XCTFail("Expected preview watcher to restart")
    }
    XCTAssertEqual(restartedScope.paneID, previewPane.id)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }
        .count,
      1
    )
  }

}

/// A runtime whose file preview sits in its own slot beside the terminal, so both are visible.
@MainActor
private struct PreviewBesideTerminalFixture {
  let runtime: IbudoRuntime
  let watcher: PreviewRuntimeFileWatchStarter
  let previewPane: PaneContentRecord
  /// The terminal beside the preview, in a slot of its own.
  let terminalPaneID: PaneContentID
  let directory: URL
  let projection: WorkspaceTabActionContextProjection

  static func make() async throws -> PreviewBesideTerminalFixture {
    let directory = try runtimeTemporaryDirectory()
    let fileURL = directory.appendingPathComponent("watch-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let order = PreviewRuntimeFileWatchOrderRecorder()
    let loader = OrderedFilePreviewLoader(order: order)
    let watcher = PreviewRuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localFilePreviewLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      )
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    let opened = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(opened, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    let previewPane = try await waitForPreviewPane(in: runtime)
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let terminalPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.splitTestPane(from: previewPane.id, surface: surface))
    await runtime.reconcileFilePreviewRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    XCTAssertTrue(tab.isPaneVisible(terminalPaneID) && tab.isPaneVisible(previewPane.id))
    _ = await watcher.waitForStartedCount(1)
    return PreviewBesideTerminalFixture(
      runtime: runtime, watcher: watcher, previewPane: previewPane, terminalPaneID: terminalPaneID,
      directory: directory, projection: projection)
  }

  func cleanUp() {
    try? FileManager.default.removeItem(at: directory)
  }
}

@MainActor
private func waitForPreviewPane(in runtime: IbudoRuntime) async throws -> PaneContentRecord {
  for _ in 0..<50 {
    if let pane = runtime.workspaceTabStore.selectedTab?.paneContents.first(where: {
      $0.kind == .filePreview
    }) {
      return pane
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return try XCTUnwrap(
    runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
  )
}

private actor OrderedFilePreviewLoader {
  private let order: PreviewRuntimeFileWatchOrderRecorder

  init(order: PreviewRuntimeFileWatchOrderRecorder) {
    self.order = order
  }

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    await order.record("preview:\(request.identity.paneID.rawValue)")
    return FilePreviewRuntimeLoadResult(
      request: request,
      resolution: .text(.complete),
      metadata: FilePreviewPersistedMetadata(
        displayName: (request.identity.location.path as NSString).lastPathComponent,
        detectedType: .text
      ),
      content: .text(LocalFilePreviewTextContent(text: "Preview", totalByteCount: 7))
    )
  }
}

private actor HoldingFilePreviewLoader {
  private var shouldHoldNextLoad = false
  private var pendingContinuation: CheckedContinuation<FilePreviewRuntimeLoadResult, Never>?
  private var pendingRequest: FilePreviewRuntimeLoadRequest?

  func holdNextLoad() {
    shouldHoldNextLoad = true
  }

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    if shouldHoldNextLoad {
      shouldHoldNextLoad = false
      return await withCheckedContinuation { continuation in
        pendingRequest = request
        pendingContinuation = continuation
      }
    }

    return result(for: request)
  }

  func waitForPendingRequest() async -> Bool {
    for _ in 0..<50 {
      if pendingRequest != nil {
        return true
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
  }

  func releaseHeldRequest() {
    guard let request = pendingRequest, let continuation = pendingContinuation else {
      return
    }
    pendingRequest = nil
    pendingContinuation = nil
    continuation.resume(returning: result(for: request))
  }

  private func result(for request: FilePreviewRuntimeLoadRequest) -> FilePreviewRuntimeLoadResult {
    FilePreviewRuntimeLoadResult(
      request: request,
      resolution: .text(.complete),
      metadata: FilePreviewPersistedMetadata(
        displayName: (request.identity.location.path as NSString).lastPathComponent,
        detectedType: .text
      ),
      content: .text(LocalFilePreviewTextContent(text: "Preview", totalByteCount: 7))
    )
  }
}

private actor PreviewRuntimeFileWatchOrderRecorder {
  private var recordedEvents: [String] = []

  func record(_ event: String) {
    recordedEvents.append(event)
  }

  func events() -> [String] {
    recordedEvents
  }
}

private actor PreviewRuntimeFileWatchStarter {
  private let order: PreviewRuntimeFileWatchOrderRecorder
  private var started: [LocalFileWatchScope] = []
  private var stopped: [LocalFileWatchScope] = []

  init(order: PreviewRuntimeFileWatchOrderRecorder) {
    self.order = order
  }

  func start(_ scope: LocalFileWatchScope) async -> any LocalFileWatchSubscription {
    await order.record("watch:\(scope.previewRuntimeTestDescription)")
    started.append(scope)
    return PreviewRuntimeRecordingLocalFileWatchSubscription(scope: scope) { [weak self] scope in
      Task {
        await self?.stop(scope)
      }
    }
  }

  func startedScopes() -> [LocalFileWatchScope] {
    started
  }

  func waitForStartedCount(_ count: Int) async -> [LocalFileWatchScope] {
    for _ in 0..<50 {
      if started.count >= count {
        return started
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return started
  }

  func waitForStoppedCount(_ count: Int) async -> [LocalFileWatchScope] {
    for _ in 0..<50 {
      if stopped.count >= count {
        return stopped
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return stopped
  }

  func stoppedScopes() -> [LocalFileWatchScope] {
    stopped
  }

  private func stop(_ scope: LocalFileWatchScope) {
    stopped.append(scope)
  }
}

private final class PreviewRuntimeRecordingLocalFileWatchSubscription: LocalFileWatchSubscription,
  @unchecked Sendable
{
  let items: AsyncStream<LocalFileWatchItem>
  private let scope: LocalFileWatchScope
  private let stopHandler: @Sendable (LocalFileWatchScope) -> Void

  init(
    scope: LocalFileWatchScope,
    stopHandler: @escaping @Sendable (LocalFileWatchScope) -> Void
  ) {
    self.scope = scope
    self.stopHandler = stopHandler
    self.items = AsyncStream { _ in }
  }

  func stop() {
    stopHandler(scope)
  }
}

extension LocalFileWatchScope {
  fileprivate var previewRuntimeTestDescription: String {
    switch self {
    case .treeRoot(let scope):
      return "tree:\(scope.rootPath)"
    case .previewPane(let scope):
      return "preview:\(scope.paneID.rawValue)"
    }
  }
}

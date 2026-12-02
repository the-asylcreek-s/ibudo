import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

@MainActor
final class WorkspaceTabWindowActionBridgeTests: XCTestCase {
  func testNativeWindowCoordinatorDispatchesSelectForRegisteredWindow() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)
    let window = Self.window()
    var requests: [ActionRequest] = []

    coordinator.register(window, tabID: "tab-1")
    let result = coordinator.dispatchSelectionIfNeeded(
      for: window,
      currentSelectedTabID: "tab-2"
    ) { request in
      requests.append(request)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select")))
    XCTAssertEqual(
      requests,
      [
        ActionRequest(
          id: "workspace_tab.select",
          payload: ["workspace_tab_id": .string("tab-1")]
        )
      ]
    )
    XCTAssertEqual(
      recorder.events,
      [
        .info("native_tab_window_registered"),
        .info("native_tab_selection_observed"),
        .info("native_tab_selection_dispatched"),
      ])
  }

  func testNativeWindowCoordinatorSkipsSelectionWhenWindowIsAlreadyCurrent() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)
    let window = Self.window()

    coordinator.register(window, tabID: "tab-1")
    let result = coordinator.dispatchSelectionIfNeeded(
      for: window,
      currentSelectedTabID: "tab-1"
    ) { _ in
      XCTFail("Already-current native tab should not dispatch selection")
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    }

    XCTAssertNil(result)
    XCTAssertEqual(
      recorder.events,
      [
        .info("native_tab_window_registered"),
        .info("native_tab_selection_observed"),
        .info("native_tab_selection_already_current"),
      ])
  }

  func testNativeWindowCoordinatorRecordsMissingMapping() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)

    let result = coordinator.dispatchSelectionIfNeeded(
      for: Self.window(),
      currentSelectedTabID: "tab-1"
    ) { _ in
      XCTFail("Unmapped native tab should not dispatch selection")
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    }

    XCTAssertNil(result)
    XCTAssertEqual(recorder.events, [.warning("native_tab_selection_missing_mapping")])
  }

  func testNativeWindowCoordinatorRecordsMissingWindowForProgrammaticSelection() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)

    coordinator.selectNativeWindow(for: "tab-1")

    XCTAssertEqual(recorder.events, [.warning("native_tab_selection_missing_window")])
  }

  func testNativeWindowCoordinatorSyncsSelectionAfterWorkspaceTabNavigation() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)
    let firstWindow = Self.window()
    let secondWindow = Self.window()
    let model = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "One", isSelected: false),
        WorkspaceTabStripItem(id: "tab-2", index: 2, title: "Two", isSelected: true),
      ],
      selectedTabID: "tab-2"
    )

    coordinator.register(firstWindow, tabID: "tab-1")
    coordinator.register(secondWindow, tabID: "tab-2")
    coordinator.syncSelection(
      after: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")),
      model: model
    )

    XCTAssertEqual(
      recorder.events,
      [
        .info("native_tab_window_registered"),
        .info("native_tab_window_registered"),
        .info("native_tab_window_selection_requested"),
      ])
  }

  func testWorkspaceTabStoreMutationObserverRefreshesProjectionOnly() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)
    let secondWindow = Self.window()
    secondWindow.title = "Tab 2"
    coordinator.register(secondWindow, tabID: "tab-2")

    XCTAssertEqual(store.renameTab("tab-2", title: "API"), .renamed("tab-2"))
    let observer = makeWorkspaceTabStoreMutationObserver(
      projectionProvider: { projection }
    )
    observer(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(
          id: "workspace_tab.rename",
          payload: ["workspace_tab_id": .string("tab-2"), "title": .string("API")]
        ),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.rename"))
      )
    )

    XCTAssertEqual(projection.model.tabs.last?.title, "API")
    XCTAssertEqual(secondWindow.title, "Tab 2")
  }

  func testNativeWindowCoordinatorSkipsProgrammaticSelectionWhenWindowAlreadySelected() {
    let recorder = InMemoryLifecycleRecorder()
    let selectedWindow = Self.window()
    let coordinator = WorkspaceTabNativeWindowCoordinator(
      recorder: recorder,
      isWindowSelected: { $0 === selectedWindow }
    )
    let firstWindow = Self.window()
    let model = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "One", isSelected: false),
        WorkspaceTabStripItem(id: "tab-2", index: 2, title: "Two", isSelected: true),
      ],
      selectedTabID: "tab-2"
    )

    coordinator.register(firstWindow, tabID: "tab-1")
    coordinator.register(selectedWindow, tabID: "tab-2")
    coordinator.syncSelection(
      after: ActionRequest(id: "workspace_tab.select"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select")),
      model: model
    )

    XCTAssertEqual(
      recorder.events,
      [
        .info("native_tab_window_registered"),
        .info("native_tab_window_registered"),
        .info("native_tab_window_selection_already_current"),
      ])
  }

  func testNativeWindowCoordinatorSuppressesProgrammaticSelectionObservation() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)
    let window = Self.window()

    coordinator.register(window, tabID: "tab-1")
    coordinator.selectNativeWindow(for: "tab-1")
    let result = coordinator.dispatchSelectionIfNeeded(
      for: window,
      currentSelectedTabID: "tab-2"
    ) { _ in
      XCTFail("Programmatic native selection should not re-dispatch selection")
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    }

    XCTAssertNil(result)
    XCTAssertEqual(
      recorder.events,
      [
        .info("native_tab_window_registered"),
        .info("native_tab_window_selection_requested"),
        .info("native_tab_selection_observed"),
        .info("native_tab_selection_programmatic"),
      ])
  }

  func testNativeWindowCoordinatorUnregistersWindowAndRemovesSelectionObservers() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)
    let window = Self.window()
    var observedSelections = 0

    coordinator.register(window, tabID: "tab-1")
    coordinator.onWindowSelectionObserved = { _ in observedSelections += 1 }
    coordinator.unregister(window)
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    let result = coordinator.dispatchSelectionIfNeeded(
      for: window,
      currentSelectedTabID: "tab-2"
    ) { _ in
      XCTFail("Unregistered native tab should not dispatch selection")
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    }

    XCTAssertNil(result)
    XCTAssertEqual(observedSelections, 0)
    XCTAssertEqual(
      recorder.events,
      [
        .info("native_tab_window_registered"),
        .info("native_tab_window_unregistered"),
        .warning("native_tab_selection_missing_mapping"),
      ])
  }

  func testNativeWindowCoordinatorUnregistersWindowWhenItCloses() {
    let recorder = InMemoryLifecycleRecorder()
    let coordinator = WorkspaceTabNativeWindowCoordinator(recorder: recorder)
    let window = Self.window()

    coordinator.register(window, tabID: "tab-1")
    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)

    XCTAssertNil(coordinator.tabID(for: window))
    XCTAssertNil(coordinator.window(for: "tab-1"))
    XCTAssertEqual(
      recorder.events,
      [
        .info("native_tab_window_registered"),
        .info("native_tab_window_unregistered"),
      ])
  }

  func testCreateActionCreatesChildWindowAfterSuccessfulDispatch() {
    let parentWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    var createdChildWindow: NSWindow?
    let bridge = WorkspaceTabWindowActionBridge(
      resolveActiveWindow: { parentWindow },
      createChildWindow: { _ in
        let child = NSWindow(
          contentRect: NSRect(x: 20, y: 20, width: 720, height: 540),
          styleMask: [.titled, .closable, .miniaturizable, .resizable],
          backing: .buffered,
          defer: false
        )
        createdChildWindow = child
        return child
      }
    )

    bridge.createWindowIfNeeded(
      ActionRequest(id: "workspace_tab.create"),
      after: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    )

    XCTAssertNotNil(createdChildWindow)
  }

  func testNativeTabCreateDispatchesWorkspaceTabCreateAction() {
    let bridge = WorkspaceTabWindowActionBridge(
      resolveActiveWindow: { nil },
      createChildWindow: { _ in nil }
    )
    var capturedRequest: ActionRequest?

    let result = bridge.dispatchNativeTabCreate {
      capturedRequest = $0
      return .succeeded(ActionDispatchReceipt(actionID: $0.id))
    }

    XCTAssertEqual(capturedRequest, ActionRequest(id: "workspace_tab.create"))
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
  }

  func testOtherWorkspaceTabActionsDoNotCreateWindow() {
    let parentWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    let bridge = WorkspaceTabWindowActionBridge(
      resolveActiveWindow: { parentWindow },
      createChildWindow: { _ in
        XCTFail("Expected create action path to create child window only")
        return nil
      }
    )

    bridge.createWindowIfNeeded(
      ActionRequest(id: "workspace_tab.close"),
      after: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    )
  }

  func testFailedCreateActionDoesNotCreateWindow() {
    let parentWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    let bridge = WorkspaceTabWindowActionBridge(
      resolveActiveWindow: { parentWindow },
      createChildWindow: { _ in
        XCTFail("Failed create action should not create a child window")
        return nil
      }
    )

    bridge.createWindowIfNeeded(
      ActionRequest(id: "workspace_tab.create"),
      after: .unavailable(ActionUnavailable(reason: "no", diagnosticCode: "nope"))
    )
  }

  func testCreateActionWithoutActiveParentWindowSkipsNativeCreation() {
    var missingActiveWindowCount = 0
    let bridge = WorkspaceTabWindowActionBridge(
      resolveActiveWindow: { nil },
      createChildWindow: { _ in
        XCTFail("Missing parent window should prevent window creation")
        return nil
      },
      onMissingActiveWindow: { missingActiveWindowCount += 1 }
    )

    bridge.createWindowIfNeeded(
      ActionRequest(id: "workspace_tab.create"),
      after: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    )

    XCTAssertEqual(missingActiveWindowCount, 1)
  }

  func testWindowTitleContextUsesResolvedWindowMappingBeforeActiveWindowContext() {
    let resolvedWindow = Self.window()
    let resolvedContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1")
    )
    let activeContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-4", index: 4, title: "Tab 4")
    )

    let context = workspaceTabWindowTitleContext(
      for: resolvedWindow,
      windowActionContext: { window in
        window === resolvedWindow ? resolvedContext : nil
      },
      currentActionContext: { activeContext }
    )

    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertEqual(context.workspaceTab?.title, "Tab 1")
  }

  func testWindowBonsplitSurfaceUsesResolvedWindowMappingBeforeSelectedFallback() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let resolvedWindow = Self.window()

    _ = store.createTab()

    let surface = workspaceTabWindowBonsplitSurface(
      for: resolvedWindow,
      windowTabID: { window in
        window === resolvedWindow ? "tab-1" : nil
      },
      bonsplitSurface: projection.bonsplitSurface(for:),
      selectedBonsplitSurface: projection.selectedBonsplitSurface
    )

    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(surface?.workspaceTabID, "tab-1")
  }

  func testDetachedGitActionDispatchUsesDetachedWorkspaceTabContext() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    var dispatchedContext: ActionContextSnapshot?

    let result = nativeWorkspaceTabDispatchAction(
      ActionRequest(id: "git.refresh"),
      tabID: "tab-1",
      focusedWindowID: "detached-window",
      projection: projection,
      fallbackContext: {
        XCTFail("Projection should provide the detached tab context")
        return ActionContextSnapshot()
      }
    ) { _, context in
      dispatchedContext = context
      return .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.refresh")))
    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(dispatchedContext?.workspaceTab?.id, "tab-1")
    XCTAssertEqual(dispatchedContext?.focusedWindowID, "detached-window")
  }

  func testDetachedGitActionDispatchUsesDetachedRepoContextForRealGitHandlers() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let repoContext = ActionContextSnapshot(
      focusedWindowID: "detached-window",
      workspace: WorkspaceActionContext(id: "workspace-1", index: 1, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "One")
    )
    var detachedContext = repoContext
    detachedContext.repo = RepoActionContext(
      root: "/repo",
      branch: "main",
      hasStagedChanges: true,
      hasUnstagedChanges: true
    )
    let handlers = GitActionHandlers(
      openDiffPane: { _, _, _ in .succeeded },
      refresh: { repo, context in
        XCTAssertEqual(repo.root, "/repo")
        XCTAssertEqual(context.workspaceTab?.id, "tab-1")
        XCTAssertEqual(context.focusedWindowID, "detached-window")
        return .succeeded
      }
    )

    let result = nativeWorkspaceTabDispatchAction(
      ActionRequest(id: "git.refresh"),
      tabID: "tab-1",
      focusedWindowID: "detached-window",
      projection: projection,
      tabRuntimeContext: { detachedContext },
      fallbackContext: {
        XCTFail("Detached Git actions should use the tab runtime context")
        return ActionContextSnapshot()
      }
    ) { request, context in
      handlers.refresh(request, context)
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.refresh")))
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testDetachedGitCommitDraftUsesDetachedRepoContext() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    var detachedContext = ActionContextSnapshot(
      focusedWindowID: "detached-window",
      workspace: WorkspaceActionContext(id: "workspace-1", index: 1, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "One")
    )
    detachedContext.repo = RepoActionContext(root: "/repo")

    let context = nativeWorkspaceTabActionContext(
      tabID: "tab-1",
      focusedWindowID: "detached-window",
      projection: projection,
      tabRuntimeContext: { detachedContext },
      fallbackContext: {
        XCTFail("Detached commit drafts should use the tab runtime context")
        return ActionContextSnapshot()
      }
    )

    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertEqual(context.focusedWindowID, "detached-window")
    XCTAssertEqual(context.repo?.root, "/repo")
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  private static func window() -> NSWindow {
    NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
  }
}

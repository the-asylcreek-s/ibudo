import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

@MainActor
final class GitBranchPickerDeferredPresentationHostedAppTests: XCTestCase {
  func testMainWindowPickerPresentationOpensRenameModal() async throws {
    let previousWindowContext = AppShellRouteContextProvider.actionContextForWindow
    defer {
      AppShellRouteContextProvider.actionContextForWindow = previousWindowContext
    }
    let originWindow = makeWindow()
    let pickerWindow = makeWindow()
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    pickerWindow.orderFront(nil)
    let context = deferredPickerContext(windowID: "main-window")
    AppShellRouteContextProvider.actionContextForWindow = { candidate in
      candidate === originWindow ? context : nil
    }
    XCTAssertEqual(
      AppShellRouteContextProvider.actionContext(for: originWindow)?.focusedWindowID,
      "main-window"
    )
    let presentation = GitBranchPickerDeferredPresentation()
    let coordinator = deferredModalCoordinator()
    let commandPaletteController = deferredCommandPaletteController()
    var dispatchCount = 0

    presentation.schedule(
      request: deferredRenameRequest(),
      session: GitBranchPickerSession(
        identity: deferredPickerIdentity(),
        context: context,
        focusOrigin: GitPanelFocusOrigin(window: originWindow, responder: originResponder)
      ),
      pickerWindow: pickerWindow,
      dispatch: { request, capturedContext, focusOrigin, completion in
        dispatchCount += 1
        registerGitBranchPanelFocusOrigin(
          focusOrigin,
          context: capturedContext,
          request: request
        )
        scheduleGitBranchInputModalPresentation(
          deferredRenamePresentation(context: capturedContext),
          commandPaletteController: commandPaletteController,
          coordinator: coordinator,
          cancelPresentation: {}
        )
        completion(.succeeded(ActionDispatchReceipt(actionID: request.id)))
      },
      close: { pickerWindow.orderOut(nil) }
    )
    presentation.pickerDidDisappear()
    try await waitUntil { coordinator.windowForTesting?.isVisible == true }

    XCTAssertEqual(dispatchCount, 1)
    XCTAssertEqual(coordinator.requestForTesting?.context.focusedWindowID, "main-window")
    coordinator.cancelForTesting()
    try await waitUntil { coordinator.windowForTesting?.sheetParent == nil }
    HostedAppKitFixtureLifetimePool.retain(coordinator)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
    HostedAppKitFixtureLifetimePool.retain(pickerWindow)
    pickerWindow.orderOut(nil)
    originWindow.orderOut(nil)
  }

  func testMainWindowPresentationCancelsWhenOriginIsReplaced() async throws {
    let previousWindowContext = AppShellRouteContextProvider.actionContextForWindow
    defer {
      AppShellRouteContextProvider.actionContextForWindow = previousWindowContext
    }
    let originWindow = makeWindow()
    let pickerWindow = makeWindow()
    let replacementWindow = makeWindow()
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    pickerWindow.orderFront(nil)
    let context = deferredPickerContext(windowID: "main-window")
    AppShellRouteContextProvider.actionContextForWindow = { candidate in
      candidate === originWindow ? context : nil
    }
    let presentation = GitBranchPickerDeferredPresentation()
    var dispatchCount = 0

    presentation.schedule(
      request: deferredRenameRequest(),
      session: GitBranchPickerSession(
        identity: deferredPickerIdentity(),
        context: context,
        focusOrigin: GitPanelFocusOrigin(window: originWindow, responder: originResponder)
      ),
      pickerWindow: pickerWindow,
      dispatch: { _, _, _, _ in dispatchCount += 1 },
      close: {
        AppShellRouteContextProvider.actionContextForWindow = { candidate in
          candidate === replacementWindow ? context : nil
        }
        replacementWindow.makeKeyAndOrderFront(nil)
        pickerWindow.orderOut(nil)
      }
    )
    presentation.pickerDidDisappear()
    await Task.yield()

    XCTAssertTrue(originWindow.isVisible)
    XCTAssertNil(AppShellRouteContextProvider.actionContext(for: originWindow))
    XCTAssertEqual(
      AppShellRouteContextProvider.actionContext(for: replacementWindow)?.focusedWindowID,
      "main-window"
    )
    XCTAssertEqual(dispatchCount, 0)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
    HostedAppKitFixtureLifetimePool.retain(pickerWindow)
    HostedAppKitFixtureLifetimePool.retain(replacementWindow)
    pickerWindow.close()
    originWindow.close()
    replacementWindow.close()
  }

  func testMainWindowPresentationCancelsWhenOriginCloses() async throws {
    let previousWindowContext = AppShellRouteContextProvider.actionContextForWindow
    defer {
      AppShellRouteContextProvider.actionContextForWindow = previousWindowContext
    }
    let originWindow = makeWindow()
    let pickerWindow = makeWindow()
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    pickerWindow.orderFront(nil)
    let context = deferredPickerContext(windowID: "main-window")
    AppShellRouteContextProvider.actionContextForWindow = { candidate in
      candidate === originWindow ? context : nil
    }
    let presentation = GitBranchPickerDeferredPresentation()
    var dispatchCount = 0

    presentation.schedule(
      request: deferredRenameRequest(),
      session: GitBranchPickerSession(
        identity: deferredPickerIdentity(),
        context: context,
        focusOrigin: GitPanelFocusOrigin(window: originWindow, responder: originResponder)
      ),
      pickerWindow: pickerWindow,
      dispatch: { _, _, _, _ in dispatchCount += 1 },
      close: {
        originWindow.close()
        pickerWindow.orderOut(nil)
      }
    )
    presentation.pickerDidDisappear()
    await Task.yield()

    XCTAssertEqual(dispatchCount, 0)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
    HostedAppKitFixtureLifetimePool.retain(pickerWindow)
    pickerWindow.close()
  }

  func testDetachedNumericWindowPresentationDispatches() async throws {
    let originWindow = makeWindow()
    let pickerWindow = makeWindow()
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    pickerWindow.orderFront(nil)
    let context = deferredPickerContext(windowID: String(originWindow.windowNumber))
    let presentation = GitBranchPickerDeferredPresentation()
    var dispatchCount = 0

    presentation.schedule(
      request: deferredRenameRequest(),
      session: GitBranchPickerSession(
        identity: deferredPickerIdentity(),
        context: context,
        focusOrigin: GitPanelFocusOrigin(window: originWindow, responder: originResponder)
      ),
      pickerWindow: pickerWindow,
      dispatch: { _, _, _, _ in dispatchCount += 1 },
      close: { pickerWindow.orderOut(nil) }
    )
    presentation.pickerDidDisappear()
    await Task.yield()

    XCTAssertEqual(dispatchCount, 1)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
    HostedAppKitFixtureLifetimePool.retain(pickerWindow)
    pickerWindow.close()
    originWindow.close()
  }

  /// A closed SwiftUI popover releases its window before `onDisappear` resolves the gate.
  func testPresentationDispatchesWhenClosedPickerWindowIsReleased() async throws {
    let originWindow = makeWindow()
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    let context = deferredPickerContext(windowID: String(originWindow.windowNumber))
    let presentation = GitBranchPickerDeferredPresentation()
    weak var releasedPickerWindow: NSWindow?
    var pickerWindow: NSWindow? = makeWindow()
    releasedPickerWindow = pickerWindow
    pickerWindow?.orderFront(nil)
    var dispatchCount = 0

    presentation.schedule(
      request: deferredRenameRequest(),
      session: GitBranchPickerSession(
        identity: deferredPickerIdentity(),
        context: context,
        focusOrigin: GitPanelFocusOrigin(window: originWindow, responder: originResponder)
      ),
      pickerWindow: pickerWindow,
      dispatch: { _, _, _, _ in dispatchCount += 1 },
      close: {}
    )
    // Let the gate start waiting while the picker window is still visible.
    await Task.yield()
    await Task.yield()
    XCTAssertEqual(dispatchCount, 0)
    autoreleasepool {
      pickerWindow?.orderOut(nil)
      pickerWindow = nil
    }
    XCTAssertNil(releasedPickerWindow)
    presentation.pickerDidDisappear()
    try await waitUntil { dispatchCount == 1 }

    HostedAppKitFixtureLifetimePool.retain(originWindow)
    originWindow.close()
  }

  func testCancellationReleasesCapturedDispatch() async throws {
    let originWindow = makeWindow()
    let pickerWindow = makeWindow()
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    pickerWindow.makeKeyAndOrderFront(nil)
    let context = deferredPickerContext(windowID: String(originWindow.windowNumber))
    let presentation = GitBranchPickerDeferredPresentation()
    weak var releasedProbe: DeferredPickerLifetimeProbe?

    do {
      let probe = DeferredPickerLifetimeProbe()
      releasedProbe = probe
      presentation.schedule(
        request: deferredRenameRequest(),
        session: GitBranchPickerSession(
          identity: deferredPickerIdentity(),
          context: context,
          focusOrigin: GitPanelFocusOrigin(window: originWindow, responder: originResponder)
        ),
        pickerWindow: pickerWindow,
        dispatch: { _, _, _, _ in _ = probe },
        close: { pickerWindow.orderOut(nil) }
      )
      presentation.cancel()
    }
    await Task.yield()

    XCTAssertNil(releasedProbe)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
    HostedAppKitFixtureLifetimePool.retain(pickerWindow)
    pickerWindow.close()
    originWindow.close()
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 360, height: 480),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    return window
  }

  private func waitUntil(
    _ predicate: @escaping @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !predicate(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(predicate())
  }
}

private final class DeferredPickerLifetimeProbe {}

private func deferredPickerContext(windowID: String) -> ActionContextSnapshot {
  ActionContextSnapshot(
    focusedWindowID: windowID,
    workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "Tab"),
    lastTerminalLikePane: TerminalLikeActionContext(
      id: "pane",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 1,
      localCWD: "/repo"
    ),
    repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 7)
  )
}

private func deferredPickerIdentity() -> GitBranchPickerIdentity {
  GitBranchPickerIdentity(
    repositoryID: GitRepositoryID(root: "/repo"),
    workspaceID: "workspace",
    workspaceTabID: "tab",
    sourcePaneContentID: "pane",
    contextGeneration: 7
  )
}

private func deferredRenameRequest() -> ActionRequest {
  ActionRequest(
    id: ActionID(GitBranchActionID.openRenameCurrentBranchModal.rawValue),
    payload: [
      "repository_id": .string("/repo"),
      "current_full_ref_name": .string("refs/heads/main"),
    ]
  )
}

@MainActor
private func deferredModalCoordinator() -> GitBranchInputModalCoordinator {
  GitBranchInputModalCoordinator(
    dispatch: { request, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    },
    restoreFocus: { _ in }
  )
}

@MainActor
private func deferredCommandPaletteController() -> CommandPaletteController {
  CommandPaletteController(
    searchRows: { _ in [] },
    dispatch: { request, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    },
    recordUsage: { _ in }
  )
}

private func deferredRenamePresentation(
  context: ActionContextSnapshot
) -> GitFocusedRepoBranchPresentation {
  GitFocusedRepoBranchPresentation(
    workflow: .rename(
      GitCurrentBranchTarget(
        repositoryID: GitRepositoryID(root: "/repo"),
        fullRefName: "refs/heads/main"
      )
    ),
    capturedContext: context
  )
}

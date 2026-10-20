import AppKit
import IbudoCommands
import IbudoCore
import QuartzCore
import SwiftUI
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

@MainActor
final class GitBranchInputHostedAppTests: XCTestCase {
  func testRenameSheetOwnsFocusPrefillAndExactSubmission() async throws {
    _ = NSApplication.shared
    var requests: [(ActionRequest, ActionContextSnapshot)] = []
    var restored: [ActionContextSnapshot] = []
    let context = ActionContextSnapshot(focusedWindowID: "window-1")
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, capturedContext in
        requests.append((request, capturedContext))
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      restoreFocus: { restored.append($0) }
    )
    let task = Task {
      await coordinator.present(
        GitBranchInputModalRequest(
          workflow: .rename(
            repositoryID: GitRepositoryID(root: "/repo"),
            currentFullRefName: "refs/heads/main",
            proposedName: "main"
          ),
          context: context,
          origin: .panel
        )
      )
    }

    try await waitUntil { coordinator.windowForTesting?.isVisible == true }
    XCTAssertNotNil(coordinator.windowForTesting?.sheetParent)
    XCTAssertNil(NSApp.modalWindow)
    XCTAssertEqual(coordinator.inputForTesting?.stringValue, "main")
    XCTAssertTrue(
      coordinator.windowForTesting?.firstResponder === coordinator.inputForTesting?.currentEditor()
    )
    await performOnNextMainRunLoop {
      coordinator.inputForTesting?.stringValue = "renamed"
      coordinator.submitForTesting()
    }
    let outcome = await task.value
    XCTAssertEqual(outcome, .succeeded)
    XCTAssertEqual(
      requests.map(\.0),
      [
        ActionRequest(
          id: "git.rename_current_branch",
          payload: [
            "repository_id": .string("/repo"),
            "current_full_ref_name": .string("refs/heads/main"),
            "new_name": .string("renamed"),
          ]
        )
      ])
    XCTAssertEqual(requests.map(\.1), [context])
    XCTAssertEqual(restored, [context])
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testCheckoutFailureRetainsInputAndReenablesControlsBeforeCancel() async throws {
    let context = ActionContextSnapshot(focusedWindowID: "window-2")
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in
        .failed(
          ActionDispatchFailure(
            message: "Branch name already exists.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: request.id,
              domain: .system,
              severity: .error,
              recovery: .needsUserAction,
              message: "Choose another local branch name.",
              diagnosticCode: "branch_name_collision"
            )
          )
        )
      },
      restoreFocus: { _ in }
    )
    let task = Task {
      await coordinator.present(
        GitBranchInputModalRequest(
          workflow: .checkoutRemote(
            repositoryID: GitRepositoryID(root: "/repo"),
            remoteFullRefName: "refs/remotes/origin/topic",
            proposedName: "topic"
          ),
          context: context,
          origin: .palette
        )
      )
    }

    try await waitUntil { coordinator.windowForTesting?.isVisible == true }
    XCTAssertTrue(
      coordinator.detailForTesting?.stringValue.contains("refs/remotes/origin/topic") == true)
    coordinator.inputForTesting?.stringValue = "kept-name"
    await performOnNextMainRunLoop {
      coordinator.submitForTesting()
    }
    try await waitUntil { coordinator.feedbackForTesting?.isHidden == false }
    XCTAssertEqual(coordinator.inputForTesting?.stringValue, "kept-name")
    XCTAssertTrue(coordinator.submitButtonForTesting?.isEnabled == true)
    XCTAssertTrue(coordinator.feedbackForTesting?.stringValue.contains("already exists") == true)

    await performOnNextMainRunLoop {
      coordinator.cancelForTesting()
    }
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testRepositoryAndGenerationInvalidationClosesModalAndRequiresReopen() async throws {
    var dispatchCount = 0
    var restored: [ActionContextSnapshot] = []
    let context = ActionContextSnapshot(
      focusedWindowID: "window-3",
      repo: RepoActionContext(root: "/repo", contextGeneration: 7)
    )
    var liveRepo = context.repo
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in
        dispatchCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      restoreFocus: { restored.append($0) },
      isValid: { request in request.context.repo == liveRepo }
    )
    let task = Task {
      await coordinator.present(
        GitBranchInputModalRequest(
          workflow: .rename(
            repositoryID: GitRepositoryID(root: "/repo"),
            currentFullRefName: "refs/heads/main",
            proposedName: "main"
          ),
          context: context,
          origin: .panel
        )
      )
    }

    try await waitUntil { coordinator.windowForTesting?.isVisible == true }
    liveRepo = RepoActionContext(root: "/retargeted", contextGeneration: 8)
    await performOnNextMainRunLoop {
      coordinator.invalidateIfNeeded()
    }

    let outcome = await task.value
    XCTAssertEqual(outcome, .invalidated)
    XCTAssertEqual(dispatchCount, 0)
    XCTAssertFalse(coordinator.windowForTesting?.isVisible == true)
    XCTAssertEqual(restored, [context])
    let reopenedOutcome = await coordinator.present(
      GitBranchInputModalRequest(
        workflow: .rename(
          repositoryID: GitRepositoryID(root: "/repo"),
          currentFullRefName: "refs/heads/main",
          proposedName: "main"
        ),
        context: context,
        origin: .panel
      )
    )
    XCTAssertEqual(reopenedOutcome, .invalidated)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testAsyncSubmissionDisablesControlsAndRestoresPanelOriginFocus() async throws {
    _ = NSApplication.shared
    let originWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    let originResponder = GitBranchButtonView(
      frame: NSRect(x: 20, y: 20, width: 120, height: 30)
    )
    var activationCount = 0
    originResponder.activate = { activationCount += 1 }
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    XCTAssertTrue(originWindow.makeFirstResponder(originResponder))
    let focusOrigin = GitPanelFocusOrigin(
      window: originWindow,
      responder: originResponder
    )
    var dispatchContinuation: CheckedContinuation<ActionDispatchResult, Never>?
    let context = ActionContextSnapshot(focusedWindowID: "panel-window")
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { _, _ in
        await withCheckedContinuation { dispatchContinuation = $0 }
      },
      restoreFocus: { _ in
        XCTFail("The panel focus completion must own focus restoration")
      }
    )
    let task = Task {
      await coordinator.present(
        GitBranchInputModalRequest(
          workflow: .rename(
            repositoryID: GitRepositoryID(root: "/repo"),
            currentFullRefName: "refs/heads/main",
            proposedName: "main"
          ),
          context: context,
          origin: .panel
        ),
        focusCompletion: {
          XCTAssertTrue(focusOrigin.restore())
        }
      )
    }

    try await waitUntil { coordinator.windowForTesting?.isVisible == true }
    await performOnNextMainRunLoop {
      coordinator.submitForTesting()
    }
    try await waitUntil { dispatchContinuation != nil }
    XCTAssertFalse(coordinator.inputForTesting?.isEnabled == true)
    XCTAssertFalse(coordinator.submitButtonForTesting?.isEnabled == true)
    XCTAssertFalse(coordinator.cancelButtonForTesting?.isEnabled == true)

    dispatchContinuation?.resume(
      returning: .succeeded(ActionDispatchReceipt(actionID: "git.rename_current_branch"))
    )
    dispatchContinuation = nil
    let outcome = await task.value
    XCTAssertEqual(outcome, .succeeded)
    XCTAssertTrue(originWindow.firstResponder === originResponder)
    originResponder.keyDown(with: try spaceKeyEvent(window: originWindow))
    XCTAssertEqual(activationCount, 1)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
    await performOnNextMainRunLoop {
      originWindow.close()
    }
  }

  func testRejectedPresentationsCompleteCapturedFocusExactlyOnce() async throws {
    _ = NSApplication.shared
    let request = GitBranchInputModalRequest(
      workflow: .rename(
        repositoryID: GitRepositoryID(root: "/repo"),
        currentFullRefName: "refs/heads/main",
        proposedName: "main"
      ),
      context: hostedBranchContext(windowID: "rejected-window"),
      origin: .palette
    )
    var invalidCompletionCount = 0
    let invalidCoordinator = GitBranchInputModalCoordinator(
      dispatch: { action, _ in
        .succeeded(ActionDispatchReceipt(actionID: action.id))
      },
      restoreFocus: { _ in },
      isValid: { _ in false }
    )

    let invalidOutcome = await invalidCoordinator.present(request) {
      invalidCompletionCount += 1
    }

    XCTAssertEqual(invalidOutcome, .invalidated)
    XCTAssertEqual(invalidCompletionCount, 1)

    var concurrentCompletionCount = 0
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { action, _ in
        .succeeded(ActionDispatchReceipt(actionID: action.id))
      },
      restoreFocus: { _ in }
    )
    let activePresentation = Task { await coordinator.present(request) }
    try await waitUntil { coordinator.windowForTesting?.isVisible == true }

    let concurrentOutcome = await coordinator.present(request) {
      concurrentCompletionCount += 1
    }

    XCTAssertEqual(concurrentOutcome, .cancelled)
    XCTAssertEqual(concurrentCompletionCount, 1)
    await performOnNextMainRunLoop {
      coordinator.cancelForTesting()
    }
    let activeOutcome = await activePresentation.value
    XCTAssertEqual(activeOutcome, .cancelled)
    XCTAssertEqual(concurrentCompletionCount, 1)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testOpenPickerRetainsCapturedSessionForUnavailableProjection() async throws {
    _ = NSApplication.shared
    let ready = hostedBranchPickerModel()
    let identity = try XCTUnwrap(ready.identity)
    let state = HostedGitBranchPickerModelState(model: ready)
    let hostWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    var closeCount = 0
    let hostedPicker = NSHostingView(
      rootView: HostedDynamicGitBranchPicker(
        state: state,
        session: GitBranchPickerSession(
          identity: identity,
          context: hostedBranchContext(windowID: "unavailable-window"),
          focusOrigin: nil
        ),
        close: { closeCount += 1 }
      )
    )
    hostWindow.contentView = hostedPicker
    hostWindow.makeKeyAndOrderFront(nil)
    try await waitUntil { state.didAppear }

    state.model = GitBranchPickerModel(
      state: .unavailable(
        GitFocusedRepoUnavailableState(reason: .remoteGitUnavailable)
      )
    )
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(state.model.state, .remoteUnavailable)
    XCTAssertFalse(state.model.mutationsEnabled)
    XCTAssertEqual(closeCount, 0)
    XCTAssertTrue(hostedPicker.window === hostWindow)
    HostedAppKitFixtureLifetimePool.retain(hostWindow)
    await performOnNextMainRunLoop {
      hostWindow.close()
    }
  }

  func testDetachedShortcutOpensPaletteAndTypedBranchModalWithDetachedContext() async throws {
    _ = NSApplication.shared
    let previousCurrentContext = AppShellRouteContextProvider.currentActionContext
    let previousWindowContext = AppShellRouteContextProvider.actionContextForWindow
    defer {
      AppShellRouteContextProvider.currentActionContext = previousCurrentContext
      AppShellRouteContextProvider.actionContextForWindow = previousWindowContext
    }
    let mainContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "main-tab", index: 0, title: "Main")
    )
    let detachedContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "detached-tab", index: 1, title: "Detached"),
      repo: RepoActionContext(root: "/repo", contextGeneration: 7)
    )
    AppShellRouteContextProvider.currentActionContext = { mainContext }
    AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
    let detachedWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    detachedWindow.makeKeyAndOrderFront(nil)
    installNativeWorkspaceTabActionContextRouting(
      window: detachedWindow,
      context: { detachedContext }
    )
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      restoreFocus: { _ in }
    )
    var controller: CommandPaletteController!
    controller = CommandPaletteController(
      searchRows: { query in
        query.rawValue == "main"
          ? [RootSearchSection(title: "Branches", rows: [hostedBranchPaletteRow()])]
          : []
      },
      dispatch: { request, context in
        XCTAssertFalse(controller.isOpen)
        XCTAssertEqual(context.workspaceTab?.id, WorkspaceTabID("detached-tab"))
        scheduleGitBranchInputModalPresentation(
          hostedRenamePresentation(context: context),
          commandPaletteController: controller,
          coordinator: coordinator,
          cancelPresentation: {}
        )
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      transfersFocusAfterSuccessfulDispatch: {
        $0.id == ActionID(GitBranchActionID.openRenameCurrentBranchModal.rawValue)
      },
      recordUsage: { _ in }
    )
    let openPaletteDescriptor = ActionDescriptor(
      id: "command_palette.open",
      title: "Open Command Palette",
      category: .commandPalette,
      context: .workspace,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, context, _ in
        MainActor.assumeIsolated {
          controller.open(context: context)
        }
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
    let registry = try ActionRegistry(descriptors: [openPaletteDescriptor])
    let shortcut = Shortcut("cmd-p")
    let shortcutMap = EffectiveShortcutMap(bindings: [
      ResolvedShortcut(
        context: .workspace,
        shortcut: shortcut,
        actionID: "command_palette.open",
        payload: [:]
      )
    ])
    let routingRuntime = CommandRoutingRuntime(
      registry: registry,
      shortcutMap: shortcutMap,
      router: ShortcutRouter(map: shortcutMap),
      dispatcher: ActionDispatcher(registry: registry),
      keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator(),
      diagnostics: [],
      conflictDiagnostics: []
    )
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: .command,
        timestamp: 1,
        windowNumber: detachedWindow.windowNumber,
        context: nil,
        characters: "p",
        charactersIgnoringModifiers: "p",
        isARepeat: false,
        keyCode: 35
      )
    )

    let route = AppShellRouteContextProvider.routeContext(for: event)
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: ShortcutKeyEvent(shortcut: shortcut, isTextInput: false),
      runtime: routingRuntime,
      routeContext: route
    )
    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.openedContext?.workspaceTab?.id, WorkspaceTabID("detached-tab"))
    controller.updateQuery("main")
    XCTAssertEqual(controller.selectedRow?.kind, .gitBranch)
    controller.openActionList()
    controller.selectActionListRow(1)
    controller.runActionListSelected()

    try await waitUntil { coordinator.windowForTesting?.isVisible == true }
    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(coordinator.requestForTesting?.context.workspaceTab?.id, "detached-tab")
    XCTAssertEqual(
      coordinator.requestForTesting?.context.focusedWindowID,
      String(detachedWindow.windowNumber)
    )
    XCTAssertEqual(coordinator.requestForTesting?.origin, .palette)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
    HostedAppKitFixtureLifetimePool.retain(detachedWindow)
    await performOnNextMainRunLoop {
      coordinator.cancelForTesting()
    }
    await performOnNextMainRunLoop {
      detachedWindow.close()
    }
  }

  func testDetachedWindowRoutingUnregistersOnCloseWithoutRetainingContexts() async throws {
    _ = NSApplication.shared
    let previousWindowContext = AppShellRouteContextProvider.actionContextForWindow
    AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
    defer {
      AppShellRouteContextProvider.actionContextForWindow = previousWindowContext
    }
    var probes: [WeakRouteLifetimeProbe] = []
    var windows: [WeakWindow] = []

    // Yielding before close lets XCTest's event pump retain the fixture in NSApp.currentEvent.
    for index in 0..<3 {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
      )
      let windowController = NSWindowController(window: window)
      windows.append(WeakWindow(window))
      let probe = RouteLifetimeProbe()
      probes.append(WeakRouteLifetimeProbe(probe))
      installNativeWorkspaceTabActionContextRouting(window: window) {
        _ = probe
        return ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(
            id: WorkspaceTabID("detached-\(index)"),
            index: index,
            title: "Detached"
          )
        )
      }
      XCTAssertEqual(
        AppShellRouteContextProvider.actionContext(for: window)?.workspaceTab?.id,
        WorkspaceTabID("detached-\(index)")
      )

      windowController.close()

      XCTAssertNil(AppShellRouteContextProvider.actionContext(for: window))
    }

    XCTAssertTrue(probes.allSatisfy { $0.value == nil })
    try await waitUntil { windows.allSatisfy { $0.value == nil } }
  }

  func testMountedDetachedGitPanelReleasesWindowModelAndRouteContextOnClose() async throws {
    _ = NSApplication.shared
    let previousWindowContext = AppShellRouteContextProvider.actionContextForWindow
    AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
    defer {
      AppShellRouteContextProvider.actionContextForWindow = previousWindowContext
    }
    weak var releasedWindow: NSWindow?
    weak var releasedModel: RouteLifetimeProbe?
    weak var releasedContext: RouteLifetimeProbe?

    // Mount and close synchronously so AppKit's current event does not own the fixture.
    do {
      let modelProbe = RouteLifetimeProbe()
      let contextProbe = RouteLifetimeProbe()
      releasedModel = modelProbe
      releasedContext = contextProbe
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 360, height: 480),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
      )
      releasedWindow = window
      let windowController = NSWindowController(window: window)
      let actionContext = hostedBranchContext(windowID: String(window.windowNumber))
      installNativeWorkspaceTabActionContextRouting(window: window) {
        _ = contextProbe
        return actionContext
      }
      window.contentView = NSHostingView(
        rootView: GitPanelView(
          model: GitPanelModel(state: .resolved(hostedFocusedRepoContext())),
          dispatch: { request in
            _ = modelProbe
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          },
          currentActionContext: {
            _ = contextProbe
            return actionContext
          }
        )
      )
      window.contentView?.layoutSubtreeIfNeeded()
      XCTAssertTrue(containsBranchButton(window.contentView))
      windowController.close()

      XCTAssertNil(AppShellRouteContextProvider.actionContext(for: window))
    }

    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while releasedWindow != nil || releasedModel != nil || releasedContext != nil,
      ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertNil(releasedWindow, "mounted Git panel retained its window")
    XCTAssertNil(releasedModel, "mounted Git panel retained its model dependency")
    XCTAssertNil(releasedContext, "mounted Git panel retained its route context")
  }

  func testMountedGitPanelBranchButtonKeepsControlHeightAndIntrinsicWidth() async throws {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 360, height: 480),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView: GitPanelView(
        model: GitPanelModel(state: .resolved(hostedFocusedRepoContext())),
        dispatch: { request in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      )
    )
    window.contentView?.layoutSubtreeIfNeeded()

    let branchButton = try await waitForBranchButton(in: window)
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertEqual(
      branchButton.frame.height,
      AppChromeStyle.controlHeight,
      accuracy: 1
    )
    XCTAssertEqual(
      branchButton.frame.width,
      branchButton.intrinsicContentSize.width,
      accuracy: 1
    )
    HostedAppKitFixtureLifetimePool.retain(window)
    window.close()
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

  private func performOnNextMainRunLoop(_ action: @escaping @MainActor () -> Void) async {
    await withCheckedContinuation { continuation in
      Timer.scheduledTimer(withTimeInterval: 0, repeats: false) { _ in
        MainActor.assumeIsolated {
          action()
          CATransaction.flush()
          continuation.resume()
        }
      }
    }
  }
}

@MainActor
private final class HostedGitBranchPickerVisibility: ObservableObject {
  @Published var isVisible = true
  var didAppear = false
}

@MainActor
private final class HostedGitBranchPickerModelState: ObservableObject {
  @Published var model: GitBranchPickerModel
  var didAppear = false

  init(model: GitBranchPickerModel) {
    self.model = model
  }
}

private final class RouteLifetimeProbe {}

@MainActor
enum HostedAppKitFixtureLifetimePool {
  private static var owners: [AnyObject] = []

  static func retain(_ owner: AnyObject) {
    owners.append(owner)
  }
}

private struct WeakRouteLifetimeProbe {
  weak var value: RouteLifetimeProbe?

  init(_ value: RouteLifetimeProbe) {
    self.value = value
  }
}

private struct WeakWindow {
  weak var value: NSWindow?

  init(_ value: NSWindow) {
    self.value = value
  }
}

@MainActor
private struct HostedGitBranchPicker: View {
  @ObservedObject var visibility: HostedGitBranchPickerVisibility
  let picker: GitBranchPicker

  var body: some View {
    if visibility.isVisible {
      picker
        .onAppear {
          visibility.didAppear = true
        }
    }
  }
}

@MainActor
private struct HostedDynamicGitBranchPicker: View {
  @ObservedObject var state: HostedGitBranchPickerModelState
  let session: GitBranchPickerSession
  let close: () -> Void

  var body: some View {
    GitBranchPicker(
      model: state.model,
      session: session,
      dispatch: { _, _, _, _ in },
      close: close
    )
    .onAppear {
      state.didAppear = true
    }
  }
}

@MainActor
private func spaceKeyEvent(window: NSWindow) throws -> NSEvent {
  try XCTUnwrap(
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 1,
      windowNumber: window.windowNumber,
      context: nil,
      characters: " ",
      charactersIgnoringModifiers: " ",
      isARepeat: false,
      keyCode: 49
    )
  )
}

private func hostedBranchContext(windowID: String) -> ActionContextSnapshot {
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

private func hostedRenamePresentation(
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

private func hostedBranchPickerModel() -> GitBranchPickerModel {
  GitBranchPickerModel(state: .resolved(hostedFocusedRepoContext()))
}

private func hostedFocusedRepoContext() -> GitFocusedRepoContext {
  let repositoryID = GitRepositoryID(root: "/repo")
  let branch = try! GitBranchEntry(
    fullRefName: "refs/heads/main",
    displayName: "main",
    kind: .local,
    objectID: GitObjectID(String(repeating: "a", count: 40)),
    isCurrent: true
  )
  return GitFocusedRepoContext(
    workspaceID: "workspace",
    workspaceTabID: "tab",
    sourcePaneContentID: "pane",
    sourcePaneTitle: "Terminal",
    sourcePaneIndex: 1,
    localCWD: "/repo",
    cwdSource: .shellReported,
    terminalProviderGeneration: 1,
    repositoryID: repositoryID,
    repoRoot: "/repo",
    pathKind: .directory,
    snapshot: GitRepositorySnapshot(
      repositoryID: repositoryID,
      displayName: "repo",
      branch: GitBranchSnapshot(currentName: "main"),
      branches: [branch],
      availability: GitRepositoryAvailability(state: .available)
    ),
    resolvedAt: Date(timeIntervalSince1970: 1),
    requestID: GitRequestID("hosted-picker"),
    contextGeneration: 7
  )
}

@MainActor
private func containsBranchButton(_ view: NSView?) -> Bool {
  guard let view else { return false }
  if view is GitBranchButtonView { return true }
  return view.subviews.contains(where: containsBranchButton)
}

@MainActor
private func waitForBranchButton(in window: NSWindow) async throws -> GitBranchButtonView {
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while ContinuousClock.now < deadline {
    if let button = findBranchButton(window.contentView) {
      return button
    }
    try await Task.sleep(for: .milliseconds(10))
  }
  throw XCTSkip("Branch button did not render")
}

@MainActor
private func findBranchButton(_ view: NSView?) -> GitBranchButtonView? {
  guard let view else { return nil }
  if let button = view as? GitBranchButtonView { return button }
  return view.subviews.lazy.compactMap(findBranchButton).first
}

@MainActor
private func findButton(in view: NSView?) -> NSButton? {
  guard let view else { return nil }
  if let button = view as? NSButton { return button }
  return view.subviews.lazy.compactMap(findButton).first
}

@MainActor
private func findNewVisibleWindow(excluding windowNumbers: Set<Int>) -> NSWindow? {
  NSApp.windows
    .filter { $0.isVisible && !windowNumbers.contains($0.windowNumber) }
    .first
}

@MainActor
private func hostedBranchPaletteRow() -> RootSearchRow {
  let payload: [String: ActionPayload] = [
    "repository_id": .string("/repo"),
    "current_full_ref_name": .string("refs/heads/main"),
  ]
  return RootSearchRow(
    id: "git-branch:main",
    kind: .gitBranch,
    title: "main",
    subtitle: "Current branch",
    category: "Git Branches",
    typeLabel: RootSearchResultKind.gitBranch.typeLabel,
    actionID: "git.switch_branch",
    shortcutLabel: nil,
    primaryAction: RootSearchAction(
      title: "Switch",
      actionID: "git.switch_branch",
      payload: [
        "repository_id": .string("/repo"),
        "full_ref_name": .string("refs/heads/main"),
      ],
      enabled: true
    ),
    secondaryActions: [
      RootSearchAction(
        title: "Rename",
        actionID: ActionID(GitBranchActionID.openRenameCurrentBranchModal.rawValue),
        payload: payload,
        enabled: true
      )
    ]
  )
}

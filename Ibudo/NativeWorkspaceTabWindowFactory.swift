import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import SwiftUI

struct NativeWorkspaceTabWindowRequest {
  let parentWindow: NSWindow
  let runtime: IbudoRuntime
  let workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?
  let windowAppearanceController: WindowAppearanceController
  let nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
  let workspaceTabID: WorkspaceTabID
}

@MainActor
func workspaceTabWindowTitle(from context: ActionContextSnapshot, fallback: String) -> String {
  guard let title = context.workspaceTab?.title.trimmingCharacters(in: .whitespacesAndNewlines),
    !title.isEmpty
  else {
    return fallback
  }
  return title
}

@MainActor
func workspaceTabWindowTitleContext(
  for window: NSWindow,
  windowActionContext: (NSWindow) -> ActionContextSnapshot?,
  currentActionContext: () -> ActionContextSnapshot
) -> ActionContextSnapshot {
  windowActionContext(window) ?? currentActionContext()
}

@MainActor
func workspaceTabWindowBonsplitSurface(
  for window: NSWindow?,
  windowTabID: (NSWindow) -> WorkspaceTabID?,
  bonsplitSurface: (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
  selectedBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
) -> BonsplitWorkspaceTabSurface? {
  if let window, let tabID = windowTabID(window) {
    return bonsplitSurface(tabID)
  }
  return selectedBonsplitSurface()
}

@MainActor
func syncNativeWorkspaceTabWindowTitles(
  from model: WorkspaceTabStripModel,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
) {
  nativeWindowCoordinator.syncTitles(
    from: model,
    windowAppearanceController: windowAppearanceController
  )
}

@MainActor
func nativeWorkspaceTabComposerProjection(
  tabID: WorkspaceTabID,
  store: WorkspaceTabStore?
) -> WorkspaceTabComposerProjection? {
  guard let store,
    let tab = store.tabs.first(where: { $0.id == tabID })
  else {
    return nil
  }
  return WorkspaceTabComposerProjection(
    workspaceTabID: tabID,
    composerDraft: tab.composerState.composerDraft,
    presentation: tab.composerState.presentation,
    targetAvailability: store.composerTargetAvailability(for: tabID)
  )
}

@MainActor
func updateNativeWorkspaceTabComposerDraft(
  _ bodyText: String,
  tabID: WorkspaceTabID,
  store: WorkspaceTabStore?,
  refresh: () -> Void
) {
  guard let store else {
    return
  }
  _ = store.updateComposerDraftBody(bodyText, for: tabID)
  refresh()
}

@MainActor
func createNativeWorkspaceTabWindow(_ request: NativeWorkspaceTabWindowRequest) -> NSWindow {
  let child = NSWindow(
    contentRect: request.parentWindow.frame,
    styleMask: request.parentWindow.styleMask,
    backing: .buffered,
    defer: false
  )
  request.nativeWindowCoordinator.register(child, tabID: request.workspaceTabID)
  let currentActionContext = {
    request.workspaceTabActionContextProjection?.actionContext(
      tabID: request.workspaceTabID,
      focusedWindowID: String(child.windowNumber)
    ) ?? request.runtime.currentActionContext(focusedWindowID: String(child.windowNumber))
  }
  let workspaceTabStripModel: @MainActor @Sendable () -> WorkspaceTabStripModel = {
    request.workspaceTabActionContextProjection?.model
      ?? request.runtime.selectedWorkspaceTabStore.workspaceTabStripModel()
  }
  let composerProjection: @MainActor @Sendable () -> WorkspaceTabComposerProjection? = {
    request.workspaceTabActionContextProjection?.composerProjection(for: request.workspaceTabID)
      ?? nativeWorkspaceTabComposerProjection(
        tabID: request.workspaceTabID,
        store: request.runtime.tabStore(containing: request.workspaceTabID)
      )
  }
  let updateComposerDraft: @MainActor @Sendable (String) -> Void = { bodyText in
    updateNativeWorkspaceTabComposerDraft(
      bodyText,
      tabID: request.workspaceTabID,
      store: request.runtime.tabStore(containing: request.workspaceTabID),
      refresh: { request.workspaceTabActionContextProjection?.refresh() }
    )
  }
  let dispatchWorkspaceTabAction: @MainActor @Sendable (ActionRequest) -> ActionDispatchResult = {
    actionRequest in
    let result = request.runtime.commandRoutingRuntime
      .dispatchSuppressingActionMediatedObservations(actionRequest) {
        request.workspaceTabActionContextProjection?.dispatchWorkspaceTabAction(
          actionRequest,
          focusedWindowID: String(child.windowNumber)
        ) { actionRequest, context in
          request.runtime.actionDispatcher.dispatch(actionRequest, context: context)
        }
          ?? request.runtime.actionDispatcher.dispatch(
            actionRequest,
            context: currentActionContext()
          )
      }
    request.runtime.postDispatchObserver?(actionRequest, result)
    return result
  }
  let dispatchComposerAction: @MainActor @Sendable (ActionRequest) -> ActionDispatchResult = {
    actionRequest in
    let result = request.runtime.commandRoutingRuntime
      .dispatchSuppressingActionMediatedObservations(actionRequest) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          actionRequest,
          context: currentActionContext(),
          runtime: request.runtime.commandRoutingRuntime,
          source: "composer_drawer",
          tracing: ActionDispatchTraceContext(
            runtimeTraceRecorder: request.runtime.runtimeTraceRecorder
          )
        )
      }
    request.runtime.postDispatchObserver?(actionRequest, result)
    request.workspaceTabActionContextProjection?.refresh()
    return result
  }
  let recordComposerFocusTrace:
    @MainActor @Sendable ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void = {
      attributes, status in
      let span = request.runtime.runtimeTraceRecorder.startSpan(
        name: "focus.transition.composer_responder",
        category: .diagnostics,
        attributes: attributes
      )
      span.finish(status: status)
    }
  child.title = workspaceTabWindowTitle(
    from: currentActionContext(),
    fallback: request.parentWindow.title
  )
  child.contentView = NSHostingView(
    rootView: MainWindowView(
      commandPaletteController: request.runtime.commandPaletteController,
      currentActionContext: currentActionContext,
      composerProjection: composerProjection,
      updateComposerDraft: updateComposerDraft,
      dispatchComposerAction: dispatchComposerAction,
      recordComposerFocusTrace: recordComposerFocusTrace,
      currentBonsplitSurface: { _ in
        request.workspaceTabActionContextProjection?.bonsplitSurface(for: request.workspaceTabID)
      },
      workspaceTabStripModel: workspaceTabStripModel,
      fileTreePanelState: {
        request.runtime.fileTreeRuntimeStore.model(for: request.workspaceTabID)?.state
          ?? FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
      },
      fileTreePanelSearchSnapshot: {
        request.runtime.fileTreePanelSearchSnapshot(tabID: request.workspaceTabID)
      },
      selectFileTreeEntry: { entryID in
        request.runtime.selectFileTreeEntry(entryID, tabID: request.workspaceTabID)
      },
      updateFileTreeSearchQuery: { query in
        request.runtime.updateFileTreePanelSearchQuery(query, tabID: request.workspaceTabID)
      },
      dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
      focusTransitionCoordinator: request.runtime.focusTransitionCoordinator,
      onWindowResolved: { window in
        request.nativeWindowCoordinator.register(window, tabID: request.workspaceTabID)
        request.windowAppearanceController.apply(
          to: window,
          workspaceTabStripModel: workspaceTabStripModel,
          dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
        )
        (NSApp.delegate as? AppDelegate)?.observeMainWindow(window)
      }
    )
  )

  request.windowAppearanceController.apply(
    to: child,
    workspaceTabStripModel: workspaceTabStripModel,
    dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
  )
  request.parentWindow.addTabbedWindow(child, ordered: .above)
  if let model = request.workspaceTabActionContextProjection?.model {
    request.nativeWindowCoordinator.syncTitles(
      from: model,
      windowAppearanceController: request.windowAppearanceController
    )
  }
  child.makeKeyAndOrderFront(nil)
  return child
}

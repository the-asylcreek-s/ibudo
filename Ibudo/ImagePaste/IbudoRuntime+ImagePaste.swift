import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

extension IbudoRuntime {
  func imagePasteActivityPanel(windowID: String) -> ActivityDiagnosticsPanelController {
    if let controller = imagePasteActivityPanels[windowID] { return controller }
    let controller = makeActivityDiagnosticsPanelController()
    imagePasteActivityPanels[windowID] = controller
    return controller
  }

  func registerImagePasteWindow(_ window: NSWindow) {
    imagePasteWindows.add(window)
    imagePasteOwner?.retryPendingResponses()
    uploadActivityOwner?.retryPendingResponses()
  }

  func installImagePaste(
    refreshSelection: @escaping () -> Void,
    setPaneLoading: @escaping (SSHImagePasteOwner.PasteTarget, Bool) -> Void
  ) {
    let owner = SSHImagePasteOwner(store: activityEventStore, trace: runtimeTraceRecorder,
      notifications: .shared,
      capture: { [weak self] origin in
        SSHImagePasteOwner.Origin(
          window: NSApp.windows.first { String($0.windowNumber) == origin.windowID },
          workspaceID: self?.paneOwner(for: origin.paneContentID)?.workspaceID,
          eventOrigin: origin)
      },
      isOriginSelected: { [weak self] origin in
        let paneID = origin.eventOrigin.paneContentID
        if self?.terminalRuntimeRegistry.ownWindowHasKeyboard(paneID) == true { return true }
        let window = origin.window
        return !SSHImagePasteOwner.shouldNotifySuccess(appActive: NSApp.isActive,
          windowVisible: window?.isVisible == true && window?.isMiniaturized == false,
          windowSelected: window?.isMainWindow == true || window?.isKeyWindow == true,
          tabSelected: self?.workspaceStore.selectedWorkspaceID == origin.workspaceID
            && self?.workspaceTabStore.selectedTabID == origin.eventOrigin.workspaceTabID)
      },
      navigate: { [weak self] origin, eventID, failed in
        guard let self else { return false }
        return self.revealImagePaste(origin: origin, eventID: eventID, failed: failed,
          refreshSelection: refreshSelection)
      },
      setPaneLoading: setPaneLoading)
    imagePasteOwner = owner
    owner.bindNotifications()
    installUploadActivity()
    terminalRuntimeRegistry.bindImagePasteObserver { [weak owner] in owner?.receive($0) }
    terminalRuntimeRegistry.bindImagePasteProgressObserver { [weak owner] pane, percent in
      PaneStatusStore.shared.setUpload(percent, for: pane, owner: owner)
    }
  }

  func revealImagePaste(origin: SSHImagePasteOwner.Origin?, eventID: String,
                               failed: Bool, refreshSelection: () -> Void) -> Bool {
    // A closed/replaced pane can still have a live NSWindow. Never select another pane as its origin.
    let currentOwner = origin.flatMap { paneOwner(for: $0.eventOrigin.paneContentID) }
    let originWindowIsOpen = origin?.window.map { window in NSApp.windows.contains { $0 === window } } == true
    let originExists = originWindowIsOpen && currentOwner?.workspaceID == origin?.workspaceID
      && currentOwner?.workspaceTabID == origin?.eventOrigin.workspaceTabID
    let availableWindows = imagePasteWindows.allObjects.filter { candidate in
      NSApp.windows.contains { $0 === candidate }
    }
    guard let window = (originExists ? origin?.window : nil)
      ?? availableWindows.first(where: { $0.isKeyWindow })
      ?? availableWindows.first else { return false }
    NSApp.activate()
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    if originExists, let origin, let workspaceID = origin.workspaceID,
       let tabID = origin.eventOrigin.workspaceTabID {
      remoteServers.activateLocal()
      let context = currentActionContextSnapshot(focusedWindowID: String(window.windowNumber))
      _ = actionDispatcher.dispatch(ActionRequest(id: "workspace.select",
        payload: ["workspace_id": .string(workspaceID.rawValue)]), context: context)
      _ = actionDispatcher.dispatch(ActionRequest(id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string(tabID.rawValue)]),
        context: currentActionContextSnapshot(focusedWindowID: String(window.windowNumber)))
      refreshSelection()
      _ = focusPaneKeyboardOwner(origin.eventOrigin.paneContentID, tabID: tabID,
        context: currentActionContextSnapshot(focusedWindowID: String(window.windowNumber)),
        reason: .paneFocusAction)
    }
    if failed || !originExists {
      imagePasteActivityPanel(windowID: String(window.windowNumber)).revealEvent(id: eventID)
      imagePasteOwner?.presentation.activityEvent[String(window.windowNumber)] = ImagePasteActivityRequest(eventID: eventID)
    }
    return true
  }
}


extension ForwardedWorkspaceGraph {
  func bindForwardedPasteLoading() {
    terminalRuntimeRegistry.bindImagePasteLoadingObserver { [weak self] pane, loading in
      guard let self else { return }
      if !loading, !isDisplayed { releaseHiddenSSHViewers() }
      guard let tab = workspaceStore.workspace(containingPaneContentID: pane)?.workspaceTabID
      else { return }
      surfaceRegistry.surface(for: tab)?.setPaneContentLoading(pane, isLoading: loading)
    }
    // `terminalMetadata` owns the entries, so suspend and retire release them with the other status.
    // The final clear lands even after the graph is gone, in case a late chunk re-set the bar.
    terminalRuntimeRegistry.bindImagePasteProgressObserver { [weak self] pane, percent in
      guard self != nil || percent == nil else { return }
      PaneStatusStore.shared.setUpload(percent, for: pane, owner: self?.terminalMetadata)
    }
  }

  func restoreForwardedPasteLoading(in tab: WorkspaceTabRecord, surface: BonsplitWorkspaceTabSurface) {
    for pane in tab.paneContents where terminalRuntimeRegistry.isImagePasteLoading(for: pane.id) {
      surface.setPaneContentLoading(pane.id, isLoading: true)
    }
  }
}

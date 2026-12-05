import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import SwiftUI

@MainActor
enum ToolOpenRuntime {
  @TaskLocal static var defersForwardedPreviewFocus = false
  @TaskLocal static var sourcePaneID: PaneContentID?

  struct Display: Hashable {
    let graphID: UUID
    let tabID: WorkspaceTabID
  }

  static func claim(
    service: ServerToolOpenService, tabID: WorkspaceTabID,
    isShowing: @escaping @MainActor () -> Bool,
    open: @escaping @MainActor (ServerToolOpenService.Request, ContinuousClock.Instant) async -> String?
  ) async {
    while !Task.isCancelled, isShowing() {
      do {
        let claim = try await service.claim(tabID: tabID)
        guard let request = claim.request, let token = claim.claimToken else { continue }
        let failure: String?
        if Task.isCancelled || !isShowing() || request.workspaceTabID != tabID.rawValue {
          failure = "the Ibudo tab is no longer showing"
        } else if let validity = claim.expiresInMs, validity > 0 {
          failure = await open(request, .now + .milliseconds(validity))
        } else {
          failure = "the Ibudo open claim expired"
        }
        // A timely open can finish saving after the server's reply deadline. The
        // server then rejects the reply and Neovim reports a confirmation timeout.
        // A window change can cancel its claim task while the layout write is in flight.
        _ = await Task { try? await service.reply(id: request.id, token: token, failure: failure) }
          .value
      } catch is CancellationError {
        return
      } catch ServerServiceError.staleIdentity {
        return
      } catch ServerServiceError.remote("unsupported_method", _) {
        return
      } catch {
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  static func source(
    _ request: ServerToolOpenService.Request, in store: WorkspaceStore
  ) -> PaneContentRecord? {
    let tabID = WorkspaceTabID(request.workspaceTabID)
    let paneID = PaneContentID(request.paneContentID)
    guard
      let pane = store.workspace(containingTabID: tabID)?.tabStore.tabs
        .first(where: { $0.id == tabID })?.paneContents.first(where: { $0.id == paneID })
    else { return nil }
    if let resource = request.sshResource {
      guard pane.kind == .sshTerminal, pane.sshTerminalContext?.serverResource == resource else {
        return nil
      }
    } else if pane.kind != .terminal {
      return nil
    }
    return pane
  }

  private static func isBeforeDeadline(_ deadline: ContinuousClock.Instant) -> Bool {
    ContinuousClock.now < deadline
  }

  static func refusal(_ reason: String) -> ActionDispatchResult {
    .unavailable(ActionUnavailable(reason: reason, diagnosticCode: "tool_open_unavailable"))
  }

  static func openAndSave(
    _ request: ServerToolOpenService.Request, deadline: ContinuousClock.Instant,
    persistence: SessionPersistenceCoordinator, context: ActionContextSnapshot,
    perform: @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  ) async -> String? {
    return await withCheckedContinuation { continuation in
      _ = persistence.dispatchLayoutAction(
        fileAction(request), context: context, onComplete: { result, saved in
          let failure: String?
          switch result {
          case .succeeded: failure = saved ? nil : "Ibudo could not save the file preview"
          case .unavailable(let reason): failure = reason.reason
          case .failed, .requiresConfirmation: failure = "Ibudo could not open the file preview"
          }
          continuation.resume(returning: failure)
        }
      ) { action, context in
        guard SessionPersistenceCoordinator.isReplayingAction || isBeforeDeadline(deadline) else {
          return refusal("the Ibudo open claim expired")
        }
        return $sourcePaneID.withValue(PaneContentID(request.paneContentID)) {
          perform(action, context)
        }
      }
    }
  }

  private static func fileAction(_ request: ServerToolOpenService.Request) -> ActionRequest {
    var payload: [String: ActionPayload] = [
      "path": .string(request.path), "root_path": .string(request.rootPath),
    ]
    if let line = request.line { payload["line"] = .number(Double(line)) }
    return ActionRequest(id: "file_preview.open", payload: payload)
  }
}

extension IbudoRuntime {
  func observeToolOpens(
    in display: ToolOpenRuntime.Display, isShowing: @escaping @MainActor () -> Bool
  )
    async
  {
    if display.graphID == localGraphID {
      await observeLocalToolOpens(tabID: display.tabID, isShowing: isShowing)
    } else if let graph = remoteServers.activeGraph, graph.id == display.graphID {
      await graph.observeToolOpens(tabID: display.tabID, isShowing: isShowing)
    }
  }

  private func observeLocalToolOpens(
    tabID: WorkspaceTabID, isShowing: @escaping @MainActor () -> Bool
  ) async {
    guard let service = localToolOpenService else { return }
    await ToolOpenRuntime.claim(service: service, tabID: tabID, isShowing: isShowing) {
      [weak self] request, deadline in
      guard let self else { return "the Neovim source pane is no longer available" }
      return await openToolPreview(request, deadline: deadline)
    }
  }

  func openToolPreview(
    _ request: ServerToolOpenService.Request, deadline: ContinuousClock.Instant
  ) async -> String? {
    guard let context = actionContext(tabID: WorkspaceTabID(request.workspaceTabID)) else {
      return "the Neovim source pane is no longer available"
    }
    guard let persistence = sessionPersistenceCoordinator else {
      return "Ibudo could not save the file preview"
    }
    return await ToolOpenRuntime.openAndSave(
      request, deadline: deadline, persistence: persistence, context: context
    ) { action, context in
      guard let pane = ToolOpenRuntime.source(request, in: self.workspaceStore) else {
        return ToolOpenRuntime.refusal("the Neovim source pane is no longer available")
      }
      if let resource = request.sshResource {
        guard let sessionID = request.sshSessionID,
          self.terminalRuntimeRegistry.managedSSHResource(for: pane.id) == resource,
          let capability = self.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id),
          capability.state == .ready, capability.sessionID == sessionID,
          let identity = pane.sshTerminalContext?.launchIdentity,
          let location = try? RemoteFileLocation(
            sourcePaneContentID: pane.id, launchIdentity: identity,
            rootPath: request.rootPath, path: request.path)
        else { return ToolOpenRuntime.refusal("the SSH file context changed") }
        if self.openToolSSHPreview?(location, request.line, context) == .succeeded {
          return .succeeded(ActionDispatchReceipt(actionID: action.id))
        }
      } else if let preview = self.openToolLocalPreview {
        return preview.open(action, context)
      }
      return ToolOpenRuntime.refusal("Ibudo could not open the file preview")
    }
  }
}

extension ForwardedWorkspaceGraph {
  func observeToolOpens(tabID: WorkspaceTabID, isShowing: @escaping @MainActor () -> Bool) async {
    guard ServerToolOpenService.methods.isSubset(of: handshake.info.methods) else { return }
    let service = ServerToolOpenService(client: serviceClient, identity: handshake.cursor.identity)
    await ToolOpenRuntime.claim(
      service: service, tabID: tabID,
      isShowing: { [weak self] in
        guard let self else { return false }
        return isShowing() && isDisplayed && servicesAvailable
          && workspaceStore.selectedTabStore.selectedTab?.id == tabID
      }
    ) { [weak self] request, deadline in
      guard let self else { return "the forwarded workspace is no longer available" }
      return await openToolPreview(request, deadline: deadline)
    }
  }

  func openToolPreview(
    _ request: ServerToolOpenService.Request, deadline: ContinuousClock.Instant
  ) async -> String? {
    let tabID = WorkspaceTabID(request.workspaceTabID)
    let workspaceID = workspaceStore.selectedWorkspaceID
    let focusRevision = self.focusRevision
    var previewID: PaneContentID?
    let failure = await ToolOpenRuntime.openAndSave(
      request, deadline: deadline, persistence: sessionPersistenceCoordinator, context: actionContext()
    ) { action, context in
      guard self.isDisplayed, self.servicesAvailable,
        self.workspaceStore.selectedTabStore.selectedTab?.id.rawValue == request.workspaceTabID,
        let source = ToolOpenRuntime.source(request, in: self.workspaceStore)
      else { return ToolOpenRuntime.refusal("the Neovim source pane is no longer available") }
      let result: ActionDispatchResult = ToolOpenRuntime.$defersForwardedPreviewFocus.withValue(true) {
        if let resource = request.sshResource {
          guard let sessionID = request.sshSessionID,
            self.files.openSSHPreview(
              path: request.path, root: request.rootPath, line: request.line, source: source,
              resource: resource,
              sessionID: sessionID, context: context
            ) == .succeeded
          else { return ToolOpenRuntime.refusal("Ibudo could not open the file preview") }
          return .succeeded(ActionDispatchReceipt(actionID: action.id))
        }
        return ActionDispatcher(registry: self.actionRegistry).dispatch(action, context: context)
      }
      if case .succeeded = result {
        previewID = self.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID
        self.refreshProjection()
        self.files.reconcile()
      }
      return result
    }
    // Layout retries can run the open more than once. Request keyboard focus after the save.
    if failure == nil, !Task.isCancelled, isDisplayed, servicesAvailable,
      workspaceStore.selectedWorkspaceID == workspaceID, self.focusRevision == focusRevision,
      let tab = workspaceStore.selectedTabStore.selectedTab, tab.id == tabID,
      let previewID, tab.focusState.selectedPaneContentID == previewID
    {
      _ = claimFocus(previewID, in: tabID)
    }
    return failure
  }
}

@MainActor
extension View {
  func claimToolOpens(
    runtime: IbudoRuntime?, display: ToolOpenRuntime.Display?,
    window: @escaping @MainActor () -> NSWindow?,
    isCurrent: @escaping @MainActor () -> Bool
  ) -> some View {
    modifier(
      ToolOpenWindow(runtime: runtime, display: display, window: window, isCurrent: isCurrent))
  }
}

private struct ToolOpenWindow: ViewModifier {
  let runtime: IbudoRuntime?
  let display: ToolOpenRuntime.Display?
  let window: @MainActor () -> NSWindow?
  let isCurrent: @MainActor () -> Bool
  @State private var visible = false

  func body(content: Content) -> some View {
    content
      .onAppear { updateVisibility() }
      .onChange(of: display) { updateVisibility() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
      ) { _ in
        updateVisibility()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
        _ in
        updateVisibility()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
        note in
        if note.object as? NSWindow === window() { visible = false }
      }
      .task(id: visible ? display : nil) {
        guard visible, let display else { return }
        await runtime?.observeToolOpens(in: display) { showing() && isCurrent() }
      }
  }

  private func updateVisibility() { visible = showing() }

  private func showing() -> Bool {
    guard let window = window(), window.isVisible, !window.isMiniaturized else { return false }
    if let selected = window.tabGroup?.selectedWindow { return selected === window }
    return true
  }
}

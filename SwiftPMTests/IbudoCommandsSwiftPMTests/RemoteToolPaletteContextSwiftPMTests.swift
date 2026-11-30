import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct RemoteToolPaletteContextSwiftPMTests {
  private let openedAt = Date(timeIntervalSince1970: 1000)
  private var later: Date { openedAt.addingTimeInterval(30) }

  @Test func queryRefreshRenewsProviderWithoutRetargetingCapturedFocus() throws {
    let captured = context(snapshot: snapshot(at: openedAt))
    let current = snapshot(at: later, revision: 8)
    #expect(RemoteToolActions.snapshot(in: captured, now: later) == nil)
    let refreshed = RemoteToolPaletteContext.refreshing(captured, current: current, now: later)
    #expect(RemoteToolActions.snapshot(in: refreshed, now: later) == current)
    #expect(refreshed.deliveryTargetPane?.resolvedTerminalContext?.resolvedAt == later)
    #expect(refreshed.focusedWindowID == captured.focusedWindowID)
    #expect(refreshed.keyboardOwnerPane == captured.keyboardOwnerPane)
    #expect(refreshed.selectedPane == captured.selectedPane)
    #expect(refreshed.workspace == captured.workspace)
    #expect(refreshed.workspaceTab == captured.workspaceTab)
    #expect(refreshed.composerFocused == captured.composerFocused)
    #expect(refreshed.deliveryTargetPane?.id == "pane")
    #expect(refreshed.deliveryTargetPane?.remoteCWD == "/captured-cwd")
    #expect(
      captured.deliveryTargetPane?.resolvedTerminalContext?.remoteTools?.receivedAt == openedAt)
    let request = openRequest("/remote/old")
    #expect(
      RemoteToolActions.refreshedContext(
        for: request, captured: captured,
        current: refreshed, now: later) != nil)
  }

  @Test func newlyAdvertisedBufferKeepsCapturedActionValidThroughDispatchPreflight() throws {
    let captured = context(snapshot: snapshot(at: openedAt))
    let current = snapshot(at: later, paths: ["/remote/old", "/remote/new"])
    let request = openRequest("/remote/new")
    #expect(
      RemoteToolActions.action(request, context: captured, now: openedAt)?.absoluteRemotePath
        == "/remote/new")
    let refreshed = RemoteToolPaletteContext.refreshing(captured, current: current, now: later)
    let dispatchContext = try #require(
      RemoteToolActions.refreshedContext(
        for: request, captured: captured, current: refreshed, now: later))
    #expect(
      RemoteToolActions.action(request, context: dispatchContext, now: later)?.absoluteRemotePath
        == "/remote/new")
  }

  @Test func expiredMissingAndReplacedConnectionSourcesDoNotRenewRows() {
    let captured = context(snapshot: snapshot(at: openedAt))
    let wrongAddresses = [
      RemoteToolSessionAddress(
        remoteCapabilitySessionID: "other", paneContentID: "pane",
        connectionGeneration: "connection"),
      RemoteToolSessionAddress(
        remoteCapabilitySessionID: "session", paneContentID: "other",
        connectionGeneration: "connection"),
      RemoteToolSessionAddress(
        remoteCapabilitySessionID: "session", paneContentID: "pane",
        connectionGeneration: "replacement"),
    ]
    let invalid: [RemoteToolProviderSnapshot?] =
      [nil, snapshot(at: openedAt)]
      + wrongAddresses.map {
        snapshot(at: later, address: $0)
      }
    for current in invalid {
      let refreshed = RemoteToolPaletteContext.refreshing(captured, current: current, now: later)
      #expect(RemoteToolActions.snapshot(in: refreshed, now: later)?.registrations.isEmpty ?? true)
      #expect(
        refreshed.deliveryTargetPane?.resolvedTerminalContext?.remoteTools?.address
          == snapshot(at: openedAt).address)
      #expect(
        RemoteToolActions.action(openRequest("/remote/old"), context: refreshed, now: later) == nil)
    }
  }

  @Test func sameSessionRecoversAfterProviderTemporarilyDisappears() {
    let captured = context(snapshot: snapshot(at: openedAt))
    let unavailable = RemoteToolPaletteContext.refreshing(captured, current: nil, now: later)
    let current = snapshot(at: later)
    let recovered = RemoteToolPaletteContext.refreshing(unavailable, current: current, now: later)
    #expect(RemoteToolActions.snapshot(in: recovered, now: later) == current)
  }

  @Test func heartbeatDoesNotRefreshUnchangedRowsButMembershipChangesDo() {
    let previous = snapshot(at: openedAt)
    #expect(
      !RemoteToolPaletteContext.rowsChanged(
        previous: previous, current: snapshot(at: later, revision: 8)))
    #expect(
      RemoteToolPaletteContext.rowsChanged(
        previous: previous,
        current: snapshot(at: later, paths: ["/remote/old", "/remote/new"])))
    #expect(RemoteToolPaletteContext.rowsChanged(previous: previous, current: nil))
    let empty = RemoteToolProviderSnapshot(
      address: previous.address, revision: 2, registrations: [], receivedAt: later)
    #expect(RemoteToolPaletteContext.rowsChanged(previous: previous, current: empty))
  }

  @Test func fallbackTerminalKeepsOwnerAndUnboundContextDoesNotAdoptNewIdentity() {
    var captured = context(snapshot: snapshot(at: openedAt))
    let resolved = captured.deliveryTargetPane?.resolvedTerminalContext
    captured.deliveryTargetPane = nil
    captured.lastTerminalLikePane = TerminalLikeActionContext(
      id: "pane", sourcePaneTitle: "SSH",
      remoteCWD: "/captured-cwd", resolvedTerminalContext: resolved)
    let refreshed = RemoteToolPaletteContext.refreshing(
      captured, current: snapshot(at: later), now: later)
    #expect(RemoteToolPaletteContext.owningPaneID(in: refreshed) == "pane")
    #expect(refreshed.deliveryTargetPane == nil)
    #expect(RemoteToolActions.snapshot(in: refreshed, now: later) != nil)
    #expect(RemoteToolPaletteContext.owningPaneID(in: ActionContextSnapshot()) == nil)
    #expect(
      RemoteToolPaletteContext.refreshing(
        ActionContextSnapshot(), current: snapshot(at: later), now: later)
        == ActionContextSnapshot())
  }

  @Test func unopenedFileIsAcceptedForHostAndSSHTerminals() {
    let snapshot = snapshot(at: openedAt)
    let request = openRequest("/remote/unopened")
    let ssh = context(snapshot: snapshot)
    let sshAction = RemoteToolActions.action(request, context: ssh, now: openedAt)
    #expect(sshAction?.absoluteRemotePath == "/remote/unopened")

    let host = context(snapshot: snapshot, paneKind: .terminal)
    let action = RemoteToolActions.action(request, context: host, now: openedAt, paneKind: .terminal)
    #expect(action?.absoluteRemotePath == "/remote/unopened")
    #expect(action?.openMode == .currentWindow)
    #expect(RemoteToolActions.action(openRequest("relative"), context: host, now: openedAt, paneKind: .terminal) == nil)
  }

  private func openRequest(_ path: String) -> ActionRequest {
    ActionRequest(
      id: RemoteToolActions.openNvim,
      payload: ["registration_id": .string("registration"), "remote_path": .string(path)])
  }

  private func snapshot(
    at date: Date, revision: UInt64 = 1, paths: [String] = ["/remote/old"],
    address: RemoteToolSessionAddress? = nil
  ) -> RemoteToolProviderSnapshot {
    let session =
      address
      ?? RemoteToolSessionAddress(
        remoteCapabilitySessionID: "session",
        paneContentID: "pane", connectionGeneration: "connection")
    let registration = RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: session,
        toolKind: .nvim, toolInstanceID: "editor", toolGeneration: 1),
      registrationID: "registration",
      registrationGeneration: 1, capabilityID: "capability", cwd: "/remote",
      capabilities: ["nvim.open"],
      currentFile: paths.first, buffers: paths)
    return RemoteToolProviderSnapshot(
      address: session, revision: revision, registrations: [registration], receivedAt: date)
  }

  private func context(
    snapshot: RemoteToolProviderSnapshot, paneKind: PaneKind = .sshTerminal
  ) -> ActionContextSnapshot {
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace", workspaceTabID: "tab",
      paneContentID: "pane", paneKind: paneKind, resolvedAt: openedAt, remoteTools: snapshot,
      cwdSource: .nvimPlugin)
    return ActionContextSnapshot(
      focusedWindowID: "captured-window",
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "tab"),
      keyboardOwnerPane: PaneActionContext(
        id: "browser", index: 1, kind: .browser, title: "browser"),
      selectedPane: PaneActionContext(id: "browser", index: 1, kind: .browser, title: "browser"),
      deliveryTargetPane: PaneActionContext(
        id: "pane", index: 0, kind: paneKind, title: "Terminal",
        remoteCWD: "/captured-cwd", resolvedTerminalContext: resolved), composerFocused: true)
  }
}

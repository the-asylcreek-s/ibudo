import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct RemoteToolActionSwiftPMTests {
  private let now = Date(timeIntervalSince1970: 1000)

  @Test func ownerToolDeadlineIgnoresWallClockChanges() {
    let clockNow = ContinuousClock.now
    let expiry = clockNow + .seconds(3)
    let snapshot = RemoteToolProviderSnapshot(
      address: .init(remoteCapabilitySessionID: "pty", paneContentID: "pane", connectionGeneration: "epoch"),
      revision: 1, registrations: [], receivedAt: now, expiresAt: expiry)
    #expect(snapshot.isFresh(at: .distantPast, clockNow: clockNow))
    #expect(snapshot.isFresh(at: .distantFuture, clockNow: clockNow))
    #expect(!snapshot.isFresh(at: now, clockNow: expiry))
  }

  @Test func rejectsExpiredAndCrossPaneContext() {
    let request = openRequest(path: "/work/file")
    #expect(RemoteToolActions.action(request, context: context(), now: now) != nil)
    #expect(
      RemoteToolActions.action(request, context: context(), now: now.addingTimeInterval(16)) == nil)
    #expect(RemoteToolActions.action(request, context: context(pane: "other"), now: now) == nil)
    #expect(RemoteToolActions.action(request, context: context(kind: .terminal), now: now) == nil)
  }

  @Test func unopenedAbsoluteRemotePathsCanOpen() {
    #expect(
      RemoteToolActions.action(openRequest(path: "/work/file"), context: context(), now: now) != nil
    )
    #expect(
      RemoteToolActions.action(openRequest(path: "/outside/file"), context: context(), now: now)?
        .absoluteRemotePath == "/outside/file")
    #expect(
      RemoteToolActions.action(openRequest(path: "file:///work/file"), context: context(), now: now)
        == nil)
    #expect(RemoteToolActions.action(openRequest(path: "/"), context: context(), now: now) == nil)
  }

  @Test(arguments: [
    (RemoteToolHelperFailureCode.staleToolIdentity, "Neovim in this pane changed or exited. Try again."),
    (.invalidToolTarget, "Neovim in this pane is no longer reachable."),
    (.toolActionFailed, "Neovim didn't open the file."),
  ])
  @MainActor
  func nvimActionReportsServerAndHelperFailures(code: RemoteToolHelperFailureCode, message: String)
    async throws
  {
    let errors: [any Error] = [
      ServerServiceError.remote(code: code.rawValue, message: "server detail"),
      RemoteToolBridgeError.helperRejected(code),
    ]
    for error in errors {
      let descriptors = RemoteToolActions.descriptors { _ in throw error }
      let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: descriptors))
      let result = try await dispatcher.dispatchAsync(
        openRequest(path: "/outside/file"), context: context(receivedAt: Date()))
      guard case .failed(let failure) = result else {
        Issue.record("Expected a Neovim action failure, got \(result)")
        continue
      }
      #expect(failure.message == message)
      #expect(failure.diagnostic.diagnosticCode == code.rawValue)
    }
  }

  @Test func nvimOpenModesAreExplicitAndAllowlisted() {
    for mode in [RemoteNvimOpenMode.currentWindow, .verticalSplit, .horizontalSplit] {
      let request = ActionRequest(
        id: RemoteToolActions.openNvim,
        payload: [
          "registration_id": .string("registration"), "remote_path": .string("/work/file"),
          "open_mode": .string(mode.rawValue),
        ])
      #expect(RemoteToolActions.action(request, context: context(), now: now)?.openMode == mode)
    }
    let request = ActionRequest(
      id: RemoteToolActions.openNvim,
      payload: [
        "registration_id": .string("registration"), "remote_path": .string("/work/file"),
        "open_mode": .string("execute"),
      ])
    #expect(RemoteToolActions.action(request, context: context(), now: now) == nil)
  }

  @Test func remoteDescriptorsHaveNoSynchronousTransportOrGenericMethod() throws {
    let descriptors = RemoteToolActions.descriptors { _ in }
    #expect(descriptors.count == 2)
    let registry = try ActionRegistry(descriptors: descriptors)
    #expect(!registry.contains(id: "tool.remote.move"))
    #expect(!registry.contains(id: "action.run"))
    for descriptor in descriptors {
      #expect(descriptor.asyncHandler != nil)
      #expect(
        descriptor.handler(openRequest(path: "/work/file"), context(), .none)
          == .unavailable(RemoteToolActions.unavailable))
    }
  }

  @Test func diagnosticsContainOnlyBoundedRemoteBridgeStatus() {
    let formatted = ShellActionContextFormatter.format(context())
    #expect(
      formatted.contains("remote_bridge: status=stale tools=nvim count=1 selected=none"))
    for privateValue in ["/work", "registration", "instance", "connection-secret"] {
      #expect(!formatted.contains(privateValue))
    }
  }

  @Test func tmuxSelectionRequiresRegisteredTarget() {
    var captured = context()
    var resolved = captured.deliveryTargetPane!.resolvedTerminalContext!
    let snapshot = resolved.remoteTools!
    let registration = RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: snapshot.address, toolKind: .tmux,
        toolInstanceID: "tmux", toolGeneration: 1),
      registrationID: "registration", registrationGeneration: 1, capabilityID: "capability",
      tmux: RemoteTmuxIdentity(
        serverID: "server", sessionID: "$1", windowID: "@1", paneID: "%1",
        targets: [RemoteTmuxTarget(kind: .pane, id: "%2", name: "Editor")]),
      capabilities: ["tmux.select"])
    resolved.remoteTools = RemoteToolProviderSnapshot(
      address: snapshot.address, revision: 2,
      registrations: [registration], receivedAt: now)
    captured.deliveryTargetPane = PaneActionContext(
      id: PaneContentID("pane"), index: 0,
      kind: .sshTerminal, title: "SSH", resolvedTerminalContext: resolved)
    let valid = ActionRequest(
      id: RemoteToolActions.selectTmux,
      payload: [
        "registration_id": .string("registration"), "target_kind": .string("pane"),
        "target_id": .string("%2"),
      ])
    let invalid = ActionRequest(
      id: RemoteToolActions.selectTmux,
      payload: [
        "registration_id": .string("registration"), "target_kind": .string("pane"),
        "target_id": .string("%3"),
      ])
    #expect(RemoteToolActions.action(valid, context: captured, now: now)?.targetID == "%2")
    #expect(RemoteToolActions.action(invalid, context: captured, now: now) == nil)
  }

  @Test func preflightRenewsHeartbeatWithoutRetargetingRegistration() throws {
    let request = openRequest(path: "/work/file")
    let later = now.addingTimeInterval(30)
    let captured = context()
    #expect(RemoteToolActions.action(request, context: captured, now: later) == nil)
    let refreshed = try #require(
      RemoteToolActions.refreshedContext(
        for: request, captured: captured, current: context(receivedAt: later), now: later))
    #expect(RemoteToolActions.action(request, context: refreshed, now: later) != nil)
    #expect(
      RemoteToolActions.refreshedContext(
        for: request, captured: captured,
        current: context(generation: 2, receivedAt: later), now: later) == nil)
    #expect(
      RemoteToolActions.refreshedContext(
        for: request, captured: captured,
        current: context(pane: "other", receivedAt: later), now: later) == nil)
  }

  @Test func samePathWithDifferentToolGenerationChangesActionContextIdentity() {
    #expect(context(generation: 1) != context(generation: 2))
  }

  private func openRequest(path: String) -> ActionRequest {
    ActionRequest(
      id: RemoteToolActions.openNvim,
      payload: ["registration_id": .string("registration"), "remote_path": .string(path)])
  }

  private func context(
    pane: String = "pane", kind: PaneKind = .sshTerminal,
    generation: UInt64 = 1, receivedAt: Date? = nil
  ) -> ActionContextSnapshot {
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "session",
      paneContentID: "pane", connectionGeneration: "connection")
    let registration = RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: session, toolKind: .nvim,
        toolInstanceID: "instance", toolGeneration: generation),
      registrationID: "registration", registrationGeneration: 1, capabilityID: "capability",
      cwd: "/work", capabilities: ["nvim.open"], currentFile: "/work/file")
    let snapshot = RemoteToolProviderSnapshot(
      address: session, revision: 1,
      registrations: [registration], receivedAt: receivedAt ?? now)
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: WorkspaceID("workspace"),
      workspaceTabID: WorkspaceTabID("tab"), paneContentID: PaneContentID(pane),
      paneKind: kind, resolvedAt: receivedAt ?? now, remoteTools: snapshot, cwdSource: .nvimPlugin)
    return ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: PaneContentID(pane),
        index: 0, kind: kind, title: "SSH", remoteCWD: "/work", resolvedTerminalContext: resolved))
  }
}

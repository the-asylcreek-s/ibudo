import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
final class SSHRemoteCWDCompositionBindingTests: XCTestCase {
  func testRegistryAppliesRemoteCWDOnlyToExactOwningPaneAndRefreshesProjections() throws {
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [] })
    var actionContextRefreshes = 0
    var sshProjectionRefreshes = 0
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profileRuntime,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceProjectionInvalidationObserver: { actionContextRefreshes += 1 },
      workspaceIDGenerator: .deterministic(prefix: "workspace"),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let observation = profileRuntime.addObserver(for: [.paneProjection]) {
      sshProjectionRefreshes += 1
    }
    defer { observation.cancel() }
    let first = try replaceSelectedPaneWithSSH(in: runtime, host: "first.example")
    XCTAssertEqual(runtime.workspaceStore.createWorkspace(name: "Second"), .created("workspace-1"))
    let second = try replaceSelectedPaneWithSSH(in: runtime, host: "second.example")
    runtime.refreshSSHProfilePaneProjection()
    profileRuntime.publishPaneProjection([])
    actionContextRefreshes = 0
    sshProjectionRefreshes = 0

    let registry = runtime.terminalRuntimeRegistry
    let authority = try authoritativeBinding(for: first.pane.id)
    registry.sshRemoteCWDBindings[first.pane.id] = authority.binding
    registry.sshRemoteCapabilityGenerations[first.pane.id] = authority.capabilityGeneration
    registry.sshRemoteCapabilitySnapshots[first.pane.id] = authority.ready
    let current = try cwdSnapshot(
      paneContentID: first.pane.id,
      binding: authority.binding,
      capabilityGeneration: authority.capabilityGeneration,
      sessionID: authority.sessionID,
      path: "/srv/current"
    )

    registry.applySSHRemoteCWDSnapshot(
      transition(
        paneContentID: first.pane.id,
        binding: authority.binding,
        capabilityGeneration: authority.capabilityGeneration,
        sessionID: authority.sessionID,
        revision: 1,
        snapshot: current
      ),
      paneContentID: first.pane.id,
      binding: authority.binding,
      generation: authority.capabilityGeneration
    )

    let updated = try sshContext(first.store, paneID: first.pane.id)
    XCTAssertEqual(updated.reportedRemoteCWD?.path, "/srv/current")
    XCTAssertEqual(updated.requestedRemoteCWD, first.context.requestedRemoteCWD)
    XCTAssertEqual(updated.titleMetadata, first.context.titleMetadata)
    XCTAssertEqual(updated.processState, first.context.processState)
    XCTAssertEqual(try sshContext(second.store, paneID: second.pane.id), second.context)
    XCTAssertEqual(actionContextRefreshes, 1)
    XCTAssertEqual(sshProjectionRefreshes, 1)

    actionContextRefreshes = 0
    sshProjectionRefreshes = 0
    for invalid in invalidTransitions(
      paneContentID: first.pane.id,
      authority: authority,
      snapshot: current
    ) {
      registry.applySSHRemoteCWDSnapshot(
        invalid.transition,
        paneContentID: invalid.boundPaneID,
        binding: invalid.binding,
        generation: invalid.generation
      )
    }
    XCTAssertEqual(
      try sshContext(first.store, paneID: first.pane.id).reportedRemoteCWD, current.location)
    XCTAssertNil(try sshContext(second.store, paneID: second.pane.id).reportedRemoteCWD)
    XCTAssertEqual(actionContextRefreshes, 0)
    XCTAssertEqual(sshProjectionRefreshes, 0)

    profileRuntime.publishPaneProjection([])
    sshProjectionRefreshes = 0
    registry.applySSHRemoteCWDSnapshot(
      transition(
        paneContentID: first.pane.id,
        binding: authority.binding,
        capabilityGeneration: authority.capabilityGeneration,
        sessionID: authority.sessionID,
        revision: 2,
        snapshot: nil
      ),
      paneContentID: first.pane.id,
      binding: authority.binding,
      generation: authority.capabilityGeneration
    )
    XCTAssertNil(try sshContext(first.store, paneID: first.pane.id).reportedRemoteCWD)
    XCTAssertEqual(actionContextRefreshes, 1)
    XCTAssertEqual(sshProjectionRefreshes, 1)
  }

  func testSSHFilesGitAndPaletteUseNeovimDirectory() async throws {
    let client = ServerServiceClient(transport: FilesOwnerFixture(replies: []))
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .server(ServerFilesService(client: client)), configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil })
    let pane = try replaceSelectedPaneWithSSH(in: runtime, host: "first.example").pane
    let authority = try authoritativeBinding(for: pane.id)
    let registry = runtime.terminalRuntimeRegistry
    let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane.id)
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    let binding = SSHRemoteCWDProcessBinding(
      processGeneration: process.generation, channel: authority.binding.channel,
      launchIdentity: authority.binding.launchIdentity, capabilityEnvironment: [:],
      managedResource: resource)
    registry.sshRemoteCWDBindings[pane.id] = binding
    registry.sshRemoteCapabilityGenerations[pane.id] = authority.capabilityGeneration
    registry.applySSHRemoteCapabilitySnapshot(authority.ready)

    func report(_ root: String, revision: UInt64) throws {
      let cwd = try cwdSnapshot(
        paneContentID: pane.id, binding: binding, capabilityGeneration: authority.capabilityGeneration,
        sessionID: authority.sessionID, path: root)
      registry.applySSHRemoteCWDSnapshot(
        transition(
          paneContentID: pane.id, binding: binding, capabilityGeneration: authority.capabilityGeneration,
          sessionID: authority.sessionID, revision: revision, snapshot: cwd),
        paneContentID: pane.id, binding: binding, generation: authority.capabilityGeneration)
    }
    try report("/srv/first", revision: 1)
    let address = RemoteToolSessionAddress(
      remoteCapabilitySessionID: authority.sessionID, paneContentID: pane.id.rawValue,
      connectionGeneration: "generation")
    func publishNvim(cwd: String, revision: UInt64) {
      let registration = RemoteToolRegistration(
        address: RemoteToolContextAddress(
          session: address, toolKind: .nvim, toolInstanceID: "nvim", toolGeneration: 1),
        registrationID: "registered-nvim", registrationGeneration: 1, capabilityID: "capability",
        cwd: cwd, capabilities: ["nvim.open"], buffers: [cwd + "/notes.txt"])
      registry.applyRemoteToolSnapshot(
        RemoteToolProviderSnapshot(
          address: address, revision: revision, registrations: [registration], receivedAt: Date()),
        revision: revision, for: pane.id, generation: authority.capabilityGeneration)
    }
    let firstRead = expectation(description: "SSH search arrived at first nvim CWD")
    firstRead.assertForOverFulfill = false
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    let sessionID = authority.sessionID
    registry.bindManagedSSHFilesRequest { owner, session, payload in
      XCTAssertEqual(owner, resource)
      XCTAssertEqual(session, sessionID)
      let request = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: String])
      if request["method"] == "fs.list" {
        return RemoteCapabilityFrame(
          protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "list"), sequence: 1,
          messageKind: .response, payload: Data(#"{"entries":[]}"#.utf8))
      }
      XCTAssertEqual(request["method"], "fs.search")
      XCTAssertEqual(request["query"], "notes.txt")
      let root = try XCTUnwrap(request["root"])
      XCTAssertEqual(request["path"], root)
      if root == "/nvim/first" {
        firstRead.fulfill()
        for await _ in gate.stream {}
      }
      let data = try JSONSerialization.data(
        withJSONObject: ["paths": [root + "/notes.txt"], "limited": root == "/nvim/second"])
      return RemoteCapabilityFrame(
        protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "search"), sequence: 1,
        messageKind: .response, payload: data)
    }
    let palette = runtime.commandPaletteController
    palette.open(context: runtime.currentActionContextSnapshot(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("notes.txt")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/srv/first/notes.txt"])
    try report("/srv/second", revision: 2)
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/srv/second/notes.txt"])

    publishNvim(cwd: "/nvim/first", revision: 1)
    XCTAssertFalse(palette.flatRows.contains { $0.primaryAction.actionID == RemoteToolActions.openNvim })
    await fulfillment(of: [firstRead], timeout: 2)
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "Searching…")
    publishNvim(cwd: "/nvim/second", revision: 2)
    gate.continuation.finish()
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.results.sections.map(\.title), ["Files"])
    XCTAssertEqual(
      palette.renderModel.feedback, "Search stopped early in /nvim/second. Open a project folder to search everything.")
    let gitService = ServerSSHService(client: client)
    registry.bindManagedSSHGitTransport { resource, sessionID, receipt in
      ServerSSHGitTransport(
        service: gitService, connection: .init(resource: resource, sessionID: sessionID), receipt: receipt)
    }
    let context = runtime.currentActionContextSnapshot()
    let workspaceID = try XCTUnwrap(context.workspace?.id)
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let gitTarget = runtime.gitFocusedRepoRuntimeStore.target(
      from: context, workspaceID: workspaceID, workspaceTabID: tabID)
    XCTAssertEqual(gitTarget?.localCWD, "/nvim/second")
    XCTAssertEqual(gitTarget?.cwdSource, .nvimPlugin)

    _ = runtime.selectedWorkspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    let root = runtime.fileTreePanelPresentation().state.rootContext
    XCTAssertEqual(root?.rootPath, "/nvim/second")
    XCTAssertEqual(root?.isRemote, true)

    let row = try XCTUnwrap(palette.flatRows.first)
    let path = "/nvim/second/notes.txt"
    XCTAssertEqual(palette.flatRows.map(\.title), ["notes.txt"])
    XCTAssertEqual(row.subtitle, path)
    XCTAssertEqual(row.primaryAction.title, "Open Preview")
    XCTAssertEqual(
      row.secondaryActions.map(\.title),
      ["Open in nvim - Current Window", "Open in nvim - Vertical Split"])
    for (action, mode) in zip(row.secondaryActions, [RemoteNvimOpenMode.currentWindow, .verticalSplit]) {
      XCTAssertEqual(action.actionID, RemoteToolActions.openNvim)
      XCTAssertEqual(action.payload?["registration_id"], .string("registered-nvim"))
      XCTAssertEqual(action.payload?["remote_path"], .string(path))
      XCTAssertEqual(action.payload?["open_mode"], .string(mode.rawValue))
    }
    var openedPreview: RemoteFileLocation?
    runtime.openToolSSHPreviewAsync = { location, _, _ in
      openedPreview = location
      return .succeeded
    }
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertEqual(openedPreview?.path, path)
    XCTAssertEqual(openedPreview?.rootPath, "/nvim/second")
    XCTAssertEqual(openedPreview?.sourcePaneContentID, pane.id)
  }

  private func replaceSelectedPaneWithSSH(
    in runtime: IbudoRuntime,
    host: String
  ) throws -> (store: WorkspaceTabStore, pane: PaneContentRecord, context: SSHTerminalPaneContext) {
    let store = runtime.selectedWorkspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let original = try XCTUnwrap(tab.paneContents.first)
    let context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: host),
      requestedRemoteCWD: RemoteLocation(authority: host, path: "/requested", trust: .requested),
      processState: .running,
      titleMetadata: TerminalTitleMetadata(programTitle: "preserved-title")
    )
    let pane = PaneContentRecord(
      id: original.id,
      displayIndex: original.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: context,
      fallbackTitle: "ssh \(host)"
    )
    _ = store.replacePaneContent(original.id, with: pane, in: tab.id)
    return (store, pane, context)
  }

  private func authoritativeBinding(for paneContentID: PaneContentID) throws -> (
    binding: SSHRemoteCWDProcessBinding,
    capabilityGeneration: SSHCapabilityConnectionGeneration,
    sessionID: String,
    ready: SSHRemoteCapabilitySnapshot
  ) {
    let processGeneration = SSHProcessGeneration()
    let capabilityGeneration = SSHCapabilityConnectionGeneration()
    let sessionID = "current-session"
    let identity = SSHPaneLaunchIdentity.testProfile(address: "first.example")
    let binding = SSHRemoteCWDProcessBinding(
      processGeneration: processGeneration,
      channel: SSHRemoteCWDChannel(),
      launchIdentity: identity,
      capabilityEnvironment: [:]
    )
    var ready = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: capabilityGeneration
    )
    for event in [
      SSHRemoteCapabilityEvent.evaluationStarted(
        paneContentID: paneContentID, generation: capabilityGeneration),
      .probeStarted(paneContentID: paneContentID, generation: capabilityGeneration),
      .bootstrapStarted(paneContentID: paneContentID, generation: capabilityGeneration),
      .helperStartBegan(paneContentID: paneContentID, generation: capabilityGeneration),
    ] {
      ready = try XCTUnwrap(SSHRemoteCapabilityReducer.reduce(ready, event: event))
    }
    ready = try XCTUnwrap(
      SSHRemoteCapabilityReducer.reduce(
        ready,
        event: .becameReady(
          paneContentID: paneContentID,
          generation: capabilityGeneration,
          sessionID: sessionID,
          summary: try SSHRemoteCapabilitySessionSummary(
            protocolCategory: .version1,
            helperVersionCategory: .bundledCompatible,
            capabilities: [.control, .filesystemTransport, .remoteToolIngress]
          )
        )
      )
    )
    return (binding, capabilityGeneration, sessionID, ready)
  }

  private func cwdSnapshot(
    paneContentID: PaneContentID,
    binding: SSHRemoteCWDProcessBinding,
    capabilityGeneration: SSHCapabilityConnectionGeneration,
    sessionID: String,
    path: String
  ) throws -> SSHRemoteCWDSnapshot {
    let reduction = SSHRemoteCWDReducer.reduce(
      nil,
      event: SSHRemoteCWDReducerEvent(
        authentication: .authenticated,
        report: SSHRemoteCWDReportInput(
          reporterInstanceID: try SSHRemoteCWDReporterInstanceID("reporter"),
          reportSequence: 0,
          shell: .zsh,
          path: path
        ),
        paneContentID: paneContentID,
        processGeneration: binding.processGeneration,
        capabilityConnectionGeneration: capabilityGeneration,
        remoteCapabilitySessionID: sessionID,
        launchIdentity: binding.launchIdentity
      )
    )
    return try XCTUnwrap(reduction.state?.snapshot)
  }

  private func transition(
    paneContentID: PaneContentID,
    binding: SSHRemoteCWDProcessBinding,
    capabilityGeneration: SSHCapabilityConnectionGeneration,
    sessionID: String,
    revision: UInt64,
    snapshot: SSHRemoteCWDSnapshot?
  ) -> SSHRemoteCWDStoreTransition {
    SSHRemoteCWDStoreTransition(
      revision: revision,
      paneContentID: paneContentID,
      processGeneration: binding.processGeneration,
      capabilityGeneration: capabilityGeneration,
      remoteCapabilitySessionID: sessionID,
      channel: binding.channel!,
      launchIdentity: binding.launchIdentity,
      snapshot: snapshot,
      diagnostic: snapshot == nil ? .cleared : .accepted
    )
  }

  private func invalidTransitions(
    paneContentID: PaneContentID,
    authority: (
      binding: SSHRemoteCWDProcessBinding,
      capabilityGeneration: SSHCapabilityConnectionGeneration,
      sessionID: String,
      ready: SSHRemoteCapabilitySnapshot
    ),
    snapshot: SSHRemoteCWDSnapshot
  ) -> [(
    transition: SSHRemoteCWDStoreTransition, boundPaneID: PaneContentID,
    binding: SSHRemoteCWDProcessBinding, generation: SSHCapabilityConnectionGeneration
  )] {
    let wrongBinding = SSHRemoteCWDProcessBinding(
      processGeneration: SSHProcessGeneration(),
      channel: authority.binding.channel,
      launchIdentity: authority.binding.launchIdentity,
      capabilityEnvironment: [:]
    )
    return [
      (
        transition(
          paneContentID: "missing", binding: authority.binding,
          capabilityGeneration: authority.capabilityGeneration, sessionID: authority.sessionID,
          revision: 2, snapshot: snapshot), paneContentID, authority.binding,
        authority.capabilityGeneration
      ),
      (
        transition(
          paneContentID: paneContentID, binding: wrongBinding,
          capabilityGeneration: authority.capabilityGeneration, sessionID: authority.sessionID,
          revision: 2, snapshot: snapshot), paneContentID, authority.binding,
        authority.capabilityGeneration
      ),
      (
        transition(
          paneContentID: paneContentID, binding: authority.binding,
          capabilityGeneration: SSHCapabilityConnectionGeneration(), sessionID: authority.sessionID,
          revision: 2, snapshot: snapshot), paneContentID, authority.binding,
        authority.capabilityGeneration
      ),
      (
        transition(
          paneContentID: paneContentID, binding: authority.binding,
          capabilityGeneration: authority.capabilityGeneration, sessionID: "stale-session",
          revision: 2, snapshot: snapshot), paneContentID, authority.binding,
        authority.capabilityGeneration
      ),
      (
        transition(
          paneContentID: paneContentID, binding: authority.binding,
          capabilityGeneration: authority.capabilityGeneration, sessionID: authority.sessionID,
          revision: 1, snapshot: snapshot), paneContentID, authority.binding,
        authority.capabilityGeneration
      ),
    ]
  }

  private func sshContext(
    _ store: WorkspaceTabStore,
    paneID: PaneContentID
  ) throws -> SSHTerminalPaneContext {
    try XCTUnwrap(
      store.tabs.flatMap(\.paneContents).first { $0.id == paneID }?.sshTerminalContext
    )
  }
}

import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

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
    XCTAssertEqual(runtime.createWorkspace(name: "Second"), .created("workspace-1"))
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

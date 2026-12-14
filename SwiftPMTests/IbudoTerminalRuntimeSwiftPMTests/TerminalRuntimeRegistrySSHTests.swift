import AppKit
@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeRegistrySSHTests {
  @Test func capabilityTracesContainOnlyTypedBoundedFacts() throws {
    let sentinel = "SSH_REMOTE_CAPABILITY_FORBIDDEN_HOST_USER_PATH_ARGV_SECRET"
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: RecordingManagedSSHTerminalRuntimeAdapter(),
      traceRecorder: { traces.append($0) }
    )
    let request = managedSSHRequest(
      paneContentID: "ssh-capability-private-trace",
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: sentinel, username: sentinel))

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request)
    registry.destroy(request.paneContentID)

    let capabilityTraces = traces.filter { $0.name == "terminal.ssh.remote_capability_operation" }
    #expect(
      capabilityTraces.map { $0.metadataAttributes["ssh_capability_state"] } == ["ended"])
    let serialized = capabilityTraces.flatMap { trace in
      trace.attributes.flatMap { [$0.key, $0.value] }
    }.joined(separator: "|")
    #expect(!serialized.contains(sentinel))
    #expect(!capabilityTraces.flatMap { $0.attributes.keys }.contains { $0.contains("generation") })
  }

  @Test func legacyCloseRejectsLiveSSHWithoutCallingSignalCapableAdapterClose() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = managedSSHRequest(paneContentID: "ssh-legacy-close")

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request)
    let result = registry.close(request.paneContentID, reason: .userRequested)

    #expect(
      result
        == .failed(
          TerminalRuntimeFailure(
            code: .terminalRuntimeUnavailable,
            paneContentID: request.paneContentID
          )
        )
    )
    #expect(adapter.legacyCloseRequests.isEmpty)
    #expect(adapter.terminatedPaneContentIDs.isEmpty)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .pendingSurface)
  }

  @Test func acceptedPreflightIsInvalidatedWhenSSHProcessStateChanges() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    adapter.closePreflightResult = .notRunning("ssh-preflight-state-change")
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = managedSSHRequest(paneContentID: "ssh-preflight-state-change")

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("starting", for: request)
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .notRunning(request.paneContentID))
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    try registry.applyManagedSSH("connected", for: request)

    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .requiresConfirmation(prompt))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
    #expect(adapter.terminatedPaneContentIDs.isEmpty)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
  }

  @Test func userRequestedAcceptanceIsRepreflightedWhenIdentityIsUnchanged() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let request = managedSSHRequest(paneContentID: "ssh-safe-retry")
    adapter.closePreflightResult = .closed(request.paneContentID)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("starting", for: request)
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .closed(request.paneContentID))
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)

    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .requiresConfirmation(prompt))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
  }

  @Test func confirmedPreflightRemainsAcceptedForUnchangedRuntimeIdentity() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let request = managedSSHRequest(paneContentID: "ssh-confirmed-preflight-retry")
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request)
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .requiresConfirmation(prompt))
    adapter.closePreflightResult = .closed(request.paneContentID)
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userConfirmed(prompt.id))
        == .closed(request.paneContentID))
    adapter.closePreflightResult = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .closed(request.paneContentID))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
  }

  @Test func confirmationTokenIsRejectedWhenSSHProcessStateChanges() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let request = managedSSHRequest(paneContentID: "ssh-stale-confirmation")
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("starting", for: request)
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .requiresConfirmation(prompt))
    try registry.applyManagedSSH("connected", for: request)
    adapter.closePreflightResult = .closed(request.paneContentID)

    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userConfirmed(prompt.id))
        == .failed(
          .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
        ))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID])
    #expect(adapter.terminatedPaneContentIDs.isEmpty)
  }

  @Test func acceptedPreflightDoesNotCrossSSHGenerationReplacement() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let request = managedSSHRequest(paneContentID: "ssh-generation-replacement")
    let replacement = managedSSHRequest(
      paneContentID: request.paneContentID, generation: "generation-2")
    adapter.closePreflightResult = .notRunning(request.paneContentID)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("starting", for: request)
    let firstGeneration = try #require(registry.sshProcessSnapshot(for: request.paneContentID))
      .generation
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .notRunning(request.paneContentID))
    registry.destroy(request.paneContentID)
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)

    _ = registry.prepareManagedSSHTerminal(replacement)
    try registry.applyManagedSSH("starting", for: replacement)

    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.generation != firstGeneration)
    #expect(
      registry.preflightUserClose(request.paneContentID, reason: .userRequested)
        == .requiresConfirmation(prompt))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
  }

  @Test func acceptedLifecycleTransitionsEmitOnePrivacySafeTraceEach() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { traces.append($0) }
    let sentinel = "ssh-private-sentinel"
    let request = managedSSHRequest(
      paneContentID: "ssh-trace",
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: sentinel, username: sentinel))

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request)
    try registry.applyManagedSSH("lost", for: request, exitCode: 255)

    let processTraces = traces.filter { $0.metadataAttributes["ssh_process_state"] != nil }
    #expect(processTraces.map { $0.metadataAttributes["ssh_process_state"] } == ["running", "exited"])
    #expect(processTraces.allSatisfy { !$0.attributes.values.contains(sentinel) })
    #expect(processTraces.allSatisfy { !$0.attributes.keys.contains { $0.contains("generation") } })
  }

  @Test func replacementRejectsStaleGenerationCallbacks() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    adapter.prepareResult = .running("ssh-replacement")
    let request = managedSSHRequest(paneContentID: "ssh-replacement")
    let replacement = managedSSHRequest(
      paneContentID: request.paneContentID, generation: "generation-2")
    let oldGeneration = SSHProcessGeneration(managed: request.resource)
    let replacementGeneration = SSHProcessGeneration(managed: replacement.resource)

    _ = registry.prepareManagedSSHTerminal(request)
    registry.destroy(request.paneContentID)
    _ = registry.prepareManagedSSHTerminal(replacement)
    try registry.applyManagedSSH("authenticating", for: replacement)

    #expect(oldGeneration != replacementGeneration)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.generation == replacementGeneration)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .launching)
    #expect(
      registry.managedSSHSecretResource(
        to: request.paneContentID, expectedGeneration: oldGeneration, purpose: .loginPassword)
        == nil)
    #expect(
      registry.managedSSHSecretResource(
        to: request.paneContentID, expectedGeneration: replacementGeneration,
        purpose: .loginPassword) == replacement.resource)
  }

  @Test func terminalTextNeverChangesSSHProcessLifecycle() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = managedSSHRequest(paneContentID: "ssh-output")

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("starting", for: request)
    adapter.receiveTerminalOutput("Connected. Trust host? Authentication succeeded.")

    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .launching)
  }

  @Test func userClosePreflightNeverTerminatesAndCommitCancelsBeforeTermination() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = managedSSHRequest(paneContentID: "ssh-confirmed-close")
    let prompt = ActionConfirmationPrompt(
      id: "close-ssh-confirmed-close",
      title: "Close Terminal?",
      message: "This terminal is still running.",
      destructive: true
    )
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request)

    let requested = registry.preflightUserClose(
      request.paneContentID,
      reason: .userRequested
    )
    adapter.closePreflightResult = .closed(request.paneContentID)
    let confirmed = registry.preflightUserClose(
      request.paneContentID,
      reason: .userConfirmed(prompt.id)
    )

    #expect(requested == .requiresConfirmation(prompt))
    #expect(confirmed == .closed(request.paneContentID))
    #expect(adapter.terminatedPaneContentIDs.isEmpty)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)

    var acceptedOrder: [String] = []
    registry.bindSSHProcessTransitionHandler { _, snapshot in
      acceptedOrder.append(snapshot.state.rawValue)
    }
    adapter.onTerminate = { acceptedOrder.append("terminated") }
    #expect(registry.commitUserClose(request.paneContentID))

    #expect(acceptedOrder == ["cancelled", "terminated"])
    #expect(adapter.terminatedPaneContentIDs == [request.paneContentID])
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .cancelled)
  }

  @Test func exitBeforeAcceptedCancellationWinsAndTeardownNeverCancels() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let exitedRequest = managedSSHRequest(paneContentID: "ssh-exit-first")
    let teardownRequest = managedSSHRequest(paneContentID: "ssh-teardown")

    _ = registry.prepareManagedSSHTerminal(exitedRequest)
    try registry.applyManagedSSH("connected", for: exitedRequest)
    try registry.applyManagedSSH("disconnected", for: exitedRequest, exitCode: 0)
    adapter.closePreflightResult = .closed(exitedRequest.paneContentID)
    _ = registry.preflightUserClose(exitedRequest.paneContentID, reason: .userRequested)
    #expect(registry.commitUserClose(exitedRequest.paneContentID))

    _ = registry.prepareManagedSSHTerminal(teardownRequest)
    try registry.applyManagedSSH("connected", for: teardownRequest)
    registry.destroy(teardownRequest.paneContentID)

    #expect(registry.sshProcessSnapshot(for: exitedRequest.paneContentID)?.state == .exited)
    #expect(registry.sshProcessSnapshot(for: teardownRequest.paneContentID)?.state == .running)
  }

  /// A managed pane's capability ends through the reducer alone: the owner, not the viewer, runs the helper.
  @Test func managedPaneEndsCapabilityWithGenerationInvalidationAndNotification() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = managedSSHRequest(paneContentID: "ssh-capability-end")
    var notified: [SSHRemoteCapabilitySnapshot] = []
    registry.bindSSHRemoteCapabilityTransitionHandler { _, snapshot in notified.append(snapshot) }

    _ = registry.prepareManagedSSHTerminal(request)
    let generation = try #require(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation)
    registry.endSSHRemoteCapability(for: request.paneContentID)

    let ended = try #require(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID))
    #expect(ended.state == .ended)
    #expect(ended.generation == generation)
    #expect(generation.isEnded)
    #expect(notified.last?.state == .ended)
    #expect(registry.sshRemoteCapabilityGenerations[request.paneContentID] == nil)
  }
}

private func workspaceClosePrompt(for paneContentID: PaneContentID) -> ActionConfirmationPrompt {
  ActionConfirmationPrompt(
    id: "workspace-close-\(paneContentID.rawValue)",
    title: "Close terminal?",
    message: "A terminal is still running.",
    destructive: true
  )
}

func managedSSHResource(
  connection: String = "connection", generation: String = "generation"
) -> ServerSSHConnectionResource {
  ServerSSHConnectionResource(
    owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: connection,
    generation: generation, terminalID: "terminal", profileID: "profile", profileRevision: 1)
}

func managedSSHRequest(
  paneContentID: PaneContentID = "ssh-pane", generation: String = "generation",
  launchIdentity: SSHPaneLaunchIdentity = SSHPaneLaunchIdentity.testProfile(address: "example.com")
) -> ManagedSSHTerminalPreparationRequest {
  ManagedSSHTerminalPreparationRequest(
    workspaceTabID: "workspace", paneContentID: paneContentID, paneIndex: 0,
    launchIdentity: launchIdentity,
    resource: managedSSHResource(connection: paneContentID.rawValue, generation: generation),
    effectiveConfiguration: nil)
}

func managedSSHSnapshot(
  _ state: String, resource: ServerSSHConnectionResource, helper: String = "", exitCode: Int? = nil
) throws -> ServerSSHConnectionSnapshot {
  let closed = state == "disconnecting" || state == "disconnected"
  let exit = exitCode.map { ",\"exitCode\":\($0)" } ?? ""
  return try JSONDecoder().decode(
    ServerSSHConnectionSnapshot.self,
    from: Data(
      """
      {"resource":{"owner":{"serverID":"\(resource.owner.serverID)","epoch":"\(resource.owner.epoch)"},
      "connectionID":"\(resource.connectionID)","generation":"\(resource.generation)",
      "terminalID":"\(resource.terminalID)","profileID":"\(resource.profileID)",
      "profileRevision":\(resource.profileRevision)},
      "state":"\(state)","closed":\(closed)\(exit)\(helper)}
      """.utf8))
}

extension TerminalRuntimeRegistry {
  func applyManagedSSH(
    _ state: String, for request: ManagedSSHTerminalPreparationRequest, helper: String = "",
    exitCode: Int? = nil
  ) throws {
    applyManagedSSHConnection(
      try managedSSHSnapshot(state, resource: request.resource, helper: helper, exitCode: exitCode),
      for: request.paneContentID)
  }
}

@MainActor
final class RecordingManagedSSHTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  ManagedSSHTerminalRuntimeAdapter,
  TerminalLifecycleReportingAdapter,
  TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter
{
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  var managedPrepareRequests: [ManagedSSHTerminalPreparationRequest] = []
  var prepareResult: TerminalAdapterPrepareResult?
  var closePreflightResult: TerminalClosePolicyResult?
  var onTerminate: (() -> Void)?
  private(set) var legacyCloseRequests: [PaneContentID] = []
  private(set) var preflightedPaneContentIDs: [PaneContentID] = []
  private(set) var terminatedPaneContentIDs: [PaneContentID] = []
  private(set) var terminalOutput: [String] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation _: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult {
    managedPrepareRequests.append(request)
    return prepareResult ?? .prepared(request.paneContentID, state: .pendingSurface)
  }

  func receiveTerminalOutput(_ output: String) {
    terminalOutput.append(output)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView { NSView() }
  func focus(_ paneContentID: PaneContentID) {}
  func blur(_ paneContentID: PaneContentID) {}
  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    legacyCloseRequests.append(paneContentID)
    return .closed(paneContentID)
  }
  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    preflightedPaneContentIDs.append(paneContentID)
    return closePreflightResult ?? .closed(paneContentID)
  }
  func terminateChild(_ paneContentID: PaneContentID) {
    terminatedPaneContentIDs.append(paneContentID)
    onTerminate?()
  }
  func destroy(_ paneContentID: PaneContentID) {}
  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}

import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeRegistrySSHTests {
  @Test func freshPrepareAllocatesOneGenerationAndBeginsLaunching() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    var transitions: [SSHProcessLifecycleSnapshot] = []
    registry.bindSSHProcessTransitionHandler { _, snapshot in
      transitions.append(snapshot)
    }
    let request = sshLaunchRequest()

    let first = registry.prepareSSHTerminal(request)
    let firstSnapshot = try #require(registry.sshProcessSnapshot(for: request.paneContentID))
    let second = registry.prepareSSHTerminal(request)

    #expect(first.state == .pendingSurface)
    #expect(second == first)
    #expect(firstSnapshot.state == .launching)
    #expect(transitions.map(\.state) == [.notStarted, .launching])
    #expect(adapter.sshPrepareRequests.count == 1)
    let adapterRequest = try #require(adapter.sshPrepareRequests.first)
    let adapterGeneration: SSHProcessGeneration = adapterRequest.generation
    #expect(adapterGeneration == firstSnapshot.generation)
    #expect(adapterRequest.launchIdentity == request.launchIdentity)
  }

  @Test func surfaceRunningDoesNotProveSSHExecSucceeded() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-surface-only")

    _ = registry.prepareSSHTerminal(request)
    adapter.reportSurface(request.paneContentID, state: .running)

    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .running)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .launching)
  }

  @Test func execSuccessAdvancesOnlyTheMatchingGenerationToRunning() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-exec-success")

    _ = registry.prepareSSHTerminal(request)
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .execSucceeded
    )

    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
  }

  @Test func synchronousExecSuccessDuringPrepareIsNotOverwritten() {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    adapter.evidenceDuringPrepare = .execSucceeded
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-sync-exec")

    _ = registry.prepareSSHTerminal(request)

    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
  }

  @Test func legacyCloseRejectsLiveSSHWithoutCallingSignalCapableAdapterClose() {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    adapter.evidenceDuringPrepare = .execSucceeded
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-legacy-close")

    _ = registry.prepareSSHTerminal(request)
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
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    adapter.closePreflightResult = .notRunning("ssh-preflight-state-change")
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-preflight-state-change")

    _ = registry.prepareSSHTerminal(request)
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .notRunning(request.paneContentID))
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .execSucceeded
    )

    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .requiresConfirmation(prompt))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
    #expect(adapter.terminatedPaneContentIDs.isEmpty)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
  }

  @Test func userRequestedAcceptanceIsRepreflightedWhenIdentityIsUnchanged() {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let request = sshLaunchRequest(paneContentID: "ssh-safe-retry")
    adapter.closePreflightResult = .closed(request.paneContentID)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareSSHTerminal(request)
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .closed(request.paneContentID))
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)

    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .requiresConfirmation(prompt))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
  }

  @Test func confirmedPreflightRemainsAcceptedForUnchangedRuntimeIdentity() {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    adapter.evidenceDuringPrepare = .execSucceeded
    let request = sshLaunchRequest(paneContentID: "ssh-confirmed-preflight-retry")
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareSSHTerminal(request)
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .requiresConfirmation(prompt))
    adapter.closePreflightResult = .closed(request.paneContentID)
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userConfirmed(prompt.id))
      == .closed(request.paneContentID))
    adapter.closePreflightResult = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .closed(request.paneContentID))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
  }

  @Test func confirmationTokenIsRejectedWhenSSHProcessStateChanges() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let request = sshLaunchRequest(paneContentID: "ssh-stale-confirmation")
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareSSHTerminal(request)
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .requiresConfirmation(prompt))
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .execSucceeded
    )
    adapter.closePreflightResult = .closed(request.paneContentID)

    #expect(registry.preflightUserClose(request.paneContentID, reason: .userConfirmed(prompt.id))
      == .failed(
        .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
      ))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID])
    #expect(adapter.terminatedPaneContentIDs.isEmpty)
  }

  @Test func acceptedPreflightDoesNotCrossSSHGenerationReplacement() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let request = sshLaunchRequest(paneContentID: "ssh-generation-replacement")
    adapter.closePreflightResult = .notRunning(request.paneContentID)
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    _ = registry.prepareSSHTerminal(request)
    let firstGeneration = try #require(registry.sshProcessSnapshot(for: request.paneContentID))
      .generation
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .notRunning(request.paneContentID))
    registry.destroy(request.paneContentID)
    let prompt = workspaceClosePrompt(for: request.paneContentID)
    adapter.closePreflightResult = .requiresConfirmation(prompt)

    _ = registry.prepareSSHTerminal(request)

    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.generation != firstGeneration)
    #expect(registry.preflightUserClose(request.paneContentID, reason: .userRequested)
      == .requiresConfirmation(prompt))
    #expect(adapter.preflightedPaneContentIDs == [request.paneContentID, request.paneContentID])
  }

  @Test func genericSurfaceFailureDoesNotMutateSSHProcessState() {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-surface-failed")

    _ = registry.prepareSSHTerminal(request)
    adapter.reportSurface(
      request.paneContentID,
      state: .failed,
      failureCode: .terminalSurfaceCreationFailed
    )

    let snapshot = registry.sshProcessSnapshot(for: request.paneContentID)
    #expect(snapshot?.state == .launching)
  }

  @Test func generationTaggedSurfacePreparationFailureIsLaunchFailed() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-surface-evidence-failed")

    _ = registry.prepareSSHTerminal(request)
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .launchFailed(.surfacePreparationFailed)
    )

    let snapshot = registry.sshProcessSnapshot(for: request.paneContentID)
    #expect(snapshot?.state == .launchFailed)
    #expect(snapshot?.launchFailureCode == .surfacePreparationFailed)
  }

  @Test func adapterFailureWithoutProcessCallbackIsLaunchFailed() {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    adapter.prepareResult = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: "ssh-unavailable")
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-unavailable")

    _ = registry.prepareSSHTerminal(request)

    let snapshot = registry.sshProcessSnapshot(for: request.paneContentID)
    #expect(snapshot?.state == .launchFailed)
    #expect(snapshot?.launchFailureCode == .runtimeUnavailable)
  }

  @Test func acceptedLifecycleTransitionsEmitOnePrivacySafeTraceEach() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { traces.append($0) }
    let sentinel = "ssh-private-sentinel"
    let request = SSHTerminalPreparationRequest(
      workspaceTabID: "workspace",
      paneContentID: "ssh-trace",
      paneIndex: 0,
      launchIdentity: .manual(
        SSHHostIntent(rawHost: sentinel, requestedUser: sentinel)
      ),
      argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: [sentinel]),
      environment: ["SSH_PRIVATE": sentinel],
      profileID: sentinel
    )

    _ = registry.prepareSSHTerminal(request)
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .execSucceeded
    )
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .exited(
        status: .signaled(signal: 9),
        runtimeDurationNanos: 42
      )
    )

    let processTraces = traces.filter { $0.metadataAttributes["ssh_process_state"] != nil }
    #expect(
      processTraces.compactMap { $0.metadataAttributes["ssh_process_state"] }
        == ["not_started", "launching", "running", "exited"]
    )
    #expect(processTraces.last?.metadataAttributes["ssh_exit_disposition"] == "signaled")
    #expect(processTraces.last?.metadataAttributes["signal"] == "9")
    #expect(processTraces.last?.metadataAttributes["runtime_duration_ns"] == "42")
    #expect(processTraces.allSatisfy { !$0.attributes.values.contains(sentinel) })
    #expect(processTraces.allSatisfy { !$0.attributes.keys.contains { $0.contains("generation") } })
  }

  @Test func replacementRejectsStaleGenerationCallbacks() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-replacement")

    _ = registry.prepareSSHTerminal(request)
    let oldGeneration = try #require(adapter.sshPrepareRequests.last?.generation)
    registry.destroy(request.paneContentID)
    _ = registry.prepareSSHTerminal(request)
    let replacementGeneration = try #require(adapter.sshPrepareRequests.last?.generation)

    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: oldGeneration,
      evidence: .execSucceeded
    )

    #expect(oldGeneration != replacementGeneration)
    let snapshot = registry.sshProcessSnapshot(for: request.paneContentID)
    #expect(snapshot?.generation == replacementGeneration)
    #expect(snapshot?.state == .launching)
  }

  @Test(arguments: [
    (TerminalProcessExitStatus.exited(code: 17), SSHProcessExitDisposition.exitStatus(17)),
    (TerminalProcessExitStatus.signaled(signal: 9), SSHProcessExitDisposition.signal(9)),
    (TerminalProcessExitStatus.unknown, SSHProcessExitDisposition.unknown),
  ])
  func waitEvidencePreservesDispositionAndBoundsDuration(
    status: TerminalProcessExitStatus,
    expectedDisposition: SSHProcessExitDisposition
  ) throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(
      paneContentID: PaneContentID("ssh-wait-\(String(describing: status))")
    )

    _ = registry.prepareSSHTerminal(request)
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    adapter.reportProcessEvidence(request.paneContentID, generation: generation, evidence: .execSucceeded)
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .exited(status: status, runtimeDurationNanos: UInt64.max)
    )

    let snapshot = registry.sshProcessSnapshot(for: request.paneContentID)
    #expect(snapshot?.state == .exited)
    #expect(snapshot?.exitDisposition == expectedDisposition)
    #expect(snapshot?.runtimeDurationNanos == SSHProcessLifecycleLimits.maximumRuntimeDurationNanos)
  }

  @Test func missingWaitDurationRemainsUnknownAndDistinctFromZero() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let unknownDurationRequest = sshLaunchRequest(paneContentID: "ssh-wait-duration-unknown")
    let zeroDurationRequest = sshLaunchRequest(paneContentID: "ssh-wait-duration-zero")

    _ = registry.prepareSSHTerminal(unknownDurationRequest)
    let unknownGeneration = try #require(adapter.sshPrepareRequests.last?.generation)
    adapter.reportProcessEvidence(
      unknownDurationRequest.paneContentID,
      generation: unknownGeneration,
      evidence: .execSucceeded
    )
    adapter.reportProcessEvidence(
      unknownDurationRequest.paneContentID,
      generation: unknownGeneration,
      evidence: .exited(status: .exited(code: 0), runtimeDurationNanos: nil)
    )

    _ = registry.prepareSSHTerminal(zeroDurationRequest)
    let zeroGeneration = try #require(adapter.sshPrepareRequests.last?.generation)
    adapter.reportProcessEvidence(
      zeroDurationRequest.paneContentID,
      generation: zeroGeneration,
      evidence: .execSucceeded
    )
    adapter.reportProcessEvidence(
      zeroDurationRequest.paneContentID,
      generation: zeroGeneration,
      evidence: .exited(status: .exited(code: 0), runtimeDurationNanos: 0)
    )

    #expect(registry.sshProcessSnapshot(for: unknownDurationRequest.paneContentID)?.runtimeDurationNanos == nil)
    #expect(registry.sshProcessSnapshot(for: zeroDurationRequest.paneContentID)?.runtimeDurationNanos == 0)
  }

  @Test func terminalTextNeverChangesSSHProcessLifecycle() {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-output")

    _ = registry.prepareSSHTerminal(request)
    adapter.receiveTerminalOutput("Connected. Trust host? Authentication succeeded.")

    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .launching)
  }

  @Test func headlessAdapterSupportsDeterministicProcessEvidence() throws {
    let adapter = HeadlessTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-headless")

    let result = registry.prepareSSHTerminal(request)
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    adapter.reportSSHProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .execSucceeded
    )

    #expect(result.state == .pendingSurface)
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .pendingSurface)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
  }

  @Test func userClosePreflightNeverTerminatesAndCommitCancelsBeforeTermination() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = sshLaunchRequest(paneContentID: "ssh-confirmed-close")
    let prompt = ActionConfirmationPrompt(
      id: "close-ssh-confirmed-close",
      title: "Close Terminal?",
      message: "This terminal is still running.",
      destructive: true
    )
    adapter.closePreflightResult = .requiresConfirmation(prompt)
    _ = registry.prepareSSHTerminal(request)
    let generation = try #require(adapter.sshPrepareRequests.first?.generation)
    adapter.reportProcessEvidence(
      request.paneContentID,
      generation: generation,
      evidence: .execSucceeded
    )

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
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let exitedRequest = sshLaunchRequest(paneContentID: "ssh-exit-first")
    let teardownRequest = sshLaunchRequest(paneContentID: "ssh-teardown")

    _ = registry.prepareSSHTerminal(exitedRequest)
    let exitedGeneration = try #require(adapter.sshPrepareRequests.last?.generation)
    adapter.reportProcessEvidence(
      exitedRequest.paneContentID,
      generation: exitedGeneration,
      evidence: .execSucceeded
    )
    adapter.reportProcessEvidence(
      exitedRequest.paneContentID,
      generation: exitedGeneration,
      evidence: .exited(status: .exited(code: 0), runtimeDurationNanos: 1)
    )
    adapter.closePreflightResult = .closed(exitedRequest.paneContentID)
    _ = registry.preflightUserClose(exitedRequest.paneContentID, reason: .userRequested)
    #expect(registry.commitUserClose(exitedRequest.paneContentID))

    _ = registry.prepareSSHTerminal(teardownRequest)
    let teardownGeneration = try #require(adapter.sshPrepareRequests.last?.generation)
    adapter.reportProcessEvidence(
      teardownRequest.paneContentID,
      generation: teardownGeneration,
      evidence: .execSucceeded
    )
    registry.destroy(teardownRequest.paneContentID)

    #expect(registry.sshProcessSnapshot(for: exitedRequest.paneContentID)?.state == .exited)
    #expect(registry.sshProcessSnapshot(for: teardownRequest.paneContentID)?.state == .running)
  }
}

private func sshLaunchRequest(
  paneContentID: PaneContentID = "ssh-pane"
) -> SSHTerminalPreparationRequest {
  SSHTerminalPreparationRequest(
    workspaceTabID: "workspace",
    paneContentID: paneContentID,
    paneIndex: 0,
    launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
    argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"])
  )
}

private func workspaceClosePrompt(for paneContentID: PaneContentID) -> ActionConfirmationPrompt {
  ActionConfirmationPrompt(
    id: "workspace-close-\(paneContentID.rawValue)",
    title: "Close terminal?",
    message: "A terminal is still running.",
    destructive: true
  )
}

@MainActor
private final class RecordingProcessEvidenceSSHTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter,
  TerminalLifecycleReportingAdapter,
  SSHProcessEvidenceReportingAdapter,
  TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter
{
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  var prepareResult: TerminalAdapterPrepareResult?
  var evidenceDuringPrepare: SSHProcessEvidence?
  var closePreflightResult: TerminalClosePolicyResult?
  var onTerminate: (() -> Void)?
  private(set) var legacyCloseRequests: [PaneContentID] = []
  private(set) var preflightedPaneContentIDs: [PaneContentID] = []
  private(set) var terminatedPaneContentIDs: [PaneContentID] = []
  private(set) var terminalOutput: [String] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    if let evidenceDuringPrepare {
      sshProcessEvidenceHandler?(request.paneContentID, request.generation, evidenceDuringPrepare)
    }
    return prepareResult ?? .prepared(request.paneContentID, state: .pendingSurface)
  }

  func reportSurface(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    lifecycleHandler?(paneContentID, state, failureCode)
  }

  func reportProcessEvidence(
    _ paneContentID: PaneContentID,
    generation: SSHProcessGeneration,
    evidence: SSHProcessEvidence
  ) {
    sshProcessEvidenceHandler?(paneContentID, generation, evidence)
  }

  func receiveTerminalOutput(_ output: String) {
    terminalOutput.append(output)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView { NSView() }
  func focus(_ paneContentID: PaneContentID) {}
  func blur(_ paneContentID: PaneContentID) {}
  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason: TerminalCloseReason) -> TerminalClosePolicyResult {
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

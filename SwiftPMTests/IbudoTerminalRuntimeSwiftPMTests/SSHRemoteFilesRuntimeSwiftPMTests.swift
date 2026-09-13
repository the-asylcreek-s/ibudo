import Foundation
import Testing

@testable import IbudoCore
@testable import IbudoTerminalRuntime

@MainActor
@Suite struct SSHRemoteFilesRuntimeSwiftPMTests {
  @Test(arguments: [false, true])
  func focusABADiscardsLateSuccessAndFailure(fails: Bool) async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.runtime.waitForRequest()
    fixture.registry.focusedPaneContentID = "other"
    fixture.registry.focusedPaneContentID = fixture.target.paneContentID
    await fixture.runtime.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: ["process", "generation", "tool", "cwd", "expired", "unfocused"])
  func changedContextRejectsBeforeDispatch(change: String) async throws {
    let fixture = try Fixture()
    let registry = fixture.registry
    let pane = fixture.target.paneContentID
    switch change {
    case "process": _ = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    case "generation":
      registry.sshRemoteCapabilityGenerations[pane] = SSHCapabilityConnectionGeneration()
    case "tool": fixture.installTool(registrationGeneration: 2)
    case "cwd": fixture.installTool(cwd: "/elsewhere")
    case "expired": fixture.installTool(receivedAt: .distantPast)
    default: registry.focusedPaneContentID = nil
    }
    await #expect(throws: SSHRemoteFilesError.staleContext) {
      try await registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    #expect(await fixture.runtime.requests == 0)
  }

  @Test(arguments: [false, true])
  func projectionABADiscardsLateResult(fails: Bool) async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.runtime.waitForRequest()
    fixture.installTool(cwd: "/elsewhere")
    fixture.installTool()
    await fixture.runtime.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test(arguments: [SSHRemoteFilesError.deadline, .protocolFailure, .helperFailure])
  func shellProjectionClearBeforeDegradePreservesTransportFailure(error: SSHRemoteFilesError)
    async throws
  {
    let fixture = try Fixture()
    try fixture.useShellRoot()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.runtime.waitForRequest()
    fixture.registry.sshRemoteCWDSnapshots[fixture.target.paneContentID] = nil
    fixture.registry.sshRemoteCWDTransitionRevisions[fixture.target.paneContentID, default: 0] += 1
    await fixture.runtime.finish(error: error)
    await #expect(throws: error) { try await task.value }
    #expect(
      fixture.registry.sshRemoteCapabilitySnapshots[fixture.target.paneContentID]?.state == .ready)
  }

  @Test func shellProjectionClearStillRejectsLateReadFailure() async throws {
    let fixture = try Fixture()
    try fixture.useShellRoot()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.runtime.waitForRequest()
    fixture.registry.sshRemoteCWDSnapshots[fixture.target.paneContentID] = nil
    await fixture.runtime.finish(error: .readFailure(.notFound))
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @Test func acceptedResponseAndStableErrorsRemainTyped() async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.runtime.waitForRequest()
    await fixture.runtime.finish(fails: false)
    #expect(try await task.value == .list([]))
    #expect(
      SSHRemoteFilesContextValidation.error(RemoteCapabilityFrameValidationError.deadline)
        == .deadline)
    #expect(SSHRemoteFilesContextValidation.error(CancellationError()) == .cancelled)
    #expect(
      SSHRemoteFilesContextValidation.error(SSHRemoteCapabilityTransportError.transportClosed)
        == .helperFailure)
    #expect(
      SSHRemoteFilesContextValidation.error(RemoteCapabilityFrameValidationError.malformedFrame)
        == .protocolFailure)
  }

  @Test(arguments: [false, true])
  func toolReplacementDiscardsLateResult(fails: Bool) async throws {
    let fixture = try Fixture()
    let task = Task {
      try await fixture.registry.readRemoteFiles(target: fixture.target, request: fixture.request)
    }
    await fixture.runtime.waitForRequest()
    fixture.installTool(registrationGeneration: 2)
    await fixture.runtime.finish(fails: fails)
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
  }

  @MainActor private final class Fixture {
    let runtime = FilesRuntime()
    let registry: TerminalRuntimeRegistry
    var target: TerminalContextTarget
    let request = try! SSHRemoteFilesRequest(method: .list, root: "/project", path: "/project")
    init() throws {
      registry = TerminalRuntimeRegistry(
        adapter: HeadlessTerminalRuntimeAdapter(), sshRemoteCapabilityRuntime: runtime)
      let pane: PaneContentID = "files-pane"
      let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
      let generation = SSHCapabilityConnectionGeneration()
      registry.sshRemoteCWDBindings[pane] = .init(
        processGeneration: process.generation, channel: SSHRemoteCWDChannel(),
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")), capabilityEnvironment: [:])
      registry.sshRemoteCapabilityGenerations[pane] = generation
      var snapshot = SSHRemoteCapabilitySnapshot(paneContentID: pane, generation: generation)
      let summary = try SSHRemoteCapabilitySessionSummary(
        protocolCategory: .version1, helperVersionCategory: .bundledCompatible,
        capabilities: [.control, .filesystemTransport])
      let events: [SSHRemoteCapabilityEvent] = [
        .evaluationStarted(paneContentID: pane, generation: generation),
        .probeStarted(paneContentID: pane, generation: generation),
        .bootstrapStarted(paneContentID: pane, generation: generation),
        .helperStartBegan(paneContentID: pane, generation: generation),
        .becameReady(
          paneContentID: pane, generation: generation, sessionID: "session", summary: summary),
      ]
      for event in events {
        snapshot = try #require(SSHRemoteCapabilityReducer.reduce(snapshot, event: event))
      }
      registry.sshRemoteCapabilitySnapshots[pane] = snapshot
      let session = RemoteToolSessionAddress(
        remoteCapabilitySessionID: "session", paneContentID: pane.rawValue,
        connectionGeneration: "tools")
      let tool = RemoteToolContextAddress(
        session: session, toolKind: .nvim, toolInstanceID: "editor", toolGeneration: 1)
      target = TerminalContextTarget(
        locality: .remote, paneContentID: pane, cwdSource: .nvimPlugin, path: "/project",
        remoteConnectionGeneration: generation, remoteCapabilitySessionID: "session",
        remoteSession: session, remoteTool: tool, registrationGeneration: 1,
        localToolInstanceID: nil)
      registry.focusedPaneContentID = pane
      installTool()
    }
    func useShellRoot() throws {
      let binding = try #require(registry.sshRemoteCWDBindings[target.paneContentID])
      let event = SSHRemoteCWDReducerEvent(
        authentication: .authenticated,
        report: .init(
          reporterInstanceID: try SSHRemoteCWDReporterInstanceID("reporter"),
          reportSequence: 0, shell: .zsh, path: "/project"),
        paneContentID: target.paneContentID, processGeneration: binding.processGeneration,
        capabilityConnectionGeneration: target.remoteConnectionGeneration!,
        remoteCapabilitySessionID: target.remoteCapabilitySessionID!,
        launchIdentity: binding.launchIdentity)
      registry.sshRemoteCWDSnapshots[target.paneContentID] =
        try #require(SSHRemoteCWDReducer.reduce(nil, event: event).state?.snapshot)
      registry.sshRemoteCWDTransitionRevisions[target.paneContentID] = 1
      target = .init(
        locality: .remote, paneContentID: target.paneContentID, cwdSource: .sshRemote,
        path: "/project", remoteConnectionGeneration: target.remoteConnectionGeneration,
        remoteCapabilitySessionID: target.remoteCapabilitySessionID, remoteSession: nil,
        remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
    }

    func installTool(
      registrationGeneration: UInt64 = 1, cwd: String = "/project", receivedAt: Date = Date()
    ) {
      registry.remoteToolTransitionRevisions[target.paneContentID, default: 0] += 1
      registry.remoteToolSnapshots[target.paneContentID] = .init(
        address: target.remoteSession!, revision: 1,
        registrations: [
          .init(
            address: target.remoteTool!, registrationID: "registration",
            registrationGeneration: registrationGeneration, capabilityID: "cap", cwd: cwd)
        ], receivedAt: receivedAt)
    }
  }
}

private actor FilesRuntime: SSHRemoteCapabilityRuntimeManaging, SSHRemoteFilesRuntimeManaging {
  var requests = 0
  var continuation: CheckedContinuation<SSHRemoteFilesResponse, Error>?
  nonisolated func start(
    paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity, environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {}
  nonisolated func end(paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration)
    -> SSHRemoteCapabilitySnapshot
  {
    .init(paneContentID: paneContentID, generation: generation)
  }
  func readRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity
  ) async throws -> SSHRemoteFilesResponse {
    requests += 1
    return try await withCheckedThrowingContinuation { continuation = $0 }
  }
  func waitForRequest() async { while continuation == nil { await Task.yield() } }
  func finish(error: SSHRemoteFilesError) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
  func finish(fails: Bool) {
    if fails {
      continuation?.resume(throwing: SSHRemoteFilesError.helperFailure)
    } else {
      continuation?.resume(returning: .list([]))
    }
    continuation = nil
  }
}

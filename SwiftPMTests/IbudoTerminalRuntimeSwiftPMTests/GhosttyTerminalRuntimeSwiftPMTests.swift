import AppKit
import Darwin
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct GhosttyTerminalRuntimeSPMTests {
  @Test func realFactoryReportsExecSuccessAndWaitExitForMatchingGeneration() async throws {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-ssh-real-true")
    let request = sshProcessEvidencePreparationRequest(
      paneContentID: paneID,
      executable: "/usr/bin/true"
    )
    var states: [SSHProcessState] = []
    registry.bindSSHProcessTransitionHandler { _, snapshot in
      states.append(snapshot.state)
    }

    _ = registry.prepareSSHTerminal(request)
    adapter.terminalDidAttachSurface(paneID)

    #expect(states.prefix(3) == [.notStarted, .launching, .running])
    for _ in 0..<100 where registry.sshProcessSnapshot(for: paneID)?.state != .exited {
      try await Task.sleep(for: .milliseconds(10))
    }
    let snapshot = try #require(registry.sshProcessSnapshot(for: paneID))
    #expect(snapshot.state == .exited)
    #expect(snapshot.exitDisposition == .exitStatus(0))
    #expect(states == [.notStarted, .launching, .running, .exited])
  }

  @Test func realFactoryReportsMissingExecutableAsLaunchFailedBeforeRunning() throws {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-ssh-real-missing")
    let request = sshProcessEvidencePreparationRequest(
      paneContentID: paneID,
      executable: "/definitely/missing/ibudo-ssh-test"
    )
    var states: [SSHProcessState] = []
    registry.bindSSHProcessTransitionHandler { _, snapshot in
      states.append(snapshot.state)
    }

    _ = registry.prepareSSHTerminal(request)
    adapter.terminalDidAttachSurface(paneID)

    let snapshot = try #require(registry.sshProcessSnapshot(for: paneID))
    #expect(snapshot.state == .launchFailed)
    #expect(snapshot.launchFailureCode == .executableUnavailable)
    #expect(states == [.notStarted, .launching, .launchFailed])
  }

  @Test func failedExecReapingWaitsOffMainAndCompletes() async throws {
    let observations = AsyncStream<Bool>.makeStream()
    let reaper = SSHChildProcessReaper(waitForChild: { pid in
      let didWaitOnMain = Thread.isMainThread
      let status = SSHChildProcessReaper.waitUsingWaitPID(pid)
      observations.continuation.yield(didWaitOnMain)
      return status
    })
    let factory = FoundationSSHTerminalSessionFactory(childProcessReaper: reaper)
    let terminalSession = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
    let outputBridge = BoundedSSHTerminalOutputBridge(deliver: { _ in true })
    let request = SSHTerminalLaunchRequest(
      workspaceTabID: "tab-ssh-off-main-reap",
      paneContentID: "pane-ssh-off-main-reap",
      paneIndex: 0,
      launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
      argv: SSHInvocation(executable: "/definitely/missing/ibudo-ssh-test", arguments: []),
      generation: SSHProcessGeneration()
    )

    do {
      _ = try factory.startSession(
        for: request,
        terminalSession: terminalSession,
        outputBridge: outputBridge,
        onExec: {},
        onExit: { _ in }
      )
      Issue.record("Expected missing executable launch failure")
    } catch let error as SSHSessionLaunchError {
      #expect(error.code == .executableUnavailable)
    }

    var iterator = observations.stream.makeAsyncIterator()
    #expect(await iterator.next() == false)
    observations.continuation.finish()
  }

  @Test func execErrorPipeWriterRetriesEINTRAndPartialWrites() {
    var requestedByteCounts: [Int] = []
    var callCount = 0

    let wroteAllBytes = SSHExecErrorPipeWriter.write(ENOENT, to: -1) { _, _, byteCount in
      requestedByteCounts.append(byteCount)
      callCount += 1
      switch callCount {
      case 1:
        errno = EINTR
        return -1
      case 2:
        return 1
      default:
        return byteCount
      }
    }

    #expect(wroteAllBytes)
    #expect(requestedByteCounts == [
      MemoryLayout<Int32>.size,
      MemoryLayout<Int32>.size,
      MemoryLayout<Int32>.size - 1,
    ])
  }

  @Test func surfaceDetachDoesNotChangeRunningSSHProcessEvidence() {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(sshSessionFactory: factory)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-ssh-process-detach")

    _ = registry.prepareSSHTerminal(sshProcessEvidencePreparationRequest(paneContentID: paneID))
    adapter.terminalDidAttachSurface(paneID)
    adapter.terminalDidDetachSurface(paneID)

    #expect(registry.sshProcessSnapshot(for: paneID)?.state == .running)
    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
  }

  @Test func testGhosttySPMAdapterDelaysSSHStartUntilSurfaceAttach() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh")
    let request = SSHTerminalLaunchRequest(
      workspaceTabID: "tab-ssh",
      paneContentID: paneID,
      paneIndex: 1,
      launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
      argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
      environment: ["TERM": "xterm-256color"],
      profileID: "ssh-default",
      generation: SSHProcessGeneration()
    )

    let result = adapter.prepareSSHTerminal(request)

    #expect(result == .prepared(paneID, state: .pendingSurface))
    #expect(factory.startRequests == [])
    #expect(factory.startedSessions.isEmpty)
    XCTAssertEqual(
      adapter.hostView(for: paneID).accessibilityIdentifier(),
      "ibudo-ghostty-terminal-pane-ssh"
    )
    #expect(adapter.debugSnapshot(for: paneID)?.requestedCWD == nil)
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.environmentKeys, ["TERM"])

    adapter.terminalDidAttachSurface(paneID)

    #expect(factory.startRequests == [request])
    #expect(factory.startedSessions.count == 1)
  }

  @Test func testGhosttySPMAdapterDoesNotStartOrForwardSSHInputBeforeSurfaceAttach() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-input")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )

    #expect(factory.startedSessions.isEmpty)
  }

  @Test func testGhosttySPMAdapterForwardsSSHInputToHostManagedSessionAfterAttach() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-input-attached")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    let session = try #require(factory.startedSessions.first)
    session.terminalSession.sendInput(Data("ls\n".utf8))

    #expect(session.writes == [Data("ls\n".utf8)])
  }

  @Test func testGhosttySPMAdapterReportsSSHProcessExitThroughRuntimeHandler() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    let report = TerminalProcessExitReport.statusOnly(.exited(code: 255))
    try #require(factory.startedSessions.first).simulateExit(report)

    #expect(reports.count == 1)
    #expect(reports.first?.0 == paneID)
    #expect(reports.first?.1 == report)
  }

  @Test func testGhosttySPMAdapterDefersSSHCloseExitWhileHostSessionIsAttached()
    async throws
  {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-close-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports.isEmpty)

    await Task.yield()

    #expect(reports.map(\.0) == [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [.unknown(source: .ghosttyCloseWithoutExitMetadata)]
    )
  }

  @Test func testGhosttySPMAdapterClosesSSHHostManagedSessionOnceAcrossCloseAndDestroy() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { _, _ in false },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-close")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )

    #expect(factory.startedSessions.isEmpty)
    #expect(
      adapter.close(paneID, reason: .userRequested)
        == .failed(
          TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneID)
        )
    )
    adapter.destroy(paneID)

    #expect(factory.startedSessions.isEmpty)
  }

  @Test func testGhosttySPMAdapterClosesAttachedSSHHostManagedSessionOnceAcrossCloseAndDestroy()
    throws
  {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { _, _ in false },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-close-attached")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    switch adapter.preflightClose(paneID, reason: .userRequested) {
    case .requiresConfirmation(let prompt):
      #expect(prompt.id == "terminal-close-pane-ssh-close-attached")
    default:
      Issue.record("Expected close confirmation for attached live SSH terminal")
    }
    #expect(
      adapter.preflightClose(
        paneID,
        reason: .userConfirmed("terminal-close-pane-ssh-close-attached")
      )
        == .closed(paneID)
    )
    adapter.terminateChild(paneID)
    adapter.destroy(paneID)

    #expect(try #require(factory.startedSessions.first).closeCount == 1)
  }

  @Test func sshClosePreflightNeverSignalsUntilPostAcceptanceTermination() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { _, _ in false },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-safe-close")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    let requested = adapter.preflightClose(paneID, reason: .userRequested)
    guard case .requiresConfirmation(let prompt) = requested else {
      Issue.record("Expected a non-signalling confirmation preflight")
      return
    }
    let confirmed = adapter.preflightClose(paneID, reason: .userConfirmed(prompt.id))

    #expect(confirmed == .closed(paneID))
    #expect(try #require(factory.startedSessions.first).closeCount == 0)
    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)

    adapter.terminateChild(paneID)

    #expect(try #require(factory.startedSessions.first).closeCount == 1)
    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
  }

  @Test func testGhosttySPMAdapterKeepsAttachedSSHSessionRunningAcrossDetachAndReattach()
    throws
  {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-detach-running")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)
    adapter.terminalDidDetachSurface(paneID)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
    #expect(factory.startedSessions.count == 1)

    adapter.terminalDidAttachSurface(paneID)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
    #expect(factory.startedSessions.count == 1)
  }

  @Test func testGhosttySPMAdapterRequiresConfirmationForDetachedLiveSSHSession()
    throws
  {
    var predicateRequests: [PaneContentID] = []
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { paneContentID, _ in
        predicateRequests.append(paneContentID)
        return true
      },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-detached-close-confirm")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)
    adapter.terminalDidDetachSurface(paneID)

    switch adapter.preflightClose(paneID, reason: .userRequested) {
    case .requiresConfirmation(let prompt):
      #expect(prompt.id == "terminal-close-pane-ssh-detached-close-confirm")
      #expect(prompt.title == "Close Terminal?")
    default:
      Issue.record("Expected close confirmation for detached live SSH terminal")
    }
    #expect(predicateRequests == [paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
    #expect(try #require(factory.startedSessions.first).closeCount == 0)
  }

  @Test func testGhosttySPMAdapterRequiresConfirmationForDetachedLiveSSHSessionWhenPredicateAllowsClose()
    throws
  {
    var predicateRequests: [PaneContentID] = []
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { paneContentID, _ in
        predicateRequests.append(paneContentID)
        return false
      },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-detached-live-close-confirm")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)
    adapter.terminalDidDetachSurface(paneID)

    switch adapter.preflightClose(paneID, reason: .userRequested) {
    case .requiresConfirmation(let prompt):
      #expect(prompt.id == "terminal-close-pane-ssh-detached-live-close-confirm")
    default:
      Issue.record("Expected close confirmation for detached live SSH terminal")
    }
    #expect(predicateRequests == [paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
    #expect(try #require(factory.startedSessions.first).closeCount == 0)
  }

  @Test func testSSHSessionBoxDoesNotForwardResizeAfterClear() {
    let box = HostManagedSSHTerminalSessionBox()
    let session = RecordingHostManagedSSHTerminalSession(
      terminalSession: InMemoryTerminalSession(write: { _ in }, resize: { _ in }),
      onExit: { _ in }
    )
    box.setSession(session)

    box.clearSession()
    box.resize(
      InMemoryTerminalViewport(columns: 80, rows: 24, widthPixels: 800, heightPixels: 480)
    )

    #expect(session.resizes == [])
  }

  @Test func testSSHOutputBridgeBuffersDetachedOutputAndFlushesOnAttach() {
    let output = RecordingSSHOutputSurface()
    let bridge = BoundedSSHTerminalOutputBridge(
      maximumBufferedBytes: 16,
      deliver: { output.deliver($0) }
    )

    bridge.receive(Data("detached-".utf8))
    bridge.receive(Data("output".utf8))

    #expect(output.received == [])

    output.isAvailable = true
    bridge.flushIfSurfaceAvailable()

    #expect(output.received == [Data("detached-output".utf8)])
  }

  @Test func testSSHOutputBridgeBoundsDetachedOutputBuffer() {
    let output = RecordingSSHOutputSurface()
    let bridge = BoundedSSHTerminalOutputBridge(
      maximumBufferedBytes: 6,
      deliver: { output.deliver($0) }
    )

    bridge.receive(Data("abcdef".utf8))
    bridge.receive(Data("gh".utf8))
    output.isAvailable = true
    bridge.flushIfSurfaceAvailable()

    #expect(output.received == [Data("cdefgh".utf8)])
  }

  @Test func testSSHOutputBridgeRetainsOutputWhenReceiveDeliveryFails() {
    let output = RecordingSSHOutputSurface()
    let bridge = BoundedSSHTerminalOutputBridge(
      maximumBufferedBytes: 16,
      deliver: { output.deliver($0) }
    )

    output.isAvailable = true
    output.shouldAcceptDelivery = false
    bridge.receive(Data("race-output".utf8))

    #expect(output.received == [])

    output.shouldAcceptDelivery = true
    bridge.flushIfSurfaceAvailable()

    #expect(output.received == [Data("race-output".utf8)])
  }

  @Test func testSSHOutputBridgeRetainsOutputWhenFlushDeliveryFails() {
    let output = RecordingSSHOutputSurface()
    let bridge = BoundedSSHTerminalOutputBridge(
      maximumBufferedBytes: 16,
      deliver: { output.deliver($0) }
    )

    bridge.receive(Data("detached".utf8))
    output.isAvailable = true
    output.shouldAcceptDelivery = false
    bridge.flushIfSurfaceAvailable()

    #expect(output.received == [])

    output.shouldAcceptDelivery = true
    bridge.flushIfSurfaceAvailable()
    bridge.flushIfSurfaceAvailable()

    #expect(output.received == [Data("detached".utf8)])
  }

  @Test func testGhosttySPMAdapterReportsAttachFailureForMissingSSHExecutable() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ssh-missing-executable")
    var lifecycleEvents: [(PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?)] = []
    adapter.lifecycleHandler = { paneContentID, state, failureCode in
      lifecycleEvents.append((paneContentID, state, failureCode))
    }

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
        argv: SSHInvocation(
          executable: "/definitely/missing/ibudo-ssh-test",
          arguments: ["example.com"]
        ),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .failed)
    #expect(adapter.debugSnapshot(for: paneID)?.failureCode == .terminalRuntimeUnavailable)
    #expect(lifecycleEvents.map(\.1) == [.failed])
    #expect(lifecycleEvents.first?.2 == .terminalRuntimeUnavailable)
  }

  @Test func testHostManagedSSHLaunchEnvironmentPreservesExistingTerminalCapabilities() {
    let environment = FoundationHostManagedSSHTerminalSession.launchEnvironment(
      processEnvironment: [
        "COLORTERM": "24bit",
        "PATH": "/usr/bin",
        "TERM": "xterm-ghostty",
        "TERM_PROGRAM": "Ibudo",
      ],
      overrides: [
        "IBUDO_PANE_ID": "pane-1",
        "TERM_PROGRAM": "custom-terminal",
      ]
    )

    #expect(environment["COLORTERM"] == "24bit")
    #expect(environment["PATH"] == "/usr/bin")
    #expect(environment["TERM"] == "xterm-ghostty")
    #expect(environment["TERM_PROGRAM"] == "custom-terminal")
    #expect(environment["IBUDO_PANE_ID"] == "pane-1")
  }

  @Test func testHostManagedSSHLaunchEnvironmentFillsMissingTerminalCapabilities() {
    let environment = FoundationHostManagedSSHTerminalSession.launchEnvironment(
      processEnvironment: ["PATH": "/usr/bin"],
      overrides: ["IBUDO_PANE_ID": "pane-1"]
    )

    #expect(environment["COLORTERM"] == "truecolor")
    #expect(environment["PATH"] == "/usr/bin")
    #expect(environment["TERM"] == "xterm-256color")
    #expect(environment["TERM_PROGRAM"] == "ghostty")
    #expect(environment["IBUDO_PANE_ID"] == "pane-1")
  }

   @Test func testGhosttySPMAdapterRetainsRequestedLaunchContext() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    let result = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 2,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: [
          "CUSTOM_FLAG": "1",
          "IBUDO_PANE_ID": paneID.rawValue,
          "SHELL": "/bin/bash",
        ],
        profileID: "default"
      )
    )

    #expect(result == .prepared(paneID, state: .pendingSurface))
    XCTAssertEqual(
      adapter.hostView(for: paneID).accessibilityIdentifier(),
      "ibudo-ghostty-terminal-pane-ghostty"
    )
    #expect(adapter.debugSnapshot(for: paneID)?.requestedCWD == "/tmp/ghostty-cwd")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      ["CUSTOM_FLAG", "IBUDO_PANE_ID", "SHELL"]
    )
  }

   @Test func testGhosttyLaunchEnvironmentRendersDeterministicGhosttyEnvConfig() {
    let rendered = GhosttyLaunchEnvironment.renderedConfiguration(
      for: [
        "IBUDO_PANE_ID": "pane-1",
        "CUSTOM_FLAG": "1",
      ]
    )

    XCTAssertEqual(
      rendered,
      "env = CUSTOM_FLAG=1\nenv = IBUDO_PANE_ID=pane-1"
    )
  }

   @Test func testGhosttyLaunchEnvironmentDropsEntriesThatCannotBeRenderedAsGhosttyEnvConfig() {
    let nul = String(UnicodeScalar(0)!)

    let environment = [
      "GOOD": "ok",
      "EQUALS_IN_VALUE": "a=b",
      "": "empty-key",
      "BAD=KEY": "bad-key",
      "NUL\(nul)KEY": "bad-key",
      "EMPTY_VALUE": "",
      "NUL_VALUE": "a\(nul)b",
      "NEWLINE_VALUE": "a\nb",
      "RETURN_VALUE": "a\rb",
    ]

    XCTAssertEqual(
      GhosttyLaunchEnvironment.sanitized(environment),
      [
        "EMPTY_VALUE": "",
        "GOOD": "ok",
        "EQUALS_IN_VALUE": "a=b",
      ]
    )
    XCTAssertEqual(
      GhosttyLaunchEnvironment.renderedConfiguration(for: environment),
      "env = EMPTY_VALUE=\nenv = EQUALS_IN_VALUE=a=b\nenv = GOOD=ok"
    )
  }

   @Test func testGhosttySPMAdapterStoresSanitizedLaunchEnvironmentInSnapshot() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")
    let nul = String(UnicodeScalar(0)!)
    let environment = [
      "GOOD": "ok",
      "EQUALS_IN_VALUE": "a=b",
      "": "empty-key",
      "BAD=KEY": "bad-key",
      "NUL\(nul)KEY": "bad-key",
      "EMPTY_VALUE": "",
      "NUL_VALUE": "a\(nul)b",
      "NEWLINE_VALUE": "a\nb",
      "RETURN_VALUE": "a\rb",
      "SHELL": "/bin/bash",
    ]

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: environment
      )
    )

    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      [
        "EMPTY_VALUE",
        "EQUALS_IN_VALUE",
        "GOOD",
        "SHELL",
      ]
    )
  }

   @Test func testGhosttySPMAdapterStoresLaunchEnvironmentInRenderedGhosttyConfig() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: [
          "CUSTOM_FLAG": "1",
          "EMPTY_VALUE": "",
          "SHELL": "/bin/bash",
        ]
      )
    )

    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)

    #expect(renderedConfig != nil)
    #expect(renderedConfig?.contains("env = CUSTOM_FLAG=1") == true)
    #expect(renderedConfig?.contains("env = EMPTY_VALUE=") == true)
    #expect(renderedConfig?.contains("env = SHELL=/bin/bash") == true)
    #expect(renderedConfig?.contains("TerminalLaunchEnvironmentScope") != true)
  }

   @Test func testGhosttySPMAdapterUsesEffectiveTerminalConfiguration() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-config")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["IBUDO_PANE_ID": "pane-config"],
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\nbackground-opacity = 0\n",
          fingerprint: "config-17",
          layerNames: ["ibudo_toml", "runtime_overrides"]
        )
      )
    )

    XCTAssertTrue(
      adapter.debugRenderedConfiguration(for: paneID)?.contains("font-size = 17") == true)
    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint == "config-17")
  }

   @Test func testGhosttySPMAdapterDoesNotAppendDefaultThemeOverGeneratedConfig() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-theme")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "theme = gruvbox\n",
          fingerprint: "theme-gruvbox",
          layerNames: ["imported_ghostty"]
        )
      )
    )

    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)
    #expect(renderedConfig?.contains("theme = gruvbox") == true)
    #expect(renderedConfig?.contains("background = 212121") != true)
    #expect(renderedConfig?.contains("foreground = D0D0D0") != true)
    #expect(renderedConfig?.contains("background = F7F7F7") != true)
    #expect(renderedConfig?.contains("foreground = 000000") != true)
  }

   @Test func testGhosttySPMAdapterUsesSandwichSlicesAsExecutableConfig() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-sandwich")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\nbackground-opacity = 0\nbackground-blur = 0\n",
          fingerprint: "sandwich-config",
          layerNames: ["ibudo_defaults", "runtime_overrides"],
          preRecursiveContents: "font-size = 17\n",
          postRecursiveContents: "background-opacity = 0\nbackground-blur = 0\n"
        )
      )
    )

    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint == "sandwich-config")
    #expect(adapter.debugSnapshot(for: paneID)?.configDiagnostics == [])
    #expect(adapter.debugRenderedConfiguration(for: paneID)?.contains("font-size = 17") == true)
    XCTAssertTrue(
      adapter.debugRenderedConfiguration(for: paneID)?.contains("background-opacity = 0") == true)
  }

  @Test func testGhosttySPMAdapterAddsShellIntegrationEnvironmentToEffectiveConfiguration() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: {
        $0 == "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh/.zshenv"
      }
    )
    let paneID = PaneContentID("pane-config")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"],
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\n",
          fingerprint: "config-17",
          layerNames: ["ibudo_toml"]
        )
      )
    )

    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)
    XCTAssertTrue(
      renderedConfig?.contains(
        "env = GHOSTTY_RESOURCES_DIR=/Applications/Ibudo.app/Contents/Resources") == true
    )
    XCTAssertTrue(
      renderedConfig?.contains(
        "env = ZDOTDIR=/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh")
        == true
    )
  }

   @Test func testGhosttySPMAdapterReportsInjectedShellIntegrationDuringPrepare() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: {
        $0 == "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh/.zshenv"
      }
    )
    let paneID = PaneContentID("pane-shell-injected")
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"]
      )
    )

    #expect(signals == [.shellIntegrationStatus(.injected)])
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      ["GHOSTTY_RESOURCES_DIR", "SHELL", "ZDOTDIR"]
    )
  }

   @Test func testGhosttySPMAdapterReportsUnavailableShellIntegrationWhenBootstrapIsMissing() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: { _ in false }
    )
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: "pane-shell-unavailable",
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"]
      )
    )

    #expect(signals == [.shellIntegrationStatus(.unavailable)])
  }

   @Test func testGhosttySPMAdapterReportsDisabledShellIntegrationAndDoesNotInjectEnvironment() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )
    let paneID = PaneContentID("pane-shell-disabled")
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"],
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\nshell-integration = none\n",
          fingerprint: "shell-disabled",
          layerNames: ["ibudo_toml"]
        )
      )
    )

    #expect(signals == [.shellIntegrationStatus(.disabled)])
    #expect(adapter.debugSnapshot(for: paneID)?.environmentKeys == ["SHELL"])
    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)
    #expect(renderedConfig?.contains("env = GHOSTTY_RESOURCES_DIR=") != true)
    #expect(renderedConfig?.contains("env = ZDOTDIR=") != true)
  }

   @Test func testGhosttySPMAdapterDoesNotFollowImportedConfigForShellIntegrationStatus() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: "pane-shell-import",
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"],
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: #"config-file = "/Users/example/.config/ghostty/config""#,
          fingerprint: "import-only",
          layerNames: ["imported_ghostty"],
          preRecursiveContents: #"config-file = "/Users/example/.config/ghostty/config""#,
          postRecursiveContents: ""
        )
      )
    )

    #expect(signals == [.shellIntegrationStatus(.injected)])
  }

   @Test func testGhosttySPMAdapterDoesNotStoreRejectedInitialEffectiveConfiguration() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-invalid-config")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "not-a-real-ghostty-option = true\n",
          fingerprint: "bad-config",
          layerNames: ["imported_ghostty"]
        )
      )
    )

    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint != "bad-config")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.configDiagnostics.map(\.diagnosticCode),
      ["terminal_config_import_invalid"]
    )
  }

   @Test func testGhosttySPMAdapterReportsReloadUnchangedForMatchingFingerprint() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-config")
    let configuration = EffectiveTerminalConfiguration(
      contents: "font-size = 17\n",
      fingerprint: "config-17",
      layerNames: ["ibudo_toml"]
    )

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: configuration
      )
    )

    let result = adapter.reloadConfiguration(configuration, for: paneID, source: .explicitAction)

    #expect(result == .unchanged(paneID, fingerprint: "config-17"))
    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint == "config-17")
  }

   @Test func testGhosttyShellIntegrationEnvironmentRedirectsZshStartup() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: ["SHELL": "/bin/zsh"],
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: {
        $0 == "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh/.zshenv"
      }
    )

    XCTAssertEqual(
      environment["GHOSTTY_RESOURCES_DIR"],
      "/Applications/Ibudo.app/Contents/Resources"
    )
    XCTAssertEqual(
      environment["ZDOTDIR"],
      "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh"
    )
    #expect(environment["GHOSTTY_ZSH_ZDOTDIR"] == nil)
  }

   @Test func testGhosttyShellIntegrationEnvironmentPreservesExistingZdotdir() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: ["SHELL": "/bin/zsh", "ZDOTDIR": "/Users/asyl/.config/zsh"],
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )

    #expect(environment["GHOSTTY_ZSH_ZDOTDIR"] == "/Users/asyl/.config/zsh")
    XCTAssertEqual(
      environment["ZDOTDIR"],
      "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh"
    )
  }

   @Test func testGhosttyShellIntegrationEnvironmentLeavesNonZshShellsUntouched() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")
    let base = ["SHELL": "/bin/bash", "CUSTOM_FLAG": "1"]

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: base,
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )

    #expect(environment == base)
  }

   @Test func testGhosttyShellIntegrationEnvironmentLeavesEnvironmentWhenBootstrapIsMissing() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")
    let base = ["SHELL": "/bin/zsh", "CUSTOM_FLAG": "1"]

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: base,
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { _ in false }
    )

    #expect(environment == base)
  }

   @Test func testGhosttySurfaceReadinessRetriesBeforeFailing() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForWindow),
      .waitForWindow
    )
    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForSize),
      .waitForSize
    )
    #expect(readiness.surfaceCreationAttemptCount == 0)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 1)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 2)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .fail(.terminalSurfaceCreationFailed)
    )
    #expect(readiness.surfaceCreationAttemptCount == 3)
  }

   @Test func testGhosttySurfaceReadinessStoresLatestRenderableResize() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 0, height: 200), scale: 2),
      .waitForSize
    )
    #expect(readiness.pendingResize == nil)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 400, height: 300), scale: 2),
      .scheduleDeferredResize
    )
    XCTAssertEqual(
      readiness.pendingResize,
      GhosttyPendingSurfaceResize(size: CGSize(width: 400, height: 300), scale: 2)
    )

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 640, height: 480), scale: 1),
      .scheduleDeferredResize
    )
    XCTAssertEqual(
      readiness.pendingResize,
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }

   @Test func testGhosttySurfaceReadinessResetsRetryBudgetAfterAttach() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 1)

    readiness.recordSurfaceAttached()

    #expect(readiness.surfaceCreationAttemptCount == 0)
    #expect(readiness.pendingResize == nil)
  }

   @Test func testGhosttySPMAdapterRequiresConfirmationWhenGhosttyPredicateRequiresIt() {
    var predicateRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(closeConfirmationPredicate: { paneID, _ in
      predicateRequests.append(paneID)
      return true
    })
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    switch adapter.close(paneID, reason: .userRequested) {
    case .requiresConfirmation(let prompt):
      #expect(prompt.id == "terminal-close-pane-ghostty")
      #expect(prompt.title == "Close Terminal?")
    default:
      Issue.record("Expected close confirmation for running Ghostty terminal")
    }
    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
    #expect(predicateRequests == [paneID])

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty")),
      .closed(paneID)
    )
    #expect(predicateRequests == [paneID, paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
  }

   @Test func testGhosttySPMAdapterClosesRunningShellWithoutConfirmationWhenGhosttyPredicateAllowsIt() {
    var predicateRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { paneContentID, _ in
        predicateRequests.append(paneContentID)
        return false
      }
    )
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    #expect(adapter.close(paneID, reason: .userRequested) == .closed(paneID))
    #expect(predicateRequests == [paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
  }

   @Test func testGhosttySPMAdapterReportsSurfaceCreationFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")
    var lifecycleEvents: [(PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?)] = []
    adapter.lifecycleHandler = { paneContentID, state, failureCode in
      lifecycleEvents.append((paneContentID, state, failureCode))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )

    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )

    #expect(adapter.debugSnapshot(for: paneID)?.state == .failed)
    #expect(adapter.debugSnapshot(for: paneID)?.failureCode == .terminalSurfaceCreationFailed)
    #expect(lifecycleEvents.count == 1)
    #expect(lifecycleEvents.first?.0 == paneID)
    #expect(lifecycleEvents.first?.1 == .failed)
    #expect(lifecycleEvents.first?.2 == .terminalSurfaceCreationFailed)
  }

   @Test func testGhosttySPMAdapterReturnsDiagnosticHostAfterSurfaceFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    let liveHost = adapter.hostView(for: paneID)
    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )
    let failedHost = adapter.hostView(for: paneID)

    #expect(failedHost !== liveHost)
    XCTAssertEqual(
      failedHost.accessibilityIdentifier(),
      "ibudo-ghostty-terminal-failed-pane-ghostty"
    )
    #expect((failedHost as? NSTextField)?.stringValue == "Terminal failed to start")
  }

   @Test func testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )

    adapter.resize(paneID, to: CGSize(width: 320, height: 200), scale: 2)
    adapter.resize(paneID, to: CGSize(width: 640, height: 480), scale: 1)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .pendingSurface)
    #expect(adapter.debugSnapshot(for: paneID)?.failureCode == nil)
    XCTAssertEqual(
      adapter.debugPendingSurfaceResize(for: paneID),
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }

   @Test func testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
    #expect(reports.map(\.0) == [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [.unknown(source: .ghosttyCloseWithoutExitMetadata)]
    )
  }

   @Test func testGhosttySPMAdapterReportsUnknownExitAfterConfirmedClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports == [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

   @Test func testGhosttySPMAdapterReportsUnknownExitAfterAliveCloseCallback() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: true)
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports == [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

   @Test func testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    #expect(reports.count == 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports.map(\.0) == [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [
        TerminalProcessExitReport(
          status: .exited(code: 7),
          runtimeDurationNanos: 320_000_000,
          source: .ghosttyChildExited
        )
      ]
    )
  }

   @Test func testGhosttySPMAdapterUsesChildExitMetadataReceivedAfterConfirmedClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    #expect(reports.count == 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(
      reports,
      [
        TerminalProcessExitReport(
          status: .exited(code: 7),
          runtimeDurationNanos: 320_000_000,
          source: .ghosttyChildExited
        )
      ]
    )
  }

   @Test func testGhosttySPMAdapterEmitsProcessExitOnlyOnce() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports.count == 1)
    #expect(reports.first == .unknown(source: .ghosttyCloseWithoutExitMetadata))
  }

  @Test func testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: true)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
    #expect(reports == [])
  }

   @Test func testGhosttyDelegateRoutesMetadataSignalsThroughAdapter() throws {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-metadata")
    var signals: [(PaneContentID, TerminalMetadataSignal)] = []
    adapter.metadataHandler = { paneContentID, signal in
      signals.append((paneContentID, signal))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: ["SHELL": "/bin/bash"]
      )
    )

    let terminalView = try #require(adapter.hostView(for: paneID) as? TerminalView)
    let titleDelegate = try #require(terminalView.delegate as? any TerminalSurfaceTitleDelegate)
    let progressDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceProgressReportDelegate)
    let notificationDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceDesktopNotificationDelegate)
    let commandDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceCommandFinishedDelegate)
    signals.removeAll()

    titleDelegate.terminalDidChangeTitle("zsh")
    progressDelegate.terminalDidReportProgress(state: .set, percent: 42)
    notificationDelegate.terminalDidRequestDesktopNotification(title: "Build", body: "Done")
    commandDelegate.terminalDidFinishCommand(exitCode: 0, durationNanos: 99)

    XCTAssertEqual(
      signals.map(\.0),
      [paneID, paneID, paneID, paneID]
    )
    XCTAssertEqual(
      signals.map(\.1),
      [
        .title("zsh"),
        .progress(TerminalProgressMetadata(state: .set, percent: 42)),
        .desktopNotification(TerminalDesktopNotificationReport(title: "Build", body: "Done")),
        .commandFinished(TerminalCommandFinishedReport(exitCode: 0, durationNanos: 99)),
      ]
    )
  }
}

private func sshProcessEvidencePreparationRequest(
  paneContentID: PaneContentID,
  executable: String = "/usr/bin/ssh"
) -> SSHTerminalPreparationRequest {
  SSHTerminalPreparationRequest(
    workspaceTabID: "tab-ssh-process-evidence",
    paneContentID: paneContentID,
    paneIndex: 0,
    launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
    argv: SSHInvocation(executable: executable, arguments: [])
  )
}

@MainActor
private final class RecordingSSHTerminalSessionFactory: SSHTerminalSessionFactory {
  var startRequests: [SSHTerminalLaunchRequest] = []
  var startedSessions: [RecordingHostManagedSSHTerminalSession] = []

  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExec: @escaping @MainActor () -> Void,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession {
    startRequests.append(request)
    onExec()
    let session = RecordingHostManagedSSHTerminalSession(
      terminalSession: terminalSession,
      onExit: onExit
    )
    startedSessions.append(session)
    return session
  }
}

private final class RecordingHostManagedSSHTerminalSession: HostManagedSSHTerminalSession {
  let terminalSession: InMemoryTerminalSession
  let onExit: @MainActor (TerminalProcessExitReport) -> Void
  var writes: [Data] = []
  var resizes: [InMemoryTerminalViewport] = []
  var closeCount = 0

  init(
    terminalSession: InMemoryTerminalSession,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) {
    self.terminalSession = terminalSession
    self.onExit = onExit
  }

  func write(_ data: Data) {
    writes.append(data)
  }

  func resize(_ viewport: InMemoryTerminalViewport) {
    resizes.append(viewport)
  }

  func close() {
    closeCount += 1
  }

  @MainActor func simulateExit(_ report: TerminalProcessExitReport) {
    onExit(report)
  }
}

private final class RecordingSSHOutputSurface: @unchecked Sendable {
  private let lock = NSLock()
  private var available = false
  private var acceptsDelivery = true
  private var receivedOutput: [Data] = []

  var isAvailable: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return available
    }
    set {
      lock.lock()
      available = newValue
      lock.unlock()
    }
  }

  var received: [Data] {
    lock.lock()
    defer { lock.unlock() }
    return receivedOutput
  }

  var shouldAcceptDelivery: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return acceptsDelivery
    }
    set {
      lock.lock()
      acceptsDelivery = newValue
      lock.unlock()
    }
  }

  func deliver(_ data: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard available, acceptsDelivery else {
      return false
    }
    receivedOutput.append(data)
    return true
  }
}

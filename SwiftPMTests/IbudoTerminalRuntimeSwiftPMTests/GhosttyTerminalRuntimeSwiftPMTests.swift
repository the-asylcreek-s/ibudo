import AppKit
import Darwin
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct GhosttyTerminalRuntimeSPMTests {
  @Test func realFactoryReportsExecSuccessAndWaitExitForMatchingGeneration() async throws {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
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

  @Test func profileWrapperReportsMissingExecutableExit() async throws {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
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

    for _ in 0..<100 where registry.sshProcessSnapshot(for: paneID)?.state != .exited {
      try await Task.sleep(for: .milliseconds(10))
    }
    let snapshot = try #require(registry.sshProcessSnapshot(for: paneID))
    #expect(snapshot.state == .exited)
    #expect(snapshot.exitDisposition == .exitStatus(127))
    #expect(states == [.notStarted, .launching, .running, .exited])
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
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
    #expect(
      requestedByteCounts == [
        MemoryLayout<Int32>.size,
        MemoryLayout<Int32>.size,
        MemoryLayout<Int32>.size - 1,
      ])
  }

  @Test func surfaceDetachDoesNotChangeRunningSSHProcessEvidence() {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh")
    let request = SSHTerminalLaunchRequest(
      workspaceTabID: "tab-ssh",
      paneContentID: paneID,
      paneIndex: 1,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-input")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )

    #expect(factory.startedSessions.isEmpty)
  }

  @Test func testGhosttySPMAdapterForwardsSSHInputToHostManagedSessionAfterAttach() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-input-attached")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
        argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
        generation: SSHProcessGeneration()
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    let report = TerminalProcessExitReport.statusOnly(.exited(code: 255))
    let session = try #require(factory.startedSessions.first)
    session.simulateExit(report)
    session.terminalSession.sendInput(Data("must not reach the ended session\n".utf8))
    session.simulateExit(report)

    #expect(session.writes.isEmpty)
    #expect(reports.count == 1)
    #expect(reports.first?.0 == paneID)
    #expect(reports.first?.1 == report)
  }

  @Test func testGhosttySPMAdapterDefersSSHCloseExitWhileHostSessionIsAttached()
    async throws
  {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
      localServerSocketPath: unreachableLocalServerSocketPath,
      closeConfirmationPredicate: { _, _ in false },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-close")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
      localServerSocketPath: unreachableLocalServerSocketPath,
      closeConfirmationPredicate: { _, _ in false },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-close-attached")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
      localServerSocketPath: unreachableLocalServerSocketPath,
      closeConfirmationPredicate: { _, _ in false },
      sshSessionFactory: factory
    )
    let paneID = PaneContentID("pane-ssh-safe-close")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let paneID = PaneContentID("pane-ssh-detach-running")

    _ = adapter.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: "tab-ssh",
        paneContentID: paneID,
        paneIndex: 1,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
      localServerSocketPath: unreachableLocalServerSocketPath,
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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

  @Test
  func testGhosttySPMAdapterRequiresConfirmationForDetachedLiveSSHSessionWhenPredicateAllowsClose()
    throws
  {
    var predicateRequests: [PaneContentID] = []
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath,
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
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

  @Test func testHostManagedSSHLaunchEnvironmentFillsEmptyTerminalType() {
    let environment = FoundationHostManagedSSHTerminalSession.launchEnvironment(
      processEnvironment: ["TERM": ""],
      overrides: [:]
    )

    #expect(environment["TERM"] == "xterm-256color")
  }

}

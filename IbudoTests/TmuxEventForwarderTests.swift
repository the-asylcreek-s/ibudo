import Foundation
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class TmuxEventForwarderTests: XCTestCase {
  func testObserverDeliversSmallOutputWhileProcessRemainsOpen() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("control-fixture")
    try #"""
    #!/bin/sh
    printf '%s\n' '%output %0 \033]9;ready\007'
    read ignored
    """#.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let received = expectation(description: "Small report delivered before pipe closes")
    let observer = try TmuxEventObserver(
      executableURL: executable,
      session: TmuxObservationSession(socketPath: "/unused", serverPID: 1, sessionID: "$0")
    ) { events in
      XCTAssertEqual(
        events, [.pane(paneID: "%0", kind: .desktopNotification(title: "", body: "ready"))])
      received.fulfill()
    }
    defer { observer.stop() }
    await fulfillment(of: [received], timeout: 2)
    XCTAssertTrue(observer.isRunning)
  }

  func testServerPIDResolvesToThatProcessExecutable() throws {
    let pid = Int(ProcessInfo.processInfo.processIdentifier)
    let url = try XCTUnwrap(TmuxContextProvider.processExecutableURL(pid: pid))
    let expected = try XCTUnwrap(Bundle.main.executableURL)
    XCTAssertEqual(url.resolvingSymlinksInPath().path, expected.resolvingSymlinksInPath().path)
    XCTAssertNil(TmuxContextProvider.processExecutableURL(pid: Int(Int32.max)))
    // A reused PID that runs another program is never taken for the tmux server.
    XCTAssertNotEqual(
      TmuxContextProvider.defaultExecutableURL(serverPID: pid)?.resolvingSymlinksInPath().path,
      expected.resolvingSymlinksInPath().path)
  }

  func testSessionSharesObserverAndStopsOnlyAfterLastOwnerLeaves() throws {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    harness.add("b")
    XCTAssertEqual(harness.observers.count, 1)
    harness.forwarder.remove("a")
    XCTAssertTrue(harness.observers[0].isRunning)
    harness.forwarder.remove("b")
    XCTAssertFalse(harness.observers[0].isRunning)
  }

  func testBackgroundNotificationRoutesOnceToSelectedOwner() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    harness.add("b")
    harness.selected = "b"
    await harness.runner.setOutput(
      """
      client|123|real|/dev/tty1|/dev/tty2|$1|%1
      pane|%2|$1
      """)
    harness.observers[0].emit([
      .pane(paneID: "%2", kind: .desktopNotification(title: "Done", body: ""))
    ])
    await harness.forwarder.waitForPendingEvents()
    XCTAssertEqual(harness.deliveries.map(\.paneID), ["b"])
    XCTAssertEqual(harness.deliveries.map(\.active), [false])
  }

  func testLinkedWindowEventsFromTwoSessionsDeliverOnceToActiveOrigin() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    harness.add("b", sessionID: "$2", clientName: "second")
    await harness.runner.setOutput(
      """
      client|123|real|/dev/tty1|/dev/tty2|$1|%1
      client|123|second|/dev/tty1|/dev/tty2|$2|%2
      pane|%2|$1
      pane|%2|$2
      """)
    let event = TmuxControlEvent.pane(
      paneID: "%2", kind: .commandFinished(exitCode: 7, durationNanos: 100))
    harness.observers[0].emit([event])
    harness.observers[1].emit([event])
    await harness.forwarder.waitForPendingEvents()
    XCTAssertEqual(harness.deliveries.map(\.paneID), ["b"])
    XCTAssertEqual(harness.deliveries.map(\.active), [true])
  }

  func testWindowSwitchBeforeIdentityUpdatePreservesBackgroundEvents() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    await harness.runner.setOutput("client|123|real|/dev/tty1|/dev/new|$1|%2\npane|%1|$1")
    harness.observers[0].emit([
      .pane(paneID: "%1", kind: .desktopNotification(title: "Done", body: "")),
      .pane(paneID: "%1", kind: .commandFinished(exitCode: 23, durationNanos: 42)),
    ])
    await harness.forwarder.waitForPendingEvents()
    XCTAssertEqual(harness.deliveries.map(\.paneID), ["a", "a"])
    XCTAssertEqual(harness.deliveries.map(\.active), [false, false])
  }

  func testRejectsReplacedServerWrongClientAndUnrelatedPane() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    for output in [
      "client|999|real|/dev/tty1|/dev/tty2|$1|%1\npane|%2|$1",
      "client|123|other|/dev/tty1|/dev/tty2|$1|%1\npane|%2|$1",
      "client|123|real|/dev/tty1|/dev/tty2|$9|%1\npane|%2|$1",
      "client|123|real|/dev/tty1|/dev/tty2|$1|%1\npane|%2|$9",
    ] {
      await harness.runner.setOutput(output)
      harness.observers[0].emit([
        .pane(paneID: "%2", kind: .desktopNotification(title: "", body: "test"))
      ])
      await harness.forwarder.waitForPendingEvents()
    }
    XCTAssertTrue(harness.deliveries.isEmpty)
  }

  func testOwnerRemovedDuringValidationCannotReceiveEvent() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    await harness.runner.setOutput("client|123|real|/dev/tty1|/dev/tty2|$1|%1\npane|%2|$1")
    await harness.runner.pause()
    harness.observers[0].emit([
      .pane(paneID: "%2", kind: .desktopNotification(title: "", body: "test"))
    ])
    await harness.runner.waitUntilStarted()
    harness.forwarder.remove("a")
    await harness.runner.resume()
    await harness.forwarder.waitForPendingEvents()
    XCTAssertTrue(harness.deliveries.isEmpty)
  }

  func testDetachStopsObserverAndDiscardsQueuedEvents() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    harness.observers[0].emit([
      .clientDetached(name: "real"),
      .pane(paneID: "%2", kind: .desktopNotification(title: "", body: "test")),
    ])
    await harness.forwarder.waitForPendingEvents()
    XCTAssertFalse(harness.observers[0].isRunning)
    XCTAssertEqual(harness.changedClients, ["a"])
    XCTAssertTrue(harness.deliveries.isEmpty)
  }

  func testDetachDuringValidationRevokesReattachedClientWithSameName() async {
    for sharedObserver in [false, true] {
      let harness = TmuxEventForwarderHarness()
      harness.add("a")
      if sharedObserver { harness.add("b", clientName: "second") }
      await harness.runner.setOutput("client|123|real|/dev/tty1|/dev/tty2|$1|%1\npane|%2|$1")
      await harness.runner.pause()
      harness.observers[0].emit([
        .pane(paneID: "%2", kind: .desktopNotification(title: "Old client", body: ""))
      ])
      await harness.runner.waitUntilStarted()
      harness.observers[0].emit([.clientDetached(name: "real")])
      XCTAssertEqual(harness.observers[0].isRunning, sharedObserver)
      harness.add("a")
      await harness.runner.resume()
      await harness.forwarder.waitForPendingEvents()
      XCTAssertTrue(harness.deliveries.isEmpty)
      XCTAssertTrue(harness.observers.last?.isRunning == true)
    }
  }

  func testProofUpdateDuringValidationPreservesObserverAndCommandCompletion() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    await harness.runner.setOutput("client|123|real|/dev/tty1|/dev/new|$1|%2\npane|%2|$1")
    await harness.runner.pause()
    harness.observers[0].emit([
      .pane(paneID: "%2", kind: .commandFinished(exitCode: 0, durationNanos: 42))
    ])
    await harness.runner.waitUntilStarted()
    harness.forwarder.invalidateUnlessMatching(
      TmuxTerminalIdentityHint(
        workspaceTabID: "tab", paneContentID: "a", socketPath: "/tmp/test-tmux",
        serverPID: 123, focusedTerminalProofSource: "pane_tty",
        focusedTerminalProofValue: "/dev/new", observedAt: Date()), for: "a")
    await harness.runner.resume()
    await harness.forwarder.waitForPendingEvents()
    XCTAssertEqual(harness.observers.count, 1)
    XCTAssertTrue(harness.observers[0].isRunning)
    XCTAssertEqual(harness.deliveries.map(\.paneID), ["a"])
  }

  func testSwitchingSessionsStopsOldObserverButPaneChangesPreserveIt() async {
    let harness = TmuxEventForwarderHarness()
    harness.add("a")
    harness.add("a")
    XCTAssertEqual(harness.observers.count, 1)
    harness.observers[0].emit([.clientSessionChanged(name: "real", sessionID: "$2")])
    await harness.forwarder.waitForPendingEvents()
    XCTAssertFalse(harness.observers[0].isRunning)
    harness.add("a", sessionID: "$2")
    XCTAssertEqual(harness.observers.count, 2)
  }
}

@MainActor
private final class TmuxEventForwarderHarness {
  struct Delivery {
    let paneID: PaneContentID
    let active: Bool
  }
  let runner = TmuxEventTestRunner()
  var observers: [TmuxEventTestObserver] = []
  var selected: PaneContentID?
  var deliveries: [Delivery] = []
  var changedClients: [PaneContentID] = []
  lazy var forwarder = TmuxEventForwarder(
    runner: runner,
    makeObserver: { [unowned self] _, _, emit in
      let observer = TmuxEventTestObserver(emit: emit)
      observers.append(observer)
      return observer
    },
    isCurrent: { _ in true },
    isSelected: { [unowned self] in selected == $0 },
    deliver: { [unowned self] _, _, paneID, active in
      deliveries.append(Delivery(paneID: paneID, active: active))
    },
    clientChanged: { [unowned self] in changedClients.append($0) })

  func add(_ paneID: PaneContentID, sessionID: String = "$1", clientName: String = "real") {
    let provider = TmuxTerminalContextProviderSnapshot(
      status: .available, socketPath: "/tmp/test-tmux", serverPID: 123,
      activeSessionID: sessionID, activePaneID: "%1",
      clientIdentity: TmuxClientSnapshot(
        clientTarget: clientName, proofSource: "tty", proofValue: "/dev/tty2"))
    forwarder.reconcile(
      TmuxEventBinding(paneID: paneID, provider: provider), for: paneID,
      executableURL: URL(fileURLWithPath: "/usr/bin/tmux"))
  }
}

private final class TmuxEventTestObserver: TmuxEventObserving {
  var isRunning = true
  let emit: @MainActor @Sendable ([TmuxControlEvent]) -> Void

  init(emit: @escaping @MainActor @Sendable ([TmuxControlEvent]) -> Void) {
    self.emit = emit
  }

  func stop() { isRunning = false }
}

private actor TmuxEventTestRunner: TmuxCommandRunning {
  var output = ""
  var isPaused = false
  var started = false
  var startWaiter: CheckedContinuation<Void, Never>?
  var resumeWaiter: CheckedContinuation<Void, Never>?

  func setOutput(_ value: String) { output = value }
  func pause() { isPaused = true }
  func resume() {
    resumeWaiter?.resume()
    resumeWaiter = nil
  }

  func waitUntilStarted() async {
    if !started { await withCheckedContinuation { startWaiter = $0 } }
  }

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    started = true
    startWaiter?.resume()
    startWaiter = nil
    if isPaused { await withCheckedContinuation { resumeWaiter = $0 } }
    return .success(output)
  }
}

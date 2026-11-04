import AppKit
import Foundation
import GhosttyTerminal
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoTerminalRuntime

struct SSHOpenSSHTerminalResult {
  let output: String
  let exitDisposition: SSHProcessExitDisposition?
  let states: [String]
  let lifecycleAttributes: [[String: Any]]
  let traceExitDisposition: String?
  let traceRecords: [[String: Any]]
  let generation: String
  let clientPID: Int32
  let daemonPID: Int32
  let metadataSignals: [TerminalMetadataSignal]
  let finalRemoteCWD: SSHRemoteCWDSnapshot?
}

@MainActor
enum SSHOpenSSHTerminalHarness {
  private static let destroyedSurfaceRetainer = SSHOpenSSHDestroyedSurfaceRetainer(capacity: 16)

  static var retentionSnapshot: SSHOpenSSHDestroyedSurfaceRetainer.Snapshot {
    destroyedSurfaceRetainer.snapshot
  }

  static func run(
    fixture: SSHOpenSSHFixture,
    invocation: SSHInvocation,
    useOriginalInvocation: Bool = false,
    response: String? = nil,
    waitFor prompt: String? = nil,
    promptWaitAttempts: Int = 500,
    exitWaitAttempts: Int = 800,
    cleanupWaitAttempts: Int = 300,
    cleanupProbe: SSHOpenSSHClientCleanupProbe? = nil,
    cancelAfterPrompt: Bool = false,
    cleanupFixtureOnFailure: Bool = false,
    sshRemoteCapabilityRuntime: (any SSHRemoteCapabilityRuntimeManaging)? = nil
  ) async throws -> SSHOpenSSHTerminalResult {
    let factory = SSHOpenSSHCapturingSessionFactory(
      cleanupWaitAttempts: cleanupWaitAttempts,
      invocationOverride: useOriginalInvocation ? invocation : nil)
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: "/nonexistent/ibudo-test.sock", sshSessionFactory: factory)
    let traceSink = SSHOpenSSHTraceSink()
    let runtimeTraceRecorder = RuntimeTraceRecorder(lineSink: traceSink.append)
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: sshRemoteCapabilityRuntime,
      traceRecorder: { event in
        TerminalRuntimeBootstrap.recordTraceEvent(
          event,
          runtimeTraceRecorder: runtimeTraceRecorder,
          activityEventStore: nil
        )
      }
    )
    var metadataSignals: [TerminalMetadataSignal] = []
    registry.bindMetadataHandler { _, signal in metadataSignals.append(signal) }
    let paneID = PaneContentID("ssh-open-ssh-\(UUID().uuidString)")
    let request = SSHTerminalPreparationRequest(
      workspaceTabID: WorkspaceTabID("ssh-open-ssh-tab"),
      paneContentID: paneID,
      paneIndex: 0,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "127.0.0.1"),
      argv: invocation,
      environment: fixture.clientEnvironment(),
      profileID: "IBUDO_PRIVATE_PROFILE"
    )
    let prepared = registry.prepareSSHTerminal(request)
    XCTAssertEqual(prepared.state, .pendingSurface)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    window.animationBehavior = .none
    let hostView = registry.hostView(for: paneID)
    window.contentView = hostView
    registry.resize(paneID, to: CGSize(width: 900, height: 500), scale: 2)

    do {
      let terminalSession = try await waitForSession(factory)
      if let prompt {
        _ = try await waitForText(prompt, in: terminalSession, attempts: promptWaitAttempts)
      }
      if cancelAfterPrompt { withUnsafeCurrentTask { $0?.cancel() } }
      if let response { terminalSession.sendInput(Data(response.utf8)) }
      let snapshot = try await waitForExit(
        registry, paneID: paneID, attempts: exitWaitAttempts)
      let output = try await waitForOutput(in: terminalSession, factory: factory)
      let traceRecords = try traceSink.records()
      let records = traceRecords.filter { $0["name"] as? String == "terminal.ssh.process_state" }
      let lifecycleAttributes = records.compactMap { $0["attributes"] as? [String: Any] }
      let states = lifecycleAttributes.compactMap { $0["ssh_process_state"] as? String }
      let exitAttributes = records.last?["attributes"] as? [String: Any]
      let clientPID = try await factory.waitForClientPID()
      let finalRemoteCWD = registry.sshRemoteCWDSnapshot(for: paneID)
      let result = SSHOpenSSHTerminalResult(
        output: output,
        exitDisposition: snapshot.exitDisposition,
        states: states,
        lifecycleAttributes: lifecycleAttributes,
        traceExitDisposition: exitAttributes?["ssh_exit_disposition"] as? String,
        traceRecords: traceRecords,
        generation: String(reflecting: snapshot.generation),
        clientPID: clientPID,
        daemonPID: fixture.daemonProcessIdentifier,
        metadataSignals: metadataSignals,
        finalRemoteCWD: finalRemoteCWD
      )
      try await cleanup(
        factory: factory, probe: cleanupProbe, registry: registry, paneID: paneID,
        window: window, hostView: hostView)
      return result
    } catch let runError {
      var cleanupFailure: Error?
      do {
        try await cleanup(
          factory: factory, probe: cleanupProbe, registry: registry, paneID: paneID,
          window: window, hostView: hostView)
      } catch let cleanupError {
        cleanupFailure = cleanupError
      }
      if cleanupFixtureOnFailure {
        do { try fixture.cleanup() } catch { cleanupFailure = cleanupFailure ?? error }
      }
      if let cleanupFailure { throw cleanupFailure }
      throw runError
    }
  }

  private static func cleanup(
    factory: SSHOpenSSHCapturingSessionFactory,
    probe: SSHOpenSSHClientCleanupProbe?,
    registry: TerminalRuntimeRegistry,
    paneID: PaneContentID,
    window: NSWindow,
    hostView: NSView
  ) async throws {
    try await factory.stopAndWait()
    probe?.capture(factory)
    guard factory.isSafeForSurfaceRetention else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "ssh client ownership was not safely retired")
    }
    try await destroySurface(
      registry: registry, paneID: paneID, window: window, hostView: hostView)
  }

  private static func waitForSession(
    _ factory: SSHOpenSSHCapturingSessionFactory
  ) async throws -> InMemoryTerminalSession {
    for _ in 0..<500 {
      if let session = factory.terminalSession, session.readViewportText() != nil { return session }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("real terminal surface did not attach")
  }

  private static func waitForText(
    _ expected: String,
    in session: InMemoryTerminalSession,
    attempts: Int
  ) async throws -> String {
    for _ in 0..<attempts {
      if let text = session.readViewportText(), text.contains(expected) { return text }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("terminal did not render \(expected)")
  }

  private static func waitForExit(
    _ registry: TerminalRuntimeRegistry,
    paneID: PaneContentID,
    attempts: Int
  ) async throws -> SSHProcessLifecycleSnapshot {
    for _ in 0..<attempts {
      if let snapshot = registry.sshProcessSnapshot(for: paneID), snapshot.state == .exited {
        return snapshot
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("ssh client did not exit")
  }

  private static func waitForOutput(
    in session: InMemoryTerminalSession,
    factory: SSHOpenSSHCapturingSessionFactory
  ) async throws -> String {
    for _ in 0..<100 {
      if let text = session.readViewportText(), !text.isEmpty { return text }
      if !factory.capturedOutput.isEmpty { return factory.capturedOutput }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("terminal output was empty")
  }

  private static func destroySurface(
    registry: TerminalRuntimeRegistry,
    paneID: PaneContentID,
    window: NSWindow,
    hostView _: NSView
  ) async throws {
    registry.destroy(paneID)
    window.orderOut(nil)
    try destroyedSurfaceRetainer.retain(window)
    await SSHOpenSSHCancellationInsensitiveDelay.wait(for: .milliseconds(100))
  }
}

@MainActor
final class SSHOpenSSHDestroyedSurfaceRetainer {
  struct Entry {
    let nativeSurfaceOwner: NSWindow
  }

  struct Snapshot {
    let entryCount: Int
    let capacity: Int
    let retainedReferenceFieldNames: Set<String>
  }

  private let capacity: Int
  private var entries: [Entry] = []

  init(capacity: Int) {
    self.capacity = capacity
  }

  func retain(_ nativeSurfaceOwner: NSWindow) throws {
    guard entries.count < capacity else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "destroyed surface retention capacity exhausted")
    }
    entries.append(Entry(nativeSurfaceOwner: nativeSurfaceOwner))
  }

  var snapshot: Snapshot {
    let fieldNames = entries.reduce(into: Set<String>()) { result, entry in
      for child in Mirror(reflecting: entry).children {
        if let label = child.label { result.insert(label) }
      }
    }
    return Snapshot(
      entryCount: entries.count,
      capacity: capacity,
      retainedReferenceFieldNames: fieldNames
    )
  }
}

private enum SSHOpenSSHCancellationInsensitiveDelay {
  static func wait(for duration: Duration) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: duration)
    while clock.now < deadline {
      await suspendBriefly()
    }
  }

  private static func suspendBriefly() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(10)) {
        continuation.resume()
      }
    }
  }
}

@MainActor
final class SSHOpenSSHClientCleanupProbe {
  var clientExited = false
  var clientPID: Int32?
  var sentSignals: [Int32] = []
  var reaperCompleted = false
  var managedSessionReleased = false
  var terminalSessionReleased = false
  var retainedOwnerIsSafe = false

  var sessionReleased: Bool { managedSessionReleased }

  func capture(_ factory: SSHOpenSSHCapturingSessionFactory) {
    clientExited = factory.didExit
    clientPID = factory.clientPID
    sentSignals = factory.sentSignals
    reaperCompleted = factory.reaperCompleted
    managedSessionReleased = factory.managedSessionReleased
    terminalSessionReleased = factory.terminalSessionReleased
    retainedOwnerIsSafe = factory.isSafeForSurfaceRetention
  }
}

@MainActor
final class SSHOpenSSHCapturingSessionFactory: SSHTerminalSessionFactory {
  private let childTracker: SSHOpenSSHExactChildTracker
  private let cleanupWaitAttempts: Int
  private let invocationOverride: SSHInvocation?
  private let foundation: FoundationSSHTerminalSessionFactory
  private let outputCapture = SSHOpenSSHOutputCapture()
  private var managedSession: HostManagedSSHTerminalSession?
  private(set) var terminalSession: InMemoryTerminalSession?
  private(set) var didExit = false

  var capturedOutput: String { outputCapture.text }
  var clientPID: Int32? { childTracker.clientPID }
  var sentSignals: [Int32] { childTracker.sentSignals }
  var reaperCompleted: Bool { childTracker.reaperCompleted }
  var managedSessionReleased: Bool { managedSession == nil }
  var terminalSessionReleased: Bool { terminalSession == nil }
  var isSafeForSurfaceRetention: Bool {
    managedSessionReleased && terminalSessionReleased && didExit && childTracker.reaperCompleted
  }

  init(cleanupWaitAttempts: Int, invocationOverride: SSHInvocation? = nil) {
    let childTracker = SSHOpenSSHExactChildTracker()
    self.childTracker = childTracker
    self.cleanupWaitAttempts = cleanupWaitAttempts
    self.invocationOverride = invocationOverride
    foundation = FoundationSSHTerminalSessionFactory(
      childProcessReaper: childTracker.makeReaper())
  }

  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExec: @escaping @MainActor () -> Void,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession {
    self.terminalSession = terminalSession
    // Exact-child and trust tests supply commands that must not gain interactive SSH bootstrap.
    let launchRequest = invocationOverride.map { invocation in
      SSHTerminalLaunchRequest(
        workspaceTabID: request.workspaceTabID, paneContentID: request.paneContentID,
        paneIndex: request.paneIndex, launchIdentity: request.launchIdentity,
        argv: invocation, environment: request.environment,
        childEnvironment: request.childEnvironment, profileID: request.profileID,
        effectiveConfiguration: request.effectiveConfiguration, generation: request.generation)
    } ?? request
    let managedSession = try foundation.startSession(
      for: launchRequest,
      terminalSession: terminalSession,
      outputBridge: SSHOpenSSHRecordingOutputReceiver(
        downstream: outputBridge,
        capture: outputCapture
      ),
      onExec: onExec,
      onExit: { [weak self] report in
        self?.didExit = true
        onExit(report)
      }
    )
    self.managedSession = managedSession
    return managedSession
  }

  func writeInput(_ data: Data) { managedSession?.write(data) }

  func requestStop() { managedSession?.close() }

  func stopAndWait() async throws {
    guard managedSession != nil else { return }
    _ = childTracker.send(signal: SIGTERM) { [weak self] _, _ in
      self?.managedSession?.close()
      return 0
    }
    if await waitForOwnedChildExit(attempts: cleanupWaitAttempts) {
      try releaseManagedSession()
      return
    }

    _ = childTracker.send(signal: SIGTERM)
    if await waitForOwnedChildExit(attempts: cleanupWaitAttempts) {
      try releaseManagedSession()
      return
    }

    let killResult = childTracker.send(signal: SIGKILL)
    guard killResult == 0 || (killResult == -1 && errno == ESRCH) else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "exact ssh client SIGKILL failed: \(errno)")
    }
    guard await waitForOwnedChildExit(attempts: 300) else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "ssh client did not exit after exact SIGKILL")
    }
    try releaseManagedSession()
  }

  func waitForClientPID() async throws -> Int32 {
    for _ in 0..<300 {
      if let clientPID { return clientPID }
      try? await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("ssh client PID was not captured")
  }

  private func waitForOwnedChildExit(attempts: Int) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .milliseconds(attempts * 10))
    while clock.now < deadline {
      if didExit && childTracker.reaperCompleted { return true }
      await SSHOpenSSHCancellationInsensitiveDelay.wait(for: .milliseconds(10))
    }
    return didExit && childTracker.reaperCompleted
  }

  private func releaseManagedSession() throws {
    guard didExit, childTracker.reaperCompleted else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "ssh client could not be proven reaped")
    }
    managedSession = nil
    terminalSession = nil
  }
}

final class SSHOpenSSHExactChildTracker: @unchecked Sendable {
  typealias WaitPID = @Sendable (pid_t, UnsafeMutablePointer<Int32>, Int32) -> pid_t
  typealias SignalSender = @Sendable (pid_t, Int32) -> Int32

  private enum Ownership {
    case unregistered
    case owned(pid_t)
    case reaped(pid_t, TerminalProcessExitStatus)
  }

  private let condition = NSCondition()
  private let waitPID: WaitPID
  private let signalSender: SignalSender
  private let didRecordReapBeforeUnlock: @Sendable () -> Void
  private var ownership = Ownership.unregistered
  private var storedSignals: [Int32] = []
  private var storedDeliveredSignals: [Int32] = []

  init(
    waitPID: @escaping WaitPID = { pid, status, options in waitpid(pid, status, options) },
    signalSender: @escaping SignalSender = { pid, signal in kill(pid, signal) },
    didRecordReapBeforeUnlock: @escaping @Sendable () -> Void = {}
  ) {
    self.waitPID = waitPID
    self.signalSender = signalSender
    self.didRecordReapBeforeUnlock = didRecordReapBeforeUnlock
  }

  var clientPID: pid_t? {
    condition.withLock {
      switch ownership {
      case .unregistered: nil
      case .owned(let pid), .reaped(let pid, _): pid
      }
    }
  }
  var sentSignals: [Int32] { condition.withLock { storedSignals } }
  var deliveredSignals: [Int32] { condition.withLock { storedDeliveredSignals } }
  var reaperCompleted: Bool {
    condition.withLock {
      if case .reaped = ownership { return true }
      return false
    }
  }

  func makeReaper() -> SSHChildProcessReaper {
    SSHChildProcessReaper(waitForChild: { [weak self] pid in
      self?.waitForOwnedChild(pid) ?? .unknown
    })
  }

  func send(signal: Int32) -> Int32 {
    send(signal: signal, using: signalSender)
  }

  func send(
    signal: Int32,
    using sender: (pid_t, Int32) -> Int32
  ) -> Int32 {
    condition.lock()
    defer { condition.unlock() }
    guard case .owned(let pid) = ownership else {
      errno = ESRCH
      return -1
    }
    storedSignals.append(signal)
    let result = sender(pid, signal)
    storedDeliveredSignals.append(signal)
    return result
  }

  private func waitForOwnedChild(_ pid: pid_t) -> TerminalProcessExitStatus {
    condition.lock()
    guard case .unregistered = ownership else {
      condition.unlock()
      return .unknown
    }
    ownership = .owned(pid)

    while true {
      var rawStatus: Int32 = 0
      let result = waitPID(pid, &rawStatus, WNOHANG)
      if result == pid {
        let status = Self.decodeWaitStatus(rawStatus)
        ownership = .reaped(pid, status)
        didRecordReapBeforeUnlock()
        condition.broadcast()
        condition.unlock()
        return status
      }
      if result == -1, errno != EINTR {
        ownership = .reaped(pid, .unknown)
        didRecordReapBeforeUnlock()
        condition.broadcast()
        condition.unlock()
        return .unknown
      }
      condition.wait(until: Date(timeIntervalSinceNow: 0.005))
    }
  }

  private static func decodeWaitStatus(_ status: Int32) -> TerminalProcessExitStatus {
    let waitStatus = status & 0x7f
    if waitStatus == 0 { return .exited(code: (status >> 8) & 0xff) }
    if waitStatus != 0x7f { return .signaled(signal: waitStatus) }
    return .unknown
  }
}

private final class SSHOpenSSHRecordingOutputReceiver:
  SSHTerminalOutputReceiving, @unchecked Sendable
{
  private let downstream: SSHTerminalOutputReceiving
  private let capture: SSHOpenSSHOutputCapture

  init(downstream: SSHTerminalOutputReceiving, capture: SSHOpenSSHOutputCapture) {
    self.downstream = downstream
    self.capture = capture
  }

  func receive(_ data: Data) {
    capture.append(data)
    downstream.receive(data)
  }

  func flushIfSurfaceAvailable() {
    downstream.flushIfSurfaceAvailable()
  }
}

private final class SSHOpenSSHOutputCapture: @unchecked Sendable {
  private let lock = NSLock()
  private var storedData = Data()

  func append(_ data: Data) {
    lock.lock()
    storedData.append(data)
    lock.unlock()
  }

  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return String(decoding: storedData, as: UTF8.self)
  }
}

private final class SSHOpenSSHTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  func append(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storedLines
  }

  func records(named name: String) throws -> [[String: Any]] {
    try records().filter { $0["name"] as? String == name }
  }

  func records() throws -> [[String: Any]] {
    try lines.map { line in
      let data = try XCTUnwrap(line.data(using: .utf8))
      return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
  }
}

enum SSHOpenSSHTracePrivacyAuditor {
  static func violations(
    in records: [[String: Any]],
    forbiddenStrings: Set<String>,
    forbiddenIntegers: Set<Int64>
  ) -> [String] {
    records.enumerated().flatMap { index, record in
      violations(
        in: record,
        path: "record[\(index)]",
        forbiddenStrings: forbiddenStrings,
        forbiddenIntegers: forbiddenIntegers
      )
    }
  }

  private static func violations(
    in value: Any,
    path: String,
    forbiddenStrings: Set<String>,
    forbiddenIntegers: Set<Int64>
  ) -> [String] {
    if let dictionary = value as? [String: Any] {
      return dictionary.sorted { $0.key < $1.key }.flatMap { key, nestedValue in
        violations(
          in: nestedValue,
          path: "\(path).\(key)",
          forbiddenStrings: forbiddenStrings,
          forbiddenIntegers: forbiddenIntegers
        )
      }
    }
    if let array = value as? [Any] {
      return array.enumerated().flatMap { index, nestedValue in
        violations(
          in: nestedValue,
          path: "\(path)[\(index)]",
          forbiddenStrings: forbiddenStrings,
          forbiddenIntegers: forbiddenIntegers
        )
      }
    }
    if let string = value as? String {
      if forbiddenStrings.contains(string) { return [path] }
      let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
      if let integer = Int64(trimmed), forbiddenIntegers.contains(integer) {
        return [path]
      }
      return []
    }
    if let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      forbiddenIntegers.contains(number.int64Value),
      number.doubleValue == Double(number.int64Value)
    {
      return [path]
    }
    return []
  }
}

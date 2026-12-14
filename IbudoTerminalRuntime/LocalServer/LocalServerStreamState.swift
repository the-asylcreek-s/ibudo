import Foundation
import GhosttyTerminal
import IbudoCore
import os

/// One server frame, parsed off the main actor.
struct LocalServerFrame: @unchecked Sendable {
  let event: [String: Any]
  let type: String

  init?(_ line: Data) {
    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      let type = event["type"] as? String
    else { return nil }
    self.event = event
    self.type = type
  }
}

/// Output state the surface's resize callback reads on its own thread, before any main actor hop.
final class LocalServerOutputMirror: @unchecked Sendable {
  private let received = OSAllocatedUnfairLock<UInt64?>(initialState: nil)
  private let surface = OSAllocatedUnfairLock<InMemoryTerminalSession?>(initialState: nil)

  var sequence: UInt64? {
    get { received.withLock { $0 } }
    set { received.withLock { $0 = newValue } }
  }

  /// Without a surface session nothing is known to be parsed.
  func attach(_ session: InMemoryTerminalSession) { surface.withLock { $0 = session } }

  func parsedOutput() -> LocalServerTerminalSession.ParsedOutput {
    // The sequence is stored after its bytes are queued, so a sequence read here is either
    // parsed or the surface still reports unparsed output.
    let sequence = sequence
    guard let session = surface.withLock({ $0 }), !session.hasUnparsedOutput else {
      return LocalServerTerminalSession.ParsedOutput(sequence: nil)
    }
    return LocalServerTerminalSession.ParsedOutput(sequence: sequence)
  }
}

/// Pauses the socket reader while the surface's parser is behind. Releasing it wakes a parked
/// reader for good, so a closing connection never waits on a surface that will not drain.
final class LocalServerBackpressureGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var backlogged = false
  private var epoch = 0

  var currentEpoch: Int {
    condition.lock()
    defer { condition.unlock() }
    return epoch
  }

  func setBacklogged(_ value: Bool) {
    condition.lock()
    backlogged = value
    condition.broadcast()
    condition.unlock()
  }

  /// Wakes every reader that waits under an earlier epoch.
  func release() {
    condition.lock()
    epoch += 1
    condition.broadcast()
    condition.unlock()
  }

  func waitWhileBacklogged(epoch expected: Int) {
    condition.lock()
    while backlogged && epoch == expected { condition.wait() }
    condition.unlock()
  }
}

/// State the socket reader and Ghostty's IO thread share with the session. Neither touches the
/// main actor: output goes from the reader to the surface, and keystrokes go to the socket.
final class LocalServerStreamState: @unchecked Sendable {
  struct Route: Sendable {
    var connection: LocalServerConnection?
    /// The current connection's filter. A reader only touches it while no frame is on the main actor.
    var filter = LocalServerQueryFilter()
    var generation = 0
    var supportsInputAcknowledgements = false
    var receivedSnapshot = false
    var terminating = false
    var surfaceAttached = false
    /// The pane follows another viewer's grid, so output waits for the surface to reach it.
    var following = false
    var busy = true
    var hasStarted = false
    var pendingPasteID: UInt64?
    /// Main-actor jobs queued by the IO thread that must run before its next direct write.
    var queuedMainWork = 0
    /// Keystroke-to-output timing for the connection; `transport` labels the log line.
    var echo = EchoTimer()
    var transport = "local"
  }

  /// Mark where unparsed output pauses the reader. Well above the 1 MiB cap on output
  /// buffered for a detached surface, which therefore never pauses it.
  static let backlogHighWater = 4 * 1024 * 1024
  static let backlogLowWater = 1024 * 1024

  let route = OSAllocatedUnfairLock(initialState: Route())
  let mirror = LocalServerOutputMirror()
  let gate = LocalServerBackpressureGate()
  /// Set once, before any connection exists. Weak: the surface's callbacks hold this state.
  weak var memory: InMemoryTerminalSession?

  /// The surface session. Its callbacks run on Ghostty's threads: keystrokes and tracked pastes
  /// reach the socket in Ghostty's IO mailbox order without the main actor, and only a resize
  /// acknowledgement or a failed paste hops to it.
  func makeMemory(
    acknowledge: @escaping @MainActor (Int, Int, LocalServerTerminalSession.ParsedOutput) -> Void,
    finishPaste: @escaping @MainActor (TerminalPasteAcknowledgement) -> Void
  ) -> InMemoryTerminalSession {
    let session = InMemoryTerminalSession(
      write: { [self] data in
        if writesInOrder() {
          sendInput(data)
        } else {
          DispatchQueue.main.async { [self] in
            sendInput(data)
            finishQueuedWork()
          }
        }
      },
      resize: { [self] size in
        // Ghostty has already resized the surface. Output received before the main actor runs this
        // belongs to the new grid, so capture what the surface had parsed now.
        let parsed = mirror.parsedOutput()
        // Keystrokes after this resize wait for it, as the grid they were typed on.
        noteQueuedWork()
        Task { @MainActor [self] in
          defer { finishQueuedWork() }
          acknowledge(Int(size.columns), Int(size.rows), parsed)
        }
      },
      suppressesPixelOnlyResizes: true,
      trackedPaste: { [self] id, bytes in
        let deliver = { [self] in
          let failure: TerminalPasteAcknowledgement?
          switch sendTrackedPaste(id: id, bytes: bytes) {
          case .queued, nil: failure = nil
          case .tooLarge: failure = .tooLarge
          case .unavailable: failure = .outcomeUnknown
          }
          guard let failure else { return }
          // The paste is registered once the main actor returns from starting it.
          DispatchQueue.main.async {
            MainActor.assumeIsolated { finishPaste(failure) }
          }
        }
        if writesInOrder() {
          deliver()
        } else {
          DispatchQueue.main.async { [self] in
            deliver()
            finishQueuedWork()
          }
        }
      }
    )
    // Pause the socket instead of queueing unparsed output without limit.
    session.setOutputBacklogHandler(
      highWater: Self.backlogHighWater, lowWater: Self.backlogLowWater
    ) { [gate] backlogged in gate.setBacklogged(backlogged) }
    memory = session
    return session
  }

  /// Runs on the socket reader. Ordinary output goes straight to the surface, and a `busy` flag it
  /// carries is recorded on the route there; every other frame, and output that changes other
  /// session state, takes the main actor and finishes before the next frame is read, so frames keep
  /// their order.
  func ingest(
    _ line: Data, generation expected: Int, filter: LocalServerQueryFilter, epoch: Int,
    workingDirectories: ([String]) -> Void,
    mainActor: (LocalServerFrame, @escaping @Sendable () -> Void) -> Void
  ) {
    autoreleasepool {
      guard let frame = LocalServerFrame(line) else { return }
      if frame.type == "output",
        feedDirectly(
          frame, generation: expected, filter: filter, workingDirectories: workingDirectories)
      {
        return
      }
      let delivered = DispatchSemaphore(value: 0)
      mainActor(frame) { delivered.signal() }
      delivered.wait()
    }
    gate.waitWhileBacklogged(epoch: epoch)
  }

  private func feedDirectly(
    _ frame: LocalServerFrame, generation expected: Int, filter: LocalServerQueryFilter,
    workingDirectories: ([String]) -> Void
  ) -> Bool {
    let event = frame.event
    let busy = event["busy"] as? Bool
    let started = (event["pid"] as? Int ?? 0) > 0
    let eligible = route.withLock { route in
      let eligible =
        route.generation == expected && route.receivedSnapshot && route.surfaceAttached
        && !route.following && (!started || route.hasStarted)
      if eligible, let busy { route.busy = busy }
      return eligible
    }
    guard eligible, let encoded = event["data"] as? String, let data = Data(base64Encoded: encoded)
    else { return false }
    var directories: [String] = []
    let filtered = filter.receive(data) { directories.append($0) }
    let (fed, echo, transport) = route.withLock { route in
      guard route.generation == expected, route.surfaceAttached, !route.following else {
        return (false, nil as Duration?, route.transport)
      }
      memory?.receive(filtered)
      return (true, route.echo.output(.now), route.transport)
    }
    if let echo { PerfTiming.logEcho(transport: transport, elapsed: echo) }
    // After the feed: a resize callback on the surface's thread must never see a sequence
    // whose bytes are not yet queued as unparsed output.
    if fed { mirror.sequence = event["sequence"] as? UInt64 }
    if !directories.isEmpty { workingDirectories(directories) }
    return true
  }

  /// Whether the IO thread may write now. When main-actor work it queued earlier is still pending
  /// (a resize acknowledgement, or a write that went that way), it may not. The caller then writes
  /// from the main actor and calls `finishQueuedWork` after, which keeps its place in line.
  func writesInOrder() -> Bool {
    route.withLock { route in
      guard route.queuedMainWork > 0 else { return true }
      route.queuedMainWork += 1
      return false
    }
  }

  func noteQueuedWork() { route.withLock { $0.queuedMainWork += 1 } }

  func finishQueuedWork() { route.withLock { $0.queuedMainWork -= 1 } }

  /// Keystrokes from Ghostty's IO thread. Once it accepts input the session counts as busy.
  func sendInput(_ data: Data) {
    let (accepts, connection) = route.withLock { route -> (Bool, LocalServerConnection?) in
      guard route.receivedSnapshot, !route.terminating else { return (false, nil) }
      route.busy = true
      route.echo.input(.now)
      return (true, route.connection)
    }
    guard accepts else { return }
    connection?.send(["op": "input", "data": data.base64EncodedString()])
  }

  /// A tracked paste from Ghostty's IO thread, in order with the keystrokes around it.
  func sendTrackedPaste(id: UInt64, bytes: Data) -> LocalServerConnection.SendResult? {
    let connection = route.withLock { route -> LocalServerConnection? in
      guard route.pendingPasteID == id, route.receivedSnapshot, !route.terminating else {
        return nil
      }
      return route.connection
    }
    guard let connection else { return nil }
    let result = connection.send(
      ["op": "input", "data": bytes.base64EncodedString(), "inputID": String(id)],
      rejectOversizedFrame: true)
    if result == .queued { route.withLock { $0.busy = true } }
    return result
  }
}

import Foundation
import Testing

import IbudoCore

@testable import GhosttyTerminal
@testable import IbudoTerminalRuntime

/// The socket reader feeds the surface itself. These tests drive `ingest` the way the reader does,
/// with a stand-in surface whose parser can be held back.
struct LocalServerStreamStateTests {
  private static func frame(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
  }

  private static func output(_ text: String, busy: Bool? = nil, sequence: UInt64 = 1) throws -> Data
  {
    var object: [String: Any] = [
      "type": "output", "sequence": sequence, "data": Data(text.utf8).base64EncodedString(),
    ]
    object["busy"] = busy
    return try frame(object)
  }

  /// A state with a live route, as after the first snapshot, and a surface whose writes land in `log`.
  private func makeState(
    log: EventLog, gate: DispatchSemaphore? = nil, highWater: Int = 4096, lowWater: Int = 1024
  ) -> (state: LocalServerStreamState, memory: InMemoryTerminalSession) {
    let state = LocalServerStreamState()
    let memory = InMemoryTerminalSession(
      write: { _ in }, resize: { _ in },
      surfaceWrite: { _, data in
        gate?.wait()
        log.append("surface:" + String(decoding: data, as: UTF8.self))
      })
    memory.setSurface(UnsafeMutableRawPointer(bitPattern: 0x200))
    memory.setOutputBacklogHandler(highWater: highWater, lowWater: lowWater) {
      [gate = state.gate] in
      gate.setBacklogged($0)
    }
    state.memory = memory
    state.route.withLock {
      $0.generation = 1
      $0.receivedSnapshot = true
      $0.surfaceAttached = true
      $0.busy = false
      $0.hasStarted = true
    }
    return (state, memory)
  }

  private func ingest(
    _ state: LocalServerStreamState, _ line: Data, log: EventLog, epoch: Int = 0,
    generation: Int = 1, filter: LocalServerQueryFilter = LocalServerQueryFilter()
  ) {
    state.ingest(
      line, generation: generation, filter: filter, epoch: epoch,
      workingDirectories: { log.append("cwd:" + $0.joined(separator: ",")) },
      mainActor: { frame, delivered in
        log.append("main:" + frame.type)
        delivered()
      })
  }

  @Test func otherFramesKeepTheirPlaceBetweenOutput() throws {
    let log = EventLog()
    let (state, memory) = makeState(log: log)
    let filter = LocalServerQueryFilter()
    // A frame handled on the main actor sees every earlier output already queued for the surface.
    for line in [
      try Self.output("one", sequence: 1),
      try Self.frame(["type": "status", "busy": false, "sequence": 1]),
      try Self.output("two", sequence: 2),
      try Self.frame(["type": "exited", "exitCode": 0, "sequence": 2]),
    ] {
      state.ingest(
        line, generation: 1, filter: filter, epoch: 0, workingDirectories: { _ in },
        mainActor: { frame, delivered in
          log.append("main:\(frame.type) after output \(state.mirror.sequence ?? 0)")
          delivered()
        })
    }
    #expect(memory.waitForPendingOutput())
    #expect(
      log.values.filter { $0.hasPrefix("main:") }
        == ["main:status after output 1", "main:exited after output 2"])
    #expect(log.values.filter { $0.hasPrefix("surface:") } == ["surface:one", "surface:two"])
  }

  @Test func outputThatChangesSessionStateTakesTheMainActor() throws {
    let log = EventLog()
    let (state, memory) = makeState(log: log)
    // The first sign of a process on a session that has not started needs the main actor.
    state.route.withLock { $0.hasStarted = false }
    let started: [String: Any] = [
      "type": "output", "sequence": 1, "pid": 42, "data": Data("x".utf8).base64EncodedString(),
    ]
    ingest(state, try Self.frame(started), log: log)
    state.route.withLock { $0.hasStarted = true }
    // A follower waits for its grid before output, which only the main actor knows.
    state.route.withLock { $0.following = true }
    ingest(state, try Self.output("z"), log: log)
    #expect(memory.waitForPendingOutput())
    #expect(log.values.filter { $0.hasPrefix("main:") } == ["main:output", "main:output"])
    #expect(log.values.filter { $0.hasPrefix("surface:") }.isEmpty)
  }

  @Test func busyFlagOnEligibleOutputIsRecordedWithoutTheMainActor() throws {
    let log = EventLog()
    let (state, memory) = makeState(log: log)
    // Typing marks the route busy; the idle prompt's echo says it is not.
    state.route.withLock { $0.busy = true }
    ingest(state, try Self.output("echo", busy: false), log: log)
    #expect(state.route.withLock { $0.busy } == false)
    ingest(state, try Self.output("run", busy: true, sequence: 2), log: log)
    #expect(state.route.withLock { $0.busy })
    #expect(memory.waitForPendingOutput())
    #expect(log.values.filter { $0.hasPrefix("main:") }.isEmpty)
    #expect(log.values.filter { $0.hasPrefix("surface:") } == ["surface:echo", "surface:run"])
  }

  @Test func staleGenerationOutputIsDropped() throws {
    let log = EventLog()
    let (state, memory) = makeState(log: log)
    ingest(state, try Self.output("late"), log: log, generation: 0)
    // A stale frame is no longer handled on the reader: it goes to the main actor, which drops it.
    #expect(log.values == ["main:output"])
    #expect(memory.pendingOutputByteCount == 0)
  }

  @Test func reportsWorkingDirectoriesOnceInOrderAndPassesOutputThrough() throws {
    let log = EventLog()
    let (state, memory) = makeState(log: log)
    let osc = "a\u{1b}]7;file://h/one\u{07}b\u{1b}]7;file://h/two\u{1b}\\c"
    ingest(state, try Self.output(osc), log: log)
    #expect(memory.waitForPendingOutput())
    #expect(log.values.filter { $0.hasPrefix("surface:") } == ["surface:" + osc])
    #expect(log.values.filter { $0.hasPrefix("cwd:") } == ["cwd:file://h/one,file://h/two"])
  }

  @Test func answeredQueriesNeverReachTheSurface() throws {
    let log = EventLog()
    let (state, memory) = makeState(log: log)
    ingest(state, try Self.output("a\u{1b}[6nb\u{1b}]11;?\u{07}c"), log: log)
    #expect(memory.waitForPendingOutput())
    #expect(log.values == ["surface:abc"])
  }

  @Test(.timeLimit(.minutes(1))) func readerPausesAtHighWaterAndResumesAtLowWater() async throws {
    let log = EventLog()
    let parserGate = DispatchSemaphore(value: 0)
    let (state, memory) = makeState(log: log, gate: parserGate)
    let filter = LocalServerQueryFilter()
    let chunk = String(repeating: "a", count: 512)
    let ingested = Counter()
    let reader = Task.detached { [self] in
      for index in 0..<40 {
        ingest(state, try Self.output(chunk, sequence: UInt64(index)), log: log, filter: filter)
        ingested.increment()
      }
    }
    // Held parser: the reader stops once about highWater bytes are queued, well short of 40 chunks.
    try await waitFor { ingested.value >= 4 }
    try await Task.sleep(for: .milliseconds(50))
    let pausedAt = ingested.value
    try await Task.sleep(for: .milliseconds(100))
    #expect(ingested.value == pausedAt)
    #expect(pausedAt < 40)

    for _ in 0..<40 { parserGate.signal() }
    try await reader.value
    #expect(ingested.value == 40)
    #expect(memory.waitForPendingOutput())
  }

  @Test(.timeLimit(.minutes(1))) func closingAConnectionReleasesAPausedReader() async throws {
    let log = EventLog()
    let parserGate = DispatchSemaphore(value: 0)
    let (state, memory) = makeState(log: log, gate: parserGate, highWater: 1024, lowWater: 0)
    defer { withExtendedLifetime(memory) {} }
    let ingested = Counter()
    let epoch = state.gate.currentEpoch
    let reader = Task.detached { [self] in
      for index in 0..<10 {
        ingest(
          state, try Self.output(String(repeating: "b", count: 600), sequence: UInt64(index)),
          log: log, epoch: epoch)
        ingested.increment()
      }
    }
    // The reader is inside its second `ingest` call, parked, when one call has returned.
    try await waitFor { ingested.value >= 1 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(ingested.value < 10)

    // The parser stays stuck; closing the connection still lets the reader leave.
    state.gate.release()
    try await waitFor { ingested.value == 10 }
    for _ in 0..<20 { parserGate.signal() }
    try await reader.value
  }

  @Test(.timeLimit(.minutes(1))) func readerPausesOnMainActorPathWhileBacklogged() async throws {
    let log = EventLog()
    let parserGate = DispatchSemaphore(value: 0)
    let (state, memory) = makeState(log: log, gate: parserGate, highWater: 1024, lowWater: 256)
    state.route.withLock { $0.following = true }
    let filter = LocalServerQueryFilter()
    let chunk = String(repeating: "c", count: 512)
    let ingested = Counter()
    let reader = Task.detached {
      for index in 0..<12 {
        let line = try Self.output(chunk, sequence: UInt64(index))
        state.ingest(
          line, generation: 1, filter: filter, epoch: 0, workingDirectories: { _ in },
          mainActor: { frame, delivered in
            if let encoded = frame.event["data"] as? String,
              let data = Data(base64Encoded: encoded)
            {
              memory.receive(data)
            }
            delivered()
          })
        ingested.increment()
      }
    }
    try await waitFor { ingested.value >= 1 }
    try await Task.sleep(for: .milliseconds(50))
    let pausedAt = ingested.value
    try await Task.sleep(for: .milliseconds(100))
    #expect(ingested.value == pausedAt)
    #expect(pausedAt < 12)

    for _ in 0..<12 { parserGate.signal() }
    try await reader.value
    #expect(ingested.value == 12)
    #expect(memory.waitForPendingOutput())
  }

  private func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
  }
}

struct EchoTimerTests {
  private let t0 = ContinuousClock.now

  @Test func secondInputWhilePendingKeepsTheStart() {
    var timer = EchoTimer()
    timer.input(t0)
    timer.input(t0 + .milliseconds(30))
    #expect(timer.output(t0 + .milliseconds(50)) == .milliseconds(50))
  }

  @Test func outputReturnsElapsedAndClears() {
    var timer = EchoTimer()
    timer.input(t0)
    #expect(timer.output(t0 + .milliseconds(12)) == .milliseconds(12))
    #expect(timer.output(t0 + .milliseconds(20)) == nil)
  }

  @Test func outputWithNothingPendingReturnsNil() {
    var timer = EchoTimer()
    #expect(timer.output(t0) == nil)
  }

  @Test func gapOverTwoSecondsReturnsNilAndClears() {
    var timer = EchoTimer()
    timer.input(t0)
    #expect(timer.output(t0 + .milliseconds(2_001)) == nil)
    timer.input(t0 + .seconds(3))
    #expect(timer.output(t0 + .seconds(3) + .milliseconds(5)) == .milliseconds(5))
  }
}

private final class EventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []
  var values: [String] { lock.withLock { storage } }
  func append(_ value: String) { lock.withLock { storage.append(value) } }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}

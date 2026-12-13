import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHCapabilityProcessSwiftPMTests", .serialized)
struct SSHCapabilityProcessSwiftPMTests {
  @Test func drainsFullStdoutAndStderrWithoutDeadlock() async throws {
    let adapter = SSHCapabilityProcessAdapter()
    let script = "head -c 200000 /dev/zero; head -c 200000 /dev/zero >&2"
    let result = await adapter.run(
      SSHCapabilityProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", script],
        environment: [:],
        identity: identity(.probe),
        deadline: .seconds(5),
        stdoutLimit: 64 * 1024,
        stderrLimit: 64 * 1024
      ))

    #expect(result.exitCode == 0)
    #expect(result.stdout.count == 64 * 1024)
    #expect(result.stderr.count == 64 * 1024)
    #expect(result.stdoutTruncated)
    #expect(result.stderrTruncated)
  }

  @Test func closesStdinSoChildObservesEOF() async {
    let result = await SSHCapabilityProcessAdapter().run(
      SSHCapabilityProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", "if read value; then exit 2; else printf eof; fi"],
        environment: [:],
        identity: identity(.bootstrap),
        deadline: .seconds(2)
      ))
    #expect(result.exitCode == 0)
    #expect(String(decoding: result.stdout, as: UTF8.self) == "eof")
  }

  @Test func concurrentChildrenDoNotInheritPeerPipes() async {
    for _ in 0..<8 {
      let results = await withTaskGroup(of: SSHCapabilityProcessResult.self) { group in
        for _ in 0..<12 {
          group.addTask {
            await SSHCapabilityProcessAdapter().run(
              SSHCapabilityProcessInvocation(
                executablePath: "/bin/sh",
                arguments: ["-c", "cat >/dev/null; printf stdout; printf stderr >&2"],
                environment: [:],
                identity: identity(.probe),
                deadline: .seconds(2)
              ))
          }
        }
        return await group.reduce(into: []) { $0.append($1) }
      }
      #expect(results.allSatisfy { $0.exitCode == 0 })
      #expect(results.allSatisfy { String(decoding: $0.stdout, as: UTF8.self) == "stdout" })
      #expect(results.allSatisfy { String(decoding: $0.stderr, as: UTF8.self) == "stderr" })
    }
  }

  @Test func unrelatedFoundationSpawnCannotInheritCapabilityDescriptors() async throws {
    for _ in 0..<8 {
      let observation = DescriptorCreationObservation()
      let adapter = SSHCapabilityProcessAdapter(
        terminationGrace: .milliseconds(30),
        onGroupRelinquished: {},
        signalObserver: { _, _ in },
        onDescriptorCreationBoundary: {
          if observation.markFirstBoundary() { observation.allowCreation.wait() }
        }
      )
      let capability = Task {
        await adapter.run(
          SSHCapabilityProcessInvocation(
            executablePath: "/bin/sh",
            arguments: ["-c", "cat >/dev/null; printf stdout; printf stderr >&2"],
            environment: [:],
            identity: identity(.probe),
            deadline: .milliseconds(200)
          ))
      }
      while !observation.didReachBoundary {
        try await Task.sleep(for: .milliseconds(1))
      }
      let unrelated = Process()
      unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
      unrelated.arguments = ["0.5"]
      try unrelated.run()
      observation.allowCreation.signal()
      let result = await capability.value
      if unrelated.isRunning { unrelated.terminate() }
      #expect(result.exitCode == 0)
      #expect(String(decoding: result.stdout, as: UTF8.self) == "stdout")
      #expect(String(decoding: result.stderr, as: UTF8.self) == "stderr")
    }
  }

  @Test func boundedOutputRetainsTail() async {
    let result = await SSHCapabilityProcessAdapter().run(
      SSHCapabilityProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", "printf 1234567890END >&2"],
        environment: [:],
        identity: identity(.probe),
        deadline: .seconds(2),
        stderrLimit: 6
      ))
    #expect(String(decoding: result.stderr, as: UTF8.self) == "890END")
    #expect(result.stderrTruncated)
  }

  @Test func deadlineTerminatesOnlyOwnedProcessGroupAndReapsLeader() async throws {
    let unrelated = Process()
    unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
    unrelated.arguments = ["5"]
    try unrelated.run()
    defer { if unrelated.isRunning { unrelated.terminate() } }

    let result = await SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(100)).run(
      SSHCapabilityProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", "trap '' TERM; sleep 5 & wait"],
        environment: [:],
        identity: identity(.cleanup),
        deadline: .milliseconds(150)
      ))

    #expect(result.timedOut)
    #expect(result.processGroupID == result.processID)
    #expect(result.wasReaped)
    #expect(kill(unrelated.processIdentifier, 0) == 0)
  }

  @Test func cancellationRacingRegistrationStopsExactGroup() async throws {
    let adapter = SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(50))
    let task = Task {
      await adapter.run(
        SSHCapabilityProcessInvocation(
          executablePath: "/bin/sleep",
          arguments: ["5"],
          environment: [:],
          identity: identity(.primary),
          deadline: .seconds(10)
        ))
    }
    task.cancel()
    let result = await task.value
    #expect(result.cancelled)
  }

  @Test func blockedStdinCannotDelayCancellation() async {
    let adapter = SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(50))
    let task = Task {
      await adapter.run(
        SSHCapabilityProcessInvocation(
          executablePath: "/bin/sh",
          arguments: ["-c", "trap '' TERM; sleep 5"],
          environment: [:],
          identity: identity(.upload),
          deadline: .seconds(5),
          stdin: Data(repeating: 7, count: 4 * 1024 * 1024)
        ))
    }
    try? await Task.sleep(for: .milliseconds(80))
    task.cancel()
    let result = await task.value
    #expect(result.cancelled)
    #expect(result.processGroupTerminated)
  }

  @Test func leaderExitStillKillsDescendantHoldingPipes() async throws {
    let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let result = await SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(50)).run(
      SSHCapabilityProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", "sleep 5 & echo $! > \(fixture.path); exit 0"],
        environment: [:],
        identity: identity(.cleanup),
        deadline: .seconds(1)
      ))

    #expect(result.exitCode == 0)
    #expect(result.processGroupTerminated)
    let childPID = try Int32(
      String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
    #expect(kill(childPID, 0) == -1)
  }

  @Test func streamingProcessSupportsHandshakeAndBidirectionalLifetime() async throws {
    let adapter = SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(50))
    let process = try await adapter.startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", "while IFS= read -r line; do printf 'reply:%s\\n' \"$line\"; done"],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(2)
      ))
    try await process.write(Data("one\n".utf8))
    #expect(try await readLine(from: process) == "reply:one\n")
    #expect(process.acceptHandshake())
    try await Task.sleep(for: .milliseconds(180))
    try await process.write(Data("two\n".utf8))
    #expect(try await readLine(from: process) == "reply:two\n")
    await process.closeStdin()
    let result = await process.wait()
    #expect(result.exitCode == 0)
    #expect(result.wasReaped)
  }

  @Test func concurrentStreamingWritesRemainOrderedAtomicFrames() async throws {
    let process = try await SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(30)
    ).startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/cat",
        arguments: [],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(1)
      ))
    #expect(process.acceptHandshake())
    let firstFrame = Data(repeating: 65, count: 256 * 1024)
    let secondFrame = Data(repeating: 66, count: 256 * 1024)
    let reader = Task { try await readToEnd(from: process) }
    let firstWrite = Task { try await process.write(firstFrame) }
    try await Task.sleep(for: .milliseconds(2))
    let secondWrite = Task { try await process.write(secondFrame) }
    try await firstWrite.value
    try await secondWrite.value
    await process.closeStdin()
    let output = try await reader.value
    let result = await process.wait()
    let framesStayedOrdered = output == firstFrame + secondFrame
    #expect(result.exitCode == 0)
    #expect(framesStayedOrdered)
  }

  @Test func streamingCloseSerializesAfterInflightWrite() async throws {
    for _ in 0..<10 {
      let process = try await SSHCapabilityProcessAdapter(
        terminationGrace: .milliseconds(30)
      ).startStreaming(
        SSHCapabilityStreamingProcessInvocation(
          executablePath: "/bin/sh",
          arguments: ["-c", "cat >/dev/null"],
          environment: [:],
          identity: identity(.filesystem),
          handshakeDeadline: .seconds(1)
        ))
      #expect(process.acceptHandshake())
      let write = Task { try await process.write(Data(repeating: 7, count: 512 * 1024)) }
      try await Task.sleep(for: .milliseconds(1))
      await process.closeStdin()
      try await write.value
      let result = await process.wait()
      #expect(result.exitCode == 0)
      #expect(result.wasReaped)
    }
  }

  @Test func retainedCompletedStreamingHandleClosesStdoutDescriptor() async throws {
    let process = try await SSHCapabilityProcessAdapter().startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/usr/bin/true",
        arguments: [],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(1)
      ))
    #expect(process.acceptHandshake())
    let result = await process.wait()

    #expect(process.stdoutCloseSucceededForTesting)
    #expect(await process.wait() == result)
    _ = process
  }

  @Test func terminalCloseWaitsForConcurrentReadToReachEOF() async throws {
    let process = try await SSHCapabilityProcessAdapter().startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", "sleep 0.05; printf payload"],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(1)
      ))
    #expect(process.acceptHandshake())
    let reader = Task { try await readToEnd(from: process) }
    let result = await process.wait()
    let output = try await reader.value

    #expect(String(decoding: output, as: UTF8.self) == "payload")
    #expect(result.exitCode == 0)
    #expect(process.stdoutCloseSucceededForTesting)
  }

  @Test func completedStreamingReadNeverTouchesReusedDescriptor() async throws {
    let process = try await SSHCapabilityProcessAdapter().startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/usr/bin/true",
        arguments: [],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(1)
      ))
    #expect(process.acceptHandshake())
    _ = await process.wait()
    let readCalls = process.stdoutReadCallCountForTesting
    #expect(try await process.read(maxBytes: 4) == nil)
    #expect(process.stdoutReadCallCountForTesting == readCalls)
  }

  @Test func streamingHandshakeDeadlineAndCancellationReapExactGroup() async throws {
    let adapter = SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(50))
    let timedOut = try await adapter.startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/sleep",
        arguments: ["5"],
        environment: [:],
        identity: identity(.filesystem),
        handshakeDeadline: .milliseconds(80)
      ))
    let timeoutResult = await timedOut.wait()
    #expect(timeoutResult.timedOut)
    #expect(timeoutResult.processGroupTerminated)
    #expect(!timedOut.acceptHandshake())
    timedOut.cancel()
    #expect(await timedOut.wait() == timeoutResult)

    let cancelled = try await adapter.startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/sleep",
        arguments: ["5"],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(2)
      ))
    cancelled.cancel()
    #expect(!cancelled.acceptHandshake())
    let cancelResult = await cancelled.wait()
    #expect(cancelResult.cancelled)
    #expect(cancelResult.processGroupTerminated)
  }

  @Test func cancellingReadBlockedBeforeSystemCallCompletesWithoutManualRelease() async throws {
    let barrier = CancellableStreamingReadBarrier()
    let adapter = SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(50),
      onGroupRelinquished: {},
      signalObserver: { _, _ in },
      beforeStreamingRead: { _ in try await barrier.wait() }
    )
    let process = try await adapter.startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/sleep",
        arguments: ["5"],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(2)
      ))
    #expect(process.acceptHandshake())
    let completion = StreamingReadCompletion()
    let read = Task {
      defer { completion.finish() }
      return try await process.read(maxBytes: 1)
    }
    await barrier.waitUntilBlocked()
    read.cancel()
    process.cancel()
    for _ in 0..<100 where !completion.isFinished {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(completion.isFinished)
    await #expect(throws: CancellationError.self) { try await read.value }
    #expect((await process.wait()).cancelled)
  }

  @Test func handshakeDeadlineAndAcceptanceHaveOneAtomicWinner() async throws {
    let observation = HandshakeDeadlineObservation()
    let adapter = SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(50),
      onGroupRelinquished: {},
      signalObserver: { _, _ in },
      onHandshakeDeadlineDecision: {
        observation.markDeadlineDecision()
        observation.allowDecision.wait()
      }
    )
    let process = try await adapter.startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/sleep",
        arguments: ["5"],
        environment: [:],
        identity: identity(.filesystem),
        handshakeDeadline: .zero
      ))
    while !observation.didReachDeadlineDecision {
      try await Task.sleep(for: .milliseconds(1))
    }
    let acceptance = Task {
      let accepted = process.acceptHandshake()
      observation.markAcceptanceFinished()
      return accepted
    }
    try await Task.sleep(for: .milliseconds(20))
    #expect(!observation.didFinishAcceptance)
    observation.allowDecision.signal()
    let accepted = await acceptance.value
    #expect(!accepted)
    let result = await process.wait()
    #expect(result.timedOut)

    for _ in 0..<20 {
      let repeated = try await SSHCapabilityProcessAdapter(
        terminationGrace: .milliseconds(20)
      ).startStreaming(
        SSHCapabilityStreamingProcessInvocation(
          executablePath: "/bin/sleep",
          arguments: ["5"],
          environment: [:],
          identity: identity(.filesystem),
          handshakeDeadline: .zero
        ))
      #expect(!repeated.acceptHandshake())
      #expect((await repeated.wait()).timedOut)
    }
  }

  @Test func preCancelledStreamingStartNeverSpawnsChild() async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: marker) }
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await SSHCapabilityProcessAdapter().startStreaming(
        SSHCapabilityStreamingProcessInvocation(
          executablePath: "/bin/sh",
          arguments: ["-c", "touch \(marker.path); sleep 5"],
          environment: [:],
          identity: identity(.primary),
          handshakeDeadline: .seconds(1)
        ))
    }
    do {
      _ = try await task.value
      Issue.record("Pre-cancelled streaming start unexpectedly succeeded")
    } catch is CancellationError {
    }
    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  @Test func cancellationAfterGroupRelinquishCannotSignalAgain() async {
    let observation = GroupRelinquishObservation()
    let adapter = SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(50),
      onGroupRelinquished: {
        observation.markRelinquished()
        observation.allowDrain.wait()
      },
      signalObserver: { _, _ in observation.recordSignal() }
    )
    let task = Task {
      await adapter.run(
        SSHCapabilityProcessInvocation(
          executablePath: "/bin/sh",
          arguments: ["-c", "printf done"],
          environment: [:],
          identity: identity(.probe),
          deadline: .seconds(2)
        ))
    }
    while !observation.didRelinquish { try? await Task.sleep(for: .milliseconds(5)) }
    let signalsBeforeCancellation = observation.signalCount
    task.cancel()
    observation.allowDrain.signal()
    _ = await task.value
    #expect(observation.signalCount == signalsBeforeCancellation)
  }

  @Test(.timeLimit(.minutes(1))) func idleReadsWakeOnDataInsteadOfPolling() async throws {
    let process = try await SSHCapabilityProcessAdapter().startStreaming(
      SSHCapabilityStreamingProcessInvocation(
        executablePath: "/bin/sh",
        arguments: ["-c", "sleep 0.3; printf a; sleep 0.3; printf b"],
        environment: [:],
        identity: identity(.primary),
        handshakeDeadline: .seconds(2)
      ))
    #expect(process.acceptHandshake())
    var data = Data()
    while data.count < 2, let chunk = try await process.read(maxBytes: 16) { data.append(chunk) }
    #expect(String(decoding: data, as: UTF8.self) == "ab")
    // Polling every 5 ms would have read about 120 times while the child slept.
    #expect(process.stdoutReadCallCountForTesting <= 10)
    #expect(try await process.read(maxBytes: 16) == nil)
    _ = await process.wait()
  }

  @Test(.timeLimit(.minutes(1))) func cancellingAReadWaitingForDataThrowsAndReleasesTheDescriptor()
    async throws
  {
    let process = try await SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(50))
      .startStreaming(
        SSHCapabilityStreamingProcessInvocation(
          executablePath: "/bin/sleep",
          arguments: ["5"],
          environment: [:],
          identity: identity(.primary),
          handshakeDeadline: .seconds(2)
        ))
    #expect(process.acceptHandshake())
    let read = Task { try await process.read(maxBytes: 1) }
    // Parked on the empty pipe: the first read found nothing to take.
    for _ in 0..<400 where process.stdoutReadCallCountForTesting == 0 {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: .milliseconds(50))
    read.cancel()
    await #expect(throws: CancellationError.self) { try await read.value }
    process.cancel()
    let result = await process.wait()
    #expect(result.cancelled)
    #expect(process.stdoutCloseSucceededForTesting)
  }

  @Test(.timeLimit(.minutes(1))) func waitUntilExitReturnsOnExitOrAtTheDeadline() async throws {
    let process = try await SSHCapabilityProcessAdapter(terminationGrace: .milliseconds(50))
      .startStreaming(
        SSHCapabilityStreamingProcessInvocation(
          executablePath: "/bin/sleep",
          arguments: ["5"],
          environment: [:],
          identity: identity(.primary),
          handshakeDeadline: .seconds(2)
        ))
    #expect(process.acceptHandshake())
    #expect(await process.waitUntilExit(before: .now + .milliseconds(100)) == false)

    let waiting = Task { await process.waitUntilExit(before: .now + .seconds(30)) }
    let results = Task { await process.wait() }
    try await Task.sleep(for: .milliseconds(50))
    process.cancel()
    #expect(await waiting.value)
    #expect((await results.value).cancelled)
    // A process that already ended answers at once, however far the deadline is.
    #expect(await process.waitUntilExit(before: .now + .seconds(30)))
  }

  private func readLine(from process: SSHCapabilityStreamingProcess) async throws -> String {
    var data = Data()
    while !data.contains(10) {
      if let chunk = try await process.read(maxBytes: 64) { data.append(chunk) }
    }
    return String(decoding: data, as: UTF8.self)
  }

  private func readToEnd(from process: SSHCapabilityStreamingProcess) async throws -> Data {
    var data = Data()
    while let chunk = try await process.read(maxBytes: 16 * 1024) { data.append(chunk) }
    return data
  }

  private func identity(_ role: SSHCapabilityProcessRole) -> SSHCapabilityProcessIdentity {
    SSHCapabilityProcessIdentity(
      paneContentID: "process-tests",
      generation: SSHCapabilityConnectionGeneration(),
      role: role
    )
  }
}

private actor CancellableStreamingReadBarrier {
  private var continuation: CheckedContinuation<Void, Never>?
  private var blocked = false

  func wait() async throws {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        blocked = true
        self.continuation = continuation
      }
    } onCancel: {
      Task { await self.cancel() }
    }
    try Task.checkCancellation()
  }

  func waitUntilBlocked() async {
    while !blocked { await Task.yield() }
  }

  private func cancel() {
    continuation?.resume()
    continuation = nil
  }
}

private final class StreamingReadCompletion: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false

  var isFinished: Bool { lock.withLock { finished } }
  func finish() { lock.withLock { finished = true } }
}

private struct SSHCapabilityProcessInvocation {
  let executablePath: String
  let arguments: [String]
  let environment: [String: String]
  let identity: SSHCapabilityProcessIdentity
  let deadline: Duration
  let stdoutLimit: Int
  let stderrLimit: Int
  let stdin: Data?

  init(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    identity: SSHCapabilityProcessIdentity,
    deadline: Duration,
    stdoutLimit: Int = 64 * 1024,
    stderrLimit: Int = 64 * 1024,
    stdin: Data? = nil
  ) {
    self.executablePath = executablePath
    self.arguments = arguments
    self.environment = environment
    self.identity = identity
    self.deadline = deadline
    self.stdoutLimit = stdoutLimit
    self.stderrLimit = stderrLimit
    self.stdin = stdin
  }
}

private struct SSHCapabilityStreamingProcessInvocation {
  let executablePath: String
  let arguments: [String]
  let environment: [String: String]
  let identity: SSHCapabilityProcessIdentity
  let handshakeDeadline: Duration
  let stderrLimit: Int

  init(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    identity: SSHCapabilityProcessIdentity,
    handshakeDeadline: Duration = .seconds(10),
    stderrLimit: Int = 64 * 1024
  ) {
    self.executablePath = executablePath
    self.arguments = arguments
    self.environment = environment
    self.identity = identity
    self.handshakeDeadline = handshakeDeadline
    self.stderrLimit = stderrLimit
  }
}

extension SSHCapabilityProcessAdapter {
  fileprivate func run(
    _ invocation: SSHCapabilityProcessInvocation
  ) async -> SSHCapabilityProcessResult {
    await runForTesting(
      executablePath: invocation.executablePath,
      arguments: invocation.arguments,
      environment: invocation.environment,
      identity: invocation.identity,
      deadline: invocation.deadline,
      stdoutLimit: invocation.stdoutLimit,
      stderrLimit: invocation.stderrLimit,
      stdin: invocation.stdin
    )
  }

  fileprivate func startStreaming(
    _ invocation: SSHCapabilityStreamingProcessInvocation
  ) async throws -> SSHCapabilityStreamingProcess {
    try await startStreamingForTesting(
      executablePath: invocation.executablePath,
      arguments: invocation.arguments,
      environment: invocation.environment,
      identity: invocation.identity,
      handshakeDeadline: invocation.handshakeDeadline,
      stderrLimit: invocation.stderrLimit
    )
  }
}

private final class GroupRelinquishObservation: @unchecked Sendable {
  let allowDrain = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var relinquished = false
  private var signals = 0

  var didRelinquish: Bool { lock.withLock { relinquished } }
  var signalCount: Int { lock.withLock { signals } }

  func markRelinquished() { lock.withLock { relinquished = true } }
  func recordSignal() { lock.withLock { signals += 1 } }
}

private final class HandshakeDeadlineObservation: @unchecked Sendable {
  let allowDecision = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var reachedDeadlineDecision = false
  private var acceptanceFinished = false

  var didReachDeadlineDecision: Bool { lock.withLock { reachedDeadlineDecision } }
  var didFinishAcceptance: Bool { lock.withLock { acceptanceFinished } }

  func markDeadlineDecision() { lock.withLock { reachedDeadlineDecision = true } }
  func markAcceptanceFinished() { lock.withLock { acceptanceFinished = true } }
}

private final class DescriptorCreationObservation: @unchecked Sendable {
  let allowCreation = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var reachedBoundary = false

  var didReachBoundary: Bool { lock.withLock { reachedBoundary } }

  func markFirstBoundary() -> Bool {
    lock.withLock {
      guard !reachedBoundary else { return false }
      reachedBoundary = true
      return true
    }
  }
}

import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRemoteSyncLifecycleSwiftPMTests")
struct GitRemoteSyncLifecycleSwiftPMTests {
  @Test
  func commandStartIsVisibleWhileRunnerIsBlocked() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let gate = RemoteSyncQueueStartGate()
    let sink = RemoteSyncLifecycleSink()
    let service = GitRemoteSyncService(
      commandRunner: LifecycleBlockedRunner(gate: gate), operationQueue: GitOperationQueue(),
      authorityAcquirer: fixture.authorities, contextGeneration: { _ in 7 })
    let task = Task {
      await service.execute(
        action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
        operationID: GitOperationID("live-start"), requestID: GitRequestID("live-start"),
        lifecycleObserver: sink.record)
    }
    await gate.waitUntilEntered()
    #expect(sink.events.map(\.phase) == [.preflightStarted, .preflightCompleted, .commandStarted])
    try await Task.sleep(for: .milliseconds(30))
    await gate.release()
    _ = await task.value
    let completion = try #require(sink.events.first { $0.phase == .commandCompleted })
    #expect(completion.command == .fetch)
    #expect(completion.commandStartDisposition == .started)
    #expect(completion.processOutcome == .succeeded)
    #expect(sink.recordedAt(completion.phase).timeIntervalSince(completion.startedAt) >= 0.025)
    #expect(sink.events.last?.phase == .operationCompleted)
    #expect(sink.events.last?.outcome == .succeeded)
  }

  @Test
  func failedLaunchHasNoStartedEvent() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let sink = RemoteSyncLifecycleSink()
    let service = GitRemoteSyncService(
      commandRunner: GitProcessCommandRunner(
        gitExecutableURL: URL(fileURLWithPath: "/no-such-git")),
      operationQueue: GitOperationQueue(), authorityAcquirer: fixture.authorities,
      contextGeneration: { _ in 7 })
    let result = await service.execute(
      action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("launch-failed"), requestID: GitRequestID("launch-failed"),
      lifecycleObserver: sink.record)
    #expect(result.commandStartDisposition == .notStarted)
    #expect(!sink.events.contains { $0.phase == .commandStarted })
    let failure = try #require(sink.events.first { $0.phase == .commandFailed })
    #expect(failure.commandStartDisposition == .notStarted)
    #expect(failure.diagnosticCode == "git_remote_process_not_started")
    #expect(!sink.events.contains { $0.phase == .preflightRejected })
  }

  @Test
  func realProcessReportsStartBeforeTimeout() async {
    let sink = RemoteSyncLifecycleSink()
    let result = await GitFoundationProcessExecutor().run(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/usr/bin/tail"), arguments: ["-f", "/dev/null"],
        environment: [:], standardInput: .closed, timeout: 0.1,
        terminationGraceInterval: 0.05, stdoutLimit: 16, stderrLimit: 16),
      onStart: { sink.record(.init(phase: .commandStarted)) })
    #expect(result.didStart)
    #expect(result.timedOut)
    #expect(sink.events.count == 1)
    #expect(Date().timeIntervalSince(sink.recordedAt(.commandStarted)) >= 0.075)
  }

  @Test
  func reconciliationSurroundsReadbackAndFinalOutcomeFollows() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let sink = RemoteSyncLifecycleSink()
    let before = GitCommandResult.succeeded(
      stdout: Data("1111111111111111111111111111111111111111\trefs/heads/review\n".utf8),
      stderr: Data())
    await fixture.runner.setResults([
      before, .failed(exitCode: 1, stdout: Data(), stderr: Data("private output".utf8)), before,
    ])
    _ = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("readback"), requestID: GitRequestID("readback"),
      lifecycleObserver: sink.record)
    #expect(
      sink.events.map(\.phase) == [
        .preflightStarted, .preflightCompleted, .commandCompleted, .commandFailed,
        .reconciliationStarted, .commandCompleted, .reconciliationCompleted, .operationCompleted,
      ])
    #expect(sink.events.compactMap(\.command) == [.observation, .push, .readback])
    #expect(sink.events.last?.outcome == .notApplied(.rejected))
    #expect(sink.events.last?.diagnosticCode == "git_remote_push_not_applied")
  }
}

private struct LifecycleBlockedRunner: GitCommandRunning {
  let gate: RemoteSyncQueueStartGate

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await run(request, onStart: {})
  }

  func run(
    _ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void
  ) async -> GitCommandResult {
    onStart()
    await gate.enterAndWait()
    return .succeeded(stdout: Data(), stderr: Data())
  }
}

private final class RemoteSyncLifecycleSink: @unchecked Sendable {
  private let lock = NSLock()
  private var records: [(GitRemoteSyncLifecycleEvent, Date)] = []

  var events: [GitRemoteSyncLifecycleEvent] {
    lock.withLock { records.map(\.0) }
  }

  func record(_ event: GitRemoteSyncLifecycleEvent) {
    lock.withLock { records.append((event, Date())) }
  }

  func recordedAt(_ phase: GitRemoteSyncLifecycleEvent.Phase) -> Date {
    lock.withLock { records.first { $0.0.phase == phase }!.1 }
  }
}

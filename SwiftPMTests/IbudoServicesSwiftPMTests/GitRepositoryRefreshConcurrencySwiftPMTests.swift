import Foundation
import IbudoCore
import IbudoServices
import Testing

struct GitRepositoryRefreshConcurrencySwiftPMTests {
  @Test
  func everySliceReadIsInFlightAtOnce() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let reads: Set<String> = ["remote", "for-each-ref", "latest-commit", "status", "log", "stash"]
    let runner = HeldReadsRunner()
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(), commandRunner: runner)

    let refresh = Task { await service.refresh(repoRoot: repo.root.path) }
    // Bounded, so reads that wait for each other fail the expectation instead of hanging.
    for _ in 0..<1_000 where await runner.arrived != reads {
      try await Task.sleep(for: .milliseconds(2))
    }
    let inFlight = await runner.arrived
    await runner.open()
    let outcome = await refresh.value

    #expect(inFlight == reads)
    #expect(outcome.error == nil)
  }

  @Test
  func workingTreeFailureStillCompletesEverySlice() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store, commandRunner: FailingStatusRunner())

    let outcome = await service.refresh(repoRoot: repo.root.path)

    let model = try #require(await store.model(for: repo.root.path))
    #expect(outcome.error?.operationFamily == .status)
    #expect(outcome.successfulSlices == [.branch, .history, .stash])
    #expect(model.pendingRefreshes.isEmpty)
    #expect(model.historyRefresh.hasSuccessfulValue)
    #expect(model.stashRefresh.hasSuccessfulValue)
    #expect(model.workingTreeRefresh.state == .failed)
  }
}

/// Holds every command until opened.
private actor HeldReadsRunner: GitCommandRunning {
  private(set) var arrived: Set<String> = []
  private var isOpen = false
  private var held: [CheckedContinuation<Void, Never>] = []

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let command = request.arguments.first ?? ""
    arrived.insert(command == "log" && request.arguments.last == "--" ? "latest-commit" : command)
    if !isOpen { await withCheckedContinuation { held.append($0) } }
    return await SynchronousGitCommandRunner().run(request)
  }

  func open() {
    isOpen = true
    held.forEach { $0.resume() }
    held = []
  }
}

private struct FailingStatusRunner: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    guard request.arguments.first == "status" else {
      return await SynchronousGitCommandRunner().run(request)
    }
    return .failed(exitCode: 1, stdout: Data(), stderr: Data("forced failure".utf8))
  }
}

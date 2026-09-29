import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRepositoryEndpointStateSwiftPMTests")
struct GitRepositoryEndpointStateSwiftPMTests {
  @Test
  func cacheRefreshInvalidationAndPendingOperationsStayOnTheirEndpoint() async throws {
    let first = try identity(address: "one.invalid")
    let second = try identity(address: "two.invalid")
    let store = GitRepositoryStore()
    let requestA = await store.beginRefresh(repositoryID: first, slices: [.workingTree])
    let requestB = await store.beginRefresh(repositoryID: second, slices: [.workingTree])
    #expect(requestA.refreshGeneration == 1)
    #expect(requestB.refreshGeneration == 1)
    let snapshot = GitRepositorySnapshot(
      repositoryID: first, displayName: "first", availability: .init(state: .available))
    let rejected = await store.completeRefresh(
      request: requestB, result: .success(snapshot), slices: [.workingTree])
    #expect(rejected.error?.code == .staleResult)
    let accepted = await store.completeRefresh(
      request: requestA, result: .success(snapshot), slices: [.workingTree])
    #expect(accepted.snapshot?.repositoryID == first)
    #expect(await store.model(for: second)?.currentSnapshot.repositoryID == second)
    #expect(await store.model(for: first.root) == nil)
    await store.invalidate(slices: [.workingTree], repositoryID: first)
    #expect(await store.model(for: first)?.invalidatedSlices == [.workingTree])
    #expect(await store.model(for: second)?.invalidatedSlices == [])
    let pending = GitPendingOperation(
      id: GitOperationID("pending"), family: .stage, repoRoot: second.root, repositoryID: second)
    await store.recordPendingOperation(pending)
    #expect(await store.model(for: second)?.pendingOperations == [pending])
    #expect(await store.model(for: first)?.pendingOperations == [])
    await store.clearPendingOperation(pending)
    #expect(await store.model(for: second)?.pendingOperations == [])
  }

  @Test
  func queueDoesNotBlockAnotherEndpointWithTheSamePath() async throws {
    let first = try identity(address: "one.invalid")
    let second = try identity(address: "two.invalid")
    let queue = GitOperationQueue()
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let firstTask = Task {
      try await queue.enqueue(GitOperationRequest(
        operationID: GitOperationID("first"), family: .stage,
        repoRoot: first.root, repositoryID: first)
      ) { _ in
        entered.continuation.yield(())
        for await _ in release.stream { break }
        return GitOperationCompletion()
      }
    }
    var entrance = entered.stream.makeAsyncIterator()
    await entrance.next()
    let timeout = Task {
      try await Task.sleep(for: .seconds(2))
      release.continuation.finish()
    }
    defer {
      timeout.cancel()
      release.continuation.finish()
      entered.continuation.finish()
    }
    _ = try await queue.enqueue(GitOperationRequest(
      operationID: GitOperationID("second"), family: .stage,
      repoRoot: second.root, repositoryID: second)
    ) { _ in GitOperationCompletion() }
    #expect(await queue.pendingOperations(repositoryID: first).count == 1)
    #expect(await queue.pendingOperations(repositoryID: second).isEmpty)
    release.continuation.finish()
    _ = try await firstTask.value
  }

  @Test
  func commandAndDiffRequestsPreserveRemoteIdentityAndLocalRunnerRefusesIt() async throws {
    let remote = try identity(address: "remote.invalid")
    let request = GitCommandRequest(
      repoRoot: remote.root, repositoryID: remote, arguments: ["status"],
      timeout: 1, requestID: GitRequestID("remote"))
    let result = await GitProcessCommandRunner().run(request)
    #expect(!result.didStart)
    #expect(!result.succeeded)
    #expect(request.repositoryID == remote)
    let captured = GitCapturedDiffRequest(
      repoRoot: remote.root, repositoryID: remote, requestID: GitRequestID("captured"),
      documentID: "document", generation: 1,
      source: .commit(objectID: try GitObjectID(String(repeating: "a", count: 40))))
    #expect(captured.repositoryID == remote)
    let operation = GitOperationRequest(
      operationID: GitOperationID("operation"), family: .stage,
      repoRoot: remote.root, repositoryID: remote)
    let roundTrip = try JSONDecoder().decode(
      GitOperationRequest.self, from: JSONEncoder().encode(operation))
    #expect(roundTrip.repositoryID == remote)
    var legacy = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(operation)) as? [String: Any])
    legacy.removeValue(forKey: "repositoryID")
    #expect(try JSONDecoder().decode(
      GitOperationRequest.self, from: JSONSerialization.data(withJSONObject: legacy))
      .repositoryID.endpoint == .local)
  }

  private func identity(address: String) throws -> GitRepositoryID {
    let profile = try SSHProfileEditableDraft(displayName: "test", address: address)
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    return GitRepositoryID(
      root: "/home/coder/project", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
  }
}

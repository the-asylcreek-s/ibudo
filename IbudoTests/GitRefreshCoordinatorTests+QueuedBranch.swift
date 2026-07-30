import Foundation
import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension GitRefreshCoordinatorTests {
  func testPromotedBranchWatchRefreshRevalidatesDemandBeforeAcquisition() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = QueuedBranchSliceRecorder()
    let publications = QueuedBranchSliceRecorder()
    let submissions = QueuedBranchSubmissionRecorder()
    let acquisitionGate = QueuedBranchAcquisitionGate()
    let coordinatorReference = QueuedBranchCoordinatorReference()
    let watch = QueuedBranchTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let sidebar = try queuedBranchSidebarDemand(repositoryID)
    let changes = try queuedBranchChangesDemand(repositoryID)
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      beforeAcquisition: { _ in await acquisitionGate.wait() },
      allowsWatcherBranch: { repositoryID in
        await MainActor.run {
          coordinatorReference.coordinator?.allowsWatcherBranchAcquisition(repositoryID) ?? false
        }
      },
      acquire: { request in
        await acquisitions.append(request.requestedSlices)
        return nil
      },
      didComplete: { result in
        await publications.append(result.request.requestedSlices)
      }
    )
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.queuedBranchLayout(repositoryID) },
      startWatching: { _ in watch },
      submit: { repositoryID, effect, receipts in
        await coalescer.submit(
          repositoryID: repositoryID,
          effect: effect,
          consumerReceipts: receipts
        )
        await submissions.recordSubmission()
        if effect.triggers != [.watcher] {
          await coalescer.drain(repositoryID: repositoryID)
        }
      },
      removeAllDemand: { repositoryID in
        await coalescer.removeAllDemand(repositoryID: repositoryID)
      }
    )
    coordinatorReference.coordinator = coordinator

    await coordinator.reconcile(
      demands: [sidebar, changes],
      presentedSlices: [repositoryID: [.branch, .workingTree]]
    )
    watch.emit(.signal(.headReplacement))
    await submissions.waitForCount(2)
    await scheduler.advance()
    await acquisitionGate.waitUntilBlocked()

    await coordinator.reconcile(
      demands: [changes],
      presentedSlices: [repositoryID: [.workingTree]]
    )
    await acquisitionGate.release()
    await coalescer.drain(repositoryID: repositoryID)

    let requestedSlices = await acquisitions.values()
    let publishedSlices = await publications.values()
    XCTAssertEqual(requestedSlices[0], [.branch, .workingTree])
    XCTAssertEqual(requestedSlices[1], [.workingTree])
    XCTAssertEqual(publishedSlices[0], [.branch, .workingTree])
    XCTAssertEqual(publishedSlices[1], [.workingTree])
  }

  func testMixedWatcherAndManualRefreshRevalidatesBranchDemandBeforeAcquisition() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = QueuedBranchSliceRecorder()
    let publications = QueuedBranchSliceRecorder()
    let triggers = QueuedBranchTriggerRecorder()
    let submissions = QueuedBranchSubmissionRecorder()
    let acquisitionGate = QueuedBranchAcquisitionGate()
    let coordinatorReference = QueuedBranchCoordinatorReference()
    let watch = QueuedBranchTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let sidebar = try queuedBranchSidebarDemand(repositoryID)
    let changes = try queuedBranchChangesDemand(repositoryID)
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      beforeAcquisition: { _ in await acquisitionGate.wait() },
      allowsWatcherBranch: { repositoryID in
        await MainActor.run {
          coordinatorReference.coordinator?.allowsWatcherBranchAcquisition(repositoryID) ?? false
        }
      },
      acquire: { request in
        await acquisitions.append(request.requestedSlices)
        await triggers.append(request.effect.triggers)
        return nil
      },
      didComplete: { result in
        await publications.append(result.request.requestedSlices)
      }
    )
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.queuedBranchLayout(repositoryID) },
      startWatching: { _ in watch },
      submit: { repositoryID, effect, receipts in
        await coalescer.submit(
          repositoryID: repositoryID,
          effect: effect,
          consumerReceipts: receipts
        )
        await submissions.recordSubmission()
        if effect.triggers != [.watcher] {
          await coalescer.drain(repositoryID: repositoryID)
        }
      },
      removeAllDemand: { repositoryID in
        await coalescer.removeAllDemand(repositoryID: repositoryID)
      }
    )
    coordinatorReference.coordinator = coordinator

    await coordinator.reconcile(
      demands: [sidebar, changes],
      presentedSlices: [repositoryID: [.branch, .workingTree]]
    )
    watch.emit(.signal(.headReplacement))
    await submissions.waitForCount(2)
    let manualRefresh = Task { @MainActor in
      await coordinator.submitImmediate(
        repositoryID: repositoryID,
        trigger: .manual,
        slices: [.workingTree],
        consumerReceipts: []
      )
    }
    await acquisitionGate.waitUntilBlocked()

    await coordinator.reconcile(
      demands: [changes],
      presentedSlices: [repositoryID: [.workingTree]]
    )
    await acquisitionGate.release()
    await manualRefresh.value

    let requestedSlices = await acquisitions.values()
    let publishedSlices = await publications.values()
    let acquiredTriggers = await triggers.values()
    XCTAssertEqual(requestedSlices[0], [.branch, .workingTree])
    XCTAssertEqual(requestedSlices[1], [.workingTree])
    XCTAssertEqual(publishedSlices[0], [.branch, .workingTree])
    XCTAssertEqual(publishedSlices[1], [.workingTree])
    XCTAssertEqual(acquiredTriggers[1], [.manual, .watcher])
  }

  func testMixedWatcherAndMutationRefreshPreservesRequiredBranchAcquisition() async {
    let acquisitions = QueuedBranchSliceRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: ManualGitRefreshCoalescerScheduler(),
      allowsWatcherBranch: { _ in false },
      acquire: { request in
        await acquisitions.append(request.requestedSlices)
        return nil
      }
    )

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.branch],
        triggers: [.watcher],
        eventCount: 1
      )
    )
    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.branch],
        triggers: [.mutation],
        requestCount: 1
      )
    )
    await coalescer.drain(repositoryID: repositoryID)

    let requestedSlices = await acquisitions.values()
    XCTAssertEqual(requestedSlices, [[.branch]])
  }

  private func queuedBranchSidebarDemand(
    _ repositoryID: GitRepositoryID
  ) throws -> GitRepositoryDemand {
    let receipt = try GitSidebarRefreshReceipt(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      sourcePaneContentID: "terminal",
      resolvedContextGeneration: 1,
      terminalProviderGeneration: 1,
      repositoryID: repositoryID,
      repoRoot: repositoryID.root
    )
    return try GitRepositoryDemand(
      id: GitRepositoryDemandID("sidebar:tab"),
      repositoryID: repositoryID,
      source: .sidebar(receipt)
    )
  }

  private func queuedBranchChangesDemand(
    _ repositoryID: GitRepositoryID
  ) throws -> GitRepositoryDemand {
    let receipt = GitChangesPaneRefreshReceipt(
      paneContentID: "changes",
      capturedRepositoryID: repositoryID,
      paneAcquisitionGeneration: 0,
      activeSourceMode: .workingTree
    )
    return try GitRepositoryDemand(
      id: GitRepositoryDemandID("changes:changes"),
      repositoryID: repositoryID,
      source: .changesPane(receipt)
    )
  }

  nonisolated private static func queuedBranchLayout(
    _ repositoryID: GitRepositoryID
  ) throws -> GitRepositoryWatchLayout {
    try GitRepositoryWatchLayout(
      repositoryID: repositoryID,
      worktreeRoot: repositoryID.root,
      worktreeGitDirectory: "\(repositoryID.root)/.git",
      commonGitDirectory: "\(repositoryID.root)/.git",
      indexPath: "\(repositoryID.root)/.git/index",
      headPath: "\(repositoryID.root)/.git/HEAD",
      refsDirectory: "\(repositoryID.root)/.git/refs",
      packedRefsPath: "\(repositoryID.root)/.git/packed-refs",
      stashRefPath: "\(repositoryID.root)/.git/refs/stash"
    )
  }
}

@MainActor
private final class QueuedBranchCoordinatorReference {
  weak var coordinator: GitRefreshCoordinator?
}

private actor QueuedBranchSliceRecorder {
  private var slices: [Set<GitRepositoryRefreshSlice>] = []

  func append(_ value: Set<GitRepositoryRefreshSlice>) {
    slices.append(value)
  }

  func values() -> [Set<GitRepositoryRefreshSlice>] {
    slices
  }
}

private actor QueuedBranchTriggerRecorder {
  private var triggers: [Set<GitRepositoryRefreshTrigger>] = []

  func append(_ value: Set<GitRepositoryRefreshTrigger>) {
    triggers.append(value)
  }

  func values() -> [Set<GitRepositoryRefreshTrigger>] {
    triggers
  }
}

private actor QueuedBranchAcquisitionGate {
  private var entryCount = 0
  private var continuation: CheckedContinuation<Void, Never>?

  func wait() async {
    entryCount += 1
    guard entryCount == 2 else { return }
    await withCheckedContinuation { continuation in
      self.continuation = continuation
    }
  }

  func waitUntilBlocked() async {
    while continuation == nil {
      await Task.yield()
    }
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }
}

private actor QueuedBranchSubmissionRecorder {
  private var count = 0

  func recordSubmission() {
    count += 1
  }

  func waitForCount(_ expectedCount: Int) async {
    while count < expectedCount {
      await Task.yield()
    }
  }
}

private final class QueuedBranchTestWatch: GitRepositoryWatchSubscription,
  @unchecked Sendable
{
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date())
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation

  init() {
    var continuation: AsyncStream<GitRepositoryWatchItem>.Continuation!
    items = AsyncStream { continuation = $0 }
    self.continuation = continuation
  }

  func emit(_ item: GitRepositoryWatchItem) {
    continuation.yield(item)
  }

  func stop() {
    continuation.finish()
  }
}

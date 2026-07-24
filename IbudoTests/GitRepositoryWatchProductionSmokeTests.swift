import Foundation
import IbudoCore
import IbudoServices
import XCTest

final class GitRepositoryWatchProductionSmokeTests: XCTestCase {
  func testOrdinaryRepositoryReportsWorktreeIndexHeadAndRefChanges() async throws {
    try requireSmoke()
    let fixture = try GitWatchSmokeFixture()
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    try fixture.configureIdentity(at: fixture.root)
    let tracked = fixture.root.appendingPathComponent("tracked.txt")
    try "initial".write(to: tracked, atomically: true, encoding: .utf8)
    try fixture.git(["-C", fixture.root.path, "add", "tracked.txt"])
    try fixture.git(["-C", fixture.root.path, "commit", "-m", "initial"])
    let layout = try await GitRepositoryWatchLayoutResolver().resolve(
      repositoryID: GitRepositoryID(root: fixture.root.path),
      requestID: GitRequestID("ordinary-smoke")
    )
    let subscription = await GitRepositoryWatchService().startWatching(layout)
    let collector = GitRepositoryWatchSmokeCollector(subscription.items)
    defer { subscription.stop() }
    try await Task.sleep(for: .milliseconds(300))

    let untracked = fixture.root.appendingPathComponent("untracked.txt")
    let untrackedCursor = await collector.eventCount()
    try "untracked".write(to: untracked, atomically: true, encoding: .utf8)
    let untrackedEvent = await collector.event(
      after: untrackedCursor,
      matching: {
        $0.roles.contains(.worktree)
          && $0.path == untracked.path
      },
      timeout: .seconds(5)
    )
    let untrackedSnapshot = await collector.snapshot()
    XCTAssertNotNil(untrackedEvent, untrackedSnapshot)

    let trackedCursor = await collector.eventCount()
    try Data("modified".utf8).write(to: tracked, options: [])
    let trackedEvent = await collector.event(
      after: trackedCursor,
      matching: {
        $0.roles.contains(.worktree)
          && $0.path == tracked.path
          && $0.signals.contains(.worktreeContent(.changed))
      },
      timeout: .seconds(5)
    )
    let trackedSnapshot = await collector.snapshot()
    XCTAssertNotNil(trackedEvent, trackedSnapshot)

    let indexCursor = await collector.eventCount()
    try fixture.git(["-C", fixture.root.path, "add", "untracked.txt"])
    let indexEvent = await collector.event(
      after: indexCursor,
      matching: { $0.roles.contains(.index) && $0.path == layout.indexPath },
      timeout: .seconds(5)
    )
    let indexSnapshot = await collector.snapshot()
    XCTAssertNotNil(indexEvent, indexSnapshot)

    let headCursor = await collector.eventCount()
    try fixture.git(["-C", fixture.root.path, "checkout", "-b", "watch-head"])
    let headEvent = await collector.event(
      after: headCursor,
      matching: { $0.roles.contains(.head) && $0.path == layout.headPath },
      timeout: .seconds(5)
    )
    let headSnapshot = await collector.snapshot()
    XCTAssertNotNil(headEvent, headSnapshot)

    let refsCursor = await collector.eventCount()
    try fixture.git(["-C", fixture.root.path, "branch", "watch-ref"])
    let refsEvent = await collector.event(
      after: refsCursor,
      matching: {
        $0.roles.contains(.refs)
          && $0.path.hasSuffix("/refs/heads/watch-ref")
      },
      timeout: .seconds(5)
    )
    let refsSnapshot = await collector.snapshot()
    XCTAssertNotNil(refsEvent, refsSnapshot)

    try fixture.git(["-C", fixture.root.path, "add", "tracked.txt"])
    let commitCursor = await collector.eventCount()
    try fixture.git(["-C", fixture.root.path, "commit", "-m", "watch commit"])
    let commitEvent = await collector.event(
      after: commitCursor,
      matching: {
        $0.roles.contains(.refs)
          && $0.path.hasSuffix("/refs/heads/watch-head")
      },
      timeout: .seconds(5)
    )
    let commitSnapshot = await collector.snapshot()
    XCTAssertNotNil(commitEvent, commitSnapshot)

    try "reset target".write(to: tracked, atomically: true, encoding: .utf8)
    try fixture.git(["-C", fixture.root.path, "add", "tracked.txt"])
    let resetTargetCursor = await collector.eventCount()
    try fixture.git(["-C", fixture.root.path, "commit", "-m", "reset target"])
    let resetTargetEvent = await collector.event(
      after: resetTargetCursor,
      matching: {
        $0.roles.contains(.refs)
          && $0.path.hasSuffix("/refs/heads/watch-head")
      },
      timeout: .seconds(5)
    )
    let resetTargetSnapshot = await collector.snapshot()
    XCTAssertNotNil(resetTargetEvent, resetTargetSnapshot)

    let resetCursor = await collector.eventCount()
    try fixture.git(["-C", fixture.root.path, "reset", "--hard", "HEAD^"])
    let resetRefEvent = await collector.event(
      after: resetCursor,
      matching: {
        $0.roles.contains(.refs)
          && $0.path.hasSuffix("/refs/heads/watch-head")
      },
      timeout: .seconds(5)
    )
    let resetIndexEvent = await collector.event(
      after: resetCursor,
      matching: { $0.roles.contains(.index) && $0.path == layout.indexPath },
      timeout: .seconds(5)
    )
    let resetSnapshot = await collector.snapshot()
    XCTAssertNotNil(resetRefEvent, resetSnapshot)
    XCTAssertNotNil(resetIndexEvent, resetSnapshot)

    let index = URL(fileURLWithPath: layout.indexPath)
    let indexBackup = index.deletingLastPathComponent().appendingPathComponent("index.watch-backup")
    let deleteCursor = await collector.eventCount()
    try FileManager.default.moveItem(at: index, to: indexBackup)
    let deletedIndexEvent = await collector.event(
      after: deleteCursor,
      matching: {
        $0.path == layout.indexPath
          && $0.roles.contains(.index)
          && ($0.flags.contains(.itemRemoved) || $0.flags.contains(.itemRenamed))
      },
      timeout: .seconds(5)
    )
    let deleteSnapshot = await collector.snapshot()
    XCTAssertNotNil(deletedIndexEvent, deleteSnapshot)

    let recreateCursor = await collector.eventCount()
    try FileManager.default.moveItem(at: indexBackup, to: index)
    let recreatedIndexEvent = await collector.event(
      after: recreateCursor,
      matching: {
        $0.path == layout.indexPath
          && $0.roles.contains(.index)
          && ($0.flags.contains(.itemCreated) || $0.flags.contains(.itemRenamed))
      },
      timeout: .seconds(5)
    )
    let recreateSnapshot = await collector.snapshot()
    XCTAssertNotNil(recreatedIndexEvent, recreateSnapshot)

    let head = URL(fileURLWithPath: layout.headPath)
    let headBackup = head.deletingLastPathComponent().appendingPathComponent("HEAD.watch-backup")
    let headDeleteCursor = await collector.eventCount()
    try FileManager.default.moveItem(at: head, to: headBackup)
    let deletedHeadEvent = await collector.event(
      after: headDeleteCursor,
      matching: {
        $0.path == layout.headPath
          && $0.roles.contains(.head)
          && $0.signals.contains(.headReplacement)
      },
      timeout: .seconds(5)
    )
    let headDeleteSnapshot = await collector.snapshot()
    XCTAssertNotNil(deletedHeadEvent, headDeleteSnapshot)

    let headRecreateCursor = await collector.eventCount()
    try FileManager.default.moveItem(at: headBackup, to: head)
    let recreatedHeadEvent = await collector.event(
      after: headRecreateCursor,
      matching: {
        $0.path == layout.headPath
          && $0.roles.contains(.head)
          && $0.signals.contains(.headReplacement)
      },
      timeout: .seconds(5)
    )
    let headRecreateSnapshot = await collector.snapshot()
    XCTAssertNotNil(recreatedHeadEvent, headRecreateSnapshot)

    try "stash".write(to: tracked, atomically: true, encoding: .utf8)
    try fixture.git(["-C", fixture.root.path, "stash", "push", "-m", "watch stash"])
    try fixture.git(["-C", fixture.root.path, "pack-refs", "--all", "--prune"])
    try await Task.sleep(for: .milliseconds(300))
    let packedRefs = URL(fileURLWithPath: layout.packedRefsPath)
    let packedContents = try String(contentsOf: packedRefs, encoding: .utf8)
    XCTAssertTrue(packedContents.contains(" refs/stash"))
    let withoutStash =
      packedContents
      .split(separator: "\n", omittingEmptySubsequences: false)
      .filter { $0.hasSuffix(" refs/stash") == false }
      .joined(separator: "\n")
    let packedStashCursor = await collector.eventCount()
    try withoutStash.write(to: packedRefs, atomically: true, encoding: .utf8)
    let packedStashEvent = await collector.event(
      after: packedStashCursor,
      matching: {
        $0.path == layout.packedRefsPath
          && $0.roles.contains(.packedRefs)
          && $0.signals.contains(.packedRefsChanged)
      },
      timeout: .seconds(5)
    )
    let packedStashSnapshot = await collector.snapshot()
    XCTAssertNotNil(packedStashEvent, packedStashSnapshot)

    subscription.stop()
    let finished = await collector.finished(timeout: .seconds(2))
    XCTAssertTrue(finished)
    let stoppedCount = await collector.eventCount()
    try "after stop".write(to: tracked, atomically: true, encoding: .utf8)
    try await Task.sleep(for: .milliseconds(300))
    let afterStopCount = await collector.eventCount()
    XCTAssertEqual(afterStopCount, stoppedCount)
  }

  func testLinkedWorktreeReportsWorktreeAdminAndSharedRefChanges() async throws {
    try requireSmoke()
    let fixture = try GitWatchSmokeFixture()
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    try fixture.configureIdentity(at: fixture.root)
    let initial = fixture.root.appendingPathComponent("initial.txt")
    try "initial".write(to: initial, atomically: true, encoding: .utf8)
    try fixture.git(["-C", fixture.root.path, "add", "initial.txt"])
    try fixture.git(["-C", fixture.root.path, "commit", "-m", "initial"])
    let linked = fixture.container.appendingPathComponent("linked", isDirectory: true)
    try fixture.git(["-C", fixture.root.path, "worktree", "add", linked.path, "-b", "linked"])
    let layout = try await GitRepositoryWatchLayoutResolver().resolve(
      repositoryID: GitRepositoryID(root: linked.path),
      requestID: GitRequestID("linked-smoke")
    )
    var linkedGitIsDirectory: ObjCBool = false
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: linked.appendingPathComponent(".git").path,
        isDirectory: &linkedGitIsDirectory
      )
    )
    XCTAssertFalse(linkedGitIsDirectory.boolValue)
    XCTAssertNotEqual(layout.worktreeGitDirectory, layout.commonGitDirectory)
    let subscription = await GitRepositoryWatchService().startWatching(layout)
    let collector = GitRepositoryWatchSmokeCollector(subscription.items)
    defer { subscription.stop() }
    try await Task.sleep(for: .milliseconds(300))

    let linkedFile = linked.appendingPathComponent("linked.txt")
    let worktreeCursor = await collector.eventCount()
    try "linked".write(to: linkedFile, atomically: true, encoding: .utf8)
    let worktreeEvent = await collector.event(
      after: worktreeCursor,
      matching: { $0.roles.contains(.worktree) && $0.path == linkedFile.path },
      timeout: .seconds(5)
    )
    let worktreeSnapshot = await collector.snapshot()
    XCTAssertNotNil(worktreeEvent, worktreeSnapshot)

    let indexCursor = await collector.eventCount()
    try fixture.git(["-C", linked.path, "add", "linked.txt"])
    let indexEvent = await collector.event(
      after: indexCursor,
      matching: { $0.roles.contains(.index) && $0.path == layout.indexPath },
      timeout: .seconds(5)
    )
    let indexSnapshot = await collector.snapshot()
    XCTAssertNotNil(indexEvent, indexSnapshot)

    let refsCursor = await collector.eventCount()
    try fixture.git(["-C", fixture.root.path, "branch", "shared-ref-smoke"])
    let refsEvent = await collector.event(
      after: refsCursor,
      matching: {
        $0.roles.contains(.refs)
          && $0.path.hasPrefix(layout.commonGitDirectory + "/refs/")
          && $0.path.hasSuffix("/shared-ref-smoke")
      },
      timeout: .seconds(5)
    )
    let refsSnapshot = await collector.snapshot()
    XCTAssertNotNil(refsEvent, refsSnapshot)
  }

  @MainActor
  func testRootChangedRecoveryAndDroppedDetailUseProductionWatchAndCoordinatorPath()
    async throws
  {
    try requireSmoke()
    let fixture = try GitWatchSmokeFixture()
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    try fixture.configureIdentity(at: fixture.root)
    let tracked = fixture.root.appendingPathComponent("tracked.txt")
    try "initial".write(to: tracked, atomically: true, encoding: .utf8)
    try fixture.git(["-C", fixture.root.path, "add", "tracked.txt"])
    try fixture.git(["-C", fixture.root.path, "commit", "-m", "initial"])
    let repositoryID = GitRepositoryID(root: fixture.root.path)
    let layout = try await GitRepositoryWatchLayoutResolver().resolve(
      repositoryID: repositoryID,
      requestID: GitRequestID("recovery-smoke")
    )
    let source = GitRepositoryWatchSmokeSource()
    let service = GitRepositoryWatchService(
      source: source,
      validator: GitRepositoryWatchSmokeValidator()
    )
    let refreshes = GitRepositoryWatchSmokeRefreshRecorder()
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { _, _ in layout },
      startWatching: { layout in await service.startWatching(layout) },
      submit: { _, effect, _ in await refreshes.append(effect) },
      removeAllDemand: { _ in }
    )
    let demand = try smokeDemand(repositoryID)

    await coordinator.reconcile(
      demands: [demand],
      presentedSlices: [repositoryID: Set(GitRepositoryRefreshSlice.allCases)]
    )
    await refreshes.waitForCount(1)
    await source.emitLatest(
      .event(path: layout.worktreeRoot, flags: [.rootChanged])
    )
    await source.waitForSessionCount(2)
    await refreshes.waitForCount(2)

    await source.emitLatest(
      .event(path: tracked.path, flags: [.itemModified, .itemIsFile])
    )
    await refreshes.waitForCount(3)
    await source.emitLatest(
      .event(path: layout.worktreeRoot, flags: [.userDropped])
    )
    await refreshes.waitForCount(4)

    let effects = await refreshes.values()
    XCTAssertEqual(effects[1].repositorySlices, Set(GitRepositoryRefreshSlice.allCases))
    XCTAssertEqual(effects[1].invalidatedSlices, [.history, .stash])
    XCTAssertTrue(effects[1].invalidatesActiveDiffs)
    XCTAssertEqual(effects[2].repositorySlices, [.workingTree])
    XCTAssertEqual(effects[3].repositorySlices, Set(GitRepositoryRefreshSlice.allCases))
    XCTAssertEqual(effects[3].invalidatedSlices, [.history, .stash])
    XCTAssertTrue(effects[3].invalidatesActiveDiffs)

    await coordinator.stop()
  }

  private func smokeDemand(_ repositoryID: GitRepositoryID) throws -> GitRepositoryDemand {
    let receipt = try GitSidebarRefreshReceipt(
      workspaceID: "smoke-workspace",
      workspaceTabID: "smoke-tab",
      sourcePaneContentID: "smoke-terminal",
      resolvedContextGeneration: 1,
      terminalProviderGeneration: 1,
      repositoryID: repositoryID,
      repoRoot: repositoryID.root
    )
    return try GitRepositoryDemand(
      id: GitRepositoryDemandID("smoke-sidebar"),
      repositoryID: repositoryID,
      source: .sidebar(receipt)
    )
  }

  private func requireSmoke() throws {
    guard ProcessInfo.processInfo.environment["IBUDO_REAL_FILE_WATCHER_SMOKE"] == "1" else {
      throw XCTSkip("IBUDO_REAL_FILE_WATCHER_SMOKE=1 is not set")
    }
  }
}

private struct GitRepositoryWatchSmokeValidator: GitRepositoryWatchLayoutValidating {
  func validate(
    _ layout: GitRepositoryWatchLayout,
    requestID: GitRequestID
  ) async throws -> GitRepositoryWatchLayout {
    layout
  }
}

private final class GitRepositoryWatchSmokeSource:
  GitRepositoryWatchSourceStreaming, @unchecked Sendable
{
  private let lock = NSLock()
  private var continuations: [AsyncStream<GitRepositoryRawWatchItem>.Continuation] = []

  func stream(
    for layout: GitRepositoryWatchLayout
  ) async -> GitRepositoryRawWatchSession {
    let stream = AsyncStream<GitRepositoryRawWatchItem> { continuation in
      lock.withLock { continuations.append(continuation) }
    }
    return GitRepositoryRawWatchSession(
      items: stream,
      startOutcome: .started(at: Date())
    )
  }

  func emitLatest(_ item: GitRepositoryRawWatchItem) {
    lock.withLock { continuations.last?.yield(item) }
  }

  func waitForSessionCount(_ count: Int) async {
    while lock.withLock({ continuations.count < count }) {
      await Task.yield()
    }
  }
}

private actor GitRepositoryWatchSmokeRefreshRecorder {
  private var effects: [GitRepositoryRefreshEffect] = []

  func append(_ effect: GitRepositoryRefreshEffect) {
    effects.append(effect)
  }

  func waitForCount(_ count: Int) async {
    while effects.count < count {
      await Task.yield()
    }
  }

  func values() -> [GitRepositoryRefreshEffect] {
    effects
  }
}

private struct GitWatchSmokeFixture {
  let container: URL
  let root: URL

  init() throws {
    let base = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent(".ibudo-git-watch-smoke", isDirectory: true)
    container = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
    root = container.appendingPathComponent("repository", isDirectory: true)
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
  }

  func configureIdentity(at repository: URL) throws {
    try git(["-C", repository.path, "config", "user.email", "test@example.com"])
    try git(["-C", repository.path, "config", "user.name", "Test"])
  }

  func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    let errorPipe = Pipe()
    process.standardError = errorPipe
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let message =
        String(
          data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
          encoding: .utf8
        ) ?? ""
      throw GitWatchSmokeError.gitFailed(arguments, message)
    }
  }

  func remove() {
    let base = container.deletingLastPathComponent()
    try? FileManager.default.removeItem(at: container)
    let contents =
      (try? FileManager.default.contentsOfDirectory(
        at: base,
        includingPropertiesForKeys: nil
      )) ?? []
    if contents.isEmpty {
      try? FileManager.default.removeItem(at: base)
    }
  }
}

private enum GitWatchSmokeError: Error {
  case gitFailed([String], String)
}

private actor GitRepositoryWatchSmokeCollector {
  private var events: [GitRepositoryWatchEvent] = []
  private var terminalSignals: [GitRepositoryWatchSignal] = []
  private var didFinish = false

  init(_ stream: AsyncStream<GitRepositoryWatchItem>) {
    Task {
      for await item in stream {
        switch item {
        case .event(let event):
          await append(event)
        case .signal(let signal):
          await append(signal)
        }
      }
      await finish()
    }
  }

  func event(
    after start: Int,
    matching predicate: @escaping @Sendable (GitRepositoryWatchEvent) -> Bool,
    timeout: Duration
  ) async -> GitRepositoryWatchEvent? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if let match = events.dropFirst(start).first(where: predicate) {
        return match
      }
      try? await Task.sleep(for: .milliseconds(40))
    }
    return events.dropFirst(start).first(where: predicate)
  }

  func eventCount() -> Int {
    events.count
  }

  func finished(timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if didFinish { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return didFinish
  }

  func snapshot() -> String {
    "events=\(events) terminalSignals=\(terminalSignals)"
  }

  private func append(_ event: GitRepositoryWatchEvent) {
    events.append(event)
  }

  private func append(_ signal: GitRepositoryWatchSignal) {
    terminalSignals.append(signal)
  }

  private func finish() {
    didFinish = true
  }
}

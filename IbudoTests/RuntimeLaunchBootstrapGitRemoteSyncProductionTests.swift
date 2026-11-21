import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@MainActor
final class RuntimeLaunchBootstrapGitRemoteSyncProductionTests: XCTestCase {
  func testEqualGenerationReplacementTabCannotAuthorizeOriginatingQueuedWork() async throws {
    let fixture = try ProductionRemoteSyncRepository()
    defer { fixture.remove() }
    let runtime = try makeRuntime(defaultTerminalCWD: fixture.local.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let firstTabID = runtime.workspaceTabStore.selectedTabID
    let first = try resolvedContext(in: runtime)
    let authority = try await XCTUnwrap(
      runtime.gitRuntimeCoordinator.acquireRemoteSyncAuthority
    ).acquire(
      repoRoot: first.repoRoot, contextGeneration: first.contextGeneration,
      requestID: GitRequestID("originating-authority"))
    guard case .created(let secondTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected replacement tab")
    }
    await runtime.reconcileGitFocusedRepoRuntime()
    let second = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: secondTabID)?.state.resolvedContext)
    XCTAssertEqual(first.contextGeneration, second.contextGeneration)

    let gate = ProductionRemoteSyncQueueGate()
    let runner = ProductionRemoteSyncRecordingRunner()
    let service = GitRemoteSyncService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(beforeStartGateOpen: { await gate.enterAndWait() }),
      authorityAcquirer: ProductionFixedRemoteSyncAuthority(authority: authority),
      contextGeneration: { _ in first.contextGeneration },
      executionContextMatches: { executionContext, repositoryID in
        await MainActor.run {
          runtime.gitFocusedRepoRuntimeStore.matchesRemoteSyncExecutionContext(
            executionContext, repositoryID: repositoryID)
        }
      })
    let originating = GitRemoteSyncExecutionContext(
      workspaceID: first.workspaceID, workspaceTabID: first.workspaceTabID,
      sourcePaneContentID: first.sourcePaneContentID,
      contextGeneration: first.contextGeneration)
    let queued = Task {
      await service.execute(
        action: .fetch(try! GitRemoteName("origin")), capturedAuthority: authority,
        operationID: GitOperationID("originating-tab"),
        requestID: GitRequestID("originating-tab"), executionContext: originating)
    }
    await gate.waitUntilEntered()
    XCTAssertEqual(
      runtime.workspaceTabStore.closeTab(firstTabID),
      .closed(selectedTabID: secondTabID))
    await runtime.reconcileGitFocusedRepoRuntime()
    await gate.release()

    let stale = await queued.value
    XCTAssertEqual(stale.commandStartDisposition, .notStarted)
    XCTAssertEqual(stale.outcome, .stale)
    let staleRequests = await runner.requests
    XCTAssertTrue(staleRequests.isEmpty)

    let exact = GitRemoteSyncExecutionContext(
      workspaceID: second.workspaceID, workspaceTabID: second.workspaceTabID,
      sourcePaneContentID: second.sourcePaneContentID,
      contextGeneration: second.contextGeneration)
    let exactResult = await GitRemoteSyncService(
      commandRunner: runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: ProductionFixedRemoteSyncAuthority(authority: authority),
      contextGeneration: { _ in second.contextGeneration },
      executionContextMatches: { executionContext, repositoryID in
        await MainActor.run {
          runtime.gitFocusedRepoRuntimeStore.matchesRemoteSyncExecutionContext(
            executionContext, repositoryID: repositoryID)
        }
      }
    ).execute(
      action: .fetch(try GitRemoteName("origin")), capturedAuthority: authority,
      operationID: GitOperationID("exact-tab"), requestID: GitRequestID("exact-tab"),
      executionContext: exact)
    XCTAssertEqual(exactResult.outcome, .succeeded)
    let exactRequests = await runner.requests
    XCTAssertEqual(exactRequests.map(\.arguments), [["fetch", "--", "origin"]])
  }

  func testProductionFetchDispatchUsesAppOwnedRemoteSyncCoordinator() async throws {
    let fixture = try ProductionRemoteSyncRepository()
    defer { fixture.remove() }
    let runtime = try makeRuntime(defaultTerminalCWD: fixture.local.path)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
        context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_git_sidebar")))
    let branchPublished = await waitUntilGitContext(timeout: 30) {
      runtime.gitFocusedRepoRuntimeStore.model(
        for: runtime.workspaceTabStore.selectedTabID
      )?.state.resolvedContext?.snapshot?.configuredRemoteNames
        == [try! GitRemoteName("origin")]
    }
    guard branchPublished else { return XCTFail("Remote context was not published") }
    let context = try resolvedContext(in: runtime)
    let request = ActionRequest(id: "git.fetch")

    XCTAssertTrue(runtime.actionDispatcher.requiresAsyncDispatch(request))
    let coordinator = try XCTUnwrap(
      runtime.gitRuntimeCoordinator.remoteSyncWorkflowCoordinator)
    XCTAssertNotNil(runtime.gitRuntimeCoordinator.acquireRemoteSyncAuthority)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      request,
      context: runtime.currentActionContext())
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.fetch")))

    await coordinator.waitForIdle()
    XCTAssertEqual(
      coordinator.projection(for: context.repositoryID)?.lastInlineOutcome,
      .succeeded)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.currentRemoteSyncProjection(
        repositoryID: context.repositoryID)?.lastInlineOutcome,
      .succeeded)
  }
}

private struct ProductionFixedRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring {
  let authority: GitRemoteSyncAuthority

  func acquire(
    repoRoot: String, contextGeneration: Int, requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority {
    _ = (repoRoot, contextGeneration, requestID)
    return authority
  }
}

private actor ProductionRemoteSyncRecordingRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    return .succeeded(stdout: Data(), stderr: Data())
  }
}

private actor ProductionRemoteSyncQueueGate {
  private var entered = false
  private var released = false
  private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

  func enterAndWait() async {
    entered = true
    for waiter in enteredWaiters { waiter.resume() }
    enteredWaiters = []
    guard !released else { return }
    await withCheckedContinuation { releaseWaiters.append($0) }
  }

  func waitUntilEntered() async {
    guard !entered else { return }
    await withCheckedContinuation { enteredWaiters.append($0) }
  }

  func release() {
    released = true
    for waiter in releaseWaiters { waiter.resume() }
    releaseWaiters = []
  }
}

private struct ProductionRemoteSyncRepository {
  let root: URL
  let local: URL

  init() throws {
    root = try runtimeTemporaryDirectory()
    local = root.appendingPathComponent("local", isDirectory: true)
    let remote = root.appendingPathComponent("remote.git", isDirectory: true)
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    try Self.git(["init", "--bare", remote.path], in: root)
    try Self.git(["init", "-b", "main"], in: local)
    try Self.git(["config", "user.email", "ibudo@example.invalid"], in: local)
    try Self.git(["config", "user.name", "Ibudo Tests"], in: local)
    try Data("fixture\n".utf8).write(to: local.appendingPathComponent("fixture.txt"))
    try Self.git(["add", "fixture.txt"], in: local)
    try Self.git(["commit", "-m", "fixture"], in: local)
    try Self.git(["remote", "add", "origin", remote.path], in: local)
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }

  private static func git(_ arguments: [String], in directory: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git"] + arguments
    process.currentDirectoryURL = directory
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let data = output.fileHandleForReading.readDataToEndOfFile()
      throw NSError(
        domain: "ProductionRemoteSyncRepository",
        code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
    }
  }
}

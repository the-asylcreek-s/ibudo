import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
func makeRuntime(
  workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
  localBinding: ManagedSSHServerBootstrap? = nil,
  defaultTerminalCWD: String,
  lineSink: @escaping @Sendable (String) -> Void = { _ in },
  gitFocusedRepoResolver: GitFocusedRepoRuntimeResolver? = nil,
  gitRepositoryCacheLookup: GitFocusedRepoRuntimeCacheLookup? = nil,
  gitRepositoryRefresh: GitFocusedRepoRuntimeRefresher? = nil,
  gitCoordinatedRepositoryRefresh: GitCoordinatedRepositoryRefresher? = nil,
  gitCapturedDiffAcquisition:
    DiffPaneRuntimeDependencies.CapturedDiffAcquisition? = nil,
  gitWatchLayoutResolver:
    (@Sendable (GitRepositoryID, GitRequestID) async throws -> GitRepositoryWatchLayout)? = nil,
  gitWatchStarter:
    (@Sendable (GitRepositoryWatchLayout) async -> any GitRepositoryWatchSubscription)? = nil,
  gitStageFile: GitFocusedRepoRuntimeFileMutation? = nil,
  gitUnstageFile: GitFocusedRepoRuntimeFileMutation? = nil,
  gitStageFiles: GitFocusedRepoRuntimeFileBatchMutation? = nil,
  gitUnstageFiles: GitFocusedRepoRuntimeFileBatchMutation? = nil,
  gitStageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
  gitUnstageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
  gitCommit: GitFocusedRepoRuntimeCommitMutation? = nil,
  diffSessionFactory: (any DiffRendererRuntimeSessionCreating)? = nil,
  gitStashMutationService: GitStashMutationService? = nil,
  gitRepositoryMutationService: GitRepositoryMutationService? = nil,
  githubHTTPExecutor: any GitHubHTTPExecuting = GitHubLocalHTTPExecutor(),
  githubWorkflowExecutorFactory: GitHubWorkflowExecutorFactory? = nil,
  githubWorkflowLifecycleTestSeam:
    GitHubProductionWorkflowCoordinator.LifecycleTestSeam = .init()
) throws -> IbudoRuntime {
  let runtime = try RuntimeLaunchBootstrap.runtime(
    localServer: localBinding?.localServer, localBinding: localBinding,
    configuration: nil,
    database: StorageTestFixture.migratedDatabase(),
    runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
    activityEventStore: InMemoryActivityEventSink(),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: workspaceTabIDGenerator,
    defaultTerminalCWD: defaultTerminalCWD,
    gitFocusedRepoResolver: gitFocusedRepoResolver ?? { path, requestID in
      await GitRepositoryResolver().resolve(path: path, requestID: requestID)
    },
    gitRepositoryCacheLookup: gitRepositoryCacheLookup,
    gitRepositoryRefresh: gitRepositoryRefresh,
    gitCoordinatedRepositoryRefresh: gitCoordinatedRepositoryRefresh,
    gitCapturedDiffAcquisition: gitCapturedDiffAcquisition,
    gitWatchLayoutResolver: gitWatchLayoutResolver,
    gitWatchStarter: gitWatchStarter,
    gitStageFile: gitStageFile,
    gitUnstageFile: gitUnstageFile,
    gitStageFiles: gitStageFiles,
    gitUnstageFiles: gitUnstageFiles,
    gitStageAll: gitStageAll,
    gitUnstageAll: gitUnstageAll,
    gitCommit: gitCommit,
    gitStashMutationService: gitStashMutationService,
    gitRepositoryMutationService: gitRepositoryMutationService,
    githubHTTPExecutor: githubHTTPExecutor,
    githubWorkflowExecutorFactory: githubWorkflowExecutorFactory,
    githubWorkflowLifecycleTestSeam: githubWorkflowLifecycleTestSeam,
    diffSessionFactory: diffSessionFactory
  )
  runtime.serveDiffOpens()
  return runtime
}

@MainActor
func resolvedContext(in runtime: IbudoRuntime) throws -> GitFocusedRepoContext {
  let model = try XCTUnwrap(
    runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID))
  switch model.state {
  case .resolved(let context):
    return context
  case .refreshFailed(let context, _):
    return context
  case .unavailable(let state):
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: 2,
      userInfo: [
        NSLocalizedDescriptionKey:
          "Expected resolved Git context, got unavailable \(state.reason.rawValue)"
      ]
    )
  case .resolving:
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: 3,
      userInfo: [NSLocalizedDescriptionKey: "Expected resolved Git context, got resolving"]
    )
  }
}

@MainActor
func focusedGitModel(in runtime: IbudoRuntime) throws -> GitFocusedRepoRuntimeModel {
  try XCTUnwrap(
    runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID))
}

func refreshFailedError() -> GitContractError {
  GitContractError(
    code: .commandFailed,
    operationFamily: .refresh,
    diagnosticCode: "git_refresh_failed",
    retrySuitability: .retryable,
    message: "Refresh failed."
  )
}

private final class GitRepositoryTemplateCache: @unchecked Sendable {
  static let shared = GitRepositoryTemplateCache()
  private let lock = NSLock()
  private var emptyRepository: URL?

  func copyEmptyRepository(to destination: URL) throws {
    let template: URL = try lock.withLock {
      if let existing = emptyRepository, FileManager.default.fileExists(atPath: existing.path) {
        return existing
      }
      let directory = try runtimeTemporaryDirectory()
      try runGit(["init"], in: directory)
      emptyRepository = directory
      return directory
    }
    try FileManager.default.copyItem(at: template, to: destination)
  }
}

func makeGitRepository() throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("ibudo-git-repo-\(UUID().uuidString)", isDirectory: true)
  try GitRepositoryTemplateCache.shared.copyEmptyRepository(to: directory)
  return directory
}

private let resolvedTestGitURL: URL = {
  let process = Process()
  let pipe = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
  process.arguments = ["--find", "git"]
  process.standardOutput = pipe
  process.standardError = FileHandle.nullDevice
  if (try? process.run()) != nil {
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus == 0,
      let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !path.isEmpty, FileManager.default.isExecutableFile(atPath: path)
    {
      return URL(fileURLWithPath: path)
    }
  }
  return URL(fileURLWithPath: "/usr/bin/git")
}()

func runGit(_ arguments: [String], in directory: URL) throws {
  let process = Process()
  process.executableURL = resolvedTestGitURL
  process.arguments = arguments
  process.currentDirectoryURL = directory
  let pipe = Pipe()
  process.standardOutput = pipe
  process.standardError = pipe
  try process.run()
  process.waitUntilExit()
  if process.terminationStatus != 0 {
    let output =
      String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: Int(process.terminationStatus),
      userInfo: [NSLocalizedDescriptionKey: output]
    )
  }
}

func canonicalPath(_ url: URL) -> String {
  url.resolvingSymlinksInPath().standardizedFileURL.path
}

func snapshot(
  repoRoot: String,
  branch: String? = nil,
  latestCommit: GitHistoryEntry? = nil,
  files: [GitChangedFile] = []
) -> GitRepositorySnapshot {
  GitRepositorySnapshot(
    repositoryID: GitRepositoryID(root: repoRoot),
    displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
    branch: GitBranchSnapshot(currentName: branch, latestCommit: latestCommit),
    workingTree: GitWorkingTreeSnapshot(
      statusBuckets: Array(Set(files.map(\.bucket))).sorted { $0.rawValue < $1.rawValue },
      changedFiles: files
    ),
    availability: GitRepositoryAvailability(state: .available)
  )
}

@MainActor
func waitUntilGitContext(
  timeout: TimeInterval = 2,
  condition: @escaping @MainActor () -> Bool
) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if condition() {
      return true
    }
    try? await Task.sleep(nanoseconds: 2_000_000)
  }
  return condition()
}

struct GitTestWaitTimeout: Error, CustomStringConvertible {
  let description: String
}

/// Polls `condition` on the caller's isolation until it holds. Fails the test and throws on timeout
/// so a missed condition cannot hang the shared xctest lock.
func waitForGitTest(
  _ what: String,
  timeout: Duration = .seconds(10),
  file: StaticString = #filePath,
  line: UInt = #line,
  isolation: isolated (any Actor)? = #isolation,
  _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while !condition() {
    guard ContinuousClock.now < deadline else {
      XCTFail("Timed out waiting for \(what)", file: file, line: line)
      throw GitTestWaitTimeout(description: "Timed out waiting for \(what)")
    }
    try await Task.sleep(for: .milliseconds(2))
  }
}

func localProvider(workingDirectory: String) -> NvimTerminalContextProviderSnapshot {
  NvimTerminalContextProviderSnapshot(
    status: .available,
    workingDirectory: workingDirectory,
    instanceID: "nvim-test",
    lastSeenAt: Date(),
    staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
  )
}

@MainActor
func replaceSelectedPane(
  in runtime: IbudoRuntime,
  withKind kind: PaneKind,
  terminalContext: TerminalPaneContext? = nil,
  browserContext: BrowserPaneContext? = nil,
  sshTerminalContext: SSHTerminalPaneContext? = nil
) throws {
  let tabID = runtime.workspaceTabStore.selectedTabID
  let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
  let replacement = PaneContentRecord(
    id: pane.id,
    displayIndex: pane.displayIndex,
    kind: kind,
    terminalContext: terminalContext,
    sshTerminalContext: sshTerminalContext,
    browserContext: browserContext,
    fallbackTitle: kind.rawValue
  )
  guard
    case .replaced = runtime.workspaceTabStore.replacePaneContent(
      pane.id, with: replacement, in: tabID)
  else {
    throw NSError(domain: "RuntimeLaunchBootstrapGitContextTests", code: 6)
  }
}

actor RecordingGitRefreshService {
  private var snapshots: [GitRepositorySnapshot]
  private var recordedRequests: [GitRefreshRequest] = []
  private var sliceRequests: [Set<GitRepositoryRefreshSlice>] = []

  init(snapshots: [GitRepositorySnapshot]) {
    self.snapshots = snapshots
  }

  func refresh(_ request: GitFocusedRepoRuntimeRefreshRequest) -> GitRepositoryRefreshOutcome {
    sliceRequests.append(request.slices)
    let snapshot = snapshots.isEmpty ? nil : snapshots.removeFirst()
    let refreshRequest = GitRefreshRequest(
      repoRoot: request.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: recordedRequests.count + 1,
      operationID: request.operationID,
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.sourcePaneContentID,
      panelMode: request.panelMode.rawValue,
      diffSource: request.diffSource
    )
    recordedRequests.append(refreshRequest)
    return GitRepositoryRefreshOutcome(
      request: refreshRequest,
      snapshot: snapshot,
      model: snapshot.map {
        GitRepositoryStoreModel(
          repoRoot: request.repoRoot, currentSnapshot: $0, lastKnownGoodSnapshot: $0)
      },
      error: nil
    )
  }

  func requests() -> [GitRefreshRequest] {
    recordedRequests
  }

  func requestedSlices() -> [Set<GitRepositoryRefreshSlice>] {
    sliceRequests
  }
}

actor RecordingGitMutationService {
  private var stages: [GitFocusedRepoRuntimeFileMutationRequest] = []
  private var unstages: [GitFocusedRepoRuntimeFileMutationRequest] = []
  private var stagedFileBatches: [GitFocusedRepoRuntimeFileBatchMutationRequest] = []
  private var unstagedFileBatches: [GitFocusedRepoRuntimeFileBatchMutationRequest] = []
  private var commits: [GitFocusedRepoRuntimeCommitRequest] = []

  func stage(_ request: GitFocusedRepoRuntimeFileMutationRequest) throws -> GitOperationCompletion {
    stages.append(request)
    return GitOperationCompletion(refreshDomains: [.status])
  }

  func unstage(_ request: GitFocusedRepoRuntimeFileMutationRequest) throws
    -> GitOperationCompletion
  {
    unstages.append(request)
    return GitOperationCompletion(refreshDomains: [.status])
  }

  func stageFiles(_ request: GitFocusedRepoRuntimeFileBatchMutationRequest) throws
    -> GitOperationCompletion
  {
    stagedFileBatches.append(request)
    return GitOperationCompletion(refreshDomains: [.status])
  }

  func unstageFiles(_ request: GitFocusedRepoRuntimeFileBatchMutationRequest) throws
    -> GitOperationCompletion
  {
    unstagedFileBatches.append(request)
    return GitOperationCompletion(refreshDomains: [.status])
  }

  func commit(_ request: GitFocusedRepoRuntimeCommitRequest) throws -> GitOperationCompletion {
    commits.append(request)
    return GitOperationCompletion(refreshDomains: [.branch, .status, .history])
  }

  func stageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    stages
  }

  func waitForStageCount(_ count: Int, timeout: TimeInterval = 2) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if stages.count >= count {
        return true
      }
      try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return stages.count >= count
  }

  func unstageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    unstages
  }

  func stageFilesRequests() -> [GitFocusedRepoRuntimeFileBatchMutationRequest] {
    stagedFileBatches
  }

  func waitForStageFilesCount(_ count: Int, timeout: TimeInterval = 2) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if stagedFileBatches.count >= count {
        return true
      }
      try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return stagedFileBatches.count >= count
  }

  func unstageFilesRequests() -> [GitFocusedRepoRuntimeFileBatchMutationRequest] {
    unstagedFileBatches
  }

  func commitRequests() -> [GitFocusedRepoRuntimeCommitRequest] {
    commits
  }
}

actor DeferredGitMutationService {
  private struct PendingStage {
    let request: GitFocusedRepoRuntimeFileMutationRequest
    let continuation: CheckedContinuation<GitOperationCompletion, Error>
  }

  private struct PendingUnstage {
    let request: GitFocusedRepoRuntimeFileMutationRequest
    let continuation: CheckedContinuation<GitOperationCompletion, Error>
  }

  private struct PendingCommit {
    let request: GitFocusedRepoRuntimeCommitRequest
    let continuation: CheckedContinuation<GitOperationCompletion, Error>
  }

  private var stages: [PendingStage] = []
  private var unstages: [PendingUnstage] = []
  private var commits: [PendingCommit] = []

  func stage(_ request: GitFocusedRepoRuntimeFileMutationRequest) async throws
    -> GitOperationCompletion
  {
    try await withCheckedThrowingContinuation { continuation in
      stages.append(PendingStage(request: request, continuation: continuation))
    }
  }

  func unstage(_ request: GitFocusedRepoRuntimeFileMutationRequest) async throws
    -> GitOperationCompletion
  {
    try await withCheckedThrowingContinuation { continuation in
      unstages.append(PendingUnstage(request: request, continuation: continuation))
    }
  }

  func commit(_ request: GitFocusedRepoRuntimeCommitRequest) async throws
    -> GitOperationCompletion
  {
    try await withCheckedThrowingContinuation { continuation in
      commits.append(PendingCommit(request: request, continuation: continuation))
    }
  }

  func waitForStageCount(
    _ count: Int, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForGitTest("\(count) stage request(s)", file: file, line: line) {
      stages.count >= count
    }
  }

  func waitForUnstageCount(
    _ count: Int, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForGitTest("\(count) unstage request(s)", file: file, line: line) {
      unstages.count >= count
    }
  }

  func waitForCommitCount(
    _ count: Int, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForGitTest("\(count) commit request(s)", file: file, line: line) {
      commits.count >= count
    }
  }

  func stageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    stages.map(\.request)
  }

  func unstageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    unstages.map(\.request)
  }

  func commitRequests() -> [GitFocusedRepoRuntimeCommitRequest] {
    commits.map(\.request)
  }

  func completeStage(at index: Int, with result: Result<GitOperationCompletion, Error>) {
    guard stages.indices.contains(index) else {
      return
    }
    let pending = stages.remove(at: index)
    pending.continuation.resume(with: result)
  }

  func completeUnstage(at index: Int, with result: Result<GitOperationCompletion, Error>) {
    guard unstages.indices.contains(index) else {
      return
    }
    let pending = unstages.remove(at: index)
    pending.continuation.resume(with: result)
  }

  func completeCommit(at index: Int, with result: Result<GitOperationCompletion, Error>) {
    guard commits.indices.contains(index) else {
      return
    }
    let pending = commits.remove(at: index)
    pending.continuation.resume(with: result)
  }
}

@MainActor
class RuntimeLaunchBootstrapGitContextTestCase: XCTestCase {
  private static var pendingBranchSheetEnd: (@MainActor () -> Void)?

  override func setUp() {
    super.setUp()
    FileWatchRefreshCoordinator.defaultThrottleForTesting = .milliseconds(15)
    GitRefreshCoalescer.defaultWatcherDelayForTesting = .milliseconds(10)
    GitBranchInputModalCoordinator.beginSheetForTesting = { _, panel, completion in
      Self.pendingBranchSheetEnd = completion
      panel.orderFront(nil)
    }
    GitBranchInputModalCoordinator.endSheetForTesting = { _, panel in
      panel.orderOut(nil)
      let completion = Self.pendingBranchSheetEnd
      Self.pendingBranchSheetEnd = nil
      completion?()
    }
  }

  override func tearDown() {
    GitBranchInputModalCoordinator.beginSheetForTesting = nil
    GitBranchInputModalCoordinator.endSheetForTesting = nil
    Self.pendingBranchSheetEnd = nil
    GitRefreshCoalescer.defaultWatcherDelayForTesting = nil
    FileWatchRefreshCoordinator.defaultThrottleForTesting = nil
    super.tearDown()
  }

  final class InMemoryTraceLineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var lines: [String] {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }

    func enqueue(_ line: String) {
      lock.lock()
      defer { lock.unlock() }
      storage.append(line)
    }
  }

  func dispatch(
    _ actionID: ActionID,
    payload: [String: ActionPayload] = [:],
    in runtime: IbudoRuntime
  ) {
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: actionID, payload: payload),
      context: runtime.currentActionContext()
    )
  }

  func makeCoordinatedRuntime(
    repositoryURL: URL,
    harness: RuntimeGitRefreshHarness,
    lineSink: @escaping @Sendable (String) -> Void = { _ in },
    diffSessionFactory: (any DiffRendererRuntimeSessionCreating)? = nil,
    resolver: GitFocusedRepoRuntimeResolver? = nil,
    watchLayoutResolver:
      (@Sendable (GitRepositoryID, GitRequestID) async throws -> GitRepositoryWatchLayout)? = nil,
    stageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    unstageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    commit: GitFocusedRepoRuntimeCommitMutation? = nil
  ) throws -> IbudoRuntime {
    try makeRuntime(
      defaultTerminalCWD: repositoryURL.path,
      lineSink: lineSink,
      // Mocked acquisitions must not compete with production discovery polling.
      gitFocusedRepoResolver: resolver ?? { path, requestID in
        await GitRepositoryResolver().resolve(path: path, requestID: requestID)
      },
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchLayoutResolver: { repositoryID, requestID in
        if let watchLayoutResolver {
          return try await watchLayoutResolver(repositoryID, requestID)
        }
        return try RuntimeGitRefreshHarness.layout(repositoryID)
      },
      gitWatchStarter: { _ in
        await harness.startWatching()
      },
      gitStageFile: stageFile,
      gitUnstageFile: unstageFile,
      gitCommit: commit,
      diffSessionFactory: diffSessionFactory
    )
  }

  func realizeVisibleDiff(path: String, in runtime: IbudoRuntime) async throws {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    dispatch(
      "git.open_diff_pane",
      payload: path.isEmpty ? [:] : ["path": .string(path)],
      in: runtime
    )
    try await renderVisibleDiffPane(in: runtime)
    try refocusLastTerminal(in: runtime)
  }

  /// The Git panel follows the focused pane. Opening a diff focuses it, so tests about the panel's
  /// repository hand focus back to the terminal while the diff pane stays visible.
  func refocusLastTerminal(in runtime: IbudoRuntime) throws {
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let terminalID = try XCTUnwrap(tab.focusState.lastFocusedTerminalLikePaneContentID)
    dispatch(
      "pane.focus",
      payload: [
        "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
        "pane_id": .string(terminalID.rawValue),
      ],
      in: runtime
    )
  }

  @discardableResult
  func renderVisibleDiffPane(in runtime: IbudoRuntime) async throws -> PaneContentID {
    let pane = try await awaitDiffPane(in: runtime)
    let surface = try XCTUnwrap(
      runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(
        for: runtime.workspaceTabStore.selectedTabID))
    let paneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let tabID = try XCTUnwrap(surface.tabID(for: pane.id))
    let request = try XCTUnwrap(surface.renderRequest(for: tabID, in: paneID))
    _ = runtime.diffPaneContentRenderer()(request)
    return pane.id
  }
}

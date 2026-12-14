import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapGitHubTests {
  static func verifiedGitHubCacheOwner() async throws -> ManagedSSHServerBootstrap {
    let server = LocalServerService(
      socketPath: "/unused-github-fixture.sock",
      client: ServerServiceClient(transport: GitHubCacheOwnerTransport()))
    let binding = ManagedSSHServerBootstrap(localServer: server)
    _ = try await binding.sessionService()
    return binding
  }

  func makeProductionReconciliationRuntime(
    database: AppDatabase, directory: URL, runner: any GitHubHTTPExecuting,
    localBinding: ManagedSSHServerBootstrap? = nil,
    activityEventStore: any ActivityEventSink = InMemoryActivityEventSink(),
    executorFactory: GitHubWorkflowExecutorFactory? = nil,
    lifecycleTestSeam: GitHubProductionWorkflowCoordinator.LifecycleTestSeam = .init()
  ) throws -> IbudoRuntime {
    if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) {
      try GitHubHTTPTestPayload.prepareRepository(at: directory)
    }
    return try RuntimeLaunchBootstrap.runtime(
      localServer: localBinding?.localServer, localBinding: localBinding,
      configuration: nil, database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in }, defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      }, githubHTTPExecutor: runner,
      githubWorkflowExecutorFactory: executorFactory,
      githubWorkflowLifecycleTestSeam: lifecycleTestSeam)
  }

  static func payload(for descriptor: ActionDescriptor) -> [String: ActionPayload] {
    Dictionary(
      uniqueKeysWithValues: descriptor.payloadSchema.fields.keys.map {
        ($0, .string("opaque-\($0)"))
      })
  }

  static func pullRequest(
    repositoryID: GitHubRepositoryID, number: Int = 12,
    state: GitHubPullRequestState = .open,
    includeHeadRepository: Bool = true,
    headRepositoryID: GitHubRepositoryID? = nil,
    headObjectID: GitObjectID? = nil, headRefName: String = "feature"
  ) throws -> GitHubPullRequestSummary {
    let resolvedHeadRepositoryID =
      includeHeadRepository ? (headRepositoryID ?? repositoryID) : nil
    let resolvedHeadObjectID = try headObjectID ?? GitObjectID(String(repeating: "a", count: 40))
    return try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repositoryID, number: number),
      title: "Pull request", state: state, isDraft: false,
      baseRefName: "main", headRefName: headRefName,
      headObjectID: resolvedHeadObjectID,
      headRepositoryID: resolvedHeadRepositoryID,
      crossRepository: resolvedHeadRepositoryID == repositoryID ? .no : .yes,
      mergeability: .mergeable, mergeState: .clean,
      url: URL(string: "https://github.com/owner/repository/pull/\(number)")!,
      updatedAt: Date())
  }

  static func gitContext(
    localRepositoryID: GitRepositoryID, tabID: WorkspaceTabID, generation: Int,
    localObjectID: String = String(repeating: "b", count: 40),
    remoteObjectID: String? = String(repeating: "a", count: 40),
    upstreamRemoteName: String? = "team", workingTreeDirty: Bool = false
  ) -> GitFocusedRepoContext {
    let objectID = try! GitObjectID(localObjectID)
    let branch = generation == 2 ? "feature" : "main"
    let upstreamFullRef = upstreamRemoteName.map { "refs/remotes/\($0)/\(branch)" }
    var branches = [
      GitBranchEntry(
        fullRefName: "refs/heads/\(branch)", displayName: branch,
        kind: .local, objectID: objectID,
        upstreamFullRefName: upstreamFullRef, isCurrent: true)
    ]
    if let upstreamRemoteName, let upstreamFullRef,
      let remoteObjectID = remoteObjectID.flatMap({ try? GitObjectID($0) })
    {
      branches.append(
        GitBranchEntry(
          fullRefName: upstreamFullRef,
          displayName: "\(upstreamRemoteName)/\(branch)",
          kind: .remoteTracking, objectID: remoteObjectID,
          remoteName: upstreamRemoteName))
    }
    let snapshot = GitRepositorySnapshot(
      repositoryID: localRepositoryID, displayName: "repository",
      branch: GitBranchSnapshot(currentName: branch),
      branches: branches,
      workingTree: GitWorkingTreeSnapshot(
        statusBuckets: workingTreeDirty ? [.unstaged] : []))
    return GitFocusedRepoContext(
      workspaceID: "workspace", workspaceTabID: tabID,
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
      localCWD: localRepositoryID.root, cwdSource: .shellReported,
      terminalProviderGeneration: UInt64(generation), repositoryID: localRepositoryID,
      repoRoot: localRepositoryID.root, pathKind: .repositoryRoot, snapshot: snapshot,
      resolvedAt: Date(), requestID: GitRequestID("request-\(generation)"),
      contextGeneration: generation)
  }

  static func actionContext(_ context: GitFocusedRepoContext) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(
        id: context.workspaceTabID, index: 0, title: "Tab"),
      repo: RepoActionContext(
        root: context.repoRoot, branch: context.contextGeneration == 2 ? "feature" : "main",
        contextGeneration: context.contextGeneration))
  }

  static func refreshRequest(targetID: String) -> ActionRequest {
    ActionRequest(
      id: "github.refresh_pull_requests", payload: ["target_id": .string(targetID)])
  }

  static func staleTarget() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The captured GitHub target is stale.", diagnosticCode: "stale_github_target")
  }
}

private struct GitHubCacheOwnerTransport: ServerServiceTransport {
  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(frame["service"] as? [String: Any])
    guard service["method"] as? String == "server.info" else {
      throw ServerServiceError.unsupported
    }
    let methods = ServerSessionService.methods.union(ServerActivityWriter.methods)
      .union([ServerStorageStatus.method, ServerSessionStream.method])
      .union(ServerSSHCredentialService.methods)
    return try JSONSerialization.data(withJSONObject: [
      "type": "service", "service": [
        "version": 1, "id": try XCTUnwrap(service["id"]), "revision": 1,
        "identity": ["serverID": "github-cache-fixture", "epoch": "test"],
        "result": [
          "hostname": "fixture", "home": "/fixture", "os": "darwin",
          "directOwnerGUI": true, "serverOwnedStorage": true, "sessionLayoutCleanup": true,
          "methods": methods.sorted(),
        ],
      ],
    ])
  }
}

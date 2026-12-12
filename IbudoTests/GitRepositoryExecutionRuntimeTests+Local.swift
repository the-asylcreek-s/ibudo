import Foundation
import IbudoCommands
import IbudoDiagnostics
import IbudoServices
import Observation
import XCTest

@testable import IbudoAppShell
@testable import IbudoCore

extension GitRepositoryExecutionRuntimeTests {
  func testServerOnlyRepositoryResolvesAndPublishesWorkingTreeWithoutLocalFiles() async throws {
    let path = "/ibudo-server-only-" + UUID().uuidString
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    let transport = ServerExecutionTransport(root: path)
    let server = ServerGitService(client: ServerServiceClient(transport: transport))
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), server: server,
      captureRemote: { _ in
        XCTFail("Local server execution attempted SSH")
        throw GitRemoteTransportError.unavailable
      })
    let target = GitFocusedRepoTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "local",
      sourcePaneTitle: "server", sourcePaneIndex: 0, localCWD: path, cwdSource: .shellReported)
    let execution = try await runtime.resolve(target, requestID: GitRequestID("server-discovery"))
    let bundle = try XCTUnwrap(execution.bundle)
    let refresh = await bundle.refresh.refresh(repoRoot: path, slices: [.workingTree])
    XCTAssertNil(refresh.error)
    XCTAssertEqual(refresh.snapshot?.workingTree.changedFiles.map(\.path), ["server.txt"])
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    _ = await model.retargetAndResolve(target)
    XCTAssertEqual(
      model.state.resolvedContext?.repositoryID, GitRepositoryID(serverCanonicalRoot: path))
    XCTAssertEqual(
      model.state.resolvedContext?.snapshot?.workingTree.changedFiles.map(\.path), ["server.txt"])
    XCTAssertNotNil(model.executionBundle?.serverBinding)
    XCTAssertNil(model.executionBundle?.receipt)
    let reads = await transport.statusReads
    XCTAssertEqual(reads, 1)
  }

  func testSameDirectoryLocalPaneSwitchReusesResolutionWithoutDisablingPanel() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store),
      captureRemote: { _ in
        throw GitRemoteTransportError.staleContext
      })
    let cacheReads = ExecutionRefreshCounts()
    let model = selectionModel(
      runtime: runtime,
      cacheLookup: { id in
        await cacheReads.increment()
        return await store.model(for: id)
      })
    defer { model.close() }
    func localTarget(_ pane: PaneContentID) -> GitFocusedRepoTarget {
      GitFocusedRepoTarget(
        workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: pane,
        sourcePaneTitle: pane.rawValue, sourcePaneIndex: 0, localCWD: repo.path,
        cwdSource: .shellReported)
    }
    _ = await model.retargetAndResolve(localTarget("one"))
    let before = try XCTUnwrap(model.state.resolvedContext)
    let retargeted = expectation(description: "local pane switch must not disable panel")
    retargeted.isInverted = true
    withObservationTracking {
      _ = model.isRetargeting
    } onChange: {
      retargeted.fulfill()
    }
    _ = await model.retargetAndResolve(localTarget("two"))
    await fulfillment(of: [retargeted], timeout: 0.1)
    let after = try XCTUnwrap(model.state.resolvedContext)
    XCTAssertEqual(after.sourcePaneContentID, "two")
    XCTAssertEqual(after.sourcePaneTitle, "two")
    XCTAssertEqual(after.repositoryID, before.repositoryID)
    // The same folder is the same target, so nothing is resolved again.
    XCTAssertEqual(after.contextGeneration, before.contextGeneration)
    let readCount = await cacheReads.value
    XCTAssertEqual(readCount, 1, "Same-directory rebind must not wait for another cache lookup")
  }

  func testPickedRepositoryIsKeptPerFolderWhenFocusReturns() async throws {
    // Discovery compares canonical roots, which the symlinked temp directory never matches; like the
    // sibling discovery test, use a folder without symlinks in its path.
    let root = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Documents/ibudo-pick-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let folderOne = root.appendingPathComponent("one", isDirectory: true)
    let folderTwo = root.appendingPathComponent("two", isDirectory: true)
    let alpha = folderOne.appendingPathComponent("alpha", isDirectory: true)
    let zulu = folderOne.appendingPathComponent("zulu", isDirectory: true)
    let other = folderTwo.appendingPathComponent("other", isDirectory: true)
    for repo in [alpha, zulu, other] {
      try FileManager.default.createDirectory(
        at: repo.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.moveItem(at: try makeGitRepository(), to: repo)
    }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store),
      captureRemote: { _ in throw GitRemoteTransportError.unavailable })
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    func target(_ folder: URL, pane: PaneContentID) -> GitFocusedRepoTarget {
      GitFocusedRepoTarget(
        workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: pane,
        sourcePaneTitle: "", sourcePaneIndex: 0, localCWD: folder.path, cwdSource: .shellReported)
    }

    _ = await model.retargetAndResolve(target(folderOne, pane: "one"))
    let picked = try XCTUnwrap(
      model.repositoryCandidates.first { $0.root.hasSuffix("/zulu") }, "zulu must be a candidate")
    await cacheSnapshot(picked, in: store)
    await model.selectRepository(picked)
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, picked)

    _ = await model.retargetAndResolve(target(folderTwo, pane: "two"))
    XCTAssertEqual(model.repositoryCandidates.count, 1)
    _ = await model.retargetAndResolve(target(folderOne, pane: "one"))
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, picked)
    XCTAssertEqual(model.executionBundle?.repositoryID, picked)
  }

  func testDeletedLocalGitDirectoryCannotReuseCandidateWhenEnclosingRepositoryAppears() async throws
  {
    let directory = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Documents/ibudo-selection-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let alpha = directory.appendingPathComponent("alpha")
    let zeta = directory.appendingPathComponent("zeta")
    for folder in [alpha, zeta] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let result = await GitProcessCommandRunner().run(
        GitCommandRequest(
          repoRoot: folder.path,
          arguments: ["init", "--quiet"], timeout: 3, requestID: GitRequestID("init")))
      XCTAssertTrue(result.succeeded)
    }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store),
      captureRemote: { _ in
        throw GitRemoteTransportError.unavailable
      })
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    let target = GitFocusedRepoTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "local",
      sourcePaneTitle: "", sourcePaneIndex: 0, localCWD: directory.path, cwdSource: .shellReported)
    _ = await model.retargetAndResolve(target)
    XCTAssertEqual(model.repositoryCandidates.count, 2)
    let zetaID = GitRepositoryID(root: zeta.path)
    await cacheSnapshot(zetaID, in: store)
    let enclosing = await GitProcessCommandRunner().run(
      GitCommandRequest(
        repoRoot: directory.path,
        arguments: ["init", "--quiet"], timeout: 3, requestID: GitRequestID("enclosing")))
    XCTAssertTrue(enclosing.succeeded)
    try FileManager.default.removeItem(at: zeta.appendingPathComponent(".git"))
    await model.selectRepository(zetaID)
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, GitRepositoryID(root: directory.path))
    XCTAssertEqual(model.executionBundle?.repositoryID, GitRepositoryID(root: directory.path))
    XCTAssertNil(model.state.resolvedContext?.snapshot)
  }


  func testRestoredLocalDiffPaneResolvesServerExecutionBeforeSidebarDiscovery() async throws {
    let path = "/ibudo-server-restored-" + UUID().uuidString
    let server = ServerGitService(client: ServerServiceClient(transport: ServerExecutionTransport(root: path)))
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), server: server,
      captureRemote: { _ in throw GitRemoteTransportError.unavailable })
    let repositoryID = GitRepositoryID(serverCanonicalRoot: path)
    let context = DiffPaneContext(
      repoRoot: path, repositoryID: repositoryID, sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab", sourcePaneContentID: "terminal", selectedFile: "server.txt")
    let dependencies = DiffPaneRuntimeDependencies(
      executionIsCurrent: { runtime.isCurrent($0) },
      resolveExecution: { await runtime.resolveCapturedBundle(for: $0) },
      bindExecution: { runtime.bindCapturedSource(for: $1, paneID: $0) },
      refreshStatus: { _, _ in throw GitWorkingTreeDiffError.commandFailed },
      acquireDiff: { _ in throw GitWorkingTreeDiffError.commandFailed },
      mutateFile: { _, _, _ in throw GitWorkingTreeDiffError.commandFailed })

    // A restored pane binds before the sidebar has discovered its repository, so no bundle exists yet.
    let bound = dependencies.bindingExecution(for: "restored-diff", context: context)
    let resolve = try XCTUnwrap(bound.resolveNativeExecution, "Syntax, statistics and hunk actions need native execution")
    let bundle = await resolve()
    XCTAssertEqual(bundle?.repositoryID, repositoryID)
    XCTAssertNotNil(bundle?.serverBinding)
  }
}

private actor ServerExecutionTransport: ServerServiceTransport {
  let root: String
  var statusReads = 0
  init(root: String) { self.root = root }
  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let outer = try JSONSerialization.jsonObject(with: request) as! [String: Any]
    let envelope = outer["service"] as! [String: Any]
    let payload = envelope["payload"] as! [String: Any]
    var result: [String: Any] = [:]
    let output = Data("? server.txt\0".utf8)
    switch envelope["method"] as? String {
    case "server.info":
      result = [
        "hostname": "server", "home": "/server", "os": "darwin", "methods": ["git.command.start"],
      ]
    case "git.command.start":
      let command = payload["request"] as! [String: Any]
      let discovery = command["method"] as? String == "git.discover"
      var value: [String: Any] = [
        "exitCode": 0, "didStart": true, "timedOut": false,
        "cancelled": false, "stdoutTruncated": false, "stderrTruncated": false,
      ]
      if discovery {
        value["repositories"] = [["root": root, "token": "repository"]]
      } else {
        XCTAssertEqual((command["arguments"] as? [String])?.first, "status")
        statusReads += 1
      }
      result = [
        "state": "completed", "didStart": true, "result": value,
        "stdoutBytes": discovery ? 0 : output.count, "stderrBytes": 0, "dataBytes": 0,
      ]
    case "git.command.page": result = ["data": output.base64EncodedString()]
    case "git.command.ack": break
    default:
      XCTFail("Unexpected server method")
      throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": envelope["id"]!, "revision": 0, "result": result,
        "identity": ["serverID": "installation", "epoch": "process"],
      ],
    ])
  }
}

import Foundation
import IbudoCommands
@testable import IbudoCore
import IbudoServices
import IbudoDiagnostics
import XCTest
@testable import IbudoAppShell

@MainActor
final class GitRepositoryStatusRuntimeTests: XCTestCase {
  func testSameTargetReconciliationDuringDiscoveryStillPublishesSelectedStatus() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let gate = StatusTestGate()
    let root = roots.repositories[0]
    let runtime = try makeRuntime(defaultTerminalCWD: root, gitFocusedRepoResolver: { path, _ in
      await gate.wait()
      return .resolved(root: root, originalPath: path, pathKind: .repositoryRoot)
    })
    await gate.waitUntilStarted()
    var context = runtime.currentActionContext()
    context.activePanelMode = .git
    await runtime.gitRuntimeCoordinator.reconcileFocusedRepoRuntime(context: context)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    XCTAssertNil(runtime.gitFocusedRepoRuntimeStore.model(for: tabID)?.state.resolvedContext?.snapshot)
    await gate.release()
    try await waitUntil(timeout: 30) {
      runtime.gitFocusedRepoRuntimeStore.model(for: tabID)?.state.resolvedContext?
        .snapshot?.workingTree.changedFiles.map(\.path) == ["new.txt"]
    }
    XCTAssertNotNil(runtime.gitFocusedRepoRuntimeStore.sidebarDemand(context: context, needsWorkingTree: true))
    await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
  }

  func testRecheckResolvesFolderThatBecameARepository() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-status-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        throw GitRemoteTransportError.unavailable
      })
    defer { runtime.repositoryStatuses.stop() }
    let model = selectionModel(runtime: runtime, store: store)
    defer { model.close() }
    let target = target(path: folder.path)
    _ = await model.retargetAndResolve(target)
    guard case .unavailable(let unavailable) = model.state else { return XCTFail("\(model.state)") }
    XCTAssertEqual(unavailable.reason, .notARepository)

    try await gitInit(folder)
    XCTAssertTrue(model.requestRepositoryRecheck())
    XCTAssertTrue(model.isRechecking(target), "a recheck must not flash the resolving state")
    _ = await model.retargetAndResolve(target)
    XCTAssertNotNil(model.state.resolvedContext)
    XCTAssertFalse(model.requestRepositoryRecheck())
  }

  func testFinishedCommandResolvesFolderThatBecameARepository() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-status-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = try makeRuntime(defaultTerminalCWD: folder.path)
    let coordinator = runtime.gitRuntimeCoordinator
    await coordinator.reconcileFocusedRepoRuntime(context: runtime.currentActionContext())
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: tabID))
    XCTAssertTrue(model.showsRecheckableUnavailable)
    let paneID = try XCTUnwrap(model.target?.sourcePaneContentID)
    XCTAssertFalse(coordinator.commandFinished(in: "other-pane"), "another pane's command says nothing")

    // Nothing watches a folder that is not a repository; only the shell's report can notice this.
    try await gitInit(folder)
    XCTAssertTrue(coordinator.commandFinished(in: paneID))
    await coordinator.reconcileFocusedRepoRuntime(context: runtime.currentActionContext())
    try await waitUntil { model.state.resolvedContext != nil }
    XCTAssertFalse(coordinator.commandFinished(in: paneID), "a resolved repository is not looked at again")
    await coordinator.stopRefreshRuntime()
  }

  func testOpeningPaletteResolvesFolderThatBecameARepository() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-status-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = try makeRuntime(defaultTerminalCWD: folder.path)
    let coordinator = runtime.gitRuntimeCoordinator
    await coordinator.reconcileFocusedRepoRuntime(context: runtime.currentActionContext())
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: tabID))
    XCTAssertTrue(model.showsRecheckableUnavailable)
    XCTAssertNil(coordinator.actionContextWithRepoContext(runtime.currentActionContext()).repo)

    try await gitInit(folder)
    try Data("added\n".utf8).write(to: folder.appendingPathComponent("new.txt"))
    let needsResolve = await coordinator.paletteVisibilityChanged(isOpen: true)
    XCTAssertTrue(needsResolve, "the folder is looked at again")
    await runtime.reconcileGitFocusedRepoRuntime()
    try await waitUntil { model.state.resolvedContext?.snapshot != nil }
    XCTAssertEqual(
      coordinator.actionContextWithRepoContext(runtime.currentActionContext()).repo?.hasStagedChanges, false)
    await coordinator.stopRefreshRuntime()
  }

  func testVisibleGitPanelPollsUntilFolderBecomesARepository() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-status-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = try makeRuntime(defaultTerminalCWD: folder.path)
    runtime.gitRuntimeCoordinator.repositoryRecheckInterval = .milliseconds(50)
    await reconcileWithVisibleGitPanel(runtime)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: tabID))
    XCTAssertTrue(model.showsRecheckableUnavailable)

    // A `git init` outside the panel's own pane reports no finished command; only the poll sees it.
    try await gitInit(folder)
    try await waitUntil { model.state.resolvedContext != nil }
    await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
  }

  func testDeletedRepositoryReportedByItsWatchShowsNoRepository() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-status-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await gitInit(folder)
    try Data("added\n".utf8).write(to: folder.appendingPathComponent("new.txt"))
    let watches = StatusWatchLog()
    let runtime = try makeRuntime(defaultTerminalCWD: folder.path, gitWatchStarter: { _, _ in watches.start() })
    let coordinator = runtime.gitRuntimeCoordinator
    await coordinator.reconcileFocusedRepoRuntime(context: runtime.currentActionContext())
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: tabID))
    try await waitUntil { model.state.resolvedContext != nil && watches.count == 1 }

    try FileManager.default.removeItem(at: folder.appendingPathComponent(".git"))
    watches.last?.emit(.signal(.failure(gitWatchInvalidRepositoryCode)))
    try await waitUntil { model.showsRecheckableUnavailable }
    XCTAssertEqual(watches.count, 1, "the failed watch is not started again")
    XCTAssertNil(
      runtime.gitFocusedRepoRuntimeStore.sidebarDemand(
        context: runtime.currentActionContext(), needsWorkingTree: false))

    // A later `git init` is still noticed when the pane's command finishes.
    try await gitInit(folder)
    let paneID = try XCTUnwrap(model.target?.sourcePaneContentID)
    XCTAssertTrue(coordinator.commandFinished(in: paneID))
    await coordinator.reconcileFocusedRepoRuntime(context: runtime.currentActionContext())
    try await waitUntil { model.state.resolvedContext != nil }
    await coordinator.stopRefreshRuntime()
  }

  private func reconcileWithVisibleGitPanel(_ runtime: IbudoRuntime) async {
    var context = runtime.currentActionContext()
    context.activePanelMode = .git
    await runtime.gitRuntimeCoordinator.reconcileFocusedRepoRuntime(context: context)
    runtime.gitRuntimeCoordinator.scheduleRepositoryRecheck(context: context) { [weak self] in
      await self?.reconcileWithVisibleGitPanel(runtime)
    }
  }

  private func gitInit(_ folder: URL) async throws {
    let result = await GitProcessCommandRunner().run(GitCommandRequest(repoRoot: folder.path,
      arguments: ["init", "-b", "main"], timeout: 5, requestID: GitRequestID("init")))
    XCTAssertTrue(result.succeeded)
  }

  func testLocalDiscoveryWarmsUnvisitedRepositoriesAndTheirFirstSelection() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        throw GitRemoteTransportError.unavailable
      })
    configureRefresh(runtime, store: store)
    defer { runtime.repositoryStatuses.stop() }
    let target = target(path: roots.parent.path)
    let discovery = try await runtime.resolve(target, requestID: GitRequestID("discover"))
    XCTAssertEqual(discovery.discovery.repositories.count, 2)
    try await waitUntil { runtime.repositoryStatuses.summaries.count == 2 }
    for id in discovery.discovery.repositories {
      let model = await store.model(for: id)
      XCTAssertTrue(model?.branchRefresh.hasSuccessfulValue == true)
      XCTAssertTrue(model?.workingTreeRefresh.hasSuccessfulValue == true)
      XCTAssertFalse(model?.historyRefresh.hasSuccessfulValue == true)
      XCTAssertFalse(model?.stashRefresh.hasSuccessfulValue == true)
      XCTAssertEqual(model?.currentSnapshot.branch.currentName, "main")
      XCTAssertEqual(runtime.repositoryStatuses.summaries[id], .added)
    }
    let sibling = discovery.discovery.repositories[1]
    let model = selectionModel(runtime: runtime, store: store)
    defer { model.close() }
    _ = await model.retargetAndResolve(target)
    try await waitUntil { runtime.repositoryStatuses.summaries.count == 2 }
    await model.selectRepository(sibling)
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.repositoryID, sibling)
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.workingTree.changedFiles.map(\.path), ["new.txt"])
    XCTAssertTrue(model.repositoryModel?.workingTreeRefresh.hasSuccessfulValue == true)
  }

  func testRemoteDiscoveryWarmsBothEndpointBoundRepositoriesAndRejectsLostSource() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let remote = try remoteContext(path: roots.parent.path)
    let transport = StatusDiscoveryTransport(roots: roots.repositories)
    let store = GitRepositoryStore()
    var current = true
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: transport, isCurrent: { current })
      })
    configureRefresh(runtime, store: store)
    defer { runtime.repositoryStatuses.stop() }
    let source = try runtime.remoteSource(for: remote.0)
    let target = target(path: roots.parent.path, endpoint: source.1, executionID: source.0)
    let discovery = try await runtime.resolve(target, requestID: GitRequestID("remote-discover"))
    try await waitUntil { runtime.repositoryStatuses.summaries.count == 2 }
    for id in discovery.discovery.repositories {
      XCTAssertEqual(id.endpoint, remote.1.endpoint)
      let model = await store.model(for: id)
      XCTAssertTrue(model?.workingTreeRefresh.hasSuccessfulValue == true)
      let localModel = await store.model(for: GitRepositoryID(root: id.root))
      XCTAssertNil(localModel)
    }
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.method == .discover }.count, 1)
    XCTAssertEqual(Set(requests.filter { $0.arguments?.first == "status" }.compactMap(\.root)), Set(roots.repositories))
    current = false
    runtime.retain(tabs: ["tab"], panes: ["pane"])
    XCTAssertTrue(runtime.repositoryStatuses.summaries.isEmpty)
    XCTAssertNil(runtime.repositoryStatuses.target)
  }

  func testFailedRemoteDiscoveryRefreshDoesNotEmitLocalPathDiagnostics() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let remote = try remoteContext(path: roots.parent.path)
    let transport = StatusDiscoveryTransport(roots: roots.repositories, failStatus: true)
    let trace = StatusTraceSink()
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store),
      diagnostics: GitDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: trace.enqueue)),
      captureRemote: { _ in .init(receipt: remote.1, transport: transport, isCurrent: { true }) })
    configureRefresh(runtime, store: store)
    defer { runtime.repositoryStatuses.stop() }
    let source = try runtime.remoteSource(for: remote.0)
    let discovery = try await runtime.resolve(
      target(path: roots.parent.path, endpoint: source.1, executionID: source.0), requestID: GitRequestID("private"))
    try await waitUntil { runtime.repositoryStatuses.summaries.count == 2 }
    for id in discovery.discovery.repositories {
      let model = await store.model(for: id)
      XCTAssertNotNil(model?.workingTreeRefresh.lastError)
      XCTAssertEqual(runtime.repositoryStatuses.summaries[id], .unknown)
    }
    XCTAssertTrue(trace.lines.isEmpty)
  }

  func testSourceLostWhileRemoteStatusIsInFlightCannotPopulateCache() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let remote = try remoteContext(path: roots.parent.path)
    let transport = StatusDiscoveryTransport(roots: roots.repositories, pauseStatus: true)
    let store = GitRepositoryStore()
    var current = true
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: transport, isCurrent: { current })
      })
    let coalescer = configureRefresh(runtime, store: store)
    defer { runtime.repositoryStatuses.stop() }
    let source = try runtime.remoteSource(for: remote.0)
    let discovery = try await runtime.resolve(
      target(path: roots.parent.path, endpoint: source.1, executionID: source.0), requestID: GitRequestID("stale"))
    await transport.waitUntilStatusStarted()
    current = false
    await transport.releaseStatus()
    let selected = try XCTUnwrap(discovery.discovery.selectedRepositoryID)
    await coalescer.drain(repositoryID: selected)
    let model = await store.model(for: selected)
    XCTAssertFalse(model?.workingTreeRefresh.hasSuccessfulValue == true)
    XCTAssertNil(runtime.repositoryStatuses.summaries[selected])
  }

  func testStoppingDiscoveryWorkPreservesQueuedSelectedRefresh() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let remote = try remoteContext(path: roots.parent.path)
    let transport = StatusDiscoveryTransport(roots: roots.repositories, pauseStatus: true)
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: transport, isCurrent: { true })
      })
    let coalescer = configureRefresh(runtime, store: store)
    defer { runtime.repositoryStatuses.stop() }
    let source = try runtime.remoteSource(for: remote.0)
    let discovery = try await runtime.resolve(
      target(path: roots.parent.path, endpoint: source.1, executionID: source.0), requestID: GitRequestID("overlap"))
    let bundle = try XCTUnwrap(discovery.bundle)
    runtime.publish(bundle, for: "tab")
    await transport.waitUntilStatusStarted()
    let receipt = try GitSidebarRefreshReceipt(workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "pane", resolvedContextGeneration: 1, terminalProviderGeneration: nil,
      repositoryID: bundle.repositoryID, repoRoot: bundle.repositoryID.root)
    await coalescer.submit(repositoryID: bundle.repositoryID,
      effect: .init(repositorySlices: [.branch, .workingTree], triggers: [.manual], requestCount: 1),
      consumerReceipts: [.sidebar(receipt)])
    runtime.repositoryStatuses.stop()
    await transport.releaseStatus()
    await coalescer.drain(repositoryID: bundle.repositoryID)
    let model = await store.model(for: bundle.repositoryID)
    XCTAssertTrue(model?.workingTreeRefresh.hasSuccessfulValue == true)
    XCTAssertNil(model?.workingTreeRefresh.lastError)
    XCTAssertEqual(model?.currentSnapshot.workingTree.changedFiles.map(\.path), ["new.txt"])
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.arguments?.first == "status" }.count, 2)
  }

  func testSelectionDuringSweepPrioritizesNextRepositoryAndStopRejectsLateSummary() async throws {
    let ids = ["a", "b", "c"].map { GitRepositoryID(root: "/work/\($0)") }
    let status = GitRepositoryStatusRuntime()
    let gate = StatusTestGate()
    var scanned: [GitRepositoryID] = []
    status.isCurrent = { true }
    status.refresh = { id in
      scanned.append(id)
      if scanned.count == 1 { await gate.wait() }
    }
    status.discover(GitRepositoryDiscoveryResult(context: .init(path: "/work", endpoint: .local),
      repositories: ids, selection: .init(context: .init(path: "/work", endpoint: .local), repositoryID: ids[0])),
      target: target(path: "/work"))
    try await waitUntil { scanned.count == 1 }
    status.select(ids[2])
    await gate.release()
    try await waitUntil { scanned.count == 3 }
    XCTAssertEqual(scanned, [ids[0], ids[2], ids[1]])
    status.stop()
    XCTAssertNil(status.target)
    XCTAssertFalse(status.contains(ids[0]))
  }

  func testUnavailableContextRejectsSuspendedDiscoveryCompletion() async throws {
    for stopsFollowing in [false, true] {
      let roots = try await makeRepositories()
      defer { try? FileManager.default.removeItem(at: roots.parent) }
      let remote = try remoteContext(path: roots.parent.path)
      let transport = StatusDiscoveryTransport(roots: roots.repositories, pauseDiscovery: true)
      let store = GitRepositoryStore()
      let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
        operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
          .init(receipt: remote.1, transport: transport, isCurrent: { true })
        })
      configureRefresh(runtime, store: store)
      defer { runtime.repositoryStatuses.stop() }
      let source = try runtime.remoteSource(for: remote.0)
      let target = target(path: roots.parent.path, endpoint: source.1, executionID: source.0)
      let pending = Task { try await runtime.resolve(target, requestID: GitRequestID("suspended")) }
      await transport.waitUntilDiscoveryStarted()
      if stopsFollowing { runtime.beginFollowing(tabID: nil) }
      else { runtime.publish(nil, for: "tab") }
      await transport.releaseDiscovery()
      _ = try await pending.value
      runtime.followRepositoryStatuses(tabID: "tab", polls: true)
      XCTAssertNil(runtime.repositoryStatuses.target)
      let requests = await transport.requests
      XCTAssertEqual(requests.map(\.method), [.discover])
    }
  }

  func testLateDiscoveryFromPreviousTabCannotReplaceCurrentStatusWork() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let a = try remoteContext(path: roots.parent.path)
    let b = try remoteContext(path: roots.parent.path, tabID: "other", paneID: "other-pane")
    let transportA = StatusDiscoveryTransport(roots: roots.repositories, pauseDiscovery: true)
    let transportB = StatusDiscoveryTransport(roots: roots.repositories)
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { context in
        context.workspaceTabID == "tab"
          ? .init(receipt: a.1, transport: transportA, isCurrent: { true })
          : .init(receipt: b.1, transport: transportB, isCurrent: { true })
      })
    configureRefresh(runtime, store: store)
    defer { runtime.repositoryStatuses.stop() }
    let sourceA = try runtime.remoteSource(for: a.0)
    let targetA = target(path: roots.parent.path, endpoint: sourceA.1, executionID: sourceA.0)
    let pendingA = Task { try await runtime.resolve(targetA, requestID: GitRequestID("a")) }
    await transportA.waitUntilDiscoveryStarted()
    let sourceB = try runtime.remoteSource(for: b.0)
    _ = try await runtime.resolve(target(path: roots.parent.path, endpoint: sourceB.1, executionID: sourceB.0,
      tabID: "other", paneID: "other-pane"), requestID: GitRequestID("b"))
    try await waitUntil { runtime.repositoryStatuses.summaries.count == 2 }
    await transportA.releaseDiscovery()
    _ = try await pendingA.value
    runtime.followRepositoryStatuses(tabID: "tab", polls: true)
    XCTAssertEqual(runtime.repositoryStatuses.target?.workspaceTabID, "other")
    XCTAssertEqual(Set(runtime.repositoryStatuses.summaries.keys.map(\.endpoint)), [sourceB.1])
    let requestsA = await transportA.requests
    XCTAssertEqual(requestsA.map(\.method), [.discover])
  }

  func testUnavailableContextCannotRestartRetainedDiscoveryPolling() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        throw GitRemoteTransportError.unavailable
      })
    var scanned: [GitRepositoryID] = []
    runtime.repositoryStatuses.refresh = { scanned.append($0) }
    let discovery = try await runtime.resolve(target(path: roots.parent.path), requestID: GitRequestID("available"))
    runtime.publish(discovery.bundle, for: "tab")
    try await waitUntil { scanned.count == 2 }
    runtime.publish(nil, for: "tab")
    runtime.followRepositoryStatuses(tabID: "tab", polls: true)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertNil(runtime.repositoryStatuses.target)
    XCTAssertEqual(scanned.count, 2)
  }

  func testSweepLeavesTheSelectedRepositoryToAShowingPanel() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        throw GitRemoteTransportError.unavailable
      })
    var scanned: [GitRepositoryID] = []
    runtime.repositoryStatuses.refresh = { scanned.append($0) }
    defer { runtime.repositoryStatuses.stop() }
    let target = target(path: roots.parent.path)
    runtime.beginFollowing(tabID: "tab", polls: true)
    let discovery = try await runtime.resolve(target, requestID: GitRequestID("shown")).discovery
    let selected = try XCTUnwrap(discovery.selectedRepositoryID)
    try await waitUntil { !scanned.isEmpty }
    XCTAssertEqual(scanned, discovery.repositories.filter { $0 != selected })

    // The panel's own refresh fills the selected badge; another folder of the repository keeps it.
    let outcome = await GitRepositoryRefreshService(repositoryStore: store)
      .refresh(repoRoot: selected.root, slices: [.workingTree])
    runtime.repositoryStatuses.update(outcome.model)
    runtime.adoptDiscovery(discovery, for: target)
    XCTAssertEqual(runtime.repositoryStatuses.summaries[selected], .added)

    scanned = []
    runtime.beginFollowing(tabID: nil, polls: false)
    runtime.beginFollowing(tabID: "tab", polls: false)
    _ = try await runtime.resolve(target, requestID: GitRequestID("hidden"))
    try await waitUntil { scanned.count == 2 }
    XCTAssertEqual(Set(scanned), Set(discovery.repositories))
  }

  func testHidingDuringPollSleepDoesNotStartAnotherSweep() async throws {
    let ids = ["a", "b"].map { GitRepositoryID(root: "/work/\($0)") }
    let status = GitRepositoryStatusRuntime(pollInterval: .milliseconds(50))
    var scanned: [GitRepositoryID] = []
    status.isCurrent = { true }
    status.refresh = { scanned.append($0) }
    let context = GitRepositoryDiscoveryContext(path: "/work", endpoint: .local)
    status.discover(.init(context: context, repositories: ids,
      selection: .init(context: context, repositoryID: ids[0])), target: target(path: "/work"))
    status.follow(tabID: "tab", polls: true)
    try await waitUntil { scanned.count == 2 }
    status.follow(tabID: "tab", polls: false)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(scanned.count, 2)
    status.stop()
  }

  func testVisiblePollingUpdatesUnvisitedStatusAndStopsWhenHidden() async throws {
    let roots = try await makeRepositories()
    defer { try? FileManager.default.removeItem(at: roots.parent) }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        throw GitRemoteTransportError.unavailable
      })
    runtime.repositoryStatuses.pollInterval = .milliseconds(50)
    configureRefresh(runtime, store: store)
    defer { runtime.repositoryStatuses.stop() }
    let discovery = try await runtime.resolve(target(path: roots.parent.path), requestID: GitRequestID("poll"))
    runtime.followRepositoryStatuses(tabID: "tab", polls: true)
    let sibling = discovery.discovery.repositories[1]
    try await waitUntil { runtime.repositoryStatuses.summaries[sibling] == .added }
    try FileManager.default.removeItem(atPath: sibling.root + "/new.txt")
    try await waitUntil { runtime.repositoryStatuses.summaries[sibling] == .clean }
    runtime.beginFollowing(tabID: nil)
    runtime.followRepositoryStatuses(tabID: nil, polls: false)
    XCTAssertTrue(runtime.repositoryStatuses.summaries.isEmpty)
  }

  func testBadgePrecedenceAndUnknownAreSeparateFromClean() {
    let added = GitChangedFile(path: "added", status: .added, stagedState: .added, unstagedState: .none)
    let modified = GitChangedFile(path: "modified", status: .modified, unstagedState: .modified)
    let deleted = GitChangedFile(path: "deleted", status: .deleted, stagedState: .deleted)
    let conflict = GitChangedFile(path: "conflict", status: .conflicted)
    XCTAssertEqual(GitPanelRepositoryStatus(workingTree: .init(changedFiles: [added])), .added)
    XCTAssertEqual(GitPanelRepositoryStatus(workingTree: .init(changedFiles: [added, modified])), .modified)
    XCTAssertEqual(GitPanelRepositoryStatus(workingTree: .init(changedFiles: [modified, deleted])), .deleted)
    XCTAssertEqual(GitPanelRepositoryStatus(workingTree: .init(changedFiles: [deleted, conflict])), .conflicted)
    XCTAssertEqual(GitPanelRepositoryStatus(workingTree: .init()), .clean)
    XCTAssertNil(GitPanelRepositoryStatus.clean.symbol)
    XCTAssertNotNil(GitPanelRepositoryStatus.unknown.symbol)
    let panel = GitPanelModel(state: .unavailable(.init(reason: .notARepository)))
    XCTAssertNil(panel.repositoryPicker.identity)
  }

  @discardableResult
  private func configureRefresh(_ runtime: GitRepositoryExecutionRuntime, store: GitRepositoryStore) -> GitRefreshCoalescer {
    let coalescer = GitRefreshCoalescer(repositoryStore: store, acquire: { [weak runtime] request in
      guard let runtime, let bundle = await runtime.bundle(for: request) else { return nil }
      let outcome = await runtime.refresh(request, using: bundle)
      return GitRepositoryRefreshOutcome(request: outcome.request, snapshot: outcome.snapshot,
        model: outcome.model, error: outcome.error, executionReceipt: bundle.receipt,
            successfulSlices: outcome.successfulSlices)
    }, didComplete: { [weak runtime] result in
      await runtime?.publishRepositoryStatus(result)
    })
    runtime.repositoryStatuses.refresh = { id in
      await coalescer.submit(repositoryID: id, effect: .init(repositorySlices: [.branch, .workingTree],
        triggers: [.discovery], requestCount: 1))
      await coalescer.drain(repositoryID: id)
    }
    return coalescer
  }

  private func target(path: String, endpoint: GitRepositoryEndpoint? = nil, executionID: String? = nil,
    tabID: WorkspaceTabID = "tab", paneID: PaneContentID = "pane") -> GitFocusedRepoTarget {
    GitFocusedRepoTarget(workspaceID: "workspace", workspaceTabID: tabID, sourcePaneContentID: paneID,
      sourcePaneTitle: "", sourcePaneIndex: 0, localCWD: path, cwdSource: endpoint == nil ? .shellReported : .sshRemote,
      terminalProviderGeneration: nil, endpoint: endpoint, executionID: executionID)
  }

  private func makeRepositories() async throws -> (parent: URL, repositories: [String]) {
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-status-tests-\(UUID().uuidString)")
    let roots = ["alpha", "zeta"].map { parent.appendingPathComponent($0) }
    for root in roots {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let result = await GitProcessCommandRunner().run(GitCommandRequest(repoRoot: root.path,
        arguments: ["init", "-b", "main"], timeout: 5, requestID: GitRequestID("init")))
      XCTAssertTrue(result.succeeded)
      try Data("added\n".utf8).write(to: root.appendingPathComponent("new.txt"))
    }
    return (parent, roots.map(\.path))
  }

  private func remoteContext(path: String, tabID: WorkspaceTabID = "tab", paneID: PaneContentID = "pane") throws
    -> (ResolvedTerminalContextSnapshot, GitRemoteExecutionReceipt) {
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "status.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let context = ResolvedTerminalContextSnapshot(workspaceID: "workspace", workspaceTabID: tabID,
      paneContentID: paneID, paneKind: .sshTerminal, resolvedAt: Date(), remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: "private", remoteCWD: RemoteLocation(authority: "status.invalid", path: path, trust: .reported),
      cwdSource: .sshRemote)
    return (context, try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)),
      terminalTarget: context.contextTarget)))
  }

  private func selectionModel(runtime: GitRepositoryExecutionRuntime, store: GitRepositoryStore) -> GitFocusedRepoRuntimeModel {
    let completion = GitOperationCompletion(refreshDomains: [])
    let model = GitFocusedRepoRuntimeModel(workspaceID: "workspace", workspaceTabID: "tab",
      resolver: { _, _ in fatalError() }, cacheLookup: { await store.model(for: $0) }, refresher: { _ in fatalError() },
      coordinatedRefresh: { _, _, _, _ in .init(accepted: true, diagnosticCode: nil) },
      stageFile: { _ in completion }, unstageFile: { _ in completion }, stageFiles: { _ in completion },
      unstageFiles: { _ in completion }, stageAll: { _ in completion }, unstageAll: { _ in completion },
      commit: { _ in completion }, traceRecorder: nil, recordActivity: nil)
    model.executionRuntime = runtime
    return model
  }

  private func waitUntil(timeout: TimeInterval = 12, _ predicate: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(predicate())
  }
}

private final class StatusWatchLog: @unchecked Sendable {
  private let lock = NSLock()
  private var watches: [StatusWatch] = []

  var count: Int { lock.withLock { watches.count } }
  var last: StatusWatch? { lock.withLock { watches.last } }

  func start() -> StatusWatch {
    let watch = StatusWatch()
    lock.withLock { watches.append(watch) }
    return watch
  }
}

private final class StatusWatch: GitRepositoryWatchSubscription, @unchecked Sendable {
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome = GitRepositoryWatchStartOutcome.started(at: Date())
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation

  init() {
    (items, continuation) = AsyncStream.makeStream()
  }

  func emit(_ item: GitRepositoryWatchItem) { continuation.yield(item) }
  func stop() { continuation.finish() }
}

private actor StatusTestGate {
  private var continuation: CheckedContinuation<Void, Never>?
  private var started = false
  func wait() async { started = true; await withCheckedContinuation { continuation = $0 } }
  func waitUntilStarted() async { while !started { await Task.yield() } }
  func release() { continuation?.resume(); continuation = nil }
}

private actor StatusDiscoveryTransport: GitRemoteTransporting {
  let roots: [String]
  var requests: [GitRemoteRequest] = []
  var pauseStatus: Bool
  var pauseDiscovery: Bool
  var discoveryStarted = false
  var discoveryWaiter: CheckedContinuation<Void, Never>?
  var discoveryRelease: CheckedContinuation<Void, Never>?
  let failStatus: Bool
  var started = false
  var startedWaiter: CheckedContinuation<Void, Never>?
  var release: CheckedContinuation<Void, Never>?
  init(roots: [String], pauseStatus: Bool = false, failStatus: Bool = false, pauseDiscovery: Bool = false) {
    self.roots = roots
    self.pauseStatus = pauseStatus
    self.failStatus = failStatus
    self.pauseDiscovery = pauseDiscovery
  }
  func waitUntilDiscoveryStarted() async {
    if discoveryStarted { return }
    await withCheckedContinuation { discoveryWaiter = $0 }
  }
  func releaseDiscovery() { pauseDiscovery = false; discoveryRelease?.resume(); discoveryRelease = nil }
  func waitUntilStatusStarted() async {
    if started { return }
    await withCheckedContinuation { startedWaiter = $0 }
  }
  func releaseStatus() { pauseStatus = false; release?.resume(); release = nil }
  func performGit(_ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void) async throws -> GitRemoteResponse {
    requests.append(request)
    if request.method == .discover, pauseDiscovery {
      discoveryStarted = true; discoveryWaiter?.resume(); discoveryWaiter = nil
      await withCheckedContinuation { discoveryRelease = $0 }
    }
    if request.arguments?.first == "status", pauseStatus {
      started = true; startedWaiter?.resume(); startedWaiter = nil
      await withCheckedContinuation { release = $0 }
    }
    let command: GitCommandResult?
    if request.arguments?.first == "status", failStatus {
      command = GitCommandResult(stdout: Data(), stderr: Data("private remote path failure".utf8),
        exitCode: 128, commandSummary: "git status", didStart: true)
    } else if request.method == .run {
      command = await GitProcessCommandRunner().run(GitCommandRequest(repoRoot: request.root!,
        arguments: request.arguments ?? [], timeout: 5, requestID: GitRequestID("remote")))
    } else { command = nil }
    let result: [String: Any] = [
      "repositories": roots.enumerated().map { ["root": $0.element, "token": String($0.offset)] },
      "exitCode": command?.exitCode ?? 0, "didStart": command?.didStart ?? false,
      "timedOut": false, "cancelled": false, "stdoutTruncated": false, "stderrTruncated": false,
    ]
    return GitRemoteResponse(result: try JSONDecoder().decode(GitRemoteResult.self,
      from: JSONSerialization.data(withJSONObject: result)), stdout: command?.stdout ?? Data(), stderr: command?.stderr ?? Data())
  }
}

private final class StatusTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []
  func enqueue(_ line: String) { lock.withLock { storage.append(line) } }
  var lines: [String] { lock.withLock { storage } }
}

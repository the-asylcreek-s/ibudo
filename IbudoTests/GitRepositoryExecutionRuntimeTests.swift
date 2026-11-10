import Foundation
import IbudoCommands
@testable import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitRepositoryExecutionRuntimeTests: XCTestCase {
  func testSameDirectoryProviderChangeDoesNotDisablePanelOrRediscoverRepository() async throws {
    let remote = try remoteContext(host: "same-directory.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(remote.0, runtime: runtime))
    await model.selectRepository(GitRepositoryID(root: "/work/zeta", endpoint: remote.1.endpoint))
    let before = try XCTUnwrap(model.state.resolvedContext)
    let bundle = try XCTUnwrap(model.executionBundle)
    let retargeted = expectation(description: "panel must not enter disabled retargeting state")
    retargeted.isInverted = true
    withObservationTracking { _ = model.isRetargeting } onChange: { retargeted.fulfill() }
    var next = remote.0
    next.providerGeneration = 2
    _ = await model.retargetAndResolve(try target(next, runtime: runtime))
    await fulfillment(of: [retargeted], timeout: 0.1)
    let after = try XCTUnwrap(model.state.resolvedContext)
    XCTAssertEqual(after.repositoryID, before.repositoryID)
    XCTAssertEqual(after.repoRoot, "/work/zeta", "Retain the user's selection within a multi-repository directory")
    XCTAssertEqual(after.terminalProviderGeneration, 2)
    XCTAssertGreaterThan(after.contextGeneration, before.contextGeneration)
    XCTAssertTrue(model.executionBundle === bundle)
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.method == .discover }.count, 1)
    XCTAssertEqual(runtime.repositoryStatuses.target?.terminalProviderGeneration, 2)
    let oldReceipt = try GitSidebarRefreshReceipt(
      workspaceID: before.workspaceID, workspaceTabID: before.workspaceTabID,
      sourcePaneContentID: before.sourcePaneContentID, resolvedContextGeneration: before.contextGeneration,
      terminalProviderGeneration: before.terminalProviderGeneration, repositoryID: before.repositoryID, repoRoot: before.repoRoot)
    XCTAssertFalse(model.matches(oldReceipt), "An old acquisition cannot publish through the new owner")
  }

  func testSameDirectoryLocalPaneSwitchReusesResolutionWithoutDisablingPanel() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        throw GitRemoteTransportError.staleContext
      })
    let cacheReads = ExecutionRefreshCounts()
    let model = selectionModel(runtime: runtime, cacheLookup: { id in
      await cacheReads.increment()
      return await store.model(for: id)
    })
    defer { model.close() }
    func localTarget(_ pane: PaneContentID) -> GitFocusedRepoTarget {
      GitFocusedRepoTarget(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: pane,
        sourcePaneTitle: pane.rawValue, sourcePaneIndex: 0, localCWD: repo.path, cwdSource: .shellReported)
    }
    _ = await model.retargetAndResolve(localTarget("one"))
    let before = try XCTUnwrap(model.state.resolvedContext)
    let retargeted = expectation(description: "local pane switch must not disable panel")
    retargeted.isInverted = true
    withObservationTracking { _ = model.isRetargeting } onChange: { retargeted.fulfill() }
    _ = await model.retargetAndResolve(localTarget("two"))
    await fulfillment(of: [retargeted], timeout: 0.1)
    let after = try XCTUnwrap(model.state.resolvedContext)
    XCTAssertEqual(after.sourcePaneContentID, "two")
    XCTAssertEqual(after.sourcePaneTitle, "two")
    XCTAssertEqual(after.repositoryID, before.repositoryID)
    XCTAssertGreaterThan(after.contextGeneration, before.contextGeneration)
    let readCount = await cacheReads.value
    XCTAssertEqual(readCount, 1, "Same-directory rebind must not wait for another cache lookup")
  }

  func testRetainedResolutionStillRediscoversOnConnectionAndDirectoryChanges() async throws {
    let remote = try remoteContext(host: "reconnect.invalid", pane: "one")
    var live = remote.0
    var available = true
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { context in
        let receipt = try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: remote.1.endpoint,
          terminalTarget: context.contextTarget))
        return .init(receipt: receipt, transport: transport,
          isCurrent: { available && live.contextTarget == receipt.terminalTarget })
      })
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(live, runtime: runtime))
    live.remoteConnectionGeneration = .init()
    live.remoteCapabilitySessionID = "replacement"
    _ = await model.retargetAndResolve(try target(live, runtime: runtime))
    XCTAssertEqual(model.executionBundle?.receipt?.terminalTarget.remoteCapabilitySessionID, "replacement")
    live.remoteCWD = RemoteLocation(authority: "reconnect.invalid", path: "/elsewhere", trust: .reported)
    await transport.setRoots(["/elsewhere"])
    let movedTarget = try target(live, runtime: runtime)
    _ = await model.retargetAndResolve(movedTarget)
    XCTAssertEqual(model.state.resolvedContext?.repoRoot, "/elsewhere")
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.method == .discover }.count, 3)
    available = false
    XCTAssertNil(runtime.retainedExecution(for: movedTarget, using: model.executionBundle))
  }

  func testWarmPickerSelectionValidatesOnlySelectedRootsAndPublishesMatchingCachedRows() async throws {
    let remote = try remoteContext(host: "warm.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let alpha = GitRepositoryID(root: "/work/alpha", endpoint: remote.1.endpoint)
    let zeta = GitRepositoryID(root: "/work/zeta", endpoint: remote.1.endpoint)
    for id in [alpha, zeta] { await cacheSnapshot(id, in: store) }
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(remote.0, runtime: runtime))
    model.selectPanelTab(.history)
    for id in [zeta, alpha] {
      await model.selectRepository(id)
      XCTAssertEqual(model.selectedPanelTab, .history)
      XCTAssertEqual(model.executionBundle?.repositoryID, id)
      XCTAssertEqual(model.state.resolvedContext?.repositoryID, id)
      XCTAssertEqual(model.state.resolvedContext?.snapshot?.repositoryID, id)
      XCTAssertEqual(model.state.resolvedContext?.snapshot?.workingTree.changedFiles.map(\.path), [id.root + ".txt"])
      XCTAssertEqual(model.state.resolvedContext?.snapshot?.recentHistory.map(\.subject), [id.root])
    }
    model.selectPanelTab(.changes)
    await model.selectRepository(zeta)
    XCTAssertEqual(model.selectedPanelTab, .changes)
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.method == .discover }.count, 1)
    let validations = requests.filter { $0.method == .run }
    XCTAssertEqual(validations.map(\.root), [zeta.root, alpha.root, zeta.root])
    XCTAssertTrue(validations.allSatisfy { $0.arguments == ["rev-parse", "--path-format=absolute", "--show-toplevel"] })
  }

  func testPickerKeepsMatchingBundleWhileCacheLookupIsPendingAndRejectsLateSelection() async throws {
    let remote = try remoteContext(host: "rapid.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let alpha = GitRepositoryID(root: "/work/alpha", endpoint: remote.1.endpoint)
    let zeta = GitRepositoryID(root: "/work/zeta", endpoint: remote.1.endpoint)
    for id in [alpha, zeta] { await cacheSnapshot(id, in: store) }
    let gate = ExecutionSelectionCacheGate(repositoryID: zeta)
    let model = selectionModel(runtime: runtime, cacheLookup: { id in
      await gate.suspend(id)
      return await store.model(for: id)
    })
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(remote.0, runtime: runtime))
    model.selectPanelTab(.history)
    let pending = Task { await model.selectRepository(zeta) }
    await gate.waitUntilStarted()
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, alpha)
    XCTAssertEqual(model.executionBundle?.repositoryID, alpha)
    XCTAssertEqual(model.selectedPanelTab, .history)
    model.selectPanelTab(.changes)
    await model.selectRepository(alpha)
    await gate.release()
    await pending.value
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, alpha)
    XCTAssertEqual(model.executionBundle?.repositoryID, alpha)
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.repositoryID, alpha)
    XCTAssertEqual(model.selectedPanelTab, .changes)
  }

  func testInvalidSelectedRootFallsBackToDiscoveryWithoutPublishingItsCachedRows() async throws {
    for topLevel in ["/work", ""] {
      let remote = try remoteContext(host: "removed.invalid", pane: "one")
      let transport = ExecutionDiscoveryTransport()
      let store = GitRepositoryStore()
      let runtime = executionRuntime(remote: remote, transport: transport, store: store)
      let zeta = GitRepositoryID(root: "/work/zeta", endpoint: remote.1.endpoint)
      await cacheSnapshot(zeta, in: store)
      let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
      _ = await model.retargetAndResolve(try target(remote.0, runtime: runtime))
      await transport.setTopLevel(topLevel)
      await transport.setRoots(["/work"])
      await model.selectRepository(zeta)
      XCTAssertEqual(model.state.resolvedContext?.repoRoot, "/work")
      XCTAssertEqual(model.executionBundle?.repositoryID.root, "/work")
      XCTAssertNil(model.state.resolvedContext?.snapshot)
      let requests = await transport.requests
      XCTAssertEqual(requests.filter { $0.method == .discover }.count, 2)
      XCTAssertEqual(requests.filter { $0.method == .run }.map(\.root), [zeta.root])
      model.close()
    }
  }

  func testColdPickerSelectionRetainsFirstLoadState() async throws {
    let remote = try remoteContext(host: "cold.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(remote.0, runtime: runtime))
    let zeta = GitRepositoryID(root: "/work/zeta", endpoint: remote.1.endpoint)
    model.selectPanelTab(.history)
    await model.selectRepository(zeta)
    XCTAssertEqual(model.selectedPanelTab, .history)
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, zeta)
    XCTAssertEqual(model.executionBundle?.repositoryID, zeta)
    XCTAssertNil(model.state.resolvedContext?.snapshot)
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.method == .discover }.count, 1)
  }

  func testPickerDiscoveryCannotBeReusedAcrossProviderCWDOrConnectionChanges() async throws {
    let original = try remoteContext(host: "context.invalid", pane: "one")
    var live = original.0
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { context in
        let receipt = try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: original.1.endpoint,
          terminalTarget: context.contextTarget))
        return .init(receipt: receipt, transport: transport, isCurrent: { live.contextTarget == receipt.terminalTarget })
      })
    let zeta = GitRepositoryID(root: "/work/zeta", endpoint: original.1.endpoint)
    _ = try await runtime.resolve(target(live, runtime: runtime), requestID: GitRequestID("initial"))
    live.providerGeneration = 2
    _ = try await runtime.resolve(target(live, runtime: runtime), selecting: zeta, requestID: GitRequestID("provider"))
    live.remoteConnectionGeneration = .init()
    live.remoteCapabilitySessionID = "reconnected"
    let reconnected = try await runtime.resolve(target(live, runtime: runtime), selecting: zeta,
      requestID: GitRequestID("connection"))
    XCTAssertEqual(reconnected.bundle?.receipt?.terminalTarget, live.contextTarget)
    live.remoteCWD = RemoteLocation(authority: "context.invalid", path: "/elsewhere", trust: .reported)
    await transport.setRoots(["/elsewhere/repo"])
    let moved = try await runtime.resolve(target(live, runtime: runtime), selecting: zeta, requestID: GitRequestID("cwd"))
    XCTAssertEqual(moved.bundle?.repositoryID.root, "/elsewhere/repo")
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.method == .discover }.count, 4)
    XCTAssertTrue(requests.allSatisfy { $0.method == .discover })
  }

  func testDiscoveryFinishingAfterTabRemovalCannotRestoreRetainedCandidates() async throws {
    let remote = try remoteContext(host: "closed-tab.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport(suspended: true)
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let target = try target(remote.0, runtime: runtime)
    let pending = Task { try await runtime.resolve(target, requestID: GitRequestID("closed")) }
    await transport.waitUntilStarted()
    runtime.retain(tabs: [], panes: ["one"])
    await transport.release()
    let completed = try await pending.value
    _ = try await runtime.resolve(target, selecting: completed.discovery.repositories[1],
      requestID: GitRequestID("reopened"))
    let requests = await transport.requests
    XCTAssertEqual(requests.map(\.method), [.discover, .discover])
  }

  func testFailedSelectionValidationAfterTabRemovalCannotRestoreCandidatesThroughFallback() async throws {
    let remote = try remoteContext(host: "closed-validation.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let target = try target(remote.0, runtime: runtime)
    let initial = try await runtime.resolve(target, requestID: GitRequestID("initial"))
    let zeta = initial.discovery.repositories[1]
    await transport.setTopLevel("")
    await transport.suspendNextRun()
    let pending = Task { try await runtime.resolve(target, selecting: zeta, requestID: GitRequestID("closed")) }
    await transport.waitUntilRunStarted()
    runtime.retain(tabs: [], panes: ["one"])
    await transport.release()
    _ = try await pending.value
    await transport.setTopLevel(zeta.root)
    _ = try await runtime.resolve(target, selecting: zeta, requestID: GitRequestID("reopened"))
    let requests = await transport.requests
    XCTAssertEqual(requests.map(\.method), [.discover, .run, .discover, .discover])
  }

  func testOrdinaryResolutionStillDiscoversAfterPickerSelection() async throws {
    let remote = try remoteContext(host: "discovery.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let target = try target(remote.0, runtime: runtime)
    let discovery = try await runtime.resolve(target, requestID: GitRequestID("initial"))
    runtime.select(discovery.discovery.repositories[1], in: discovery.discovery.context, tabID: "tab")
    _ = try await runtime.resolve(target, requestID: GitRequestID("ordinary"))
    let requests = await transport.requests
    XCTAssertEqual(requests.filter { $0.method == .discover }.count, 2)
    XCTAssertTrue(requests.allSatisfy { $0.method == .discover })
  }

  func testSourceLostDuringSelectedRootValidationCannotPublishBundle() async throws {
    let remote = try remoteContext(host: "stale-selection.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    var isCurrent = true
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: transport, isCurrent: { isCurrent })
      })
    let target = try target(remote.0, runtime: runtime)
    let discovery = try await runtime.resolve(target, requestID: GitRequestID("initial"))
    await transport.suspendNextRun()
    let pending = Task { try await runtime.resolve(target, selecting: discovery.discovery.repositories[1],
      requestID: GitRequestID("validation")) }
    await transport.waitUntilRunStarted()
    isCurrent = false
    await transport.release()
    do {
      _ = try await pending.value
      XCTFail("Selected root validation revived a stale source")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let requests = await transport.requests
    XCTAssertEqual(requests.map(\.method), [.discover, .run])
  }

  func testRapidPickerRetargetRejectsLateValidatedRoot() async throws {
    let remote = try remoteContext(host: "rapid-validation.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = executionRuntime(remote: remote, transport: transport, store: store)
    let alpha = GitRepositoryID(root: "/work/alpha", endpoint: remote.1.endpoint)
    let zeta = GitRepositoryID(root: "/work/zeta", endpoint: remote.1.endpoint)
    for id in [alpha, zeta] { await cacheSnapshot(id, in: store) }
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(remote.0, runtime: runtime))
    await transport.suspendNextRun()
    let pending = Task { await model.selectRepository(zeta) }
    await transport.waitUntilRunStarted()
    await model.selectRepository(alpha)
    await transport.release()
    await pending.value
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, alpha)
    XCTAssertEqual(model.executionBundle?.repositoryID, alpha)
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.repositoryID, alpha)
  }

  func testDeletedLocalGitDirectoryCannotReuseCandidateWhenEnclosingRepositoryAppears() async throws {
    let directory = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Documents/ibudo-selection-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let alpha = directory.appendingPathComponent("alpha")
    let zeta = directory.appendingPathComponent("zeta")
    for folder in [alpha, zeta] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let result = await GitProcessCommandRunner().run(GitCommandRequest(repoRoot: folder.path,
        arguments: ["init", "--quiet"], timeout: 3, requestID: GitRequestID("init")))
      XCTAssertTrue(result.succeeded)
    }
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        throw GitRemoteTransportError.unavailable
      })
    let model = selectionModel(runtime: runtime, cacheLookup: { await store.model(for: $0) })
    defer { model.close() }
    let target = GitFocusedRepoTarget(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "local",
      sourcePaneTitle: "", sourcePaneIndex: 0, localCWD: directory.path, cwdSource: .shellReported)
    _ = await model.retargetAndResolve(target)
    XCTAssertEqual(model.repositoryCandidates.count, 2)
    let zetaID = GitRepositoryID(root: zeta.path)
    await cacheSnapshot(zetaID, in: store)
    let enclosing = await GitProcessCommandRunner().run(GitCommandRequest(repoRoot: directory.path,
      arguments: ["init", "--quiet"], timeout: 3, requestID: GitRequestID("enclosing")))
    XCTAssertTrue(enclosing.succeeded)
    try FileManager.default.removeItem(at: zeta.appendingPathComponent(".git"))
    await model.selectRepository(zetaID)
    XCTAssertEqual(model.state.resolvedContext?.repositoryID, GitRepositoryID(root: directory.path))
    XCTAssertEqual(model.executionBundle?.repositoryID, GitRepositoryID(root: directory.path))
    XCTAssertNil(model.state.resolvedContext?.snapshot)
  }

  func testSamePathDifferentHostsKeepCapturedBundleAndSelection() async throws {
    let first = try remoteContext(host: "one.invalid", pane: "one")
    let second = try remoteContext(host: "two.invalid", pane: "two")
    let firstTransport = ExecutionDiscoveryTransport()
    let secondTransport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { context in
        context.paneContentID == "one"
          ? .init(receipt: first.1, transport: firstTransport, isCurrent: { true })
          : .init(receipt: second.1, transport: secondTransport, isCurrent: { true })
      })
    let firstTarget = try target(first.0, runtime: runtime)
    let discovered = try await runtime.resolve(firstTarget, requestID: GitRequestID("first"))
    let captured = try XCTUnwrap(discovered.bundle)
    XCTAssertEqual(discovered.discovery.repositories.map(\.root), ["/work/alpha", "/work/zeta"])
    XCTAssertEqual(captured.repositoryID.root, "/work/alpha")
    runtime.publish(captured, for: "tab")
    runtime.capture(captured, paneID: "changes")
    runtime.select(discovered.discovery.repositories[1], in: discovered.discovery.context, tabID: "tab")
    let selection = try await runtime.resolve(firstTarget, selecting: discovered.discovery.repositories[1], requestID: GitRequestID("select"))
    XCTAssertEqual(selection.bundle?.repositoryID.root, "/work/zeta")
    let secondTarget = try target(second.0, runtime: runtime)
    let other = try await runtime.resolve(secondTarget, selecting: captured.repositoryID, requestID: GitRequestID("other"))
    runtime.publish(other.bundle, for: "tab")
    XCTAssertNotEqual(other.bundle?.repositoryID, captured.repositoryID)
    XCTAssertEqual(other.bundle?.repositoryID.root, captured.repositoryID.root)
    XCTAssertTrue(runtime.capturedBundle(for: "changes") === captured)
    runtime.retain(tabs: [], panes: [])
    XCTAssertNil(runtime.capturedBundle(for: "changes"))
  }

  func testSameRepositoryDifferentPanesCaptureAndReadBackThroughOriginalOwner() async throws {
    let first = try remoteContext(host: "shared.invalid", pane: "one")
    var secondContext = first.0
    secondContext.paneContentID = "two"
    secondContext.remoteConnectionGeneration = .init()
    secondContext.remoteCapabilitySessionID = "other-session"
    let secondReceipt = try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: first.1.endpoint,
      terminalTarget: secondContext.contextTarget))
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { context in
        .init(receipt: context.paneContentID == "one" ? first.1 : secondReceipt,
          transport: ExecutionDiscoveryTransport(), isCurrent: { true })
      })
    let firstExecution = try await runtime.resolve(target(first.0, runtime: runtime), requestID: GitRequestID("first"))
    let secondExecution = try await runtime.resolve(target(secondContext, runtime: runtime), requestID: GitRequestID("second"))
    let firstBundle = try XCTUnwrap(firstExecution.bundle)
    let secondBundle = try XCTUnwrap(secondExecution.bundle)
    XCTAssertEqual(firstBundle.repositoryID, secondBundle.repositoryID)
    runtime.publish(firstBundle, for: "first-tab")
    runtime.publish(secondBundle, for: "second-tab")
    let context = ChangesPaneContext(repoRoot: firstBundle.repositoryID.root, repositoryID: firstBundle.repositoryID,
      sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "second-tab", sourcePaneContentID: "two")
    XCTAssertTrue(runtime.captureSource(for: context) === secondBundle)
    let receipt = try GitSidebarRefreshReceipt(workspaceID: "workspace", workspaceTabID: "second-tab",
      sourcePaneContentID: "two", resolvedContextGeneration: 1, terminalProviderGeneration: nil,
      repositoryID: secondBundle.repositoryID, repoRoot: secondBundle.repositoryID.root)
    let operationID = GitOperationID("original-operation")
    runtime.bindOperation(operationID, bundle: firstBundle)
    let request = GitCoalescedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(repositoryID: firstBundle.repositoryID, generation: 1),
      requestedSlices: [.workingTree],
      effect: GitRepositoryRefreshEffect(repositorySlices: [.workingTree], operationIDs: [operationID], triggers: [.mutation]),
      consumerReceipts: [.sidebar(receipt)], createdAt: Date(), ownershipLease: GitRefreshOwnershipLease())
    let pinnedBundle = await runtime.bundle(for: request)
    XCTAssertTrue(pinnedBundle === firstBundle)
    runtime.bindOperation(operationID, bundle: nil)
    let missingBundle = await runtime.bundle(for: request)
    XCTAssertNil(missingBundle)
  }

  func testDiscoveryRejectsSourceLostWhileAwaitingReply() async throws {
    let remote = try remoteContext(host: "one.invalid", pane: "one")
    let transport = ExecutionDiscoveryTransport(suspended: true)
    let store = GitRepositoryStore()
    var isCurrent = true
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: transport, isCurrent: { isCurrent })
      })
    let captured = try target(remote.0, runtime: runtime)
    let pending = Task { try await runtime.resolve(captured, requestID: GitRequestID("stale")) }
    await transport.waitUntilStarted()
    isCurrent = false
    await transport.release()
    do {
      _ = try await pending.value
      XCTFail("Stale authority was accepted")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let count = await transport.count
    XCTAssertEqual(count, 1)
  }

  func testRemotePollingNeverInstallsLocalWatchAndStopsWithDemand() async throws {
    let remote = try remoteContext(host: "poll.invalid", pane: "one")
    let id = GitRepositoryID(root: "/work/alpha", endpoint: remote.1.endpoint)
    let counts = ExecutionRefreshCounts()
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { _, _ in XCTFail("Remote path reached local watch resolver"); throw GitRemoteTransportError.unavailable },
      startWatching: { _ in fatalError("Remote watch started") },
      submit: { _, _, _ in await counts.increment() }, removeAllDemand: { _ in },
      remotePollInterval: .milliseconds(20))
    let receipt = try GitSidebarRefreshReceipt(workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "one", resolvedContextGeneration: 1, terminalProviderGeneration: nil,
      repositoryID: id, repoRoot: id.root)
    let demand = try GitRepositoryDemand(id: GitRepositoryDemandID("sidebar"), repositoryID: id, source: .sidebar(receipt))
    await coordinator.reconcile(demands: [demand])
    try await Task.sleep(for: .milliseconds(65))
    let before = await counts.value
    XCTAssertGreaterThan(before, 1)
    await coordinator.reconcile(demands: [])
    let stopped = await counts.value
    try await Task.sleep(for: .milliseconds(65))
    let after = await counts.value
    XCTAssertEqual(after, stopped)
    await coordinator.stop()
  }

  func testRemoteGitActivityFromChangesOmitsContextAndFailurePayload() throws {
    let remote = try remoteContext(host: "private-host.invalid", pane: "one")
    let id = GitRepositoryID(root: "/private-repository", endpoint: remote.1.endpoint)
    let pane = PaneActionContext(id: "changes", index: 1, kind: .changes,
      title: "private-title", localCWD: "/private-cwd", remoteCWD: "/private-remote")
    let context = ActionContextSnapshot(selectedPane: pane, deliveryTargetPane: pane,
      repo: RepoActionContext(root: id.root, repositoryID: id, branch: nil, contextGeneration: 1,
        hasStagedChanges: true, hasUnstagedChanges: true, selectedTarget: nil))
    let draft = ActivityLaunchRecorder.draft(for: ActionDispatchFailure(message: "private-stderr",
      diagnostic: ActionDispatchDiagnostic(actionID: "git.stage_file", domain: .git, severity: .error,
        recovery: .needsUserAction, message: "private-stderr", diagnosticCode: "git_failed")), context: context)
    XCTAssertNil(draft.context.cwd)
    XCTAssertNil(draft.context.repoPath)
    XCTAssertNil(draft.context.hostAlias)
    XCTAssertNil(draft.context.remoteContext)
    XCTAssertNil(draft.context.paneTitle)
    XCTAssertFalse(draft.summary.contains("private"))
    XCTAssertFalse(draft.message?.contains("private") == true)
    for actionID in ["git.stage_file", "workspace_tab.toggle_git_sidebar", "pane.focus"] as [ActionID] {
      let failure = ActionDispatchFailure(message: "Unavailable",
        diagnostic: ActionDispatchDiagnostic(actionID: actionID, domain: .git, severity: .error,
          recovery: .needsUserAction, message: "Unavailable", diagnosticCode: "unavailable"))
      let event = ActivityLaunchRecorder.draft(for: failure, context: context)
      XCTAssertNil(event.context.repoPath)
      XCTAssertNil(event.context.cwd)
      XCTAssertNil(event.context.remoteContext)
      XCTAssertNil(event.context.paneTitle)

      let attributes = RuntimeLaunchBootstrap.dispatchSpanAttributes(request: ActionRequest(id: actionID),
        source: "test", context: context)
      XCTAssertNil(attributes["context.repo_path"])
    }
  }

  func testRemoteMutationReadbackDiffAndRendererFailuresDoNotAppendAnotherActivity() async throws {
    let remote = try remoteContext(host: "readback.invalid", pane: "one")
    let id = GitRepositoryID(root: "/captured/repo", endpoint: remote.1.endpoint)
    for rendererFailure in [false, true] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: id.root, repositoryID: id)
      defer { model.cancel(); harness.cancelAll() }
      let status = GitRepositorySnapshot(repositoryID: id, displayName: "repo",
        availability: GitRepositoryAvailability(state: .available))
      model.startRefresh(operationID: GitOperationID("mutation"), trigger: .mutation, acceptedStatus: status)
      await harness.waitForAcquisitionCount(1)
      if rendererFailure {
        model.publishProjection(includeFileRail: true)
        await harness.sessionFactory.waitForSessionCount(1)
        await harness.waitUntil { harness.sessionFactory.sessions.first?.renderedDocuments.isEmpty == false }
        harness.sessionFactory.sessions[0].failNextRender()
        harness.completeNext(with: harness.snapshot(generation: model.generation, paths: ["One.swift"]))
        await harness.waitUntil { model.presentationState == .degraded }
        XCTAssertEqual(model.inlineFailure?.diagnosticCode, "renderer_failed")
      } else {
        harness.failNext()
        await harness.waitUntil { model.presentationState == .failure }
        XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_changes_diff_command_failed")
      }
      XCTAssertEqual(harness.acquisitionFailureCount, 0)
    }
  }

  func testCapturedRefreshAfterSourceClosesPublishesUnavailableFailure() async throws {
    let remote = try remoteContext(host: "closed.invalid", pane: "one")
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: ExecutionDiscoveryTransport(), isCurrent: { true })
      })
    let execution = try await runtime.resolve(target(remote.0, runtime: runtime), requestID: GitRequestID("discover"))
    let bundle = try XCTUnwrap(execution.bundle)
    runtime.capture(bundle, paneID: "changes-pane")
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: bundle.repositoryID.root, repositoryID: bundle.repositoryID, sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    let demand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let receipt) = demand.source else { return XCTFail("Missing Changes receipt") }
    let request = GitCoalescedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(repositoryID: bundle.repositoryID, generation: 1),
      requestedSlices: [.workingTree],
      effect: GitRepositoryRefreshEffect(repositorySlices: [.workingTree], triggers: [.manual]),
      consumerReceipts: [.changesPane(receipt)], createdAt: Date(), ownershipLease: GitRefreshOwnershipLease())
    let availableBundle = await runtime.bundle(for: request)
    XCTAssertTrue(availableBundle === bundle)
    runtime.retain(tabs: [], panes: ["changes-pane"])
    let missingBundle = await runtime.bundle(for: request)
    XCTAssertNil(missingBundle)
    XCTAssertTrue(runtime.capturedBundle(for: "changes-pane") === bundle)
    let outcome = await runtime.unavailableRefresh(for: request)
    model.acceptSharedRefresh(outcome, receipt: receipt, slices: [.workingTree], trigger: .manual)
    XCTAssertEqual(outcome.error?.code, .remoteGitUnavailable)
    XCTAssertEqual(model.presentationState, .failure)
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_execution_unavailable")
    await harness.waitUntil { harness.acquisitionFailureCount == 1 }
    XCTAssertEqual(harness.acquisitionFailureCount, 1)
  }

  func testResolvedRemoteRepositoryHasTerminalGitHubUnavailablePresentation() async throws {
    let remote = try remoteContext(host: "github.invalid", pane: "one")
    let store = GitRepositoryStore()
    let executions = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: ExecutionDiscoveryTransport(), isCurrent: { true })
      })
    let execution = try await executions.resolve(target(remote.0, runtime: executions), requestID: GitRequestID("github"))
    let runtime = try makeRuntime(defaultTerminalCWD: "/work")
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    model.executionBundle = try XCTUnwrap(execution.bundle)
    let projection = nativeGitHubPullRequestsProjection(model)
    XCTAssertEqual(projection.access, .remoteUnavailable)
    XCTAssertEqual(projection.list, .notLoaded)
    XCTAssertFalse(projection.createEligible)
    XCTAssertNil(projection.repositoryTargetID)
    let presentation = GitPanelPullRequestModel(projection: projection, isAttached: true)
    XCTAssertEqual(presentation.statusMessage, "Pull requests are unavailable for remote Git contexts.")
  }

  func testCapturedDependenciesRenewSameSourceGenerationWithoutFollowingFocus() async throws {
    let original = try remoteContext(host: "same.invalid", pane: "source")
    var liveContext = original.0
    var liveEndpoint = original.1.endpoint
    let transport = ExecutionDiscoveryTransport()
    let store = GitRepositoryStore()
    let executions = GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { context in
        let receipt = try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: liveEndpoint,
          terminalTarget: context.contextTarget))
        return .init(receipt: receipt, transport: transport,
          isCurrent: { receipt.terminalTarget == liveContext.contextTarget })
      })
    executions.currentRemoteContext = { pane in pane == "source" ? liveContext : nil }
    let execution = try await executions.resolve(target(liveContext, runtime: executions), requestID: GitRequestID("original"))
    let bundle = try XCTUnwrap(execution.bundle)
    executions.capture(bundle, paneID: "changes")
    let context = ChangesPaneContext(repoRoot: bundle.repositoryID.root, repositoryID: bundle.repositoryID,
      sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "source")
    let dependencies = ChangesPaneRuntimeDependencies(
      executionIsCurrent: { executions.isCurrent($0) },
      operationExecution: { executions.operationBundle(for: $0) },
      resolveExecution: { await executions.resolveCapturedBundle(for: $0) },
      bindExecution: { paneID, _ in executions.capturedBundle(for: paneID) },
      refreshStatus: { _, _ in throw GitRemoteTransportError.unavailable },
      acquireDiff: { _ in throw GitRemoteTransportError.unavailable },
      mutateFile: { _, _, _ in throw GitRemoteTransportError.unavailable })
      .bindingExecution(for: "changes", context: context)
    let initiallyValid = await dependencies.validateCapturedContext(context)
    XCTAssertTrue(initiallyValid)
    let operationID = GitOperationID("in-flight")
    executions.bindOperation(operationID, bundle: bundle)
    let acceptedReadback = dependencies.bindRefreshExecution?(operationID, bundle.receipt) ?? dependencies
    let beforeReconnect = await transport.count
    liveContext.remoteConnectionGeneration = .init()
    liveContext.remoteCapabilitySessionID = "renewed-session"
    let diffRequest = GitChangesDiffRequest(repoRoot: bundle.repositoryID.root, repositoryID: bundle.repositoryID,
      paneContentID: "changes", requestID: GitRequestID("metadata"), documentID: "document", generation: 1,
      sourceMode: .workingTree, workingTree: GitWorkingTreeSnapshot(), statusIdentity: GitChangesStatusIdentity("accepted"))
    do {
      _ = try await acceptedReadback.acquireDiff(diffRequest)
      XCTFail("Readback changed its execution after accepted status")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let afterRejectedReadback = await transport.count
    XCTAssertEqual(beforeReconnect, afterRejectedReadback)
    let valid = await dependencies.validateCapturedContext(context)
    XCTAssertTrue(valid)
    let renewed = try XCTUnwrap(executions.capturedBundle(for: "changes"))
    XCTAssertFalse(renewed === bundle)
    XCTAssertEqual(renewed.receipt?.terminalTarget, liveContext.contextTarget)
    XCTAssertEqual(renewed.repositoryID, bundle.repositoryID)
    let request = GitCoalescedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(repositoryID: bundle.repositoryID, generation: 2),
      requestedSlices: [.workingTree],
      effect: GitRepositoryRefreshEffect(repositorySlices: [.workingTree], operationIDs: [operationID], triggers: [.mutation]),
      consumerReceipts: [], createdAt: Date(), ownershipLease: GitRefreshOwnershipLease())
    let pinned = await executions.bundle(for: request)
    XCTAssertTrue(pinned === bundle)
    executions.bindOperation(operationID, bundle: nil)
    XCTAssertNil(executions.operationBundle(for: operationID))
    let staleFilePath = try RepositoryRelativePath("changed.txt")
    do {
      _ = try await acceptedReadback.acquireFileDiff(diffRequest, staleFilePath)
      XCTFail("Deferred file acquisition changed its execution")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    liveContext.remoteConnectionGeneration = .init()
    liveContext.remoteCWD = RemoteLocation(authority: "same.invalid", path: "/elsewhere", trust: .reported)
    await transport.setRoots(["/elsewhere/repo"])
    let outsideAuthority = await dependencies.validateCapturedContext(context)
    XCTAssertFalse(outsideAuthority)
    XCTAssertEqual(executions.capturedBundle(for: "changes")?.repositoryID, bundle.repositoryID)
    liveContext.remoteCWD = original.0.remoteCWD
    await transport.setRoots(["/work/alpha", "/work/zeta"])
    liveContext.remoteConnectionGeneration = .init()
    let otherHost = try remoteContext(host: "different.invalid", pane: "source")
    liveEndpoint = otherHost.1.endpoint
    let changedEndpoint = await dependencies.validateCapturedContext(context)
    XCTAssertFalse(changedEndpoint)
    executions.currentRemoteContext = { _ in nil }
    liveContext.remoteConnectionGeneration = .init()
    let unavailable = await dependencies.validateCapturedContext(context)
    XCTAssertFalse(unavailable)
  }

  private func executionRuntime(
    remote: (ResolvedTerminalContextSnapshot, GitRemoteExecutionReceipt),
    transport: ExecutionDiscoveryTransport, store: GitRepositoryStore
  ) -> GitRepositoryExecutionRuntime {
    GitRepositoryExecutionRuntime(repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), captureRemote: { _ in
        .init(receipt: remote.1, transport: transport, isCurrent: { true })
      })
  }

  private func cacheSnapshot(_ id: GitRepositoryID, in store: GitRepositoryStore) async {
    let request = await store.beginRefresh(repositoryID: id)
    let snapshot = GitRepositorySnapshot(repositoryID: id, displayName: id.root,
      workingTree: GitWorkingTreeSnapshot(changedFiles: [GitChangedFile(path: id.root + ".txt")]),
      recentHistory: [GitHistoryEntry(objectID: try! GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
        authorName: "Fixture", subject: id.root)],
      availability: GitRepositoryAvailability(state: .available))
    _ = await store.completeRefresh(request: request, result: .success(snapshot))
  }

  private func selectionModel(
    runtime: GitRepositoryExecutionRuntime, cacheLookup: @escaping GitFocusedRepoRuntimeCacheLookup
  ) -> GitFocusedRepoRuntimeModel {
    let completion = GitOperationCompletion(refreshDomains: [])
    let model = GitFocusedRepoRuntimeModel(workspaceID: "workspace", workspaceTabID: "tab",
      resolver: { _, _ in fatalError("Execution runtime owns discovery") }, cacheLookup: cacheLookup,
      refresher: { _ in fatalError("Coordinated refresh owns acquisition") },
      coordinatedRefresh: { _, _, _, _ in .init(accepted: true, diagnosticCode: nil) },
      stageFile: { _ in completion }, unstageFile: { _ in completion },
      stageFiles: { _ in completion }, unstageFiles: { _ in completion },
      stageAll: { _ in completion }, unstageAll: { _ in completion }, commit: { _ in completion },
      traceRecorder: nil, recordActivity: nil)
    model.executionRuntime = runtime
    return model
  }

  private func target(_ context: ResolvedTerminalContextSnapshot, runtime: GitRepositoryExecutionRuntime) throws -> GitFocusedRepoTarget {
    let source = try runtime.remoteSource(for: context)
    return GitFocusedRepoTarget(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: context.paneContentID,
      sourcePaneTitle: "", sourcePaneIndex: 0, localCWD: context.remoteCWD?.path ?? "/work", cwdSource: .sshRemote,
      terminalProviderGeneration: context.providerGeneration, endpoint: source.1, executionID: source.0)
  }

  private func remoteContext(host: String, pane: PaneContentID) throws -> (ResolvedTerminalContextSnapshot, GitRemoteExecutionReceipt) {
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: host)
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let context = ResolvedTerminalContextSnapshot(workspaceID: "workspace", workspaceTabID: "tab",
      paneContentID: pane, paneKind: .sshTerminal, resolvedAt: Date(), remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: "private-session", remoteCWD: RemoteLocation(authority: host, path: "/work", trust: .reported),
      cwdSource: .sshRemote)
    return (context, try XCTUnwrap(GitRemoteExecutionReceipt(endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)),
      terminalTarget: context.contextTarget)))
  }
}

private actor ExecutionRefreshCounts {
  var value = 0
  func increment() { value += 1 }
}

private actor ExecutionDiscoveryTransport: GitRemoteTransporting {
  var count = 0
  var requests: [GitRemoteRequest] = []
  var topLevel: String?
  var pauseNextRun = false
  var runStarted = false
  var runWaiter: CheckedContinuation<Void, Never>?
  func setTopLevel(_ root: String) { topLevel = root }
  func suspendNextRun() { pauseNextRun = true }
  func waitUntilRunStarted() async {
    if runStarted { return }
    await withCheckedContinuation { runWaiter = $0 }
  }
  var roots = ["/work/zeta", "/work/alpha"]
  func setRoots(_ roots: [String]) { self.roots = roots }
  var suspended: Bool
  var started: CheckedContinuation<Void, Never>?
  var resume: CheckedContinuation<Void, Never>?
  init(suspended: Bool = false) { self.suspended = suspended }
  func waitUntilStarted() async {
    if count > 0 { return }
    await withCheckedContinuation { started = $0 }
  }
  func release() { suspended = false; resume?.resume(); resume = nil }
  func performGit(_ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void) async throws -> GitRemoteResponse {
    count += 1
    requests.append(request)
    started?.resume(); started = nil
    if suspended { await withCheckedContinuation { resume = $0 } }
    if request.method == .run, pauseNextRun {
      pauseNextRun = false
      runStarted = true
      runWaiter?.resume(); runWaiter = nil
      await withCheckedContinuation { resume = $0 }
    }
    let result: [String: Any] = [
      "repositories": roots.enumerated().map { ["root": $0.element, "token": String($0.offset)] },
      "exitCode": 0, "didStart": false, "timedOut": false, "cancelled": false,
      "stdoutTruncated": false, "stderrTruncated": false,
    ]
    return GitRemoteResponse(result: try JSONDecoder().decode(GitRemoteResult.self,
      from: JSONSerialization.data(withJSONObject: result)),
      stdout: request.method == .run ? Data(((topLevel ?? request.root ?? "") + "\n").utf8) : Data())
  }
}

private actor ExecutionSelectionCacheGate {
  let repositoryID: GitRepositoryID
  var suspended = false
  var started: CheckedContinuation<Void, Never>?
  var resume: CheckedContinuation<Void, Never>?
  init(repositoryID: GitRepositoryID) { self.repositoryID = repositoryID }
  func suspend(_ id: GitRepositoryID) async {
    guard id == repositoryID else { return }
    suspended = true
    started?.resume(); started = nil
    await withCheckedContinuation { resume = $0 }
  }
  func waitUntilStarted() async {
    if suspended { return }
    await withCheckedContinuation { started = $0 }
  }
  func release() { resume?.resume(); resume = nil }
}

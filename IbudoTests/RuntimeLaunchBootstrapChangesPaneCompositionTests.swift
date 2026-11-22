import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapChangesPaneCompositionTests: XCTestCase {
  func testVisiblePaneReceivesImmediateRefreshWhileWatchInstallationIsPending() async throws {
    let recorder = SharedChangesPaneCompositionRecorder()
    let gate = ChangesPaneWatchInstallationGate()
    let sessions = ChangesPaneCompositionSessionFactory()
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID, sessionFactory: sessions, documentProvider: provider)
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies)
    let refreshCoordinator = GitRefreshCoordinator(
      resolveLayout: { _, _ in
        await gate.wait()
        throw CancellationError()
      },
      startWatching: { _ in fatalError("Layout resolution is held pending") },
      submit: { _, effect, receipts in
        await MainActor.run {
          recorder.submittedReceipts.append(receipts)
          XCTAssertEqual(effect.repositorySlices, [.workingTree])
          guard recorder.publishesSubmissions else { return }
          recorder.publish(to: coordinator, receipts: receipts.compactMap {
            guard case .changesPane(let receipt) = $0 else { return nil }
            return receipt
          }, effect: effect)
        }
      },
      removeAllDemand: { _ in })
    recorder.reconcileDemands = { demands, catchUp in
      await refreshCoordinator.reconcileChangesPaneDemands(demands, catchUp: catchUp)
    }
    recorder.submitRefresh = { repositoryID, effect, receipts in
      await refreshCoordinator.submitImmediate(
        repositoryID: repositoryID, effect: effect, consumerReceipts: receipts)
    }
    defer { Task { gate.open(); await refreshCoordinator.stop() } }
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })
    _ = render(Self.request(paneID: "working", repoRoot: "/repos/one"))
    try await Self.waitUntil("watch layout pending") { gate.entered }
    try await Self.waitUntil("initial immediate submission") { recorder.submittedReceipts.count == 1 }
    let hiddenReceipts = recorder.latestReceipts
    _ = render(Self.request(paneID: "working", repoRoot: "/repos/one", isVisible: false))
    _ = render(Self.request(paneID: "working", repoRoot: "/repos/one"))
    try await Self.waitUntil("revealed pane submission") { recorder.submittedReceipts.count == 2 }
    XCTAssertNotEqual(recorder.submittedReceipts[0], recorder.submittedReceipts[1])
    recorder.publish(to: coordinator, receipts: hiddenReceipts)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertTrue(recorder.acquisitionRequests.isEmpty, "The hidden acquisition receipt must stay stale after reveal")
    recorder.publishesSubmissions = true
    recorder.publish(to: coordinator, receipts: recorder.latestReceipts)
    try await Self.waitUntil("pane receives status before watch installation") {
      coordinator.changesPresentationState(for: "working") == .ready
    }
    XCTAssertEqual(recorder.submittedReceipts.last, Set(recorder.latestReceipts.map(GitRefreshConsumerReceipt.changesPane)))
    XCTAssertEqual(recorder.acquisitionRequests.count, 1)
    let isPending = gate.isPending
    XCTAssertTrue(isPending)

    let manual = try XCTUnwrap(coordinator.requestSharedRefresh(for: "working", trigger: .manual))
    await manual.value
    XCTAssertEqual(recorder.submittedReceipts.count, 3)
    XCTAssertTrue(gate.isPending)
    try await Self.waitUntil("manual refresh diff") { recorder.acquisitionRequests.count == 2 }
    let oldReceipts = recorder.latestReceipts
    _ = render(Self.request(paneID: "working", repoRoot: "/repos/one", isVisible: false))
    recorder.publish(to: coordinator, receipts: oldReceipts)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(recorder.acquisitionRequests.count, 2)
  }

  func testChangesPaneUsesLoadingSurfaceOnlyDuringInitialAcquisition() {
    XCTAssertEqual(
      ChangesPaneRuntimeSurface(presentationState: .loading),
      .loading)
    XCTAssertEqual(
      ChangesPaneRuntimeSurface(presentationState: .refreshing),
      .renderer)
    XCTAssertEqual(
      ChangesPaneRuntimeSurface(presentationState: .ready),
      .renderer)
    XCTAssertEqual(
      ChangesPaneRuntimeSurface(presentationState: .degraded),
      .degraded)
  }

  func testSharedRefreshUsesCurrentVisiblePaneReceiptsAndIndependentModes() async throws {
    let recorder = SharedChangesPaneCompositionRecorder()
    let sessions = ChangesPaneCompositionSessionFactory()
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID, sessionFactory: sessions, documentProvider: provider)
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies)
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })

    _ = render(Self.request(paneID: "working", repoRoot: "/repos/one"))
    _ = render(Self.request(paneID: "staged", repoRoot: "/repos/one", mode: .staged))
    try await Self.waitUntil("two shared demands") { recorder.latestDemands.count == 2 }
    let initialReceipts = recorder.latestReceipts
    XCTAssertTrue(initialReceipts.allSatisfy { $0.paneAcquisitionGeneration > 0 })
    XCTAssertEqual(Set(initialReceipts.map(\.activeSourceMode)), [.workingTree, .staged])

    recorder.publish(to: coordinator, receipts: initialReceipts)
    try await Self.waitUntil("two independent diff acquisitions") {
      recorder.acquisitionRequests.count == 2
    }
    XCTAssertEqual(Set(recorder.acquisitionRequests.map(\.sourceMode)), [.workingTree, .staged])
    XCTAssertEqual(recorder.legacyStatusRefreshCount, 0)

    let acceptedStagedReceipt = try XCTUnwrap(
      initialReceipts.first { $0.paneContentID == PaneContentID("staged") })
    _ = render(
      Self.request(
        paneID: "staged", repoRoot: "/repos/one", mode: .staged, isVisible: false))
    try await Self.waitUntil("hidden pane demand removed") {
      recorder.latestReceipts.map(\.paneContentID) == [PaneContentID("working")]
    }
    recorder.publish(to: coordinator, receipts: recorder.latestReceipts)
    try await Self.waitUntil("visible pane watcher reacquisition") {
      recorder.acquisitionRequests.count == 3
    }
    XCTAssertEqual(recorder.acquisitionRequests.last?.paneContentID, "working")

    _ = render(
      Self.request(
        paneID: "staged", repoRoot: "/repos/one", mode: .staged, isVisible: true))
    // A revealed pane keeps its accepted snapshot and revalidates under the same receipt.
    try await Self.waitUntil("visible pane catch-up demand") {
      recorder.latestDemands.count == 2
        && recorder.latestReceipts.contains(acceptedStagedReceipt)
    }
    recorder.publish(to: coordinator, receipts: recorder.latestReceipts)
    try await Self.waitUntil("visible pane catch-up diff") {
      recorder.acquisitionRequests.count == 5
    }

    let staleStagedReceipt = GitChangesPaneRefreshReceipt(
      paneContentID: acceptedStagedReceipt.paneContentID,
      capturedRepositoryID: acceptedStagedReceipt.capturedRepositoryID,
      paneAcquisitionGeneration: acceptedStagedReceipt.paneAcquisitionGeneration - 1,
      activeSourceMode: .staged)
    recorder.publish(to: coordinator, receipts: [staleStagedReceipt])
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(recorder.acquisitionRequests.count, 5)
    XCTAssertEqual(sessions.sessions.count, 2)
  }

  func testNonWorkingTreeEffectsLeaveVisibleChangesPaneUntouched() async throws {
    let recorder = SharedChangesPaneCompositionRecorder()
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID,
          sessionFactory: ChangesPaneCompositionSessionFactory(),
          documentProvider: provider
        )
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies
    )
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })
    _ = render(Self.request(paneID: "working", repoRoot: "/repos/one"))
    try await Self.waitUntil("initial shared demand") { recorder.latestReceipts.count == 1 }
    recorder.publish(to: coordinator, receipts: recorder.latestReceipts)
    try await Self.waitUntil("initial Changes acquisition") {
      recorder.acquisitionRequests.count == 1
        && coordinator.changesPresentationState(for: "working") == .ready
    }
    let initialReceipt = try XCTUnwrap(recorder.latestReceipts.first)

    let effects: [(GitRepositoryRefreshEffect, Set<GitRepositoryRefreshSlice>)] = [
      (
        GitRefreshRoutingPolicy.effect(
          for: [.stash],
          operationID: GitOperationID("stash-only")
        ),
        [.stash]
      ),
      (
        GitRefreshRoutingPolicy.effect(
          for: [.history],
          operationID: GitOperationID("history-only")
        ),
        [.history]
      ),
      (
        GitRefreshRoutingPolicy.effect(
          for: [],
          operationID: GitOperationID("empty-domains")
        ),
        []
      ),
    ]

    for (effect, requestedSlices) in effects {
      await recorder.bridge.prepareForMutation(
        repositoryID: GitRepositoryID(root: "/repos/one"),
        effect: effect
      )
      recorder.publish(
        to: coordinator,
        receipts: recorder.latestReceipts,
        effect: effect,
        requestedSlices: requestedSlices,
        includesOutcome: false
      )
    }
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(recorder.latestReceipts, [initialReceipt])
    XCTAssertEqual(recorder.acquisitionRequests.count, 1)
    XCTAssertEqual(coordinator.changesPresentationState(for: "working"), .ready)
  }

  func testCapturedStashAcceptsOnlySuccessfulAuthoritativeRefresh() throws {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID,
          sessionFactory: ChangesPaneCompositionSessionFactory(),
          documentProvider: provider
        )
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: ChangesPaneCompositionRecorder().dependencies
    )
    let paneID = PaneContentID("captured-stash")
    _ = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })(
      Self.request(
        paneID: paneID,
        repoRoot: "/repos/one",
        capturedSource: .stash(ref: "stash@{3}", objectID: objectID)
      )
    )
    let refreshed = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/repos/one"),
      displayName: "one",
      stashes: [
        GitStashEntry(
          ref: "stash@{1}",
          index: 1,
          objectID: objectID,
          subject: "same"
        )
      ],
      availability: GitRepositoryAvailability(state: .available)
    )
    let request = GitCoalescedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: refreshed.repositoryID,
        generation: 1
      ),
      requestedSlices: [.stash],
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.stash],
        triggers: [.context],
        requestCount: 1
      ),
      consumerReceipts: [],
      createdAt: Date(),
      ownershipLease: GitRefreshOwnershipLease()
    )
    let refreshRequest = GitRefreshRequest(
      repoRoot: "/repos/one",
      requestID: GitRequestID("stash-refresh"),
      refreshGeneration: 1
    )
    coordinator.publishSharedRefresh(
      GitCoalescedRefreshResult(
        request: request,
        outcome: GitRepositoryRefreshOutcome(
          request: refreshRequest,
          snapshot: refreshed,
          model: nil,
          error: GitContractError(
            code: .commandFailed,
            operationFamily: .refresh,
            diagnosticCode: "failed",
            retrySuitability: .retryable,
            message: "failed"
          )
        )
      ),
      receipts: []
    )
    XCTAssertEqual(
      coordinator.changesContext(for: paneID)?.capturedSource,
      .stash(ref: "stash@{3}", objectID: objectID)
    )

    coordinator.publishSharedRefresh(
      GitCoalescedRefreshResult(
        request: request,
        outcome: GitRepositoryRefreshOutcome(
          request: refreshRequest,
          snapshot: refreshed,
          model: nil,
          error: nil
        )
      ),
      receipts: []
    )
    XCTAssertEqual(
      coordinator.changesContext(for: paneID)?.capturedSource,
      .stash(ref: "stash@{1}", objectID: objectID)
    )
  }

  func testProductionPathKeepsCapturedReposAcrossFocusSourcesAndShowsModeStates() async throws {
    let recorder = ChangesPaneCompositionRecorder()
    let sessionFactory = ChangesPaneCompositionSessionFactory()
    let runtimeStore = DiffRendererRuntimeStore { paneID, provider in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: runtimeStore,
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies)
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })

    _ = render(Self.request(paneID: "repo-one", repoRoot: "/repos/one", mode: .workingTree))
    _ = render(Self.request(paneID: "repo-two", repoRoot: "/repos/two"))
    _ = render(Self.request(paneID: "missing", repoRoot: "/repos/missing"))
    await recorder.waitForRequestCount(2)
    try await Self.waitUntil("mode states") {
      coordinator.changesPresentationState(for: "repo-one") == .ready
        && coordinator.changesPresentationState(for: "repo-two") == .clean
        && coordinator.changesPresentationState(for: "missing") == .unavailable
    }

    XCTAssertEqual(recorder.requests.map(\.repoRoot).sorted(), ["/repos/one", "/repos/two"])
    XCTAssertEqual(
      recorder.requests.first { $0.repoRoot == "/repos/one" }?.sourceMode, .workingTree)

    for source in ["local-terminal", "ssh-terminal", "browser-pane", "git-sidebar"] {
      _ = render(
        Self.request(
          paneID: "repo-one", repoRoot: "/repos/two",
          sourcePaneContentID: PaneContentID(source)))
    }
    coordinator.refreshChangesPane(for: "repo-one")
    await recorder.waitForRequestCount(3)

    XCTAssertEqual(coordinator.changesContext(for: "repo-one")?.repoRoot, "/repos/one")
    XCTAssertEqual(recorder.requests.last?.repoRoot, "/repos/one")
    XCTAssertEqual(coordinator.runtimeCount, 3)
    XCTAssertEqual(sessionFactory.sessions.count, 3)
  }

  func testModeAndRailIntentScheduleDurableContextWithoutLiveAuthority() async throws {
    let persistence = try SessionPersistenceCoordinatorTests.harness()
    persistence.scheduler.runScheduled()
    let existing = try XCTUnwrap(
      persistence.runtime.workspaceTabStore.selectedTab?.paneContents.first)
    let context = ChangesPaneContext(
      repoRoot: "/repos/one",
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: persistence.runtime.workspaceTabStore.selectedTabID,
      sourcePaneContentID: existing.id)
    let pane = PaneContentRecord(
      id: existing.id, displayIndex: existing.displayIndex, kind: .changes,
      changesContext: context, fallbackTitle: "Changes")
    _ = persistence.runtime.workspaceTabStore.replacePaneContent(
      existing.id, with: pane, in: persistence.runtime.workspaceTabStore.selectedTabID)
    let recorder = ChangesPaneCompositionRecorder()
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: persistence.runtime.workspaceStore,
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID, sessionFactory: ChangesPaneCompositionSessionFactory(),
          documentProvider: provider)
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies,
      sessionPersistenceCoordinator: persistence.coordinator)
    _ = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })(
      Self.request(paneID: pane.id, repoRoot: context.repoRoot))
    await recorder.waitForRequestCount(1)

    coordinator.selectChangesPaneMode(.staged, for: pane.id)
    coordinator.toggleChangesPaneRail(for: pane.id)

    XCTAssertGreaterThanOrEqual(persistence.scheduler.scheduleInvocationCount, 2)
    persistence.scheduler.runScheduled()
    let payloads = try persistence.sessionStore.currentSessionRows().paneTabs.map(\.payload)
      .joined()
    XCTAssertTrue(payloads.contains("staged"))
    XCTAssertTrue(payloads.contains("isVisible"))
    XCTAssertFalse(payloads.contains("stage-1"))
    XCTAssertFalse(payloads.contains("pendingOperation"))
  }

  func testPersistedIntentUpdatesRealSurfaceBeforeItsNextRender() async throws {
    let workspaceStore = WorkspaceStore()
    let tabStore = workspaceStore.selectedTabStore
    let tab = try XCTUnwrap(tabStore.selectedTab)
    let originalPane = try XCTUnwrap(tab.paneContents.first)
    let context = ChangesPaneContext(
      repoRoot: "/repos/one",
      sourceWorkspaceID: workspaceStore.selectedWorkspaceID,
      sourceWorkspaceTabID: tab.id,
      sourcePaneContentID: originalPane.id)
    var changesPane = originalPane
    changesPane.kind = .changes
    changesPane.changesContext = context
    XCTAssertEqual(
      tabStore.replacePaneContent(originalPane.id, with: changesPane, in: tab.id),
      .replaced(oldPaneContentID: originalPane.id, newPaneContentID: originalPane.id))
    let currentTab = try XCTUnwrap(tabStore.selectedTab)
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: currentTab.id,
      layoutState: currentTab.layoutState,
      paneContents: currentTab.paneContents,
      reservePane: { _ in fatalError("Unexpected pane reservation") },
      applySnapshot: { _, _ in .applied(currentTab.id) })
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    registry.register(surface, for: currentTab.id)
    let recorder = ChangesPaneCompositionRecorder()
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore,
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID, sessionFactory: ChangesPaneCompositionSessionFactory(),
          documentProvider: provider)
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies,
      bonsplitWorkspaceTabSurfaceRegistry: registry)
    let paneID = try XCTUnwrap(surface.paneID(for: changesPane.id))
    let tabID = try XCTUnwrap(surface.tabID(for: changesPane.id))
    let initialRequest = try XCTUnwrap(surface.renderRequest(for: tabID, in: paneID))
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })
    _ = render(initialRequest)
    await recorder.waitForRequestCount(1)

    coordinator.toggleChangesPaneRail(for: changesPane.id)
    let updatedRequest = try XCTUnwrap(surface.renderRequest(for: tabID, in: paneID))
    XCTAssertEqual(updatedRequest.paneContent.changesContext?.fileRailState.isVisible, true)
    _ = render(updatedRequest)

    XCTAssertEqual(coordinator.changesContext(for: changesPane.id)?.fileRailState.isVisible, true)
    XCTAssertEqual(
      tabStore.selectedTab?.paneContents.first?.changesContext?.fileRailState.isVisible, true)
  }

  func testWebProjectionOwnsVisibleStateAndRoutesCurrentIdentityIntents() async throws {
    let recorder = ChangesPaneCompositionRecorder()
    let sessions = ChangesPaneCompositionSessionFactory()
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID, sessionFactory: sessions, documentProvider: provider)
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies)
    _ = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })(
      Self.request(paneID: "repo-one", repoRoot: "/repos/one"))
    await recorder.waitForRequestCount(1)
    try await Self.waitUntil("initial web projection") {
      sessions.sessions.first?.renderedDocuments.last?.changesPane?.phase == .ready
    }
    let document = try XCTUnwrap(sessions.sessions.first?.renderedDocuments.last)
    let projection = try XCTUnwrap(document.changesPane)
    let identity = try XCTUnwrap(sessions.sessions.first?.renderedIdentities.last)

    XCTAssertEqual(projection.repositoryDisplayLabel, "one")
    XCTAssertFalse(projection.repositoryID.contains("/repos/one"))
    XCTAssertEqual(projection.sourceMode, .workingTree)
    XCTAssertEqual(projection.phase, .ready)
    XCTAssertEqual(
      sessions.sessions.first?.renderedDocuments
        .compactMap(\.changesPane)
        .last(where: { $0.fileRail != nil })?
        .fileRail?.isVisible,
      false)
    XCTAssertEqual(
      coordinator.consumeRendererIntent(
        .selectChangesPaneSourceMode(ChangesPaneSourceModeIntent(mode: .staged)),
        identity: identity),
      true)
    // The fixture's only change is unstaged, so the staged projection is clean.
    try await Self.waitUntil("staged web projection") {
      let projection = sessions.sessions.first?.renderedDocuments.last?.changesPane
      return projection?.phase == .clean && projection?.sourceMode == .staged
    }
    let updatedIdentity = try XCTUnwrap(sessions.sessions.first?.renderedIdentities.last)
    XCTAssertEqual(
      coordinator.consumeRendererIntent(
        .setChangesPaneFileRailVisibility(
          ChangesPaneFileRailVisibilityIntent(isVisible: true)),
        identity: updatedIdentity),
      true)
    XCTAssertEqual(coordinator.changesContext(for: "repo-one")?.diffMode, .staged)
    XCTAssertEqual(
      coordinator.changesContext(for: "repo-one")?.fileRailState.isVisible, true)

    let staleIdentity = DiffRendererIdentity(
      requestID: "stale", paneID: updatedIdentity.paneID,
      documentID: updatedIdentity.documentID, generation: updatedIdentity.generation)
    XCTAssertEqual(
      coordinator.consumeRendererIntent(.refreshChangesPane, identity: staleIdentity), false)
  }

  func testReconcileReleasesOnlyClosedChangesPaneRuntime() async throws {
    let workspaceStore = WorkspaceStore()
    let tabStore = workspaceStore.selectedTabStore
    let tabID = tabStore.selectedTabID
    let context = ChangesPaneContext(
      repoRoot: "/repos/one",
      sourceWorkspaceID: workspaceStore.selectedWorkspaceID,
      sourceWorkspaceTabID: tabID,
      sourcePaneContentID: try XCTUnwrap(tabStore.selectedTab?.paneContents.first?.id))
    guard
      case .created(let paneID) = tabStore.createOrFocusChangesPane(
        context: context, in: tabID)
    else { return XCTFail("Expected a Changes pane") }
    let recorder = ChangesPaneCompositionRecorder()
    let sessions = ChangesPaneCompositionSessionFactory()
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore,
      runtimeStore: DiffRendererRuntimeStore { paneID, provider in
        DiffRendererRuntimeHandle(
          paneID: paneID, sessionFactory: sessions, documentProvider: provider)
      },
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies)
    _ = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })(
      Self.request(paneID: paneID, repoRoot: context.repoRoot))
    await recorder.waitForRequestCount(1)
    try await Self.waitUntil("runtime creation") { coordinator.runtimeCount == 1 }

    guard case .closed(let closedPaneID, _) = tabStore.closePaneContent(paneID, in: tabID)
    else { return XCTFail("Expected Changes pane close") }
    XCTAssertEqual(closedPaneID, paneID)
    coordinator.scheduleReconcile()
    try await Self.waitUntil("runtime release") { coordinator.runtimeCount == 0 }
    try await Self.waitUntil("session release") { sessions.sessions.first?.releaseCount == 1 }

    XCTAssertEqual(sessions.sessions.count, 1)
    XCTAssertEqual(sessions.sessions.first?.releaseCount, 1)
  }

  func testMovingChangesPanePreservesRuntimeModelHandleAndCapturedRepository() async throws {
    let workspaceStore = WorkspaceStore()
    let tabStore = workspaceStore.selectedTabStore
    let tabID = tabStore.selectedTabID
    let sourcePaneID = try XCTUnwrap(tabStore.selectedTab?.paneContents.first?.id)
    let context = ChangesPaneContext(
      repoRoot: "/repos/one",
      sourceWorkspaceID: workspaceStore.selectedWorkspaceID,
      sourceWorkspaceTabID: tabID,
      sourcePaneContentID: sourcePaneID)
    guard case .created(let paneID) = tabStore.createOrFocusChangesPane(context: context, in: tabID)
    else { return XCTFail("Expected a Changes pane") }
    let recorder = ChangesPaneCompositionRecorder()
    let sessions = ChangesPaneCompositionSessionFactory()
    let runtimeStore = DiffRendererRuntimeStore { paneID, provider in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessions, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore,
      runtimeStore: runtimeStore,
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies)
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })
    _ = render(Self.request(paneID: paneID, repoRoot: context.repoRoot))
    await recorder.waitForRequestCount(1)
    try await Self.waitUntil("moving pane initial state") {
      coordinator.changesPresentationState(for: paneID) == .ready
    }
    let originalHandle = try XCTUnwrap(runtimeStore.handle(for: paneID.rawValue))
    XCTAssertEqual(
      tabStore.applyBonsplitLayoutSnapshot(
        SessionRestoreFixture.layoutState(
          paneIDs: [sourcePaneID, paneID], slotIDs: ["source-slot", "changes-slot"]),
        to: tabID),
      .applied(tabID))
    let slotRecords = try XCTUnwrap(tabStore.selectedTab).layoutState.slotRecords
    let targetSlotID = try XCTUnwrap(
      slotRecords.filter { !$0.contentIDs.contains(paneID) }.first?.id)

    XCTAssertEqual(
      tabStore.movePaneContent(paneID, to: targetSlotID, in: tabID),
      .moved(
        paneContentID: paneID, targetSlotID: targetSlotID))
    _ = render(Self.request(paneID: paneID, repoRoot: "/repos/two"))

    XCTAssertTrue(runtimeStore.handle(for: paneID.rawValue) === originalHandle)
    XCTAssertEqual(coordinator.changesContext(for: paneID)?.repoRoot, "/repos/one")
    XCTAssertEqual(recorder.requests.count, 1)
    XCTAssertEqual(sessions.sessions.count, 1)
  }

  func testCoordinatorRealizesAndCancelsChangesFocusThroughRuntimeHandle() async throws {
    let recorder = ChangesPaneCompositionRecorder()
    let sessions = ChangesPaneCompositionSessionFactory()
    let runtimeStore = DiffRendererRuntimeStore { paneID, provider in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessions, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: runtimeStore,
      documentProviderFactory: nil,
      changesRuntimeDependencies: recorder.dependencies)
    let paneID = PaneContentID("repo-one")
    _ = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })(
      Self.request(paneID: paneID, repoRoot: "/repos/one"))
    await recorder.waitForRequestCount(1)
    try await Self.waitUntil("focus realization initial state") {
      coordinator.changesPresentationState(for: paneID) == .ready
    }
    let session = try XCTUnwrap(sessions.sessions.first)
    let window = NSWindow()
    window.contentView = NSView()
    window.contentView?.addSubview(session.hostView)
    let windowID = String(window.windowNumber)

    XCTAssertTrue(coordinator.realizeFocus(for: paneID, intendedWindowID: windowID))
    XCTAssertTrue(coordinator.isFocusRealized(for: paneID, intendedWindowID: windowID))
    XCTAssertEqual(session.focusCount, 1)

    coordinator.cancelPendingFocus()

    XCTAssertFalse(coordinator.isFocusRealized(for: paneID, intendedWindowID: windowID))
  }

  private static func request(
    paneID: PaneContentID,
    repoRoot: String,
    sourcePaneContentID: PaneContentID = "terminal",
    mode: ChangesPaneDiffMode = .workingTree,
    capturedSource: CapturedDiffSource? = nil,
    isVisible: Bool = true
  ) -> PaneContentRenderRequest {
    let context = ChangesPaneContext(
      repoRoot: repoRoot,
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab",
      sourcePaneContentID: sourcePaneContentID,
      diffMode: mode,
      capturedSource: capturedSource)
    return PaneContentRenderRequest(
      paneContentID: paneID,
      displayIndex: 1,
      title: "Changes",
      kind: .changes,
      paneContent: PaneContentRecord(
        id: paneID, displayIndex: 1, kind: .changes,
        changesContext: context, fallbackTitle: "Changes"),
      isVisible: isVisible,
      isKeyboardFocused: true)
  }

  private static func waitUntil(
    _ label: String,
    _ predicate: @escaping @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !predicate(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    guard predicate() else {
      throw ChangesPaneCompositionTestError.timedOut(label)
    }
  }
}

private enum ChangesPaneCompositionTestError: Error {
  case timedOut(String)
}

@MainActor
private final class SharedChangesPaneCompositionRecorder {
  let bridge = ChangesPaneSharedRefreshBridge()
  var reconcileDemands: ChangesPaneRuntimeDependencies.ReconcileSharedDemands?
  var submitRefresh: ChangesPaneRuntimeDependencies.SubmitSharedRefresh?
  var submittedReceipts: [Set<GitRefreshConsumerReceipt>] = []
  var publishesSubmissions = false
  private(set) var latestDemands: Set<GitRepositoryDemand> = []
  private(set) var acquisitionRequests: [GitChangesDiffRequest] = []
  private(set) var legacyStatusRefreshCount = 0

  var latestReceipts: [GitChangesPaneRefreshReceipt] {
    latestDemands.compactMap {
      guard case .changesPane(let receipt) = $0.source else { return nil }
      return receipt
    }.sorted { $0.paneContentID.rawValue < $1.paneContentID.rawValue }
  }

  var dependencies: ChangesPaneRuntimeDependencies {
    ChangesPaneRuntimeDependencies(
      refreshStatus: { [weak self] repoRoot, _ in
        await MainActor.run { self?.legacyStatusRefreshCount += 1 }
        return Self.repositorySnapshot(repoRoot: repoRoot)
      },
      acquireDiff: { [weak self] request in
        await MainActor.run { self?.acquisitionRequests.append(request) }
        return ChangesPaneCompositionRecorder.snapshot(request)
      },
      mutateFile: { _, _, _ in GitOperationCompletion(refreshDomains: [.status]) },
      sharedRefreshBridge: bridge,
      reconcileSharedDemands: { [weak self] demands, catchUp in
        self?.latestDemands = demands
        await self?.reconcileDemands?(demands, catchUp)
      },
      submitSharedRefresh: { [weak self] repositoryID, effect, receipts in
        await self?.submitRefresh?(repositoryID, effect, receipts)
      })
  }

  func publish(
    to coordinator: DiffRuntimeCoordinator,
    receipts: [GitChangesPaneRefreshReceipt],
    effect: GitRepositoryRefreshEffect = GitRepositoryRefreshEffect(
      repositorySlices: [.workingTree],
      invalidatesActiveDiffs: true,
      triggers: [.watcher],
      eventCount: 1
    ),
    requestedSlices: Set<GitRepositoryRefreshSlice> = [.workingTree],
    includesOutcome: Bool = true
  ) {
    let repositoryID = GitRepositoryID(root: "/repos/one")
    let consumerReceipts = Set(receipts.map(GitRefreshConsumerReceipt.changesPane))
    let request = GitCoalescedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: repositoryID,
        generation: acquisitionRequests.count + 1),
      requestedSlices: requestedSlices,
      effect: effect,
      consumerReceipts: consumerReceipts,
      createdAt: Date(),
      ownershipLease: GitRefreshOwnershipLease())
    let outcome =
      includesOutcome
      ? GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: repositoryID.root,
          requestID: GitRequestID("shared-\(acquisitionRequests.count + 1)"),
          refreshGeneration: acquisitionRequests.count + 1),
        snapshot: Self.repositorySnapshot(repoRoot: repositoryID.root),
        model: nil,
        error: nil)
      : nil
    coordinator.publishSharedRefresh(
      GitCoalescedRefreshResult(request: request, outcome: outcome),
      receipts: consumerReceipts)
  }

  nonisolated private static func repositorySnapshot(
    repoRoot: String
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: "one",
      workingTree: GitWorkingTreeSnapshot(
        changedFiles: [
          GitChangedFile(path: "One.swift", status: .modified, unstagedState: .modified)
        ]),
      availability: GitRepositoryAvailability(state: .available))
  }
}

@MainActor
private final class ChangesPaneCompositionRecorder {
  private(set) var requests: [GitChangesDiffRequest] = []

  var dependencies: ChangesPaneRuntimeDependencies {
    ChangesPaneRuntimeDependencies(
      refreshStatus: { repoRoot, _ in
        let unavailable = repoRoot == "/repos/missing"
        let files =
          repoRoot == "/repos/one"
          ? [GitChangedFile(path: "One.swift", status: .modified, unstagedState: .modified)] : []
        return GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: repoRoot),
          displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
          workingTree: GitWorkingTreeSnapshot(changedFiles: files),
          availability: GitRepositoryAvailability(
            state: unavailable ? .unavailable : .available))
      },
      acquireDiff: { [weak self] request in
        await MainActor.run { self?.requests.append(request) }
        return Self.snapshot(request)
      },
      mutateFile: { _, _, _ in GitOperationCompletion(refreshDomains: [.status]) })
  }

  func waitForRequestCount(_ count: Int) async {
    while requests.count < count { await Task.yield() }
  }

  nonisolated fileprivate static func snapshot(
    _ request: GitChangesDiffRequest
  ) -> GitChangesDiffSnapshot {
    let rows = request.workingTree.changedFiles.enumerated().map { index, file in
      try! DiffFileRailRow(
        rowID: "row-\(index)",
        path: RepositoryRelativePath(rawValue: file.path)!,
        status: .modified,
        stagedState: .unstaged,
        additions: 1,
        deletions: 0,
        isConflicted: false,
        isPending: false,
        contentState: .current,
        stageActionID: nil,
        unstageActionID: nil)
    }
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "git-changes",
      generation: request.generation,
      files: [],
      summary: DiffDocumentSummary(filesChanged: rows.count, additions: rows.count, deletions: 0),
      renderPolicy: GitChangesDiffService.defaultRenderPolicy,
      capabilities: .disabled,
      fileRail: try! DiffFileRailSnapshot(rows: rows))
    return GitChangesDiffSnapshot(
      repoRoot: request.repoRoot,
      sourceMode: request.sourceMode,
      requestID: request.requestID,
      statusIdentity: request.statusIdentity,
      classification: .complete,
      document: document,
      fileActionsByID: [:])
  }
}

@MainActor
private final class ChangesPaneCompositionSessionFactory: DiffRendererRuntimeSessionCreating {
  private(set) var sessions: [ChangesPaneCompositionSession] = []

  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    let session = ChangesPaneCompositionSession()
    sessions.append(session)
    return session
  }
}

@MainActor
private final class ChangesPaneCompositionSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?
  private(set) var releaseCount = 0
  private(set) var renderedDocuments: [DiffDocument] = []
  private(set) var renderedIdentities: [DiffRendererIdentity] = []
  private(set) var focusCount = 0

  func render(_ document: DiffDocument, identity: DiffRendererIdentity) async throws {
    renderedDocuments.append(document)
    renderedIdentities.append(identity)
  }
  func updateChangesPane(_ document: DiffDocument) async throws {
    renderedDocuments.append(document)
  }
  func setVisible(_: Bool) {}
  func focus() -> DiffRendererFocusOutcome {
    focusCount += 1
    return .focused
  }
  func release() async { releaseCount += 1 }
}

@MainActor
private final class ChangesPaneWatchInstallationGate {
  private(set) var entered = false
  private var continuations: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false
  var isPending: Bool { !continuations.isEmpty }

  func wait() async {
    entered = true
    guard !isOpen else { return }
    await withCheckedContinuation { continuations.append($0) }
  }

  func open() {
    isOpen = true
    let pending = continuations
    continuations.removeAll()
    pending.forEach { $0.resume() }
  }
}

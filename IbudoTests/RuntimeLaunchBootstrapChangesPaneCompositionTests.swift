import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapChangesPaneCompositionTests: XCTestCase {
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
    try await Self.waitUntil("staged web projection") {
      let projection = sessions.sessions.first?.renderedDocuments.last?.changesPane
      return projection?.phase == .ready && projection?.sourceMode == .staged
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
    mode: ChangesPaneDiffMode = .workingTree
  ) -> PaneContentRenderRequest {
    let context = ChangesPaneContext(
      repoRoot: repoRoot,
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab",
      sourcePaneContentID: sourcePaneContentID,
      diffMode: mode)
    return PaneContentRenderRequest(
      paneContentID: paneID,
      displayIndex: 1,
      title: "Changes",
      kind: .changes,
      paneContent: PaneContentRecord(
        id: paneID, displayIndex: 1, kind: .changes,
        changesContext: context, fallbackTitle: "Changes"),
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
      mutateFile: { _, _, _ in })
  }

  func waitForRequestCount(_ count: Int) async {
    while requests.count < count { await Task.yield() }
  }

  nonisolated private static func snapshot(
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

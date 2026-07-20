import AppKit
import Combine
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapDiffRendererTests: XCTestCase {
  func testUnavailableProviderReturnsReadableSourceNeutralDocumentWithoutAcquiringGit() async throws
  {
    let request = DiffDocumentRequest(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "opaque-document-1",
      generation: 0
    )

    let operation = UnavailableDiffDocumentProvider().beginDocumentRequest(request)
    XCTAssertTrue(operation.isComplete)
    let result = try await operation.value()

    XCTAssertEqual(result.request, request)
    let document = try XCTUnwrap(result.document)
    XCTAssertNil(result.failure)
    XCTAssertEqual(document.documentID, request.documentID)
    XCTAssertEqual(document.generation, request.generation)
    XCTAssertEqual(document.sourceKey, "unavailable")
    XCTAssertEqual(document.files.count, 1)
    XCTAssertEqual(document.files[0].sizeClass, .unrenderable)
    guard case .unavailable(let reason)? = document.files[0].fallback else {
      return XCTFail("Expected an unavailable fallback")
    }
    XCTAssertFalse(reason.isEmpty)
    XCTAssertLessThanOrEqual(reason.utf8.count, 256)
  }

  func testInjectedDocumentRendersThroughDedicatedCoordinatorAndReusesHandle() async throws {
    let provider = DiffRendererFixtureProvider(document: Self.document())
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let runtimeStore = DiffRendererRuntimeStore { paneID in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: runtimeStore,
      documentProvider: provider
    )
    let request = Self.renderRequest()
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })

    _ = render(request)
    _ = render(request)

    for _ in 0..<100 where coordinator.state(for: "pane-1") != .ready {
      await Task.yield()
    }
    XCTAssertEqual(coordinator.state(for: "pane-1"), .ready)
    XCTAssertEqual(coordinator.runtimeCount, 1)
    let providerRequestCount = await provider.requestCount
    XCTAssertEqual(providerRequestCount, 1)
    let providerRequest = try XCTUnwrap(provider.lastRequest)
    XCTAssertFalse(providerRequest.documentID.hasPrefix("/"))
    XCTAssertEqual(providerRequest.documentID, Self.document().documentID)
    XCTAssertEqual(sessionFactory.session.renderedDocuments, [Self.document()])
  }

  func testCapturedChangesContextCreatesPaneScopedProvidersAndRestoreUpdatesReuseThem() async {
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let providerFactory = ChangesProviderFactoryRecorder()
    let runtimeStore = DiffRendererRuntimeStore { paneID, provider in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(), runtimeStore: runtimeStore,
      documentProviderFactory: providerFactory.makeProvider)
    let firstContext = ChangesPaneContext(
      repoRoot: "/workspace/one",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "terminal-1",
      openedFromPanelMode: .git,
      selectedFile: "Sources/One.swift",
      diffMode: .workingTreeCombined,
      displayMode: .unified,
      rendererRestoreState: ChangesPaneRendererRestoreState(values: ["focused_file": "one"]))
    let secondContext = ChangesPaneContext(
      repoRoot: "/workspace/two",
      sourceWorkspaceID: "workspace-2",
      sourceWorkspaceTabID: "tab-2",
      sourcePaneContentID: "terminal-2",
      selectedFile: "Sources/Two.swift")
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })

    _ = render(Self.renderRequest(paneID: "pane-1", context: firstContext))
    _ = render(
      Self.renderRequest(
        paneID: "pane-1",
        context: ChangesPaneContext(
          repoRoot: firstContext.repoRoot,
          sourceWorkspaceID: firstContext.sourceWorkspaceID,
          sourceWorkspaceTabID: firstContext.sourceWorkspaceTabID,
          sourcePaneContentID: firstContext.sourcePaneContentID,
          selectedFile: firstContext.selectedFile,
          rendererRestoreState: ChangesPaneRendererRestoreState(values: ["focused_file": "later"])))
    )
    _ = render(Self.renderRequest(paneID: "pane-2", context: secondContext))

    for _ in 0..<100 where coordinator.state(for: "pane-2") != .ready { await Task.yield() }
    XCTAssertEqual(providerFactory.contexts, [firstContext, secondContext])
    XCTAssertEqual(runtimeStore.count, 2)
    XCTAssertEqual(providerFactory.providers.map(\.requestCount), [1, 1])
  }

  func testKeptAliveRenderRequestsDriveVisibilityThroughOneRuntimeHandle() async {
    let provider = DiffRendererFixtureProvider(document: Self.document())
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let runtimeStore = DiffRendererRuntimeStore { paneID in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(), runtimeStore: runtimeStore, documentProvider: provider)
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })

    let hiddenView = render(Self.renderRequest(isVisible: false))
    for _ in 0..<100 where coordinator.state(for: "pane-1") != .ready { await Task.yield() }
    let visibleView = render(Self.renderRequest(isVisible: true))
    _ = [hiddenView, visibleView]

    XCTAssertEqual(coordinator.runtimeCount, 1)
    XCTAssertEqual(sessionFactory.sessions.count, 1)
    XCTAssertEqual(sessionFactory.session.visibility, [false, true])
  }

  func testPaneModelCoalescesRetryAndIgnoresLateCompletionAfterCancel() async throws {
    let document = Self.document()
    let provider = SuspendedDiffRendererProvider()
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1",
      sessionFactory: sessionFactory,
      documentProvider: provider
    )
    let request = DiffDocumentRequest(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: document.documentID,
      generation: document.generation
    )
    try await handle.render(document, requestID: request.requestID)
    let model = DiffRuntimePaneModel(
      handle: handle,
      request: request,
      persistedRestoreState: ChangesPaneRendererRestoreState()
    )
    let stableHost = model.hostView

    for _ in 0..<20 { model.retry() }

    XCTAssertEqual(model.state, .recovering)
    XCTAssertTrue(model.hostView === stableHost)
    await provider.waitForRequestCount(1)
    let requestCount = await provider.currentRequestCount()
    XCTAssertEqual(requestCount, 1)
    let operation = try XCTUnwrap(provider.latestOperation())

    model.cancel()
    await handle.release()
    for _ in 0..<20 { await Task.yield() }

    XCTAssertTrue(operation.isComplete)
    XCTAssertEqual(model.state, .recovering)
    XCTAssertTrue(model.hostView === stableHost)
    XCTAssertEqual(sessionFactory.session.releaseCount, 1)
  }

  func testPaneModelAllowsOneNewRetryAfterEachFailureAndSuccess() async throws {
    let document = Self.document()
    let provider = SuspendedDiffRendererProvider()
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1",
      sessionFactory: sessionFactory,
      documentProvider: provider
    )
    let request = DiffDocumentRequest(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: document.documentID,
      generation: document.generation
    )
    try await handle.render(document, requestID: request.requestID)
    let model = DiffRuntimePaneModel(
      handle: handle,
      request: request,
      persistedRestoreState: ChangesPaneRendererRestoreState()
    )
    var degradedPublicationCount = 0
    let stateObservation = model.$state.sink { state in
      if state == .degraded { degradedPublicationCount += 1 }
    }

    model.retry()
    await provider.waitForRequestCount(1)
    await provider.resumeNext(
      with: DiffDocumentResult(request: request, document: nil, failure: .unavailable))
    while model.state != .degraded { await Task.yield() }
    XCTAssertEqual(degradedPublicationCount, 1)

    for _ in 0..<20 { model.retry() }
    await provider.waitForRequestCount(2)
    XCTAssertEqual(model.state, .recovering)
    sessionFactory.suspendNextCreatedSessionRender = true
    await provider.resumeNext(
      with: DiffDocumentResult(request: request, document: document, failure: nil))
    await sessionFactory.waitForSessionCount(2)
    let replacement = sessionFactory.sessions[1]
    await replacement.waitUntilRenderSuspends()

    for _ in 0..<20 { model.retry() }
    let suspendedRequestCount = await provider.currentRequestCount()
    XCTAssertEqual(suspendedRequestCount, 2)
    XCTAssertEqual(model.state, .recovering)
    replacement.resumeRender()
    while model.state != .ready { await Task.yield() }

    for _ in 0..<20 { model.retry() }
    await provider.waitForRequestCount(3)
    let completedRequestCount = await provider.currentRequestCount()
    XCTAssertEqual(completedRequestCount, 3)
    await provider.resumeNext(
      with: DiffDocumentResult(request: request, document: nil, failure: .unavailable))
    while model.state != .degraded { await Task.yield() }
    XCTAssertEqual(degradedPublicationCount, 2)
    stateObservation.cancel()
  }

  func testPaneModelDeinitCancelsRetryAndRejectsLateCompletion() async throws {
    let document = Self.document()
    let provider = SuspendedDiffRendererProvider()
    let sessionFactory = DiffRendererFixtureSessionFactory()
    var handle: DiffRendererRuntimeHandle? = DiffRendererRuntimeHandle(
      paneID: "pane-1",
      sessionFactory: sessionFactory,
      documentProvider: provider
    )
    let request = DiffDocumentRequest(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: document.documentID,
      generation: document.generation
    )
    try await handle?.render(document, requestID: request.requestID)
    var model: DiffRuntimePaneModel? = DiffRuntimePaneModel(
      handle: try XCTUnwrap(handle),
      request: request,
      persistedRestoreState: ChangesPaneRendererRestoreState()
    )
    weak var weakModel = model
    weak var weakHandle = handle
    model?.retry()
    await provider.waitForRequestCount(1)
    let operation = try XCTUnwrap(provider.latestOperation())

    model = nil
    XCTAssertNil(weakModel)
    await handle?.release()
    handle = nil
    for _ in 0..<20 { await Task.yield() }

    XCTAssertTrue(operation.isComplete)
    XCTAssertNil(weakHandle)
    XCTAssertEqual(sessionFactory.session.releaseCount, 1)
  }

  func testPersistedRestoreHintsAreValidatedDeliveredOnceAndDoNotChangePaneIdentity() async {
    let document = Self.documentWithAnchors()
    let provider = DiffRendererFixtureProvider(document: document)
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let runtimeStore = DiffRendererRuntimeStore { paneID in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: WorkspaceStore(),
      runtimeStore: runtimeStore,
      documentProvider: provider
    )
    let validHints = ChangesPaneRendererRestoreState(values: [
      "focused_file": "file-1",
      "focused_hunk": "hunk-1",
      "focused_line": "line-1",
      "selection_start_file": "file-1",
      "selection_start_line": "line-1",
      "selection_start_side": "old",
      "selection_start_offset": "2",
      "selection_end_file": "file-1",
      "selection_end_line": "line-2",
      "selection_end_side": "new",
      "selection_end_offset": "3",
    ])
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })

    _ = render(Self.renderRequest(restoreState: validHints))
    for _ in 0..<100 where coordinator.state(for: "pane-1") != .ready { await Task.yield() }

    XCTAssertEqual(sessionFactory.session.events, ["render", "restore"])
    XCTAssertEqual(
      sessionFactory.session.restoredHints,
      [
        DiffRestoreHints(
          focusedTarget: DiffFocusedTargetAnchor(
            fileID: "file-1", hunkID: "hunk-1", lineID: "line-1"),
          selection: DiffSelectionAnchor(
            start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 2),
            end: DiffLineAnchor(fileID: "file-1", lineID: "line-2", side: .new, offset: 3)
          )
        )
      ]
    )

    _ = render(
      Self.renderRequest(
        restoreState: ChangesPaneRendererRestoreState(values: ["focused_file": "changed"])))
    await Task.yield()
    XCTAssertEqual(coordinator.runtimeCount, 1)
    XCTAssertEqual(sessionFactory.session.events, ["render", "restore"])

    _ = render(
      Self.renderRequest(
        paneID: "pane-invalid",
        restoreState: ChangesPaneRendererRestoreState(values: [
          "focused_file": "missing-file",
          "focused_hunk": "missing-hunk",
          "focused_line": "missing-line",
          "selection_start_file": "file-1",
          "selection_start_line": "line-1",
          "selection_start_side": "old",
          "selection_start_offset": "999",
          "selection_end_file": "file-1",
          "selection_end_line": "missing-line",
          "selection_end_side": "new",
          "selection_end_offset": "0",
        ])))
    await sessionFactory.waitForSessionCount(2)
    while coordinator.state(for: "pane-invalid") != .ready { await Task.yield() }
    let invalidSession = sessionFactory.sessions[1]
    XCTAssertEqual(invalidSession.events, ["render"])
    XCTAssertTrue(invalidSession.restoredHints.isEmpty)
  }

  func testCoordinatorCommitsValidatedLiveHintsWithoutRequestingAnotherDocument() async throws {
    let document = Self.documentWithAnchors()
    let provider = DiffRendererFixtureProvider(document: document)
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let workspaceStore = WorkspaceStore()
    let tab = try XCTUnwrap(workspaceStore.selectedTabStore.selectedTab)
    let originalPane = try XCTUnwrap(tab.paneContents.first)
    let request = Self.renderRequest(paneID: originalPane.id)
    XCTAssertEqual(
      workspaceStore.selectedTabStore.replacePaneContent(
        originalPane.id, with: request.paneContent, in: tab.id),
      .replaced(oldPaneContentID: originalPane.id, newPaneContentID: originalPane.id)
    )
    let runtimeStore = DiffRendererRuntimeStore { paneID in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore, runtimeStore: runtimeStore, documentProvider: provider)
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })
    _ = render(request)
    for _ in 0..<100 where coordinator.state(for: originalPane.id) != .ready {
      await Task.yield()
    }
    sessionFactory.session.latestRestoreHints = DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(
        fileID: "file-1", hunkID: "hunk-1", lineID: "line-1"),
      selection: DiffSelectionAnchor(
        start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 1),
        end: DiffLineAnchor(fileID: "file-1", lineID: "line-2", side: .new, offset: 2)
      )
    )

    await coordinator.commitRestoreHints()

    let persistedPane = try XCTUnwrap(
      workspaceStore.selectedTabStore.selectedTab?.paneContents.first)
    XCTAssertEqual(
      persistedPane.changesContext?.rendererRestoreState.values["focused_file"], "file-1")
    XCTAssertEqual(
      persistedPane.changesContext?.rendererRestoreState.values["selection_end_offset"], "2")
    let providerRequestCount = await provider.requestCount
    XCTAssertEqual(providerRequestCount, 1)
  }

  func testCoordinatorDiscardsSupersededHintSnapshotBeforeTerminationCommit() async throws {
    let document = Self.documentWithAnchors()
    let provider = DiffRendererFixtureProvider(document: document)
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let workspaceStore = WorkspaceStore()
    let tab = try XCTUnwrap(workspaceStore.selectedTabStore.selectedTab)
    let originalPane = try XCTUnwrap(tab.paneContents.first)
    let request = Self.renderRequest(paneID: originalPane.id)
    XCTAssertEqual(
      workspaceStore.selectedTabStore.replacePaneContent(
        originalPane.id, with: request.paneContent, in: tab.id),
      .replaced(oldPaneContentID: originalPane.id, newPaneContentID: originalPane.id)
    )
    let runtimeStore = DiffRendererRuntimeStore { paneID in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore, runtimeStore: runtimeStore, documentProvider: provider)
    _ = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })(request)
    for _ in 0..<100 where coordinator.state(for: originalPane.id) != .ready {
      await Task.yield()
    }
    let oldHints = Self.restoreHints(startOffset: 0)
    let newHints = Self.restoreHints(startOffset: 2)
    sessionFactory.session.latestRestoreHints = oldHints
    sessionFactory.session.suspendNextRestoreHints()
    let staleCommit = Task { await coordinator.commitRestoreHints() }
    await sessionFactory.session.waitUntilRestoreHintsSuspends()
    sessionFactory.session.latestRestoreHints = newHints
    let handle = try XCTUnwrap(runtimeStore.handle(for: originalPane.id.rawValue))

    try await handle.render(
      Self.documentWithAnchors(generation: 1), requestID: "request-current")
    coordinator.beginTermination()
    await coordinator.commitRestoreHints()
    sessionFactory.session.resumeRestoreHints()
    await staleCommit.value

    let persistedPane = try XCTUnwrap(
      workspaceStore.selectedTabStore.selectedTab?.paneContents.first)
    XCTAssertEqual(
      persistedPane.changesContext?.rendererRestoreState.values["selection_start_offset"], "2")
  }

  func testTerminationCommitsThenFlushesThenReleasesOnceAndIgnoresLateHints() async {
    let hints = DiffTerminationHintState(
      latest: ["focused_file": "file-1", "selection_start_offset": "12"])
    let events = DiffTerminationEventRecorder()
    let commitGate = DiffTerminationGate()
    let flushGate = DiffTerminationGate()
    let sequence = DiffRuntimeTerminationSequence(
      commitRestoreHints: {
        await events.append("commit.started")
        let captured = await hints.latest
        await commitGate.enterAndWait()
        await hints.persist(captured)
        await events.append("commit.completed")
      },
      flushPersistence: {
        await events.append("flush.started")
        await flushGate.enterAndWait()
        await events.append("flush.completed")
      },
      releaseRuntimes: {
        await events.append("release")
      }
    )

    let first = sequence.run()
    let operationID = sequence.operationID
    let second = sequence.run()

    XCTAssertEqual(sequence.operationID, operationID)
    await commitGate.waitUntilEntered()
    await hints.updateLatest(["focused_file": "late-file", "content": "secret diff"])
    let commitStartedEvents = await events.snapshot()
    XCTAssertEqual(commitStartedEvents, ["commit.started"])
    await commitGate.open()
    await flushGate.waitUntilEntered()
    let persistedHints = await hints.persisted
    XCTAssertEqual(
      persistedHints,
      ["focused_file": "file-1", "selection_start_offset": "12"]
    )
    let flushStartedEvents = await events.snapshot()
    XCTAssertEqual(
      flushStartedEvents,
      ["commit.started", "commit.completed", "flush.started"]
    )
    await flushGate.open()
    await first.value
    await second.value

    let completedEvents = await events.snapshot()
    XCTAssertEqual(
      completedEvents,
      ["commit.started", "commit.completed", "flush.started", "flush.completed", "release"]
    )
  }

  func testTerminationReleasesOnceWhenCommitAndFlushFail() async {
    let events = DiffTerminationEventRecorder()
    let sequence = DiffRuntimeTerminationSequence(
      commitRestoreHints: {
        await events.append("commit.failed")
        throw DiffTerminationFailure.expected
      },
      flushPersistence: {
        await events.append("flush.failed")
        throw DiffTerminationFailure.expected
      },
      releaseRuntimes: {
        await events.append("release")
      }
    )

    let first = sequence.run()
    let second = sequence.run()
    await first.value
    await second.value

    let completedEvents = await events.snapshot()
    XCTAssertEqual(completedEvents, ["commit.failed", "flush.failed", "release"])
  }

  func testAppDelegateDefersTerminationUntilSharedSequenceCompletesAndRepliesOnce() async {
    _ = NSApplication.shared
    let events = DiffTerminationEventRecorder()
    let commitGate = DiffTerminationGate()
    let flushGate = DiffTerminationGate()
    let replies = DiffTerminationReplyRecorder()
    let sequence = DiffRuntimeTerminationSequence(
      commitRestoreHints: {
        await events.append("commit.started")
        await commitGate.enterAndWait()
        await events.append("commit.completed")
      },
      flushPersistence: {
        await events.append("flush.started")
        await flushGate.enterAndWait()
        await events.append("flush.completed")
      },
      releaseRuntimes: { await events.append("release") }
    )
    let appDelegate = AppDelegate(
      recorder: DiffTerminationLifecycleRecorder(),
      shouldActivateApplication: { false },
      activateApplication: {},
      configureMainMenu: {},
      replyToApplicationShouldTerminate: { allowed in replies.record(allowed) }
    )
    appDelegate.onApplicationShouldTerminate = { sequence.run() }

    XCTAssertEqual(
      appDelegate.applicationShouldTerminate(NSApplication.shared),
      NSApplication.TerminateReply.terminateLater)
    XCTAssertEqual(
      appDelegate.applicationShouldTerminate(NSApplication.shared),
      NSApplication.TerminateReply.terminateLater)
    await commitGate.waitUntilEntered()
    XCTAssertEqual(replies.values, [])
    await commitGate.open()
    await flushGate.waitUntilEntered()
    let flushStartedEvents = await events.snapshot()
    XCTAssertEqual(flushStartedEvents, ["commit.started", "commit.completed", "flush.started"])
    XCTAssertEqual(replies.values, [])
    await flushGate.open()
    for _ in 0..<100 where replies.values.isEmpty { await Task.yield() }

    let completedEvents = await events.snapshot()
    XCTAssertEqual(
      completedEvents,
      ["commit.started", "commit.completed", "flush.started", "flush.completed", "release"])
    XCTAssertEqual(replies.values, [true])
    XCTAssertEqual(
      appDelegate.applicationShouldTerminate(NSApplication.shared),
      NSApplication.TerminateReply.terminateLater)
    XCTAssertEqual(replies.values, [true])
  }

  func testAppDelegateRepliesAfterTerminationFailureStillReleases() async {
    _ = NSApplication.shared
    let events = DiffTerminationEventRecorder()
    let replies = DiffTerminationReplyRecorder()
    let sequence = DiffRuntimeTerminationSequence(
      commitRestoreHints: { throw DiffTerminationFailure.expected },
      flushPersistence: { throw DiffTerminationFailure.expected },
      releaseRuntimes: { await events.append("release") }
    )
    let appDelegate = AppDelegate(
      recorder: DiffTerminationLifecycleRecorder(),
      shouldActivateApplication: { false },
      activateApplication: {},
      configureMainMenu: {},
      replyToApplicationShouldTerminate: { allowed in replies.record(allowed) }
    )
    appDelegate.onApplicationShouldTerminate = { sequence.run() }

    XCTAssertEqual(
      appDelegate.applicationShouldTerminate(NSApplication.shared),
      NSApplication.TerminateReply.terminateLater)
    for _ in 0..<100 where replies.values.isEmpty { await Task.yield() }

    let completedEvents = await events.snapshot()
    XCTAssertEqual(completedEvents, ["release"])
    XCTAssertEqual(replies.values, [true])
  }

  func testDisabledIntentsAndRoutineDiagnosticsHaveNoNativeOrActivityEffect() async {
    let effects = DiffNativeEffectRecorder()
    await DisabledDiffRendererIntentConsumer().consume(
      .navigate(DiffNavigationIntent(target: .nextFile)),
      identity: DiffRendererIdentity(
        requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 0)
    )

    let effectCount = await effects.count
    XCTAssertEqual(effectCount, 0)
    let routine = DiffRendererDiagnosticEvent(
      eventID: "/private/repo", paneID: "/private/pane", phase: .progress,
      durationMilliseconds: Int.max, protocolVersion: Int.max,
      buildIdentity: "/private/build", requestID: "/private/request",
      documentID: "/private/document", failureCode: "/private/failure"
    )
    XCTAssertNil(DiffRuntimeActivityDraftFactory.draft(for: routine))
    let failure = DiffRendererDiagnosticEvent(
      eventID: "/private/repo", paneID: "/private/pane", phase: .failure,
      durationMilliseconds: Int.max, protocolVersion: Int.max,
      buildIdentity: "/private/build", requestID: "/private/request",
      documentID: "/private/document", failureCode: "/private/failure"
    )
    let draft = DiffRuntimeActivityDraftFactory.draft(for: failure)
    XCTAssertEqual(failure.paneID, "redacted")
    XCTAssertEqual(failure.documentID, "redacted")
    XCTAssertEqual(failure.failureCode, "redacted")
    XCTAssertEqual(failure.durationMilliseconds, 86_400_000)
    XCTAssertEqual(draft?.metadata, [:])
    XCTAssertNil(draft?.message)
  }

  private static func renderRequest(
    paneID: PaneContentID = "pane-1",
    restoreState: ChangesPaneRendererRestoreState = ChangesPaneRendererRestoreState(),
    context suppliedContext: ChangesPaneContext? = nil,
    isVisible: Bool = true
  ) -> PaneContentRenderRequest {
    let context =
      suppliedContext
      ?? ChangesPaneContext(
        repoRoot: "/workspace/repo",
        sourceWorkspaceID: "workspace-1",
        sourceWorkspaceTabID: "tab-1",
        sourcePaneContentID: "terminal-1",
        rendererRestoreState: restoreState
      )
    return PaneContentRenderRequest(
      paneContentID: paneID,
      displayIndex: 1,
      title: "Changes repo",
      kind: .changes,
      paneContent: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .changes,
        changesContext: context,
        fallbackTitle: "Changes repo"
      ),
      isVisible: isVisible,
      isKeyboardFocused: true
    )
  }

  private static func document() -> DiffDocument {
    DiffDocument(
      documentID: "diff-document:pane-1",
      sourceKey: "fixture",
      generation: 0,
      files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: .disabled
    )
  }

  private static func documentWithAnchors(generation: Int = 0) -> DiffDocument {
    DiffDocument(
      documentID: "diff-document:pane-1",
      sourceKey: "fixture",
      generation: generation,
      files: [
        DiffFile(
          fileID: "file-1",
          displayPath: "Sources/File.swift",
          oldDisplayPath: nil,
          status: .modified,
          stats: DiffStats(additions: 1, deletions: 1),
          language: "swift",
          isBinary: false,
          isGenerated: false,
          sizeClass: .normal,
          sizeReasons: [],
          hunks: [
            DiffHunk(
              hunkID: "hunk-1",
              header: "@@ -1 +1 @@",
              oldRange: DiffRange(start: 1, count: 1),
              newRange: DiffRange(start: 1, count: 1),
              lines: [
                DiffLine(
                  lineID: "line-1", kind: .deletion, oldLineNumber: 1,
                  newLineNumber: nil, content: "old value"),
                DiffLine(
                  lineID: "line-2", kind: .addition, oldLineNumber: nil,
                  newLineNumber: 1, content: "new value"),
              ]
            )
          ],
          fallback: nil
        )
      ],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 1),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: .disabled
    )
  }

  private static func restoreHints(startOffset: Int) -> DiffRestoreHints {
    DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(
        fileID: "file-1", hunkID: "hunk-1", lineID: "line-1"),
      selection: DiffSelectionAnchor(
        start: DiffLineAnchor(
          fileID: "file-1", lineID: "line-1", side: .old, offset: startOffset),
        end: DiffLineAnchor(
          fileID: "file-1", lineID: "line-1", side: .old, offset: startOffset + 1)))
  }
}

private enum DiffTerminationFailure: Error {
  case expected
}

private actor DiffTerminationEventRecorder {
  private var events: [String] = []

  func append(_ event: String) { events.append(event) }
  func snapshot() -> [String] { events }
}

private actor DiffTerminationHintState {
  private(set) var latest: [String: String]
  private(set) var persisted: [String: String]?

  init(latest: [String: String]) { self.latest = latest }
  func updateLatest(_ value: [String: String]) { latest = value }
  func persist(_ value: [String: String]) { persisted = value }
}

private actor DiffTerminationGate {
  private var entered = false
  private var isOpen = false
  private var entryWaiters: [CheckedContinuation<Void, Never>] = []
  private var openWaiter: CheckedContinuation<Void, Never>?

  func enterAndWait() async {
    entered = true
    entryWaiters.forEach { $0.resume() }
    entryWaiters.removeAll()
    guard !isOpen else { return }
    await withCheckedContinuation { openWaiter = $0 }
  }

  func waitUntilEntered() async {
    guard !entered else { return }
    await withCheckedContinuation { entryWaiters.append($0) }
  }

  func open() {
    isOpen = true
    openWaiter?.resume()
    openWaiter = nil
  }
}

private actor DiffNativeEffectRecorder {
  private(set) var count = 0
}

@MainActor
private final class DiffTerminationReplyRecorder {
  private(set) var values: [Bool] = []
  func record(_ value: Bool) { values.append(value) }
}

private final class DiffTerminationLifecycleRecorder: AppLifecycleRecording {
  func record(_: LifecycleEvent) {}
}

private final class DiffRendererFixtureProvider: DiffDocumentProviding, @unchecked Sendable {
  let documentValue: DiffDocument
  private let lock = NSLock()
  private var recordedRequestCount = 0
  private var recordedLastRequest: DiffDocumentRequest?

  var requestCount: Int { lock.withLock { recordedRequestCount } }
  var lastRequest: DiffDocumentRequest? { lock.withLock { recordedLastRequest } }

  init(document: DiffDocument) {
    documentValue = document
  }

  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation {
    lock.withLock {
      recordedRequestCount += 1
      recordedLastRequest = request
    }
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: documentValue.sourceKey,
      generation: request.generation,
      files: documentValue.files,
      summary: documentValue.summary,
      renderPolicy: documentValue.renderPolicy,
      capabilities: documentValue.capabilities)
    let operation = DiffDocumentProviderOperationTicket(request: request)
    operation.succeed(document: document, failure: nil)
    return operation
  }
}

@MainActor
private final class ChangesProviderFactoryRecorder {
  private(set) var contexts: [ChangesPaneContext] = []
  private(set) var providers: [ContextDiffProvider] = []

  func makeProvider(_ context: ChangesPaneContext) -> any DiffDocumentProviding {
    contexts.append(context)
    let provider = ContextDiffProvider()
    providers.append(provider)
    return provider
  }
}

private final class ContextDiffProvider: DiffDocumentProviding, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var requestCount: Int { lock.withLock { count } }

  func beginDocumentRequest(_ request: DiffDocumentRequest) -> any DiffDocumentProviderOperation {
    lock.withLock { count += 1 }
    let operation = DiffDocumentProviderOperationTicket(request: request)
    operation.succeed(
      document: DiffDocument(
        documentID: request.documentID,
        sourceKey: "fixture",
        generation: request.generation,
        files: [],
        summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
        renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
        capabilities: .disabled),
      failure: nil)
    return operation
  }
}

private final class SuspendedDiffRendererProvider: DiffDocumentProviding, @unchecked Sendable {
  private let lock = NSLock()
  private var operations: [DiffDocumentProviderOperationTicket] = []
  private var recordedRequestCount = 0

  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation {
    let operation = DiffDocumentProviderOperationTicket(request: request)
    lock.withLock {
      recordedRequestCount += 1
      operations.append(operation)
    }
    return operation
  }

  func waitForRequestCount(_ expected: Int) async {
    while currentRequestCount() < expected { await Task.yield() }
  }

  func currentRequestCount() -> Int { lock.withLock { recordedRequestCount } }

  func latestOperation() -> DiffDocumentProviderOperationTicket? {
    lock.withLock { operations.last }
  }

  func resumeNext(with result: DiffDocumentResult) {
    let operation = lock.withLock { operations.removeFirst() }
    operation.succeed(document: result.document, failure: result.failure)
  }
}

@MainActor
private final class DiffRendererFixtureSessionFactory: DiffRendererRuntimeSessionCreating {
  private(set) var sessions: [DiffRendererFixtureSession] = []
  var session: DiffRendererFixtureSession { sessions[0] }
  var suspendNextCreatedSessionRender = false

  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    let session = DiffRendererFixtureSession()
    if suspendNextCreatedSessionRender {
      suspendNextCreatedSessionRender = false
      session.suspendNextRender()
    }
    sessions.append(session)
    return session
  }

  func waitForSessionCount(_ expected: Int) async {
    while sessions.count < expected { await Task.yield() }
  }
}

@MainActor
private final class DiffRendererFixtureSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?
  private(set) var renderedDocuments: [DiffDocument] = []
  private(set) var restoredHints: [DiffRestoreHints] = []
  private(set) var events: [String] = []
  private(set) var visibility: [Bool] = []
  private(set) var releaseCount = 0
  var latestRestoreHints: DiffRestoreHints?
  private var shouldSuspendRestoreHints = false
  private var restoreHintsContinuation: CheckedContinuation<Void, Never>?
  private var shouldSuspendRender = false
  private var renderContinuation: CheckedContinuation<Void, Never>?

  func render(_ document: DiffDocument, identity _: DiffRendererIdentity) async throws {
    events.append("render")
    renderedDocuments.append(document)
    if shouldSuspendRender {
      shouldSuspendRender = false
      await withCheckedContinuation { renderContinuation = $0 }
    }
  }

  func restore(_ hints: DiffRestoreHints) async throws {
    events.append("restore")
    restoredHints.append(hints)
  }

  func restoreHints() async -> DiffRestoreHints? {
    let hints = latestRestoreHints
    if shouldSuspendRestoreHints {
      shouldSuspendRestoreHints = false
      await withCheckedContinuation { restoreHintsContinuation = $0 }
    }
    return hints
  }

  func suspendNextRestoreHints() { shouldSuspendRestoreHints = true }

  func waitUntilRestoreHintsSuspends() async {
    while restoreHintsContinuation == nil { await Task.yield() }
  }

  func resumeRestoreHints() {
    restoreHintsContinuation?.resume()
    restoreHintsContinuation = nil
  }

  func suspendNextRender() { shouldSuspendRender = true }

  func waitUntilRenderSuspends() async {
    while renderContinuation == nil { await Task.yield() }
  }

  func resumeRender() {
    renderContinuation?.resume()
    renderContinuation = nil
  }

  func setVisible(_ isVisible: Bool) { visibility.append(isVisible) }
  func focus() -> DiffRendererFocusOutcome { .focused }
  func release() async { releaseCount += 1 }
}

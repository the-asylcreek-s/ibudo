import AppKit
import IbudoCore
import IbudoDiffRuntime
import Testing

@MainActor
@Suite("Diff renderer runtime handle")
struct DiffRendererRuntimeHandleSwiftPMTests {
  @Test("pre-render and unattached focus remain pending until attachment succeeds")
  func pendingFocusAcrossAttachment() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1",
      sessionFactory: factory
    )

    #expect(!handle.realizeFocus())
    #expect(handle.hasPendingFocus)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    #expect(session.focusCount == 1)
    #expect(handle.hasPendingFocus)

    session.focusOutcome = .focused
    handle.attachmentDidChange()

    #expect(!handle.hasPendingFocus)
    #expect(session.focusCount == 2)
  }

  @Test("authorized focus requested during visibility transition realizes when shown")
  func visibilityAndAuthorizationFocus() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1",
      sessionFactory: factory
    )
    try await handle.render(document(generation: 1), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    session.focusOutcome = .focused
    handle.setVisible(false)
    let stableHost = try #require(handle.hostView)
    #expect(stableHost.subviews == [session.hostView])
    #expect(session.visibility == [true, false])
    #expect(!handle.realizeFocus(intendedWindowID: "window-1"))
    #expect(handle.hasPendingFocus)
    #expect(session.focusCount == 0)

    handle.setVisible(true)
    #expect(handle.hostView === stableHost)
    #expect(session.visibility == [true, false, true])
    // The retry is deferred: setVisible can run inside a SwiftUI body update.
    #expect(session.focusCount == 0)
    await Task.yield()
    #expect(session.focusCount == 1)
    #expect(!handle.hasPendingFocus)
    #expect(handle.isFocusRealized(intendedWindowID: "window-1"))
  }

  @Test("rejected focus remains pending until a later attachment succeeds")
  func rejectedFocusRetriesOnAttachment() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    session.focusOutcome = .rejected

    #expect(!handle.realizeFocus())
    #expect(handle.hasPendingFocus)

    session.focusOutcome = .focused
    handle.attachmentDidChange()

    #expect(!handle.hasPendingFocus)
    #expect(session.focusCount == 2)
  }

  @Test("unchanged visibility does not retry pending focus")
  func unchangedVisibilityDoesNotRetryPendingFocus() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let session = try #require(factory.sessions.first)

    #expect(!handle.realizeFocus())
    #expect(handle.hasPendingFocus)
    handle.setVisible(true)
    await Task.yield()
    #expect(session.focusCount == 1)
  }

  @Test("new generation supersedes delivery without replacing pane identity")
  func generationSupersession() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)

    try await handle.render(document(generation: 1), requestID: "request-1")
    try await handle.render(document(generation: 2), requestID: "request-2")

    let session = try #require(factory.sessions.first)
    #expect(factory.sessions.count == 1)
    #expect(session.identities.map(\.generation) == [1, 2])
    #expect(session.documents.map(\.generation) == [1, 2])
    #expect(handle.paneID == "pane-1")
  }

  @Test("generation supersession drops live restore hints anchored to the old document")
  func generationSupersessionDropsStaleHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(
      anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1"),
      requestID: "request-1")
    let session = try #require(factory.sessions.first)
    session.returnedRestoreHints = DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(fileID: "file-1", hunkID: "hunk", lineID: "line-1"),
      selection: nil)

    try await handle.render(
      anchoredDocument(generation: 2, fileID: "file-2", lineID: "line-2"),
      requestID: "request-2")

    #expect(session.restoredHints.isEmpty)
  }

  @Test("late render snapshot cannot overwrite the current generation hint cache")
  func lateRenderSnapshotCannotOverwriteCurrentHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    let current = anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1")
    try await handle.render(current, requestID: "request-1")
    let session = factory.sessions[0]
    let oldHints = restoreHints(startOffset: 0)
    let newHints = restoreHints(startOffset: 2)
    session.returnedRestoreHints = oldHints
    session.suspendNextRestoreHints()
    let staleRender = Task {
      try await handle.render(
        anchoredDocument(generation: 2, fileID: "file-1", lineID: "line-1"),
        requestID: "request-2")
    }
    await session.waitUntilRestoreHintsSuspends()
    session.returnedRestoreHints = newHints

    try await handle.render(
      anchoredDocument(generation: 3, fileID: "file-1", lineID: "line-1"),
      requestID: "request-3")
    session.resumeRestoreHints()
    await #expect(throws: DiffRendererBridgeError.superseded) { try await staleRender.value }
    session.terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }

    #expect(factory.sessions[1].restoredHints == [newHints])
  }

  @Test("current session applies newer native restore hints after render")
  func currentSessionAppliesNativeRestoreHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    let document = anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1")
    try await handle.render(document, requestID: "request-1")
    let hints = restoreHints(startOffset: 2)

    try await handle.render(document, requestID: "request-1", restoreIntent: .native(hints))

    #expect(factory.sessions.count == 1)
    #expect(factory.sessions[0].restoredHints == [hints])
  }

  @Test("ordinary refresh preserves live session restore hints")
  func ordinaryRefreshPreservesLiveRestoreHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    let document = anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1")
    try await handle.render(document, requestID: "request-1")
    let liveHints = restoreHints(startOffset: 2)
    factory.sessions[0].returnedRestoreHints = liveHints

    try await handle.render(document, requestID: "request-2")

    #expect(factory.sessions[0].restoredHints == [liveHints])
  }

  @Test("stale validated snapshot cannot replace current hints before recovery")
  func staleValidatedSnapshotCannotReplaceCurrentHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(
      anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1"),
      requestID: "request-1")
    let session = factory.sessions[0]
    let oldHints = restoreHints(startOffset: 0)
    let newHints = restoreHints(startOffset: 2)
    session.returnedRestoreHints = oldHints
    session.suspendNextRestoreHints()
    let staleSnapshot = Task { await handle.validatedRestoreHints() }
    await session.waitUntilRestoreHintsSuspends()
    session.returnedRestoreHints = newHints

    try await handle.render(
      anchoredDocument(generation: 2, fileID: "file-1", lineID: "line-1"),
      requestID: "request-2")
    session.terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }
    session.resumeRestoreHints()

    #expect(await staleSnapshot.value == nil)
    #expect(factory.sessions[1].restoredHints == [newHints])
  }

  @Test("termination during a render snapshot cannot populate the replacement cache")
  func terminationDuringSnapshotCannotWriteHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let current = anchoredDocument(generation: 2, fileID: "file-1", lineID: "line-1")
    let provider = RecordingRuntimeDocumentProvider(document: current)
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1", sessionFactory: factory, documentProvider: provider)
    try await handle.render(
      anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1"),
      requestID: "request-1")
    let first = factory.sessions[0]
    first.returnedRestoreHints = restoreHints(startOffset: 0)
    first.suspendNextRestoreHints()
    let staleRender = Task { try await handle.render(current, requestID: "request-2") }
    await first.waitUntilRestoreHintsSuspends()

    first.terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }
    first.resumeRestoreHints()
    try await staleRender.value
    factory.sessions[1].terminateContentProcess()
    await Task.yield()
    try await handle.retry()

    #expect(factory.sessions[2].restoredHints.isEmpty)
  }

  @Test("current validated snapshot is cached for recovery")
  func currentValidatedSnapshotCachesHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(
      anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1"),
      requestID: "request-1")
    let hints = restoreHints(startOffset: 1)
    factory.sessions[0].returnedRestoreHints = hints

    #expect(await handle.validatedRestoreHints() == hints)
    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }

    #expect(factory.sessions[1].restoredHints == [hints])
  }

  @Test("termination follows the current same-session request identity")
  func terminationUsesCurrentIdentity() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    try await handle.render(document(generation: 1), requestID: "request-2")

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }

    #expect(factory.sessions[1].identities.map(\.requestID) == ["request-2"])
  }

  @Test("recovery uses validated native hints without querying the terminated session")
  func recoveryUsesCachedRestoreHints() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    let current = anchoredDocument(generation: 1, fileID: "file-1", lineID: "line-1")
    let hints = DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(
        fileID: "file-1", hunkID: "hunk", lineID: "line-1"),
      selection: nil)
    try await handle.render(current, requestID: "request-1", restoreIntent: .native(hints))
    let first = factory.sessions[0]
    first.suspendNextRestoreHints()

    first.terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }

    #expect(factory.sessions.count == 2)
    #expect(first.restoreHintsCallCount == 0)
    #expect(first.releaseCount == 1)
    #expect(factory.sessions[1].restoredHints == [hints])
    #expect(handle.state == .ready)
  }

  @Test("content process recovery is bounded and replays current native document")
  func boundedRecovery() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    let current = document(generation: 3)
    try await handle.render(current, requestID: "request-3")
    let stableHost = try #require(handle.hostView)
    var observedStates: [DiffRendererRuntimeHandleState] = []
    let observation = handle.observeState { observedStates.append($0) }

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }
    #expect(factory.sessions[0].releaseCount == 1)
    #expect(factory.sessions[1].documents == [current])
    #expect(handle.state == .ready)
    #expect(handle.hostView === stableHost)
    #expect(stableHost.subviews == [factory.sessions[1].hostView])
    #expect(!observedStates.contains(.degraded(.rendererFailed)))
    #expect(observedStates.last == .ready)

    factory.sessions[1].terminateContentProcess()
    await Task.yield()
    #expect(factory.sessions.count == 2)
    #expect(handle.state == .degraded(.boundedRecoveryExhausted))
    observation.cancel()
  }

  @Test("content recovery invalidates realization and retries on the replacement session")
  func recoveryRetriesRealizedFocus() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    factory.sessions[0].focusOutcome = .focused
    #expect(handle.realizeFocus())
    #expect(handle.isFocusRealized())

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }

    #expect(!handle.isFocusRealized())
    #expect(handle.hasPendingFocus)
    #expect(factory.sessions[1].focusCount == 1)
  }

  @Test("content termination during render completes through same-identity recovery")
  func contentTerminationDuringRenderCompletesThroughRecovery() async throws {
    let factory = RecordingRuntimeSessionFactory()
    factory.suspendNextCreatedSessionRender = true
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    let current = document(generation: 1)
    let render = Task { try await handle.render(current, requestID: "request-1") }
    await factory.waitForSessionCount(1)
    await factory.sessions[0].waitUntilRenderSuspends()

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }
    factory.sessions[0].failSuspendedRender(DiffRendererBridgeError.superseded)

    try await render.value
    #expect(handle.state == .ready)
    #expect(factory.sessions[1].documents == [current])
  }

  @Test("retry creates a fresh renderer and requests current native data")
  func retry() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let provider = RecordingRuntimeDocumentProvider(document: document(generation: 4))
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1",
      sessionFactory: factory,
      documentProvider: provider
    )
    try await handle.render(document(generation: 4), requestID: "request-4")
    let stableHost = try #require(handle.hostView)
    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    factory.sessions[1].terminateContentProcess()
    await Task.yield()

    try await handle.retry()

    #expect(factory.sessions.count == 3)
    #expect(await provider.requestCount == 1)
    #expect(factory.sessions[2].documents.map(\.generation) == [4])
    #expect(handle.state == .ready)
    #expect(handle.hostView === stableHost)
    #expect(stableHost.subviews == [factory.sessions[2].hostView])
  }

  @Test("focus request claims once while authorized realization never reclaims pane focus")
  func separatesFocusRequestFromRealization() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let events = FocusEvents()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    session.focusOutcome = .focused
    session.onFocus = { events.values.append("session") }

    handle.setPaneFocusClaim {
      events.values.append("claim")
      return events.isAllowed
    }
    #expect(!handle.requestFocus())
    #expect(events.values == ["claim"])
    #expect(!handle.hasPendingFocus)

    events.isAllowed = true
    #expect(handle.requestFocus())
    #expect(events.values == ["claim", "claim", "session"])
    #expect(!handle.hasPendingFocus)

    #expect(handle.realizeFocus())
    #expect(events.values == ["claim", "claim", "session"])
  }

  @Test("verified realization reports its window once and rejects another window")
  func verifiesFocusWindow() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    let window = NSWindow()
    window.contentView = NSView()
    window.contentView?.addSubview(session.hostView)
    let windowID = String(window.windowNumber)
    var realizedWindows: [String] = []
    handle.setFocusRealizedHandler { _, realizedWindowID in
      realizedWindows.append(realizedWindowID)
    }
    session.focusOutcome = .focused

    #expect(handle.realizeFocus(intendedWindowID: windowID))
    #expect(handle.isFocusRealized(intendedWindowID: windowID))
    #expect(realizedWindows == [windowID])

    #expect(!handle.realizeFocus(intendedWindowID: "different-window"))
    #expect(!handle.isFocusRealized(intendedWindowID: "different-window"))
    #expect(session.focusCount == 1)
    #expect(realizedWindows == [windowID])
  }

  @Test("cancelling pending realization prevents later attachment from focusing")
  func cancelsPendingFocus() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)

    #expect(!handle.realizeFocus(intendedWindowID: "window-1"))
    #expect(handle.hasPendingFocus)
    handle.cancelPendingFocus()
    #expect(!handle.hasPendingFocus)

    try await handle.render(document(generation: 1), requestID: "request-1")
    handle.attachmentDidChange()

    #expect(factory.sessions[0].focusCount == 0)
  }

  @Test("supersession drains terminated session release before successor render")
  func recoverySupersededDuringRelease() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let first = factory.sessions[0]
    first.shouldSuspendRelease = true
    first.suspendNextRestoreHints()
    first.terminateContentProcess()
    await first.waitUntilReleaseSuspends()
    await factory.waitForSessionCount(2)
    let replacement = factory.sessions[1]
    var releaseCompleted = false
    var generationTwoObservedReleaseCompletion: Bool?
    first.onReleaseCompletion = { releaseCompleted = true }
    replacement.onRender = { document in
      if document.generation == 2 {
        generationTwoObservedReleaseCompletion = releaseCompleted
      }
    }

    let successor = Task {
      try await handle.render(document(generation: 2), requestID: "request-2")
    }
    first.resumeRelease()
    try await successor.value

    #expect(factory.sessions.count == 2)
    #expect(first.restoreHintsCallCount == 0)
    #expect(first.releaseCount == 1)
    #expect(first.documents.map(\.generation) == [1])
    #expect(replacement.documents.map(\.generation) == [1, 2])
    #expect(generationTwoObservedReleaseCompletion == true)
    #expect(handle.state == .ready)
  }

  @Test("release during recovery drains the terminated session without a hint snapshot")
  func releaseDuringRecovery() async throws {
    let factory = RecordingRuntimeSessionFactory()
    var handle: DiffRendererRuntimeHandle? = DiffRendererRuntimeHandle(
      paneID: "pane-1", sessionFactory: factory)
    try await handle?.render(document(generation: 1), requestID: "request-1")
    var first: RecordingRuntimeSession? = factory.sessions[0]
    weak let weakHandle = handle
    weak let weakSession = first
    first?.shouldSuspendRelease = true
    first?.suspendNextRestoreHints()

    first?.terminateContentProcess()
    await first?.waitUntilReleaseSuspends()
    let release = Task { await handle?.release() }
    while handle?.state != .released { await Task.yield() }
    first?.resumeRelease()
    await release.value
    factory.sessions.removeAll()
    let restoreHintsCallCount = first?.restoreHintsCallCount
    let releaseCount = first?.releaseCount
    first = nil
    handle = nil
    for _ in 0..<10 { await Task.yield() }

    #expect(restoreHintsCallCount == 0)
    #expect(releaseCount == 1)
    #expect(weakHandle == nil)
    #expect(weakSession == nil)
  }

  @Test("supersession discards a late retry provider result")
  func retrySupersededWhileProviderSuspends() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let provider = RecordingRuntimeDocumentProvider(document: document(generation: 1))
    await provider.suspendNextRequest()
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1", sessionFactory: factory, documentProvider: provider)
    try await handle.render(document(generation: 1), requestID: "request-1")

    let retry = Task { try await handle.retry() }
    await provider.waitUntilRequestSuspends()
    let oldOperation = try #require(provider.pendingOperationSnapshot())
    try await handle.render(document(generation: 2), requestID: "request-2")
    #expect(oldOperation.isComplete)
    await provider.resumeRequest()
    await #expect(throws: DiffRendererBridgeError.superseded) { try await retry.value }

    #expect(factory.sessions.count == 1)
    #expect(factory.sessions[0].documents.map(\.generation) == [1, 2])
    #expect(handle.state == .ready)
  }

  @Test("second termination during recovery degrades and rejects late completion")
  func secondTerminationDuringRecovery() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    factory.suspendNextCreatedSessionRender = true

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    await factory.sessions[1].waitUntilRenderSuspends()
    factory.sessions[1].terminateContentProcess()

    #expect(handle.state == .degraded(.boundedRecoveryExhausted))
    factory.sessions[1].resumeRender()
    for _ in 0..<10 { await Task.yield() }
    #expect(handle.state == .degraded(.boundedRecoveryExhausted))
    #expect(factory.sessions.count == 2)
  }

  @Test("replacement termination during old release cannot publish recovery readiness")
  func replacementTerminatesDuringOldRelease() async throws {
    let factory = RecordingRuntimeSessionFactory()
    factory.suspendCreatedSessionRelease = true
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    factory.sessions[1].terminateContentProcess()
    factory.sessions[0].resumeRelease()
    for _ in 0..<10 { await Task.yield() }

    #expect(handle.state == .degraded(.boundedRecoveryExhausted))
  }

  @Test("late terminated-session delivery failure is superseded by ready replacement")
  func terminatedDeliveryLateFailure() async throws {
    let factory = RecordingRuntimeSessionFactory()
    factory.suspendNextCreatedSessionRender = true
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    let render = Task { try await handle.render(document(generation: 1), requestID: "request-1") }
    await factory.waitForSessionCount(1)
    await factory.sessions[0].waitUntilRenderSuspends()

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }
    factory.sessions[0].failSuspendedRender(DiffRendererBridgeError.unavailableDocument)

    try await render.value
    #expect(handle.state == .ready)
  }

  @Test("degraded state survives visibility transitions")
  func degradedVisibility() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    factory.sessions[1].terminateContentProcess()
    await Task.yield()

    handle.setVisible(false)
    handle.setVisible(true)

    #expect(handle.state == .degraded(.boundedRecoveryExhausted))
  }

  @Test("current render failure degrades without poisoning a successor")
  func renderFailureIdentityIsolation() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    factory.nextCreatedSessionRenderError = .unavailableDocument

    await #expect(throws: DiffRendererBridgeError.unavailableDocument) {
      try await handle.render(document(generation: 1), requestID: "request-1")
    }
    #expect(handle.state == .degraded(.rendererFailed))

    factory.sessions[0].suspendNextRender()
    let old = Task { try await handle.render(document(generation: 2), requestID: "request-2") }
    await factory.sessions[0].waitUntilRenderSuspends()
    try await handle.render(document(generation: 3), requestID: "request-3")
    factory.sessions[0].failSuspendedRender(DiffRendererBridgeError.unavailableDocument)
    await #expect(throws: DiffRendererBridgeError.superseded) { try await old.value }
    #expect(handle.state == .ready)
  }

  @Test("current renderer failure degrades while stale session failure is ignored")
  func rendererEventFailureIdentityIsolation() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let first = factory.sessions[0]

    first.failRenderer(identity: first.identities[0])
    #expect(handle.state == .degraded(.rendererFailed))

    try await handle.render(document(generation: 2), requestID: "request-2")
    #expect(handle.state == .ready)
    first.failRenderer(identity: first.identities[0])
    #expect(handle.state == .ready)
  }

  @Test("recovery budget is generation scoped")
  func generationScopedRecoveryBudget() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)

    try await handle.render(document(generation: 1), requestID: "request-2")
    factory.sessions[1].terminateContentProcess()
    await Task.yield()
    #expect(handle.state == .degraded(.boundedRecoveryExhausted))

    try await handle.render(document(generation: 2), requestID: "request-3")
    factory.sessions[2].terminateContentProcess()
    await factory.waitForSessionCount(4)
    while handle.state != .ready { await Task.yield() }
    #expect(handle.state == .ready)
  }

  @Test("replacement readiness retries pending focus")
  func replacementReadinessRetriesFocus() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let focusClaim = FocusClaim()
    focusClaim.isAllowed = true
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1", sessionFactory: factory, paneFocusClaim: { focusClaim.isAllowed })
    try await handle.render(document(generation: 1), requestID: "request-1")
    _ = handle.realizeFocus()
    factory.nextCreatedSessionFocusOutcome = .focused

    factory.sessions[0].terminateContentProcess()
    await factory.waitForSessionCount(2)
    while handle.state != .ready { await Task.yield() }

    #expect(!handle.hasPendingFocus)
    #expect(factory.sessions[1].focusCount == 1)
  }

  @Test("concurrent release is bounded when delivery and release are stuck")
  func boundedConcurrentRelease() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    factory.suspendNextCreatedSessionRender = true
    factory.suspendCreatedSessionRelease = true
    let render = Task { try await handle.render(document(generation: 1), requestID: "request-1") }
    await factory.waitForSessionCount(1)
    await factory.sessions[0].waitUntilRenderSuspends()

    async let first: Void = handle.release()
    async let second: Void = handle.release()
    await first
    await second

    #expect(handle.state == .released)
    #expect(handle.hostView == nil)
    render.cancel()
    factory.sessions[0].resumeRender()
  }

  @Test("release does not wait behind a stuck retry provider")
  func releaseDuringStuckProvider() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let provider = RecordingRuntimeDocumentProvider(document: document(generation: 1))
    await provider.suspendNextRequest()
    let handle = DiffRendererRuntimeHandle(
      paneID: "pane-1", sessionFactory: factory, documentProvider: provider)
    try await handle.render(document(generation: 1), requestID: "request-1")
    let retry = Task { try await handle.retry() }
    await provider.waitUntilRequestSuspends()

    await handle.release()

    #expect(handle.state == .released)
    await provider.resumeRequest()
    await #expect(throws: DiffRendererBridgeError.superseded) { try await retry.value }
  }

  @Test(
    "release cancels provider ticket and permits handle deallocation without provider completion")
  func releaseCancelsProviderTicketWithoutCompletion() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let provider = RecordingRuntimeDocumentProvider(document: document(generation: 1))
    provider.suspendNextRequest()
    var handle: DiffRendererRuntimeHandle? = DiffRendererRuntimeHandle(
      paneID: "pane-1", sessionFactory: factory, documentProvider: provider)
    try await handle?.render(document(generation: 1), requestID: "request-1")
    weak let weakHandle = handle
    let retry = Task { try await handle?.retry() }
    await provider.waitUntilRequestSuspends()
    let operation = try #require(provider.pendingOperationSnapshot())

    await handle?.release()
    await #expect(throws: DiffRendererBridgeError.superseded) { try await retry.value }
    handle = nil
    for _ in 0..<20 { await Task.yield() }

    #expect(operation.isComplete)
    #expect(weakHandle == nil)
  }

  @Test("release is idempotent and drops the runtime session")
  func idempotentRelease() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(generation: 1), requestID: "request-1")
    weak var weakSession: RecordingRuntimeSession?
    weakSession = factory.sessions.first

    await handle.release()
    await handle.release()
    factory.sessions.removeAll()
    await Task.yield()

    #expect(handle.state == .released)
    #expect(handle.hostView == nil)
    #expect(weakSession == nil)
  }

  private func document(generation: Int) -> DiffDocument {
    DiffDocument(
      documentID: "document-\(generation)",
      sourceKey: "injected",
      generation: generation,
      files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144),
      capabilities: .disabled
    )
  }

  private func anchoredDocument(generation: Int, fileID: String, lineID: String) -> DiffDocument {
    DiffDocument(
      documentID: "document-\(generation)", sourceKey: "injected", generation: generation,
      files: [
        DiffFile(
          fileID: fileID, displayPath: fileID, oldDisplayPath: nil, status: .modified,
          stats: DiffStats(additions: 0, deletions: 1), language: nil, isBinary: false,
          isGenerated: false, sizeClass: .renderable, sizeReasons: [],
          hunks: [
            DiffHunk(
              hunkID: "hunk", header: "header", oldRange: DiffRange(start: 1, count: 1),
              newRange: DiffRange(start: 1, count: 0),
              lines: [
                DiffLine(
                  lineID: lineID, kind: .deletion, oldLineNumber: 1,
                  newLineNumber: nil, content: "line")
              ])
          ], fallback: nil)
      ], summary: DiffDocumentSummary(filesChanged: 1, additions: 0, deletions: 1),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144), capabilities: .disabled)
  }

  private func restoreHints(startOffset: Int) -> DiffRestoreHints {
    DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(
        fileID: "file-1", hunkID: "hunk", lineID: "line-1"),
      selection: DiffSelectionAnchor(
        start: DiffLineAnchor(
          fileID: "file-1", lineID: "line-1", side: .old, offset: startOffset),
        end: DiffLineAnchor(
          fileID: "file-1", lineID: "line-1", side: .old, offset: startOffset + 1)))
  }
}

@MainActor
private final class FocusClaim {
  var isAllowed = false
}

@MainActor
private final class FocusEvents {
  var isAllowed = false
  var values: [String] = []
}

@MainActor
final class RecordingRuntimeSessionFactory: DiffRendererRuntimeSessionCreating {
  var sessions: [RecordingRuntimeSession] = []
  var suspendNextCreatedSessionRender = false
  var suspendCreatedSessionRelease = false
  var nextCreatedSessionRenderError: DiffRendererBridgeError?
  var nextCreatedSessionFocusOutcome: DiffRendererFocusOutcome = .notAttached

  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    let session = RecordingRuntimeSession()
    if suspendNextCreatedSessionRender {
      suspendNextCreatedSessionRender = false
      session.suspendNextRender()
    }
    session.shouldSuspendRelease = suspendCreatedSessionRelease
    session.renderError = nextCreatedSessionRenderError
    session.focusOutcome = nextCreatedSessionFocusOutcome
    nextCreatedSessionRenderError = nil
    nextCreatedSessionFocusOutcome = .notAttached
    sessions.append(session)
    return session
  }

  func waitForSessionCount(_ expected: Int) async {
    while sessions.count < expected { await Task.yield() }
  }
}

@MainActor
final class RecordingRuntimeSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?
  var rendererFailureHandler: (@MainActor (DiffRendererIdentity) -> Void)?
  var identities: [DiffRendererIdentity] = []
  var documents: [DiffDocument] = []
  var visibility: [Bool] = []
  var focusCount = 0
  var focusOutcome: DiffRendererFocusOutcome = .notAttached
  var onFocus: (() -> Void)?
  var onRender: ((DiffDocument) -> Void)?
  var onReleaseCompletion: (() -> Void)?
  var releaseCount = 0
  var restoreHintsCallCount = 0
  private var shouldSuspendRender = false
  private var renderContinuation: CheckedContinuation<Void, Error>?
  private var shouldSuspendRestoreHints = false
  private var restoreHintsContinuation: CheckedContinuation<Void, Never>?
  var renderError: DiffRendererBridgeError?
  var returnedRestoreHints: DiffRestoreHints?
  var restoredHints: [DiffRestoreHints] = []
  var shouldSuspendRelease = false
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func render(_ document: DiffDocument, identity: DiffRendererIdentity) async throws {
    identities.append(identity)
    documents.append(document)
    onRender?(document)
    if shouldSuspendRender {
      shouldSuspendRender = false
      try await withCheckedThrowingContinuation { renderContinuation = $0 }
    }
    if let renderError {
      self.renderError = nil
      throw renderError
    }
  }

  func setVisible(_ isVisible: Bool) { visibility.append(isVisible) }
  func focus() -> DiffRendererFocusOutcome {
    focusCount += 1
    onFocus?()
    return focusOutcome
  }
  func release() async {
    releaseCount += 1
    if shouldSuspendRelease {
      shouldSuspendRelease = false
      await withCheckedContinuation { releaseContinuation = $0 }
    }
    onReleaseCompletion?()
  }
  func resumeRelease() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
  func waitUntilReleaseSuspends() async {
    while releaseContinuation == nil { await Task.yield() }
  }
  func terminateContentProcess() { contentProcessTerminationHandler?() }
  func setRendererFailureHandler(
    _ handler: (@MainActor (DiffRendererIdentity) -> Void)?
  ) {
    rendererFailureHandler = handler
  }
  func failRenderer(identity: DiffRendererIdentity) { rendererFailureHandler?(identity) }

  func restoreHints() async -> DiffRestoreHints? {
    restoreHintsCallCount += 1
    let hints = returnedRestoreHints
    if shouldSuspendRestoreHints {
      shouldSuspendRestoreHints = false
      await withCheckedContinuation { restoreHintsContinuation = $0 }
    }
    return hints
  }
  func restore(_ hints: DiffRestoreHints) async throws { restoredHints.append(hints) }

  func suspendNextRender() { shouldSuspendRender = true }
  func waitUntilRenderSuspends() async {
    while renderContinuation == nil { await Task.yield() }
  }
  func resumeRender() {
    renderContinuation?.resume(returning: ())
    renderContinuation = nil
  }
  func failSuspendedRender(_ error: Error) {
    renderContinuation?.resume(throwing: error)
    renderContinuation = nil
  }
  func suspendNextRestoreHints() { shouldSuspendRestoreHints = true }
  func waitUntilRestoreHintsSuspends() async {
    while restoreHintsContinuation == nil { await Task.yield() }
  }
  func resumeRestoreHints() {
    restoreHintsContinuation?.resume()
    restoreHintsContinuation = nil
  }
}

private final class RecordingRuntimeDocumentProvider: DiffDocumentProviding, @unchecked Sendable {
  private let resultDocument: DiffDocument
  private let lock = NSLock()
  private var recordedRequestCount = 0
  private var shouldSuspend = false
  private var pendingOperation: DiffDocumentProviderOperationTicket?

  var requestCount: Int { lock.withLock { recordedRequestCount } }

  init(document: DiffDocument) { resultDocument = document }

  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation {
    let operation = DiffDocumentProviderOperationTicket(request: request)
    let suspends = lock.withLock {
      recordedRequestCount += 1
      let suspends = shouldSuspend
      shouldSuspend = false
      if suspends { pendingOperation = operation }
      return suspends
    }
    if !suspends { operation.succeed(document: resultDocument, failure: nil) }
    return operation
  }

  func suspendNextRequest() { lock.withLock { shouldSuspend = true } }
  func waitUntilRequestSuspends() async {
    while lock.withLock({ pendingOperation == nil }) { await Task.yield() }
  }
  func resumeRequest() {
    let operation = lock.withLock {
      let operation = pendingOperation
      pendingOperation = nil
      return operation
    }
    operation?.succeed(document: resultDocument, failure: nil)
  }

  func pendingOperationSnapshot() -> DiffDocumentProviderOperationTicket? {
    lock.withLock { pendingOperation }
  }
}

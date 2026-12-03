import IbudoCore
import IbudoDiffRuntime
import Testing

@MainActor
@Suite("Diff renderer runtime focus")
struct DiffRendererRuntimeFocusSwiftPMTests {
  @Test("attachment changes reverify previously realized focus")
  func attachmentChangeReverifiesRealizedFocus() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    session.focusOutcome = .focused
    #expect(handle.realizeFocus())
    #expect(session.focusCount == 1)

    session.focusOutcome = .notAttached
    handle.attachmentDidChange()
    #expect(handle.hasPendingFocus)
    #expect(session.focusCount == 2)

    session.focusOutcome = .focused
    handle.attachmentDidChange()
    #expect(!handle.hasPendingFocus)
    #expect(session.focusCount == 3)
  }

  @Test("focus cancelled before the deferred visibility retry runs is not realized")
  func cancelledFocusIsNotRealizedByDeferredRetry() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    handle.setVisible(false)
    #expect(!handle.realizeFocus(intendedWindowID: "window-1"))

    handle.setVisible(true)
    handle.cancelPendingFocus()
    await Task.yield()
    #expect(session.focusCount == 0)
  }

  @Test("new focus authorization reverifies previously realized focus")
  func authorizedFocusReverifiesRealizedFocus() async throws {
    let factory = RecordingRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane-1", sessionFactory: factory)
    try await handle.render(document(), requestID: "request-1")
    let session = try #require(factory.sessions.first)
    session.focusOutcome = .focused
    #expect(handle.realizeFocus())
    #expect(session.focusCount == 1)

    #expect(handle.reverifyFocus())
    #expect(session.focusCount == 2)
  }

  private func document() -> DiffDocument {
    DiffDocument(
      documentID: "document",
      sourceKey: "injected",
      generation: 1,
      files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144),
      capabilities: .disabled
    )
  }
}

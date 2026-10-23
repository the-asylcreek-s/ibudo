import AppKit
import IbudoCore
import IbudoDiffRuntime
import Testing

@MainActor
@Suite("Diff renderer runtime store")
struct DiffRendererRuntimeStoreSwiftPMTests {
  @Test("handles are lazy, pane keyed, and reused across moves and detachment")
  func lazyPaneKeyedReuse() {
    let factory = RecordingHandleFactory()
    let store = DiffRendererRuntimeStore(handleFactory: factory.makeHandle)

    #expect(store.handle(for: "pane-1") == nil)
    let first = store.prepareHandle(for: "pane-1")
    let moved = store.prepareHandle(for: "pane-1")

    #expect(first === moved)
    #expect(factory.createdPaneIDs == ["pane-1"])
    #expect(store.count == 1)
  }

  @Test("visibility and focus do not create missing handles")
  func passiveLookupOperations() {
    let factory = RecordingHandleFactory()
    let store = DiffRendererRuntimeStore(handleFactory: factory.makeHandle)

    #expect(!store.setVisible(false, for: "missing"))
    #expect(!store.focus("missing"))
    #expect(factory.createdPaneIDs.isEmpty)
  }

  @Test("authorized focus remains pending until its runtime handle attaches")
  func pendingFocusBeforeHandleCreation() {
    let factory = RecordingHandleFactory()
    let store = DiffRendererRuntimeStore(handleFactory: factory.makeHandle)

    #expect(!store.realizeFocus("pane-1", intendedWindowID: "window-1"))
    let handle = store.prepareHandle(for: "pane-1")

    #expect(handle.hasPendingFocus)
    #expect(factory.createdPaneIDs == ["pane-1"])
  }

  @Test("close and reconcile release deterministically")
  func releaseAndReconcile() async {
    let factory = RecordingHandleFactory()
    let store = DiffRendererRuntimeStore(handleFactory: factory.makeHandle)
    let first = store.prepareHandle(for: "pane-1")
    let second = store.prepareHandle(for: "pane-2")
    _ = store.prepareHandle(for: "pane-3")

    await store.releaseHandle(for: "pane-1")
    await store.reconcile(livePaneIDs: ["pane-3"])

    #expect(first.state == .released)
    #expect(second.state == .released)
    #expect(store.handle(for: "pane-1") == nil)
    #expect(store.handle(for: "pane-2") == nil)
    #expect(store.handle(for: "pane-3") != nil)
    #expect(store.count == 1)
  }

  @Test("reconcile cannot release a handle recreated while an orphan release is suspended")
  func reconcilePreservesRecreatedHandle() async throws {
    let factory = RecordingHandleFactory()
    let store = DiffRendererRuntimeStore(handleFactory: factory.makeHandle)
    let first = store.prepareHandle(for: "pane-1")
    _ = store.prepareHandle(for: "pane-2")
    try await first.render(emptyDocument(), requestID: "request-1")
    let firstSession = try #require(factory.sessions["pane-1"])
    firstSession.shouldSuspendRelease = true

    let reconciliation = Task { @MainActor in
      await store.reconcile(livePaneIDs: [])
    }
    await firstSession.waitUntilReleaseSuspends()
    let recreated = store.prepareHandle(for: "pane-2")
    firstSession.resumeRelease()
    await reconciliation.value

    #expect(store.handle(for: "pane-2") === recreated)
    #expect(recreated.state == .idle)
    #expect(store.count == 1)
  }

  private func emptyDocument() -> DiffDocument {
    DiffDocument(
      documentID: "document-1",
      sourceKey: "injected",
      generation: 1,
      files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144),
      capabilities: .disabled
    )
  }
}

@MainActor
private final class RecordingHandleFactory {
  private(set) var createdPaneIDs: [String] = []
  private(set) var sessions: [String: EmptyRuntimeSession] = [:]

  func makeHandle(_ paneID: String) -> DiffRendererRuntimeHandle {
    createdPaneIDs.append(paneID)
    let session = EmptyRuntimeSession()
    sessions[paneID] = session
    return DiffRendererRuntimeHandle(
      paneID: paneID,
      sessionFactory: EmptyRuntimeSessionFactory(session: session)
    )
  }
}

@MainActor
private struct EmptyRuntimeSessionFactory: DiffRendererRuntimeSessionCreating {
  let session: EmptyRuntimeSession

  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    session
  }
}

@MainActor
private final class EmptyRuntimeSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?
  var shouldSuspendRelease = false
  private var releaseContinuation: CheckedContinuation<Void, Never>?
  func render(_: DiffDocument, identity _: DiffRendererIdentity) async throws {}
  func setVisible(_: Bool) {}
  func focus() -> DiffRendererFocusOutcome { .notAttached }
  func release() async {
    if shouldSuspendRelease {
      shouldSuspendRelease = false
      await withCheckedContinuation { releaseContinuation = $0 }
    }
  }
  func resumeRelease() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
  func waitUntilReleaseSuspends() async {
    while releaseContinuation == nil { await Task.yield() }
  }
}

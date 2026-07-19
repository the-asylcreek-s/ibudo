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
}

@MainActor
private final class RecordingHandleFactory {
  private(set) var createdPaneIDs: [String] = []

  func makeHandle(_ paneID: String) -> DiffRendererRuntimeHandle {
    createdPaneIDs.append(paneID)
    return DiffRendererRuntimeHandle(
      paneID: paneID,
      sessionFactory: EmptyRuntimeSessionFactory()
    )
  }
}

@MainActor
private struct EmptyRuntimeSessionFactory: DiffRendererRuntimeSessionCreating {
  func makeSession(paneID _: String) -> any DiffRendererRuntimeSession {
    EmptyRuntimeSession()
  }
}

@MainActor
private final class EmptyRuntimeSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?
  func render(_: DiffDocument, identity _: DiffRendererIdentity) async throws {}
  func setVisible(_: Bool) {}
  func focus() -> DiffRendererFocusOutcome { .notAttached }
  func release() async {}
}

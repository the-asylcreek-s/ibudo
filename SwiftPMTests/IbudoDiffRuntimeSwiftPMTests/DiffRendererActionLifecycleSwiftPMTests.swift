import Foundation
import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer action lifecycle")
struct DiffRendererActionLifecycleSwiftPMTests {
  @Test("validated action intents remain capability gated")
  func capabilityGatesIntent() async throws {
    let transport = RecordingDiffRendererTransport()
    let consumer = RecordingIntentConsumer()
    let identity = actionIdentity()
    let bridge = DiffRendererBridge(
      identity: identity, transport: transport, intentConsumer: consumer)
    _ = await bridge.receiveReady(identity, isMainFrame: true)

    #expect(await bridge.receiveEvent(actionEvent(identity), isMainFrame: true) == .accepted)
    #expect(await consumer.intents.isEmpty)
    #expect(
      await bridge.receiveEvent(actionEvent(identity), isMainFrame: false)
        == .rejected(.subframeEvent))
  }

  @Test("supersession cancels and drains current identity action work")
  func supersessionDrainsActionWork() async throws {
    let first = actionIdentity()
    let second = DiffRendererIdentity(
      requestID: "request-2", paneID: first.paneID, documentID: "document-2", generation: 2)
    let consumer = SuspendingIntentConsumer()
    let transport = RecordingDiffRendererTransport()
    let bridge = DiffRendererBridge(
      identity: first, transport: transport, intentConsumer: consumer)
    _ = await bridge.receiveReady(first, isMainFrame: true)
    try await bridge.updateOptions(actionOptions)
    #expect(await bridge.receiveEvent(actionEvent(first), isMainFrame: true) == .accepted)
    await consumer.waitUntilStarted()

    let supersession = Task { try await bridge.supersede(with: second) }
    while await bridge.identity != second { await Task.yield() }
    await transport.waitForConfigurationCount(1)
    #expect(await consumer.cancelledIdentities == [first])
    _ = await bridge.receiveReady(second, isMainFrame: true)
    try await supersession.value
    #expect(await consumer.executedIdentities.isEmpty)
  }

  @Test("release remains bounded when action consumption ignores cancellation")
  func releaseDoesNotAwaitNonCooperativeActionWork() async throws {
    let identity = actionIdentity()
    let consumer = NonCooperativeIntentConsumer()
    var bridge: DiffRendererBridge? = DiffRendererBridge(
      identity: identity,
      transport: RecordingDiffRendererTransport(),
      intentConsumer: consumer)
    weak let weakBridge = bridge
    _ = await bridge?.receiveReady(identity, isMainFrame: true)
    try await bridge?.updateOptions(actionOptions)
    #expect(await bridge?.receiveEvent(actionEvent(identity), isMainFrame: true) == .accepted)
    await consumer.waitUntilStarted()

    let clock = ContinuousClock()
    let started = clock.now
    try await bridge?.release()
    bridge = nil
    for _ in 0..<10 { await Task.yield() }

    #expect(started.duration(to: clock.now) < .seconds(1))
    #expect(weakBridge == nil)
    await consumer.finish()
  }
}

private let actionOptions = DiffRendererOptions(
  renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
  capabilities: DiffRendererCapabilities(copy: true))

private func actionIdentity() -> DiffRendererIdentity {
  DiffRendererIdentity(
    requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
}

private func actionEvent(_ identity: DiffRendererIdentity) -> DiffRendererEventEnvelope {
  DiffRendererEventEnvelope(
    protocolVersion: .current, requestID: identity.requestID, paneID: identity.paneID,
    documentID: identity.documentID, generation: identity.generation, eventID: UUID().uuidString,
    event: .actionRequested,
    payload: DiffRendererEventPayload(intent: .copy(DiffCopyIntent(range: nil))))
}

import Foundation
import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer provider lifecycle")
struct DiffRendererProviderLifecycleSwiftPMTests {
  @Test("release cancels a pending provider ticket and permits bridge deallocation")
  func releaseCancelsPendingProviderTicket() async throws {
    let provider = SuspendingBridgeDocumentProvider()
    let transport = RecordingDiffRendererTransport()
    let identity = providerLifecycleIdentity()
    var bridge: DiffRendererBridge? = DiffRendererBridge(identity: identity, transport: transport)
    weak var weakBridge = bridge
    _ = await bridge?.receiveReady(identity, isMainFrame: true)
    let delivery = Task { [weak bridge] in
      guard let bridge else { throw DiffRendererBridgeError.superseded }
      try await bridge.deliver(using: provider)
    }
    let operation = await provider.waitForOperation()

    try await bridge?.release()
    bridge = nil
    let wasCancelledByRelease = operation.isComplete
    #expect(wasCancelledByRelease)
    if !wasCancelledByRelease { operation.cancel() }
    await #expect(throws: DiffRendererBridgeError.superseded) { try await delivery.value }
    for _ in 0..<10 { await Task.yield() }

    #expect(weakBridge == nil)
    operation.succeed(document: providerLifecycleDocument(identity), failure: nil)
    #expect(transport.envelopes.map(\.operation) == [.release])
  }

  @Test("supersession cancels a pending provider ticket and rejects its late result")
  func supersessionCancelsPendingProviderTicket() async throws {
    let provider = SuspendingBridgeDocumentProvider()
    let transport = RecordingDiffRendererTransport()
    let first = providerLifecycleIdentity()
    let second = DiffRendererIdentity(
      requestID: "request-2", paneID: "pane-1", documentID: "document-2", generation: 2)
    let bridge = DiffRendererBridge(identity: first, transport: transport)
    _ = await bridge.receiveReady(first, isMainFrame: true)
    let delivery = Task { try await bridge.deliver(using: provider) }
    let operation = await provider.waitForOperation()

    let supersession = Task { try await bridge.supersede(with: second) }
    while transport.envelopes.isEmpty { await Task.yield() }
    await transport.waitForConfigurationCount(1)
    #expect(await bridge.receiveReady(second, isMainFrame: true) == .accepted)
    try await supersession.value

    let wasCancelledBySupersession = operation.isComplete
    #expect(wasCancelledBySupersession)
    if !wasCancelledBySupersession { operation.cancel() }
    await #expect(throws: DiffRendererBridgeError.superseded) { try await delivery.value }
    operation.succeed(document: providerLifecycleDocument(first), failure: nil)
    for _ in 0..<10 { await Task.yield() }

    #expect(transport.envelopes.map(\.operation) == [.cancelRequest])
    #expect(transport.envelopes.map(\.sequence) == [0])
  }
}

private final class SuspendingBridgeDocumentProvider: DiffDocumentProviding, @unchecked Sendable {
  private let lock = NSLock()
  private var operation: DiffDocumentProviderOperationTicket?

  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation {
    let operation = DiffDocumentProviderOperationTicket(request: request)
    lock.withLock { self.operation = operation }
    return operation
  }

  func waitForOperation() async -> DiffDocumentProviderOperationTicket {
    while true {
      if let operation = lock.withLock({ operation }) { return operation }
      await Task.yield()
    }
  }
}

private func providerLifecycleIdentity() -> DiffRendererIdentity {
  DiffRendererIdentity(
    requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
}

private func providerLifecycleDocument(_ identity: DiffRendererIdentity) -> DiffDocument {
  DiffDocument(
    documentID: identity.documentID,
    sourceKey: "provider-lifecycle",
    generation: identity.generation,
    files: [],
    summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
    renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
    capabilities: .disabled
  )
}

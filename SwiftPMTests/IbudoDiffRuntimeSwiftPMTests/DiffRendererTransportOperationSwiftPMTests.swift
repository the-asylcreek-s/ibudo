import Foundation
import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer transport operation ownership")
struct DiffRendererTransportOperationSwiftPMTests {
  @Test("successful delivery awaits each explicitly owned operation")
  func successfulDelivery() async throws {
    let transport = OperationRecordingTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)

    try await bridge.deliver(operationDocument())

    #expect(await transport.operations == [.beginDocument, .appendItems, .completeDocument])
  }

  @Test("file activation sends only the stable file identity")
  func fileActivation() async throws {
    let transport = OperationRecordingTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    try await bridge.deliver(operationDocument())

    try await bridge.activateFile("file-1")

    #expect(await transport.operations.last == .activateFile)
  }

  @Test("cancel before attachment retires the operation and cancels later attachment")
  func cancelBeforeAttachment() async {
    let operation = DiffRendererTransportOperationTicket()
    let cancellations = LockedCounter()

    operation.cancel()
    operation.attachCancellation { cancellations.increment() }
    operation.succeed(operationAcknowledgement())

    #expect(operation.isComplete)
    #expect(cancellations.value == 1)
    await #expect(throws: DiffRendererBridgeError.superseded) {
      try await operation.value()
    }
  }

  @Test("cancelling a suspended operation releases its waiter and ignores late completion")
  func cancelSuspendedOperation() async {
    let operation = DiffRendererTransportOperationTicket()
    let waiter = Task { try await operation.value() }
    await Task.yield()

    operation.cancel()
    await #expect(throws: DiffRendererBridgeError.superseded) {
      try await waiter.value
    }

    operation.succeed(operationAcknowledgement())
    await #expect(throws: DiffRendererBridgeError.superseded) {
      try await operation.value()
    }
  }

  @Test("concurrent cancel and completion resolve exactly once")
  func concurrentCancelAndCompletion() async {
    for _ in 0..<100 {
      let operation = DiffRendererTransportOperationTicket()
      let acknowledgement = operationAcknowledgement()
      await withTaskGroup(of: Void.self) { group in
        group.addTask { operation.cancel() }
        group.addTask { operation.succeed(acknowledgement) }
      }

      do {
        #expect(try await operation.value() == acknowledgement)
      } catch {
        #expect(error as? DiffRendererBridgeError == .superseded)
      }
      #expect(operation.isComplete)
    }
  }
}

private final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }

  func increment() {
    lock.withLock { count += 1 }
  }
}

private final class ImmediateTransportOperation: DiffRendererTransportOperation, Sendable {
  let acknowledgement: DiffRendererAcknowledgement

  init(acknowledgement: DiffRendererAcknowledgement) {
    self.acknowledgement = acknowledgement
  }

  func value() async throws -> DiffRendererAcknowledgement { acknowledgement }
  func cancel() {}
  var isComplete: Bool { true }
}

private final class OperationRecordingTransport: DiffRendererTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedOperations: [DiffRendererRequestOperation] = []

  var operations: [DiffRendererRequestOperation] {
    lock.withLock { recordedOperations }
  }

  func beginSend(
    _ envelope: DiffRendererRequestEnvelope
  ) -> any DiffRendererTransportOperation {
    lock.withLock { recordedOperations.append(envelope.operation) }
    return ImmediateTransportOperation(
      acknowledgement: DiffRendererAcknowledgement(
        protocolVersion: envelope.protocolVersion,
        requestID: envelope.requestID,
        paneID: envelope.paneID,
        documentID: envelope.documentID,
        generation: envelope.generation,
        sequence: envelope.sequence
      ))
  }
}

private func operationDocument() -> DiffDocument {
  DiffDocument(
    documentID: "document-1",
    sourceKey: "operation-fixture",
    generation: 1,
    files: [
      DiffFile(
        fileID: "file-1",
        displayPath: "File.swift",
        oldDisplayPath: nil,
        status: .modified,
        stats: DiffStats(additions: 0, deletions: 0),
        language: "swift",
        isBinary: false,
        isGenerated: false,
        sizeClass: .renderable,
        sizeReasons: [],
        hunks: [],
        fallback: nil
      )
    ],
    summary: DiffDocumentSummary(filesChanged: 1, additions: 0, deletions: 0),
    renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
    capabilities: .disabled
  )
}

private func operationAcknowledgement() -> DiffRendererAcknowledgement {
  DiffRendererAcknowledgement(
    protocolVersion: .current,
    requestID: "request-1",
    paneID: "pane-1",
    documentID: "document-1",
    generation: 1,
    sequence: 0
  )
}

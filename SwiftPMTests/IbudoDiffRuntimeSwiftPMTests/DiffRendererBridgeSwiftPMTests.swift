import Foundation
import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer bounded bridge")
struct DiffRendererBridgeSwiftPMTests {
  @Test("delivery waits for identity ready and acknowledges bounded ordered batches")
  func boundedAcknowledgedDelivery() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 1
    )
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      budgets: DiffRendererBridgeBudgets(encodedBatchBytes: 4_096, itemsPerBatch: 2)
    )
    let document = makeDocument(fileCount: 5)

    let delivery = Task { try await bridge.deliver(document) }
    await Task.yield()
    #expect(await transport.envelopes.isEmpty)

    #expect(await bridge.receiveReady(identity, isMainFrame: false) == .rejected(.subframeEvent))
    #expect(await bridge.receiveReady(identity, isMainFrame: true) == .accepted)
    try await delivery.value

    let envelopes = await transport.envelopes
    #expect(
      envelopes.map(\.operation) == [
        .beginDocument, .appendItems, .appendItems, .appendItems, .completeDocument,
      ])
    #expect(envelopes.map(\.sequence) == [0, 1, 2, 3, 4])
    #expect(envelopes.compactMap(\.payload?.items).map(\.count) == [2, 2, 1])
    for envelope in envelopes where envelope.operation == .appendItems {
      #expect(try JSONEncoder().encode(envelope).count <= 4_096)
    }
  }

  @Test("mismatched acknowledgement stops sequencing")
  func mismatchedAcknowledgement() async {
    let transport = RecordingDiffRendererTransport(acknowledgementMutation: { acknowledgement in
      DiffRendererAcknowledgement(
        protocolVersion: acknowledgement.protocolVersion,
        requestID: acknowledgement.requestID,
        paneID: acknowledgement.paneID,
        documentID: acknowledgement.documentID,
        generation: acknowledgement.generation,
        sequence: acknowledgement.sequence + 1
      )
    })
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)

    await #expect(throws: DiffRendererBridgeError.mismatchedAcknowledgement) {
      try await bridge.deliver(makeDocument(fileCount: 1))
    }
    #expect(await transport.envelopes.count == 1)
  }

  @Test("numeric defaults remain the approved spike values")
  func numericDefaults() {
    #expect(DiffRendererBridgeBudgets.default.encodedBatchBytes == 262_144)
    #expect(DiffRendererBridgeBudgets.default.itemsPerBatch == 128)
    #expect(DiffRendererBridgeBudgets.default.workerPoolSize == 2)
    #expect(DiffRendererBridgeBudgets.default.highlightCacheEntries == 32)
    #expect(DiffRendererBridgeBudgets.default.hardDeliveredDocumentBytes == 8_388_608)
    #expect(DiffRendererBridgeBudgets.default.deletionHeavyDeletions == 1_000)
    #expect(DiffRendererBridgeBudgets.default.deletionHeavyPercent == 80)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.normalSourceBytes == 1_048_576)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.normalFileCount == 100)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.normalLineCount == 20_000)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.normalMaximumLineBytes == 16_384)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.hardSourceBytes == 8_388_608)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.hardFileCount == 500)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.hardLineCount == 100_000)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.hardMaximumLineBytes == 65_536)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.budget.highlightSourceBytes == 524_288)
    #expect(DiffRendererBridgeBudgets.default.renderPolicy.boundedFallbackBytes == 262_144)
  }

  @Test("injected highlight and hard byte boundaries normalize content before transport")
  func normalizationBoundaries() async throws {
    let budgets = boundaryBudgets()
    let below = try await deliveredFile(sourceBytes: 9, budgets: budgets)
    let equal = try await deliveredFile(sourceBytes: 10, budgets: budgets)
    let above = try await deliveredFile(sourceBytes: 11, budgets: budgets)
    let hardEqual = try await deliveredFile(sourceBytes: 30, budgets: budgets)
    let hardAbove = try await deliveredFile(sourceBytes: 31, budgets: budgets)

    #expect(below.hunks != nil)
    #expect(equal.hunks != nil)
    #expect(above.sizeClass == .large)
    #expect(above.sizeReasons.contains(.sourceBytes))
    #expect(above.hunks != nil)
    #expect(above.fallback == nil)
    #expect(hardEqual.sizeClass == .large)
    #expect(hardAbove.sizeClass == .unrenderable)
    #expect(hardAbove.fallback != nil)
  }

  @Test("pathological maximum-file documents share one exact raw fallback budget")
  func documentWideFallbackBudget() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let renderPolicy = DiffRenderPolicy(
      budget: DiffRenderBudget(
        normalSourceBytes: 1,
        normalFileCount: 1,
        normalLineCount: 1,
        normalMaximumLineBytes: 1,
        highlightSourceBytes: 1,
        hardSourceBytes: 1,
        hardFileCount: 500,
        hardLineCount: 1_000,
        hardMaximumLineBytes: 1_000
      ),
      boundedFallbackBytes: 64
    )
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      budgets: DiffRendererBridgeBudgets(renderPolicy: renderPolicy)
    )
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let files = (0..<500).map { index in
      measuredFile(id: "file-\(index)", content: "xxxxxxxx")
    }
    let document = DiffDocument(
      documentID: identity.documentID,
      sourceKey: "pathological",
      generation: identity.generation,
      files: files,
      summary: DiffDocumentSummary(filesChanged: 500, additions: 500, deletions: 0),
      renderPolicy: renderPolicy,
      capabilities: .disabled
    )

    try await bridge.deliver(document)

    let delivered = await transport.envelopes.compactMap(\.payload?.items).flatMap { $0 }
    let rawFallbackBytes = delivered.reduce(0) { total, file in
      guard case .boundedRawPatch(_, let availableBytes, _, _)? = file.fallback else {
        return total
      }
      return total + availableBytes
    }
    #expect(delivered.count == 500)
    #expect(delivered.allSatisfy { $0.hunks == nil })
    #expect(rawFallbackBytes == 64)
    #expect(
      delivered.filter {
        if case .metadataOnly? = $0.fallback { return true }
        return false
      }.count == 492)
  }

  @Test("provider-supplied raw fallbacks share the document budget")
  func suppliedFallbackBudget() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let renderPolicy = DiffRenderPolicy(
      budget: DiffRenderBudget(
        normalSourceBytes: 1_000,
        normalFileCount: 100,
        normalLineCount: 100,
        normalMaximumLineBytes: 100,
        highlightSourceBytes: 1_000,
        hardSourceBytes: 2_000,
        hardFileCount: 200,
        hardLineCount: 200,
        hardMaximumLineBytes: 200
      ),
      boundedFallbackBytes: 64
    )
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      budgets: DiffRendererBridgeBudgets(renderPolicy: renderPolicy)
    )
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let files = (0..<10).map { index in
      let file = measuredFile(id: "file-\(index)", content: "x")
      return DiffFile(
        fileID: file.fileID,
        displayPath: file.displayPath,
        oldDisplayPath: file.oldDisplayPath,
        status: file.status,
        stats: file.stats,
        language: file.language,
        isBinary: file.isBinary,
        isGenerated: file.isGenerated,
        sizeClass: file.sizeClass,
        sizeReasons: file.sizeReasons,
        hunks: file.hunks,
        fallback: .boundedRawPatch(
          content: String(repeating: "r", count: 32),
          availableBytes: 32,
          totalBytes: 32,
          isTruncated: false
        )
      )
    }
    let document = DiffDocument(
      documentID: identity.documentID,
      sourceKey: "supplied-fallbacks",
      generation: identity.generation,
      files: files,
      summary: DiffDocumentSummary(filesChanged: 10, additions: 10, deletions: 0),
      renderPolicy: renderPolicy,
      capabilities: .disabled
    )

    try await bridge.deliver(document)

    let delivered = await transport.envelopes.compactMap(\.payload?.items).flatMap { $0 }
    let rawFallbackBytes = delivered.reduce(0) { total, file in
      guard case .boundedRawPatch(_, let availableBytes, _, _)? = file.fallback else {
        return total
      }
      return total + availableBytes
    }
    #expect(delivered.allSatisfy { $0.hunks != nil })
    #expect(rawFallbackBytes == 64)
  }

  @Test("deletion-heavy count and ratio boundaries and generated flag are authoritative")
  func typedClassificationBoundaries() async throws {
    let budgets = boundaryBudgets()
    let belowCount = try await deliveredFile(
      sourceBytes: 1, additions: 0, deletions: 999, budgets: budgets)
    let exact = try await deliveredFile(
      sourceBytes: 1, additions: 250, deletions: 1_000, budgets: budgets)
    let belowRatio = try await deliveredFile(
      sourceBytes: 1, additions: 251, deletions: 1_000, budgets: budgets)
    let generated = try await deliveredFile(
      sourceBytes: 1, isGenerated: true, budgets: budgets)

    #expect(!belowCount.sizeReasons.contains(.deletionHeavy))
    #expect(exact.sizeClass == .large)
    #expect(exact.sizeReasons.contains(.deletionHeavy))
    #expect(!belowRatio.sizeReasons.contains(.deletionHeavy))
    #expect(generated.sizeClass == .large)
    #expect(generated.sizeReasons.contains(.generated))
  }

  @Test("deletion-heavy classification is independent for each file")
  func deletionHeavyClassificationIsPerFile() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let heavy = classifiedFile(id: "heavy", additions: 250, deletions: 1_000)
    let normal = classifiedFile(id: "normal", additions: 0, deletions: 0)
    let document = DiffDocument(
      documentID: identity.documentID,
      sourceKey: "mixed",
      generation: identity.generation,
      files: [heavy, normal],
      summary: DiffDocumentSummary(filesChanged: 2, additions: 250, deletions: 1_000),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: .disabled
    )

    try await bridge.deliver(document)

    let delivered = await transport.envelopes.compactMap(\.payload?.items).flatMap { $0 }
    #expect(delivered[0].sizeClass == .large)
    #expect(delivered[0].sizeReasons.contains(.deletionHeavy))
    #expect(delivered[1].sizeClass == .normal)
    #expect(!delivered[1].sizeReasons.contains(.deletionHeavy))
  }

  @Test("superseding a generation cancels the old request before readiness resets")
  func supersedingGenerationCancels() async throws {
    let transport = RecordingDiffRendererTransport()
    let first = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let second = DiffRendererIdentity(
      requestID: "request-2", paneID: "pane-1", documentID: "document-2", generation: 2
    )
    let bridge = DiffRendererBridge(identity: first, transport: transport)
    _ = await bridge.receiveReady(first, isMainFrame: true)
    try await bridge.deliver(makeDocument(fileCount: 1))

    let supersession = Task { try await bridge.supersede(with: second) }
    await transport.waitForConfigurationCount(1)

    #expect(await bridge.identity == second)
    #expect(await bridge.isReady == false)
    let staleEvent = DiffRendererEventEnvelope(
      protocolVersion: .current,
      requestID: first.requestID,
      paneID: first.paneID,
      documentID: first.documentID,
      generation: first.generation,
      eventID: "late-old-event",
      event: .renderCompleted
    )
    #expect(await bridge.receiveEvent(staleEvent, isMainFrame: true) == .rejected(.staleRequest))
    #expect(await bridge.receiveReady(second, isMainFrame: true) == .accepted)
    try await supersession.value

    let last = try #require(await transport.envelopes.last)
    #expect(last.operation == .cancelRequest)
    #expect(last.requestID == first.requestID)
    #expect(await bridge.isReady)
    #expect(await transport.configurations.last?.identity == second)
  }

  @Test("normal outbound stream waits for each exact acknowledgement before assigning sequence")
  func globallySerializedOutboundStream() async throws {
    let transport = SuspendingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)

    let delivery = Task { try await bridge.deliver(makeDocument(fileCount: 129)) }
    await transport.waitForEnvelopeCount(1)
    let restore = Task {
      try await bridge.restore(DiffRestoreHints(focusedTarget: nil, selection: nil))
    }
    await Task.yield()
    let update = Task {
      try await bridge.updateOptions(
        DiffRendererOptions(
          renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
          capabilities: .disabled
        ))
    }
    await Task.yield()
    for count in 1...6 {
      await transport.waitForEnvelopeCount(count)
      for _ in 0..<20 { await Task.yield() }
      #expect(await transport.envelopes.count == count)
      await transport.acknowledgeNext()
    }
    try await delivery.value
    try await restore.value
    try await update.value
    let release = Task { try await bridge.release() }
    await transport.waitForEnvelopeCount(7)
    await transport.acknowledgeNext()
    try await release.value

    let envelopes = await transport.envelopes
    #expect(envelopes.map(\.sequence) == Array(0..<7))
    #expect(Set(envelopes.map(\.sequence)).count == 7)
    #expect(await transport.maximumPendingAcknowledgements == 1)
  }

  @Test("readiness waiters are capped, cancellable, and drained by release")
  func boundedReadinessWaiters() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    let cancelled = Task { try await bridge.deliver(makeDocument(fileCount: 1)) }
    await Task.yield()
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }

    var deliveries: [Task<Void, any Error>] = []
    for _ in 0..<65 {
      deliveries.append(Task { try await bridge.deliver(makeDocument(fileCount: 1)) })
      for _ in 0..<5 { await Task.yield() }
    }
    for _ in 0..<500 { await Task.yield() }
    try await bridge.release()

    var resourceLimits = 0
    var superseded = 0
    for delivery in deliveries {
      do {
        try await delivery.value
      } catch DiffRendererBridgeError.resourceLimitExceeded {
        resourceLimits += 1
      } catch DiffRendererBridgeError.superseded {
        superseded += 1
      }
    }
    #expect(resourceLimits == 1)
    #expect(superseded == 64)
  }

  @Test("release becomes terminal without waiting behind a stuck acknowledgement")
  func releaseBypassesStuckAcknowledgement() async throws {
    let transport = SuspendingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let delivery = Task { try await bridge.deliver(makeDocument(fileCount: 1)) }
    await transport.waitForEnvelopeCount(1)

    let release = Task { try await bridge.release() }
    await transport.waitForEnvelopeCount(2)

    #expect(await bridge.isReady == false)
    #expect(await transport.envelopes.last?.operation == .release)
    await transport.acknowledge(sequence: 1)
    try await release.value
    delivery.cancel()
    await transport.acknowledge(sequence: 0)
  }

  @Test("released bridge deallocates before abandoned acknowledgement completes")
  func releasedBridgeDeallocatesBeforeLateAck() async throws {
    let transport = SuspendingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    var bridge: DiffRendererBridge? = DiffRendererBridge(identity: identity, transport: transport)
    weak var weakBridge = bridge
    _ = await bridge?.receiveReady(identity, isMainFrame: true)
    let delivery = Task { [weak bridge] in
      guard let bridge else { throw DiffRendererBridgeError.superseded }
      try await bridge.deliver(makeDocument(fileCount: 1))
    }
    await transport.waitForEnvelopeCount(1)
    let release = Task { [weak bridge] in try await bridge?.release() }
    await transport.waitForEnvelopeCount(2)
    bridge = nil
    await transport.acknowledge(sequence: 1)

    try await release.value
    await #expect(throws: DiffRendererBridgeError.superseded) { try await delivery.value }
    for _ in 0..<10 { await Task.yield() }
    #expect(weakBridge == nil)
    await transport.acknowledge(sequence: 0)
  }

  @Test("late events cannot reactivate or mutate a released bridge")
  func lateEventsAfterRelease() async throws {
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let consumer = RecordingIntentConsumer()
    let bridge = DiffRendererBridge(
      identity: identity, transport: RecordingDiffRendererTransport(), intentConsumer: consumer)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    try await bridge.release()
    let hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
    let events: [DiffRendererEventEnvelope] = [
      DiffRendererEventEnvelope(
        protocolVersion: .current, requestID: identity.requestID, paneID: identity.paneID,
        documentID: identity.documentID, generation: identity.generation, eventID: "action",
        event: .actionRequested,
        payload: DiffRendererEventPayload(intent: .copy(DiffCopyIntent(range: nil)))),
      DiffRendererEventEnvelope(
        protocolVersion: .current, requestID: identity.requestID, paneID: identity.paneID,
        documentID: identity.documentID, generation: identity.generation, eventID: "progress",
        event: .renderProgress,
        payload: DiffRendererEventPayload(
          progress: DiffRenderProgress(phase: .rendering, completedItems: 1, totalItems: 2))),
      DiffRendererEventEnvelope(
        protocolVersion: .current, requestID: identity.requestID, paneID: identity.paneID,
        documentID: identity.documentID, generation: identity.generation, eventID: "restore",
        event: .restoreHintsChanged, payload: DiffRendererEventPayload(restoreHints: hints)),
      DiffRendererEventEnvelope(
        protocolVersion: .current, requestID: identity.requestID, paneID: identity.paneID,
        documentID: identity.documentID, generation: identity.generation, eventID: "selection",
        event: .selectionChanged,
        payload: DiffRendererEventPayload(selectionChange: .cleared)),
    ]

    #expect(await bridge.receiveReady(identity, isMainFrame: true) == .rejected(.staleRequest))
    for event in events {
      #expect(await bridge.receiveEvent(event, isMainFrame: true) == .rejected(.staleRequest))
    }
    #expect(await bridge.isReady == false)
    #expect(await bridge.progress == nil)
    #expect(await bridge.restoreHints == nil)
    #expect(await bridge.selection == nil)
    #expect(await consumer.intents.isEmpty)
  }

  @Test("release drains readiness even when its terminal acknowledgement fails")
  func failedReleaseDrainsReadiness() async {
    let transport = RecordingDiffRendererTransport(acknowledgementMutation: { acknowledgement in
      DiffRendererAcknowledgement(
        protocolVersion: acknowledgement.protocolVersion,
        requestID: acknowledgement.requestID,
        paneID: acknowledgement.paneID,
        documentID: acknowledgement.documentID,
        generation: acknowledgement.generation,
        sequence: acknowledgement.sequence + 1
      )
    })
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    let delivery = Task { try await bridge.deliver(makeDocument(fileCount: 1)) }
    for _ in 0..<20 { await Task.yield() }

    await #expect(throws: DiffRendererBridgeError.mismatchedAcknowledgement) {
      try await bridge.release()
    }
    await #expect(throws: DiffRendererBridgeError.superseded) {
      try await delivery.value
    }
  }

  @Test("outbound waiters enforce their exact cap and preserve one in-flight send")
  func boundedOutboundWaiters() async throws {
    let transport = SuspendingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let resourceLimitSignal = OutboundResourceLimitSignal()
    let sends = (0..<66).map { _ in
      Task {
        do {
          try await bridge.restore(DiffRestoreHints(focusedTarget: nil, selection: nil))
        } catch DiffRendererBridgeError.resourceLimitExceeded {
          await resourceLimitSignal.observe()
          throw DiffRendererBridgeError.resourceLimitExceeded
        }
      }
    }
    await resourceLimitSignal.wait()
    for count in 1...65 {
      await transport.waitForEnvelopeCount(count)
      await transport.acknowledgeNext()
    }

    var completed = 0
    var resourceLimits = 0
    for send in sends {
      do {
        try await send.value
        completed += 1
      } catch DiffRendererBridgeError.resourceLimitExceeded {
        resourceLimits += 1
      }
    }
    #expect(completed == 65)
    #expect(resourceLimits == 1)
    #expect(await transport.maximumPendingAcknowledgements == 1)
  }

  @Test("in-flight supersede retires old events before late ack then configures the successor")
  func inFlightSupersede() async throws {
    let transport = SuspendingDiffRendererTransport()
    let first = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let second = DiffRendererIdentity(
      requestID: "request-2", paneID: "pane-1", documentID: "document-2", generation: 2
    )
    let bridge = DiffRendererBridge(identity: first, transport: transport)
    _ = await bridge.receiveReady(first, isMainFrame: true)
    let delivery = Task { try await bridge.deliver(makeDocument(fileCount: 1)) }
    await transport.waitForEnvelopeCount(1)
    await transport.acknowledgeNext()
    await transport.waitForEnvelopeCount(2)

    let supersession = Task { try await bridge.supersede(with: second) }
    while await bridge.identity != second { await Task.yield() }
    let oldEvent = DiffRendererEventEnvelope(
      protocolVersion: .current,
      requestID: first.requestID,
      paneID: first.paneID,
      documentID: first.documentID,
      generation: first.generation,
      eventID: "late-old-event",
      event: .renderCompleted
    )
    #expect(await bridge.receiveEvent(oldEvent, isMainFrame: true) == .rejected(.staleRequest))

    await transport.acknowledgeNext()
    await #expect(throws: DiffRendererBridgeError.superseded) { try await delivery.value }
    await transport.waitForEnvelopeCount(3)
    #expect(await transport.envelopes.last?.operation == .cancelRequest)
    await transport.acknowledgeNext()
    await transport.waitForConfigurationCount(1)
    #expect(await transport.configurations.last?.identity == second)
    _ = await bridge.receiveReady(second, isMainFrame: true)
    try await supersession.value

    let successor = Task {
      let document = makeDocument(fileCount: 1, documentID: second.documentID, generation: 2)
      try await bridge.deliver(document)
    }
    for count in 4...6 {
      await transport.waitForEnvelopeCount(count)
      await transport.acknowledgeNext()
    }
    try await successor.value
    #expect(await transport.envelopes.map(\.sequence) == Array(0..<6))
  }

  @Test("rapid supersessions skip an unadopted middle generation")
  func rapidSupersessionsCoalesce() async throws {
    let transport = SuspendingDiffRendererTransport()
    let first = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let second = DiffRendererIdentity(
      requestID: "request-2", paneID: "pane-1", documentID: "document-2", generation: 2)
    let third = DiffRendererIdentity(
      requestID: "request-3", paneID: "pane-1", documentID: "document-3", generation: 3)
    let bridge = DiffRendererBridge(identity: first, transport: transport)
    _ = await bridge.receiveReady(first, isMainFrame: true)
    let delivery = Task { try await bridge.deliver(makeDocument(fileCount: 1)) }
    await transport.waitForEnvelopeCount(1)
    await transport.acknowledgeNext()
    await transport.waitForEnvelopeCount(2)

    let firstSupersession = Task { try await bridge.supersede(with: second) }
    await transport.waitForEnvelopeCount(3)
    let secondSupersession = Task { try await bridge.supersede(with: third) }
    while await bridge.identity != third { await Task.yield() }
    await transport.acknowledge(sequence: 1)
    await #expect(throws: DiffRendererBridgeError.superseded) { try await delivery.value }

    #expect(await transport.envelopes.count == 3)
    await transport.acknowledge(sequence: 2)
    await transport.waitForConfigurationCount(1)
    #expect(await transport.configurations.map(\.identity) == [third])
    #expect(await bridge.receiveReady(second, isMainFrame: true) == .rejected(.staleGeneration))
    #expect(await bridge.receiveReady(third, isMainFrame: true) == .accepted)

    await #expect(throws: DiffRendererBridgeError.superseded) {
      try await firstSupersession.value
    }
    try await secondSupersession.value
    #expect(await transport.envelopes.map(\.sequence) == [0, 1, 2])
  }

  @Test("release during supersession targets the renderer-adopted identity")
  func releaseDuringSupersession() async throws {
    let transport = SuspendingDiffRendererTransport()
    let first = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let second = DiffRendererIdentity(
      requestID: "request-2", paneID: "pane-1", documentID: "document-2", generation: 2)
    let bridge = DiffRendererBridge(identity: first, transport: transport)
    _ = await bridge.receiveReady(first, isMainFrame: true)
    let delivery = Task { try await bridge.deliver(makeDocument(fileCount: 1)) }
    await transport.waitForEnvelopeCount(1)
    await transport.acknowledgeNext()
    await transport.waitForEnvelopeCount(2)

    let supersession = Task { try await bridge.supersede(with: second) }
    await transport.waitForEnvelopeCount(3)
    let release = Task { try await bridge.release() }
    await transport.waitForEnvelopeCount(4)

    let releaseEnvelope = try #require(await transport.envelopes.last)
    #expect(releaseEnvelope.operation == .release)
    #expect(releaseEnvelope.requestID == first.requestID)
    #expect(releaseEnvelope.generation == first.generation)
    #expect(await transport.envelopes.map(\.sequence) == [0, 1, 2, 3])
    await transport.acknowledge(sequence: 3)
    try await release.value

    await transport.acknowledge(sequence: 2)
    await #expect(throws: DiffRendererBridgeError.superseded) { try await delivery.value }
    await #expect(throws: DiffRendererBridgeError.superseded) { try await supersession.value }
  }

  @Test("validated progress and restore hints remain transient bridge state")
  func transientState() async {
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: RecordingDiffRendererTransport())
    let progress = DiffRenderProgress(phase: .degraded, completedItems: 0, totalItems: nil)
    let progressEvent = DiffRendererEventEnvelope(
      protocolVersion: .current,
      requestID: identity.requestID,
      paneID: identity.paneID,
      documentID: identity.documentID,
      generation: identity.generation,
      eventID: "progress-1",
      event: .renderProgress,
      payload: DiffRendererEventPayload(
        progress: progress,
        degradedCode: .fileRailUnavailable
      )
    )
    let hints = DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(fileID: "file-1", hunkID: nil, lineID: nil),
      selection: nil
    )
    let hintsEvent = DiffRendererEventEnvelope(
      protocolVersion: .current,
      requestID: identity.requestID,
      paneID: identity.paneID,
      documentID: identity.documentID,
      generation: identity.generation,
      eventID: "hints-1",
      event: .restoreHintsChanged,
      payload: DiffRendererEventPayload(restoreHints: hints)
    )

    #expect(await bridge.receiveEvent(progressEvent, isMainFrame: true) == .accepted)
    _ = await bridge.receiveEvent(hintsEvent, isMainFrame: true)

    #expect(await bridge.progress == progress)
    #expect(await bridge.restoreHints == hints)
  }

  @Test("validated live selection and focus synthesize persistence hints")
  func liveSelectionAndFocusSynthesizeRestoreHints() async {
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let bridge = DiffRendererBridge(identity: identity, transport: RecordingDiffRendererTransport())
    let selection = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .new, offset: 0),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .new, offset: 4))
    let focused = DiffFocusedTargetAnchor(
      fileID: "file-1", hunkID: "hunk-1", lineID: "line-1")
    let selectionEvent = DiffRendererEventEnvelope(
      protocolVersion: .current, requestID: identity.requestID, paneID: identity.paneID,
      documentID: identity.documentID, generation: identity.generation, eventID: "selection-1",
      event: .selectionChanged,
      payload: DiffRendererEventPayload(selectionChange: .set(selection)))
    let focusEvent = DiffRendererEventEnvelope(
      protocolVersion: .current, requestID: identity.requestID, paneID: identity.paneID,
      documentID: identity.documentID, generation: identity.generation, eventID: "focus-1",
      event: .focusedTargetChanged,
      payload: DiffRendererEventPayload(focusedTargetChange: .set(focused)))

    #expect(await bridge.receiveEvent(selectionEvent, isMainFrame: true) == .accepted)
    #expect(await bridge.restoreHints == DiffRestoreHints(focusedTarget: nil, selection: selection))
    #expect(await bridge.receiveEvent(focusEvent, isMainFrame: true) == .accepted)
    #expect(
      await bridge.restoreHints
        == DiffRestoreHints(focusedTarget: focused, selection: selection))
  }

  @Test("options restore hints and release use acknowledged ordered operations")
  func auxiliaryOperations() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    try await bridge.deliver(makeDocument(fileCount: 1))
    let hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
    try await bridge.updateOptions(
      DiffRendererOptions(
        renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
        capabilities: .disabled
      )
    )
    try await bridge.restore(hints)
    try await bridge.release()

    #expect(
      Array(await transport.envelopes.map(\.operation).suffix(3)) == [
        .updateOptions, .restoreHints, .release,
      ])
  }

}

private func makeDocument(
  fileCount: Int,
  documentID: String = "document-1",
  generation: Int = 1
) -> DiffDocument {
  let files = (0..<fileCount).map { index in
    DiffFile(
      fileID: "file-\(index)",
      displayPath: "Sources/File\(index).swift",
      oldDisplayPath: nil,
      status: .modified,
      stats: DiffStats(additions: 1, deletions: 0),
      language: "swift",
      isBinary: false,
      isGenerated: false,
      sizeClass: .normal,
      sizeReasons: [],
      hunks: [],
      fallback: nil
    )
  }
  return DiffDocument(
    documentID: documentID,
    sourceKey: "fixture",
    generation: generation,
    files: files,
    summary: DiffDocumentSummary(filesChanged: fileCount, additions: fileCount, deletions: 0),
    renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
    capabilities: .disabled
  )
}

private func measuredFile(id: String, content: String) -> DiffFile {
  DiffFile(
    fileID: id,
    displayPath: "Sources/\(id).swift",
    oldDisplayPath: nil,
    status: .modified,
    stats: DiffStats(additions: 1, deletions: 0),
    language: "swift",
    isBinary: false,
    isGenerated: false,
    sizeClass: .normal,
    sizeReasons: [],
    hunks: [
      DiffHunk(
        hunkID: "\(id)-hunk",
        header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 1),
        newRange: DiffRange(start: 1, count: 1),
        lines: [
          DiffLine(
            lineID: "\(id)-line",
            kind: .addition,
            oldLineNumber: nil,
            newLineNumber: 1,
            content: content
          )
        ]
      )
    ],
    fallback: nil
  )
}

private func classifiedFile(id: String, additions: Int, deletions: Int) -> DiffFile {
  let file = measuredFile(id: id, content: "value")
  return DiffFile(
    fileID: file.fileID,
    displayPath: file.displayPath,
    oldDisplayPath: file.oldDisplayPath,
    status: file.status,
    stats: DiffStats(additions: additions, deletions: deletions),
    language: file.language,
    isBinary: file.isBinary,
    isGenerated: file.isGenerated,
    sizeClass: file.sizeClass,
    sizeReasons: file.sizeReasons,
    hunks: file.hunks,
    fallback: file.fallback
  )
}

private func boundaryBudgets() -> DiffRendererBridgeBudgets {
  DiffRendererBridgeBudgets(
    renderPolicy: DiffRenderPolicy(
      budget: DiffRenderBudget(
        normalSourceBytes: 20,
        normalFileCount: 10,
        normalLineCount: 10,
        normalMaximumLineBytes: 100,
        highlightSourceBytes: 10,
        hardSourceBytes: 30,
        hardFileCount: 20,
        hardLineCount: 20,
        hardMaximumLineBytes: 200
      ),
      boundedFallbackBytes: 16
    )
  )
}

private func deliveredFile(
  sourceBytes: Int,
  additions: Int = 1,
  deletions: Int = 0,
  isGenerated: Bool = false,
  budgets: DiffRendererBridgeBudgets
) async throws -> DiffFile {
  let transport = RecordingDiffRendererTransport()
  let identity = DiffRendererIdentity(
    requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
  )
  let bridge = DiffRendererBridge(identity: identity, transport: transport, budgets: budgets)
  _ = await bridge.receiveReady(identity, isMainFrame: true)
  let file = DiffFile(
    fileID: "measured-file",
    displayPath: "Measured.swift",
    oldDisplayPath: nil,
    status: .modified,
    stats: DiffStats(additions: additions, deletions: deletions),
    language: "swift",
    isBinary: false,
    isGenerated: isGenerated,
    sizeClass: .unrenderable,
    sizeReasons: [.maximumLineBytes],
    hunks: [
      DiffHunk(
        hunkID: "measured-hunk",
        header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 1),
        newRange: DiffRange(start: 1, count: 1),
        lines: [
          DiffLine(
            lineID: "measured-line",
            kind: .addition,
            oldLineNumber: nil,
            newLineNumber: 1,
            content: String(repeating: "x", count: sourceBytes)
          )
        ]
      )
    ],
    fallback: nil
  )
  let document = DiffDocument(
    documentID: identity.documentID,
    sourceKey: "measured-source",
    generation: identity.generation,
    files: [file],
    summary: DiffDocumentSummary(
      filesChanged: 1, additions: additions, deletions: deletions),
    renderPolicy: budgets.renderPolicy,
    capabilities: .disabled
  )
  try await bridge.deliver(document)
  let append = try #require(await transport.envelopes.first { $0.operation == .appendItems })
  return try #require(append.payload?.items?.first)
}

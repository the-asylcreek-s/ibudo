import Foundation
import IbudoCore
@_spi(Testing) import IbudoDiffRuntime
import Testing

@Suite("Diff renderer file rail")
struct DiffRendererFileRailSwiftPMTests {
  @Test("normalization preserves file rail metadata and opaque action IDs")
  func normalizationPreservesFileRailMetadata() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = Self.identity()
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let document = try Self.document(identity: identity, actionID: "action-1")

    try await bridge.deliver(document)

    let metadata = try #require(
      transport.envelopes.first { $0.operation == .beginDocument }?
        .payload?.documentMetadata
    )
    #expect(metadata.fileRail == document.fileRail)
    #expect(metadata.fileRail?.isVisible == true)
    #expect(metadata.fileRail?.filterText == "")
    #expect(metadata.fileRail?.rows.first?.stageActionID?.rawValue == "action-1")
    #expect(metadata.changesPane == document.changesPane)
    #expect(
      transport.envelopes.first { $0.operation == .appendItems }?
        .payload?.items?.first?.lane == .unstaged
    )
  }

  @Test("same-generation pane and file updates avoid document redelivery")
  func sameGenerationUpdatesUseTargetedOperations() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = Self.identity()
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let document = try Self.document(identity: identity, actionID: "action-1")
    try await bridge.deliver(document)

    try await bridge.updateChangesPane(document)
    try await bridge.replaceFile(try #require(document.files.first), in: document)

    #expect(
      Array(transport.envelopes.map(\.operation).suffix(5)) == [
        .updateOptions,
        .updateChangesPane,
        .beginFileUpdate,
        .appendFileUpdate,
        .completeFileUpdate,
      ])
    #expect(
      transport.envelopes.first { $0.operation == .updateChangesPane }?
        .payload?.changesPane == document.changesPane)
    #expect(
      transport.envelopes.first { $0.operation == .appendFileUpdate }?
        .payload?.fileID == document.files.first?.fileID)
  }

  @Test("only current delivered file action IDs are accepted")
  func currentDeliveredFileActionsAreAccepted() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = Self.identity()
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    try await bridge.deliver(try Self.document(identity: identity, actionID: "action-1"))

    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-1"), isMainFrame: true
      ) == .accepted
    )
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "forged"), isMainFrame: true
      ) == .rejected(.malformedPayload)
    )

    try await bridge.deliver(try Self.document(identity: identity, actionID: "action-2"))
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-1"), isMainFrame: true
      ) == .rejected(.malformedPayload)
    )
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-2"), isMainFrame: true
      ) == .accepted
    )
  }

  @Test("replacement retires old actions before begin acknowledgement")
  func replacementRetiresActionsBeforeBeginAcknowledgement() async throws {
    let transport = SuspendingDiffRendererTransport()
    let identity = Self.identity()
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)

    let firstDelivery = Task {
      try await bridge.deliver(try Self.document(identity: identity, actionID: "action-1"))
    }
    for count in 1...3 {
      await transport.waitForEnvelopeCount(count)
      transport.acknowledgeNext()
    }
    try await firstDelivery.value

    let replacement = Task {
      try await bridge.deliver(try Self.document(identity: identity, actionID: "action-2"))
    }
    await transport.waitForEnvelopeCount(4)
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-1"), isMainFrame: true
      ) == .rejected(.malformedPayload)
    )
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-2"), isMainFrame: true
      ) == .rejected(.malformedPayload)
    )

    for count in 5...6 {
      transport.acknowledgeNext()
      await transport.waitForEnvelopeCount(count)
    }
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-2"), isMainFrame: true
      ) == .rejected(.malformedPayload)
    )
    transport.acknowledgeNext()
    try await replacement.value

    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-2"), isMainFrame: true
      ) == .accepted
    )
  }

  @Test("supersession and release retire delivered file action IDs")
  func lifecycleRetiresDeliveredFileActions() async throws {
    let transport = RecordingDiffRendererTransport()
    let first = Self.identity()
    let second = Self.identity(requestID: "request-2", documentID: "document-2", generation: 2)
    let bridge = DiffRendererBridge(identity: first, transport: transport)
    _ = await bridge.receiveReady(first, isMainFrame: true)
    try await bridge.deliver(try Self.document(identity: first, actionID: "action-1"))

    let supersession = Task { try await bridge.supersede(with: second) }
    await transport.waitForConfigurationCount(1)
    _ = await bridge.receiveReady(second, isMainFrame: true)
    try await supersession.value

    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: second, actionID: "action-1"), isMainFrame: true
      ) == .rejected(.malformedPayload)
    )
    try await bridge.deliver(try Self.document(identity: second, actionID: "action-2"))
    try await bridge.release()
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: second, actionID: "action-2"), isMainFrame: true
      ) == .rejected(.staleRequest)
    )
  }

  @Test("newest same-identity pre-ready delivery exclusively owns content and actions")
  func newestPreReadyDeliveryOwnsRendererState() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = Self.identity()
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    let older = Task {
      try await bridge.deliver(
        try Self.document(identity: identity, actionID: "action-old", sourceKey: "old"))
    }
    while await bridge.pendingReadinessCount < 1 { await Task.yield() }
    let newer = Task {
      try await bridge.deliver(
        try Self.document(identity: identity, actionID: "action-new", sourceKey: "new"))
    }
    while await bridge.pendingReadinessCount < 2 { await Task.yield() }

    _ = await bridge.receiveReady(identity, isMainFrame: true)

    await #expect(throws: DiffRendererBridgeError.superseded) { try await older.value }
    try await newer.value
    let beginnings = transport.envelopes.filter { $0.operation == .beginDocument }
    #expect(beginnings.count == 1)
    #expect(beginnings.first?.payload?.documentMetadata?.sourceKey == "new")
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-old"), isMainFrame: true
      ) == .rejected(.malformedPayload)
    )
    #expect(
      await bridge.receiveEvent(
        try Self.event(identity: identity, actionID: "action-new"), isMainFrame: true
      ) == .accepted
    )
  }

  private static func identity(
    requestID: String = "request-1",
    documentID: String = "document-1",
    generation: Int = 1
  ) -> DiffRendererIdentity {
    DiffRendererIdentity(
      requestID: requestID,
      paneID: "pane-1",
      documentID: documentID,
      generation: generation
    )
  }

  private static func document(
    identity: DiffRendererIdentity,
    actionID: String,
    sourceKey: String = "file-rail"
  ) throws -> DiffDocument {
    let file = DiffFile(
      fileID: "file-1",
      displayPath: "Sources/File.swift",
      oldDisplayPath: nil,
      status: .modified,
      stats: DiffStats(additions: 1, deletions: 0),
      language: "swift",
      isBinary: false,
      isGenerated: false,
      sizeClass: .renderable,
      sizeReasons: [],
      hunks: [],
      fallback: nil,
      lane: .unstaged
    )
    let row = try DiffFileRailRow(
      rowID: "row-1",
      path: RepositoryRelativePath("Sources/File.swift"),
      status: .modified,
      stagedState: .unstaged,
      additions: 1,
      deletions: 0,
      isConflicted: false,
      isPending: false,
      contentState: .current,
      stageActionID: DiffOpaqueActionID(actionID),
      unstageActionID: nil
    )
    let rail = try DiffFileRailSnapshot(rows: [row])
    let projection = ChangesPaneProjection(
      protocolVersion: .current,
      paneContentID: identity.paneID,
      repositoryID: "repository-opaque-1",
      repositoryDisplayLabel: "ibudo",
      revision: 1,
      requestID: identity.requestID,
      documentID: identity.documentID,
      generation: identity.generation,
      sourceMode: .workingTree,
      selectedRelativeFile: nil,
      phase: .ready,
      contentState: .current,
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
      fileRail: rail,
      capabilities: ChangesPaneProjectionCapabilities(
        availableSourceModes: ChangesPaneDiffMode.allCases,
        canRefresh: true,
        canRetry: false,
        canToggleFileRail: true),
      pendingOperation: nil,
      failure: nil,
      restoreValues: [:])
    return DiffDocument(
      documentID: identity.documentID,
      sourceKey: sourceKey,
      generation: identity.generation,
      files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: DiffRendererCapabilities(fileAction: true),
      fileRail: rail,
      changesPane: projection
    )
  }

  private static func event(
    identity: DiffRendererIdentity,
    actionID: String
  ) throws -> DiffRendererEventEnvelope {
    DiffRendererEventEnvelope(
      protocolVersion: .current,
      requestID: identity.requestID,
      paneID: identity.paneID,
      documentID: identity.documentID,
      generation: identity.generation,
      eventID: UUID().uuidString,
      event: .actionRequested,
      payload: DiffRendererEventPayload(
        intent: .invokeFileAction(
          DiffFileActionIntent(actionID: try DiffOpaqueActionID(actionID))))
    )
  }
}

import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer bridge native restore state")
struct DiffRendererBridgeRestoreSwiftPMTests {
  @Test("acknowledged native restore updates bridge state without renderer events")
  func acknowledgedNativeRestoreUpdatesBridgeState() async throws {
    let identity = makeIdentity()
    let bridge = DiffRendererBridge(
      identity: identity, transport: RecordingDiffRendererTransport())
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let focused = DiffFocusedTargetAnchor(
      fileID: "file-1", hunkID: "hunk-1", lineID: "line-1")
    let selection = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .new, offset: 0),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .new, offset: 3)
    )
    let hints = DiffRestoreHints(focusedTarget: focused, selection: selection)

    try await bridge.restore(hints)

    #expect(await bridge.restoreHints == hints)
    #expect(await bridge.focusedTarget == focused)
    #expect(await bridge.selection == selection)
  }

  @Test("failed native restore does not update bridge state")
  func failedNativeRestoreDoesNotUpdateBridgeState() async {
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
    let identity = makeIdentity()
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let hints = makeHints()

    await #expect(throws: DiffRendererBridgeError.mismatchedAcknowledgement) {
      try await bridge.restore(hints)
    }

    #expect(await bridge.restoreHints == nil)
    #expect(await bridge.focusedTarget == nil)
    #expect(await bridge.selection == nil)
  }

  @Test("superseded native restore does not update bridge state")
  func supersededNativeRestoreDoesNotUpdateBridgeState() async throws {
    let transport = SuspendingDiffRendererTransport()
    let identity = makeIdentity()
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let restore = Task { try await bridge.restore(makeHints()) }
    await transport.waitForEnvelopeCount(1)
    let release = Task { try await bridge.release() }
    await transport.waitForEnvelopeCount(2)
    transport.acknowledge(sequence: 1)

    try await release.value
    await #expect(throws: DiffRendererBridgeError.superseded) { try await restore.value }
    #expect(await bridge.restoreHints == nil)
    #expect(await bridge.focusedTarget == nil)
    #expect(await bridge.selection == nil)
  }

  private func makeIdentity() -> DiffRendererIdentity {
    DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
  }

  private func makeHints() -> DiffRestoreHints {
    DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(fileID: "file-1", hunkID: nil, lineID: nil),
      selection: nil)
  }
}

import Foundation
import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer file delivery")
struct DiffRendererHardFileCapSwiftPMTests {
  @Test("file count does not omit diff content")
  func fileCountDoesNotOmitContent() async throws {
    let transport = FileCountRecordingTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let bridge = DiffRendererBridge(identity: identity, transport: transport)
    _ = await bridge.receiveReady(identity, isMainFrame: true)

    try await bridge.deliver(fileCountDocument(fileCount: 501))

    let files = transport.envelopes.compactMap(\.payload?.items).flatMap { $0 }
    #expect(files.count == 501)
    #expect(files.map(\.fileID) == (0..<501).map { "file-\($0)" })
    #expect(files.allSatisfy { $0.hunks?.count == 1 && $0.fallback == nil })
  }
}

private final class FileCountRecordingTransport: DiffRendererTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedEnvelopes: [DiffRendererRequestEnvelope] = []

  var envelopes: [DiffRendererRequestEnvelope] { lock.withLock { recordedEnvelopes } }

  func beginSend(
    _ envelope: DiffRendererRequestEnvelope
  ) -> any DiffRendererTransportOperation {
    lock.withLock { recordedEnvelopes.append(envelope) }
    let operation = DiffRendererTransportOperationTicket()
    operation.succeed(
      DiffRendererAcknowledgement(
        protocolVersion: envelope.protocolVersion, requestID: envelope.requestID,
        paneID: envelope.paneID, documentID: envelope.documentID,
        generation: envelope.generation, sequence: envelope.sequence))
    return operation
  }
}

private func fileCountDocument(fileCount: Int) -> DiffDocument {
  DiffDocument(
    documentID: "document-1", sourceKey: "file-count-fixture", generation: 1,
    files: (0..<fileCount).map(fileCountFile),
    summary: DiffDocumentSummary(filesChanged: fileCount, additions: fileCount, deletions: 0),
    renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy, capabilities: .disabled)
}

private func fileCountFile(index: Int) -> DiffFile {
  DiffFile(
    fileID: "file-\(index)", displayPath: "Sources/File\(index).swift", oldDisplayPath: nil,
    status: .modified, stats: DiffStats(additions: 1, deletions: 0), language: "swift",
    isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [],
    hunks: [
      DiffHunk(
        hunkID: "hunk-\(index)", header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 1), newRange: DiffRange(start: 1, count: 1),
        lines: [
          DiffLine(
            lineID: "line-\(index)", kind: .addition, oldLineNumber: nil,
            newLineNumber: 1, content: "content-\(index)")
        ])
    ], fallback: nil)
}

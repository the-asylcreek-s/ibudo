import Foundation
import IbudoCore
import Testing

@testable import IbudoDiffRuntime

@Suite("Diff renderer unbounded content delivery")
struct DiffRendererBoundedDeliverySwiftPMTests {
  @Test("a renderable file larger than one envelope is fragmented without content loss")
  func oversizedRenderableFileIsFragmented() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = identity()
    let bridge = DiffRendererBridge(
      identity: identity, transport: transport,
      budgets: DiffRendererBridgeBudgets(encodedBatchBytes: 1_024, itemsPerBatch: 128))
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let file = renderableFile(lineLength: 80, lineCount: 40)

    try await bridge.deliver(document(identity: identity, file: file))

    let appends = transport.envelopes.filter { $0.operation == .appendItems }
    #expect(appends.count > 1)
    let fragments = appends.flatMap { $0.payload?.items ?? [] }
    #expect(fragments.allSatisfy { $0.sizeClass == .renderable && $0.fallback == nil })
    #expect(fragments.flatMap { $0.hunks ?? [] }.flatMap(\.lines) == file.hunks?[0].lines)
  }

  @Test("a single line larger than the batch target is delivered intact")
  func oversizedLineIsDeliveredIntact() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = identity()
    let bridge = DiffRendererBridge(
      identity: identity, transport: transport,
      budgets: DiffRendererBridgeBudgets(encodedBatchBytes: 1_024, itemsPerBatch: 1))
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let file = renderableFile(lineLength: 100_000, lineCount: 1)

    try await bridge.deliver(document(identity: identity, file: file))

    let deliveredFiles = transport.envelopes.compactMap { $0.payload?.items?.first }
    let delivered = try #require(deliveredFiles.first)
    #expect(delivered.hunks?.first?.lines.first?.content.utf8.count == 100_000)
    #expect(delivered.fallback == nil)
  }

  private func identity() -> DiffRendererIdentity {
    DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
  }

  private func document(identity: DiffRendererIdentity, file: DiffFile) -> DiffDocument {
    DiffDocument(
      documentID: identity.documentID, sourceKey: file.displayPath,
      generation: identity.generation, files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy, capabilities: .disabled)
  }

  private func renderableFile(lineLength: Int, lineCount: Int) -> DiffFile {
    DiffFile(
      fileID: "long-file", displayPath: "Long.swift", oldDisplayPath: nil,
      status: .modified, stats: DiffStats(additions: lineCount, deletions: 0), language: "swift",
      isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: "long-hunk", header: "@@ -1 +1,\(lineCount) @@",
          oldRange: DiffRange(start: 1, count: 1),
          newRange: DiffRange(start: 1, count: lineCount),
          lines: (0..<lineCount).map { index in
            DiffLine(
              lineID: "line-\(index)", kind: .addition, oldLineNumber: nil,
              newLineNumber: index + 1, content: String(repeating: "x", count: lineLength))
          })
      ], fallback: nil)
  }
}

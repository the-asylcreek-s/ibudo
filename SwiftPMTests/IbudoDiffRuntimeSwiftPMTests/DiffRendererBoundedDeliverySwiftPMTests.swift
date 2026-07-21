import Foundation
import IbudoCore
import Testing

@testable import IbudoDiffRuntime

@Suite("Diff renderer bounded document delivery")
struct DiffRendererBoundedDeliverySwiftPMTests {
  @Test("a renderable file larger than one envelope is fragmented without content loss")
  func oversizedRenderableFileIsFragmented() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = identity()
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      budgets: DiffRendererBridgeBudgets(encodedBatchBytes: 1_024, itemsPerBatch: 128)
    )
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let oversizedFile = renderableFile()
    try await bridge.deliver(document(identity: identity, file: oversizedFile))

    let appends = transport.envelopes.filter { $0.operation == .appendItems }
    #expect(appends.count > 1)
    #expect(try appends.allSatisfy { try JSONEncoder().encode($0).count <= 1_024 })
    let fragments = appends.flatMap { $0.payload?.items ?? [] }
    #expect(fragments.allSatisfy { $0.fileID == "long-file" })
    #expect(fragments.allSatisfy { $0.sizeClass == .normal && $0.fallback == nil })
    #expect(fragments.flatMap { $0.hunks ?? [] }.flatMap(\.lines) == oversizedFile.hunks?[0].lines)
  }

  @Test("the hard delivered-document cap includes adversarial metadata")
  func hardDeliveredDocumentCapIncludesMetadata() async throws {
    let hardLimit = 4_096
    let metadata = String(repeating: "metadata", count: 1_000)
    let transport = RecordingDiffRendererTransport()
    let identity = identity()
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      budgets: DiffRendererBridgeBudgets(hardDeliveredDocumentBytes: hardLimit)
    )
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    try await bridge.deliver(document(identity: identity, file: metadataFile(metadata)))

    let retainedPayloads = transport.envelopes.filter {
      $0.operation == .beginDocument || $0.operation == .appendItems
    }.compactMap(\.payload)
    #expect(try JSONEncoder().encode(retainedPayloads).count <= hardLimit)
    let deliveredFiles = retainedPayloads.flatMap { $0.items ?? [] }
    #expect(deliveredFiles.count == 1)
    #expect(deliveredFiles[0].sizeClass == .unrenderable)
    guard case .unavailable? = deliveredFiles[0].fallback else {
      Issue.record("expected bounded unavailable fallback")
      return
    }
  }

  @Test("the hard delivered-document fallback retains only actionable file rail capability")
  func hardDeliveredDocumentFallbackRetainsFileAction() async throws {
    let identity = identity()
    let transport = RecordingDiffRendererTransport()
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      budgets: DiffRendererBridgeBudgets(hardDeliveredDocumentBytes: 4_096)
    )
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let actionID = try DiffOpaqueActionID("stage-file")
    let row = try DiffFileRailRow(
      rowID: "row", path: RepositoryRelativePath("file.txt"), status: .modified,
      stagedState: .unstaged, additions: 0, deletions: 0, isConflicted: false,
      isPending: false, contentState: .fallback, stageActionID: actionID,
      unstageActionID: nil)
    let source = document(identity: identity, file: metadataFile(String(repeating: "meta", count: 1_000)))
    let actionable = DiffDocument(
      documentID: source.documentID, sourceKey: source.sourceKey, generation: source.generation,
      files: source.files, summary: source.summary, renderPolicy: source.renderPolicy,
      capabilities: DiffRendererCapabilities(navigation: true, copy: true, fileAction: true),
      fileRail: try DiffFileRailSnapshot(rows: [row]))

    try await bridge.deliver(actionable)

    let metadata = try #require(
      transport.envelopes.first { $0.operation == .beginDocument }?.payload?.documentMetadata)
    #expect(metadata.options.capabilities == DiffRendererCapabilities(fileAction: true))
    #expect(metadata.fileRail?.rows.first?.stageActionID == actionID)
  }

  @Test("raw fallback preserves total UTF-8 bytes while retaining only its bounded prefix")
  func boundedRawFallbackPrefix() async throws {
    let transport = RecordingDiffRendererTransport()
    let identity = identity()
    let policy = DiffRenderPolicy(
      budget: DiffRenderBudget(
        normalSourceBytes: 1, normalFileCount: 10, normalLineCount: 10,
        normalMaximumLineBytes: 1, highlightSourceBytes: 1, hardSourceBytes: 2,
        hardFileCount: 10, hardLineCount: 10, hardMaximumLineBytes: 2),
      boundedFallbackBytes: 5)
    let bridge = DiffRendererBridge(
      identity: identity, transport: transport,
      budgets: DiffRendererBridgeBudgets(renderPolicy: policy))
    _ = await bridge.receiveReady(identity, isMainFrame: true)
    let file = DiffFile(
      fileID: "unicode", displayPath: "Unicode.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 2, deletions: 0), language: "swift", isBinary: false,
      isGenerated: false, sizeClass: .normal, sizeReasons: [],
      hunks: [DiffHunk(
        hunkID: "hunk", header: "@@ -0 +1,2 @@", oldRange: DiffRange(start: 0, count: 0),
        newRange: DiffRange(start: 1, count: 2), lines: [
          DiffLine(lineID: "one", kind: .addition, oldLineNumber: nil, newLineNumber: 1,
            content: "éé"),
          DiffLine(lineID: "two", kind: .addition, oldLineNumber: nil, newLineNumber: 2,
            content: "tail"),
        ])], fallback: nil)

    try await bridge.deliver(document(identity: identity, file: file))

    let deliveredFiles = transport.envelopes.compactMap { $0.payload?.items?.first }
    let delivered = try #require(deliveredFiles.first)
    guard case .boundedRawPatch(let content, let available, let total, let truncated)? =
      delivered.fallback
    else {
      Issue.record("expected bounded raw fallback")
      return
    }
    #expect(content == "éé\n")
    #expect(available == 5)
    #expect(total == 9)
    #expect(truncated)
  }

  private func identity() -> DiffRendererIdentity {
    DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1
    )
  }

  private func document(identity: DiffRendererIdentity, file: DiffFile) -> DiffDocument {
    DiffDocument(
      documentID: identity.documentID,
      sourceKey: file.displayPath,
      generation: identity.generation,
      files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: .disabled
    )
  }

  private func renderableFile() -> DiffFile {
    DiffFile(
      fileID: "long-file",
      displayPath: "Long.swift",
      oldDisplayPath: nil,
      status: .modified,
      stats: DiffStats(additions: 40, deletions: 0),
      language: "swift",
      isBinary: false,
      isGenerated: false,
      sizeClass: .normal,
      sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: "long-hunk",
          header: "@@ -1 +1 @@",
          oldRange: DiffRange(start: 1, count: 1),
          newRange: DiffRange(start: 1, count: 40),
          lines: (0..<40).map { index in
            DiffLine(
              lineID: "line-\(index)",
              kind: .addition,
              oldLineNumber: nil,
              newLineNumber: index + 1,
              content: String(repeating: "x", count: 80)
            )
          }
        )
      ],
      fallback: nil
    )
  }

  private func metadataFile(_ metadata: String) -> DiffFile {
    DiffFile(
      fileID: metadata,
      displayPath: metadata,
      oldDisplayPath: metadata,
      status: .modified,
      stats: DiffStats(additions: 0, deletions: 0),
      language: metadata,
      isBinary: false,
      isGenerated: false,
      sizeClass: .normal,
      sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: metadata,
          header: metadata,
          oldRange: DiffRange(start: 0, count: 0),
          newRange: DiffRange(start: 0, count: 0),
          lines: []
        )
      ],
      fallback: .unavailable(reason: metadata)
    )
  }
}

import Foundation
import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer hard file cap")
struct DiffRendererHardFileCapSwiftPMTests {
  @Test("exact hard file cap preserves all bounded files")
  func exactHardFileCap() async throws {
    let result = try await deliveredDocument(fileCount: 500)

    #expect(result.files.count == 500)
    #expect(result.files.allSatisfy { $0.hunks?.count == 1 })
    expectBoundedBatches(result.appendEnvelopes)
  }

  @Test("one file above the hard cap emits bounded metadata for the retained prefix")
  func oneAboveHardFileCap() async throws {
    let result = try await deliveredDocument(fileCount: 501)

    #expect(result.files.count == 500)
    #expect(result.files.map(\.fileID) == (0..<500).map { "file-\($0)" })
    expectHardBoundedFiles(result.files, omittedCount: 1)
    expectBoundedBatches(result.appendEnvelopes)
  }

  @Test("large file counts perform bounded prefix work and report every omission")
  func largeHardFileOverflow() async throws {
    let result = try await deliveredDocument(fileCount: 10_000)

    #expect(result.files.count == 500)
    #expect(result.files.last?.fileID == "file-499")
    expectHardBoundedFiles(result.files, omittedCount: 9_500)
    expectBoundedBatches(result.appendEnvelopes)
  }

  @Test("injected hard file cap controls retained metadata count")
  func injectedHardFileCap() async throws {
    let result = try await deliveredDocument(fileCount: 4, budgets: hardCapBudgets(fileCount: 3))

    #expect(result.files.count == 3)
    #expect(result.files.map(\.fileID) == ["file-0", "file-1", "file-2"])
    expectHardBoundedFiles(result.files, omittedCount: 1)
    expectBoundedBatches(result.appendEnvelopes)
  }

  private func expectHardBoundedFiles(_ files: [DiffFile], omittedCount: Int) {
    #expect(files.allSatisfy { $0.sizeClass == .unrenderable })
    #expect(files.allSatisfy { $0.sizeReasons.contains(.fileCount) })
    #expect(files.allSatisfy { $0.hunks == nil })
    #expect(files.allSatisfy { file in
      guard case .metadataOnly(let reason)? = file.fallback else { return false }
      let omission = omittedCount == 1 ? "1 file omitted" : "\(omittedCount) files omitted"
      return reason.contains(omission)
    })
    let rawFallbackBytes = files.reduce(0) { total, file in
      guard case .boundedRawPatch(_, let availableBytes, _, _)? = file.fallback else {
        return total
      }
      return total + availableBytes
    }
    #expect(rawFallbackBytes <= DiffRendererBridgeBudgets.default.renderPolicy.boundedFallbackBytes)
  }

  private func expectBoundedBatches(_ envelopes: [DiffRendererRequestEnvelope]) {
    #expect(envelopes.allSatisfy { ($0.payload?.items?.count ?? 0) <= 128 })
    #expect(envelopes.allSatisfy { envelope in
      let encodedBytes = (try? JSONEncoder().encode(envelope).count) ?? Int.max
      return encodedBytes <= 262_144
    })
  }

  private func deliveredDocument(
    fileCount: Int,
    budgets: DiffRendererBridgeBudgets = .default
  ) async throws -> DeliveredDocument {
    let transport = HardCapRecordingTransport()
    let identity = DiffRendererIdentity(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 1)
    let bridge = DiffRendererBridge(identity: identity, transport: transport, budgets: budgets)
    _ = await bridge.receiveReady(identity, isMainFrame: true)

    try await bridge.deliver(hardCapDocument(fileCount: fileCount))

    let appendEnvelopes = transport.envelopes.filter { $0.operation == .appendItems }
    return DeliveredDocument(
      files: appendEnvelopes.compactMap(\.payload?.items).flatMap { $0 },
      appendEnvelopes: appendEnvelopes
    )
  }
}

private func hardCapBudgets(fileCount: Int) -> DiffRendererBridgeBudgets {
  let defaults = DiffRendererBridgeBudgets.default.renderPolicy
  let budget = defaults.budget
  return DiffRendererBridgeBudgets(
    renderPolicy: DiffRenderPolicy(
      budget: DiffRenderBudget(
        normalSourceBytes: budget.normalSourceBytes,
        normalFileCount: budget.normalFileCount,
        normalLineCount: budget.normalLineCount,
        normalMaximumLineBytes: budget.normalMaximumLineBytes,
        highlightSourceBytes: budget.highlightSourceBytes,
        hardSourceBytes: budget.hardSourceBytes,
        hardFileCount: fileCount,
        hardLineCount: budget.hardLineCount,
        hardMaximumLineBytes: budget.hardMaximumLineBytes
      ),
      boundedFallbackBytes: defaults.boundedFallbackBytes
    )
  )
}

private struct DeliveredDocument {
  let files: [DiffFile]
  let appendEnvelopes: [DiffRendererRequestEnvelope]
}

private final class HardCapRecordingTransport: DiffRendererTransport, @unchecked Sendable {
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
        protocolVersion: envelope.protocolVersion,
        requestID: envelope.requestID,
        paneID: envelope.paneID,
        documentID: envelope.documentID,
        generation: envelope.generation,
        sequence: envelope.sequence
      ))
    return operation
  }
}

private func hardCapDocument(fileCount: Int) -> DiffDocument {
  DiffDocument(
    documentID: "document-1",
    sourceKey: "hard-cap-fixture",
    generation: 1,
    files: (0..<fileCount).map(hardCapFile),
    summary: DiffDocumentSummary(filesChanged: fileCount, additions: fileCount, deletions: 0),
    renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
    capabilities: .disabled
  )
}

private func hardCapFile(index: Int) -> DiffFile {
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
    hunks: [
      DiffHunk(
        hunkID: "hunk-\(index)",
        header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 1),
        newRange: DiffRange(start: 1, count: 1),
        lines: [
          DiffLine(
            lineID: "line-\(index)",
            kind: .addition,
            oldLineNumber: nil,
            newLineNumber: 1,
            content: "content-\(index)"
          )
        ]
      )
    ],
    fallback: nil
  )
}

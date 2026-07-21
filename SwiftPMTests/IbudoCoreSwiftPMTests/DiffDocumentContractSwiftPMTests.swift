import Foundation
import IbudoCore
import Testing

@Suite("DiffDocumentContract")
struct DiffDocumentContractSwiftPMTests {
  @Test
  func documentRoundTripsWithStableSourceNeutralIdentities() throws {
    let line = DiffLine(
      lineID: "line-1",
      kind: .addition,
      oldLineNumber: nil,
      newLineNumber: 4,
      content: "let value = 1"
    )
    let hunk = DiffHunk(
      hunkID: "hunk-1",
      header: "@@ -3,0 +4,1 @@",
      oldRange: DiffRange(start: 3, count: 0),
      newRange: DiffRange(start: 4, count: 1),
      lines: [line]
    )
    let file = DiffFile(
      fileID: "file-1",
      displayPath: "Sources/Feature.swift",
      oldDisplayPath: nil,
      status: .modified,
      stats: DiffStats(additions: 1, deletions: 0),
      language: "swift",
      isBinary: false,
      isGenerated: false,
      sizeClass: .normal,
      sizeReasons: [],
      hunks: [hunk],
      fallback: nil
    )
    let document = DiffDocument(
      documentID: "document-1",
      sourceKey: "captured-source-1",
      generation: 7,
      files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
      renderPolicy: DiffRenderPolicy(
        budget: DiffRenderBudget(
          normalSourceBytes: 100,
          normalFileCount: 2,
          normalLineCount: 10,
          normalMaximumLineBytes: 50,
          highlightSourceBytes: 60,
          hardSourceBytes: 200,
          hardFileCount: 4,
          hardLineCount: 20,
          hardMaximumLineBytes: 100
        ),
        boundedFallbackBytes: 40
      ),
      capabilities: .disabled
    )

    let data = try JSONEncoder().encode(document)
    let decoded = try JSONDecoder().decode(DiffDocument.self, from: data)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(decoded == document)
    #expect(decoded.files[0].hunks?[0].lines[0].lineID == "line-1")
    #expect(json["documentID"] as? String == "document-1")
    #expect(json["sourceKey"] as? String == "captured-source-1")
    #expect(!String(decoding: data, as: UTF8.self).contains("/Users/"))
  }

  @Test
  func capabilitiesDisableEveryActionByDefault() {
    #expect(DiffRendererCapabilities() == .disabled)
    #expect(
      DiffRendererCapabilities.disabled
        == DiffRendererCapabilities(
          navigation: false,
          copy: false,
          fileAction: false,
          discardHunk: false,
          commentChip: false
        )
    )
  }

  @Test
  func fileRenderItemsCarryOptionalSourceNeutralLaneIdentityWithoutHunks() throws {
    let legacyFile = Data(
      """
      {"fileID":"file-1","displayPath":"image.png","oldDisplayPath":null,"status":"modified","stats":{"additions":0,"deletions":0},"language":null,"isBinary":true,"isGenerated":false,"sizeClass":"unrenderable","sizeReasons":["binary"],"hunks":null,"fallback":{"type":"metadataOnly","reason":"Binary file"}}
      """.utf8
    )
    #expect(try JSONDecoder().decode(DiffFile.self, from: legacyFile).lane == nil)

    let staged = DiffFile(
      fileID: "file-1",
      displayPath: "image.png",
      oldDisplayPath: nil,
      status: .modified,
      stats: DiffStats(additions: 0, deletions: 0),
      language: nil,
      isBinary: true,
      isGenerated: false,
      sizeClass: .unrenderable,
      sizeReasons: [.binary],
      hunks: nil,
      fallback: .metadataOnly(reason: "Binary file"),
      lane: .staged
    )
    #expect(try JSONDecoder().decode(DiffFile.self, from: JSONEncoder().encode(staged)) == staged)
  }

  @Test
  func injectedBudgetClassifiesExactNormalAndHardBoundaries() {
    let budget = DiffRenderBudget(
      normalSourceBytes: 100,
      normalFileCount: 2,
      normalLineCount: 10,
      normalMaximumLineBytes: 50,
      highlightSourceBytes: 60,
      hardSourceBytes: 200,
      hardFileCount: 4,
      hardLineCount: 20,
      hardMaximumLineBytes: 100
    )

    #expect(
      budget.classify(
        DiffDocumentMeasurements(
          sourceBytes: 100,
          fileCount: 2,
          lineCount: 10,
          maximumLineBytes: 50
        )
      ) == DiffSizeClassification(sizeClass: .normal, reasons: [])
    )
    #expect(
      budget.classify(
        DiffDocumentMeasurements(
          sourceBytes: 101,
          fileCount: 2,
          lineCount: 10,
          maximumLineBytes: 50
        )
      ) == DiffSizeClassification(sizeClass: .large, reasons: [.sourceBytes])
    )
    #expect(
      budget.classify(
        DiffDocumentMeasurements(
          sourceBytes: 201,
          fileCount: 2,
          lineCount: 10,
          maximumLineBytes: 50
        )
      ) == DiffSizeClassification(sizeClass: .unrenderable, reasons: [.sourceBytes])
    )
    #expect(
      budget.classify(
        DiffDocumentMeasurements(
          sourceBytes: 100,
          fileCount: 3,
          lineCount: 11,
          maximumLineBytes: 51
        )
      )
        == DiffSizeClassification(
          sizeClass: .large,
          reasons: [.fileCount, .lineCount, .maximumLineBytes]
        )
    )
    #expect(
      budget.classify(
        DiffDocumentMeasurements(
          sourceBytes: 200,
          fileCount: 5,
          lineCount: 21,
          maximumLineBytes: 101
        )
      )
        == DiffSizeClassification(
          sizeClass: .unrenderable,
          reasons: [.fileCount, .lineCount, .maximumLineBytes]
        )
    )
    #expect(budget.permitsHighlighting(sourceBytes: 60))
    #expect(!budget.permitsHighlighting(sourceBytes: 61))
    #expect(DiffSizeClass.unrenderable.rawValue == "unrenderable")
  }

  @Test
  func boundedFallbackPreservesTruncationMetadata() throws {
    let fallbacks: [DiffFallback] = [
      .metadataOnly(reason: "binary"),
      .boundedRawPatch(
        content: "bounded patch",
        availableBytes: 13,
        totalBytes: 80,
        isTruncated: true
      ),
      .unavailable(reason: "source unavailable"),
    ]

    let data = try JSONEncoder().encode(fallbacks)
    #expect(try JSONDecoder().decode([DiffFallback].self, from: data) == fallbacks)
    #expect(try sortedJSON(fallbacks[0]) == "{\"reason\":\"binary\",\"type\":\"metadataOnly\"}")
    #expect(
      try sortedJSON(fallbacks[1])
        == "{\"availableBytes\":13,\"content\":\"bounded patch\",\"isTruncated\":true,\"totalBytes\":80,\"type\":\"boundedRawPatch\"}"
    )
    #expect(
      try sortedJSON(fallbacks[2])
        == "{\"reason\":\"source unavailable\",\"type\":\"unavailable\"}"
    )
    let legacyLoadRequired = Data(
      """
      {"continuationID":"next-1","estimatedBytes":120,"type":"loadRequired"}
      """.utf8
    )
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(DiffFallback.self, from: legacyLoadRequired)
    }
  }

  @Test
  func providerOperationCancellationCompletesItsSingleWaiterAndIgnoresLateResult() async {
    let request = DiffDocumentRequest(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 3
    )
    let operation = DiffDocumentProviderOperationTicket(request: request)
    let waiter = Task { try await operation.value() }

    operation.cancel()
    operation.succeed(document: nil, failure: .unavailable)

    #expect(operation.isComplete)
    await #expect(throws: DiffDocumentProviderOperationError.cancelled) {
      try await waiter.value
    }
  }

  @Test
  func providerOperationCapsSuspendedWaitersAtOne() async {
    let request = DiffDocumentRequest(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 3)
    let operation = DiffDocumentProviderOperationTicket(request: request)
    await withTaskGroup(of: ProviderWaiterOutcome.self) { group in
      for _ in 0..<2 {
        group.addTask { await providerWaiterOutcome(operation) }
      }

      #expect(await group.next() == .waiterLimitExceeded)
      operation.cancel()
      #expect(await group.next() == .cancelled)
    }
  }

  @Test
  func providerOperationCancelAndCompleteRaceResolvesExactlyOnce() async {
    let request = DiffDocumentRequest(
      requestID: "request-1", paneID: "pane-1", documentID: "document-1", generation: 3)
    for _ in 0..<100 {
      let operation = DiffDocumentProviderOperationTicket(request: request)
      await withTaskGroup(of: Void.self) { group in
        group.addTask { operation.cancel() }
        group.addTask { operation.succeed(document: nil, failure: .unavailable) }
      }

      do {
        let result = try await operation.value()
        #expect(result.request == request)
        #expect(result.failure == .unavailable)
      } catch {
        #expect(error as? DiffDocumentProviderOperationError == .cancelled)
      }
      #expect(operation.isComplete)
    }
  }

  @Test
  func providerReturnsTheCompleteStructuredDocumentForTheRequestedGeneration() async throws {
    let request = DiffDocumentRequest(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 3
    )
    let provider: any DiffDocumentProviding = StubDiffDocumentProvider()

    let operation = provider.beginDocumentRequest(request)
    let documentResult = try await operation.value()

    #expect(documentResult.request == request)
    #expect(documentResult.document?.documentID == request.documentID)
    #expect(documentResult.document?.generation == request.generation)
    #expect(documentResult.document?.files.isEmpty == true)
    #expect(documentResult.failure == nil)
  }
}

private func sortedJSON<Value: Encodable>(_ value: Value) throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  return String(decoding: try encoder.encode(value), as: UTF8.self)
}

private enum ProviderWaiterOutcome: Equatable, Sendable {
  case value
  case cancelled
  case waiterLimitExceeded
  case unexpectedError
}

private func providerWaiterOutcome(
  _ operation: any DiffDocumentProviderOperation
) async -> ProviderWaiterOutcome {
  do {
    _ = try await operation.value()
    return .value
  } catch DiffDocumentProviderOperationError.cancelled {
    return .cancelled
  } catch DiffDocumentProviderOperationError.waiterLimitExceeded {
    return .waiterLimitExceeded
  } catch {
    return .unexpectedError
  }
}

private struct StubDiffDocumentProvider: DiffDocumentProviding {
  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation {
    let budget = DiffRenderBudget(
      normalSourceBytes: 100,
      normalFileCount: 2,
      normalLineCount: 10,
      normalMaximumLineBytes: 50,
      highlightSourceBytes: 60,
      hardSourceBytes: 200,
      hardFileCount: 4,
      hardLineCount: 20,
      hardMaximumLineBytes: 100
    )
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "injected-source",
      generation: request.generation,
      files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: DiffRenderPolicy(budget: budget, boundedFallbackBytes: 40),
      capabilities: .disabled
    )
    let operation = DiffDocumentProviderOperationTicket(request: request)
    operation.succeed(document: document, failure: nil)
    return operation
  }
}

import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("FileSearchDiagnosticsSwiftPMTests")
struct FileSearchDiagnosticsSwiftPMTests {
  @Test
  func diagnosticsRedactAndBoundPathsAndMessages() throws {
    let diagnostics = FileSearchDiagnostics(
      rootIdentity: try Self.rootIdentity(
        rootPath: "/tmp/password=secret-password/project/api_key=secret-token"
      ),
      status: .failed(.failedIndexing, nil),
      summary: FileSearchIndexSummary(),
      resultState: .failed,
      executedOnMainThread: false,
      message: String(repeating: "secret-message ", count: 80)
    )

    #expect(diagnostics.rootPath.contains("secret-password") == false)
    #expect(diagnostics.rootPath.contains("secret-token") == false)
    #expect(diagnostics.rootPath.contains("[redacted]"))
    #expect(diagnostics.rootPath.count <= FileSearchDiagnostics.maxPathLength)
    #expect(diagnostics.message.count <= FileSearchDiagnostics.maxMessageLength)
  }

  @Test
  func traceMetadataUsesCountsDurationsAndQueryLengthWithoutRawQueryText() throws {
    let summary = FileSearchIndexSummary(
      indexedCount: 12,
      skippedCount: 3,
      limitedCount: 1,
      maxDepthVisited: 32,
      elapsedMilliseconds: 5_000,
      limitReasons: [.depth, .elapsedTime]
    )
    let diagnostics = FileSearchDiagnostics(
      rootIdentity: try Self.rootIdentity(rootPath: "/tmp/project"),
      status: .limited(summary),
      summary: summary,
      resultState: .limited,
      executedOnMainThread: false,
      skippedPathCount: 3
    )

    let metadata = diagnostics.traceMetadata(queryLength: 21)

    #expect(metadata["record.count"] == "12")
    #expect(metadata["skipped.count"] == "3")
    #expect(metadata["limited.count"] == "1")
    #expect(metadata["max_depth.visited"] == "32")
    #expect(metadata["duration.ms"] == "5000")
    #expect(metadata["limit.reasons"] == "depth,elapsedTime")
    #expect(metadata["query.length"] == "21")
    #expect(metadata.values.contains { $0.contains("secret query") } == false)
  }

  private static func rootIdentity(rootPath: String) throws -> FileSearchRootIdentity {
    try FileSearchRootIdentity(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      rootPath: rootPath,
      sourcePaneContentID: "pane"
    )
  }
}

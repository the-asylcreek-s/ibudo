import Foundation
import IbudoCore
import Testing

@Suite("ChangesPaneProjection")
struct ChangesPaneProjectionSwiftPMTests {
  @Test
  func projectionRoundTripsWithoutRepositoryPath() throws {
    let rail = try DiffFileRailSnapshot(
      rows: [], isVisible: true, filterText: "", selectedPath: nil)
    let projection = ChangesPaneProjection(
      protocolVersion: .current,
      paneContentID: "pane-1",
      repositoryID: "repository-opaque-1",
      repositoryDisplayLabel: "ibudo",
      revision: 7,
      requestID: "request-1",
      documentID: "document-1",
      generation: 3,
      sourceMode: .workingTreeCombined,
      selectedRelativeFile: "Sources/App.swift",
      phase: .refreshing,
      contentState: .stale,
      summary: DiffDocumentSummary(filesChanged: 1, additions: 5, deletions: 9),
      fileRail: rail,
      capabilities: ChangesPaneProjectionCapabilities(
        availableSourceModes: ChangesPaneDiffMode.allCases,
        canRefresh: false,
        canRetry: false,
        canToggleFileRail: true),
      pendingOperation: ChangesPanePendingOperationProjection(
        operationID: "operation-1", family: .stage),
      failure: nil,
      restoreValues: ["focused_file": "file-1"])

    let data = try JSONEncoder().encode(projection)
    let json = String(decoding: data, as: UTF8.self)

    #expect(try JSONDecoder().decode(ChangesPaneProjection.self, from: data) == projection)
    #expect(!json.contains("/Users/"))
    #expect(json.contains("repository-opaque-1"))
  }

  @Test
  func paneIntentsRoundTripAsClosedTypedMessages() throws {
    let intents: [DiffRendererIntent] = [
      .refreshChangesPane,
      .selectChangesPaneSourceMode(ChangesPaneSourceModeIntent(mode: .staged)),
      .setChangesPaneFileRailVisibility(
        ChangesPaneFileRailVisibilityIntent(isVisible: false)),
      .retryChangesPane,
    ]

    for intent in intents {
      let data = try JSONEncoder().encode(intent)
      #expect(try JSONDecoder().decode(DiffRendererIntent.self, from: data) == intent)
    }
  }
}

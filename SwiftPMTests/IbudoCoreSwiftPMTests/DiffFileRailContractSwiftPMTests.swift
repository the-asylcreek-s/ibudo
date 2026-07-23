import Foundation
import IbudoCore
import Testing

@Suite("DiffFileRailContract")
struct DiffFileRailContractSwiftPMTests {
  @Test(arguments: ["Sources/App.swift", "README.md", "folder/name with spaces.txt"])
  func repositoryRelativePathsAcceptCanonicalValues(_ value: String) throws {
    #expect(try RepositoryRelativePath(value).value == value)
  }

  @Test(arguments: ["", "/absolute.swift", "../escape", "Sources/../escape", "./local", "Sources\\App.swift"])
  func repositoryRelativePathsRejectMalformedValues(_ value: String) {
    #expect(throws: (any Error).self) { try RepositoryRelativePath(value) }
  }

  @Test
  func snapshotRejectsDuplicateRowAndActionIDs() throws {
    let first = try row(rowID: "row-1", path: "A.swift", stageActionID: "action-1")
    let duplicateRow = try row(rowID: "row-1", path: "B.swift", stageActionID: "action-2")
    let duplicateAction = try row(rowID: "row-2", path: "B.swift", stageActionID: "action-1")

    #expect(throws: (any Error).self) { try DiffFileRailSnapshot(rows: [first, duplicateRow]) }
    #expect(throws: (any Error).self) { try DiffFileRailSnapshot(rows: [first, duplicateAction]) }
  }

  @Test
  func snapshotSelectionMustReferenceARailRow() throws {
    let first = try row(rowID: "row-1", path: "A.swift", stageActionID: "stage-a")
    let selected = try RepositoryRelativePath("A.swift")

    #expect(try DiffFileRailSnapshot(rows: [first], selectedPath: selected).selectedPath == selected)
    #expect(throws: (any Error).self) {
      try DiffFileRailSnapshot(rows: [first], selectedPath: RepositoryRelativePath("B.swift"))
    }
  }

  @Test
  func rowCarriesSourceNeutralPresentationAndOpaqueActions() throws {
    let row = try DiffFileRailRow(
      rowID: "row-1",
      path: RepositoryRelativePath("Sources/App.swift"),
      status: .modified,
      stagedState: .partial,
      additions: 4,
      deletions: 2,
      isConflicted: true,
      isPending: true,
      contentState: .fallback,
      stageActionID: DiffOpaqueActionID("stage-1"),
      unstageActionID: DiffOpaqueActionID("unstage-1")
    )

    #expect(row.stagedState == .partial)
    #expect(row.contentState == .fallback)
    #expect(DiffFileRailContentState.allCases == [.current, .stale, .fallback])
    #expect(row.stageActionID?.rawValue == "stage-1")
    #expect(try JSONDecoder().decode(DiffFileRailRow.self, from: JSONEncoder().encode(row)) == row)
  }

  @Test
  func rowDecodingRejectsUnknownPresentationState() {
    let unknown = Data(
      """
      {"rowID":"row-1","path":"Sources/App.swift","status":"modified","stagedState":"future","additions":1,"deletions":0,"isConflicted":false,"isPending":false,"contentState":"current"}
      """.utf8
    )

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(DiffFileRailRow.self, from: unknown)
    }
  }

  @Test
  func laneIdentityIsSourceNeutral() throws {
    #expect(DiffLaneIdentity.allCases == [.unstaged, .staged])
    #expect(try roundTrip(DiffLaneIdentity.unstaged) == .unstaged)
    #expect(try roundTrip(DiffLaneIdentity.staged) == .staged)
  }

  @Test
  func selectionOriginsDistinguishNativeAndTreeUpdates() throws {
    #expect(DiffFileRailSelectionOrigin.allCases == [.native, .tree])
    #expect(try roundTrip(DiffFileRailSelectionOrigin.native) == .native)
    #expect(try roundTrip(DiffFileRailSelectionOrigin.tree) == .tree)
  }

  private func row(
    rowID: String,
    path: String,
    stageActionID: String
  ) throws -> DiffFileRailRow {
    try DiffFileRailRow(
      rowID: rowID,
      path: RepositoryRelativePath(path),
      status: .modified,
      stagedState: .unstaged,
      additions: 1,
      deletions: 0,
      isConflicted: false,
      isPending: false,
      contentState: .current,
      stageActionID: DiffOpaqueActionID(stageActionID),
      unstageActionID: nil
    )
  }

  private func roundTrip<Value: Codable>(_ value: Value) throws -> Value {
    try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
  }
}

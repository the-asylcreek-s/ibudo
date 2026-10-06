import IbudoCommands
import IbudoCore
import XCTest

final class CommandPaletteRootSearchEvaluatorTests: XCTestCase {
  func testEmptyAndWhitespaceQueriesPreserveNonFileInitialSections() async throws {
    let root = try FileSearchRootIdentity(
      workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/repo",
      sourcePaneContentID: "pane"
    )
    let record = try FileSearchRecord(
      rootPath: "/repo", absolutePath: "/repo/Needle.swift", kind: .file
    )
    let context = RootSearchContext.empty
    let action = RootSearchRowFixture.action(actionID: "test.action")
    let expected = RootSearchEngine().search(
      "", rows: [action], usage: [:], context: context, limit: 50
    ).sections
    for rawQuery in ["", " \n "] {
      let evaluation = try await CommandPaletteRootSearchEvaluator().evaluate(
        CommandPaletteRootSearchSnapshot(
          query: RootSearchQuery(rawQuery), context: context, nonFileRows: [action],
          usage: [:], fileRoot: root, fileRecords: [record]
        ))
      XCTAssertEqual(evaluation.sections, expected)
    }
    let typed = try await CommandPaletteRootSearchEvaluator().evaluate(
      CommandPaletteRootSearchSnapshot(
        query: "Needle", context: context, nonFileRows: [action],
        usage: [:], fileRoot: root, fileRecords: [record]
      ))
    XCTAssertEqual(typed.sections.flatMap(\.rows).map(\.kind), [.file])
  }
}

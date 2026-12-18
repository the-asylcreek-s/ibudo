import AppKit
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import Synchronization
import XCTest

@MainActor
final class PaletteFrecencyPersistenceTests: XCTestCase {
  func testPaletteSelectionPersistsItemRankingAcrossRuntimeReload() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let snippets = SnippetRuntimeServiceFixture(
      snippets: try ["alpha", "zulu"].map {
        try Snippet(
          id: SnippetID($0), title: "Frecency \($0)", body: "echo \($0)",
          createdAt: Date(), updatedAt: Date())
      })
    let copied = Mutex<[String]>([])
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { text in copied.withLock { $0.append(text) } },
      snippetsService: snippets)
    runtime.refreshSnippets()
    await SnippetRuntimeServiceFixture.waitForLoad(runtime)
    let controller = runtime.commandPaletteController
    controller.open(context: runtime.currentActionContext(focusedWindowID: "window-1"))
    controller.updateQuery("Frecency")
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(
      controller.results.sections.flatMap(\.rows).map(\.title), ["Frecency alpha", "Frecency zulu"])
    controller.updateQuery("Frecency zulu")
    await controller.waitForPendingSearchForTesting()
    let selected = try XCTUnwrap(controller.selectedRow)
    controller.openActionList()
    let copyIndex = try XCTUnwrap(
      controller.actionListActions.firstIndex { $0.actionID == "snippet.copy" })
    controller.selectActionListRow(copyIndex)
    controller.runActionListSelected()
    await controller.waitForPendingDispatchForTesting()
    await runtime.waitForPendingCommandUsageWrites()
    XCTAssertEqual(copied.withLock { $0 }, ["echo zulu"])
    XCTAssertEqual(
      try runtime.commandUsageStore.usageEntry(actionID: selected.usageID)?.useCount, 1)
    XCTAssertNil(try runtime.commandUsageStore.usageEntry(actionID: "snippet.copy"))
    controller.open(context: runtime.currentActionContext(focusedWindowID: "window-1"))
    controller.updateQuery("Frecency")
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(controller.results.sections.first?.rows.first?.id, selected.id)
    controller.close()

    let reopened = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      snippetsService: snippets)
    reopened.refreshSnippets()
    await SnippetRuntimeServiceFixture.waitForLoad(reopened)
    await reopened.waitForPendingCommandUsageLoad()
    reopened.commandPaletteController.open(
      context: reopened.currentActionContext(focusedWindowID: "window-1"))
    await reopened.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(reopened.commandPaletteController.results.sections.first?.title, "Recent")
    XCTAssertEqual(
      reopened.commandPaletteController.results.sections.first?.rows.first?.id, selected.id)
    reopened.commandPaletteController.close()
  }
}

import AppKit
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
@testable import IbudoDebug
import IbudoDiagnostics
import IbudoStorage
import Synchronization
import XCTest

@MainActor
final class PaletteFrecencyHostedAppTests: XCTestCase {
  func testPaletteSelectionPersistsItemRankingAcrossRuntimeReloadInDebugHost() async throws {
    XCTAssertTrue(Bundle.main.bundleURL.lastPathComponent == "IbudoDebug.app")
    let database = try StorageTestFixture.migratedDatabase()
    let snippets = SnippetStore(database: database)
    for id in ["alpha", "zulu"] {
      _ = try snippets.create(
        id: SnippetID(id),
        draft: SnippetDraft(title: "Frecency \(id)", body: "echo \(id)"), at: Date())
    }
    let copied = Mutex<[String]>([])
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { text in copied.withLock { $0.append(text) } },
      localSnippetStore: snippets)
    runtime.refreshSnippets()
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
      localSnippetStore: snippets)
    reopened.refreshSnippets()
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

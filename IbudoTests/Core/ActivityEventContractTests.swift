import IbudoCore
import XCTest

final class ActivityEventContractTests: XCTestCase {
  func testActivityCategoriesMatchDiagnosticsVocabulary() {
    XCTAssertEqual(ActivityEventCategory.config.rawValue, "config")
    XCTAssertEqual(ActivityEventCategory.keymap.rawValue, "keymap")
    XCTAssertEqual(ActivityEventCategory.storage.rawValue, "storage")
    XCTAssertEqual(ActivityEventCategory.remoteHelper.rawValue, "remote_helper")
    XCTAssertEqual(ActivityEventCategory.fileTree.rawValue, "file_tree")
    XCTAssertEqual(ActivityEventCategory.system.rawValue, "system")
  }

  func testActivityContextStoresStableAndHistoricalPaneContext() {
    let context = ActivityEventContext(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      paneIndexAtCreation: 2,
      paneKind: .terminal,
      paneTitle: "Build",
      cwd: "/Users/asyl/Documents/ibudo",
      repoPath: "/Users/asyl/Documents/ibudo",
      hostAlias: nil,
      remoteContext: nil,
      scopeType: .pane,
      scopeID: "pane-1"
    )

    XCTAssertEqual(context.workspaceID?.rawValue, "workspace-1")
    XCTAssertEqual(context.paneID?.rawValue, "pane-1")
    XCTAssertEqual(context.paneIndexAtCreation, 2)
    XCTAssertEqual(context.paneKind, .terminal)
    XCTAssertEqual(context.scopeType, .pane)
  }

  func testActivityDraftHasSafeDefaults() {
    let occurredAt = Date(timeIntervalSince1970: 1_800_000_000)
    let draft = ActivityEventDraft(
      id: "event-1",
      occurredAt: occurredAt,
      category: .system,
      eventType: "command.dispatch.failed",
      severity: .error,
      status: .failed,
      summary: "Command failed",
      message: "No focused terminal pane is available.",
      actionID: "terminal.clear",
      diagnosticCode: "no_focused_terminal",
      recovery: .needsUserAction
    )

    XCTAssertEqual(draft.id, "event-1")
    XCTAssertEqual(draft.occurredAt, occurredAt)
    XCTAssertEqual(draft.attentionState, .none)
    XCTAssertEqual(draft.metadata, [:])
    XCTAssertEqual(draft.actionID?.rawValue, "terminal.clear")
    XCTAssertEqual(draft.recovery, .needsUserAction)
  }

  func testRetentionPolicyDefaultsMatchSpec() {
    XCTAssertEqual(ActivityRetentionPolicy.default.maxEvents, 10_000)
    XCTAssertEqual(ActivityRetentionPolicy.default.maxAgeDays, 30)
  }
}

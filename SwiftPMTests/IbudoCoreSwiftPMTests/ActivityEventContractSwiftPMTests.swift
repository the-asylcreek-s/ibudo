import Foundation
import IbudoCore
import Testing

@Suite("ActivityEvents")
struct ActivityEventContractSwiftPMTests {
  @Test
  func activityCategoriesMatchDiagnosticsVocabulary() {
    #expect(ActivityEventCategory.config.rawValue == "config")
    #expect(ActivityEventCategory.keymap.rawValue == "keymap")
    #expect(ActivityEventCategory.storage.rawValue == "storage")
    #expect(ActivityEventCategory.remoteHelper.rawValue == "remote_helper")
    #expect(ActivityEventCategory.fileTree.rawValue == "file_tree")
    #expect(ActivityEventCategory.system.rawValue == "system")
  }

  @Test
  func activityContextStoresStableAndHistoricalPaneContext() {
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

    #expect(context.workspaceID?.rawValue == "workspace-1")
    #expect(context.paneID?.rawValue == "pane-1")
    #expect(context.paneIndexAtCreation == 2)
    #expect(context.paneKind == .terminal)
    #expect(context.scopeType == .pane)
  }

  @Test
  func activityDraftHasSafeDefaults() {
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

    #expect(draft.id == "event-1")
    #expect(draft.occurredAt == occurredAt)
    #expect(draft.attentionState == .none)
    #expect(draft.metadata == [:])
    #expect(draft.actionID?.rawValue == "terminal.clear")
    #expect(draft.recovery == .needsUserAction)
  }

  @Test
  func retentionPolicyDefaultsMatchSpec() {
    #expect(ActivityRetentionPolicy.default.maxEvents == 10_000)
    #expect(ActivityRetentionPolicy.default.maxAgeDays == 30)
  }
}

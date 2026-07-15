import CoreGraphics
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension SessionRestorePlannerTests {
  func paneRow(
    id: String,
    rowTabID: String,
    payloadPaneID: String,
    payloadTabID: String,
    rowKind: PaneKind,
    payloadKind: PaneKind,
    context: TerminalPaneContext? = SessionRestoreFixture.terminalContext(),
    sanitizedEnvironmentOverrides: [String: String] = [:]
  ) throws -> SessionPaneTabRow {
    SessionPaneTabRow(
      id: id,
      workspaceTabID: rowTabID,
      position: 1,
      kind: rowKind.rawValue,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.panePayload(
          id: PaneContentID(payloadPaneID),
          tabID: WorkspaceTabID(payloadTabID),
          kind: payloadKind,
          terminalContext: context,
          sanitizedEnvironmentOverrides: sanitizedEnvironmentOverrides
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
  }

  func layoutRow(
    rowTabID: String,
    payloadTabID: String,
    rowVersion: Int,
    layoutVersion: Int
  ) throws -> SessionLayoutSnapshotRow {
    SessionLayoutSnapshotRow(
      workspaceTabID: rowTabID,
      layoutVersion: rowVersion,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.layoutPayload(
          tabID: WorkspaceTabID(payloadTabID),
          paneIDs: ["pane-a"],
          slotIDs: ["slot-a"],
          layoutVersion: layoutVersion
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
  }
  func restoredWorkspace(_ plan: SessionRestorePlan) throws -> RestoredSessionWorkspace {
    try XCTUnwrap(plan.workspaces.first)
  }

}

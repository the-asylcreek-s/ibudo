import Foundation
import IbudoCore

public protocol WorkspaceTabLifecycleRecording: AnyObject {
  func recordCreate(tabID: WorkspaceTabID)
  func recordSelect(tabID: WorkspaceTabID)
  func recordRename(tabID: WorkspaceTabID)
  func recordClose(tabID: WorkspaceTabID)
}

public protocol WorkspaceLifecycleRecording: AnyObject {
  func recordWorkspaceCreate(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  )
  func recordWorkspaceSelect(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  )
  func recordWorkspaceRename(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  )
  func recordWorkspaceDeleteRequest(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  )
  func recordWorkspaceDeleteBlocked(
    workspaceID: WorkspaceID,
    workspaceName: String?,
    index: Int?,
    selectedTabID: WorkspaceTabID?,
    diagnosticCode: String
  )
  func recordWorkspaceDelete(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  )
}

public protocol PaneLayoutLifecycleRecording: AnyObject {
  func recordSplitRight(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  )
  func recordSplitDown(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  )
  func recordReconcile(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int
  )
  func recordValidationFailed(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int,
    reason: String
  )
}

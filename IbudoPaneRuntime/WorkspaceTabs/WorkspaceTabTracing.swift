import Foundation
import IbudoCore

public protocol WorkspaceTabLifecycleRecording: AnyObject {
  func recordCreate(tabID: WorkspaceTabID)
  func recordSelect(tabID: WorkspaceTabID)
  func recordRename(tabID: WorkspaceTabID)
  func recordClose(tabID: WorkspaceTabID)
}

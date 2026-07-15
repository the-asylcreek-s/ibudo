import IbudoCore
import IbudoServices

typealias FileTreeRuntimeLoader =
  @Sendable (LocalFileTreeListRequest) async -> LocalFileTreeListResult
typealias FileTreeRuntimeListingFailureObserver =
  @MainActor @Sendable (LocalFileTreeListResult) -> Void

struct FileTreeRuntimeTarget: Equatable, Sendable {
  var workspaceID: WorkspaceID
  var workspaceTabID: WorkspaceTabID
  var sourcePaneContentID: PaneContentID
  var sourcePaneTitle: String?
  var sourcePaneIndex: Int?
  var sourcePaneHasNvimContext = false
  var rootPath: String
  var providerGeneration: UInt64?

  func hasSameRetargetIdentity(as other: FileTreeRuntimeTarget) -> Bool {
    workspaceID == other.workspaceID
      && workspaceTabID == other.workspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && rootPath == other.rootPath
      && providerGeneration == other.providerGeneration
  }
}

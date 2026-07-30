import IbudoCore
import IbudoServices

extension GitFocusedRepoTarget {
  func hasSameRetargetIdentity(as other: GitFocusedRepoTarget) -> Bool {
    workspaceID == other.workspaceID
      && workspaceTabID == other.workspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && localCWD == other.localCWD
      && cwdSource == other.cwdSource
      && terminalProviderGeneration == other.terminalProviderGeneration
  }
}

extension GitFocusedRepoPathKind {
  init(_ pathKind: GitRepositoryResolvedPathKind) {
    switch pathKind {
    case .repositoryRoot:
      self = .repositoryRoot
    case .directory:
      self = .directory
    case .file:
      self = .file
    }
  }
}

import IbudoAppShell
import IbudoCore

extension GitFocusedRepoRuntimeModel {
  func projectRemoteSync(_ projection: GitPanelRemoteSyncProjection?) {
    guard remoteSyncProjection != projection else { return }
    remoteSyncProjection = projection
    panelPresentationRevision += 1
  }
}

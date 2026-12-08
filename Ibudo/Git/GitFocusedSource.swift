import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

/// What the Git panel follows: the folder of the focused pane. It never borrows another
/// pane's folder, so a pane without one shows an empty state.
struct GitFocusedSource {
  let paneID: PaneContentID
  let title: String
  let index: Int
  let cwd: String
  let cwdSource: TerminalContextCWDSource
  let providerGeneration: UInt64?
  /// The live SSH pane that runs Git for a remote source. A remote preview or diff uses the
  /// SSH pane it was opened from.
  let remote: ResolvedTerminalContextSnapshot?
}

enum GitFocusedSourceResolution {
  case source(GitFocusedSource)
  case unavailable(GitFocusedRepoUnavailableReason)

  var source: GitFocusedSource? {
    if case .source(let source) = self { return source }
    return nil
  }
}

extension GitFocusedRepoRuntimeStore {
  func focusedSource(_ context: ActionContextSnapshot) -> GitFocusedSourceResolution {
    guard let selected = context.selectedPane else { return .unavailable(.noFolder) }
    switch selected.kind {
    case .terminal, .sshTerminal:
      return terminalSource(context, selectedID: selected.id)
    case .filePreview, .diff:
      switch FocusedPaneFolder.resolve(paneRecord(selected.id)) {
      case .local(let path, let title, let index):
        return .source(
          GitFocusedSource(
            paneID: selected.id, title: title, index: index, cwd: path, cwdSource: .none,
            providerGeneration: nil, remote: nil))
      case .remotePreview(let location), .remoteDiff(let location):
        return remoteSource(location)
      case .terminal, .sshTerminal, .none:
        return .unavailable(.noFolder)
      }
    case .browser, .capturedPanel:
      return .unavailable(.noFolder)
    }
  }

  private func terminalSource(
    _ context: ActionContextSnapshot, selectedID: PaneContentID
  ) -> GitFocusedSourceResolution {
    guard let pane = context.lastTerminalLikePane, pane.id == selectedID,
      let resolved = pane.resolvedTerminalContext
    else { return .unavailable(.noTerminalContext) }
    let isSSH = resolved.paneKind == .sshTerminal
    let cwd: String
    if isSSH {
      guard let remoteCWD = resolved.remoteCWD?.path else {
        return .unavailable(resolved.remoteCapabilitySessionID != nil ? .noRemoteCWD : .remoteGitUnavailable)
      }
      cwd = remoteCWD
    } else {
      guard let localCWD = resolved.localCWD else {
        return .unavailable(resolved.remoteCWD != nil ? .remoteGitUnavailable : .noLocalCWD)
      }
      cwd = localCWD
    }
    return .source(
      GitFocusedSource(
        paneID: pane.id, title: Self.boundedTitle(pane.sourcePaneTitle),
        index: pane.sourcePaneIndex ?? 0, cwd: cwd, cwdSource: resolved.cwdSource,
        providerGeneration: resolved.resourceGeneration, remote: isSSH ? resolved : nil))
  }

  /// A preview or diff of a file tree on an SSH host runs Git through its live source SSH pane,
  /// at the pane's own root: a `cd` in the source terminal does not move it.
  private func remoteSource(_ location: RemoteFileLocation) -> GitFocusedSourceResolution {
    let sourceID = location.sourcePaneContentID
    guard let source = paneRecord(sourceID),
      source.sshTerminalContext?.launchIdentity == location.launchIdentity,
      let live = executionRuntime?.remoteRootContext(location), live.paneKind == .sshTerminal
    else { return .unavailable(.remoteGitUnavailable) }
    return .source(
      GitFocusedSource(
        paneID: sourceID, title: Self.boundedTitle(source.effectiveTitle), index: source.displayIndex,
        cwd: location.rootPath, cwdSource: live.cwdSource,
        providerGeneration: live.resourceGeneration, remote: live))
  }

  static func boundedTitle(_ title: String?) -> String {
    guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return "" }
    return String(trimmed.prefix(80))
  }
}

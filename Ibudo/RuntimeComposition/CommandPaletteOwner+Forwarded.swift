import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// Another Mac's workspace, seen through the viewer. The viewer decides from its own focus;
/// everything the search reads comes through the owner.
@MainActor
struct ForwardedPaletteOwner: CommandPaletteOwner {
  let graph: ForwardedWorkspaceGraph
  let actionSource: ActionRootSearchSource

  func capturedContext() -> ActionContextSnapshot {
    graph.actionContext(focusedWindowID: "main-window")
  }

  var usageOwner: String? { graph.serverID }

  func sourceIdentity() -> CommandPaletteSourceIdentity {
    let captured = capturedContext()
    let ssh = sshFolder(in: captured)
    return CommandPaletteSourceIdentity(
      owner: usageOwner, focusedPane: captured.selectedPane?.id,
      repository: captured.repo?.repositoryID,
      fileRootPath: ssh?.root ?? graph.files.tree.rootPath,
      filePane: ssh?.target.paneContentID)
  }

  /// A queued Enter must not carry over to results from another directory.
  func controllerSourceIdentity() -> AnyHashable {
    let captured = capturedContext()
    let ssh = sshFolder(in: captured)
    return AnyHashable([
      graph.paletteWorkspaceIdentity, AnyHashable(graph.files.tree.rootPath),
      AnyHashable(captured.repo?.repositoryID), AnyHashable(ssh?.root),
      AnyHashable(ssh?.target.paneContentID), AnyHashable(ssh?.target.remoteCapabilitySessionID),
      AnyHashable(ssh?.target.remoteConnectionGeneration), AnyHashable(ssh?.origin?.paneID),
    ])
  }

  var availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability {
    ActionDispatcher(registry: graph.actionRegistry).availability
  }

  func actionRows(context: RootSearchContext) -> [RootSearchRow] {
    actionSource.usingPaletteOptions(from: graph.actionRegistry).rows(context: context)
  }

  func snippetRows(context: RootSearchContext) -> [RootSearchRow] {
    let panels = graph.panels
    guard panels.supports(ForwardedWorkspacePanels.snippetReadMethods) else { return [] }
    return SnippetRootSearchSource(
      snippets: panels.snippets.snippets, editRefusal: panels.actionRefusal("snippet.edit"),
      availability: availability
    ).rows(context: context)
  }

  func programRows(context: RootSearchContext) -> [RootSearchRow] {
    ProgramRootSearchSource(
      programs: graph.ownerPrograms,
      editRefusal: ActionUnavailable(
        reason: "Programs are edited on that Mac.", diagnosticCode: "remote_workspace_unsupported"),
      availability: availability, shortcut: actionSource.shortcut
    ).rows(context: context)
  }

  func profileRows(context: RootSearchContext) -> [RootSearchRow] {
    let panels = graph.panels
    guard panels.supports(ForwardedWorkspacePanels.profileListMethods),
      case .loaded(let snapshot) = panels.profiles.snapshot
    else { return [] }
    func refusal(_ id: ActionID) -> ActionUnavailable? {
      guard graph.actionRegistry.contains(id: id) else {
        return ActionUnavailable(
          reason: "Not available on this server.", diagnosticCode: "remote_workspace_unsupported")
      }
      return graph.actionRefusal(id)
    }
    return SSHProfileRootSearchSource(
      profiles: snapshot.validProfiles, connectRefusal: refusal("ssh.connect_profile"),
      editRefusal: refusal("ssh.edit_profile"), deleteRefusal: refusal("ssh.delete_profile")
    ).rows(context: context)
  }

  func composerRows(context: RootSearchContext) -> [RootSearchRow] {
    guard graph.actionRefusal("composer.toggle") == nil,
      let tabID = context.capturedActionContext.workspaceTab?.id,
      let projection = graph.composerProjection(for: tabID)
    else { return [] }
    return ComposerRootSearchSource().rows(
      tabID: tabID, comments: projection.composerDraft.sourceComments, context: context,
      sourceAvailable: { graph.composerCommentSourceIsAvailable($0, tabID: tabID) })
  }

  func toolRows(context: RootSearchContext) -> [RootSearchRow] {
    graph.tools.rows(context: context)
  }

  var tools: ForwardedToolsRuntime? { graph.tools }
  var gitStore: GitFocusedRepoRuntimeStore? { graph.git?.store }
  var githubIDPrefix: String { "github:\(graph.serverID)" }
  var allowsViewerPaths: Bool { false }

  func selectedPaneRecord(in context: ActionContextSnapshot) -> PaneContentRecord? {
    graph.files.selectedPaneRecord(in: context)
  }

  func sshFolder(in context: ActionContextSnapshot) -> SSHPaletteFolder? {
    graph.files.sshPaletteFolder(in: context)
  }

  func searchSSHFiles(
    _ query: RootSearchQuery, context: ActionContextSnapshot, paletteSessionID: Int?
  ) async -> RootSearchSection? {
    await graph.files.searchSSHFiles(
      query, context: context, folder: sshFolder(in: context), paletteSessionID: paletteSessionID)
  }

  func fileTabID(in context: ActionContextSnapshot) -> WorkspaceTabID? {
    guard !searchesSSHFiles(in: context),
      graph.files.supports(ForwardedFilesRuntime.searchMethods),
      graph.files.supports(ForwardedFilesRuntime.previewMethods),
      graph.files.tree.rootPath != nil
    else { return nil }
    return context.workspaceTab?.id
  }

  func currentFiles(_ tabID: WorkspaceTabID) -> PaletteFileSnapshot? {
    graph.files.tree.currentIndex(for: tabID).map(snapshot)
  }

  func readyFiles(
    _ tabID: WorkspaceTabID, paletteSessionID: Int?, retriesFailedScan: Bool
  ) async -> PaletteFileSnapshot? {
    await graph.files.tree.index(
      for: tabID, paletteSessionID: paletteSessionID, retryingFailedScan: retriesFailedScan
    ).map(snapshot)
  }

  /// A forwarded search waits for its scan itself, so nothing is pending between searches.
  func hasPendingFileIndex() -> Bool { false }

  private func snapshot(_ index: ForwardedFilesTree.SearchIndex) -> PaletteFileSnapshot {
    let tree = graph.files.tree
    return PaletteFileSnapshot(
      root: index.root, mirror: index.mirror, status: index.status,
      recordCount: index.status.completedSummary?.indexedCount ?? 0,
      rootLabel: index.root?.rootPath, isCurrent: { tree.holds(index) })
  }
}

extension ForwardedWorkspaceGraph {
  /// An open palette ranks again when a source it reads changes, with no keystroke. File and
  /// index ticks leave the other rows as they were.
  /// Every loaded graph is bound, so only the displayed one may refresh the shared palette.
  func bindPalette(to controller: CommandPaletteController) {
    commandPaletteController = controller
    let refreshKeepingRows: () -> Void = { [weak self, weak controller] in
      guard self?.isDisplayed == true else { return }
      controller?.refreshResultsIfOpenKeepingRows()
    }
    let refresh: @MainActor () -> Void = { [weak self, weak controller] in
      guard self?.isDisplayed == true else { return }
      controller?.refreshResultsIfOpen()
    }
    files.tree.onRootChanged = refreshKeepingRows
    files.tree.onIndexChanged = refreshKeepingRows
    files.onSSHSearchContextChanged = refreshKeepingRows
    toolsDidChange = refresh
    composerDidChange = refresh
    panels.bindPalette(to: controller)
    githubDidChange = { [weak self, weak controller] in
      guard self?.isDisplayed == true else { return }
      controller?.refreshResultsIfOpen(whenShowing: [.pullRequest, .action, .scope])
    }
  }
}

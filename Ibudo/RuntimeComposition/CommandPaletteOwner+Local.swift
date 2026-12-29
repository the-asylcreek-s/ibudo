import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// This Mac's own workspace.
@MainActor
struct LocalPaletteOwner: CommandPaletteOwner {
  let builder: CommandRoutingLaunchBootstrap.ControllerBuilder

  private var inputs: CommandRoutingLaunchBootstrap.CommandPaletteControllerInputs { builder.inputs }
  private var runtime: IbudoRuntime? { inputs.runtimeReference.runtime }

  func capturedContext() -> ActionContextSnapshot {
    builder.refreshedRemoteToolSearchContext(
      inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot())
  }

  var usageOwner: String? { nil }

  func sourceIdentity() -> CommandPaletteSourceIdentity {
    let context = inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot()
    let repository = runtime?.gitFocusedRepoRuntimeStore
      .currentActionModel(context: context)?.state.resolvedContext?.repositoryID
    let root = fileTabID(in: context).flatMap { inputs.fileSearchRuntimeStore.model(for: $0)?.rootIdentity }
    let remote = builder.sshPaletteFolder(in: builder.refreshedRemoteToolSearchContext(context))
    return CommandPaletteSourceIdentity(
      owner: usageOwner, focusedPane: context.selectedPane?.id,
      repository: repository, fileRootPath: remote?.root ?? root?.rootPath,
      filePane: remote?.target.paneContentID ?? root?.sourcePaneContentID)
  }

  func controllerSourceIdentity() -> AnyHashable { sourceIdentity() }

  var availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability {
    let trace = builder.trace
    return { request, context in
      trace.commandRoutingRuntime.dispatcher.availability(request, context: context)
    }
  }

  func actionRows(context: RootSearchContext) -> [RootSearchRow] {
    builder.actionSource.rows(context: context)
  }

  func snippetRows(context: RootSearchContext) -> [RootSearchRow] {
    SnippetRootSearchSource(snippets: inputs.snippetsProvider(), availability: availability)
      .rows(context: context)
  }

  func programRows(context: RootSearchContext) -> [RootSearchRow] {
    ProgramRootSearchSource(
      programs: inputs.programsProvider(), availability: availability,
      shortcut: builder.actionSource.shortcut
    ).rows(context: context)
  }

  func profileRows(context: RootSearchContext) -> [RootSearchRow] {
    SSHProfileRootSearchSource(profiles: inputs.sshProfilesProvider()).rows(context: context)
  }

  func composerRows(context: RootSearchContext) -> [RootSearchRow] {
    guard let runtime, let tabID = context.capturedActionContext.workspaceTab?.id,
      let tab = runtime.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })
    else { return [] }
    return ComposerRootSearchSource().rows(
      tabID: tabID, comments: tab.composerState.composerDraft.sourceComments, context: context,
      sourceAvailable: { runtime.composerCommentSourceIsAvailable($0, tabID: tabID) })
  }

  func toolRows(context: RootSearchContext) -> [RootSearchRow] {
    let captured = context.capturedActionContext
    if let ordinary = tools?.rows(context: context), !ordinary.isEmpty { return ordinary }
    let paneID = RemoteToolPaletteContext.owningPaneID(in: captured)
    let tab = captured.workspaceTab.flatMap { tabContext in
      runtime?.tabStore(containing: tabContext.id)?.tabs.first { $0.id == tabContext.id }
    }
    let identity = tab?.paneContents.first { $0.id == paneID }?.sshTerminalContext?.launchIdentity
    return RemoteToolRootSearchSource(endpoint: identity.map { .ssh($0) }).rows(context: context)
  }

  var tools: ForwardedToolsRuntime? { runtime?.ordinaryTerminalTools }
  var gitStore: GitFocusedRepoRuntimeStore? { runtime?.gitFocusedRepoRuntimeStore }
  var githubIDPrefix: String { "github:local" }
  var allowsViewerPaths: Bool { true }

  func selectedPaneRecord(in context: ActionContextSnapshot) -> PaneContentRecord? {
    builder.selectedPaneRecord(in: context)
  }

  func sshFolder(in context: ActionContextSnapshot) -> SSHPaletteFolder? {
    builder.sshPaletteFolder(in: context)
  }

  func searchSSHFiles(
    _ query: RootSearchQuery, context: ActionContextSnapshot, paletteSessionID: Int?
  ) async -> RootSearchSection? {
    await builder.searchSSHFiles(query, context: context, paletteSessionID: paletteSessionID)
  }

  func fileTabID(in context: ActionContextSnapshot) -> WorkspaceTabID? {
    searchesSSHFiles(in: context) ? nil : context.workspaceTab?.id
  }

  func currentFiles(_ tabID: WorkspaceTabID) -> PaletteFileSnapshot? {
    let store = inputs.fileSearchRuntimeStore
    guard let snapshot = store.currentRootSearchSnapshot(for: tabID) else { return nil }
    return PaletteFileSnapshot(
      root: snapshot.root, mirror: snapshot.mirror, status: snapshot.status,
      recordCount: snapshot.recordCount,
      rootLabel: (snapshot.root.rootPath as NSString).abbreviatingWithTildeInPath,
      isCurrent: {
        let model = store.model(for: tabID)
        return model?.rootIdentity == snapshot.root && model?.mirrorRevision == snapshot.revision
      })
  }

  /// Entering the Files scope builds the index so it is ready by the first keystroke.
  func readyFiles(
    _ tabID: WorkspaceTabID, paletteSessionID: Int?, retriesFailedScan: Bool
  ) async -> PaletteFileSnapshot? {
    inputs.fileSearchRuntimeStore.requestIndex(tabID: tabID, paletteSessionID: paletteSessionID)
    // A snapshot published a moment ago may still be on its way into the mirror.
    _ = await inputs.fileSearchRuntimeStore.model(for: tabID)?.settledMirror()
    return currentFiles(tabID)
  }

  func hasPendingFileIndex() -> Bool {
    guard builder.scopeSearchesFiles,
      let context = inputs.controllerReference.controller?.openedContext,
      let tabID = fileTabID(in: context),
      let status = inputs.fileSearchRuntimeStore.model(for: tabID)?.status,
      status.isAwaitingIndex
    else { return false }
    // An unrequested root stays idle; nothing is building it.
    if case .idle = status { return inputs.fileSearchRuntimeStore.isIndexWanted(tabID: tabID) }
    return true
  }
}

import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  /// Cheap check of what the palette scopes could search; no index or git work.
  /// The palette reads it only when a scope name matches or a scope's list is empty.
  func scopeFacts() -> PaletteScopeFacts {
    let facts: PaletteScopeFacts
    switch inputs.runtimeReference.runtime?.workspaceServices ?? .local {
    case .local:
      facts = localScopeFacts()
    case .forwarded(let graph):
      facts = forwardedScopeFacts(graph)
    case .unavailable:
      return PaletteScopeFacts()
    }
    return addingGitScopeFacts(to: facts)
  }

  /// Git scopes read the focused repository, which is the owner's in a forwarded workspace.
  private func addingGitScopeFacts(to base: PaletteScopeFacts) -> PaletteScopeFacts {
    var facts = base
    guard facts.hasRepository, let source = gitScopeSource(),
      let model = source.store.currentActionModel(context: source.context)
    else { return facts }
    facts.remoteCount = model.state.resolvedContext?.snapshot?.configuredRemoteNames.count ?? 0
    let projection = model.gitHubProjection
    facts.hasGitHubRepository = projection.repositoryTargetID != nil
    if model.scopeData.isLoading { facts.loadingScopeIDs.formUnion(["stash", "history"]) }
    let list = projection.repository.flatMap { $0.lists[$0.selectedList] }
    if facts.hasGitHubRepository, list?.value == nil, list?.lastError == nil {
      facts.loadingScopeIDs.insert("pull_requests")
    }
    return facts
  }

  private func localScopeFacts() -> PaletteScopeFacts {
    let opened = inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot()
    let captured = refreshedRemoteToolSearchContext(opened)
    let owner = LocalPaletteOwner(builder: self)
    var facts = PaletteScopeFacts(
      hasRepository: opened.repo != nil, hasFileSource: owner.sourceIdentity().fileRootPath != nil)
    facts.hasSnippets = !snippets().isEmpty
    facts.hasSSHProfiles = !inputs.sshProfilesProvider().isEmpty
    // The rows the search just built; typing reuses them, so asking costs no new row building.
    let rows = cachedNonFileRows(
      owner: owner, captured: captured, searchContext: rootSearchContext(captured),
      sources: searchSources)
    facts.hasTmux = rows.contains(where: PaletteScopes.isTmuxRow)
    facts.hasComments = rows.contains { $0.kind == .comment }
    return facts
  }

  private func forwardedScopeFacts(_ graph: ForwardedWorkspaceGraph) -> PaletteScopeFacts {
    let captured = graph.actionContext(focusedWindowID: "main-window")
    let context = rootSearchContext(captured)
    let panels = graph.panels
    var facts = PaletteScopeFacts(
      hasRepository: captured.repo != nil,
      hasFileSource: isSSHFileSearchContext(captured, graph: graph)
        ? graph.files.sshPaletteFolder(in: captured) != nil
        : forwardedIndexTabID(graph, context: captured) != nil)
    facts.hasSnippets =
      panels.supports(ForwardedWorkspacePanels.snippetReadMethods)
      && !panels.snippets.snippets.isEmpty
    if panels.supports(ForwardedWorkspacePanels.profileListMethods),
      case .loaded(let snapshot) = panels.profiles.snapshot
    {
      facts.hasSSHProfiles = !snapshot.validProfiles.isEmpty
    }
    facts.hasTmux = graph.tools.rows(context: context).contains(where: PaletteScopes.isTmuxRow)
    if graph.actionRefusal("composer.toggle") == nil,
      let tabID = captured.workspaceTab?.id,
      let projection = graph.composerProjection(for: tabID)
    {
      facts.hasComments = !projection.composerDraft.sourceComments.isEmpty
    }
    return facts
  }
}

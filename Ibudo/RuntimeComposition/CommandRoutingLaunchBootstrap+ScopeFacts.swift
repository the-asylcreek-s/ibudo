import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  /// Cheap check of what the palette scopes could search; no index or git work.
  /// The palette reads it only when a scope name matches or a scope's list is empty.
  func scopeFacts() -> PaletteScopeFacts {
    guard let owner = paletteOwner() else { return PaletteScopeFacts() }
    let captured = owner.capturedContext()
    var facts = PaletteScopeFacts(
      hasRepository: captured.repo != nil, hasFileSource: owner.hasFileSource(in: captured))
    // The rows the search just built; typing reuses them, so asking costs no new row building.
    let rows = cachedNonFileRows(
      owner: owner, captured: captured, searchContext: rootSearchContext(captured),
      sources: searchSources)
    facts.hasSnippets = rows.contains { $0.kind == .snippet }
    facts.hasPrograms = rows.contains { $0.kind == .program }
    facts.hasSSHProfiles = rows.contains { $0.kind == .ssh }
    facts.hasTmux = rows.contains(where: PaletteScopes.isTmuxRow)
    facts.hasComments = rows.contains { $0.kind == .comment }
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
    // A list that arrived another way, such as the GitHub panel's refresh, outranks an old failure.
    if list?.value == nil { facts.failedScopeReasons = scopeLoads.failures }
    if facts.hasGitHubRepository, list?.value == nil, list?.lastError == nil {
      facts.loadingScopeIDs.insert("pull_requests")
    }
    return facts
  }
}

import Foundation
import IbudoCommands
import IbudoCore

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  /// The focused-git store and the context to read it with: the viewer's own, or the owner's for a forwarded workspace.
  func gitScopeSource() -> (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)? {
    switch inputs.runtimeReference.runtime?.workspaceServices ?? .local {
    case .local:
      guard let runtime = inputs.runtimeReference.runtime,
        let context = inputs.controllerReference.controller?.openedContext
      else { return nil }
      return (runtime.gitFocusedRepoRuntimeStore, context)
    case .forwarded(let graph):
      guard let store = graph.git?.store else { return nil }
      return (store, graph.actionContext(focusedWindowID: "main-window"))
    case .unavailable:
      return nil
    }
  }

  /// Loads what a scope needs when it opens. Data the rest of the app only loads on demand has no other trigger.
  func scopeChanged(_ scope: PaletteScope?) {
    guard let source = gitScopeSource() else {
      // A dispatched row can release its claim after the palette closed; that needs no context.
      if scope == nil {
        inputs.runtimeReference.runtime?.workspaceGitStore?
          .paletteScopeChanged(nil, context: ActionContextSnapshot())
      }
      return
    }
    source.store.paletteScopeChanged(scope?.loads, context: source.context)
    if scope?.loads == .pullRequests { refreshPullRequests(source) }
  }

  private func refreshPullRequests(
    _ source: (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)
  ) {
    guard let targetID = source.store.currentActionGitHubProjection(context: source.context)?
      .repositoryTargetID
    else { return }
    let request = ActionRequest(
      id: "github.refresh_pull_requests", payload: ["target_id": .string(targetID)])
    let target = dispatchTarget()
    let context = actionContext(for: request, openedContext: source.context, target: target)
    let runtime = trace.commandRoutingRuntime
    Task { @MainActor in
      _ = try? await RemoteServersRuntime.$actionTarget.withValue(target) {
        try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request, context: context, runtime: runtime, source: "command_palette_scope")
      }
    }
  }
}

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  /// Stash, commit and remote rows of the open scope. They exist only inside their scope, so the
  /// root list never carries them. The model is the viewer's own or, in a forwarded workspace, the owner's.
  static func gitScopeRows(
    model: GitFocusedRepoRuntimeModel?, kinds: Set<RootSearchResultKind>?,
    context: RootSearchContext,
    availability: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability
  ) -> [RootSearchRow] {
    guard let kinds, let model, let resolved = model.state.resolvedContext else { return [] }
    var rows: [RootSearchRow] = []
    if kinds.contains(.gitStash) {
      rows += GitStashRootSearchSource(
        repositoryID: resolved.repositoryID,
        targets: model.nativeStashTargets.map { GitStashSearchTarget(id: $0.id, entry: $0.entry) },
        availability: availability
      ).rows(context: context)
    }
    if kinds.contains(.gitCommit) {
      rows += GitHistoryRootSearchSource(
        repositoryID: resolved.repositoryID,
        targets: model.nativeHistoryTargets.map {
          GitHistorySearchTarget(id: $0.id, entry: $0.entry)
        },
        availability: availability
      ).rows(context: context)
    }
    if kinds.contains(.gitRemote), let snapshot = resolved.snapshot {
      rows += GitRemoteRootSearchSource(
        repositoryID: resolved.repositoryID, remotes: snapshot.configuredRemoteNames,
        upstreamRemote: snapshot.branch.upstreamRemoteName, availability: availability
      ).rows(context: context)
    }
    return rows
  }
}

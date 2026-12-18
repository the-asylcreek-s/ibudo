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
    if scope == nil { scopeLoads.reset() }
    guard let source = gitScopeSource() else {
      // A dispatched row can release its claim after the palette closed; that needs no context.
      if scope == nil {
        inputs.runtimeReference.runtime?.workspaceGitStore?
          .paletteScopeChanged(nil, context: ActionContextSnapshot())
      }
      return
    }
    source.store.paletteScopeChanged(scope?.loads, context: source.context)
    guard let scope else { return }
    switch scope.loads {
    case .pullRequests: refreshPullRequests(scope, source)
    case .gitHistory: scopeLoads.begin(PaletteScopeLoadState.Attempt(scope: scope, source: source))
    case nil: break
    }
  }

  /// Runs the open scope's load again once what it depends on has changed, such as the repository
  /// target resolving after the scope opened. The attempt key keeps an unchanged scope from looping.
  func retryScopeLoadIfNeeded() {
    guard let controller = inputs.controllerReference.controller, controller.isOpen,
      let scope = controller.activeScope, scope.loads != nil,
      let source = gitScopeSource(),
      scopeLoads.lastAttempt != PaletteScopeLoadState.Attempt(scope: scope, source: source)
    else { return }
    scopeChanged(scope)
  }

  private func refreshPullRequests(
    _ scope: PaletteScope,
    _ source: (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)
  ) {
    let attempt = PaletteScopeLoadState.Attempt(scope: scope, source: source)
    scopeLoads.begin(attempt)
    guard let targetID = attempt.repositoryTargetID else { return }
    let request = ActionRequest(
      id: "github.refresh_pull_requests", payload: ["target_id": .string(targetID)])
    let target = dispatchTarget()
    let context = actionContext(for: request, openedContext: source.context, target: target)
    let runtime = trace.commandRoutingRuntime
    let loads = scopeLoads
    let controllerReference = inputs.controllerReference
    Task { @MainActor in
      let reason: String?
      do {
        let result = try await RemoteServersRuntime.$actionTarget.withValue(target) {
          try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
            request, context: context, runtime: runtime, source: "command_palette_scope")
        }
        switch result {
        case .unavailable(let unavailable): reason = unavailable.reason
        case .failed(let failure): reason = failure.message
        case .succeeded, .requiresConfirmation: reason = nil
        }
      } catch {
        reason = error.localizedDescription
      }
      guard let reason, loads.fail(attempt, reason: reason) else { return }
      controllerReference.controller?.refreshResultsIfOpenKeepingRows()
    }
  }
}

/// What the open scope's load last tried and why it failed; the facts show the reason instead of "Loading…".
@MainActor
final class PaletteScopeLoadState {
  /// What a load depends on: a new key means the previous attempt no longer applies.
  struct Attempt: Equatable {
    let scopeID: String
    let model: ObjectIdentifier?
    let repositoryTargetID: String?

    @MainActor
    init(scope: PaletteScope, source: (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)) {
      let model = source.store.currentActionModel(context: source.context)
      scopeID = scope.id
      self.model = model.map(ObjectIdentifier.init)
      repositoryTargetID = model?.gitHubProjection.repositoryTargetID
    }
  }

  private(set) var lastAttempt: Attempt?
  private(set) var failures: [String: String] = [:]

  func begin(_ attempt: Attempt) {
    lastAttempt = attempt
    failures[attempt.scopeID] = nil
  }

  /// False when the scope moved on, so a late result is dropped.
  func fail(_ attempt: Attempt, reason: String) -> Bool {
    guard lastAttempt == attempt else { return false }
    failures[attempt.scopeID] = reason
    return true
  }

  func reset() {
    lastAttempt = nil
    failures = [:]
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

import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import Observation

@MainActor
final class GitBranchPaletteObservation {
  private struct Value: Equatable {
    let isOpen: Bool
    let capturedTabID: WorkspaceTabID?
    let capturedRepoRoot: String?
    let capturedContextGeneration: Int?
    let followedTabID: WorkspaceTabID?
    let modelID: ObjectIdentifier?
    let revision: Int?
    let scopeData: GitFocusedRepoScopeData?

    /// Everything but the branch revision: a change here can alter rows other than the branch ones.
    func nonBranchInputsDiffer(from other: Value) -> Bool {
      capturedTabID != other.capturedTabID
        || capturedRepoRoot != other.capturedRepoRoot
        || capturedContextGeneration != other.capturedContextGeneration
        || followedTabID != other.followedTabID
        || modelID != other.modelID
        || scopeData != other.scopeData
    }
  }

  private weak var controller: CommandPaletteController?
  /// The git store the palette reads and the context to read it with: the viewer's own, or the owner's when forwarded.
  private let gitSource: @MainActor () -> (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?
  private let runtimeReference: RuntimeReference
  /// Reloads the open scope when what its load depends on changed since it last ran.
  private let retryScopeLoad: @MainActor () -> Void

  init(
    controller: CommandPaletteController,
    runtimeReference: RuntimeReference,
    gitSource: @escaping @MainActor () -> (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?,
    retryScopeLoad: @escaping @MainActor () -> Void
  ) {
    self.controller = controller
    self.runtimeReference = runtimeReference
    self.gitSource = gitSource
    self.retryScopeLoad = retryScopeLoad
  }

  func start() {
    trackChanges()
  }

  private func trackChanges() {
    let source = gitSource()
    let trackedModel = currentModel(source)
    let trackedValue = value(model: trackedModel, source: source)
    withObservationTracking {
      guard let controller else { return }
      _ = controller.isOpen
      _ = controller.openedContext
      _ = source?.store.followedWorkspaceTabID
      // Looked up inside the tracking so a model that appears after this ran is observed too.
      _ = currentModel(source)
      _ = trackedModel?.branchPaletteRevision
      _ = trackedModel?.scopeData
      // The PR scope's load retries when the repository's GitHub target changes.
      _ = trackedModel?.gitHubProjection.repositoryTargetID
    } onChange: {
      Task { @MainActor [self] in
        let source = gitSource()
        let currentValue = value(model: currentModel(source), source: source)
        if trackedValue.isOpen != currentValue.isOpen {
          Task { await runtimeReference.runtime?.gitPaletteVisibilityChanged(isOpen: currentValue.isOpen) }
        }
        if trackedValue.isOpen, currentValue.isOpen, showsGitRows {
          if trackedValue.nonBranchInputsDiffer(from: currentValue) {
            controller?.refreshResultsIfOpen()
          } else if trackedValue.revision != currentValue.revision {
            controller?.refreshResultsIfOpenKeepingRows()
          }
        }
        retryScopeLoad()
        trackChanges()
      }
    }
  }

  /// Kinds of row built from the focused repo's Git data. A scope with none of them, like Files,
  /// would only repeat its other searches (a remote file search is a request to the host).
  private static let gitFedKinds: Set<RootSearchResultKind> = [
    .action, .scope, .gitBranch, .pullRequest, .gitStash, .gitCommit, .gitRemote,
  ]

  private var showsGitRows: Bool {
    guard let kinds = controller?.activeScope?.kinds else { return true }
    return !kinds.isDisjoint(with: Self.gitFedKinds)
  }

  private func currentModel(
    _ source: (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?
  ) -> GitFocusedRepoRuntimeModel? {
    guard let source else { return nil }
    return source.store.currentActionModel(context: source.context)
  }

  private func value(
    model: GitFocusedRepoRuntimeModel?,
    source: (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?
  ) -> Value {
    let context = controller?.openedContext
    return Value(
      isOpen: controller?.isOpen == true,
      capturedTabID: context?.workspaceTab?.id,
      capturedRepoRoot: context?.repo?.root,
      capturedContextGeneration: context?.repo?.contextGeneration,
      followedTabID: source?.store.followedWorkspaceTabID,
      modelID: model.map(ObjectIdentifier.init),
      revision: model?.branchPaletteRevision,
      scopeData: model?.scopeData
    )
  }
}

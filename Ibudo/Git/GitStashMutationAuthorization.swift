import Foundation
import IbudoCore

@MainActor
struct GitStashMutationOwnership {
  private var operations: [GitRepositoryID: GitOperationID] = [:]

  func isPending(_ repositoryID: GitRepositoryID) -> Bool {
    operations[GitRepositoryID(root: repositoryID.root)] != nil
  }

  func operationID(for repositoryID: GitRepositoryID) -> GitOperationID? {
    operations[GitRepositoryID(root: repositoryID.root)]
  }

  mutating func claim(_ repositoryID: GitRepositoryID, operationID: GitOperationID) -> Bool {
    let repositoryID = GitRepositoryID(root: repositoryID.root)
    guard operations[repositoryID] == nil else { return false }
    operations[repositoryID] = operationID
    return true
  }

  mutating func release(_ repositoryID: GitRepositoryID, operationID: GitOperationID) {
    let repositoryID = GitRepositoryID(root: repositoryID.root)
    guard operations[repositoryID] == operationID else { return }
    operations[repositoryID] = nil
  }
}

struct GitFocusedRepoHistoryActionTarget: Sendable, Equatable {
  let id: String
  let repositoryID: GitRepositoryID
  let workspaceTabID: WorkspaceTabID
  let contextGeneration: Int
  let presentationGeneration: Int
  let source: CapturedDiffSource
}

struct GitFocusedRepoStashActionTarget: Sendable, Equatable {
  let id: String
  let repositoryID: GitRepositoryID
  let workspaceTabID: WorkspaceTabID
  let contextGeneration: Int
  let presentationGeneration: Int
  let entry: GitStashEntry

  var source: CapturedDiffSource {
    .stash(ref: entry.ref, objectID: entry.objectID)
  }
}

@MainActor
struct GitFocusedRepoNativePresentation {
  private(set) var generation = 0
  private(set) var historyTargets: [GitFocusedRepoHistoryActionTarget] = []
  private(set) var stashTargets: [GitFocusedRepoStashActionTarget] = []
  private var historyEntries: [GitHistoryEntry] = []
  private var stashEntries: [GitStashEntry] = []

  mutating func reset() {
    generation += 1
    historyTargets = []
    stashTargets = []
    historyEntries = []
    stashEntries = []
  }

  mutating func reconcile(
    snapshot: GitRepositorySnapshot,
    workspaceTabID: WorkspaceTabID,
    contextGeneration: Int
  ) {
    guard snapshot.recentHistory != historyEntries || snapshot.stashes != stashEntries else {
      return
    }
    generation += 1
    historyEntries = snapshot.recentHistory
    stashEntries = snapshot.stashes
    historyTargets = snapshot.recentHistory.map {
      GitFocusedRepoHistoryActionTarget(
        id: UUID().uuidString,
        repositoryID: snapshot.repositoryID,
        workspaceTabID: workspaceTabID,
        contextGeneration: contextGeneration,
        presentationGeneration: generation,
        source: .commit(objectID: $0.objectID)
      )
    }
    stashTargets = snapshot.stashes.map {
      GitFocusedRepoStashActionTarget(
        id: UUID().uuidString,
        repositoryID: snapshot.repositoryID,
        workspaceTabID: workspaceTabID,
        contextGeneration: contextGeneration,
        presentationGeneration: generation,
        entry: $0
      )
    }
  }

  func historyTarget(
    id: String,
    repositoryID: GitRepositoryID,
    workspaceTabID: WorkspaceTabID,
    contextGeneration: Int
  ) -> GitFocusedRepoHistoryActionTarget? {
    historyTargets.first {
      $0.id == id
        && $0.repositoryID == repositoryID
        && $0.workspaceTabID == workspaceTabID
        && $0.contextGeneration == contextGeneration
        && $0.presentationGeneration == generation
    }
  }

  func stashTarget(
    id: String,
    repositoryID: GitRepositoryID,
    workspaceTabID: WorkspaceTabID,
    contextGeneration: Int
  ) -> GitFocusedRepoStashActionTarget? {
    stashTargets.first {
      $0.id == id
        && $0.repositoryID == repositoryID
        && $0.workspaceTabID == workspaceTabID
        && $0.contextGeneration == contextGeneration
        && $0.presentationGeneration == generation
    }
  }
}

@MainActor
extension GitFocusedRepoRuntimeModel {
  func nativeHistoryTarget(id: String) -> GitFocusedRepoHistoryActionTarget? {
    guard selectedPanelTab == .history, let context = state.resolvedContext else {
      return nil
    }
    return nativePresentation.historyTarget(
      id: id,
      repositoryID: context.repositoryID,
      workspaceTabID: context.workspaceTabID,
      contextGeneration: context.contextGeneration
    )
  }

  func nativeStashTarget(id: String) -> GitFocusedRepoStashActionTarget? {
    guard selectedPanelTab == .history, let context = state.resolvedContext else {
      return nil
    }
    return nativePresentation.stashTarget(
      id: id,
      repositoryID: context.repositoryID,
      workspaceTabID: context.workspaceTabID,
      contextGeneration: context.contextGeneration
    )
  }

  func revalidateNativeSlices(
    _ slices: Set<GitRepositoryRefreshSlice>,
    trigger: GitRepositoryRefreshTrigger = .context,
    effect: GitRepositoryRefreshEffect? = nil,
    originatingPresentationGeneration: Int? = nil,
    originatingReceipt: GitSidebarRefreshReceipt? = nil
  ) async -> GitFocusedRepoRefreshAcceptance {
    if usesCoordinatedRefresh {
      return await requestCoordinatedRefresh(
        effect: effect
          ?? GitRepositoryRefreshEffect(
            repositorySlices: slices,
            invalidatesActiveDiffs: slices.contains(.workingTree),
            triggers: [trigger],
            requestCount: 1
          ),
        originatingPresentationGeneration: originatingPresentationGeneration,
        originatingReceipt: originatingReceipt
      )
    } else {
      let generations = Dictionary(
        uniqueKeysWithValues: slices.map {
          ($0, repositoryModel?.refreshState(for: $0).refreshGeneration ?? -1)
        })
      await refreshSnapshot(kind: .history, operationID: nil, slices: slices)
      let accepted = slices.allSatisfy {
        guard let state = repositoryModel?.refreshState(for: $0) else { return false }
        return state.refreshGeneration > (generations[$0] ?? -1)
          && state.lastError == nil
          && repositoryModel?.invalidatedSlices.contains($0) == false
      }
      return GitFocusedRepoRefreshAcceptance(
        accepted: accepted,
        diagnosticCode: accepted ? nil : "git_refresh_not_accepted"
      )
    }
  }

  func reconcileNativePresentation(with snapshot: GitRepositorySnapshot?) {
    guard let snapshot, let context = state.resolvedContext else {
      resetNativePresentation()
      return
    }
    nativePresentation.reconcile(
      snapshot: snapshot,
      workspaceTabID: context.workspaceTabID,
      contextGeneration: context.contextGeneration
    )
    nativeHistoryTargets = nativePresentation.historyTargets
    nativeStashTargets = nativePresentation.stashTargets
  }

  func resetNativePresentation() {
    nativePresentation.reset()
    nativeHistoryTargets = []
    nativeStashTargets = []
  }
}

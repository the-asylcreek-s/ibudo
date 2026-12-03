import Foundation
import IbudoCore

@MainActor
struct GitStashMutationOwnership {
  private var operations: [GitRepositoryID: GitOperationID] = [:]

  func isPending(_ repositoryID: GitRepositoryID) -> Bool {
    operations[repositoryID] != nil
  }

  func operationID(for repositoryID: GitRepositoryID) -> GitOperationID? {
    operations[repositoryID]
  }

  mutating func claim(_ repositoryID: GitRepositoryID, operationID: GitOperationID) -> Bool {
    guard operations[repositoryID] == nil else { return false }
    operations[repositoryID] = operationID
    return true
  }

  mutating func release(_ repositoryID: GitRepositoryID, operationID: GitOperationID) {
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
  let entry: GitHistoryEntry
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
  private(set) var latestCommitTarget: GitFocusedRepoHistoryActionTarget?
  private var latestCommit: GitHistoryEntry?
  private(set) var stashTargets: [GitFocusedRepoStashActionTarget] = []
  private var historyEntries: [GitHistoryEntry] = []
  private var stashEntries: [GitStashEntry] = []

  mutating func reset() {
    generation += 1
    historyTargets = []
    latestCommitTarget = nil
    latestCommit = nil
    stashTargets = []
    historyEntries = []
    stashEntries = []
  }

  mutating func reconcile(
    snapshot: GitRepositorySnapshot,
    workspaceTabID: WorkspaceTabID,
    contextGeneration: Int
  ) {
    guard snapshot.recentHistory != historyEntries || snapshot.stashes != stashEntries
      || snapshot.branch.latestCommit != latestCommit else {
      return
    }
    generation += 1
    historyEntries = snapshot.recentHistory
    stashEntries = snapshot.stashes
    latestCommit = snapshot.branch.latestCommit
    latestCommitTarget = latestCommit.map {
      GitFocusedRepoHistoryActionTarget(id: UUID().uuidString, repositoryID: snapshot.repositoryID,
        workspaceTabID: workspaceTabID, contextGeneration: contextGeneration,
        presentationGeneration: generation, source: .commit(objectID: $0.objectID), entry: $0)
    }
    historyTargets = snapshot.recentHistory.map {
      GitFocusedRepoHistoryActionTarget(
        id: UUID().uuidString,
        repositoryID: snapshot.repositoryID,
        workspaceTabID: workspaceTabID,
        contextGeneration: contextGeneration,
        presentationGeneration: generation,
        source: .commit(objectID: $0.objectID),
        entry: $0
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
    (historyTargets + [latestCommitTarget].compactMap { $0 }).first {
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
    guard let context = state.resolvedContext,
      isHistoryPresented || nativeLatestCommitTarget?.id == id else {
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
    guard isHistoryPresented, let context = state.resolvedContext else {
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
    let targetsChanged =
      nativeHistoryTargets != nativePresentation.historyTargets
      || nativeStashTargets != nativePresentation.stashTargets
    nativeLatestCommitTarget = nativePresentation.latestCommitTarget
    nativeHistoryTargets = nativePresentation.historyTargets
    nativeStashTargets = nativePresentation.stashTargets
    noteScopeSourcesChanged(remotes: snapshot.configuredRemoteNames, targetsChanged: targetsChanged)
  }

  func resetNativePresentation() {
    nativePresentation.reset()
    nativeLatestCommitTarget = nil
    nativeHistoryTargets = []
    nativeStashTargets = []
    noteScopeSourcesChanged(remotes: [], targetsChanged: true)
  }
}

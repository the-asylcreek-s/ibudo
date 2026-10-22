import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices

struct GitConflictFileKey: Hashable {
  let repositoryID: GitRepositoryID
  let path: String
}

struct GitConflictSessionState {
  var history: [GitConflictFileKey: GitConflictUndoHistory] = [:]
  var notices: [GitConflictFileKey: String] = [:]
  var blocked: Set<GitConflictFileKey> = []
  var pending: Set<GitRepositoryID> = []
}

extension GitFocusedRepoRuntimeStore {
  func loadSidebarConflict(_ context: GitFocusedRepoContext, path: String) async throws -> GitSidebarConflictPresentation {
    let bundle = try sidebarBundle(context)
    let snapshot = try await bundle.conflicts.load(path: path)
    guard try sidebarBundle(context) === bundle else { throw GitConflictServiceError.contextChanged }
    let key = GitConflictFileKey(repositoryID: context.repositoryID, path: path)
    if !conflictSession.pending.contains(context.repositoryID),
      conflictSession.history[key]?.reconcile(snapshot.capture) == true {
      conflictSession.notices[key] = nil
    }
    return conflictPresentation(snapshot)
  }

  func reconcileConflictHistory(_ context: GitFocusedRepoContext) {
    guard !conflictSession.pending.contains(context.repositoryID), let workingTree = context.snapshot?.workingTree else { return }
    let conflicted = Set(workingTree.changedFiles.filter { $0.conflict != nil || $0.status == .conflicted }.map(\.path))
    for key in conflictSession.history.keys where key.repositoryID == context.repositoryID && !conflicted.contains(key.path) {
      conflictSession.history[key] = nil
      conflictSession.notices[key] = nil
    }
  }

  func performSidebarConflict(_ context: GitFocusedRepoContext, snapshot: GitConflictFileSnapshot,
    action: GitSidebarConflictAction) async throws -> GitSidebarConflictPresentation? {
    let bundle = try sidebarBundle(context)
    let repositoryID = context.repositoryID
    let key = GitConflictFileKey(repositoryID: repositoryID, path: snapshot.path)
    guard snapshot.repositoryID == repositoryID else { throw GitConflictServiceError.contextChanged }
    guard !conflictSession.blocked.contains(key) else { throw GitConflictServiceError.outcomeUncertain }
    guard conflictSession.pending.insert(repositoryID).inserted else {
      throw GitConflictServiceError.unavailable("Another conflict action is running in this repository.")
    }
    let operationID = GitOperationID(UUID().uuidString)
    executionRuntime?.bindOperation(operationID, bundle: bundle)
    await beginCoordinatedMutation?(repositoryID, operationID)
    let matches: GitConflictResolutionService.ContextMatches = { [weak self] in
      await MainActor.run { (try? self?.sidebarBundle(context)) === bundle }
    }
    let result: Result<GitSidebarConflictPresentation?, any Error>
    do {
      switch action {
      case .accept(let regionID, let choice):
        let updated = try await bundle.conflicts.accept(snapshot, regionID: regionID,
          action: choice, contextMatches: matches)
        conflictSession.history[key, default: GitConflictUndoHistory()].record(before: snapshot.capture, after: updated.capture)
        conflictSession.notices[key] = nil
        result = .success(conflictPresentation(updated))
      case .undo:
        guard let history = conflictSession.history[key] else { throw GitConflictServiceError.staleSnapshot }
        let data = try history.dataToRestore(for: snapshot.capture)
        let updated = try await bundle.conflicts.restore(expectedSnapshot: snapshot, data: data, contextMatches: matches)
        conflictSession.history[key]?.didRestore(updated.capture)
        conflictSession.notices[key] = nil
        result = .success(conflictPresentation(updated))
      case .stage:
        try await bundle.conflicts.stage(snapshot, contextMatches: matches)
        conflictSession.history[key] = nil
        conflictSession.notices[key] = nil
        result = .success(nil)
      }
    } catch {
      if let conflictError = error as? GitConflictServiceError {
        switch conflictError {
        case .outcomeUncertain:
          conflictSession.history[key] = nil
          conflictSession.blocked.insert(key)
          conflictSession.notices[key] = "The connection did not confirm the result. Review and finish this file externally. Conflict actions and Undo are disabled for this file for this app session."
        case .staleSnapshot:
          conflictSession.history[key] = nil
          conflictSession.notices[key] = nil
        default: break
        }
      }
      result = .failure(error)
    }
    await endCoordinatedMutation?(repositoryID, operationID)
    executionRuntime?.bindOperation(operationID, bundle: nil)
    conflictSession.pending.remove(repositoryID)
    for model in models.values where model.state.resolvedContext?.repositoryID == repositoryID {
      model.refreshFromUserAction()
    }
    return try result.get()
  }

  private func conflictPresentation(_ snapshot: GitConflictFileSnapshot) -> GitSidebarConflictPresentation {
    let key = GitConflictFileKey(repositoryID: snapshot.repositoryID, path: snapshot.path)
    return GitSidebarConflictPresentation(snapshot: snapshot,
      canUndo: conflictSession.history[key]?.isEmpty == false,
      notice: conflictSession.notices[key], isBlocked: conflictSession.blocked.contains(key))
  }
}

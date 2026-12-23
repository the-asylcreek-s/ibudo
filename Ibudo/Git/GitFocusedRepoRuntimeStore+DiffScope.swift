import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

extension GitDiffScopeHistory {
  init(repositoryModel: GitRepositoryStoreModel?) {
    let refresh = repositoryModel?.historyRefresh
    self.init(
      entries: repositoryModel?.currentSnapshot.recentHistory ?? [],
      phase: GitDiffScopeHistoryPhase(
        hasSuccessfulValue: refresh?.hasSuccessfulValue == true, isFailed: refresh?.state == .failed))
  }
}

extension GitFocusedRepoRuntimeModel {
  /// The sidebar scope menu's commits for the tab's repository.
  var diffScopeHistory: GitDiffScopeHistory {
    guard state.resolvedContext != nil else { return .unavailable }
    return GitDiffScopeHistory(repositoryModel: repositoryModel)
  }
}

extension GitFocusedRepoRuntimeStore {
  /// The sidebar's scope for a tab. It belongs to the repository it was chosen in.
  func sidebarDiffScope(for tabID: WorkspaceTabID) -> CapturedDiffSource {
    guard let selection = panelMemory.tabs[tabID]?.diffScope,
      selection.repositoryID == models[tabID]?.state.resolvedContext?.repositoryID
    else { return .uncommitted }
    return selection.source
  }

  func selectSidebarDiffScope(_ source: CapturedDiffSource, context: ActionContextSnapshot) {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID],
      let repositoryID = model.state.resolvedContext?.repositoryID
    else { return }
    if case .stash = source { return }
    model.memory.diffScope = source == .uncommitted ? nil : (repositoryID, source)
    model.panelPresentationRevision += 1
  }

  /// Retargeting to another repository returns the sidebar to Uncommitted. A repository that has
  /// not resolved yet is not another one.
  func resetSidebarDiffScopeIfRetargeted(_ tabID: WorkspaceTabID) {
    guard let model = models[tabID], let selection = model.memory.diffScope,
      let repositoryID = model.state.resolvedContext?.repositoryID, selection.repositoryID != repositoryID
    else { return }
    model.memory.diffScope = nil
  }

  /// Reads a read-only source for the sidebar through the tab's current execution bundle.
  func sidebarCapturedDocument(
    _ context: GitFocusedRepoContext, source: CapturedDiffSource, direct: Bool
  ) async throws -> GitSidebarCapturedRead {
    let snapshot = try await sidebarCapturedSnapshot(context, source: source, direct: direct)
    return GitSidebarCapturedRead(document: snapshot.document, branch: snapshot.branch)
  }

  /// Reads `visible`'s path from the same source with `contextLines` of context, for expansion and
  /// syntax highlighting.
  func sidebarCapturedContextFile(
    _ context: GitFocusedRepoContext, source: CapturedDiffSource, direct: Bool, visible: DiffFile, contextLines: Int
  ) async throws -> DiffFile {
    guard let path = RepositoryRelativePath(rawValue: visible.displayPath) else { throw CancellationError() }
    let snapshot = try await sidebarCapturedSnapshot(
      context, source: source, direct: direct, path: path,
      oldPath: visible.oldDisplayPath.flatMap(RepositoryRelativePath.init(rawValue:)), contextLines: contextLines)
    return try snapshot.contextFile(for: visible)
  }

  /// Reads a file the document listed without content; a file over the read bound gets the too-large fallback.
  func sidebarCapturedFile(
    _ context: GitFocusedRepoContext, source: CapturedDiffSource, direct: Bool, visible: DiffFile
  ) async throws -> DiffFile {
    do {
      return try await sidebarCapturedContextFile(context, source: source, direct: direct, visible: visible, contextLines: 3)
    } catch GitCapturedDiffError.outputBound {
      return GitCapturedDiffService.tooLargeFile(visible)
    }
  }

  private func sidebarCapturedSnapshot(
    _ context: GitFocusedRepoContext, source: CapturedDiffSource, direct: Bool,
    path: RepositoryRelativePath? = nil, oldPath: RepositoryRelativePath? = nil, contextLines: Int? = nil
  ) async throws -> GitCapturedDiffSnapshot {
    let captured: GitCapturedDiffSource
    switch source {
    case .commit(let objectID): captured = .commit(objectID: objectID)
    case .branch(let refs): captured = .branch(refs, direct: direct)
    case .uncommitted, .stash: throw CancellationError()
    }
    let bundle = try sidebarBundle(context)
    let snapshot = try await bundle.capturedDiff.acquire(GitCapturedDiffRequest(
      repoRoot: context.repoRoot, repositoryID: context.repositoryID, requestID: GitRequestID(UUID().uuidString),
      documentID: "git-sidebar-captured", generation: context.contextGeneration, source: captured,
      path: path, oldPath: oldPath, contextLines: contextLines))
    guard try sidebarBundle(context) === bundle else { throw CancellationError() }
    return snapshot
  }
}

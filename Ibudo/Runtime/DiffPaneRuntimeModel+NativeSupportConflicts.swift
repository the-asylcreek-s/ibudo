import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension DiffPaneRuntimeModel {
  func configureNativeConflicts(_ provider: inout GitSidebarDiffProvider, identity: DiffRendererIdentity,
    store: GitFocusedRepoRuntimeStore) {
    provider.conflictFile = { [weak self, weak store] context, path in
      guard let self, let store, self.matchesNativeContext(context, identity: identity),
        self.lastSafeDocument?.files.contains(where: { $0.displayPath == path }) == true
      else { throw GitConflictServiceError.contextChanged }
      let bundle = try await self.nativeBundle(identity)
      return try await store.loadConflict(context, path: path, bundle: bundle) { [weak self] in
        guard let self else { throw GitConflictServiceError.contextChanged }
        try self.validateNativeBundle(bundle, identity: identity)
      }
    }
    provider.conflictAction = { [weak self, weak store] context, snapshot, action in
      guard let self, let store else { throw GitConflictServiceError.contextChanged }
      guard self.matchesNativeContext(context, identity: identity), self.canMutateNative(identity) else {
        throw GitConflictServiceError.contextChanged
      }
      let previous = self.nativeActionTail
      let task = Task { @MainActor in
        await previous?.value
        let current = try self.currentNativeActionIdentity()
        return try await self.performNativeConflict(snapshot: snapshot, action: action,
          identity: current, store: store)
      }
      self.nativeConflictTask = task
      self.nativeActionTail = Task { _ = await task.result }
      defer { self.nativeConflictTask = nil }
      return try await task.value
    }
    provider.reconcileConflictHistory = { [weak self, weak store] context in
      guard self?.matchesNativeContext(context, identity: identity) == true else { return }
      store?.reconcileConflictHistory(context)
    }
  }

  private func performNativeConflict(snapshot: GitConflictFileSnapshot,
    action: GitSidebarConflictAction, identity: DiffRendererIdentity,
    store: GitFocusedRepoRuntimeStore) async throws -> GitSidebarConflictPresentation? {
    guard !isClosed,
      snapshot.repositoryID == capturedRepositoryID,
      statusSnapshot?.workingTree.changedFiles.contains(where: { $0.path == snapshot.path }) == true,
      let path = RepositoryRelativePath(rawValue: snapshot.path)
    else { throw GitConflictServiceError.contextChanged }
    guard let context = nativeSupport(identity: identity, openPreview: { _, _, _ in nil })?.context else {
      throw GitConflictServiceError.contextChanged
    }
    let bundle = try await nativeMutationBundle()
    cancelBackgroundRevalidation()
    cancelFileDiffReads()
    let operationID = GitOperationID(UUID().uuidString)
    nativeMutationOperationID = operationID
    pendingFileOperations[operationID] = GitWorkingTreePendingFileOperation(
      operationID: operationID, family: .resolve, paths: [path])
    projectPendingFileOperations(render: true)
    defer {
      isPublishingNativeMutationRefresh = false
      dependencies.fileOperationBoundary(operationID, nil)
      pendingFileOperations[operationID] = nil
      if nativeMutationOperationID == operationID {
        nativeMutationOperationID = nil
        if !isClosed { synchronizeCurrentPresentation() }
      }
    }
    let result: Result<GitSidebarConflictPresentation?, Error>
    do {
      result = .success(try await store.performConflict(context, snapshot: snapshot, action: action,
        bundle: bundle, operationID: operationID) { [weak self] in
          guard let self else { throw GitConflictServiceError.contextChanged }
          try self.validateNativeMutationBundle(bundle)
        })
    } catch { result = .failure(error) }
    isPublishingNativeMutationRefresh = true
    if !isClosed { projectPendingFileOperations(render: true) }
    dependencies.fileOperationBoundary(operationID, bundle)
    if let submit = dependencies.submitSharedRefresh, let bridge = dependencies.sharedRefreshBridge {
      let effect = GitRefreshRoutingPolicy.effect(for: [.status], operationID: operationID, operationFamily: .resolve)
      _ = await bridge.prepareForMutation(repositoryID: capturedRepositoryID, effect: effect)
      await submit(capturedRepositoryID, effect, [])
    } else if !isClosed {
      startRefresh(operationID: operationID, trigger: .mutation)
    }
    let refreshGeneration = generation
    await awaitNativeRefreshPublication()
    guard !isClosed, generation == refreshGeneration, commentDependencies.commentSourceIsCurrent() else {
      throw GitConflictServiceError.contextChanged
    }
    pendingFileOperations[operationID] = nil
    projectPendingFileOperations(render: false)
    if presentationState == .pending, pendingFileOperations.isEmpty {
      presentationState = lastSafeDocument?.files.isEmpty == true ? .clean : .ready
    }
    // The conflict queue can start its next action as soon as this returns.
    // Publish the accepted refresh with mutation authority restored first.
    if nativeMutationOperationID == operationID { nativeMutationOperationID = nil }
    synchronizeCurrentPresentation()
    await pendingProjectionTask?.value
    guard !isClosed, generation == refreshGeneration, commentDependencies.commentSourceIsCurrent() else {
      throw GitConflictServiceError.contextChanged
    }
    return try result.get()
  }
}

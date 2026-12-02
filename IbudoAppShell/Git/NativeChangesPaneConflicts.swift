import IbudoCore

extension NativeChangesPaneState {
  struct ConflictLoadKey: Equatable {
    let revision: GitSidebarDiffRevision?
    let requestID: String?
    let paths: [String]
    let canRead: Bool
    let isBusy: Bool
  }

  var conflictLoadKey: ConflictLoadKey {
    ConflictLoadKey(revision: support.map { GitSidebarDiffRevision($0.context) }, requestID: identity?.requestID,
      paths: displayedPaths.filter { isConflict(path: $0) }, canRead: canRead,
      isBusy: !conflictPreview.conflictBusy.isEmpty)
  }

  func isConflict(_ file: DiffFile) -> Bool { isConflict(path: file.displayPath) }

  func isConflict(path: String) -> Bool {
    rows.contains { $0.path == path && $0.status == .conflicted }
  }

  // The queue outlives individual renderer generations. Resolve authority for each
  // operation so a preceding choice's refresh cannot leave the next choice stale.
  var conflictProvider: GitSidebarDiffProvider {
    var provider = support?.provider ?? .unavailable
    provider.conflictAction = { [weak self] _, snapshot, action in
      guard let self, self.canRead, let support = self.support, support.canMutate,
        let perform = support.provider.conflictAction else { throw CancellationError() }
      let result = try await perform(support.context, snapshot, action)
      if let fingerprint = self.reviewed[snapshot.path],
        result.flatMap({ GitSidebarDiffState.reviewFingerprint([$0.snapshot.diff]) }) != fingerprint {
        self.reviewed[snapshot.path] = nil
      }
      return result
    }
    return provider
  }

  func prepareConflicts() async {
    guard canRead, let support, support.provider.conflictFile != nil else {
      conflictPreview.suspend()
      return
    }
    guard conflictPreview.conflictBusy.isEmpty else { return }
    let key = conflictLoadKey
    await conflictPreview.reload(context: support.context, provider: conflictProvider,
      loadStatistics: false, preservePresentationAcrossGenerations: true)
    guard !Task.isCancelled, conflictLoadKey == key else { return }
    await conflictPreview.prepare(paths: key.paths, provider: conflictProvider, revalidate: true)
    for (path, laneFiles) in conflictPreview.files {
      if let fingerprint = reviewed[path], GitSidebarDiffState.reviewFingerprint(laneFiles) != fingerprint {
        reviewed[path] = nil
      }
    }
  }

  func performConflict(_ action: GitSidebarConflictAction, path: String) {
    guard isVisible, !released, support?.canMutate == true || !conflictPreview.conflictBusy.isEmpty else { return }
    conflictPreview.performConflict(action, path: path, provider: conflictProvider)
  }

  func retryConflict(_ path: String) {
    guard canRead else { return }
    if conflictPreview.expanded.contains(path) {
      conflictPreview.toggle(path, fileCount: orderedPaths.count, provider: conflictProvider)
    }
    conflictPreview.toggle(path, fileCount: orderedPaths.count, provider: conflictProvider)
  }
}

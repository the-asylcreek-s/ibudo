import Foundation
import IbudoCore

extension NativeChangesPaneState {
  var mode: DiffLaneIdentity { document?.changesPane?.sourceMode == .staged ? .staged : .unstaged }
  var reviewedPaths: Set<String> {
    Set((document?.files ?? []).compactMap { file in
      let displayed = conflictPreview.files[file.displayPath] ?? file
      guard let fingerprint = reviewed[mode]?[file.displayPath] else { return nil }
      return displayed.loadState != nil || GitSidebarDiffState.reviewFingerprint(displayed) == fingerprint
        ? file.displayPath : nil
    })
  }

  func canMarkReviewed(_ file: DiffFile) -> Bool {
    let file = conflictPreview.files[file.displayPath] ?? file
    return file.loadState == nil && GitSidebarDiffState.reviewFingerprint(file) != nil
  }

  func toggleReviewed(_ file: DiffFile) {
    let file = conflictPreview.files[file.displayPath] ?? file
    if reviewed[mode]?[file.displayPath] != nil {
      reviewed[mode]?[file.displayPath] = nil
    } else if file.loadState == nil, let fingerprint = GitSidebarDiffState.reviewFingerprint(file) {
      reviewed[mode, default: [:]][file.displayPath] = fingerprint
    }
  }

  func toggleAllReviewed() {
    guard !isMarkingAllReviewed else { return }
    if !reviewedPaths.isEmpty {
      reviewed[mode] = nil
      return
    }
    guard canRead, let document, let support else { return }
    suspendReview()
    let epoch = reviewEpoch
    let lane = mode
    let identity = identity
    let paths = document.files.map(\.displayPath)
    isMarkingAllReviewed = true
    reviewTask = Task { [weak self] in
      defer { if self?.reviewEpoch == epoch { self?.isMarkingAllReviewed = false; self?.reviewAcquiringPath = nil } }
      for path in paths {
        guard !Task.isCancelled, self?.reviewEpoch == epoch, self?.identity == identity,
          let relative = RepositoryRelativePath(rawValue: path) else { return }
        // Review reads are sequential and never accumulate another diff cache.
        self?.reviewAcquiringPath = path
        let file: DiffFile
        do { file = try await Self.reviewFile(path: relative, support: support, lane: lane) }
        catch { continue }
        guard let self, !Task.isCancelled, self.reviewEpoch == epoch, self.identity == identity else { return }
        self.reviewed[lane, default: [:]][path] = GitSidebarDiffState.reviewFingerprint(file)
      }
    }
  }

  func reconcileReview(previous: DiffDocument?, becameReadable: Bool = false) {
    guard let document else { return }
    if previous?.changesPane?.repositoryID != document.changesPane?.repositoryID {
      reviewed.removeAll()
    }
    if !canRead { suspendReview() }
    guard becameReadable || previous?.files != document.files || previous?.generation != document.generation
      || previous?.sourceKey != document.sourceKey else { return }
    if let previous, isOwnReviewPublication(previous: previous, current: document) { return }
    if !becameReadable, let previous, isReviewHydration(previous: previous, current: document) { return }
    suspendReview()
    let paths = Set(document.files.map(\.displayPath))
    reviewed[mode] = reviewed[mode]?.filter { paths.contains($0.key) }
    for file in document.files where file.loadState == nil {
      if let fingerprint = reviewed[mode]?[file.displayPath],
        GitSidebarDiffState.reviewFingerprint(file) != fingerprint {
        reviewed[mode]?[file.displayPath] = nil
      }
    }
    let pending = document.files.filter { $0.loadState != nil && reviewed[mode]?[$0.displayPath] != nil }
    guard canRead, !pending.isEmpty, let support else { return }
    let epoch = reviewEpoch
    let lane = mode
    let identity = identity
    reviewTask = Task { [weak self] in
      for file in pending {
        guard !Task.isCancelled, self?.reviewEpoch == epoch, self?.identity == identity,
          let path = RepositoryRelativePath(rawValue: file.displayPath) else { return }
        let loaded: DiffFile
        do { loaded = try await Self.reviewFile(path: path, support: support, lane: lane) }
        catch { continue }
        guard let self, !Task.isCancelled, self.reviewEpoch == epoch, self.identity == identity else { return }
        if self.reviewed[lane]?[file.displayPath] != GitSidebarDiffState.reviewFingerprint(loaded) {
          self.reviewed[lane]?[file.displayPath] = nil
        }
      }
    }
  }

  private static func reviewFile(path: RepositoryRelativePath, support: NativeChangesPaneSupport,
    lane: DiffLaneIdentity) async throws -> DiffFile {
    if let reviewFile = support.reviewFile { return try await reviewFile(path, lane) }
    if let conflictFile = support.provider.conflictFile,
      support.context.snapshot?.workingTree.changedFiles.contains(where: {
        $0.path == path.rawValue && ($0.conflict != nil || $0.status == .conflicted)
      }) == true {
      return try await conflictFile(support.context, path.rawValue).snapshot.diff
    }
    return try await support.provider.file(support.context, path, lane)
  }

  private func isOwnReviewPublication(previous: DiffDocument, current: DiffDocument) -> Bool {
    guard isMarkingAllReviewed, let path = reviewAcquiringPath,
      previous.documentID == current.documentID, previous.sourceKey == current.sourceKey,
      previous.generation == current.generation, previous.files.map(\.fileID) == current.files.map(\.fileID) else { return false }
    return zip(previous.files, current.files).allSatisfy { old, new in
      old == new || (old.displayPath == path && new.displayPath == path)
    }
  }

  private func isReviewHydration(previous: DiffDocument, current: DiffDocument) -> Bool {
    guard previous.sourceKey == current.sourceKey, previous.generation == current.generation,
      previous.files.map(\.fileID) == current.files.map(\.fileID) else { return false }
    return zip(previous.files, current.files).allSatisfy { old, new in
      if old == new { return true }
      guard old.loadState != nil, old.displayPath == new.displayPath,
        old.status == new.status, old.lane == new.lane else { return false }
      if new.loadState == nil, let reviewedFingerprint = reviewed[mode]?[new.displayPath] {
        return GitSidebarDiffState.reviewFingerprint(new) == reviewedFingerprint
      }
      return true
    }
  }

  func suspendReview() {
    reviewEpoch = UUID()
    reviewAcquiringPath = nil
    reviewTask?.cancel()
    reviewTask = nil
    isMarkingAllReviewed = false
  }

  func toggleAllExpanded() {
    if expanded.isEmpty {
      expanded = Set(displayedFiles.map(\.fileID))
      displayedFiles.forEach(requestFile)
      pendingScrollTarget = displayedFiles.first?.fileID
      activation += 1
    } else {
      pendingScrollTarget = displayedFiles.first?.fileID
      expanded.removeAll()
      clearRestorationFocus()
      activation += 1
    }
  }
}

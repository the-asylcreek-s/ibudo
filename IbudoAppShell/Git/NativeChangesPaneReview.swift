import Foundation
import IbudoCore

extension NativeChangesPaneState {
  /// The lanes a path shows; a loaded conflict view replaces them.
  func displayedLaneFiles(_ path: String) -> [DiffFile] {
    conflictPreview.files[path] ?? files(at: path)
  }

  var reviewedPaths: Set<String> {
    Set(orderedPaths.filter { path in
      guard let fingerprint = reviewed[path] else { return false }
      let displayed = displayedLaneFiles(path)
      return displayed.contains { $0.loadState != nil } || GitSidebarDiffState.reviewFingerprint(displayed) == fingerprint
    })
  }

  func canMarkReviewed(_ path: String) -> Bool {
    let laneFiles = displayedLaneFiles(path)
    return laneFiles.allSatisfy { $0.loadState == nil } && GitSidebarDiffState.reviewFingerprint(laneFiles) != nil
  }

  func toggleReviewed(_ path: String) {
    let laneFiles = displayedLaneFiles(path)
    if reviewed[path] != nil {
      reviewed[path] = nil
    } else if laneFiles.allSatisfy({ $0.loadState == nil }),
      let fingerprint = GitSidebarDiffState.reviewFingerprint(laneFiles) {
      reviewed[path] = fingerprint
    }
  }

  func toggleAllReviewed() {
    guard !isMarkingAllReviewed else { return }
    if !reviewedPaths.isEmpty {
      reviewed.removeAll()
      return
    }
    guard canRead, let support else { return }
    suspendReview()
    let epoch = reviewEpoch
    let identity = identity
    let paths = orderedPaths
    isMarkingAllReviewed = true
    reviewTask = Task { [weak self] in
      defer { if self?.reviewEpoch == epoch { self?.isMarkingAllReviewed = false; self?.reviewAcquiringPath = nil } }
      for path in paths {
        guard !Task.isCancelled, self?.reviewEpoch == epoch, self?.identity == identity,
          let relative = RepositoryRelativePath(rawValue: path) else { return }
        // Review reads are sequential and never accumulate another diff cache.
        self?.reviewAcquiringPath = path
        let laneFiles: [DiffFile]
        do { laneFiles = try await Self.reviewFiles(path: relative, support: support) }
        catch { continue }
        guard let self, !Task.isCancelled, self.reviewEpoch == epoch, self.identity == identity else { return }
        self.reviewed[path] = GitSidebarDiffState.reviewFingerprint(laneFiles)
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
    let paths = orderedPaths
    reviewed = reviewed.filter { paths.contains($0.key) }
    var pending: [String] = []
    for path in paths {
      guard let fingerprint = reviewed[path] else { continue }
      let laneFiles = files(at: path)
      if laneFiles.contains(where: { $0.loadState != nil }) {
        pending.append(path)
      } else if GitSidebarDiffState.reviewFingerprint(laneFiles) != fingerprint {
        reviewed[path] = nil
      }
    }
    guard canRead, !pending.isEmpty, let support else { return }
    let epoch = reviewEpoch
    let identity = identity
    reviewTask = Task { [weak self] in
      for path in pending {
        guard !Task.isCancelled, self?.reviewEpoch == epoch, self?.identity == identity,
          let relative = RepositoryRelativePath(rawValue: path) else { return }
        let loaded: [DiffFile]
        do { loaded = try await Self.reviewFiles(path: relative, support: support) }
        catch { continue }
        // No lanes means the status could not place the path; like a failed read, that proves nothing.
        guard !loaded.isEmpty else { continue }
        guard let self, !Task.isCancelled, self.reviewEpoch == epoch, self.identity == identity else { return }
        if self.reviewed[path] != GitSidebarDiffState.reviewFingerprint(loaded) {
          self.reviewed[path] = nil
        }
      }
    }
  }

  private static func reviewFiles(path: RepositoryRelativePath, support: NativeChangesPaneSupport) async throws -> [DiffFile] {
    if let reviewFile = support.reviewFile { return try await reviewFile(path) }
    if let conflictFile = support.provider.conflictFile,
      support.context.snapshot?.workingTree.changedFiles.contains(where: {
        $0.path == path.rawValue && ($0.conflict != nil || $0.status == .conflicted)
      }) == true {
      return [try await conflictFile(support.context, path.rawValue).snapshot.diff]
    }
    return try await GitSidebarDiffState.laneFiles(support.context, path: path, provider: support.provider)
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
      let laneFiles = current.files.filter { $0.displayPath == new.displayPath }
      if laneFiles.allSatisfy({ $0.loadState == nil }), let reviewedFingerprint = reviewed[new.displayPath] {
        return GitSidebarDiffState.reviewFingerprint(laneFiles.sorted {
          ($0.lane == .staged ? 0 : 1) < ($1.lane == .staged ? 0 : 1)
        }) == reviewedFingerprint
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
      expanded = Set(displayedPaths)
      displayedPaths.forEach { requestPath($0) }
      pendingScrollTarget = displayedPaths.first
      activation += 1
    } else {
      pendingScrollTarget = displayedPaths.first
      expanded.removeAll()
      clearRestorationFocus()
      activation += 1
    }
  }
}

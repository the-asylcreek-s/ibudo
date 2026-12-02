import IbudoCore
import SwiftUI

struct GitSidebarExpandableDiff: View {
  let file: DiffFile
  let width: CGFloat
  let comments: [ComposerSourceComment]
  let context: GitFocusedRepoContext
  let provider: GitSidebarDiffProvider
  var isActive = true
  var canStageHunks = false
  @State private var expansion: DiffContextExpansion?
  @State private var task: Task<Void, Never>?
  @State private var failure: String?
  @State private var selectionGroup = GitSidebarGutterSelection()
  @State private var commentFile: DiffFile?
  @State private var commentContextLines = 3
  let syntax: GitSidebarSyntaxState
  var nativeInteraction: GitDiffNativeInteraction?

  private var presentation: DiffContextExpansion { expansion ?? DiffContextExpansion(file: file) }

  var body: some View {
    let presentation = presentation
    let displayedFile = presentation.file
    let hunks = displayedFile.hunks ?? []
    let gaps = presentation.gaps
    VStack(spacing: 0) {
      ForEach(hunks.indices, id: \.self) { index in
        if let gap = gaps.first(where: { $0.afterHunk == index }) { controls(gap) }
        if file.lane == .staged { stagedTag }
        ForEach(DiffHunkSection.sections(displayed: hunks[index], originals: file.hunks ?? [])) { section in
          GitSidebarCommentedDiff(file: displayedFile, width: width, comments: comments,
            session: provider.commentSession(context, commentFile ?? displayedFile, max(commentContextLines, presentation.contextLines)),
            isActive: isActive, displayedHunks: [section.displayed], syntaxHighlights: syntax.highlights?.tokens(for: [section.displayed]) ?? [:],
            selectionGroup: selectionGroup, hunkAction: section.original.flatMap(hunkAction), prepareSelection: prepareSelection,
            nativeInteraction: nativeInteraction)
            .id(section.displayed.hunkID)
        }
      }
      if let gap = gaps.first(where: { $0.afterHunk == nil }) { controls(gap) }
      if let failure {
        Text(failure).font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .frame(maxWidth: .infinity, alignment: .leading).padding(10)
      }
    }
    .onChange(of: file) { reset() }
    .onChange(of: GitSidebarDiffPresentationIdentity(context)) { reset() }
    .onChange(of: context.sourcePaneContentID) { invalidateActionContext() }
    .onChange(of: context.contextGeneration) {
      if nativeInteraction == nil { invalidateActionContext() }
      else {
        // Native generations identify acquisitions, not a different file or repository.
        task?.cancel()
        task = nil
      }
    }
    .onDisappear { reset(); syntax.cancel() }
    .onChange(of: isActive) { _, active in
      if !active {
        task?.cancel()
        task = nil
        syntax.cancel()
        selectionGroup.clear()
      }
    }
    .task(id: isActive ? restorationSource : nil) {
      guard isActive else { return }
      await restoreCommentContext()
    }
    .task(id: isActive ? GitSidebarSyntaxRequest(file: file, revision: GitSidebarDiffRevision(context)) : nil) {
      guard isActive else { return }
      await syntax.load(file: file, context: context, provider: provider)
    }
  }

  // Staged hunks lead a partly staged file; the tag tells them apart from the unstaged ones below.
  private var stagedTag: some View {
    Text("staged")
      .font(AppChromeStyle.bodyFont(size: 10)).foregroundStyle(AppChromeStyle.secondaryText)
      .padding(.horizontal, 5).padding(.vertical, 1)
      .background(AppChromeStyle.selectedTabFill, in: RoundedRectangle(cornerRadius: 4))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, 12).padding(.vertical, 4)
      .accessibilityLabel("Staged hunk")
  }

  private var supportsHunkStaging: Bool {
    guard provider.applyHunk != nil,
      let row = context.snapshot?.workingTree.changedFiles.first(where: { $0.path == file.displayPath }) else { return false }
    return row.status != .untracked && row.canDiscardChanges && file.status != .typeChanged
  }

  private func hunkAction(_ hunk: DiffHunk) -> GitSidebarHunkAction? {
    guard supportsHunkStaging else { return nil }
    let title = file.lane == .staged ? "Unstage" : "Stage"
    return GitSidebarHunkAction(id: hunk.hunkID, title: "\(title) hunk",
      accessibilityLabel: "\(title) hunk at line \(file.lane == .staged ? hunk.oldRange.start : hunk.newRange.start)",
      isEnabled: canStageHunks) { displayedLine in
        guard let line = hunk.lines.first(where: {
          $0.kind == displayedLine.kind && $0.oldLineNumber == displayedLine.oldLineNumber
            && $0.newLineNumber == displayedLine.newLineNumber && $0.content == displayedLine.content
        }) else { return }
        failure = provider.applyHunk?(context, file, hunk, line)
      }
  }

  private func controls(_ gap: DiffContextExpansion.Gap) -> some View {
    HStack(spacing: 12) {
      if gap.beforeHunk != nil {
        Button { reveal(gap, direction: .below) } label: {
          Label("Show \(min(gap.count ?? 20, 20)) below", systemImage: "arrow.down")
        }.help("Reveal unchanged lines below the preceding change")
      }
      if gap.afterHunk != nil {
        Button { reveal(gap, direction: .above) } label: {
          Label("Show \(min(gap.count ?? 20, 20)) above", systemImage: "arrow.up")
        }.help("Reveal unchanged lines above the following change")
      }
      Spacer(minLength: 0)
      if let count = gap.count, count > 20, count <= 1_000 {
        Button("Show all \(count)") { reveal(gap, direction: .all) }
      }
    }
    .buttonStyle(GitPanelButtonStyle())
    .font(AppChromeStyle.bodyFont(size: 10))
    .foregroundStyle(IbudoTheme.accent)
    .padding(.leading, 8).padding(.trailing, 12).padding(.vertical, 8)
    .background(IbudoTheme.backgroundSurface)
    .padding(.leading, 70)
    .disabled(task != nil || provider.contextFile == nil)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(gap.count.map { "\($0) hidden unchanged lines" } ?? "Unchanged lines below")
  }

  private var restorationSource: GitSidebarCommentSource? {
    guard let session = provider.commentSession(context, file, 3) else { return nil }
    let count = comments.compactMap { comment -> Int? in
      guard let provenance = comment.diffProvenance, let source = provenance.changesContext,
        source.repositoryID == context.repositoryID, source.selectedFile == file.displayPath,
        source.capturedSource.acquisitionIdentity == session.source.context.capturedSource.acquisitionIdentity,
        comment.remoteTarget == session.source.remoteTarget else { return nil }
      return provenance.contextLines
    }.max() ?? 3
    return provider.commentSession(context, file, count)?.source
  }

  private func restoreCommentContext() async {
    guard let source = restorationSource, source.contextLines > 3,
      commentFile == nil || commentContextLines < source.contextLines else { return }
    do { _ = try await loadCommentContext(source.contextLines) }
    catch { /* Existing comments remain in the composer when their source cannot be revalidated. */ }
  }

  private func loadCommentContext(_ count: Int) async throws -> DiffFile {
    guard let load = provider.contextFile, let path = RepositoryRelativePath(rawValue: file.displayPath),
      count <= 10_000 else { throw DiffContextExpansion.Failure.limit }
    var diagnostic = GitSidebarDiagnostic(.commentContext, lane: file.lane, path: file.displayPath)
    diagnostic.count = count
    defer { provider.diagnose(context, diagnostic) }
    do {
      let fetched = try await load(context, path, file.lane ?? .unstaged, count)
      try Task.checkCancellation()
      try presentation.validate(fetched)
      commentFile = fetched
      commentContextLines = count
      diagnostic.outcome = .succeeded
      return fetched
    } catch {
      if !Task.isCancelled, !(error is CancellationError) { diagnostic.outcome = .failed }
      throw error
    }
  }

  private func prepareSelection(_ candidate: GitSidebarCommentSelection) async -> (GitSidebarCommentSession, GitSidebarCommentSelection)? {
    let visible = presentation
    let lines = visible.file.hunks?.flatMap(\.lines) ?? []
    guard let first = lines.first(where: { $0.lineID == candidate.anchor.start.lineID }),
      let last = lines.first(where: { $0.lineID == candidate.anchor.end.lineID }),
      let start = candidate.anchor.start.side == .old ? first.oldLineNumber : first.newLineNumber,
      let end = candidate.anchor.end.side == .old ? last.oldLineNumber : last.newLineNumber else { return nil }
    do {
      var source = commentFile.flatMap { (try? visible.validate($0)) != nil ? $0 : nil } ?? visible.file
      var count = max(commentContextLines, visible.contextLines)
      var anchor = try visible.remapSelection(candidate.anchor, to: source)
      var session = provider.commentSession(context, source, count)
      if session?.source.resolve(anchor) == nil {
        count = max(count, end - start + 3)
        source = try await loadCommentContext(count)
        anchor = try visible.remapSelection(candidate.anchor, to: source)
        session = provider.commentSession(context, source, count)
      }
      guard let session, session.source.resolve(anchor) != nil else { throw DiffContextExpansion.Failure.limit }
      return (session, GitSidebarCommentSelection(anchor: anchor, rect: candidate.rect, opensExisting: candidate.opensExisting))
    } catch {
      guard !Task.isCancelled, !(error is CancellationError) else { return nil }
      var diagnostic = GitSidebarDiagnostic(.commentContext, lane: file.lane, path: file.displayPath)
      diagnostic.outcome = .failed
      diagnostic.needsAttention = true
      diagnostic.reason = "git_sidebar_comment_range_unavailable"
      provider.diagnose(context, diagnostic)
      failure = "Could not load the complete comment range. Refresh the diff and try again."
      return nil
    }
  }

  private func reveal(_ gap: DiffContextExpansion.Gap, direction: DiffContextExpansion.Direction) {
    guard task == nil, let load = provider.contextFile,
      let path = RepositoryRelativePath(rawValue: file.displayPath) else { return }
    var next = presentation
    let count = next.requestedContext(for: gap, direction: direction)
    failure = nil
    task = Task { @MainActor in
      var diagnostic = GitSidebarDiagnostic(.contextExpansion, lane: file.lane, path: file.displayPath)
      diagnostic.count = count
      defer { provider.diagnose(context, diagnostic) }
      defer { if !Task.isCancelled { task = nil } }
      do {
        let fetched = try await load(context, path, file.lane ?? .unstaged, count)
        try Task.checkCancellation()
        try next.reveal(gap, direction: direction, from: fetched, contextLines: count)
        expansion = next
        diagnostic.outcome = .succeeded
      } catch {
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        diagnostic.outcome = .failed
        diagnostic.needsAttention = true
        switch error {
        case DiffContextExpansion.Failure.changed:
          diagnostic.reason = "git_sidebar_context_changed"
          failure = "This file changed. Refresh the diff before revealing more lines."
        case DiffContextExpansion.Failure.limit:
          diagnostic.outcome = .fallback
          diagnostic.needsAttention = false
          diagnostic.reason = "git_sidebar_context_limit"
          failure = "More context exceeds the sidebar preview limit. Open Preview from the file menu to read the file."
        default:
          failure = "Could not load more context. Try the expansion control again."
        }
      }
    }
  }

  private func invalidateActionContext() {
    task?.cancel()
    task = nil
    failure = nil
    commentFile = nil
    commentContextLines = 3
    selectionGroup.clear()
  }

  private func reset() {
    invalidateActionContext()
    expansion = nil
  }
}

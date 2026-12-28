import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelNativeDiffList: View {
  let model: GitPanelModel
  let preview: GitSidebarDiffState
  let captured: GitSidebarCapturedDiffState
  @Binding var showsFileTree: Bool
  let context: GitFocusedRepoContext?
  let provider: GitSidebarDiffProvider
  var sourceComments: [ComposerSourceComment] = []
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void
  @State private var pendingScrollPath: String?
  @State private var collapsingPinnedHeader = false
  @State private var revertSelection: GitSidebarRevertSelection?
  @State private var revertFailure: String?
  @State private var fileFilter = ""
  @State private var fitsFileTree = true
  @State private var viewer = UUID()

  /// Below this width the tree column truncates every filename, so it stays hidden.
  private static let fileTreeMinimumWidth: CGFloat = 480

  private struct LoadIdentity: Equatable {
    let revision: GitSidebarDiffRevision?
    /// A refresh keeps the revision's generation; the log is what tells an open diff to re-read.
    let contentVersion: Int?
    let isActive: Bool
  }

  private struct Expansion: Equatable {
    let preview: GitSidebarDiffState
    let paths: Set<String>
  }

  private var isActive: Bool { model.selectedTab == .diff }

  /// Nil until the repository's file list arrives; rows restored before that would match no file.
  private var listedContext: GitFocusedRepoContext? { context?.snapshot == nil ? nil : context }

  private var rows: [GitPanelChangeRow] {
    let paths = Set(context?.snapshot?.workingTree.changedFiles.filter(GitSidebarDiffState.includes).map(\.path) ?? [])
    return model.sections.flatMap(\.rows).filter { paths.contains($0.path) }.sorted { $0.path < $1.path }
  }

  // `showsCommitControls` is false only while Git is unavailable; the tree has nothing to list then.
  private var displaysFileTree: Bool { showsFileTree && fitsFileTree && model.showsCommitControls }

  private var displayedRows: [GitPanelChangeRow] { displayedRows(in: rows) }

  private func displayedRows(in rows: [GitPanelChangeRow]) -> [GitPanelChangeRow] {
    guard rows.count > GitSidebarDiffState.multiFileLimit else {
      // The tree's filter also narrows the diff list, but only while the tree (and its field) is visible.
      guard displaysFileTree, !fileFilter.isEmpty else { return rows }
      return rows.filter { $0.path.localizedCaseInsensitiveContains(fileFilter) }
    }
    return rows.first(where: { $0.path == model.selectedPath }).map { [$0] }
      ?? Array(rows.prefix(1))
  }

  var body: some View {
    if model.diffScope == .uncommitted {
      uncommittedBody
    } else {
      GitSidebarCapturedDiffList(model: model, state: captured, source: model.diffScope,
        scope: scope(uncommittedCount: rows.count), showsFileTree: $showsFileTree, fitsFileTree: fitsFileTree,
        context: context, baseProvider: provider, sourceComments: sourceComments, isActive: isActive)
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.fileTreeMinimumWidth } action: { fitsFileTree = $0 }
    }
  }

  @ViewBuilder
  private var uncommittedBody: some View {
    // `rows` filters and sorts every change; derive it once per body pass, not per use.
    let rows = self.rows
    let displayedRows = self.displayedRows(in: rows)
    VStack(spacing: 0) {
      if model.showsCommitControls { toolbar(rows: rows, displayedRows: displayedRows) }
      if rows.count > GitSidebarDiffState.multiFileLimit { largeDiffToolbar(rows: rows) }
      GitDiffRailSplit(isRailPresented: displaysFileTree) {
        // Measure text at the allocated pane width, not the split's speculative minimum width.
        GeometryReader { geometry in
          diffList(width: geometry.size.width, rows: rows, displayedRows: displayedRows)
        }
      } rail: {
        GitSidebarFileNavigator(rows: rows,
          selectedPath: rows.count > GitSidebarDiffState.multiFileLimit ? displayedRows.first?.path : model.selectedPath,
          statistics: preview.availableStatistics, reviewedPaths: preview.reviewedPaths, isEnabled: context != nil && !model.isRetargeting,
          select: selectFile, filterBinding: $fileFilter)
      }
      .onGeometryChange(for: Bool.self) { $0.size.width >= Self.fileTreeMinimumWidth } action: { fitsFileTree = $0 }
    }
    .task(id: LoadIdentity(revision: isActive ? listedContext.map(GitSidebarDiffRevision.init) : nil,
      contentVersion: isActive ? context?.contentChanges?.version : nil, isActive: isActive)) {
      guard isActive else { return }
      await preview.reload(context: listedContext, provider: provider,
        selectedPath: rows.count > GitSidebarDiffState.multiFileLimit ? displayedRows.first?.path : nil,
        restoredExpansion: model.expandedNodeIDs, viewer: viewer)
      guard !Task.isCancelled else { return }
      await preview.prepare(paths: displayedRows.map(\.path), provider: provider)
    }
    .onChange(of: Expansion(preview: preview, paths: preview.expanded)) { old, new in
      // Another repository's set is not a change to this one's. Without a file list (resolving,
      // refresh failed) `reload` clears `expanded`; keep the stored set.
      guard old.preview == new.preview, listedContext != nil else { return }
      updateInteraction(.setExpandedNodeIDs(new.paths))
    }
    .onChange(of: displayedRows.map(\.path)) { selectDisplayedFile() }
    .onChange(of: isActive) { _, active in
      guard !active else { return }
      preview.suspend()
      dismissTransientState()
    }
    .onChange(of: preview) { previous, _ in previous.leave(viewer) }
    .onDisappear {
      preview.leave(viewer)
      dismissTransientState()
    }
    .confirmationDialog(revertSelection?.title ?? "Revert changes?", isPresented: Binding(
      get: { revertSelection != nil }, set: { if !$0 { revertSelection = nil } }),
      titleVisibility: .visible, presenting: revertSelection) { selection in
      Button("Revert", role: .destructive) { performRevert(selection) }
      Button("Cancel", role: .cancel) { revertSelection = nil }
    } message: { selection in
      Text(selection.message)
    }
    .alert("Could not revert changes", isPresented: Binding(
      get: { revertFailure != nil }, set: { if !$0 { revertFailure = nil } })) {
      Button("OK") { revertFailure = nil }
    } message: { Text(revertFailure ?? "") }
  }

  private func dismissTransientState() {
    pendingScrollPath = nil
    revertSelection = nil
    revertFailure = nil
  }

  private func requestRevert(path: String) {
    guard let context, provider.revert != nil else { return }
    guard let selection = GitSidebarRevertSelection.make(context: context, path: path) else {
      revertFailure = GitSidebarRevertSelection.refusal
      return
    }
    revertSelection = selection
  }

  /// Revert All is an action, so its confirmation is the same prompt the palette shows.
  private func requestRevertAll() {
    guard let context, provider.revert != nil else { return }
    guard GitSidebarRevertSelection.make(context: context) != nil else {
      revertFailure = GitSidebarRevertSelection.refusal
      return
    }
    _ = dispatch(ActionRequest(id: "git.revert_all"))
  }

  private func performRevert(_ selection: GitSidebarRevertSelection) {
    revertSelection = nil
    revertFailure = provider.revert?(selection.context, selection.files)
  }

  private func selectFile(_ path: String) {
    updateInteraction(.selectPath(path))
    pendingScrollPath = path
    if rows.count > GitSidebarDiffState.multiFileLimit {
      preview.select(path, provider: provider)
    } else if !preview.expanded.contains(path) {
      preview.toggle(path, fileCount: rows.count, provider: provider)
    }
  }

  private func selectDisplayedFile() {
    guard isActive, rows.count > GitSidebarDiffState.multiFileLimit, let path = displayedRows.first?.path else { return }
    preview.select(path, provider: provider)
  }

  /// Stage all while anything is unstaged or untracked; otherwise everything is staged and the button unstages.
  private var stagesAll: Bool { context?.snapshot?.workingTree.hasUnstagedChanges ?? true }

  private var hasUnstagedChanges: Bool { context?.snapshot?.workingTree.hasUnstagedChanges == true }

  private var canStageOrUnstageAll: Bool {
    if !stagesAll { return model.isUnstageAllEnabled }
    guard let context, !model.isRetargeting, !model.hasPendingFileOperations, !model.isBulkOperationPending,
      context.snapshot?.workingTree.hasUnstagedChanges == true else { return false }
    return context.snapshot?.workingTree.hasConflicts == false || preview.allConflictsResolved(in: context)
  }

  private func toolbar(rows: [GitPanelChangeRow], displayedRows: [GitPanelChangeRow]) -> some View {
    GitSidebarDiffToolbar(scope: scope(uncommittedCount: rows.count),
      showsFileTree: displaysFileTree, canShowFileTree: fitsFileTree, hasExpandedFiles: !preview.expanded.isEmpty,
      isEnabled: model.hasRepositorySnapshot && !model.isRetargeting,
      canRefresh: model.request(for: "git.refresh") != nil, hasFiles: !rows.isEmpty,
      refresh: {
        if let request = model.request(for: "git.refresh") { _ = dispatch(request) }
      },
      toggleExpansion: {
        pendingScrollPath = displayedRows.first?.path
        collapsingPinnedHeader = true
        preview.toggleAll(paths: displayedRows.map(\.path), provider: provider)
      },
      toggleFileTree: { showsFileTree.toggle() },
      canRevert: hasUnstagedChanges && provider.revert != nil && model.isStageAllEnabled,
      revertAll: requestRevertAll,
      canToggleViewed: !preview.isMarkingAllReviewed && !rows.isEmpty,
      hasViewedFiles: !preview.reviewedPaths.isEmpty,
      toggleViewed: { preview.toggleAllReviewed(provider: provider) },
      stagesAll: stagesAll, canStageOrUnstageAll: canStageOrUnstageAll,
      stageOrUnstageAll: {
        if canStageOrUnstageAll {
          _ = dispatch(ActionRequest(id: stagesAll ? "git.stage_all" : "git.unstage_all"))
        }
      })
  }

  /// The Changes tab's scope menu; the choice is per-tab transient state in the focused repo runtime.
  private func scope(uncommittedCount: Int) -> GitDiffScopeMenu {
    let history = model.diffScopeHistory
    var menu = GitDiffScopeMenu(selection: model.diffScope, uncommittedCount: { uncommittedCount },
      commits: { history.commits() }) { source in updateInteraction(.selectDiffScope(source)) }
    let loaded = captured.key?.source == model.diffScope ? captured.document : nil
    if loaded != nil {
      let count = captured.paths.count
      menu.capturedFileCount = { count }
    }
    if case .branch(let refs) = model.diffScope {
      let branches = context?.snapshot?.branches ?? []
      menu.branch = GitBranchScopeControl(
        refs: refs, resolution: loaded == nil ? nil : captured.branchResolution,
        stats: loaded.map { GitBranchScopeControl.totalStats(of: $0.files) },
        refList: { GitBranchScopeRefList(entries: branches) },
        select: { refs in updateInteraction(.selectDiffScope(.branch(refs))) },
        compareDirectly: { [captured] in captured.compareDirectly() })
      menu.branch?.isDirect = captured.comparesDirectly
    }
    return menu
  }

  private func largeDiffToolbar(rows: [GitPanelChangeRow]) -> some View {
    GitSidebarLargeDiffToolbar(files: rows, selectedPath: model.selectedPath,
      isEnabled: model.hasRepositorySnapshot && !model.isRetargeting, select: selectFile)
  }

  private func diffList(
    width: CGFloat, rows: [GitPanelChangeRow], displayedRows: [GitPanelChangeRow]
  ) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          if model.statusTitle != "Repository ready" {
            GitPanelStatus(title: model.statusTitle, detail: model.statusDetail)
              .padding(10)
          }
          if let failure = model.inlineFailure {
            GitPanelInlineFailureView(failure: failure).padding(10)
          }
          if let notification = model.branchInlineNotification {
            GitPanelInlineFailureView(failure: notification).padding(10)
          }
          if let message = model.workingTreeRefreshMessage {
            GitPanelSectionRefreshMessage(message: message).padding(10)
          }
          if let clean = model.cleanStateTitle {
            Text(clean).font(AppChromeStyle.bodyFont(size: 11)).padding(24).transition(
              ChromeMotion.fade)
          } else if rows.isEmpty, model.hasRepositorySnapshot, !model.isWorkingTreeTruncated {
            Text("No uncommitted changes")
              .font(AppChromeStyle.bodyFont(size: 11)).padding(24).transition(ChromeMotion.fade)
          } else if displayedRows.isEmpty, !rows.isEmpty {
            Text("No matching files").font(AppChromeStyle.bodyFont(size: 11)).padding(24)
              .transition(ChromeMotion.fade)
          }
          if preview.showsStatisticsFailure {
            Text("Change counts unavailable. Expand a file to retry its diff.")
              .font(AppChromeStyle.bodyFont(size: 10)).padding(10)
          }
          ForEach(displayedRows, id: \.path) { row in
            GitSidebarFileSection { isPinned in
              fileHeader(for: row, isPinned: isPinned)
            } content: {
              diffContent(for: row, width: width)
                .transition(ChromeMotion.fade)
            }
            .id(row.path)
          }
        }
      }
      .onChange(of: pendingScrollPath) { _, path in
        guard let path, preview.expanded.contains(path),
          preview.files[path] != nil || preview.failures[path] != nil else { return }
        proxy.scrollTo(path, anchor: .top)
        pendingScrollPath = nil
      }
      .coordinateSpace(name: "git-sidebar-scroll")
      .onChange(of: preview.expanded) {
        guard let path = pendingScrollPath, !preview.expanded.contains(path) else { return }
        if collapsingPinnedHeader { proxy.scrollTo(path, anchor: .top) }
        pendingScrollPath = nil
      }
      .onChange(of: pendingScrollIsReady) { _, ready in
        guard ready, let path = pendingScrollPath else { return }
        proxy.scrollTo(path, anchor: .top)
        pendingScrollPath = nil
      }
    }
  }

  /// True once the pending path's diff (or failure) has loaded; flips only for that one path.
  private var pendingScrollIsReady: Bool {
    guard let path = pendingScrollPath, preview.expanded.contains(path) else { return false }
    return preview.files[path] != nil || preview.failures[path] != nil
  }

  private func checkboxAction(for row: GitPanelChangeRow) -> (() -> Void)? {
    guard let request = model.request(for: row,
      actionID: row.checkboxState == .checked ? "git.unstage_file" : "git.stage_file") else { return nil }
    return { _ = dispatch(request) }
  }

  private func fileHeader(for row: GitPanelChangeRow, isPinned: Bool) -> some View {
    GitSidebarFileHeader(row: row, stats: preview.availableStatistics[row.path],
      isExpanded: preview.expanded.contains(row.path),
      isReviewed: preview.reviewedPaths.contains(row.path),
      canMarkReviewed: preview.canMarkReviewed(row.path),
      isReviewBusy: preview.isMarkingAllReviewed,
      toggleReviewed: { preview.toggleReviewed(row.path) },
      showsRevert: changedFile(row.path)?.hasUnstagedChanges == true,
      canRevert: provider.revert != nil && model.isStageAllEnabled
        && changedFile(row.path)?.canDiscardChanges == true,
      revert: { requestRevert(path: row.path) },
      isEnabled: model.hasRepositorySnapshot && !model.isRetargeting,
      checkboxAction: checkboxAction(for: row),
      conflict: preview.conflicts[row.path], isConflictBusy: preview.conflictBusy.contains(row.path),
      performConflict: { preview.performConflict($0, path: row.path, provider: provider) },
      expand: {
        updateInteraction(.selectPath(row.path))
        let collapsing = preview.expanded.contains(row.path)
        collapsingPinnedHeader = collapsing && isPinned
        pendingScrollPath = collapsing || rows.count > GitSidebarDiffState.multiFileLimit ? row.path : nil
        preview.toggle(row.path, fileCount: rows.count, provider: provider)
      },
      context: context, provider: provider)
  }

  @ViewBuilder
  private func diffContent(for row: GitPanelChangeRow, width: CGFloat) -> some View {
    if preview.expanded.contains(row.path) {
      if let conflict = preview.conflicts[row.path] {
        GitSidebarConflictDiff(presentation: conflict, width: width,
          pendingRegionIDs: preview.conflictQueue.regionIDs(for: row.path),
          isFileActionPending: preview.conflictQueue.hasFileAction(for: row.path),
          failure: preview.conflictActionFailures[row.path],
          perform: { preview.performConflict($0, path: row.path, provider: provider) })
      } else if let laneFiles = preview.files[row.path] {
        ForEach(laneFiles, id: \.fileID) { file in
          laneContent(file, row: row, width: width)
        }
      } else if let failure = preview.failures[row.path] {
        diffMessage(failure)
      } else {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Loading diff…").font(AppChromeStyle.bodyFont(size: 11))
          Spacer()
        }.padding(12)
      }
    }
  }

  private func changedFile(_ path: String) -> GitChangedFile? {
    context?.snapshot?.workingTree.changedFiles.first { $0.path == path }
  }

  @ViewBuilder
  private func laneContent(_ file: DiffFile, row: GitPanelChangeRow, width: CGFloat) -> some View {
    if file.isBinaryImage, let images = provider.images, let context {
      GitSidebarImagePreview(file: file, context: context, source: images, width: width, isActive: isActive)
    } else if file.hasBinaryContent {
      // The Changes pane can't show non-image binaries either, so there is no full diff to open.
      diffMessage(GitSidebarDiffFallback.binaryMessage)
    } else if case .boundedRawPatch(let content, _, _, _) = file.fallback {
      Text(content).font(Font(IbudoTheme.codeFont(offset: -2))).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
    } else if let fallback = file.fallback {
      diffMessage(GitSidebarDiffFallback.message(fallback))
      // Only the sidebar's size limit hides content the Changes pane can still show.
      if fallback == .metadataOnly(reason: "sidebar_preview_limit") {
        Button("Open full diff") {
          if let request = model.request(for: row, actionID: "git.open_diff_pane") { _ = dispatch(request) }
        }.buttonStyle(GitPanelButtonStyle()).font(AppChromeStyle.bodyFont(size: 11)).padding(.bottom, 12)
      }
    } else if let hunks = file.hunks, !hunks.isEmpty {
      if let context {
        GitSidebarExpandableDiff(file: file, width: width, comments: sourceComments,
          context: context, provider: provider, isActive: isActive,
          canStageHunks: !model.isRetargeting && !model.isBulkOperationPending
            && (file.lane == .staged ? row.canUnstage : row.canStage),
          syntax: preview.syntaxState(for: row.path, lane: file.lane))
      } else {
        GitSidebarDiffText(hunks: hunks).frame(width: width)
      }
    } else {
      diffMessage("This file has metadata changes without text changes.")
    }
  }

  private func diffMessage(_ text: String) -> some View {
    Text(text).font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .frame(maxWidth: .infinity, alignment: .leading).padding(12)
  }

}

import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelNativeChangesList: View {
  let model: GitPanelModel
  let preview: GitSidebarDiffState
  @Binding var mode: DiffLaneIdentity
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

  private struct LoadIdentity: Equatable {
    let revision: GitSidebarDiffRevision?
    let mode: DiffLaneIdentity
    let isActive: Bool
  }

  private var isActive: Bool { model.selectedTab == .changes }

  private var rows: [GitPanelChangeRow] {
    let paths = Set(context?.snapshot?.workingTree.changedFiles.filter {
      GitSidebarDiffState.includes($0, mode: mode)
    }.map(\.path) ?? [])
    return model.sections.flatMap(\.rows).filter { paths.contains($0.path) }.sorted { $0.path < $1.path }
  }

  private var displayedRows: [GitPanelChangeRow] {
    guard rows.count > GitSidebarDiffState.multiFileLimit else { return rows }
    return rows.first(where: { $0.path == model.selectedPath }).map { [$0] }
      ?? Array(rows.prefix(1))
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      if rows.count > GitSidebarDiffState.multiFileLimit { largeDiffToolbar }
      HSplitView {
        // Measure text at the allocated pane width, not HSplitView's speculative minimum width.
        GeometryReader { geometry in
          diffList(width: geometry.size.width)
        }.frame(minWidth: 120, maxWidth: .infinity)
        if showsFileTree {
          GitSidebarFileNavigator(rows: rows,
            selectedPath: rows.count > GitSidebarDiffState.multiFileLimit ? displayedRows.first?.path : model.selectedPath,
            statistics: preview.statistics, reviewedPaths: preview.reviewedPaths, isEnabled: context != nil && !model.isRetargeting,
            select: selectFile)
            .frame(minWidth: 120, idealWidth: 220, maxWidth: 500)
        }
      }
    }
    .task(id: LoadIdentity(revision: isActive ? context.map(GitSidebarDiffRevision.init) : nil,
      mode: mode, isActive: isActive)) {
      guard isActive else { return }
      await preview.reload(context: context, provider: provider,
        selectedPath: rows.count > GitSidebarDiffState.multiFileLimit ? displayedRows.first?.path : nil, mode: mode)
      guard !Task.isCancelled else { return }
      await preview.prepare(paths: displayedRows.map(\.path), provider: provider)
    }
    .onChange(of: displayedRows.map(\.path)) { selectDisplayedFile() }
    .onChange(of: isActive) { _, active in
      if !active { suspend() }
    }
    .onDisappear { suspend() }
    .confirmationDialog(revertSelection?.title ?? "Revert changes?", isPresented: Binding(
      get: { revertSelection != nil }, set: { if !$0 { revertSelection = nil } }),
      titleVisibility: .visible, presenting: revertSelection) { selection in
      Button(selection.isAll ? "Revert All" : "Revert", role: .destructive) { performRevert(selection) }
      Button("Cancel", role: .cancel) { revertSelection = nil }
    } message: { selection in
      Text(selection.message)
    }
    .alert("Could not revert changes", isPresented: Binding(
      get: { revertFailure != nil }, set: { if !$0 { revertFailure = nil } })) {
      Button("OK") { revertFailure = nil }
    } message: { Text(revertFailure ?? "") }
  }

  private func suspend() {
    preview.suspend()
    pendingScrollPath = nil
    revertSelection = nil
    revertFailure = nil
  }

  private func requestRevert(path: String? = nil) {
    guard mode == .unstaged, let context, provider.revert != nil else { return }
    let files = context.snapshot?.workingTree.changedFiles.filter {
      $0.status != .ignored && $0.bucket != .ignored && $0.hasUnstagedChanges && (path == nil || $0.path == path)
    } ?? []
    guard !files.isEmpty, files.allSatisfy(\.canDiscardChanges) else {
      revertFailure = "Resolve conflicts before reverting. Folders and nested repositories cannot be reverted here."
      return
    }
    revertSelection = GitSidebarRevertSelection(context: context, files: files, isAll: path == nil)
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
    guard isActive, preview.mode == mode, rows.count > GitSidebarDiffState.multiFileLimit, let path = displayedRows.first?.path else { return }
    preview.select(path, provider: provider)
  }

  private func count(for mode: DiffLaneIdentity) -> Int {
    context?.snapshot?.workingTree.changedFiles.filter { GitSidebarDiffState.includes($0, mode: mode) }.count ?? 0
  }

  private var toolbar: some View {
    GitSidebarDiffToolbar(mode: $mode,
      unstagedCount: count(for: .unstaged), stagedCount: count(for: .staged),
      showsFileTree: showsFileTree, hasExpandedFiles: !preview.expanded.isEmpty,
      isEnabled: context != nil && !model.isRetargeting,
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
      showsRevert: mode == .unstaged,
      canRevert: mode == .unstaged && provider.revert != nil && model.isStageAllEnabled,
      revertAll: { requestRevert() },
      canToggleViewed: !preview.isMarkingAllReviewed && !rows.isEmpty,
      hasViewedFiles: !preview.reviewedPaths.isEmpty,
      toggleViewed: { preview.toggleAllReviewed(provider: provider) },
      canStageOrUnstageAll: model.request(for: mode == .staged ? "git.unstage_all" : "git.stage_all") != nil,
      stageOrUnstageAll: {
        if let request = model.request(for: mode == .staged ? "git.unstage_all" : "git.stage_all") {
          _ = dispatch(request)
        }
      })
  }

  private var largeDiffToolbar: some View {
    let files = rows
    let index = files.firstIndex(where: { $0.path == model.selectedPath }) ?? 0
    return HStack(spacing: 8) {
      Image(systemName: "info.circle").foregroundStyle(IbudoTheme.accent)
      Text("Diff too large, showing files one at a time")
        .font(AppChromeStyle.bodyFont(size: 11))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Text("\(index + 1) of \(files.count)")
        .font(AppChromeStyle.bodyFont(size: 11))
        .monospacedDigit().fixedSize()
        .accessibilityLabel("File \(index + 1) of \(files.count)")
      Button {
        guard index > 0 else { return }
        selectFile(files[index - 1].path)
      } label: {
        Image(systemName: "chevron.left").frame(width: 26, height: 26)
          .contentShape(Rectangle())
      }
      .disabled(index == 0)
      .help("Previous file").accessibilityLabel("Previous file")
      Button {
        guard index + 1 < files.count else { return }
        selectFile(files[index + 1].path)
      } label: {
        Image(systemName: "chevron.right").frame(width: 26, height: 26)
          .contentShape(Rectangle())
      }
      .disabled(index + 1 >= files.count)
      .help("Next file").accessibilityLabel("Next file")
    }
    .buttonStyle(.plain)
    .foregroundStyle(AppChromeStyle.secondaryText)
    .padding(.horizontal, 10).padding(.vertical, 6)
    .background(AppChromeStyle.selectedTabFill)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
    .disabled(context == nil || model.isRetargeting)
  }

  private func diffList(width: CGFloat) -> some View {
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
            Text(clean).font(AppChromeStyle.bodyFont(size: 11)).padding(24)
          } else if rows.isEmpty, context != nil {
            Text(mode == .staged ? "No staged changes" : "No unstaged changes")
              .font(AppChromeStyle.bodyFont(size: 11)).padding(24)
          }
          if preview.statisticsFailed {
            Text("Change counts unavailable. Expand a file to retry its diff.")
              .font(AppChromeStyle.bodyFont(size: 10)).padding(10)
          }
          ForEach(displayedRows, id: \.path) { row in
            GitSidebarFileSection { isPinned in
              fileHeader(for: row, isPinned: isPinned)
            } content: {
              diffContent(for: row, width: width)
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

      .onChange(of: preview.files.keys.sorted() + preview.failures.keys.sorted()) {
        guard let path = pendingScrollPath, preview.expanded.contains(path),
          preview.files[path] != nil || preview.failures[path] != nil
        else { return }
        proxy.scrollTo(path, anchor: .top)
        pendingScrollPath = nil
      }
    }
  }

  private func fileHeader(for row: GitPanelChangeRow, isPinned: Bool) -> some View {
    GitSidebarFileHeader(row: row, stats: preview.statistics[row.path],
      isExpanded: preview.expanded.contains(row.path),
      isReviewed: preview.reviewedPaths.contains(row.path),
      canMarkReviewed: preview.canMarkReviewed(row.path),
      isReviewBusy: preview.isMarkingAllReviewed,
      toggleReviewed: { preview.toggleReviewed(row.path) },
      showsRevert: mode == .unstaged,
      canRevert: mode == .unstaged && provider.revert != nil && model.isStageAllEnabled
        && context?.snapshot?.workingTree.changedFiles.first(where: { $0.path == row.path })?.canDiscardChanges == true,
      revert: { requestRevert(path: row.path) },
      isEnabled: context != nil && !model.isRetargeting,
      checkboxRequest: model.request(for: row,
        actionID: row.checkboxState == .checked ? "git.unstage_file" : "git.stage_file"),
      dispatch: dispatch,
      conflict: preview.conflicts[row.path],
      isConflictBusy: preview.conflictBusy.contains(row.path),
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
      } else if let file = preview.files[row.path] {
        if let fallback = file.fallback {
          diffMessage(fallbackMessage(fallback))
          Button("Open full diff") {
            if let request = model.request(for: row, actionID: "git.open_changes") { _ = dispatch(request) }
          }.buttonStyle(.plain).padding(.bottom, 12)
        } else if let hunks = file.hunks, !hunks.isEmpty {
          if let context {
            GitSidebarExpandableDiff(file: file, width: width, comments: sourceComments,
              context: context, provider: provider, isActive: isActive,
              canStageHunks: mode == .staged ? model.isUnstageAllEnabled : model.isStageAllEnabled,
              syntax: preview.syntaxState(for: row.path))
          } else {
            GitSidebarDiffText(hunks: hunks).frame(width: width)
          }
        } else {
          diffMessage("This file has metadata changes without text changes.")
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

  private func diffMessage(_ text: String) -> some View {
    Text(text).font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .frame(maxWidth: .infinity, alignment: .leading).padding(12)
  }

  private func fallbackMessage(_ fallback: DiffFallback) -> String {
    let reason: String
    switch fallback {
    case .metadataOnly(let value), .unavailable(let value): reason = value
    case .boundedRawPatch: return "This diff needs the full viewer."
    }
    switch reason {
    case "no_changes":
      return "No changes in this mode. Refresh to update the file list."
    case "sidebar_preview_limit":
      return "This file exceeds the concept preview limit."
    case "binary": return "Binary file. A text diff is unavailable."
    case "conflict": return "Resolve this file’s merge conflict before staging it."
    default: return "A text preview is unavailable for this file."
    }
  }
}

// The multi-file limit bounds the sections. Eager layout keeps wrapped text heights exact
// when the sidebar resizes; the header moves only within its own file's bounds.
private struct GitSidebarFileSection<Header: View, Content: View>: View {
  @ViewBuilder let header: (Bool) -> Header
  @ViewBuilder let content: () -> Content
  @State private var headerOffset: CGFloat = 0

  var body: some View {
    VStack(spacing: 0) {
      header(headerOffset > 0)
        .offset(y: headerOffset)
        .zIndex(1)
      content()
    }
    .onGeometryChange(for: CGFloat.self) { geometry in
      let frame = geometry.frame(in: .named("git-sidebar-scroll"))
      return min(max(0, -frame.minY), max(0, frame.height - 34))
    } action: { headerOffset = $0 }
  }
}

private struct GitSidebarFileHeader: View {
  let row: GitPanelChangeRow
  let stats: DiffStats?
  let isExpanded: Bool
  let isReviewed: Bool
  let canMarkReviewed: Bool
  let isReviewBusy: Bool
  let toggleReviewed: () -> Void
  let showsRevert: Bool
  let canRevert: Bool
  let revert: () -> Void
  let isEnabled: Bool
  let checkboxRequest: ActionRequest?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let conflict: GitSidebarConflictPresentation?
  let isConflictBusy: Bool
  let performConflict: (GitSidebarConflictAction) -> Void
  let expand: () -> Void
  let context: GitFocusedRepoContext?
  let provider: GitSidebarDiffProvider
  @State private var actionFailure: String?

  var body: some View {
    HStack(spacing: 5) {
      if row.status == .conflicted {
        GitPanelCheckbox(title: row.path, state: .unchecked, request: nil, dispatch: dispatch,
          action: conflict?.canStage == true ? { performConflict(.stage) } : nil)
          .disabled(!isEnabled || isConflictBusy)
          .help(conflict?.canStage == true ? "Stage resolved file" : "Resolve all conflict markers before staging")
      } else if row.checkboxState != .unavailable {
        GitPanelCheckbox(title: row.path, state: row.checkboxState,
          request: checkboxRequest, dispatch: dispatch)
      }
      Button(action: expand) {
        HStack(spacing: 6) {
          Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9)).frame(width: 10)
          GitSidebarStatusBadge(row: row)
          Text(row.title).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 2)
          if let stats {
            Text("+\(stats.additions)").foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 14)))
            Text("−\(stats.deletions)").foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).disabled(!isEnabled)
      .accessibilityLabel("\(isExpanded ? "Collapse" : "Expand") diff for \(row.title)")
      .help(row.title)
      Button(action: toggleReviewed) {
        Image(systemName: isReviewed ? "eye.fill" : "eye.slash")
          .foregroundStyle(isReviewed ? IbudoTheme.accent : AppChromeStyle.secondaryText)
          .frame(width: 22, height: 22).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!isEnabled || isReviewBusy || (!isReviewed && !canMarkReviewed))
      .help(isReviewed ? "Mark as unviewed" : canMarkReviewed ? "Mark as viewed" : "Open a complete text diff to mark it as viewed")
      .accessibilityLabel("Mark \(row.path) as \(isReviewed ? "unviewed" : "viewed")")
      if showsRevert {
        Button(action: revert) {
          Image(systemName: "arrow.uturn.backward")
            .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!isEnabled || !canRevert)
        .help("Revert changes…")
        .accessibilityLabel("Revert changes in \(row.path)")
      }
      Menu {
        fileActions
      } label: {
        Image(systemName: "ellipsis").rotationEffect(.degrees(90))
          .frame(width: 22, height: 22)
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden)
      .fixedSize()
      .help("File actions for \(row.path)")
      .accessibilityLabel("File actions for \(row.path)")
      .disabled(!isEnabled)
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .foregroundStyle(AppChromeStyle.primaryText)
    .padding(.horizontal, 8)
    .frame(height: 34)
    .background(IbudoTheme.backgroundSurface)
    .background(.regularMaterial)
    .contextMenu { fileActions }
    .alert("File action unavailable", isPresented: Binding(
      get: { actionFailure != nil }, set: { if !$0 { actionFailure = nil } })) {
      Button("OK") { actionFailure = nil }
    } message: { Text(actionFailure ?? "") }
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  @ViewBuilder private var fileActions: some View {
    if row.status == .conflicted {
      Button("Undo conflict choice") { performConflict(.undo) }
        .disabled(!isEnabled || isConflictBusy || conflict?.canUndo != true || conflict?.isBlocked == true)
      Divider()
    }
    if let context {
      ForEach(GitSidebarFileAction.allCases, id: \.self) { action in
        if context.repositoryID.endpoint == .local || !action.requiresLocalFile {
          Button(action.title) { actionFailure = provider.performFileAction(context, row.path, action) }
            .disabled(!isEnabled)
        }
        if action == .copyRelativePath && context.repositoryID.endpoint == .local { Divider() }
      }
    }
  }

}


private struct GitSidebarDiffToolbar: View {
  @Binding var mode: DiffLaneIdentity
  let unstagedCount: Int
  let stagedCount: Int
  let showsFileTree: Bool
  let hasExpandedFiles: Bool
  let isEnabled: Bool
  let canRefresh: Bool
  let hasFiles: Bool
  let refresh: () -> Void
  let toggleExpansion: () -> Void
  let toggleFileTree: () -> Void
  let showsRevert: Bool
  let canRevert: Bool
  let revertAll: () -> Void
  let canToggleViewed: Bool
  let hasViewedFiles: Bool
  let toggleViewed: () -> Void
  let canStageOrUnstageAll: Bool
  let stageOrUnstageAll: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Menu {
        Picker("Changes", selection: $mode) {
          Text("Unstaged (\(unstagedCount))").tag(DiffLaneIdentity.unstaged)
          Text("Staged (\(stagedCount))").tag(DiffLaneIdentity.staged)
        }
        .pickerStyle(.inline)
        .labelsHidden()
      } label: {
        Text(mode == .staged ? "Staged (\(stagedCount))" : "Unstaged (\(unstagedCount))")
          .font(AppChromeStyle.bodyFont(size: 11))
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .padding(.horizontal, 10).frame(height: 28)
      .background(AppChromeStyle.selectedTabFill,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
      .accessibilityLabel("Diff mode")
      .disabled(!isEnabled)
      Spacer(minLength: 0)
      HStack(spacing: 2) {
        icon("Refresh diffs", symbol: "arrow.clockwise", enabled: canRefresh, action: refresh)
        icon(mode == .staged ? "Unstage all" : "Stage all",
          symbol: mode == .staged ? "minus.square" : "plus.square",
          enabled: canStageOrUnstageAll, action: stageOrUnstageAll)
        if showsRevert {
          icon("Revert all changes…", symbol: "arrow.uturn.backward", enabled: canRevert, action: revertAll)
        }
        icon(hasExpandedFiles ? "Collapse all diffs" : "Expand all diffs",
          symbol: hasExpandedFiles ? "arrow.down.and.line.horizontal.and.arrow.up" : "arrow.up.and.line.horizontal.and.arrow.down",
          enabled: hasFiles, action: toggleExpansion)
        icon(hasViewedFiles ? "Mark all as unviewed" : "Mark all as viewed",
          symbol: hasViewedFiles ? "eye.slash" : "eye",
          enabled: canToggleViewed, action: toggleViewed)
        icon(showsFileTree ? "Hide file tree" : "Show file tree", symbol: "sidebar.right",
          active: showsFileTree, action: toggleFileTree)
      }
      .padding(3)
      .background(AppChromeStyle.selectedTabFill,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  private func icon(_ title: String, symbol: String, active: Bool = false,
    enabled: Bool = true, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12))
        .foregroundStyle(active ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .frame(width: 26, height: 26)
        .background(active ? IbudoTheme.accent.opacity(0.12) : Color.clear,
          in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(title).accessibilityLabel(title)
    .disabled(!isEnabled || !enabled)
  }
}

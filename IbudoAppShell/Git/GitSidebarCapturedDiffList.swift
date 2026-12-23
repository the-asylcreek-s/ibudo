import IbudoCore
import SwiftUI

/// The sidebar's Changes tab for a read-only scope. It reuses the Uncommitted list's toolbar,
/// file sections, headers, diff view and file tree; only the data source differs.
struct GitSidebarCapturedDiffList: View {
  let model: GitPanelModel
  let state: GitSidebarCapturedDiffState
  let source: CapturedDiffSource
  let scope: GitDiffScopeMenu
  @Binding var showsFileTree: Bool
  let fitsFileTree: Bool
  let context: GitFocusedRepoContext?
  let baseProvider: GitSidebarDiffProvider
  let sourceComments: [ComposerSourceComment]
  let isActive: Bool
  @State private var fileFilter = ""
  @State private var selectedPath: String?
  @State private var scrollTarget: String?

  private var provider: GitSidebarDiffProvider { baseProvider.readOnly(
    source: source, direct: state.comparesDirectly, document: state.document,
    includesWorkingTree: state.branchResolution?.includesWorkingTree == true) }

  /// Status refreshes move only `updatedAt`; keying on it would cancel any read longer than the refresh interval.
  struct LoadIdentity: Equatable {
    let repositoryID: GitRepositoryID?
    let source: CapturedDiffSource
    let sourcePaneContentID: PaneContentID?
    let contextGeneration: Int?
    let isActive: Bool
    let reloadToken: Int

    init(context: GitFocusedRepoContext?, source: CapturedDiffSource, isActive: Bool, reloadToken: Int) {
      repositoryID = context?.repositoryID
      self.source = source
      sourcePaneContentID = isActive ? context?.sourcePaneContentID : nil
      contextGeneration = isActive ? context?.contextGeneration : nil
      self.isActive = isActive
      self.reloadToken = reloadToken
    }
  }

  /// A listed file's read; it restarts with the scope's load, so a read cancelled by a same-repository
  /// context change (a retarget or another pane) runs again rather than leaving the file loading.
  struct FileLoadIdentity: Equatable {
    let fileID: String
    let load: LoadIdentity
  }

  // `showsCommitControls` is false only while Git is unavailable; the tree has nothing to list then.
  private var displaysFileTree: Bool { showsFileTree && fitsFileTree && model.showsCommitControls }

  var body: some View {
    let rows = state.paths.compactMap { state.files(at: $0).first.map(GitPanelChangeRow.readOnly) }
    let showsOneFile = rows.count > GitSidebarDiffState.multiFileLimit
    let displayedRows = displayedRows(in: rows, showsOneFile: showsOneFile)
    let isEnabled = model.hasRepositorySnapshot && !model.isRetargeting
    let provider = provider
    VStack(spacing: 0) {
      GitSidebarDiffToolbar(scope: scope,
        showsFileTree: displaysFileTree, canShowFileTree: fitsFileTree,
        hasExpandedFiles: !state.expanded.isEmpty,
        isEnabled: isEnabled,
        canRefresh: state.document != nil || state.failure != nil, hasFiles: !rows.isEmpty,
        refresh: state.reload,
        toggleExpansion: { state.toggleAll(paths: displayedRows.map(\.path)) }, toggleFileTree: { showsFileTree.toggle() },
        canRevert: false, revertAll: {},
        canToggleViewed: !rows.isEmpty, hasViewedFiles: !state.reviewedPaths.isEmpty,
        toggleViewed: state.toggleAllReviewed,
        canStageOrUnstageAll: false, stageOrUnstageAll: {})
      if showsOneFile {
        GitSidebarLargeDiffToolbar(files: rows, selectedPath: displayedRows.first?.path, isEnabled: isEnabled,
          select: select)
      }
      GitDiffRailSplit(isRailPresented: displaysFileTree) {
        GeometryReader { geometry in
          list(rows: rows, displayedRows: displayedRows, width: geometry.size.width, provider: provider,
            isEnabled: isEnabled)
        }
      } rail: {
        GitSidebarFileNavigator(rows: rows, selectedPath: showsOneFile ? displayedRows.first?.path : selectedPath,
          statistics: statistics, reviewedPaths: state.reviewedPaths, isEnabled: isEnabled,
          select: select, filterBinding: $fileFilter)
      }
    }
    .task(id: LoadIdentity(context: context, source: source, isActive: isActive, reloadToken: state.reloadToken)) {
      guard isActive else { return }
      await state.load(context: context, source: source, provider: baseProvider)
    }
    .onChange(of: source) { selectedPath = nil }
    // The shown file opens expanded, as in the Uncommitted list and the Diff pane.
    .onChange(of: showsOneFile ? displayedRows.first?.path : nil, initial: true) { _, path in
      if let path { state.expandOnly(path) }
    }
    .onDisappear {
      state.reset()
      selectedPath = nil
    }
  }

  /// Above `multiFileLimit` only the selected file is shown; otherwise the tree's filter narrows the list,
  /// but only while the tree (and its field) is visible.
  private func displayedRows(in rows: [GitPanelChangeRow], showsOneFile: Bool) -> [GitPanelChangeRow] {
    if showsOneFile {
      return rows.first(where: { $0.path == selectedPath }).map { [$0] } ?? Array(rows.prefix(1))
    }
    return displaysFileTree && !fileFilter.isEmpty
      ? rows.filter { $0.path.localizedCaseInsensitiveContains(fileFilter) } : rows
  }

  private func select(_ path: String) {
    selectedPath = path
    if state.paths.count > GitSidebarDiffState.multiFileLimit {
      state.expandOnly(path)
    } else if !state.expanded.contains(path) {
      state.toggle(path)
    }
    scrollTarget = path
  }

  private var statistics: [String: DiffStats] {
    Dictionary(uniqueKeysWithValues: state.paths.map { path in
      (path, state.files(at: path).map(\.stats).reduce(DiffStats(additions: 0, deletions: 0)) {
        DiffStats(additions: $0.additions + $1.additions, deletions: $0.deletions + $1.deletions)
      })
    })
  }

  private func list(rows: [GitPanelChangeRow], displayedRows: [GitPanelChangeRow], width: CGFloat,
    provider: GitSidebarDiffProvider, isEnabled: Bool) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          if let failure = state.failure {
            // Commit scope has no Refresh, so the failure carries its own retry.
            HStack {
              message(failure)
              Button { state.reload() } label: {
                Text("Retry").font(AppChromeStyle.bodyFont(size: 11))
              }
              .modifier(GitPanelActionCursor()).disabled(!isEnabled).padding(.trailing, 12)
              .accessibilityIdentifier("diff.captured.retry")
            }
          } else if state.document == nil {
            HStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text(source.isBranch ? "Loading branch diff…" : "Loading commit…")
                .font(AppChromeStyle.bodyFont(size: 11))
              Spacer()
            }.padding(12)
          } else if rows.isEmpty, let resolution = state.branchResolution, resolution.outcome != .compared {
            GitBranchScopeEmptyState(resolution: resolution, compareDirectly: state.compareDirectly)
          } else if rows.isEmpty {
            Text("No changes").font(AppChromeStyle.bodyFont(size: 11)).padding(24)
          } else if displayedRows.isEmpty {
            Text("No matching files").font(AppChromeStyle.bodyFont(size: 11)).padding(24)
          }
          let statistics = statistics
          ForEach(displayedRows, id: \.path) { row in
            GitSidebarFileSection { _ in
              GitSidebarFileHeader(row: row, stats: statistics[row.path],
                isExpanded: state.expanded.contains(row.path),
                isReviewed: state.reviewedPaths.contains(row.path),
                canMarkReviewed: state.canMarkReviewed(row.path), isReviewBusy: false,
                toggleReviewed: { state.toggleReviewed(row.path) },
                showsRevert: false, canRevert: false, revert: {},
                isEnabled: isEnabled, checkboxAction: nil,
                expand: { state.toggle(row.path) }, context: context, provider: provider)
            } content: {
              if state.expanded.contains(row.path) {
                ForEach(state.files(at: row.path), id: \.fileID) { file in
                  content(file, width: width, provider: provider)
                }
              }
            }
            .id(row.path)
          }
        }
      }
      .coordinateSpace(name: "git-sidebar-scroll")
      .onChange(of: scrollTarget) { _, path in
        guard let path else { return }
        proxy.scrollTo(path, anchor: .top)
        scrollTarget = nil
      }
    }
  }

  @ViewBuilder
  private func content(_ file: DiffFile, width: CGFloat, provider: GitSidebarDiffProvider) -> some View {
    if file.loadState != nil {
      // A diff over the read bound lists files; each is read once it is shown.
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("Loading diff…").font(AppChromeStyle.bodyFont(size: 11))
        Spacer()
      }.padding(12)
        .task(id: FileLoadIdentity(fileID: file.fileID, load: LoadIdentity(
          context: context, source: source, isActive: isActive, reloadToken: state.reloadToken))) {
          guard isActive else { return }
          await state.loadFile(file, context: context, provider: provider)
        }
    } else if file.isBinaryImage, let images = provider.images, let context {
      GitSidebarImagePreview(file: file, context: context, source: images, width: width, isActive: isActive)
    } else if file.hasBinaryContent {
      message(GitSidebarDiffFallback.binaryMessage)
    } else if case .boundedRawPatch(let content, _, _, _) = file.fallback {
      Text(content).font(Font(IbudoTheme.codeFont(offset: -2))).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
    } else if let fallback = file.fallback {
      message(GitSidebarDiffFallback.message(fallback))
    } else if let hunks = file.hunks, !hunks.isEmpty {
      if let context {
        GitSidebarExpandableDiff(file: file, width: width, comments: sourceComments,
          context: context, provider: provider, isActive: isActive, syntax: state.syntaxState(for: file.displayPath))
      } else {
        GitSidebarDiffText(hunks: hunks).frame(width: width)
      }
    } else {
      message("This file has metadata changes without text changes.")
    }
  }

  private func message(_ text: String) -> some View {
    Text(text).font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .frame(maxWidth: .infinity, alignment: .leading).padding(12)
  }
}

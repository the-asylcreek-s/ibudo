import IbudoCore
import SwiftUI

struct NativeDiffPaneView: View {
  @ObservedObject var state: NativeDiffPaneState
  private struct RevertConfirmation {
    let selection: GitSidebarRevertSelection
    let perform: () -> String?
    var title: String { selection.title }
    var message: String { selection.message }
  }
  @State private var revertSelection: RevertConfirmation?
  @State private var actionFailure: String?

  var body: some View {
    VStack(spacing: 0) {
      if let document = state.document {
        toolbar(document)
        if state.orderedPaths.count > GitSidebarDiffState.multiFileLimit {
          GitSidebarLargeDiffToolbar(files: state.rows, selectedPath: state.displayedPaths.first,
            isEnabled: state.isVisible, select: state.selectPath,
            previous: { actionFailure = state.perform("git.diff_pane.previous_file") },
            next: { actionFailure = state.perform("git.diff_pane.next_file") })
        }
        HSplitView {
          GeometryReader { geometry in contents(document, width: geometry.size.width) }
            .frame(minWidth: 120, maxWidth: .infinity)
          // A failed read with nothing to list shows only the failure, not an empty rail.
          if state.railVisible, document.fileRail != nil,
            !(state.rows.isEmpty && document.diffPane?.failure != nil) {
            GitSidebarFileNavigator(rows: state.rows,
              selectedPath: state.orderedPaths.count > GitSidebarDiffState.multiFileLimit ? state.displayedPaths.first : document.fileRail?.selectedPath?.rawValue,
              statistics: state.statistics, reviewedPaths: state.reviewedPaths, isEnabled: state.isVisible,
              select: state.selectPath,
              filterBinding: Binding(get: { state.filterText }, set: state.changeFilter))
              .frame(minWidth: 120, idealWidth: 220, maxWidth: 500)
          }
        }
      } else {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task(id: state.conflictLoadKey) { await state.prepareConflicts() }
    .onChange(of: state.isVisible) { _, visible in
      if !visible { revertSelection = nil; actionFailure = nil }
    }
    .onDisappear { revertSelection = nil; actionFailure = nil }
    .font(AppChromeStyle.bodyFont(size: 11))
    .foregroundStyle(AppChromeStyle.primaryText)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("diff.native.content")
    .confirmationDialog(revertSelection?.title ?? "Revert changes?", isPresented: Binding(
      get: { revertSelection != nil }, set: { if !$0 { revertSelection = nil } }),
      titleVisibility: .visible, presenting: revertSelection) { selection in
      Button("Revert", role: .destructive) {
        revertSelection = nil
        actionFailure = selection.perform()
      }
      Button("Cancel", role: .cancel) { revertSelection = nil }
    } message: { Text($0.message) }
    .alert("Could not update the diff", isPresented: Binding(
      get: { actionFailure != nil }, set: { if !$0 { actionFailure = nil } })) {
      Button("OK") { actionFailure = nil }
    } message: { Text(actionFailure ?? "") }
  }

  private func toolbar(_ document: DiffDocument) -> some View {
    GitSidebarDiffToolbar(scope: state.scope,
      showsFileTree: state.railVisible, hasExpandedFiles: !state.expanded.isEmpty,
      isEnabled: state.isVisible, canRefresh: document.diffPane?.capabilities.canRefresh == true,
      hasFiles: !document.files.isEmpty,
      refresh: { actionFailure = state.perform("git.diff_pane.refresh") },
      toggleExpansion: state.toggleAllExpanded,
      toggleFileTree: { actionFailure = state.perform("git.diff_pane.toggle_file_rail") },
      canRevert: canRevert && hasUnstagedChanges,
      revertAll: requestRevertAll,
      canToggleViewed: !state.isMarkingAllReviewed && !document.files.isEmpty && state.support != nil,
      hasViewedFiles: !state.reviewedPaths.isEmpty, toggleViewed: state.toggleAllReviewed,
      stagesAll: state.stagesAll, canStageOrUnstageAll: state.canStageOrUnstageAll,
      stageOrUnstageAll: {
        actionFailure = state.perform(state.stagesAll ? "git.diff_pane.stage_all" : "git.diff_pane.unstage_all")
      },
      connectionLabel: state.connectionMetadata?.label ?? state.presentationSupport?.connectionLabel,
      connectionTooltip: state.connectionMetadata?.tooltip ?? state.presentationSupport?.connectionTooltip)
  }

  private var supportsWorkingTree: Bool { state.capabilities.mutatesWorkingTree }
  private var hasUnstagedChanges: Bool { state.support?.context.snapshot?.workingTree.hasUnstagedChanges == true }
  private func changedFile(_ path: String) -> GitChangedFile? {
    state.support?.context.snapshot?.workingTree.changedFiles.first { $0.path == path }
  }
  private var canRevert: Bool { state.canRevertFiles }

  /// Revert All is an action, so its confirmation is the same prompt the palette shows.
  private func requestRevertAll() {
    guard canRevert, let support = state.support else { return }
    guard GitSidebarRevertSelection.make(context: support.context) != nil else {
      actionFailure = GitSidebarRevertSelection.refusal
      return
    }
    actionFailure = state.perform("git.diff_pane.revert_all")
  }

  private func requestRevert(path: String) {
    guard canRevert, let support = state.support else { return }
    guard let selection = GitSidebarRevertSelection.make(context: support.context, path: path) else {
      actionFailure = GitSidebarRevertSelection.refusal
      return
    }
    let capturedRevert = support.provider.revert
    revertSelection = RevertConfirmation(
      selection: selection,
      perform: { capturedRevert?(support.context, selection.files) })
  }

  private func contents(_ document: DiffDocument, width: CGFloat) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          status(document)
          if state.hasMissingStatistics {
            HStack {
              Text("Change counts unavailable.")
              Button(action: state.retryStatistics) {
                Text("Retry").font(AppChromeStyle.bodyFont(size: 10))
              }.modifier(GitPanelActionCursor()).disabled(!state.canRead)
            }.font(AppChromeStyle.bodyFont(size: 10)).padding(10)
          }
          ForEach(state.displayedPaths, id: \.self) { path in
            GitSidebarFileSection { pinned in
              if let row = state.rows.first(where: { $0.path == path }) {
                header(path, row: row, isPinned: pinned)
              }
            } content: {
              if state.expanded.contains(path) {
                ForEach(state.files(at: path), id: \.fileID) { file in
                  NativeDiffFileView(state: state, file: file, width: width)
                }
              }
            }.id(path)
          }
        }
      }
      .coordinateSpace(name: "git-sidebar-scroll")
      .onChange(of: state.activation) { reveal(using: proxy) }
      .onChange(of: state.revealReadyTarget) { reveal(using: proxy) }
      .onAppear { reveal(using: proxy) }
      .accessibilityIdentifier("diff.document")
    }
  }

  private func reveal(using proxy: ScrollViewProxy) {
    guard let target = state.revealReadyTarget else { return }
    proxy.scrollTo(target, anchor: .top)
    state.pendingScrollTarget = nil
  }

  private func header(_ path: String, row: GitPanelChangeRow, isPinned: Bool) -> some View {
    GitSidebarFileHeader(row: row, stats: state.statistics[path],
      isExpanded: state.expanded.contains(path), isReviewed: state.reviewedPaths.contains(path),
      canMarkReviewed: state.canMarkReviewed(path), isReviewBusy: state.isMarkingAllReviewed,
      toggleReviewed: { state.toggleReviewed(path) },
      showsRevert: supportsWorkingTree && changedFile(path)?.hasUnstagedChanges == true,
      canRevert: canRevert && changedFile(path)?.canDiscardChanges == true,
      revert: { requestRevert(path: path) }, isEnabled: state.isVisible,
      checkboxAction: state.checkboxAction(for: row),
      conflict: state.conflictPreview.conflicts[row.path],
      isConflictBusy: state.conflictPreview.conflictBusy.contains(row.path) || state.support?.canMutate != true,
      performConflict: { state.performConflict($0, path: row.path) }, expand: {
        let collapsing = state.expanded.contains(path)
        state.toggle(path)
        if collapsing && isPinned { state.pendingScrollTarget = path; state.activation += 1 }
      }, context: state.support?.context, provider: state.support?.provider ?? .unavailable)
  }

  @ViewBuilder
  private func status(_ document: DiffDocument) -> some View {
    if let projection = document.diffPane {
      if let failure = projection.failure {
        HStack {
          Text(failure.message).textSelection(.enabled)
          Spacer()
          if projection.capabilities.canRetry {
            Button { state.send(.retryDiffPane) } label: {
              Text("Retry").font(AppChromeStyle.bodyFont(size: 12))
            }.modifier(GitPanelActionCursor()).accessibilityIdentifier("diff.retry")
          }
        }.padding(12)
      } else if projection.phase == .clean, let branch = state.scope.branch,
        let resolution = branch.resolution, resolution.outcome != .compared
      {
        GitBranchScopeEmptyState(resolution: resolution, compareDirectly: branch.compareDirectly)
      } else if ![.ready, .refreshing, .pending].contains(projection.phase) {
        HStack(spacing: 8) {
          if projection.phase == .loading { ProgressView().controlSize(.small) }
          Text(statusTitle(projection.phase))
          Spacer()
        }.padding(12)
      }
    }
  }

  private func statusTitle(_ phase: DiffPaneProjectionPhase) -> String {
    switch phase {
    case .loading: "Loading diff…"
    case .clean: state.emptyStateTitle
    case .unavailable: "Diff is unavailable"
    case .failure: "Could not load the diff"
    case .degraded: "The diff could not be displayed"
    case .ready, .refreshing, .pending: ""
    }
  }

}

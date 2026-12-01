import IbudoCore
import SwiftUI

struct NativeChangesPaneView: View {
  @ObservedObject var state: NativeChangesPaneState
  private struct RevertConfirmation {
    let selection: GitSidebarRevertSelection
    let perform: () -> String?
    var title: String { selection.title }
    var message: String { selection.message }
    var isAll: Bool { selection.isAll }
  }
  @State private var revertSelection: RevertConfirmation?
  @State private var actionFailure: String?

  var body: some View {
    VStack(spacing: 0) {
      if let document = state.document {
        toolbar(document)
        if document.files.count > GitSidebarDiffState.multiFileLimit {
          GitSidebarLargeDiffToolbar(files: state.rows, selectedPath: state.displayedFiles.first?.displayPath,
            isEnabled: state.isVisible, select: state.selectPath)
        }
        HSplitView {
          GeometryReader { geometry in contents(document, width: geometry.size.width) }
            .frame(minWidth: 120, maxWidth: .infinity)
          if state.railVisible, document.fileRail != nil {
            GitSidebarFileNavigator(rows: state.rows,
              selectedPath: document.files.count > GitSidebarDiffState.multiFileLimit ? state.displayedFiles.first?.displayPath : document.fileRail?.selectedPath?.rawValue,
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
    .accessibilityIdentifier("changes.native.content")
    .confirmationDialog(revertSelection?.title ?? "Revert changes?", isPresented: Binding(
      get: { revertSelection != nil }, set: { if !$0 { revertSelection = nil } }),
      titleVisibility: .visible, presenting: revertSelection) { selection in
      Button(selection.isAll ? "Revert All" : "Revert", role: .destructive) {
        revertSelection = nil
        actionFailure = selection.perform()
      }
      Button("Cancel", role: .cancel) { revertSelection = nil }
    } message: { Text($0.message) }
    .alert("Could not update changes", isPresented: Binding(
      get: { actionFailure != nil }, set: { if !$0 { actionFailure = nil } })) {
      Button("OK") { actionFailure = nil }
    } message: { Text(actionFailure ?? "") }
  }

  private func toolbar(_ document: DiffDocument) -> some View {
    GitSidebarDiffToolbar(mode: Binding(get: { state.mode }, set: { state.selectMode($0 == .staged ? .staged : .workingTree) }),
      unstagedCount: state.count(for: .unstaged), stagedCount: state.count(for: .staged),
      showsFileTree: state.railVisible, hasExpandedFiles: !state.expanded.isEmpty,
      isEnabled: state.isVisible, canRefresh: document.changesPane?.capabilities.canRefresh == true,
      hasFiles: !document.files.isEmpty, refresh: { state.send(.refreshChangesPane) },
      toggleExpansion: state.toggleAllExpanded, toggleFileTree: state.toggleRail,
      showsRevert: supportsWorkingTree && state.mode == .unstaged,
      canRevert: canRevert && state.canStageOrUnstageAll, revertAll: { requestRevert() },
      canToggleViewed: !state.isMarkingAllReviewed && !document.files.isEmpty && state.support != nil,
      hasViewedFiles: !state.reviewedPaths.isEmpty, toggleViewed: state.toggleAllReviewed,
      canStageOrUnstageAll: state.canStageOrUnstageAll,
      stageOrUnstageAll: { actionFailure = state.support?.stageOrUnstageAll(state.mode) },
      canSelectMode: supportsWorkingTree,
      sourceLabel: supportsWorkingTree ? nil : state.presentationSupport?.sourceLabel ?? "Changes",
      connectionLabel: state.connectionMetadata?.label ?? state.presentationSupport?.connectionLabel,
      connectionTooltip: state.connectionMetadata?.tooltip ?? state.presentationSupport?.connectionTooltip)
  }

  private var supportsWorkingTree: Bool { state.document?.changesPane?.capabilities.availableSourceModes.count ?? 0 > 1 }
  private var canRevert: Bool { state.canRevertFiles }

  private func requestRevert(path: String? = nil) {
    guard canRevert, path != nil || state.canStageOrUnstageAll, let support = state.support else { return }
    let files = support.context.snapshot?.workingTree.changedFiles.filter {
      $0.status != .ignored && $0.bucket != .ignored && $0.hasUnstagedChanges && (path == nil || $0.path == path)
    } ?? []
    guard !files.isEmpty, files.allSatisfy(\.canDiscardChanges) else {
      actionFailure = "Resolve conflicts before reverting. Folders and nested repositories cannot be reverted here."
      return
    }
    let capturedRevert = support.provider.revert
    revertSelection = RevertConfirmation(
      selection: GitSidebarRevertSelection(context: support.context, files: files, isAll: path == nil),
      perform: { capturedRevert?(support.context, files) })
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
          ForEach(state.displayedFiles, id: \.fileID) { file in
            GitSidebarFileSection { pinned in
              if let row = state.rows.first(where: { $0.path == file.displayPath }) {
                header(file, row: row, isPinned: pinned)
              }
            } content: {
              if state.expanded.contains(file.fileID) {
                NativeChangesFileView(state: state, file: file, width: width)
              }
            }.id(file.fileID)
          }
        }
      }
      .coordinateSpace(name: "git-sidebar-scroll")
      .onChange(of: state.activation) { reveal(using: proxy) }
      .onChange(of: state.revealReadyTarget) { reveal(using: proxy) }
      .onAppear { reveal(using: proxy) }
      .accessibilityIdentifier("changes.diff")
    }
  }

  private func reveal(using proxy: ScrollViewProxy) {
    guard let target = state.revealReadyTarget else { return }
    proxy.scrollTo(target, anchor: .top)
    state.pendingScrollTarget = nil
  }

  private func header(_ file: DiffFile, row: GitPanelChangeRow, isPinned: Bool) -> some View {
    GitSidebarFileHeader(row: row, stats: state.statistics[file.displayPath],
      isExpanded: state.expanded.contains(file.fileID), isReviewed: state.reviewedPaths.contains(file.displayPath),
      canMarkReviewed: state.canMarkReviewed(file), isReviewBusy: state.isMarkingAllReviewed,
      toggleReviewed: { state.toggleReviewed(file) }, showsRevert: supportsWorkingTree && state.mode == .unstaged,
      canRevert: canRevert && state.support?.context.snapshot?.workingTree.changedFiles.first { $0.path == file.displayPath }?.canDiscardChanges == true,
      revert: { requestRevert(path: file.displayPath) }, isEnabled: state.isVisible,
      checkboxAction: state.checkboxAction(for: row),
      conflict: state.conflictPreview.conflicts[row.path],
      isConflictBusy: state.conflictPreview.conflictBusy.contains(row.path) || state.support?.canMutate != true,
      performConflict: { state.performConflict($0, path: row.path) }, expand: {
        let collapsing = state.expanded.contains(file.fileID)
        state.toggle(file)
        if collapsing && isPinned { state.pendingScrollTarget = file.fileID; state.activation += 1 }
      }, context: state.support?.context, provider: state.support?.provider ?? .unavailable)
  }

  @ViewBuilder
  private func status(_ document: DiffDocument) -> some View {
    if let projection = document.changesPane {
      if let failure = projection.failure {
        HStack {
          Text(failure.message).textSelection(.enabled)
          Spacer()
          if projection.capabilities.canRetry {
            Button { state.send(.retryChangesPane) } label: {
              Text("Retry").font(AppChromeStyle.bodyFont(size: 12))
            }.modifier(GitPanelActionCursor()).accessibilityIdentifier("changes.retry")
          }
        }.padding(12)
      } else if ![.ready, .refreshing, .pending].contains(projection.phase) {
        HStack(spacing: 8) {
          if projection.phase == .loading { ProgressView().controlSize(.small) }
          Text(statusTitle(projection.phase))
          Spacer()
        }.padding(12)
      }
    }
  }

  private func statusTitle(_ phase: ChangesPaneProjectionPhase) -> String {
    switch phase {
    case .loading: "Loading changes…"
    case .clean: state.emptyStateTitle
    case .unavailable: "Changes are unavailable"
    case .failure: "Could not load changes"
    case .degraded: "Changes could not be displayed"
    case .ready, .refreshing, .pending: ""
    }
  }

}

import IbudoCore
import SwiftUI

struct NativeDiffFileView: View {
  @ObservedObject var state: NativeDiffPaneState
  let file: DiffFile
  let width: CGFloat
  @State private var syntax = GitSidebarSyntaxState()

  var body: some View {
    VStack(spacing: 0) {
      if state.isConflict(file), state.presentationSupport?.provider.conflictFile != nil || state.conflictPreview.conflicts[file.displayPath] != nil {
        conflictContent
      } else if file.loadState != nil {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Loading diff…").font(AppChromeStyle.bodyFont(size: 11))
          Spacer()
        }
        .padding(12)
        .transition(.opacity)
      } else if let support = state.presentationSupport, file.fallback == nil, file.hunks?.isEmpty == false {
        GitSidebarExpandableDiff(file: file, width: width, comments: support.sourceComments,
          context: support.context, provider: support.provider, isActive: state.isVisible,
          canStageHunks: state.canStageHunks(in: file), syntax: syntax,
          nativeInteraction: GitDiffNativeInteraction(hints: state.hints, revision: state.activation,
            selectionChanged: state.selected, editorWindowChanged: state.commentEditorChanged, authorityID: state.identity?.requestID))
        .transition(.opacity)
      } else if let hunks = file.hunks, !hunks.isEmpty {
        ForEach(hunks, id: \.hunkID) { hunk in
          GitSidebarDiffText(hunks: [hunk], fileID: file.fileID,
            restoredSelection: NativeDiffSelection.clipped(state.hints.selection, to: hunk, in: file),
            restoreRevision: state.activation,
            scrollRestoredSelection: hunk.lines.contains { $0.lineID == (state.hints.selection?.start.lineID ?? state.hints.focusedTarget?.lineID) },
            restoredLineID: state.hints.focusedTarget?.fileID == file.fileID ? state.hints.focusedTarget?.lineID : nil,
            onSelection: { state.selected(file, selection: $0) })
            .frame(width: max(1, width)).id(hunk.hunkID)
        }
      } else if file.isBinaryImage, let support = state.presentationSupport, support.provider.imageData != nil {
        GitSidebarImagePreview(file: file, lane: file.lane ?? .unstaged, context: support.context, provider: support.provider,
          width: width, maxHeight: 720, maxPixelSize: 2_048)
      } else if file.hasBinaryContent {
        Text(GitSidebarDiffFallback.binaryMessage)
          .font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(AppChromeStyle.secondaryText)
          .frame(maxWidth: .infinity, alignment: .leading).padding(12)
      } else if let fallback = file.fallback {
        fallbackView(fallback)
      } else {
        Text("This file has metadata changes without text changes.")
          .font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(AppChromeStyle.secondaryText)
          .frame(maxWidth: .infinity, alignment: .leading).padding(12)
      }
    }
    .chromeAnimation(value: file.loadState != nil)
    .disabled(!state.isVisible)
    .task(id: LoadRequest(fileID: file.fileID, generation: state.document?.generation, loadState: file.loadState, visible: state.isVisible)) {
      state.requestPath(file.displayPath)
    }
    .onDisappear { syntax.cancel() }
  }

  @ViewBuilder
  private var conflictContent: some View {
    if let presentation = state.conflictPreview.conflicts[file.displayPath] {
      GitSidebarConflictDiff(presentation: presentation, width: width,
        pendingRegionIDs: state.conflictPreview.conflictQueue.regionIDs(for: file.displayPath),
        isFileActionPending: state.conflictPreview.conflictQueue.hasFileAction(for: file.displayPath),
        failure: state.conflictPreview.conflictActionFailures[file.displayPath],
        perform: { state.performConflict($0, path: file.displayPath) })
        .disabled(!state.isVisible || (state.conflictPreview.conflictBusy.isEmpty && state.support?.canMutate != true))
    } else if let failure = state.conflictPreview.failures[file.displayPath] {
      HStack {
        Text(failure).foregroundStyle(AppChromeStyle.secondaryText)
        Button { state.retryConflict(file.displayPath) } label: {
          Text("Retry").font(AppChromeStyle.bodyFont(size: 11))
        }.modifier(GitPanelActionCursor()).disabled(!state.canRead)
      }.font(AppChromeStyle.bodyFont(size: 11)).padding(12)
    } else {
      ProgressView().controlSize(.small).padding(12)
    }
  }

  @ViewBuilder
  private func fallbackView(_ fallback: DiffFallback) -> some View {
    switch fallback {
    case .unavailable(reason: "git_diff_file_acquisition_failed"):
      HStack {
        Text("Diff unavailable.").foregroundStyle(AppChromeStyle.secondaryText)
        Button { state.requestPath(file.displayPath, retry: true) } label: {
          Text("Retry").font(AppChromeStyle.bodyFont(size: 11))
        }.modifier(GitPanelActionCursor()).disabled(!state.canRead)
        Spacer()
      }.font(AppChromeStyle.bodyFont(size: 11)).padding(12)
    case .metadataOnly, .unavailable:
      Text(GitSidebarDiffFallback.message(fallback)).font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(AppChromeStyle.secondaryText)
        .textSelection(.enabled).padding(12).frame(maxWidth: .infinity, alignment: .leading)
    case .boundedRawPatch(let content, let available, let total, let truncated):
      VStack(alignment: .leading, spacing: 8) {
        if truncated { Text("Showing \(available) of \(total) bytes").foregroundStyle(IbudoTheme.secondaryText) }
        Text(content).font(Font(IbudoTheme.codeFont(offset: -2))).textSelection(.enabled)
      }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private struct LoadRequest: Equatable {
    let fileID: String
    let generation: Int?
    let loadState: DiffFileLoadState?
    let visible: Bool
  }
}

enum NativeDiffSelection {
  static func clipped(_ selection: DiffSelectionAnchor?, to hunk: DiffHunk, in file: DiffFile) -> DiffSelectionAnchor? {
    guard let selection, selection.start.fileID == file.fileID, selection.end.fileID == file.fileID else { return nil }
    let lines = file.hunks?.flatMap(\.lines) ?? []
    guard let start = lines.firstIndex(where: { $0.lineID == selection.start.lineID }),
      let end = lines.firstIndex(where: { $0.lineID == selection.end.lineID }), start <= end else { return nil }
    let ids = Set(hunk.lines.map(\.lineID))
    let selected = lines[start...end].filter { ids.contains($0.lineID) && $0.kind != .noNewline }
    guard let first = selected.first, let last = selected.last else { return nil }
    return DiffSelectionAnchor(
      start: first.lineID == selection.start.lineID ? selection.start : DiffLineAnchor(
        fileID: file.fileID, lineID: first.lineID, side: first.kind == .deletion ? .old : .new, offset: 0),
      end: last.lineID == selection.end.lineID ? selection.end : DiffLineAnchor(
        fileID: file.fileID, lineID: last.lineID, side: last.kind == .deletion ? .old : .new, offset: last.content.utf16.count))
  }

}

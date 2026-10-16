import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelNativeChangesList: View {
  let model: GitPanelModel
  let context: GitFocusedRepoContext?
  let provider: GitSidebarDiffProvider
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void
  @State private var preview = GitSidebarDiffState()
  @State private var pendingScrollPath: String?
  @State private var collapsingPinnedHeader = false

  private var rows: [GitPanelChangeRow] {
    model.sections.flatMap(\.rows).sorted { $0.path < $1.path }
  }

  private var displayedRows: [GitPanelChangeRow] {
    guard rows.count > 20 else { return rows }
    return rows.first(where: { $0.path == model.selectedPath }).map { [$0] }
      ?? Array(rows.prefix(1))
  }

  var body: some View {
    GeometryReader { geometry in
      HStack(spacing: 0) {
        diffList
        if rows.count > 20 {
          SeparatorLine(axis: .vertical)
          GitSidebarFileNavigator(rows: rows, selectedPath: displayedRows.first?.path,
            statistics: preview.statistics, isEnabled: context != nil && !model.isRetargeting,
            select: selectFile)
            .frame(width: min(260, max(140, geometry.size.width * 0.3)))
        }
      }
    }
    .task(id: context.map(GitSidebarDiffRevision.init)) {
      await preview.reload(context: context, provider: provider,
        selectedPath: rows.count > 20 ? displayedRows.first?.path : nil)
    }
    .onChange(of: displayedRows.map(\.path)) { selectDisplayedFile() }
    .onDisappear { preview.stop(); pendingScrollPath = nil }
  }

  private func selectFile(_ path: String) {
    updateInteraction(.selectPath(path))
    pendingScrollPath = path
    preview.select(path, provider: provider)
  }

  private func selectDisplayedFile() {
    guard rows.count > 20, let path = displayedRows.first?.path else { return }
    preview.select(path, provider: provider)
  }

  private var diffList: some View {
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
          } else if !rows.isEmpty {
            Text(rows.count > 20
              ? "Changes since last commit · \(rows.count) files"
              : "Changes since last commit")
              .font(AppChromeStyle.bodyFont(size: 10))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(10)
          }
          if preview.statisticsFailed {
            Text("Change counts unavailable. Expand a file to retry its diff.")
              .font(AppChromeStyle.bodyFont(size: 10)).padding(10)
          }
          ForEach(displayedRows, id: \.path) { row in
            GitSidebarFileSection { isPinned in
              fileHeader(for: row, isPinned: isPinned)
            } content: {
              diffContent(for: row)
            }
            .id(row.path)
          }
        }
      }
      .coordinateSpace(name: "git-sidebar-scroll")
      .onChange(of: preview.expanded) {
        guard let path = pendingScrollPath, !preview.expanded.contains(path) else { return }
        if collapsingPinnedHeader { proxy.scrollTo(path, anchor: .top) }
        pendingScrollPath = nil
      }

      .onChange(of: preview.files.keys.sorted() + preview.failures.keys.sorted()) {
        guard let path = pendingScrollPath,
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
      isEnabled: context != nil && !model.isRetargeting,
      checkboxRequest: model.request(for: row,
        actionID: row.checkboxState == .checked ? "git.unstage_file" : "git.stage_file"),
      dispatch: dispatch,
      expand: {
        updateInteraction(.selectPath(row.path))
        let collapsing = preview.expanded.contains(row.path)
        collapsingPinnedHeader = collapsing && isPinned
        pendingScrollPath = collapsing || rows.count > 20 ? row.path : nil
        preview.toggle(row.path, fileCount: rows.count, provider: provider)
      },
      openChanges: {
        if let request = model.request(for: row, actionID: "git.open_changes") {
          _ = dispatch(request)
        }
      })
  }

  @ViewBuilder
  private func diffContent(for row: GitPanelChangeRow) -> some View {
    if preview.expanded.contains(row.path) {
      if let failure = preview.failures[row.path] {
        diffMessage(failure)
      } else if let file = preview.files[row.path] {
        if let fallback = file.fallback {
          diffMessage(fallbackMessage(fallback))
        } else if let hunks = file.hunks, !hunks.isEmpty {
          GitSidebarDiffText(hunks: hunks)
        } else {
          diffMessage("This file has metadata changes without text changes. Use Open Changes to inspect them.")
        }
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
    case .boundedRawPatch: return "This diff needs the full viewer. Use Open Changes."
    }
    switch reason {
    case "no_net_change":
      return "No net changes since the last commit. Staged changes may still exist; use Open Changes to inspect them."
    case "sidebar_preview_limit":
      return "This file exceeds the concept preview limit. Use Open Changes for the full diff."
    case "binary": return "Binary file. A text diff is unavailable."
    case "conflict": return "Resolve this file’s merge conflict before staging it."
    default: return "A text preview is unavailable for this file. Use Open Changes."
    }
  }
}

// There are at most 20 file sections. Eager layout keeps wrapped text heights exact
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
  let isEnabled: Bool
  let checkboxRequest: ActionRequest?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let expand: () -> Void
  let openChanges: () -> Void

  var body: some View {
    HStack(spacing: 5) {
      if row.checkboxState != .unavailable {
        GitPanelCheckbox(title: row.path, state: row.checkboxState,
          request: checkboxRequest, dispatch: dispatch)
      }
      Button(action: expand) {
        HStack(spacing: 6) {
          Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9)).frame(width: 10)
          Text(row.statusCode).foregroundStyle(IbudoTheme.accent)
          Text(row.path).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 2)
          if let stats {
            Text("+\(stats.additions)").foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 14)))
            Text("−\(stats.deletions)").foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
          }
        }
        .contentShape(Rectangle())
        .frame(maxHeight: .infinity)
      }
      .buttonStyle(.plain).disabled(!isEnabled)
      .accessibilityLabel("\(isExpanded ? "Collapse" : "Expand") diff for \(row.path)")
      .help(row.path)
      Button(action: openChanges) {
        Image(systemName: "arrow.up.right.square").frame(width: 22, height: 22)
      }
      .buttonStyle(.plain).help("Open Changes for \(row.path)")
      .accessibilityLabel("Open Changes for \(row.path)")
      .disabled(!isEnabled)
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .foregroundStyle(AppChromeStyle.primaryText)
    .padding(.horizontal, 8)
    .frame(height: 34)
    .background(IbudoTheme.background)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }
}


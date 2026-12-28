import IbudoCore
import SwiftUI

// File sections are bounded by the shared multi-file limit. Eager layout keeps wrapped text heights exact
// when the sidebar resizes; the header moves only within its own file's bounds.
struct GitSidebarFileSection<Header: View, Content: View>: View {
  @ViewBuilder let header: (Bool) -> Header
  @ViewBuilder let content: () -> Content
  @State private var sticky = GitSidebarStickyOffset()

  // The section body reads no sticky state, so scrolling never re-evaluates `content()`.
  var body: some View {
    VStack(spacing: 0) {
      GitSidebarStickyHeader(sticky: sticky, header: header)
      content()
    }
    .onGeometryChange(for: CGFloat.self) { geometry in
      let frame = geometry.frame(in: .named("git-sidebar-scroll"))
      return min(max(0, -frame.minY), max(0, frame.height - 34))
    } action: { sticky.update($0) }
  }
}

@MainActor @Observable
final class GitSidebarStickyOffset {
  private(set) var value: CGFloat = 0
  private(set) var isPinned = false

  func update(_ offset: CGFloat) {
    if value != offset { value = offset }
    let pinned = offset > 0
    if isPinned != pinned { isPinned = pinned }
  }
}

/// Re-evaluates the header only when the pinned flag flips; the offset moves it without rebuilding it.
private struct GitSidebarStickyHeader<Header: View>: View {
  let sticky: GitSidebarStickyOffset
  let header: (Bool) -> Header

  var body: some View {
    header(sticky.isPinned)
      .modifier(GitSidebarStickyOffsetModifier(sticky: sticky))
      .zIndex(1)
  }
}

private struct GitSidebarStickyOffsetModifier: ViewModifier {
  let sticky: GitSidebarStickyOffset

  func body(content: Content) -> some View { content.offset(y: sticky.value) }
}

struct GitSidebarFileHeader: View {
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
  let checkboxAction: (() -> Void)?
  var conflict: GitSidebarConflictPresentation? = nil
  var isConflictBusy = false
  var performConflict: (GitSidebarConflictAction) -> Void = { _ in }
  let expand: () -> Void
  let context: GitFocusedRepoContext?
  let provider: GitSidebarDiffProvider
  @State private var actionFailure: String?

  private var conflictHelp: String {
    // Without a loaded conflict the file may be binary, which has no markers to resolve.
    guard let conflict else { return "Expand the file to resolve its conflicts" }
    return conflict.canStage ? "Stage resolved file" : "Resolve all conflict markers before staging"
  }

  var body: some View {
    HStack(spacing: 5) {
      if row.status == .conflicted {
        GitPanelCheckbox(title: row.path, state: .unchecked,
          action: conflict?.canStage == true ? { performConflict(.stage) } : nil)
          .disabled(!isEnabled || isConflictBusy)
          .help(conflictHelp)
      } else if row.checkboxState != .unavailable {
        GitPanelCheckbox(title: row.path, state: row.checkboxState,
          action: checkboxAction)
          .disabled(!isEnabled)
      }
      Button(action: expand) {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right")
            .font(IbudoTheme.iconFont(size: 9)).disclosureRotation(isExpanded).frame(width: 10)
          GitSidebarStatusBadge(row: row)
          if row.title == row.path, let slash = row.path.lastIndex(of: "/") {
            // Keep the filename readable; the folder truncates from its root end.
            Text(row.path[row.path.index(after: slash)...]).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Text(row.path[..<slash]).lineLimit(1).truncationMode(.head).foregroundStyle(AppChromeStyle.tertiaryText)
          } else {
            Text(row.title).lineLimit(1).truncationMode(.middle)
          }
          Spacer(minLength: 2)
          if let stats {
            Text("+\(stats.additions)").foregroundStyle(IbudoTheme.paletteColor(at: 14))
              .fixedSize(horizontal: true, vertical: false)
            Text("−\(stats.deletions)").foregroundStyle(IbudoTheme.paletteColor(at: 9))
              .fixedSize(horizontal: true, vertical: false)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(GitPanelButtonStyle()).disabled(!isEnabled)
      .accessibilityLabel("\(isExpanded ? "Collapse" : "Expand") diff for \(row.title)")
      .help(row.title)
      Button(action: toggleReviewed) {
        Image(systemName: isReviewed ? "eye.fill" : "eye.slash")
          .foregroundStyle(isReviewed ? IbudoTheme.accent : AppChromeStyle.secondaryText)
          .frame(width: IbudoTheme.scaled(22), height: IbudoTheme.scaled(22)).contentShape(Rectangle())
      }
      .buttonStyle(GitPanelButtonStyle())
      .disabled(!isEnabled || isReviewBusy || (!isReviewed && !canMarkReviewed))
      .help(isReviewed ? "Mark as unviewed" : canMarkReviewed ? "Mark as viewed" : "Open the diff to mark it as viewed")
      .accessibilityLabel("Mark \(row.path) as \(isReviewed ? "unviewed" : "viewed")")
      if showsRevert {
        Button(action: revert) {
          Image(systemName: "arrow.uturn.backward")
            .frame(width: IbudoTheme.scaled(22), height: IbudoTheme.scaled(22)).contentShape(Rectangle())
        }
        .buttonStyle(GitPanelButtonStyle()).disabled(!isEnabled || !canRevert)
        .help("Revert unstaged changes…")
        .accessibilityLabel("Revert unstaged changes in \(row.path)")
      }
      IbudoMenuButton(items: { fileActionItems }) {
        Image(systemName: "ellipsis").rotationEffect(.degrees(90))
          .frame(width: IbudoTheme.scaled(22), height: IbudoTheme.scaled(22))
      }
      .modifier(GitPanelActionCursor())
      .fixedSize()
      .help("File actions for \(row.path)")
      .accessibilityLabel("File actions for \(row.path)")
      .disabled(!isEnabled)
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .foregroundStyle(AppChromeStyle.primaryText)
    .padding(.horizontal, 8)
    .frame(height: IbudoTheme.scaled(34))
    .background(IbudoTheme.backgroundSurface)
    .background(.regularMaterial)
    .ibudoContextMenu { fileActionItems }
    .alert("File action unavailable", isPresented: Binding(
      get: { actionFailure != nil }, set: { if !$0 { actionFailure = nil } })) {
      Button("OK") { actionFailure = nil }
    } message: { Text(actionFailure ?? "") }
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  private var fileActionItems: [IbudoMenuItem] {
    var items: [IbudoMenuItem] = []
    if row.status == .conflicted {
      items.append(
        .action(
          title: "Undo conflict choice",
          isEnabled: isEnabled && !isConflictBusy && conflict?.canUndo == true
            && conflict?.isBlocked != true
        ) { performConflict(.undo) })
      items.append(.separator)
    }
    if let context {
      for action in GitSidebarFileAction.allCases {
        let visible =
          provider.allowsViewerFiles
          ? context.repositoryID.endpoint == .local || !action.requiresLocalFile
          : action.isPathCopy || (action == .openPreview && provider.allowsOwnerFilePreview)
        if visible {
          items.append(
            .action(title: action.title, isEnabled: isEnabled) {
              actionFailure = provider.performFileAction(context, row.path, action)
            })
        }
        if action == .copyRelativePath && provider.allowsViewerFiles
          && context.repositoryID.endpoint == .local
        {
          items.append(.separator)
        }
      }
    }
    return items
  }

}


struct GitSidebarDiffToolbar: View {
  let scope: GitDiffScopeMenu
  let showsFileTree: Bool
  var canShowFileTree = true
  let hasExpandedFiles: Bool
  let isEnabled: Bool
  let canRefresh: Bool
  let hasFiles: Bool
  let refresh: () -> Void
  let toggleExpansion: () -> Void
  let toggleFileTree: () -> Void
  /// Enabled only while there are unstaged changes; hidden in scopes that never mutate.
  let canRevert: Bool
  let revertAll: () -> Void
  let canToggleViewed: Bool
  let hasViewedFiles: Bool
  let toggleViewed: () -> Void
  /// Stage all when something is unstaged; otherwise Unstage all.
  var stagesAll = true
  let canStageOrUnstageAll: Bool
  let stageOrUnstageAll: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      bar
      if let branch = scope.branch {
        GitBranchScopeBar(control: branch, isEnabled: isEnabled)
      }
    }
    // One line under the whole header, so the Branch ref row reads as part of it.
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  private var bar: some View {
    HStack(spacing: 4) {
      IbudoMenuButton(fontSize: 12, items: { scope.items }) {
        HStack(spacing: 4) {
          Text(scope.title)
          .font(AppChromeStyle.bodyFont(size: 11))
          Image(systemName: "chevron.up.chevron.down")
            .font(IbudoTheme.iconFont(size: 9, weight: .medium))
            .foregroundStyle(AppChromeStyle.secondaryText)
        }
      }
      .modifier(GitPanelActionCursor())
      .lineLimit(1)
      .padding(.horizontal, 6).frame(height: IbudoTheme.scaled(28))
      .background(AppChromeStyle.selectedTabFill,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
      .accessibilityLabel("Diff scope")
      .disabled(!isEnabled || !scope.canSelect)
      Spacer(minLength: 0)
      HStack(spacing: 2) {
        let capabilities = scope.capabilities
        if capabilities.canRefresh {
          icon("Refresh diffs", symbol: "arrow.clockwise", enabled: canRefresh, action: refresh)
        }
        if capabilities.mutatesWorkingTree {
          icon(stagesAll ? "Stage all" : "Unstage all",
            symbol: stagesAll ? "plus.square" : "minus.square",
            enabled: canStageOrUnstageAll, action: stageOrUnstageAll)
          icon("Revert unstaged changes…", symbol: "arrow.uturn.backward", enabled: canRevert, action: revertAll)
        }
        icon(hasExpandedFiles ? "Collapse all diffs" : "Expand all diffs",
          symbol: hasExpandedFiles ? "arrow.down.and.line.horizontal.and.arrow.up" : "arrow.up.and.line.horizontal.and.arrow.down",
          enabled: hasFiles, action: toggleExpansion)
        icon(hasViewedFiles ? "Mark all as unviewed" : "Mark all as viewed",
          symbol: hasViewedFiles ? "eye.slash" : "eye",
          enabled: canToggleViewed, action: toggleViewed)
        icon(fileTreeTitle, symbol: "sidebar.right",
          active: showsFileTree, enabled: canShowFileTree, action: toggleFileTree)
      }
      .iconButtonGroup()
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
  }

  private var fileTreeTitle: String {
    guard canShowFileTree else { return "Widen the sidebar to show the file tree" }
    return showsFileTree ? "Hide file tree" : "Show file tree"
  }

  private func icon(_ title: String, symbol: String, active: Bool = false,
    enabled: Bool = true, action: @escaping () -> Void) -> some View {
    IconActionButton(systemName: symbol, tooltip: title, isActive: active, action: action)
      .disabled(!isEnabled || !enabled)
  }
}

struct GitSidebarLargeDiffToolbar: View {
  let files: [GitPanelChangeRow]
  let selectedPath: String?
  let isEnabled: Bool
  let select: (String) -> Void
  /// Steps through the files by action; without them the arrows `select` the neighbouring file.
  var previous: (() -> Void)?
  var next: (() -> Void)?

  var body: some View {
    let index = files.firstIndex(where: { $0.path == selectedPath }) ?? 0
    HStack(spacing: 8) {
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
        if let previous { previous() } else { select(files[index - 1].path) }
      } label: {
        Image(systemName: "chevron.left").frame(width: IbudoTheme.scaled(26), height: IbudoTheme.scaled(26))
          .contentShape(Rectangle())
      }
      .disabled(index == 0)
      .help("Previous file").accessibilityLabel("Previous file")
      Button {
        guard index + 1 < files.count else { return }
        if let next { next() } else { select(files[index + 1].path) }
      } label: {
        Image(systemName: "chevron.right").frame(width: IbudoTheme.scaled(26), height: IbudoTheme.scaled(26))
          .contentShape(Rectangle())
      }
      .disabled(index + 1 >= files.count)
      .help("Next file").accessibilityLabel("Next file")
    }
    .buttonStyle(GitPanelButtonStyle())
    .foregroundStyle(AppChromeStyle.secondaryText)
    .padding(.horizontal, 10).padding(.vertical, 6)
    .background(AppChromeStyle.selectedTabFill)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
    .disabled(!isEnabled)
  }

}

enum GitSidebarDiffFallback {
  static let binaryMessage = "Binary file. A text diff is unavailable."

  static func message(_ fallback: DiffFallback) -> String {
    let reason: String
    switch fallback {
    case .metadataOnly(let value), .unavailable(let value): reason = value
    case .boundedRawPatch: return "This diff needs the full viewer."
    }
    switch reason {
    case "no_changes":
      return "No changes to show. Refresh to update the file list."
    case "sidebar_preview_limit":
      return "This diff is too large to preview here."
    case "binary": return binaryMessage
    case "conflict": return "Resolve this file’s merge conflict before staging it."
    default: return "A text preview is unavailable for this file."
    }
  }
}

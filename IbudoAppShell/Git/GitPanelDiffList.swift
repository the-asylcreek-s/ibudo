import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelDiffList: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void

  var body: some View {
    let expansionDefaults = GitPanelVisibleTreeProjection.expansionDefaults(
      sections: model.sections,
      expandedNodeIDs: model.expandedNodeIDs
    )
    ScrollViewReader { scrollProxy in
      ZStack {
        List {
          if model.statusTitle != "Repository ready" {
            GitPanelStatus(title: model.statusTitle, detail: model.statusDetail)
              .gitPanelListRow(spacingAfter: true)
          }

          if let inlineFailure = model.inlineFailure {
            GitPanelInlineFailureView(failure: inlineFailure)
              .gitPanelListRow(spacingAfter: true)
          }

          if let branchInlineNotification = model.branchInlineNotification {
            GitPanelInlineFailureView(failure: branchInlineNotification)
              .gitPanelListRow(spacingAfter: true)
          }

          if let message = model.workingTreeRefreshMessage {
            GitPanelSectionRefreshMessage(message: message)
              .gitPanelListRow(spacingAfter: true)
          }

          if model.cleanStateTitle == nil {
            ForEach(model.visibleTreeRows) { row in
              GitPanelVisibleTreeRowView(
                row: row,
                selectedPath: model.selectedPath,
                expansionDefaults: expansionDefaults,
                dispatch: dispatch,
                updateInteraction: updateInteraction
              )
              .equatable()
              .id(row.id)
              .gitPanelListRow()
            }
            .scrollTargetLayout()
          }
        }
        .environment(\.defaultMinListRowHeight, 0)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(AppChromeStyle.innerPadding, for: .scrollContent)

        if let cleanStateTitle = model.cleanStateTitle {
          GitPanelCleanState(title: cleanStateTitle)
        }
      }
      .onScrollTargetVisibilityChange(idType: String.self) { visibleIDs in
        guard let anchor = visibleIDs.first, anchor != model.scrollAnchor else {
          return
        }
        updateInteraction(.setScrollAnchor(anchor))
      }
      .onChange(of: model.repositoryKey) { _, _ in restoreScroll(using: scrollProxy) }
      .onAppear { restoreScroll(using: scrollProxy) }
    }
  }

  private func restoreScroll(using proxy: ScrollViewProxy) {
    guard let anchor = model.scrollAnchor else {
      return
    }
    proxy.scrollTo(anchor, anchor: .top)
  }
}

struct GitPanelVisibleTreeRowView: View, @preconcurrency Equatable {
  let row: GitPanelVisibleTreeRow
  let selectedPath: String?
  let expansionDefaults: Set<String>
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void

  static func == (lhs: GitPanelVisibleTreeRowView, rhs: GitPanelVisibleTreeRowView) -> Bool {
    lhs.row == rhs.row
      && lhs.isSelected == rhs.isSelected
      && lhs.expansionDefaults == rhs.expansionDefaults
  }

  var body: some View {
    switch row {
    case .section(let section):
      GitPanelVisibleSectionView(row: section, toggleExpansion: toggleExpansion)
    case .folder(let folder):
      GitPanelVisibleFolderView(
        row: folder,
        dispatch: dispatch,
        toggleExpansion: toggleExpansion
      )
    case .file(let file):
      GitPanelVisibleFileView(
        row: file,
        selectedPath: selectedPath,
        dispatch: dispatch,
        updateInteraction: updateInteraction
      )
    }
  }

  private var isSelected: Bool {
    guard case .file(let file) = row else {
      return false
    }
    return file.row.path == selectedPath
  }

  private func toggleExpansion(_ nodeID: String) {
    updateInteraction(
      .toggleExpandedNodeID(nodeID, defaultNodeIDs: expansionDefaults)
    )
  }
}

private struct GitPanelVisibleSectionView: View {
  let row: GitPanelVisibleSectionRow
  let toggleExpansion: (String) -> Void

  var body: some View {
    Button {
      toggleExpansion(row.id)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
          .font(IbudoTheme.iconFont(size: 9, weight: .semibold))
          .frame(width: 10)
        Text(row.title)
        Text("\(row.count)")
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Spacer(minLength: 0)
      }
      .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .frame(height: IbudoTheme.scaled(28))
      .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .padding(.top, row.addsTopSpacing ? 10 : 0)
  }
}

private struct GitPanelVisibleFolderView: View {
  let row: GitPanelVisibleFolderRow
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let toggleExpansion: (String) -> Void

  var body: some View {
    HStack(spacing: 7) {
      Button {
        toggleExpansion(row.id)
      } label: {
        HStack(spacing: 7) {
          Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
            .font(IbudoTheme.iconFont(size: 9, weight: .semibold))
            .frame(width: 10)
          Image(systemName: "folder")
            .foregroundStyle(AppChromeStyle.tertiaryText)
          Text(row.title)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .lineLimit(1)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(GitPanelButtonStyle())

      Spacer(minLength: 0)

      if row.checkboxState != .unavailable {
        GitPanelCheckbox(
          title: row.title,
          state: row.checkboxState,
          request: row.checkboxRequest,
          dispatch: dispatch
        )
      }
    }
    .frame(height: IbudoTheme.scaled(28))
    .padding(.leading, CGFloat(row.depth * 12))
    .gitPanelTreeGuides(depth: row.depth)
  }
}

private struct GitPanelVisibleFileView: View {
  let row: GitPanelVisibleFileRow
  let selectedPath: String?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void

  var body: some View {
    HStack(spacing: 7) {
      Button {
        updateInteraction(.selectPath(row.row.path))
        updateInteraction(.setScrollAnchor(row.row.path))
        if let request = row.openRequest {
          _ = dispatch(request)
        }
      } label: {
        HStack(spacing: 7) {
          Text(row.row.statusCode)
            .foregroundStyle(statusColor)
            .frame(width: 12)
          Text(row.title)
            .foregroundStyle(AppChromeStyle.primaryText)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer(minLength: 0)
          if let detail = row.row.detail {
            Text(detail)
              .foregroundStyle(AppChromeStyle.tertiaryText)
          }
        }
        .font(AppChromeStyle.bodyFont(size: 11))
        .contentShape(Rectangle())
      }
      .buttonStyle(GitPanelButtonStyle())
      .background(selectedPath == row.row.path ? AppChromeStyle.selectedTabFill : Color.clear)
      .disabled(row.openRequest == nil)

      if row.checkboxState == .unavailable {
        if row.row.statusTitle == "Conflict" {
          Text("Resolve conflict")
            .font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
        }
      } else {
        GitPanelCheckbox(
          title: row.title,
          state: row.checkboxState,
          request: row.checkboxRequest,
          dispatch: dispatch
        )
      }
    }
    .padding(.leading, CGFloat(row.depth * 12))
    .frame(height: IbudoTheme.scaled(28))
    .gitPanelTreeGuides(depth: row.depth)
  }

  private var statusColor: Color {
    switch row.row.status {
    case .deleted, .conflicted:
      Color(hex: IbudoTheme.paletteHex(at: 9))
    case .added, .untracked:
      Color(hex: IbudoTheme.paletteHex(at: 14))
    case .renamed, .copied:
      IbudoTheme.accent
    case .modified:
      IbudoTheme.selectedText
    case .ignored:
      AppChromeStyle.tertiaryText
    }
  }
}

struct GitPanelCheckbox: View {
  let title: String
  let state: GitPanelCheckboxState
  let action: (() -> Void)?

  init(title: String, state: GitPanelCheckboxState, action: (() -> Void)?) {
    self.title = title
    self.state = state
    self.action = action
  }

  init(title: String, state: GitPanelCheckboxState, request: ActionRequest?,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult) {
    self.init(title: title, state: state, action: request.map { request in { _ = dispatch(request) } })
  }

  var body: some View {
    Button {
      action?()
    } label: {
      ZStack {
        RoundedRectangle(cornerRadius: 2)
          .stroke(AppChromeStyle.secondaryText, lineWidth: 1)
          .frame(width: IbudoTheme.scaled(14), height: IbudoTheme.scaled(14))
        if state == .checked {
          RoundedRectangle(cornerRadius: 2)
            .fill(AppChromeStyle.secondaryText)
            .frame(width: IbudoTheme.scaled(14), height: IbudoTheme.scaled(14))
        } else if state == .mixed {
          Rectangle()
            .fill(AppChromeStyle.secondaryText)
            .frame(width: IbudoTheme.scaled(8), height: 2)
        }
      }
      .frame(width: IbudoTheme.scaled(22), height: IbudoTheme.scaled(22))
      .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .disabled(action == nil)
    .accessibilityLabel(state == .checked ? "Unstage \(title)" : "Stage \(title)")
  }
}

private struct GitPanelCleanState: View {
  let title: String

  var body: some View {
    Text(title)
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct GitPanelTreeGuides: ViewModifier {
  let depth: Int

  func body(content: Content) -> some View {
    content.overlay(alignment: .leading) {
      HStack(spacing: 11) {
        ForEach(0..<depth, id: \.self) { _ in
          Rectangle()
            .fill(IbudoTheme.foreground.opacity(0.10))
            .frame(width: 1)
        }
      }
      .padding(.leading, 5)
      .allowsHitTesting(false)
    }
  }
}

extension View {
  fileprivate func gitPanelListRow(spacingAfter: Bool = false) -> some View {
    listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .padding(.bottom, spacingAfter ? 10 : 0)
  }

  fileprivate func gitPanelTreeGuides(depth: Int) -> some View {
    modifier(GitPanelTreeGuides(depth: depth))
  }
}

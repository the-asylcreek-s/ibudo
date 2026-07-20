import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelView: View {
  @State private var expandedNodeIDs: Set<String>?
  @State private var scrollAnchor: String?

  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateCommitDraft: (String) -> Void
  let updateInteraction: (GitPanelInteraction) -> Void

  init(
    model: GitPanelModel,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult,
    updateCommitDraft: @escaping (String) -> Void = { _ in },
    updateInteraction: @escaping (GitPanelInteraction) -> Void = { _ in }
  ) {
    self.model = model
    self.dispatch = dispatch
    self.updateCommitDraft = updateCommitDraft
    self.updateInteraction = updateInteraction
    _expandedNodeIDs = State(initialValue: model.expandedNodeIDs)
    _scrollAnchor = State(initialValue: model.scrollAnchor)
  }

  var body: some View {
    VStack(spacing: 0) {
      GitPanelHeader(model: model, dispatch: dispatch)

      if model.showsCommitControls {
        GitPanelTabs(selectedTab: model.selectedTab) { tab in
          updateInteraction(.selectTab(tab))
        }
      }

      ScrollViewReader { scrollProxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            if model.statusTitle != "Repository ready" {
              GitPanelStatus(title: model.statusTitle, detail: model.statusDetail)
            }

            if let inlineFailure = model.inlineFailure {
              GitPanelInlineFailureView(failure: inlineFailure)
            }

            switch model.selectedTab {
            case .changes:
              if let message = model.workingTreeRefreshMessage {
                GitPanelSectionRefreshMessage(message: message)
              }
              GitPanelTree(
                model: model,
                expandedNodeIDs: expandedNodeIDs,
                dispatch: dispatch,
                updateInteraction: updateInteraction,
                updateExpansion: updateExpansion,
                updateScrollAnchor: updateScrollAnchor
              )
            case .history:
              GitPanelHistory(model: model)
            }
          }
          .padding(AppChromeStyle.innerPadding)
          .frame(maxWidth: .infinity, alignment: .leading)
          .scrollTargetLayout()
        }
        .onScrollTargetVisibilityChange(idType: String.self) { visibleIDs in
          guard let anchor = visibleIDs.first, anchor != scrollAnchor else {
            return
          }
          updateScrollAnchor(anchor)
        }
        .onChange(of: model.repositoryKey) { _, _ in
          expandedNodeIDs = model.expandedNodeIDs
          scrollAnchor = model.scrollAnchor
          restoreScroll(using: scrollProxy)
        }
        .onChange(of: model.selectedTab) { _, _ in restoreScroll(using: scrollProxy) }
        .onAppear { restoreScroll(using: scrollProxy) }
      }

      if model.showsCommitControls {
        GitPanelActionRow(model: model, dispatch: dispatch)
        GitPanelCommitBox(
          model: model,
          dispatch: dispatch,
          updateCommitDraft: updateCommitDraft
        )
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .padding(.top, 12)
        .padding(.bottom, 20)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func restoreScroll(using proxy: ScrollViewProxy) {
    guard let scrollAnchor else {
      return
    }
    proxy.scrollTo(scrollAnchor, anchor: .top)
  }

  private func updateExpansion(nodeID: String, isExpanded: Bool) {
    var expanded = expandedNodeIDs ?? model.expandableNodeIDs
    if isExpanded {
      expanded.insert(nodeID)
    } else {
      expanded.remove(nodeID)
    }
    expandedNodeIDs = expanded
    updateInteraction(.setExpandedNodeIDs(expanded))
  }

  private func updateScrollAnchor(_ anchor: String?) {
    scrollAnchor = anchor
    updateInteraction(.setScrollAnchor(anchor))
  }
}

private struct GitPanelHeader: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        Text(model.title)
          .font(AppChromeStyle.titleFont(size: 13))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)
          .truncationMode(.middle)

        Spacer(minLength: 0)

        Button {
          if let request = model.request(for: "git.refresh") {
            _ = dispatch(request)
          }
        } label: {
          Image(systemName: "arrow.clockwise")
            .symbolEffect(.rotate, isActive: model.isWorkingTreeRefreshing)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppChromeStyle.secondaryText)
        .disabled(model.request(for: "git.refresh") == nil)
        .help("Refresh Git")
        .accessibilityLabel("Refresh Git")
        .pointingHandCursor()

        Menu {
          ForEach(model.rows) { row in
            Button("\(row.label): \(row.value)") {}
              .disabled(true)
          }
          if let rootTrustTitle = model.rootTrustTitle {
            Button("Trust: \(rootTrustTitle)") {}
              .disabled(true)
          }
          if let prTitle = model.prTitle, let prStateTitle = model.prStateTitle {
            Divider()
            Button("\(prTitle): \(prStateTitle)") {}
              .disabled(true)
          }
        } label: {
          Image(systemName: "ellipsis")
            .frame(width: 20, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(AppChromeStyle.secondaryText)
        .help("Repository details")
        .accessibilityLabel("Repository details")
        .pointingHandCursor()
      }

      HStack(spacing: 8) {
        HStack(spacing: 7) {
          if let branchTitle = model.branchTitle {
            Text(branchTitle)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          if model.behindCount > 0 {
            Text("\(model.behindCount)↓")
          }
          if model.aheadCount > 0 {
            Text("\(model.aheadCount)↑")
          }
        }
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)

        Spacer(minLength: 0)

        HStack(spacing: 7) {
          if model.additions > 0 {
            Text("+\(model.additions)")
              .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 14)))
          }
          if model.deletions > 0 {
            Text("−\(model.deletions)")
              .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
          }
        }
        .font(AppChromeStyle.bodyFont(size: 11))
      }
    }
    .padding(AppChromeStyle.innerPadding)
  }
}

private struct GitPanelTabs: View {
  let selectedTab: GitPanelTab
  let select: (GitPanelTab) -> Void

  var body: some View {
    HStack(spacing: 0) {
      ForEach(GitPanelTab.allCases) { tab in
        Button {
          select(tab)
        } label: {
          Text(tab.rawValue)
            .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
            .foregroundStyle(
              selectedTab == tab ? AppChromeStyle.primaryText : AppChromeStyle.tertiaryText
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .background(selectedTab == tab ? AppChromeStyle.selectedTabFill : Color.clear)
        .overlay(alignment: .bottom) {
          if selectedTab == tab {
            Rectangle()
              .fill(AppChromeStyle.selectedTabStroke)
              .frame(height: 1)
          }
        }
        .pointingHandCursor()
      }
    }
    .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }
}

private struct GitPanelTree: View {
  let model: GitPanelModel
  let expandedNodeIDs: Set<String>?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void
  let updateExpansion: (String, Bool) -> Void
  let updateScrollAnchor: (String?) -> Void

  var body: some View {
    if let cleanStateTitle = model.cleanStateTitle {
      VStack(alignment: .leading, spacing: 3) {
        Text(cleanStateTitle)
          .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
          .foregroundStyle(AppChromeStyle.primaryText)
        if let cleanStateDetail = model.cleanStateDetail {
          Text(cleanStateDetail)
            .font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(AppChromeStyle.tertiaryText)
        }
      }
    } else {
      ForEach(model.sections) { section in
        GitPanelTreeSectionView(
          section: section,
          model: model,
          expandedNodeIDs: expandedNodeIDs,
          dispatch: dispatch,
          updateInteraction: updateInteraction,
          updateExpansion: updateExpansion,
          updateScrollAnchor: updateScrollAnchor
        )
      }
    }
  }
}

private struct GitPanelTreeSectionView: View {
  let section: GitPanelSection
  let model: GitPanelModel
  let expandedNodeIDs: Set<String>?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void
  let updateExpansion: (String, Bool) -> Void
  let updateScrollAnchor: (String?) -> Void

  private var nodeID: String { "section:\(section.id)" }
  private var isExpanded: Bool { expandedNodeIDs?.contains(nodeID) ?? true }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        updateExpansion(nodeID, !isExpanded)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .frame(width: 10)
          Text(section.title)
          Text("\(section.rows.count)")
            .foregroundStyle(AppChromeStyle.tertiaryText)
          Spacer(minLength: 0)
        }
        .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .frame(minHeight: 28)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .pointingHandCursor()

      if isExpanded {
        ForEach(section.tree) { node in
          GitPanelTreeNodeView(
            node: node,
            selectedPath: model.selectedPath,
            expandedNodeIDs: expandedNodeIDs,
            dispatch: dispatch,
            updateInteraction: updateInteraction,
            request: model.request,
            checkboxRequest: { model.checkboxRequest(for: $0, sectionID: section.id) },
            updateExpansion: updateExpansion,
            updateScrollAnchor: updateScrollAnchor,
            depth: 0
          )
        }
      }
    }
  }

}

private struct GitPanelTreeNodeView: View {
  let node: GitPanelTreeNode
  let selectedPath: String?
  let expandedNodeIDs: Set<String>?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateInteraction: (GitPanelInteraction) -> Void
  let request: (GitPanelChangeRow, ActionID) -> ActionRequest?
  let checkboxRequest: (GitPanelTreeNode) -> ActionRequest?
  let updateExpansion: (String, Bool) -> Void
  let updateScrollAnchor: (String?) -> Void
  let depth: Int

  private var nodeID: String { "folder:\(node.id)" }
  private var isExpanded: Bool { expandedNodeIDs?.contains(nodeID) ?? true }

  var body: some View {
    if node.isFolder {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 7) {
          Button {
            updateExpansion(nodeID, !isExpanded)
          } label: {
            HStack(spacing: 7) {
              Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 10)
              Image(systemName: "folder")
                .foregroundStyle(AppChromeStyle.tertiaryText)
              Text(node.title)
                .font(AppChromeStyle.bodyFont(size: 11))
                .foregroundStyle(AppChromeStyle.secondaryText)
                .lineLimit(1)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .pointingHandCursor()

          Spacer(minLength: 0)

          if node.checkboxState != .unavailable {
            checkbox
          }
        }
        .frame(minHeight: 28)

        if isExpanded {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(node.children) { child in
              GitPanelTreeNodeView(
                node: child,
                selectedPath: selectedPath,
                expandedNodeIDs: expandedNodeIDs,
                dispatch: dispatch,
                updateInteraction: updateInteraction,
                request: request,
                checkboxRequest: checkboxRequest,
                updateExpansion: updateExpansion,
                updateScrollAnchor: updateScrollAnchor,
                depth: depth + 1
              )
            }
          }
          .overlay(alignment: .topLeading) {
            Rectangle()
              .fill(IbudoTheme.foreground.opacity(0.10))
              .frame(width: 1)
              .padding(.leading, 5)
              .padding(.bottom, 5)
              .allowsHitTesting(false)
          }
        }
      }
      .padding(.leading, depth == 0 ? 0 : 12)
    } else if let row = node.row {
      HStack(spacing: 7) {
        Button {
          updateInteraction(.selectPath(row.path))
          updateScrollAnchor(row.path)
          if let request = request(row, "git.open_changes") {
            _ = dispatch(request)
          }
        } label: {
          HStack(spacing: 7) {
            Text(row.statusCode)
              .foregroundStyle(statusColor(for: row))
              .frame(width: 12)
            Text(node.title)
              .foregroundStyle(AppChromeStyle.primaryText)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 0)
            if let detail = row.detail {
              Text(detail)
                .foregroundStyle(AppChromeStyle.tertiaryText)
            }
          }
          .font(AppChromeStyle.bodyFont(size: 11))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(selectedPath == row.path ? AppChromeStyle.selectedTabFill : Color.clear)
        .disabled(request(row, "git.open_changes") == nil)
        .id(row.path)
        .pointingHandCursor()

        if node.checkboxState == .unavailable {
          if row.statusTitle == "Conflict" {
            Text("Resolve conflict")
              .font(AppChromeStyle.bodyFont(size: 10))
              .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
          }
        } else {
          checkbox
        }
      }
      .padding(.leading, depth == 0 ? 0 : 12)
      .frame(minHeight: 28)
    }
  }

  private var checkbox: some View {
    Button {
      if let request = checkboxRequest(node) {
        _ = dispatch(request)
      }
    } label: {
      ZStack {
        RoundedRectangle(cornerRadius: 2)
          .stroke(AppChromeStyle.secondaryText, lineWidth: 1)
          .frame(width: 14, height: 14)
        if node.checkboxState == .checked {
          RoundedRectangle(cornerRadius: 2)
            .fill(AppChromeStyle.secondaryText)
            .frame(width: 14, height: 14)
        } else if node.checkboxState == .mixed {
          Rectangle()
            .fill(AppChromeStyle.secondaryText)
            .frame(width: 8, height: 2)
        }
      }
      .frame(width: 22, height: 22)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(checkboxAccessibilityLabel)
    .pointingHandCursor()
  }

  private var checkboxAccessibilityLabel: String {
    node.checkboxState == .checked ? "Unstage \(node.title)" : "Stage \(node.title)"
  }

  private func statusColor(for row: GitPanelChangeRow) -> Color {
    switch row.status {
    case .deleted, .conflicted:
      Color(hex: IbudoTheme.paletteHex(at: 9))
    case .added, .copied, .untracked:
      Color(hex: IbudoTheme.paletteHex(at: 14))
    case .renamed:
      IbudoTheme.accent
    case .modified:
      IbudoTheme.selectedText
    case .ignored:
      AppChromeStyle.tertiaryText
    }
  }
}

private struct GitPanelActionRow: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    HStack(spacing: 8) {
      actionButton("Open Changes", actionID: "git.open_changes", raised: true)
      Spacer(minLength: 0)
      actionButton("Unstage all", actionID: "git.unstage_all", raised: false)
      actionButton("Stage all", actionID: "git.stage_all", raised: true)
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 8)
    .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  private func actionButton(_ title: String, actionID: ActionID, raised: Bool) -> some View {
    Button(title) {
      if let request = model.request(for: actionID) {
        _ = dispatch(request)
      }
    }
    .buttonStyle(.plain)
    .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
    .foregroundStyle(
      model.request(for: actionID) == nil ? AppChromeStyle.tertiaryText : AppChromeStyle.primaryText
    )
    .padding(.horizontal, 8)
    .frame(height: AppChromeStyle.controlHeight)
    .background(raised ? AppChromeStyle.selectedTabFill : Color.clear)
    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    .overlay {
      if raised {
        RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
          .stroke(AppChromeStyle.selectedTabStroke, lineWidth: 1)
      }
    }
    .disabled(model.request(for: actionID) == nil)
    .pointingHandCursor()
  }
}

private struct GitPanelHistory: View {
  let model: GitPanelModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let message = model.historyRefreshMessage {
        GitPanelSectionRefreshMessage(message: message)
      }
      GitPanelRecentHistory(rows: model.recentHistory)
      if let message = model.stashRefreshMessage {
        GitPanelSectionRefreshMessage(message: message)
      }
      GitPanelStashPreviewView(preview: model.stashPreview)
      GitPanelPREntry(title: model.prTitle, stateTitle: model.prStateTitle)
    }
  }
}

private struct GitPanelSectionRefreshMessage: View {
  let message: String

  var body: some View {
    Text(message)
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.tertiaryText)
  }
}

private struct GitPanelStatus: View {
  let title: String
  let detail: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)

      if let detail {
        Text(detail)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct GitPanelInlineFailureView: View {
  let failure: GitPanelInlineFailure

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(failure.message)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        .foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)

      Text(failure.recovery)
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(AppChromeStyle.tertiaryText)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 2)
  }
}

private struct GitPanelCommitBox: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateCommitDraft: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      ZStack(alignment: .topLeading) {
        if model.commitDraft.isEmpty {
          Text("Message (staged changes only)")
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .allowsHitTesting(false)
        }

        TextField(
          "",
          text: Binding(
            get: { model.commitDraft },
            set: { draft in updateCommitDraft(draft) }
          ),
          axis: .vertical
        )
        .textFieldStyle(.plain)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.primaryText)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .lineLimit(3...5)
        .accessibilityLabel("Commit message")
      }
      .frame(minHeight: 64, alignment: .topLeading)
      .background(AppChromeStyle.regionRaisedFill)
      .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))

      HStack(spacing: 7) {
        Button {
          if let request = model.request(for: "git.commit") {
            _ = dispatch(request)
          }
        } label: {
          Text("Commit")
            .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
            .frame(maxWidth: .infinity)
            .frame(height: AppChromeStyle.controlHeight)
            .contentShape(Rectangle())
        }
        .foregroundStyle(
          model.isCommitEnabled ? AppChromeStyle.selectedText : AppChromeStyle.tertiaryText
        )
        .background(
          model.isCommitEnabled
            ? AppChromeStyle.selectedTabFill : AppChromeStyle.disabledControlFill
        )
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
        .overlay {
          RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
            .stroke(AppChromeStyle.selectedTabStroke, lineWidth: 1)
        }
        .buttonStyle(.plain)
        .disabled(!model.isCommitEnabled)
        .accessibilityLabel("Commit")
        .pointingHandCursor()

        Menu {
          Button("No additional commit modes") {}
            .disabled(true)
        } label: {
          Image(systemName: "chevron.down")
            .frame(width: AppChromeStyle.controlHeight, height: AppChromeStyle.controlHeight)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: AppChromeStyle.controlHeight, height: AppChromeStyle.controlHeight)
        .foregroundStyle(AppChromeStyle.secondaryText)
        .background(AppChromeStyle.selectedTabFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
        .overlay {
          RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
            .stroke(AppChromeStyle.selectedTabStroke, lineWidth: 1)
        }
        .help("Additional commit modes")
        .accessibilityLabel("Additional commit modes")
        .pointingHandCursor()
      }
    }
  }
}

private struct GitPanelRecentHistory: View {
  let rows: [GitPanelHistoryRow]

  var body: some View {
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text("History")
          .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .textCase(.uppercase)

        ForEach(rows) { row in
          HStack(spacing: 7) {
            Text(row.hash)
              .font(.system(size: 10, design: .monospaced))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .lineLimit(1)
            Text(row.subject)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.primaryText)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
      }
    }
  }
}

private struct GitPanelStashPreviewView: View {
  let preview: GitPanelStashPreview?

  var body: some View {
    if let preview {
      VStack(alignment: .leading, spacing: 4) {
        Text("Stash")
          .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .textCase(.uppercase)

        Text(preview.title)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)

        if let subject = preview.subject {
          Text(subject)
            .font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .lineLimit(1)
        }
      }
    }
  }
}

private struct GitPanelPREntry: View {
  let title: String?
  let stateTitle: String?

  var body: some View {
    if let title, let stateTitle {
      HStack(spacing: 8) {
        Image(systemName: "arrow.triangle.pull")
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Text(title)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
        Spacer(minLength: 0)
        Text(stateTitle)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
      }
      .padding(.vertical, 4)
    }
  }
}

import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelView: View {
  let model: GitPanelModel
  let diffContext: GitFocusedRepoContext?
  let diffProvider: GitSidebarDiffProvider
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let currentActionContext: () -> ActionContextSnapshot
  let dispatchBranchAction: GitBranchPickerDispatch
  let dispatchRemoteSyncAction: GitPanelRemoteSyncDispatch
  let updateCommitDraft: (String) -> Void
  let updateInteraction: (GitPanelInteraction) -> Void

  init(
    model: GitPanelModel,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult,
    diffContext: GitFocusedRepoContext? = nil,
    diffProvider: GitSidebarDiffProvider = .unavailable,
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    dispatchBranchAction: @escaping GitBranchPickerDispatch = { _, _, _, completion in
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      )
    },
    dispatchRemoteSyncAction: @escaping GitPanelRemoteSyncDispatch = { _, _, completion in
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable")))
    },
    updateCommitDraft: @escaping (String) -> Void = { _ in },
    updateInteraction: @escaping (GitPanelInteraction) -> Void = { _ in }
  ) {
    self.diffContext = diffContext
    self.diffProvider = diffProvider
    self.model = model
    self.dispatch = dispatch
    self.currentActionContext = currentActionContext
    self.dispatchBranchAction = dispatchBranchAction
    self.dispatchRemoteSyncAction = dispatchRemoteSyncAction
    self.updateCommitDraft = updateCommitDraft
    self.updateInteraction = updateInteraction
  }

  var body: some View {
    VStack(spacing: 0) {
      if model.showsCommitControls {
        GitPanelTabs(selectedTab: model.selectedTab) { tab in
          updateInteraction(.selectTab(tab))
        }
        GitPanelActionRow(model: model, dispatch: dispatch)
      }

      switch model.selectedTab {
      case .changes:
        GitPanelNativeChangesList(
          model: model,
          context: diffContext,
          provider: diffProvider,
          dispatch: dispatch,
          updateInteraction: updateInteraction
        )
      case .history:
        GeometryReader { geometry in
          ScrollViewReader { scrollProxy in
            ScrollView {
              VStack(alignment: .leading, spacing: 10) {
                if model.statusTitle != "Repository ready" {
                  GitPanelStatus(title: model.statusTitle, detail: model.statusDetail)
                }

                if let inlineFailure = model.generalInlineFailure {
                  GitPanelInlineFailureView(failure: inlineFailure)
                }

                if let branchInlineNotification = model.branchInlineNotification {
                  GitPanelInlineFailureView(failure: branchInlineNotification)
                }

                GitPanelHistory(
                  model: model,
                  sectionListMaxHeight: geometry.size.height * 0.33,
                  dispatch: dispatch,
                  selectPullRequestFilter: {
                    updateInteraction(.selectPullRequestFilter($0))
                  }
                )
              }
              .padding(AppChromeStyle.innerPadding)
              .frame(maxWidth: .infinity, alignment: .leading)
              .scrollTargetLayout()
            }
            .onScrollTargetVisibilityChange(idType: String.self) { visibleIDs in
              guard let anchor = visibleIDs.first, anchor != model.scrollAnchor else {
                return
              }
              updateInteraction(.setScrollAnchor(anchor))
            }
            .onChange(of: model.repositoryKey) { _, _ in restoreScroll(using: scrollProxy) }
            .onChange(of: model.selectedTab) { _, _ in restoreScroll(using: scrollProxy) }
            .onAppear { restoreScroll(using: scrollProxy) }
          }
        }
      }

      if model.branchPicker.identity != nil {
        VStack(spacing: 0) {
          GitPanelHeader(
            model: model,
            currentActionContext: currentActionContext,
            dispatchBranchAction: dispatchBranchAction,
            dispatchRemoteSyncAction: dispatchRemoteSyncAction,
            updateInteraction: updateInteraction
          )
          if model.showsCommitControls {
            GitPanelCommitBox(
              model: model,
              dispatch: dispatch,
              updateCommitDraft: updateCommitDraft
            )
            .padding(.horizontal, AppChromeStyle.innerPadding)
            .padding(.bottom, 10)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func restoreScroll(using proxy: ScrollViewProxy) {
    guard let anchor = model.scrollAnchor else {
      return
    }
    proxy.scrollTo(anchor, anchor: .top)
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

struct GitPanelSectionRefreshMessage: View {
  let message: String

  var body: some View {
    Text(message)
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.tertiaryText)
  }
}

struct GitPanelStatus: View {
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

struct GitPanelInlineFailureView: View {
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

      HStack(spacing: 7) {
        Spacer(minLength: 0)
        Button {
          if let request = model.request(for: "git.commit") {
            _ = dispatch(request)
          }
        } label: {
          Text("Commit")
            .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
            .padding(.horizontal, 12)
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

      }
      .padding(8)
    }
    .background(AppChromeStyle.regionRaisedFill)
    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
  }
}

struct GitPanelPREntry: View {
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

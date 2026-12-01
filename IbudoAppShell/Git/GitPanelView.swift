import AppKit
import IbudoCommands
import IbudoCore
import OSLog
import SwiftUI

struct GitPanelView: View {
  private static let signposter = OSSignposter(subsystem: "com.ibudo.app", category: "GitPanel")
  @Environment(\.gitAuthorAvatarProvider) private var avatarProvider
  @AppStorage("git.showAuthorPhotos") private var showsAuthorPhotos = true
  @State private var avatarImages: [GitAuthorAvatarSource: NSImage] = [:]
  @State private var avatarContext: GitPanelAvatarIdentity?
  @State private var diffPreview = GitSidebarDiffState()
  @State private var diffMode: DiffLaneIdentity = .unstaged
  @State private var showsFileTree = false
  @State private var hasShownHistory = false
  @State private var hasShownChanges = false
  @State private var showsHistory = true
  @State private var showsStashes = true
  @State private var showsPullRequests = true
  @State private var selectionInterval: OSSignpostIntervalState?

  private func tabAppeared(_ tab: GitPanelTab) {
    guard tab == model.selectedTab, let interval = selectionInterval else { return }
    Self.signposter.endInterval(
      "TabSelectionToAppearance", interval, "tab=\(tab.rawValue, privacy: .public)")
    selectionInterval = nil
  }

  let model: GitPanelModel
  let diffContext: GitFocusedRepoContext?
  let diffProvider: GitSidebarDiffProvider
  let sourceComments: [ComposerSourceComment]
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
    sourceComments: [ComposerSourceComment] = [],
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
    self.sourceComments = sourceComments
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
          guard tab != model.selectedTab else { return }
          if let interval = selectionInterval {
            Self.signposter.endInterval("TabSelectionToAppearance", interval, "superseded")
          }
          selectionInterval = Self.signposter.beginInterval(
            "TabSelectionToAppearance", id: Self.signposter.makeSignpostID(),
            "tab=\(tab.rawValue, privacy: .public)")
          updateInteraction(.selectTab(tab))
        }
        .ibudoContextMenu {
          [
            .action(title: "Show Author Photos", isSelected: showsAuthorPhotos) {
              showsAuthorPhotos.toggle()
            }
          ]
        }
      }

      if model.selectedTab == .changes, model.isWorkingTreeTruncated {
        GitPanelSectionRefreshMessage(message: "Git status is incomplete. Some changes may be missing.")
          .padding(10)
      }

      ZStack {
        if hasShownHistory || model.selectedTab == .history {
          GeometryReader { geometry in
            let expandedSectionCount = [showsHistory, showsStashes, showsPullRequests].filter { $0 }
              .count
            let collapsedSectionsHeight = CGFloat(3 - expandedSectionCount) * 20
            ScrollViewReader { scrollProxy in
              ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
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
                    sectionHeight: max(
                      100,
                      (geometry.size.height - 2 * AppChromeStyle.innerPadding - 58
                        - collapsedSectionsHeight)
                        / CGFloat(max(1, expandedSectionCount))),
                    showsHistory: $showsHistory, showsStashes: $showsStashes,
                    showsPullRequests: $showsPullRequests,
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
                guard model.selectedTab == .history, let anchor = visibleIDs.first,
                  anchor != model.scrollAnchor
                else {
                  return
                }
                updateInteraction(.setScrollAnchor(anchor))
              }
              .onChange(of: model.repositoryKey) { _, _ in restoreScroll(using: scrollProxy) }
              .onChange(of: model.selectedTab) { _, tab in
                if tab == .history { tabAppeared(.history) }
              }
              .onAppear {
                hasShownHistory = true
                restoreScroll(using: scrollProxy)
                tabAppeared(.history)
              }
            }
          }
          .opacity(model.selectedTab == .history ? 1 : 0)
          .allowsHitTesting(model.selectedTab == .history)
          .disabled(model.selectedTab != .history)
          .accessibilityHidden(model.selectedTab != .history)
        }
        if hasShownChanges || model.selectedTab == .changes {
          GitPanelNativeChangesList(
            model: model,
            preview: diffPreview, mode: $diffMode, showsFileTree: $showsFileTree,
            context: diffContext,
            provider: diffProvider,
            sourceComments: sourceComments,
            dispatch: dispatch,
            updateInteraction: updateInteraction
          )
          .opacity(model.selectedTab == .changes ? 1 : 0)
          .allowsHitTesting(model.selectedTab == .changes)
          .disabled(model.selectedTab != .changes)
          .accessibilityHidden(model.selectedTab != .changes)
          .onChange(of: model.selectedTab) { _, tab in
            if tab == .changes { tabAppeared(.changes) }
          }
          .onAppear {
            hasShownChanges = true
            tabAppeared(.changes)
          }
        }
      }

      if model.hasRepositorySnapshot {
        VStack(spacing: 0) {
          GitPanelHeader(
            model: model,
            currentActionContext: currentActionContext,
            dispatchBranchAction: dispatchBranchAction,
            dispatchRemoteSyncAction: dispatchRemoteSyncAction,
            updateInteraction: updateInteraction
          )
          GitPanelCommitBox(
            model: model,
            dispatch: dispatch,
            updateCommitDraft: updateCommitDraft
          )
          .padding(.horizontal, AppChromeStyle.innerPadding)
          .padding(.bottom, 7)
          Group {
            if let commit = model.latestCommit {
              GitPanelLatestCommit(commit: commit, openDiff: model.latestCommitRequest.map { request in
                { _ = dispatch(request) }
              })
            } else {
              Text(" ").font(AppChromeStyle.bodyFont(size: 10)).accessibilityHidden(true)
            }
          }
          .padding(.horizontal, AppChromeStyle.innerPadding)
          .padding(.bottom, 10)
        }
        .disabled(model.isRetargeting)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(\.gitAuthorAvatarImages,
      showsAuthorPhotos && avatarContext == diffContext.map(GitPanelAvatarIdentity.init) ? avatarImages : [:])
    .task(id: avatarRequest) {
      let request = avatarRequest
      avatarImages = [:]
      avatarContext = request.identity
      guard let context = request.context, !request.sources.isEmpty else { return }
      repeat {
        let data = await avatarProvider.load(context, request.sources)
        guard !Task.isCancelled else { return }
        avatarImages = data.compactMapValues(GitAuthorAvatar.decode)
        if avatarImages.count == Set(request.sources).count { return }
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      } while !Task.isCancelled
    }
    .onDisappear {
      diffPreview.stop()
      if let interval = selectionInterval {
        Self.signposter.endInterval("TabSelectionToAppearance", interval, "cancelled")
        selectionInterval = nil
      }
    }
  }

  private var avatarRequest: GitPanelAvatarRequest {
    guard showsAuthorPhotos, !model.isRetargeting else {
      return GitPanelAvatarRequest(context: nil, sources: [])
    }
    var sources: [GitAuthorAvatarSource] = []
    if let commit = model.latestCommit { sources.append(.commit(commit.hash, email: commit.authorEmail)) }
    if model.selectedTab == .history {
      if showsHistory {
        sources += model.historyRows.compactMap { row in
          row.commitID.map { .commit($0, email: row.authorEmail) }
        }
      }
      if showsPullRequests {
        sources += (model.pullRequests?.rows ?? []).compactMap { row in
          row.summary.author?.avatarURL.map { .image(host: row.summary.id.repositoryID.host, url: $0) }
        }
      }
    }
    return GitPanelAvatarRequest(context: diffContext, sources: sources)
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
        .buttonStyle(GitPanelButtonStyle())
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
      }
    }
    .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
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

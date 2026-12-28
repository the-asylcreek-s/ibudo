import AppKit
import IbudoCommands
import IbudoCore
import OSLog
import SwiftUI

struct GitPanelView: View {
  private static let signposter = OSSignposter(subsystem: "com.ibudo.app", category: "GitPanel")
  @Environment(\.gitAuthorAvatarProvider) private var avatarProvider
  private var showsAuthorPhotos: Bool { GitAuthorPhotosPreference.shared.showsAuthorPhotos }
  @State private var avatarImages: [GitAuthorAvatarSource: NSImage] = [:]
  @State private var avatarContext: GitPanelAvatarIdentity?
  @State private var resolvedAvatarSources: Set<GitAuthorAvatarSource> = []
  /// Shown while no repository is, or when the provider has no memory.
  @State private var ownDiffs = GitSidebarDiffs()
  @State private var showsFileTree = false
  @State private var hasShownHistory = false
  @State private var hasShownDiff = false
  @State private var showsHistory = true
  @State private var showsStashes = true
  @State private var showsPullRequests = true
  @State private var pullRequestPopovers = GitPanelPullRequestPopovers()
  @State private var selectionInterval: OSSignpostIntervalState?

  private var diffs: GitSidebarDiffs {
    diffContext.flatMap { diffProvider.memory?.diffs(for: $0) } ?? ownDiffs
  }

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
    self.updateCommitDraft = updateCommitDraft
    self.updateInteraction = updateInteraction
  }

  var body: some View {
    let diffs = self.diffs
    // Until the file list arrives nothing matches the kept diffs, and reading would drop them.
    let uncommitted = diffContext?.snapshot == nil ? ownDiffs.uncommitted : diffs.uncommitted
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
      }

      if model.selectedTab == .diff, model.isWorkingTreeTruncated {
        GitPanelSectionRefreshMessage(message: "Git status is incomplete. Some changes may be missing.")
          .padding(10)
      }

      // Above the lists, so it shows in every scope and wherever they are scrolled. The bell leaves
      // out what shows here.
      if let failure = model.inlineFailure {
        GitPanelInlineFailureView(failure: failure)
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let failure = model.branchInlineNotification {
        GitPanelInlineFailureView(failure: failure)
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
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

                  GitPanelHistory(
                    model: model,
                    sectionHeight: max(
                      100,
                      (geometry.size.height - 2 * AppChromeStyle.innerPadding - 58
                        - collapsedSectionsHeight)
                        / CGFloat(max(1, expandedSectionCount))),
                    showsHistory: $showsHistory, showsStashes: $showsStashes,
                    showsPullRequests: $showsPullRequests,
                    popovers: pullRequestPopovers,
                    workspaceTabID: model.workspaceTabID,
                    dispatch: dispatch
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
          .chromeOpacity(model.selectedTab == .history ? 1 : 0)
          .allowsHitTesting(model.selectedTab == .history)
          .disabled(model.selectedTab != .history)
          .accessibilityHidden(model.selectedTab != .history)
        }
        if hasShownDiff || model.selectedTab == .diff {
          GitPanelNativeDiffList(
            model: model,
            preview: uncommitted, captured: diffs.captured, showsFileTree: $showsFileTree,
            context: diffContext,
            provider: diffProvider,
            sourceComments: sourceComments,
            dispatch: dispatch,
            updateInteraction: updateInteraction
          )
          .chromeOpacity(model.selectedTab == .diff ? 1 : 0)
          .allowsHitTesting(model.selectedTab == .diff)
          .disabled(model.selectedTab != .diff)
          .accessibilityHidden(model.selectedTab != .diff)
          .onChange(of: model.selectedTab) { _, tab in
            if tab == .diff { tabAppeared(.diff) }
          }
          .onAppear {
            hasShownDiff = true
            tabAppeared(.diff)
          }
        }
      }

      if model.hasRepositorySnapshot {
        VStack(spacing: 0) {
          GitPanelHeader(
            model: model,
            currentActionContext: currentActionContext,
            dispatchBranchAction: dispatchBranchAction,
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
      await loadAvatars(for: avatarRequest)
    }
    // The other tab only hides the rows, which would leave their popover open.
    .onChange(of: model.selectedTab) { pullRequestPopovers.close() }
    .onDisappear {
      if let interval = selectionInterval {
        Self.signposter.endInterval("TabSelectionToAppearance", interval, "cancelled")
        selectionInterval = nil
      }
    }
  }

  /// Keeps the images already shown while the sources change, and only asks for the ones not yet
  /// answered. Failures that may pass are retried a few times.
  private func loadAvatars(for request: GitPanelAvatarRequest) async {
    if avatarContext != request.identity {
      avatarImages = [:]
      resolvedAvatarSources = []
      avatarContext = request.identity
    }
    let wanted = Set(request.sources)
    avatarImages = avatarImages.filter { wanted.contains($0.key) }
    resolvedAvatarSources.formIntersection(wanted)
    guard let context = request.context else { return }
    var seen = Set<GitAuthorAvatarSource>()
    var pending = request.sources.filter {
      avatarImages[$0] == nil && !resolvedAvatarSources.contains($0) && seen.insert($0).inserted
    }
    var retries = 0
    while !pending.isEmpty {
      let result = await avatarProvider.load(context, pending)
      guard !Task.isCancelled else { return }
      let decoded = await GitAuthorAvatar.decodeAll(result.images)
      guard !Task.isCancelled else { return }
      avatarImages.merge(decoded) { _, new in new }
      resolvedAvatarSources.formUnion(pending.filter { !result.retryable.contains($0) })
      pending = pending.filter { result.retryable.contains($0) }
      guard !pending.isEmpty, retries < Self.avatarRetryLimit else { return }
      retries += 1
      do { try await Task.sleep(for: .seconds(60)) } catch { return }
    }
  }

  private static let avatarRetryLimit = 3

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
        sources += (model.pullRequests?.rows ?? []).flatMap { row in
          let answer = pullRequestPopovers.details.answer(for: row)
          let reviewers = (answer?.reviews ?? row.summary.reviews).compactMap(\.author)
          let requested: [GitHubAuthor] = (answer?.requestedReviewers ?? []).compactMap {
            if case .user(let user) = $0 { user } else { nil }
          }
          return ([row.summary.author].compactMap { $0 } + reviewers + requested).compactMap {
            $0.avatarURL.map {
              GitAuthorAvatarSource.image(host: row.summary.id.repositoryID.host, url: $0)
            }
          }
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
        .foregroundStyle(IbudoTheme.error)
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

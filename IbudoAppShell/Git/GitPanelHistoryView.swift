import IbudoCommands
import IbudoCore
import SwiftUI

enum GitPanelStashSupplementaryItem: Equatable, Identifiable {
  case notification(GitPanelInlineFailure)
  case pending(String)
  case refresh(String)
  case empty(String)

  var id: String {
    switch self {
    case .notification: "notification"
    case .pending: "pending"
    case .refresh: "refresh"
    case .empty: "empty"
    }
  }
}

struct GitPanelHistory: View {
  let model: GitPanelModel
  let sectionHeight: CGFloat
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let popovers: GitPanelPullRequestPopovers
  let workspaceTabID: WorkspaceTabID?
  @State private var presentsStashPicker = false
  @State private var createFailure: String?
  @State private var lastLook = Date.distantPast
  @Binding var showsHistory: Bool
  @Binding var showsStashes: Bool
  @Binding var showsPullRequests: Bool

  init(
    model: GitPanelModel,
    sectionHeight: CGFloat = 260,
    showsHistory: Binding<Bool> = .constant(true),
    showsStashes: Binding<Bool> = .constant(true),
    showsPullRequests: Binding<Bool> = .constant(true),
    popovers: GitPanelPullRequestPopovers,
    workspaceTabID: WorkspaceTabID? = nil,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult
  ) {
    self._showsHistory = showsHistory
    self._showsStashes = showsStashes
    self._showsPullRequests = showsPullRequests
    self.model = model
    self.sectionHeight = sectionHeight
    self.popovers = popovers
    self.workspaceTabID = workspaceTabID
    self.dispatch = dispatch
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      historySection
        .frame(height: showsHistory ? sectionHeight : 20, alignment: .top)
      SeparatorLine(axis: .horizontal)
      stashSection
        .frame(height: showsStashes ? sectionHeight : 20, alignment: .top)
      SeparatorLine(axis: .horizontal)
      prSection
        .frame(height: showsPullRequests ? sectionHeight : 20, alignment: .top)
    }
    .sheet(isPresented: $presentsStashPicker) {
      GitStashCreatePicker(
        ownerID: model.stashPickerOwnerID,
        options: model.createStashOptions,
        isPending: model.isStashOperationPending,
        submit: submitStash,
        cancel: { presentsStashPicker = false }
      )
    }
    .onChange(of: model.stashPickerOwnerID) { _, _ in
      presentsStashPicker = false
    }
    // A refusal to open the Create sheet belongs to the repository target it was asked for.
    .onChange(of: model.pullRequests?.repositoryTargetID) { _, _ in
      createFailure = nil
    }
  }

  var stashSupplementaryItems: [GitPanelStashSupplementaryItem] {
    var items: [GitPanelStashSupplementaryItem] = []
    if let failure = model.stashInlineFailure {
      items.append(.notification(failure))
    }
    if let pendingMessage = model.stashPendingMessage {
      items.append(.pending(pendingMessage))
    }
    if let message = model.stashRefreshMessage {
      items.append(.refresh(message))
    }
    if model.stashRows.isEmpty, model.stashRefreshPhase == .idle {
      items.append(.empty("No stashes."))
    }
    return items
  }

  private var historySection: some View {
    VStack(alignment: .leading, spacing: 7) {
      sectionHeading("Recent History", count: model.historyRows.count, expanded: $showsHistory)
      if showsHistory {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 7) {
            if let message = model.historyRefreshMessage {
              GitPanelSectionRefreshMessage(message: message)
            }
            if model.historyRows.isEmpty, model.historyRefreshPhase == .idle {
              GitPanelSectionRefreshMessage(message: "No recent commits.")
            }
            historyRows
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.visible)
        .accessibilityLabel("Recent history list")
      }
    }
  }

  private var historyRows: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(model.historyRows) { row in
        Button {
          _ = dispatch(model.request(for: row))
        } label: {
          GitPanelHistoryRowView(row: row)
            .padding(.vertical, 7)
        }
        .buttonStyle(GitPanelButtonStyle())
        .id("history:\(row.id)")
      }
    }
  }

  private var stashSection: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        sectionHeading("Stashes", count: model.stashRows.count, expanded: $showsStashes)
        Spacer(minLength: 0)
        Button {
          presentsStashPicker = true
        } label: {
          Label("Create Stash", systemImage: "plus")
            .labelStyle(.iconOnly)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(GitPanelButtonStyle())
        .help("Create Stash")
        .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
        .disabled(
          model.isRetargeting || model.isStashOperationPending
            || !model.createStashOptions.contains(where: \.isAvailable)
        )
      }
      .accessibilityIdentifier("git-stashes-heading")

      if showsStashes {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 7) {
            ForEach(stashSupplementaryItems) { item in
              switch item {
              case .notification(let failure):
                GitPanelInlineFailureView(failure: failure)
                  .accessibilityIdentifier("git-stash-inline-notification")
              case .pending(let message):
                GitPanelSectionRefreshMessage(message: message)
                  .accessibilityIdentifier("git-stash-pending")
              case .refresh(let message):
                GitPanelSectionRefreshMessage(message: message)
                  .accessibilityIdentifier("git-stash-refresh")
              case .empty(let message):
                GitPanelSectionRefreshMessage(message: message)
              }
            }
            stashRows
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.visible)
        .accessibilityLabel("Stash list")
      }
    }
  }

  private var stashRows: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(model.stashRows) { row in
        Button {
          dispatch(row, actionID: "git.open_stash_diff")
        } label: {
          GitPanelStashRowView(row: row)
            .padding(.vertical, 7)
        }
        .buttonStyle(GitPanelButtonStyle())
        .ibudoContextMenu {
          [
            stashMenuItem("Apply", id: "git.apply_stash", row: row),
            stashMenuItem("Pop", id: "git.pop_stash", row: row),
            stashMenuItem("Drop", id: "git.drop_stash", row: row),
          ]
        }
        .id("stash:\(row.id)")
      }
    }
  }

  private var prSection: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 7) {
        let picks = showsPullRequests && model.pullRequests != nil
        sectionHeading(
          "Pull Requests", count: model.pullRequests?.rows.count ?? 0, showsCount: !picks,
          expanded: $showsPullRequests)
        if picks, let pullRequests = model.pullRequests {
          GitPanelPullRequestScopeMenu(model: pullRequests, dispatch: dispatch)
          Spacer(minLength: 0)
        }
        if let pullRequests = model.pullRequests {
          GitPanelPullRequestActions(
            model: pullRequests, dispatch: dispatch, createFailure: $createFailure)
        }
      }
      if showsPullRequests {
        ScrollView {
          if let pullRequests = model.pullRequests {
            GitPanelPullRequests(
              model: pullRequests, dispatch: dispatch, popovers: popovers,
              workspaceTabID: workspaceTabID, createFailure: createFailure)
          } else {
            GitPanelPREntry(title: model.prTitle, stateTitle: model.prStateTitle)
          }
        }
        .scrollIndicators(.visible)
        .accessibilityLabel("Pull request list")
      }
    }
    .onChange(of: pullRequestLook, initial: true) { previous, look in
      let request = look.request(after: previous, sinceLastLook: Date().timeIntervalSince(lastLook))
      if !look.onlyReplacesTarget(of: previous) { lastLook = Date() }
      if let request { _ = dispatch(request) }
    }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in
      lastLook = Date()
      if let request = pullRequestLook.request { _ = dispatch(request) }
    }
    .task(id: pollChecksRequest) {
      guard let request = pollChecksRequest else { return }
      while (try? await Task.sleep(for: Self.checksPollInterval)) != nil {
        _ = dispatch(request)
      }
    }
  }

  static let checksPollInterval = Duration.seconds(30)

  /// Has no request while the section is out of sight.
  private var pullRequestLook: GitPanelPullRequestLook {
    let isVisible = model.selectedTab == .history && showsPullRequests
    return GitPanelPullRequestLook(
      repositoryID: model.pullRequests?.repositoryID,
      request: isVisible ? model.pullRequests?.loadOnOpenRequest : nil)
  }

  /// Polls only while the pull request list is on screen and some of its checks can still change.
  private var pollChecksRequest: ActionRequest? {
    guard model.selectedTab == .history, showsPullRequests else { return nil }
    return model.pullRequests?.pollChecksRequest
  }

  /// Without its count the heading hugs its title, so a control can follow it.
  private func sectionHeading(
    _ title: String, count: Int, showsCount: Bool = true, expanded: Binding<Bool>
  ) -> some View {
    Button {
      ChromeMotion.animate(ChromeMotion.standard) { expanded.wrappedValue.toggle() }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "chevron.right")
          .disclosureRotation(expanded.wrappedValue)
          .frame(width: 10)
        Text(title)
        if showsCount {
          Text("\(count)")
            .foregroundStyle(AppChromeStyle.tertiaryText)
          Spacer(minLength: 0)
        }
      }
      .frame(height: 20)
      .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .textCase(.uppercase)
      .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .accessibilityLabel(title)
    .accessibilityValue(
      expanded.wrappedValue ? "Expanded, \(count) items" : "Collapsed, \(count) items")
  }

  private func stashMenuItem(
    _ title: String,
    id: ActionID,
    row: GitPanelStashRow
  ) -> IbudoMenuItem {
    .action(title: title, isEnabled: model.request(for: row, actionID: id) != nil) {
      dispatch(row, actionID: id)
    }
  }

  private func dispatch(_ row: GitPanelStashRow, actionID: ActionID) {
    guard let request = model.request(for: row, actionID: actionID) else { return }
    _ = dispatch(request)
  }

  private func submitStash(_ target: GitStashCreateTarget, _ message: String?) {
    guard let request = model.createStashRequest(target: target, message: message) else { return }
    presentsStashPicker = false
    _ = dispatch(request)
  }
}

private struct GitPanelHistoryRowView: View {
  let row: GitPanelHistoryRow

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 7) {
        Text(row.hash)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Text(row.subject)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)
      }
      HStack(spacing: 5) {
        GitAuthorAvatar(name: row.author, source: row.commitID.map { .commit($0, email: row.authorEmail) })
        Text(row.author)
        if let relativeTime = row.relativeTime {
          Text("·")
          Text(relativeTime)
        }
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .help([row.subject, row.absoluteTime].compactMap { $0 }.joined(separator: "\n"))
  }
}

private struct GitPanelStashRowView: View {
  let row: GitPanelStashRow

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 7) {
        Text(row.selector)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Text(row.subject)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)
      }
      HStack(spacing: 5) {
        if let branch = row.branch {
          Text(branch)
        }
        if row.branch != nil, row.relativeTime != nil {
          Text("·")
        }
        if let relativeTime = row.relativeTime {
          Text(relativeTime)
        }
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .help([row.subject, row.absoluteTime].compactMap { $0 }.joined(separator: "\n"))
  }
}

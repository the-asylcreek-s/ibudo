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
  let sectionListMaxHeight: CGFloat
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let selectPullRequestFilter: (GitHubPullRequestFilter) -> Void
  @State private var presentsStashPicker = false

  init(
    model: GitPanelModel, sectionListMaxHeight: CGFloat,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult,
    selectPullRequestFilter: @escaping (GitHubPullRequestFilter) -> Void = { _ in }
  ) {
    self.model = model
    self.sectionListMaxHeight = sectionListMaxHeight
    self.dispatch = dispatch
    self.selectPullRequestFilter = selectPullRequestFilter
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      historySection
      stashSection
      prSection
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
      sectionHeading("Recent History")
      if let message = model.historyRefreshMessage {
        GitPanelSectionRefreshMessage(message: message)
      }
      if model.historyRows.isEmpty, model.historyRefreshPhase == .idle {
        GitPanelSectionRefreshMessage(message: "No recent commits.")
      }
      if !model.historyRows.isEmpty {
        boundedList {
          historyRows
        }
      }
    }
  }

  private var historyRows: some View {
    VStack(alignment: .leading, spacing: 7) {
      ForEach(model.historyRows) { row in
        Button {
          _ = dispatch(model.request(for: row))
        } label: {
          GitPanelHistoryRowView(row: row)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .id("history:\(row.id)")
      }
    }
  }

  private var stashSection: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        sectionHeading("Stashes")
        Spacer(minLength: 0)
        Button {
          presentsStashPicker = true
        } label: {
          Label("Create Stash", systemImage: "plus")
            .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.plain)
        .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
        .disabled(
          model.isStashOperationPending || !model.createStashOptions.contains(where: \.isAvailable)
        )
        .pointingHandCursor()
      }
      .accessibilityIdentifier("git-stashes-heading")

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
      if !model.stashRows.isEmpty {
        boundedList {
          stashRows
        }
      }
    }
  }

  private var stashRows: some View {
    VStack(alignment: .leading, spacing: 7) {
      ForEach(model.stashRows) { row in
        Button {
          dispatch(row, actionID: "git.open_stash_diff")
        } label: {
          GitPanelStashRowView(row: row)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .contextMenu {
          stashAction("Apply", id: "git.apply_stash", row: row)
          stashAction("Pop", id: "git.pop_stash", row: row)
          stashAction("Drop", id: "git.drop_stash", row: row, role: .destructive)
        }
        .id("stash:\(row.id)")
      }
    }
  }

  private var prSection: some View {
    Group {
      if let pullRequests = model.pullRequests {
        GitPanelPullRequests(
          model: pullRequests, maxHeight: sectionListMaxHeight,
          dispatch: dispatch)
      } else {
        VStack(alignment: .leading, spacing: 7) {
          sectionHeading("PR")
          boundedList {
            GitPanelPREntry(title: model.prTitle, stateTitle: model.prStateTitle)
          }
        }
      }
    }
  }

  private func boundedList<Content: View>(
    @ViewBuilder content: () -> Content
  ) -> some View {
    ViewThatFits(in: .vertical) {
      content()
        .fixedSize(horizontal: false, vertical: true)

      ScrollView(.vertical) {
        content()
      }
    }
    .frame(maxHeight: sectionListMaxHeight, alignment: .top)
  }

  private func sectionHeading(_ title: String) -> some View {
    Text(title)
      .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .textCase(.uppercase)
  }

  private func stashAction(
    _ title: String,
    id: ActionID,
    row: GitPanelStashRow,
    role: ButtonRole? = nil
  ) -> some View {
    Button(title, role: role) {
      dispatch(row, actionID: id)
    }
    .disabled(model.request(for: row, actionID: id) == nil)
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
          .font(.system(size: 10, design: .monospaced))
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Text(row.subject)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)
      }
      HStack(spacing: 5) {
        Text(row.author)
        if let relativeTime = row.relativeTime {
          Text("·")
          Text(relativeTime)
        }
        if let absoluteTime = row.absoluteTime {
          Text("·")
          Text(absoluteTime)
        }
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}

private struct GitPanelStashRowView: View {
  let row: GitPanelStashRow

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 7) {
        Text(row.selector)
          .font(.system(size: 10, design: .monospaced))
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
        if let absoluteTime = row.absoluteTime {
          if row.branch != nil || row.relativeTime != nil {
            Text("·")
          }
          Text(absoluteTime)
        }
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}

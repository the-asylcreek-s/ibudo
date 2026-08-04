import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelPullRequests: View {
  let model: GitPanelPullRequestModel
  let maxHeight: CGFloat
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 7) {
          heading("Pull Requests")
          Spacer(minLength: 0)
          Button {
            if let request = model.syncRequest { _ = dispatch(request) }
          } label: {
            Image(systemName: "arrow.clockwise")
              .symbolEffect(.rotate, isActive: model.isRefreshing)
              .frame(width: 20, height: 20)
          }
          .buttonStyle(.plain)
          .foregroundStyle(AppChromeStyle.secondaryText)
          .disabled(model.syncRequest == nil)
          .help("Refresh pull requests")
          .accessibilityLabel("Refresh pull requests")
          .accessibilityIdentifier("github-pull-requests-sync")

          Button {
            if let request = model.createRequest { _ = dispatch(request) }
          } label: {
            Image(systemName: "plus")
              .frame(width: 20, height: 20)
          }
          .buttonStyle(.plain)
          .foregroundStyle(AppChromeStyle.secondaryText)
          .disabled(model.createRequest == nil)
          .help(model.createButtonTitle)
          .accessibilityLabel(model.createButtonTitle)
          .accessibilityIdentifier("github-create-pull-request")
        }
        filterBar
      }
      .padding(.bottom, 7)
      .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }

      if let message = model.statusMessage {
        messageView(message, id: "github-pull-requests-access-state")
      }
      if let message = model.operationMessage {
        messageView(message, id: "github-pull-requests-operation-state")
      }

      if let message = model.listMessage {
        messageView(message, id: "github-pull-requests-list-state")
      }
      if !model.rows.isEmpty {
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 7) {
            ForEach(model.rows) { row in rowView(row) }
          }
        }
        .frame(maxHeight: maxHeight, alignment: .top)
      }
    }
    .accessibilityIdentifier("github-pull-requests-section")
  }

  private var filterBar: some View {
    HStack(spacing: 7) {
      if model.showsCurrentBranchFilter {
        filterButton("current branch", selected: model.showsCurrentBranch) {
          if let request = model.filterRequest(
            model.selectedFilter, showsCurrentBranch: !model.showsCurrentBranch)
          {
            _ = dispatch(request)
          }
        }
        .padding(.trailing, 7)
        .overlay(alignment: .trailing) { SeparatorLine(axis: .vertical) }
      }

      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          ForEach(pullRequestFilters, id: \.self) { filter in
            filterButton(
              filter.rawValue,
              selected: model.selectedFilter == filter
            ) {
              if let request = model.filterRequest(filter) { _ = dispatch(request) }
            }
          }
        }
      }
      .scrollIndicators(.hidden)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .accessibilityIdentifier("github-pull-request-filter")
  }

  private var pullRequestFilters: [GitHubPullRequestFilter] {
    [.all, .open, .merged, .closed]
  }

  private func filterButton(
    _ title: String,
    selected: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title.capitalized)
        .lineLimit(1)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(
          selected ? AppChromeStyle.selectedText : AppChromeStyle.secondaryText
        )
        .background(
          selected ? AppChromeStyle.selectedTabFill : AppChromeStyle.disabledControlFill
        )
        .clipShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityValue(selected ? "Selected" : "Not selected")
  }

  private func rowView(_ row: GitPanelPullRequestRow) -> some View {
    Button {
      dispatch(row, actionID: "github.open_pull_request")
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(row.numberTitle)
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(AppChromeStyle.tertiaryText)
          Text(row.title)
            .font(AppChromeStyle.bodyFont(size: 11))
            .lineLimit(1)
          Spacer(minLength: 0)
          Text(row.stateTitle)
        }
        .foregroundStyle(AppChromeStyle.primaryText)
        HStack(spacing: 5) {
          Text("\(row.baseTitle) ← \(row.headTitle)")
          if let mergeability = row.mergeabilityTitle { Text("· \(mergeability)") }
        }
        .lineLimit(1)
        if let checkStatus = row.checkStatusTitle {
          HStack(spacing: 5) {
            Text(checkStatus)
            if let counts = row.checkCountsTitle { Text("· \(counts)") }
          }
        }
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(
      row.accessibilityIdentifier(for: "github.open_pull_request")
    )
    .contextMenu {
      if row.contextActionIDs.contains("github.checkout_pull_request") {
        action("Checkout", "github.checkout_pull_request", row)
      }
      if row.contextActionIDs.contains("github.close_pull_request") {
        action("Close", "github.close_pull_request", row, role: .destructive)
      }
      if row.contextActionIDs.contains("github.open_merge_pull_request_modal") {
        action("Merge", "github.open_merge_pull_request_modal", row)
      }
      if !row.contextActionIDs.isEmpty,
        let reason = row.unavailableReason
      {
        Divider()
        Text(reason)
      }
    }
  }

  private func action(
    _ title: String, _ actionID: ActionID, _ row: GitPanelPullRequestRow,
    role: ButtonRole? = nil
  ) -> some View {
    Button(title, role: role) { dispatch(row, actionID: actionID) }
      .accessibilityIdentifier(row.accessibilityIdentifier(for: actionID))
  }

  private func dispatch(_ row: GitPanelPullRequestRow, actionID: ActionID) {
    guard let request = model.request(for: row, actionID: actionID) else { return }
    _ = dispatch(request)
  }

  private func heading(_ title: String) -> some View {
    Text(title)
      .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .textCase(.uppercase)
  }

  private func messageView(_ message: String, id: String) -> some View {
    GitPanelSectionRefreshMessage(message: message)
      .accessibilityIdentifier(id)
  }
}

import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelPullRequests: View {
  let model: GitPanelPullRequestModel
  let maxHeight: CGFloat
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        heading("Pull Requests")
        Spacer(minLength: 0)
        Button("Sync") {
          if let request = model.syncRequest { _ = dispatch(request) }
        }
        .buttonStyle(.plain)
        .disabled(model.syncRequest == nil)
        .accessibilityIdentifier("github-pull-requests-sync")
      }
      if let message = model.statusMessage {
        messageView(message, id: "github-pull-requests-access-state")
      }
      currentBranch
      filterBar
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

  private var currentBranch: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        heading("Current Branch")
        Spacer(minLength: 0)
        if let request = model.createRequest {
          Button(model.createButtonTitle) { _ = dispatch(request) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("github-create-pull-request")
        }
      }
      if let current = model.current {
        rowView(current)
      } else if let message = model.currentMessage {
        messageView(message, id: "github-current-pull-request-state")
      }
    }
  }

  private var filterBar: some View {
    Picker(
      "Pull request filter",
      selection: Binding(
        get: { model.selectedFilter },
        set: { filter in
          if let request = model.filterRequest(filter) { _ = dispatch(request) }
        })
    ) {
      ForEach(GitHubPullRequestFilter.allCases, id: \.self) { filter in
        Text(filter.rawValue.capitalized).tag(filter)
      }
    }
    .pickerStyle(.segmented)
    .accessibilityIdentifier("github-pull-request-filter")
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
        Text("\(row.baseTitle) ← \(row.headTitle) · \(row.mergeabilityTitle)")
          .lineLimit(1)
        HStack(spacing: 5) {
          Text(row.checkStatusTitle)
          if let counts = row.checkCountsTitle { Text("· \(counts)") }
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

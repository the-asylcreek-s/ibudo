import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelPullRequests: View {
  let model: GitPanelPullRequestModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  var createFailure: String?

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 7) {
      filterBar
        .padding(.bottom, 7)
        .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }

      if let message = model.statusMessage {
        messageView(message, id: "github-pull-requests-access-state")
      }
      if let message = model.operationMessage {
        HStack {
          messageView(message, id: "github-pull-requests-operation-state")
          if model.checkoutProgress == .running, let targetID = model.repositoryTargetID {
            Button {
              _ = dispatch(
                ActionRequest(
                  id: "github.cancel_checkout", payload: ["target_id": .string(targetID)]))
            } label: {
              Text("Cancel").font(AppChromeStyle.bodyFont(size: 11))
            }
            .accessibilityIdentifier("github-cancel-checkout")
          }
        }
      }

      if let message = createFailure {
        messageView(message, id: "github-pull-requests-create-state")
      }

      if let message = model.listMessage {
        messageView(message, id: "github-pull-requests-list-state")
      }
      ForEach(model.rows) { row in rowView(row).padding(.vertical, 7) }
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
    .buttonStyle(GitPanelButtonStyle())
    .accessibilityValue(selected ? "Selected" : "Not selected")
  }

  private func rowView(_ row: GitPanelPullRequestRow) -> some View {
    Button {
      dispatch(row, actionID: "github.open_pull_request")
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(row.numberTitle)
            .font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(AppChromeStyle.tertiaryText)
          Text(row.title)
            .font(AppChromeStyle.bodyFont(size: 11))
            .lineLimit(1)
          Spacer(minLength: 0)
          Text(row.stateTitle)
        }
        .foregroundStyle(AppChromeStyle.primaryText)
        HStack(spacing: 5) {
          if let author = row.summary.author {
            GitAuthorAvatar(
              name: author.login,
              source: author.avatarURL.map {
                .image(host: row.summary.id.repositoryID.host, url: $0)
              })
            Text(author.login)
            Text("·")
          }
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
    .buttonStyle(GitPanelButtonStyle())
    .accessibilityIdentifier(
      row.accessibilityIdentifier(for: "github.open_pull_request")
    )
    .ibudoContextMenu {
      var items: [IbudoMenuItem] = []
      for item in row.contextMenuItems {
        if item.id == .openInBrowserPane, !row.contextActionIDs.isEmpty {
          items.append(.separator)
          if let reason = row.unavailableReason {
            items.append(.label(reason))
            items.append(.separator)
          }
        }
        items.append(
          .action(
            title: item.title,
            accessibilityIdentifier: row.accessibilityIdentifier(for: item.id)
          ) {
            dispatch(row, menuItemID: item.id)
          })
      }
      return items
    }
  }

  private func dispatch(_ row: GitPanelPullRequestRow, actionID: ActionID) {
    guard let request = model.request(for: row, actionID: actionID) else { return }
    _ = dispatch(request)
  }

  private func dispatch(
    _ row: GitPanelPullRequestRow, menuItemID: GitPanelPullRequestContextMenuItem.ID
  ) {
    guard let request = model.request(for: row, menuItemID: menuItemID) else { return }
    _ = dispatch(request)
  }

  private func messageView(_ message: String, id: String) -> some View {
    GitPanelSectionRefreshMessage(message: message)
      .accessibilityIdentifier(id)
  }
}

struct GitPanelPullRequestActions: View {
  let model: GitPanelPullRequestModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  var createFailure: Binding<String?> = .constant(nil)

  var body: some View {
    HStack(spacing: 7) {
      Button {
        if let request = model.syncRequest { _ = dispatch(request) }
      } label: {
        Image(systemName: "arrow.clockwise")
          .symbolEffect(.rotate, isActive: model.isRefreshing)
          .frame(width: 20, height: 20)
      }
      .buttonStyle(GitPanelButtonStyle())
      .foregroundStyle(AppChromeStyle.secondaryText)
      .disabled(model.syncRequest == nil)
      .help(model.offersRecovery ? "Refresh pull requests and recover unfinished operations" : "Refresh pull requests")
      .accessibilityLabel("Refresh pull requests")
      .accessibilityIdentifier("github-pull-requests-sync")

      Button {
        if let request = model.createRequest {
          createFailure.wrappedValue = GitPanelPullRequestModel.createFailureMessage(
            dispatch(request))
        }
      } label: {
        Image(systemName: "plus")
          .frame(width: 20, height: 20)
      }
      .buttonStyle(GitPanelButtonStyle())
      .foregroundStyle(AppChromeStyle.secondaryText)
      .disabled(model.createRequest == nil)
      .help(model.createButtonTitle)
      .accessibilityLabel(model.createButtonTitle)
      .accessibilityIdentifier("github-create-pull-request")
    }
  }
}

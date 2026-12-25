import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelPullRequests: View {
  let model: GitPanelPullRequestModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let popovers: GitPanelPullRequestPopovers
  var workspaceTabID: WorkspaceTabID?
  var createFailure: String?

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 7) {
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
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(model.rows) { row in rowView(row) }
      }
    }
    .accessibilityIdentifier("github-pull-requests-section")
  }

  private func rowView(_ row: GitPanelPullRequestRow) -> some View {
    Button {
      dispatch(row, actionID: "github.open_pull_request")
    } label: {
      GitPanelPullRequestRowContent(row: row)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    // A button reads as one element, so a finished row's state is listed beside it.
    .accessibilityRepresentation {
      VStack {
        Button(row.spokenSummary) { dispatch(row, actionID: "github.open_pull_request") }
          .accessibilityIdentifier(
            row.accessibilityIdentifier(for: "github.open_pull_request"))
        if row.bars.isEmpty {
          ForEach(row.progressLabels, id: \.self) { Text($0) }
        }
      }
    }
    .overlayPreferenceValue(GitPanelPullRequestBarsAnchor.self) { anchor in
      if let anchor {
        GeometryReader { geometry in
          let space = geometry[anchor]
          GitPanelPullRequestBarGroup(
            row: row, model: model, popovers: popovers, workspaceTabID: workspaceTabID,
            dispatch: dispatch
          )
          .frame(width: space.width, height: space.height)
          .offset(x: space.minX, y: space.minY)
        }
      }
    }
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

/// The list the section shows, picked from its heading.
struct GitPanelPullRequestScopeMenu: View {
  let model: GitPanelPullRequestModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    IbudoMenuButton(fontSize: 12, items: { items }) {
      HStack(spacing: 4) {
        Text(model.title(of: model.scope))
          .font(AppChromeStyle.bodyFont(size: 11, weight: .semibold))
          .lineLimit(1)
        Image(systemName: "chevron.up.chevron.down")
          .font(IbudoTheme.iconFont(size: 9, weight: .medium))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      .foregroundStyle(AppChromeStyle.primaryText)
      .padding(.leading, 9)
      .padding(.trailing, 7)
      .frame(height: IbudoTheme.scaled(22))
      .background(
        AppChromeStyle.selectedTabFill,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    }
    .modifier(GitPanelActionCursor())
    .accessibilityLabel("Pull request scope")
    .accessibilityValue(model.title(of: model.scope))
    .accessibilityIdentifier("github-pull-request-scope")
  }

  private var items: [IbudoMenuItem] {
    model.offeredScopes.map { scope in
      .action(title: model.title(of: scope), isSelected: scope == model.scope) {
        if let request = model.request(for: scope) { _ = dispatch(request) }
      }
    }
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

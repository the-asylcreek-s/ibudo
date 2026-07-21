import IbudoAppShell
import IbudoCommands
import IbudoCore
import SwiftUI

enum BrowserPaneActionRequestFactory {
  static func request(
    _ actionID: ActionID,
    renderRequest: PaneContentRenderRequest,
    url: String? = nil
  ) -> ActionRequest {
    var payload: [String: ActionPayload] = [
      "workspace_tab_id": .string(renderRequest.workspaceTabID.rawValue),
      "pane_id": .string(renderRequest.paneContentID.rawValue),
    ]
    if let url {
      payload["url"] = .string(url)
    }
    return ActionRequest(id: actionID, payload: payload)
  }
}

struct BrowserPaneChromeAction: Equatable, Identifiable {
  let title: String
  let systemImage: String?
  let actionID: ActionID

  var id: ActionID { actionID }

  func request(renderRequest: PaneContentRenderRequest) -> ActionRequest {
    BrowserPaneActionRequestFactory.request(actionID, renderRequest: renderRequest)
  }

  func isEnabled(
    renderRequest: PaneContentRenderRequest,
    availabilityRevision: Int,
    canDispatch: (ActionRequest) -> Bool
  ) -> Bool {
    _ = availabilityRevision
    return canDispatch(request(renderRequest: renderRequest))
  }
}

enum BrowserPaneChromeModel {
  static let primaryActions = [
    BrowserPaneChromeAction(title: "Back", systemImage: "chevron.left", actionID: "browser.back"),
    BrowserPaneChromeAction(
      title: "Forward", systemImage: "chevron.right", actionID: "browser.forward"),
    BrowserPaneChromeAction(
      title: "Reload", systemImage: "arrow.clockwise", actionID: "browser.reload"),
  ]

  static let trailingActions = [
    BrowserPaneChromeAction(title: "Copy URL", systemImage: nil, actionID: "browser.copy_url"),
    BrowserPaneChromeAction(
      title: "Focus Address Bar", systemImage: nil, actionID: "browser.focus_address_bar"),
    BrowserPaneChromeAction(
      title: "Focus WebView", systemImage: nil, actionID: "browser.focus_webview"),
    BrowserPaneChromeAction(
      title: "Open Externally", systemImage: nil, actionID: "browser.open_externally"),
  ]
}

enum BrowserPaneInteractionModel {
  static func claimPaneFocus(
    renderRequest: PaneContentRenderRequest,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(BrowserPaneActionRequestFactory.request("pane.focus", renderRequest: renderRequest))
  }
}

struct BrowserPaneChromeControls: View {
  let request: PaneContentRenderRequest
  let availabilityRevision: Int
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let canDispatch: (ActionRequest) -> Bool

  var body: some View {
    HStack(spacing: 2) {
      ForEach(BrowserPaneChromeModel.primaryActions) { action in
        button(action)
      }
    }
  }

  private func button(_ model: BrowserPaneChromeAction) -> some View {
    let action = model.request(renderRequest: request)
    return Button {
      _ = dispatch(action)
    } label: {
      Image(systemName: model.systemImage ?? "")
        .font(.system(size: 10, weight: .medium))
        .frame(width: 18, height: 18)
    }
    .buttonStyle(.plain)
    .help(model.title)
    .disabled(
      !model.isEnabled(
        renderRequest: request,
        availabilityRevision: availabilityRevision,
        canDispatch: canDispatch))
  }
}

struct BrowserPaneTrailingMenu: View {
  let request: PaneContentRenderRequest
  let availabilityRevision: Int
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let canDispatch: (ActionRequest) -> Bool

  var body: some View {
    Menu {
      ForEach(BrowserPaneChromeModel.trailingActions) { model in
        let action = model.request(renderRequest: request)
        Button(model.title) {
          _ = dispatch(action)
        }
        .disabled(
          !model.isEnabled(
            renderRequest: request,
            availabilityRevision: availabilityRevision,
            canDispatch: canDispatch))
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 10, weight: .medium))
        .frame(width: 18, height: 18)
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .frame(width: 20)
    .help("Browser Actions")
  }
}

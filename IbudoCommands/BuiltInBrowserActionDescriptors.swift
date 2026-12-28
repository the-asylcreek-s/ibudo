import Foundation
import IbudoCore

extension BuiltInActions {
  private static let browserOpenURLPayloadSchema = ActionPayloadSchema(fields: [
    "url": ActionPayloadField(.string, required: false),
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
    "profile_id": ActionPayloadField(.string, required: false),
  ])

  private static let browserPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
    "pane_id": ActionPayloadField(.string, required: false),
    "workspace_tab_id": ActionPayloadField(.string, required: false),
  ])

  static func browserDescriptors(actions: BrowserActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "browser.open_url",
        title: "New Browser Pane in Current Slot",
        keywords: ["url"],
        category: .browser,
        context: .workspaceTab,
        payloadSchema: browserOpenURLPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.openURLAvailability,
        asyncHandler: actions.openURLAsync,
        handler: { request, context, _ in actions.openURL(request, context) }
      ),
      browserPaneDescriptor(
        id: "browser.back", title: "Back", sideEffects: [.mutatesSession], actions: actions),
      browserPaneDescriptor(
        id: "browser.forward", title: "Forward", sideEffects: [.mutatesSession],
        actions: actions),
      browserPaneDescriptor(
        id: "browser.reload", title: "Reload", sideEffects: [.mutatesSession], actions: actions),
      browserPaneDescriptor(
        id: "browser.copy_url", title: "Copy URL", sideEffects: [.mutatesExternalState],
        actions: actions),
      browserPaneDescriptor(
        id: "browser.open_externally", title: "Open Externally",
        sideEffects: [.mutatesExternalState], actions: actions),
      browserPaneDescriptor(
        id: "browser.focus_webview", title: "Focus Web Page", keywords: ["webview"],
        actions: actions),
      browserPaneDescriptor(
        id: "browser.focus_address_bar", title: "Focus Address Bar", actions: actions),
    ]
  }

  private static func browserPaneDescriptor(
    id: ActionID,
    title: String,
    keywords: [String] = [],
    sideEffects: ActionSideEffects = [],
    actions: BrowserActionHandlers
  ) -> ActionDescriptor {
    descriptor(
      id: id,
      title: title,
      keywords: keywords,
      category: .browser,
      context: .browserPane,
      payloadSchema: browserPaneTargetPayloadSchema,
      sideEffects: sideEffects,
      availability: actions.paneActionAvailability,
      handler: { request, context, _ in actions.paneAction(request, context) }
    )
  }
}

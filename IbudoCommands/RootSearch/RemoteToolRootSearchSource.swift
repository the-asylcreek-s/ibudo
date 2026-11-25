import Foundation
import IbudoCore

public struct RemoteToolRootSearchSource: Sendable {
  private let endpoint: GitRepositoryEndpoint?
  private let paneKind: PaneKind
  private let scopePayload: [String: ActionPayload]

  public init(
    endpoint: GitRepositoryEndpoint? = nil, paneKind: PaneKind = .sshTerminal,
    scopePayload: [String: ActionPayload] = [:]
  ) {
    self.endpoint = endpoint
    self.paneKind = paneKind
    self.scopePayload = scopePayload
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard let snapshot = RemoteToolActions.snapshot(in: context.capturedActionContext, paneKind: paneKind) else {
      return []
    }
    let scope =
      endpoint.map { RootSearchRow.usageScope(for: $0) }
      ?? "session:\(snapshot.address.remoteCapabilitySessionID)"
    return snapshot.registrations.flatMap { registration -> [RootSearchRow] in
      switch registration.address.toolKind {
      case .tmux:
        guard registration.capabilities.contains("tmux.select") else { return [] }
        return (registration.tmux?.targets ?? []).map { target in
          row(
            registration: registration, scope: scope,
            suffix: "\(target.kind.rawValue):\(target.id)",
            title: "Switch to tmux \(target.kind.rawValue): \(target.name)",
            subtitle: "Remote · \(target.subtitle ?? target.kind.rawValue.capitalized)",
            primaryTitle: "Switch",
            actionID: RemoteToolActions.selectTmux,
            payload: [
              "target_kind": .string(target.kind.rawValue), "target_id": .string(target.id),
            ])
        }
      case .nvim:
        guard registration.capabilities.contains("nvim.open") else { return [] }
        let paths = Set(registration.buffers + [registration.currentFile].compactMap { $0 })
        return paths.filter { $0.hasPrefix("/") && $0 != "/" }.sorted().map { path in
          let separator = path.lastIndex(of: "/")!
          let parent = separator == path.startIndex ? "/" : String(path[..<separator])
          return row(
            registration: registration, scope: scope, suffix: path,
            title: String(path[path.index(after: separator)...]),
            subtitle: "Remote · \(parent)", primaryTitle: "Open in nvim - Current Window",
            actionID: RemoteToolActions.openNvim, payload: ["remote_path": .string(path)],
            searchableText: "remote neovim nvim \(path)")
        }
      }
    }
  }

  private func nvimSplitAction(
    _ title: String, mode: RemoteNvimOpenMode,
    payload: [String: ActionPayload]
  ) -> RootSearchAction {
    var payload = payload
    payload["open_mode"] = .string(mode.rawValue)
    return RootSearchAction(
      title: title, actionID: RemoteToolActions.openNvim,
      payload: payload, enabled: true)
  }

  private func row(
    registration: RemoteToolRegistration, scope: String, suffix: String, title: String,
    subtitle: String = "Remote tool", primaryTitle: String = "Select",
    actionID: ActionID, payload: [String: ActionPayload], searchableText: String? = nil
  ) -> RootSearchRow {
    var payload = payload.merging(scopePayload) { value, _ in value }
    payload["registration_id"] = .string(registration.registrationID)
    return RootSearchRow(
      id: "remote-tool:\(registration.registrationID):\(suffix)", kind: .action,
      title: title, subtitle: subtitle, category: ActionCategory.terminal.rawValue,
      typeLabel: RootSearchResultKind.action.typeLabel, actionID: nil, context: .terminalPane,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(
        title: primaryTitle, actionID: actionID, payload: payload, enabled: true),
      secondaryActions: actionID == RemoteToolActions.openNvim
        ? [
          nvimSplitAction("Open in nvim - Vertical Split", mode: .verticalSplit, payload: payload),
          nvimSplitAction(
            "Open in nvim - Horizontal Split", mode: .horizontalSplit, payload: payload),
        ] : [], searchableText: searchableText ?? title,
      usageID: RootSearchRow.itemUsageID(
        "remote-tool", scope, registration.address.toolKind.rawValue,
        registration.address.toolKind == .tmux
          ? registration.tmux?.serverID ?? registration.address.toolInstanceID : "",
        suffix))
  }
}

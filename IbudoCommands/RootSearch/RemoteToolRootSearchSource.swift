import Foundation
import IbudoCore

public struct RemoteToolRootSearchSource: Sendable {
  private let endpoint: GitRepositoryEndpoint?
  private let paneKind: PaneKind
  private let scopePayload: [String: ActionPayload]
  private let isRemote: Bool

  public init(
    endpoint: GitRepositoryEndpoint? = nil, paneKind: PaneKind = .sshTerminal,
    scopePayload: [String: ActionPayload] = [:], isRemote: Bool = true
  ) {
    self.endpoint = endpoint
    self.paneKind = paneKind
    self.scopePayload = scopePayload
    self.isRemote = isRemote
  }

  private func subtitle(_ detail: String) -> String {
    isRemote ? "Remote · \(detail)" : detail
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard let snapshot = RemoteToolActions.snapshot(in: context.capturedActionContext, paneKind: paneKind) else {
      return []
    }
    let scope =
      endpoint.map { RootSearchRow.usageScope(for: $0) }
      ?? "session:\(snapshot.address.remoteCapabilitySessionID)"
    // Two Neovims with one file open would give two rows with the file's ID; the first keeps it.
    var bufferPaths = Set<String>()
    return snapshot.registrations.flatMap { registration -> [RootSearchRow] in
      switch registration.address.toolKind {
      case .tmux:
        guard registration.capabilities.contains("tmux.select") else { return [] }
        return (registration.tmux?.targets ?? []).map { target in
          row(
            registration: registration, scope: scope,
            suffix: "\(target.kind.rawValue):\(target.id)",
            title: "Switch to tmux \(target.kind.rawValue): \(target.name)",
            subtitle: subtitle(target.subtitle ?? target.kind.rawValue.capitalized),
            actionID: RemoteToolActions.selectTmux,
            payload: [
              "target_kind": .string(target.kind.rawValue), "target_id": .string(target.id),
            ])
        }
      case .nvim:
        guard registration.capabilities.contains("nvim.open") else { return [] }
        let paths = Set(registration.buffers + [registration.currentFile].compactMap { $0 })
        let newPaths = paths.filter {
          $0.hasPrefix("/") && $0 != "/"
            && bufferPaths.insert(RootSearchRow.comparableFilePath($0)).inserted
        }
        return newPaths.sorted().map { path in
          let separator = path.lastIndex(of: "/")!
          let parent = separator == path.startIndex ? "/" : String(path[..<separator])
          return row(
            registration: registration, scope: scope, suffix: path,
            title: String(path[path.index(after: separator)...]),
            subtitle: subtitle(parent),
            actionID: RemoteToolActions.openNvim, payload: ["remote_path": .string(path)],
            searchableText: (isRemote ? "remote " : "") + "neovim nvim \(path)")
        }
      }
    }
  }

  private static func nvimAction(
    _ title: String, mode: RemoteNvimOpenMode,
    payload: [String: ActionPayload]
  ) -> RootSearchAction {
    var payload = payload
    payload["open_mode"] = .string(mode.rawValue)
    return RootSearchAction(
      title: title, actionID: RemoteToolActions.openNvim,
      payload: payload, enabled: true)
  }

  public static func nvimOpenActions(payload: [String: ActionPayload])
    -> (primary: RootSearchAction, splits: [RootSearchAction])
  {
    (
      nvimAction("Open in nvim - Current Window", mode: .currentWindow, payload: payload),
      [
        nvimAction("Open in nvim - Vertical Split", mode: .verticalSplit, payload: payload),
        nvimAction("Open in nvim - Horizontal Split", mode: .horizontalSplit, payload: payload),
      ]
    )
  }

  private func row(
    registration: RemoteToolRegistration, scope: String, suffix: String, title: String,
    subtitle: String,
    actionID: ActionID, payload: [String: ActionPayload], searchableText: String? = nil
  ) -> RootSearchRow {
    var payload = payload.merging(scopePayload) { value, _ in value }
    payload["registration_id"] = .string(registration.registrationID)
    let nvimActions = actionID == RemoteToolActions.openNvim
      ? Self.nvimOpenActions(payload: payload) : nil
    let kind: RootSearchResultKind = nvimActions == nil ? .action : .file
    // A buffer is the open file's row, so it shares the ID of the file's indexed row.
    let id =
      nvimActions == nil
      ? "remote-tool:\(registration.registrationID):\(suffix)" : RootSearchRow.fileRowID(path: suffix)
    return RootSearchRow(
      id: id, kind: kind,
      title: title, subtitle: subtitle, category: ActionCategory.terminal.rawValue,
      typeLabel: kind.typeLabel, actionID: nil, context: .terminalPane,
      primaryAction: nvimActions?.primary ?? RootSearchAction(
        title: "Switch", actionID: actionID, payload: payload, enabled: true),
      secondaryActions: nvimActions?.splits ?? [], searchableText: searchableText ?? title,
      usageID: RootSearchRow.itemUsageID(
        "remote-tool", scope, registration.address.toolKind.rawValue,
        registration.address.toolKind == .tmux
          ? registration.tmux?.serverID ?? registration.address.toolInstanceID : "",
        suffix))
  }
}

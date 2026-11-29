import Foundation
import IbudoCore

public enum RemoteToolActions {
  public static let selectTmux: ActionID = "tool.remote.tmux.select"
  public static let openNvim: ActionID = "tool.remote.nvim.open"
  public static let unavailable = ActionUnavailable(
    reason: "Remote tool context is unavailable or stale.",
    diagnosticCode: "remote_tool_unavailable")

  public static func descriptors(
    perform: @escaping @MainActor @Sendable (RemoteToolActionRequest) async throws -> Void
  ) -> [ActionDescriptor] {
    descriptors(paneKinds: [.sshTerminal], scopeFields: [:]) { _, action in
      try await perform(action)
    }
  }

  public static func descriptors(
    paneKinds: [PaneKind], scopeFields: [String: ActionPayloadField],
    perform: @escaping @MainActor @Sendable (ActionRequest, RemoteToolActionRequest) async throws -> Void
  ) -> [ActionDescriptor] {
    [(selectTmux, "Switch Remote Tmux Target"), (openNvim, "Open Remote File in Neovim")].map {
      id, title in
      ActionDescriptor(
        id: id, title: title, category: .terminal, context: .terminalPane,
        payloadSchema: ActionPayloadSchema(fields: [
          "registration_id": ActionPayloadField(.string),
          "target_kind": ActionPayloadField(.string, required: false),
          "target_id": ActionPayloadField(.string, required: false),
          "remote_path": ActionPayloadField(.string, required: false),
          "open_mode": ActionPayloadField(.string, required: false),
        ].merging(scopeFields) { field, _ in field }),
        sideEffects: [.mutatesExternalState], requiresConfirmation: false, recordsActivity: false,
        availability: { request, context in
          paneKinds.contains { action(request, context: context, paneKind: $0) != nil }
            ? .available : .unavailable(unavailable)
        },
        asyncHandler: { request, context, _, _ in
          guard let action = paneKinds.lazy.compactMap({ action(request, context: context, paneKind: $0) }).first
          else {
            return .unavailable(unavailable)
          }
          do {
            try await perform(request, action)
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          } catch {
            return .unavailable(unavailable)
          }
        },
        handler: { _, _, _ in .unavailable(unavailable) }
      )
    }
  }

  public static func refreshedContext(
    for request: ActionRequest,
    captured: ActionContextSnapshot,
    current: ActionContextSnapshot,
    now: Date = Date()
  ) -> ActionContextSnapshot? {
    let resolved =
      captured.commandDeliveryTargetPane?.resolvedTerminalContext
      ?? captured.lastTerminalLikePane?.resolvedTerminalContext
    guard let capturedAt = resolved?.resolvedAt,
      let capturedAction = action(request, context: captured, now: capturedAt),
      let currentAction = action(request, context: current, now: now),
      capturedAction == currentAction
    else { return nil }
    return current
  }

  public static func snapshot(
    in context: ActionContextSnapshot, now: Date = Date(), paneKind: PaneKind = .sshTerminal
  ) -> RemoteToolProviderSnapshot? {
    let resolved =
      context.commandDeliveryTargetPane?.resolvedTerminalContext
      ?? context.lastTerminalLikePane?.resolvedTerminalContext
    guard resolved?.paneKind == paneKind,
      let snapshot = resolved?.remoteTools,
      snapshot.address.paneContentID == resolved?.paneContentID.rawValue,
      snapshot.isFresh(at: now)
    else { return nil }
    return snapshot
  }

  public static func action(
    _ request: ActionRequest, context: ActionContextSnapshot,
    now: Date = Date(), paneKind: PaneKind = .sshTerminal
  ) -> RemoteToolActionRequest? {
    guard let snapshot = snapshot(in: context, now: now, paneKind: paneKind),
      case .string(let registrationID) = request.payload["registration_id"],
      let registration = snapshot.registrations.first(where: { $0.registrationID == registrationID }
      ),
      registration.address.session == snapshot.address
    else { return nil }
    switch request.id {
    case selectTmux:
      guard registration.address.toolKind == .tmux,
        registration.capabilities.contains("tmux.select"),
        request.payload["remote_path"] == nil, request.payload["open_mode"] == nil,
        case .string(let kindValue) = request.payload["target_kind"],
        let kind = RemoteTmuxTargetKind(rawValue: kindValue),
        case .string(let targetID) = request.payload["target_id"],
        registration.tmux?.targets.contains(where: { $0.kind == kind && $0.id == targetID }) == true
      else { return nil }
      return RemoteToolActionRequest(
        registration: registration, method: .selectTmux,
        targetKind: kind, targetID: targetID)
    case openNvim:
      guard registration.address.toolKind == .nvim,
        registration.capabilities.contains("nvim.open"),
        request.payload["target_kind"] == nil, request.payload["target_id"] == nil,
        case .string(let path) = request.payload["remote_path"],
        path.hasPrefix("/"), path != "/",
        paneKind == .terminal || path == registration.currentFile || registration.buffers.contains(path)
      else { return nil }
      let mode: RemoteNvimOpenMode
      if let payload = request.payload["open_mode"] {
        guard case .string(let value) = payload, let parsed = RemoteNvimOpenMode(rawValue: value)
        else { return nil }
        mode = parsed
      } else {
        mode = .currentWindow
      }
      return RemoteToolActionRequest(
        registration: registration, method: .openNvim,
        absoluteRemotePath: path, openMode: mode)
    default:
      return nil
    }
  }
}

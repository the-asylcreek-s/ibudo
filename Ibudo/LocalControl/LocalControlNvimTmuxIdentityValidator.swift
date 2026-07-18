import Foundation
import IbudoCommands
import IbudoCore

enum LocalControlNvimTmuxIdentityValidationFailure: String, Error {
  case malformed = "nvim_tmux_identity_malformed"
  case routeUnavailable = "nvim_tmux_route_unavailable"
  case serverMismatch = "nvim_tmux_server_mismatch"
  case proofMismatch = "nvim_tmux_proof_mismatch"
  case paneMissing = "nvim_tmux_pane_missing"
  case ambiguous = "nvim_surface_ambiguous"
}

enum LocalControlNvimTmuxPaneProbe {
  static let maximumOutputByteCount = 64

  static func argv(for identity: NvimTmuxTerminalSurfaceIdentity) -> [String] {
    [
      "-S", identity.socketPath,
      "display-message", "-p", "-t", identity.tmuxPaneID, "#{pid}|#{pane_id}",
    ]
  }

  static func validationFailure(
    _ output: String,
    identity: NvimTmuxTerminalSurfaceIdentity
  ) -> LocalControlNvimTmuxIdentityValidationFailure? {
    guard !output.isEmpty, output.utf8.count <= maximumOutputByteCount else {
      return .paneMissing
    }
    let row = output.hasSuffix("\n") ? output.dropLast() : output[...]
    guard !row.isEmpty,
      !row.contains("\n"),
      !row.contains("\r"),
      row.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) })
    else {
      return .paneMissing
    }
    let fields = row.split(separator: "|", omittingEmptySubsequences: false)
    guard fields.count == 2,
      !fields[0].isEmpty,
      fields[0].allSatisfy({ $0.isASCII && $0.isNumber }),
      let serverPID = Int(fields[0]),
      serverPID > 0
    else {
      return .paneMissing
    }
    guard serverPID == identity.serverPID else {
      return .serverMismatch
    }
    return fields[1] == identity.tmuxPaneID ? nil : .paneMissing
  }
}

@MainActor
struct LocalControlNvimTmuxIdentityValidator {
  var currentRoute: @MainActor (PaneContentID) -> TmuxTerminalIdentityHint? = { _ in nil }
  var paneValidationFailure:
    @MainActor (NvimTmuxTerminalSurfaceIdentity, PaneContentID) async
      -> LocalControlNvimTmuxIdentityValidationFailure? = {
        _, _ in .paneMissing
      }

  func validate(
    _ payload: LocalControlTmuxIdentityPayload,
    for paneID: PaneContentID
  ) async -> Result<NvimTerminalSurfaceIdentity, LocalControlNvimTmuxIdentityValidationFailure> {
    guard let identity = normalizedIdentity(from: payload) else {
      return .failure(.malformed)
    }
    guard let route = currentRoute(paneID) else {
      return .failure(.routeUnavailable)
    }
    guard route.socketPath == identity.socketPath, route.serverPID == identity.serverPID else {
      return .failure(.serverMismatch)
    }
    guard
      route.focusedTerminalProofSource == payload.proofSource,
      route.focusedTerminalProofValue == payload.proofValue
    else {
      return .failure(.proofMismatch)
    }
    if let failure = await paneValidationFailure(identity, paneID) {
      return .failure(failure)
    }
    guard let currentRoute = currentRoute(paneID) else {
      return .failure(.routeUnavailable)
    }
    guard
      currentRoute.socketPath == identity.socketPath,
      currentRoute.serverPID == identity.serverPID
    else {
      return .failure(.serverMismatch)
    }
    guard
      currentRoute.focusedTerminalProofSource == payload.proofSource,
      currentRoute.focusedTerminalProofValue == payload.proofValue
    else {
      return .failure(.proofMismatch)
    }
    return .success(.tmux(identity))
  }

  private func normalizedIdentity(
    from payload: LocalControlTmuxIdentityPayload
  ) -> NvimTmuxTerminalSurfaceIdentity? {
    let socketPath: String
    let serverPID: Int
    if let tmux = payload.tmux {
      let fields = tmux.split(separator: ",", omittingEmptySubsequences: false)
      guard (2...3).contains(fields.count), fields[0].hasPrefix("/"),
        let parsedPID = Int(fields[1])
      else {
        return nil
      }
      socketPath = String(fields[0])
      serverPID = parsedPID
    } else if let explicitSocketPath = payload.socketPath,
      let explicitServerPID = payload.serverPID
    {
      socketPath = explicitSocketPath
      serverPID = explicitServerPID
    } else {
      return nil
    }
    guard socketPath.hasPrefix("/"), serverPID > 0, Self.isTmuxPaneID(payload.tmuxPane) else {
      return nil
    }
    return NvimTmuxTerminalSurfaceIdentity(
      socketPath: socketPath,
      serverPID: serverPID,
      tmuxPaneID: payload.tmuxPane
    )
  }

  private static func isTmuxPaneID(_ value: String) -> Bool {
    value.first == "%"
      && !value.dropFirst().isEmpty
      && value.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
  }

}

extension NvimTerminalSurfaceIdentity {
  var tmuxPaneID: String? {
    guard case .tmux(let identity) = self else {
      return nil
    }
    return identity.tmuxPaneID
  }
}

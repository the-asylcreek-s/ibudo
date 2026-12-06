import Foundation
import IbudoCore

public enum BrowserActionResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public struct BrowserOpenURLActionRequest: Equatable, Sendable {
  public let actionID: ActionID
  public let rawURL: String?
  public let workspaceTabID: WorkspaceTabID?
  public let paneID: PaneContentID?
  public let profileID: BrowserProfileID?

  public init(
    actionID: ActionID,
    rawURL: String? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneID: PaneContentID? = nil,
    profileID: BrowserProfileID? = nil
  ) {
    self.actionID = actionID
    self.rawURL = rawURL
    self.workspaceTabID = workspaceTabID
    self.paneID = paneID
    self.profileID = profileID
  }
}

public struct BrowserPaneActionRequest: Equatable, Sendable {
  public let actionID: ActionID
  public let workspaceTabID: WorkspaceTabID?
  public let paneID: PaneContentID?

  public init(
    actionID: ActionID,
    workspaceTabID: WorkspaceTabID? = nil,
    paneID: PaneContentID? = nil
  ) {
    self.actionID = actionID
    self.workspaceTabID = workspaceTabID
    self.paneID = paneID
  }
}

public struct BrowserActionHandlers: Sendable {
  public let openURLAvailability: ActionAvailabilityEvaluator
  public let openURL: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  /// Waits for a new pane to open, so a refusal reaches the caller.
  public let openURLAsync: AsyncActionHandler?
  public let paneActionAvailability: ActionAvailabilityEvaluator
  public let paneAction: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openURL:
      @escaping @MainActor @Sendable (BrowserOpenURLActionRequest, ActionContextSnapshot) ->
      BrowserActionResult,
    openURLAsync:
      (@MainActor @Sendable (BrowserOpenURLActionRequest, ActionContextSnapshot) async ->
        BrowserActionResult)? = nil,
    paneActionAvailability:
      @escaping @Sendable (BrowserPaneActionRequest, ActionContextSnapshot) -> ActionAvailability =
      {
        _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Browser runtime is not available.",
            diagnosticCode: "missing_browser_runtime"
          ))
      },
    paneAction:
      @escaping @MainActor @Sendable (BrowserPaneActionRequest, ActionContextSnapshot) ->
      BrowserActionResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Browser runtime is not available.",
            diagnosticCode: "missing_browser_runtime"
          ))
      }
  ) {
    openURLAvailability = availability
    self.openURL = { request, context in
      do {
        let openRequest = try Self.openURLRequest(from: request)
        guard Thread.isMainThread else {
          return .failed(
            Self.failure(
              request.id,
              "Browser actions must run on the main thread.",
              "browser_off_main_thread"
            ))
        }
        return Self.dispatch(
          request.id,
          MainActor.assumeIsolated { openURL(openRequest, context) }
        )
      } catch {
        return .failed(
          Self.failure(
            request.id,
            "Browser URL payload is invalid.",
            "invalid_browser_open_url_payload"
          ))
      }
    }
    self.openURLAsync = openURLAsync.map { open -> AsyncActionHandler in
      { @MainActor @Sendable request, context, _, _ in
        do {
          let openRequest = try Self.openURLRequest(from: request)
          return Self.dispatch(request.id, await open(openRequest, context))
        } catch {
          return .failed(
            Self.failure(
              request.id, "Browser URL payload is invalid.", "invalid_browser_open_url_payload"))
        }
      }
    }
    self.paneActionAvailability = { request, context in
      do {
        return paneActionAvailability(try Self.paneActionRequest(from: request), context)
      } catch {
        return .unavailable(Self.invalidPaneActionPayload())
      }
    }
    self.paneAction = { request, context in
      do {
        let paneRequest = try Self.paneActionRequest(from: request)
        guard Thread.isMainThread else {
          return .failed(
            Self.failure(
              request.id,
              "Browser actions must run on the main thread.",
              "browser_off_main_thread"
            ))
        }
        return Self.dispatch(
          request.id,
          MainActor.assumeIsolated { paneAction(paneRequest, context) }
        )
      } catch {
        return .failed(
          Self.failure(
            request.id,
            "Browser pane action payload is invalid.",
            "invalid_browser_pane_action_payload"
          ))
      }
    }
  }

  public static let unavailable = BrowserActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    openURL: { _, _ in .unavailable(unavailableRuntime()) }
  )

  private static let paneActionIDs: Set<ActionID> = [
    "browser.back",
    "browser.forward",
    "browser.reload",
    "browser.copy_url",
    "browser.open_externally",
    "browser.focus_webview",
    "browser.focus_address_bar",
  ]

  private static func paneActionRequest(from request: ActionRequest) throws
    -> BrowserPaneActionRequest
  {
    guard paneActionIDs.contains(request.id) else {
      throw BrowserActionPayloadError.invalid
    }
    return BrowserPaneActionRequest(
      actionID: request.id,
      workspaceTabID: try optionalStringPayload("workspace_tab_id", from: request).map {
        WorkspaceTabID($0)
      },
      paneID: try optionalStringPayload("pane_id", from: request).map { PaneContentID($0) }
    )
  }

  private static func openURLRequest(from request: ActionRequest) throws
    -> BrowserOpenURLActionRequest
  {
    let rawURL: String?
    switch request.payload["url"] {
    case .string(let value):
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        throw BrowserActionPayloadError.invalid
      }
      rawURL = value
    case nil:
      rawURL = nil
    default:
      throw BrowserActionPayloadError.invalid
    }

    let workspaceTabID = try optionalStringPayload("workspace_tab_id", from: request).map {
      WorkspaceTabID($0)
    }
    let paneID = try optionalStringPayload("pane_id", from: request).map {
      PaneContentID($0)
    }
    let profileID = try optionalStringPayload("profile_id", from: request).map {
      try BrowserProfileID($0)
    }

    return BrowserOpenURLActionRequest(
      actionID: request.id,
      rawURL: rawURL,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      profileID: profileID
    )
  }

  private static func optionalStringPayload(
    _ key: String,
    from request: ActionRequest
  ) throws -> String? {
    switch request.payload[key] {
    case .string(let value):
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        throw BrowserActionPayloadError.invalid
      }
      return trimmed
    case nil:
      return nil
    default:
      throw BrowserActionPayloadError.invalid
    }
  }

  private static func dispatch(
    _ actionID: ActionID,
    _ result: BrowserActionResult
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      .unavailable(unavailable)
    case .failed(let failure):
      .failed(failure)
    }
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Browser runtime is not available.",
      diagnosticCode: "missing_browser_runtime"
    )
  }

  private static func invalidPaneActionPayload() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Browser pane action payload is invalid.",
      diagnosticCode: "invalid_browser_pane_action_payload"
    )
  }

  private static func failure(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .browser,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}

private enum BrowserActionPayloadError: Error {
  case invalid
}

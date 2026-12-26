import Foundation
import IbudoCore

public struct GitHubActionHandlers: Sendable {
  public typealias Presentation =
    @MainActor @Sendable (String, ActionContextSnapshot) -> GitActionResult
  public typealias OpenPullRequest =
    @MainActor @Sendable (
      String, WebLinkDestination?, ActionContextSnapshot
    ) -> GitActionResult
  public typealias AsyncPresentation =
    @MainActor @Sendable (String, ActionContextSnapshot) async -> GitActionResult
  public typealias Refresh =
    @MainActor @Sendable (String, ActionContextSnapshot) async -> GitActionResult
  public typealias SelectList =
    @MainActor @Sendable (
      _ targetID: String, GitHubPullRequestFilter, _ currentBranch: Bool,
      _ onlyUnsettled: Bool, ActionContextSnapshot
    ) async -> GitActionResult
  public typealias FormMutation =
    @MainActor @Sendable (String, String, ActionContextSnapshot) async -> GitActionResult
  public typealias ConfirmedMutation =
    @MainActor @Sendable (
      String, ActionDispatchConfirmation, ActionContextSnapshot
    ) async -> ActionDispatchResult
  public typealias MergeMutation =
    @MainActor @Sendable (
      String, String, ActionDispatchConfirmation, ActionContextSnapshot
    ) async -> ActionDispatchResult

  public let availability: ActionAvailabilityEvaluator
  public let refreshPullRequests: AsyncActionHandler
  public let selectPullRequestList: AsyncActionHandler
  public let openCreatePullRequestModal: ActionHandler
  public let createPullRequest: AsyncActionHandler
  public let openPullRequest: ActionHandler
  public let copyPullRequestURL: ActionHandler
  public let cancelCheckout: AsyncActionHandler
  public let checkoutPullRequest: AsyncActionHandler
  public let closePullRequest: AsyncActionHandler
  public let openMergePullRequestModal: AsyncActionHandler
  public let mergePullRequest: AsyncActionHandler

  public init(
    availability: @escaping ActionAvailabilityEvaluator = Self.baseAvailability,
    refreshPullRequests: @escaping Refresh = { _, _ in .unavailable(unavailableRuntime()) },
    selectPullRequestList: @escaping SelectList = {
      _, _, _, _, _ in .unavailable(unavailableRuntime())
    },
    openCreatePullRequestModal: @escaping Presentation = {
      _, _ in .unavailable(unavailableRuntime())
    },
    createPullRequest: @escaping FormMutation = {
      _, _, _ in .unavailable(unavailableRuntime())
    },
    openPullRequest: @escaping OpenPullRequest = {
      _, _, _ in .unavailable(unavailableRuntime())
    },
    copyPullRequestURL: @escaping Presentation = {
      _, _ in .unavailable(unavailableRuntime())
    },
    checkoutPullRequest: @escaping ConfirmedMutation = {
      _, _, _ in .unavailable(unavailableRuntime())
    },
    cancelCheckout: @escaping AsyncPresentation = { _, _ in .unavailable(unavailableRuntime()) },
    closePullRequest: @escaping ConfirmedMutation = {
      _, _, _ in .unavailable(unavailableRuntime())
    },
    openMergePullRequestModal: @escaping AsyncPresentation = {
      _, _ in .unavailable(unavailableRuntime())
    },
    mergePullRequest: @escaping MergeMutation = {
      _, _, _, _ in .unavailable(unavailableRuntime())
    }
  ) {
    let resolvedAvailability = Self.combinedAvailability(availability)
    self.availability = resolvedAvailability
    self.refreshPullRequests = Self.refreshAction(resolvedAvailability, refreshPullRequests)
    self.selectPullRequestList = Self.selectListAction(
      resolvedAvailability, selectPullRequestList)
    self.openCreatePullRequestModal = Self.presentationAction(
      resolvedAvailability, openCreatePullRequestModal)
    self.createPullRequest = Self.formAction(resolvedAvailability, createPullRequest)
    self.openPullRequest = Self.openPullRequestAction(resolvedAvailability, openPullRequest)
    self.copyPullRequestURL = Self.presentationAction(
      resolvedAvailability, copyPullRequestURL)
    self.cancelCheckout = Self.asyncPresentationAction(resolvedAvailability, cancelCheckout)
    self.checkoutPullRequest = Self.confirmedAction(resolvedAvailability, checkoutPullRequest)
    self.closePullRequest = Self.confirmedAction(resolvedAvailability, closePullRequest)
    self.openMergePullRequestModal = Self.asyncPresentationAction(
      resolvedAvailability, openMergePullRequestModal)
    self.mergePullRequest = Self.mergeAction(resolvedAvailability, mergePullRequest)
  }

  public static let unavailable = GitHubActionHandlers(
    availability: { request, context in
      switch baseAvailability(request, context) {
      case .available: .unavailable(unavailableRuntime())
      case .unavailable(let unavailable): .unavailable(unavailable)
      case .hidden(let unavailable): .hidden(unavailable)
      }
    })

  public static let baseAvailability: ActionAvailabilityEvaluator = { request, context in
    guard stringPayload("target_id", request) != nil else {
      return .unavailable(missingTarget())
    }
    return .available
  }

  public static func missingTarget() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The GitHub action target is missing or invalid.",
      diagnosticCode: "missing_github_target")
  }

  public static func missingForm() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The GitHub form submission is missing or invalid.",
      diagnosticCode: "missing_github_form")
  }

  public static func missingConfirmation() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The GitHub confirmation is missing or invalid.",
      diagnosticCode: "missing_github_confirmation")
  }

  public static func remoteUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The connection to this repository is not ready. Try again in a moment.",
      diagnosticCode: "github_remote_unavailable")
  }

  public static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "GitHub runtime is not available yet.",
      diagnosticCode: "missing_github_runtime")
  }

  public static func invalidDestination() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The pull request open destination is invalid.",
      diagnosticCode: "github_pull_request_destination_invalid")
  }

  private static func combinedAvailability(
    _ availability: @escaping ActionAvailabilityEvaluator
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      switch baseAvailability(request, context) {
      case .available: availability(request, context)
      case .unavailable(let unavailable): .unavailable(unavailable)
      case .hidden(let unavailable): .hidden(unavailable)
      }
    }
  }

  private static func presentationAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping Presentation
  ) -> ActionHandler {
    { request, context, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request) else {
        return .unavailable(missingTarget())
      }
      guard Thread.isMainThread else { return .failed(offMainThreadFailure(request.id)) }
      return dispatch(
        request.id,
        MainActor.assumeIsolated { operation(targetID, context) })
    }
  }

  private static func openPullRequestAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping OpenPullRequest
  ) -> ActionHandler {
    { request, context, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request) else {
        return .unavailable(missingTarget())
      }
      let destination: WebLinkDestination?
      if let payload = request.payload["destination"] {
        guard case .string(let value) = payload,
          let parsed = WebLinkDestination(rawValue: value)
        else {
          return .unavailable(invalidDestination())
        }
        destination = parsed
      } else {
        destination = nil
      }
      guard Thread.isMainThread else { return .failed(offMainThreadFailure(request.id)) }
      return dispatch(
        request.id,
        MainActor.assumeIsolated { operation(targetID, destination, context) })
    }
  }

  private static func refreshAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping Refresh
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request) else {
        return .unavailable(missingTarget())
      }
      return dispatch(request.id, await operation(targetID, context))
    }
  }

  private static func asyncPresentationAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping AsyncPresentation
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request) else {
        return .unavailable(missingTarget())
      }
      return dispatch(request.id, await operation(targetID, context))
    }
  }

  private static func selectListAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping SelectList
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request),
        let filter = stringPayload("filter", request).flatMap(GitHubPullRequestFilter.init),
        let currentBranch = stringPayload("current_branch", request).flatMap(Bool.init)
      else { return .unavailable(missingTarget()) }
      return dispatch(
        request.id,
        await operation(
          targetID, filter, currentBranch, stringPayload("only_unsettled", request) == "true",
          context))
    }
  }

  private static func formAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping FormMutation
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request) else {
        return .unavailable(missingTarget())
      }
      guard let formID = stringPayload("form_id", request) else {
        return .unavailable(missingForm())
      }
      return dispatch(request.id, await operation(targetID, formID, context))
    }
  }

  private static func confirmedAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping ConfirmedMutation
  ) -> AsyncActionHandler {
    { request, context, confirmation, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request) else {
        return .unavailable(missingTarget())
      }
      return await operation(targetID, confirmation, context)
    }
  }

  private static func mergeAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation: @escaping MergeMutation
  ) -> AsyncActionHandler {
    { request, context, confirmation, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let targetID = stringPayload("target_id", request) else {
        return .unavailable(missingTarget())
      }
      guard let formID = stringPayload("form_id", request) else {
        return .unavailable(missingForm())
      }
      return await operation(targetID, formID, confirmation, context)
    }
  }

  private static func stringPayload(_ key: String, _ request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload[key], !value.isEmpty else { return nil }
    return value
  }

  private static func unavailableResult(_ availability: ActionAvailability)
    -> ActionDispatchResult?
  {
    switch availability {
    case .available: nil
    case .unavailable(let unavailable), .hidden(let unavailable): .unavailable(unavailable)
    }
  }

  private static func dispatch(_ actionID: ActionID, _ result: GitActionResult)
    -> ActionDispatchResult
  {
    switch result {
    case .succeeded: .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable): .unavailable(unavailable)
    case .failed(let failure): .failed(failure)
    }
  }

  private static func offMainThreadFailure(_ actionID: ActionID) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: "GitHub actions must run on the main thread.",
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID, domain: .github, severity: .error, recovery: .retryable,
        message: "GitHub actions must run on the main thread.",
        diagnosticCode: "github_off_main_thread"))
  }
}

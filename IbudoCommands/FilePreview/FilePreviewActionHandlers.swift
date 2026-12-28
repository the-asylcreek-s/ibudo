import Foundation
import IbudoCore

public enum FilePreviewActionResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public struct FilePreviewPaneActionTarget: Equatable, Sendable {
  public let actionID: ActionID
  public let paneID: String

  public init(actionID: ActionID, paneID: String) {
    self.actionID = actionID
    self.paneID = paneID
  }
}

public struct FilePreviewActionHandlers: Sendable {
  public let chooseLocalFileAvailability: ActionAvailabilityEvaluator
  public let chooseLocalFile:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openAvailability: ActionAvailabilityEvaluator
  public let open: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  /// Waits for the preview to open, so a refusal reaches the caller.
  public let openAsync: AsyncActionHandler?
  public let refreshAvailability: ActionAvailabilityEvaluator
  public let refresh: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let copyPathAvailability: ActionAvailabilityEvaluator
  public let copyPath: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let copySelectionAvailability: ActionAvailabilityEvaluator
  public let copySelection: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let revealInFinderAvailability: ActionAvailabilityEvaluator
  public let revealInFinder:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openExternallyAvailability: ActionAvailabilityEvaluator
  public let openExternally:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openRemoteSiblingAvailability: ActionAvailabilityEvaluator
  public let openRemoteSibling:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let downloadAvailability: ActionAvailabilityEvaluator
  public let download: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  /// Wrap and Markdown, told apart by the target's action.
  public let textToggleAvailability: ActionAvailabilityEvaluator
  public let toggleText: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openChooser: @escaping @MainActor @Sendable (ActionContextSnapshot) -> FilePreviewActionResult,
    createOrFocusPreview:
      @escaping @MainActor @Sendable (LocalFileLocation, Int?, ActionContextSnapshot) ->
      FilePreviewActionResult,
    createOrFocusPreviewAsync:
      (@MainActor @Sendable (LocalFileLocation, Int?, ActionContextSnapshot) async ->
        FilePreviewActionResult)? = nil,
    refresh:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      FilePreviewActionResult,
    copyPath:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      FilePreviewActionResult,
    copySelectionAvailability:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      ActionAvailability = { _ in .available },
    copySelection:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      FilePreviewActionResult,
    localActionAvailability:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      ActionAvailability = { _ in .available },
    revealInFinder:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      FilePreviewActionResult,
    openExternally:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      FilePreviewActionResult,
    openRemoteSibling:
      @escaping @MainActor @Sendable (
        FilePreviewPaneActionTarget, String, ActionContextSnapshot
      ) -> FilePreviewActionResult = { _, _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "File preview runtime is not available.",
            diagnosticCode: "missing_file_preview_runtime"))
      },
    downloadAvailability:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      ActionAvailability = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "File preview runtime is not available.",
            diagnosticCode: "missing_file_preview_runtime"))
      },
    download:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      FilePreviewActionResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "File preview runtime is not available.",
            diagnosticCode: "missing_file_preview_runtime"))
      },
    textToggleAvailability:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      ActionAvailability = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "File preview runtime is not available.",
            diagnosticCode: "missing_file_preview_runtime"))
      },
    toggleText:
      @escaping @MainActor @Sendable (FilePreviewPaneActionTarget) ->
      FilePreviewActionResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "File preview runtime is not available.",
            diagnosticCode: "missing_file_preview_runtime"))
      }
  ) {
    self.chooseLocalFileAvailability = availability
    self.chooseLocalFile = { request, context in
      guard Thread.isMainThread else {
        return .failed(Self.offMainThreadFailure(request.id))
      }
      return Self.dispatch(request.id, MainActor.assumeIsolated { openChooser(context) })
    }

    self.openAvailability = availability
    self.open = { request, context in
      do {
        let location = try Self.location(from: request)
        let line = try Self.line(from: request)
        guard Thread.isMainThread else {
          return .failed(Self.offMainThreadFailure(request.id))
        }
        return Self.dispatch(
          request.id,
          MainActor.assumeIsolated { createOrFocusPreview(location, line, context) }
        )
      } catch {
        return .failed(
          Self.failure(
            request.id,
            "File preview location is invalid.",
            "invalid_file_preview_location"
          ))
      }
    }

    self.openAsync = createOrFocusPreviewAsync.map { create -> AsyncActionHandler in
      { @MainActor @Sendable request, context, _, _ in
        do {
          let location = try Self.location(from: request)
          let line = try Self.line(from: request)
          return Self.dispatch(request.id, await create(location, line, context))
        } catch {
          return .failed(
            Self.failure(
              request.id, "File preview location is invalid.", "invalid_file_preview_location"))
        }
      }
    }

    self.refreshAvailability = Self.previewPaneAvailability
    self.refresh = { request, context in
      Self.dispatchTargeted(request, context, refresh)
    }

    self.copyPathAvailability = Self.previewPaneAvailability
    self.copyPath = { request, context in
      Self.dispatchTargeted(request, context, copyPath)
    }

    self.copySelectionAvailability = { request, context in
      guard let target = Self.target(for: request, context: context) else {
        return .unavailable(Self.missingPreviewPane())
      }
      guard Thread.isMainThread else {
        return .unavailable(Self.offMainThreadUnavailable())
      }
      return MainActor.assumeIsolated {
        copySelectionAvailability(target)
      }
    }
    self.copySelection = { request, context in
      Self.dispatchTargeted(request, context, copySelection)
    }

    let localAvailability: ActionAvailabilityEvaluator = { request, context in
      guard let target = Self.target(for: request, context: context) else {
        return .unavailable(Self.missingPreviewPane())
      }
      guard Thread.isMainThread else { return .unavailable(Self.offMainThreadUnavailable()) }
      return MainActor.assumeIsolated { localActionAvailability(target) }
    }
    self.revealInFinderAvailability = localAvailability
    self.revealInFinder = { request, context in
      Self.dispatchTargeted(request, context, revealInFinder)
    }

    self.openExternallyAvailability = localAvailability
    self.openExternally = { request, context in
      Self.dispatchTargeted(request, context, openExternally)
    }

    self.openRemoteSiblingAvailability = Self.previewPaneAvailability
    self.openRemoteSibling = { request, context in
      guard case .string(let path) = request.payload["path"], !path.isEmpty else {
        return .failed(
          Self.failure(
            request.id, "File preview location is invalid.", "invalid_file_preview_location"))
      }
      guard let target = Self.target(for: request, context: context) else {
        return .unavailable(Self.missingPreviewPane())
      }
      guard Thread.isMainThread else {
        return .failed(Self.offMainThreadFailure(request.id))
      }
      return Self.dispatch(
        request.id,
        MainActor.assumeIsolated { openRemoteSibling(target, path, context) })
    }
    self.downloadAvailability = { request, context in
      guard let target = Self.target(for: request, context: context) else {
        return .unavailable(Self.missingPreviewPane())
      }
      guard Thread.isMainThread else { return .unavailable(Self.offMainThreadUnavailable()) }
      return MainActor.assumeIsolated { downloadAvailability(target) }
    }
    self.download = { request, context in
      Self.dispatchTargeted(request, context, download)
    }
    self.textToggleAvailability = { request, context in
      guard let target = Self.target(for: request, context: context) else {
        return .unavailable(Self.missingPreviewPane())
      }
      guard Thread.isMainThread else { return .unavailable(Self.offMainThreadUnavailable()) }
      return MainActor.assumeIsolated { textToggleAvailability(target) }
    }
    self.toggleText = { request, context in
      Self.dispatchTargeted(request, context, toggleText)
    }
  }

  public static let unavailable = FilePreviewActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    openChooser: { _ in .unavailable(unavailableRuntime()) },
    createOrFocusPreview: { _, _, _ in .unavailable(unavailableRuntime()) },
    refresh: { _ in .unavailable(unavailableRuntime()) },
    copyPath: { _ in .unavailable(unavailableRuntime()) },
    copySelectionAvailability: { _ in .unavailable(unavailableRuntime()) },
    copySelection: { _ in .unavailable(unavailableRuntime()) },
    revealInFinder: { _ in .unavailable(unavailableRuntime()) },
    openExternally: { _ in .unavailable(unavailableRuntime()) }
  )

  private static let previewPaneAvailability: ActionAvailabilityEvaluator = { request, context in
    target(for: request, context: context).map { _ in .available }
      ?? .unavailable(missingPreviewPane())
  }

  private static func location(from request: ActionRequest) throws -> LocalFileLocation {
    guard case .string(let path) = request.payload["path"] else {
      throw FilePreviewActionPayloadError.invalidLocation
    }
    let rootPath: String?
    switch request.payload["root_path"] {
    case .string(let value):
      rootPath = value
    case nil:
      rootPath = nil
    default:
      throw FilePreviewActionPayloadError.invalidLocation
    }
    return try LocalFileLocation(path: path, rootPath: rootPath)
  }

  /// The 1-based line a link names; absent when the payload has none.
  static func line(from request: ActionRequest) throws -> Int? {
    switch request.payload["line"] {
    case nil:
      return nil
    case .number(let value):
      guard let line = Int(exactly: value), line >= 1 else {
        throw FilePreviewActionPayloadError.invalidLocation
      }
      return line
    default:
      throw FilePreviewActionPayloadError.invalidLocation
    }
  }

  private static func dispatchTargeted(
    _ request: ActionRequest,
    _ context: ActionContextSnapshot,
    _ action: @MainActor @Sendable (FilePreviewPaneActionTarget) -> FilePreviewActionResult
  ) -> ActionDispatchResult {
    guard let target = target(for: request, context: context) else {
      return .unavailable(missingPreviewPane())
    }
    guard Thread.isMainThread else {
      return .failed(offMainThreadFailure(request.id))
    }
    return dispatch(request.id, MainActor.assumeIsolated { action(target) })
  }

  private static func target(
    for request: ActionRequest,
    context: ActionContextSnapshot
  ) -> FilePreviewPaneActionTarget? {
    if case .string(let paneID) = request.payload["pane_id"], !paneID.isEmpty {
      return FilePreviewPaneActionTarget(actionID: request.id, paneID: paneID)
    }
    guard
      let targetPane = context.commandDeliveryTargetPane ?? context.selectedOrCurrentPane,
      targetPane.kind == .filePreview
    else {
      return nil
    }
    return FilePreviewPaneActionTarget(actionID: request.id, paneID: targetPane.id.rawValue)
  }

  private static func dispatch(
    _ actionID: ActionID,
    _ result: FilePreviewActionResult
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      succeeded(actionID)
    case .unavailable(let unavailable):
      .unavailable(unavailable)
    case .failed(let failure):
      .failed(failure)
    }
  }

  private static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private static func missingPreviewPane() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No file preview pane is targeted.",
      diagnosticCode: "missing_file_preview_pane"
    )
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "File preview runtime is not available.",
      diagnosticCode: "missing_file_preview_runtime"
    )
  }

  private static func offMainThreadUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "File preview actions must run on the main thread.",
      diagnosticCode: "file_preview_off_main_thread"
    )
  }

  private static func offMainThreadFailure(_ actionID: ActionID) -> ActionDispatchFailure {
    failure(
      actionID,
      "File preview actions must run on the main thread.",
      "file_preview_off_main_thread"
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
        domain: .fileTree,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}

private enum FilePreviewActionPayloadError: Error {
  case invalidLocation
}

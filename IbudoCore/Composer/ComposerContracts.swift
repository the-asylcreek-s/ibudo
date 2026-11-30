import Foundation

public struct ComposerDraft: Equatable, Sendable {
  public var bodyText: String
  public var sourceComments: [ComposerSourceComment]

  public init(
    bodyText: String = "",
    sourceComments: [ComposerSourceComment] = []
  ) {
    self.bodyText = bodyText
    self.sourceComments = sourceComments
  }

  public var hasAuthorContent: Bool {
    !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !sourceComments.isEmpty
  }

  public var renderableBodyText: String {
    bodyText
  }

  public var renderableText: String {
    let hasBodySection = !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

    guard !sourceComments.isEmpty else {
      return hasBodySection ? bodyText : ""
    }

    let renderedComments = sourceComments.map { comment in
      "- \(comment.serializedLabel)\n\(Self.indentCommentText(comment.commentText))"
    }.joined(separator: "\n")
    let commentsSection = "Comments:\n\(renderedComments)"

    return hasBodySection ? bodyText + "\n\n" + commentsSection : commentsSection
  }

  private static func indentCommentText(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    var indented = "  "

    for index in scalars.indices {
      let scalar = scalars[index]
      indented.unicodeScalars.append(scalar)

      let isCarriageReturnBeforeLineFeed =
        scalar.value == 0x0D
        && scalars.index(after: index) < scalars.endIndex
        && scalars[scalars.index(after: index)].value == 0x0A
      if Self.isNewline(scalar) && !isCarriageReturnBeforeLineFeed {
        indented += "  "
      }
    }

    return indented
  }

  private static func isNewline(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0A...0x0D, 0x85, 0x2028, 0x2029:
      true
    default:
      false
    }
  }
}

public struct ComposerPresentationState: Equatable, Sendable {
  public var isVisible: Bool
  public var drawerState: ComposerDrawerState
  public var sendError: ComposerSendErrorState?
  public var sendPending = false
  public var focusRequestNonce: Int

  public init(
    isVisible: Bool = false,
    drawerState: ComposerDrawerState = .compact,
    sendError: ComposerSendErrorState? = nil,
    focusRequestNonce: Int = 0
  ) {
    self.isVisible = isVisible
    self.drawerState = drawerState
    self.sendError = sendError
    self.focusRequestNonce = focusRequestNonce
  }
}

public enum ComposerDrawerState: String, CaseIterable, Equatable, Sendable {
  case compact
  case expanded
}

public enum ComposerSendErrorState: Equatable, Sendable {
  case targetUnavailable(ComposerTargetUnavailableReason)
  case deliveryUnavailable(diagnosticCode: ComposerSendDiagnosticCode)
  case deliveryFailed(diagnosticCode: ComposerSendDiagnosticCode)

  public var diagnosticCode: String? {
    switch self {
    case .targetUnavailable:
      nil
    case .deliveryUnavailable(let diagnosticCode), .deliveryFailed(let diagnosticCode):
      diagnosticCode.rawValue
    }
  }
}

public enum ComposerSendDiagnosticCode: String, CaseIterable, Equatable, Sendable {
  case sendPending = "composer_send_pending"
  case commentsLoading = "composer_comments_loading"
  case commentRemovalPending = "composer_comment_removal_pending"
  case emptyDraft = "composer_empty_draft"
  case missingRuntime = "missing_composer_runtime"
  case terminalPasteNotRunning = "terminal_paste_not_running"
  case terminalPasteUnsupported = "terminal_paste_unsupported"
  case terminalPasteboardSnapshotFailed = "terminal_pasteboard_snapshot_failed"
  case terminalPasteboardWriteFailed = "terminal_pasteboard_write_failed"
  case terminalPasteboardRestoreFailed = "terminal_pasteboard_restore_failed"
  case terminalPasteBindingFailed = "terminal_paste_binding_failed"
  case terminalPasteAcknowledgementUnavailable = "terminal_paste_ack_unavailable"
  case terminalPasteOutcomeUnknown = "terminal_paste_outcome_unknown"
  case terminalPasteTooLarge = "terminal_paste_too_large"

  public static let pasteOutcomeUnknownMessage = "Paste outcome unknown. Check the terminal before resending."

  public var pasteFailureMessage: String {
    switch self {
    case .terminalPasteOutcomeUnknown: Self.pasteOutcomeUnknownMessage
    case .terminalPasteTooLarge: "Paste is too large to send."
    default: "Paste failed."
    }
  }
}

public enum ComposerTargetUnavailableReason: String, CaseIterable, Equatable, Sendable {
  case noWorkspaceTab = "no_workspace_tab"
  case noTerminalLikeTarget = "no_terminal_like_target"
  case staleTerminalLikeTarget = "stale_terminal_like_target"
}

public enum ComposerTargetAvailability: Equatable, Sendable {
  case available(ComposerTarget)
  case unavailable(ComposerTargetUnavailableReason)

  public var target: ComposerTarget? {
    guard case .available(let target) = self else {
      return nil
    }

    return target
  }

  public var unavailableReason: ComposerTargetUnavailableReason? {
    guard case .unavailable(let reason) = self else {
      return nil
    }

    return reason
  }
}

public struct ComposerTarget: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var paneIndex: Int
  public var paneKind: PaneKind
  public var displayName: String
  public var localCWD: String?
  public var capabilities: ComposerTargetCapabilities

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    paneKind: PaneKind,
    displayName: String,
    localCWD: String? = nil,
    capabilities: ComposerTargetCapabilities
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.paneKind = paneKind
    self.displayName = displayName
    self.localCWD = localCWD
    self.capabilities = capabilities
  }
}

public struct ComposerTargetCapabilities: Equatable, Sendable {
  public var acceptsText: Bool
  public var acceptsPaste: Bool
  public var needsTerminalPasteEncoding: Bool
  public var canAppendReturn: Bool
  public var canClearPendingInput: Bool

  public init(
    acceptsText: Bool,
    acceptsPaste: Bool,
    needsTerminalPasteEncoding: Bool,
    canAppendReturn: Bool,
    canClearPendingInput: Bool
  ) {
    self.acceptsText = acceptsText
    self.acceptsPaste = acceptsPaste
    self.needsTerminalPasteEncoding = needsTerminalPasteEncoding
    self.canAppendReturn = canAppendReturn
    self.canClearPendingInput = canClearPendingInput
  }

  public static let terminalLike = ComposerTargetCapabilities(
    acceptsText: true,
    acceptsPaste: true,
    needsTerminalPasteEncoding: true,
    canAppendReturn: true,
    canClearPendingInput: false
  )

  public static func forPaneKind(_ paneKind: PaneKind) -> ComposerTargetCapabilities? {
    switch paneKind {
    case .terminal, .sshTerminal:
      .terminalLike
    case .browser, .filePreview, .changes, .capturedPanel:
      nil
    }
  }
}

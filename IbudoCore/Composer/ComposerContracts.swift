import Foundation

public struct ComposerDraft: Equatable, Sendable {
  public var bodyText: String

  public init(bodyText: String = "") {
    self.bodyText = bodyText
  }

  public var hasAuthorContent: Bool {
    !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public var renderableBodyText: String {
    bodyText
  }
}

public struct ComposerPresentationState: Equatable, Sendable {
  public var drawerState: ComposerDrawerState

  public init(drawerState: ComposerDrawerState = .compact) {
    self.drawerState = drawerState
  }
}

public enum ComposerDrawerState: String, CaseIterable, Equatable, Sendable {
  case compact
  case expanded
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

public enum ComposerTargetCapability: String, CaseIterable, Equatable, Sendable {
  case acceptsText
  case acceptsPaste
  case needsTerminalPasteEncoding
  case canAppendReturn
  case canClearPendingInput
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

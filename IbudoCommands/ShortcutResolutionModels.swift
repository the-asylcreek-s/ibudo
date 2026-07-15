import Foundation
import IbudoCore

public struct ResolvedShortcut: Equatable, Sendable {
  public let context: KeymapContext
  public let shortcut: Shortcut
  public let actionID: ActionID
  public let payload: [String: ActionPayload]

  public var request: ActionRequest {
    ActionRequest(id: actionID, payload: payload)
  }

  public init(
    context: KeymapContext,
    shortcut: Shortcut,
    actionID: ActionID,
    payload: [String: ActionPayload]
  ) {
    self.context = context
    self.shortcut = shortcut
    self.actionID = actionID
    self.payload = payload
  }
}

public struct ResolvedLeaderShortcut: Equatable, Sendable {
  public let context: KeymapContext
  public let sequence: LeaderSequence
  public let actionID: ActionID
  public let payload: [String: ActionPayload]

  public var request: ActionRequest {
    ActionRequest(id: actionID, payload: payload)
  }

  public init(
    context: KeymapContext,
    sequence: LeaderSequence,
    actionID: ActionID,
    payload: [String: ActionPayload]
  ) {
    self.context = context
    self.sequence = sequence
    self.actionID = actionID
    self.payload = payload
  }
}

public struct ConfiguredLeaderShortcut: Equatable, Sendable {
  public let shortcut: Shortcut
  public let timeoutMilliseconds: Int?

  public init(shortcut: Shortcut, timeoutMilliseconds: Int? = nil) {
    self.shortcut = shortcut
    self.timeoutMilliseconds = timeoutMilliseconds
  }
}

public enum ShortcutResolutionDiagnostic: Equatable, Sendable {
  case unknownActionID(actionID: ActionID, context: KeymapContext, shortcut: Shortcut)
  case unknownLeaderActionID(actionID: ActionID, context: KeymapContext, sequence: LeaderSequence)
  case ineligibleActionID(actionID: ActionID, context: KeymapContext, shortcut: Shortcut)
  case ineligibleLeaderActionID(
    actionID: ActionID,
    context: KeymapContext,
    sequence: LeaderSequence
  )
  case invalidPayload(
    actionID: ActionID,
    context: KeymapContext,
    shortcut: Shortcut,
    failure: ActionRequestValidationFailure
  )
  case invalidLeaderPayload(
    actionID: ActionID,
    context: KeymapContext,
    sequence: LeaderSequence,
    failure: ActionRequestValidationFailure
  )
  case deprecatedAlias(
    alias: ActionID,
    canonicalID: ActionID,
    context: KeymapContext,
    shortcut: Shortcut
  )
  case deprecatedLeaderAlias(
    alias: ActionID,
    canonicalID: ActionID,
    context: KeymapContext,
    sequence: LeaderSequence
  )

  public var actionID: ActionID {
    switch self {
    case .unknownActionID(let actionID, _, _):
      actionID
    case .unknownLeaderActionID(let actionID, _, _):
      actionID
    case .ineligibleActionID(let actionID, _, _):
      actionID
    case .ineligibleLeaderActionID(let actionID, _, _):
      actionID
    case .invalidPayload(let actionID, _, _, _):
      actionID
    case .invalidLeaderPayload(let actionID, _, _, _):
      actionID
    case .deprecatedAlias(_, let canonicalID, _, _):
      canonicalID
    case .deprecatedLeaderAlias(_, let canonicalID, _, _):
      canonicalID
    }
  }
}

public enum ShortcutConflictDiagnostic: Equatable, Sendable {
  case conflict(
    shortcut: Shortcut,
    leftContext: KeymapContext,
    rightContext: KeymapContext,
    leftActionID: ActionID,
    rightActionID: ActionID
  )
  case leaderConflict(
    sequence: LeaderSequence,
    leftContext: KeymapContext,
    rightContext: KeymapContext,
    leftActionID: ActionID,
    rightActionID: ActionID
  )
  case shortcutConflictWithConfiguredLeader(
    shortcut: Shortcut,
    regularContext: KeymapContext,
    leaderContext: KeymapContext,
    regularActionID: ActionID,
    leaderActionID: ActionID,
    leaderSequence: LeaderSequence
  )
}

public struct EffectiveShortcutMapBuildResult: Equatable, Sendable {
  public let map: EffectiveShortcutMap
  public let diagnostics: [ShortcutResolutionDiagnostic]
  public let conflictDiagnostics: [ShortcutConflictDiagnostic]

  public init(
    map: EffectiveShortcutMap,
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic] = []
  ) {
    self.map = map
    self.diagnostics = diagnostics
    self.conflictDiagnostics = conflictDiagnostics
  }
}

public enum EffectiveShortcutEntry: Equatable, Sendable {
  case resolved(ResolvedShortcut)
  case disabled
}

public enum EffectiveLeaderShortcutEntry: Equatable, Sendable {
  case resolved(ResolvedLeaderShortcut)
  case disabled
}

public enum EffectivePrimaryBinding: Equatable, Sendable {
  case shortcut(ResolvedShortcut)
  case leader(ResolvedLeaderShortcut)
}

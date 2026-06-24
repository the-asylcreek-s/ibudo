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

public struct EffectiveShortcutMap: Equatable, Sendable {
  public let configuredLeader: ConfiguredLeaderShortcut?

  private let entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]]
  private let leaderEntriesByContext:
    [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]]

  public init(
    bindings: [ResolvedShortcut] = [],
    configuredLeader: ConfiguredLeaderShortcut? = nil
  ) {
    var entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]] = [:]
    for binding in bindings {
      entriesByContext[binding.context, default: [:]][binding.shortcut] = .resolved(binding)
    }
    self.configuredLeader = configuredLeader
    self.entriesByContext = Self.nonEmptyEntriesByContext(from: entriesByContext)
    leaderEntriesByContext = [:]
  }

  public static func build(
    keymap: IbudoKeymap,
    configuredLeader: ConfiguredLeaderShortcut? = nil,
    registry: ActionRegistry
  ) -> EffectiveShortcutMapBuildResult {
    var entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]] = [:]
    var leaderEntriesByContext: [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]] =
      [:]
    var resolvedBindings: [ResolvedShortcut] = []
    var resolvedLeaderBindings: [ResolvedLeaderShortcut] = []
    var latestResolvedIndexByBinding: [BindingKey: Int] = [:]
    var latestResolvedLeaderIndexByBinding: [LeaderBindingKey: Int] = [:]
    var diagnostics: [ShortcutResolutionDiagnostic] = []

    for entry in keymap.bindingEntries {
      switch entry {
      case .regular(let binding):
        process(
          binding,
          entriesByContext: &entriesByContext,
          resolvedBindings: &resolvedBindings,
          latestResolvedIndexByBinding: &latestResolvedIndexByBinding,
          diagnostics: &diagnostics,
          registry: registry
        )
      case .leader(let binding):
        process(
          binding,
          leaderEntriesByContext: &leaderEntriesByContext,
          resolvedLeaderBindings: &resolvedLeaderBindings,
          latestResolvedLeaderIndexByBinding: &latestResolvedLeaderIndexByBinding,
          diagnostics: &diagnostics,
          registry: registry
        )
      }
    }

    let installedBindings = resolvedBindings.enumerated().compactMap { index, binding in
      latestResolvedIndexByBinding[BindingKey(binding)] == index ? binding : nil
    }
    let installedLeaderBindings = resolvedLeaderBindings.enumerated().compactMap {
      index,
      binding in
      latestResolvedLeaderIndexByBinding[LeaderBindingKey(binding)] == index ? binding : nil
    }
    let regularConflicts = conflictDiagnostics(in: installedBindings, graph: .dayOne)
    let conflictedRegularKeys = Set(conflictedBindings(in: regularConflicts).map(BindingKey.init))
    for binding in conflictedBindings(in: regularConflicts) {
      entriesByContext[binding.context, default: [:]][binding.shortcut] = nil
    }

    let leaderConflicts = leaderConflictDiagnostics(in: installedLeaderBindings, graph: .dayOne)
    let conflictedLeaderKeys = Set(
      conflictedLeaderBindings(in: leaderConflicts).map(LeaderBindingKey.init))
    for binding in conflictedLeaderBindings(in: leaderConflicts) {
      leaderEntriesByContext[binding.context, default: [:]][binding.sequence] = nil
    }

    let configuredLeaderConflicts = configuredLeaderConflicts(
      regularBindings: installedBindings.filter { !conflictedRegularKeys.contains(BindingKey($0)) },
      leaderBindings: installedLeaderBindings.filter {
        !conflictedLeaderKeys.contains(LeaderBindingKey($0))
      },
      leaderEntriesByContext: leaderEntriesByContext,
      configuredLeader: configuredLeader,
      graph: .dayOne
    )
    for conflict in configuredLeaderConflicts {
      entriesByContext[conflict.regular.context, default: [:]][conflict.regular.shortcut] = nil
      leaderEntriesByContext[conflict.leader.context, default: [:]][conflict.leader.sequence] =
        nil
    }

    return EffectiveShortcutMapBuildResult(
      map: EffectiveShortcutMap(
        entriesByContext: entriesByContext,
        leaderEntriesByContext: leaderEntriesByContext,
        configuredLeader: configuredLeader
      ),
      diagnostics: diagnostics,
      conflictDiagnostics: regularConflicts.map(\.diagnostic) + leaderConflicts.map(\.diagnostic)
        + configuredLeaderConflicts.map(\.diagnostic)
    )
  }

  private static func process(
    _ binding: KeymapBinding,
    entriesByContext: inout [KeymapContext: [Shortcut: EffectiveShortcutEntry]],
    resolvedBindings: inout [ResolvedShortcut],
    latestResolvedIndexByBinding: inout [BindingKey: Int],
    diagnostics: inout [ShortcutResolutionDiagnostic],
    registry: ActionRegistry
  ) {
    entriesByContext[binding.context, default: [:]][binding.shortcut] = nil
    latestResolvedIndexByBinding[BindingKey(binding)] = nil

    guard case .action(let actionID, let payload) = binding.value else {
      entriesByContext[binding.context, default: [:]][binding.shortcut] = .disabled
      return
    }

    let canonicalID = registry.canonicalID(for: actionID)
    if canonicalID != actionID {
      diagnostics.append(
        .deprecatedAlias(
          alias: actionID,
          canonicalID: canonicalID,
          context: binding.context,
          shortcut: binding.shortcut
        ))
    }

    let validation = registry.validate(ActionRequest(id: actionID, payload: payload))
    switch validation {
    case .valid(let success):
      guard ShortcutKeymapEligibility.allows(success.canonicalID) else {
        diagnostics.append(
          .ineligibleActionID(
            actionID: success.canonicalID,
            context: binding.context,
            shortcut: binding.shortcut
          ))
        return
      }
      let resolvedBinding = ResolvedShortcut(
        context: binding.context,
        shortcut: binding.shortcut,
        actionID: success.canonicalID,
        payload: payload
      )
      entriesByContext[binding.context, default: [:]][binding.shortcut] = .resolved(
        resolvedBinding)
      latestResolvedIndexByBinding[BindingKey(binding)] = resolvedBindings.count
      resolvedBindings.append(resolvedBinding)

    case .invalid(let failure):
      diagnostics.append(
        diagnostic(
          for: failure,
          requestedActionID: actionID,
          registry: registry,
          context: binding.context,
          shortcut: binding.shortcut
        ))
    }
  }

  private static func process(
    _ binding: LeaderKeymapBinding,
    leaderEntriesByContext: inout [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]],
    resolvedLeaderBindings: inout [ResolvedLeaderShortcut],
    latestResolvedLeaderIndexByBinding: inout [LeaderBindingKey: Int],
    diagnostics: inout [ShortcutResolutionDiagnostic],
    registry: ActionRegistry
  ) {
    leaderEntriesByContext[binding.context, default: [:]][binding.sequence] = nil
    latestResolvedLeaderIndexByBinding[LeaderBindingKey(binding)] = nil

    guard case .action(let actionID, let payload) = binding.value else {
      leaderEntriesByContext[binding.context, default: [:]][binding.sequence] = .disabled
      return
    }

    let canonicalID = registry.canonicalID(for: actionID)
    if canonicalID != actionID {
      diagnostics.append(
        .deprecatedLeaderAlias(
          alias: actionID,
          canonicalID: canonicalID,
          context: binding.context,
          sequence: binding.sequence
        ))
    }

    let validation = registry.validate(ActionRequest(id: actionID, payload: payload))
    switch validation {
    case .valid(let success):
      guard ShortcutKeymapEligibility.allows(success.canonicalID) else {
        diagnostics.append(
          .ineligibleLeaderActionID(
            actionID: success.canonicalID,
            context: binding.context,
            sequence: binding.sequence
          ))
        return
      }
      let resolvedBinding = ResolvedLeaderShortcut(
        context: binding.context,
        sequence: binding.sequence,
        actionID: success.canonicalID,
        payload: payload
      )
      leaderEntriesByContext[binding.context, default: [:]][binding.sequence] = .resolved(
        resolvedBinding)
      latestResolvedLeaderIndexByBinding[LeaderBindingKey(binding)] =
        resolvedLeaderBindings.count
      resolvedLeaderBindings.append(resolvedBinding)

    case .invalid(let failure):
      diagnostics.append(
        leaderDiagnostic(
          for: failure,
          requestedActionID: actionID,
          registry: registry,
          context: binding.context,
          sequence: binding.sequence
        ))
    }
  }

  public func allBindings() -> [ResolvedShortcut] {
    KeymapContext.allCases.flatMap { context in
      entriesByContext[context, default: [:]]
        .values
        .compactMap { entry in
          guard case .resolved(let binding) = entry else {
            return nil
          }
          return binding
        }
        .sorted { $0.shortcut.normalized < $1.shortcut.normalized }
    }
  }

  public func allLeaderBindings() -> [ResolvedLeaderShortcut] {
    KeymapContext.allCases.flatMap { context in
      leaderEntriesByContext[context, default: [:]]
        .values
        .compactMap { entry in
          guard case .resolved(let binding) = entry else {
            return nil
          }
          return binding
        }
        .sorted { left, right in
          left.sequence.keys.joined(separator: "\u{0}")
            < right.sequence.keys.joined(separator: "\u{0}")
        }
    }
  }

  public func shortcuts(for actionID: ActionID) -> [ResolvedShortcut] {
    allBindings().filter { $0.actionID == actionID }
  }

  public func shortcuts(for request: ActionRequest) -> [ResolvedShortcut] {
    allBindings().filter { binding in
      binding.actionID == request.id && binding.payload == request.payload
    }
  }

  public func primaryShortcut(for actionID: ActionID) -> ResolvedShortcut? {
    shortcuts(for: actionID).first
  }

  public func primaryShortcut(for request: ActionRequest) -> ResolvedShortcut? {
    shortcuts(for: request).first
  }

  public func primaryBinding(for actionID: ActionID) -> EffectivePrimaryBinding? {
    if let shortcut = primaryShortcut(for: actionID) {
      return .shortcut(shortcut)
    }
    return allLeaderBindings()
      .first { $0.actionID == actionID }
      .map(EffectivePrimaryBinding.leader)
  }

  public func primaryBinding(for request: ActionRequest) -> EffectivePrimaryBinding? {
    if let shortcut = primaryShortcut(for: request) {
      return .shortcut(shortcut)
    }
    return allLeaderBindings()
      .first { $0.actionID == request.id && $0.payload == request.payload }
      .map(EffectivePrimaryBinding.leader)
  }

  public func binding(for shortcut: Shortcut, in context: KeymapContext) -> ResolvedShortcut? {
    binding(for: shortcut, in: [context])
  }

  public func binding(for shortcut: Shortcut, in contexts: [KeymapContext]) -> ResolvedShortcut? {
    for context in contexts {
      guard let entry = entriesByContext[context]?[shortcut] else {
        continue
      }

      switch entry {
      case .resolved(let binding):
        return binding
      case .disabled:
        return nil
      }
    }
    return nil
  }

  public func leaderBinding(
    for sequence: LeaderSequence,
    in context: KeymapContext
  ) -> ResolvedLeaderShortcut? {
    leaderBinding(for: sequence, in: [context])
  }

  public func leaderBinding(
    for sequence: LeaderSequence,
    in contexts: [KeymapContext]
  ) -> ResolvedLeaderShortcut? {
    for context in contexts {
      guard let entry = leaderEntriesByContext[context]?[sequence] else {
        continue
      }

      switch entry {
      case .resolved(let binding):
        return binding
      case .disabled:
        return nil
      }
    }
    return nil
  }

  private init(entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]]) {
    configuredLeader = nil
    self.entriesByContext = Self.nonEmptyEntriesByContext(from: entriesByContext)
    leaderEntriesByContext = [:]
  }

  private init(
    entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]],
    leaderEntriesByContext: [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]],
    configuredLeader: ConfiguredLeaderShortcut?
  ) {
    self.configuredLeader = configuredLeader
    self.entriesByContext = Self.nonEmptyEntriesByContext(from: entriesByContext)
    self.leaderEntriesByContext = Self.nonEmptyLeaderEntriesByContext(
      from: leaderEntriesByContext)
  }

  private static func nonEmptyEntriesByContext(
    from entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]]
  ) -> [KeymapContext: [Shortcut: EffectiveShortcutEntry]] {
    entriesByContext.filter { !$0.value.isEmpty }
  }

  private static func nonEmptyLeaderEntriesByContext(
    from entriesByContext: [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]]
  ) -> [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]] {
    entriesByContext.filter { !$0.value.isEmpty }
  }

  private static func conflictDiagnostics(
    in bindings: [ResolvedShortcut],
    graph: ShortcutContextGraph
  ) -> [(diagnostic: ShortcutConflictDiagnostic, left: ResolvedShortcut, right: ResolvedShortcut)] {
    var conflicts:
      [(
        diagnostic: ShortcutConflictDiagnostic,
        left: ResolvedShortcut,
        right: ResolvedShortcut
      )] = []

    for leftIndex in bindings.indices {
      for rightIndex in bindings.index(after: leftIndex)..<bindings.endIndex {
        let left = bindings[leftIndex]
        let right = bindings[rightIndex]
        guard left.shortcut == right.shortcut && graph.overlaps(left.context, right.context) else {
          continue
        }

        conflicts.append(
          (
            diagnostic: .conflict(
              shortcut: left.shortcut,
              leftContext: left.context,
              rightContext: right.context,
              leftActionID: left.actionID,
              rightActionID: right.actionID
            ),
            left: left,
            right: right
          ))
      }
    }

    return conflicts
  }

  private static func conflictedBindings(
    in conflicts: [(
      diagnostic: ShortcutConflictDiagnostic,
      left: ResolvedShortcut,
      right: ResolvedShortcut
    )]
  ) -> [ResolvedShortcut] {
    conflicts.flatMap { [$0.left, $0.right] }
  }

  private static func leaderConflictDiagnostics(
    in bindings: [ResolvedLeaderShortcut],
    graph: ShortcutContextGraph
  ) -> [(
    diagnostic: ShortcutConflictDiagnostic,
    left: ResolvedLeaderShortcut,
    right: ResolvedLeaderShortcut
  )] {
    var conflicts:
      [(
        diagnostic: ShortcutConflictDiagnostic,
        left: ResolvedLeaderShortcut,
        right: ResolvedLeaderShortcut
      )] = []

    for leftIndex in bindings.indices {
      for rightIndex in bindings.index(after: leftIndex)..<bindings.endIndex {
        let left = bindings[leftIndex]
        let right = bindings[rightIndex]
        guard left.sequence == right.sequence && graph.overlaps(left.context, right.context) else {
          continue
        }

        conflicts.append(
          (
            diagnostic: .leaderConflict(
              sequence: left.sequence,
              leftContext: left.context,
              rightContext: right.context,
              leftActionID: left.actionID,
              rightActionID: right.actionID
            ),
            left: left,
            right: right
          ))
      }
    }

    return conflicts
  }

  private static func conflictedLeaderBindings(
    in conflicts: [(
      diagnostic: ShortcutConflictDiagnostic,
      left: ResolvedLeaderShortcut,
      right: ResolvedLeaderShortcut
    )]
  ) -> [ResolvedLeaderShortcut] {
    conflicts.flatMap { [$0.left, $0.right] }
  }

  private static func configuredLeaderConflicts(
    regularBindings: [ResolvedShortcut],
    leaderBindings: [ResolvedLeaderShortcut],
    leaderEntriesByContext: [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]],
    configuredLeader: ConfiguredLeaderShortcut?,
    graph: ShortcutContextGraph
  ) -> [(
    diagnostic: ShortcutConflictDiagnostic,
    regular: ResolvedShortcut,
    leader: ResolvedLeaderShortcut
  )] {
    guard let configuredLeader else { return [] }

    var conflicts:
      [(
        diagnostic: ShortcutConflictDiagnostic,
        regular: ResolvedShortcut,
        leader: ResolvedLeaderShortcut
      )] = []

    for regular in regularBindings where regular.shortcut == configuredLeader.shortcut {
      for leader in leaderBindings where graph.overlaps(regular.context, leader.context) {
        guard
          leaderBinding(
            for: leader.sequence,
            in: lookupContexts(for: configuredLeaderConflictContext(regular, leader: leader)),
            entriesByContext: leaderEntriesByContext
          ) == leader
        else {
          continue
        }
        conflicts.append(
          (
            diagnostic: .shortcutConflictWithConfiguredLeader(
              shortcut: configuredLeader.shortcut,
              regularContext: regular.context,
              leaderContext: leader.context,
              regularActionID: regular.actionID,
              leaderActionID: leader.actionID,
              leaderSequence: leader.sequence
            ),
            regular: regular,
            leader: leader
          ))
      }
    }

    return conflicts
  }

  private static func configuredLeaderConflictContext(
    _ regular: ResolvedShortcut,
    leader: ResolvedLeaderShortcut
  ) -> KeymapContext {
    if regular.context == .workspace || regular.context == .workspaceTab {
      return leader.context
    }
    return regular.context
  }

  private static func leaderBinding(
    for sequence: LeaderSequence,
    in contexts: [KeymapContext],
    entriesByContext: [KeymapContext: [LeaderSequence: EffectiveLeaderShortcutEntry]]
  ) -> ResolvedLeaderShortcut? {
    for context in contexts {
      guard let entry = entriesByContext[context]?[sequence] else {
        continue
      }

      switch entry {
      case .resolved(let binding):
        return binding
      case .disabled:
        return nil
      }
    }
    return nil
  }

  private static func lookupContexts(for context: KeymapContext) -> [KeymapContext] {
    switch context {
    case .workspace:
      return [.workspace]
    case .workspaceTab:
      return [.workspaceTab, .workspace]
    case .terminalPane:
      return [.terminalPane, .workspaceTab, .workspace]
    case .sshPane:
      return [.sshPane, .terminalPane, .workspaceTab, .workspace]
    case .filePreviewPane:
      return [.filePreviewPane, .workspaceTab, .workspace]
    case .changesPane:
      return [.changesPane, .workspaceTab, .workspace]
    case .gitPanel:
      return [.gitPanel, .workspaceTab, .workspace]
    case .fileTreePanel:
      return [.fileTreePanel, .workspaceTab, .workspace]
    case .snippetsPanel:
      return [.snippetsPanel, .workspaceTab, .workspace]
    case .composer:
      return [.composer, .workspaceTab, .workspace]
    case .settings:
      return [.settings, .workspace]
    case .commandPalette:
      return [.commandPalette, .workspace]
    }
  }

  private static func diagnostic(
    for failure: ActionRequestValidationFailure,
    requestedActionID: ActionID,
    registry: ActionRegistry,
    context: KeymapContext,
    shortcut: Shortcut
  ) -> ShortcutResolutionDiagnostic {
    switch failure {
    case .unknownActionID(let actionID):
      return .unknownActionID(actionID: actionID, context: context, shortcut: shortcut)
    case .unknownPayloadKey, .wrongPayloadType, .missingRequiredPayload:
      return .invalidPayload(
        actionID: registry.canonicalID(for: requestedActionID),
        context: context,
        shortcut: shortcut,
        failure: failure
      )
    }
  }

  private static func leaderDiagnostic(
    for failure: ActionRequestValidationFailure,
    requestedActionID: ActionID,
    registry: ActionRegistry,
    context: KeymapContext,
    sequence: LeaderSequence
  ) -> ShortcutResolutionDiagnostic {
    switch failure {
    case .unknownActionID(let actionID):
      return .unknownLeaderActionID(actionID: actionID, context: context, sequence: sequence)
    case .unknownPayloadKey, .wrongPayloadType, .missingRequiredPayload:
      return .invalidLeaderPayload(
        actionID: registry.canonicalID(for: requestedActionID),
        context: context,
        sequence: sequence,
        failure: failure
      )
    }
  }
}

private enum ShortcutKeymapEligibility {
  static func allows(_ actionID: ActionID) -> Bool {
    !ineligibleActionIDs.contains(actionID)
  }

  private static let ineligibleActionIDs: Set<ActionID> = [
    "diagnostics.reset_session_restore"
  ]
}

private struct BindingKey: Hashable {
  let context: KeymapContext
  let shortcut: Shortcut

  init(_ binding: KeymapBinding) {
    context = binding.context
    shortcut = binding.shortcut
  }

  init(_ binding: ResolvedShortcut) {
    context = binding.context
    shortcut = binding.shortcut
  }
}

private struct LeaderBindingKey: Hashable {
  let context: KeymapContext
  let sequence: LeaderSequence

  init(_ binding: LeaderKeymapBinding) {
    context = binding.context
    sequence = binding.sequence
  }

  init(_ binding: ResolvedLeaderShortcut) {
    context = binding.context
    sequence = binding.sequence
  }
}

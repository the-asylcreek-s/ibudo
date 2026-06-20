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

public enum ShortcutResolutionDiagnostic: Equatable, Sendable {
  case unknownActionID(actionID: ActionID, context: KeymapContext, shortcut: Shortcut)
  case ineligibleActionID(actionID: ActionID, context: KeymapContext, shortcut: Shortcut)
  case invalidPayload(
    actionID: ActionID,
    context: KeymapContext,
    shortcut: Shortcut,
    failure: ActionRequestValidationFailure
  )
  case deprecatedAlias(
    alias: ActionID,
    canonicalID: ActionID,
    context: KeymapContext,
    shortcut: Shortcut
  )

  public var actionID: ActionID {
    switch self {
    case .unknownActionID(let actionID, _, _):
      actionID
    case .ineligibleActionID(let actionID, _, _):
      actionID
    case .invalidPayload(let actionID, _, _, _):
      actionID
    case .deprecatedAlias(_, let canonicalID, _, _):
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

public struct EffectiveShortcutMap: Equatable, Sendable {
  private let entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]]

  public init(bindings: [ResolvedShortcut] = []) {
    var entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]] = [:]
    for binding in bindings {
      entriesByContext[binding.context, default: [:]][binding.shortcut] = .resolved(binding)
    }
    self.entriesByContext = Self.nonEmptyEntriesByContext(from: entriesByContext)
  }

  public static func build(
    keymap: IbudoKeymap,
    registry: ActionRegistry
  ) -> EffectiveShortcutMapBuildResult {
    var entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]] = [:]
    var resolvedBindings: [ResolvedShortcut] = []
    var latestResolvedIndexByBinding: [BindingKey: Int] = [:]
    var diagnostics: [ShortcutResolutionDiagnostic] = []

    for binding in keymap.bindings {
      entriesByContext[binding.context, default: [:]][binding.shortcut] = nil
      latestResolvedIndexByBinding[BindingKey(binding)] = nil

      guard case .action(let actionID, let payload) = binding.value else {
        entriesByContext[binding.context, default: [:]][binding.shortcut] = .disabled
        continue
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
          continue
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

    let installedBindings = resolvedBindings.enumerated().compactMap { index, binding in
      latestResolvedIndexByBinding[BindingKey(binding)] == index ? binding : nil
    }
    let conflicts = conflictDiagnostics(in: installedBindings, graph: .dayOne)
    for binding in conflictedBindings(in: conflicts) {
      entriesByContext[binding.context, default: [:]][binding.shortcut] = nil
    }

    return EffectiveShortcutMapBuildResult(
      map: EffectiveShortcutMap(entriesByContext: entriesByContext),
      diagnostics: diagnostics,
      conflictDiagnostics: conflicts.map(\.diagnostic)
    )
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

  private init(entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]]) {
    self.entriesByContext = Self.nonEmptyEntriesByContext(from: entriesByContext)
  }

  private static func nonEmptyEntriesByContext(
    from entriesByContext: [KeymapContext: [Shortcut: EffectiveShortcutEntry]]
  ) -> [KeymapContext: [Shortcut: EffectiveShortcutEntry]] {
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

    for shortcutBindings in Dictionary(grouping: bindings, by: \.shortcut).values {
      for leftIndex in shortcutBindings.indices {
        for rightIndex in shortcutBindings.index(after: leftIndex)..<shortcutBindings.endIndex {
          let left = shortcutBindings[leftIndex]
          let right = shortcutBindings[rightIndex]
          guard graph.overlaps(left.context, right.context) else { continue }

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

import IbudoCore
import Observation
import os

/// The shortcut map and router behind one reference, so every copy of the command-routing
/// runtime sees a keymap reload without being rebuilt.
@MainActor @Observable
public final class ShortcutRuntimeState {
  public private(set) var shortcutMap: EffectiveShortcutMap
  public private(set) var router: ShortcutRouter
  public private(set) var diagnostics: [ShortcutResolutionDiagnostic]
  public private(set) var conflictDiagnostics: [ShortcutConflictDiagnostic]
  @ObservationIgnored private var appliedInputs: Inputs?
  /// The latest map for `@Sendable` readers such as palette row builders, which can't touch the actor.
  public nonisolated let latestMap: OSAllocatedUnfairLock<EffectiveShortcutMap>

  private struct Inputs: Equatable {
    let keymap: IbudoKeymap
    let leader: ConfiguredLeaderShortcut?
  }

  public init(
    shortcutMap: EffectiveShortcutMap,
    router: ShortcutRouter,
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic]
  ) {
    self.shortcutMap = shortcutMap
    latestMap = OSAllocatedUnfairLock(initialState: shortcutMap)
    self.router = router
    self.diagnostics = diagnostics
    self.conflictDiagnostics = conflictDiagnostics
  }

  public convenience init(
    keymap: IbudoKeymap, leader: ConfiguredLeaderShortcut?, registry: ActionRegistry
  ) {
    let result = EffectiveShortcutMap.build(
      keymap: keymap, configuredLeader: leader, registry: registry)
    self.init(
      shortcutMap: result.map, router: ShortcutRouter(map: result.map),
      diagnostics: result.diagnostics, conflictDiagnostics: result.conflictDiagnostics)
    appliedInputs = Inputs(keymap: keymap, leader: leader)
  }

  /// Returns whether the inputs differed from the last applied ones and the map was rebuilt.
  @discardableResult
  public func rebuild(
    keymap: IbudoKeymap, leader: ConfiguredLeaderShortcut?, registry: ActionRegistry
  ) -> Bool {
    let inputs = Inputs(keymap: keymap, leader: leader)
    guard inputs != appliedInputs else { return false }
    let result = EffectiveShortcutMap.build(
      keymap: keymap, configuredLeader: leader, registry: registry)
    shortcutMap = result.map
    latestMap.withLock { $0 = result.map }
    router = ShortcutRouter(map: result.map)
    diagnostics = result.diagnostics
    conflictDiagnostics = result.conflictDiagnostics
    appliedInputs = inputs
    return true
  }
}

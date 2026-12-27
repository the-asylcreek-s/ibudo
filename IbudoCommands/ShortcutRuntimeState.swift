import Foundation
import IbudoCore

/// The shortcut map and router behind one reference, so every copy of the command-routing
/// runtime sees a keymap reload without being rebuilt. Reads and rebuilds are lock-protected,
/// so `@Sendable` readers such as palette row builders can use it from any thread.
public final class ShortcutRuntimeState: @unchecked Sendable {
  private struct Inputs: Equatable {
    let keymap: IbudoKeymap
    let leader: ConfiguredLeaderShortcut?
  }

  private struct Snapshot {
    var shortcutMap: EffectiveShortcutMap
    var router: ShortcutRouter
    var diagnostics: [ShortcutResolutionDiagnostic]
    var conflictDiagnostics: [ShortcutConflictDiagnostic]
    var inputs: Inputs?
  }

  private let lock = NSLock()
  private var snapshot: Snapshot

  /// The keymap the map was built from. Nil when the map was handed in ready made.
  public var keymap: IbudoKeymap? { read(\.inputs?.keymap) }
  public var shortcutMap: EffectiveShortcutMap { read(\.shortcutMap) }
  public var router: ShortcutRouter { read(\.router) }
  public var diagnostics: [ShortcutResolutionDiagnostic] { read(\.diagnostics) }
  public var conflictDiagnostics: [ShortcutConflictDiagnostic] { read(\.conflictDiagnostics) }

  public init(
    shortcutMap: EffectiveShortcutMap,
    router: ShortcutRouter,
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic]
  ) {
    snapshot = Snapshot(
      shortcutMap: shortcutMap, router: router, diagnostics: diagnostics,
      conflictDiagnostics: conflictDiagnostics, inputs: nil)
  }

  public convenience init(
    keymap: IbudoKeymap, leader: ConfiguredLeaderShortcut?, registry: ActionRegistry
  ) {
    let result = EffectiveShortcutMap.build(
      keymap: keymap, configuredLeader: leader, registry: registry)
    self.init(
      shortcutMap: result.map, router: ShortcutRouter(map: result.map),
      diagnostics: result.diagnostics, conflictDiagnostics: result.conflictDiagnostics)
    snapshot.inputs = Inputs(keymap: keymap, leader: leader)
  }

  /// Returns whether the inputs differed from the last applied ones and the map was rebuilt.
  @discardableResult
  public func rebuild(
    keymap: IbudoKeymap, leader: ConfiguredLeaderShortcut?, registry: ActionRegistry
  ) -> Bool {
    let inputs = Inputs(keymap: keymap, leader: leader)
    lock.lock()
    let unchanged = snapshot.inputs == inputs
    lock.unlock()
    guard !unchanged else { return false }
    let result = EffectiveShortcutMap.build(
      keymap: keymap, configuredLeader: leader, registry: registry)
    lock.lock()
    snapshot = Snapshot(
      shortcutMap: result.map, router: ShortcutRouter(map: result.map),
      diagnostics: result.diagnostics, conflictDiagnostics: result.conflictDiagnostics,
      inputs: inputs)
    lock.unlock()
    return true
  }

  private func read<Value>(_ keyPath: KeyPath<Snapshot, Value>) -> Value {
    lock.lock()
    defer { lock.unlock() }
    return snapshot[keyPath: keyPath]
  }
}

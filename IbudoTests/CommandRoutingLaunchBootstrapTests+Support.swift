import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoAppShell

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

extension CommandRoutingLaunchBootstrapTests {
  enum RuntimeTraceParseError: Error {
    case missingTraceLine(name: String)
  }

  enum StubFailure: Error {
    case generic
  }

  final class ActivityDraftCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var drafts: [ActivityEventDraft] = []

    func append(_ draft: ActivityEventDraft) {
      lock.lock()
      defer { lock.unlock() }
      drafts.append(draft)
    }

    func values() -> [ActivityEventDraft] {
      lock.lock()
      defer { lock.unlock() }
      return drafts
    }
  }

  final class SnapshotRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var captured: ActionContextSnapshot?

    var value: ActionContextSnapshot? {
      get {
        lock.lock()
        defer { lock.unlock() }
        return captured
      }
      set {
        lock.lock()
        defer { lock.unlock() }
        captured = newValue
      }
    }
  }

  final class DispatchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int {
      lock.lock()
      defer { lock.unlock() }
      return value
    }

    func increment() {
      lock.lock()
      defer { lock.unlock() }
      value += 1
    }
  }

  final class AsyncDispatchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var asyncValue = 0
    private var syncValue = 0

    var asyncCount: Int {
      lock.withLock { asyncValue }
    }

    var syncCount: Int {
      lock.withLock { syncValue }
    }

    func incrementAsync() {
      lock.withLock { asyncValue += 1 }
    }

    func incrementSync() {
      lock.withLock { syncValue += 1 }
    }
  }

  @MainActor
  final class ManualLeaderTimeoutHandle: CommandRoutingLeaderTimeoutHandle, @unchecked Sendable {
    private(set) var isCancelled = false

    func cancel() {
      isCancelled = true
    }
  }

  @MainActor
  final class ManualLeaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling,
    @unchecked Sendable
  {
    struct ScheduledTimeout {
      let milliseconds: Int
      let handle: ManualLeaderTimeoutHandle
      let fire: @MainActor () -> Void
    }

    private(set) var scheduledTimeouts: [ScheduledTimeout] = []

    func schedule(
      afterMilliseconds milliseconds: Int,
      fire: @escaping @MainActor () -> Void
    ) -> CommandRoutingLeaderTimeoutHandle {
      let handle = ManualLeaderTimeoutHandle()
      scheduledTimeouts.append(
        ScheduledTimeout(milliseconds: milliseconds, handle: handle, fire: fire)
      )
      return handle
    }

    func fireTimeout(at index: Int) {
      scheduledTimeouts[index].fire()
    }
  }

  final class ConfirmationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var confirmations: [ActionDispatchConfirmation] = []

    func append(_ confirmation: ActionDispatchConfirmation) {
      lock.lock()
      defer { lock.unlock() }
      confirmations.append(confirmation)
    }

    func values() -> [ActionDispatchConfirmation] {
      lock.lock()
      defer { lock.unlock() }
      return confirmations
    }
  }

  final class FakeCommandRoutingMonitor: CommandRoutingMonitoring {
    private(set) var installCallCount = 0
    private let route: (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision
    private let eventFilter: (NSEvent) -> Bool

    init(
      route: @escaping (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision,
      eventFilter: @escaping (NSEvent) -> Bool = { _ in true }
    ) {
      self.route = route
      self.eventFilter = eventFilter
    }

    func install() {
      installCallCount += 1
    }

    func route(event: NSEvent, keyEvent: ShortcutKeyEvent) -> ShortcutRouteDecision {
      guard eventFilter(event) else {
        return .appKitPassthrough
      }
      return route(event, keyEvent)
    }
  }

  final class InMemoryTraceLineSink: @unchecked Sendable {
    private(set) var lines: [String] = []

    func enqueue(_ line: String) {
      lines.append(line)
    }
  }

  func bootstrapResult(
    config: IbudoConfig = .defaults,
    keymap: IbudoKeymap
  ) -> ConfigurationBootstrapResult {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

    return ConfigurationBootstrapResult(
      config: config,
      keymap: keymap,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .defaulted,
      diagnostics: []
    )
  }

  static func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeTraceParseError.missingTraceLine(name: name)
    }

    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  func defaultShellActionContext() -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: nil,
      workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
      activePanelMode: .files
    )
  }

  func keyEvent(
    characters: String,
    modifierFlags: NSEvent.ModifierFlags,
    keyCode: UInt16,
    windowNumber: Int = 0,
    timestamp: TimeInterval = 0
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: modifierFlags,
      timestamp: timestamp,
      windowNumber: windowNumber,
      context: nil,
      characters: characters,
      charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: keyCode
    )!
  }

  func actionDescriptor(
    id: ActionID,
    counter: DispatchCounter,
    context: KeymapContext
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: id.rawValue,
      category: .system,
      context: context,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in
        counter.increment()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
  }

  func asyncSecretInsertionDescriptor(
    id: ActionID,
    counter: AsyncDispatchCounter
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: id.rawValue,
      category: .ssh,
      context: .sshPane,
      payloadSchema: .empty,
      sideEffects: .mutatesExternalState,
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      asyncHandler: { request, _, _, _ in
        counter.incrementAsync()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      handler: { request, _, _ in
        counter.incrementSync()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
  }

  func secretInsertionRuntime(
    keymap: IbudoKeymap,
    counter: AsyncDispatchCounter,
    announce: @escaping @MainActor (String) -> Void
  ) throws -> CommandRoutingRuntime {
    let registry = try ActionRegistry(descriptors: [
      asyncSecretInsertionDescriptor(
        id: SSHSecretInsertionActionID.loginPassword,
        counter: counter)
    ])
    return CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry,
      sshSecretInsertionAnnouncer: announce)
  }

  func runtimeWithCountingAction(
    actionID: ActionID,
    shortcut: Shortcut,
    context: KeymapContext,
    counter: DispatchCounter
  ) throws -> CommandRoutingRuntime {
    let keymap = IbudoKeymap(
      bindings: [
        KeymapBinding(
          context: context,
          shortcut: shortcut,
          value: .action(actionID, payload: [:])
        )
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: actionID, counter: counter, context: context)
    ])
    let configuration = bootstrapResult(keymap: keymap)
    return CommandRoutingLaunchBootstrap.runtime(configuration: configuration, registry: registry)
  }

  func confirmationRetryRuntime(
    actionID: ActionID,
    shortcut: Shortcut?,
    context: KeymapContext,
    prompt: ActionConfirmationPrompt,
    recorder: ConfirmationRecorder
  ) throws -> CommandRoutingRuntime {
    let keymap = IbudoKeymap(
      bindings: shortcut.map {
        [
          KeymapBinding(
            context: context,
            shortcut: $0,
            value: .action(actionID, payload: [:])
          )
        ]
      } ?? []
    )
    let descriptor = ActionDescriptor(
      id: actionID,
      title: actionID.rawValue,
      category: .pane,
      context: context,
      payloadSchema: .empty,
      sideEffects: .mutatesSession,
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, confirmation in
        recorder.append(confirmation)
        switch confirmation {
        case .none:
          return .requiresConfirmation(prompt)
        case .confirmed(let id) where id == prompt.id:
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        case .confirmed:
          return .failed(
            ActionDispatchFailure(
              message: "Wrong confirmation.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: request.id,
                domain: .system,
                severity: .error,
                recovery: .retryable,
                message: "Wrong confirmation.",
                diagnosticCode: "wrong_confirmation"
              )
            ))
        }
      }
    )
    let registry = try ActionRegistry(descriptors: [descriptor])
    let configuration = bootstrapResult(keymap: keymap)
    return CommandRoutingLaunchBootstrap.runtime(configuration: configuration, registry: registry)
  }
}

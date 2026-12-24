import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoTerminalRuntime
import SwiftUI

/// Every window uses the one local server, so they share its startup and the decision to update it.
@MainActor
@Observable
final class LocalServerStartup {
  /// Nil once the workspace may appear.
  private(set) var phase: LocalServerStartupPhase? = .starting
  /// Shown in the bottom-right corner only after the background check confirms the server is outdated.
  private(set) var outdatedNotice: LocalServerOutdatedNotice?
  private var begun = false
  private var runGeneration = 0
  private var task: Task<Void, Never>?
  private var backgroundCheckTask: Task<Void, Never>?
  private var outdatedRestartTask: Task<Void, Never>?
  private let probeRunning: (@MainActor () async throws -> Bool)?
  private let ensureRunning: @MainActor () async throws -> Bool
  private let restartServer: @MainActor () async throws -> Void
  private let prepareStorage: (@MainActor () async throws -> Void)?
  private let checkOutdatedServer: @MainActor () async throws -> Void
  private var prepareWorkspace: (@MainActor () async throws -> Void)?
  /// Run after this app replaces the server, for services still bound to the old one.
  var didRestart: [@MainActor () -> Void] = []
  var didBecomeReady: (@MainActor () -> Void)?

  init(
    probeRunning: (@MainActor () async throws -> Bool)? = nil,
    ensureRunning: @escaping @MainActor () async throws -> Bool,
    restartServer: @escaping @MainActor () async throws -> Void,
    prepareStorage: (@MainActor () async throws -> Void)? = nil,
    checkOutdatedServer: @escaping @MainActor () async throws -> Void = {}
  ) {
    self.probeRunning = probeRunning
    self.ensureRunning = ensureRunning
    self.restartServer = restartServer
    self.prepareStorage = prepareStorage
    self.checkOutdatedServer = checkOutdatedServer
  }

  func begin(
    prepareWorkspace: (@MainActor () async throws -> Void)? = nil
  ) {
    guard !begun else { return }
    begun = true
    self.prepareWorkspace = prepareWorkspace
    start()
  }

  func start() {
    backgroundCheckTask?.cancel()
    backgroundCheckTask = nil
    outdatedNotice = nil
    run {
      if let probeRunning = self.probeRunning, try await probeRunning() {
        return .probed
      }
      let outdated = try await self.ensureRunning()
      if outdated {
        try await self.checkOutdatedServer()
      }
      return .ensured(outdated: outdated)
    }
  }

  func restart() {
    backgroundCheckTask?.cancel()
    backgroundCheckTask = nil
    outdatedNotice = nil
    run(afterOwnerRestart: phase == .ownedByAnotherCopy) {
      try await self.restartServer()
      for invalidate in self.didRestart { invalidate() }
      return .ensured(outdated: false)
    }
  }

  func dismissOutdatedNotice() {
    backgroundCheckTask?.cancel()
    backgroundCheckTask = nil
    guard outdatedNotice != .restarting else { return }
    outdatedNotice = nil
  }

  func restartFromOutdatedNotice() {
    guard outdatedRestartTask == nil else { return }
    switch outdatedNotice {
    case .available, .failed:
      break
    case .restarting, nil:
      return
    }
    backgroundCheckTask?.cancel()
    backgroundCheckTask = nil
    outdatedNotice = .restarting
    outdatedRestartTask = Task {
      defer { outdatedRestartTask = nil }
      do {
        try await self.restartServer()
        for invalidate in self.didRestart { invalidate() }
        self.outdatedNotice = nil
      } catch {
        self.outdatedNotice = .failed(Self.failureMessage(for: error))
      }
    }
  }

  private enum ReachOutcome {
    case probed
    case ensured(outdated: Bool)

    var isProbed: Bool {
      if case .probed = self { return true }
      return false
    }
  }

  /// Completes startup synchronously when a warm preflight already finished before the first
  /// window is created, avoiding any blank startup frame on warm relaunch.
  func completeWarmStartSynchronously() {
    guard phase == .starting else { return }
    runGeneration += 1
    task?.cancel()
    task = nil
    prepareWorkspace = nil
    didBecomeReady?()
    phase = nil
    scheduleBackgroundOutdatedCheck()
  }

  /// Finishes a warm start whose workspace is already composed and only awaits policy publication.
  func completeWarmStart(after pendingPolicy: Task<Void, Never>) {
    guard phase == .starting else { return }
    runGeneration += 1
    let myGeneration = runGeneration
    task?.cancel()
    prepareWorkspace = nil
    task = Task {
      defer {
        if self.runGeneration == myGeneration { self.task = nil }
      }
      await pendingPolicy.value
      guard self.runGeneration == myGeneration, !Task.isCancelled else { return }
      self.didBecomeReady?()
      self.phase = nil
      self.scheduleBackgroundOutdatedCheck()
    }
  }

  func failWarmStartSynchronously(_ error: Error) {
    guard phase == .starting else { return }
    runGeneration += 1
    task?.cancel()
    task = nil
    applyFailure(error, afterOwnerRestart: false)
  }

  private func run(
    afterOwnerRestart: Bool = false,
    _ reach: @escaping () async throws -> ReachOutcome
  ) {
    guard task == nil else { return }
    runGeneration += 1
    let myGeneration = runGeneration
    phase = .starting
    task = Task {
      defer {
        if self.runGeneration == myGeneration { self.task = nil }
      }
      guard !Task.isCancelled else { return }
      do {
        var outcome = try await reach()
        guard self.runGeneration == myGeneration, !Task.isCancelled else { return }
        do {
          try await finishWorkspacePreparation()
        } catch where Self.isTransientDisconnect(error) && outcome.isProbed {
          guard self.runGeneration == myGeneration, !Task.isCancelled else { return }
          // The probed server exited between hello and workspace load; start a fresh one once.
          let outdated = try await self.ensureRunning()
          if outdated {
            try await self.checkOutdatedServer()
          }
          outcome = .ensured(outdated: outdated)
          try await finishWorkspacePreparation()
        }
        guard self.runGeneration == myGeneration, !Task.isCancelled else { return }
        didBecomeReady?()
        phase = nil
        switch outcome {
        case .probed:
          scheduleBackgroundOutdatedCheck()
        case .ensured(let outdated):
          if outdated { outdatedNotice = .available }
        }
      } catch {
        guard self.runGeneration == myGeneration, !Task.isCancelled else { return }
        applyFailure(error, afterOwnerRestart: afterOwnerRestart)
      }
    }
  }

  private func applyFailure(_ error: Error, afterOwnerRestart: Bool) {
    switch error {
    case is ManagedSSHServerBootstrap.SessionMethodsMissing:
      phase = .sessionRestartRequired
    case is LocalServerService.IncompatibleServer:
      phase = .incompatible
    case ServerServiceError.remote(let code, let message):
      phase = code == "local_owner_required" && !afterOwnerRestart
        ? .ownedByAnotherCopy : .failed(message)
    default:
      phase = .failed(Self.failureMessage(for: error))
    }
  }

  private func finishWorkspacePreparation() async throws {
    if let prepareStorage {
      try await prepareStorage()
    } else {
      try await prepareWorkspace?()
      prepareWorkspace = nil
    }
  }

  private func scheduleBackgroundOutdatedCheck() {
    backgroundCheckTask?.cancel()
    backgroundCheckTask = Task {
      defer { backgroundCheckTask = nil }
      do {
        let outdated = try await self.ensureRunning()
        guard !Task.isCancelled else { return }
        guard outdated else { return }
        try await self.checkOutdatedServer()
        guard !Task.isCancelled else { return }
        if self.phase == nil, self.outdatedNotice == nil {
          self.outdatedNotice = .available
        }
      } catch {
        // Only surface the notice once outdatedness is confirmed; never disrupt a live workspace.
      }
    }
  }

  private static func isTransientDisconnect(_ error: Error) -> Bool {
    switch error {
    case ServerServiceError.disconnected, ServerServiceError.transport, ServerServiceError.timeout:
      true
    default:
      false
    }
  }

  private static func failureMessage(for error: Error) -> String {
    switch error {
    case ServerServiceError.timeout:
      "The local server did not respond in time."
    case ServerServiceError.disconnected:
      "The local server disconnected."
    default:
      error.localizedDescription
    }
  }
}

/// Keep terminal surfaces out of the window until the local service is ready.
struct LocalServerStartupView<Content: View>: View {
  let startup: LocalServerStartup?
  @ViewBuilder let content: () -> Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var revealStartingIndicator = false
  @State private var hadVisibleStartupScreen = false

  private var startingIndicatorDelay: Duration { .milliseconds(180) }

  var body: some View {
    ZStack {
      if startup?.phase == nil {
        content()
      }
      // Only the startup screen fades, and only when it was actually revealed to the user.
      ZStack {
        if let startup, let phase = startup.phase {
          let showsIndicator = phase != .starting || revealStartingIndicator
          LocalServerStartupScreen(
            phase: phase,
            showsStartingIndicator: showsIndicator,
            retry: startup.start,
            restart: startup.restart
          )
          .task(id: phase) {
            if phase != .starting {
              hadVisibleStartupScreen = true
              return
            }
            revealStartingIndicator = false
            try? await Task.sleep(for: startingIndicatorDelay)
            guard !Task.isCancelled, startup.phase == .starting else { return }
            revealStartingIndicator = true
            hadVisibleStartupScreen = true
          }
          .transition(.opacity)
        }
      }
      .animation(
        hadVisibleStartupScreen && !reduceMotion ? .easeOut(duration: 0.25) : nil,
        value: startup?.phase == nil
      )
    }
    .overlay(alignment: .bottomTrailing) {
      if let startup, startup.phase == nil {
        LocalServerOutdatedToastOverlay(
          notice: startup.outdatedNotice,
          restart: startup.restartFromOutdatedNotice,
          dismiss: startup.dismissOutdatedNotice
        )
      }
    }
  }
}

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
  private var begun = false
  private var task: Task<Void, Never>?
  private let ensureRunning: @MainActor () async throws -> Bool
  private let restartServer: @MainActor () async throws -> Void
  private let prepareStorage: (@MainActor () async throws -> Void)?
  private let checkOutdatedServer: @MainActor () async throws -> Void
  private var prepareWorkspace: (@MainActor () async throws -> Void)?
  /// Run after this app replaces the server, for services still bound to the old one.
  var didRestart: [@MainActor () -> Void] = []
  var didBecomeReady: (@MainActor () -> Void)?

  init(
    ensureRunning: @escaping @MainActor () async throws -> Bool,
    restartServer: @escaping @MainActor () async throws -> Void,
    prepareStorage: (@MainActor () async throws -> Void)? = nil,
    checkOutdatedServer: @escaping @MainActor () async throws -> Void = {}
  ) {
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
    run {
      guard try await self.ensureRunning() else { return nil }
      try await self.checkOutdatedServer()
      return .outdated
    }
  }

  func restart() {
    run(afterOwnerRestart: phase == .ownedByAnotherCopy) {
      try await self.restartServer()
      for invalidate in self.didRestart { invalidate() }
      return nil
    }
  }

  func keepRunning() {
    guard phase == .outdated else { return }
    run { nil }
  }

  private func run(
    afterOwnerRestart: Bool = false,
    _ reach: @escaping () async throws -> LocalServerStartupPhase?
  ) {
    guard task == nil else { return }
    phase = .starting
    task = Task {
      defer { task = nil }
      do {
        let nextPhase = try await reach()
        if nextPhase == nil {
          if let prepareStorage {
            try await prepareStorage()
          } else {
            try await prepareWorkspace?()
            prepareWorkspace = nil
          }
          didBecomeReady?()
        }
        phase = nextPhase
      } catch is ManagedSSHServerBootstrap.SessionMethodsMissing {
        phase = .sessionRestartRequired
      } catch is LocalServerService.IncompatibleServer {
        phase = .incompatible
      } catch ServerServiceError.remote(let code, let message) {
        phase = code == "local_owner_required" && !afterOwnerRestart
          ? .ownedByAnotherCopy : .failed(message)
      } catch ServerServiceError.timeout {
        phase = .failed("The local server did not respond in time.")
      } catch ServerServiceError.disconnected {
        phase = .failed("The local server disconnected.")
      } catch {
        phase = .failed(error.localizedDescription)
      }
    }
  }
}

/// Keep terminal surfaces out of the window until the local service is ready.
struct LocalServerStartupView<Content: View>: View {
  let startup: LocalServerStartup?
  let prepareWorkspace: @MainActor () async throws -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    ZStack {
      if startup?.phase == nil {
        content()
      }
      // Only the startup screen fades: fading the workspace would fade its terminal surfaces.
      ZStack {
        if let startup, let phase = startup.phase {
          LocalServerStartupScreen(
            phase: phase, retry: startup.start, restart: startup.restart,
            keepRunning: startup.keepRunning
          )
          .task { startup.begin(prepareWorkspace: prepareWorkspace) }
          .transition(.opacity)
        }
      }
      .chromeAnimation(.easeOut(duration: 0.25), value: startup?.phase == nil)
    }
  }
}

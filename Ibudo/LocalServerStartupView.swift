import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoTerminalRuntime
import SwiftUI

/// Every window uses the one local server, so they share its startup and the decision to update it.
@MainActor
@Observable
final class LocalServerStartup {
  static let shared = LocalServerStartup()
  /// Nil once the workspace may appear.
  private(set) var phase: LocalServerStartupPhase? = .starting
  private var begun = false
  private var task: Task<Void, Never>?
  private let ensureRunning: @MainActor (String) async throws -> Bool
  private let restartServer: @MainActor (String) async throws -> Void
  private let prepareStorage: (@MainActor () async throws -> Void)?
  private let checkOutdatedServer: @MainActor () async throws -> Void
  private var prepareWorkspace: (@MainActor (ServerSessionService) async throws -> Void)?
  /// Run after this app replaces the server, for services still bound to the old one.
  var didRestart: [@MainActor () -> Void] = []
  var didBecomeReady: (@MainActor () -> Void)?

  init(
    ensureRunning: @escaping @MainActor (String) async throws -> Bool = {
      try await LocalServerService.shared.ensureRunning(socketPath: $0)
    },
    restartServer: @escaping @MainActor (String) async throws -> Void = {
      try await LocalServerService.shared.restart(socketPath: $0)
    },
    prepareStorage: (@MainActor () async throws -> Void)? = nil,
    checkOutdatedServer: (@MainActor () async throws -> Void)? = nil
  ) {
    self.ensureRunning = ensureRunning
    self.restartServer = restartServer
    self.prepareStorage = prepareStorage
    self.checkOutdatedServer = checkOutdatedServer ?? {
      if prepareStorage == nil { try await ManagedSSHServerBootstrap.checkCapabilities() }
    }
  }

  func begin(
    prepareWorkspace: (@MainActor (ServerSessionService) async throws -> Void)? = nil
  ) {
    guard !begun else { return }
    begun = true
    self.prepareWorkspace = prepareWorkspace
    start()
  }

  func start() {
    run { path in
      guard try await self.ensureRunning(path) else { return nil }
      try await self.checkOutdatedServer()
      return .outdated
    }
  }

  func restart() {
    run {
      try await self.restartServer($0)
      for invalidate in self.didRestart { invalidate() }
      return nil
    }
  }

  func keepRunning() {
    guard phase == .outdated else { return }
    run { _ in nil }
  }

  private func run(_ reach: @escaping (String) async throws -> LocalServerStartupPhase?) {
    guard task == nil else { return }
    phase = .starting
    let socketPath = LocalTerminalServer.socketPath
    task = Task {
      defer { task = nil }
      do {
        let nextPhase = try await reach(socketPath)
        if nextPhase == nil {
          if let prepareStorage {
            try await prepareStorage()
          } else {
            let service = try await ManagedSSHServerBootstrap.bindStorage()
            try await prepareWorkspace?(service)
            prepareWorkspace = nil
          }
          didBecomeReady?()
        }
        phase = nextPhase
      } catch is ManagedSSHServerBootstrap.SessionMethodsMissing {
        phase = .sessionRestartRequired
      } catch is LocalServerService.IncompatibleServer {
        phase = .incompatible
      } catch ServerServiceError.remote(_, let message) {
        phase = .failed(message)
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
  let prepareWorkspace: @MainActor (ServerSessionService) async throws -> Void
  @ViewBuilder let content: () -> Content

  private var startup: LocalServerStartup? {
    LocalTerminalServer.isRunningUnderXCTest ? nil : .shared
  }

  var body: some View {
    Group {
      if let startup, let phase = startup.phase {
        LocalServerStartupScreen(
          phase: phase, retry: startup.start, restart: startup.restart,
          keepRunning: startup.keepRunning
        )
        .task { startup.begin(prepareWorkspace: prepareWorkspace) }
      } else {
        content()
      }
    }
  }
}

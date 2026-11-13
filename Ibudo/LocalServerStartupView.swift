import IbudoAppShell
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
  /// Run after this app replaces the server, for services still bound to the old one.
  var didRestart: [@MainActor () -> Void] = []

  func begin() {
    guard !begun else { return }
    begun = true
    start()
  }

  func start() { run { try await LocalServerService.shared.ensureRunning(socketPath: $0) ? .outdated : nil } }

  func restart() {
    run {
      try await LocalServerService.shared.restart(socketPath: $0)
      await MainActor.run { LocalServerStartup.shared.didRestart.forEach { $0() } }
      return nil
    }
  }

  func keepRunning() {
    guard phase == .outdated else { return }
    phase = nil
  }

  private func run(_ reach: @escaping (String) async throws -> LocalServerStartupPhase?) {
    guard task == nil else { return }
    phase = .starting
    let socketPath = LocalTerminalServer.socketPath
    task = Task {
      defer { task = nil }
      do {
        phase = try await reach(socketPath)
      } catch is LocalServerService.IncompatibleServer {
        phase = .incompatible
      } catch {
        phase = .failed(error.localizedDescription)
      }
    }
  }
}

/// Keep terminal surfaces out of the window until the local service is ready.
struct LocalServerStartupView<Content: View>: View {
  @ViewBuilder let content: () -> Content

  private var startup: LocalServerStartup? {
    LocalTerminalServer.isRunningUnderXCTest ? nil : .shared
  }

  var body: some View {
    Group {
      if let startup, let phase = startup.phase {
        LocalServerStartupScreen(
          phase: phase, retry: startup.start, restart: startup.restart, keepRunning: startup.keepRunning
        )
        .task { startup.begin() }
      } else {
        content()
      }
    }
  }
}

import IbudoAppShell
import IbudoTerminalRuntime
import SwiftUI

/// Keep terminal surfaces out of the window until the local service is ready.
struct LocalServerStartupView<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @State private var ready = false
  @State private var failure: String?
  @State private var attempt = 0

  private var socketPath: String? {
    #if IBUDO_SERVER_LAB
      guard !AppDiagnosticsBootstrap.isRunningUnderXCTest(environment: ProcessInfo.processInfo.environment)
      else { return nil }
      return DebugSettingsEnvironment.root()?.appendingPathComponent("server/server.sock").path
    #else
      return nil
    #endif
  }

  var body: some View {
    Group {
      if socketPath == nil || ready {
        content()
      } else {
        LocalServerStartupScreen(failure: failure, retry: { attempt += 1 })
        .task(id: attempt) {
          failure = nil
          guard let socketPath else { return }
          do {
            try await LocalServerService.shared.ensureRunning(socketPath: socketPath)
            guard !Task.isCancelled else { return }
            ready = true
          } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
          }
        }
      }
    }
  }
}

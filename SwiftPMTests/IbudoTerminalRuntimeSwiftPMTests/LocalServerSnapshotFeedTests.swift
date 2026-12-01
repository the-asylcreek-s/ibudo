import AppKit
import Foundation
import GhosttyTerminal
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct LocalServerSnapshotFeedTests {
  /// Each OSC 4 entry puts a color_change message on Ghostty's 64-slot app mailbox, which only a
  /// main-thread tick drains. The snapshot goes to the surface in one call and must still be parsed
  /// without the test (the main thread) ticking by hand.
  @Test(.timeLimit(.minutes(1)))
  func paletteHeavySnapshotParsesFromOneWrite() async throws {
    let session = LocalServerTerminalSession(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      terminalID: "shared", cwd: nil, environment: [:])
    let controller = TerminalController()
    session.controller = controller
    let view = AppTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
    view.configuration = TerminalSurfaceOptions(backend: .inMemory(session.memory))
    view.controller = controller
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    defer {
      window.contentView = nil
      view.controller = nil
      session.retire()
      withExtendedLifetime(controller) {}
    }
    session.attachSurface()

    let palette = (0..<256).map { "\u{1b}]4;\($0);rgb:\(hex($0))/10/20\u{07}" }.joined()
    let snapshot =
      "\u{1b}c\u{1b}[?2026h\u{1b}]12;rgb:aa/bb/cc\u{07}" + palette
      + "\u{1b}[2J\u{1b}[1;1HSNAPSHOT_CELLS\u{1b}[?2026l"
    let event: [String: Any] = [
      "type": "snapshot", "sizeOwner": true, "cols": 80, "rows": 24,
      "data": Data(snapshot.utf8).base64EncodedString(),
    ]
    session.receive(try JSONSerialization.data(withJSONObject: event))

    for _ in 0..<500 where session.memory.readViewportText()?.hasPrefix("SNAPSHOT_CELLS") != true {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(session.memory.readViewportText()?.hasPrefix("SNAPSHOT_CELLS") == true)
  }

  private func hex(_ value: Int) -> String {
    String(format: "%02x", value)
  }
}

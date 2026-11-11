import AppKit
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct LocalServerTerminalSessionTests {
  @Test func recreateUsesThePanesCurrentDirectory() throws {
    let current = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-recreate-cwd-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: current, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: current) }
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServer: (unreachableLocalServerSocketPath, { _, _, _ in NSView() }))
    let paneID = PaneContentID("pane-local-server-cwd")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    #expect(session.cwd == "/")

    adapter.terminalDidChangeWorkingDirectory(paneID, path: current)
    #expect(session.cwd == current)

    // The pane's reported directory ignores paths that no longer exist, so the session must too.
    adapter.terminalDidChangeWorkingDirectory(paneID, path: current + "/missing")
    #expect(session.cwd == current)
  }
}

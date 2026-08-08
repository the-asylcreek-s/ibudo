import Foundation
import IbudoCommands
import IbudoCore
import XCTest

extension RuntimeLaunchBootstrapNvimTargetingTests {
  func testNvimFileActionRefreshesLiveTmuxSurfaceBeforeSelectingProvider() async throws {
    let rpc = NvimTargetingRecordingRPCClient()
    let tmux = NvimTargetingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let runtime = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("visible.swift")
    try "let visible = true\n".write(to: file, atomically: true, encoding: .utf8)
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.openFileInCurrentWindow],
      instanceID: "nvim-3",
      tmuxPaneID: "%3",
      directory: directory
    )
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.openFileInCurrentWindow],
      instanceID: "nvim-7",
      tmuxPaneID: "%7",
      directory: directory
    )
    try await registerTmux(runtime, paneID: paneID)

    _ = runtime.openFileInRegisteredNvim(
      NvimOpenFileRequest(path: file.path, mode: .currentWindow, paneID: nil),
      context: runtime.currentActionContext()
    )
    await tmux.setClientPaneID("%7")
    _ = runtime.openFileInRegisteredNvim(
      NvimOpenFileRequest(path: file.path, mode: .currentWindow, paneID: nil),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(rpc.openFileRequests.map(\.instanceID), ["nvim-3", "nvim-7"])
  }
}

import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

/// ⌘P Files search in a focused SSH terminal reads the folder its context prefers: nvim, the tmux
/// active pane, then the shell's cwd.
extension ForwardedFilesOwnershipTests {
  private func focusTerminal(in runtime: IbudoRuntime) {
    let tabID = runtime.workspaceTabStore.selectedTabID
    assertSSHDiffAction(runtime.actionDispatcher.dispatch(
      .init(id: "pane.focus", payload: [
        "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string("nested-pane"),
      ]), context: runtime.currentActionContextSnapshot()))
  }

  private func publishTool(
    _ kind: RemoteToolKind, cwd: String, buffers: [String] = [], to ssh: OwnerPaneService,
    runtime: IbudoRuntime
  ) async throws {
    let resource = OwnerPaneService.persistedResource(
      owner: ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch"))
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: OwnerPaneService.helperID, paneContentID: resource.terminalID,
      connectionGeneration: resource.generation)
    let registration = RemoteToolRegistration(
      address: .init(session: session, toolKind: kind, toolInstanceID: "\(kind)", toolGeneration: 1),
      registrationID: "fixture-\(kind)", registrationGeneration: 1, capabilityID: "\(kind)-capability",
      cwd: cwd,
      tmux: kind == .tmux ? .init(serverID: "51", sessionID: "$0", windowID: "@0", paneID: "%0") : nil,
      capabilities: kind == .nvim ? ["nvim.open"] : ["tmux.select"], buffers: buffers)
    await ssh.publishTools(
      RemoteToolSnapshotEvent(address: session, revision: 1, registrations: [registration]))
    let source: TerminalContextCWDSource = kind == .nvim ? .nvimPlugin : .tmuxActivePane
    try await waitForFiles {
      runtime.currentActionContextSnapshot().lastTerminalLikePane?.resolvedTerminalContext?.cwdSource
        == source
    }
  }

  func testOwnerPaletteSearchesTheTerminalShellFolder() async throws {
    let (_, runtime) = try await ownerWithFocusedSSHDiff()
    focusTerminal(in: runtime)
    let palette = runtime.commandPaletteController

    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/srv/next/notes.txt"])
  }

  /// Indexed files belong to the Files scope. The unscoped palette never reads the folder, and an
  /// open nvim buffer is the only file row it can show.
  func testOwnerUnscopedPaletteDoesNotSearchTheTerminalFolder() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    focusTerminal(in: runtime)
    let palette = runtime.commandPaletteController

    palette.open(context: runtime.currentActionContextSnapshot())
    palette.updateQuery("notes")
    await palette.waitForPendingSearchForTesting()

    XCTAssertEqual(palette.flatRows.map(\.subtitle), [])
    let requests = await ssh.indexRequests
    XCTAssertEqual(requests, [])
  }

  func testOwnerPaletteSearchesTheTmuxActivePaneFolder() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    focusTerminal(in: runtime)
    try await publishTool(.tmux, cwd: "/srv/tmux", to: ssh, runtime: runtime)
    let palette = runtime.commandPaletteController

    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/srv/tmux/notes.txt"])
  }

  func testOwnerPaletteSearchesTheNvimFolder() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    focusTerminal(in: runtime)
    try await publishTool(.nvim, cwd: "/srv/nvim", to: ssh, runtime: runtime)
    let palette = runtime.commandPaletteController

    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/srv/nvim/notes.txt"])
  }

  /// The open buffer and the folder's search result of the same file are one row, so the
  /// selection survives the index answering.
  func testOwnerPaletteKeepsTheIDOfAnOpenBufferWhenItsFolderSearchAnswers() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    focusTerminal(in: runtime)
    try await publishTool(
      .nvim, cwd: "/srv/nvim", buffers: ["/srv/nvim/notes.txt"], to: ssh, runtime: runtime)
    let palette = runtime.commandPaletteController

    palette.close()
    palette.open(
      context: runtime.currentActionContextSnapshot(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("notes")
    let buffer = palette.flatRows.filter { $0.primaryAction.actionID == RemoteToolActions.openNvim }
    XCTAssertEqual(buffer.map(\.title), ["notes.txt"])
    let bufferSections = palette.results.sections.map(\.title)
    await palette.waitForPendingSearchForTesting()

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/srv/nvim/notes.txt"])
    XCTAssertEqual(palette.results.sections.filter { !$0.rows.isEmpty }.map(\.title), bufferSections)
    XCTAssertEqual(palette.flatRows.map(\.id), buffer.map(\.id))
    // Enter still opens the file in nvim, and the folder row keeps the usage it recorded before.
    XCTAssertEqual(palette.flatRows.map(\.primaryAction.actionID), [RemoteToolActions.openNvim])
    guard case .string(let pane)? = palette.flatRows.first?.secondaryActions.last?.payload?["pane_id"]
    else { return XCTFail("The folder row lost its Open Preview action") }
    XCTAssertEqual(
      palette.flatRows.first?.usageID,
      RootSearchRow.itemUsageID("ssh-file:\(pane):/srv/nvim/notes.txt"))
  }
}

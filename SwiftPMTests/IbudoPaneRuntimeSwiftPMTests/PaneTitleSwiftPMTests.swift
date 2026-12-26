import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

struct PaneTitleSwiftPMTests {
  @Test(arguments: [
    ("asyl@asyl:~/Documents/ibudo", "ibudo"),
    ("asyl@asyl: ~/Documents/ibudo", "ibudo"),
    ("root@mini:/srv/app/", "app"),
    ("asyl@asyl:~", "~"),
    ("asyl@asyl:/", "/"),
    ("nvim AppChromeStyle.swift", "nvim AppChromeStyle.swift"),
    ("git push origin main@{u}:x", "git push origin main@{u}:x"),
    ("user@example.com: hi", "user@example.com: hi"),
  ])
  func shellTitlesShowOnlyTheFolder(raw: String, shown: String) {
    #expect(ShellTitleFormatter.displayTitle(raw) == shown)
  }

  @Test func restoredFallbackShowsOnlyTheFolderUntilTheTerminalTitles() {
    let terminal = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/tmp"),
      fallbackTitle: "asyl@asyl:~/Documents/ibudo")
    let ssh = PaneContentRecord(
      id: "pane-2", displayIndex: 2, kind: .sshTerminal, fallbackTitle: "coder@gate-site:~/app")
    let preview = PaneContentRecord(
      id: "pane-3", displayIndex: 3, kind: .filePreview, fallbackTitle: "a@b:~/c")
    #expect(terminal.effectiveTitle == "ibudo")
    #expect(ssh.effectiveTitle == "app")
    #expect(preview.effectiveTitle == "a@b:~/c")
  }

  @Test(arguments: [
    ("/Users/someone/Documents/ibudo", "ibudo"),
    (NSHomeDirectory(), "~"),
    ("/", "/"),
  ])
  func untitledTerminalIsNamedAfterItsFolder(folder: String, shown: String) {
    var pane = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/tmp", reportedCWD: folder),
      fallbackTitle: "Terminal 1")
    #expect(pane.effectiveTitle == shown)
    pane.terminalContext?.titleMetadata = TerminalTitleMetadata(programTitle: "vim")
    #expect(pane.effectiveTitle == "vim")
    pane.titleOverride = "server"
    #expect(pane.effectiveTitle == "server")
  }

  @Test func windowNameFollowsFocusedPaneUntilRenamed() {
    let pane = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/tmp",
        titleMetadata: TerminalTitleMetadata(programTitle: "asyl@asyl:~/Documents/ibudo")),
      fallbackTitle: "Terminal 1")
    var tab = WorkspaceTabRecord(
      id: "tab-1", displayIndex: 1, fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "pane-1", now: Date()),
      paneContents: [pane],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-1"),
      createdAt: Date(), updatedAt: Date())
    #expect(tab.actionContextTitle == "ibudo")
    tab.userTitleOverride = "server"
    #expect(tab.actionContextTitle == "server")
  }
}

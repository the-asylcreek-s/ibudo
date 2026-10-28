import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct TmuxRootSearchSourceSwiftPMTests {
  @Test
  func emitsSessionWindowAndPaneRowsForFreshAvailableProviderWithConcretePayloads() throws {
    let rows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(tmux: Self.availableTmux()),
        activeContexts: [.terminalPane, .workspace],
        paletteOpen: false
      ))

    let session = try #require(rows.first { $0.id == "tmux-session:$2:terminal-1" })
    let window = try #require(rows.first { $0.id == "tmux-window:@2:terminal-1" })
    let pane = try #require(rows.first { $0.id == "tmux-pane:%2:terminal-1" })

    expectEqual(session.primaryAction.actionID, "tool.tmux.select_session")
    expectEqual(
      session.primaryAction.payload,
      ["tmux_session_id": .string("$2"), "pane_id": .string("terminal-1")]
    )
    expectEqual(window.primaryAction.actionID, "tool.tmux.select_window")
    expectEqual(
      window.primaryAction.payload,
      ["tmux_window_id": .string("@2"), "pane_id": .string("terminal-1")]
    )
    expectEqual(pane.primaryAction.actionID, "tool.tmux.select_pane")
    expectEqual(
      pane.primaryAction.payload,
      ["tmux_pane_id": .string("%2"), "pane_id": .string("terminal-1")]
    )
    expectEqual(session.title, "Switch to tmux session: api")
    expectEqual(session.subtitle, "Session")
    expectEqual(session.primaryAction.title, "Switch")
    expectEqual(window.title, "Switch to tmux window: editor")
    expectEqual(window.subtitle, "Window 2")
    expectEqual(window.primaryAction.title, "Switch")
    expectEqual(pane.title, "Switch to tmux pane: shell")
    expectEqual(pane.subtitle, "Pane 2 in server")
    expectEqual(pane.primaryAction.title, "Switch")
  }

  @Test
  func emitsNoRowsForUnavailableStaleInvalidNotRegisteredOrUnsupportedProviders() {
    for status in [
      TerminalContextProviderStatus.unavailable,
      .stale,
      .invalid,
      .notRegistered,
      .notApplicable,
    ] {
      let rows = TmuxRootSearchSource().rows(
        context: RootSearchContext(
          capturedActionContext: Self.context(
            tmux: Self.availableTmux(status: status)
          ),
          activeContexts: [.terminalPane],
          paletteOpen: false
        ))

      expectTrue(rows.isEmpty, "status \(status.rawValue) should not emit tmux rows")
    }
  }

  @Test
  func sessionRowsAreOmittedWhenClientProofIsMissing() {
    let tmux = Self.availableTmux(
      clientIdentity: TmuxClientSnapshot(
        sessionID: "$1",
        windowID: "@1",
        paneID: "%1"
      )
    )

    let rows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(tmux: tmux),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))

    expectFalse(rows.contains { $0.primaryAction.actionID == "tool.tmux.select_session" })
    expectTrue(rows.contains { $0.primaryAction.actionID == "tool.tmux.select_window" })
    expectTrue(rows.contains { $0.primaryAction.actionID == "tool.tmux.select_pane" })
  }

  @Test
  func sessionRowsAreOmittedWhenClientTargetIsMissing() {
    let tmux = Self.availableTmux(
      clientIdentity: TmuxClientSnapshot(
        clientTarget: nil,
        sessionID: "$1",
        windowID: "@1",
        paneID: "%1",
        proofSource: "pane_id",
        proofValue: "%1"
      )
    )

    let rows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(tmux: tmux),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))

    expectFalse(rows.contains { $0.primaryAction.actionID == "tool.tmux.select_session" })
    expectTrue(rows.contains { $0.primaryAction.actionID == "tool.tmux.select_window" })
    expectTrue(rows.contains { $0.primaryAction.actionID == "tool.tmux.select_pane" })
  }

  @Test
  func rowGroupsRespectTmuxSwitchCapabilities() {
    let sessionOnlyRows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(
          tmux: Self.availableTmux(capabilities: [.selectSession])
        ),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))
    let windowOnlyRows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(
          tmux: Self.availableTmux(capabilities: [.selectWindow])
        ),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))
    let paneOnlyRows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(
          tmux: Self.availableTmux(capabilities: [.selectPane])
        ),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))

    expectTrue(sessionOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_session" })
    expectFalse(sessionOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_window" })
    expectFalse(sessionOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_pane" })
    expectFalse(windowOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_session" })
    expectTrue(windowOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_window" })
    expectFalse(windowOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_pane" })
    expectFalse(paneOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_session" })
    expectFalse(paneOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_window" })
    expectTrue(paneOnlyRows.contains { $0.primaryAction.actionID == "tool.tmux.select_pane" })
  }

  @Test
  func windowRowsExcludeInactiveSessionTargetsAndPaneRowsExcludeInactiveWindowTargets() {
    let rows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(tmux: Self.availableTmux()),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))

    expectTrue(rows.contains { $0.id == "tmux-window:@2:terminal-1" })
    expectFalse(rows.contains { $0.id == "tmux-window:@9:terminal-1" })
    expectTrue(rows.contains { $0.id == "tmux-pane:%2:terminal-1" })
    expectFalse(rows.contains { $0.id == "tmux-pane:%9:terminal-1" })
  }

  @Test
  func focusedLocalTerminalContextWinsOverLastTerminalLikeContext() {
    let rows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          deliveryTargetPane: PaneActionContext(
            id: "focused-terminal",
            index: 0,
            kind: .terminal,
            title: "Focused",
            resolvedTerminalContext: Self.resolved(
              paneID: "focused-terminal",
              tmux: Self.availableTmux(activeSessionID: "$1")
            )
          ),
          lastTerminalLikePane: TerminalLikeActionContext(
            id: "last-terminal",
            resolvedTerminalContext: Self.resolved(
              paneID: "last-terminal",
              tmux: Self.availableTmux(activeSessionID: "$2")
            )
          )
        ),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))

    expectTrue(rows.contains { $0.id == "tmux-session:$2:focused-terminal" })
    expectFalse(rows.contains { $0.id == "tmux-session:$2:last-terminal" })
  }

  @Test
  func activeSubtitlesAndSearchTextHideVolatileDetails() {
    let rows = TmuxRootSearchSource().rows(
      context: RootSearchContext(
        capturedActionContext: Self.context(tmux: Self.availableTmux()),
        activeContexts: [.terminalPane],
        paletteOpen: false
      ))
    let engine = RootSearchEngine()

    let activeSession = rows.first { $0.id == "tmux-session:$1:terminal-1" }
    let activeWindow = rows.first { $0.id == "tmux-window:@1:terminal-1" }
    let activePane = rows.first { $0.id == "tmux-pane:%1:terminal-1" }

    expectEqual(activeSession?.subtitle, "Current session")
    expectEqual(activeWindow?.subtitle, "Current window")
    expectEqual(activePane?.subtitle, "Current pane in server")
    expectFalse(activeSession?.subtitle?.contains("/repo") == true)
    expectFalse(activeWindow?.subtitle?.contains("/repo") == true)
    expectFalse(activePane?.subtitle?.contains("/repo") == true)
    expectFalse(activeSession?.subtitle?.contains("$1") == true)
    expectFalse(activeWindow?.subtitle?.contains("@1") == true)
    expectFalse(activePane?.subtitle?.contains("%1") == true)
    expectFalse(activePane?.title.contains("vim") == true)
    expectTrue(
      Self.ids(engine.search("main", rows: rows, usage: [:], context: .empty, limit: 10))
        .contains("tmux-session:$1:terminal-1")
    )
    expectTrue(
      Self.ids(engine.search("server", rows: rows, usage: [:], context: .empty, limit: 10))
        .contains("tmux-window:@1:terminal-1")
    )
    expectTrue(
      Self.ids(engine.search("README.md", rows: rows, usage: [:], context: .empty, limit: 10))
        .contains("tmux-pane:%1:terminal-1")
    )
    expectTrue(
      Self.ids(engine.search("%1", rows: rows, usage: [:], context: .empty, limit: 10))
        .contains("tmux-pane:%1:terminal-1")
    )
    expectEqual(
      Self.ids(engine.search("/repo/api", rows: rows, usage: [:], context: .empty, limit: 10)),
      []
    )
    expectEqual(
      Self.ids(engine.search("vim", rows: rows, usage: [:], context: .empty, limit: 10)),
      []
    )
  }

  private static func ids(_ result: RootSearchResult) -> [String] {
    result.sections.flatMap(\.rows).map(\.id)
  }

  @Test func usageFollowsServerTargetAcrossIbudoPanes() {
    func rows(_ paneID: PaneContentID, _ socket: String) -> [RootSearchRow] {
      var tmux = Self.availableTmux()
      tmux.socketPath = socket
      let captured = ActionContextSnapshot(
        deliveryTargetPane: PaneActionContext(
          id: paneID, index: 0, kind: .terminal, title: "Terminal",
          resolvedTerminalContext: Self.resolved(paneID: paneID, tmux: tmux)))
      return TmuxRootSearchSource().rows(
        context: RootSearchContext(
          capturedActionContext: captured, activeContexts: [.terminalPane], paletteOpen: false))
    }
    let first = rows("one", "/tmp/tmux-one")
    let otherPane = rows("two", "/tmp/tmux-one")
    let otherServer = rows("one", "/tmp/tmux-two")
    #expect(!first.isEmpty)
    #expect(first.map(\.id) != otherPane.map(\.id))
    #expect(first.map(\.usageID) == otherPane.map(\.usageID))
    #expect(first.map(\.usageID) != otherServer.map(\.usageID))
  }

  private static func context(tmux: TmuxTerminalContextProviderSnapshot) -> ActionContextSnapshot {
    ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: "terminal-1",
        index: 0,
        kind: .terminal,
        title: "Terminal",
        localCWD: "/repo/api",
        resolvedTerminalContext: Self.resolved(paneID: "terminal-1", tmux: tmux)
      )
    )
  }

  private static func resolved(
    paneID: PaneContentID,
    tmux: TmuxTerminalContextProviderSnapshot
  ) -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneKind: .terminal,
      resolvedAt: Date(timeIntervalSince1970: 1),
      localCWD: "/repo/api",
      cwdSource: .tmuxActivePane,
      tmux: tmux
    )
  }

  private static func availableTmux(
    status: TerminalContextProviderStatus = .available,
    activeSessionID: String = "$1",
    capabilities: [TmuxTerminalContextSwitchCapability] = [
      .selectSession, .selectWindow, .selectPane,
    ],
    clientIdentity: TmuxClientSnapshot? = TmuxClientSnapshot(
      clientTarget: "client-1",
      sessionID: "$1",
      windowID: "@1",
      paneID: "%1",
      proofSource: "tty",
      proofValue: "/dev/ttys001"
    )
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: status,
      socketName: "ibudo",
      activeSessionID: activeSessionID,
      activeSessionName: activeSessionID == "$1" ? "main" : "api",
      activeWindowID: "@1",
      activeWindowName: "server",
      activePaneID: "%1",
      activePaneCWD: "/repo/api",
      activePaneCurrentCommand: "vim",
      activePanePID: 1234,
      selectableSessions: [
        TmuxSessionSnapshot(
          id: "$1", name: "main", isAttached: true, isActive: activeSessionID == "$1"),
        TmuxSessionSnapshot(
          id: "$2", name: "api", isAttached: true, isActive: activeSessionID == "$2"),
      ],
      selectableWindows: [
        TmuxWindowSnapshot(
          sessionID: activeSessionID, id: "@1", index: 1, name: "server", isActive: true),
        TmuxWindowSnapshot(
          sessionID: activeSessionID, id: "@2", index: 2, name: "editor", isActive: false),
        TmuxWindowSnapshot(sessionID: "$9", id: "@9", index: 9, name: "other", isActive: false),
      ],
      selectablePanes: [
        TmuxPaneSnapshot(
          sessionID: activeSessionID,
          windowID: "@1",
          id: "%1",
          index: 1,
          currentCommand: "vim",
          pid: 1234,
          cwd: "/repo/api",
          title: "README.md",
          isActive: true
        ),
        TmuxPaneSnapshot(
          sessionID: activeSessionID,
          windowID: "@1",
          id: "%2",
          index: 2,
          currentCommand: "zsh",
          pid: 1235,
          cwd: "/repo/api",
          title: "shell",
          isActive: false
        ),
        TmuxPaneSnapshot(
          sessionID: activeSessionID,
          windowID: "@9",
          id: "%9",
          index: 9,
          currentCommand: "node",
          pid: 1236,
          cwd: "/repo/other",
          title: "other",
          isActive: false
        ),
      ],
      clientIdentity: clientIdentity,
      lastSeenAt: Date(timeIntervalSinceNow: -1),
      staleAfter: 60,
      tmuxCapabilities: capabilities
    )
  }
}

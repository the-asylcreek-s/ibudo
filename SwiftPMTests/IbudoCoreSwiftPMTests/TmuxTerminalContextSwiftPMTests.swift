import Foundation
import IbudoCore
import Testing

@Suite("TmuxTerminalContextSwiftPMTests")
struct TmuxTerminalContextSwiftPMTests {
  @Test
  func diagnosticCodesUseStableRawValues() {
    #expect(TmuxTerminalContextDiagnosticCode.missing.rawValue == "tmux_missing")
    #expect(TmuxTerminalContextDiagnosticCode.serverMissing.rawValue == "tmux_server_missing")
    #expect(
      TmuxTerminalContextDiagnosticCode.identityUnavailable.rawValue
        == "tmux_identity_unavailable"
    )
    #expect(
      TmuxTerminalContextDiagnosticCode.clientIdentityUnavailable.rawValue
        == "tmux_client_identity_unavailable"
    )
    #expect(TmuxTerminalContextDiagnosticCode.targetMissing.rawValue == "tmux_target_missing")
    #expect(TmuxTerminalContextDiagnosticCode.timeout.rawValue == "tmux_timeout")
    #expect(TmuxTerminalContextDiagnosticCode.parseFailed.rawValue == "tmux_parse_failed")
    #expect(TmuxTerminalContextDiagnosticCode.commandFailed.rawValue == "tmux_command_failed")
    #expect(
      TmuxTerminalContextDiagnosticCode.unsupportedPaneKind.rawValue
        == "tmux_unsupported_pane_kind"
    )
    #expect(TmuxTerminalContextDiagnosticCode.staleContext.rawValue == "tmux_stale_context")
    #expect(TmuxTerminalContextDiagnosticCode.invalidContext.rawValue == "tmux_invalid_context")
  }

  @Test
  func snapshotsBoundDisplayFieldsAndSelectableListsButPreserveValidCWD() {
    let longValue = String(repeating: "x", count: 400)
    let longCWD = "/Users/asyl/" + String(repeating: "cwd", count: 200)
    let sessions = Array(
      repeating: TmuxSessionSnapshot(id: "$1", name: longValue, isActive: false),
      count: 40
    )
    let windows = Array(
      repeating: TmuxWindowSnapshot(
        sessionID: "$1",
        id: "@2",
        index: 2,
        name: longValue,
        isActive: true
      ),
      count: 40
    )
    let panes = Array(
      repeating: TmuxPaneSnapshot(
        sessionID: "$1",
        windowID: "@2",
        id: "%3",
        index: 3,
        currentCommand: longValue,
        pid: 12_345,
        cwd: longCWD,
        title: longValue,
        isActive: true
      ),
      count: 40
    )

    let snapshot = TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: longValue,
      socketName: longValue,
      activeSessionID: "$1",
      activeSessionName: longValue,
      activeWindowID: "@2",
      activeWindowName: longValue,
      activePaneID: "%3",
      activePaneCWD: longCWD,
      activePaneCurrentCommand: longValue,
      activePanePID: 12_345,
      selectableSessions: sessions,
      selectableWindows: windows,
      selectablePanes: panes,
      clientIdentity: TmuxClientSnapshot(
        socketPath: longValue,
        socketName: longValue,
        clientTarget: longValue,
        sessionID: "$1",
        windowID: "@2",
        paneID: "%3",
        proofSource: longValue,
        proofValue: longValue
      ),
      lastSeenAt: Date(timeIntervalSince1970: 1_782_000_000),
      staleAfter: 5,
      tmuxCapabilities: [.selectSession, .selectWindow, .selectPane]
    )

    #expect(snapshot.socketPath?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.socketName?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.activeSessionName?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.activeWindowName?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.activePaneCurrentCommand?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.activePaneCWD == longCWD)
    #expect(snapshot.selectableSessions.count == TerminalContextProviderDetailLimits.maxListCount)
    #expect(snapshot.selectableWindows.count == TerminalContextProviderDetailLimits.maxListCount)
    #expect(snapshot.selectablePanes.count == TerminalContextProviderDetailLimits.maxListCount)
    #expect(snapshot.selectablePanes.first?.cwd == longCWD)
    #expect(snapshot.clientIdentity?.clientTarget?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.clientIdentity?.proofSource?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.clientIdentity?.proofValue?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.tmuxCapabilities == [.selectSession, .selectWindow, .selectPane])

    let geometry = TmuxTerminalContextProviderSnapshot(
      status: .available,
      activeWindowPanes: Array(
        repeating: TmuxActiveWindowPaneSnapshot(
          windowID: "@2",
          id: "%3",
          left: 1,
          top: 2,
          width: 80,
          height: 24,
          isActive: true,
          isZoomed: false
        ),
        count: 40
      )
    )

    #expect(geometry.activeWindowPanes.count == TerminalContextProviderDetailLimits.maxListCount)
    #expect(geometry.activeWindowPanes.first?.windowID == "@2")
    #expect(geometry.activeWindowPanes.first?.id == "%3")

    let invalidSnapshot = TmuxTerminalContextProviderSnapshot(
      status: .available,
      activePaneCWD: "relative/path",
      selectablePanes: [
        TmuxPaneSnapshot(sessionID: "$1", windowID: "@2", id: "%3", cwd: "/bad\u{0}path")
      ]
    )

    #expect(invalidSnapshot.activePaneCWD == "relative/path")
    #expect(invalidSnapshot.selectablePanes.first?.cwd == nil)
  }

  @Test
  func tmuxSelectableRowsAndClientIdentityDecodeThroughBounds() throws {
    let longValue = String(repeating: "x", count: 400)
    let data = """
      {
        "status": "available",
        "activePaneCWD": "/\(longValue)",
        "selectableSessions": [
          { "id": "$1", "name": "\(longValue)", "isAttached": true, "isActive": true }
        ],
        "selectableWindows": [
          {
            "sessionID": "$1",
            "id": "@2",
            "index": 0,
            "name": "\(longValue)",
            "isActive": true
          }
        ],
        "selectablePanes": [
          {
            "sessionID": "$1",
            "windowID": "@2",
            "id": "%3",
            "index": 1,
            "currentCommand": "\(longValue)",
            "pid": 123,
            "cwd": "/\(longValue)",
            "title": "\(longValue)",
            "isActive": true
          }
        ],
        "activeWindowPanes": [
          {
            "windowID": "@2",
            "id": "%3",
            "left": 0,
            "top": 1,
            "width": 80,
            "height": 24,
            "isActive": true,
            "isZoomed": false
          }
        ],
        "clientIdentity": {
          "socketPath": "\(longValue)",
          "socketName": "\(longValue)",
          "clientTarget": "\(longValue)",
          "sessionID": "$1",
          "windowID": "@2",
          "paneID": "%3",
          "proofSource": "\(longValue)",
          "proofValue": "\(longValue)"
        }
      }
      """.data(using: .utf8)!

    let snapshot = try JSONDecoder().decode(TmuxTerminalContextProviderSnapshot.self, from: data)

    #expect(snapshot.activePaneCWD == "/\(longValue)")
    #expect(snapshot.selectableSessions.first?.name.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.selectableWindows.first?.name.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(
      snapshot.selectablePanes.first?.currentCommand?.count
        == TerminalContextProviderDetailLimits.maxStringLength
    )
    #expect(snapshot.selectablePanes.first?.cwd == "/\(longValue)")
    #expect(snapshot.selectablePanes.first?.title?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.activeWindowPanes.first?.windowID == "@2")
    #expect(snapshot.activeWindowPanes.first?.id == "%3")
    #expect(snapshot.activeWindowPanes.first?.left == 0)
    #expect(snapshot.activeWindowPanes.first?.top == 1)
    #expect(snapshot.activeWindowPanes.first?.width == 80)
    #expect(snapshot.activeWindowPanes.first?.height == 24)
    #expect(snapshot.activeWindowPanes.first?.isActive == true)
    #expect(snapshot.activeWindowPanes.first?.isZoomed == false)
    #expect(snapshot.clientIdentity?.socketPath?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.clientIdentity?.clientTarget?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.clientIdentity?.proofValue?.count == TerminalContextProviderDetailLimits.maxStringLength)
  }

  @Test
  func activeWindowPanesDecodeWithDefaultForLegacyPayloads() throws {
    let data = """
      {
        "status": "available",
        "activePaneID": "%3"
      }
      """.data(using: .utf8)!

    let snapshot = try JSONDecoder().decode(TmuxTerminalContextProviderSnapshot.self, from: data)

    #expect(snapshot.activePaneID == "%3")
    #expect(snapshot.activeWindowPanes.isEmpty)
  }

  @Test
  func identityHintBoundsRuntimeFieldsAndRequiresProofForClientMatching() {
    let longValue = String(repeating: "p", count: 400)
    let observedAt = Date(timeIntervalSince1970: 1_782_000_000)

    let missingProof = TmuxTerminalIdentityHint(
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: PaneContentID("pane-1"),
      socketPath: longValue,
      socketName: longValue,
      tmuxPaneID: "%3",
      serverPID: 99,
      focusedTerminalProofSource: nil,
      focusedTerminalProofValue: nil,
      observedAt: observedAt
    )
    let proven = TmuxTerminalIdentityHint(
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: PaneContentID("pane-1"),
      socketPath: "/tmp/tmux-501/default",
      socketName: "default",
      tmuxPaneID: "%3",
      serverPID: 99,
      focusedTerminalProofSource: longValue,
      focusedTerminalProofValue: longValue,
      observedAt: observedAt
    )

    #expect(missingProof.socketPath?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(missingProof.socketName?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(!missingProof.canMatchFocusedClient)
    #expect(proven.canMatchFocusedClient)
    #expect(
      proven.focusedTerminalProofSource?.count == TerminalContextProviderDetailLimits.maxStringLength
    )
    #expect(
      proven.focusedTerminalProofValue?.count == TerminalContextProviderDetailLimits.maxStringLength
    )
  }

  @Test
  func parserAcceptsValidTmuxRows() throws {
    let delimiter = TmuxFormatParser.fieldDelimiter
    let sessions = try TmuxFormatParser.parseSessions(
      [
        ["$1", "main", "1", "1"].joined(separator: delimiter),
        ["$2", "work", "0", "0"].joined(separator: delimiter),
      ].joined(separator: "\n")
    )
    let sessionsWithTrailingNewline = try TmuxFormatParser.parseSessions(
      [
        ["$1", "main", "1", "1"].joined(separator: delimiter),
        ["$2", "work", "0", "0"].joined(separator: delimiter),
      ].joined(separator: "\n") + "\n"
    )
    let windows = try TmuxFormatParser.parseWindows(
      ["$1", "@2", "0", "editor", "1"].joined(separator: delimiter)
    )
    let panes = try TmuxFormatParser.parsePanes(
      ["$1", "@2", "%3", "1", "1", "/Users/asyl/project", "nvim", "12345", "title"]
        .joined(separator: delimiter)
    )
    let clients = try TmuxFormatParser.parseClients(
      ["/tmp/tmux-501/default", "default", "client-1", "$1", "@2", "%3", "tty", "/dev/ttys001"]
        .joined(separator: delimiter)
    )
    let clientWithMissingProof = try TmuxFormatParser.parseClients(
      ["/tmp/tmux-501/default", "default", "client-1", "$1", "@2", "%3", "", ""]
        .joined(separator: delimiter)
    )

    #expect(sessions.map(\.id) == ["$1", "$2"])
    #expect(sessionsWithTrailingNewline.map(\.id) == ["$1", "$2"])
    #expect(sessions.first?.name == "main")
    #expect(windows.first?.sessionID == "$1")
    #expect(windows.first?.id == "@2")
    #expect(panes.first?.id == "%3")
    #expect(panes.first?.cwd == "/Users/asyl/project")
    #expect(panes.first?.currentCommand == "nvim")
    #expect(panes.first?.pid == 12_345)
    #expect(clients.first?.clientTarget == "client-1")
    #expect(clients.first?.paneID == "%3")
    #expect(clients.first?.proofSource == "tty")
    #expect(clientWithMissingProof.first?.proofSource == nil)
    #expect(clientWithMissingProof.first?.proofValue == nil)
  }

  @Test
  func parserRejectsMalformedRows() {
    let delimiter = TmuxFormatParser.fieldDelimiter
    let tooManyRows = Array(
      repeating: ["$1", "main", "1", "1"].joined(separator: delimiter),
      count: TerminalContextProviderDetailLimits.maxListCount + 1
    ).joined(separator: "\n")

    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseSessions("bad\(delimiter)row")
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseSessions(
        "$1\(delimiter)bad\(delimiter)name\(delimiter)1\(delimiter)1"
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseSessions("$1\(delimiter)bad\u{0}name\(delimiter)1\(delimiter)1")
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseSessions(
        "$1\(delimiter)\(String(repeating: "x", count: 257))\(delimiter)1\(delimiter)1"
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseSessions(tooManyRows)
    }
  }

  @Test
  func parserRejectsInvalidPaneFields() {
    let delimiter = TmuxFormatParser.fieldDelimiter

    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parsePanes(
        ["$1", "@2", "3", "1", "1", "/Users/asyl/project", "nvim", "123", "title"]
          .joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parsePanes(
        ["$1", "@2", "%3", "1", "1", "/Users/asyl/project", "nvim", "-1", "title"]
          .joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parsePanes(
        ["$1", "@2", "%3", "1", "1", "/Users/asyl/project", "nvim", "0", "title"]
          .joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseClients(
        ["/tmp/tmux-501/default", "default", "$1", "2", "%3", "tty", "/dev/ttys001"]
          .joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseSessions(
        ["$", "main", "1", "1"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseWindows(
        ["$1", "@", "0", "editor", "1"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parsePanes(
        ["$1", "@2", "%", "1", "1", "/Users/asyl/project", "nvim", "123", "title"]
          .joined(separator: delimiter)
      )
    }
  }

  @Test
  func parserPreservesPaneRowsWithInvalidAndLongCWDCandidates() throws {
    let delimiter = TmuxFormatParser.fieldDelimiter
    let longCWD = "/" + String(
      repeating: "c",
      count: TerminalContextProviderDetailLimits.maxStringLength + 1
    )
    let panes = try TmuxFormatParser.parsePanes(
      [
        ["$1", "@2", "%3", "0", "1", "", "nvim", "123", "empty-cwd"],
        ["$1", "@2", "%4", "1", "0", "relative/path", "zsh", "124", "relative-cwd"],
        ["$1", "@2", "%5", "2", "0", longCWD, "zsh", "125", "long-cwd"],
        ["$1", "@2", "%6", "3", "0", "/Users/asyl/project", "zsh", "126", "valid-cwd"],
        ["$1", "@2", "%7", "4", "0", "/bad\u{0}path", "zsh", "127", "control-cwd"],
      ].map { $0.joined(separator: delimiter) }.joined(separator: "\n")
    )

    #expect(panes.map(\.id) == ["%3", "%4", "%5", "%6", "%7"])
    #expect(panes.map(\.cwd) == [nil, nil, longCWD, "/Users/asyl/project", nil])
    #expect(panes.map(\.currentCommand) == ["nvim", "zsh", "zsh", "zsh", "zsh"])
  }

  @Test
  func parserAcceptsValidActiveWindowGeometryRows() throws {
    let delimiter = TmuxFormatParser.fieldDelimiter
    let panes = try TmuxFormatParser.parseActiveWindowPanes(
      [
        ["@2", "%3", "0", "0", "80", "24", "1", "0"],
        ["@2", "%4", "80", "0", "80", "24", "0", "1"],
      ].map { $0.joined(separator: delimiter) }.joined(separator: "\n")
    )

    #expect(panes.count == 2)
    #expect(panes.first?.windowID == "@2")
    #expect(panes.first?.id == "%3")
    #expect(panes.first?.left == 0)
    #expect(panes.first?.top == 0)
    #expect(panes.first?.width == 80)
    #expect(panes.first?.height == 24)
    #expect(panes.first?.isActive == true)
    #expect(panes.first?.isZoomed == false)
    #expect(panes.last?.isActive == false)
    #expect(panes.last?.isZoomed == true)
  }

  @Test
  func parserRejectsMalformedActiveWindowGeometryRows() {
    let delimiter = TmuxFormatParser.fieldDelimiter
    let tooManyRows = Array(
      repeating: ["@2", "%3", "0", "0", "80", "24", "1", "0"].joined(separator: delimiter),
      count: TerminalContextProviderDetailLimits.maxListCount + 1
    ).joined(separator: "\n")

    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(
        ["@2", "%3", "0", "0", "80", "24", "1"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(
        ["@2", "%3", "0", "0", "80", "24", "1", "0", "extra"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(
        ["2", "%3", "0", "0", "80", "24", "1", "0"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(
        ["@2", "%3", "-1", "0", "80", "24", "1", "0"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(
        ["@2", "%3", "0", "bad", "80", "24", "1", "0"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(
        ["@2", "%3", "0", "0", "80", "24", "2", "0"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(
        ["@2", "%3", "0", "0", "80", "24", "1", "\u{0}"].joined(separator: delimiter)
      )
    }
    #expect(throws: TmuxFormatParser.ParseError.self) {
      try TmuxFormatParser.parseActiveWindowPanes(tooManyRows)
    }
  }
}

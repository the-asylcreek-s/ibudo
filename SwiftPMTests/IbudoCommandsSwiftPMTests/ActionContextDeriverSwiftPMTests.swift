import IbudoCore
import Testing

@testable import IbudoCommands

struct ActionContextDeriverSwiftPMTests {
  private static let tab = WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab")

  private static func contexts(
    selected kind: PaneKind?, keyboardOwner: PaneKind? = nil, panel: PanelModeID? = nil,
    panelHasKeyboard: Bool = false
  ) -> [ActionContext] {
    func pane(_ kind: PaneKind?) -> PaneActionContext? {
      kind.map { PaneActionContext(id: "pane-1", index: 0, kind: $0, title: "Pane") }
    }
    return ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspaceTab: tab, keyboardOwnerPane: pane(keyboardOwner), selectedPane: pane(kind),
        activePanelMode: panel, panelHasKeyboard: panelHasKeyboard))
  }

  @Test
  func everySelectedPaneKindAddsPaneContextAfterItsSpecificContexts() {
    let tail: [ActionContext] = [.workspaceTab, .workspace]
    #expect(Self.contexts(selected: .terminal) == [.terminalPane, .pane] + tail)
    #expect(Self.contexts(selected: .sshTerminal) == [.sshPane, .terminalPane, .pane] + tail)
    #expect(Self.contexts(selected: .filePreview) == [.filePreviewPane, .pane] + tail)
    #expect(Self.contexts(selected: .diff) == [.diffPane, .pane] + tail)
    #expect(Self.contexts(selected: .browser) == [.browserPane, .pane] + tail)
    #expect(Self.contexts(selected: .capturedPanel) == [.pane] + tail)
    #expect(Self.contexts(selected: nil) == tail)
  }

  @Test
  func browserPaneContextDoesNotRequireKeyboardFocus() {
    let tail: [ActionContext] = [.pane, .workspaceTab, .workspace]
    #expect(Self.contexts(selected: .browser) == [.browserPane] + tail)
    #expect(Self.contexts(selected: .browser, keyboardOwner: .browser) == [.browserPane] + tail)
    #expect(Self.contexts(selected: .terminal, keyboardOwner: .browser) == [.browserPane] + tail)
  }

  @Test
  func keyboardOwnerDecidesThePaneKindOverTheSelectedPane() {
    let browser = PaneActionContext(id: "browser-1", index: 1, kind: .browser, title: "Browser")
    let terminal = PaneActionContext(id: "terminal-1", index: 0, kind: .terminal, title: "Shell")
    func contexts(owner: PaneActionContext?) -> [ActionContext] {
      ActionContextDeriver.activeContexts(
        for: ActionContextSnapshot(
          workspaceTab: Self.tab, keyboardOwnerPane: owner, selectedPane: browser))
    }

    #expect(contexts(owner: terminal) == [.terminalPane, .pane, .workspaceTab, .workspace])
    #expect(!contexts(owner: terminal).contains(.browserPane))
    #expect(contexts(owner: nil) == [.browserPane, .pane, .workspaceTab, .workspace])
  }

  @Test
  func panelContextNeedsTheKeyboardAndStaysAfterPaneContexts() {
    #expect(
      Self.contexts(selected: .diff, panel: .files, panelHasKeyboard: true)
        == [.diffPane, .pane, .fileTreePanel, .workspaceTab, .workspace])
    #expect(
      Self.contexts(selected: .diff, panel: .files)
        == [.diffPane, .pane, .workspaceTab, .workspace])
  }

  @Test
  func paletteOffersGitWhereverTheFocusedPaneIsInARepoButKeymapRoutingDoesNot() throws {
    let repo = RepoActionContext(root: "/work/repo")
    let pane = PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Pane")
    func snapshot(repo: RepoActionContext?, panel: PanelModeID?) -> ActionContextSnapshot {
      ActionContextSnapshot(
        workspaceTab: Self.tab, selectedPane: pane, activePanelMode: panel, repo: repo)
    }

    let inRepo = snapshot(repo: repo, panel: nil)
    #expect(ActionContextDeriver.paletteContexts(for: inRepo).contains(.gitPanel))
    #expect(!ActionContextDeriver.activeContexts(for: inRepo).contains(.gitPanel))
    #expect(ActionContextDeriver.paletteContexts(for: snapshot(repo: repo, panel: .files)).contains(.gitPanel))

    let outsideRepo = snapshot(repo: nil, panel: nil)
    #expect(!ActionContextDeriver.paletteContexts(for: outsideRepo).contains(.gitPanel))

    // A shown panel is still offered in the palette while the keyboard is elsewhere.
    let panelAndRepo = snapshot(repo: repo, panel: .git)
    #expect(ActionContextDeriver.paletteContexts(for: panelAndRepo).contains(.gitPanel))
    #expect(!ActionContextDeriver.activeContexts(for: panelAndRepo).contains(.gitPanel))
  }

  @Test
  func gitAndGitHubDescriptorsAreListedInThePaletteInsideARepoWithoutTheGitPanel() throws {
    let registry = try ActionRegistry.builtIns()
    let ids: [ActionID] = ["git.refresh", "git.stage_all", "git.commit", "github.refresh_pull_requests"]
    let contexts = ActionContextDeriver.paletteContexts(
      for: ActionContextSnapshot(workspaceTab: Self.tab, repo: RepoActionContext(root: "/work/repo")))
    for id in ids {
      let descriptor = try #require(registry.descriptor(for: id))
      #expect(contexts.contains(descriptor.context), "\(id.rawValue) hidden in a repo")
    }
  }

  @Test
  func paneGenericActionsAreActiveForEveryPaneKind() throws {
    let registry = try ActionRegistry.builtIns()
    let ids: [ActionID] = [
      "pane.split_right", "pane.split_down", "pane.close", "pane.focus", "pane.focus_left",
      "pane.move_left", "pane.rename", "pane.clear_title", "pane.toggle_maximize",
    ]
    for kind in [PaneKind.terminal, .sshTerminal, .filePreview, .diff, .browser, .capturedPanel] {
      let active = Self.contexts(selected: kind)
      for id in ids {
        let descriptor = try #require(registry.descriptor(for: id))
        #expect(active.contains(descriptor.context), "\(id.rawValue) hidden for \(kind.rawValue)")
      }
    }
  }

  @Test
  func specificPaneBindingsWinOverPaneBindings() throws {
    let keys = Shortcut("cmd-shift-y")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(context: .pane, shortcut: keys, value: .action("pane.close", payload: [:])),
        KeymapBinding(
          context: .terminalPane, shortcut: keys, value: .action("pane.split_right", payload: [:])),
        KeymapBinding(
          context: .pane, shortcut: Shortcut("cmd-shift-u"),
          value: .action("pane.toggle_maximize", payload: [:])),
      ]),
      registry: try ActionRegistry.builtIns())

    let terminal = Self.contexts(selected: .terminal)
    #expect(result.map.binding(for: keys, in: terminal)?.actionID == "pane.split_right")
    #expect(
      result.map.binding(for: Shortcut("cmd-shift-u"), in: terminal)?.actionID
        == "pane.toggle_maximize")
    #expect(result.map.binding(for: keys, in: Self.contexts(selected: .diff))?.actionID == "pane.close")
  }
}

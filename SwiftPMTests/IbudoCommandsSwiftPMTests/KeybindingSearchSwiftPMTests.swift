import IbudoCore
import Testing

@testable import IbudoCommands

struct KeybindingSearchSwiftPMTests {
  private static let reload = entry("cmd-r", "browser.reload", in: .browserPane)
  private static let page = entry("cmd-e", "browser.focus_webview", in: .browserPane)
  private static let split = entry("cmd-shift-d", "pane.split_down", in: .pane)
  private static let next = entry("ctrl-tab", "workspace_tab.next")
  private static let left = entry("cmd-option-left", "pane.focus_left", in: .pane)
  private static let send = KeymapBindingEntry.regular(
    KeymapBinding(
      context: .terminalPane, shortcut: Shortcut("shift-escape"),
      value: .action("input.send_key", payload: ["key": .string("ctrl-u")])))
  private static let files = KeymapBindingEntry.leader(
    LeaderKeymapBinding(
      context: .workspace, sequence: LeaderSequence(keys: ["f", "g"]),
      value: .action("palette.scope.files", payload: [:])))

  @Test(arguments: [
    ("relo", ["browser.reload"]),
    ("palette", ["palette.scope.files"]),
    ("everywhere", ["palette.scope.files", "workspace_tab.next"]),
    ("webview", ["browser.focus_webview"]),
    ("cmd shift d", ["pane.split_down"]),
    ("Shift-Cmd-D", ["pane.split_down"]),
    ("⌘⇧D", ["pane.split_down"]),
    ("cmd-", ["browser.focus_webview", "browser.reload", "pane.focus_left", "pane.split_down"]),
    ("command option left", ["pane.focus_left"]),
    // Some of the modifiers are enough.
    ("opt left", ["pane.focus_left"]),
    ("shift d", ["pane.split_down"]),
    // Keys as the page shows them, sent ones too.
    ("esc", ["input.send_key"]),
    ("ctrl u", ["input.send_key"]),
    ("control tab", ["workspace_tab.next"]),
    ("ctrl . f", ["palette.scope.files"]),
    ("ctrl d", []),
    // Letters alone are words, or every search would find keys too.
    ("fg", []),
  ])
  func aSearchFindsWordsAndKeys(search: String, found: [String]) throws {
    let edits = try edits(
      [Self.reload, Self.page, Self.split, Self.next, Self.left, Self.files, Self.send])
    let rows = edits.sections(filter: .withKeybinding, search: search).flatMap(\.actions).flatMap(
      \.rows)

    #expect(rows.map(\.actionID.rawValue).sorted() == found)
  }

  @Test
  func aProgramIsFoundByItsCommand() throws {
    let registry = try ActionRegistry.builtIns()
    let keymap = IbudoKeymap(bindingEntries: [])
    let edits = KeybindingEdits(
      list: KeybindingList(
        keymap: keymap, registry: registry,
        programs: [TerminalProgram(id: "dev", name: "Server", command: "pnpm start")]),
      keymap: keymap, defaults: keymap, registry: registry, leader: Shortcut("ctrl-."))

    let found = edits.sections(filter: .all, search: "pnpm").flatMap(\.actions).flatMap(\.rows)

    #expect(found.map(\.title) == ["Open Server"])
  }

  @Test
  func theFiltersNarrowTheActions() throws {
    let extra = Self.entry("cmd-e", "workspace.create")
    let edits = try edits(
      [Self.reload, extra, Self.entry("cmd-j", "pane.split_down", in: .pane)],
      defaults: [Self.reload, Self.split, Self.next])
    func actions(_ filter: KeybindingFilter) -> [ActionID] {
      edits.sections(filter: filter, search: "").flatMap(\.actions).flatMap(\.rows).map(\.actionID)
    }

    #expect(actions(.all).count > 100)
    #expect(actions(.withKeybinding) == ["workspace.create", "pane.split_down", "browser.reload"])
    // Their own, one without its default keys, and one that moved.
    #expect(actions(.changed) == ["workspace.create", "workspace_tab.next", "pane.split_down"])
  }

  @Test
  func anActionShowsWithAllItsKeybindings() throws {
    let standard = [Self.entry("cmd-e", "pane.split_down", in: .pane), Self.reload]
    let own = Self.entry("cmd-j", "pane.split_down", in: .browserPane)
    let edits = try edits([standard[0], Self.reload, own], defaults: standard)

    for (filter, search) in [
      (KeybindingFilter.all, "cmd j"), (.all, "browser"), (.changed, ""),
    ] {
      let found = edits.sections(filter: filter, search: search).filter { $0.topic == .panes }
      let action = try #require(found.first?.actions.first)
      #expect(found.first?.actions.count == 1)
      #expect(action.rows.map(\.entry) == [standard[0], own], "\(filter) \(search)")
      #expect(action.keysText(in: .browserPane, leader: nil) == "⌘j")
      #expect(action.keysText(in: .terminalPane, leader: nil) == nil)
    }
  }

  @Test
  func whatDiffersShowsApart() throws {
    func with(_ shortcut: String, _ actionID: ActionID, _ payload: [String: ActionPayload])
      -> KeymapBindingEntry
    {
      .regular(
        KeymapBinding(
          context: .workspace, shortcut: Shortcut(shortcut),
          value: .action(actionID, payload: payload)))
    }
    let edits = try edits([
      with("cmd-1", "workspace_tab.goto", ["index": .number(1)]),
      with("cmd-2", "workspace_tab.goto", ["index": .number(2)]),
      with("option-1", "workspace_tab.goto", ["index": .number(1)]),
      with("cmd-j", "input.send_key", ["key": .string("ctrl-u")]),
      with("cmd-k", "input.send_key", ["key": .string("ctrl-u")]),
    ])
    let actions = edits.sections(filter: .withKeybinding, search: "").flatMap(\.actions)

    #expect(actions.map(\.rows.count) == [2, 1, 1, 1])
  }

  @Test
  func onlyAnActionThatWorksTakesAnotherKeybinding() throws {
    let edits = try edits([
      Self.reload, Self.send, Self.entry("cmd-e", "no.such"),
      // Neither works, wherever they are.
      Self.entry("cmd-j", "no.such_either", in: .settings),
      Self.entry("cmd-k", "pane.split_down", in: .settings),
    ])
    let actions = edits.sections(filter: .all, search: "").flatMap(\.actions)

    let taking = actions.filter(\.takesAnother).map { $0.rows[0].actionID }
    #expect(taking == ["pane.split_down", "browser.reload"])
  }

  @Test
  func sendKeysHasASectionWithNothingInIt() throws {
    let edits = try edits([])
    for search in ["", "send", "keys"] {
      let found = edits.sections(filter: .withKeybinding, search: search)
      #expect(found.map(\.topic) == [.sendKeys], "\(search)")
      #expect(found.first?.actions == [], "\(search)")
    }
    #expect(edits.sections(filter: .withKeybinding, search: "reload") == [])
    #expect(edits.sections(filter: .changed, search: "") == [])
  }

  @Test
  func aKeptRowStaysWhateverIsAskedFor() throws {
    let edits = try edits([Self.reload])
    let sections = edits.sections(
      filter: .withKeybinding, search: "reload", keeping: ["workspace_tab.create"])

    #expect(sections.flatMap(\.actions).flatMap(\.rows).map(\.title) == ["New Tab", "Reload"])

    let added = edits.sections(
      filter: .changed, search: "cmd l", keeping: [KeybindingEdits.addSendKeyRowID])
    #expect(added.map(\.topic) == [.sendKeys])
  }

  private func edits(_ entries: [KeymapBindingEntry], defaults: [KeymapBindingEntry] = []) throws
    -> KeybindingEdits
  {
    let registry = try ActionRegistry.builtIns()
    let keymap = IbudoKeymap(bindingEntries: entries)
    let map = EffectiveShortcutMap.build(
      keymap: keymap, configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-.")),
      registry: registry)
    return KeybindingEdits(
      list: KeybindingList(keymap: keymap, registry: registry, diagnostics: map.diagnostics),
      keymap: keymap,
      defaults: IbudoKeymap(bindingEntries: defaults), registry: registry,
      leader: Shortcut("ctrl-."))
  }

  private static func entry(
    _ keys: String, _ action: String, in context: KeymapContext = .workspace
  )
    -> KeymapBindingEntry
  {
    .regular(
      KeymapBinding(
        context: context, shortcut: Shortcut(keys),
        value: .action(ActionID(action), payload: [:])))
  }
}

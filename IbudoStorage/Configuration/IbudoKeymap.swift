import IbudoCore

extension IbudoKeymap {
  /// Leader sequences sit with the other Workspace entries so the written template reads back identically.
  public static let defaults: IbudoKeymap = {
    var keymap = regularDefaults
    var entries = keymap.bindingEntries
    let lastWorkspace = entries.lastIndex { $0.context == .workspace } ?? entries.endIndex - 1
    entries.insert(
      contentsOf: [
        ("f", "palette.scope.files"), ("c", "palette.scope.commands"),
        ("b", "palette.scope.branches"), ("r", "palette.scope.pull_requests"),
        ("s", "palette.scope.stash"), ("l", "palette.scope.history"),
        ("o", "palette.scope.remotes"),
        ("n", "palette.scope.snippets"), ("x", "palette.scope.programs"),
        ("h", "palette.scope.ssh"),
        ("t", "palette.scope.tmux"), ("w", "palette.scope.workspaces"),
        ("p", "palette.scope.panes"), ("m", "palette.scope.comments"),
      ].map { key, action in
        .leader(
          LeaderKeymapBinding(
            context: .workspace, sequence: LeaderSequence(keys: ["f", key]),
            value: .action(ActionID(action), payload: [:])))
      }, at: lastWorkspace + 1)
    keymap.bindingEntries = entries
    keymap.leaderGroups = [
      LeaderKeymapGroup(context: .workspace, sequence: LeaderSequence(keys: ["f"]), name: "Find")
    ]
    return keymap
  }()

  private static let regularDefaults = IbudoKeymap(bindings: [
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-k"),
      value: .action("command_palette.open", payload: [:])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-p"),
      value: .action("palette.scope.files", payload: [:])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-t"),
      value: .action("workspace_tab.create", payload: [:])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-,"),
      value: .action("settings.open", payload: [:])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-1"),
      value: .action("workspace_tab.goto", payload: ["index": .number(1)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-2"),
      value: .action("workspace_tab.goto", payload: ["index": .number(2)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-3"),
      value: .action("workspace_tab.goto", payload: ["index": .number(3)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-4"),
      value: .action("workspace_tab.goto", payload: ["index": .number(4)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-5"),
      value: .action("workspace_tab.goto", payload: ["index": .number(5)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-6"),
      value: .action("workspace_tab.goto", payload: ["index": .number(6)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-7"),
      value: .action("workspace_tab.goto", payload: ["index": .number(7)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-8"),
      value: .action("workspace_tab.goto", payload: ["index": .number(8)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-9"),
      value: .action("workspace_tab.goto", payload: ["index": .number(9)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-0"),
      value: .action("workspace_tab.goto", payload: ["index": .number(0)])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("ctrl-cmd-m"),
      value: .action("popup.minimise", payload: [:])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("cmd-shift-u"),
      value: .action("pane.reveal_next_attention", payload: [:])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("ctrl-tab"),
      value: .action("workspace_tab.next", payload: [:])),
    KeymapBinding(
      context: .workspace, shortcut: Shortcut("ctrl-shift-tab"),
      value: .action("workspace_tab.previous", payload: [:])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-1"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(1)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-2"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(2)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-3"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(3)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-4"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(4)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-5"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(5)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-6"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(6)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-7"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(7)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-8"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(8)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("ctrl-9"),
      value: .action("pane.focus_in_slot", payload: ["index": .number(9)])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("cmd-shift-t"),
      value: .action("terminal.new_pane", payload: [:])),
    KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("cmd-shift-e"),
      value: .action("workspace_tab.focus_sidebar", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-d"),
      value: .action("pane.split_right", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-shift-d"),
      value: .action("pane.split_down", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-option-left"),
      value: .action("pane.focus_left", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-option-right"),
      value: .action("pane.focus_right", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-option-up"),
      value: .action("pane.focus_up", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-option-down"),
      value: .action("pane.focus_down", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("ctrl-option-left"),
      value: .action("pane.move_left", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("ctrl-option-right"),
      value: .action("pane.move_right", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("ctrl-option-up"),
      value: .action("pane.move_up", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("ctrl-option-down"),
      value: .action("pane.move_down", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-ctrl-left"),
      value: .action("pane.resize_left", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-ctrl-right"),
      value: .action("pane.resize_right", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-ctrl-up"),
      value: .action("pane.resize_up", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-ctrl-down"),
      value: .action("pane.resize_down", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-ctrl-="),
      value: .action("pane.balance", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-option-return"),
      value: .action("pane.toggle_maximize", payload: [:])),
    KeymapBinding(
      context: .pane, shortcut: Shortcut("cmd-w"),
      value: .action("pane.close", payload: [:])),
    KeymapBinding(
      context: .floatingPane, shortcut: Shortcut("cmd-shift-t"),
      value: .action("terminal.dock_floating_pane_as_pane", payload: [:])),
    KeymapBinding(
      context: .floatingPane, shortcut: Shortcut("cmd-t"),
      value: .action("terminal.dock_floating_pane_as_tab", payload: [:])),
    KeymapBinding(
      context: .floatingPane, shortcut: Shortcut("cmd-d"),
      value: .action("terminal.dock_floating_pane_right", payload: [:])),
    KeymapBinding(
      context: .floatingPane, shortcut: Shortcut("cmd-shift-d"),
      value: .action("terminal.dock_floating_pane_down", payload: [:])),
    KeymapBinding(
      context: .floatingPane, shortcut: Shortcut("cmd-w"),
      value: .action("terminal.close_floating_pane", payload: [:])),
    KeymapBinding(
      context: .popup, shortcut: Shortcut("cmd-w"),
      value: .action("popup.put_back", payload: [:])),
    KeymapBinding(
      context: .browserPane, shortcut: Shortcut("cmd-["),
      value: .action("browser.back", payload: [:])),
    KeymapBinding(
      context: .browserPane, shortcut: Shortcut("cmd-]"),
      value: .action("browser.forward", payload: [:])),
    KeymapBinding(
      context: .browserPane, shortcut: Shortcut("cmd-r"),
      value: .action("browser.reload", payload: [:])),
    KeymapBinding(
      context: .browserPane, shortcut: Shortcut("cmd-l"),
      value: .action("browser.focus_address_bar", payload: [:])),
    KeymapBinding(
      context: .composer, shortcut: Shortcut("cmd-return"),
      value: .action("composer.send", payload: [:])),
    KeymapBinding(
      context: .composer, shortcut: Shortcut("cmd-shift-c"),
      value: .action("composer.copy", payload: [:])),
    KeymapBinding(
      context: .gitPanel, shortcut: Shortcut("cmd-return"),
      value: .action("git.commit", payload: [:])),
  ])
}

extension IbudoKeymap {
  /// This keymap on top of `base`. A base binding is dropped when this keymap binds the same
  /// trigger in the same or an overlapping context (a `null` included), because the two would
  /// otherwise conflict and disable each other. Order: surviving base entries, then these.
  func layered(over base: IbudoKeymap) -> IbudoKeymap {
    let kept = base.bindingEntries.filter { inherited in
      !bindingEntries.contains {
        $0.trigger == inherited.trigger && $0.context.overlaps(inherited.context)
      }
    }
    var merged = IbudoKeymap(bindingEntries: kept + bindingEntries)
    merged.leaderGroups =
      base.leaderGroups.filter { inherited in
        !leaderGroups.contains {
          $0.context == inherited.context && $0.sequence == inherited.sequence
        }
      } + leaderGroups
    return merged
  }

  func hasActiveLeaderBinding(under sequence: LeaderSequence, in context: KeymapContext) -> Bool {
    leaderBindings.contains {
      $0.context == context && $0.value != .disabled && $0.sequence.keys.count > sequence.keys.count
        && $0.sequence.keys.starts(with: sequence.keys)
    }
  }
}

public struct IbudoKeymapLoadResult: Equatable, Sendable {
  public let keymap: IbudoKeymap
  public let state: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]

  public init(
    keymap: IbudoKeymap,
    state: ConfigurationLoadState,
    diagnostics: [ConfigurationDiagnostic]
  ) {
    self.keymap = keymap
    self.state = state
    self.diagnostics = diagnostics
  }
}

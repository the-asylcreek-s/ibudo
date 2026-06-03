import Foundation
import IbudoCore

public struct IbudoKeymap: Equatable, Sendable {
  public var bindings: [KeymapBinding]

  public init(bindings: [KeymapBinding]) {
    self.bindings = bindings
  }

  public static let defaults = IbudoKeymap(bindings: [
    KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-p"), value: .action("command_palette.open", payload: [:])),
    KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-,"), value: .action("settings.open", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-d"), value: .action("pane.split_right", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-shift-d"), value: .action("pane.split_down", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-k"), value: .action("terminal.clear", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-w"), value: .action("pane.close", payload: [:])),
    KeymapBinding(context: .gitPanel, shortcut: Shortcut("cmd-enter"), value: .action("git.commit", payload: [:])),
    KeymapBinding(
      context: .gitPanel,
      shortcut: Shortcut("backspace"),
      value: .action("git.discard_selected", payload: ["target": .string("selection")])
    )
  ])
}

public struct KeymapBinding: Equatable, Sendable {
  public let context: KeymapContext
  public let shortcut: Shortcut
  public let value: KeymapBindingValue

  public init(context: KeymapContext, shortcut: Shortcut, value: KeymapBindingValue) {
    self.context = context
    self.shortcut = shortcut
    self.value = value
  }
}

public enum KeymapContext: String, CaseIterable, Sendable {
  case workspace = "Workspace"
  case workspaceTab = "WorkspaceTab"
  case terminalPane = "TerminalPane"
  case sshPane = "SshPane"
  case filePreviewPane = "FilePreviewPane"
  case changesPane = "ChangesPane"
  case gitPanel = "GitPanel"
  case fileTreePanel = "FileTreePanel"
  case snippetsPanel = "SnippetsPanel"
  case composer = "Composer"
  case settings = "Settings"
  case commandPalette = "CommandPalette"
}

public struct Shortcut: Equatable, Hashable, Sendable {
  public let normalized: String

  public init(_ rawValue: String) {
    normalized = rawValue.lowercased()
  }
}

public enum KeymapBindingValue: Equatable, Sendable {
  case disabled
  case action(ActionID, payload: [String: KeymapPayloadValue])

  public var actionID: ActionID? {
    switch self {
    case .disabled:
      nil
    case .action(let actionID, _):
      actionID
    }
  }

  public var payload: [String: KeymapPayloadValue] {
    switch self {
    case .disabled:
      [:]
    case .action(_, let payload):
      payload
    }
  }
}

public enum KeymapPayloadValue: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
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

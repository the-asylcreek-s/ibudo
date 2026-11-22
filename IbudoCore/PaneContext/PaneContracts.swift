public enum PaneKind: String, CaseIterable, Sendable {
  case terminal
  case sshTerminal
  case browser
  case filePreview
  case changes
  case capturedPanel

  public var isTerminalLike: Bool {
    switch self {
    case .terminal, .sshTerminal:
      true
    case .browser, .filePreview, .changes, .capturedPanel:
      false
    }
  }
}

public enum PanelModeID: String, CaseIterable, Equatable, Hashable, Sendable, Codable {
  case files
  case git
  case snippets
  case ports
  case activity
  case ssh
}

public enum PaneSplitDropEdge: String, CaseIterable, Sendable, Codable, Equatable {
  case left
  case right
  case up
  case down
}

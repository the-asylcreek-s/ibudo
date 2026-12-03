public enum PaneKind: String, CaseIterable, Sendable {
  case terminal
  case sshTerminal
  case browser
  case filePreview
  case diff
  case capturedPanel

  /// Reads a stored kind. Sessions and activity saved before IBD-361 call the Diff pane "changes".
  public init?(persistedRawValue: String) {
    self.init(rawValue: persistedRawValue == "changes" ? PaneKind.diff.rawValue : persistedRawValue)
  }

  public var isTerminalLike: Bool {
    switch self {
    case .terminal, .sshTerminal:
      true
    case .browser, .filePreview, .diff, .capturedPanel:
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

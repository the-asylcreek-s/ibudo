import IbudoCore

extension PaneKind {
  /// SF Symbol shared by the tab strip and the command palette.
  var symbolName: String {
    switch self {
    case .browser: "globe"
    case .filePreview: "doc.text"
    case .diff: "plus.forwardslash.minus"
    case .sshTerminal: "desktopcomputer"
    case .terminal, .capturedPanel: "terminal"
    }
  }
}

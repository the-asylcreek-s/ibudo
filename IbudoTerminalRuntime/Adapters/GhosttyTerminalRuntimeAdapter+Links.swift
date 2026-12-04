import IbudoCore

extension GhosttyTerminalRuntimeAdapter {
  /// Routes a clicked link. Files Ghostty wrote itself and URLs keep the external opener;
  /// other file paths go to the pane's host first.
  func openTerminalLink(_ text: String, in pane: PaneContentID, ghosttyFile: Bool) {
    if !ghosttyFile, case .file? = TerminalLinkTarget(text), openPathHandler?(pane, text) == true {
      return
    }
    openExternalURL(text, ghosttyFile)
  }
}

import IbudoCore

extension GhosttyTerminalRuntimeAdapter {
  /// Routes a clicked link. Files Ghostty wrote itself and URLs keep the external opener;
  /// other file paths go to the pane's host first, and fall back to the external opener when
  /// the handler cannot open them. A URL may be rewritten to a route that works on this Mac.
  func openTerminalLink(_ text: String, in pane: PaneContentID, ghosttyFile: Bool) {
    if !ghosttyFile, case .file? = TerminalLinkTarget(text), let handler = openPathHandler {
      Task {
        if await handler(pane, text) == false {
          openExternalURL(openURLRewriteHandler?(pane, text) ?? text, false)
        }
      }
      return
    }
    openExternalURL(ghosttyFile ? text : openURLRewriteHandler?(pane, text) ?? text, ghosttyFile)
  }
}

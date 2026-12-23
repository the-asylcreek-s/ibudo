import IbudoCore

extension TerminalRuntimeRegistry {
  /// Binds the opener for file paths clicked in a terminal. The handler returns false
  /// when it cannot route the path, which sends it to the external opener.
  public func bindOpenPathHandler(_ handler: (@MainActor (PaneContentID, String) async -> Bool)?) {
    (adapter as? GhosttyTerminalRuntimeAdapter)?.openPathHandler = handler
  }

  /// Binds a rewrite applied to a URL clicked in a terminal before it opens. The handler
  /// returns what to open, or nil to open nothing.
  public func bindOpenURLRewriteHandler(_ handler: (@MainActor (PaneContentID, String) -> String?)?)
  {
    (adapter as? GhosttyTerminalRuntimeAdapter)?.openURLRewriteHandler = handler
  }
}

import IbudoCore

extension TerminalRuntimeRegistry {
  /// Binds the opener for file paths clicked in a terminal. The handler returns false
  /// when it cannot route the path, which sends it to the external opener.
  public func bindOpenPathHandler(_ handler: (@MainActor (PaneContentID, String) -> Bool)?) {
    (adapter as? GhosttyTerminalRuntimeAdapter)?.openPathHandler = handler
  }
}

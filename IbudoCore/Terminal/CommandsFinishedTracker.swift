/// Turns the server's per-terminal `commandsFinished` counter into "a command just finished".
/// A missing counter means 0: the server omits it until the first command finishes.
public struct CommandsFinishedTracker: Sendable, Equatable {
  private var lastSeen: [PaneContentID: UInt64] = [:]

  public init() {}

  /// True when the counter rose since the last observation of this pane. The first observation
  /// only records, so an app that attaches to a busy terminal does not report old commands.
  /// A lower counter (the server restarted) records the new value without reporting.
  public mutating func didFinishCommand(count: UInt64?, in paneID: PaneContentID) -> Bool {
    let count = count ?? 0
    defer { lastSeen[paneID] = count }
    guard let previous = lastSeen[paneID] else { return false }
    return count > previous
  }
}

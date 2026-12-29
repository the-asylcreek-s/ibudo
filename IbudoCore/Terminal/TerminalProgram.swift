/// A named command from `[terminal.programs.<id>]` in the owner's `config.toml`. The owner publishes
/// its programs with the terminal policy, and its server shows them to viewers in `server.info`.
public struct TerminalProgram: Codable, Equatable, Identifiable, Sendable {
  public enum Place: String, Codable, CaseIterable, Sendable {
    case pane
    case splitRight = "split_right"
    case splitDown = "split_down"
    case tab
    case floating

    public var title: String {
      switch self {
      case .pane: "New Pane"
      case .splitRight: "Split Right"
      case .splitDown: "Split Down"
      case .tab: "New Tab"
      case .floating: "Floating Pane"
      }
    }
  }

  public let id: String
  public var name: String
  /// One line, typed at the shell's prompt as written.
  public var command: String
  /// As configured, so it can start with `~`. Nil opens in the folder of the source pane.
  public var folder: String?
  public var openIn: Place
  /// Closes the pane when the command exits with 0.
  public var closeOnQuit: Bool

  public init(
    id: String, name: String, command: String, folder: String? = nil, openIn: Place = .pane,
    closeOnQuit: Bool = true
  ) {
    self.id = id
    self.name = name
    self.command = command
    self.folder = folder
    self.openIn = openIn
    self.closeOnQuit = closeOnQuit
  }
}

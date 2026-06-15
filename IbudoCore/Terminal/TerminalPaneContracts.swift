public enum TerminalLastPaneExitPolicy: String, Sendable, Codable, Equatable {
  case newTerminal = "new_terminal"
  case closeWorkspaceTab = "close_workspace_tab"

  public static let `default`: Self = .newTerminal
}

public struct TerminalPaneContext: Sendable, Codable, Equatable {
  public var requestedCWD: String
  public var reportedCWD: String?
  public var environmentOverrides: [String: String]
  public var terminalProfileID: String?
  public var startupIntent: TerminalStartupIntent

  public init(
    requestedCWD: String,
    reportedCWD: String? = nil,
    environmentOverrides: [String: String] = [:],
    terminalProfileID: String? = nil,
    startupIntent: TerminalStartupIntent = .localShell
  ) {
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.environmentOverrides = environmentOverrides
    self.terminalProfileID = terminalProfileID
    self.startupIntent = startupIntent
  }

  public var effectiveCWD: String {
    reportedCWD ?? requestedCWD
  }
}

public enum TerminalStartupIntent: String, Sendable, Codable, Equatable {
  case localShell = "local_shell"
}
